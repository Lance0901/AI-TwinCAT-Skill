# Unit: Get-TcOnlineScreenshot (#333, MCP CaptureOnlineView), no IDE / runtime needed: every seam
# (connection, modal scan, PLC list, login state, ADS read, DTE view, window capture) is replaced inside the module scope.
#   A  parameter checks (INVALID_PARAMS) before anything else
#   B  refusals in order: NOT_CONNECTED, IDE_MODAL_DIALOG, MODAL_SCAN_INCOMPLETE, PLC_NOT_LOGGED_IN (false / unknown),
#      SYMBOL_NOT_FOUND (single / several) - none of them opens a view or writes a file
#   C  ONLINE_VIEW_FAILED, SCREENSHOT_FAILED (no window / capture error / blank: no file left)
#   D  success shape, read-only: no write / login / state call is ever made
#   F  #340 View=Watch: Watch image first, then the POU / GVL online views that show the values
#      (watchFallback); no POU / GVL image -> ONLINE_VIEW_FAILED with no file left
#   G  #340 the IDE main window is resolved once per call; a window under 400 x 300 is never captured
#   H  #340 -ModalScanTimeoutSec: 5 s first, retry budget 60 by default / as given; still incomplete -> nothing opened
#   I  #340 which view shows a value (data.pathViews): GVL first level -> GVL table; array element / member -> the POU
#      line that writes it with := (fixed index literally, not =>, not in a comment, within the visible lines);
#      struct value / not found / line out of view -> pathsWithoutView; none -> VALUE_NOT_IN_VIEW, no file
#   J  #340 PR #355 Verify r2: frame settling and identity of each image (settled, frames, sha256, sameImageAs), the
#      Watch image note, values before / after the shot, a struct value omitted from values (MCP stdout overflow)
#   K  #340 r3: the settle loop itself on synthetic frames: static, blinking caret, blinking icon (A-B-A), alpha-only
#      noise, a value cell changing once / all the time
#   L  #340 a scalar on the right of => counts only when TcAuto set MonitoringStringLength for the connected IDE and the
#      value (before and after the shot) is not longer and did not change; else output-not-adjusted / output-truncated /
#      output-not-comparable / output-changed-across-shot, and with no other path VALUE_NOT_IN_VIEW, no file
#   N  #340 PR #355 Verify r8: the declaration table counts only short values (declaration-value-cut, then the := / =>
#      lines of the POU), a := value longer than MonitoringStringLength (line-value-cut), an inline box past the right edge
#      of the window (output-off-screen, Measure-TcInlineBoxRightEdge), the same checks after the shot; no ADS
#      connection is NOT_CONNECTED, not SYMBOL_NOT_FOUND
#   P  #340 PR #355 Verify r10: a formal parameter name of a call (_P(s => s), fb(sIn := sIn)) is not the variable;
#      fallbackFrom records the declaration-value-cut when a line is used instead; VALUE_NOT_IN_VIEW has its own hint
#   Q  #340 PR #355 Verify r11: declaration table limits (STRING 7 shown characters with the quotes, anything else 6),
#      before and after the shot; estimatedValueRightPx on line entries
#   powershell.exe -NoProfile -File tests/Unit/online-screenshot-333.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 400) { $Detail = $Detail.Substring(0, 400) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
$tmp = Join-Path $env:TEMP ("tcauto-unit-333-{0}" -f [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
$plcDir = Join-Path $tmp 'Plc1'
New-Item -ItemType Directory -Path (Join-Path $plcDir 'POUs'), (Join-Path $plcDir 'GVLs'), (Join-Path $plcDir '_Boot') | Out-Null
$global:PlcFile = Join-Path $plcDir 'Plc1.plcproj'; Set-Content -LiteralPath $global:PlcFile -Value '<Project/>'
foreach ($f in 'GVLs\GVL_Module.TcGVL', '_Boot\GVL_Boot.TcGVL') { Set-Content -LiteralPath (Join-Path $plcDir $f) -Value '<x/>' }
function New-PouFile([string]$File, [string]$Name, [string[]]$Impl) {
    # a .TcPOU as TwinCAT writes it: the implementation in TcPlcObject/POU/Implementation/ST (CDATA)
    $x = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`r`n<TcPlcObject Version=`"1.1.0.1`">`r`n  <POU Name=`"$Name`" Id=`"{00000000-0000-0000-0000-000000000001}`" SpecialFunc=`"None`">`r`n" +
        "    <Declaration><![CDATA[PROGRAM $Name`r`nVAR`r`n  a : INT;`r`nEND_VAR]]></Declaration>`r`n    <Implementation>`r`n      <ST><![CDATA[" + ($Impl -join "`r`n") + "]]></ST>`r`n    </Implementation>`r`n  </POU>`r`n</TcPlcObject>"
    [System.IO.File]::WriteAllText($File, $x, (New-Object System.Text.UTF8Encoding $true))
}
# MAIN: implementation lines as in the PR #355 Verify project (MAIN line 11 := GVL element, => outputs, struct), plus
# a comment, a variable index and a line below the 30 lines a 1038 px high window shows
$mainImpl = @(
    '_UtcClock(UtcDateTime => GVL_Module.Out[1].t);'          # 1  output only
    'fb.x := 1;'                                              # 2  MAIN.fb.x, relative to MAIN
    '_Chamber('                                               # 3
    '    HeartbeatIndex := GVL_Module.Arr[1].n,'              # 4  := -> inline value
    '    Status => GVL_Module.Arr[2].n,'                      # 5  => -> none
    '    Busy => GVL_Module.Out[1].t);'                       # 6
    '(* GVL_Module.Cmt[1].n := 0; *)'                         # 7  comment
    '// GVL_Module.Cmt[2].n := 0;'                            # 8  comment
    'x := GVL_Module.Arr[i].n;'                               # 9  variable index
)
while ($mainImpl.Count -lt 39) { $mainImpl += ';' }
$mainImpl += 'y := GVL_Module.Far[1].n;'                     # 40 below the visible lines
New-PouFile (Join-Path $plcDir 'POUs\MAIN.TcPOU') 'MAIN' $mainImpl
New-PouFile (Join-Path $plcDir 'POUs\FB_X.TcPOU') 'FB_X' @('gvl_module.other[3].N := 5;')
# #340 r8 probe: first-level variables of a PROGRAM written on => / := lines
New-PouFile (Join-Path $plcDir 'POUs\PRG_Q.TcPOU') 'PRG_Q' @('_P(sOut => sOut);', '_P(sIn := sIn);', 'x := _P.sOut;')
New-PouFile (Join-Path $plcDir 'POUs\PRG_P.TcPOU') 'PRG_P' @('_P(sOut => s);', 't := sIn;', '_P(sOut => aS[1]);')
$global:Calls = New-Object System.Collections.ArrayList
$global:Cfg = @{}

# --- seams -------------------------------------------------------------------------------------
& $mod {
    $script:TcIdeConnected = $true
    $script:TcIdeProcessId = 4242
    $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 12345 } }
    function script:Assert-TcConnection { if (-not $global:Cfg.connected) { throw 'Not connected to TwinCAT IDE. Call Connect-TcIde first.' } }
    function script:Get-TcSysManager { [PSCustomObject]@{ } }
    function script:Find-TcIdeModalDialogColdRetry { [CmdletBinding()] param([int]$RetryTimeoutSec = 15, [int]$ProcessId = 0) $null = $global:Calls.Add('scan'); $global:ScanBudget = $RetryTimeoutSec; $global:Cfg.dialog }
    # window geometry: hwnd -> @{ width; height; topLevel } from $global:Cfg.windows; the process' largest window from $global:Cfg.largest
    function script:Get-TcWindowGeometry { param([long]$Hwnd) $g = $global:Cfg.windows[[string]$Hwnd]; if ($null -eq $g) { return $null }; [PSCustomObject]$g }
    function script:Get-TcProcessLargestWindow { param([int]$ProcessId) [long]$global:Cfg.largest }
    function script:Get-TcPlcProjectList { param($SysManager) , @([PSCustomObject]@{ name = 'Plc1'; nodePath = 'TIPC^Plc1'; projectPath = 'TIPC^Plc1^Plc1 Project'; adsPort = 851; projectFile = $global:PlcFile }) }
    function script:Resolve-TcPlcProjectPath { param($SysManager, [switch]$RequireSingle) 'TIPC^Plc1^Plc1 Project' }
    function script:Get-TcPlcLoginState { param($SysManager, $Plc) $null = $global:Calls.Add('loginstate'); [PSCustomObject]@{ plc = 'Plc1'; loggedIn = $global:Cfg.loggedIn; source = 'IsLoggedIn'; error = $global:Cfg.loginErr } }
    function script:Read-TcVariable { param([string[]]$Path) $null = $global:Calls.Add('read'); & $global:Cfg.read $Path }
    function script:Open-TcOnlineView { param($Dte, $View, $WatchIndex, $PouFile) $null = $global:Calls.Add("open:$View$(if ($PouFile) { ':' + [System.IO.Path]::GetFileName($PouFile) })"); & $global:Cfg.open $View $PouFile }
    function script:Save-TcWindowImage { param([long]$Hwnd, [string]$Path) $null = $global:Calls.Add("capture:$Hwnd"); & $global:Cfg.capture $Path }
    # read-only guard: none of these may ever be called
    foreach ($n in 'Write-TcVariable', 'Enter-TcPlcOnline', 'Exit-TcPlcOnline', 'Set-TcPlcState', 'Set-TcSystemState', 'Enable-TcConfig') {
        Set-Item -Path "function:script:$n" -Value ([scriptblock]::Create("`$null = `$global:Calls.Add('FORBIDDEN:$n'); throw 'forbidden call $n'"))
    }
}
function Reset-Cfg {
    $global:Calls.Clear()
    $global:Cfg = @{
        connected = $true; dialog = $null; loggedIn = $true; loginErr = $null
        windows = @{ '12345' = @{ width = 2578; height = 1038; topLevel = $true } }; largest = 0
        read = { param($p)
            $d = @($p | ForEach-Object { [PSCustomObject]@{ path = $_; value = $(if ($global:Cfg.readValues -and $global:Cfg.readValues.ContainsKey($_)) { $global:Cfg.readValues[$_] } else { 7 }); type = 'INT'; reconnected = $false } })
            if (@($p).Count -eq 1) { [PSCustomObject]@{ success = $true; data = $d[0] } } else { [PSCustomObject]@{ success = $true; data = $d } } }
        open = { param($v, $f) [PSCustomObject]@{ opened = $true; command = $(if ($v -eq 'Watch') { 'PLC.PLCWatch1' } else { 'ItemOperations.OpenFile' }); error = $null } }
        capture = { param($path) [System.IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3)); [PSCustomObject]@{ width = 800; height = 600; sampledColors = 6; blank = $false } }
    }
}
function Out([string]$n) { Join-Path $tmp $n }

