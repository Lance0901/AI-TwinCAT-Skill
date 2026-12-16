# UI Automation scan that runs INSIDE a separate runspace (see Find-TcIdeModalDialog and
# the watchdog in Invoke-TcComRetry). It must be self-contained: no module functions,
# no $script: state. Arguments: target process id, main window handle (0 = unknown),
# max text length. Emits one PSCustomObject @{ Title; Text; ClassName; IsModal; Hwnd; Buttons }
# for the first dialog found, or nothing. Buttons (added 2026-10-20, additive) lists the
# Win32 'Button' child windows of a #32770 dialog as @{ Id = <control id>; Name = <caption> }
# (empty for any other window): the control id (IDOK 1, IDCANCEL 2, IDYES 6, IDNO 7 ...) is
# what Close-TcMessageBox clicks; the caption is localized (zh-TW XAE: '&Y' style captions).
# The VS2022 WPF message box (AutomationId 'Microsoft.VisualStudio.MessageBox', checked before
# every other heuristic) is reported with ClassName 'Microsoft.VisualStudio.MessageBox', Text =
# its 'Text' element, Buttons = @{ Id = 0; Name; AutomationId } (no Win32 control ids).
#
# Heuristics (a modal dialog blocks every DTE call, so this must be cheap and safe):
#   - only top-level windows of the IDE process (TreeScope Children + ProcessIdProperty)
#   - the main window is excluded by handle when known, otherwise by title
#     ("<solution> - TcXaeShell", "<solution> - Microsoft Visual Studio", with an
#     optional " (Administrator)" suffix)
#   - windows reporting WindowPattern.IsModal win; otherwise a Win32 dialog (#32770)
#     or a title matching the known dialogs (Assertion Failed, account settings,
#     fatal error, license security code) is accepted; floating tool windows are not.
#   - a dialog OWNED by the main window (MessageBox(owner, ...), Help.About) is a UIA child
#     of the main window, not of the desktop: when nothing was found at top level, the main
#     window's direct Window children are checked. IsModal / #32770 children always count;
#     a known title or any other owned window only while the main window is blocked
#     (IsEnabled false, or WindowInteractionState BlockedByModalWindow - the WPF XAE main
#     window stays IsEnabled while modal).
#   - the title is the Win32 caption (GetWindowText) when it differs from the UIA Name (a
#     WPF window's Name can be its content text), cut at 200 chars.
#   - the dialog text is read from Text descendants; when there are none (Win11 message
#     boxes expose the body as Pane/Static and the buttons as Pane/Button) it falls back
#     to Pane / Edit / Document descendants, skipping buttons and the title.
# mcp-server/bridge/modal-probe.ps1 dot-sources this file and runs this same scriptblock
# (-ScanScript), so its parameter list and output shape are a contract.
#
# PrepareOnly (4th argument, default $false, #42): only load the UIA assemblies and compile the
# P/Invoke types, then return without touching any window. Find-TcIdeModalDialog runs this step
# before the timed scan so the cold-start cost does not eat the -TimeoutSec budget: Add-Type
# -MemberDefinition / -TypeDefinition runs the C# compiler (csc.exe, a separate process), which
# was the bulk of the first scan (measured 2026-11-04, Windows 11, Windows PowerShell 5.1, idle:
# first scan 573-643 ms, second 24-34 ms, one Add-Type ~150 ms; under CPU load the issue #42
# measurement 2026-10-28 saw 4-6.7 s for the first scan and 0.1-1.2 s for the second). All
# missing types are compiled in ONE Add-Type (one compiler run) instead of up to three.
$script:TcUiaDialogScan = {
    param([int]$TargetPid, [long]$MainHwnd, [int]$MaxText, [bool]$PrepareOnly = $false, [bool]$Strict = $false)

    Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
    Add-Type -AssemblyName UIAutomationTypes -ErrorAction Stop

    # #234: is this top-level window the IDE main window by its UIA AutomationId? The VS2022 main window
    # carries 'VisualStudioMainWindow' (measured 2026-10-21, see the message box notes below); so do the
    # 32-bit (TcXaeShell.DTE.15.0) and 64-bit (TcXaeShell.DTE.17.0) XAE Shell main windows, IsModal = False
    # (measured 2026-11-13, empty shells, read-only UIA; docs/troubleshooting.md "IDE_QUIT_FAILED"). A stale non-zero $MainHwnd (cached handle that is no
    # longer the main window) switches the title rule of the window loop off, and the main window's
    # caption '<solution> - Microsoft Visual Studio' then matched $knownDialogPattern: reported as kind
    # unknown, which blocked ConnectIde / BuildProject / DisconnectIde -Quit (measured 2026-11-13, VS2022
    # 4026, stale handle). Main window only when ALL of these were read: the id equals
    # 'VisualStudioMainWindow', the class is not #32770, and WindowPattern.IsModal was read and is false.
    # [inference] no dialog with this id has been seen; a modal one is still reported. Trade-off (PR #278
    # review N2): when the id or IsModal cannot be read (exception, no WindowPattern) the window is NOT
    # excluded here and goes through the old checks (handle / title rule, then IsModal / known-dialog
    # pattern), so this rule never hides more than master did. ModalRead / IsModal hand a successful
    # IsModal read on to the caller so it is not read twice. Measured 2026-11-13 (WPF fixture, unit test
    # modal-scan-incomplete M6): a WPF window opened with ShowDialog() and NO owner reads IsModal = false
    # through UIA, so this rule cannot tell such a window apart from the main window if it carried the id
    # (same residual risk as an owned non-modal WPF dialog, PR #278 review N1).
    function Test-TcScanVsMainWindow {
        param([object]$Cur, [object]$Element, [string]$ClassName)
        $r = @{ IsMain = $false; ModalRead = $false; IsModal = $false }
        $id = $null
        try { $id = [string]$Cur.AutomationId } catch { return $r }
        if ($id -ne 'VisualStudioMainWindow' -or $ClassName -eq '#32770') { return $r }
        try {
            $wp = $null
            if ($Element.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$wp) -and $null -ne $wp) {
                # A property getter that fails can come back as $null instead of throwing: only a real
                # [bool] counts as read
                $raw = $wp.Current.IsModal
                if ($raw -is [bool]) { $r.IsModal = $raw; $r.ModalRead = $true }
            }
        }
        catch { $r.ModalRead = $false; $r.IsModal = $false }
        if ($r.ModalRead -and -not $r.IsModal) { $r.IsMain = $true }
        return $r
    }

    # P/Invoke types (TcAutomation.*), AppDomain-wide: compiled once per process, every missing one
    # in a single Add-Type. Close-TcMessageBox and the Error List scan use UiaScanWindows too.
    $tcTypeSource = [ordered]@{
        UiaScanWindows      = @'
public class UiaScanWindows {
    public delegate bool EnumProc(System.IntPtr hWnd, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumProc callback, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint processId);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool IsWindowVisible(System.IntPtr hWnd);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern System.IntPtr GetWindow(System.IntPtr hWnd, uint cmd);
    public static System.Collections.Generic.List<System.IntPtr> TopLevelOf(uint targetPid) {
        var list = new System.Collections.Generic.List<System.IntPtr>();
        EnumWindows(delegate (System.IntPtr h, System.IntPtr l) {
            uint p;
            GetWindowThreadProcessId(h, out p);
            if (p != targetPid || !IsWindowVisible(h)) { return true; }
            System.IntPtr owner = GetWindow(h, 4);  // GW_OWNER
            if (owner == System.IntPtr.Zero || !IsWindowVisible(owner)) { list.Add(h); }
            return true;
        }, System.IntPtr.Zero);
        return list;
    }
}
'@
        # #321 review r2 (B1): the same list as UiaScanWindows.TopLevelOf, plus whether EnumWindows completed
        # (the strict scan treats an incomplete enumeration as unknown). A separate type: UiaScanWindows may
        # already be compiled in this process from an older module version.
        UiaScanWindowsChecked = @'
public class UiaScanWindowsChecked {
    public delegate bool EnumProc(System.IntPtr hWnd, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
    public static extern bool EnumWindows(EnumProc callback, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint processId);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool IsWindowVisible(System.IntPtr hWnd);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern System.IntPtr GetWindow(System.IntPtr hWnd, uint cmd);
    public static System.Collections.Generic.List<System.IntPtr> TopLevelOf(uint targetPid, out bool completed) {
        var list = new System.Collections.Generic.List<System.IntPtr>();
        bool ok = false;
        try {
            ok = EnumWindows(delegate (System.IntPtr h, System.IntPtr l) {
                uint p;
                GetWindowThreadProcessId(h, out p);
                if (p != targetPid || !IsWindowVisible(h)) { return true; }
                System.IntPtr owner = GetWindow(h, 4);  // GW_OWNER
                if (owner == System.IntPtr.Zero || !IsWindowVisible(owner)) { list.Add(h); }
                return true;
            }, System.IntPtr.Zero);
        }
        catch { ok = false; }
        completed = ok;
        return list;
    }
}
'@
        UiaScanPidWindows   = @'
public class UiaScanPidWindows {
    public delegate bool EnumProc(System.IntPtr hWnd, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumProc callback, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint processId);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern bool IsWindowVisible(System.IntPtr hWnd);
    // Every visible top-level window of the pid, owned ones included (popups, drop-downs).
    public static System.Collections.Generic.List<System.IntPtr> VisibleOf(uint targetPid) {
        var list = new System.Collections.Generic.List<System.IntPtr>();
        EnumWindows(delegate (System.IntPtr h, System.IntPtr l) {
            uint p;
            GetWindowThreadProcessId(h, out p);
            if (p == targetPid && IsWindowVisible(h)) { list.Add(h); }
            return true;
        }, System.IntPtr.Zero);
        return list;
    }
}
'@
        UiaScanNative       = @'
public class UiaScanNative {
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
    public static extern int GetWindowText(System.IntPtr hWnd, System.Text.StringBuilder text, int maxCount);
}
'@
        UiaScanButtonNative = @'
public class UiaScanButtonNative {
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
    public static extern int GetWindowText(System.IntPtr hWnd, System.Text.StringBuilder text, int maxCount);
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
    public static extern int GetClassName(System.IntPtr hWnd, System.Text.StringBuilder text, int maxCount);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern System.IntPtr GetWindow(System.IntPtr hWnd, uint cmd);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    public static extern int GetDlgCtrlID(System.IntPtr hWnd);
}
'@
    }
    $tcMissing = @($tcTypeSource.Keys | Where-Object { -not ([System.Management.Automation.PSTypeName]"TcAutomation.$_").Type })
    if ($tcMissing.Count -gt 0) {
        $tcSrc = "namespace TcAutomation {`r`n" + (($tcMissing | ForEach-Object { $tcTypeSource[$_] }) -join "`r`n") + "`r`n}"
        Add-Type -TypeDefinition $tcSrc -ErrorAction Stop
    }
    if ($PrepareOnly) {
        # UIA client start-up: the desktop root element only (no FindAll: that one walks every
        # top-level window of every process, see below).
        try { $null = [System.Windows.Automation.AutomationElement]::RootElement.Current.ControlType } catch { }
        return
    }

    $ae = [System.Windows.Automation.AutomationElement]
    # #321 review B1: $Strict (5th argument, default $false) - every UIA read below that fails and would make
    # the scan skip a window or a search is a gap; with gaps and no dialog found the strict scan returns the
    # marker @{ ScanIncomplete = $true; Message } instead of nothing ("no dialog"), and a modal / #32770
    # window without a title is reported with a fallback title instead of being skipped. Without $Strict the
    # scan behaves as before (the watchdog, the modal probe and the other gates keep their contract).
    # 'TcUiaScanTestFault' (AppDomain data, unit tests only: tests/Unit/modal-scan-incomplete.ps1 S5) injects
    # a failed window read ('window-read') or a failed owned-window search ('owned').
    $tcGaps = New-Object System.Collections.ArrayList
    $tcFault = ''
    try { $tcFault = [string][System.AppDomain]::CurrentDomain.GetData('TcUiaScanTestFault') } catch { $tcFault = '' }
    function Add-TcScanGap([string]$What) { if ($Strict) { $null = $tcGaps.Add($What) } }
    # Top-level windows of the pid: EnumWindows + GetWindowThreadProcessId (no window messages),
    # then AutomationElement.FromHandle per window. RootElement.FindAll(Children, ProcessId)
    # queries every top-level window on the desktop and stalls when a window of ANY other
    # process does not answer: measured 2026-10-25 (Windows 11, fixtures/host-window.ps1 while
    # npm test ran): FindAll 25-50 ms with stalls of ~3000 ms every few seconds, EnumWindows +
    # FromHandle 1-17 ms throughout (#24). Invisible windows, and windows owned by a visible
    # window, are skipped as on the UIA desktop level (UIA lists those under their owner; measured, not documented: the MessageBox(owner) of fixtures/host-window.ps1 is a UIA child of its form, see mcp-server/bridge/modal-probe.ps1). A
    # window whose owner is hidden is kept: skipping every owned window lost the main windows
    # of fixtures/host-window.ps1 and host-window-wpf.ps1 (measured 2026-10-25).
    # No desktop-wide RootElement.FindAll is left in this scan (#42): the owned-dialog and VS2022
    # message-box searches below start at the IDE's own window elements.
    $windows = New-Object System.Collections.ArrayList
    # #321 review r2 (B1): the EnumWindows status and a $null FromHandle are gaps of the strict scan
    $enumOk = $true
    $topList = [TcAutomation.UiaScanWindowsChecked]::TopLevelOf([uint32]$TargetPid, [ref]$enumOk)
    if ($tcFault -eq 'enum') { $enumOk = $false }
    if (-not $enumOk) { Add-TcScanGap 'EnumWindows did not complete (enum): the window list of the IDE may be incomplete' }
    foreach ($wh in $topList) {
        try {
            $we = $null
            if ($tcFault -ne 'fromhandle') { $we = $ae::FromHandle($wh) }
            if ($null -ne $we) { $null = $windows.Add($we) }
            else { Add-TcScanGap ("FromHandle returned no element for top-level window 0x{0:X} (fromhandle)" -f [long]$wh) }
        }
        catch { Add-TcScanGap ("top-level window 0x{0:X} not readable: {1}" -f [long]$wh, $_.Exception.Message) }
    }
    if ($windows.Count -eq 0) {
        # strict: a live IDE without one readable top-level window - its main window was not seen, so nothing
        # (main window, owned dialogs) was looked at: unknown, not "no dialog" (review r2, measured on a hidden
        # powershell.exe: TopLevel = 0, process alive)
        if ($Strict) {
            Add-TcScanGap "no readable top-level window of pid $TargetPid (the IDE main window was not seen)"
            return [PSCustomObject]@{ ScanIncomplete = $true; Message = 'strict scan: ' + ($tcGaps -join '; ') }
        }
        return
    }

    # Win32 caption of a window (GetWindowText). The UIA Name of a WPF window can be its
    # content text instead of its title, so the caption is used where the title matters.
    # The P/Invoke type is compiled at the top of the scan (one Add-Type for all types).
    function Get-TcScanCaption([long]$h) {
        if ($h -le 0) { return '' }
        try {
            $csb = New-Object System.Text.StringBuilder 1024
            $null = [TcAutomation.UiaScanNative]::GetWindowText([IntPtr]$h, $csb, $csb.Capacity)
            return $csb.ToString().Trim()
        }
        catch { return '' }
    }

    # Win32 'Button' children of a #32770 dialog: @(@{ Id; Name }). Language independent by
    # design: the id is the dialog control id (GetDlgCtrlID), the name only informational.
    function Get-TcScanButtons([long]$h) {
        $list = New-Object System.Collections.ArrayList
        if ($h -le 0) { return ,$list }
        try {
            $native = [TcAutomation.UiaScanButtonNative]
            $child = $native::GetWindow([IntPtr]$h, 5)   # GW_CHILD
            $guard = 0
            while ($child -ne [IntPtr]::Zero -and $guard -lt 64) {
                $guard++
                $csb = New-Object System.Text.StringBuilder 256
                $null = $native::GetClassName($child, $csb, $csb.Capacity)
                if ($csb.ToString() -eq 'Button') {
                    $tsb = New-Object System.Text.StringBuilder 256
                    $null = $native::GetWindowText($child, $tsb, $tsb.Capacity)
                    $null = $list.Add(@{ Id = [int]$native::GetDlgCtrlID($child); Name = $tsb.ToString() })
                }
                $child = $native::GetWindow($child, 2)   # GW_HWNDNEXT
            }
        }
        catch { }
        return ,$list
    }

    $mainTitlePattern = '(^|\s-\s)(TcXaeShell|Microsoft Visual Studio)(\s+\(.+\))?$'
    # ASCII only (file has no BOM): localized titles are caught by IsModal / #32770.
    $knownDialogPattern = '(?i)Assertion Failed|Account Settings|fatal error|Security Code|License|Lizenz|TwinCAT XAE|Microsoft Visual Studio'

    # --- VS2022 WPF message box (checked FIRST) ---
    # Measured 2026-10-21 (XAE 4026.22 in VS2022 zh-TW, the "Active solution platform ...
    # differs from current target platform" box): ControlType.Window, ClassName 'Window',
    # AutomationId 'Microsoft.VisualStudio.MessageBox', Name 'Microsoft Visual Studio'. Found
    # under the IDE main window element (AutomationId 'VisualStudioMainWindow'), sometimes also
    # as a top-level window of the process. Children: Image 'Image', Edit (TextBox)
    # AutomationId 'Text' whose Name and Value are the full message, Button(s) AutomationId
    # 'OKButton' / 'YesButton' / 'NoButton' / 'CancelButton' with a Text child carrying the
    # localized caption. The generic branches below would only report the caption ('OK' in the
    # local language) as text and no buttons: the buttons have no Win32 control id, so they are
    # listed as @{ Id = 0; Name; AutomationId } (Close-TcMessageBox invokes them through UIA).
    $vsMbId = 'Microsoft.VisualStudio.MessageBox'
    $vsMbCond = New-Object System.Windows.Automation.PropertyCondition($ae::AutomationIdProperty, $vsMbId)
    $vsMb = $null
    foreach ($w in $windows) {
        try {
            if ([string]$w.Current.AutomationId -eq $vsMbId -and -not $w.Current.IsOffscreen) { $vsMb = $w; break }
        }
        catch { }
    }
    if ($null -eq $vsMb) {
        $vsMain = $null
        if ($MainHwnd -ne 0) {
            try {
                $vsMain = $ae::FromHandle([IntPtr]$MainHwnd)
                if ($null -ne $vsMain -and [int]$vsMain.Current.ProcessId -ne $TargetPid) { $vsMain = $null }
            }
            catch { $vsMain = $null }
        }
        if ($null -eq $vsMain) {
            foreach ($w in $windows) {
                try { if ([string]$w.Current.AutomationId -eq 'VisualStudioMainWindow') { $vsMain = $w; break } } catch { }
            }
        }
        if ($null -ne $vsMain) {
            try {
                # Cheap first: children and grandchildren of the main window.
                $vsMb = $vsMain.FindFirst([System.Windows.Automation.TreeScope]::Children, $vsMbCond)
                if ($null -eq $vsMb) {
                    foreach ($ch in $vsMain.FindAll([System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)) {
                        $vsMb = $ch.FindFirst([System.Windows.Automation.TreeScope]::Children, $vsMbCond)
                        if ($null -ne $vsMb) { break }
                    }
                }
                if ($null -eq $vsMb) {
                    # Full descendant search only while the main window looks blocked (a full
                    # search of the VS2022 tree is slow and this scan runs every 2 s).
                    $vsBlocked = $false
                    try {
                        if ($tcFault -eq 'blocked-read') { throw 'injected fault blocked-read (unit test)' }
                        $vsBlocked = -not [bool]$vsMain.Current.IsEnabled
                    }
                    catch { Add-TcScanGap "IsEnabled of the main window not readable (VS message box search not widened): $($_.Exception.Message)" }
                    if (-not $vsBlocked) {
                        try {
                            if ($tcFault -eq 'blocked-read') { throw 'injected fault blocked-read (unit test)' }
                            $vwp = $null
                            if ($vsMain.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$vwp) -and $null -ne $vwp) {
                                $vsBlocked = ($vwp.Current.WindowInteractionState -eq [System.Windows.Automation.WindowInteractionState]::BlockedByModalWindow)
                            }
                        }
                        catch { Add-TcScanGap "WindowInteractionState of the main window not readable (VS message box search not widened): $($_.Exception.Message)" }
                    }
                    if ($vsBlocked) { $vsMb = $vsMain.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $vsMbCond) }
                }
            }
            catch { $vsMb = $null; Add-TcScanGap "VS message box search under the main window failed: $($_.Exception.Message)" }
        }
    }
    if ($null -ne $vsMb) {
        $mbTitle = ''
        $mbHwnd = [long]0
        try { $mbTitle = [string]$vsMb.Current.Name } catch { }
        try { $mbHwnd = [long]$vsMb.Current.NativeWindowHandle } catch { $mbHwnd = 0 }
        if ([string]::IsNullOrWhiteSpace($mbTitle)) { $mbTitle = 'Microsoft Visual Studio' }
        if ($mbTitle.Length -gt 200) { $mbTitle = $mbTitle.Substring(0, 200) }
        $mbText = ''
        try {
            $txtEl = $vsMb.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                (New-Object System.Windows.Automation.PropertyCondition($ae::AutomationIdProperty, 'Text')))
            if ($null -ne $txtEl) {
                try { $mbText = [string]$txtEl.Current.Name } catch { $mbText = '' }
                if ([string]::IsNullOrWhiteSpace($mbText)) {
                    $vp = $null
                    if ($txtEl.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp) -and $null -ne $vp) { $mbText = [string]$vp.Current.Value }
                }
            }
        }
        catch { }
        if ($null -eq $mbText) { $mbText = '' }
        $mbText = $mbText.Trim()
        if ($mbText.Length -gt $MaxText) { $mbText = $mbText.Substring(0, $MaxText) }
        $mbButtons = New-Object System.Collections.ArrayList
        try {
            $mbBtnCond = New-Object System.Windows.Automation.PropertyCondition($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
            foreach ($b in $vsMb.FindAll([System.Windows.Automation.TreeScope]::Descendants, $mbBtnCond)) {
                $bn = ''
                $ba = ''
                try { $bn = [string]$b.Current.Name; $ba = [string]$b.Current.AutomationId } catch { continue }
                $null = $mbButtons.Add(@{ Id = 0; Name = $bn; AutomationId = $ba })
            }
        }
        catch { }
        # Shown with ShowDialog by VS: always modal (blocks every DTE call).
        return [PSCustomObject]@{
            Title     = $mbTitle
            Text      = $mbText
            ClassName = $vsMbId
            IsModal   = $true
            Hwnd      = $mbHwnd
            Buttons   = @($mbButtons)
        }
    }

    $modalHit = $null
    $fallbackHit = $null
    $mainEl = $null
    foreach ($w in $windows) {
        $cur = $null
        try {
            if ($tcFault -eq 'window-read') { throw 'injected fault window-read (unit test)' }
            $cur = $w.Current
        }
        catch { Add-TcScanGap "window-read: $($_.Exception.Message)"; continue }
        $name = [string]$cur.Name
        $className = [string]$cur.ClassName
        $hwnd = [long]$cur.NativeWindowHandle
        if ($cur.ControlType -ne [System.Windows.Automation.ControlType]::Window) { continue }
        if ([string]::IsNullOrWhiteSpace($name)) {
            if (-not $Strict) { continue }
            # strict: no UIA Name - the Win32 caption, else a fallback; it only becomes a hit when modal / #32770
            $name = Get-TcScanCaption $hwnd
            if ([string]::IsNullOrWhiteSpace($name)) { $name = ('(untitled window, class {0}, hwnd 0x{1:X})' -f $className, $hwnd) }
        }
        if ($MainHwnd -ne 0 -and $hwnd -eq $MainHwnd) { $mainEl = $w; continue }
        if ($MainHwnd -eq 0 -and $name -match $mainTitlePattern -and $className -ne '#32770') {
            if ($null -eq $mainEl) { $mainEl = $w }
            continue
        }

        # #234: a non-modal window with the UIA AutomationId 'VisualStudioMainWindow' is the IDE main
        # window, also when the cached $MainHwnd is stale (see Test-TcScanVsMainWindow).
        $idCheck = Test-TcScanVsMainWindow -Cur $cur -Element $w -ClassName $className
        if ($idCheck.IsMain) {
            if ($null -eq $mainEl) { $mainEl = $w }
            continue
        }
        if ($cur.IsOffscreen) { continue }

        $isModal = $false
        if ($idCheck.ModalRead) { $isModal = [bool]$idCheck.IsModal }
        else {
            try {
                $wp = $null
                if ($w.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$wp) -and $null -ne $wp) {
                    $isModal = [bool]$wp.Current.IsModal
                }
            }
            catch { Add-TcScanGap "IsModal of '$name' not readable: $($_.Exception.Message)" }
        }

        $hit = [PSCustomObject]@{ Element = $w; Title = $name; ClassName = $className; IsModal = $isModal; Hwnd = $hwnd }
        if ($isModal) { $modalHit = $hit; break }
        if ($null -eq $fallbackHit -and ($className -eq '#32770' -or $name -match $knownDialogPattern)) { $fallbackHit = $hit }
    }

    $chosen = $modalHit
    if ($null -eq $chosen) { $chosen = $fallbackHit }

    if ($null -eq $mainEl -and $MainHwnd -eq 0) {
        # No main window by UIA Name: a WPF main window may expose its content text as Name,
        # so try the Win32 caption against the main-title pattern.
        foreach ($w in $windows) {
            $cur = $null
            try { $cur = $w.Current } catch { continue }
            if ($cur.ControlType -ne [System.Windows.Automation.ControlType]::Window -or [string]$cur.ClassName -eq '#32770') { continue }
            if ((Get-TcScanCaption ([long]$cur.NativeWindowHandle)) -match $mainTitlePattern) { $mainEl = $w; break }
        }
    }

    if ($null -eq $chosen) {
        # Owned dialog: UIA puts a window OWNED by the main window (MessageBox(owner, ...), VS
        # Help.About, Tools.Options) under the main window, not under the desktop, so the loop
        # above never sees it. An owned child that is IsModal or a #32770 always counts.
        # Whether the owner looks blocked depends on the framework: a WinForms owner reports
        # IsEnabled = false; the WPF XAE main window keeps IsEnabled = true (UIA shows the WPF
        # property, not the Win32 EnableWindow state) and reports
        # WindowPattern.WindowInteractionState = BlockedByModalWindow (Help.About on a real
        # XAE); a plain WPF owner behind ShowDialog() even stays Running. So "blocked" only
        # widens the match (known title, else any owned window); floating tool windows are
        # owned too and must not be reported while the owner is free.
        if ($null -eq $mainEl -and $MainHwnd -ne 0) {
            try {
                $mainEl = $ae::FromHandle([IntPtr]$MainHwnd)
                if ($null -ne $mainEl -and [int]$mainEl.Current.ProcessId -ne $TargetPid) { $mainEl = $null }
            }
            catch { $mainEl = $null }
        }
        if ($null -ne $mainEl) {
            $mainBlocked = $false
            try {
                if ($tcFault -eq 'blocked-read') { throw 'injected fault blocked-read (unit test)' }
                $mainBlocked = -not [bool]$mainEl.Current.IsEnabled
            }
            catch { $mainBlocked = $false; Add-TcScanGap "IsEnabled of the main window not readable (owned-dialog match not widened): $($_.Exception.Message)" }
            if (-not $mainBlocked) {
                try {
                    if ($tcFault -eq 'blocked-read') { throw 'injected fault blocked-read (unit test)' }
                    $mwp = $null
                    if ($mainEl.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$mwp) -and $null -ne $mwp) {
                        $mainBlocked = ($mwp.Current.WindowInteractionState -eq [System.Windows.Automation.WindowInteractionState]::BlockedByModalWindow)
                    }
                }
                catch { Add-TcScanGap "WindowInteractionState of the main window not readable (owned-dialog match not widened): $($_.Exception.Message)" }
            }
            try {
                if ($tcFault -eq 'owned') { throw 'injected fault owned (unit test)' }
                $winCond = New-Object System.Windows.Automation.PropertyCondition($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Window)
                $ownedAny = $null
                foreach ($w in $mainEl.FindAll([System.Windows.Automation.TreeScope]::Children, $winCond)) {
                    $cur = $null
                    try { $cur = $w.Current } catch { Add-TcScanGap "owned window not readable: $($_.Exception.Message)"; continue }
                    $name = [string]$cur.Name
                    $className = [string]$cur.ClassName
                    # non-strict: an untitled window is skipped before IsOffscreen is read, as before (review r2 N2)
                    if ([string]::IsNullOrWhiteSpace($name) -and -not $Strict) { continue }
                    if ($cur.IsOffscreen) { continue }
                    if ([string]::IsNullOrWhiteSpace($name)) {
                        $name = Get-TcScanCaption ([long]$cur.NativeWindowHandle)
                        if ([string]::IsNullOrWhiteSpace($name)) { $name = ('(untitled window, class {0}, hwnd 0x{1:X})' -f $className, [long]$cur.NativeWindowHandle) }
                    }
                    $isModal = $false
                    try {
                        $wp = $null
                        if ($w.TryGetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern, [ref]$wp) -and $null -ne $wp) {
                            $isModal = [bool]$wp.Current.IsModal
                        }
                    }
                    catch { Add-TcScanGap "IsModal of owned window '$name' not readable: $($_.Exception.Message)" }
                    $hit = [PSCustomObject]@{ Element = $w; Title = $name; ClassName = $className; IsModal = $isModal; Hwnd = [long]$cur.NativeWindowHandle }
                    if ($isModal -or $className -eq '#32770') { $chosen = $hit; break }
                    if ($mainBlocked -and $name -match $knownDialogPattern) { $chosen = $hit; break }
                    if ($mainBlocked -and $null -eq $ownedAny) { $ownedAny = $hit }
                }
                # The owner is blocked, so any remaining owned window is what blocks it.
                if ($null -eq $chosen) { $chosen = $ownedAny }
            }
            catch { Add-TcScanGap "owned-window search failed: $($_.Exception.Message)" }
        }
        elseif ($null -eq $chosen) { Add-TcScanGap 'main window not found: owned dialogs were not searched' }
    }
    if ($null -eq $chosen) {
        if ($Strict -and $tcGaps.Count -gt 0) { return [PSCustomObject]@{ ScanIncomplete = $true; Message = 'strict scan: ' + ($tcGaps -join '; ') } }
        return
    }

    # Title: the UIA Name of a WPF window is often its content text, not its caption (XAE
    # Help.About puts the whole About text there), so the Win32 caption is preferred; the
    # Name then serves as text when nothing else is collected. Titles are cut at 200 chars.
    $title = [string]$chosen.Title
    $nameAsText = ''
    $caption = Get-TcScanCaption ([long]$chosen.Hwnd)
    if (-not [string]::IsNullOrWhiteSpace($caption) -and $caption -ne $title) {
        $nameAsText = $title
        $title = $caption
    }
    if ($title.Length -gt 200) { $title = $title.Substring(0, 200) }

    # Collect visible text of the dialog (first $MaxText chars).
    $text = ''
    try {
        $textCond = New-Object System.Windows.Automation.PropertyCondition($ae::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)
        $texts = $chosen.Element.FindAll([System.Windows.Automation.TreeScope]::Descendants, $textCond)
        $sb = New-Object System.Text.StringBuilder
        foreach ($t in $texts) {
            $tn = $null
            try { $tn = [string]$t.Current.Name } catch { $tn = $null }
            if ([string]::IsNullOrWhiteSpace($tn)) { continue }
            if ($sb.Length -gt 0) { $null = $sb.Append(' ') }
            $null = $sb.Append($tn.Trim())
            if ($sb.Length -ge $MaxText) { break }
        }
        if ($sb.Length -eq 0) {
            # Windows 11 message boxes (#32770, e.g. 'TwinCAT PLC Control') and some WinForms
            # dialogs expose the message as a Pane (ClassName 'Static') / Edit / Document, not
            # as Text. Buttons, the title bar and the title itself are skipped so the text
            # stays the message body.
            $all = $chosen.Element.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
            $bodyTypes = @([System.Windows.Automation.ControlType]::Pane, [System.Windows.Automation.ControlType]::Edit, [System.Windows.Automation.ControlType]::Document)
            # Buttons (OK / Abort / Retry ...) are exposed as Pane with ClassName 'Button' on such
            # dialogs; real Button elements are remembered by caption so a wrapping Pane is skipped too.
            $buttonNames = @{}
            foreach ($t in $all) {
                try { if ($t.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button) { $buttonNames[([string]$t.Current.Name).Trim()] = $true } } catch { }
            }
            foreach ($t in $all) {
                $tn = $null
                $tt = $null
                $tc = $null
                try { $tt = $t.Current.ControlType; $tn = [string]$t.Current.Name; $tc = [string]$t.Current.ClassName } catch { continue }
                if ($bodyTypes -notcontains $tt -or $tc -eq 'Button') { continue }
                if ([string]::IsNullOrWhiteSpace($tn) -or $tn.Trim() -eq $chosen.Title -or $buttonNames.ContainsKey($tn.Trim())) { continue }
                if ($sb.Length -gt 0) { $null = $sb.Append(' ') }
                $null = $sb.Append($tn.Trim())
                if ($sb.Length -ge $MaxText) { break }
            }
        }
        $text = $sb.ToString()
        if ([string]::IsNullOrWhiteSpace($text)) { $text = $nameAsText }
        if ($text.Length -gt $MaxText) { $text = $text.Substring(0, $MaxText) }
    }
    catch { }

    $buttons = @()
    if ([string]$chosen.ClassName -eq '#32770') { $btnList = Get-TcScanButtons ([long]$chosen.Hwnd); $buttons = @($btnList) }

    [PSCustomObject]@{
        Title     = $title
        Text      = $text
        ClassName = $chosen.ClassName
        IsModal   = $chosen.IsModal
        Hwnd      = $chosen.Hwnd
        Buttons   = $buttons
    }
}

