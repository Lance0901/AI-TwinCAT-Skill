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
    if ($View -eq 'Watch') { return @("Debug.Watch.Watch$WatchIndex", "Debug.Watch$WatchIndex") }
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
