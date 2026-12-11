# #340: MonitoringStringLength of the PLC text editor (inline values next to := / =>).
#
# The editor cuts an inline value after MonitoringStringLength characters (default 10: IECTextEditor.plugin.dll
# 3.5.21.30, OptionsHelper getter returns 10 when the key is not set; PR #355 Verify r3 2026-12-11: a STRING(20)
# on the right of => showed '2026121018', 10 characters). The value lives in the user options file
#   %LOCALAPPDATA%\Beckhoff\TwinCAT\PlcEngineering\Options\TwinCAT PLC ControlUser.opt
# under UserRoot > SubKeys > {E364D5B6-081C-495e-B183-7B798ACF5144} > Values (format measured in PR #355 Verify,
# 2026-12-11 G16; UI: Tools > Options > TwinCAT > PLC Environment > Text editor > Monitoring "String length"):
# <Entry><Key><Single Type="string">MonitoringStringLength</Single></Key><Value><Single Type="int">40</Single></Value></Entry>).
# It is read when the IDE starts and the IDE writes the whole file again when it quits. The file is shared by every
# TwinCAT IDE of this Windows user, so TcAuto raises the value only for an IDE it launches itself while no other
# TcXaeShell / devenv runs, keeps the original bytes in the state folder and puts them back after that IDE exited.
#
# State: <Get-TcStateDir>\monitoring-opt.json (record) + monitoring-opt.backup (original bytes). A record that is
# still there when the IDE it belongs to (or, before the pid is known, the TcAuto process that wrote it) no longer
# runs is restored by the next Connect-TcIde (Resume-TcMonitoringOptResidual).
# Tests: TCAUTO_PLC_OPTIONS_FILE points at a temporary copy; with TCAUTO_TEST_FORBID_REAL_STATE=1 and no override
# the real file is never touched (no adjustment, reason options-file-unavailable).

$script:TcMonitoringOptKey = '{E364D5B6-081C-495e-B183-7B798ACF5144}'
# 80 = STRING without a length. Not 255: a STRING inline box is MonitoringStringLength characters wide whatever the value
# (PR #355 Verify r8 2026-12-11: at 255 a 30-character value sat in a 2070 px box, and the box on the right of => was pushed
# past the right edge of a 2578 px window). At 80 a line fb(sOut => x) ends at about x 1620 (estimate, to be measured).
$script:TcMonitoringStringLengthTarget = 80
$script:TcMonitoringStringLengthDefault = 10
$script:TcMonitoringIdeProcessNames = @('TcXaeShell', 'TcXaeShell64', 'devenv')
# What applies to the IDE this module is connected to: $null, or
# @{ ideProcessId; ideStartTime; effectiveLength; adjusted; value; previousValue; reason }
if ($null -eq (Get-Variable -Name TcMonitoringOptState -Scope Script -ErrorAction SilentlyContinue)) { $script:TcMonitoringOptState = $null }
# Wait for the launched IDE to exit after DTE.Quit before the original file is put back (it rewrites the file on exit)
if ($null -eq (Get-Variable -Name TcMonitoringOptExitWaitSec -Scope Script -ErrorAction SilentlyContinue)) { $script:TcMonitoringOptExitWaitSec = 30 }

function Get-TcPlcOptionsFile {
    if (-not [string]::IsNullOrWhiteSpace($env:TCAUTO_PLC_OPTIONS_FILE)) { return $env:TCAUTO_PLC_OPTIONS_FILE }
    if ($env:TCAUTO_TEST_FORBID_REAL_STATE -eq '1') { return $null }
    if ([string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) { return $null }
    Join-Path $env:LOCALAPPDATA 'Beckhoff\TwinCAT\PlcEngineering\Options\TwinCAT PLC ControlUser.opt'
}

function Get-TcMonitoringOptRecordFile { Join-Path (Get-TcStateDir) 'monitoring-opt.json' }
function Get-TcMonitoringOptBackupFile { Join-Path (Get-TcStateDir) 'monitoring-opt.backup' }

# Seam: running IDE processes (pid, name, startTime)
function Get-TcRunningIdeProcess {
    @(Get-Process -Name $script:TcMonitoringIdeProcessNames -ErrorAction SilentlyContinue | ForEach-Object {
            $st = $null; try { $st = $_.StartTime } catch { $st = $null }
            [PSCustomObject]@{ pid = [int]$_.Id; name = [string]$_.ProcessName; startTime = $st }
        })
}

# Seam: the process still runs and (when known) started at StartTime (+-2 s, no recycled pid)
function Test-TcProcessRunning {
    param([int]$ProcessId, [object]$StartTime)
    if ($ProcessId -le 0) { return $false }
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $p) { return $false }
    if ($null -eq $StartTime -or [string]::IsNullOrWhiteSpace([string]$StartTime)) { return $true }
    try { return ([math]::Abs(($p.StartTime - [DateTime]$StartTime).TotalSeconds) -le 2) } catch { return $true }
}