# Dialog kinds (result field Kind, data.dialogKind in IDE_MODAL_DIALOG results):
#   reload-prompt  the VS shell prompt "File has been changed outside the environment. Reload
#                  the new file?" (VS2022 wording: "... changed outside the source editor. Do you
#                  want to reload it?"). A file that is open in a document window was changed
#                  on disk by another tool. 2026-10-20 reload-experiment (4024 32-bit XAE): it
#                  appears ~1 s after the write, blocks every DTE call, and the VS option
#                  AutoloadExternalChanges does not suppress it; a file that is NOT open is
#                  picked up silently within ~5 s. Hint: IDE_MODAL_DIALOG_RELOAD (dismiss it,
#                  then Reset-TcSolution = Solution.Close + Connect-TcIde reopen).
#                  ReloadTarget 'file'.
#                  Also the XAE project prompt "The project file '...\x.plcproj' has been
#                  modified outside of TwinCAT XAE. Do you want to reload the project?" (a
#                  .plcproj rewritten on disk, e.g. by a generator, even with identical
#                  content): same Kind, ReloadTarget 'project'. Reset-TcSolution answers Yes
#                  to it (Close-TcMessageBox -Answer Yes; XAE reloads the project itself).
#                  Also the VS2022 solution prompt (#106) "solution 'X' was modified outside the
#                  environment" (zh-TW title "\u5075\u6e2c\u5230\u6a94\u6848\u4fee\u6539"):
#                  recognised by its button control ids 259 (Reload) + 1412 (Ignore), not by
#                  text (measured 2026-11-03, VS2022 zh-TW; measured 2026-11-08 / 2026-11-09, 4024
#                  TcXaeShell en-US UI: title 'File Modification Detected', the same ids 259 &Reload /
#                  1412 &Ignore, #201; other languages not verified); ReloadTarget 'solution'.
#                  Reset-TcSolution answers Ignore (1412) and reopens the solution (Reload made VS ask
#                  to save the dirty .tsproj, 2026-11-07); Connect-TcIde -TakeOverOrphan answers Ignore
#                  too (#201; measured 2026-11-09, 4024 TcXaeShell: the prompt closed, BM_CLICK).
#   unknown        everything else (hint IDE_MODAL_DIALOG), ReloadTarget $null.
# ConvertTo-TcAdsErrorCode uses the same pattern on error messages (the watchdog puts the
# dialog text into its IDE_MODAL_DIALOG exception).
$script:TcReloadPromptPattern = '(?i)changed outside the (environment|source editor)|Reload the new file|want to reload it|modified outside of TwinCAT XAE|want to reload the project'
# Subset of the pattern above that identifies the PROJECT (.plcproj) prompt.
$script:TcReloadProjectPattern = '(?i)modified outside of TwinCAT XAE|want to reload the project'

