# Unit: #340 MonitoringStringLength of the PLC text editor (Private/MonitoringOpt.ps1, Connect-TcIde / Disconnect-TcIde).
# No IDE / runtime needed; the options file is a temporary copy (TCAUTO_PLC_OPTIONS_FILE), the real
# %LOCALAPPDATA%\Beckhoff\TwinCAT\PlcEngineering\Options\TwinCAT PLC ControlUser.opt is never read or written.
#   M1  empty Values of {E364D5B6-...}: entry MonitoringStringLength = 255 added, other keys kept, backup + record written
#   M2  an existing MonitoringStringLength 40 is changed in place (one entry)
#   M3  already 300 -> not adjusted (already-large-enough), effectiveLength 300, file unchanged, no record
#   M4  another TcXaeShell / devenv runs -> not adjusted (other-ide-running), file unchanged, no record
#   M5  options file missing / key missing / no override in a unit test -> not adjusted, the real file untouched
#   M6  a record that is still there -> not adjusted again (previous-adjustment-pending)
#   R1  restore after the IDE rewrote the file: original bytes back, SHA256 matches, record + backup removed
#   R2  backup damaged -> restored false, error says so, record kept for the next try
#   S1  residual record of an IDE that no longer runs -> restored at the next Connect-TcIde; still running -> pending
#   S2  residual record without IDE pid: TcAuto process alive -> pending; ended -> restored
#   D1  Disconnect-TcIde -Quit of the launched IDE: waits until the process exited, then restores (data.monitoringOptRestore)
#   D2  the IDE still runs after the wait -> not restored, pending, the message says NOT restored
#   D3  Disconnect-TcIde without -Quit -> nothing restored, data.monitoringOptRestore.pending
#   C1  Connect-TcIde sources: the patch runs right before New-TcIdeInstance, the residual check before anything else
#   powershell.exe -NoProfile -File tests/Unit/monitoring-opt-340.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 500) { $Detail = $Detail.Substring(0, 500) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 5 }

