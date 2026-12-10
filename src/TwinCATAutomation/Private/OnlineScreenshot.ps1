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
    if ($null -ne ([System.Management.Automation.PSTypeName]'TcAutomation.WindowCapture3').Type) { return }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
namespace TcAutomation {
    // #340: renamed from WindowCapture / WindowCapture2 (new members; a module reload in the same process keeps the old type)
    public static class WindowCapture3 {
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
        // One PrintWindow frame (PW_RENDERFULLCONTENT = 2) of the window; the caller disposes it. Never activates the window.
        static Bitmap Grab(IntPtr h) {
            if (!IsWindow(h)) throw new InvalidOperationException("window handle " + h.ToInt64() + " is not a window");
            RECT r; if (!GetWindowRect(h, out r)) throw new InvalidOperationException("GetWindowRect failed");
            int w = r.Right - r.Left, ht = r.Bottom - r.Top;
            if (w <= 0 || ht <= 0) throw new InvalidOperationException("window has no size (" + w + "x" + ht + ")");
            Bitmap bmp = new Bitmap(w, ht, PixelFormat.Format32bppArgb);
            try {
                using (Graphics g = Graphics.FromImage(bmp)) {
                    IntPtr hdc = g.GetHdc();
                    bool ok;
                    try { ok = PrintWindow(h, hdc, 2); } finally { g.ReleaseHdc(hdc); }
                    if (!ok) throw new InvalidOperationException("PrintWindow returned false");
                }
                return bmp;
            } catch { bmp.Dispose(); throw; }
        }
        // SHA-256 of the pixels (not of the PNG file)
        static string PixelHash(Bitmap bmp) {
            var rect = new Rectangle(0, 0, bmp.Width, bmp.Height);
            BitmapData d = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                byte[] buf = new byte[Math.Abs(d.Stride) * bmp.Height];
                Marshal.Copy(d.Scan0, buf, 0, buf.Length);
                using (var sha = System.Security.Cryptography.SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(buf)).Replace("-", "").ToLowerInvariant();
            } finally { bmp.UnlockBits(d); }
        }
        // #340: frames every intervalMs until `stableFrames` consecutive frames have the same pixels and at least minMs
        // passed since the call (the view a DTE command just opened paints its text and online values after the command
        // returned: PR #355 Verify 2026-12-11 got a blank editor and <???> values when the frame was taken at once).
        // Saves the last frame. Returns "width,height,distinctSampledColors,settled(0|1),frames,elapsedMs,pixelSha256".
        public static string SaveSettled(long hwnd, string path, int minMs, int maxMs, int intervalMs, int stableFrames) {
            IntPtr h = new IntPtr(hwnd);
            var sw = System.Diagnostics.Stopwatch.StartNew();
            Bitmap last = null; string lastHash = null; int same = 1, frames = 0; bool settled = false;
            try {
                while (true) {
                    Bitmap cur = Grab(h); frames++;
                    string hash = PixelHash(cur);
                    if (hash == lastHash) same++; else same = 1;
                    if (last != null) last.Dispose();
                    last = cur; lastHash = hash;
                    if (same >= stableFrames && sw.ElapsedMilliseconds >= minMs) { settled = true; break; }
                    if (sw.ElapsedMilliseconds >= maxMs) break;
                    System.Threading.Thread.Sleep(intervalMs);
                }
                int w = last.Width, ht = last.Height;
                var seen = new System.Collections.Generic.HashSet<int>();
                int stepX = Math.Max(1, w / 40), stepY = Math.Max(1, ht / 40);
                for (int y = 0; y < ht && seen.Count < 8; y += stepY)
                    for (int x = 0; x < w && seen.Count < 8; x += stepX) seen.Add(last.GetPixel(x, y).ToArgb());
                last.Save(path, ImageFormat.Png);
                return w + "," + ht + "," + seen.Count + "," + (settled ? 1 : 0) + "," + frames + "," + sw.ElapsedMilliseconds + "," + lastHash;
            } finally { if (last != null) last.Dispose(); }
        }
    }
}
'@
}