# Solution-level reload prompt (#106): measured 2026-11-03, 4026 VS2022 zh-TW: a #32770 box,
# title "\u5075\u6e2c\u5230\u6a94\u6848\u4fee\u6539" (file modification detected), text "solution 'X'
# was modified outside the environment ...", buttons control id 259 = Reload (&R) and 1412 =
# Ignore (&I). Identified by those two control ids only (language independent; no text match).
# 4024 TcXaeShell en-US UI: the same ids (measured 2026-11-08 / 2026-11-09, #201: title 'File
# Modification Detected', text "The solution 'BFH-1650' has been modified outside the environment"
# ...). Other UI languages: not verified.
$script:TcSolutionReloadButtonIds = @(259, 1412)

function Test-TcSolutionReloadButtons {
    <#
    .SYNOPSIS
        $true when the dialog buttons contain BOTH control ids 259 (Reload) and 1412 (Ignore):
        the VS2022 solution reload prompt (#106; signature measured 2026-11-03, VS2022 zh-TW;
        4024 TcXaeShell en-US the same, measured 2026-11-08 / 2026-11-09 #201; other languages not verified). Never throws.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object[]]$Buttons
    )
    $ids = [System.Collections.Generic.List[int]]::new()
    foreach ($b in @($Buttons)) {
        if ($null -eq $b) { continue }
        try {
            $id = if ($b -is [System.Collections.IDictionary]) { $b['Id'] } else { $b.Id }
            if ($null -ne $id) { $ids.Add([int]$id) }
        }
        catch { continue }
    }
    foreach ($want in $script:TcSolutionReloadButtonIds) { if (-not $ids.Contains([int]$want)) { return $false } }
    return $true
}

