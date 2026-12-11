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
    if ($null -ne ([System.Management.Automation.PSTypeName]'TcAutomation.WindowCapture4').Type) { return }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
namespace TcAutomation {
    // #340: renamed from WindowCapture / WindowCapture2 / WindowCapture3 (new members; a module reload in the same process keeps the old type)
    public static class WindowCapture4 {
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
        static int[] Pixels(Bitmap bmp) {
            var rect = new Rectangle(0, 0, bmp.Width, bmp.Height);
            BitmapData d = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try {
                int[] px = new int[bmp.Width * bmp.Height];
                for (int y = 0; y < bmp.Height; y++)
                    Marshal.Copy(new IntPtr(d.Scan0.ToInt64() + (long)y * d.Stride), px, y * bmp.Width, bmp.Width);
                return px;
            } finally { bmp.UnlockBits(d); }
        }
        // SHA-256 of the pixels (not of the PNG file)
        public static string PixelHash(int[] px) {
            // RGB only, as Diff: the alpha byte PrintWindow leaves is not part of the picture
            byte[] buf = new byte[px.Length * 4];
            for (int i = 0; i < px.Length; i++) { int v = px[i] & 0x00FFFFFF; buf[4 * i] = (byte)v; buf[4 * i + 1] = (byte)(v >> 8); buf[4 * i + 2] = (byte)(v >> 16); }
            using (var sha = System.Security.Cryptography.SHA256.Create()) return BitConverter.ToString(sha.ComputeHash(buf)).Replace("-", "").ToLowerInvariant();
        }
        // Pixels that differ between two frames (RGB only: the alpha byte PrintWindow leaves is not part of the picture).
        // Returns { changedPixels, left, top, width, height }; changedPixels -1 when the frames have another size.
        public static int[] Diff(int[] a, int[] b, int width) {
            if (a == null || b == null || a.Length != b.Length || width <= 0) return new int[] { -1, 0, 0, 0, 0 };
            int n = 0, minX = int.MaxValue, minY = int.MaxValue, maxX = -1, maxY = -1;
            for (int i = 0; i < a.Length; i++) {
                if (((a[i] ^ b[i]) & 0x00FFFFFF) == 0) continue;
                n++; int x = i % width, y = i / width;
                if (x < minX) minX = x; if (x > maxX) maxX = x; if (y < minY) minY = y; if (y > maxY) maxY = y;
            }
            if (n == 0) return new int[] { 0, 0, 0, 0, 0 };
            return new int[] { n, minX, minY, maxX - minX + 1, maxY - minY + 1 };
        }
        // #340 r3: a change inside a box of at most BlinkBox x BlinkBox px (a blinking text caret: 1-2 px x one line,
        // ~19 px at 100 %) does not count as "the picture changed"; a value cell going from <???> to FALSE or a newly
        // painted editor changes a larger area.
        public const int BlinkBox = 24;
        public static bool IsSteady(int[] diff) {
            return diff[0] == 0 || (diff[0] > 0 && diff[3] <= BlinkBox && diff[4] <= BlinkBox);
        }
        // #340: the settle loop over a frame source (testable with synthetic frames). Frames every intervalMs until
        // `stableFrames` frames in a row are steady and at least minMs passed, at most maxMs. Steady: IsSteady against
        // the previous frame, or the same pixels as the frame before that (A-B-A: something blinks and comes back,
        // whatever its size - a caret, an icon; a value that changed for good never comes back). Returns "settled(0|1),frames,elapsedMs,ignoredBlinks,lastChange" with lastChange
        // "changedPixels:left:top:width:height" of the last change that counted (empty = none).
        public static string SettleLoop(Func<int[]> grab, Action<int> sleep, Func<long> elapsedMs, int width, int minMs, int maxMs, int intervalMs, int stableFrames) {
            int[] last = null, before = null; int steady = 1, frames = 0, blinks = 0; bool settled = false; string lastChange = "";
            while (true) {
                int[] cur = grab(); frames++;
                if (last != null) {
                    int[] d = Diff(last, cur, width);
                    if (IsSteady(d)) { steady++; if (d[0] > 0) blinks++; }
                    else if (before != null && Diff(before, cur, width)[0] == 0) { steady++; blinks++; }
                    else { steady = 1; lastChange = d[0] + ":" + d[1] + ":" + d[2] + ":" + d[3] + ":" + d[4]; }
                }
                before = last; last = cur;
                if (steady >= stableFrames && elapsedMs() >= minMs) { settled = true; break; }
                if (elapsedMs() >= maxMs) break;
                sleep(intervalMs);
            }
            return (settled ? 1 : 0) + "," + frames + "," + elapsedMs() + "," + blinks + "," + lastChange;
        }
        // #340: SettleLoop over PrintWindow frames of the window; saves the last frame. Returns
        // "width,height,distinctSampledColors,settled(0|1),frames,elapsedMs,pixelSha256,ignoredBlinks,lastChange".
        public static string SaveSettled(long hwnd, string path, int minMs, int maxMs, int intervalMs, int stableFrames) {
            IntPtr h = new IntPtr(hwnd);
            var sw = System.Diagnostics.Stopwatch.StartNew();
            Bitmap lastBmp = null; int[] lastPx = null; int width = 0;
            try {
                Func<int[]> grab = delegate {
                    Bitmap b = Grab(h);
                    if (lastBmp != null) lastBmp.Dispose();
                    lastBmp = b; width = b.Width; lastPx = Pixels(b);
                    return lastPx;
                };
                // the first frame gives the width SettleLoop compares with; it is also the loop's first frame
                int[] f0 = grab();
                bool usedFirst = false;
                Func<int[]> source = delegate { if (!usedFirst) { usedFirst = true; return f0; } return grab(); };
                string r = SettleLoop(source, delegate (int ms) { System.Threading.Thread.Sleep(ms); }, delegate { return sw.ElapsedMilliseconds; }, width, minMs, maxMs, intervalMs, stableFrames);
                string[] p = r.Split(',');
                int w = lastBmp.Width, ht = lastBmp.Height;
                var seen = new System.Collections.Generic.HashSet<int>();
                int stepX = Math.Max(1, w / 40), stepY = Math.Max(1, ht / 40);
                for (int y = 0; y < ht && seen.Count < 8; y += stepY)
                    for (int x = 0; x < w && seen.Count < 8; x += stepX) seen.Add(lastPx[y * w + x]);
                lastBmp.Save(path, ImageFormat.Png);
                return w + "," + ht + "," + seen.Count + "," + p[0] + "," + p[1] + "," + p[2] + "," + PixelHash(lastPx) + "," + p[3] + "," + p[4];
            } finally { if (lastBmp != null) lastBmp.Dispose(); }
        }
    }
}
'@
}

