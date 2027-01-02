# Unit: task 3.5 (complete-automation-interface phase 2): Add-TcPlcTask (MCP AddPlcTask),
# Add-TcTaskProgram (LinkProgramToTask), Remove-TcTaskProgram (UnlinkProgramFromTask).
# No IDE / runtime: a mock ITcSysManager with an in-memory tree whose CreateChild behaves as XAE did in the
# probe (verification/phase2-probe.md 3.5): 621 needs a TIRT task of the same name and links to it by
# itself, 650 accepts any name. A temp solution directory holds PlcTask.TcTTO for the backup.
#   powershell.exe -NoProfile -File tests/Unit/plc-task.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$env:TCAUTO_STATE_DIR = Join-Path $env:TEMP ("tcauto-unit-state-{0}" -f [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 400) { $Detail = $Detail.Substring(0, 400) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Depth 6 -Compress }

$Root = Join-Path $env:TEMP ("tcauto-unit-task-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $Root 'plc') -Force
$Sln = Join-Path $Root 'Task.sln'
[System.IO.File]::WriteAllText($Sln, '')
[System.IO.File]::WriteAllText((Join-Path $Root 'plc\PlcTask.TcTTO'), '<TcPlcObject><Task Name="PlcTask"><PouCall><Name>MAIN</Name></PouCall></Task></TcPlcObject>')
[System.IO.File]::WriteAllText((Join-Path $Root 'plc\plc.plcproj'), '<Project><ItemGroup><Compile Include="PlcTask.TcTTO" /></ItemGroup></Project>')
$P = 'TIPC^plc^plc Project'

$global:T = @{}
function New-TaskXml([string]$Path, [string]$Cycle = '100000', [string]$Prio = '20') {
    $name = ($Path -split '\^')[-1]
    "<TreeItem><ItemName>$name</ItemName><PathName>$Path</PathName><TaskDef><CycleTime>$Cycle</CycleTime><Priority>$Prio</Priority></TaskDef></TreeItem>"
}
function New-PlcTaskXml([string]$Path, [string]$Linked) {
    $name = ($Path -split '\^')[-1]
    "<TreeItem><ItemName>$name</ItemName><PathName>$Path</PathName><PlcTaskDef><LinkedTask>$Linked</LinkedTask></PlcTaskDef></TreeItem>"
}
function Add-MockNode([string]$Path, [int]$ItemType = 0, [string]$Xml = '') {
    $name = ($Path -split '\^')[-1]
    if ([string]::IsNullOrEmpty($Xml)) { $Xml = "<TreeItem><ItemName>$name</ItemName><PathName>$Path</PathName></TreeItem>" }
    $n = [PSCustomObject]@{ Name = $name; PathName = $Path; ItemType = $ItemType; ItemSubType = 0; ItemSubTypeName = 'TREEITEMTYPE_MOCK'; Xml = $Xml; Kids = [System.Collections.ArrayList]::new() }
    $n | Add-Member ScriptProperty ChildCount { $this.Kids.Count }
    $n | Add-Member ScriptMethod Child { param($i) $global:T.Nodes[$this.Kids[$i - 1]] }
    $n | Add-Member ScriptMethod ProduceXml { param($rec) $this.Xml }
    $n | Add-Member ScriptMethod ConsumeXml {
        param($x)
        $global:T.Mods.Add("ConsumeXml $($this.PathName)") | Out-Null
        if ($global:T.Mode -eq 'consume-ignore') { return }
        $doc = New-Object System.Xml.XmlDocument; $doc.LoadXml($this.Xml)
        $f = New-Object System.Xml.XmlDocument; $f.LoadXml($x)
        foreach ($leaf in $f.SelectNodes('//*[not(*)]')) {
            $names = @(); $q = $leaf
            while ($null -ne $q -and $q -ne $f.DocumentElement) { $names = @($q.Name) + $names; $q = $q.ParentNode }
            $t = $doc.DocumentElement
            foreach ($nm in $names) { if ($null -ne $t) { $t = $t.SelectSingleNode($nm) } }
            if ($null -ne $t) { $t.InnerText = $leaf.InnerText }
        }
        $this.Xml = $doc.OuterXml
    }
    $n | Add-Member ScriptMethod CreateChild {
        param($cname, $sub, $before, $vinfo)
        $global:T.Mods.Add("CreateChild $($this.PathName)^$cname/$sub") | Out-Null
        $cp = "$($this.PathName)^$cname"
        if ($this.PathName -eq 'TIRT') {
            if ($global:T.Mode -eq 'tirt-fail') { throw [System.Runtime.InteropServices.COMException]::new('Cannot create task (mock)', -2147467259) }
            $c = Add-MockNode $cp 19 (New-TaskXml $cp)
            Write-Output -NoEnumerate $c
            return
        }
        if ([int]$sub -eq 621) {
            if ($global:T.Mode -eq 'plc-fail') { throw [System.Runtime.InteropServices.COMException]::new("Couldn't create PLC task (mock)", -2147467259) }
            # XAE: needs the TIRT task of the same name (measured)
            if (-not $global:T.Nodes.ContainsKey("TIRT^$cname")) { throw [System.Runtime.InteropServices.COMException]::new("No task '$cname' found in Realtime-Settings!", -2147467259) }
            $linked = if ($global:T.Mode -eq 'badlink' -or $global:T.Mode -eq 'badlink-nodelete') { 'TIRT^PlcTask' } else { "TIRT^$cname" }
            if ($global:T.Mode -eq 'rename-plc') { $cp = "$cp (1)" }
            # XAE: after a download the PLC project's read-only state property CodeState changes with the new task
            if ($global:T.Mode -in 'code-state', 'code-state-edit') { $this.Xml = $this.Xml.Replace('Code unchanged', 'Code download necessary') }
            if ($global:T.Mode -eq 'code-state-edit') { $this.Xml = $this.Xml.Replace('<Name>LinkAlways</Name><Value>False<', '<Name>LinkAlways</Name><Value>True<') }
            $c = Add-MockNode $cp 621 (New-PlcTaskXml $cp $linked)
            if ($global:T.Mode -eq 'nolink') { $c.Xml = $c.Xml -replace '<LinkedTask>.*</LinkedTask>', '' }
            if ($global:T.Mode -eq 'notype') { $c.ItemType = $null }
            if ($global:T.Mode -eq 'busylink') {
                # New-TcTreeItem reads this XML too: busy only for the readback of Add-TcPlcTask
                $c | Add-Member -Force ScriptMethod ProduceXml { param($rec) if (@(Get-PSCallStack | Where-Object { $_.Command -eq 'New-TcTreeItem' }).Count -eq 0) { throw 'IDE_BUSY: mock' }; $this.Xml }
            }
            if ($global:T.Mode -eq 'badlink-nodelete') { $this | Add-Member ScriptMethod DeleteChild { param($n) $global:T.Mods.Add("DeleteChild $($this.PathName)^$n (ignored)") | Out-Null } -Force }
            Write-Output -NoEnumerate $c
            return
        }
        if ([int]$sub -eq 650) {
            if ($global:T.Mode -eq 'link-fail') { throw [System.Runtime.InteropServices.COMException]::new('E_FAIL (mock)', -2147467259) }
            # XAE accepts any name (measured); the mock rewrites the .TcTTO like XAE does
            $c = Add-MockNode $cp 650
            Write-Output -NoEnumerate $c
            return
        }
        throw [System.Runtime.InteropServices.COMException]::new('Not implemented', -2147467263)
    }
    $n | Add-Member ScriptMethod DeleteChild {
        param($cname)
        $global:T.Mods.Add("DeleteChild $($this.PathName)^$cname") | Out-Null
        if ($global:T.Mode -eq 'nodelete') { return }
        $cp = "$($this.PathName)^$cname"
        $real = @($this.Kids | Where-Object { $_ -eq $cp })[0]
        $this.Kids.Remove($real) | Out-Null
        $global:T.Nodes.Remove($real)
    }
    $n | Add-Member ScriptMethod ExportChild {
        param($cname, $file)
        $global:T.Exports.Add("$($this.PathName)|$cname|$file") | Out-Null
        if ($global:T.ExportMode -eq 'throw') { throw [System.Runtime.InteropServices.COMException]::new('Cannot export child (mock)', -2147467259) }
        if ($this.PathName -like 'TIPC^*' -and [System.IO.Path]::GetExtension($file) -ine '.zip') { throw [System.Runtime.InteropServices.COMException]::new("The filename '$file' doesn't specify a zip archive!", -2147467259) }
        [System.IO.File]::WriteAllText($file, "export $cname")
    }
    $global:T.Nodes[$Path] = $n
    $i = $Path.LastIndexOf('^')
    if ($i -gt 0) { $null = $global:T.Nodes[$Path.Substring(0, $i)].Kids.Add($Path) }
    Write-Output -NoEnumerate $n
}
function global:Set-NoAccess([string]$Dir, [bool]$On) {
    # Everyone: deny read / list / attributes, inherited; the owner can still change the ACL back
    $sid = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'Read, ExecuteFile', 'ContainerInherit, ObjectInherit', 'None', 'Deny')
    $di = New-Object System.IO.DirectoryInfo($Dir)
    $acl = $di.GetAccessControl('Access')
    if ($On) { $acl.AddAccessRule($rule) } else { $null = $acl.RemoveAccessRule($rule) }
    $di.SetAccessControl($acl)
}
function Reset-Mock {
    Remove-Item -LiteralPath (Join-Path $Root '.tcauto-backup') -Recurse -Force -ErrorAction SilentlyContinue
    $global:T.Nodes = @{}   # case-insensitive keys, like LookupTreeItem resolved MAIN for 'main' in this mock
    $global:T.Mods = [System.Collections.ArrayList]::new()
    $global:T.Exports = [System.Collections.ArrayList]::new()
    $global:T.SaveMode = 'ok'; $global:T.Saves = [System.Collections.ArrayList]::new(); $global:T.StaleTasks = @()
    Remove-Item -LiteralPath (Join-Path $Root '_Config') -Recurse -Force -ErrorAction SilentlyContinue
    $global:T.Mode = 'ok'; $global:T.ExportMode = 'ok'; $global:T.Dialog = $null; $global:T.DialogThrows = $false; $global:T.ThrowOnLookup = $null
    $null = Add-MockNode 'TIRT'
    $null = Add-MockNode 'TIRT^PlcTask' 19 (New-TaskXml 'TIRT^PlcTask' '100000' '20')
    $null = Add-MockNode 'TIPC'
    $null = Add-MockNode 'TIPC^plc' 56
    $null = Add-MockNode $P 600
    $null = Add-MockNode "$P^POUs" 601
    $null = Add-MockNode "$P^POUs^MAIN" 602
    $null = Add-MockNode "$P^POUs^PRG_Fast" 602
    $null = Add-MockNode "$P^POUs^FB_Motor" 604
    $null = Add-MockNode "$P^GVLs" 601
    $null = Add-MockNode "$P^GVLs^GVL_X" 615
    $null = Add-MockNode "$P^PlcTask" 621 (New-PlcTaskXml "$P^PlcTask" 'TIRT^PlcTask')
    $null = Add-MockNode "$P^PlcTask^MAIN" 650
}
$sm = New-Object PSObject
$sm | Add-Member ScriptMethod LookupTreeItem {
    param($p)
    if ($null -ne $global:T.ThrowOnLookup -and $p -eq $global:T.ThrowOnLookup -and $global:T.Nodes.ContainsKey($p)) { throw 'IDE_BUSY: mock lookup rejected' }
    # a COM error that is no IDE_* code, only for the readback of Add-TcPlcTask (both tasks exist, not inside New-TcTreeItem)
    if ($global:T.Mode -eq 'verify-throws' -and $p -eq 'TIRT^FastTask' -and $global:T.Nodes.ContainsKey('TIPC^plc^plc Project^FastTask') -and @(Get-PSCallStack | Where-Object { $_.Command -eq 'New-TcTreeItem' }).Count -eq 0) { throw [System.Runtime.InteropServices.COMException]::new('E_FAIL (mock readback)', -2147467259) }
    if (-not $global:T.Nodes.ContainsKey($p)) { throw [System.Runtime.InteropServices.COMException]::new("Item '$p' not found", [int]0x98510001) }
    Write-Output -NoEnumerate $global:T.Nodes[$p]
}
$global:T.Sm = $sm