# --- A parameter checks ------------------------------------------------------------------------
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path @(' ')
Check 'A1 empty path -> INVALID_PARAMS' ($r.success -eq $false -and $r.error.code -eq 'INVALID_PARAMS') "$($r.error.code)"
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou
Check 'A2 Pou without PouFile -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS' -and $r.error.message -match 'PouFile') "$($r.error.message)"
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile (Out 'nofile.TcPOU')
Check 'A3 Pou file missing -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS') "$($r.error.code)"
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'x.jpg')
Check 'A4 OutPath not .png -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS') "$($r.error.code)"
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath 'rel.png'
Check 'A5 OutPath relative -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS') "$($r.error.code)"
Set-Content -LiteralPath (Out 'exists.png') -Value 'x'
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'exists.png')
Check 'A6 OutPath exists -> INVALID_PARAMS, file untouched' ($r.error.code -eq 'INVALID_PARAMS' -and (Get-Content -LiteralPath (Out 'exists.png')) -eq 'x') "$($r.error.code)"
$threw = $false
try { $null = Get-TcOnlineScreenshot -Path 'MAIN.a' -WatchIndex 5 } catch { $threw = $true }
Check 'A7 WatchIndex 5 rejected by ValidateRange' $threw ''

# --- B refusals --------------------------------------------------------------------------------
Reset-Cfg; $global:Cfg.connected = $false
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'b1.png')
Check 'B1 not connected -> NOT_CONNECTED + hint' ($r.error.code -eq 'NOT_CONNECTED' -and $r.error.hint -match 'Connect-TcIde') "$($r.error.code) $($r.error.hint)"

Reset-Cfg; $global:Cfg.dialog = @{ Title = 'Microsoft Visual Studio'; Text = 'Something happened'; Kind = 'unknown'; Buttons = @() }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'b2.png')
Check 'B2 modal dialog -> IDE_MODAL_DIALOG' ($r.error.code -eq 'IDE_MODAL_DIALOG') "$($r.error.code)"
Check 'B2 nothing read / opened / captured' (-not ($global:Calls -match '^(read|open|capture)') -and -not (Test-Path (Out 'b2.png'))) ($global:Calls -join ',')

Reset-Cfg; $global:Cfg.dialog = @{ ScanIncomplete = $true; Reason = 'timeout'; ProcessId = 4242; TimeoutSec = 5; ElapsedMs = 5000; PrepareMs = 0; Message = 'scan timed out' }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'b3.png')
Check 'B3 scan unfinished -> MODAL_SCAN_INCOMPLETE (unknown is not "no dialog")' ($r.error.code -eq 'MODAL_SCAN_INCOMPLETE') "$($r.error.code)"
Check 'B3 nothing opened' (-not ($global:Calls -match '^(read|open|capture)')) ($global:Calls -join ',')

Reset-Cfg; $global:Cfg.loggedIn = $false
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'b4.png')
Check 'B4 not logged in -> PLC_NOT_LOGGED_IN, loggedIn false' ($r.error.code -eq 'PLC_NOT_LOGGED_IN' -and $r.data.loggedIn -eq $false) "$($r.error.code)"
Check 'B4 hint names PlcLogin and says it never logs in' ($r.error.hint -match 'PlcLogin' -and $r.error.hint -match '不會自己登入') "$($r.error.hint)"
Check 'B4 no read, no open, no capture, no file, no forbidden call' (-not ($global:Calls -match '^(read|open|capture|FORBIDDEN)') -and -not (Test-Path (Out 'b4.png'))) ($global:Calls -join ',')

Reset-Cfg; $global:Cfg.loggedIn = $null; $global:Cfg.loginErr = 'IsLoggedIn: not readable'
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'b5.png')
Check 'B5 login state unknown -> PLC_NOT_LOGGED_IN (fail closed), loggedIn null' ($r.error.code -eq 'PLC_NOT_LOGGED_IN' -and $null -eq $r.data.loggedIn -and $r.data.loginStateError -match 'not readable') "$($r.error.code)"

Reset-Cfg
$global:Cfg.read = { param($p) [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'SYMBOL_NOT_FOUND'; message = 'no such symbol'; hint = 'h' } } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.nope' -OutPath (Out 'b6.png')
Check 'B6 single missing variable -> SYMBOL_NOT_FOUND + data.failed' ($r.error.code -eq 'SYMBOL_NOT_FOUND' -and @($r.data.failed).Count -eq 1 -and $r.data.failed[0].path -eq 'MAIN.nope') "$($r.error.code) $($r.data | ConvertTo-Json -Compress -Depth 4)"
Check 'B6 nothing opened / captured' (-not ($global:Calls -match '^(open|capture)') -and -not (Test-Path (Out 'b6.png'))) ($global:Calls -join ',')

Reset-Cfg
$global:Cfg.read = { param($p) [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'PARTIAL_READ_FAILED'; message = 'm' }; data = @(
    [PSCustomObject]@{ path = 'MAIN.a'; value = 1; type = 'INT' }, [PSCustomObject]@{ path = 'MAIN.nope'; error = 'no'; code = 'SYMBOL_NOT_FOUND'; hint = 'h' }) } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'MAIN.nope' -OutPath (Out 'b7.png')
Check 'B7 one of two missing -> SYMBOL_NOT_FOUND, only the missing one in data.failed' ($r.error.code -eq 'SYMBOL_NOT_FOUND' -and @($r.data.failed).Count -eq 1 -and $r.data.failed[0].path -eq 'MAIN.nope' -and $r.error.message -match '1 of 2') "$($r.error.message)"
Check 'B7 nothing opened' (-not ($global:Calls -match '^(open|capture)')) ($global:Calls -join ',')

# --- C view / capture failures -----------------------------------------------------------------
Reset-Cfg; $global:Cfg.open = { [PSCustomObject]@{ opened = $false; command = $null; error = 'ItemOperations.OpenFile : command not available' } }
$c1dir = Out 'c1'; $null = New-Item -ItemType Directory -Path $c1dir; $c1pou = Join-Path $c1dir 'MAIN.TcPOU'; Set-Content -LiteralPath $c1pou -Value '<x/>'
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'c1.png')
Check 'C1 view not opened -> ONLINE_VIEW_FAILED + reason' ($r.error.code -eq 'ONLINE_VIEW_FAILED' -and $r.data.error -match 'not available') "$($r.error.code)"
Check 'C1 no capture, no file' (-not ($global:Calls -match '^capture') -and -not (Test-Path (Out 'c1.png'))) ($global:Calls -join ',')