# #340: frame settling of every capture (Save-TcWindowImage): first frame no earlier than 1 s after the view command,
# then frames every 250 ms until 3 in a row are identical (>= 500 ms without a change), at most 10 s.
$script:TcCaptureSettleMinMs = 1000
$script:TcCaptureSettleMaxMs = 10000
$script:TcCaptureSettleIntervalMs = 250
$script:TcCaptureSettleFrames = 3

function Save-TcWindowImage {
    <#
    .SYNOPSIS
        Saves the image of one window as PNG without activating it, after the picture stopped changing (#340).
        Returns @{ width; height; sampledColors; blank; settled; frames; settleMs; sha256; capturedAt } or throws.
    .DESCRIPTION
        settled = false: the window still changed after 10 s (live values); the last frame is saved.
        sha256 is of the pixels; capturedAt is the time of the saved frame (ISO 8601).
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
    $parts = ([TcAutomation.WindowCapture3]::SaveSettled($Hwnd, $Path, $script:TcCaptureSettleMinMs, $script:TcCaptureSettleMaxMs, $script:TcCaptureSettleIntervalMs, $script:TcCaptureSettleFrames)).Split(',')
    $colors = [int]$parts[2]
    # fewer than 3 distinct colours in a 40 x 40 sample grid of an IDE window = nothing was painted
    [PSCustomObject]@{ width = [int]$parts[0]; height = [int]$parts[1]; sampledColors = $colors; blank = ($colors -lt 3)
        settled = ($parts[3] -eq '1'); frames = [int]$parts[4]; settleMs = [int]$parts[5]; sha256 = $parts[6]; capturedAt = (Get-Date).ToString('o') }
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
    $r = [TcAutomation.WindowCapture3]::Rect($Hwnd)
    if ([string]::IsNullOrEmpty($r)) { return $null }
    $p = $r.Split(',')
    [PSCustomObject]@{ width = [int]$p[2]; height = [int]$p[3]; topLevel = [TcAutomation.WindowCapture3]::IsUnownedTopLevel($Hwnd) }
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
    [long][TcAutomation.WindowCapture3]::LargestTopLevel($ProcessId)
}

# --- #340: which online view shows the value of a path -----------------------------------------
# Measured 2026-12-11 (G16, TcXaeShell 4026.22, UmRT_Default, PR #355 Verify, pou-element-main.png): in a 2578 x 1038
# IDE window the POU online editor showed implementation line 1 at y = 408 .. 427 and had room down to y = 985
# (53 px of scroll bar / status bar below), 19 px per line at zoom 100 %: lines 1..30 visible right after the file
# was opened. Visible lines = floor((window height - 408 - 53) / 19). The declaration pane above keeps the height the
# IDE gives it; a file that was already open keeps its scroll position (not knowable through DTE), so this is the
# range of a freshly opened editor.
$script:TcOnlineImplTopPx = 408
$script:TcOnlineImplBottomPx = 53
$script:TcOnlineImplLinePx = 19

function Get-TcVisibleImplementationLines {
    <#
    .SYNOPSIS
        Number of implementation lines a freshly opened POU online editor shows in an IDE window of this height (see the constants above).
    .PARAMETER WindowHeight
        Height of the IDE main window in px.
    #>
    [CmdletBinding()]
    param([int]$WindowHeight)
    [Math]::Max(0, [int][Math]::Floor(($WindowHeight - $script:TcOnlineImplTopPx - $script:TcOnlineImplBottomPx) / $script:TcOnlineImplLinePx))
}

function Get-TcPlcSourceIndex {
    <#
    .SYNOPSIS
        .TcPOU / .TcGVL files below the folder of a .plcproj (folders starting with '_' skipped): @{ byName = @{ NAME = file }; pous = file[] (sorted) }.
    .PARAMETER PlcProjectFile
        Absolute path of the .plcproj.
    #>
    [CmdletBinding()]
    param([string]$PlcProjectFile)
    $byName = @{}; $pous = @()
    if (-not [string]::IsNullOrWhiteSpace($PlcProjectFile) -and (Test-Path -LiteralPath $PlcProjectFile -PathType Leaf)) {
        $stack = New-Object System.Collections.Stack
        $stack.Push((Split-Path -Parent $PlcProjectFile))
        while ($stack.Count -gt 0) {
            $dir = [string]$stack.Pop()
            foreach ($item in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
                if ($item.PSIsContainer) { if (-not $item.Name.StartsWith('_')) { $stack.Push($item.FullName) }; continue }
                if ($item.Extension -in '.TcPOU', '.TcGVL') {
                    $key = $item.BaseName.ToUpperInvariant()
                    if (-not $byName.ContainsKey($key)) { $byName[$key] = $item.FullName }
                    if ($item.Extension -eq '.TcPOU') { $pous += $item.FullName }
                }
            }
        }
    }
    [PSCustomObject]@{ byName = $byName; pous = @($pous | Sort-Object) }
}

function Get-TcPouImplementationText {
    <#
    .SYNOPSIS
        The ST implementation of the POU itself (TcPlcObject/POU/Implementation/ST; not its methods / actions), $null when there is none.
    .PARAMETER File
        .TcPOU file.
    #>
    [CmdletBinding()]
    param([string]$File)
    try {
        $x = New-Object System.Xml.XmlDocument
        $x.Load($File)
        $n = $x.SelectSingleNode('/TcPlcObject/POU/Implementation/ST')
        if ($null -eq $n) { return $null }
        return [string]$n.InnerText
    }
    catch { return $null }
}

function Find-TcExpressionLine {
    <#
    .SYNOPSIS
        Lines (1-based, in the implementation) where an expression is written so that the online editor shows its value inline.
        Returns @{ usable = int[]; unusable = int[] }.
    .DESCRIPTION
        Text match, case-insensitive (ST identifiers), the index exactly as written ([1] matches [1]; [i] never matches [1]),
        not inside a longer path (MAIN.a does not match MAIN.ab or MAIN.a.b) and not in a comment. An occurrence on the right
        of an output assignment (=>) is unusable: the online editor shows no inline value there (PR #355 Verify, MAIN lines
        15-22). A struct / FB value never shows inline either; the caller checks that with the type of the value.
    .PARAMETER Text
        Implementation text.
    .PARAMETER Expression
        Expression to find, e.g. GVL_Module.Chamber_Control[1].HeartbeatIndex.
    #>
    [CmdletBinding()]
    param([string]$Text, [string]$Expression)
    $usable = @(); $unusable = @()
    if ([string]::IsNullOrEmpty($Text) -or [string]::IsNullOrEmpty($Expression)) { return [PSCustomObject]@{ usable = $usable; unusable = $unusable } }
    # comments become spaces (line breaks kept, so line numbers stay)
    $clean = [regex]::Replace($Text, '(?s)\(\*.*?\*\)', { param($m) [regex]::Replace($m.Value, '[^\r\n]', ' ') })
    $clean = [regex]::Replace($clean, '//[^\r\n]*', { param($m) ' ' * $m.Value.Length })
    $re = New-Object System.Text.RegularExpressions.Regex ('(?<![\w.\]])' + [regex]::Escape($Expression) + '(?![\w\[]|\s*\.\s*\w)'), 'IgnoreCase'
    $lines = $clean -split '\r?\n'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($m in $re.Matches($lines[$i])) {
            $before = $lines[$i].Substring(0, $m.Index)
            $argStart = [Math]::Max([Math]::Max($before.LastIndexOf(','), $before.LastIndexOf('(')), $before.LastIndexOf(';'))
            $arg = if ($argStart -ge 0) { $before.Substring($argStart + 1) } else { $before }
            if ($arg -match '=>') { $unusable += ($i + 1) } else { $usable += ($i + 1) }
        }
    }
    [PSCustomObject]@{ usable = @($usable | Select-Object -Unique); unusable = @($unusable | Select-Object -Unique) }
}