& $mod {
    param($s)
    $script:TcIdeProcessId = $null; $script:TcIdeConnected = $true; $script:TcSolutionPath = $s
    function script:Assert-TcConnection { }
    function script:Get-TcSysManager { [CmdletBinding()] param([switch]$Refresh) , $global:T.Sm }
    function script:Find-TcIdeModalDialog { [CmdletBinding()] param([int]$ProcessId = 0, [int]$TimeoutSec = 5, [int]$PrepareTimeoutSec = 0, [switch]$Strict) if ($null -ne $global:ScanLog) { $null = $global:ScanLog.Add($TimeoutSec) }; if ($global:T.DialogThrows) { throw 'IDE_CRASHED: mock dialog scan' }; $global:T.Dialog }
    function script:Get-TcPlcProjectList { [CmdletBinding()] param($SysManager) @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = 'TIPC^plc^plc Project'; adsPort = 851 }) }
    function script:Resolve-TcPlcProjectPath { [CmdletBinding()] param($SysManager, [switch]$RequireSingle) 'TIPC^plc^plc Project' }
    # Project.Save as XAE does it (phase2-3.8.md P4): the .tsproj gets every TIRT task, unless SaveMode says otherwise
    function script:Invoke-TcPlcObjectSave {
        [CmdletBinding()] param([string]$ObjectPath, [string]$ExpectFile, [string]$ExpectLibrary, [string[]]$ExpectFiles, [string]$What, [string]$Done)
        $null = $global:T.Saves.Add("$ObjectPath|$ExpectFile")
        if ($global:T.SaveMode -eq 'fail') {
            return @{ Saved = $null; Error = (New-TcResult -Success $false -ErrorCode 'PROJECT_SAVE_FAILED' -ErrorMessage "$What was created in XAE but the project file was not saved (mock)" -Data ([PSCustomObject]@{ objectPath = $ObjectPath; createdInMemory = $true; savedToDisk = $false })) }
        }
        $root = Split-Path -Parent $script:TcSolutionPath
        $ts = Join-Path $root 'Task.tsproj'
        if ($global:T.SaveMode -eq 'no-tsproj-savefail2' -and @($global:T.Saves).Count -ge 2) {
            return @{ Saved = $null; Error = (New-TcResult -Success $false -ErrorCode 'PROJECT_SAVE_FAILED' -ErrorMessage "$What not saved (mock, second save)" -Data ([PSCustomObject]@{ objectPath = $ObjectPath })) }
        }
        if ($global:T.SaveMode -eq 'no-tsproj-savethrow2' -and @($global:T.Saves).Count -ge 2) { throw 'second save threw (mock)' }
        $names = if ($global:T.SaveMode -like 'no-tsproj*') { @('PlcTask') } else { @($global:T.Nodes['TIRT'].Kids | ForEach-Object { ($_ -split '\^')[-1] }) }
        $taskXml = foreach ($n in $names) {
            if ($global:T.SaveMode -like 'separate*' -and $n -ne 'PlcTask') { "<Task File=`"$n.xti`" />" } else { "<Task Id=`"1`"><Name>$n</Name></Task>" }
        }
        [System.IO.File]::WriteAllText($ts, '<TcSmProject><Project><System><Tasks>' + ($taskXml -join '') + '</Tasks></System></Project></TcSmProject>')
        if ($global:T.SaveMode -eq 'separate') {
            $rt = Join-Path $root '_Config\RT'; $null = New-Item -ItemType Directory -Path $rt -Force
            foreach ($n in @($names | Where-Object { $_ -ne 'PlcTask' })) { [System.IO.File]::WriteAllText((Join-Path $rt "$n.xti"), "<TcSmItem><Task><Name>$n</Name></Task></TcSmItem>") }
        }
        if ($global:T.SaveMode -eq 'bad-xml') { [System.IO.File]::WriteAllText($ts, '<TcSmProject><Project>') }
        if ($global:T.SaveMode -eq 'locked') { $global:T.Lock = [System.IO.File]::Open($ts, 'Open', 'ReadWrite', 'None') }
        if ($global:T.SaveMode -in 'separate-badxml', 'separate-noname') {
            $rt = Join-Path $root '_Config\RT'; $null = New-Item -ItemType Directory -Path $rt -Force
            [System.IO.File]::WriteAllText((Join-Path $rt 'FastTask.xti'), $(if ($global:T.SaveMode -eq 'separate-badxml') { '<TcSmItem>' } else { '<TcSmItem><Task><Name>Other</Name></Task></TcSmItem>' }))
        }
        if ($null -ne $global:T.TaskFiles) {
            # own files of the task: relative path -> task name inside (or the whole XML); $global:T.TaskRefs = the File attributes
            [System.IO.File]::WriteAllText($ts, '<TcSmProject><Project><System><Tasks><Task Id="1"><Name>PlcTask</Name></Task>' + ((@($global:T.TaskRefs) | ForEach-Object { "<Task File=`"$_`" />" }) -join '') + '</Tasks></System></Project></TcSmProject>')
            # $global:T.TaskHidden = the files / folders that get the Hidden attribute
            foreach ($f in $global:T.TaskFiles.Keys) {
                $full = Join-Path $root $f; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $full) -Force
                if ([System.IO.File]::Exists($full)) { [System.IO.File]::SetAttributes($full, 'Normal') }   # a Hidden file cannot be overwritten
                $in = [string]$global:T.TaskFiles[$f]
                [System.IO.File]::WriteAllText($full, $(if ($in.StartsWith('<')) { $in } else { "<TcSmItem><Task><Name>$in</Name></Task></TcSmItem>" }))
            }
            foreach ($f in @($global:T.TaskHidden | Where-Object { $_ })) { $full = Join-Path $root $f; [System.IO.File]::SetAttributes($full, ([System.IO.File]::GetAttributes($full) -bor [System.IO.FileAttributes]::Hidden)) }
            # $global:T.TaskNoAccess = a folder whose content nobody may list or read (real ACL)
            if ($global:T.TaskNoAccess) { Set-NoAccess (Join-Path $root $global:T.TaskNoAccess) $true }
        }
        # the .plcproj lists a <Compile Include> for every PLC task in memory ('stale': a removed one stays)
        $tasks = @($global:T.Nodes.Values | Where-Object { $_.ItemType -eq 621 } | ForEach-Object { $_.Name })
        if ($global:T.SaveMode -eq 'no-tsproj-stale') { $tasks = @($tasks + @($global:T.StaleTasks)) + @($tasks); $global:T.StaleTasks = @($tasks | Select-Object -Unique) }
        [System.IO.File]::WriteAllText((Join-Path $root 'plc\plc.plcproj'), '<Project><ItemGroup>' + ((@($tasks | Select-Object -Unique) | ForEach-Object { "<Compile Include=`"$_.TcTTO`" />" }) -join '') + '</ItemGroup></Project>')
        @{ Saved = [PSCustomObject]@{ tsproj = $ts; plcproj = (Join-Path $root 'plc\plc.plcproj'); verifiedFiles = @($ExpectFile) }; Error = $null }
    }
} $Sln
function Get-CodeChanged { & $mod { $e = Get-TcBuildRequired; if ($null -eq $e) { return $null }; (Get-TcBuildRequiredReasons $e)['code-changed'] } }
function Reset-BuildRequired { & $mod { $null = Clear-TcBuildRequired } }
function Get-Writes { @($global:T.Mods | Where-Object { $_ -match '^(CreateChild|ConsumeXml|DeleteChild) ' }) }

try {
    # ===== CycleTime unit (100 ns)
    $c1 = & $mod { ConvertTo-TcTaskCycleTime -CycleTimeUs 1000 }
    $c2 = & $mod { ConvertTo-TcTaskCycleTime -CycleTimeUs 2000 }
    $c3 = & $mod { ConvertTo-TcTaskCycleTime -CycleTimeUs 50 }
    Check 'CycleTime: us * 10 (1 ms = 10000, 2 ms = 20000, 50 us = 500)' ($c1 -eq 10000 -and $c2 -eq 20000 -and $c3 -eq 500) "$c1 $c2 $c3"

    # ===== Add-TcPlcTask: argument checks, dry-run
    Reset-Mock; Reset-BuildRequired
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 0
    Check 'AddPlcTask CycleTimeUs 0 -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS' -and (Get-Writes).Count -eq 0) (J $r.error)
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs -5
    Check 'AddPlcTask CycleTimeUs negative -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS') (J $r.error)
    $r = Add-TcPlcTask -Name 'a^b' -CycleTimeUs 1000
    Check 'AddPlcTask name with ^ -> INVALID_PARAMS' ($r.error.code -eq 'INVALID_PARAMS') (J $r.error)
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -Priority 10
    Check 'AddPlcTask dry-run: success, nothing written, CycleTime 10000 in the fragment' ($r.success -and $r.data.dryRun -and (Get-Writes).Count -eq 0 -and $r.data.cycleTime -eq 10000 -and $r.data.xml -eq '<TreeItem><TaskDef><CycleTime>10000</CycleTime><Priority>10</Priority></TaskDef></TreeItem>' -and @($r.data.plannedSteps).Count -eq 5) (J $r.data)
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000
    Check 'AddPlcTask dry-run without Priority: fragment has CycleTime only' ($r.success -and $r.data.xml -eq '<TreeItem><TaskDef><CycleTime>10000</CycleTime></TaskDef></TreeItem>' -and $null -eq $r.data.priority) (J $r.data)
    Check 'AddPlcTask dry-run records no BUILD_REQUIRED' ($null -eq (Get-CodeChanged)) "$(Get-CodeChanged)"
    $r = Add-TcPlcTask -Name plctask -CycleTimeUs 1000
    Check 'AddPlcTask existing name (other case) -> TASK_ALREADY_EXISTS in TIRT and plc' ($r.error.code -eq 'TASK_ALREADY_EXISTS' -and @($r.data.existingIn) -contains 'TIRT' -and @($r.data.existingIn) -contains 'plc' -and (Get-Writes).Count -eq 0) (J $r)

    # ===== Add-TcPlcTask: live success
    Reset-Mock; Reset-BuildRequired
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -Priority 10 -DryRun $false
    $tx = $global:T.Nodes['TIRT^FastTask']; $px = $global:T.Nodes["$P^FastTask"]
    Check 'AddPlcTask live: success, verified' ($r.success -and $r.data.verified) (J $r)
    Check 'AddPlcTask live: TIRT task with CycleTime 10000 / Priority 10' ($null -ne $tx -and $tx.Xml -match '<CycleTime>10000</CycleTime>' -and $tx.Xml -match '<Priority>10</Priority>' -and $r.data.readCycleTime -eq '10000' -and $r.data.readPriority -eq '10') "$($tx.Xml)"
    Check 'AddPlcTask live: PLC task 621 linked to TIRT^FastTask' ($null -ne $px -and $px.ItemType -eq 621 -and $r.data.linkedTask -eq 'TIRT^FastTask') (J $r.data)
    Check 'AddPlcTask live: order TIRT create -> ConsumeXml -> 621 create' ((Get-Writes) -join ';' -eq "CreateChild TIRT^FastTask/1;ConsumeXml TIRT^FastTask;CreateChild $P^FastTask/621") ((Get-Writes) -join ';')
    Check 'AddPlcTask live: verifyHint names _TaskInfo[n].CycleCount' ($r.data.verifyHint -match '_TaskInfo\[n\]\.CycleCount' -and $r.data.verifyHint -match 'not the TIRT order') "$($r.data.verifyHint)"
    Check 'AddPlcTask live: BUILD_REQUIRED code-changed recorded' ((Get-CodeChanged) -match 'Add-TcPlcTask FastTask' -and $r.data.buildRequired -match 'Add-TcPlcTask') "$(Get-CodeChanged)"
    Check 'P4 AddPlcTask live: project saved for <Name>.TcTTO, .tsproj read back' (@($global:T.Saves).Count -eq 1 -and $global:T.Saves[0] -eq "$P^FastTask|FastTask.TcTTO" -and $null -ne $r.data.projectSaved -and @($r.data.steps | Where-Object { $_.step -eq 'save' -and $_.success }).Count -eq 1) "$(J $r.data) $($global:T.Saves -join ';')"
    Check 'AddPlcTask live: steps recorded' (@($r.data.steps).Count -eq 5 -and @($r.data.steps | Where-Object { -not $_.success }).Count -eq 0) (J $r.data.steps)

    # the PLC was downloaded before: the new task turns CodeState of the PLC project into 'Code download necessary'.
    # VSProperties as in a real ProduceXml of a PLC project (category / readonly attributes); LinkAlways is an editable one.
    $stateXml = "<TreeItem><ItemName>plc Project</ItemName><PathName>$P</PathName><VSProperties><VSProperty category=`"Project States`" readonly=`"true`"><Name>MultiuserActive</Name><Value>Not Active</Value></VSProperty><VSProperty category=`"Project States`" readonly=`"true`"><Name>CodeState</Name><Value>Code unchanged</Value></VSProperty><VSProperty category=`"Advanced`"><Name>LinkAlways</Name><Value>False</Value></VSProperty></VSProperties></TreeItem>"
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'code-state'; $global:T.Nodes[$P].Xml = $stateXml
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 5000 -Priority 10 -DryRun $false
    Check 'AddPlcTask live: CodeState of the PLC project changes -> success, verified, both tasks kept, nothing deleted' ($r.success -and $r.data.verified -and $global:T.Nodes[$P].Xml -match 'Code download necessary' -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $global:T.Nodes.ContainsKey("$P^FastTask") -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0) (J $r)
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'code-state-edit'; $global:T.Nodes[$P].Xml = $stateXml
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 5000 -Priority 10 -DryRun $false
    Check 'AddPlcTask live: an editable property of the PLC project changes too -> still TASK_CREATE_FAILED, rolled back, only that change listed' ($r.error.code -eq 'TASK_CREATE_FAILED' -and $r.data.step -eq 'plc-create' -and $r.data.stepError.code -eq 'TREEITEM_VERIFY_FAILED' -and $r.data.stepError.message -match "'False' -> " -and $r.data.stepError.message -notmatch 'Code unchanged' -and $r.data.rolledBack -and -not $global:T.Nodes.ContainsKey("$P^FastTask")) (J $r)

    # P4: the save fails -> its error, objects kept in XAE memory (as Add-TcPou), task paths in data, recorded
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'fail'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'P4 AddPlcTask save fails -> PROJECT_SAVE_FAILED, no rollback, plcTaskPath in data, recorded' ((-not $r.success) -and $r.error.code -eq 'PROJECT_SAVE_FAILED' -and $r.data.createdInMemory -eq $true -and $r.data.plcTaskPath -eq "$P^FastTask" -and $global:T.Nodes.ContainsKey("$P^FastTask") -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and (Get-CodeChanged) -match 'project file not saved') "$(J $r)"
    # P4: saved, but the .tsproj on disk has no such task -> TASK_VERIFY_FAILED save-verify, rolled back
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'no-tsproj'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'P4 AddPlcTask .tsproj without the task -> TASK_VERIFY_FAILED step save-verify, rolled back' ((-not $r.success) -and $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and @($r.data.mismatches | Where-Object { $_.field -eq '.tsproj TIRT task' }).Count -eq 1 -and $r.data.rolledBack -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask')) "$(J $r.data)"
    Check 'S1 save-verify rollback saved again, .plcproj no longer lists FastTask.TcTTO -> rolledBack, diskState' ($r.data.diskState.saved -eq $true -and $r.data.diskState.tcttoListed -eq $false -and @($global:T.Saves).Count -eq 2 -and ([System.IO.File]::ReadAllText((Join-Path $Root 'plc\plc.plcproj'))) -notmatch 'FastTask\.TcTTO') "$(J $r.data.diskState) $($global:T.Saves -join ';')"
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'no-tsproj-stale'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    $hd = & $mod { Get-TcErrorHint -Code 'TASK_VERIFY_FAILED_DISK' }
    Check 'S1 .plcproj still lists FastTask.TcTTO after the rollback save -> rolledBack false, diskState, disk hint' ((-not $r.success) -and $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.rolledBack -eq $false -and $r.data.diskState.tcttoListed -eq $true -and $r.error.hint -eq $hd -and ([System.IO.File]::ReadAllText((Join-Path $Root 'plc\plc.plcproj'))) -match 'FastTask\.TcTTO') "$(J $r.data.diskState) | $($r.error.hint)"
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'no-tsproj-savefail2'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'S1 the rollback save fails -> rolledBack false, diskState.saveError, disk hint' ((-not $r.success) -and $r.data.rolledBack -eq $false -and $r.data.diskState.saved -eq $false -and $r.data.diskState.saveError -match 'second save' -and $r.error.hint -eq $hd) "$(J $r.data.diskState)"
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'no-tsproj-savethrow2'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'S1 the rollback save throws -> reported as rolled back tasks with an unknown .plcproj, never as kept tasks' ((-not $r.success) -and $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and $r.data.rolledBack -eq $false -and @($r.data.rollback | Where-Object { $_.removed }).Count -eq 2 -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask') -and -not $global:T.Nodes.ContainsKey("$P^FastTask") -and $r.data.diskState.saved -eq $false -and $r.data.diskState.saveError -match 'second save threw' -and $null -eq $r.data.PSObject.Properties['unreadable'] -and $r.error.message -match 'rolled back: removed' -and $r.error.message -notmatch 'NOT deleted' -and $r.error.hint -eq $hd) "$(J $r)"
    # N2: <Task File=...>: read back from that file
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'separate'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'N2 task in its own file (<Task File=...>) -> read back from _Config, success, warning appended' ($r.success -and @($r.data.warnings | Where-Object { $_ -like '*own file*FastTask.xti*' }).Count -eq 1) "$(J $r.data.warnings)"
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'separate-missing'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'N2 <Task File=...> without that file -> TASK_VERIFY_FAILED save-verify, tasks kept (the .tsproj names the task)' ($r.data.rolledBack -eq $false -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and (-not $r.success) -and $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and $r.error.message -match 'no such file') "$(J $r.error)"
    # PR #366 review 2: saved, but the file cannot be read back -> unknown, not "no such task": nothing deleted, no second save
    foreach ($m in 'locked', 'bad-xml', 'separate-badxml') {
        Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = $m
        try { $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false }
        finally { if ($null -ne $global:T.Lock) { $global:T.Lock.Dispose(); $global:T.Lock = $null } }
        Check "save-verify file not readable ($m) -> TASK_VERIFY_FAILED, data.unreadable, both tasks kept, saved once" ($r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and (@($r.data.unreadable) -join ',') -eq '.tsproj TIRT task' -and $r.data.rolledBack -eq $false -and $r.data.verified -eq $false -and $null -ne $r.data.projectSaved -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and @($global:T.Saves).Count -eq 1 -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $global:T.Nodes.ContainsKey("$P^FastTask") -and $r.error.message -match 'NOT deleted' -and (Get-CodeChanged) -match 'not verified') "$(J $r.data) $($r.error.message)"
    }
    Reset-Mock; Reset-BuildRequired; $global:T.SaveMode = 'separate-noname'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'save-verify own file read, without the task -> still rolled back' ($r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and $r.data.rolledBack -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask')) "$(J $r.data)"
    # several files of the task's name: the one the .tsproj means decides, never the first one found.
    # The first and the third case are a pair: whatever order the folders are listed in, one of them has the wrong file first.
    $nested = { param($own) "<TcSmItem><Task Id=`"6`">$own<Vars><Name>Inputs</Name><Var><Name>FastTask</Name></Var></Vars></Task></TcSmItem>" }
    $own = @(
        @{ N = 'wrong file in _Config\A, right one in _Config\RT'; Refs = @('FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'wrong file next to the .tsproj'; Refs = @('FastTask.xti'); Files = @{ 'FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'the other way round'; Refs = @('FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'FastTask'; '_Config\RT\FastTask.xti' = 'Other' }; Want = 'kept' }
        @{ N = 'two references of that name'; Refs = @('_Config\RT\FastTask.xti', '_Config\A\FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'folder that cannot be listed'; Refs = @('FastTask.xti'); Files = @{ 'FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept'; Deny = $true }
        @{ N = 'right file Hidden, wrong one visible'; Refs = @('FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Hidden = @('_Config\RT\FastTask.xti'); Want = 'kept' }
        @{ N = 'right file in a Hidden folder, wrong one visible'; Refs = @('FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Hidden = @('_Config\RT'); Want = 'kept' }
        @{ N = 'the only file is Hidden'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = 'FastTask' }; Hidden = @('_Config\RT\FastTask.xti'); Want = '_Config\RT\FastTask.xti' }
        @{ N = 'reference ./ with a wrong file next to the .tsproj'; Refs = @('./FastTask.xti'); Files = @{ 'FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'reference .\ with a wrong file next to the .tsproj'; Refs = @('.\FastTask.xti'); Files = @{ 'FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'referenced folder without access'; Refs = @('Own\FastTask.xti'); Files = @{ 'Own\FastTask.xti' = 'FastTask'; '_Config\A\Own\FastTask.xti' = 'Other' }; NoAccess = 'Own'; Want = 'kept' }
        @{ N = 'reference with .. in it'; Refs = @('RT/../RT/FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'file name of the reference in another case'; Refs = @('fasttask.xti'); Files = @{ '_Config\RT\fasttask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'file name on disk in another case than the reference'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\fasttask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'name written as __FILENAME__ (as ExportChild does)'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\fasttask.xti' = '__FILENAME__' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'another task with a variable of that name'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = (& $nested '<Name>Other</Name>') }; Want = 'rollback' }
        @{ N = 'task with an empty name'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = '<TcSmItem><Task Id="6"><Name/></Task></TcSmItem>' }; Want = 'kept' }
        @{ N = 'task with a blank name'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = "<TcSmItem><Task Id=`"6`"><Name> `t </Name></Task></TcSmItem>" }; Want = 'kept' }
        @{ N = 'reference with folder, wrong file next to the .tsproj, right one below _Config'; Refs = @('RT\FastTask.xti'); Files = @{ 'RT\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = 'kept' }
        @{ N = 'reference with folder, right file next to the .tsproj, wrong one below _Config'; Refs = @('RT\FastTask.xti'); Files = @{ 'RT\FastTask.xti' = 'FastTask'; '_Config\RT\FastTask.xti' = 'Other' }; Want = 'kept' }
        @{ N = 'reference with folder, one of two files is no valid XML'; Refs = @('RT\FastTask.xti'); Files = @{ 'RT\FastTask.xti' = 'FastTask'; '_Config\RT\FastTask.xti' = '<TcSmItem>' }; Want = 'kept' }
        @{ N = 'reference with folder, both files have the task'; Refs = @('RT\FastTask.xti'); Files = @{ 'RT\FastTask.xti' = 'FastTask'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'task without a name of its own'; Refs = @('FastTask.xti'); Files = @{ '_Config\RT\FastTask.xti' = (& $nested '') }; Want = 'kept' }
        @{ N = 'reference with its folder below _Config'; Refs = @('RT\FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'reference relative to the .tsproj'; Refs = @('_Config/RT/FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'Other'; '_Config\RT\FastTask.xti' = 'FastTask' }; Want = '_Config\RT\FastTask.xti' }
        @{ N = 'reference with folder, that file has another task'; Refs = @('RT\FastTask.xti'); Files = @{ '_Config\A\FastTask.xti' = 'FastTask'; '_Config\RT\FastTask.xti' = 'Other' }; Want = 'rollback' }
    )
    foreach ($c in $own) {
        Reset-Mock; Reset-BuildRequired; $global:T.TaskRefs = $c.Refs; $global:T.TaskFiles = $c.Files; $global:T.TaskHidden = $c.Hidden; $global:T.TaskNoAccess = $c.NoAccess
        if ($c.Deny) { & $mod { function script:Get-ChildItem { [CmdletBinding()] param($LiteralPath, [switch]$Recurse, [switch]$File, [switch]$Force, $Filter) Write-Error 'Access denied (mock)' } } }
        try { $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false }
        finally { if ($c.Deny) { . $mod { Remove-Item function:Get-ChildItem } }; $global:T.TaskFiles = $null; $global:T.TaskHidden = $null; $global:T.TaskNoAccess = $null
            if ($c.NoAccess) { Set-NoAccess (Join-Path $Root $c.NoAccess) $false; Remove-Item -LiteralPath (Join-Path $Root $c.NoAccess) -Recurse -Force }
            Remove-Item -LiteralPath (Join-Path $Root 'FastTask.xti') -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Join-Path $Root 'RT') -Recurse -Force -ErrorAction SilentlyContinue
        }
        $deletes = @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count
        $ok = switch ($c.Want) {
            'kept' { $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'save-verify' -and $r.data.rolledBack -eq $false -and (@($r.data.unreadable) -join ',') -eq '.tsproj TIRT task' -and $deletes -eq 0 -and @($global:T.Saves).Count -eq 1 -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $global:T.Nodes.ContainsKey("$P^FastTask") }
            'rollback' { $r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.rolledBack -eq $true -and $deletes -eq 2 }
            default { $r.success -and @($r.data.warnings | Where-Object { $_ -like "*$($c.Want)*" }).Count -eq 1 }
        }
        Check "own task file, $($c.N) -> $($c.Want)" ([bool]$ok) "$($r.error.message) deletes=$deletes $(J $r.data.warnings)"
    }
    Reset-Mock; $global:T.SaveMode = 'ok'; $null = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    $h = & $mod { param($p) Test-TcTsProjHasTask -Path $p -Name 'fasttask' } (Join-Path $Root 'Task.tsproj')
    Check 'P4 Test-TcTsProjHasTask: case-sensitive name' (-not $h.Found) "$($h | ConvertTo-Json -Compress)"
    $nt = Join-Path $Root 'Nested.tsproj'
    [System.IO.File]::WriteAllText($nt, '<TcSmProject><Project><System><Tasks><Task Id="1"><Name>PlcTask</Name><Vars><Name>Inputs</Name><Var><Name>FastTask</Name></Var></Vars></Task></Tasks></System></Project></TcSmProject>')
    $h = & $mod { param($p) Test-TcTsProjHasTask -Path $p -Name 'FastTask' } $nt
    Check 'Test-TcTsProjHasTask: a variable of that name below another task in the .tsproj is not the task' (-not $h.Found -and -not $h.Unreadable) "$($h | ConvertTo-Json -Compress)"

    # ===== Add-TcPlcTask: rollback
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'plc-fail'
    $global:ScanLog = [System.Collections.ArrayList]::new()
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    # #321 review M2: the rollback DeleteChild keeps the 5 s scan of master (the tool budget is still 120 s)
    Check 'M2 AddPlcTask rollback: Remove-TcTreeItem gates scan with 5 s' (@($global:ScanLog).Count -ge 2 -and @($global:ScanLog | Where-Object { $_ -ne 5 }).Count -eq 0) "scans=$(@($global:ScanLog) -join ',')"
    $global:ScanLog = $null
    Check 'AddPlcTask 621 fails -> TASK_CREATE_FAILED step plc-create' ($r.error.code -eq 'TASK_CREATE_FAILED' -and $r.data.step -eq 'plc-create' -and $null -ne $r.data.stepError) (J $r.error)
    Check 'AddPlcTask 621 fails -> TIRT task rolled back' (-not $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $r.data.rolledBack -and @($r.data.rollback).Count -eq 1 -and $r.data.rollback[0].path -eq 'TIRT^FastTask' -and $r.data.rollback[0].removed) (J $r.data.rollback)
    Check 'AddPlcTask 621 fails -> message says rolled back, BUILD_REQUIRED recorded' ($r.error.message -match 'rolled back' -and (Get-CodeChanged) -match 'Add-TcPlcTask FastTask \[failed at plc-create\]') "$($r.error.message) | $(Get-CodeChanged)"

    Reset-Mock; $global:T.Mode = 'badlink'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask wrong LinkedTask -> TASK_VERIFY_FAILED, both objects rolled back' ($r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'verify' -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask') -and -not $global:T.Nodes.ContainsKey("$P^FastTask") -and $r.data.rolledBack -and @($r.data.rollback).Count -eq 2 -and $r.data.rollback[0].path -eq "$P^FastTask") (J $r.data)
    Check 'AddPlcTask wrong LinkedTask -> mismatches name the field' (@($r.data.mismatches | Where-Object { $_.field -eq 'PlcTaskDef/LinkedTask' -and $_.actual -eq 'TIRT^PlcTask' }).Count -eq 1) (J $r.data.mismatches)

    # PR #366 review: a readback without a value is not a mismatch - nothing is deleted; a value that differs still is
    foreach ($m in 'nolink', 'notype') {
        Reset-Mock; Reset-BuildRequired; $global:T.Mode = $m
        $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
        $field = if ($m -eq 'nolink') { 'PlcTaskDef/LinkedTask' } else { 'PLC task ItemType' }
        Check "AddPlcTask readback without a value ($m) -> TASK_VERIFY_FAILED, data.unreadable, both tasks kept" ($r.error.code -eq 'TASK_VERIFY_FAILED' -and (@($r.data.unreadable) -join ',') -eq $field -and $r.data.rolledBack -eq $false -and $r.data.verified -eq $false -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $r.error.message -match 'NOT deleted' -and (Get-CodeChanged) -match 'not verified') "$(J $r.data) $($r.error.message)"
    }
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'busylink'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask IDE busy during the readback -> IDE_BUSY, both tasks kept' ($r.error.code -eq 'IDE_BUSY' -and $r.data.rolledBack -eq $false -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $r.error.message -match 'NOT deleted: TIRT\^FastTask') "$(J $r.error)"

    Check 'AddPlcTask IDE busy during the readback -> data.step verify, data.unreadable, verified false' ($r.data.step -eq 'verify' -and @($r.data.unreadable).Count -eq 1 -and $r.data.verified -eq $false) "$(J $r.data)"
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'verify-throws'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask exception during the readback -> TASK_VERIFY_FAILED, data.unreadable, both tasks kept, reason in the message' ($r.error.code -eq 'TASK_VERIFY_FAILED' -and $r.data.step -eq 'verify' -and @($r.data.unreadable).Count -eq 1 -and $r.data.rolledBack -eq $false -and $r.data.verified -eq $false -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $global:T.Nodes.ContainsKey("$P^FastTask") -and $r.error.message -match 'NOT deleted' -and $r.error.message -match 'E_FAIL \(mock readback\)' -and $r.error.hint -eq (& $mod { Get-TcErrorHint -Code 'CREATED_NOT_READABLE' }) -and (Get-CodeChanged) -match 'not verified') "$(J $r)"

    Reset-Mock; $global:T.Mode = 'consume-ignore'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask CycleTime not applied -> TASK_CREATE_FAILED step cycle-time, TIRT task rolled back' ($r.error.code -eq 'TASK_CREATE_FAILED' -and $r.data.step -eq 'cycle-time' -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask') -and $r.data.rolledBack) (J $r.data)

    Reset-Mock; $global:T.Mode = 'tirt-fail'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask TIRT create fails -> TASK_CREATE_FAILED step tirt-create, nothing to roll back' ($r.error.code -eq 'TASK_CREATE_FAILED' -and $r.data.step -eq 'tirt-create' -and @($r.data.rollback).Count -eq 0 -and $r.data.rolledBack) (J $r.data)

    # rollback that cannot delete (TIRT DeleteChild does nothing): reported, not hidden
    Reset-Mock; $global:T.Mode = 'plc-fail'
    $r = & {
        $global:T.Nodes['TIRT'] | Add-Member ScriptMethod DeleteChild { param($cname) $global:T.Mods.Add("DeleteChild TIRT^$cname") | Out-Null } -Force
        Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    }
    Check 'AddPlcTask rollback that fails -> rolledBack false, message says ROLLBACK INCOMPLETE' ($r.error.code -eq 'TASK_CREATE_FAILED' -and -not $r.data.rolledBack -and $r.error.message -match 'ROLLBACK INCOMPLETE' -and $global:T.Nodes.ContainsKey('TIRT^FastTask')) (J $r.data.rollback)

    # S1: a modal dialog before the first CreateChild -> nothing called, nothing recorded
    Reset-Mock; Reset-BuildRequired; $global:T.Dialog = [PSCustomObject]@{ Title = 'Microsoft Visual Studio'; Text = 'Assertion Failed'; Kind = 'unknown'; Buttons = @('OK') }
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask modal dialog -> IDE_MODAL_DIALOG, nothing created, BUILD_REQUIRED not recorded' ($r.error.code -eq 'IDE_MODAL_DIALOG' -and (Get-Writes).Count -eq 0 -and $null -eq (Get-CodeChanged) -and $null -eq $r.data.PSObject.Properties['buildRequired']) "$(J $r.error) | $(Get-CodeChanged)"

    # S2: XAE renames the PLC task -> failure, the renamed object (data.createdPath) is rolled back
    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'rename-plc'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask PLC task renamed by XAE -> TASK_CREATE_FAILED plc-create, renamed path and TIRT task rolled back' ($r.error.code -eq 'TASK_CREATE_FAILED' -and $r.data.step -eq 'plc-create' -and $r.data.rollback[0].path -eq "$P^FastTask (1)" -and $r.data.rolledBack -and -not $global:T.Nodes.ContainsKey("$P^FastTask (1)") -and -not $global:T.Nodes.ContainsKey('TIRT^FastTask')) (J $r.data.rollback)

    # S3: the PLC task cannot be deleted -> the TIRT task is left, SKIPPED_DEPENDENT
    Reset-Mock; $global:T.Mode = 'badlink-nodelete'
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    $skip = @($r.data.rollback | Where-Object { $_.path -eq 'TIRT^FastTask' })[0]
    Check 'AddPlcTask PLC task not deletable -> TIRT task SKIPPED_DEPENDENT, not deleted, message says delete the PLC task first' ($r.error.code -eq 'TASK_VERIFY_FAILED' -and -not $r.data.rolledBack -and $skip.code -eq 'SKIPPED_DEPENDENT' -and -not $skip.removed -and $global:T.Nodes.ContainsKey('TIRT^FastTask') -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild TIRT^*' }).Count -eq 0 -and $r.error.message -match 'delete the PLC task first' -and $r.error.hint -match 'SKIPPED_DEPENDENT') "$(J $r.data.rollback) | $($r.error.message)"

    # S5: name only below TIRT -> the TIRT-only hint
    Reset-Mock
    $null = Add-MockNode 'TIRT^Lonely' 19 (New-TaskXml 'TIRT^Lonely')
    $r = Add-TcPlcTask -Name Lonely -CycleTimeUs 1000
    $h = & $mod { Get-TcErrorHint -Code 'TASK_ALREADY_EXISTS_TIRT' }
    Check 'AddPlcTask name only in TIRT -> TASK_ALREADY_EXISTS with the TIRT-only hint' ($r.error.code -eq 'TASK_ALREADY_EXISTS' -and (@($r.data.existingIn) -join ',') -eq 'TIRT' -and $r.error.hint -eq $h -and $r.error.hint -notmatch 'Add-TcTaskProgram') "$(J $r.error)"
    $r = Add-TcPlcTask -Name PlcTask -CycleTimeUs 1000
    Check 'AddPlcTask name in plc -> TASK_ALREADY_EXISTS hint names Add-TcTaskProgram' ($r.error.code -eq 'TASK_ALREADY_EXISTS' -and $r.error.hint -match 'Add-TcTaskProgram') "$(J $r.error)"

    # N5: an exception after the first steps -> data.steps and the rollback are still in the result
    Reset-Mock; Reset-BuildRequired; $global:T.ThrowOnLookup = "$P^FastTask"
    $r = Add-TcPlcTask -Name FastTask -CycleTimeUs 1000 -DryRun $false
    Check 'AddPlcTask exception path -> data.steps, rollback of the TIRT task, BUILD_REQUIRED recorded' ((-not $r.success) -and @($r.data.steps).Count -eq 3 -and $null -ne $r.data.PSObject.Properties['rollback'] -and @($r.data.rollback | Where-Object { $_.path -eq 'TIRT^FastTask' -and $_.removed }).Count -eq 1 -and (Get-CodeChanged) -match 'Add-TcPlcTask FastTask') "$(J $r)"

    # ===== Add-TcTaskProgram
    Reset-Mock; Reset-BuildRequired
    $r = Add-TcTaskProgram -ProgramName PRG_Fast
    Check 'Link dry-run: success, nothing created' ($r.success -and $r.data.plannedPath -eq "$P^PlcTask^PRG_Fast" -and (Get-Writes).Count -eq 0 -and $null -eq (Get-CodeChanged)) (J $r.data)
    $r = Add-TcTaskProgram -ProgramName NoSuchProg
    Check 'Link: missing name -> TASK_PROGRAM_INVALID not-found' ($r.error.code -eq 'TASK_PROGRAM_INVALID' -and $r.data.reason -eq 'not-found' -and (Get-Writes).Count -eq 0) (J $r)
    $r = Add-TcTaskProgram -ProgramName FB_Motor
    Check 'Link: function block -> TASK_PROGRAM_INVALID not-a-program' ($r.error.code -eq 'TASK_PROGRAM_INVALID' -and $r.data.reason -eq 'not-a-program' -and $r.data.itemType -eq 604) (J $r)
    $r = Add-TcTaskProgram -ProgramName GVL_X
    Check 'Link: GVL -> TASK_PROGRAM_INVALID not-a-program' ($r.error.code -eq 'TASK_PROGRAM_INVALID' -and $r.data.reason -eq 'not-a-program' -and $r.data.objectKind -eq 'GVL') (J $r)
    $r = Add-TcTaskProgram -ProgramName prg_fast
    Check 'Link: other case -> TASK_PROGRAM_INVALID case-mismatch with actualName' ($r.error.code -eq 'TASK_PROGRAM_INVALID' -and $r.data.reason -eq 'case-mismatch' -and $r.data.actualName -eq 'PRG_Fast' -and (Get-Writes).Count -eq 0) (J $r)
    $r = Add-TcTaskProgram -ProgramName MAIN
    Check 'Link: already linked -> TASK_PROGRAM_ALREADY_LINKED' ($r.error.code -eq 'TASK_PROGRAM_ALREADY_LINKED' -and $r.data.existingLink -eq 'MAIN' -and (Get-Writes).Count -eq 0) (J $r)
    $r = Add-TcTaskProgram -ProgramName PRG_Fast -PlcTask NoTask
    Check 'Link: task missing -> TASK_NOT_FOUND with plcTasks' ($r.error.code -eq 'TASK_NOT_FOUND' -and $r.data.reason -eq 'not-found' -and @($r.data.plcTasks) -contains 'PlcTask') (J $r)
    $r = Add-TcTaskProgram -ProgramName PRG_Fast -PlcTask POUs
    Check 'Link: -PlcTask not a 621 -> TASK_NOT_FOUND not-a-task' ($r.error.code -eq 'TASK_NOT_FOUND' -and $r.data.reason -eq 'not-a-task') (J $r)
    Check 'Link: refused requests record nothing' ($null -eq (Get-CodeChanged) -and (Get-Writes).Count -eq 0) "$(Get-CodeChanged)"

    $r = Add-TcTaskProgram -ProgramName PRG_Fast -DryRun $false
    Check 'Link live: success, 650 below the task, verified' ($r.success -and $r.data.verified -and $global:T.Nodes["$P^PlcTask^PRG_Fast"].ItemType -eq 650 -and @($r.data.linkedPrograms) -contains 'PRG_Fast') (J $r.data)
    Check 'Link live: .TcTTO of the task backed up' (@($r.data.backupFiles | Where-Object { $_ -like '*PlcTask.TcTTO' -and (Test-Path -LiteralPath $_) }).Count -eq 1) (J $r.data.backupFiles)
    Check 'Link live: BUILD_REQUIRED code-changed' ((Get-CodeChanged) -match 'Add-TcTaskProgram PRG_Fast -> PlcTask') "$(Get-CodeChanged)"

    Reset-Mock; Reset-BuildRequired; $global:T.Mode = 'link-fail'
    $r = Add-TcTaskProgram -ProgramName PRG_Fast -DryRun $false
    Check 'Link live, XAE refuses -> TREEITEM_CREATE_FAILED, recorded (the API was called)' ($r.error.code -eq 'TREEITEM_CREATE_FAILED' -and $r.data.step -eq 'create' -and (Get-CodeChanged) -match 'Add-TcTaskProgram PRG_Fast -> PlcTask \[failed\]') "$(J $r.error) | $(Get-CodeChanged)"

    Reset-Mock; Reset-BuildRequired; $global:T.Dialog = [PSCustomObject]@{ Title = 'Microsoft Visual Studio'; Text = 'Assertion Failed'; Kind = 'unknown'; Buttons = @('OK') }
    $r = Add-TcTaskProgram -ProgramName PRG_Fast -DryRun $false
    Check 'Link live, modal dialog -> IDE_MODAL_DIALOG, nothing created, nothing recorded' ($r.error.code -eq 'IDE_MODAL_DIALOG' -and (Get-Writes).Count -eq 0 -and $null -eq (Get-CodeChanged)) (J $r.error)

    # S4: the hint names data.existingLink
    Reset-Mock
    $r = Add-TcTaskProgram -ProgramName MAIN
    Check 'Link already linked -> hint uses -ProgramName <data.existingLink>' ($r.error.code -eq 'TASK_PROGRAM_ALREADY_LINKED' -and $r.error.hint -match '-ProgramName <data.existingLink>') "$($r.error.hint)"

    # N3: the name is only linked (650 in two tasks), the program itself is missing -> not-found
    Reset-Mock
    $null = Add-MockNode "$P^PlcTask^Ghost" 650
    $null = Add-MockNode "$P^Task2" 621 (New-PlcTaskXml "$P^Task2" 'TIRT^Task2')
    $null = Add-MockNode "$P^Task2^Ghost" 650
    $r = Add-TcTaskProgram -ProgramName Ghost -PlcTask Task2
    Check 'Link: only program calls of that name (650 x2) -> TASK_PROGRAM_INVALID not-found, not POU_AMBIGUOUS' ($r.error.code -eq 'TASK_PROGRAM_INVALID' -and $r.data.reason -eq 'not-found' -and @($r.data.programCalls).Count -eq 2) (J $r)

    # N2: an exception before CreateChild -> not recorded
    Reset-Mock; Reset-BuildRequired; $global:T.DialogThrows = $true
    $r = Add-TcTaskProgram -ProgramName PRG_Fast -DryRun $false
    Check 'Link: exception before CreateChild -> error, nothing created, BUILD_REQUIRED not recorded' ((-not $r.success) -and (Get-Writes).Count -eq 0 -and $null -eq (Get-CodeChanged)) "$(J $r.error) | $(Get-CodeChanged)"

    # ===== Remove-TcTaskProgram
    Reset-Mock; Reset-BuildRequired
    $r = Remove-TcTaskProgram -ProgramName MAIN
    Check 'Unlink dry-run: success, nothing removed' ($r.success -and $r.data.callPath -eq "$P^PlcTask^MAIN" -and $r.data.itemType -eq 650 -and (Get-Writes).Count -eq 0 -and $global:T.Nodes.ContainsKey("$P^PlcTask^MAIN")) (J $r.data)
    $r = Remove-TcTaskProgram -ProgramName main
    Check 'Unlink: other case -> TASK_PROGRAM_NOT_LINKED with caseMatches' ($r.error.code -eq 'TASK_PROGRAM_NOT_LINKED' -and @($r.data.caseMatches) -contains 'MAIN' -and (Get-Writes).Count -eq 0) (J $r)
    $r = Remove-TcTaskProgram -ProgramName PRG_Fast
    Check 'Unlink: not linked -> TASK_PROGRAM_NOT_LINKED' ($r.error.code -eq 'TASK_PROGRAM_NOT_LINKED') (J $r.error)
    $r = Remove-TcTaskProgram -ProgramName MAIN -PlcTask NoTask
    Check 'Unlink: task missing -> TASK_NOT_FOUND' ($r.error.code -eq 'TASK_NOT_FOUND') (J $r.error)

    $global:ScanLog = [System.Collections.ArrayList]::new()
    $r = Remove-TcTaskProgram -ProgramName MAIN -DryRun $false
    Check 'M2 Unlink live: Remove-TcTreeItem gates scan with 5 s (#321 review)' (@($global:ScanLog).Count -ge 2 -and @($global:ScanLog | Where-Object { $_ -ne 5 }).Count -eq 0) "scans=$(@($global:ScanLog) -join ',')"
    $global:ScanLog = $null
    Check 'Unlink live: success, call removed, verified' ($r.success -and $r.data.verified -and -not $global:T.Nodes.ContainsKey("$P^PlcTask^MAIN") -and $r.data.remainingCalls -eq 0) (J $r.data)
    Check 'Unlink live: .TcTTO backed up and the call exported (.zip) before DeleteChild' (@($r.data.taskBackupFiles | Where-Object { $_ -like '*PlcTask.TcTTO' -and (Test-Path -LiteralPath $_) }).Count -eq 1 -and [string]$r.data.exportPath -like '*.zip' -and (Test-Path -LiteralPath ([string]$r.data.exportPath))) (J $r.data)
    Check 'Unlink live: the program itself stays' ($global:T.Nodes.ContainsKey("$P^POUs^MAIN")) ''
    Check 'Unlink live: BUILD_REQUIRED code-changed' ((Get-CodeChanged) -match 'Remove-TcTaskProgram MAIN <- PlcTask') "$(Get-CodeChanged)"

    Reset-Mock; $global:T.ExportMode = 'throw'
    $r = Remove-TcTaskProgram -ProgramName MAIN -DryRun $false
    $tto = @($r.data.taskBackupFiles)[0]
    $w = @($r.data.warnings | Where-Object { $_ -match 'restorable backup is the \.TcTTO copy' })
    Check 'Unlink live, ExportChild fails but .TcTTO copied -> removed, warning names the .TcTTO copy and the restore (not measured)' ($r.success -and -not $global:T.Nodes.ContainsKey("$P^PlcTask^MAIN") -and $w.Count -eq 1 -and $w[0].Contains([string]$tto) -and $w[0] -match 'Reset-TcSolution' -and $w[0] -match 'not measured yet' -and $w[0] -match 'ExportChild backup failed') (J $r.data.warnings)
    Check 'Unlink live, ExportChild fails: the misleading generic -AllowNoExport warning is gone' (@($r.data.warnings | Where-Object { $_ -match '-AllowNoExport: deleting with only the ProduceXml' }).Count -eq 0) (J $r.data.warnings)

    Reset-Mock; $global:T.ExportMode = 'throw'
    Remove-Item -LiteralPath (Join-Path $Root 'plc\PlcTask.TcTTO') -Force
    $r = Remove-TcTaskProgram -ProgramName MAIN -DryRun $false
    Check 'Unlink live, ExportChild fails and no .TcTTO -> TREEITEM_BACKUP_FAILED, nothing removed' ($r.error.code -eq 'TREEITEM_BACKUP_FAILED' -and $global:T.Nodes.ContainsKey("$P^PlcTask^MAIN") -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0) (J $r.error)
    [System.IO.File]::WriteAllText((Join-Path $Root 'plc\PlcTask.TcTTO'), '<TcPlcObject/>')

    Reset-Mock; $global:T.Mode = 'nodelete'
    $r = Remove-TcTaskProgram -ProgramName MAIN -DryRun $false
    Check 'Unlink live, DeleteChild does nothing -> TREEITEM_VERIFY_FAILED' ($r.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $global:T.Nodes.ContainsKey("$P^PlcTask^MAIN")) (J $r.error)

    # N2: parent-mismatch is refused before DeleteChild -> not recorded
    Reset-Mock; Reset-BuildRequired
    $global:T.Nodes["$P^PlcTask^MAIN"].PathName = "$P^OtherTask^MAIN"
    $r = Remove-TcTaskProgram -ProgramName MAIN -DryRun $false
    Check 'Unlink: parent-mismatch -> TREEITEM_DELETE_FAILED, nothing deleted, BUILD_REQUIRED not recorded' ($r.error.code -eq 'TREEITEM_DELETE_FAILED' -and @(Get-Writes | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $null -eq (Get-CodeChanged)) "$(J $r.error) | $(Get-CodeChanged)"

    # ===== backup rule: a PLC task node (621) backs up its .TcTTO
    $d = & $mod { param($root, $p) Find-TcTreeItemDiskFile -SolutionDir $root -Path "$p^PlcTask" -Name 'PlcTask' -ItemType 621 } $Root $P
    Check 'disk file rule: 621 -> <task>.TcTTO' (@($d.Files).Count -eq 1 -and $d.Files[0] -like '*PlcTask.TcTTO') (J $d)

    # ===== hints / tools.json
    $codes = @('TASK_ALREADY_EXISTS', 'TASK_NOT_FOUND', 'TASK_PROGRAM_INVALID', 'TASK_PROGRAM_ALREADY_LINKED', 'TASK_PROGRAM_NOT_LINKED', 'TASK_CREATE_FAILED', 'TASK_VERIFY_FAILED')
    $missing = @($codes | Where-Object { [string]::IsNullOrWhiteSpace((& $mod { param($c) Get-TcErrorHint -Code $c } $_)) })
    Check 'hints exist for every new TASK_* code' ($missing.Count -eq 0) ($missing -join ',')
    $tj = Join-Path $PSScriptRoot '..\..\mcp-server\tools.json'
    $tools = @((Get-Content -LiteralPath $tj -Raw -Encoding UTF8 | ConvertFrom-Json).tools)
    $byName = @{}; foreach ($t in $tools) { $byName[$t.name] = $t }
    $t = $byName['AddPlcTask']
    Check 'tools.json AddPlcTask: Add-TcPlcTask, not destructive, Name + CycleTimeUs required, DryRun true' ($null -ne $t -and $t.cmdlet -eq 'Add-TcPlcTask' -and $t.annotations.destructiveHint -eq $false -and @($t.inputSchema.required) -contains 'CycleTimeUs' -and @($t.inputSchema.required) -contains 'Name' -and $t.inputSchema.properties.DryRun.default -eq $true -and $null -eq $t.inputSchema.properties.Priority.default) (J $t.inputSchema)
    $t = $byName['LinkProgramToTask']
    Check 'tools.json LinkProgramToTask: Add-TcTaskProgram, PlcTask default PlcTask, DryRun true' ($null -ne $t -and $t.cmdlet -eq 'Add-TcTaskProgram' -and $t.inputSchema.properties.PlcTask.default -eq 'PlcTask' -and $t.inputSchema.properties.DryRun.default -eq $true) (J $t.inputSchema)
    $t = $byName['UnlinkProgramFromTask']
    Check 'tools.json UnlinkProgramFromTask: Remove-TcTaskProgram, destructive, DryRun true' ($null -ne $t -and $t.cmdlet -eq 'Remove-TcTaskProgram' -and $t.annotations.destructiveHint -eq $true -and $t.inputSchema.properties.DryRun.default -eq $true) (J $t.annotations)
}
catch {
    Check 'unexpected-exception' $false "$($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
}
finally {
    & $mod { $script:TcIdeConnected = $false; $script:TcSolutionPath = $null }
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $env:TCAUTO_STATE_DIR -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\TCAUTO_STATE_DIR -ErrorAction SilentlyContinue
}

"failed: $fail"
exit [Math]::Min($fail, 255)