function Get-TcModalDialogKind {
    <#
    .SYNOPSIS
        Classifies a dialog by its buttons, title and text: 'reload-prompt' or 'unknown'.
    .DESCRIPTION
        Buttons with control ids 259 and 1412 (Test-TcSolutionReloadButtons) -> 'reload-prompt'
        (the solution reload prompt, #106; measured 2026-11-03 VS2022 zh-TW, TcXaeShell and other
        languages not verified); else the English text pattern $script:TcReloadPromptPattern.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$Title = '',

        [Parameter()]
        [string]$Text = '',

        [Parameter()]
        [AllowNull()]
        [object[]]$Buttons
    )
    if (Test-TcSolutionReloadButtons -Buttons $Buttons) { return 'reload-prompt' }
    if ("$Title $Text" -match $script:TcReloadPromptPattern) { return 'reload-prompt' }
    return 'unknown'
}

function Get-TcReloadTarget {
    <#
    .SYNOPSIS
        For a reload prompt: 'solution' (buttons with control ids 259 Reload + 1412 Ignore: the
        VS2022 "solution 'X' was modified outside the environment" prompt, #106; measured
        2026-11-03 VS2022 zh-TW, 2026-11-09 4024 TcXaeShell en-US #201; other languages not verified), 'project' (XAE
        "project file ... modified outside of TwinCAT XAE. Do you want to reload the project?")
        or 'file' (VS "File has been changed outside the environment. Reload the new file?");
        $null for any other dialog.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$Title = '',

        [Parameter()]
        [string]$Text = '',

        [Parameter()]
        [AllowNull()]
        [object[]]$Buttons
    )
    if (Test-TcSolutionReloadButtons -Buttons $Buttons) { return 'solution' }
    $all = "$Title $Text"
    if ($all -notmatch $script:TcReloadPromptPattern) { return $null }
    if ($all -match $script:TcReloadProjectPattern) { return 'project' }
    return 'file'
}