# #340: frame settling of every capture (Save-TcWindowImage): frames every 250 ms, saved once 3 in a row are steady
# (no change, a change inside 24 x 24 px, or back to the frame before the last: something blinking - WindowCapture4
# SettleLoop) and >= 1 s passed, at most
# 10 s. r3 (PR #355 Verify 2026-12-11): with "identical" frames the loop never settled (27 frames / 10.4 s each time)
# although the saved frames of two calls had the same pixels - something small changed between frames.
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
        sha256 is of the pixels; capturedAt is the time of the saved frame (ISO 8601). ignoredBlinks: frame changes
        not counted (inside 24 x 24 px, or back to the frame before the last); lastChange { changedPixels, left, top, width, height }: the last change
        that did count (window coordinates), $null when none - shows what kept moving when settled is false.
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
    $parts = ([TcAutomation.WindowCapture4]::SaveSettled($Hwnd, $Path, $script:TcCaptureSettleMinMs, $script:TcCaptureSettleMaxMs, $script:TcCaptureSettleIntervalMs, $script:TcCaptureSettleFrames)).Split(',')
    $colors = [int]$parts[2]
    # fewer than 3 distinct colours in a 40 x 40 sample grid of an IDE window = nothing was painted
    [PSCustomObject]@{ width = [int]$parts[0]; height = [int]$parts[1]; sampledColors = $colors; blank = ($colors -lt 3)
        settled = ($parts[3] -eq '1'); frames = [int]$parts[4]; settleMs = [int]$parts[5]; sha256 = $parts[6]; capturedAt = (Get-Date).ToString('o')
        ignoredBlinks = [int]$parts[7]; lastChange = $(ConvertFrom-TcFrameChange $parts[8]) }
}