Reset-Cfg; & $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 0 } }; $script:TcIdeProcessId = 99999999; $script:TcIdeMainHwnd = 0 }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'c2.png')
Check 'C2 no window handle -> SCREENSHOT_FAILED reason no-window' ($r.error.code -eq 'SCREENSHOT_FAILED' -and $r.data.reason -eq 'no-window') "$($r.error.code) $($r.data.reason)"
& $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 12345 } }; $script:TcIdeProcessId = 4242 }

Reset-Cfg; $global:Cfg.capture = { param($path) Set-Content -LiteralPath $path -Value 'partial'; throw 'PrintWindow returned false' }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'c3.png')
Check 'C3 capture throws -> SCREENSHOT_FAILED capture-error, partial file removed' ($r.error.code -eq 'SCREENSHOT_FAILED' -and $r.data.reason -eq 'capture-error' -and -not (Test-Path (Out 'c3.png'))) "$($r.data.reason)"

Reset-Cfg; $global:Cfg.capture = { param($path) [System.IO.File]::WriteAllBytes($path, [byte[]](0)); [PSCustomObject]@{ width = 800; height = 600; sampledColors = 1; blank = $true } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'c4.png')
Check 'C4 blank image -> SCREENSHOT_FAILED blank, file removed' ($r.error.code -eq 'SCREENSHOT_FAILED' -and $r.data.reason -eq 'blank' -and -not (Test-Path (Out 'c4.png'))) "$($r.data.reason)"

# --- D success ---------------------------------------------------------------------------------
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'MAIN.b' -WatchIndex 2 -OutPath (Out 'd1.png')
Check 'D1 success' ($r.success -eq $true) ($r | ConvertTo-Json -Compress -Depth 5)
Check 'D1 image on disk, path returned' ((Test-Path (Out 'd1.png')) -and $r.data.imagePath -eq (Out 'd1.png') -and $r.data.width -eq 800) ''
Check 'D1 values as text for every variable, read after the shot' (@($r.data.values).Count -eq 2 -and $r.data.values[0].path -eq 'MAIN.a' -and $r.data.values[1].value -eq 7 -and $r.data.valuesReadAfterShot -eq $true -and $r.data.values[0].readAt) ''
Check 'D1 order: scan, loginstate, read, Watch shot, MAIN online shot, read' (($global:Calls -join ',') -eq 'scan,loginstate,read,open:Watch,capture:12345,open:Pou:MAIN.TcPOU,capture:12345,read') ($global:Calls -join ',')
Check 'D1 foregroundTouched false, loggedIn true, watchIndex 2, view Pou (Watch fallback)' ($r.data.foregroundTouched -eq $false -and $r.data.loggedIn -eq $true -and $r.data.watchIndex -eq 2 -and $r.data.view -eq 'Pou' -and $r.data.requestedView -eq 'Watch' -and $r.data.watchFallback -eq $true) ''
Check 'D1 read-only: no forbidden call' (-not ($global:Calls -match 'FORBIDDEN')) ($global:Calls -join ',')

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a'
Check 'D2 default OutPath under %TEMP%\TcAuto\screenshots, .png' ($r.success -eq $true -and $r.data.imagePath -like "$([System.IO.Path]::GetTempPath())TcAuto\screenshots\online-*.png") "$($r.data.imagePath)"
if ($r.success) { Remove-Item -LiteralPath $r.data.imagePath -Force -ErrorAction SilentlyContinue }

Reset-Cfg
$pou = Out 'MAIN.TcPOU'; Set-Content -LiteralPath $pou -Value '<x/>'
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $pou -OutPath (Out 'd3.png')
Check 'D3 Pou view: opened as Pou, watchIndex null' ($r.success -eq $true -and ($global:Calls -contains 'open:Pou:MAIN.TcPOU') -and $r.data.watchFallback -eq $false -and $r.data.requestedView -eq 'Pou' -and $null -eq $r.data.watchIndex) ($global:Calls -join ',')

# --- F #340 Watch fallback ---------------------------------------------------------------------
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'GVL_Module.bRun', 'GVL_Module.Arr[1].n' -OutPath (Out 'f1.png')
Check 'F1 success, view Pou, watchFallback + reason' ($r.success -and $r.data.view -eq 'Pou' -and $r.data.watchFallback -eq $true -and $r.data.watchFallbackReason -match 'PLC.AddWatch') ($r | ConvertTo-Json -Compress -Depth 5)
Check 'F1 Watch image kept as watchImagePath (f1-watch1.png), command PLC.PLCWatch1' ($r.data.watchImagePath -eq (Out 'f1-watch1.png') -and (Test-Path (Out 'f1-watch1.png')) -and $r.data.watchCommand -eq 'PLC.PLCWatch1') "$($r.data.watchImagePath)"
$imgs = @($r.data.images)
Check 'F1 one image per file in path order: MAIN -> OutPath, GVL_Module -> f1-2.png' ($imgs.Count -eq 2 -and [System.IO.Path]::GetFileName($imgs[0].file) -eq 'MAIN.TcPOU' -and $imgs[0].imagePath -eq (Out 'f1.png') -and (@($imgs[0].paths) -join ',') -eq 'MAIN.a,GVL_Module.Arr[1].n' -and [System.IO.Path]::GetFileName($imgs[1].file) -eq 'GVL_Module.TcGVL' -and $imgs[1].imagePath -eq (Out 'f1-2.png') -and (Test-Path (Out 'f1-2.png'))) ($imgs | ConvertTo-Json -Compress -Depth 4)
Check 'F1 imagePath = first image, nothing without a view, variablesInView true' ($r.data.imagePath -eq (Out 'f1.png') -and @($r.data.pathsWithoutView).Count -eq 0 -and @($r.data.values).Count -eq 3 -and $r.data.variablesInView -eq $true) ''

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'Lib_Thing.x' -OutPath (Out 'f2.png')
Check 'F2 a path without a file -> success for the rest, listed in pathsWithoutView' ($r.success -and (@($r.data.pathsWithoutView) -join ',') -eq 'Lib_Thing.x' -and @($r.data.images).Count -eq 1) ($r.data | ConvertTo-Json -Compress -Depth 4)

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'Lib_Thing.x', 'GVL_Boot.y' -OutPath (Out 'f3.png')
Check 'F3 no POU / GVL file (a _Boot copy does not count) -> VALUE_NOT_IN_VIEW, watchFallback, both paths listed' ($r.success -eq $false -and $r.error.code -eq 'VALUE_NOT_IN_VIEW' -and $r.data.watchFallback -eq $true -and (@($r.data.pathsWithoutView) -join ',') -eq 'Lib_Thing.x,GVL_Boot.y') ($r | ConvertTo-Json -Compress -Depth 5)
Check 'F3 no file left: neither the evidence image nor the Watch image, nothing opened' (-not (Test-Path (Out 'f3.png')) -and -not (Test-Path (Out 'f3-watch1.png')) -and -not ($global:Calls -match '^(open|capture)')) ($global:Calls -join ',')
Check 'F3 no values read after a failed shot' ((@($global:Calls | Where-Object { $_ -eq 'read' })).Count -eq 1) ($global:Calls -join ',')

Reset-Cfg; $global:Cfg.open = { param($v, $f) if ($v -eq 'Watch') { [PSCustomObject]@{ opened = $true; command = 'PLC.PLCWatch1'; error = $null } } else { [PSCustomObject]@{ opened = $false; command = 'ItemOperations.OpenFile'; error = 'cannot open' } } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'f4.png')
Check 'F4 POU view fails -> ONLINE_VIEW_FAILED, viewFailures names MAIN.TcPOU, Watch image removed' ($r.success -eq $false -and $r.error.code -eq 'ONLINE_VIEW_FAILED' -and [System.IO.Path]::GetFileName(@($r.data.viewFailures)[0].file) -eq 'MAIN.TcPOU' -and -not (Test-Path (Out 'f4-watch1.png'))) ($r | ConvertTo-Json -Compress -Depth 5)

Reset-Cfg; $global:Cfg.open = { param($v, $f) if ($v -eq 'Watch') { [PSCustomObject]@{ opened = $false; command = $null; error = 'PLC.PLCWatch1 : not available' } } else { [PSCustomObject]@{ opened = $true; command = 'ItemOperations.OpenFile'; error = $null } } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'f5.png')
Check 'F5 Watch cannot open -> still the POU image, watchError set, no watchImagePath' ($r.success -and $null -eq $r.data.watchImagePath -and $r.data.watchError.code -eq 'ONLINE_VIEW_FAILED' -and (Test-Path (Out 'f5.png'))) ($r.data | ConvertTo-Json -Compress -Depth 4)