function Add-TcDialogKind {
    <#
    .SYNOPSIS
        Normalises a dialog record to @{ Title; Text; Kind; ReloadTarget; Hwnd; Buttons },
        classifying it when Kind / ReloadTarget are missing (the Invoke-TcComRetry watchdog
        runspace only produces the raw scan output).
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$Dialog
    )
    if ($null -eq $Dialog) { return $null }
    $title = ''
    $text = ''
    $kind = ''
    if ($Dialog -is [System.Collections.IDictionary]) {
        $title = [string]$Dialog['Title']
        $text = [string]$Dialog['Text']
        if ($Dialog.Contains('Kind')) { $kind = [string]$Dialog['Kind'] }
    }
    else {
        try { $title = [string]$Dialog.Title } catch { $title = '' }
        try { $text = [string]$Dialog.Text } catch { $text = '' }
        $kp = $Dialog.PSObject.Properties['Kind']
        if ($null -ne $kp) { $kind = [string]$kp.Value }
    }
    $hwnd = [long]0
    try {
        if ($Dialog -is [System.Collections.IDictionary]) { if ($Dialog.Contains('Hwnd')) { $hwnd = [long]$Dialog['Hwnd'] } }
        else { $hp = $Dialog.PSObject.Properties['Hwnd']; if ($null -ne $hp) { $hwnd = [long]$hp.Value } }
    }
    catch { $hwnd = 0 }
    $target = $null
    $buttons = @()
    try {
        if ($Dialog -is [System.Collections.IDictionary]) {
            if ($Dialog.Contains('ReloadTarget')) { $target = $Dialog['ReloadTarget'] }
            if ($Dialog.Contains('Buttons') -and $null -ne $Dialog['Buttons']) { $buttons = @($Dialog['Buttons']) }
        }
        else {
            $tp = $Dialog.PSObject.Properties['ReloadTarget']; if ($null -ne $tp) { $target = $tp.Value }
            $bp = $Dialog.PSObject.Properties['Buttons']; if ($null -ne $bp -and $null -ne $bp.Value) { $buttons = @($bp.Value) }
        }
    }
    catch { $target = $null }
    if ([string]::IsNullOrWhiteSpace($kind)) { $kind = Get-TcModalDialogKind -Title $title -Text $text -Buttons $buttons }
    if ([string]::IsNullOrWhiteSpace([string]$target)) {
        $target = if ($kind -eq 'reload-prompt') { Get-TcReloadTarget -Title $title -Text $text -Buttons $buttons } else { $null }
        # Kind 'reload-prompt' given without a matching text (should not happen): assume the file prompt.
        if ($kind -eq 'reload-prompt' -and $null -eq $target) { $target = 'file' }
    }
    return @{ Title = $title; Text = $text; Kind = $kind; ReloadTarget = $target; Hwnd = $hwnd; Buttons = $buttons }
}

function ConvertTo-TcDialogButtonList {
    <#
    .SYNOPSIS
        Converts scan button records (@{ Id; Name } hashtables or objects) into
        [PSCustomObject]@{ id; name } for JSON output. Never throws.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object[]]$Buttons
    )
    $out = New-Object System.Collections.ArrayList
    foreach ($b in @($Buttons)) {
        if ($null -eq $b) { continue }
        $id = 0
        $name = ''
        $aid = ''
        try {
            if ($b -is [System.Collections.IDictionary]) {
                $id = [int]$b['Id']; $name = [string]$b['Name']
                if ($b.Contains('AutomationId')) { $aid = [string]$b['AutomationId'] }
            }
            else {
                $id = [int]$b.Id; $name = [string]$b.Name
                $ap = $b.PSObject.Properties['AutomationId']; if ($null -ne $ap) { $aid = [string]$ap.Value }
            }
        }
        catch { continue }
        $rec = [PSCustomObject][ordered]@{ id = $id; name = $name }
        # VS2022 WPF message box buttons have no control id (id 0): their UIA AutomationId
        # (OKButton / YesButton / NoButton / CancelButton) is added. #32770 buttons unchanged.
        if (-not [string]::IsNullOrWhiteSpace($aid)) { $rec | Add-Member -NotePropertyName 'automationId' -NotePropertyValue $aid }
        $null = $out.Add($rec)
    }
    return $out.ToArray()
}

