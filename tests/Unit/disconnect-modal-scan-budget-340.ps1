# Unit: #340 the modal-dialog gate of Disconnect-TcIde -Quit is the one of Build-TcProject (#352): 5 s first and,
# when that ran out of time, once more up to -ModalScanTimeoutSec (default 60) instead of a single fixed 5 s scan.
# Still fail closed. No IDE / runtime needed.
# Real machine (2026-12-10, G16, TcXaeShell 4026.22, visible IDE after a PLC session, UmRT_Default): one scan
# took 9.7 s, so DisconnectIde Quit=true returned MODAL_SCAN_INCOMPLETE twice in a row.
#   Q1  default: first scan 5 s timed out, the retry has 60 s and completes without a dialog -> Solution.Close + DTE.Quit
#   Q2  -ModalScanTimeoutSec 20: both scans incomplete -> MODAL_SCAN_INCOMPLETE, nothing closed, connection kept,
#       data.modalScanBudgetSec 20, the hint names 20 and suggests 60, keeps the Disconnect fallbacks
#   Q3  first scan complete -> no second scan
#   Q4  a dialog in the retry -> IDE_QUIT_FAILED, nothing closed
#   Q5  -ModalScanTimeoutSec outside 1..60 is refused by the parameter binder
#   Q1/Q3 also: data.modalScanRetried / modalScanBudgetSec are returned (PR #355 Verify r3: the field was missing)
#   powershell.exe -NoProfile -File tests/Unit/disconnect-modal-scan-budget-340.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 500) { $Detail = $Detail.Substring(0, 500) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 5 }

# Mock scan: $global:Q.Plan is the outcome of each call in order ('timeout' | 'none' | 'dialog');
# $global:Q.Budgets records -TimeoutSec of each call.
$origFind = & $mod { ${function:Find-TcIdeModalDialog} }
& $mod {
    function script:Find-TcIdeModalDialog {
        [CmdletBinding()] param([int]$ProcessId = 0, [int]$TimeoutSec = 5, [int]$PrepareTimeoutSec = 0)
        $i = $global:Q.Budgets.Count
        $global:Q.Budgets += $TimeoutSec
        switch ($global:Q.Plan[[Math]::Min($i, $global:Q.Plan.Count - 1)]) {
            'none' { return $null }
            'dialog' { return @{ Title = 'TcXaeShell'; Text = 'Save changes?'; Hwnd = 1; Buttons = @() } }
            default { return (New-TcModalScanIncomplete -ProcessId 4242 -Reason 'timeout' -TimeoutSec $TimeoutSec -ElapsedMs ($TimeoutSec * 1000) -Message 'mock: did not finish') }
        }
    }
}
function Set-OwnedIde {
    $sol = [PSCustomObject]@{ Mock = $true }
    $sol | Add-Member -MemberType ScriptMethod -Name Close -Value { param($s) $global:Q.Closed = $true }
    $dte = [PSCustomObject]@{ Solution = $sol }
    $dte | Add-Member -MemberType ScriptMethod -Name Quit -Value { $global:Q.Quit = $true }
    & $mod { param($d) $script:TcDte = $d; $script:TcIdeConnected = $true; $script:TcIdeProcessId = 4242; $script:TcIdeSelectedBy = 'launched'; $script:TcIdeMainHwnd = 0 } $dte
}
function RunQuit([string[]]$Plan, [hashtable]$Params = @{}) {
    $global:Q = @{ Plan = $Plan; Budgets = @(); Closed = $false; Quit = $false }
    Set-OwnedIde
    Disconnect-TcIde -Quit @Params
}

try {
    $r = RunQuit @('timeout', 'none')
    Check 'Q1 default: 5 s first, retry 60 s' (($global:Q.Budgets -join ',') -eq '5,60') "budgets=$($global:Q.Budgets -join ',')"
    Check 'Q1 retry complete without a dialog -> Solution.Close + DTE.Quit, disconnected' ($r.success -and $global:Q.Closed -and $global:Q.Quit -and $r.data.quit -eq $true -and $r.data.disconnected -eq $true) (J $r)
    Check 'Q1 data.modalScanRetried true, modalScanBudgetSec 60 (as Build-TcProject / Connect-TcIde)' ($r.data.modalScanRetried -eq $true -and $r.data.modalScanBudgetSec -eq 60) (J $r.data)

    $r = RunQuit @('timeout', 'timeout') @{ ModalScanTimeoutSec = 20 }
    $still = & $mod { $null -ne $script:TcDte -and $script:TcIdeConnected }
    Check 'Q2 -ModalScanTimeoutSec 20 is the retry budget' (($global:Q.Budgets -join ',') -eq '5,20') "budgets=$($global:Q.Budgets -join ',')"
    Check 'Q2 still incomplete -> MODAL_SCAN_INCOMPLETE, nothing closed, connection kept' ((-not $r.success) -and $r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and -not $global:Q.Closed -and -not $global:Q.Quit -and $r.data.disconnected -eq $false -and $still) (J $r)
    Check 'Q2 data.modalScanBudgetSec = 20' ($r.data.modalScanBudgetSec -eq 20) (J $r.data)
    Check 'Q2 hint: this run used 20, suggests 60, keeps the Disconnect fallbacks' ([string]$r.error.hint -match '-ModalScanTimeoutSec 20' -and [string]$r.error.hint -match '-ModalScanTimeoutSec 60' -and [string]$r.error.hint -match 'Disconnect-TcIde -Quit -Kill') ([string]$r.error.hint)
    & $mod { $script:TcIdeConnected = $false; $script:TcDte = $null }

    $r = RunQuit @('none')
    Check 'Q3 first scan complete -> one scan only, quit' ($global:Q.Budgets.Count -eq 1 -and $r.success -and $global:Q.Quit) "budgets=$($global:Q.Budgets -join ',')"
    Check 'Q3 data.modalScanRetried false, modalScanBudgetSec 5' ($null -ne $r.data.PSObject.Properties['modalScanRetried'] -and $r.data.modalScanRetried -eq $false -and $r.data.modalScanBudgetSec -eq 5) (J $r.data)

    $r = RunQuit @('timeout', 'dialog')
    Check 'Q4 dialog in the retry -> IDE_QUIT_FAILED, nothing closed' ((-not $r.success) -and $r.error.code -eq 'IDE_QUIT_FAILED' -and -not $global:Q.Closed -and -not $global:Q.Quit) (J $r)
    & $mod { $script:TcIdeConnected = $false; $script:TcDte = $null }

    foreach ($bad in 0, 61) {
        $threw = $false
        try { $null = Disconnect-TcIde -Quit -ModalScanTimeoutSec $bad } catch { $threw = $true }
        Check "Q5 -ModalScanTimeoutSec $bad refused" $threw ''
    }
}
finally {
    & $mod { param($f) Set-Item -Path function:script:Find-TcIdeModalDialog -Value $f } $origFind
    & $mod { $script:TcIdeConnected = $false; $script:TcDte = $null; $script:TcIdeProcessId = $null; $script:TcIdeSelectedBy = $null }
}

"failed: $fail"
exit $fail