Reset-Cfg
& $mod { Set-Item -Path function:script:Get-TcPlcProjectList -Value { param($SysManager) , @([PSCustomObject]@{ name = 'Plc1'; nodePath = 'TIPC^Plc1'; projectPath = 'TIPC^Plc1^Plc1 Project'; adsPort = 851; projectFile = $null }) } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'f6.png')
Check 'F6 .plcproj unknown -> VALUE_NOT_IN_VIEW (fail closed, no-source-file), no file' ($r.success -eq $false -and $r.error.code -eq 'VALUE_NOT_IN_VIEW' -and -not (Test-Path (Out 'f6.png')) -and -not (Test-Path (Out 'f6-watch1.png'))) "$($r.error.message)"

# --- G #340 capture window ------------------------------------------------------------------
& $mod { Set-Item -Path function:script:Get-TcPlcProjectList -Value { param($SysManager) , @([PSCustomObject]@{ name = 'Plc1'; nodePath = 'TIPC^Plc1'; projectPath = 'TIPC^Plc1^Plc1 Project'; adsPort = 851; projectFile = $global:PlcFile }) } }   # undo F6
& $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 0 } }; $script:TcIdeMainHwnd = 0 }
Reset-Cfg; $global:Cfg.windows = @{ '777' = @{ width = 199; height = 34; topLevel = $true }; '888' = @{ width = 2578; height = 1038; topLevel = $true } }; $global:Cfg.largest = 888
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'g1.png')
Check 'G1 DTE HWnd 0 -> the largest top-level window of the IDE process, used for every image' ($r.success -and $r.data.window.hwnd -eq 888 -and $r.data.window.source -eq 'process-largest' -and (@($global:Calls | Where-Object { $_ -like 'capture:*' }) -join ',') -eq 'capture:888,capture:888') (($global:Calls -join ',') + ' ' + ($r | ConvertTo-Json -Compress -Depth 4))

Reset-Cfg; $global:Cfg.windows = @{ '777' = @{ width = 199; height = 34; topLevel = $true } }; $global:Cfg.largest = 777
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'g2.png')
Check 'G2 only a 199x34 window -> SCREENSHOT_FAILED window-too-small, nothing captured, no file' ($r.success -eq $false -and $r.error.code -eq 'SCREENSHOT_FAILED' -and $r.data.reason -eq 'window-too-small' -and $r.data.window.width -eq 199 -and -not ($global:Calls -match '^capture') -and -not (Test-Path (Out 'g2.png'))) ($r | ConvertTo-Json -Compress -Depth 5)

& $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 777 } }; $script:TcIdeMainHwnd = 0 }
Reset-Cfg; $global:Cfg.windows = @{ '777' = @{ width = 199; height = 34; topLevel = $true }; '888' = @{ width = 2578; height = 1038; topLevel = $true } }; $global:Cfg.largest = 888
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'g3.png')
Check 'G3 a too small DTE window is skipped for the next candidate' ($r.success -and $r.data.window.hwnd -eq 888) ($r.data.window | ConvertTo-Json -Compress)

& $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 555 } }; $script:TcIdeMainHwnd = 0 }
Reset-Cfg; $global:Cfg.windows = @{ '555' = @{ width = 2578; height = 1038; topLevel = $false }; '888' = @{ width = 2000; height = 900; topLevel = $true } }; $global:Cfg.largest = 888
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'g4.png')
Check 'G4 a child window from DTE is not captured' ($r.success -and $r.data.window.hwnd -eq 888) ($r.data.window | ConvertTo-Json -Compress)

& $mod { $script:TcDte = [PSCustomObject]@{ MainWindow = [PSCustomObject]@{ HWnd = 12345 } }; $script:TcIdeProcessId = 4242 }
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'g5.png')
Check 'G5 DTE main window is first: source dte, 2578x1038' ($r.success -and $r.data.window.source -eq 'dte' -and $r.data.window.width -eq 2578) ($r.data.window | ConvertTo-Json -Compress)

# --- H #340 -ModalScanTimeoutSec -----------------------------------------------------------------
Reset-Cfg; $r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'h1.png')
Check 'H1 default retry budget 60' ($global:ScanBudget -eq 60) "budget=$global:ScanBudget"
Reset-Cfg; $global:Cfg.dialog = @{ ScanIncomplete = $true; Reason = 'timeout'; ProcessId = 4242; TimeoutSec = 20; ElapsedMs = 20000; PrepareMs = 0; Message = 'scan timed out' }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -ModalScanTimeoutSec 20 -OutPath (Out 'h2.png')
Check 'H2 -ModalScanTimeoutSec 20 passed on; incomplete -> MODAL_SCAN_INCOMPLETE, nothing opened' ($global:ScanBudget -eq 20 -and $r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and -not ($global:Calls -match '^(read|open|capture)')) ($global:Calls -join ',')
Check 'H2 hint names 20 and suggests 60; data.modalScanBudgetSec 20' ([string]$r.error.hint -match '-ModalScanTimeoutSec 20' -and [string]$r.error.hint -match '-ModalScanTimeoutSec 60' -and $r.data.modalScanBudgetSec -eq 20) ([string]$r.error.hint)
foreach ($bad in 0, 61) {
    $threw = $false
    try { $null = Get-TcOnlineScreenshot -Path 'MAIN.a' -ModalScanTimeoutSec $bad } catch { $threw = $true }
    Check "H3 -ModalScanTimeoutSec $bad refused" $threw ''
}

# --- I #340 which view shows a value ----------------------------------------------------------
Check 'I0 visible lines: 1038 px -> 30, 1228 px -> 40, 300 px -> 0' ((& $mod { Get-TcVisibleImplementationLines -WindowHeight 1038 }) -eq 30 -and (& $mod { Get-TcVisibleImplementationLines -WindowHeight 1228 }) -eq 40 -and (& $mod { Get-TcVisibleImplementationLines -WindowHeight 300 }) -eq 0) ''
function PV($r, [string]$p) { @($r.data.pathViews | Where-Object { $_.path -eq $p })[0] }

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Arr[1].n' -OutPath (Out 'i1.png')
$v = PV $r 'GVL_Module.Arr[1].n'
Check 'I1 array element of a GVL written with := on MAIN line 4 -> pou-line, MAIN image, variablesInView true' ($r.success -and $v.kind -eq 'pou-line' -and $v.line -eq 4 -and [System.IO.Path]::GetFileName($v.file) -eq 'MAIN.TcPOU' -and $v.inView -eq $true -and $r.data.variablesInView -eq $true -and $r.data.visibleImplementationLines -eq 30 -and ($global:Calls -contains 'open:Pou:MAIN.TcPOU') -and -not ($global:Calls -contains 'open:Pou:GVL_Module.TcGVL')) ($r.data | ConvertTo-Json -Compress -Depth 4)

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Arr[2].n', 'GVL_Module.Out[1].t' -OutPath (Out 'i2.png')
Check 'I2 only on the right of => and TcAuto did not launch this IDE -> output-not-adjusted, VALUE_NOT_IN_VIEW, nothing opened, no file' ($r.success -eq $false -and $r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Arr[2].n').reason -match '^output-not-adjusted: MAIN.TcPOU line 5 .*did not launch this IDE' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-not-adjusted: MAIN.TcPOU line 1 ' -and (@($r.data.pathsWithoutView) -join ',') -eq 'GVL_Module.Arr[2].n,GVL_Module.Out[1].t' -and -not ($global:Calls -match '^(open|capture)') -and -not (Test-Path (Out 'i2.png')) -and -not (Test-Path (Out 'i2-watch1.png'))) ($r | ConvertTo-Json -Compress -Depth 5)

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Cmt[1].n', 'GVL_Module.Cmt[2].n', 'GVL_Module.Arr[3].n', 'GVL_Module.Arr[1]' -OutPath (Out 'i3.png')
Check 'I3 comment / [i] is not [3] / prefix of a longer path -> not-written-in-a-pou' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and @($r.data.pathViews | Where-Object { $_.reason -match '^not-written-in-a-pou' }).Count -eq 4) ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Far[1].n' -OutPath (Out 'i4.png')
Check 'I4 written on line 40, a 1038 px window shows 1..30 -> line-not-visible, VALUE_NOT_IN_VIEW' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Far[1].n').reason -match '^line-not-visible: MAIN.TcPOU .*line 40.*1\.\.30') ($r.data.pathViews | ConvertTo-Json -Compress)
Reset-Cfg; $global:Cfg.windows = @{ '12345' = @{ width = 2578; height = 1228; topLevel = $true } }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Far[1].n' -OutPath (Out 'i4b.png')
Check 'I4 the same line in a 1228 px window (lines 1..40) -> in view' ($r.success -and (PV $r 'GVL_Module.Far[1].n').line -eq 40 -and $r.data.visibleImplementationLines -eq 40) ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Other[3].n', 'MAIN.fb.x' -OutPath (Out 'i5.png')
Check 'I5 another POU (FB_X, case-insensitive) and MAIN.fb.x relative to MAIN (line 2)' ($r.success -and [System.IO.Path]::GetFileName((PV $r 'GVL_Module.Other[3].n').file) -eq 'FB_X.TcPOU' -and (PV $r 'GVL_Module.Other[3].n').line -eq 1 -and (PV $r 'MAIN.fb.x').line -eq 2 -and [System.IO.Path]::GetFileName((PV $r 'MAIN.fb.x').file) -eq 'MAIN.TcPOU' -and @($r.data.images).Count -eq 2) ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Arr[1]' = [PSCustomObject]@{ n = 0 }; 'MAIN.fb' = [PSCustomObject]@{ x = 1 } }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.bRun', 'MAIN.fb' -OutPath (Out 'i6.png')
Check 'I6 struct value -> not-a-scalar in pathsWithoutView; GVL first level -> gvl-top-level; variablesInView false' ($r.success -and (PV $r 'MAIN.fb').reason -match '^not-a-scalar' -and (PV $r 'GVL_Module.bRun').kind -eq 'gvl-top-level' -and (@($r.data.pathsWithoutView) -join ',') -eq 'MAIN.fb' -and $r.data.variablesInView -eq $false -and @($r.data.images).Count -eq 1) ($r.data | ConvertTo-Json -Compress -Depth 4)

