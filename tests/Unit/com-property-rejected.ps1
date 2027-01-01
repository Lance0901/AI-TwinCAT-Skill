# Unit: a COM property getter that a busy IDE rejects (PR #366). '$item.Name' gives $null without an error then (the PowerShell COM
# adapter swallows 0x80010001), so [string] made '' and [int] made 0 of it: a name conflict missed, a child lost, "0 projects failed".
# Every place reads through Read-TcComValue now. For each one: rejected once -> the right value (retried); never a value -> reported as
# unreadable, never as empty / 0. No IDE: mock nodes whose plain property read answers $null while "busy", and a Get-TcComMember
# (InvokeMember for a real COM object) that throws 0x80010001 for the same read.
#   powershell.exe -NoProfile -File tests/Unit/com-property-rejected.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$env:TCAUTO_STATE_DIR = Join-Path $env:TEMP ("tcauto-unit-state-{0}" -f [guid]::NewGuid().ToString('N'))
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 300) { $Detail = $Detail.Substring(0, 300) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}

# ---- mock objects: '<id>|<member>' busy n times (number) or never a value ('blank')
$global:B = @{}; $global:BHits = 0; $global:V = @{}; $global:Nodes = @{}; $global:Mods = [System.Collections.ArrayList]::new(); $global:Dels = [System.Collections.ArrayList]::new()
function global:Test-Rejected([string]$Key) {
    if ($global:B[$Key] -isnot [int] -or $global:B[$Key] -le 0) { return $false }
    $global:B[$Key]--; $global:BHits++
    $true
}
function global:New-Obj([string]$Id, [hashtable]$Props) {
    $o = [PSCustomObject]@{ Id = $Id }
    foreach ($p in $Props.Keys) {
        $global:V["$Id|$p"] = $Props[$p]
        $o | Add-Member ScriptProperty $p ([scriptblock]::Create("`$k = '$Id|$p'; if (`$global:B[`$k] -eq 'blank' -or (Test-Rejected `$k)) { `$null } else { Write-Output -NoEnumerate `$global:V[`$k] }"))
    }
    Write-Output -NoEnumerate $o
}
function global:Add-Node([string]$Path, [int]$Type = 0, [hashtable]$More = @{}) {
    $h = @{ Name = ($Path -split '\^')[-1]; PathName = $Path; ItemType = $Type; ItemSubType = 0; ItemSubTypeName = 'MOCK'; ChildCount = 0; Disabled = 0 }
    foreach ($k in $More.Keys) { $h[$k] = $More[$k] }
    $n = New-Obj $Path $h
    $n | Add-Member NoteProperty Kids ([System.Collections.ArrayList]::new())
    $n | Add-Member ScriptMethod Child { param($i) Write-Output -NoEnumerate $global:Nodes[$this.Kids[$i - 1]] }
    $n | Add-Member ScriptMethod ProduceXml { param($r) "<TreeItem><ItemName>x</ItemName><PathName>$($this.Id)</PathName></TreeItem>" }
    $n | Add-Member ScriptMethod ConsumeXml { param($x) }
    $n | Add-Member ScriptMethod DeleteChild { param($c) $null = $global:Dels.Add("$($this.Id)^$c"); $global:Nodes.Remove("$($this.Id)^$c"); $this.Kids.Remove("$($this.Id)^$c"); $global:V["$($this.Id)|ChildCount"] = $this.Kids.Count }
    $n | Add-Member ScriptMethod CreateChild {
        param($name, $sub, $before, $info)
        $null = $global:Mods.Add("$($this.Id)^$name")
        $c = Add-Node "$($this.Id)^$name" $sub
        if ($null -ne $global:AfterCreate) { & $global:AfterCreate }
        Write-Output -NoEnumerate $c
    }
    $global:Nodes[$Path] = $n
    $i = $Path.LastIndexOf('^')
    if ($i -gt 0) { $p = $Path.Substring(0, $i); $null = $global:Nodes[$p].Kids.Add($Path); $global:V["$p|ChildCount"] = $global:Nodes[$p].Kids.Count }
    Write-Output -NoEnumerate $n
}
$P = 'TIPC^plc^plc Project'
$Work = Join-Path $env:TEMP ("tcauto-unit-rejected-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $Work 'plc\POUs') -Force
$Ts = Join-Path $Work 'a.tsproj'
[System.IO.File]::WriteAllText($Ts, '<TcSmProject><Project><Plc><Project Name="plc" PrjFilePath="plc\plc.plcproj"/></Plc></Project></TcSmProject>')
[System.IO.File]::WriteAllText((Join-Path $Work 'plc\plc.plcproj'), '<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003"><ItemGroup><Compile Include="POUs\FB_A.TcPOU"><SubType>Code</SubType></Compile></ItemGroup></Project>')
[System.IO.File]::WriteAllText((Join-Path $Work 'plc\POUs\FB_A.TcPOU'), 'x')
[System.IO.File]::WriteAllText((Join-Path $Work 'a.sln'), '')

function Reset-Mock {
    $global:B = @{}; $global:BHits = 0; $global:V = @{}; $global:Nodes = @{}; $global:Mods.Clear(); $global:Dels.Clear(); $global:AfterCreate = $null
    $null = Add-Node 'TIPC'; $null = Add-Node 'TIPC^plc' 56; $null = Add-Node $P 600; $null = Add-Node "$P^POUs" 601; $null = Add-Node "$P^POUs^Sub" 601
    $null = Add-Node "$P^POUs^Sub^FB_A" 604 @{ Language = 1; DeclarationText = 'FUNCTION_BLOCK FB_A'; ImplementationText = 'a := 1;' }
    $null = Add-Node "$P^POUs^Sub^FB_A^M_Run" 609
    $null = Add-Node 'TINC'; $null = Add-Node 'TINC^NC' 1; $null = Add-Node 'TINC^NC^Axes' 20; $null = Add-Node 'TINC^NC^Axes^X' 22; $null = Add-Node 'TINC^NC^Axes^X^Enc' 23 @{ ItemSubType = 5 }
    $null = Add-Node 'TIID'; $null = Add-Node 'TIID^Device_1' 2
    $null = Add-Node 'TIRT'; $null = Add-Node 'TIRT^T1' 1; $null = Add-Node 'TIRS'; $null = Add-Node 'TIRC'
    $global:Sm = [PSCustomObject]@{}
    $global:Sm | Add-Member ScriptMethod LookupTreeItem {
        param($p)
        if (-not $global:Nodes.ContainsKey($p)) { throw [System.Runtime.InteropServices.COMException]::new("Item '$p' not found", [int]0x98510001) }
        Write-Output -NoEnumerate $global:Nodes[$p]
    }
    $coll = { param($id, $items) $c = New-Obj $id @{ Count = @($items).Count }; $c | Add-Member NoteProperty Items @($items); $c | Add-Member ScriptMethod Item { param($i) Write-Output -NoEnumerate $this.Items[$i - 1] }; Write-Output -NoEnumerate $c }
    $doc = New-Obj 'doc' @{ Saved = $false; FullName = 'C:\x\FB_A.TcPOU' }
    $prj = New-Obj 'prj' @{ Saved = $true; FullName = $Ts; UniqueName = 'a.tsproj'; Name = 'a'; Kind = '{x}'; Object = $global:Sm }
    $sb = New-Obj 'sb' @{ BuildState = 3; LastBuildInfo = 1 }
    $sol = New-Obj 'sol' @{ Saved = $true; FullName = (Join-Path $Work 'a.sln'); Projects = (& $coll 'projects' @($prj)); SolutionBuild = $sb }
    $global:Dte = New-Obj 'dte' @{ Documents = (& $coll 'docs' @($doc)); Solution = $sol }
    & $mod { param($d) $script:TcDte = $d; $script:TcSysManager = $null; $script:TcIdeProcessId = $null; $script:TcBuildRequiredLocal = @{} } $global:Dte
}
# Runs -Do in the module with $sm; returns its text, or 'THROW: <message>'
function Invoke-Case([scriptblock]$Do) { try { [string](& $mod $Do $global:Sm $P) } catch { "THROW: $($_.Exception.Message)" } }
# -Keys rejected once -> -Good; without a value -> -Blank (regex)
function Test-Site([string]$Name, [string[]]$Keys, [scriptblock]$Do, [string]$Good, [string]$Blank) {
    Reset-Mock
    $r = Invoke-Case $Do
    Check "$Name, not busy" ($r -ceq $Good) "got '$r', expected '$Good'"
    foreach ($k in $Keys) {
        Reset-Mock; $global:B[$k] = 1
        $r = Invoke-Case $Do
        Check "$Name, $k rejected once -> read again" ($r -ceq $Good -and $global:BHits -eq 1) "got '$r', expected '$Good'"
        if ($Blank) {
            Reset-Mock; $global:B[$k] = 'blank'
            $r = Invoke-Case $Do
            Check "$Name, $k without a value -> reported" ($r -match $Blank) "got '$r'"
        }
    }
}

try {
    $global:UtWork = $Work
    & $mod {
        $script:UtSysManager = ${function:Get-TcSysManager}
        $script:TcComRetryDelayMs = 1
        function script:Get-TcComMember {
            param($Object, [string]$Name, [object[]]$Arguments, [switch]$Method)
            if (Test-Rejected "$($Object.Id)|$Name") { throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (Exception from HRESULT: 0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001) }
            , ($Object.$Name)
        }
        function script:Assert-TcConnection { }
        function script:Get-TcSysManager { [CmdletBinding()] param([switch]$Force) , $global:Sm }
        function script:Find-TcIdeModalDialog { $null }
        function script:Get-TcTreeItemSolutionDir { $global:UtWork }
        function script:Get-TcSystemState { [CmdletBinding()] param([string]$AmsNetId) [PSCustomObject]@{ success = $true; data = [PSCustomObject]@{ state = 'Config'; amsNetId = '1.2.3.4.1.1' } } }
    }
    $S = "$P^POUs^Sub"; $F = "$S^FB_A"

    # ---- name / duplicate checks
    Test-Site 'Find-TcPlcNameConflict' @("$S|ChildCount", "$F|ItemType", "$F|Name") { param($sm, $p) $r = Find-TcPlcNameConflict -SysManager $sm -ParentPath "$p^POUs" -Name 'fb_a'; "$($r.Hits -join ',') skipped=$($r.Skipped)" } "$F skipped=0" 'skipped=1$'
    Test-Site 'Find-TcPlcNameConflict (path of the hit)' @("$F|PathName") { param($sm, $p) (Find-TcPlcNameConflict -SysManager $sm -ParentPath "$p^POUs" -Name 'FB_A').Hits -join ',' } $F '\^FB_A$'
    Test-Site 'Get-TcTreeItemChildList' @('TIRT|ChildCount', 'TIRT^T1|Name') { param($sm) (Get-TcTreeItemChildList -Item $global:Nodes['TIRT'] | ForEach-Object { "$($_.name):$($_.itemType)" }) -join ',' } 'T1:1' '^THROW: .*could not be read'
    Test-Site 'Get-TcTreeItemChildList (ItemType)' @('TIRT^T1|ItemType') { (Get-TcTreeItemChildList -Item $global:Nodes['TIRT'] | ForEach-Object { "$($_.name):$($_.itemType)" }) -join ',' } 'T1:1' '^T1:-1$'
    Test-Site 'Get-TcTreeItemChildNames' @('TIRT|ChildCount', 'TIRT^T1|Name') { (Get-TcTreeItemChildNames -Item $global:Nodes['TIRT']) -join ',' } 'T1' '^THROW: .*could not be read'
    Test-Site 'Get-TcNcTaskList' @('TINC|ChildCount', 'TINC^NC|ItemType', 'TINC^NC|Name') { param($sm) ((Get-TcNcTaskList -SysManager $sm).Tasks | ForEach-Object { $_.path }) -join ',' } 'TINC^NC' '^THROW: .*could not be read'
    Test-Site 'Get-TcNcTaskList (PathName)' @('TINC^NC|PathName') { param($sm) ((Get-TcNcTaskList -SysManager $sm).Tasks | ForEach-Object { $_.path }) -join ',' } 'TINC^NC' '^TINC\^NC$'
    Test-Site 'Add-TcPouMember duplicate check' @("$F|ChildCount", "$F^M_Run|Name") { param($sm, $p) $r = Add-TcPouMember -ParentPath "$p^POUs^Sub^FB_A" -Kind Method -Name 'M_Run'; "$($r.error.code) created=$($global:Mods.Count)" } 'POU_MEMBER_EXISTS created=0' '^(?!POU_MEMBER_EXISTS).+ created=0$'

    # ---- tree item properties
    Test-Site 'Get-TcTreeItemDirectChildInfo' @('TIRT|ChildCount', 'TIRT^T1|PathName', 'TIRT^T1|Name') { $r = Get-TcTreeItemDirectChildInfo -Item $global:Nodes['TIRT'] -Path 'TIRT'; "$($r.Names -join ',') n=$($r.Count) raw=$($r.RawChildCount) cut=$($r.Truncated)" } 'T1 n=1 raw=1 cut=False' ''
    Test-Site 'Get-TcTreeItemDirectChildInfo (no value)' @('TIRT|ChildCount', 'TIRT^T1|Name') { [string](Get-TcTreeItemDirectChildInfo -Item $global:Nodes['TIRT'] -Path 'TIRT').Truncated } 'False' '^True$'
    Test-Site 'Get-TcTreeItem' @('TIRT|ItemType', 'TIRT|ChildCount', 'TIRT^T1|ItemType', 'TIRT|Disabled') { $r = Get-TcTreeItem -Path 'TIRT'; "$($r.success) $($r.data.itemType) $($r.data.childCount) $($r.data.disabledState) $($r.data.children[0].itemType)" } 'True 0 1 SMDS_NOT_DISABLED 1' ''
    Test-Site 'Get-TcTreeItemTypeNumber' @("$F|ItemType") { [string](Get-TcTreeItemTypeNumber -Item $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A']) } '604' '^-1$'
    Test-Site 'Get-TcPlcObjectKind' @("$F|ItemType", "$F|Language") { $r = Get-TcPlcObjectKind -Item $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A']; "$($r.ItemType) $($r.Language)" } '604 ST' '^(-1 ST|604 )$'
    Test-Site 'Get-TcNcAxisChildTypes (0 would be the simulation encoder)' @('TINC^NC^Axes^X^Enc|ItemSubType') { param($sm) $e = (Get-TcNcAxisChildTypes -SysManager $sm -AxisPath 'TINC^NC^Axes^X').encoder; "$($e.subType) $(Test-TcNcSimulationEncoder -Encoder $e)" } '5 False' '^-1 False$'
    Test-Site 'Get-TcTreeItemPropertyNoThrow' @("$F|Name") { Get-TcTreeItemPropertyNoThrow -Item $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A'] -Name 'Name' -Default 'dflt' } 'FB_A' '^dflt$'
    Test-Site 'Read-TcComPropertyValue' @("$F|Name") { [string](Invoke-TcComRetry -OperationName 'x' -ScriptBlock { Read-TcComPropertyValue -Object $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A'] -Name 'Name' }) } 'FB_A' '^$'
    Test-Site 'Resolve-TcPouPath tree search' @("$P^POUs|Name", "$S|ChildCount", "$F|Name") { param($sm) $r = Resolve-TcPouPath -SysManager $sm -Name 'FB_A' -ProjectPath 'TIPC^plc^plc Project'; "$($r.Found) $($r.Path)" } "True $F" '^THROW: .*incomplete'
    Test-Site 'Resolve-TcPouPath hit' @("$F|ItemType", "$F|PathName") { param($sm) $r = Resolve-TcPouPath -SysManager $sm -Name 'FB_A' -ProjectPath 'TIPC^plc^plc Project'; "$($r.Found) $($r.Path)" } "True $F" "^True "
    Test-Site 'Find-TcPlcOpenSelectionItem' @("$F|ItemType") { param($sm, $p) [string](Find-TcPlcOpenSelectionItem -SysManager $sm -ProjectPath $p -Element 'POUs.Sub.FB_A').ItemType } '604' '^-1$'
    Test-Site 'Get-TcPouCode' @("$F|DeclarationText", "$F|ImplementationText") { param($sm, $p) $r = Get-TcPouCode -PouPath "$p^POUs^Sub^FB_A" -PouName 'FB_A'; "$($r.success) $($r.data.declaration) $($r.data.implementation) $($r.data.implementationReadable)" } 'True FUNCTION_BLOCK FB_A a := 1; True' '^(False   |True FUNCTION_BLOCK FB_A  False)$'

    # ---- trees
    Test-Site 'Get-TcProjectTree' @("$S|ChildCount", "$F|Name", "$F|ItemType") { $r = Get-TcProjectTree -PlcOnly -Depth 8; $n = @($r.data)[0]; foreach ($i in 1..5) { $n = @($n.children)[0] }; "$($r.success) $($n.name) $($n.itemType)" } 'True FB_A 604' ''
    Reset-Mock; $global:B["$S|ChildCount"] = 'blank'
    $r = Invoke-Case { (Get-TcProjectTree -PlcOnly -Depth 8).data | ConvertTo-Json -Depth 20 -Compress }
    Check 'Get-TcProjectTree, ChildCount without a value -> childrenUnreadable on that node' ($r -match '"children":\[\],"childrenUnreadable":true|"childrenUnreadable":true') $r
    Test-Site 'Get-TcIoTree' @('TIID|ChildCount', 'TIID^Device_1|Name') { $r = Get-TcIoTree; "$($r.success) $(@($r.data.children)[0].name)" } 'True Device_1' ''
    Reset-Mock; $global:B['TIID|ChildCount'] = 'blank'
    $r = Invoke-Case { [string](Get-TcIoTree).data.childrenUnreadable }
    Check 'Get-TcIoTree, ChildCount without a value -> childrenUnreadable' ($r -eq 'True') $r
    Test-Site 'Read-TcTipcPlcName (no value)' @() { param($sm) (Read-TcTipcPlcName -SysManager $sm).Plcs -join ',' } 'plc' ''
    foreach ($k in 'TIPC|ChildCount', 'TIPC^plc|Name') { foreach ($busy in 1, 'blank') {
            Reset-Mock; $global:B[$k] = $busy
            $r = Invoke-Case { param($sm) (Read-TcTipcPlcName -SysManager $sm).Plcs -join ',' }
            Check "Read-TcTipcPlcName, $k busy=$busy -> an error for the polling caller, not 'no PLC'" ($r -match '^THROW: ') $r
        } }

    # ---- write paths
    $scan = '<TreeItem><PathName>TIID</PathName><DeviceGrpDef><FoundDevices><Device><ItemName>D</ItemName><ItemSubType>111</ItemSubType></Device></FoundDevices></DeviceGrpDef></TreeItem>'
    $io = { param($scanXml) $global:Nodes['TIID'] | Add-Member -Force ScriptMethod ProduceXml ([scriptblock]::Create("param(`$r) '$scanXml'")) }
    foreach ($c in @(@('TIID|ChildCount', 1), @('TIID^Device_1|Name', 1), @('TIID|ChildCount', 'blank'), @('TIID^Device_1|Name', 'blank'))) {
        Reset-Mock; & $io $scan; $global:B[$c[0]] = $c[1]
        $r = Invoke-TcIoScan -Apply
        if ($c[1] -eq 1) { Check "Invoke-TcIoScan -Apply, $($c[0]) rejected once -> the existing Device_1 is seen" ($r.success -and ($global:Mods -join ',') -eq 'TIID^Device_2') "$($global:Mods -join ',') $($r.error.message)" }
        else { Check "Invoke-TcIoScan -Apply, $($c[0]) without a value -> IO_SCAN_FAILED, nothing created" ($r.error.code -eq 'IO_SCAN_FAILED' -and $global:Mods.Count -eq 0) "$($r.error.code) $($global:Mods -join ',')" }
    }
    Reset-Mock; $global:AfterCreate = { $global:B['TIRT^T2|ItemType'] = 1 }
    $r = New-TcTreeItem -Path 'TIRT' -Name 'T2' -SubType 1 -DryRun $false
    Check 'New-TcTreeItem, ItemType of the new child rejected once -> read again' ($r.success -and $r.data.itemType -eq 1 -and $global:BHits -eq 1) "$($r.data.itemType) $($r.error.message)"
    Reset-Mock; $global:AfterCreate = { $global:B["$global:UtP^POUs|ChildCount"] = 'blank' }; $global:UtP = $P
    & $mod { function script:Register-TcCodeChange { param($Result, [string]$Change) $global:Changes += $Change; $Result } }; $global:Changes = @()
    $r = New-TcTreeItem -Path "$P^POUs" -Name 'F2' -SubType 601 -DryRun $false
    Check 'New-TcTreeItem, children unreadable after CreateChild -> TREEITEM_VERIFY_FAILED, the change is recorded' ($r.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $global:Changes.Count -eq 1) "$($r.error.code) changes=$($global:Changes -join ';')"
    # a create whose readback is rejected once must not be rolled back (ItemType read as 0 was "not what was created")
    foreach ($k in 'TINC^NC2|ItemType') {
        Reset-Mock; $null = $global:Nodes['TINC'].Kids.Remove('TINC^NC'); $global:V['TINC|ChildCount'] = 0
        $global:AfterCreate = { $null = Add-Node 'TINC^NC2^Axes' 20; $global:B['TINC^NC2|ItemType'] = 2 }
        $r = Add-TcNcTask -Name 'NC2' -DryRun $false
        Check 'Add-TcNcTask, ItemType of the new task rejected -> read again, no rollback' ($r.success -and $r.data.verified -eq $true -and $global:BHits -eq 2) "$($r.error.code) $($r.error.message)"
    }
    foreach ($k in 'TINC^NC^Axes^Y|ItemSubType', 'TINC^NC^Axes^Y^Enc|ItemSubType') {
        Reset-Mock; $global:UtKey = $k
        $global:AfterCreate = { $global:V['TINC^NC^Axes^Y|ItemType'] = 22; $global:V['TINC^NC^Axes^Y|ItemSubType'] = 1; $null = Add-Node 'TINC^NC^Axes^Y^Enc' 23 @{ ItemSubType = 1 }; $global:B[$global:UtKey] = 1 }
        $r = Add-TcNcAxis -Name 'Y' -DryRun $false
        Check "Add-TcNcAxis, $k rejected once -> read again, no rollback" ($r.success -and $r.data.simulation -eq $true -and $r.data.encoder.subType -eq 1 -and $global:BHits -eq 1) "$($r.error.code) $($r.error.message) enc=$($r.data.encoder.subType)"
    }
    # no value in the readback: unknown, not wrong -> reported, nothing deleted
    Reset-Mock; $null = $global:Nodes['TINC'].Kids.Remove('TINC^NC'); $global:V['TINC|ChildCount'] = 0
    $global:AfterCreate = { $null = Add-Node 'TINC^NC2^Axes' 20; $global:B['TINC^NC2|ItemType'] = 'blank' }
    $r = Add-TcNcTask -Name 'NC2' -DryRun $false
    Check 'Add-TcNcTask, ItemType of the new task without a value -> NC_TASK_VERIFY_FAILED, task kept' ($r.error.code -eq 'NC_TASK_VERIFY_FAILED' -and $r.data.rolledBack -eq $false -and (@($r.data.unreadable) -join ',') -eq 'ItemType' -and $global:Dels.Count -eq 0) "$($r.error.message) deleted=$($global:Dels -join ',')"
    foreach ($k in 'TINC^NC^Axes^Y|ItemType', 'TINC^NC^Axes^Y|ItemSubType', 'TINC^NC^Axes^Y^Enc|ItemSubType') {
        Reset-Mock; $global:UtKey = $k
        $global:AfterCreate = { $global:V['TINC^NC^Axes^Y|ItemType'] = 22; $global:V['TINC^NC^Axes^Y|ItemSubType'] = 1; $null = Add-Node 'TINC^NC^Axes^Y^Enc' 23 @{ ItemSubType = 1 }; $global:B[$global:UtKey] = 'blank' }
        $r = Add-TcNcAxis -Name 'Y' -DryRun $false
        Check "Add-TcNcAxis, $k without a value -> NC_AXIS_VERIFY_FAILED, axis kept" ($r.error.code -eq 'NC_AXIS_VERIFY_FAILED' -and $r.data.rolledBack -eq $false -and @($r.data.unreadable).Count -eq 1 -and $global:Dels.Count -eq 0 -and $r.error.hint -match 'data.unreadable') "$($r.error.message) deleted=$($global:Dels -join ',')"
    }
    Reset-Mock
    $global:AfterCreate = { $global:V['TINC^NC^Axes^Y|ItemType'] = 22; $global:V['TINC^NC^Axes^Y|ItemSubType'] = 1; $null = Add-Node 'TINC^NC^Axes^Y^Enc' 23 @{ ItemSubType = 5 } }
    $r = Add-TcNcAxis -Name 'Y' -DryRun $false
    Check 'Add-TcNcAxis, a value that differs (Enc 5) is still rolled back' ($r.error.code -eq 'NC_AXIS_VERIFY_FAILED' -and $r.data.rolledBack -eq $true -and ($global:Dels -join ',') -eq 'TINC^NC^Axes^Y') "$($r.error.message) deleted=$($global:Dels -join ',')"
    # a child that gives nothing: with it left out the other task / axis would be taken as the only one
    Reset-Mock; $null = Add-Node 'TINC^NC2' 1; $global:Nodes.Remove('TINC^NC2')
    $r = Invoke-Case { param($sm) (Resolve-TcNcTask -SysManager $sm -Task '' -Data ([PSCustomObject]@{})).Path }
    Check 'Resolve-TcNcTask, a child of TINC without a value -> error, the other task is not picked' ($r -match '^THROW: Child 2 .*could not be read') $r
    Reset-Mock; $null = Add-Node 'TINC^NC2' 1; $null = Add-Node 'TINC^NC2^Axes' 20; $null = Add-Node 'TINC^NC2^Axes^X' 22; $global:B['TINC^NC2^Axes^X|ItemType'] = 'blank'
    $r = Invoke-Case { param($sm) $x = Resolve-TcNcAxis -SysManager $sm -Axis 'X' -Data ([PSCustomObject]@{}); "$($x.Path) $($x.Result.error.code)" }
    Check 'Resolve-TcNcAxis, a second axis X with an unreadable ItemType -> error, the first X is not picked' ($r -match '^THROW: .*could not be read') $r
    foreach ($fn in 'Get-TcTreeItemChildList', 'Get-TcTreeItemChildNames') {
        Reset-Mock; $null = Add-Node 'TIRT^T2' 1; $global:Nodes.Remove('TIRT^T2'); $global:UtFn = $fn
        $r = Invoke-Case { @(& $global:UtFn -Item $global:Nodes['TIRT']).Count }
        Check "$fn, a child without a value -> error, not a short list" ($r -match '^THROW: Child 2 .*could not be read') $r
    }

    # ---- Resolve-TcPlcProjectPath: fallback search (the project node is not named '<Plc> Project')
    $alt = { $null = $global:Nodes['TIPC^plc'].Kids.Remove($global:UtP); $global:Nodes.Remove($global:UtP); $null = Add-Node 'TIPC^plc^Other Project' 600 }
    $global:UtAlt = $alt
    Test-Site 'Resolve-TcPlcProjectPath fallback' @('TIPC^plc|ChildCount', 'TIPC^plc^Other Project|Name', 'TIPC^plc^Other Project|PathName', 'TIPC^plc|Name') { param($sm) & $global:UtAlt; Resolve-TcPlcProjectPath -SysManager $sm } 'TIPC^plc^Other Project' '^THROW: (?!PLC_PROJECT_NOT_FOUND).*could not be read'
    Reset-Mock; $null = $global:Nodes['TIPC^plc'].Kids.Clear(); $global:Nodes.Remove($P); $null = Add-Node 'TIPC^plc^Instance'
    $r = Invoke-Case { param($sm) Resolve-TcPlcProjectPath -SysManager $sm }
    Check 'Resolve-TcPlcProjectPath, everything read and no project node -> PLC_PROJECT_NOT_FOUND with the children' ($r -match "^THROW: PLC_PROJECT_NOT_FOUND: .*Children of TIPC\^plc: Instance$") $r

    # ---- Read-TcComValueRetry: the first read is under the call deadline and the watchdog as well
    Reset-Mock; $global:B["$F|Name"] = 9999
    $r = Invoke-Case { $script:TcComCallDeadline = (Get-TcComClockUtc).AddSeconds(-1); try { Read-TcComValueRetry -Object $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A'] -Name 'Name' } finally { $script:TcComCallDeadline = $null } }
    Check 'Read-TcComValueRetry, call deadline passed -> CALL_DEADLINE_EXCEEDED, nothing read' ($r -match '^THROW: CALL_DEADLINE_EXCEEDED' -and $global:BHits -eq 0) "$r reads=$($global:BHits)"
    Reset-Mock
    $r = Invoke-Case { $script:TcComCallDeadline = (Get-TcComClockUtc).AddSeconds(-1); try { Get-TcTreeItemTypeNumber -Item $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A'] } finally { $script:TcComCallDeadline = $null } }
    Check 'Get-TcTreeItemTypeNumber, call deadline passed -> thrown, not -1' ($r -match '^THROW: CALL_DEADLINE_EXCEEDED') $r
    Reset-Mock; $global:B["$F|Name"] = 9999
    $r = Invoke-Case { Read-TcComValueRetry -Object $global:Nodes['TIPC^plc^plc Project^POUs^Sub^FB_A'] -Name 'Name' -MaxRetries 2 }
    Check 'Read-TcComValueRetry -MaxRetries 2, busy for good -> IDE_BUSY after 2 reads' ($r -match '^THROW: IDE_BUSY' -and $global:BHits -eq 2) "$r reads=$($global:BHits)"
    $folder = { $r = Export-TcTreeItem -Path 'TIPC^plc^plc Project^POUs^Sub' -FilePath (Join-Path $global:UtWork 'x.xml'); "$($r.error.code) $($r.data.reason)" }
    Test-Site 'Export-TcTreeItem of a PLC folder' @("$S|ItemType") $folder 'TREEITEM_EXPORT_FAILED plc-requires-zip' ''
    Test-Site 'Set-TcIndependentFile' @('TIID^Device_1|SaveInOwnFile') { $global:Nodes['TIID^Device_1'] | Add-Member -Force ScriptProperty SaveInOwnFile { if ($global:B['TIID^Device_1|SaveInOwnFile'] -eq 'blank' -or (Test-Rejected 'TIID^Device_1|SaveInOwnFile')) { $null } else { $true } }; $r = Set-TcIndependentFile -Path 'TIID^Device_1' -Enabled $true -DryRun $true; "$($r.success) $($r.error.code) $($r.data.previous)" } 'True  True' '^False INDEPENDENT_FILE_UNSUPPORTED '
    Test-Site 'Invoke-TcTreeItemBackup' @("$F|Name", "$F|ItemType") { param($sm, $p) $i = "$p^POUs^Sub^FB_A"; $bk = (Invoke-TcTreeItemBackup -Item $global:Nodes[$i] -Path $i -Data ([PSCustomObject]@{})); "$(@($bk.Backup.backupFiles).Count) warn=$(@($bk.Backup.warnings).Count)" } '1 warn=0' '^(1 warn=0|0 warn=1)$'

    # ---- DTE
    Test-Site 'Get-TcPlcProjectFile' @('prj|FullName', 'projects|Count') { (Get-TcPlcProjectFile -PlcName 'plc').ResolvedVia } 'tsproj' '^THROW: '
    Test-Site 'Get-TcDteTsProjFiles' @('prj|FullName', 'projects|Count') { @((Get-TcDteTsProjFiles).Files).Count } '1' ''
    Reset-Mock; $global:B['projects|Count'] = 'blank'
    $r = Invoke-Case { [string](Get-TcDteTsProjFiles).Error }
    Check 'Get-TcDteTsProjFiles, Count without a value -> Error' ($r -match 'could not be read') $r
    Test-Site 'Get-TcSysManager' @('prj|Object', 'projects|Count', 'dte|Solution') { [string]($null -ne (& $script:UtSysManager)) } 'True' ''
    Test-Site 'Get-TcUnsavedChanges' @('docs|Count', 'doc|Saved', 'projects|Count') { $r = Get-TcUnsavedChanges -Dte $global:Dte; "$($r.Documents -join ',')|$($r.Error)" } 'C:\x\FB_A.TcPOU|' '^\|.*could not be read'
    Test-Site 'Get-TcDirtyDocuments' @('docs|Count', 'doc|Saved') { $r = Get-TcDirtyDocuments -Dte $global:Dte; "$($r.Documents -join ',')|$($r.Error)" } 'C:\x\FB_A.TcPOU|' '^\|.*could not be read'
    Test-Site 'Get-TcUnsavedPlcObject' @("$S|ChildCount", "$F|ItemType", "$F|Name") { param($sm) $r = @((Get-TcUnsavedPlcObject -SysManager $sm).Plcs)[0]; "$($r.complete) missing=$(@($r.missingOnDisk).Count) extra=$(@($r.extraOnDisk).Count)" } 'True missing=0 extra=0' '^False missing=0'
    $sum = [PSCustomObject]@{ failedProjects = 0; errors = 0 }
    $global:UtSum = $sum
    Test-Site 'Test-TcBuildPaneFresh (1 failed project)' @('sb|LastBuildInfo', 'sb|BuildState') { $r = Test-TcBuildPaneFresh -Summary $global:UtSum; "$($r.fresh) $($r.lastBuildInfo)" } 'False 1' '^False $'
    # Read-TcLastBuildInfo is local to Enable-TcConfig: taken out of the source
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Public\Enable-TcConfig.ps1'), [ref]$null, [ref]$null)
    $def = $ast.Find({ param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Read-TcLastBuildInfo' }, $true)
    & $mod { param($body) Set-Item function:script:UtLastBuildInfo ([scriptblock]::Create($body)) } $def.Body.Extent.Text.Trim('{', '}')
    Test-Site 'Enable-TcConfig LastBuildInfo (0 would be "no project failed")' @('sb|LastBuildInfo') { [string](UtLastBuildInfo) } '1' '^$'

    $refs = { $l = New-Obj 'ref1' @{ Name = '#Tc2_Math'; PlaceholderName = 'Tc2_Math' }; $n = New-Obj 'refs' @{ References = @($l) }; (Get-TcLibraryReferenceList -Refs $n -NamesOnly) -join ',' }
    Test-Site 'Get-TcLibraryReferenceList' @('refs|References', 'ref1|Name') $refs '#Tc2_Math' ''
    Reset-Mock; $global:B['refs|References'] = 'blank'; $r = Invoke-Case $refs
    Check 'Get-TcLibraryReferenceList, References without a value -> error, not "no library"' ($r -match '^THROW: .*could not be read') $r
    Test-Site 'Get-TcPlcLoginState' @('TIPC^plc|IsLoggedIn') { $global:Nodes['TIPC^plc'] | Add-Member -Force ScriptProperty IsLoggedIn { if (Test-Rejected 'TIPC^plc|IsLoggedIn') { $null } else { $true } }; (Get-TcPlcLoginState -SysManager $global:Sm -Plc ([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = $null })).source } 'IsLoggedIn' ''

    # ---- the source: no direct read of these COM properties may come back (a rejected getter would read as '' / 0)
    $bad = [System.Collections.Generic.List[string]]::new()
    $pat = 'try \{ \[(int|string|bool)\]\(?\$[A-Za-z_:.]+\.(Name|PathName|ItemType|ItemSubType|ItemSubTypeName|ChildCount|UniqueName|LinkedTask|LastBuildInfo|BuildState)\b|ScriptBlock \{ \$[A-Za-z_:.]+\.(ItemType|ItemSubTypeName|Language|DeclarationText|ImplementationText|SaveInOwnFile|IsLoggedIn|LastBuildInfo|BuildState|SilentMode|CurrentProjectVariant|ProjectVariantConfig) \}|\$[A-Za-z_:]+\.ChildCount\b'
    $srcDir = (Resolve-Path (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation')).Path
    foreach ($file in Get-ChildItem -LiteralPath $srcDir -Recurse -File -Filter '*.ps1') {
        $n = 0
        foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) { $n++; if ($line -cmatch $pat -and $line -notmatch "^\s*#|'\`$item\.ChildCount'") { $bad.Add("$($file.Name):$n") } }
    }
    Check 'no direct read of a tree item / DTE property in src' ($bad.Count -eq 0) ($bad -join ' ')

    # ---- an IDE that stays busy
    Reset-Mock; $global:B['TIRT|ChildCount'] = 9999
    $r = Invoke-Case { (Get-TcTreeItemChildNames -Item $global:Nodes['TIRT']) -join ',' }
    Check 'busy for good -> IDE_BUSY, not an empty list' ($r -match '^THROW: IDE_BUSY') $r
}
finally {
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}
"---- $fail failed"
exit $fail