function Find-TcIdeModalDialog {
    <#
    .SYNOPSIS
        Detects a modal dialog (Assertion Failed, VS account settings, fatal error,
        license prompt ...) in the connected IDE process via UI Automation.
    .DESCRIPTION
        Lists the top-level windows of the IDE process (default: $script:TcIdeProcessId
        stored by Connect-TcIde), excludes the main window and returns the first
        window that looks like a dialog as @{ Title; Text; Kind; ReloadTarget; Hwnd; Buttons }
        (Text = visible text, at most 500 chars; Kind = 'reload-prompt' for the VS
        "changed outside the environment / Reload the new file?" prompt (ReloadTarget
        'file') and for the XAE "project file ... modified outside of TwinCAT XAE. Do you
        want to reload the project?" prompt (ReloadTarget 'project'), else 'unknown' with
        ReloadTarget $null).
        Returns $null only when the scan COMPLETED without finding a dialog, or there is nothing
        to scan (pid unknown, process gone).

        A scan that did not complete (#42) returns the incomplete marker of
        New-TcModalScanIncomplete instead: @{ ScanIncomplete = $true; Reason = 'timeout' |
        'prepare-timeout' | 'error' | 'no-budget' (Find-TcIdeModalDialogWithin only: no time left, nothing scanned); ... Kind = 'scan-incomplete' }. It is NOT "no dialog": it is
        non-$null on purpose, so a pre-flight check written as `if ($null -ne $dialog)` refuses
        the operation, and New-TcModalDialogResult turns it into MODAL_SCAN_INCOMPLETE. Callers
        that only poll (a watcher, a wait loop whose end is decided by another readback) skip it
        with Test-TcModalScanIncomplete; it must never be stored in $script:TcLastModalDialog.

        Two phases in one STA runspace: (1) prepare: load the UIA assemblies and compile the
        P/Invoke types (no window is touched, so it cannot block on the IDE; bounded by
        $script:TcUiaScanPrepareTimeoutSec, default 60 s, NOT by -TimeoutSec: the cold start
        that #42 measured is mostly this step); (2) the scan itself, bounded by -TimeoutSec:
        while a modal dialog is up, UIA itself can block on the IDE's message loop.
        This function never throws.
    .PARAMETER ProcessId
        IDE process id. Default: $script:TcIdeProcessId.
    .PARAMETER TimeoutSec
        Maximum time for the UIA scan (phase 2). Default 5.
    .PARAMETER Strict
        #321 review B1 (the ExportChild / DeleteChild gates): $null only when the scan looked at every window.
        Unknown or gone IDE process, a window / search the scan could not read, and a scan error are the
        incomplete marker (reason 'error'); a modal / #32770 window without a title is a dialog with a fallback
        title '(untitled window, ... hwnd 0x...)'. Without -Strict nothing changes for the other callers.
    .OUTPUTS
        Hashtable @{ Title = [string]; Text = [string]; Kind = [string]; ReloadTarget = [string|$null];
        Hwnd = [long]; Buttons = @(@{ Id = [int]; Name = [string] }) }, the incomplete marker, or $null
        (Hwnd = native window handle of the dialog, 0 when unknown; used by Close-TcReloadPrompt /
        Close-TcMessageBox. Buttons = Win32 button children of a #32770 message box, by control
        id: 1 OK, 2 Cancel, 6 Yes, 7 No; empty for other windows; for the VS2022 WPF message box
        @{ Id = 0; Name; AutomationId = 'OKButton' | 'YesButton' | ... }).
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [int]$ProcessId = 0,

        [Parameter()]
        [ValidateRange(1, 60)]
        [int]$TimeoutSec = 5,

        # Cap of phase 1 (prepare). 0 = $script:TcUiaScanPrepareTimeoutSec, else 60. A caller with an
        # outer deadline (the MCP bridge: tool timeout 90 s) passes a smaller value so prepare +
        # scan always end before it.
        [Parameter()]
        [ValidateRange(0, 60)]
        [int]$PrepareTimeoutSec = 0,

        [Parameter()]
        [switch]$Strict
    )

    $script:TcLastModalScanTiming = $null   # #352: set again only by a scan that completed
    if ($ProcessId -le 0 -and $null -ne $script:TcIdeProcessId) {
        try { $ProcessId = [int]$script:TcIdeProcessId } catch { $ProcessId = 0 }
    }
    if ($ProcessId -le 0) {
        if ($Strict) { return (New-TcModalScanIncomplete -ProcessId 0 -Reason 'error' -TimeoutSec $TimeoutSec -Message 'the IDE process id is unknown, so the IDE process could not be scanned (strict scan)') }
        return $null
    }

    $proc = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $proc) {
        Write-Verbose "Find-TcIdeModalDialog: process $ProcessId not found."
        if ($Strict) { return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -TimeoutSec $TimeoutSec -Message "IDE process $ProcessId not found, so it could not be scanned (strict scan)") }
        return $null
    }

    $mainHwnd = [long]0
    if ($null -ne $script:TcIdeMainHwnd -and $ProcessId -eq $script:TcIdeProcessId) {
        try { $mainHwnd = [long]$script:TcIdeMainHwnd } catch { $mainHwnd = 0 }
        if ($mainHwnd -eq 0) {
            # DTE.MainWindow.HWnd is often 0 right after launch; the process knows its main window by now.
            try { $mainHwnd = [long]$proc.MainWindowHandle } catch { $mainHwnd = 0 }
            if ($mainHwnd -ne 0) { $script:TcIdeMainHwnd = $mainHwnd }
        }
    }

    # (local name differs from the parameter: PowerShell variable names are case-insensitive)
    $prepCapSec = Get-TcUiaPrepareCapSec -PrepareTimeoutSec $PrepareTimeoutSec
    $scanText = $script:TcUiaDialogScan.ToString()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $prepareMs = [long]0
    $ps = $null
    $rs = $null
    try {
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $rs.ApartmentState = [System.Threading.ApartmentState]::STA
        $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
        $rs.Open()
        $ps = [PowerShell]::Create()
        $ps.Runspace = $rs

        # --- phase 1: prepare (cold start, #42); fast once the types exist in this process ---
        $null = $ps.AddScript($scanText).AddArgument(0).AddArgument([long]0).AddArgument(0).AddArgument($true)
        $handle = $ps.BeginInvoke()
        if (-not $handle.AsyncWaitHandle.WaitOne($prepCapSec * 1000)) {
            Write-Verbose "Find-TcIdeModalDialog: UIA scan preparation did not finish within $prepCapSec s."
            try { $null = $ps.BeginStop($null, $null) } catch { }
            $ps = $null
            $rs = $null
            return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'prepare-timeout' -TimeoutSec $TimeoutSec -ElapsedMs $sw.ElapsedMilliseconds `
                    -Message "loading UI Automation / compiling the scan types did not finish within $prepCapSec s")
        }
        $null = $ps.EndInvoke($handle)
        if ($ps.Streams.Error.Count -gt 0) {
            return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -TimeoutSec $TimeoutSec -ElapsedMs $sw.ElapsedMilliseconds `
                    -Message "scan preparation failed: $($ps.Streams.Error[0])")
        }
        $prepareMs = $sw.ElapsedMilliseconds
        $ps.Commands.Clear()

        # --- phase 2: the scan, bounded by -TimeoutSec ---
        $scanWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $null = $ps.AddScript($scanText).AddArgument($ProcessId).AddArgument($mainHwnd).AddArgument(500).AddArgument($false).AddArgument([bool]$Strict)
        $handle = $ps.BeginInvoke()
        if (-not $handle.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) {
            Write-Verbose "Find-TcIdeModalDialog: UIA scan of pid $ProcessId did not finish within $TimeoutSec s (preparation took $prepareMs ms)."
            # Do not block on Stop(): the scan thread may be stuck inside UIA. Leave it to die.
            try { $null = $ps.BeginStop($null, $null) } catch { }
            $ps = $null
            $rs = $null
            return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'timeout' -TimeoutSec $TimeoutSec -ElapsedMs $scanWatch.ElapsedMilliseconds -PrepareMs $prepareMs `
                    -Message "the UI Automation scan of pid $ProcessId did not finish within $TimeoutSec s")
        }
        $out = $ps.EndInvoke($handle)
        Write-Verbose "Find-TcIdeModalDialog: pid $ProcessId prepare $prepareMs ms, scan $($scanWatch.ElapsedMilliseconds) ms (budget $TimeoutSec s)."
        # #352: how long the last scan that finished took (Get-TcIdeModalDialog data.scanMs, Build-TcProject
        # data.modalScanMs), so a too small budget shows up before it runs out
        $script:TcLastModalScanTiming = @{ ProcessId = $ProcessId; PrepareMs = [long]$prepareMs; ScanMs = [long]$scanWatch.ElapsedMilliseconds; TimeoutSec = $TimeoutSec }
        $hasOut = ($null -ne $out -and $out.Count -gt 0 -and $null -ne $out[0])
        if ($ps.Streams.Error.Count -gt 0) {
            Write-Verbose "Find-TcIdeModalDialog: scan error: $($ps.Streams.Error[0])"
            # An error and no result: the scan may have stopped before it looked at every window.
            if (-not $hasOut) {
                return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -TimeoutSec $TimeoutSec -ElapsedMs $scanWatch.ElapsedMilliseconds -PrepareMs $prepareMs `
                        -Message "the UI Automation scan failed: $($ps.Streams.Error[0])")
            }
        }
        if (-not $hasOut) { return $null }
        $first = $out[0]
        # #321 review B1: the strict scan could not look at every window -> unknown, never "no dialog"
        $incP = $first.PSObject.Properties['ScanIncomplete']
        if ($null -ne $incP -and [bool]$incP.Value) {
            if (-not $Strict) { return $null }
            return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -TimeoutSec $TimeoutSec -ElapsedMs $scanWatch.ElapsedMilliseconds -PrepareMs $prepareMs `
                    -Message ([string]$first.Message))
        }
        $title = [string]$first.Title
        $text = [string]$first.Text
        $hwnd = [long]0
        try { $hwnd = [long]$first.Hwnd } catch { $hwnd = 0 }
        if ([string]::IsNullOrWhiteSpace($title)) {
            if (-not $Strict) { return $null }
            $title = '(untitled window, hwnd 0x{0:X})' -f $hwnd
        }
        $buttons = @()
        try { $bp = $first.PSObject.Properties['Buttons']; if ($null -ne $bp -and $null -ne $bp.Value) { $buttons = @($bp.Value) } } catch { $buttons = @() }
        return @{
            Title        = $title
            Text         = $text
            Kind         = (Get-TcModalDialogKind -Title $title -Text $text -Buttons $buttons)
            ReloadTarget = (Get-TcReloadTarget -Title $title -Text $text -Buttons $buttons)
            Hwnd         = $hwnd
            Buttons      = $buttons
        }
    }
    catch {
        Write-Verbose "Find-TcIdeModalDialog: $($_.Exception.Message)"
        return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -TimeoutSec $TimeoutSec -ElapsedMs $sw.ElapsedMilliseconds -PrepareMs $prepareMs `
                -Message "the UI Automation scan failed: $($_.Exception.Message)")
    }
    finally {
        if ($null -ne $ps) { try { $ps.Dispose() } catch { } }
        if ($null -ne $rs) { try { $rs.Dispose() } catch { } }
    }
}

function Get-TcUiaPrepareCapSec {
    <#
    .SYNOPSIS
        Cap in seconds of phase 1 (prepare) of Find-TcIdeModalDialog: -PrepareTimeoutSec when > 0, else
        $script:TcUiaScanPrepareTimeoutSec, else 60; never above 60 (#321 review M1: the module override had no
        upper bound, so the MCP tool budgets that assume 60 s per prepare could be overrun).
    #>
    [CmdletBinding()]
    param([Parameter()][int]$PrepareTimeoutSec = 0)
    if ($PrepareTimeoutSec -gt 0) { return [Math]::Min(60, $PrepareTimeoutSec) }
    if ($null -ne $script:TcUiaScanPrepareTimeoutSec) {
        try { return [Math]::Min(60, [Math]::Max(1, [int]$script:TcUiaScanPrepareTimeoutSec)) } catch { return 60 }
    }
    60
}

