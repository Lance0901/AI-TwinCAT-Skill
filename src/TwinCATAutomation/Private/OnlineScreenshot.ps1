# Helpers of Get-TcOnlineScreenshot (#333): save a window image WITHOUT touching the foreground, and open a Watch /
# POU online view through DTE commands. Read-only: nothing here writes a PLC value, forces, logs in or changes the PLC state.

function Initialize-TcWindowCapture {
    <#
    .SYNOPSIS
        Compiles TcAutomation.WindowCapture (PrintWindow wrapper) once per process.
    .DESCRIPTION
        PrintWindow(hwnd, hdc, PW_RENDERFULLCONTENT = 2) asks the window to paint itself into our
        bitmap: no SetForegroundWindow / ShowWindow / BringWindowToTop, so a minimised, covered or
        background IDE is not brought forward (user32 PrintWindow:
        https://learn.microsoft.com/windows/win32/api/winuser/nf-winuser-printwindow; PW_RENDERFULLCONTENT = 2
        is documented in the SDK header winuser.h, "Properly capture DirectComposition / layered windows").
    #>
    [CmdletBinding()]
    param()
    if ($null -ne ([System.Management.Automation.PSTypeName]'TcAutomation.WindowCapture').Type) { return }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
namespace TcAutomation {
    public static class WindowCapture {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
        [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
        [DllImport("user32.dll")] static extern bool IsWindow(IntPtr hWnd);
        public static bool Exists(long hwnd) { return IsWindow(new IntPtr(hwnd)); }
        // Returns "width,height,distinctSampledColors" or throws. Never activates the window.
        public static string Save(long hwnd, string path) {
            IntPtr h = new IntPtr(hwnd);
            if (!IsWindow(h)) throw new InvalidOperationException("window handle " + hwnd + " is not a window");
            RECT r; if (!GetWindowRect(h, out r)) throw new InvalidOperationException("GetWindowRect failed");
            int w = r.Right - r.Left, ht = r.Bottom - r.Top;
            if (w <= 0 || ht <= 0) throw new InvalidOperationException("window has no size (" + w + "x" + ht + ")");
            using (Bitmap bmp = new Bitmap(w, ht, PixelFormat.Format32bppArgb)) {
                using (Graphics g = Graphics.FromImage(bmp)) {
                    IntPtr hdc = g.GetHdc();
                    bool ok;
                    try { ok = PrintWindow(h, hdc, 2); } finally { g.ReleaseHdc(hdc); }
                    if (!ok) throw new InvalidOperationException("PrintWindow returned false");
                }
                var seen = new System.Collections.Generic.HashSet<int>();
                int stepX = Math.Max(1, w / 40), stepY = Math.Max(1, ht / 40);
                for (int y = 0; y < ht && seen.Count < 8; y += stepY)
                    for (int x = 0; x < w && seen.Count < 8; x += stepX) seen.Add(bmp.GetPixel(x, y).ToArgb());
                bmp.Save(path, ImageFormat.Png);
                return w + "," + ht + "," + seen.Count;
            }
        }
    }
}
'@
}

function Save-TcWindowImage {
    <#
    .SYNOPSIS
        Saves the image of one window as PNG without activating it. Returns @{ width; height; sampledColors; blank } or throws.
    .PARAMETER Hwnd
        Window handle.
    .PARAMETER Path
        PNG file to write (the folder must exist).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][long]$Hwnd,
        [Parameter(Mandatory)][string]$Path
    )
    Initialize-TcWindowCapture
    $parts = ([TcAutomation.WindowCapture]::Save($Hwnd, $Path)).Split(',')
    $colors = [int]$parts[2]
    # fewer than 3 distinct colours in a 40 x 40 sample grid of an IDE window = nothing was painted
    [PSCustomObject]@{ width = [int]$parts[0]; height = [int]$parts[1]; sampledColors = $colors; blank = ($colors -lt 3) }
}

function Get-TcOnlineScreenshotCommands {
    <#
    .SYNOPSIS
        DTE command names tried to open a view, in order. Isolated so a unit test (and the real-machine
        measurement) can replace / check them.
    #>
    [CmdletBinding()]
    param([ValidateSet('Watch', 'Pou')][string]$View, [int]$WatchIndex = 1)
    if ($View -eq 'Watch') { return @("PLC.PLCWatch$WatchIndex") }
    return @('View.OpenFile')
}