Reset-Cfg
$mainFile = Join-Path $plcDir 'POUs\MAIN.TcPOU'
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Arr[1].n', 'MAIN.a' -View Pou -PouFile $mainFile -OutPath (Out 'i7.png')
Check 'I7 View Pou: line 4 of -PouFile + its own declaration, one image' ($r.success -and (PV $r 'GVL_Module.Arr[1].n').line -eq 4 -and (PV $r 'MAIN.a').kind -eq 'pou-declaration' -and $r.data.variablesInView -eq $true -and @($r.data.images).Count -eq 1) ($r.data.pathViews | ConvertTo-Json -Compress)
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Other[3].n' -View Pou -PouFile $mainFile -OutPath (Out 'i8.png')
Check 'I8 View Pou looks only at -PouFile (FB_X is not used) -> VALUE_NOT_IN_VIEW, no file' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and -not ($global:Calls -match '^(open|capture)') -and -not (Test-Path (Out 'i8.png'))) ($r.data.pathViews | ConvertTo-Json -Compress)

# --- J #340 image freshness / settling / values ------------------------------------------------
Reset-Cfg
$global:Cfg.capture = { param($path) [System.IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3)); [PSCustomObject]@{ width = 800; height = 600; sampledColors = 6; blank = $false; settled = $true; frames = 5; settleMs = 1250; sha256 = 'aa11'; capturedAt = '2026-12-11T02:00:00.0000000+08:00' } }
& $mod { $script:TcOnlineCaptureLog = @() }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'j1.png')
$im = @($r.data.images)[0]
Check 'J1 image carries settled, frames, settleMs, sha256, capturedAt; imagesSettled true' ($r.success -and $im.settled -eq $true -and $im.frames -eq 5 -and $im.settleMs -eq 1250 -and $im.sha256 -eq 'aa11' -and $im.capturedAt -and $r.data.imagesSettled -eq $true) ($im | ConvertTo-Json -Compress)
Check 'J1 the Watch image is the same screen as an earlier capture -> sameImageAs names it; Watch note says it is taken before any view was opened' ($r.data.watchImage.sha256 -eq 'aa11' -and $null -eq $r.data.watchImage.sameImageAs -and $im.sameImageAs.imagePath -eq (Out 'j1-watch1.png') -and [string]$r.data.watchImageNote -match 'before this call opened') ($r.data | ConvertTo-Json -Compress -Depth 4)
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'j1b.png')
Check 'J1 the next call with the same pixels -> sameImageAs points at the last earlier capture (j1.png)' ($r.success -and $r.data.watchImage.sameImageAs.imagePath -eq (Out 'j1.png')) ($r.data.watchImage | ConvertTo-Json -Compress -Depth 3)

Reset-Cfg
$global:Cfg.capture = { param($path) [System.IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3)); [PSCustomObject]@{ width = 800; height = 600; sampledColors = 6; blank = $false; settled = $false; frames = 40; settleMs = 10000; sha256 = [guid]::NewGuid().ToString('N'); capturedAt = (Get-Date).ToString('o') } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -View Pou -PouFile $c1pou -OutPath (Out 'j2.png')
Check 'J2 still changing after 10 s -> success, imagesSettled false, images[].settled false' ($r.success -and $r.data.imagesSettled -eq $false -and @($r.data.images)[0].settled -eq $false) ($r.data | ConvertTo-Json -Compress -Depth 3)

Reset-Cfg
$global:Cfg.readValues = @{ 'MAIN.fb' = [int[]](1..5000) }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'MAIN.fb' -OutPath (Out 'j3.png')
$fbv = @($r.data.values | Where-Object { $_.path -eq 'MAIN.fb' })[0]
Check 'J3 struct (raw bytes) value omitted from data.values: value null, valueOmitted not-a-scalar; result stays small' ($r.success -and $null -eq $fbv.value -and $fbv.valueOmitted -eq 'not-a-scalar' -and ($r | ConvertTo-Json -Compress -Depth 8).Length -lt 20000) "$((($r | ConvertTo-Json -Compress -Depth 8).Length))"

Reset-Cfg
$global:ReadN = 0
$global:Cfg.read = { param($p)
    $global:ReadN++
    $d = @($p | ForEach-Object { [PSCustomObject]@{ path = $_; value = $(if ($_ -eq 'MAIN.b') { $global:ReadN } else { 7 }); type = 'INT' } })
    [PSCustomObject]@{ success = $true; data = $d } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'MAIN.b' -OutPath (Out 'j4.png')
Check 'J4 a value that changed between the reads before / after the shot -> unchangedAcrossShot false, valuesUnchangedAcrossShot false' ($r.success -and $r.data.valuesUnchangedAcrossShot -eq $false -and @($r.data.values | Where-Object { $_.path -eq 'MAIN.a' })[0].unchangedAcrossShot -eq $true -and @($r.data.values | Where-Object { $_.path -eq 'MAIN.b' })[0].unchangedAcrossShot -eq $false) ($r.data.values | ConvertTo-Json -Compress)
Reset-Cfg
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'j5.png')
Check 'J5 static values -> valuesUnchangedAcrossShot true' ($r.success -and $r.data.valuesUnchangedAcrossShot -eq $true) ''
Check 'J6 settle parameters: the saved frame >= 1 s after the view command, 3 identical frames 250 ms apart, at most 10 s' ((& $mod { "$script:TcCaptureSettleMinMs,$script:TcCaptureSettleFrames,$script:TcCaptureSettleIntervalMs,$script:TcCaptureSettleMaxMs" }) -eq '1000,3,250,10000') ''