function ConvertFrom-TcFrameChange {
    <#
    .SYNOPSIS
        "changedPixels:left:top:width:height" of WindowCapture4.SettleLoop -> @{ changedPixels; left; top; width; height }, $null when empty.
    .PARAMETER Text
        The lastChange field.
    #>
    [CmdletBinding()]
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $v = $Text.Split(':')
    [PSCustomObject]@{ changedPixels = [int]$v[0]; left = [int]$v[1]; top = [int]$v[2]; width = [int]$v[3]; height = [int]$v[4] }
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
    $r = [TcAutomation.WindowCapture4]::Rect($Hwnd)
    if ([string]::IsNullOrEmpty($r)) { return $null }
    $p = $r.Split(',')
    [PSCustomObject]@{ width = [int]$p[2]; height = [int]$p[3]; topLevel = [TcAutomation.WindowCapture4]::IsUnownedTopLevel($Hwnd) }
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
    [long][TcAutomation.WindowCapture4]::LargestTopLevel($ProcessId)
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
        Returns @{ usable = int[]; unusable = int[]; hits = @{ line; output; prefix }[] }.
    .DESCRIPTION
        Text match, case-insensitive (ST identifiers), the index exactly as written ([1] matches [1]; [i] never matches [1]),
        not inside a longer path (MAIN.a does not match MAIN.ab or MAIN.a.b) and not in a comment. An occurrence on the right
        of an output assignment (=>) is returned in unusable (hits[].output = $true): the editor shows a scalar there (PR #355
        Verify r3 2026-12-11, MAIN line 1, STRING) cut after MonitoringStringLength characters, so Resolve-TcOnlineEvidence
        counts it only when that length is known and the value is not longer. hits[].prefix = the line up to the end of the
        expression (comments blanked, same columns), for the horizontal position (Measure-TcInlineBoxRightEdge).
        The formal parameter name of a call is not the variable: in _Probe(sShort => sShort) or fb(sIn := sIn) the name
        before => / := is the FB's own output / input (the editor shows the FB member there, PR #355 Verify r10
        2026-12-11), so an occurrence right after ( or , and followed by => or := is skipped.
        A struct / FB value never shows inline; the caller checks that with the type of the value.
    .PARAMETER Text
        Implementation text.
    .PARAMETER Expression
        Expression to find, e.g. GVL_Module.Chamber_Control[1].HeartbeatIndex.
    #>
    [CmdletBinding()]
    param([string]$Text, [string]$Expression)
    $usable = @(); $unusable = @(); $all = @()
    if ([string]::IsNullOrEmpty($Text) -or [string]::IsNullOrEmpty($Expression)) { return [PSCustomObject]@{ usable = $usable; unusable = $unusable; hits = $all } }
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
            $rest = $lines[$i].Substring($m.Index + $m.Length)
            # formal parameter of a call: "(name =>" / ", name :=" (=> appears only in calls)
            if ($rest -match '^\s*=>' -or ($rest -match '^\s*:=' -and $argStart -ge 0 -and $before[$argStart] -ne ';' -and $arg -match '^\s*$')) { continue }
            $isOut = ($arg -match '=>')
            if ($isOut) { $unusable += ($i + 1) } else { $usable += ($i + 1) }
            $all += [PSCustomObject]@{ line = ($i + 1); output = $isOut; prefix = $lines[$i].Substring(0, $m.Index + $m.Length) }
        }
    }
    [PSCustomObject]@{ usable = @($usable | Select-Object -Unique); unusable = @($unusable | Select-Object -Unique); hits = $all }
}

function ConvertTo-TcInlineValueText {
    <#
    .SYNOPSIS
        #340: the text the PLC editor shows inline for a value read with Read-TcVariable, for the length check against
        MonitoringStringLength; $null when it cannot be compared with the value read: REAL / LREAL (rounded to
        MonitoringFloatPrecision digits), an enumeration (the editor shows the name, Read-TcVariable reads the number and
        its name separately), a structure / array or an error entry.
    #>
    param([object]$Entry)
    if ($null -eq $Entry -or $null -ne $Entry.PSObject.Properties['error']) { return $null }
    if ($null -ne $Entry.PSObject.Properties['name']) { return $null }
    $type = if ($null -ne $Entry.PSObject.Properties['type']) { [string]$Entry.type } else { '' }
    $v = $Entry.value
    if ($type -match '^\s*L?REAL\s*$' -or $v -is [double] -or $v -is [single] -or $v -is [decimal]) { return $null }
    if ($null -eq $v) { return $null }
    if ($v -is [bool]) { return $(if ($v) { 'TRUE' } else { 'FALSE' }) }
    if ($v -is [string]) { return $v }
    if ($v -is [System.ValueType]) { return ([System.IFormattable]$v).ToString($null, [System.Globalization.CultureInfo]::InvariantCulture) }
    $null
}