$tmp = Join-Path $env:TEMP ("tcauto-unit-monopt-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tmp
$opt = Join-Path $tmp 'TwinCAT PLC ControlUser.opt'
$env:TCAUTO_PLC_OPTIONS_FILE = $opt
$key = '{E364D5B6-081C-495e-B183-7B798ACF5144}'

function New-OptText([string]$EditorValues) {
    # as TwinCAT writes it (UTF-8 BOM, 2-space indent); one other key with a value, the editor key with $EditorValues
    $ev = if ([string]::IsNullOrEmpty($EditorValues)) { '<Dictionary Type="System.Collections.Hashtable" Name="Values" />' } else { "<Dictionary Type=`"System.Collections.Hashtable`" Name=`"Values`">$EditorValues</Dictionary>" }
    @"
<Single xml:space="preserve" Type="{54dd0eac-a6d8-46f2-8c27-2f43c7e49861}" Method="IArchivable">
  <Single Name="Name" Type="string">&lt;UserRoot&gt;</Single>
  <Dictionary Type="System.Collections.Hashtable" Name="SubKeys">
    <Entry>
      <Key>
        <Single Type="string">{789E06AB-76F7-4A1A-953F-784A0560A755}</Single>
      </Key>
      <Value>
        <Single Type="{54dd0eac-a6d8-46f2-8c27-2f43c7e49861}" Method="IArchivable">
          <Single Name="Name" Type="string">{789E06AB-76F7-4A1A-953F-784A0560A755}</Single>
          <Dictionary Type="System.Collections.Hashtable" Name="SubKeys" />
          <Dictionary Type="System.Collections.Hashtable" Name="Values">
            <Entry>
              <Key>
                <Single Type="string">DisconnectInactivityDurationOverride</Single>
              </Key>
              <Value>
                <Single Type="int">-1</Single>
              </Value>
            </Entry>
          </Dictionary>
        </Single>
      </Value>
    </Entry>
    <Entry>
      <Key>
        <Single Type="string">$key</Single>
      </Key>
      <Value>
        <Single Type="{54dd0eac-a6d8-46f2-8c27-2f43c7e49861}" Method="IArchivable">
          <Single Name="Name" Type="string">$key</Single>
          <Dictionary Type="System.Collections.Hashtable" Name="SubKeys" />
          $ev
        </Single>
      </Value>
    </Entry>
  </Dictionary>
  <Dictionary Type="System.Collections.Hashtable" Name="Values" />
</Single>
"@
}
function Write-Opt([string]$Text) { [System.IO.File]::WriteAllText($opt, $Text, (New-Object System.Text.UTF8Encoding($true))) }
function Sha([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Read-Len { & $mod { param($p) (Read-TcMonitoringOpt -Bytes ([System.IO.File]::ReadAllBytes($p))).value } $opt }
function Record-File { & $mod { Get-TcMonitoringOptRecordFile } }
function Backup-File { & $mod { Get-TcMonitoringOptBackupFile } }
function Clear-State { Remove-Item -LiteralPath (Record-File), (Backup-File) -Force -ErrorAction SilentlyContinue }

# seams: running IDE processes and process liveness come from $global:M
$global:M = @{ ides = @(); running = @{} }
& $mod {
    function script:Get-TcRunningIdeProcess { @($global:M.ides) }
    function script:Test-TcProcessRunning { param([int]$ProcessId, [object]$StartTime)
        $v = $global:M.running[[string]$ProcessId]
        if ($v -is [scriptblock]) { return [bool](& $v) }
        [bool]$v }
    $script:TcMonitoringOptExitWaitSec = 2
}

try {
    # --- M patch ---------------------------------------------------------------------------------
    Write-Opt (New-OptText ''); Clear-State
    $before = Sha $opt; $origBytes = [System.IO.File]::ReadAllBytes($opt)
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    $rec = & $mod { Read-TcMonitoringOptRecord }
    $xml = [System.IO.File]::ReadAllText($opt)
    Check 'M1 empty Values -> adjusted to 255, previousValue null, originalSha256 of the file before' ($p.adjusted -and $p.value -eq 255 -and $null -eq $p.previousValue -and $p.effectiveLength -eq 255 -and $p.originalSha256 -eq $before -and (Read-Len) -eq 255) (J $p)
    Check 'M1 other key kept, exactly one MonitoringStringLength, BOM kept' (([regex]::Matches($xml, 'MonitoringStringLength')).Count -eq 1 -and $xml -match 'DisconnectInactivityDurationOverride' -and ([System.IO.File]::ReadAllBytes($opt))[0] -eq 0xEF) ''
    Check 'M1 backup = original bytes, record names this process and the hashes' ((Sha (Backup-File)) -eq $before -and $rec.originalSha256 -eq $before -and $rec.patchedSha256 -eq (Sha $opt) -and [int]$rec.ownerProcessId -eq $PID -and [int]$rec.ideProcessId -eq 0 -and [int]$rec.value -eq 255) (J $rec)
    & $mod { Set-TcMonitoringOptIde -ProcessId 4242 -StartTime ([DateTime]'2026-12-11T10:00:00') }
    $rec = & $mod { Read-TcMonitoringOptRecord }
    Check 'M1 Set-TcMonitoringOptIde binds the record to the launched IDE pid' ([int]$rec.ideProcessId -eq 4242 -and -not [string]::IsNullOrEmpty([string]$rec.ideStartTime)) (J $rec)
    $res = & $mod { Restore-TcMonitoringOpt }
    Check 'M1 restore -> the original bytes' ($res.restored -and $res.sha256Match -and (Sha $opt) -eq $before) (J $res)

    Write-Opt (New-OptText '<Entry><Key><Single Type="string">MonitoringStringLength</Single></Key><Value><Single Type="int">40</Single></Value></Entry><Entry><Key><Single Type="string">MonitoringFloatPrecision</Single></Key><Value><Single Type="int">5</Single></Value></Entry>'); Clear-State
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    $xml = [System.IO.File]::ReadAllText($opt)
    Check 'M2 existing 40 -> changed in place to 255 (one entry), MonitoringFloatPrecision kept' ($p.adjusted -and $p.previousValue -eq 40 -and (Read-Len) -eq 255 -and ([regex]::Matches($xml, 'MonitoringStringLength')).Count -eq 1 -and $xml -match 'MonitoringFloatPrecision</Single></Key><Value><Single Type="int">5<') (J $p)
    $null = & $mod { Restore-TcMonitoringOpt }

    Write-Opt (New-OptText '<Entry><Key><Single Type="string">MonitoringStringLength</Single></Key><Value><Single Type="int">300</Single></Value></Entry>'); Clear-State
    $before = Sha $opt
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M3 already 300 -> not adjusted, effectiveLength 300, file unchanged, no record' ((-not $p.adjusted) -and $p.effectiveLength -eq 300 -and $p.reason -match '^already-large-enough' -and (Sha $opt) -eq $before -and -not (Test-Path (Record-File))) (J $p)

    Write-Opt (New-OptText ''); Clear-State; $before = Sha $opt
    $global:M.ides = @([PSCustomObject]@{ pid = 777; name = 'TcXaeShell'; startTime = $null })
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M4 another IDE runs -> not adjusted, names it, file unchanged, no record' ((-not $p.adjusted) -and $null -eq $p.effectiveLength -and $p.reason -match '^other-ide-running: TcXaeShell 777' -and (Sha $opt) -eq $before -and -not (Test-Path (Record-File)) -and -not (Test-Path (Backup-File))) (J $p)
    $global:M.ides = @()

    Remove-Item -LiteralPath $opt -Force; Clear-State
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M5 options file missing -> options-file-missing' ((-not $p.adjusted) -and $p.reason -match '^options-file-missing') (J $p)
    [System.IO.File]::WriteAllText($opt, (New-OptText '').Replace($key, '{00000000-0000-0000-0000-000000000000}'), (New-Object System.Text.UTF8Encoding($true)))
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M5 editor key missing -> options-file-unreadable naming the key, no record' ((-not $p.adjusted) -and $p.reason -match 'E364D5B6' -and -not (Test-Path (Record-File))) (J $p)
    $env:TCAUTO_PLC_OPTIONS_FILE = ''
    $realOpt = & $mod { Get-TcPlcOptionsFile }
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M5 unit test without TCAUTO_PLC_OPTIONS_FILE -> the real file is never used (options-file-unavailable)' ($null -eq $realOpt -and (-not $p.adjusted) -and $p.reason -match '^options-file-unavailable') (J $p)
    $env:TCAUTO_PLC_OPTIONS_FILE = $opt

    Write-Opt (New-OptText ''); Clear-State
    $null = & $mod { Invoke-TcMonitoringOptPatch }
    $p = & $mod { Invoke-TcMonitoringOptPatch }
    Check 'M6 a record still there -> not adjusted again (previous-adjustment-pending)' ((-not $p.adjusted) -and $p.reason -match '^previous-adjustment-pending') (J $p)
    $null = & $mod { Restore-TcMonitoringOpt }

    # --- R restore -------------------------------------------------------------------------------
    Write-Opt (New-OptText ''); Clear-State; $before = Sha $opt
    $null = & $mod { Invoke-TcMonitoringOptPatch }
    Write-Opt ((New-OptText '<Entry><Key><Single Type="string">MonitoringStringLength</Single></Key><Value><Single Type="int">255</Single></Value></Entry>') + "`r`n")   # the IDE wrote the file on exit
    $res = & $mod { Restore-TcMonitoringOpt }
    Check 'R1 after the IDE rewrote the file: original back, SHA256 matches, before-restore hash reported, record + backup removed' ($res.restored -and $res.sha256Match -and $res.restoredSha256 -eq $before -and (Sha $opt) -eq $before -and $res.sha256BeforeRestore -ne $before -and -not (Test-Path (Record-File)) -and -not (Test-Path (Backup-File))) (J $res)

    $null = & $mod { Invoke-TcMonitoringOptPatch }
    [System.IO.File]::WriteAllBytes((Backup-File), [byte[]](1, 2, 3))
    $res = & $mod { Restore-TcMonitoringOpt } 3>$null
    Check 'R2 damaged backup -> restored false, error names the backup, record kept, options file not overwritten' ((-not $res.restored) -and $res.error -match 'does not have the SHA256' -and (Test-Path (Record-File)) -and (Read-Len) -eq 255) (J $res)
    [System.IO.File]::WriteAllBytes((Backup-File), $origBytes)
    Write-Opt (New-OptText ''); $res = & $mod { Restore-TcMonitoringOpt }
    Clear-State

    # --- S residual at the next Connect-TcIde ------------------------------------------------------
    Write-Opt (New-OptText ''); $before = Sha $opt
    $null = & $mod { Invoke-TcMonitoringOptPatch }
    & $mod { Set-TcMonitoringOptIde -ProcessId 4242 -StartTime $null }
    $global:M.running = @{ '4242' = $true }
    $s = & $mod { Resume-TcMonitoringOptResidual }
    Check 'S1 the IDE of the record still runs -> pending, nothing restored' ($s.action -eq 'pending' -and $s.ideProcessId -eq 4242 -and (Read-Len) -eq 255 -and (Test-Path (Record-File))) (J $s)
    $global:M.running = @{ '4242' = $false }
    $s = & $mod { Resume-TcMonitoringOptResidual }
    Check 'S1 the IDE no longer runs (killed / closed with its last client) -> restored, SHA256 matches' ($s.action -eq 'restored' -and $s.restore.sha256Match -and (Sha $opt) -eq $before -and -not (Test-Path (Record-File))) (J $s)
    $s = & $mod { Resume-TcMonitoringOptResidual }
    Check 'S1 no record -> nothing to do ($null)' ($null -eq $s) ''

    $null = & $mod { Invoke-TcMonitoringOptPatch }
    $rec = & $mod { Read-TcMonitoringOptRecord }; $rec.ownerProcessId = 99999
    & $mod { param($r) Save-TcMonitoringOptRecord -Record $r } $rec
    $global:M.running = @{ '99999' = $true }
    $s = & $mod { Resume-TcMonitoringOptResidual }
    Check 'S2 no IDE pid yet and the TcAuto process that made it still runs -> pending' ($s.action -eq 'pending' -and $s.reason -match 'TcAuto process 99999') (J $s)
    $global:M.running = @{ '99999' = $false }
    $s = & $mod { Resume-TcMonitoringOptResidual }
    Check 'S2 that TcAuto process ended before the IDE pid was known -> restored' ($s.action -eq 'restored' -and (Sha $opt) -eq $before) (J $s)

    # --- D Disconnect-TcIde ------------------------------------------------------------------------
    $origFind = & $mod { ${function:Find-TcIdeModalDialog} }
    & $mod { function script:Find-TcIdeModalDialog { [CmdletBinding()] param([int]$ProcessId = 0, [int]$TimeoutSec = 5, [int]$PrepareTimeoutSec = 0) $null } }
    function Set-OwnedIde {
        $sol = [PSCustomObject]@{ Mock = $true }
        $sol | Add-Member -MemberType ScriptMethod -Name Close -Value { param($s) }
        $dte = [PSCustomObject]@{ Solution = $sol }
        $dte | Add-Member -MemberType ScriptMethod -Name Quit -Value { $global:M.quitAt = [DateTime]::Now }
        & $mod { param($d) $script:TcDte = $d; $script:TcIdeConnected = $true; $script:TcIdeProcessId = 4242; $script:TcIdeSelectedBy = 'launched'; $script:TcIdeMainHwnd = 0 } $dte
    }
    try {
        Write-Opt (New-OptText ''); $before = Sha $opt
        $null = & $mod { Invoke-TcMonitoringOptPatch }; & $mod { Set-TcMonitoringOptIde -ProcessId 4242 -StartTime $null }
        # the IDE exits a moment after DTE.Quit and writes the options file on the way out
        $global:M.polls = 0
        $global:M.running = @{ '4242' = { $global:M.polls++; if ($global:M.polls -lt 3) { $true } else {
                    if ($global:M.polls -eq 3) { [System.IO.File]::WriteAllText($global:M.opt, 'rewritten by the IDE') }; $false } } }
        $global:M.opt = $opt
        Set-OwnedIde
        $r = Disconnect-TcIde -Quit
        $mr = $r.data.monitoringOptRestore
        Check 'D1 -Quit: waited for the exit (3 polls), then restored; SHA256 matches the original' ($r.success -and $global:M.polls -ge 3 -and $mr.restored -and $mr.sha256Match -and (Sha $opt) -eq $before -and $mr.sha256BeforeRestore -ne $before -and -not (Test-Path (Record-File))) (J $r.data)

        $null = & $mod { Invoke-TcMonitoringOptPatch }; & $mod { Set-TcMonitoringOptIde -ProcessId 4242 -StartTime $null }
        $global:M.running = @{ '4242' = $true }
        Set-OwnedIde
        $r = Disconnect-TcIde -Quit 3>$null
        $mr = $r.data.monitoringOptRestore
        Check 'D2 the IDE still runs after the wait -> not restored, pending, message says NOT restored, record kept' ($r.success -and (-not $mr.restored) -and $mr.pending -and [string]$r.data.message -match 'MonitoringStringLength NOT restored' -and (Test-Path (Record-File)) -and (Read-Len) -eq 255) (J $r.data)

        Set-OwnedIde
        $r = Disconnect-TcIde
        $mr = $r.data.monitoringOptRestore
        Check 'D3 without -Quit -> nothing restored, data.monitoringOptRestore.pending, value 255' ($r.success -and $mr.pending -and [int]$mr.value -eq 255 -and (Read-Len) -eq 255) (J $r.data)
        $global:M.running = @{ '4242' = $false }
        $null = & $mod { Resume-TcMonitoringOptResidual }
        Check 'D3 the next Connect-TcIde check after that IDE exited restores it' ((Sha $opt) -eq $before) ''
    }
    finally {
        & $mod { param($f) Set-Item -Path function:script:Find-TcIdeModalDialog -Value $f } $origFind
        & $mod { $script:TcIdeConnected = $false; $script:TcDte = $null; $script:TcIdeProcessId = $null; $script:TcIdeSelectedBy = $null }
    }

    # --- C Connect-TcIde wiring (source order) -------------------------------------------------------
    $src = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Public\Connect-TcIde.ps1')
    $iResume = $src.IndexOf('Resume-TcMonitoringOptResidual'); $iPatch = $src.IndexOf('Invoke-TcMonitoringOptPatch'); $iLaunch = $src.IndexOf('$dte = New-TcIdeInstance')
    $iProbe = $src.IndexOf('$byProcessId = $PSBoundParameters')
    Check 'C1 residual check before any IDE is chosen, patch right before New-TcIdeInstance, bound to the pid, reported' ($iResume -gt 0 -and $iResume -lt $iProbe -and $iPatch -gt 0 -and $iPatch -lt $iLaunch -and ($iLaunch - $iPatch) -lt 2000 -and $src -match 'Set-TcMonitoringOptIde -ProcessId \$ideProcessId' -and $src -match "NotePropertyName 'monitoringStringLength'") "resume=$iResume probe=$iProbe patch=$iPatch launch=$iLaunch"
}
finally {
    $env:TCAUTO_PLC_OPTIONS_FILE = $null
    Clear-State
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

"failed: $fail"
exit $fail
