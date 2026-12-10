# Unit: #352 the pre-build modal-dialog gate of Build-TcProject uses -ModalScanTimeoutSec (default 60)
# for its retry scan instead of the fixed 15 s of #230, and still fails closed. No IDE / runtime needed.
# Real machine (2026-12-10, G16, VS2022 4026, visible IDE, UmRT AI2): Polar2 needed 11.8-16.7 s per scan
# for 1-2 min after ConnectIde / SetTarget, a small solution 0.24-0.56 s; the 15 s gate returned
# MODAL_SCAN_INCOMPLETE while a 60 s gate completed in 16.3 s without a dialog.
#   B1  default: the retry budget is 60 s; an incomplete scan -> MODAL_SCAN_INCOMPLETE, nothing after the gate runs
#   B2  -ModalScanTimeoutSec 20 is passed on; the hint names it and suggests 60
#   B3  a dialog -> IDE_MODAL_DIALOG, nothing after the gate runs
#   B4  no dialog -> the build goes on past the gate
#   B5  -ModalScanTimeoutSec outside 1..60 is refused by the parameter binder
#   B6  a completed real scan records its timing (Find-TcIdeModalDialog), Get-TcIdeModalDialog reports data.scanMs
#   powershell.exe -NoProfile -File tests/Unit/build-modal-scan-budget-352.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 400) { $Detail = $Detail.Substring(0, 400) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}

# Mocks: the gate returns $global:GateResult ('none' | 'dialog' | 'timeout'); the first step after the
# gate (Get-TcResetRequiredGuard) records that the build went past the gate and stops the call.
& $mod {
    function script:Assert-TcConnection { }
    function script:Get-TcSysManager { [PSCustomObject]@{ Mock = $true } }
    function script:Find-TcIdeModalDialogColdRetry {
        [CmdletBinding()] param([int]$RetryTimeoutSec = 15, [int]$ProcessId = 0)
        $global:GateBudget = $RetryTimeoutSec
        $script:TcLastModalScanRetried = $true
        switch ($global:GateResult) {
            'none' { return $null }
            'dialog' { return @{ Title = 'License'; Text = 'license not found'; Hwnd = 1; Buttons = @() } }
            default { return (New-TcModalScanIncomplete -ProcessId 4242 -Reason 'timeout' -TimeoutSec $RetryTimeoutSec -ElapsedMs ($RetryTimeoutSec * 1000) -Message 'mock') }
        }
    }
    function script:Get-TcResetRequiredGuard { $global:PastGate = $true; throw 'UT-STOP after the gate' }
}
function RunBuild([string]$Gate, [hashtable]$Params = @{}) {
    $global:GateResult = $Gate; $global:GateBudget = $null; $global:PastGate = $false
    try { return (Build-TcProject @Params) }
    catch { if ($_.Exception.Message -match 'UT-STOP') { return $null }; throw }
}

$r = RunBuild 'timeout'
Check 'B1 default retry budget 60 s' ($global:GateBudget -eq 60) "budget=$global:GateBudget"
Check 'B1 incomplete -> MODAL_SCAN_INCOMPLETE, scanComplete false, not built' ($r.success -eq $false -and $r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $r.data.scanComplete -eq $false -and -not $global:PastGate) "code=$($r.error.code) past=$global:PastGate"
Check 'B1 hint names the budget (-ModalScanTimeoutSec 60) and keeps the general rescan advice' ([string]$r.error.hint -match '-ModalScanTimeoutSec 60' -and [string]$r.error.hint -match 'Get-TcIdeModalDialog') ([string]$r.error.hint)

$r = RunBuild 'timeout' @{ ModalScanTimeoutSec = 20 }
Check 'B2 -ModalScanTimeoutSec 20 is the retry budget' ($global:GateBudget -eq 20) "budget=$global:GateBudget"
Check 'B2 hint: this run used 20, suggests 60' ($r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and [string]$r.error.hint -match '-ModalScanTimeoutSec 20' -and [string]$r.error.hint -match '-ModalScanTimeoutSec 60') ([string]$r.error.hint)

$r = RunBuild 'dialog'
Check 'B3 dialog -> IDE_MODAL_DIALOG, not built' ($r.error.code -eq 'IDE_MODAL_DIALOG' -and $r.data.dialogTitle -eq 'License' -and -not $global:PastGate) "code=$($r.error.code) past=$global:PastGate"

$r = RunBuild 'none'
Check 'B4 no dialog -> past the gate' ($global:PastGate -eq $true -and $global:GateBudget -eq 60) "past=$global:PastGate"

foreach ($bad in 0, 61) {
    $threw = $false
    try { $null = Build-TcProject -ModalScanTimeoutSec $bad } catch { $threw = $true }
    Check "B5 -ModalScanTimeoutSec $bad refused" $threw ''
}

# B6: real scan of this (window-less) PowerShell process: completes without a dialog and records its timing
$d = & $mod { param($p) Find-TcIdeModalDialog -ProcessId $p -TimeoutSec 20 } $PID
$tm = & $mod { $script:TcLastModalScanTiming }
$inc = & $mod { param($x) Test-TcModalScanIncomplete $x } $d
if ($inc) {
    Check 'B6 real scan of this process completed (skipped: scan incomplete on this machine)' $true "reason=$($d.Reason)"
}
else {
    Check 'B6 completed scan records ProcessId / ScanMs / PrepareMs / TimeoutSec' ($null -ne $tm -and [int]$tm.ProcessId -eq $PID -and $tm.ScanMs -ge 0 -and $tm.PrepareMs -ge 0 -and $tm.TimeoutSec -eq 20) ($tm | ConvertTo-Json -Compress)
    $g = Get-TcIdeModalDialog -ProcessId $PID -TimeoutSec 20
    Check 'B6 Get-TcIdeModalDialog reports data.scanMs / prepareMs' ($g.success -and $g.data.scanComplete -and $null -ne $g.data.scanMs -and $null -ne $g.data.prepareMs) ($g.data | ConvertTo-Json -Compress)
}
# an unknown process: nothing scanned -> no timing
$null = & $mod { Find-TcIdeModalDialog -ProcessId 999999 -TimeoutSec 5 }
Check 'B6 nothing scanned -> no timing left from the previous scan' ($null -eq (& $mod { $script:TcLastModalScanTiming })) ''

"failed: $fail"
exit $fail