function Open-TcOnlineView {
    <#
    .SYNOPSIS
        Opens the Watch window (1..4) or the online view of a POU through a DTE command. Returns @{ opened; command; error }.
    .DESCRIPTION
        DTE.ExecuteCommand only; no key strokes, no activation of the IDE window. A command the IDE does not know
        (or that is not available in the current state) is reported, never guessed around.
    .PARAMETER Dte
        EnvDTE.DTE.
    .PARAMETER View
        Watch | Pou.
    .PARAMETER WatchIndex
        1..4 (View = Watch).
    .PARAMETER PouFile
        File of the POU to open (View = Pou).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Dte,
        [Parameter(Mandatory)][ValidateSet('Watch', 'Pou')][string]$View,
        [int]$WatchIndex = 1,
        [string]$PouFile
    )
    $errors = @()
    if ($View -eq 'Pou') {
        try {
            $null = Invoke-TcComRetry -OperationName 'ItemOperations.OpenFile' -ScriptBlock { $Dte.ItemOperations.OpenFile($PouFile) }
            return [PSCustomObject]@{ opened = $true; command = 'ItemOperations.OpenFile'; error = $null }
        }
        catch {
            if ($_.Exception.Message -match 'IDE_MODAL_DIALOG|IDE_TIMEOUT|IDE_CRASHED|IDE_BUSY') { throw }
            return [PSCustomObject]@{ opened = $false; command = 'ItemOperations.OpenFile'; error = $_.Exception.Message }
        }
    }
    foreach ($cmd in (Get-TcOnlineScreenshotCommands -View $View -WatchIndex $WatchIndex)) {
        try {
            # tcauto-allow(executecommand): #333 opens the read-only Watch tool window (DTE command); no PLC / runtime state is changed
            $null = Invoke-TcComRetry -OperationName "ExecuteCommand $cmd" -ScriptBlock { $Dte.ExecuteCommand($cmd) }
            return [PSCustomObject]@{ opened = $true; command = $cmd; error = $null }
        }
        catch {
            if ($_.Exception.Message -match 'IDE_MODAL_DIALOG|IDE_TIMEOUT|IDE_CRASHED|IDE_BUSY') { throw }
            $errors += "$cmd : $($_.Exception.Message)"
        }
    }
    [PSCustomObject]@{ opened = $false; command = $null; error = ($errors -join '; ') }
}