# #340 geometry of the PLC text editor in a captured IDE window, to decide without reading pixels whether an inline value
# is inside the picture. Measured on PR #355 Verify r8 and r10 (2026-12-11, G16, TcXaeShell 4026.22, 2578 x 1038 window,
# editor zoom 100 %; r8\pou-probe.png at MonitoringStringLength 255, r10\p5-sShort.png at 80). All x are window pixels
# (the PNG is the window).
#   - implementation text starts at x 524 with the Solution Explorer docked on the left (r10: editor pane from x 448, text
#     76 px into it). r8 had the Solution Explorer collapsed to a tab and the text at x 127: a narrower left side only
#     moves boxes left, so 524 over-estimates there (safe); a wider docked window on the left is not detected.
#   - code font 9.0 px per character (r10: _Probe(sShort, 13 characters, x 524..641)
#   - a STRING inline box is MonitoringStringLength characters wide whatever the value: 673 px at 80 (r10, frame included),
#     about 2070 px at 255 (r8) -> 7.98 px per character + 35 px. Numbers had a 96 px box. An identifier whose type TcAuto
#     does not know is counted as a STRING box (wider = safer).
#     Check, r10 line 1 _Probe(sShort => sShort at 80: estimate 524 + 9.0 x 23 + 2 x 673.4 = 2078, measured 2075.
#   - 60 px at the right edge are not usable (r10: editor pane ends at window width - 18, declaration scroll bar 21 px)
#     r11 (Solution Explorer collapsed, text at x 127): aS[1] box right edge 1667, the same formula from x 127 gives 1672.
#   - the declaration table Value column (x 1870..1928, about 58 px, the default layout; its width is kept in the
#     solution's .suo and TcAuto does not know when the user changed it) shows a STRING whole up to 7 characters with
#     its quotes ('ABCDE' whole, 'ABCDEF' shown as 'ABCD...) and a number up to 6 digits (123456 whole, 1234567 shown as
#     1234...): counted, not derived from the column width, because the table font is proportional (PR #355 Verify r11,
#     PRG_DeclWidth sA..sE 'AB'..'ABCDEF', PRG_DeclWidthN 12345..1234567). Wide letters (W, M) may need fewer.
#     Any other value (TRUE / FALSE, a negative number) uses the number limit.
$script:TcEditorTextLeftPx = 524
$script:TcEditorCharPx = 9.0
$script:TcInlineStringBoxCharPx = 7.983
$script:TcInlineBoxFramePx = 35
$script:TcEditorRightMarginPx = 60
$script:TcDeclarationStringMaxChars = 7
$script:TcDeclarationNumberMaxChars = 6
# the editor's default when TcAuto did not set MonitoringStringLength (IECTextEditor.plugin.dll 3.5.21.30, PR #355 Verify r3)
$script:TcMonitoringStringLengthEditorDefault = 10
# ST words that are not variables (no inline box)
$script:TcStKeywords = @('IF', 'THEN', 'ELSE', 'ELSIF', 'END_IF', 'CASE', 'OF', 'END_CASE', 'FOR', 'TO', 'BY', 'DO', 'END_FOR', 'WHILE',
    'END_WHILE', 'REPEAT', 'UNTIL', 'END_REPEAT', 'AND', 'OR', 'XOR', 'NOT', 'MOD', 'TRUE', 'FALSE', 'RETURN', 'EXIT', 'CONTINUE', 'AND_THEN', 'OR_ELSE', 'THIS', 'SUPER')