function Get-TcBytesSha256 {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { ([BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '') } finally { $sha.Dispose() }
}

# The Values dictionary of the IECTextEditor key ($null when the file has no such key)
function Get-TcMonitoringValuesNode {
    param([System.Xml.XmlDocument]$Doc)
    $sub = $Doc.DocumentElement.SelectSingleNode("Dictionary[@Name='SubKeys']")
    if ($null -eq $sub) { return $null }
    foreach ($e in $sub.SelectNodes('Entry')) {
        $k = $e.SelectSingleNode('Key/Single')
        if ($null -ne $k -and $k.InnerText.Trim() -ieq $script:TcMonitoringOptKey) {
            return $e.SelectSingleNode("Value/Single/Dictionary[@Name='Values']")
        }
    }
    $null
}

# Reads MonitoringStringLength from the options bytes: @{ ok; value ($null = not set, the editor uses 10); valuesNode; doc; error }
function Read-TcMonitoringOpt {
    param([byte[]]$Bytes)
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $true
    try {
        $text = (New-Object System.Text.UTF8Encoding($false)).GetString($Bytes).TrimStart([char]0xFEFF)
        $doc.LoadXml($text)
    }
    catch { return @{ ok = $false; error = "not readable as XML ($($_.Exception.Message))" } }
    $values = Get-TcMonitoringValuesNode -Doc $doc
    if ($null -eq $values) { return @{ ok = $false; error = "key $($script:TcMonitoringOptKey) (PLC text editor options) not found under UserRoot" } }
    $value = $null; $entry = $null
    foreach ($e in $values.SelectNodes('Entry')) {
        $k = $e.SelectSingleNode('Key/Single')
        if ($null -ne $k -and $k.InnerText.Trim() -eq 'MonitoringStringLength') {
            $entry = $e
            $v = $e.SelectSingleNode('Value/Single')
            $n = 0
            if ($null -ne $v -and [int]::TryParse($v.InnerText.Trim(), [ref]$n)) { $value = $n }
        }
    }
    @{ ok = $true; value = $value; entry = $entry; valuesNode = $values; doc = $doc; error = $null }
}

# The options bytes with MonitoringStringLength = Value (other keys kept, an existing entry changed in place)
function New-TcMonitoringOptBytes {
    param([hashtable]$Parsed, [int]$Value)
    $doc = $Parsed.doc
    if ($null -ne $Parsed.entry) {
        $v = $Parsed.entry.SelectSingleNode('Value/Single')
        $v.InnerText = [string]$Value
        $v.SetAttribute('Type', 'int')
    }
    else {
        $frag = $doc.CreateDocumentFragment()
        $frag.InnerXml = "<Entry><Key><Single Type=`"string`">MonitoringStringLength</Single></Key><Value><Single Type=`"int`">$Value</Single></Value></Entry>"
        $null = $Parsed.valuesNode.AppendChild($frag)
    }
    $ms = New-Object System.IO.MemoryStream
    $w = New-Object System.IO.StreamWriter($ms, (New-Object System.Text.UTF8Encoding($true)))
    try { $doc.Save($w); $w.Flush(); , $ms.ToArray() } finally { $w.Dispose() }
}

function Read-TcMonitoringOptRecord {
    $f = Get-TcMonitoringOptRecordFile
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Save-TcMonitoringOptRecord {
    param([object]$Record)
    $f = Get-TcMonitoringOptRecordFile
    $dir = Split-Path -Parent $f
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    [System.IO.File]::WriteAllText($f, (ConvertTo-Json -InputObject $Record -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-TcMonitoringOptPatch {
    <#
    .SYNOPSIS
        Before Connect-TcIde launches an IDE: raise MonitoringStringLength in the options file when nothing else uses it.
        Returns @{ adjusted; value; previousValue; effectiveLength; optionsFile; originalSha256; patchedSha256; backupFile; reason }.
        effectiveLength = what the launched IDE will use when it is known ($null otherwise).
    #>
    param([int]$Value = $script:TcMonitoringStringLengthTarget)
    $r = [ordered]@{ adjusted = $false; value = $null; previousValue = $null; effectiveLength = $null; optionsFile = $null
        originalSha256 = $null; patchedSha256 = $null; backupFile = $null; reason = $null }
    $opt = Get-TcPlcOptionsFile
    $r.optionsFile = $opt
    if ([string]::IsNullOrWhiteSpace($opt)) { $r.reason = 'options-file-unavailable: no %LOCALAPPDATA% (or a unit test without TCAUTO_PLC_OPTIONS_FILE)'; return [PSCustomObject]$r }
    $rec = $null
    try { $rec = Read-TcMonitoringOptRecord } catch { $r.reason = "state-unreadable: $(Get-TcStateFileLabel -Name 'monitoring-opt.json') ($($_.Exception.Message)); the options file was not changed"; return [PSCustomObject]$r }
    if ($null -ne $rec) {
        $r.reason = "previous-adjustment-pending: an earlier adjustment (IDE pid $($rec.ideProcessId), TcAuto pid $($rec.ownerProcessId)) is not restored yet; the options file was not changed again"
        return [PSCustomObject]$r
    }
    $others = @(Get-TcRunningIdeProcess)
    if ($others.Count -gt 0) {
        $r.reason = "other-ide-running: $(($others | ForEach-Object { "$($_.name) $($_.pid)" }) -join ', ') (they share the options file and would write it back on exit)"
        return [PSCustomObject]$r
    }
    if (-not (Test-Path -LiteralPath $opt -PathType Leaf)) { $r.reason = "options-file-missing: $opt"; return [PSCustomObject]$r }
    try { $bytes = [System.IO.File]::ReadAllBytes($opt) } catch { $r.reason = "options-file-unreadable: $($_.Exception.Message)"; return [PSCustomObject]$r }
    $r.originalSha256 = Get-TcBytesSha256 -Bytes $bytes
    $parsed = Read-TcMonitoringOpt -Bytes $bytes
    if (-not $parsed.ok) { $r.reason = "options-file-unreadable: $($parsed.error)"; return [PSCustomObject]$r }
    $r.previousValue = $parsed.value
    $current = if ($null -ne $parsed.value) { [int]$parsed.value } else { $script:TcMonitoringStringLengthDefault }
    if ($current -ge $Value) {
        $r.effectiveLength = $current
        $r.reason = "already-large-enough: MonitoringStringLength is $current"
        return [PSCustomObject]$r
    }
    $newBytes = New-TcMonitoringOptBytes -Parsed $parsed -Value $Value
    # backup first (bytes + record), then the change: a crash in between leaves a record whose restore is a no-op
    $backup = Get-TcMonitoringOptBackupFile
    $record = [ordered]@{ optionsFile = $opt; originalSha256 = $r.originalSha256; patchedSha256 = (Get-TcBytesSha256 -Bytes $newBytes); value = $Value
        previousValue = $parsed.value; ownerProcessId = $PID; ownerStartTime = $(try { (Get-Process -Id $PID).StartTime.ToString('o') } catch { $null })
        ideProcessId = 0; ideStartTime = $null; createdAt = (Get-Date).ToString('o') }
    try {
        $dir = Split-Path -Parent $backup
        if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
        [System.IO.File]::WriteAllBytes($backup, $bytes)
        if ((Get-TcBytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($backup))) -ne $r.originalSha256) { throw 'the backup does not read back with the SHA256 of the original' }
        Save-TcMonitoringOptRecord -Record $record
    }
    catch {
        Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
        $r.reason = "backup-failed: $($_.Exception.Message); the options file was not changed"
        return [PSCustomObject]$r
    }
    try { [System.IO.File]::WriteAllBytes($opt, $newBytes) }
    catch {
        $r.reason = "options-file-not-written: $($_.Exception.Message)"
        $null = Restore-TcMonitoringOpt   # puts the backup back (it equals the file) and removes the record
        return [PSCustomObject]$r
    }
    $r.adjusted = $true; $r.value = $Value; $r.effectiveLength = $Value; $r.patchedSha256 = $record.patchedSha256; $r.backupFile = $backup
    [PSCustomObject]$r
}

# After the launch: the record belongs to this IDE process (restored once it no longer runs)
function Set-TcMonitoringOptIde {
    param([int]$ProcessId, [object]$StartTime)
    $rec = Read-TcMonitoringOptRecord
    if ($null -eq $rec -or [int]$rec.ownerProcessId -ne $PID) { return }
    $rec.ideProcessId = $ProcessId
    $rec.ideStartTime = $(if ($null -ne $StartTime) { ([DateTime]$StartTime).ToString('o') } else { $null })
    Save-TcMonitoringOptRecord -Record $rec
}

function Restore-TcMonitoringOpt {
    <#
    .SYNOPSIS
        Puts the original options file back from the backup and checks its SHA256. Returns $null without a record, else
        @{ restored; sha256Match; originalSha256; restoredSha256; sha256BeforeRestore; value; optionsFile; error }.
        The record and backup are deleted only when the restored file has the SHA256 of the original.
    #>
    $rec = $null
    try { $rec = Read-TcMonitoringOptRecord }
    catch { return [PSCustomObject]@{ restored = $false; sha256Match = $false; originalSha256 = $null; restoredSha256 = $null; sha256BeforeRestore = $null; value = $null; optionsFile = $null; error = "state-unreadable: $($_.Exception.Message)" } }
    if ($null -eq $rec) { return $null }
    $r = [ordered]@{ restored = $false; sha256Match = $false; originalSha256 = [string]$rec.originalSha256; restoredSha256 = $null; sha256BeforeRestore = $null
        value = $rec.value; optionsFile = [string]$rec.optionsFile; error = $null }
    $backup = Get-TcMonitoringOptBackupFile
    try {
        $orig = [System.IO.File]::ReadAllBytes($backup)
        if ((Get-TcBytesSha256 -Bytes $orig) -ne $r.originalSha256) { throw "the backup $backup does not have the SHA256 of the original" }
        if (Test-Path -LiteralPath $r.optionsFile) { $r.sha256BeforeRestore = Get-TcBytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($r.optionsFile)) }
        [System.IO.File]::WriteAllBytes($r.optionsFile, $orig)
        $r.restoredSha256 = Get-TcBytesSha256 -Bytes ([System.IO.File]::ReadAllBytes($r.optionsFile))
        $r.sha256Match = ($r.restoredSha256 -eq $r.originalSha256)
        if (-not $r.sha256Match) { throw "the options file reads back with SHA256 $($r.restoredSha256), not $($r.originalSha256)" }
        $r.restored = $true
        Remove-Item -LiteralPath (Get-TcMonitoringOptRecordFile) -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
    }
    catch {
        $r.error = "$($_.Exception.Message); backup kept in $backup, record in $(Get-TcStateFileLabel -Name 'monitoring-opt.json') (the next Connect-TcIde retries)"
        Write-Warning "MonitoringStringLength restore failed: $($r.error)"
    }
    [PSCustomObject]$r
}

function Resume-TcMonitoringOptResidual {
    <#
    .SYNOPSIS
        Start of Connect-TcIde: a record left by an IDE that no longer runs (killed, closed with the last COM client,
        TcAuto ended before the quit) is restored. Returns $null without a record, else
        @{ action (restored | restore-failed | pending); ideProcessId; ownerProcessId; restore; reason }.
    #>
    $rec = $null
    try { $rec = Read-TcMonitoringOptRecord }
    catch { return [PSCustomObject]@{ action = 'restore-failed'; ideProcessId = $null; ownerProcessId = $null; restore = $null; reason = "state-unreadable: $($_.Exception.Message)" } }
    if ($null -eq $rec) { return $null }
    $idePid = [int]$rec.ideProcessId; $owner = [int]$rec.ownerProcessId
    $o = [ordered]@{ action = 'pending'; ideProcessId = $idePid; ownerProcessId = $owner; restore = $null; reason = $null }
    if ($idePid -gt 0 -and (Test-TcProcessRunning -ProcessId $idePid -StartTime $rec.ideStartTime)) {
        $o.reason = "the IDE it was made for (pid $idePid) still runs; restored after it exits"
        return [PSCustomObject]$o
    }
    if ($idePid -le 0 -and $owner -ne $PID -and (Test-TcProcessRunning -ProcessId $owner -StartTime $rec.ownerStartTime)) {
        $o.reason = "TcAuto process $owner is launching an IDE with it"
        return [PSCustomObject]$o
    }
    $res = Restore-TcMonitoringOpt
    $o.restore = $res
    $o.action = if ($null -ne $res -and $res.restored) { 'restored' } else { 'restore-failed' }
    $o.reason = if ($idePid -gt 0) { "the IDE it was made for (pid $idePid) no longer runs" } else { "the TcAuto process that made it (pid $owner) ended before the IDE pid was known" }
    [PSCustomObject]$o
}

# After Disconnect-TcIde quit / killed the IDE this module launched: wait for the process to exit (the IDE writes the
# options file on exit), then put the original back. Returns $null when this IDE had no adjustment.
function Complete-TcMonitoringOptRestore {
    param([int]$ProcessId)
    $rec = $null
    try { $rec = Read-TcMonitoringOptRecord } catch { $rec = $null }
    if ($null -eq $rec -or [int]$rec.ideProcessId -ne $ProcessId -or $ProcessId -le 0) { return $null }
    $deadline = [DateTime]::Now.AddSeconds([int]$script:TcMonitoringOptExitWaitSec)
    while (Test-TcProcessRunning -ProcessId $ProcessId -StartTime $rec.ideStartTime) {
        if ([DateTime]::Now -ge $deadline) {
            return [PSCustomObject]@{ restored = $false; sha256Match = $false; originalSha256 = [string]$rec.originalSha256; restoredSha256 = $null; sha256BeforeRestore = $null
                value = $rec.value; optionsFile = [string]$rec.optionsFile; pending = $true
                error = "IDE pid $ProcessId still runs $($script:TcMonitoringOptExitWaitSec) s after the quit; the original options file is put back by the next Connect-TcIde once it exited" }
        }
        Start-Sleep -Milliseconds 250
    }
    Restore-TcMonitoringOpt
}

# For CaptureOnlineView: the MonitoringStringLength of the IDE this module is connected to.
# @{ known; effectiveLength; adjusted; value; reason }
function Get-TcMonitoringEffectiveLength {
    $s = $script:TcMonitoringOptState
    $idePid = 0; if ($null -ne $script:TcIdeProcessId) { $idePid = [int]$script:TcIdeProcessId }
    if ($null -eq $s) {
        return [PSCustomObject]@{ known = $false; effectiveLength = $null; adjusted = $false; value = $null; reason = 'TcAuto did not launch this IDE, so it did not set MonitoringStringLength (the editor cuts inline values after 10 characters unless the user changed it)' }
    }
    if ([int]$s.ideProcessId -ne $idePid -or $idePid -le 0) {
        return [PSCustomObject]@{ known = $false; effectiveLength = $null; adjusted = $false; value = $null; reason = "the MonitoringStringLength TcAuto set belongs to IDE pid $($s.ideProcessId), not to the connected IDE $idePid" }
    }
    [PSCustomObject]@{ known = ($null -ne $s.effectiveLength); effectiveLength = $s.effectiveLength; adjusted = [bool]$s.adjusted; value = $s.value; reason = $s.reason }
}