function Resolve-TcOnlineEvidence {
    <#
    .SYNOPSIS
        #340: for each path, the file whose online view shows its value, or why none does. Returns one entry per path:
        @{ path; file; kind (gvl-top-level | pou-declaration | pou-line | $null); line; inView; reason }.
    .DESCRIPTION
        A value that is a structure / FB / array (not a scalar) never shows in a view (collapsed row, no inline value): reason not-a-scalar.
        A first-level variable of a GVL / POU (exactly two segments, no index) shows in the declaration table of that file.
        Anything deeper (array element, structure member) is collapsed in the GVL table, so it counts only where a POU
        implementation writes the expression (Find-TcExpressionLine) on a line the freshly opened editor shows
        (Get-TcVisibleImplementationLines): first the POU named by the first segment (with the path relative to it), then
        every other .TcPOU of the project (sorted by path) with the full path. -PouFile restricts the search to that file.
    .PARAMETER PlcProjectFile
        .plcproj of the PLC.
    .PARAMETER Path
        Variable paths.
    .PARAMETER Scalar
        Hashtable path -> $true when the value read is a scalar.
    .PARAMETER VisibleLines
        Implementation lines a freshly opened editor shows.
    .PARAMETER PouFile
        View = Pou: only this file.
    #>
    [CmdletBinding()]
    param([string]$PlcProjectFile, [string[]]$Path, [hashtable]$Scalar, [int]$VisibleLines, [string]$PouFile)
    $idx = Get-TcPlcSourceIndex -PlcProjectFile $PlcProjectFile
    $implCache = @{}
    $impl = { param($f) if (-not $implCache.ContainsKey($f)) { $implCache[$f] = Get-TcPouImplementationText -File $f }; $implCache[$f] }
    foreach ($p in $Path) {
        $p = [string]$p
        $first = ($p.Split('.')[0] -replace '\[.*$', '').Trim()
        $firstLevel = ($p.Split('.').Count -eq 2 -and $p -notmatch '\[')
        $entry = [ordered]@{ path = $p; file = $null; kind = $null; line = $null; inView = $false; reason = $null }
        if (-not ($Scalar.ContainsKey($p) -and $Scalar[$p])) {
            $entry.reason = 'not-a-scalar: a structure / FB / array value has no inline value and is collapsed in the declaration table'
            [PSCustomObject]$entry; continue
        }
        $own = $idx.byName[$first.ToUpperInvariant()]
        if (-not [string]::IsNullOrEmpty($PouFile)) {
            $own = if ([System.IO.Path]::GetFileNameWithoutExtension($PouFile) -ieq $first) { $PouFile } else { $null }
        }
        if ($firstLevel -and $null -ne $own) {
            $entry.file = $own; $entry.kind = $(if ([System.IO.Path]::GetExtension($own) -ieq '.TcGVL') { 'gvl-top-level' } else { 'pou-declaration' }); $entry.inView = $true
            [PSCustomObject]$entry; continue
        }
        # candidates: (file, expression) in order
        $cands = @()
        if ($null -ne $own -and [System.IO.Path]::GetExtension($own) -ieq '.TcPOU') { $cands += , @($own, $p.Substring($first.Length + 1)) }
        $others = if (-not [string]::IsNullOrEmpty($PouFile)) { @($PouFile) } else { @($idx.pous) }
        foreach ($f in $others) { if ($f -ne $own) { $cands += , @($f, $p) } }
        $bestHidden = $null; $sawOutputOnly = $false
        foreach ($c in $cands) {
            $hits = Find-TcExpressionLine -Text (& $impl $c[0]) -Expression $c[1]
            if (@($hits.unusable).Count -gt 0) { $sawOutputOnly = $true }
            $vis = @($hits.usable | Where-Object { $_ -le $VisibleLines })
            if ($vis.Count -gt 0) { $entry.file = $c[0]; $entry.kind = 'pou-line'; $entry.line = [int]$vis[0]; $entry.inView = $true; break }
            if (@($hits.usable).Count -gt 0 -and $null -eq $bestHidden) { $bestHidden = @($c[0], [int]@($hits.usable)[0]) }
        }
        if (-not $entry.inView) {
            $entry.reason = if ($null -ne $bestHidden) { "line-not-visible: $([System.IO.Path]::GetFileName($bestHidden[0])) writes it on implementation line $($bestHidden[1]), a freshly opened editor shows lines 1..$VisibleLines" }
            elseif ($sawOutputOnly) { 'output-only: every POU line that writes it has it on the right of =>, which shows no inline value' }
            elseif ($firstLevel) { "no-source-file: no .TcPOU / .TcGVL named $first below the PLC project" }
            else { 'not-written-in-a-pou: no POU implementation writes this exact expression (a fixed index must match literally), and the GVL table shows it collapsed' }
        }
        [PSCustomObject]$entry
    }
}