function Save-TcOnlineViewImage {
    <#
    .SYNOPSIS
        Opens one online view (Open-TcOnlineView) and saves the IDE window as PNG (Save-TcWindowImage), without touching the foreground.
        Returns @{ ok; command; img; failure } - failure is the TcResult (ONLINE_VIEW_FAILED | SCREENSHOT_FAILED) when ok is false;
        a failed or blank capture leaves no file behind.
    .PARAMETER View
        Watch | Pou.
    .PARAMETER WatchIndex
        1..4 (View = Watch).
    .PARAMETER PouFile
        File to open (View = Pou): a .TcPOU or .TcGVL.
    .PARAMETER OutPath
        PNG file to write.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Watch', 'Pou')][string]$View,
        [int]$WatchIndex = 1,
        [string]$PouFile,
        [Parameter(Mandatory)][string]$OutPath
    )
    $fail = { param($r) [PSCustomObject]@{ ok = $false; command = $null; img = $null; failure = $r } }
    $opened = Open-TcOnlineView -Dte $script:TcDte -View $View -WatchIndex $WatchIndex -PouFile $PouFile
    if (-not $opened.opened) {
        return (& $fail (New-TcResult -Success $false -ErrorCode 'ONLINE_VIEW_FAILED' -Hint (Get-TcErrorHint -Code 'ONLINE_VIEW_FAILED') `
                    -ErrorMessage "The $View view could not be opened: $($opened.error)" `
                    -Data ([PSCustomObject]@{ view = $View; watchIndex = $WatchIndex; pouFile = $PouFile; error = $opened.error })))
    }
    $hwnd = 0L
    try { $hwnd = [long](Invoke-TcComRetry -OperationName 'MainWindow.HWnd' -ScriptBlock { $script:TcDte.MainWindow.HWnd }) } catch {
        if ($_.Exception.Message -match 'IDE_MODAL_DIALOG|IDE_TIMEOUT|IDE_CRASHED|IDE_BUSY') { throw }
        $hwnd = 0L
    }
    if ($hwnd -le 0 -and $null -ne $script:TcIdeProcessId) {
        try { $hwnd = [long](Get-Process -Id ([int]$script:TcIdeProcessId) -ErrorAction Stop).MainWindowHandle } catch { $hwnd = 0L }
    }
    if ($hwnd -le 0) {
        return (& $fail (New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                    -ErrorMessage 'No screenshot: the IDE main window has no handle (DTE.MainWindow.HWnd = 0).' -Data ([PSCustomObject]@{ reason = 'no-window'; command = $opened.command })))
    }
    $img = $null
    try { $img = Save-TcWindowImage -Hwnd $hwnd -Path $OutPath }
    catch {
        if (Test-Path -LiteralPath $OutPath) { Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue }
        return (& $fail (New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                    -ErrorMessage "No screenshot: the window capture failed: $($_.Exception.Message)" -Data ([PSCustomObject]@{ reason = 'capture-error'; hwnd = $hwnd; command = $opened.command })))
    }
    if ($img.blank) {
        Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue
        return (& $fail (New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                    -ErrorMessage "No screenshot: the captured window image is blank ($($img.width)x$($img.height), $($img.sampledColors) colour(s) sampled); a blank image is not evidence." `
                    -Data ([PSCustomObject]@{ reason = 'blank'; hwnd = $hwnd; width = $img.width; height = $img.height; sampledColors = $img.sampledColors; command = $opened.command })))
    }
    [PSCustomObject]@{ ok = $true; command = $opened.command; img = $img; failure = $null }
}

function Find-TcOnlineSourceFile {
    <#
    .SYNOPSIS
        #340: the .TcPOU / .TcGVL file each variable path is declared in, from the first segment of the path
        (MAIN.fbX.eState -> MAIN.TcPOU, GVL_Module.Arr[1].n -> GVL_Module.TcGVL), searched below the folder of the
        .plcproj (folders whose name starts with '_' - _Boot, _CompileInfo, _Libraries - are skipped).
        Returns @{ groups = @(@{ file; paths[] }) in the order of the paths; missing = paths[] without a file }.
        TwinCAT names the file after the object; a path whose first segment has no such file is in missing.
    .PARAMETER PlcProjectFile
        Absolute path of the .plcproj ($null / missing file: every path is missing).
    .PARAMETER Path
        Variable paths.
    #>
    [CmdletBinding()]
    param([string]$PlcProjectFile, [string[]]$Path)
    $index = @{}
    if (-not [string]::IsNullOrWhiteSpace($PlcProjectFile) -and (Test-Path -LiteralPath $PlcProjectFile -PathType Leaf)) {
        $root = Split-Path -Parent $PlcProjectFile
        $stack = New-Object System.Collections.Stack
        $stack.Push($root)
        while ($stack.Count -gt 0) {
            $dir = [string]$stack.Pop()
            foreach ($item in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
                if ($item.PSIsContainer) { if (-not $item.Name.StartsWith('_')) { $stack.Push($item.FullName) }; continue }
                if ($item.Extension -in '.TcPOU', '.TcGVL') {
                    $key = $item.BaseName.ToUpperInvariant()
                    if (-not $index.ContainsKey($key)) { $index[$key] = $item.FullName }
                }
            }
        }
    }
    $groups = [ordered]@{}
    $missing = @()
    foreach ($p in $Path) {
        $first = (([string]$p).Split('.')[0] -replace '\[.*$', '').Trim()
        $key = $first.ToUpperInvariant()
        if ($first.Length -gt 0 -and $index.ContainsKey($key)) {
            $f = $index[$key]
            if (-not $groups.Contains($f)) { $groups[$f] = @() }
            $groups[$f] += [string]$p
        }
        else { $missing += [string]$p }
    }
    [PSCustomObject]@{
        groups  = @($groups.Keys | ForEach-Object { [PSCustomObject]@{ file = $_; paths = @($groups[$_]) } })
        missing = $missing
    }
}