function Find-TcIdeModalDialogWithin {
    <#
    .SYNOPSIS
        Find-TcIdeModalDialog whose prepare + scan caps together fit in -BudgetSec (#153).
    .DESCRIPTION
        Find-TcIdeModalDialog alone may take up to 60 s (prepare cap, cold UIA load + Add-Type)
        + -TimeoutSec: a caller polling inside its own deadline would overrun it (#153 CI: a 3 s
        ACTIVATE deadline returned after 29 s). Here the whole seconds of -BudgetSec are split:
        scan = min(-MaxScanSec, half), prepare = the rest (at most 60). Less than 2 whole seconds:
        no scan, the incomplete marker (Reason 'no-budget') is returned, never $null ("no dialog").
        Only the runspace setup / teardown (well under 1 s) is outside the caps. Never throws.
    .PARAMETER BudgetSec
        Seconds the caller can spend on the scan.
    .PARAMETER ProcessId
        IDE process id. Default: $script:TcIdeProcessId.
    .PARAMETER MaxScanSec
        Upper limit of the scan phase. Default 5 (= Find-TcIdeModalDialog default).
    .PARAMETER Strict
        Passed to Find-TcIdeModalDialog -Strict (#321 review B1).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][double]$BudgetSec,
        [Parameter()][int]$ProcessId = 0,
        [Parameter()][ValidateRange(1, 60)][int]$MaxScanSec = 5,
        [Parameter()][switch]$Strict
    )
    if ($ProcessId -le 0 -and $null -ne $script:TcIdeProcessId) { try { $ProcessId = [int]$script:TcIdeProcessId } catch { $ProcessId = 0 } }
    $whole = 0
    if ($BudgetSec -gt 0) { $whole = [int][Math]::Floor($BudgetSec) }
    if ($whole -lt 2) {
        return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'no-budget' -Message ("no time left for a dialog scan (budget {0:N1} s)" -f $BudgetSec))
    }
    $scanSec = [Math]::Min($MaxScanSec, [Math]::Max(1, [int][Math]::Floor($whole / 2)))
    $prepSec = [Math]::Min(60, $whole - $scanSec)
    $fp = @{ ProcessId = $ProcessId; TimeoutSec = $scanSec; PrepareTimeoutSec = $prepSec }
    if ($Strict) { $fp['Strict'] = $true }   # only when set: mocks of Find-TcIdeModalDialog without -Strict keep working
    try { return (Find-TcIdeModalDialog @fp) }
    catch { return (New-TcModalScanIncomplete -ProcessId $ProcessId -Reason 'error' -Message $_.Exception.Message) }
}

function Initialize-TcUiaScanTypes {
    <#
    .SYNOPSIS
        Loads the UIA assemblies and compiles the TcAutomation.* P/Invoke types of the dialog scan
        (they are AppDomain-wide, so every scan runspace of the process sees them). Runs the
        scan's PrepareOnly mode in a separate STA runspace with a hard cap (-TimeoutSec), like
        phase 1 of Find-TcIdeModalDialog (CODING_STANDARDS section 1: nothing here may block the
        caller without a deadline; on timeout the runspace is abandoned). Returns $true when
        TcAutomation.UiaScanWindows is available. Never throws. Used before scans that only use
        the types when present (the Error List scan, #42).
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, 600)]
        [int]$TimeoutSec = 60
    )
    if (([System.Management.Automation.PSTypeName]'TcAutomation.UiaScanWindows').Type -and
        ([System.Management.Automation.PSTypeName]'TcAutomation.UiaScanPidWindows').Type) { return $true }
    $ps = $null
    $rs = $null
    try {
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $rs.ApartmentState = [System.Threading.ApartmentState]::STA
        $rs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
        $rs.Open()
        $ps = [PowerShell]::Create()
        $ps.Runspace = $rs
        $null = $ps.AddScript($script:TcUiaDialogScan.ToString()).AddArgument(0).AddArgument([long]0).AddArgument(0).AddArgument($true)
        $handle = $ps.BeginInvoke()
        if (-not $handle.AsyncWaitHandle.WaitOne($TimeoutSec * 1000)) {
            Write-Verbose "Initialize-TcUiaScanTypes: preparation did not finish within $TimeoutSec s; abandoned."
            try { $null = $ps.BeginStop($null, $null) } catch { }
            $ps = $null
            $rs = $null
        }
        else { $null = $ps.EndInvoke($handle) }
    }
    catch { Write-Verbose "Initialize-TcUiaScanTypes: $($_.Exception.Message)" }
    finally {
        if ($null -ne $ps) { try { $ps.Dispose() } catch { } }
        if ($null -ne $rs) { try { $rs.Dispose() } catch { } }
    }
    return [bool](([System.Management.Automation.PSTypeName]'TcAutomation.UiaScanWindows').Type)
}

function New-TcModalScanIncomplete {
    <#
    .SYNOPSIS
        The record Find-TcIdeModalDialog returns when its scan did not complete (#42): it is
        unknown whether a dialog is up. Shaped like a dialog record (Title '' / Kind
        'scan-incomplete') so code that only reads those fields does not break, plus
        ScanIncomplete = $true. Test it with Test-TcModalScanIncomplete.
    #>
    [CmdletBinding()]
    param(
        [Parameter()][int]$ProcessId = 0,
        [Parameter(Mandatory)][ValidateSet('timeout', 'prepare-timeout', 'error', 'no-budget')][string]$Reason,
        [Parameter()][int]$TimeoutSec = 0,
        [Parameter()][long]$ElapsedMs = 0,
        [Parameter()][long]$PrepareMs = 0,
        [Parameter()][string]$Message = ''
    )
    @{
        ScanIncomplete = $true
        Reason         = $Reason
        ProcessId      = $ProcessId
        TimeoutSec     = $TimeoutSec
        ElapsedMs      = $ElapsedMs
        PrepareMs      = $PrepareMs
        Message        = $Message
        Title          = ''
        Text           = ''
        Kind           = 'scan-incomplete'
        ReloadTarget   = $null
        Hwnd           = [long]0
        Buttons        = @()
    }
}

function Test-TcModalScanIncomplete {
    <#
    .SYNOPSIS
        $true when -Dialog is the incomplete-scan record of Find-TcIdeModalDialog (#42), i.e.
        it is unknown whether a dialog is up. $false for $null (scan complete, no dialog) and for
        a real dialog record.
    #>
    [CmdletBinding()]
    param([Parameter(Position = 0)][AllowNull()][object]$Dialog)
    if ($null -eq $Dialog) { return $false }
    try {
        if ($Dialog -is [System.Collections.IDictionary]) { return ($Dialog.Contains('ScanIncomplete') -and [bool]$Dialog['ScanIncomplete']) }
        $p = $Dialog.PSObject.Properties['ScanIncomplete']
        return ($null -ne $p -and [bool]$p.Value)
    }
    catch { return $false }
}

function ConvertTo-TcModalScanInfo {
    <#
    .SYNOPSIS
        Incomplete-scan record -> the JSON shape data.modalScan
        { scanComplete = $false; reason; ideProcessId; timeoutSec; elapsedMs; prepareMs; message }.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Scan)
    $get = { param($k) if ($Scan -is [System.Collections.IDictionary]) { $Scan[$k] } else { $p = $Scan.PSObject.Properties[$k]; if ($null -ne $p) { $p.Value } else { $null } } }
    [PSCustomObject][ordered]@{
        scanComplete = $false
        reason       = [string](& $get 'Reason')
        ideProcessId = [int](& $get 'ProcessId')
        timeoutSec   = [int](& $get 'TimeoutSec')
        elapsedMs    = [long](& $get 'ElapsedMs')
        prepareMs    = [long](& $get 'PrepareMs')
        message      = [string](& $get 'Message')
    }
}

function New-TcModalScanIncompleteResult {
    <#
    .SYNOPSIS
        Failed result MODAL_SCAN_INCOMPLETE for an operation that was NOT attempted because the
        modal-dialog scan did not complete (#42): unknown is never treated as "no dialog".
        data.scanComplete = $false, data.dialog = $null, data.modalScan = ConvertTo-TcModalScanInfo.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Scan,
        [Parameter()][string]$Operation = 'COM call',
        [Parameter()][object]$Data,
        # appended to the MODAL_SCAN_INCOMPLETE hint (caller-specific fallbacks)
        [Parameter()][string]$HintSuffix
    )
    $info = ConvertTo-TcModalScanInfo -Scan $Scan
    $hint = Get-TcErrorHint -Code 'MODAL_SCAN_INCOMPLETE'
    if (-not [string]::IsNullOrWhiteSpace($HintSuffix)) { $hint = "$hint $HintSuffix" }
    if ($null -eq $Data) { $Data = [PSCustomObject]@{} }
    $Data | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false -Force
    $Data | Add-Member -NotePropertyName 'dialog' -NotePropertyValue $null -Force
    $Data | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue $info -Force
    New-TcResult -Success $false `
        -ErrorMessage "MODAL_SCAN_INCOMPLETE: '$Operation' not attempted - the modal-dialog scan of IDE pid $($info.ideProcessId) did not complete ($($info.reason): $($info.message)); it is unknown whether a dialog blocks the IDE." `
        -ErrorCode 'MODAL_SCAN_INCOMPLETE' `
        -Hint $hint `
        -Data $Data
}

function New-TcModalDialogResult {
    <#
    .SYNOPSIS
        Builds the failed result (code IDE_MODAL_DIALOG) for a detected dialog; for the
        incomplete-scan record of Find-TcIdeModalDialog the result is MODAL_SCAN_INCOMPLETE
        (New-TcModalScanIncompleteResult), so every pre-flight check fails closed (#42).
    .PARAMETER Dialog
        Hashtable from Find-TcIdeModalDialog (@{ Title; Text; Kind }); Kind is derived
        from Title / Text when missing.
    .PARAMETER Operation
        Name of the operation that was NOT attempted, for the message.
    .PARAMETER Data
        Optional extra data; dialogTitle / dialogText / dialogKind / dialogReloadTarget
        ('file' | 'project' | $null) / dialogButtons (@{ id; name }) are always added, plus
        data.dialog = @{ title; text; kind; reloadTarget; buttons } (same shape as the MCP
        GetIdeModalDialog data.dialog).
        The hint is IDE_MODAL_DIALOG_RELOAD for Kind 'reload-prompt', else IDE_MODAL_DIALOG.
    .PARAMETER HintCode
        Hint key to use instead (#201: IDE_MODAL_DIALOG_ORPHAN for Connect-TcIde -TakeOverOrphan,
        which attaches nothing). Not used for an incomplete scan.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Dialog,

        [Parameter()]
        [string]$Operation = 'COM call',

        [Parameter()]
        [object]$Data,

        # #201: replaces the hint key chosen from the dialog kind (Connect-TcIde -TakeOverOrphan:
        # nothing is attached, so the Reset-TcSolution / Disconnect-TcIde next steps do not apply)
        [Parameter()]
        [string]$HintCode
    )

    # An incomplete scan (#42) is not a dialog and not "no dialog": MODAL_SCAN_INCOMPLETE.
    if (Test-TcModalScanIncomplete $Dialog) {
        return New-TcModalScanIncompleteResult -Scan $Dialog -Operation $Operation -Data $Data
    }

    $rec = Add-TcDialogKind -Dialog $Dialog
    $title = [string]$rec.Title
    $text = [string]$rec.Text
    $kind = [string]$rec.Kind
    $short = if ($text.Length -gt 200) { $text.Substring(0, 200) } else { $text }

    $Data = Add-TcModalDialogData -Dialog $rec -Data $Data
    $hintCode = if (-not [string]::IsNullOrWhiteSpace($HintCode)) { $HintCode } elseif ($kind -eq 'reload-prompt') { 'IDE_MODAL_DIALOG_RELOAD' } else { 'IDE_MODAL_DIALOG' }
    New-TcResult -Success $false `
        -ErrorMessage "IDE_MODAL_DIALOG: '$Operation' not attempted - the IDE shows a modal dialog ($kind): $title | $short" `
        -ErrorCode 'IDE_MODAL_DIALOG' `
        -Hint (Get-TcErrorHint -Code $hintCode) `
        -Data $Data
}

function Add-TcModalDialogData {
    <#
    .SYNOPSIS
        Adds the dialog fields of New-TcModalDialogResult to -Data (a new PSCustomObject when
        $null) and returns it: dialogTitle / dialogText / dialogKind / dialogReloadTarget /
        dialogButtons and data.dialog = { title; text; kind; reloadTarget; buttons[{id; name}] }.
        One shape for every result that reports a dialog (#127 F2: the weak-evidence path of
        Connect-TcIde used to put the raw PascalCase module record into data.dialog).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Dialog, [Parameter()][object]$Data)
    $rec = Add-TcDialogKind -Dialog $Dialog
    $title = [string]$rec.Title
    $text = [string]$rec.Text
    $kind = [string]$rec.Kind
    if ($null -eq $Data) { $Data = [PSCustomObject]@{} }
    $Data | Add-Member -NotePropertyName 'dialogTitle' -NotePropertyValue $title -Force
    $Data | Add-Member -NotePropertyName 'dialogText' -NotePropertyValue $text -Force
    $Data | Add-Member -NotePropertyName 'dialogKind' -NotePropertyValue $kind -Force
    $Data | Add-Member -NotePropertyName 'dialogReloadTarget' -NotePropertyValue $rec.ReloadTarget -Force
    $buttonsOut = @(ConvertTo-TcDialogButtonList -Buttons $rec.Buttons)
    $Data | Add-Member -NotePropertyName 'dialogButtons' -NotePropertyValue $buttonsOut -Force
    $Data | Add-Member -NotePropertyName 'dialog' -NotePropertyValue ([PSCustomObject][ordered]@{
            title        = $title
            text         = $text
            kind         = $kind
            reloadTarget = $rec.ReloadTarget
            buttons      = $buttonsOut
        }) -Force
    $Data
}