# --- K #340 r3: settle loop over synthetic frames (WindowCapture4.SettleLoop, the real comparison code) ----------
& $mod { Initialize-TcWindowCapture }
$W = 100; $H = 60
function New-Frame([int]$Fill = 0x202020) { $f = New-Object int[] ($W * $H); for ($i = 0; $i -lt $f.Length; $i++) { $f[$i] = $Fill -bor 0xFF000000 }; , $f }
function Set-Box([int[]]$F, [int]$Left, [int]$Top, [int]$BW, [int]$BH, [int]$C) { $g = [int[]]$F.Clone(); for ($py = $Top; $py -lt $Top + $BH; $py++) { for ($px = $Left; $px -lt $Left + $BW; $px++) { $g[$py * $W + $px] = $C } }; , $g }
function Invoke-Settle([object[]]$Frames, [int]$MinMs = 1000, [int]$MaxMs = 10000) {
    # fake clock: every frame takes 250 ms; the last frame repeats when the list ends
    $global:SF = @{ i = 0; t = 0; list = $Frames }
    $grab = [Func[int[]]] { $k = [Math]::Min($global:SF.i, $global:SF.list.Count - 1); $global:SF.i++; , [int[]]$global:SF.list[$k] }
    $sleep = [Action[int]] { param($ms) $global:SF.t += $ms }
    $clock = [Func[long]] { [long]$global:SF.t }
    $r = [TcAutomation.WindowCapture4]::SettleLoop($grab, $sleep, $clock, $W, $MinMs, $MaxMs, 250, 3).Split(',')
    [PSCustomObject]@{ settled = ($r[0] -eq '1'); frames = [int]$r[1]; ms = [int]$r[2]; blinks = [int]$r[3]; lastChange = $r[4] }
}
$base = New-Frame
$caretOn = Set-Box $base 40 20 2 19 0xFFFFFF
$alphaNoise = [int[]]$base.Clone(); for ($i = 0; $i -lt $alphaNoise.Length; $i += 7) { $alphaNoise[$i] = $alphaNoise[$i] -band 0x00FFFFFF }
$valueCell = Set-Box $base 10 30 40 15 0xC0C0C0
$icon = Set-Box $base 60 5 30 30 0x3399FF

$k = Invoke-Settle @($base)
Check 'K1 static frames -> settled after 1 s, 5 frames, no blink' ($k.settled -and $k.frames -eq 5 -and $k.ms -eq 1000 -and $k.blinks -eq 0) ($k | ConvertTo-Json -Compress)
$k = Invoke-Settle (@($base, $caretOn) * 30)
Check 'K2 a caret (2 x 19 px) blinking every frame -> settled, blinks counted (r3: never settled before)' ($k.settled -and $k.frames -le 6 -and $k.blinks -gt 0) ($k | ConvertTo-Json -Compress)
$k = Invoke-Settle (@($base, $icon) * 30)
Check 'K3 a 30 x 30 icon blinking A-B-A -> settled (back to the frame before the last)' ($k.settled -and $k.frames -le 7) ($k | ConvertTo-Json -Compress)
$k = Invoke-Settle (@($base, $alphaNoise) * 30)
Check 'K4 only the alpha byte differs -> no change at all' ($k.settled -and $k.blinks -eq 0 -and $k.frames -eq 5) ($k | ConvertTo-Json -Compress)
$k = Invoke-Settle @($base, $base, $base, $valueCell)
Check 'K5 a 40 x 15 value cell changes (<???> -> FALSE) at 750 ms -> waits for 3 steady frames after it, lastChange names the box' ($k.settled -and $k.frames -eq 6 -and $k.lastChange -eq '600:10:30:40:15') ($k | ConvertTo-Json -Compress)
$live = @(); for ($n = 0; $n -lt 60; $n++) { $live += , (Set-Box $base 10 30 40 15 (0x101010 * ($n % 15 + 1))) }
$k = Invoke-Settle $live
Check 'K6 a value cell that keeps changing -> not settled after 10 s, 41 frames, lastChange set' ((-not $k.settled) -and $k.ms -ge 10000 -and $k.frames -eq 41 -and $k.lastChange -like '600:10:30:40:15') ($k | ConvertTo-Json -Compress)
$d = [TcAutomation.WindowCapture4]::Diff($base, $caretOn, $W)
Check 'K7 Diff: 38 px in a 2 x 19 box at 40,20; IsSteady true; a 40 x 15 box is not steady' (($d -join ',') -eq '38,40,20,2,19' -and [TcAutomation.WindowCapture4]::IsSteady($d) -and -not [TcAutomation.WindowCapture4]::IsSteady([TcAutomation.WindowCapture4]::Diff($base, $valueCell, $W))) ($d -join ',')
Check 'K8 pixel hash ignores the alpha byte' ([TcAutomation.WindowCapture4]::PixelHash($base) -eq [TcAutomation.WindowCapture4]::PixelHash($alphaNoise)) ''

# --- L #340 => with MonitoringStringLength ------------------------------------------------------
function Set-Monitoring($State) { & $mod { param($s) $script:TcMonitoringOptState = $s } $State }
$utc = '20261210185923846'   # 17 characters, STRING(20) of PR #355 Verify r3 (MAIN line 1)
Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Out[1].t' = $utc }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Out[1].t' -OutPath (Out 'l1.png')
$v = PV $r 'GVL_Module.Out[1].t'
Check 'L1 TcAuto set 80 for this IDE, 17-character STRING on the right of => on MAIN line 1 -> pou-output-line, image, variablesInView' ($r.success -and $v.kind -eq 'pou-output-line' -and $v.line -eq 1 -and $v.inView -and $v.valueLength -eq 17 -and $v.monitoringStringLength -eq 80 -and $r.data.variablesInView -and $r.data.monitoringStringLength.known -and $r.data.monitoringStringLength.effectiveLength -eq 80 -and (Test-Path (Out 'l1.png')) -and ($global:Calls -contains 'open:Pou:MAIN.TcPOU')) ($r.data | ConvertTo-Json -Compress -Depth 4)

Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Out[1].t' = $utc }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 10; adjusted = $false; value = $null; reason = 'other-ide-running: TcXaeShell 777' })
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Out[1].t' -OutPath (Out 'l2.png')
Check 'L2 known length 10, value 17 characters -> output-truncated (17 / 10), VALUE_NOT_IN_VIEW, nothing opened, no file' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-truncated: MAIN.TcPOU line 1 .*17 characters.*first 10' -and -not ($global:Calls -match '^(open|capture)') -and -not (Test-Path (Out 'l2.png'))) ($r | ConvertTo-Json -Compress -Depth 5)

Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Out[1].t' = '2026' }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 5555; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Out[1].t' -OutPath (Out 'l3.png')
Check 'L3 the 80 belongs to another IDE pid (5555, connected 4242) -> output-not-adjusted naming both pids, even for a short value' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-not-adjusted: .*IDE pid 5555, not to the connected IDE 4242' -and -not (Test-Path (Out 'l3.png'))) ((PV $r 'GVL_Module.Out[1].t') | ConvertTo-Json -Compress)

Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Out[1].t' = [double]1.5 }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Out[1].t' -OutPath (Out 'l4.png')
Check 'L4 REAL on the right of => -> output-not-comparable (rounded on screen), no file' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-not-comparable' -and -not (Test-Path (Out 'l4.png'))) ((PV $r 'GVL_Module.Out[1].t') | ConvertTo-Json -Compress)

# the value read after the shot differs from the one before: the picture cannot be matched to it
Reset-Cfg; $global:ReadN = 0
$global:Cfg.read = { param($p)
    $global:ReadN++
    $val = if ($global:ReadN -eq 1) { '20261210185923846' } else { $global:Cfg.secondValue }
    [PSCustomObject]@{ success = $true; data = [PSCustomObject]@{ path = [string]@($p)[0]; value = $val; type = 'STRING(20)'; reconnected = $false } } }
$global:Cfg.secondValue = '20261210185950066'
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Out[1].t' -OutPath (Out 'l5.png')
Check 'L5 value changed across the shot -> output-changed-across-shot, VALUE_NOT_IN_VIEW, the image is removed' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-changed-across-shot' -and ($global:Calls -contains 'open:Pou:MAIN.TcPOU') -and -not (Test-Path (Out 'l5.png'))) ($r | ConvertTo-Json -Compress -Depth 5)

Reset-Cfg; $global:Cfg.readValues = @{ 'GVL_Module.Out[1].t' = $utc; 'GVL_Module.Arr[1].n' = 3 }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 10; adjusted = $false; value = $null; reason = 'already-large-enough' })
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.Arr[1].n', 'GVL_Module.Out[1].t' -OutPath (Out 'l6.png')
Check 'L6 one := path in view, the => path truncated -> success, the => path in pathsWithoutView, variablesInView false' ($r.success -and (PV $r 'GVL_Module.Arr[1].n').kind -eq 'pou-line' -and (PV $r 'GVL_Module.Out[1].t').reason -match '^output-truncated' -and (@($r.data.pathsWithoutView) -join ',') -eq 'GVL_Module.Out[1].t' -and $r.data.variablesInView -eq $false) ($r.data.pathViews | ConvertTo-Json -Compress)
Set-Monitoring $null