function Measure-TcInlineBoxRightEdge {
    <#
    .SYNOPSIS
        #340: estimated x (window pixels) of the right edge of the inline value box of the last expression in -Prefix (the
        line up to the end of that expression). Every variable reference in the prefix is counted with a STRING box of
        -MonitoringLength characters (a call target such as fb( and typed literals such as T#1s get none), tabs are 4 columns.
        Over-estimates on purpose: a box that might be cut by the window edge does not count.
    #>
    param([string]$Prefix, [int]$MonitoringLength)
    $expanded = $Prefix.Replace("`t", '    ')
    $boxPx = $script:TcInlineStringBoxCharPx * [Math]::Max($MonitoringLength, 1) + $script:TcInlineBoxFramePx
    $boxes = 0
    $re = [regex]'(?<![\w#])[A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*|\s*\[[^\]]*\])*'
    foreach ($m in $re.Matches($expanded)) {
        $after = $expanded.Substring($m.Index + $m.Length)
        if ($after -match '^\s*\(' -or $after -match '^#') { continue }
        if ($script:TcStKeywords -contains $m.Value.ToUpperInvariant()) { continue }
        $boxes++
    }
    [Math]::Ceiling($script:TcEditorTextLeftPx + $script:TcEditorCharPx * $expanded.Length + $boxPx * $boxes)
}

function Resolve-TcOnlineEvidence {
    <#
    .SYNOPSIS
        #340: for each path, the file whose online view shows its value, or why none does. Returns one entry per path:
        @{ path; file; kind (gvl-top-level | pou-declaration | pou-line | pou-output-line | $null); line; inView; reason }.
    .DESCRIPTION
        A value that is a structure / FB / array (not a scalar) never shows in a view (collapsed row, no inline value): reason not-a-scalar.
        A first-level variable of a GVL / POU (exactly two segments, no index) shows in the declaration table of that file,
        but its Value column is narrow (PR #355 Verify r8: a 30-character STRING showed as 'ABCD...): it counts only when the
        text shown has at most 7 characters for a STRING (quotes included) or 6 for anything else; else the
        implementation lines are searched as for a deeper path and, without one, reason declaration-value-cut.
        Anything deeper (array element, structure member) is collapsed in the GVL table, so it counts only where a POU
        implementation writes the expression (Find-TcExpressionLine) on a line the freshly opened editor shows
        (Get-TcVisibleImplementationLines): first the POU named by the first segment (with the path relative to it), then
        every other .TcPOU of the project (sorted by path) with the full path. -PouFile restricts the search to that file.
        An inline value counts only when it is whole: not longer than MonitoringStringLength (-MonitoringLength, else the
        editor default 10 for a := line; a => line needs the known length) and its box inside the window
        (Measure-TcInlineBoxRightEdge <= -WindowWidth - 60). := line -> kind pou-line, else reason line-value-cut /
        line-off-screen; => line -> kind pou-output-line (valueLength, monitoringStringLength), else output-not-adjusted /
        output-truncated / output-not-comparable / output-off-screen / output-line-not-visible.
        A first-level variable found on a line instead of its declaration table carries fallbackFrom = the
        declaration-value-cut reason (PR #355 Verify r10: the report showed only pou-line). A line entry carries
        estimatedValueRightPx (window x of the right edge of its inline box, Measure-TcInlineBoxRightEdge) when -WindowWidth is given.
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
    .PARAMETER OutputText
        #340: hashtable path -> the text the editor shows for the value (ConvertTo-TcInlineValueText; $null = not comparable,
        e.g. REAL / LREAL, which the editor rounds to MonitoringFloatPrecision digits). A path without an entry is not checked for length.
    .PARAMETER MonitoringLength
        #340: MonitoringStringLength of the IDE (0 = not known: TcAuto did not set it for this IDE).
    .PARAMETER MonitoringReason
        Why MonitoringLength is 0 (goes into reason output-not-adjusted).
    .PARAMETER QuotedText
        #340: hashtable path -> $true for a STRING / WSTRING value (the declaration table shows it in quotes).
    .PARAMETER WindowWidth
        Width of the captured window in pixels (0 = no horizontal check).
    #>
    [CmdletBinding()]
    param([string]$PlcProjectFile, [string[]]$Path, [hashtable]$Scalar, [int]$VisibleLines, [string]$PouFile,
        [hashtable]$OutputText = @{}, [int]$MonitoringLength = 0, [string]$MonitoringReason = '', [hashtable]$QuotedText = @{}, [int]$WindowWidth = 0)
    $idx = Get-TcPlcSourceIndex -PlcProjectFile $PlcProjectFile
    $implCache = @{}
    $impl = { param($f) if (-not $implCache.ContainsKey($f)) { $implCache[$f] = Get-TcPouImplementationText -File $f }; $implCache[$f] }
    $lineLimit = if ($MonitoringLength -gt 0) { $MonitoringLength } else { $script:TcMonitoringStringLengthEditorDefault }
    $usableRight = $WindowWidth - $script:TcEditorRightMarginPx
    foreach ($p in $Path) {
        $p = [string]$p
        $first = ($p.Split('.')[0] -replace '\[.*$', '').Trim()
        $firstLevel = ($p.Split('.').Count -eq 2 -and $p -notmatch '\[')
        $entry = [ordered]@{ path = $p; file = $null; kind = $null; line = $null; inView = $false; reason = $null }
        if (-not ($Scalar.ContainsKey($p) -and $Scalar[$p])) {
            $entry.reason = 'not-a-scalar: a structure / FB / array value has no inline value and is collapsed in the declaration table'
            [PSCustomObject]$entry; continue
        }
        $hasText = $OutputText.ContainsKey($p)
        $text = if ($hasText) { $OutputText[$p] } else { $null }
        $own = $idx.byName[$first.ToUpperInvariant()]
        if (-not [string]::IsNullOrEmpty($PouFile)) {
            $own = if ([System.IO.Path]::GetFileNameWithoutExtension($PouFile) -ieq $first) { $PouFile } else { $null }
        }
        $declReason = $null
        if ($firstLevel -and $null -ne $own) {
            $declKind = $(if ([System.IO.Path]::GetExtension($own) -ieq '.TcGVL') { 'gvl-top-level' } else { 'pou-declaration' })
            # #340 PR #355 Verify r11: the Value column shows a STRING (quotes included) up to 7 characters, a number up to 6
            $quoted = $QuotedText.ContainsKey($p)
            $declMax = if ($quoted) { $script:TcDeclarationStringMaxChars } else { $script:TcDeclarationNumberMaxChars }
            $shown = if ($null -eq $text) { $null } elseif ($quoted) { "'$text'" } else { [string]$text }
            if (-not $hasText -or ($null -ne $shown -and $shown.Length -le $declMax)) {
                $entry.file = $own; $entry.kind = $declKind; $entry.inView = $true
                if ($null -ne $shown) { $entry['valueLength'] = $shown.Length }
                [PSCustomObject]$entry; continue
            }
            $declReason = if ($null -eq $shown) { "declaration-value-cut: the $declKind Value column of $([System.IO.Path]::GetFileName($own)) shows about $declMax characters and this value cannot be compared with the value read (REAL / LREAL / enumeration)" }
            else { "declaration-value-cut: the value is shown as $($shown.Length) characters, the $declKind Value column of $([System.IO.Path]::GetFileName($own)) shows $declMax$(if ($quoted) { ' with the quotes' })" }
        }
        # candidates: (file, expression) in order
        $cands = @()
        if ($null -ne $own -and [System.IO.Path]::GetExtension($own) -ieq '.TcPOU') { $cands += , @($own, $p.Substring($first.Length + 1)) }
        $others = if (-not [string]::IsNullOrEmpty($PouFile)) { @($PouFile) } else { @($idx.pous) }
        foreach ($f in $others) { if ($f -ne $own) { $cands += , @($f, $p) } }
        $bestHidden = $null; $outputHidden = $null; $lineReason = $null; $outputReason = $null; $outputOk = $null
        foreach ($c in $cands) {
            $hits = Find-TcExpressionLine -Text (& $impl $c[0]) -Expression $c[1]
            foreach ($h in @($hits.hits)) {
                $fname = [System.IO.Path]::GetFileName($c[0])
                if ($h.line -gt $VisibleLines) {
                    if ($h.output) { if ($null -eq $outputHidden) { $outputHidden = @($fname, $h.line) } }
                    elseif ($null -eq $bestHidden) { $bestHidden = @($fname, $h.line) }
                    continue
                }
                if (-not $h.output) {
                    # := line: the inline value is cut after MonitoringStringLength characters too (editor default 10 when unknown)
                    $why = $null
                    if ($null -ne $text -and ([string]$text).Length -gt $lineLimit) {
                        $why = "line-value-cut: $fname line $($h.line) writes it, but the value has $(([string]$text).Length) characters and the editor shows the first $lineLimit (MonitoringStringLength$(if ($MonitoringLength -le 0) { ', editor default; TcAuto did not set it for this IDE' }))"
                    }
                    elseif ($WindowWidth -gt 0) {
                        $edge = Measure-TcInlineBoxRightEdge -Prefix $h.prefix -MonitoringLength $lineLimit
                        if ($edge -gt $usableRight) { $why = "line-off-screen: $fname line $($h.line) writes it, but its inline value box ends at about x $edge, the window shows up to $usableRight (estimate, PR #355: to be measured)" }
                    }
                    if ($null -eq $why) {
                        $entry.file = $c[0]; $entry.kind = 'pou-line'; $entry.line = [int]$h.line; $entry.inView = $true
                        if ($WindowWidth -gt 0) { $entry['estimatedValueRightPx'] = [int]$edge }
                        if ($null -ne $declReason) { $entry['fallbackFrom'] = $declReason }
                        break
                    }
                    if ($null -eq $lineReason) { $lineReason = $why }
                    continue
                }
                # => line (#340): whole only when TcAuto knows MonitoringStringLength of this IDE and the value is not longer
                if ($null -ne $outputOk) { continue }
                $where = "$fname line $($h.line) has it on the right of =>"
                $why = $null
                if ($MonitoringLength -le 0) { $why = "output-not-adjusted: $where, where the editor cuts the inline value after MonitoringStringLength characters, and TcAuto does not know that length for this IDE ($MonitoringReason)" }
                elseif ($null -eq $text) { $why = "output-not-comparable: $where, but the editor rounds this type (REAL / LREAL: MonitoringFloatPrecision) or shows a name (enumeration), so the inline value cannot be the value read" }
                elseif (([string]$text).Length -gt $MonitoringLength) { $why = "output-truncated: $where; the value has $(([string]$text).Length) characters, the editor shows the first $MonitoringLength (MonitoringStringLength)" }
                elseif ($WindowWidth -gt 0) {
                    $edge = Measure-TcInlineBoxRightEdge -Prefix $h.prefix -MonitoringLength $MonitoringLength
                    if ($edge -gt $usableRight) { $why = "output-off-screen: $where, but its inline value box ends at about x $edge, the window shows up to $usableRight (a STRING box is MonitoringStringLength characters wide; estimate, PR #355: to be measured)" }
                }
                if ($null -eq $why) { $outputOk = @($c[0], [int]$h.line, ([string]$text).Length, $(if ($WindowWidth -gt 0) { [int]$edge } else { $null })) }
                elseif ($null -eq $outputReason) { $outputReason = $why }
            }
            if ($entry.inView) { break }
        }
        if (-not $entry.inView -and $null -ne $outputOk) {
            $entry.file = $outputOk[0]; $entry.kind = 'pou-output-line'; $entry.line = $outputOk[1]; $entry.inView = $true
            $entry['valueLength'] = $outputOk[2]; $entry['monitoringStringLength'] = $MonitoringLength
            if ($null -ne $outputOk[3]) { $entry['estimatedValueRightPx'] = $outputOk[3] }
            if ($null -ne $declReason) { $entry['fallbackFrom'] = $declReason }
        }
        if (-not $entry.inView) {
            $other = if ($null -ne $lineReason) { $lineReason }
            elseif ($null -ne $bestHidden) { "line-not-visible: $($bestHidden[0]) writes it on implementation line $($bestHidden[1]), a freshly opened editor shows lines 1..$VisibleLines" }
            elseif ($null -ne $outputReason) { $outputReason }
            elseif ($null -ne $outputHidden) { "output-line-not-visible: $($outputHidden[0]) has it on the right of => on implementation line $($outputHidden[1]), a freshly opened editor shows lines 1..$VisibleLines" }
            else { $null }
            $entry.reason = if ($null -ne $declReason) { if ($null -ne $other) { "$declReason; implementation: $other" } else { "$declReason; no implementation line writes it" } }
            elseif ($null -ne $other) { $other }
            elseif ($firstLevel) { "no-source-file: no .TcPOU / .TcGVL named $first below the PLC project" }
            else { 'not-written-in-a-pou: no POU implementation writes this exact expression (a fixed index must match literally), and the GVL table shows it collapsed' }
        }
        [PSCustomObject]$entry
    }
}