function ConvertTo-TcDialogRecord {
    <#
    .SYNOPSIS
        Module dialog record (@{ Title; Text; Kind; ReloadTarget; Hwnd; Buttons }) -> the JSON
        shape {title, text, kind, reloadTarget, hwnd, buttons[{id, name}]} that Get-TcIdeModalDialog
        and the MCP GetIdeModalDialog return as data.dialog. Never throws.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Dialog
    )
    $rec = Add-TcDialogKind -Dialog $Dialog
    $kind = [string]$rec.Kind
    if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'unknown' }
    $target = $null
    if (-not [string]::IsNullOrWhiteSpace([string]$rec.ReloadTarget)) { $target = [string]$rec.ReloadTarget }
    $hwndOut = $null
    try { $hv = [long]$rec.Hwnd; if ($hv -gt 0) { $hwndOut = $hv } } catch { $hwndOut = $null }
    [PSCustomObject][ordered]@{
        title        = [string]$rec.Title
        text         = [string]$rec.Text
        kind         = $kind
        reloadTarget = $target
        hwnd         = $hwndOut
        buttons      = @(ConvertTo-TcDialogButtonList -Buttons $rec.Buttons)
    }
}

function Find-TcIdeModalDialogColdRetry {
    <#
    .SYNOPSIS
        #230: Find-TcIdeModalDialog with its default -TimeoutSec (5 s); when that scan ran out of
        time (incomplete, reason 'timeout') it is repeated ONCE with -RetryTimeoutSec (default 15 s).
        The first UIA scan after the IDE started can take longer than 5 s (measured 2026-11-11 on
        Windows 11 zh-TW, TwinCAT 3.1.4026: TcXaeShell 64-bit before the first Build-TcProject,
        5000-5001 ms in 3 of 3 runs; VS2022 right after Connect-TcIde launched it, before
        Solution.Open, 5008 ms); the second scan took ~3 s and later ones ~0.2 s. Any other
        incomplete reason, and a retry that is still incomplete, is returned as it is: the caller
        keeps failing closed with MODAL_SCAN_INCOMPLETE. Used by the one-shot gates before
        Solution.Open (Connect-TcIde) and before the build (Build-TcProject), not by polling loops.
        -ProcessId (#235): scan that IDE process instead of the connected one (the empty orphan IDE
        Connect-TcIde checks before it attaches it); 0 = the connected IDE, as before.
        #352: Build-TcProject passes its -ModalScanTimeoutSec (default 60) as -RetryTimeoutSec: a
        visible VS2022 with a large solution needed more than 15 s right after Set-TcTarget
        (2026-12-10, G16, UmRT AI2: Polar2 first scan 16.7 s, small solution 0.25-0.56 s).
        #354: Enable-TcConfig (every gate and the final check) and Add-TcPou / Dut / Gvl / Interface /
        PouMember (before CreateChild and before Project.Save) pass their -ModalScanTimeoutSec too, plus:
        -Deadline: the end of the whole call. The retry gets at most the whole seconds left until then;
        with less than 1 s left there is no retry and the incomplete first result stands.
        -RetryAnyReason: also repeat a scan that ended with 'error' / 'prepare-timeout' (the final check
        of Enable-TcConfig, which always did).
        $script:TcLastModalScanInfo = { retried; complete; budgetSec (limit of the last scan made);
        scanMs (the scan that finished, $null otherwise); elapsedMs (everything) }.
    #>
    [CmdletBinding()]
    param(
        [ValidateRange(1, 60)][int]$RetryTimeoutSec = 15,
        [int]$ProcessId = 0,
        [AllowNull()][Nullable[DateTime]]$Deadline = $null,
        [switch]$RetryAnyReason
    )
    $script:TcLastModalScanRetried = $false
    $script:TcLastModalScanInfo = $null
    $script:TcLastModalScanTiming = $null
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $budgetSec = 5
    $pidArg = @{}
    if ($ProcessId -gt 0) { $pidArg['ProcessId'] = $ProcessId }
    $d = Find-TcIdeModalDialog @pidArg
    $retrySec = 0
    if ((Test-TcModalScanIncomplete $d) -and ($RetryAnyReason -or [string]$d.Reason -eq 'timeout')) {
        $retrySec = $RetryTimeoutSec
        if ($null -ne $Deadline) { $retrySec = [Math]::Min($RetryTimeoutSec, [int][Math]::Floor(($Deadline - (Get-Date)).TotalSeconds)) }
    }
    if ($retrySec -ge 1) {
        Write-Verbose "modal-dialog scan incomplete ($($d.Reason)); scanning once more with $retrySec s (#230: first scan after an IDE start)"
        # phase 1 (UIA load, type compile) was done by the first scan: cap it at 5 s so the retry
        # takes at most RetryTimeoutSec + 5 s (the MCP budgets of ConnectIde / BuildProject keep room)
        # (after 'error' / 'prepare-timeout' phase 1 may still have to run: up to 60 s, at most the time left)
        $prepSec = 5
        if ([string]$d.Reason -ne 'timeout') {
            $prepSec = 60
            if ($null -ne $Deadline) { $prepSec = [Math]::Max(1, [Math]::Min(60, [int][Math]::Floor(($Deadline - (Get-Date)).TotalSeconds))) }
        }
        $script:TcLastModalScanRetried = $true
        $budgetSec = $retrySec
        $d = Find-TcIdeModalDialog -TimeoutSec $retrySec -PrepareTimeoutSec $prepSec @pidArg
    }
    $script:TcLastModalScanInfo = [PSCustomObject][ordered]@{
        retried   = [bool]$script:TcLastModalScanRetried
        complete  = (-not (Test-TcModalScanIncomplete $d))
        budgetSec = $budgetSec
        scanMs    = $(if ($null -ne $script:TcLastModalScanTiming) { [long]$script:TcLastModalScanTiming.ScanMs } else { $null })
        elapsedMs = [long]$watch.ElapsedMilliseconds
    }
    $d
}