# --- N #340 PR #355 Verify r8 ------------------------------------------------------------------
function Set-Read([hashtable]$Values, [hashtable]$Types = @{}, [hashtable]$After = $null) {
    $global:ReadN = 0; $global:RV = @{ v = $Values; t = $Types; a = $After }
    $global:Cfg.read = { param($p)
        $global:ReadN++
        $src = if ($global:ReadN -gt 1 -and $null -ne $global:RV.a) { $global:RV.a } else { $global:RV.v }
        $d = @($p | ForEach-Object { [PSCustomObject]@{ path = $_; value = $(if ($src.ContainsKey($_)) { $src[$_] } else { 7 }); type = $(if ($global:RV.t.ContainsKey($_)) { $global:RV.t[$_] } else { 'INT' }); reconnected = $false } })
        if (@($p).Count -eq 1) { [PSCustomObject]@{ success = $true; data = $d[0] } } else { [PSCustomObject]@{ success = $true; data = $d } } }
}
$s30 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123'
Reset-Cfg; Set-Read @{ 'GVL_Module.sName' = $s30; 'GVL_Module.bRun' = $true; 'GVL_Module.n5' = 12345 } @{ 'GVL_Module.sName' = 'STRING(80)'; 'GVL_Module.bRun' = 'BOOL'; 'GVL_Module.n5' = 'DINT' }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.sName', 'GVL_Module.bRun', 'GVL_Module.n5' -OutPath (Out 'n1.png')
Check 'N1 GVL table: a 30-character STRING -> declaration-value-cut (32 shown, 7 with the quotes); TRUE and 12345 still gvl-top-level' ($r.success -and (PV $r 'GVL_Module.sName').reason -match '^declaration-value-cut: the value is shown as 32 characters.*shows 7 with the quotes; no implementation line writes it' -and (PV $r 'GVL_Module.bRun').kind -eq 'gvl-top-level' -and (PV $r 'GVL_Module.n5').kind -eq 'gvl-top-level' -and (@($r.data.pathsWithoutView) -join ',') -eq 'GVL_Module.sName') ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.s' = $s30 } @{ 'PRG_P.s' = 'STRING(80)' }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_P.s' -OutPath (Out 'n2.png')
$v = PV $r 'PRG_P.s'
Check 'N2 first-level STRING too long for the declaration table, written on the right of => on line 1, length 80 known -> pou-output-line' ($r.success -and $v.kind -eq 'pou-output-line' -and $v.line -eq 1 -and $v.valueLength -eq 30 -and [System.IO.Path]::GetFileName($v.file) -eq 'PRG_P.TcPOU') ($v | ConvertTo-Json -Compress)

Set-Monitoring $null
$r = Get-TcOnlineScreenshot -Path 'PRG_P.s' -OutPath (Out 'n3.png')
Check 'N3 same, TcAuto did not set the length -> declaration-value-cut; implementation: output-not-adjusted, VALUE_NOT_IN_VIEW, no file' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'PRG_P.s').reason -match '^declaration-value-cut: .*; implementation: output-not-adjusted: PRG_P.TcPOU line 1' -and -not (Test-Path (Out 'n3.png'))) ((PV $r 'PRG_P.s') | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.t' = $s30 } @{ 'PRG_P.t' = 'STRING(80)' }
$r = Get-TcOnlineScreenshot -Path 'PRG_P.t' -OutPath (Out 'n4.png')
Check 'N4 := line, 30 characters, length not set (editor default 10) -> line-value-cut' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'PRG_P.t').reason -match 'line-value-cut: PRG_P.TcPOU line 2 .*30 characters.*first 10') ((PV $r 'PRG_P.t') | ConvertTo-Json -Compress)
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_P.t' -OutPath (Out 'n4b.png')
Check 'N4 the same with 80 -> pou-line 2' ($r.success -and (PV $r 'PRG_P.t').kind -eq 'pou-line' -and (PV $r 'PRG_P.t').line -eq 2) ((PV $r 'PRG_P.t') | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.aS[1]' = 'abc' } @{ 'PRG_P.aS[1]' = 'STRING(300)' }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 255; adjusted = $true; value = 255; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_P.aS[1]' -OutPath (Out 'n5.png')
Check 'N5 length 255: two STRING boxes of ~2075 px push the box right of => past a 2578 px window -> output-off-screen, no file' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'PRG_P.aS[1]').reason -match '^output-off-screen: PRG_P.TcPOU line 3 .*x 4\d{3}, the window shows up to 2518' -and -not (Test-Path (Out 'n5.png'))) ((PV $r 'PRG_P.aS[1]') | ConvertTo-Json -Compress)
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_P.aS[1]' -OutPath (Out 'n5b.png')
Check 'N5 the same at 80 -> pou-output-line 3' ($r.success -and (PV $r 'PRG_P.aS[1]').kind -eq 'pou-output-line' -and (PV $r 'PRG_P.aS[1]').line -eq 3) ((PV $r 'PRG_P.aS[1]') | ConvertTo-Json -Compress)
$e = & $mod { Measure-TcInlineBoxRightEdge -Prefix '_Probe(sOut => aS[1]' -MonitoringLength 80 }
$e2 = & $mod { Measure-TcInlineBoxRightEdge -Prefix "`tIF bRun THEN fb(x => T#1s" -MonitoringLength 10 }
Check 'N6 estimate (Verify r10 constants): _Probe(sOut => aS[1] at 80 = 524 + 9.0 x 20 + 2 x 673.6 = 2052; a tab is 4 columns, IF / THEN / a call / T#1s get no box' ($e -eq 2052 -and $e2 -eq [Math]::Ceiling(524 + 9.0 * 29 + 2 * (7.983 * 10 + 35))) "e=$e e2=$e2"

Reset-Cfg; Set-Read @{ 'GVL_Module.sName' = 'ab' } @{ 'GVL_Module.sName' = 'STRING(80)' } @{ 'GVL_Module.sName' = $s30 }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.sName' -OutPath (Out 'n7.png')
Check 'N7 short before the shot (4 shown), 30 characters after it -> declaration-value-cut after the shot, VALUE_NOT_IN_VIEW, image removed' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.sName').reason -match '^declaration-value-cut: the value read after the shot' -and -not (Test-Path (Out 'n7.png'))) ((PV $r 'GVL_Module.sName') | ConvertTo-Json -Compress)
Set-Monitoring $null

Reset-Cfg; $global:Cfg.read = { param($p) [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'NOT_CONNECTED'; message = 'not connected'; hint = 'h' } } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a' -OutPath (Out 'n8.png')
Check 'N8 no ADS connection -> NOT_CONNECTED with the ConnectAds hint (was SYMBOL_NOT_FOUND), nothing opened' ($r.error.code -eq 'NOT_CONNECTED' -and [string]$r.error.hint -match 'Connect-TcAds' -and @($r.data.failed).Count -eq 1 -and -not ($global:Calls -match '^(open|capture)')) ($r | ConvertTo-Json -Compress -Depth 4)
Reset-Cfg; $global:Cfg.read = { param($p) [PSCustomObject]@{ success = $false; data = @(
    [PSCustomObject]@{ path = 'MAIN.a'; error = 'nc'; code = 'NOT_CONNECTED' }, [PSCustomObject]@{ path = 'MAIN.nope'; error = 'no'; code = 'SYMBOL_NOT_FOUND' }) } }
$r = Get-TcOnlineScreenshot -Path 'MAIN.a', 'MAIN.nope' -OutPath (Out 'n8b.png')
Check 'N8 mixed NOT_CONNECTED / SYMBOL_NOT_FOUND -> SYMBOL_NOT_FOUND, both in data.failed' ($r.error.code -eq 'SYMBOL_NOT_FOUND' -and @($r.data.failed).Count -eq 2) ($r | ConvertTo-Json -Compress -Depth 4)

# --- P #340 PR #355 Verify r10 ----------------------------------------------------------------
$fq = & $mod { param($t) Find-TcExpressionLine -Text $t -Expression 'sOut' } "_P(sOut => sOut);`r`n_P(sIn := sIn, sOut => x);`r`nsOut := 1;"
$fi = & $mod { param($t) Find-TcExpressionLine -Text $t -Expression 'sIn' } "_P(sIn := sIn);`r`n_P( sIn:=a);`r`nsIn := 2;"
Check 'P1 formal parameter names are skipped: (sOut => sOut) is an output on line 1 only, line 2 has sOut only as a name, line 3 := counts; (sIn := sIn) counts the right side, ( sIn:=a) does not' ((@($fq.unusable) -join ',') -eq '1' -and (@($fq.usable) -join ',') -eq '3' -and @($fq.hits).Count -eq 2 -and (@($fi.usable) -join ',') -eq '1,3' -and @($fi.hits).Count -eq 2) ("q=" + ($fq | ConvertTo-Json -Compress -Depth 3) + " i=" + ($fi | ConvertTo-Json -Compress -Depth 3))

