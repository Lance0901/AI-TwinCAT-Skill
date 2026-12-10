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
    if ($null -ne ([System.Management.Automation.PSTypeName]'TcAutomation.WindowCapture2').Type) { return }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
namespace TcAutomation {
    // #340: renamed from WindowCapture (new members; a module reload in the same process keeps the old type)
    public static class WindowCapture2 {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
        [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
        [DllImport("user32.dll")] static extern bool IsWindow(IntPtr hWnd);
        public static bool Exists(long hwnd) { return IsWindow(new IntPtr(hwnd)); }
        delegate bool EnumProc(IntPtr h, IntPtr l);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
        // "left,top,width,height" of a window, or "" when it is not a window
        public static string Rect(long hwnd) {
            IntPtr h = new IntPtr(hwnd); RECT r;
            if (!IsWindow(h) || !GetWindowRect(h, out r)) return "";
            return r.Left + "," + r.Top + "," + (r.Right - r.Left) + "," + (r.Bottom - r.Top);
        }
        // true: a top-level window (GetAncestor GA_ROOT = itself) without an owner (GW_OWNER = 4)
        public static bool IsUnownedTopLevel(long hwnd) {
            IntPtr h = new IntPtr(hwnd);
            return IsWindow(h) && GetAncestor(h, 2) == h && GetWindow(h, 4) == IntPtr.Zero;
        }
        // the largest visible unowned top-level window of a process (0 = none); read only, nothing is activated
        public static long LargestTopLevel(int pid) {
            long best = 0; long bestArea = 0;
            EnumWindows(delegate (IntPtr h, IntPtr l) {
                uint wp; GetWindowThreadProcessId(h, out wp);
                if (wp != (uint)pid || !IsWindowVisible(h) || GetWindow(h, 4) != IntPtr.Zero) return true;
                RECT r; if (!GetWindowRect(h, out r)) return true;
                long a = (long)(r.Right - r.Left) * (long)(r.Bottom - r.Top);
                if (a > bestArea) { bestArea = a; best = h.ToInt64(); }
                return true;
            }, IntPtr.Zero);
            return best;
        }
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
    $parts = ([TcAutomation.WindowCapture2]::Save($Hwnd, $Path)).Split(',')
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
    .PARAMETER Window
        Resolve-TcIdeCaptureWindow result (hwnd 0 / reason -> SCREENSHOT_FAILED without a capture).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Watch', 'Pou')][string]$View,
        [int]$WatchIndex = 1,
        [string]$PouFile,
        [Parameter(Mandatory)][string]$OutPath,
        # Resolve-TcIdeCaptureWindow result: one main window for every image of a call (#340)
        [object]$Window
    )
    $fail = { param($r) [PSCustomObject]@{ ok = $false; command = $null; img = $null; failure = $r } }
    $opened = Open-TcOnlineView -Dte $script:TcDte -View $View -WatchIndex $WatchIndex -PouFile $PouFile
    if (-not $opened.opened) {
        return (& $fail (New-TcResult -Success $false -ErrorCode 'ONLINE_VIEW_FAILED' -Hint (Get-TcErrorHint -Code 'ONLINE_VIEW_FAILED') `
                    -ErrorMessage "The $View view could not be opened: $($opened.error)" `
                    -Data ([PSCustomObject]@{ view = $View; watchIndex = $WatchIndex; pouFile = $PouFile; error = $opened.error })))
    }
    if ($null -eq $Window -or [long]$Window.hwnd -le 0) {
        $why = if ($null -ne $Window -and $Window.reason) { [string]$Window.reason } else { 'no-window' }
        $msg = if ($why -eq 'window-too-small') { "No screenshot: the IDE window found ($($Window.source), hwnd $($Window.candidate)) is only $($Window.width)x$($Window.height) px, not the IDE main window." } else { 'No screenshot: the IDE main window has no handle (DTE.MainWindow.HWnd = 0 and no top-level window of the IDE process).' }
        return (& $fail (New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                    -ErrorMessage $msg -Data ([PSCustomObject]@{ reason = $why; window = $Window; command = $opened.command })))
    }
    $hwnd = [long]$Window.hwnd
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

function Resolve-TcIdeCaptureWindow {
    <#
    .SYNOPSIS
        #340: the IDE main window to capture, resolved once per Get-TcOnlineScreenshot call. Returns
        @{ hwnd; source; width; height; candidate; reason } - hwnd 0 with reason no-window | window-too-small.
    .DESCRIPTION
        PR #355 on UmRT_Default (2026-12-11): the Watch image was 199x34 px and showed only the IDE icon and the
        first two menu entries, the POU images of the same call were 2578x1038. A capture of the whole main
        window cannot be that small, so another window of the IDE process was captured; the old code fell back
        to Process.MainWindowHandle (a visible top-level window of the process, not necessarily the largest)
        when DTE.MainWindow.HWnd was 0, which the module already knows happens for a freshly launched IDE.
        Order now: DTE.MainWindow.HWnd, the main window remembered at connect ($script:TcIdeMainHwnd), the
        largest visible unowned top-level window of the IDE process. Each candidate must be an unowned top-level
        window of at least 400 x 300 px; a smaller one is never captured (reason window-too-small).
    #>
    [CmdletBinding()]
    param()
    $minW = 400; $minH = 300
    $cands = @()
    try {
        $h = [long](Invoke-TcComRetry -OperationName 'MainWindow.HWnd' -ScriptBlock { $script:TcDte.MainWindow.HWnd })
        if ($h -gt 0) { $cands += [PSCustomObject]@{ hwnd = $h; source = 'dte' } }
    }
    catch { if ($_.Exception.Message -match 'IDE_MODAL_DIALOG|IDE_TIMEOUT|IDE_CRASHED|IDE_BUSY') { throw } }
    if ($null -ne $script:TcIdeMainHwnd) {
        try { $h = [long]$script:TcIdeMainHwnd } catch { $h = 0L }
        if ($h -gt 0) { $cands += [PSCustomObject]@{ hwnd = $h; source = 'connect' } }
    }
    if ($null -ne $script:TcIdeProcessId) {
        $h = 0L
        try { $h = Get-TcProcessLargestWindow -ProcessId ([int]$script:TcIdeProcessId) } catch { $h = 0L }
        if ($h -gt 0) { $cands += [PSCustomObject]@{ hwnd = $h; source = 'process-largest' } }
    }
    $small = $null
    foreach ($c in $cands) {
        $g = Get-TcWindowGeometry -Hwnd $c.hwnd
        if ($null -eq $g -or -not $g.topLevel) { continue }
        if ($g.width -ge $minW -and $g.height -ge $minH) {
            return [PSCustomObject]@{ hwnd = [long]$c.hwnd; source = $c.source; width = $g.width; height = $g.height; candidate = [long]$c.hwnd; reason = $null }
        }
        if ($null -eq $small) { $small = [PSCustomObject]@{ hwnd = 0L; source = $c.source; width = $g.width; height = $g.height; candidate = [long]$c.hwnd; reason = 'window-too-small' } }
    }
    if ($null -ne $small) { return $small }
    [PSCustomObject]@{ hwnd = 0L; source = $null; width = $null; height = $null; candidate = $null; reason = 'no-window' }
}

function Get-TcWindowGeometry {
    <#
    .SYNOPSIS
        @{ width; height; topLevel } of a window ($null when it is not a window). Isolated for unit tests.
    .PARAMETER Hwnd
        Window handle.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][long]$Hwnd)
    Initialize-TcWindowCapture
    $r = [TcAutomation.WindowCapture2]::Rect($Hwnd)
    if ([string]::IsNullOrEmpty($r)) { return $null }
    $p = $r.Split(',')
    [PSCustomObject]@{ width = [int]$p[2]; height = [int]$p[3]; topLevel = [TcAutomation.WindowCapture2]::IsUnownedTopLevel($Hwnd) }
}

function Get-TcProcessLargestWindow {
    <#
    .SYNOPSIS
        The largest visible unowned top-level window of a process (0 = none). Read only. Isolated for unit tests.
    .PARAMETER ProcessId
        Process id.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)
    Initialize-TcWindowCapture
    [long][TcAutomation.WindowCapture2]::LargestTopLevel($ProcessId)
}