Reset-Cfg; Set-Read @{ 'PRG_Q.sOut' = $s30 } @{ 'PRG_Q.sOut' = 'STRING(80)' }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_Q.sOut' -OutPath (Out 'p2.png')
$v = PV $r 'PRG_Q.sOut'
Check 'P2 _P(sOut => sOut) with a long first-level STRING -> pou-output-line 1 (not pou-line), fallbackFrom = declaration-value-cut' ($r.success -and $v.kind -eq 'pou-output-line' -and $v.line -eq 1 -and [string]$v.fallbackFrom -match '^declaration-value-cut: the value is shown as 32 characters') ($v | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.t' = $s30 } @{ 'PRG_P.t' = 'STRING(80)' }
$r = Get-TcOnlineScreenshot -Path 'PRG_P.t' -OutPath (Out 'p3.png')
$v = PV $r 'PRG_P.t'
Check 'P3 := line used instead of the declaration table -> pou-line with fallbackFrom' ($r.success -and $v.kind -eq 'pou-line' -and [string]$v.fallbackFrom -match '^declaration-value-cut') ($v | ConvertTo-Json -Compress)
Reset-Cfg; Set-Read @{ 'GVL_Module.bRun' = $true } @{ 'GVL_Module.bRun' = 'BOOL' }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.bRun' -OutPath (Out 'p3b.png')
Check 'P3 a short value in the declaration table has no fallbackFrom' ($r.success -and (PV $r 'GVL_Module.bRun').kind -eq 'gvl-top-level' -and $null -eq (PV $r 'GVL_Module.bRun').PSObject.Properties['fallbackFrom']) ((PV $r 'GVL_Module.bRun') | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.aS[1]' = ('x' * 90) } @{ 'PRG_P.aS[1]' = 'STRING(300)' }
$r = Get-TcOnlineScreenshot -Path 'PRG_P.aS[1]' -OutPath (Out 'p4.png')
Check 'P4 output-truncated -> VALUE_NOT_IN_VIEW, the hint names the pathViews reasons, not DTE' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and [string]$r.error.hint -match 'output-truncated' -and [string]$r.error.hint -notmatch 'DTE' -and (PV $r 'PRG_P.aS[1]').reason -match '^output-truncated') ($r.error | ConvertTo-Json -Compress)
Set-Monitoring $null

# --- Q #340 PR #355 Verify r11 ----------------------------------------------------------------
Reset-Cfg; Set-Read @{ 'GVL_Module.sD' = 'ABCDE'; 'GVL_Module.sE' = 'ABCDEF'; 'GVL_Module.n6' = 123456; 'GVL_Module.n7' = 1234567; 'GVL_Module.nNeg' = -12345 } @{ 'GVL_Module.sD' = 'STRING(20)'; 'GVL_Module.sE' = 'STRING(20)'; 'GVL_Module.n6' = 'DINT'; 'GVL_Module.n7' = 'DINT'; 'GVL_Module.nNeg' = 'DINT' }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.sD', 'GVL_Module.sE', 'GVL_Module.n6', 'GVL_Module.n7', 'GVL_Module.nNeg' -OutPath (Out 'q1.png')
Check 'Q1 declaration table: ''ABCDE'' (7 shown) and 123456 / -12345 (6) are whole; ''ABCDEF'' (8) and 1234567 (7) are declaration-value-cut' ($r.success -and (PV $r 'GVL_Module.sD').kind -eq 'gvl-top-level' -and (PV $r 'GVL_Module.sD').valueLength -eq 7 -and (PV $r 'GVL_Module.n6').kind -eq 'gvl-top-level' -and (PV $r 'GVL_Module.nNeg').kind -eq 'gvl-top-level' -and (PV $r 'GVL_Module.sE').reason -match '^declaration-value-cut: the value is shown as 8 characters.*shows 7 with the quotes' -and (PV $r 'GVL_Module.n7').reason -match '^declaration-value-cut: the value is shown as 7 characters.*shows 6;' -and (@($r.data.pathsWithoutView) -join ',') -eq 'GVL_Module.sE,GVL_Module.n7') ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'GVL_Module.sD' = 'ABCDE'; 'GVL_Module.n6' = 123456 } @{ 'GVL_Module.sD' = 'STRING(20)'; 'GVL_Module.n6' = 'DINT' } @{ 'GVL_Module.sD' = 'ABCDEF'; 'GVL_Module.n6' = 1234567 }
$r = Get-TcOnlineScreenshot -Path 'GVL_Module.sD', 'GVL_Module.n6' -OutPath (Out 'q2.png')
Check 'Q2 after the shot one character more (''ABCDEF'', 1234567) -> declaration-value-cut after the shot, VALUE_NOT_IN_VIEW' ($r.error.code -eq 'VALUE_NOT_IN_VIEW' -and (PV $r 'GVL_Module.sD').reason -match '^declaration-value-cut: the value read after the shot is shown as 8 characters.*shows 7' -and (PV $r 'GVL_Module.n6').reason -match '^declaration-value-cut: the value read after the shot is shown as 7 characters.*shows 6' -and -not (Test-Path (Out 'q2.png'))) ($r.data.pathViews | ConvertTo-Json -Compress)

Reset-Cfg; Set-Read @{ 'PRG_P.aS[1]' = 'abc'; 'PRG_P.t' = $s30 } @{ 'PRG_P.aS[1]' = 'STRING(300)'; 'PRG_P.t' = 'STRING(80)' }
Set-Monitoring ([PSCustomObject]@{ ideProcessId = 4242; effectiveLength = 80; adjusted = $true; value = 80; reason = $null })
$r = Get-TcOnlineScreenshot -Path 'PRG_P.aS[1]', 'PRG_P.t' -OutPath (Out 'q3.png')
$eOut = & $mod { Measure-TcInlineBoxRightEdge -Prefix '_P(sOut => aS[1]' -MonitoringLength 80 }
$eLine = & $mod { Measure-TcInlineBoxRightEdge -Prefix 't' -MonitoringLength 80 }
Check 'Q3 estimatedValueRightPx on a pou-output-line and a pou-line entry = Measure-TcInlineBoxRightEdge of that line' ($r.success -and (PV $r 'PRG_P.aS[1]').estimatedValueRightPx -eq $eOut -and (PV $r 'PRG_P.t').estimatedValueRightPx -eq $eLine -and $eOut -gt 0) ("eOut=$eOut eLine=$eLine " + (($r.data.pathViews | ForEach-Object { "$($_.path)=$($_.estimatedValueRightPx)" }) -join ' '))
Set-Monitoring $null

$t = { param($e) & $mod { param($x) ConvertTo-TcInlineValueText -Entry $x } $e }
Check 'L7 inline text: BOOL -> TRUE, DINT -> invariant digits, STRING as is, enum / LREAL / error -> not comparable' (
    (& $t ([PSCustomObject]@{ path = 'a'; value = $true; type = 'BOOL' })) -eq 'TRUE' -and
    (& $t ([PSCustomObject]@{ path = 'a'; value = [int]-2147483648; type = 'DINT' })) -eq '-2147483648' -and
    (& $t ([PSCustomObject]@{ path = 'a'; value = 'abc'; type = 'STRING(80)' })) -eq 'abc' -and
    $null -eq (& $t ([PSCustomObject]@{ path = 'a'; value = 2; name = 'eRun'; type = 'E_State' })) -and
    $null -eq (& $t ([PSCustomObject]@{ path = 'a'; value = [double]2; type = 'LREAL' })) -and
    $null -eq (& $t ([PSCustomObject]@{ path = 'a'; error = 'x' }))) ''

# --- E exports and source guard ----------------------------------------------------------------
Check 'E1 cmdlet exported' ($null -ne (Get-Command -Module TwinCATAutomation -Name Get-TcOnlineScreenshot -ErrorAction SilentlyContinue)) ''
Check 'E2 private helpers not exported' ($null -eq (Get-Command -Module TwinCATAutomation -Name Open-TcOnlineView -ErrorAction SilentlyContinue)) ''
$cmdText = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Public\Get-TcOnlineScreenshot.ps1')) + (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\OnlineScreenshot.ps1'))
$cmdText = [regex]::Replace($cmdText, '(?s)<#.*?#>', ''); $cmdText = [regex]::Replace($cmdText, '(?m)^\s*#.*$', '')
Check 'E3 source has no write / login / force / foreground API' ($cmdText -notmatch '(?i)Write-TcVariable|WriteSymbol|Enter-TcPlcOnline|\.Login\(|SetForegroundWindow|ShowWindow|BringWindowToTop|Activate\(\)|SendKeys') ''

Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
"failed: $fail"
exit $fail
