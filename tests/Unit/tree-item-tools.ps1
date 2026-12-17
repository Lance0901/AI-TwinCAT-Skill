# Unit (public cmdlets and MCP tools.json entries): generic tree item tools (complete-automation-interface phase 1, tasks 2.2-2.7):
# Get-TcTreeItem (LookupTreeItem), Get-TcTreeItemXml (ProduceXml), New-TcTreeItem (CreateChild),
# Set-TcTreeItemXml (ConsumeXml), Remove-TcTreeItem (DeleteChild), Export-TcTreeItem (ExportChild),
# Import-TcTreeItem (ImportChild) and the Private/TreeItem helpers. No IDE / runtime: a mock
# ITcSysManager with an in-memory tree replaces Get-TcSysManager; ConsumeXml of the mock merges the
# fragment like XAE did in task 2.1 (or ignores it, to simulate the silent ignore).
#   powershell.exe -NoProfile -File tests/Unit/tree-item-tools.ps1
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

$work = Join-Path $env:TEMP ("tcauto-unit-tree-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $work 'Plc1') -Force
Set-Content -LiteralPath (Join-Path $work 'Plc1\PlcTask.TcTTO') -Value '<TcTTO CycleTime="2000"/>' -Encoding ASCII
$sln = Join-Path $work 'Test.sln'
Set-Content -LiteralPath $sln -Value '' -Encoding ASCII

$taskXml = '<TreeItem><ItemName>PlcTask</ItemName><PathName>TIRT^PlcTask</PathName><ItemType>19</ItemType><TaskDef><CycleTime>20000</CycleTime><Priority>20</Priority><CPUs><CPU>0</CPU><CPU>1</CPU></CPUs></TaskDef><TcModuleInstance><Module><Context><CycleTime>2000000</CycleTime></Context><ParameterValues><Value>#x1e8480</Value></ParameterValues></Module></TcModuleInstance></TreeItem>'

$global:T = @{}
function New-MockNode([string]$Path, [int]$ItemType = 0, [string]$Xml = '') {
    $name = ($Path -split '\^')[-1]
    if ([string]::IsNullOrEmpty($Xml)) { $Xml = "<TreeItem><ItemName>$name</ItemName><PathName>$Path</PathName></TreeItem>" }
    $n = [PSCustomObject]@{ Name = $name; PathName = $Path; ItemType = $ItemType; ItemSubType = 0; ItemSubTypeName = 'TREEITEMTYPE_MOCK'; Xml = $Xml; Kids = [System.Collections.ArrayList]::new() }
    $n | Add-Member ScriptProperty ChildCount { $this.Kids.Count }
    $n | Add-Member ScriptMethod Child { param($i) $global:T.Nodes[$this.Kids[$i - 1]] }
    $n | Add-Member ScriptMethod ProduceXml {
        param($rec)
        $global:T.Produce.Add("$($this.PathName)|$rec") | Out-Null
        if ($null -ne $global:T.Watch) { $null = $global:T.ComStarts.Add([PSCustomObject]@{ Op = "ProduceXml $($this.PathName)"; Ms = $global:T.Watch.ElapsedMilliseconds }) }
        if ($rec -and $null -ne $global:T.ProduceRecThrows) { throw $global:T.ProduceRecThrows }
        $this.Xml
    }
    $n | Add-Member ScriptMethod ConsumeXml {
        param($x)
        $global:T.Mods.Add("ConsumeXml $($this.PathName)") | Out-Null
        switch ($global:T.ConsumeMode) {
            'ignore' { return }
            'throw' { throw [System.Runtime.InteropServices.COMException]::new('No TreeItem found.', -2147467259) }
        }
        $doc = New-Object System.Xml.XmlDocument; $doc.LoadXml($this.Xml)
        $f = New-Object System.Xml.XmlDocument; $f.LoadXml($x)
        foreach ($leaf in $f.SelectNodes('//*[not(*)]')) {
            $names = @(); $p = $leaf
            while ($null -ne $p -and $p -ne $f.DocumentElement) { $names = @($p.Name) + $names; $p = $p.ParentNode }
            $t = $doc.DocumentElement
            foreach ($nm in $names) { if ($null -ne $t) { $t = $t.SelectSingleNode($nm) } }
            if ($null -ne $t) {
                $t.InnerText = $leaf.InnerText
                if (($names -join '/') -eq 'TaskDef/CycleTime') {
                    $ctx = $doc.SelectSingleNode('TreeItem/TcModuleInstance/Module/Context/CycleTime')
                    if ($null -ne $ctx) { $ctx.InnerText = [string]([long]$leaf.InnerText * 100) }
                }
            }
        }
        if ($global:T.ConsumeMode -eq 'sideeffect') { $pr = $doc.SelectSingleNode('TreeItem/TaskDef/Priority'); if ($null -ne $pr) { $pr.InnerText = '99' } }
        $this.Xml = $doc.OuterXml
    }
    $n | Add-Member ScriptMethod CreateChild {
        param($name, $sub, $before, $vinfo)
        $global:T.Mods.Add("CreateChild $($this.PathName)^$name/$sub/$before/$vinfo") | Out-Null
        switch ($global:T.CreateMode) {
            'throw' { throw [System.Runtime.InteropServices.COMException]::new('Not implemented', -2147467263) }
            'loggedin' { throw [System.Runtime.InteropServices.COMException]::new('Cannot add an object because it affects a device you are currently logged into.', -2147467259) }
            'vanish' { return [PSCustomObject]@{ Name = $name; PathName = "$($this.PathName)^$name" } }
        }
        $finalName = if ($global:T.CreateMode -eq 'rename') { "$name (1)" } else { $name }
        if ($global:T.ParentMode -eq 'change') { $this.Xml = $this.Xml.Replace('</ItemName>', 'X</ItemName>') }
        if ($global:T.ParentMode -eq 'add') { $this.Xml = $this.Xml.Replace('</TreeItem>', "<Child>$name</Child></TreeItem>") }
        if ($global:T.ParentMode -match '^count(\d)$') { Step-MockChildCount $this ([int]$Matches[1]) }
        if ($global:T.ParentMode -eq 'swap') { Invoke-MockChildSwap $this }
        $c = Add-MockNode "$($this.PathName)^$finalName"
        Write-Output -NoEnumerate $c
    }
    $n | Add-Member ScriptMethod DeleteChild {
        param($name)
        $global:T.Mods.Add("DeleteChild $($this.PathName)^$name") | Out-Null
        $global:T.LookupsAtDelete = $global:T.Lookups.Count
        if ($global:T.DeleteSleepMs -gt 0) { Start-Sleep -Milliseconds $global:T.DeleteSleepMs }
        if ($global:T.DeleteMode -eq 'noop') { return }
        if ($global:T.DeleteMode -eq 'busy') { throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111) }
        # RPC_S_CALL_FAILED: the call died on the way, XAE may have deleted the node or not [inference]
        if ($global:T.DeleteMode -eq 'rpc') { throw [System.Runtime.InteropServices.COMException]::new('The remote procedure call failed.', -2147023170) }
        if ($global:T.DeleteMode -eq 'dialog') { & (Get-Module TwinCATAutomation) { $script:TcLastModalDialog = @{ Title = 'TcXaeShell'; Text = 'mock'; Kind = 'unknown'; ReloadTarget = $null; Hwnd = 4242; Buttons = @() } }; throw "IDE_MODAL_DIALOG: TcXaeShell | mock (operation 'DeleteChild x', original error: E_FAIL)" }
        if ($global:T.DeleteMode -eq 'efail') { throw [System.Runtime.InteropServices.COMException]::new('Unspecified error', -2147467259) }
        if ($global:T.DeleteMode -eq 'notimpl') { throw [System.Runtime.InteropServices.COMException]::new('Not implemented', -2147467263) }
        if ($global:T.DeleteMode -eq 'loggedin') { throw [System.Runtime.InteropServices.COMException]::new('Cannot remove an object because it affects a device you are currently logged into.', -2147467259) }
        if ($global:T.DeleteMode -eq 'throw') { throw [System.Runtime.InteropServices.COMException]::new('Access denied', -2147024891) }
        $p = "$($this.PathName)^$name"
        $this.Kids.Remove($p) | Out-Null
        $global:T.Nodes.Remove($p)
    }
    $n | Add-Member ScriptMethod ExportChild {
        param($name, $file)
        $global:T.Exports.Add("$($this.PathName)|$name|$file") | Out-Null
        if ($global:T.ExportMode -eq 'throw') { throw [System.Runtime.InteropServices.COMException]::new('E_INVALIDARG', -2147024809) }
        if ($global:T.ExportMode -eq 'nofile') { return }
        if ($global:T.ExportSleepMs -gt 0) { Start-Sleep -Milliseconds $global:T.ExportSleepMs }
        # #321 review r2: the first ExportChild is rejected as busy only after the call deadline passed
        if ($global:T.ExportMode -eq 'busy-once-slow' -and -not $global:T.BusyDone) { $global:T.BusyDone = $true; Start-Sleep -Milliseconds 3200; throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111) }
        # #321 review B2: XAE returns but leaves a 0-byte file [inference: not measured, the shape the review reproduced]
        if ($global:T.ExportMode -eq 'empty') { [System.IO.File]::WriteAllBytes($file, [byte[]]@()); return }
        # XAE refuses a file name other than .zip below TIPC (measured 2026-10-30, phase1-2.8.md #2)
        if ($this.PathName -like 'TIPC^*' -and [System.IO.Path]::GetExtension($file) -ine '.zip') {
            throw [System.Runtime.InteropServices.COMException]::new("Cannot export child. The filename '$file' doesn't specify a zip archive! (ITcSmTreeItem:ExportChild)", -2147467259)
        }
        Set-Content -LiteralPath $file -Value "<TreeItem><ItemName>$name</ItemName></TreeItem>" -Encoding ASCII
    }
    $n | Add-Member ScriptMethod ImportChild {
        param($file, $before, $reconnect, $name)
        $global:T.Mods.Add("ImportChild $($this.PathName)|$file|$before|$reconnect|$name") | Out-Null
        if ($global:T.ImportMode -eq 'throw') { throw [System.Runtime.InteropServices.COMException]::new('E_FAIL', -2147467259) }
        $nm = if ([string]::IsNullOrEmpty($name)) { 'Imported' } else { $name }
        if ($global:T.ParentMode -eq 'change') { $this.Xml = $this.Xml.Replace('</ItemName>', 'X</ItemName>') }
        if ($global:T.ParentMode -eq 'add') { $this.Xml = $this.Xml.Replace('</TreeItem>', "<Child>$nm</Child></TreeItem>") }
        if ($global:T.ParentMode -match '^count(\d)$') { Step-MockChildCount $this ([int]$Matches[1]) }
        if ($global:T.ParentMode -eq 'swap') { Invoke-MockChildSwap $this }
        $c = Add-MockNode "$($this.PathName)^$nm"
        if ($global:T.ImportMode -eq 'nullreturn') { return $null }
        Write-Output -NoEnumerate $c
    }
    $n
}
# Parent ProduceXml: TreeItem/ChildCount grows by -By (XAE: +1 per new child, measured 2026-10-30).
function Step-MockChildCount($Node, [int]$By) {
    $doc = New-Object System.Xml.XmlDocument; $doc.LoadXml($Node.Xml)
    $cc = $doc.SelectSingleNode('TreeItem/ChildCount')
    $cc.InnerText = [string]([int]$cc.InnerText + $By)
    $Node.Xml = $doc.OuterXml
}
# One old child disappears and an extra one appears: with the new child the net count is +1.
function Invoke-MockChildSwap($Node) {
    $old = $Node.Kids[0]
    $Node.Kids.Remove($old) | Out-Null
    $global:T.Nodes.Remove($old)
    $null = Add-MockNode "$($Node.PathName)^Ghost"
}
function Add-MockNode([string]$Path, [int]$ItemType = 0, [string]$Xml = '') {
    $n = New-MockNode -Path $Path -ItemType $ItemType -Xml $Xml
    $global:T.Nodes[$Path] = $n
    $i = $Path.LastIndexOf('^')
    if ($i -gt 0) { $null = $global:T.Nodes[$Path.Substring(0, $i)].Kids.Add($Path) }
    Write-Output -NoEnumerate $n
}
function Reset-Mock {
    Remove-Item -LiteralPath (Join-Path $work '.tcauto-backup') -Recurse -Force -ErrorAction SilentlyContinue
    $global:T.Nodes = @{}
    $global:T.Mods = [System.Collections.ArrayList]::new()
    $global:T.Exports = [System.Collections.ArrayList]::new()
    $global:T.Lookups = [System.Collections.ArrayList]::new()
    $global:T.ConsumeMode = 'apply'; $global:T.CreateMode = 'ok'; $global:T.DeleteMode = 'ok'; $global:T.ExportMode = 'ok'; $global:T.ImportMode = 'ok'
    $global:T.LookupThrows = $null
    $global:T.Produce = [System.Collections.ArrayList]::new(); $global:T.ProduceRecThrows = $null; $global:T.ParentMode = 'none'; $global:T.Dialog = $null
    # #321: -TimeoutSec of every modal scan, and per-call answers (consumed first, then T.Dialog)
    $global:T.ScanTimeouts = [System.Collections.ArrayList]::new(); $global:T.DialogSeq = [System.Collections.ArrayList]::new(); $global:T.Answered = [System.Collections.ArrayList]::new()
    # #321 review: every scan call (TimeoutSec / PrepareTimeoutSec / Strict); ExportChild delay
    $global:T.ScanCalls = [System.Collections.ArrayList]::new(); $global:T.ExportSleepMs = 0
    # #321 review r2 (M1): per-path lookup delays, DeleteChild delay, per-scan delays, lookups seen before DeleteChild
    $global:T.LookupSleep = @{}; $global:T.DeleteSleepMs = 0; $global:T.ScanSleepSeq = [System.Collections.ArrayList]::new(); $global:T.LookupsAtDelete = -1; $global:T.BusyDone = $false
    # #325: the first LookupTreeItem after DeleteChild sleeps this long, then is rejected as busy (0 = off)
    $global:T.BusyReadbackMs = 0
    # #327: Get-TcSysManager delay; stopwatch of the running cmdlet and start (ms) of every LookupTreeItem / ProduceXml
    # #327 review: how LookupTreeItem answers after DeleteChild, for the paths in ReadbackPaths (empty = every path)
    $global:T.SlowReadbackMs = 0
    $global:T.Readback = ''; $global:T.ReadbackPaths = @()
    # #327 review: Get-TcSysManager scans the projects through Invoke-TcComRetry, busy after SmSleepMs (like the real one)
    $global:T.SmBusy = $false; $global:T.SmAttempts = 0
    $global:T.SmSleepMs = 0; $global:T.Watch = $null; $global:T.ComStarts = [System.Collections.ArrayList]::new()
    foreach ($r in 'TIRT', 'TIPC', 'TIID') { $null = Add-MockNode $r }
    $null = Add-MockNode 'TIRT^PlcTask' 19 $taskXml
    $null = Add-MockNode 'TIPC^P' 56
    $null = Add-MockNode 'TIPC^P^P Project' 600
    $null = Add-MockNode 'TIPC^P^P Project^POUs' 601
    $null = Add-MockNode 'TIPC^P^P Project^POUs^MAIN' 602
    $sm = New-Object PSObject
    $sm | Add-Member ScriptMethod LookupTreeItem {
        param($p)
        $global:T.Lookups.Add($p) | Out-Null
        if ($null -ne $global:T.Watch) { $null = $global:T.ComStarts.Add([PSCustomObject]@{ Op = "LookupTreeItem $p"; Ms = $global:T.Watch.ElapsedMilliseconds }) }
        if ($null -ne $global:T.LookupThrows) { throw $global:T.LookupThrows }
        if ($global:T.BusyReadbackMs -gt 0 -and $global:T.LookupsAtDelete -ge 0) { $ms = $global:T.BusyReadbackMs; $global:T.BusyReadbackMs = 0; Start-Sleep -Milliseconds $ms; throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111) }
        if ($global:T.SlowReadbackMs -gt 0 -and $global:T.LookupsAtDelete -ge 0) { $ms = $global:T.SlowReadbackMs; $global:T.SlowReadbackMs = 0; Start-Sleep -Milliseconds $ms }
        if ($global:T.Readback -ne '' -and $global:T.LookupsAtDelete -ge 0 -and ($global:T.ReadbackPaths.Count -eq 0 -or $global:T.ReadbackPaths -contains $p)) {
            switch ($global:T.Readback) {
                'busy' { throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111) }
                'rpc' { throw [System.Runtime.InteropServices.COMException]::new('The remote procedure call failed.', -2147023170) }
                'notfound' { throw [System.Runtime.InteropServices.COMException]::new("Item '$p' not found", [int]0x98510001) }
                'null' { return $null }
            }
        }
        if ($null -ne $global:T.LookupSleep -and $global:T.LookupSleep.ContainsKey($p)) { Start-Sleep -Milliseconds $global:T.LookupSleep[$p] }
        if (-not $global:T.Nodes.ContainsKey($p)) { throw [System.Runtime.InteropServices.COMException]::new("Item '$p' not found", [int]0x98510001) }
        Write-Output -NoEnumerate $global:T.Nodes[$p]
    }
    $global:T.Sm = $sm
}
Reset-Mock
& $mod {
    $script:TcIdeProcessId = $null
    $script:TcSolutionPath = $args[0]
    function script:Assert-TcConnection { }
    function script:Get-TcSysManager { [CmdletBinding()] param([switch]$Refresh)
        if ($global:T.SmBusy) {
            $script:TcLastSysManagerError = $null
            try { Invoke-TcComRetry -OperationName 'Scan solution projects' -ScriptBlock { $global:T.SmAttempts++; Start-Sleep -Milliseconds $global:T.SmSleepMs; throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111) } }
            catch { $script:TcLastSysManagerError = [string]$_.Exception.Message; return $null }
        }
        if ($global:T.SmSleepMs -gt 0) { Start-Sleep -Milliseconds $global:T.SmSleepMs }; , $global:T.Sm }
    function script:Find-TcIdeModalDialog {
        [CmdletBinding()] param([int]$ProcessId = 0, [int]$TimeoutSec = 5, [int]$PrepareTimeoutSec = 0, [switch]$Strict)
        $null = $global:T.ScanTimeouts.Add($TimeoutSec)
        $null = $global:T.ScanCalls.Add([PSCustomObject]@{ TimeoutSec = $TimeoutSec; PrepareTimeoutSec = $PrepareTimeoutSec; Strict = [bool]$Strict })
        if ($global:T.ScanSleepSeq.Count -gt 0) { $ms = [int]$global:T.ScanSleepSeq[0]; $global:T.ScanSleepSeq.RemoveAt(0); if ($ms -gt 0) { Start-Sleep -Milliseconds $ms } }
        if ($global:T.DialogSeq.Count -gt 0) { $d = $global:T.DialogSeq[0]; $global:T.DialogSeq.RemoveAt(0) } else { $d = $global:T.Dialog }
        # like the real scan: an incomplete record carries the -TimeoutSec it was called with (#327)
        if ($d -is [hashtable] -and $d.ContainsKey('ScanIncomplete')) { $d['TimeoutSec'] = $TimeoutSec }
        $d
    }
    # #321 fail closed: nothing may answer a dialog that a gate found
    function script:Close-TcMessageBox { $null = $global:T.Answered.Add('Close-TcMessageBox'); $true }
    function script:Close-TcReloadPrompt { $null = $global:T.Answered.Add('Close-TcReloadPrompt'); $true }
} $sln
function Backups { @(Get-ChildItem -LiteralPath (Join-Path $work '.tcauto-backup') -Recurse -File -ErrorAction SilentlyContinue) }

try {
    # --- 2.3 LookupTreeItem ---
    $res = Get-TcTreeItem -Path 'TIRT'
    Check 'lookup-ok' ($res.success -and $res.data.childCount -eq 1 -and $res.data.children[0].name -eq 'PlcTask' -and $res.data.children[0].path -eq 'TIRT^PlcTask') ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Get-TcTreeItem -Path 'TIPC^P^P Project^POUs^MAIN'
    Check 'lookup-type-name' ($res.success -and $res.data.type -eq 'Program' -and $res.data.itemType -eq 602) ($res | ConvertTo-Json -Depth 5 -Compress)
    # --- #172 disabled / disabledState (ITcSmTreeItem.Disabled = DISABLED_STATE 0/1/2) ---
    $d1 = Add-MockNode 'TIID^Device 1 (EtherCAT)'; $d1 | Add-Member NoteProperty Disabled 1
    $b1 = Add-MockNode 'TIID^Device 1 (EtherCAT)^Box 1'; $b1 | Add-Member NoteProperty Disabled 2
    $d2 = Add-MockNode 'TIID^Device 2 (EtherCAT)'; $d2 | Add-Member NoteProperty Disabled 0
    $d3 = Add-MockNode 'TIID^Device 3 (EtherCAT)'; $d3 | Add-Member NoteProperty Disabled 7
    $d4 = Add-MockNode 'TIID^Device 4 (EtherCAT)'; $d4 | Add-Member ScriptProperty Disabled { throw 'E_NOTIMPL' }
    # InfoSys' property table says BOOL: a bool from COM maps to 1 / 0
    $d6 = Add-MockNode 'TIID^Device 6 (EtherCAT)'; $d6 | Add-Member NoteProperty Disabled $true
    $d7 = Add-MockNode 'TIID^Device 7 (EtherCAT)'; $d7 | Add-Member NoteProperty Disabled $false
    $res = Get-TcTreeItem -Path 'TIID'
    $k = @{}; foreach ($c in @($res.data.children)) { $k[$c.name] = $c }
    Check 'lookup-disabled-children' ($res.success -and $k['Device 1 (EtherCAT)'].disabled -eq $true -and $k['Device 1 (EtherCAT)'].disabledState -eq 'SMDS_DISABLED' -and
        $k['Device 2 (EtherCAT)'].disabled -eq $false -and $k['Device 2 (EtherCAT)'].disabledState -eq 'SMDS_NOT_DISABLED' -and
        $null -eq $k['Device 3 (EtherCAT)'].disabled -and $null -eq $k['Device 3 (EtherCAT)'].disabledState -and
        $null -eq $k['Device 4 (EtherCAT)'].disabled -and $null -eq $k['Device 4 (EtherCAT)'].disabledState) ($res | ConvertTo-Json -Depth 5 -Compress)
    Check 'lookup-disabled-bool' ($k['Device 6 (EtherCAT)'].disabled -eq $true -and $k['Device 6 (EtherCAT)'].disabledState -eq 'SMDS_DISABLED' -and
        $k['Device 7 (EtherCAT)'].disabled -eq $false -and $k['Device 7 (EtherCAT)'].disabledState -eq 'SMDS_NOT_DISABLED') ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Get-TcTreeItem -Path 'TIID^Device 1 (EtherCAT)^Box 1'
    Check 'lookup-disabled-parent' ($res.success -and $res.data.disabled -eq $true -and $res.data.disabledState -eq 'SMDS_PARENT_DISABLED') ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Get-TcTreeItem -Path 'TIRT'
    Check 'lookup-disabled-unreadable-null' ($res.success -and $null -eq $res.data.disabled -and $null -eq $res.data.disabledState -and
        @($res.data.PSObject.Properties.Name) -contains 'disabled' -and @($res.data.PSObject.Properties.Name) -contains 'disabledState') ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Get-TcIoTree
    $k = @{}; foreach ($c in @($res.data.children)) { $k[$c.name] = $c }
    $box = @($k['Device 1 (EtherCAT)'].children)[0]
    Check 'iotree-disabled' ($res.success -and $res.data.path -eq 'TIID' -and $null -eq $res.data.disabled -and
        $k['Device 1 (EtherCAT)'].disabled -eq $true -and $k['Device 1 (EtherCAT)'].disabledState -eq 'SMDS_DISABLED' -and
        $box.disabled -eq $true -and $box.disabledState -eq 'SMDS_PARENT_DISABLED' -and
        $k['Device 2 (EtherCAT)'].disabled -eq $false -and $null -eq $k['Device 3 (EtherCAT)'].disabled -and $null -eq $k['Device 4 (EtherCAT)'].disabledState) ($res | ConvertTo-Json -Depth 6 -Compress)
    # #177: an EtherCAT device's Child(i) also returns the terminals below a coupler (measured 2026-11-08, 4024 BFH-1650)
    $null = Add-MockNode 'TIID^Device 8 (EtherCAT)'
    $ek = Add-MockNode 'TIID^Device 8 (EtherCAT)^Term 7 (EK1200)'; $ek | Add-Member NoteProperty Disabled 0
    $t10 = Add-MockNode 'TIID^Device 8 (EtherCAT)^Term 7 (EK1200)^Term 10 (EL1809)'; $t10 | Add-Member NoteProperty Disabled 2
    $null = Add-MockNode 'TIID^Device 8 (EtherCAT)^Term 7 (EK1200)^Term 11 (EL1809)'
    foreach ($termName in 'Term 10 (EL1809)', 'Term 11 (EL1809)') { $null = $global:T.Nodes['TIID^Device 8 (EtherCAT)'].Kids.Add("TIID^Device 8 (EtherCAT)^Term 7 (EK1200)^$termName") }
    $res = Get-TcIoTree
    $all = New-Object System.Collections.Generic.List[string]
    $walk = { param($n) $all.Add($n.path); foreach ($c in @($n.children)) { & $walk $c } }
    & $walk $res.data
    $dev8 = @($res.data.children | Where-Object { $_.name -eq 'Device 8 (EtherCAT)' })[0]
    $cpl = @($dev8.children)
    Check 'iotree-177-unique-paths' ($res.success -and $all.Count -eq @($all | Sort-Object -Unique).Count) ($all -join ' | ')
    Check 'iotree-177-hierarchy-kept' ($cpl.Count -eq 1 -and $cpl[0].name -eq 'Term 7 (EK1200)' -and @($cpl[0].children).Count -eq 2 -and
        @($cpl[0].children)[0].path -eq 'TIID^Device 8 (EtherCAT)^Term 7 (EK1200)^Term 10 (EL1809)' -and
        @($cpl[0].children)[0].disabledState -eq 'SMDS_PARENT_DISABLED' -and $cpl[0].disabled -eq $false) ($dev8 | ConvertTo-Json -Depth 6 -Compress)
    # #182: LookupTreeItem / GetIoTree / nearestChildren share Get-TcTreeItemDirectChild. Mock of the
    # measured XAE behaviour (2026-11-08, 4024 BFH-1650): Child(i) of a device also returns every
    # terminal below its couplers. Here: two couplers, a coupler below a coupler, the same terminal name
    # below two couplers, and flattened grandchildren listed BEFORE their coupler.
    Reset-Mock
    $d = 'TIID^Device 9 (EtherCAT)'
    $null = Add-MockNode $d
    $null = Add-MockNode "$d^Term 1 (EK1200)"
    $null = Add-MockNode "$d^Term 1 (EK1200)^Term 10 (EL1809)"
    $null = Add-MockNode "$d^Term 1 (EK1200)^Term 3 (EK1100)"
    $null = Add-MockNode "$d^Term 1 (EK1200)^Term 3 (EK1100)^Term 30 (EL2809)"
    $null = Add-MockNode "$d^Term 2 (EK1200)"
    $null = Add-MockNode "$d^Term 2 (EK1200)^Term 10 (EL1809)"
    $flat = @("$d^Term 1 (EK1200)^Term 10 (EL1809)", "$d^Term 1 (EK1200)^Term 3 (EK1100)^Term 30 (EL2809)", "$d^Term 1 (EK1200)",
        "$d^Term 1 (EK1200)^Term 3 (EK1100)", "$d^Term 2 (EK1200)^Term 10 (EL1809)", "$d^Term 2 (EK1200)")
    $global:T.Nodes[$d].Kids = [System.Collections.ArrayList]::new([string[]]$flat)
    $global:T.Nodes["$d^Term 1 (EK1200)"].Kids = [System.Collections.ArrayList]::new([string[]]@(
        "$d^Term 1 (EK1200)^Term 10 (EL1809)", "$d^Term 1 (EK1200)^Term 3 (EK1100)^Term 30 (EL2809)", "$d^Term 1 (EK1200)^Term 3 (EK1100)"))
    $res = Get-TcTreeItem -Path $d
    Check 'lookup-182-direct-only' ($res.success -and $res.data.childCount -eq 2 -and @($res.data.children).Count -eq 2 -and
        @($res.data.children)[0].path -eq "$d^Term 1 (EK1200)" -and @($res.data.children)[1].path -eq "$d^Term 2 (EK1200)" -and
        $res.data.childrenTruncated -eq $false) ($res.data | ConvertTo-Json -Depth 4 -Compress)
    $res = Get-TcTreeItem -Path "$d^Term 1 (EK1200)"
    Check 'lookup-182-multilevel-coupler' ($res.data.childCount -eq 2 -and
        (@($res.data.children | ForEach-Object { $_.name }) -join '|') -eq 'Term 10 (EL1809)|Term 3 (EK1100)') ($res.data | ConvertTo-Json -Depth 4 -Compress)
    $res = Get-TcTreeItem -Path $d -MaxChildren 1
    Check 'lookup-182-truncated-direct' ($res.data.childCount -eq 2 -and @($res.data.children).Count -eq 1 -and $res.data.childrenTruncated -eq $true) ($res.data | ConvertTo-Json -Depth 4 -Compress)
    $res = Get-TcTreeItem -Path "$d^NoSuch"
    Check 'lookup-182-nearest-children-direct' ((@($res.data.nearestChildren) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)') (@($res.data.nearestChildren) -join '|')
    # GetIoTree: same-named Term 10 below two couplers each stays under its own coupler, order kept
    $res = Get-TcIoTree
    $all = New-Object System.Collections.Generic.List[string]
    $walk = { param($n) $all.Add($n.path); foreach ($c in @($n.children)) { & $walk $c } }
    & $walk $res.data
    $dev9 = @($res.data.children | Where-Object { $_.path -eq $d })[0]
    $c1 = @($dev9.children)[0]; $c2 = @($dev9.children)[1]
    Check 'iotree-182-unique-paths' ($res.success -and $all.Count -eq 8 -and $all.Count -eq @($all | Sort-Object -Unique).Count) ($all -join ' | ')
    Check 'iotree-182-same-name-term' (@($dev9.children).Count -eq 2 -and (@($c1.children | ForEach-Object { $_.name }) -join '|') -eq 'Term 10 (EL1809)|Term 3 (EK1100)' -and
        @(@($c1.children)[1].children)[0].path -eq "$d^Term 1 (EK1200)^Term 3 (EK1100)^Term 30 (EL2809)" -and
        @($c2.children).Count -eq 1 -and @($c2.children)[0].path -eq "$d^Term 2 (EK1200)^Term 10 (EL1809)") ($dev9 | ConvertTo-Json -Depth 8 -Compress)

    # Unreadable PathName. A child: kept and counted (it cannot be placed; dropping it would hide a
    # real child). The parent: LookupTreeItem uses the resolved -Path; GetIoTree and the nearestChildren
    # names have no path -> the children with the fewest path segments (Get-TcTreeItemDirectChild rule 3).
    $mute = { param($p) $n = $global:T.Nodes[$p]; $n.PSObject.Properties.Remove('PathName'); $n | Add-Member ScriptProperty PathName { throw 'PathName unreadable (mock)' } }
    $null = Add-MockNode "$d^Term 5 (EL1008)"
    & $mute "$d^Term 5 (EL1008)"
    $res = Get-TcTreeItem -Path $d
    Check 'lookup-182-child-path-unreadable-kept' ($res.data.childCount -eq 3 -and @($res.data.children)[2].name -eq 'Term 5 (EL1008)' -and [string]::IsNullOrEmpty(@($res.data.children)[2].path)) (@($res.data.children)[2] | ConvertTo-Json -Compress)
    & $mute $d
    $res = Get-TcTreeItem -Path $d
    Check 'lookup-182-parent-path-unreadable' ($res.data.childCount -eq 3 -and $res.data.path -eq $d -and
        (@($res.data.children | ForEach-Object { $_.name }) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)|Term 5 (EL1008)') ($res.data | ConvertTo-Json -Depth 4 -Compress)
    $res = Get-TcIoTree
    $dev9 = @($res.data.children | Where-Object { $_.name -eq 'Device 9 (EtherCAT)' })[0]
    Check 'iotree-182-parent-path-unreadable' ((@($dev9.children | ForEach-Object { $_.name }) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)|Term 5 (EL1008)' -and
        @(@($dev9.children)[0].children).Count -eq 2) ($dev9 | ConvertTo-Json -Depth 8 -Compress)
    $names = & $mod { param($n) Get-TcTreeItemChildNames -Item $n -DirectOnly } $global:T.Nodes[$d]
    Check 'childnames-182-parent-unknown-min-depth' ((@($names) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)|Term 5 (EL1008)') (@($names) -join '|')
    # Rule 3 on a coupler: its direct children (fewest segments) stay, Term 30 below Term 3 (EK1100) is dropped.
    $k = & $mod { param($n) Get-TcTreeItemDirectChild -Item $n -ParentPath '' } $global:T.Nodes["$d^Term 1 (EK1200)"]
    Check 'direct-182-min-depth-only' ((@($k | ForEach-Object { $_.Item.Name }) -join '|') -eq 'Term 10 (EL1809)|Term 3 (EK1100)') (@($k | ForEach-Object { $_.Path }) -join '|')
    # #184 review: without -DirectOnly Get-TcTreeItemChildNames still returns the raw Child(i) list (grandchildren included)
    $names = & $mod { param($n) Get-TcTreeItemChildNames -Item $n } $global:T.Nodes[$d]
    Check 'childnames-184-raw-without-directonly' ((@($names) -join '|') -eq 'Term 10 (EL1809)|Term 30 (EL2809)|Term 1 (EK1200)|Term 3 (EK1100)|Term 10 (EL1809)|Term 2 (EK1200)|Term 5 (EL1008)') (@($names) -join '|')
    # #184 review: -ParentPath is the parent path when PathName cannot be read. Parent and both couplers
    # muted: rule 3 would keep the grandchildren (the only readable paths); -ParentPath drops them.
    Reset-Mock
    $e = 'TIID^Device 10 (EtherCAT)'
    $null = Add-MockNode $e
    $null = Add-MockNode "$e^Term 1 (EK1200)"
    $null = Add-MockNode "$e^Term 1 (EK1200)^Term 10 (EL1809)"
    $null = Add-MockNode "$e^Term 2 (EK1200)"
    $global:T.Nodes[$e].Kids = [System.Collections.ArrayList]::new([string[]]@("$e^Term 1 (EK1200)", "$e^Term 1 (EK1200)^Term 10 (EL1809)", "$e^Term 2 (EK1200)"))
    foreach ($p in $e, "$e^Term 1 (EK1200)", "$e^Term 2 (EK1200)") { & $mute $p }
    $names = & $mod { param($n) Get-TcTreeItemChildNames -Item $n -DirectOnly } $global:T.Nodes[$e]
    Check 'childnames-184-rule3-without-parentpath' ((@($names) -join '|') -eq 'Term 1 (EK1200)|Term 10 (EL1809)|Term 2 (EK1200)') (@($names) -join '|')
    $names = & $mod { param($n, $p) Get-TcTreeItemChildNames -Item $n -DirectOnly -ParentPath $p } $global:T.Nodes[$e] $e
    Check 'childnames-184-parentpath' ((@($names) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)') (@($names) -join '|')
    $res = Get-TcTreeItem -Path "$e^NoSuch"
    Check 'lookup-184-nearest-children-parentpath' ($res.data.nearestPath -eq $e -and (@($res.data.nearestChildren) -join '|') -eq 'Term 1 (EK1200)|Term 2 (EK1200)') (@($res.data.nearestChildren) -join '|')

    # #184 review: a busy Child(i) (RPC_E_CALL_REJECTED 0x80010001) inside Invoke-TcComRetry is retried,
    # never a silently missing child; persistent busy -> IDE_BUSY. Any other read failure is reported
    # (childrenUnreadable, childrenTruncated, counted in childCount).
    Reset-Mock
    $f = 'TIID^Device 11 (EtherCAT)'
    $null = Add-MockNode $f
    foreach ($tn in 'Term 1 (EL1008)', 'Term 2 (EL1008)', 'Term 3 (EL1008)') { $null = Add-MockNode "$f^$tn" }
    $global:T.ChildFail = $null; $global:T.ChildFailLeft = 0; $global:T.NoSleep = $true
    $global:T.Nodes[$f] | Add-Member -Force ScriptMethod Child {
        param($i)
        if ($i -eq 2 -and $global:T.ChildFailLeft -ne 0) {
            if ($global:T.ChildFailLeft -gt 0) { $global:T.ChildFailLeft-- }
            switch ($global:T.ChildFail) {
                'busy' { throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (Exception from HRESULT: 0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001) }
                'other' { throw [System.Runtime.InteropServices.COMException]::new('Unspecified error', -2147467259) }
                'null' { return $null }
            }
        }
        $global:T.Nodes[$this.Kids[$i - 1]]
    }
    & $mod { function script:Start-Sleep { param([int]$Seconds, [int]$Milliseconds) if (-not $global:T.NoSleep) { if ($Milliseconds) { Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds $Milliseconds } else { Microsoft.PowerShell.Utility\Start-Sleep -Seconds $Seconds } } } }
    $global:T.ChildFail = 'busy'; $global:T.ChildFailLeft = 1
    $res = Get-TcTreeItem -Path $f
    Check 'lookup-184-busy-child-retried' ($res.success -and $res.data.childCount -eq 3 -and @($res.data.children).Count -eq 3 -and
        $res.data.childrenTruncated -eq $false -and $res.data.childrenUnreadable -eq 0 -and $global:T.ChildFailLeft -eq 0) ($res | ConvertTo-Json -Depth 4 -Compress)
    $global:T.ChildFail = 'busy'; $global:T.ChildFailLeft = -1
    $res = Get-TcTreeItem -Path $f
    Check 'lookup-184-busy-child-ide-busy' (-not $res.success -and $res.error.code -eq 'IDE_BUSY') ($res | ConvertTo-Json -Depth 4 -Compress)
    $names = $null; $err = $null
    try { $names = & $mod { param($n) Get-TcTreeItemDirectChild -Item $n -ParentPath $n.PathName } $global:T.Nodes[$f] } catch { $err = $_.Exception.Message }
    Check 'direct-184-busy-rethrown' ($null -ne $err -and $err -match '0x80010001') "err=$err names=$(@($names).Count)"
    foreach ($mode in 'other', 'null') {
        $global:T.ChildFail = $mode; $global:T.ChildFailLeft = -1
        $res = Get-TcTreeItem -Path $f
        Check "lookup-184-unreadable-child-$mode" ($res.success -and $res.data.childCount -eq 3 -and @($res.data.children).Count -eq 2 -and
            $res.data.childrenTruncated -eq $true -and $res.data.childrenUnreadable -eq 1) ($res.data | ConvertTo-Json -Depth 4 -Compress)
    }
    # #184 review: GetIoTree fails closed. A busy Child(i) restarts the whole read (no duplicate or
    # missing node); persistent busy -> IDE_BUSY, never success with the node's children missing.
    $global:T.ChildFail = 'busy'; $global:T.ChildFailLeft = 1
    $res = Get-TcIoTree
    $dev11 = @($res.data.children | Where-Object { $_.path -eq $f })
    $all = New-Object System.Collections.Generic.List[string]
    $walk = { param($n) $all.Add($n.path); foreach ($c in @($n.children)) { & $walk $c } }
    if ($res.success) { & $walk $res.data }
    Check 'iotree-184-busy-child-retried' ($res.success -and $dev11.Count -eq 1 -and @($dev11[0].children).Count -eq 3 -and $global:T.ChildFailLeft -eq 0 -and
        $all.Count -eq @($all | Sort-Object -Unique).Count) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFail = 'busy'; $global:T.ChildFailLeft = -1
    $res = Get-TcIoTree
    Check 'iotree-184-busy-child-ide-busy' (-not $res.success -and $res.error.code -eq 'IDE_BUSY' -and $null -eq $res.data) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFail = 'other'; $global:T.ChildFailLeft = -1
    $res = Get-TcIoTree
    $dev11 = @($res.data.children | Where-Object { $_.path -eq $f })
    Check 'iotree-184-other-error-not-ide-busy' ($res.success -and @($dev11[0].children).Count -eq 2) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFail = $null; $global:T.ChildFailLeft = 0
    # ChildCount unreadable: PowerShell turns a throwing property getter into $null (also a busy COM
    # error, which therefore cannot be retried) -> reported, never a silent 0 children.
    $global:T.Nodes[$f] | Add-Member -Force ScriptProperty ChildCount { throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (Exception from HRESULT: 0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001) }
    $res = Get-TcTreeItem -Path $f
    Check 'lookup-184-childcount-unreadable' ($res.success -and $res.data.childCount -eq 0 -and $res.data.childrenTruncated -eq $true -and $res.data.childrenUnreadable -eq -1) ($res.data | ConvertTo-Json -Depth 4 -Compress)
    $global:T.NoSleep = $false
    $res = Get-TcTreeItem -Path 'TIRT'
    Check 'lookup-184-unreadable-zero' ($res.success -and $res.data.childrenUnreadable -eq 0 -and $res.data.childrenTruncated -eq $false) ($res.data | ConvertTo-Json -Depth 4 -Compress)
    # #186: GetProjectTree TIID section lists only direct children. Mock of the measured XAE behaviour
    # (2026-11-08, 4024 TcXaeShell 32-bit, BFH-1650): Child(i) of Device 1 returns the coupler AND its
    # terminals; Device 5 (no coupler) is plain. TIPC keeps the plain Child(i) walk.
    Reset-Mock
    $g = 'TIID^Device 1 (EtherCAT)'
    $null = Add-MockNode $g
    $null = Add-MockNode "$g^Term 7 (EK1200)"
    foreach ($tn in 'Term 10 (EL1809)', 'Term 11 (EL1809)', 'Term 12 (EL2809)') { $null = Add-MockNode "$g^Term 7 (EK1200)^$tn" }
    $global:T.Nodes[$g].Kids = [System.Collections.ArrayList]::new([string[]]@("$g^Term 7 (EK1200)",
        "$g^Term 7 (EK1200)^Term 10 (EL1809)", "$g^Term 7 (EK1200)^Term 11 (EL1809)", "$g^Term 7 (EK1200)^Term 12 (EL2809)"))
    $null = Add-MockNode 'TIID^Device 5 (EtherCAT)'
    $null = Add-MockNode 'TIID^Device 5 (EtherCAT)^Term 50 (EL1008)'
    # TIPC: a raw Child(i) entry whose PathName is below a sibling stays listed (plain walk, unchanged)
    $null = Add-MockNode 'TIPC^P^P Project^POUs^FB_A' 604
    $null = Add-MockNode 'TIPC^P^P Project^POUs^FB_A^M1' 609
    $null = $global:T.Nodes['TIPC^P^P Project^POUs'].Kids.Add('TIPC^P^P Project^POUs^FB_A^M1')
    $res = Get-TcProjectTree
    $all = New-Object System.Collections.Generic.List[string]
    $walk = { param($n) $all.Add($n.path); foreach ($c in @($n.children)) { & $walk $c } }
    $tiid = @($res.data | Where-Object { $_.path -eq 'TIID' })[0]
    if ($null -ne $tiid) { & $walk $tiid }
    $dev1 = @($tiid.children | Where-Object { $_.path -eq $g })[0]
    $dev5 = @($tiid.children | Where-Object { $_.path -eq 'TIID^Device 5 (EtherCAT)' })[0]
    Check 'projecttree-186-tiid-unique-paths' ($res.success -and $all.Count -eq 8 -and $all.Count -eq @($all | Sort-Object -Unique).Count) ($all -join ' | ')
    Check 'projecttree-186-coupler-only' (@($dev1.children).Count -eq 1 -and @($dev1.children)[0].path -eq "$g^Term 7 (EK1200)" -and
        (@(@($dev1.children)[0].children | ForEach-Object { $_.name }) -join '|') -eq 'Term 10 (EL1809)|Term 11 (EL1809)|Term 12 (EL2809)') ($dev1 | ConvertTo-Json -Depth 6 -Compress)
    Check 'projecttree-186-plain-device' (@($dev5.children).Count -eq 1 -and @($dev5.children)[0].path -eq 'TIID^Device 5 (EtherCAT)^Term 50 (EL1008)') ($dev5 | ConvertTo-Json -Depth 6 -Compress)
    $pous = @(@(@(@($res.data | Where-Object { $_.path -eq 'TIPC' })[0].children)[0].children | Where-Object { $_.name -eq 'P Project' })[0].children)[0]
    Check 'projecttree-186-tipc-plain-child-walk' ((@($pous.children | ForEach-Object { $_.name }) -join '|') -eq 'MAIN|FB_A|M1') ($pous | ConvertTo-Json -Depth 4 -Compress)
    $res = Get-TcProjectTree -Depth 2
    $tiid = @($res.data | Where-Object { $_.path -eq 'TIID' })[0]
    $cpl = @(@($tiid.children | Where-Object { $_.path -eq $g })[0].children)
    Check 'projecttree-186-depth-limit-truncated' ($res.success -and $cpl.Count -eq 1 -and $cpl[0].truncated -eq $true -and @($cpl[0].children).Count -eq 0) ($tiid | ConvertTo-Json -Depth 6 -Compress)
    # Unreadable device PathName: the walk path is the parent path, the flattened terminals stay out
    $mute = { param($p) $n = $global:T.Nodes[$p]; $n.PSObject.Properties.Remove('PathName'); $n | Add-Member ScriptProperty PathName { throw 'PathName unreadable (mock)' } }
    & $mute $g
    $res = Get-TcProjectTree
    $dev1 = @(@($res.data | Where-Object { $_.path -eq 'TIID' })[0].children | Where-Object { $_.name -eq 'Device 1 (EtherCAT)' })[0]
    Check 'projecttree-186-parent-path-unreadable' ((@($dev1.children | ForEach-Object { $_.name }) -join '|') -eq 'Term 7 (EK1200)' -and @(@($dev1.children)[0].children).Count -eq 3) ($dev1 | ConvertTo-Json -Depth 6 -Compress)
    # Fail closed: a busy Child(i) in TIID restarts the section read; persistent busy -> IDE_BUSY, never success with nodes missing
    Reset-Mock
    $f = 'TIID^Device 11 (EtherCAT)'
    $null = Add-MockNode $f
    foreach ($tn in 'Term 1 (EL1008)', 'Term 2 (EL1008)', 'Term 3 (EL1008)') { $null = Add-MockNode "$f^$tn" }
    $global:T.NoSleep = $true
    $global:T.Nodes[$f] | Add-Member -Force ScriptMethod Child {
        param($i)
        if ($i -eq 2 -and $global:T.ChildFailLeft -ne 0) {
            if ($global:T.ChildFailLeft -gt 0) { $global:T.ChildFailLeft-- }
            throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (Exception from HRESULT: 0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001)
        }
        $global:T.Nodes[$this.Kids[$i - 1]]
    }
    $global:T.ChildFailLeft = 1
    $res = Get-TcProjectTree
    $dev11 = @(@(@($res.data | Where-Object { $_.path -eq 'TIID' })[0].children) | Where-Object { $_.path -eq $f })
    Check 'projecttree-186-busy-child-retried' ($res.success -and $dev11.Count -eq 1 -and @($dev11[0].children).Count -eq 3 -and $global:T.ChildFailLeft -eq 0) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFailLeft = -1
    $res = Get-TcProjectTree
    Check 'projecttree-186-busy-child-ide-busy' (-not $res.success -and $res.error.code -eq 'IDE_BUSY' -and $null -eq $res.data) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFailLeft = 0; $global:T.NoSleep = $false
    # #186 review: TIPC fails closed too. A busy Child(i) below TIPC restarts the section read; persistent busy -> IDE_BUSY
    Reset-Mock
    $q = 'TIPC^P^P Project^POUs'
    foreach ($pn in 'FB_B', 'FB_C') { $null = Add-MockNode "$q^$pn" 604 }
    $global:T.NoSleep = $true
    $global:T.Nodes[$q] | Add-Member -Force ScriptMethod Child {
        param($i)
        if ($i -eq 2 -and $global:T.ChildFailLeft -ne 0) {
            if ($global:T.ChildFailLeft -gt 0) { $global:T.ChildFailLeft-- }
            throw [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (Exception from HRESULT: 0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001)
        }
        $global:T.Nodes[$this.Kids[$i - 1]]
    }
    $global:T.ChildFailLeft = 1
    $res = Get-TcProjectTree -PlcOnly
    $pous = @(@(@(@($res.data)[0].children)[0].children | Where-Object { $_.name -eq 'P Project' })[0].children)[0]
    Check 'projecttree-186-tipc-busy-child-retried' ($res.success -and (@($pous.children | ForEach-Object { $_.name }) -join '|') -eq 'MAIN|FB_B|FB_C' -and $global:T.ChildFailLeft -eq 0) ($res | ConvertTo-Json -Depth 8 -Compress)
    $global:T.ChildFailLeft = -1
    $res = Get-TcProjectTree -PlcOnly
    Check 'projecttree-186-tipc-busy-child-ide-busy' (-not $res.success -and $res.error.code -eq 'IDE_BUSY' -and $null -eq $res.data) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ChildFailLeft = 0; $global:T.NoSleep = $false
    Reset-Mock
    $res = Get-TcTreeItem -Path 'TIRT^NoSuchTask'
    Check 'lookup-not-found-code' (-not $res.success -and $res.error.code -eq 'TREEITEM_NOT_FOUND') ($res | ConvertTo-Json -Depth 5 -Compress)
    Check 'lookup-not-found-hint-nearest' ($res.error.hint -match "nearest existing parent is 'TIRT'" -and $res.error.hint -match "'PlcTask'" -and $res.data.nearestPath -eq 'TIRT' -and @($res.data.nearestChildren) -contains 'PlcTask') $res.error.hint
    $res = Get-TcTreeItem -Path 'TIPC^P^P Project^POUs^Nope^Deeper'
    Check 'lookup-not-found-deep' ($res.data.nearestPath -eq 'TIPC^P^P Project^POUs' -and @($res.data.nearestChildren) -contains 'MAIN' -and $res.error.hint -match "'Nope'") $res.error.hint
    $res = Get-TcTreeItem -Path 'XXXX^Y'
    Check 'lookup-not-found-root' ($null -eq $res.data.nearestPath -and @($res.data.nearestChildren) -contains 'TIRT' -and @($res.data.nearestChildren) -notcontains 'TINC' -and $res.error.hint -match 'first segment') $res.error.hint
    $global:T.Lookups.Clear()
    $res = Get-TcTreeItem -Path 'TIRT^*'
    Check 'lookup-wildcard' ($res.error.code -eq 'TREEITEM_PATH_INVALID' -and $global:T.Lookups.Count -eq 0) "lookups=$($global:T.Lookups.Count) $($res.error.code)"
    $global:T.LookupThrows = 'IDE_BUSY: ''LookupTreeItem TIRT'' failed after 5 attempts (mock)'
    $res = Get-TcTreeItem -Path 'TIRT'
    Check 'lookup-ide-busy' ($res.error.code -eq 'IDE_BUSY') ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.LookupThrows = $null

    # --- 2.3 ProduceXml ---
    $res = Get-TcTreeItemXml -Path 'TIRT^PlcTask'
    Check 'producexml-ok' ($res.success -and $res.data.xml -eq $taskXml -and $res.data.length -eq $taskXml.Length) ($res.data | ConvertTo-Json -Compress)
    $res = Get-TcTreeItemXml -Path 'TIRT^Missing'
    Check 'producexml-not-found' ($res.error.code -eq 'TREEITEM_NOT_FOUND' -and $res.error.hint -match 'PlcTask') $res.error.hint

    # --- 2.4 ConsumeXml ---
    $frag = '<TreeItem><TaskDef><CycleTime>40000</CycleTime></TaskDef></TreeItem>'
    Reset-Mock
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag
    $ch = @($res.data.changes)
    Check 'consume-dryrun-default' ($res.success -and $res.data.dryRun -eq $true -and $res.data.changedCount -eq 1 -and $ch[0].current -eq '20000' -and $ch[0].planned -eq '40000' -and $ch[0].changed) ($res | ConvertTo-Json -Depth 6 -Compress)
    Check 'consume-dryrun-no-write' ($global:T.Mods.Count -eq 0 -and $global:T.Nodes['TIRT^PlcTask'].Xml -eq $taskXml -and (Backups).Count -eq 0 -and $res.data.currentXml -eq $taskXml) ($global:T.Mods -join ';')
    $after = Get-TcTreeItemXml -Path 'TIRT^PlcTask'
    Check 'consume-dryrun-producexml-unchanged' ($after.data.xml -eq $taskXml) ''

    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    Check 'consume-write-verified' ($res.success -and $res.data.verified -eq $true -and $res.data.written -eq $true -and $res.data.dryRun -eq $false) ($res | ConvertTo-Json -Depth 6 -Compress)
    Check 'consume-write-backup' ((Test-Path -LiteralPath $res.data.backupPath) -and (Get-Content -LiteralPath $res.data.backupPath -Raw) -eq $taskXml -and $res.data.backupPath -like (Join-Path $work '.tcauto-backup\*\TIRT_PlcTask.xml')) "$($res.data.backupPath)"
    Check 'consume-write-backup-tctto' (@($res.data.backupFiles).Count -eq 1 -and $res.data.backupFiles[0] -like '*TIRT_PlcTask.PlcTask.TcTTO' -and (Test-Path -LiteralPath $res.data.backupFiles[0])) (@($res.data.backupFiles) -join ' | ')
    $nx = [xml]$global:T.Nodes['TIRT^PlcTask'].Xml
    Check 'consume-one-field-others-kept' ($nx.TreeItem.TaskDef.CycleTime -eq '40000' -and $nx.TreeItem.TaskDef.Priority -eq '20' -and @($nx.TreeItem.TaskDef.CPUs.CPU).Count -eq 2) $global:T.Nodes['TIRT^PlcTask'].Xml
    Check 'consume-derived-ignored' ($nx.TreeItem.TcModuleInstance.Module.Context.CycleTime -eq '4000000') ''
    Check 'consume-no-buildrequired-outside-tipc' ($null -eq $res.data.PSObject.Properties['buildRequired']) ''

    Reset-Mock
    $global:T.ConsumeMode = 'ignore'
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    $m = @($res.data.mismatches)
    Check 'consume-ignored-verify-failed' (-not $res.success -and $res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $m.Count -eq 1 -and $m[0].expected -eq '40000' -and $m[0].actual -eq '20000' -and $res.data.verified -eq $false) ($res | ConvertTo-Json -Depth 6 -Compress)
    Check 'consume-ignored-has-backup' (Test-Path -LiteralPath $res.data.backupPath) "$($res.data.backupPath)"

    Reset-Mock
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><NoSuchElement>1</NoSuchElement></TaskDef></TreeItem>' -DryRun $false
    Check 'consume-unknown-element-merge-failed' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'paths-not-in-current-xml' -and @($res.data.missingPaths) -contains 'TreeItem/TaskDef/NoSuchElement' -and $global:T.Mods.Count -eq 0) ($res | ConvertTo-Json -Depth 6 -Compress)
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<NotTreeItem><TaskDef><CycleTime>40000</CycleTime></TaskDef></NotTreeItem>' -DryRun $false
    Check 'consume-bad-root' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'root' -and $global:T.Mods.Count -eq 0) $res.error.message
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CycleTime>40000</TaskDef>' -DryRun $false
    Check 'consume-syntax' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'syntax' -and $global:T.Mods.Count -eq 0) $res.error.message
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CycleTime>0</CycleTime></TaskDef></TreeItem>' -DryRun $false
    Check 'consume-invalid-value' ($res.error.code -eq 'TREEITEM_INVALID_VALUE' -and $res.data.invalidFields[0].path -eq 'TreeItem/TaskDef/CycleTime' -and $global:T.Mods.Count -eq 0 -and (Backups).Count -eq 0) ($res | ConvertTo-Json -Depth 6 -Compress)
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTa*' -Xml $frag -DryRun $false
    Check 'consume-wildcard' ($res.error.code -eq 'TREEITEM_PATH_INVALID' -and $global:T.Mods.Count -eq 0) $res.error.message
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CycleTime>20000</CycleTime></TaskDef></TreeItem>' -DryRun $false
    Check 'consume-nothing-to-change' ($res.success -and $res.data.written -eq $false -and $global:T.Mods.Count -eq 0 -and (Backups).Count -eq 0) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ConsumeMode = 'throw'
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    Check 'consume-xae-error' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.written -eq $false -and (Test-Path -LiteralPath $res.data.backupPath)) ($res | ConvertTo-Json -Depth 6 -Compress)
    $global:T.ConsumeMode = 'apply'
    & $mod { $script:TcSolutionPath = $null; $script:TcDte = $null }
    $global:T.Mods.Clear()
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    Check 'consume-no-solution-backup-failed' ($res.error.code -eq 'TREEITEM_BACKUP_FAILED' -and $global:T.Mods.Count -eq 0) ($res | ConvertTo-Json -Depth 6 -Compress)
    & $mod { $script:TcSolutionPath = $args[0] } $sln

    # --- 2.4 CreateChild ---
    Reset-Mock
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 2' -SubType 1
    Check 'create-dryrun-default' ($res.success -and $res.data.dryRun -eq $true -and $res.data.plannedPath -eq 'TIRT^Task 2' -and @($res.data.currentChildren) -contains 'PlcTask' -and $global:T.Mods.Count -eq 0) ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 2' -SubType 1 -DryRun $false
    Check 'create-ok' ($res.success -and $res.data.verified -and $res.data.createdPath -eq 'TIRT^Task 2' -and $global:T.Nodes.ContainsKey('TIRT^Task 2') -and $global:T.Mods[0] -eq 'CreateChild TIRT^Task 2/1//') ($res | ConvertTo-Json -Depth 5 -Compress)
    Check 'create-backup-parent' ($res.data.backupPath -like '*TIRT.parent.xml' -and (Test-Path -LiteralPath $res.data.backupPath)) "$($res.data.backupPath)"
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 2' -SubType 1 -DryRun $false
    Check 'create-already-exists' ($res.error.code -eq 'TREEITEM_ALREADY_EXISTS' -and $global:T.Mods.Count -eq 1) $res.error.message
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 3' -Before 'Nope' -DryRun $false
    Check 'create-before-missing' ($res.error.code -eq 'TREEITEM_NOT_FOUND' -and $res.error.hint -match 'PlcTask' -and $global:T.Mods.Count -eq 1) $res.error.hint
    $res = New-TcTreeItem -Path 'TIRT^Missing' -Name 'X' -DryRun $false
    Check 'create-parent-missing' ($res.error.code -eq 'TREEITEM_NOT_FOUND' -and $res.data.nearestPath -eq 'TIRT') $res.error.hint
    $res = New-TcTreeItem -Path 'TIRT' -Name 'A^B'
    Check 'create-bad-name' ($res.error.code -eq 'INVALID_PARAMS') $res.error.message
    $global:T.CreateMode = 'throw'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 4' -DryRun $false
    Check 'create-xae-refused' ($res.error.code -eq 'TREEITEM_CREATE_FAILED' -and $res.error.hint -match 'E_NOTIMPL') ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.CreateMode = 'vanish'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 5' -DryRun $false
    Check 'create-vanish-verify-failed' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.verified -eq $false) ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.CreateMode = 'rename'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task 6' -DryRun $false
    Check 'create-renamed-warning' ($res.success -and $res.data.createdName -eq 'Task 6 (1)' -and (@($res.data.warnings) -join ' ') -match "named the new child") ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.CreateMode = 'ok'
    $res = New-TcTreeItem -Path 'TIPC^P^P Project^POUs' -Name 'FB_X' -SubType 604 -DryRun $false
    Check 'create-tipc-build-required' ($res.success -and -not [string]::IsNullOrEmpty([string]$res.data.buildRequired)) ($res | ConvertTo-Json -Depth 5 -Compress)

    # --- 2.5 DeleteChild ---
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 2' 19
    $res = Remove-TcTreeItem -Path 'TIRT^Task 2' -ConfirmName 'Task 3' -DryRun $false
    Check 'delete-name-mismatch' ($res.error.code -eq 'TREEITEM_DELETE_NAME_MISMATCH' -and $res.data.nodeName -eq 'Task 2' -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 2') -and (Backups).Count -eq 0) ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Remove-TcTreeItem -Path 'TIRT^Task 2' -ConfirmName 'task 2' -DryRun $false
    Check 'delete-name-case' ($res.error.code -eq 'TREEITEM_DELETE_NAME_MISMATCH' -and $global:T.Mods.Count -eq 0) $res.error.message
    $res = Remove-TcTreeItem -Path 'TIRT^Task 2' -ConfirmName '' -DryRun $false
    Check 'delete-name-empty' ($res.error.code -eq 'TREEITEM_DELETE_NAME_MISMATCH' -and $global:T.Mods.Count -eq 0) $res.error.message
    $global:T.Lookups.Clear()
    $res = Remove-TcTreeItem -Path 'TIRT^Task*' -ConfirmName 'Task 2' -DryRun $false
    Check 'delete-wildcard' ($res.error.code -eq 'TREEITEM_PATH_INVALID' -and $global:T.Mods.Count -eq 0 -and $global:T.Lookups.Count -eq 0) $res.error.message
    $res = Remove-TcTreeItem -Path 'TIRT' -ConfirmName 'TIRT' -DryRun $false
    Check 'delete-top-level' ($res.error.code -eq 'TREEITEM_PATH_INVALID' -and $global:T.Mods.Count -eq 0) $res.error.message
    $res = Remove-TcTreeItem -Path 'TIRT^Task 9' -ConfirmName 'Task 9' -DryRun $false
    Check 'delete-not-found' ($res.error.code -eq 'TREEITEM_NOT_FOUND' -and $res.error.hint -match 'Task 2') $res.error.hint
    $res = Remove-TcTreeItem -Path 'TIRT^Task 2' -ConfirmName 'Task 2'
    Check 'delete-dryrun-default' ($res.success -and $res.data.dryRun -eq $true -and $res.data.nodeName -eq 'Task 2' -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 2')) ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Remove-TcTreeItem -Path 'TIRT^Task 2' -ConfirmName 'Task 2' -DryRun $false
    Check 'delete-ok' ($res.success -and $res.data.verified -and -not $global:T.Nodes.ContainsKey('TIRT^Task 2') -and $global:T.Mods[0] -eq 'DeleteChild TIRT^Task 2') ($res | ConvertTo-Json -Depth 5 -Compress)
    Check 'delete-backup-xml-and-xti' ((Test-Path -LiteralPath $res.data.backupPath) -and $res.data.exportPath -like '*TIRT_Task 2.xti' -and (Test-Path -LiteralPath $res.data.exportPath) -and $global:T.Exports[0] -like 'TIRT|Task 2|*') "$($res.data.backupPath) $($res.data.exportPath)"
    # phase1-2.8.md #3: a task below TIRT without a PLC project has no .TcTTO; that is no warning
    Check 'delete-task-without-tctto-no-warning' (@($res.data.warnings).Count -eq 0 -and @($res.data.backupFiles).Count -eq 0) (@($res.data.warnings) -join ' | ')
    $null = Add-MockNode 'TIRT^Task 3' 19
    $global:T.DeleteMode = 'noop'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 3' -ConfirmName 'Task 3' -DryRun $false
    Check 'delete-still-exists-verify-failed' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.verified -eq $false) ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.DeleteMode = 'throw'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 3' -ConfirmName 'Task 3' -DryRun $false
    Check 'delete-xae-refused' ($res.error.code -eq 'TREEITEM_DELETE_FAILED' -and (Test-Path -LiteralPath $res.data.exportPath)) ($res | ConvertTo-Json -Depth 5 -Compress)

    # --- 2.6 ExportChild / ImportChild ---
    Reset-Mock
    $xti = Join-Path $work 'PlcTask.xti'
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath $xti
    Check 'export-ok' ($res.success -and $res.data.exported -and $res.data.fileSize -gt 0 -and $global:T.Exports[0] -eq "TIRT|PlcTask|$xti") ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath $xti
    Check 'export-file-exists' ($res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $res.data.reason -eq 'file-exists' -and $global:T.Exports.Count -eq 1) $res.error.message
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'nodir\x.xti')
    Check 'export-folder-missing' ($res.data.reason -eq 'folder-missing') $res.error.message
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath 'rel.xti'
    Check 'export-relative' ($res.data.reason -eq 'not-absolute') $res.error.message
    $global:T.ExportMode = 'nofile'
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'none.xti')
    Check 'export-not-written' ($res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $res.data.reason -eq 'file-not-written') $res.error.message
    $global:T.ExportMode = 'ok'
    $res = Export-TcTreeItem -Path 'TIRT' -FilePath (Join-Path $work 'tirt.xti')
    Check 'export-top-level-empty-name' ($res.success -and $global:T.Exports[-1] -like 'TIRT||*') ($global:T.Exports -join ';')

    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'PlcTask Copy'
    Check 'import-dryrun-default' ($res.success -and $res.data.dryRun -eq $true -and $global:T.Mods.Count -eq 0 -and -not $global:T.Nodes.ContainsKey('TIRT^PlcTask Copy')) ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'PlcTask Copy' -DryRun $false
    Check 'import-ok' ($res.success -and $res.data.verified -and $res.data.importedPath -eq 'TIRT^PlcTask Copy' -and $global:T.Mods[0] -eq "ImportChild TIRT|$xti||True|PlcTask Copy" -and (Test-Path -LiteralPath $res.data.backupPath)) ($res | ConvertTo-Json -Depth 5 -Compress)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'PlcTask Copy' -DryRun $false
    Check 'import-name-exists' ($res.error.code -eq 'TREEITEM_ALREADY_EXISTS' -and $global:T.Mods.Count -eq 1) $res.error.message
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath (Join-Path $work 'missing.xti') -DryRun $false
    Check 'import-file-missing' ($res.error.code -eq 'TREEITEM_IMPORT_FAILED' -and $res.data.reason -eq 'file-missing' -and $global:T.Mods.Count -eq 1) $res.error.message
    $global:T.ImportMode = 'nullreturn'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -DryRun $false -Reconnect $false
    Check 'import-new-child-detected' ($res.success -and $res.data.importedPath -eq 'TIRT^Imported' -and $global:T.Mods[-1] -like '*|False|') ($res | ConvertTo-Json -Depth 5 -Compress)
    $global:T.ImportMode = 'throw'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'Another' -DryRun $false
    Check 'import-xae-refused' ($res.error.code -eq 'TREEITEM_IMPORT_FAILED') $res.error.message

    # === code review of tasks 2.2-2.7 (one block per review item) ===
    function Json($o) { $o | ConvertTo-Json -Depth 6 -Compress }
    # 1. structure mismatch: refused before anything is sent
    Reset-Mock
    $i = 0
    foreach ($x in '<TreeItem><TaskDef/></TreeItem>', '<TreeItem><TaskDef>123</TaskDef></TreeItem>', '<TreeItem><TaskDef>123<CycleTime>40000</CycleTime></TaskDef></TreeItem>') {
        $i++
        $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $x -DryRun $false
        Check "review1-structure-mismatch-$i" ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'structure-mismatch' -and @($res.data.structurePaths) -contains 'TreeItem/TaskDef' -and $global:T.Mods.Count -eq 0 -and (Backups).Count -eq 0 -and $global:T.Nodes['TIRT^PlcTask'].Xml -eq $taskXml) (Json $res)
    }
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef/></TreeItem>'
    Check 'review1-structure-mismatch-dryrun' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'structure-mismatch') (Json $res)

    # 2. derived fields only: refused (nothing could be read back)
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TcModuleInstance><Module><Context><CycleTime>5</CycleTime></Context></Module></TcModuleInstance></TreeItem>' -DryRun $false
    Check 'review2-derived-only' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'derived-only' -and @($res.data.derivedPaths) -contains 'TreeItem/TcModuleInstance/Module/Context/CycleTime' -and $global:T.Mods.Count -eq 0 -and (Backups).Count -eq 0 -and $res.error.hint -match 'TaskDef/CycleTime') (Json $res)
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CycleTime>40000</CycleTime></TaskDef><TcModuleInstance><Module><Context><CycleTime>4000000</CycleTime></Context></Module></TcModuleInstance></TreeItem>' -DryRun $false
    Check 'review2-derived-with-source-ok' ($res.success -and $res.data.verified -and (@($res.data.warnings) -join ' ') -match 'not read back' -and @($res.data.skippedDerived).Count -eq 1) (Json $res)

    # 3a. repeated element count differs: refused
    Reset-Mock
    foreach ($x in '<TreeItem><TaskDef><CPUs><CPU>5</CPU></CPUs></TaskDef></TreeItem>', '<TreeItem><TaskDef><CPUs><CPU>5</CPU><CPU>6</CPU><CPU>7</CPU></CPUs></TaskDef></TreeItem>') {
        $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $x -DryRun $false
        $rc = @($res.data.repeatedCountMismatches)
        Check "review3a-repeated-count-$(([xml]$x).TreeItem.TaskDef.CPUs.CPU.Count)" ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'repeated-count-mismatch' -and $rc.Count -eq 1 -and $rc[0].currentCount -eq 2 -and $global:T.Mods.Count -eq 0) (Json $res)
    }
    # same count: accepted (dry-run; the mock's merge does not handle repeated elements)
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CPUs><CPU>0</CPU><CPU>3</CPU></CPUs></TaskDef></TreeItem>'
    Check 'review3a-repeated-same-count-ok' ($res.success -and $res.data.changedCount -eq 1 -and @($res.data.changes | Where-Object { $_.changed })[0].path -eq 'TreeItem/TaskDef/CPUs/CPU[2]') (Json $res)

    # 3b. whole-XML check after the write: a field outside the fragment changed
    Reset-Mock
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    Check 'review3b-clean-write-no-unexpected' ($res.success -and $null -eq $res.data.PSObject.Properties['unexpectedChanges']) (Json $res)
    Reset-Mock
    $global:T.ConsumeMode = 'sideeffect'
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false
    $u = @($res.data.unexpectedChanges)
    Check 'review3b-side-effect-verify-failed' (-not $res.success -and $res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.verified -eq $false -and $u.Count -eq 1 -and $u[0].path -eq 'TreeItem/TaskDef/Priority' -and $u[0].kind -eq 'changed' -and $u[0].before -eq '20' -and $u[0].after -eq '99' -and $null -eq $res.data.PSObject.Properties['mismatches']) (Json $res)
    Reset-Mock
    $global:T.ParentMode = 'change'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task P' -DryRun $false
    Check 'review3b-create-parent-changed' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.parentUnchanged -eq $false -and $res.data.verified -eq $false -and @($res.data.unexpectedChanges)[0].path -eq 'TreeItem/ItemName' -and $global:T.Nodes.ContainsKey('TIRT^Task P')) (Json $res)
    $global:T.ParentMode = 'add'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task Q' -DryRun $false
    Check 'review3b-create-parent-addition-ok' ($res.success -and $res.data.verified -and $res.data.parentUnchanged -eq $true) (Json $res)
    $xti = Join-Path $work 'review.xti'
    Set-Content -LiteralPath $xti -Value '<TreeItem/>' -Encoding ASCII
    $global:T.ParentMode = 'change'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'Imp P' -DryRun $false
    Check 'review3b-import-parent-changed' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.parentUnchanged -eq $false -and @($res.data.unexpectedChanges).Count -ge 1) (Json $res)
    $global:T.ParentMode = 'add'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti -Name 'Imp Q' -DryRun $false
    Check 'review3b-import-parent-addition-ok' ($res.success -and $res.data.parentUnchanged -eq $true) (Json $res)

    # 4. attributes: refused, hint says only element values are supported
    Reset-Mock
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><CycleTime unit="100ns">40000</CycleTime></TaskDef></TreeItem>' -DryRun $false
    Check 'review4-attributes-not-supported' ($res.error.code -eq 'XML_MERGE_FAILED' -and $res.data.reason -eq 'attributes-not-supported' -and @($res.data.attributePaths) -contains 'TreeItem/TaskDef/CycleTime/@unit' -and $res.error.hint -match 'element' -and $global:T.Mods.Count -eq 0) (Json $res)

    # 5. DeleteChild backup: export required, -AllowNoExport, recursive ProduceXml
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 5' 19
    $global:T.ExportMode = 'throw'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 5' -ConfirmName 'Task 5' -DryRun $false
    Check 'review5-export-failed-no-delete' ($res.error.code -eq 'TREEITEM_BACKUP_FAILED' -and $res.data.reason -eq 'export-failed' -and $global:T.Nodes.ContainsKey('TIRT^Task 5') -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0) (Json $res)
    $global:T.ExportMode = 'nofile'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 5' -ConfirmName 'Task 5' -DryRun $false
    Check 'review5-export-missing-no-delete' ($res.error.code -eq 'TREEITEM_BACKUP_FAILED' -and $res.data.reason -eq 'export-missing' -and $global:T.Nodes.ContainsKey('TIRT^Task 5') -and $global:T.Mods.Count -eq 0) (Json $res)
    $global:T.ExportMode = 'throw'
    $global:T.Produce.Clear()
    $res = Remove-TcTreeItem -Path 'TIRT^Task 5' -ConfirmName 'Task 5' -DryRun $false -AllowNoExport
    Check 'review5-allow-no-export-deletes-with-warning' ($res.success -and $res.data.verified -and -not $global:T.Nodes.ContainsKey('TIRT^Task 5') -and (@($res.data.warnings) -join ' ') -match 'AllowNoExport' -and $res.data.allowNoExport -eq $true) (Json $res)
    Check 'review5-backup-recursive' (@($global:T.Produce) -contains 'TIRT^Task 5|True') (@($global:T.Produce) -join ';')

    # 6. invalid file paths: TREEITEM_EXPORT_FAILED / TREEITEM_IMPORT_FAILED invalid-path, no EXECUTION_ERROR
    Reset-Mock
    foreach ($p in 'C:\', 'C:\a<b.xti', 'C:\a|b.xti') {
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath $p
        Check "review6-export-invalid-path-$p" ($res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $res.data.reason -eq 'invalid-path' -and $global:T.Exports.Count -eq 0) (Json $res)
        $res = Import-TcTreeItem -Path 'TIRT' -FilePath $p -DryRun $false
        Check "review6-import-invalid-path-$p" ($res.error.code -eq 'TREEITEM_IMPORT_FAILED' -and $res.data.reason -eq 'invalid-path' -and $global:T.Mods.Count -eq 0) (Json $res)
    }

    # 7. a modal dialog is checked right before every synchronous modifying COM call
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 7' 19
    $global:T.Dialog = @{ Title = 'Mock dialog'; Text = 'Mock text'; Kind = 'unknown'; ReloadTarget = $null; Hwnd = 0; Buttons = @() }
    $xti7 = Join-Path $work 'review7.xti'
    Set-Content -LiteralPath $xti7 -Value '<TreeItem/>' -Encoding ASCII
    $r7 = @(
        @('consume', (Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml $frag -DryRun $false)),
        @('create', (New-TcTreeItem -Path 'TIRT' -Name 'Task D' -DryRun $false)),
        @('delete', (Remove-TcTreeItem -Path 'TIRT^Task 7' -ConfirmName 'Task 7' -DryRun $false)),
        @('export', (Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'review7-out.xti'))),
        @('import', (Import-TcTreeItem -Path 'TIRT' -FilePath $xti7 -Name 'Imp D' -DryRun $false)))
    foreach ($c in $r7) { Check "review7-dialog-before-$($c[0])" ($c[1].error.code -eq 'IDE_MODAL_DIALOG') (Json $c[1]) }
    Check 'review7-dialog-not-answered' ($global:T.Answered.Count -eq 0) ($global:T.Answered -join ';')
    Check 'review7-dialog-nothing-called' ($global:T.Mods.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 7') -and $global:T.Nodes['TIRT^PlcTask'].Xml -eq $taskXml) "mods=$($global:T.Mods -join ';') exports=$($global:T.Exports -join ';')"
    $global:T.Dialog = $null
    $comments = @('Set-TcTreeItemXml', 'New-TcTreeItem', 'Remove-TcTreeItem', 'Export-TcTreeItem', 'Import-TcTreeItem') | ForEach-Object {
        $src = Get-Content -LiteralPath (Join-Path $PSScriptRoot "..\..\src\TwinCATAutomation\Public\$_.ps1") -Raw
        [regex]::Matches($src, 'No deadline \(CODING_STANDARDS\.md section 1\)').Count
    }
    Check 'review7-no-deadline-comment-per-call' ($comments[0] -ge 1 -and $comments[1] -ge 1 -and $comments[2] -ge 2 -and $comments[3] -ge 1 -and $comments[4] -ge 1) ($comments -join ',')

    # 8. PLC_LOGGED_IN: hint = Exit-TcPlcOnline (MCP: PlcLogout), then rerun the same tool (named)
    Reset-Mock
    $global:T.CreateMode = 'loggedin'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task L' -DryRun $false
    Check 'review8-plc-logged-in-hint' ($res.error.code -eq 'PLC_LOGGED_IN' -and $res.error.hint -match 'Exit-TcPlcOnline' -and $res.error.hint -notmatch 'PlcLogout' -and $res.error.hint.Contains("CreateChild 'TIRT^Task L'") -and $res.error.hint -notmatch 'AddPou') (Json $res)
    $global:T.CreateMode = 'ok'
    # extra: the backup step rethrows PLC_LOGGED_IN (same pass-through list) instead of TREEITEM_BACKUP_FAILED
    $null = Add-MockNode 'TIRT^Task 8' 19
    $global:T.Mods.Clear()
    $global:T.ProduceRecThrows = 'Cannot add an object because it affects a device you are currently logged into.'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 8' -ConfirmName 'Task 8' -DryRun $false
    Check 'review-extra-backup-passthrough-plc-logged-in' ($res.error.code -eq 'PLC_LOGGED_IN' -and $res.error.hint -match 'Exit-TcPlcOnline' -and $global:T.Nodes.ContainsKey('TIRT^Task 8') -and $global:T.Mods.Count -eq 0) (Json $res)
    $global:T.ProduceRecThrows = $null

    # 9. value comparison: see tree-item-helpers.ps1 value-equal-*; here a case-only change is a real change
    Reset-Mock
    $null = Add-MockNode 'TIRT^Named' 19 '<TreeItem><ItemName>Named</ItemName><TaskDef><Comment>abc</Comment></TaskDef></TreeItem>'
    $res = Set-TcTreeItemXml -Path 'TIRT^Named' -Xml '<TreeItem><TaskDef><Comment>ABC</Comment></TaskDef></TreeItem>'
    Check 'review9-case-change-counts' ($res.success -and $res.data.changedCount -eq 1) (Json $res)

    # 10. -Before beyond the truncated child list is looked up directly
    Reset-Mock
    $null = Add-MockNode 'TIRT^Second' 19
    & $mod { $script:TcTreeItemMaxChildNames = 1 }
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task B' -Before 'Second'
    Check 'review10-create-before-beyond-list' ($res.success -and @($res.data.currentChildren) -notcontains 'Second') (Json $res)
    $xti10 = Join-Path $work 'review10.xti'
    Set-Content -LiteralPath $xti10 -Value '<TreeItem/>' -Encoding ASCII
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti10 -Before 'Second'
    Check 'review10-import-before-beyond-list' ($res.success) (Json $res)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xti10 -Before 'Nope'
    Check 'review10-import-before-missing' ($res.error.code -eq 'TREEITEM_NOT_FOUND') (Json $res)
    & $mod { $script:TcTreeItemMaxChildNames = 200 }

    # #187: DeleteChild dry-run and CreateChild report the direct children only (like LookupTreeItem);
    # the raw ChildCount stays visible as rawChildCount. Mock of the measured EtherCAT behaviour
    # (2026-11-08, 4024 BFH-1650): Device ChildCount 9 = Term 7 (EK1200) + 8 terminals below it.
    Reset-Mock
    $g = 'TIID^Device 12 (EtherCAT)'
    $null = Add-MockNode $g
    $null = Add-MockNode "$g^Term 7 (EK1200)"
    foreach ($tn in 'Term 10 (EL1809)', 'Term 11 (EL1809)') { $null = Add-MockNode "$g^Term 7 (EK1200)^$tn" }
    $global:T.Nodes[$g].Kids = [System.Collections.ArrayList]::new([string[]]@("$g^Term 7 (EK1200)", "$g^Term 7 (EK1200)^Term 10 (EL1809)", "$g^Term 7 (EK1200)^Term 11 (EL1809)"))
    $res = Remove-TcTreeItem -Path $g -ConfirmName 'Device 12 (EtherCAT)'
    Check 'delete-187-dryrun-direct-children' ($res.success -and $res.data.dryRun -eq $true -and $res.data.childCount -eq 1 -and
        (@($res.data.children) -join '|') -eq 'Term 7 (EK1200)' -and $res.data.rawChildCount -eq 3) (Json $res)
    $res = New-TcTreeItem -Path $g -Name 'Term 99 (Probe187)'
    Check 'create-187-current-children-direct' ($res.success -and (@($res.data.currentChildren) -join '|') -eq 'Term 7 (EK1200)' -and $res.data.rawChildCount -eq 3) (Json $res)
    $res = New-TcTreeItem -Path $g -Name 'Term 99 (Probe187)' -Before 'Term 10 (EL1809)'
    Check 'create-187-before-grandchild-refused' ($res.success -eq $false -and $res.error.code -eq 'TREEITEM_NOT_FOUND' -and
        $res.error.hint -like "*'Term 7 (EK1200)'*" -and $res.error.hint -notlike '*Term 10 (EL1809)*' -and $res.error.hint -notlike '*Term 11 (EL1809)*' -and
        (@($res.data.currentChildren) -join '|') -eq 'Term 7 (EK1200)' -and $res.data.rawChildCount -eq 3) (Json $res)
    $res = New-TcTreeItem -Path $g -Name 'Term 99 (Probe187)' -Before 'Term 7 (EK1200)'
    Check 'create-187-before-direct-child-ok' ($res.success -and $res.data.dryRun -eq $true) (Json $res)
    # 250 direct children: names cut at 200, childCount not
    Reset-Mock
    $h = 'TIID^Device 13 (EtherCAT)'
    $null = Add-MockNode $h
    1..250 | ForEach-Object { $null = Add-MockNode ("$h^Term {0} (EL1008)" -f $_) }
    $res = Remove-TcTreeItem -Path $h -ConfirmName 'Device 13 (EtherCAT)'
    Check 'delete-187-many-children-truncated' ($res.success -and $res.data.childCount -eq 250 -and @($res.data.children).Count -eq 200 -and
        $res.data.childrenTruncated -eq $true -and $res.data.childrenUnreadable -eq 0 -and $res.data.rawChildCount -eq 250) ("{0} {1}" -f $res.data.childCount, @($res.data.children).Count)
    $res = New-TcTreeItem -Path $h -Name 'Term 999 (EL1008)'
    Check 'create-187-many-children-truncated' ($res.success -and @($res.data.currentChildren).Count -eq 200 -and $res.data.childrenTruncated -eq $true -and $res.data.rawChildCount -eq 250) ("{0}" -f @($res.data.currentChildren).Count)
    # one Child(i) cannot be read: still counted in childCount, reported in childrenUnreadable
    Reset-Mock
    $u = 'TIID^Device 14 (EtherCAT)'
    $null = Add-MockNode $u
    foreach ($tn in 'Term 1 (EL1008)', 'Term 2 (EL1008)', 'Term 3 (EL1008)') { $null = Add-MockNode "$u^$tn" }
    $global:T.Nodes[$u] | Add-Member -Force ScriptMethod Child {
        param($i)
        if ($i -eq 2) { throw [System.Runtime.InteropServices.COMException]::new('Unspecified error', -2147467259) }
        $global:T.Nodes[$this.Kids[$i - 1]]
    }
    $res = Remove-TcTreeItem -Path $u -ConfirmName 'Device 14 (EtherCAT)'
    Check 'delete-187-unreadable-child' ($res.success -and $res.data.childCount -eq 3 -and @($res.data.children).Count -eq 2 -and
        $res.data.childrenUnreadable -eq 1 -and $res.data.childrenTruncated -eq $true -and $res.data.rawChildCount -eq 3) (Json $res)
    # ChildCount unreadable: rawChildCount -1
    $global:T.Nodes[$u].PSObject.Properties.Remove('ChildCount')
    $global:T.Nodes[$u] | Add-Member ScriptProperty ChildCount { throw 'ChildCount unreadable (mock)' }
    $res = Remove-TcTreeItem -Path $u -ConfirmName 'Device 14 (EtherCAT)'
    Check 'delete-187-childcount-unreadable' ($res.success -and $res.data.rawChildCount -eq -1 -and $res.data.childrenUnreadable -eq -1 -and $res.data.childrenTruncated -eq $true) (Json $res)

    # extra: DeleteChild checks the item's own parent against the parent derived from -Path
    Reset-Mock
    $odd = Add-MockNode 'TIRT^Odd' 19
    $odd.PathName = 'TIID^Odd'
    $res = Remove-TcTreeItem -Path 'TIRT^Odd' -ConfirmName 'Odd'
    Check 'review-extra-parent-mismatch-dryrun' ($res.error.code -eq 'TREEITEM_DELETE_FAILED' -and $res.data.reason -eq 'parent-mismatch' -and $res.data.itemParentPath -eq 'TIID') (Json $res)
    $res = Remove-TcTreeItem -Path 'TIRT^Odd' -ConfirmName 'Odd' -DryRun $false
    Check 'review-extra-parent-mismatch-no-delete' ($res.data.reason -eq 'parent-mismatch' -and $global:T.Mods.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and (Backups).Count -eq 0) (Json $res)

    # 11. documentation: cmdlet counts, new reasons and AllowNoExport documented
    $exported = @($mod.ExportedCommands.Keys).Count
    $root = Join-Path $PSScriptRoot '..\..'
    $readme = Get-Content -LiteralPath (Join-Path $root 'README.md') -Raw -Encoding UTF8
    $readmeZh = Get-Content -LiteralPath (Join-Path $root 'README.zh-TW.md') -Raw -Encoding UTF8
    # #25: counts sit inside <!-- generated:... --> markers; read the text as a reader sees it
    $readme = $readme -replace '<!-- /?generated[^>]*-->', ''
    $readmeZh = $readmeZh -replace '<!-- /?generated[^>]*-->', ''
    $nums = @()
    foreach ($m in [regex]::Matches($readme, 'providing (\d+) cmdlets|# (\d+) exported cmdlets')) { $nums += [int]("$($m.Groups[1].Value)$($m.Groups[2].Value)") }
    foreach ($m in [regex]::Matches($readmeZh, '(\d+)\s*[^\x00-\x7F]+\s*cmdlet')) { $nums += [int]$m.Groups[1].Value }
    Check 'review11-readme-cmdlet-counts' ($nums.Count -ge 5 -and @($nums | Where-Object { $_ -ne $exported }).Count -eq 0) "exported=$exported found=$($nums -join ',')"
    $ts = Get-Content -LiteralPath (Join-Path $root 'docs\troubleshooting.md') -Raw -Encoding UTF8
    $missingDoc = @('structure-mismatch', 'derived-only', 'repeated-count-mismatch', 'attributes-not-supported', 'invalid-path', 'export-failed', 'export-missing', 'parent-mismatch', 'AllowNoExport', 'unexpectedChanges') | Where-Object { -not $ts.Contains($_) }
    Check 'review11-troubleshooting-documents-new-reasons' ($missingDoc.Count -eq 0) ($missingDoc -join ', ')
    $helpText = [string](Get-Help Remove-TcTreeItem -Parameter AllowNoExport | Out-String)
    Check 'review11-cmdlet-help-allownoexport' ($helpText -match 'ExportChild') $helpText
    $toolsJson = (Get-Content -LiteralPath (Join-Path $root 'mcp-server\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json).tools
    $delTool = @($toolsJson | Where-Object { $_.name -eq 'DeleteChild' })[0]
    Check 'review11-tools-json-allownoexport' ($delTool.inputSchema.properties.AllowNoExport.type -eq 'boolean' -and $delTool.description -match 'AllowNoExport') (Json $delTool.inputSchema.properties.AllowNoExport)

    # === registered tcauto verification 2.8 (phase1-2.8.md "issues found") ===
    # #1 parent check: TreeItem/ChildCount +1 is the new child, anything else is still a change
    Reset-Mock
    $parentXml = '<TreeItem><ItemName>TIRT</ItemName><PathName>TIRT</PathName><ChildCount>1</ChildCount></TreeItem>'
    $global:T.Nodes['TIRT'].Xml = $parentXml
    $global:T.ParentMode = 'count1'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task C1' -SubType 1 -DryRun $false
    Check 'v28-1-create-childcount-plus1-verified' ($res.success -and $res.data.verified -eq $true -and $res.data.parentUnchanged -eq $true -and $null -eq $res.data.PSObject.Properties['unexpectedChanges'] -and ([xml]$global:T.Nodes['TIRT'].Xml).TreeItem.ChildCount -eq '2') (Json $res)
    $global:T.Nodes['TIRT'].Xml = $parentXml
    $global:T.ParentMode = 'count2'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task C3' -SubType 1 -DryRun $false
    $u = @($res.data.unexpectedChanges)
    Check 'v28-1-create-childcount-plus2-flagged' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.parentUnchanged -eq $false -and $u.Count -eq 1 -and $u[0].path -eq 'TreeItem/ChildCount' -and $u[0].kind -eq 'changed' -and $u[0].before -eq '1' -and $u[0].after -eq '3') (Json $res)
    $xtiC = Join-Path $work 'count.xti'
    Set-Content -LiteralPath $xtiC -Value '<TreeItem/>' -Encoding ASCII
    $global:T.Nodes['TIRT'].Xml = $parentXml
    $global:T.ParentMode = 'count1'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiC -Name 'Imp C1' -DryRun $false
    Check 'v28-1-import-childcount-plus1-verified' ($res.success -and $res.data.verified -eq $true -and $res.data.parentUnchanged -eq $true) (Json $res)
    $global:T.Nodes['TIRT'].Xml = $parentXml
    $global:T.ParentMode = 'count2'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiC -Name 'Imp C3' -DryRun $false
    Check 'v28-1-import-childcount-plus2-flagged' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and @($res.data.unexpectedChanges)[0].kind -eq 'changed') (Json $res)

    # #2 PLC nodes (below TIPC) are exported to .zip: DeleteChild backup and ExportChild
    Reset-Mock
    $null = Add-MockNode 'TIPC^P^P Project^Tmp' 601
    $res = Remove-TcTreeItem -Path 'TIPC^P^P Project^Tmp' -ConfirmName 'Tmp' -DryRun $false
    Check 'v28-2-delete-tipc-zip-backup' ($res.success -and $res.data.verified -and $res.data.exportPath -like '*TIPC_P_P Project_Tmp.zip' -and (Test-Path -LiteralPath $res.data.exportPath) -and -not $global:T.Nodes.ContainsKey('TIPC^P^P Project^Tmp')) (Json $res)
    $null = Add-MockNode 'TIRT^Task Z' 19
    $res = Remove-TcTreeItem -Path 'TIRT^Task Z' -ConfirmName 'Task Z' -DryRun $false
    Check 'v28-2-delete-tirt-still-xti' ($res.success -and $res.data.exportPath -like '*TIRT_Task Z.xti') (Json $res)
    $global:T.Exports.Clear()
    $res = Export-TcTreeItem -Path 'TIPC^P^P Project^POUs' -FilePath (Join-Path $work 'pous.xti')
    Check 'v28-2-export-tipc-xti-refused' ($res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $res.data.reason -eq 'plc-requires-zip' -and $global:T.Exports.Count -eq 0 -and $res.error.hint.Contains((Join-Path $work 'pous.zip')) -and $res.error.hint -match 'Export-TcTreeItem') (Json $res)
    $res = Export-TcTreeItem -Path 'TIPC^P^P Project^POUs' -FilePath (Join-Path $work 'pous.zip')
    Check 'v28-2-export-tipc-zip-ok' ($res.success -and $res.data.exported -and $global:T.Exports.Count -eq 1) (Json $res)
    $res = Export-TcTreeItem -Path 'TIPC^P^P Project^POUs' -FilePath (Join-Path $work 'POUS2.ZIP')
    Check 'v28-2-export-tipc-zip-case-insensitive' ($res.success) (Json $res)
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'task.xti')
    Check 'v28-2-export-tirt-xti-ok' ($res.success) (Json $res)
    $helpExp = [string](Get-Help Export-TcTreeItem -Parameter FilePath | Out-String)
    $helpImp = [string](Get-Help Import-TcTreeItem -Parameter FilePath | Out-String)
    $helpText = "$helpExp $helpImp"
    Check 'v28-2-help-mentions-zip' (([regex]::Matches($helpText, '\.zip')).Count -ge 2 -and $helpText -match '2026-10-30') $helpText
    $tj = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\mcp-server\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json).tools
    $zipDesc = @($tj | Where-Object { @('ExportChild', 'ImportChild', 'DeleteChild') -contains $_.name } | Where-Object { $_.description -match '\.zip' -and $_.description -match '2026-10-30' })
    Check 'v28-2-tools-json-mentions-zip' ($zipDesc.Count -eq 3) (@($zipDesc | ForEach-Object { $_.name }) -join ',')

    # #4 ImportChild without Name: the name in the .xti is checked for a clash, a rename is a warning
    Reset-Mock
    $xtiF = Join-Path $work 'PlcTask.xti'
    Set-Content -LiteralPath $xtiF -Value '<?xml version="1.0"?><TcSmItem ClassName="CTaskDef"><Task Id="6"><Name>__FILENAME__</Name></Task></TcSmItem>' -Encoding ASCII
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiF
    Check 'v28-4-import-filename-clash-dryrun' ($res.error.code -eq 'TREEITEM_ALREADY_EXISTS' -and $res.data.expectedName -eq 'PlcTask' -and $global:T.Mods.Count -eq 0) (Json $res)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiF -DryRun $false
    Check 'v28-4-import-filename-clash-write' ($res.error.code -eq 'TREEITEM_ALREADY_EXISTS' -and $global:T.Mods.Count -eq 0 -and (Backups).Count -eq 0) (Json $res)
    $xtiN = Join-Path $work 'other-file.xti'
    Set-Content -LiteralPath $xtiN -Value '<TcSmItem><Task Id="6"><Name>Task N</Name></Task></TcSmItem>' -Encoding ASCII
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiN
    Check 'v28-4-import-literal-name-dryrun-ok' ($res.success -and $res.data.expectedName -eq 'Task N') (Json $res)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiN -DryRun $false
    Check 'v28-4-import-renamed-warning' ($res.success -and $res.data.importedName -eq 'Imported' -and (@($res.data.warnings) -join ' ') -match "named the imported item 'Imported', not 'Task N'") (Json $res)
    $null = Add-MockNode 'TIRT^Task N' 19
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiN
    Check 'v28-4-import-literal-name-clash' ($res.error.code -eq 'TREEITEM_ALREADY_EXISTS' -and $res.error.message -match 'pass -Name') (Json $res)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiN -Name 'Task N2'
    Check 'v28-4-import-name-given-overrides' ($res.success -and $null -eq $res.data.PSObject.Properties['expectedName']) (Json $res)
    $zipF = Join-Path $work 'PlcTask.zip'
    Set-Content -LiteralPath $zipF -Value 'PK' -Encoding ASCII
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $zipF
    Check 'v28-4-import-zip-no-name-check' ($res.success -and $null -eq $res.data.expectedName -and (@($res.data.warnings) -join ' ') -match '\.zip file does not tell the name.*no name clash check') (Json $res)
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $zipF -Name 'Zip Named'
    Check 'v28-4-import-zip-with-name-no-warning' ($res.success -and $null -eq $res.data.PSObject.Properties['warnings']) (Json $res)

    # review 3: plc-requires-zip only for a PLC folder (601); other TIPC nodes go to XAE
    Reset-Mock
    $res = Export-TcTreeItem -Path 'TIPC^P^P Project^POUs^MAIN' -FilePath (Join-Path $work 'main.xti')
    Check 'review-3-export-tipc-non-folder-to-xae' ($res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $null -eq $res.data.PSObject.Properties['reason'] -and $global:T.Exports.Count -eq 1 -and $res.error.message -match 'zip archive') (Json $res)
    $res = Export-TcTreeItem -Path 'TIPC^P^P Project^POUs' -FilePath (Join-Path $work 'f.xti')
    Check 'review-3-export-folder-refused-with-itemtype' ($res.data.reason -eq 'plc-requires-zip' -and $res.data.itemType -eq 601 -and $global:T.Exports.Count -eq 1) (Json $res)
    # review 5: single quotes in Path / FilePath are doubled in the ready-to-run hint
    $null = Add-MockNode "TIPC^P^P Project^O'Brien" 601
    $qf = Join-Path $work "o'b.xti"
    $res = Export-TcTreeItem -Path "TIPC^P^P Project^O'Brien" -FilePath $qf
    Check 'review-5-hint-quotes-doubled' ($res.data.reason -eq 'plc-requires-zip' -and $res.error.hint.Contains("-Path 'TIPC^P^P Project^O''Brien'") -and $res.error.hint.Contains("-FilePath '" + (Join-Path $work "o''b.zip") + "'")) $res.error.hint

    # review 7: children after CreateChild / ImportChild = old ones + exactly one
    Reset-Mock
    $global:T.ParentMode = 'swap'
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task S' -DryRun $false
    Check 'review-7-create-children-swapped-flagged' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and $res.data.verified -eq $false -and @($res.data.missingChildren) -contains 'PlcTask' -and @($res.data.addedChildren).Count -eq 2) (Json $res)
    Reset-Mock
    $global:T.ParentMode = 'swap'
    $res = Import-TcTreeItem -Path 'TIRT' -FilePath $xtiC -Name 'Imp S' -DryRun $false
    Check 'review-7-import-children-swapped-flagged' ($res.error.code -eq 'TREEITEM_VERIFY_FAILED' -and @($res.data.missingChildren) -contains 'PlcTask') (Json $res)
    Reset-Mock
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task OK' -DryRun $false
    Check 'review-7-create-children-ok' ($res.success -and @($res.data.childrenAfter).Count -eq 2 -and @($res.data.childrenAfter) -contains 'Task OK') (Json $res)
    & $mod { $script:TcTreeItemMaxChildNames = 1 }
    $res = New-TcTreeItem -Path 'TIRT' -Name 'Task Cut' -DryRun $false
    Check 'review-7-children-cut-skipped-warning' ($res.success -and (@($res.data.warnings) -join ' ') -match 'cut at 1 names') (Json $res)
    & $mod { $script:TcTreeItemMaxChildNames = 200 }

    # #5 hints name the cmdlet only: the MCP server rewrites it into the tool name ('X (X)' otherwise)
    $dupRe = '\b[A-Z][A-Za-z]+\s?[(\uFF08][A-Z][a-z]+-Tc[A-Za-z]+[)\uFF09]'
    $allHints = @(& $mod { @($script:TcErrorHints.Values) + @($script:TcTreeItemPlcLoggedInHint) + @($script:TcXmlMergeReasonHints.Values) })
    $dups = @($allHints | Where-Object { $_ -cmatch $dupRe } | ForEach-Object { $Matches[0] })
    Check 'v28-5-no-tool-and-cmdlet-pair-in-hints' ($allHints.Count -gt 50 -and $dups.Count -eq 0) "hints=$($allHints.Count) $($dups -join ' | ')"
    $res = Get-TcTreeItem -Path 'TIRT^NoSuchTask'
    $res2 = Get-TcTreeItem -Path 'XXXX^Y'
    Check 'v28-5-not-found-hint-cmdlet-only' ($res.error.hint -match "Use Get-TcTreeItem -Path 'TIRT'" -and $res.error.hint -notmatch 'LookupTreeItem' -and $res2.error.hint -match 'Get-TcTreeItem' -and $res2.error.hint -cnotmatch $dupRe) "$($res.error.hint) || $($res2.error.hint)"
    $res = Get-TcTreeItem -Path 'TIRT^*'
    Check 'v28-5-path-invalid-hint-cmdlet-only' ($res.error.hint -match 'Get-TcTreeItem' -and $res.error.hint -cnotmatch $dupRe) $res.error.hint

    # 6. Recursive: the measured result instead of "not measured"
    $recHelp = [string](Get-Help Get-TcTreeItemXml -Parameter Recursive | Out-String)
    Check 'v28-6-recursive-help-measured' ($recHelp -notmatch 'excerpt \(5\.2\.1\.8\); not measured' -and $recHelp -match '2026-10-30') $recHelp

    # --- #321: modal scan budget of ExportChild and of the DeleteChild backup ExportChild ---
    # Mock basis: Find-TcIdeModalDialog is mocked (records -TimeoutSec, answers from T.DialogSeq / T.Dialog);
    # NB1 2026-11-12 (issue #321): the fixed 5 s scan ran out before ExportChild and before the backup
    # ExportChild of DeleteChild on an XAE solution with several PLC projects. Wall-clock bounds of the
    # real scan: tests/Unit/modal-scan-incomplete.ps1 E5-E8.
    function Scans { @($global:T.ScanTimeouts) -join ',' }
    Reset-Mock
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's321-a.xti')
    Check '321-export-default-30' ($res.success -and (Scans) -eq '30') "scans=$(Scans) $(Json $res)"
    $global:T.ScanTimeouts.Clear()
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's321-b.xti') -ModalScanTimeoutSec 45
    Check '321-export-passes-45' ($res.success -and (Scans) -eq '45') "scans=$(Scans)"
    foreach ($v in 1, 60) {
        $global:T.ScanTimeouts.Clear()
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work "s321-edge$v.xti") -ModalScanTimeoutSec $v
        Check "321-export-edge-$v" ($res.success -and (Scans) -eq "$v") "scans=$(Scans)"
    }
    $null = Add-MockNode 'TIRT^Task 21' 19
    $global:T.ScanTimeouts.Clear()
    $res = Remove-TcTreeItem -Path 'TIRT^Task 21' -ConfirmName 'Task 21'
    Check '321-delete-dryrun-no-scan' ($res.success -and $res.data.dryRun -and (Scans) -eq '') "scans=$(Scans)"
    $res = Remove-TcTreeItem -Path 'TIRT^Task 21' -ConfirmName 'Task 21' -DryRun $false
    Check '321-delete-default-30-both-gates' ($res.success -and $res.data.verified -and (Scans) -eq '30,30' -and $global:T.Exports.Count -eq 5) "scans=$(Scans) exports=$($global:T.Exports.Count) $(Json $res)"
    $null = Add-MockNode 'TIRT^Task 22' 19
    $global:T.ScanTimeouts.Clear()
    $res = Remove-TcTreeItem -Path 'TIRT^Task 22' -ConfirmName 'Task 22' -DryRun $false -ModalScanTimeoutSec 12
    Check '321-delete-passes-12-both-gates' ($res.success -and (Scans) -eq '12,12') "scans=$(Scans)"
    # other tree tools keep the 5 s default of the gate (#321 only changes ExportChild / DeleteChild)
    $global:T.ScanTimeouts.Clear()
    $res = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><Priority>21</Priority></TaskDef></TreeItem>' -DryRun $false
    $r = & $mod { Get-TcTreeItemDialogResult -Operation 'x' }
    Check '321-other-gates-keep-5' ((Scans) -eq '5,5' -and $null -eq $r) "scans=$(Scans)"
    # range 1..60: the cmdlet refuses before anything is looked up, scanned or exported
    foreach ($v in 0, 61, -1) {
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 23' 19
        $e1 = $null; $e2 = $null; $e3 = $null
        try { $null = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work "s321-r$v.xti") -ModalScanTimeoutSec $v } catch { $e1 = $_ }
        try { $null = Remove-TcTreeItem -Path 'TIRT^Task 23' -ConfirmName 'Task 23' -DryRun $false -ModalScanTimeoutSec $v } catch { $e2 = $_ }
        try { $null = & $mod { param($t) Get-TcTreeItemDialogResult -Operation 'x' -TimeoutSec $t } $v } catch { $e3 = $_ }
        $isRange = { param($e) $null -ne $e -and $e.FullyQualifiedErrorId -like 'ParameterArgumentValidationError*' }
        Check "321-range-refused-$v" ((& $isRange $e1) -and (& $isRange $e2) -and (& $isRange $e3) -and $global:T.ScanTimeouts.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 23')) "$($e1.FullyQualifiedErrorId) | $($e2.FullyQualifiedErrorId) | $($e3.FullyQualifiedErrorId)"
    }
    # fail closed: an incomplete scan (every reason) is never "no dialog": nothing exported / deleted
    foreach ($reason in 'timeout', 'prepare-timeout', 'error') {
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 24' 19
        $global:T.Dialog = & $mod { param($r) New-TcModalScanIncomplete -ProcessId 4242 -Reason $r -TimeoutSec 30 -ElapsedMs 30002 -Message 'mock' } $reason
        $f = Join-Path $work "s321-inc-$reason.xti"
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath $f
        Check "321-export-incomplete-$reason" ((-not $res.success) -and $res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.data.scanComplete -eq $false -and $null -eq $res.data.dialog -and $res.data.modalScan.reason -eq $reason -and $res.data.exported -eq $false -and $global:T.Exports.Count -eq 0 -and -not (Test-Path -LiteralPath $f)) (Json $res)
        $res = Remove-TcTreeItem -Path 'TIRT^Task 24' -ConfirmName 'Task 24' -DryRun $false
        Check "321-delete-backup-gate-incomplete-$reason" ((-not $res.success) -and $res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.data.modalScan.reason -eq $reason -and $global:T.Exports.Count -eq 0 -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 24') -and $null -eq $res.data.PSObject.Properties['writeCalled']) (Json $res)
    }
    Check '321-incomplete-not-answered' ($global:T.Answered.Count -eq 0) ($global:T.Answered -join ';')
    # hint: names the cmdlet and the parameter that raises the budget; at 60 the fragment for the maximum
    Reset-Mock
    $global:T.Dialog = & $mod { New-TcModalScanIncomplete -ProcessId 4242 -Reason 'timeout' -TimeoutSec 30 -Message 'mock' }
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's321-h1.xti')
    $h30 = [string]$res.error.hint
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's321-h2.xti') -ModalScanTimeoutSec 60
    $h60 = [string]$res.error.hint
    $frag = & $mod { $script:TcHintFragments }
    $baseHint = & $mod { Get-TcErrorHint -Code 'MODAL_SCAN_INCOMPLETE' }
    Check '321-hint-export' ($h30.StartsWith($baseHint) -and $h30.Contains('-ModalScanTimeoutSec 30') -and $h30.Contains('-ModalScanTimeoutSec 60') -and $h30.Contains('Export-TcTreeItem') -and $h30 -notmatch '<cmd>|<sec>') $h30
    Check '321-hint-export-at-max' ($h60.StartsWith($baseHint) -and $h60.EndsWith($frag['MODAL_SCAN_INCOMPLETE_TREEITEM_MAX'].Replace('<cmd>', 'Export-TcTreeItem'))) $h60
    $null = Add-MockNode 'TIRT^Task 25' 19
    $res = Remove-TcTreeItem -Path 'TIRT^Task 25' -ConfirmName 'Task 25' -DryRun $false -ModalScanTimeoutSec 20
    Check '321-hint-delete' ($res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.error.hint.Contains('Remove-TcTreeItem') -and $res.error.hint.Contains('-ModalScanTimeoutSec 20')) $res.error.hint
    # the DeleteChild gate: backup export done, then an incomplete scan -> DeleteChild NOT called, node kept
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 26' 19
    $null = $global:T.DialogSeq.Add($null)
    $null = $global:T.DialogSeq.Add((& $mod { New-TcModalScanIncomplete -ProcessId 4242 -Reason 'timeout' -TimeoutSec 30 -Message 'mock' }))
    $res = Remove-TcTreeItem -Path 'TIRT^Task 26' -ConfirmName 'Task 26' -DryRun $false
    Check '321-delete-gate-incomplete-no-delete' ((-not $res.success) -and $res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.error.message -match "DeleteChild 'TIRT\^Task 26'" -and $global:T.Exports.Count -eq 1 -and $null -ne $res.data.exportPath -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 26') -and $null -eq $res.data.PSObject.Properties['writeCalled'] -and (Scans) -eq '30,30') "scans=$(Scans) $(Json $res)"
    # a dialog found by the longer scan: IDE_MODAL_DIALOG, not answered, nothing exported / deleted
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 27' 19
    $global:T.Dialog = @{ Title = 'TcXaeShell'; Text = 'Assertion Failed (mock)'; Kind = 'unknown'; ReloadTarget = $null; Hwnd = 4242; Buttons = @(@{ Id = 1; Name = 'OK' }) }
    $r1 = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's321-d.xti')
    $r2 = Remove-TcTreeItem -Path 'TIRT^Task 27' -ConfirmName 'Task 27' -DryRun $false
    Check '321-dialog-refused-not-answered' ($r1.error.code -eq 'IDE_MODAL_DIALOG' -and $r2.error.code -eq 'IDE_MODAL_DIALOG' -and $global:T.Answered.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.Mods.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 27')) "$(Json $r1) | $(Json $r2)"

    # --- #321 review (codex, 2026-11-22): B1 strict gates, B2 empty backup, M1 call deadline, m1 fractions,
    #     m3 dialog at the DeleteChild gate. Mock basis as the #321 block above; [inference] for the 0-byte export.
    function ScanCalls { @($global:T.ScanCalls) }
    $origDeadline = & $mod { if ($null -ne $script:TcTreeItemCallDeadlineSec) { $script:TcTreeItemCallDeadlineSec.Clone() } }
    # B1: the three #321 gates scan with -Strict; the other tree gates keep the old contract
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 31' 19
    $r1 = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r321-b1.xti')
    $r2 = Remove-TcTreeItem -Path 'TIRT^Task 31' -ConfirmName 'Task 31' -DryRun $false
    $strict = @(ScanCalls | ForEach-Object { $_.Strict }) -join ','
    Check 'r321-B1-export-and-both-delete-gates-strict' ($r1.success -and $r2.success -and $strict -eq 'True,True,True') "strict=$strict $(Json $r2)"
    $global:T.ScanCalls.Clear()
    $null = Set-TcTreeItemXml -Path 'TIRT^PlcTask' -Xml '<TreeItem><TaskDef><Priority>22</Priority></TaskDef></TreeItem>' -DryRun $false
    $null = & $mod { Get-TcTreeItemDialogResult -Operation 'x' }
    Check 'r321-B1-other-gates-not-strict' ((@(ScanCalls | ForEach-Object { $_.Strict }) -join ',') -eq 'False,False') (@(ScanCalls | ForEach-Object { $_.Strict }) -join ',')

    # B2: a 0-byte backup export is no backup: nothing deleted; -AllowNoExport is the one documented exception
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 32' 19
    $global:T.ExportMode = 'empty'
    $res = Remove-TcTreeItem -Path 'TIRT^Task 32' -ConfirmName 'Task 32' -DryRun $false
    Check 'r321-B2-empty-backup-no-delete' ((-not $res.success) -and $res.error.code -eq 'TREEITEM_BACKUP_FAILED' -and $res.data.reason -eq 'export-empty' -and $global:T.Nodes.ContainsKey('TIRT^Task 32') -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $null -eq $res.data.PSObject.Properties['writeCalled'] -and $null -eq $res.data.PSObject.Properties['exportPath']) (Json $res)
    $res = Remove-TcTreeItem -Path 'TIRT^Task 32' -ConfirmName 'Task 32' -DryRun $false -AllowNoExport
    $w = (@($res.data.warnings) -join ' ')
    Check 'r321-B2-empty-backup-with-AllowNoExport-deletes-with-warning' ($res.success -and $res.data.verified -and $w -match 'empty' -and $w -match 'AllowNoExport' -and $null -eq $res.data.PSObject.Properties['exportPath']) (Json $res)
    $f = Join-Path $work 'r321-b2.xti'
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath $f
    Check 'r321-B2-export-empty-file-refused' ((-not $res.success) -and $res.error.code -eq 'TREEITEM_EXPORT_FAILED' -and $res.data.reason -eq 'file-not-written' -and $res.data.exported -eq $false) (Json $res)
    $kinds = & $mod { param($d) @((Test-TcTreeItemExportFile -FilePath (Join-Path $d 'r321-none.xti')).Reason, (Test-TcTreeItemExportFile -FilePath (Join-Path $d 'r321-b2.xti')).Reason, (Test-TcTreeItemExportFile -FilePath (Join-Path $d 's321-a.xti')).Ok, (Test-TcTreeItemExportFile -FilePath (Join-Path $d 's321-a.xti')).Length) } $work
    Check 'r321-B2-one-shared-check' ($kinds[0] -eq 'missing' -and $kinds[1] -eq 'empty' -and $kinds[2] -eq $true -and $kinds[3] -gt 0) ($kinds -join ',')

    # M1: each gate gets the time left until the call deadline (prepare + scan within it); no time left -> no
    # scan, no COM call (MODAL_SCAN_INCOMPLETE reason no-budget); the deadline passing during the backup
    # ExportChild stops DeleteChild from starting
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 33' 19
    $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r321-m1a.xti')
    $c = @(ScanCalls)[0]
    Check 'r321-M1-default-deadline-prepare-60-scan-30' ($res.success -and $c.TimeoutSec -eq 30 -and $c.PrepareTimeoutSec -eq 60) (ScanCalls | ConvertTo-Json -Compress)
    try {
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 1; 'Remove-TcTreeItem' = 1 } }
        $global:T.ScanCalls.Clear(); $global:T.Exports.Clear()
        $r1 = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r321-m1b.xti')
        $r2 = Remove-TcTreeItem -Path 'TIRT^Task 33' -ConfirmName 'Task 33' -DryRun $false
        Check 'r321-M1-no-budget-nothing-scanned-or-called' ($r1.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $r1.data.modalScan.reason -eq 'no-budget' -and $r2.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $r2.data.modalScan.reason -eq 'no-budget' -and $global:T.ScanCalls.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 33') -and $r1.error.hint -match 'no-budget') "$(Json $r1) | $(Json $r2)"
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 3; 'Remove-TcTreeItem' = 3 } }
        $global:T.ExportSleepMs = 3500
        $global:T.ScanCalls.Clear()
        $r = Remove-TcTreeItem -Path 'TIRT^Task 33' -ConfirmName 'Task 33' -DryRun $false
        $gate1 = @(ScanCalls)[0]
        Check 'r321-M1-gate-fits-in-the-deadline' ($null -ne $gate1 -and ($gate1.TimeoutSec + $gate1.PrepareTimeoutSec) -le 3 -and @(ScanCalls).Count -eq 1) (ScanCalls | ConvertTo-Json -Compress)
        Check 'r321-M1-deadline-passed-during-backup-export-no-delete' ((-not $r.success) -and $r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $r.data.modalScan.reason -eq 'no-budget' -and $r.error.message -match "DeleteChild 'TIRT\^Task 33'" -and $null -ne $r.data.exportPath -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 33') -and $null -eq $r.data.PSObject.Properties['writeCalled']) (Json $r)
    }
    finally {
        & $mod { param($d) $script:TcTreeItemCallDeadlineSec = $d } $origDeadline
        $global:T.ExportSleepMs = 0
    }
    # M1: the module-internal prepare override is capped at 60 s like -PrepareTimeoutSec (it was unbounded)
    $caps = & $mod {
        $o = $script:TcUiaScanPrepareTimeoutSec
        try {
            $a = @()
            foreach ($v in $null, 600, 1) { $script:TcUiaScanPrepareTimeoutSec = $v; $a += Get-TcUiaPrepareCapSec -PrepareTimeoutSec 0 }
            $a += Get-TcUiaPrepareCapSec -PrepareTimeoutSec 5
            $a
        }
        finally { $script:TcUiaScanPrepareTimeoutSec = $o }
    }
    Check 'r321-M1-prepare-cap-at-most-60' (($caps -join ',') -eq '60,60,1,5') ($caps -join ',')

    # m1: the CLI refuses a fraction before it is rounded (0.9 used to bind as 1, 60.1 as 60); whole numbers pass
    foreach ($v in 0.9, 60.1, '0.9', 30.5, '60.4') {
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 35' 19
        $e1 = $null; $e2 = $null
        try { $null = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work "r321-m1-$v.xti") -ModalScanTimeoutSec $v } catch { $e1 = $_ }
        try { $null = Remove-TcTreeItem -Path 'TIRT^Task 35' -ConfirmName 'Task 35' -DryRun $false -ModalScanTimeoutSec $v } catch { $e2 = $_ }
        Check "r321-m1-fraction-refused-$v" ($null -ne $e1 -and $e1.FullyQualifiedErrorId -like 'ParameterArgumentValidationError*' -and $null -ne $e2 -and $e2.FullyQualifiedErrorId -like 'ParameterArgumentValidationError*' -and $global:T.ScanCalls.Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 35')) "$($e1.FullyQualifiedErrorId) | $($e2.FullyQualifiedErrorId)"
    }
    foreach ($pair in @(@(30.0, 30), @('45', 45), @(1, 1), @(60, 60))) {
        Reset-Mock
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work "r321-m1ok-$($pair[1]).xti") -ModalScanTimeoutSec $pair[0]
        Check "r321-m1-whole-number-$($pair[0])" ($res.success -and @(ScanCalls)[0].TimeoutSec -eq $pair[1]) (ScanCalls | ConvertTo-Json -Compress)
    }

    # m3: backup export done, then the DeleteChild gate finds a dialog: IDE_MODAL_DIALOG, backup kept, not answered
    Reset-Mock
    $null = Add-MockNode 'TIRT^Task 34' 19
    $null = $global:T.DialogSeq.Add($null)
    $null = $global:T.DialogSeq.Add(@{ Title = 'TcXaeShell'; Text = 'Assertion Failed (mock)'; Kind = 'unknown'; ReloadTarget = $null; Hwnd = 4242; Buttons = @(@{ Id = 1; Name = 'OK' }) })
    $res = Remove-TcTreeItem -Path 'TIRT^Task 34' -ConfirmName 'Task 34' -DryRun $false
    Check 'r321-m3-dialog-at-delete-gate-backup-kept' ((-not $res.success) -and $res.error.code -eq 'IDE_MODAL_DIALOG' -and $res.error.message -match "DeleteChild 'TIRT\^Task 34'" -and $global:T.Exports.Count -eq 1 -and $null -ne $res.data.exportPath -and (Test-Path -LiteralPath $res.data.exportPath) -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $global:T.Answered.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 34') -and $null -eq $res.data.PSObject.Properties['writeCalled']) (Json $res)

    # --- #321 review round 2 (codex r2): M1 no COM call starts after the call deadline (lookups, ProduceXml,
    #     ExportChild incl. busy retries, DeleteChild, the readback), N1 one file read for the Export result.
    #     Deadline 3 s (scaled); [inference] mock timings, the review reproduced the same orders with mocks.
    $origDeadline2 = & $mod { $script:TcTreeItemCallDeadlineSec.Clone() }
    $origDelay = & $mod { $script:TcComRetryDelayMs }
    try {
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 3; 'Remove-TcTreeItem' = 3 }; $script:TcComRetryDelayMs = 50 }
        # (a) slow parent lookup after the gate (review: ExportChild started at 3384 ms): the parent is looked up
        #     BEFORE the gate now, the gate then has no budget -> no ExportChild
        Reset-Mock
        $global:T.LookupSleep['TIRT'] = 3300
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r3-a.xti')
        Check 'r3-M1-slow-parent-lookup-no-export' ((-not $res.success) -and $global:T.Exports.Count -eq 0 -and $res.error.code -in 'MODAL_SCAN_INCOMPLETE', 'CALL_DEADLINE_EXCEEDED') (Json $res)
        # (b) ExportChild busy until after the deadline: the retry is not started
        Reset-Mock
        $global:T.ExportMode = 'busy-once-slow'
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r3-b.xti')
        Check 'r3-M1-busy-retry-not-started-after-deadline' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $global:T.Exports.Count -eq 1 -and $res.data.exported -eq $false -and $res.error.hint -match 'LookupTreeItem|Get-TcTreeItem') "exports=$($global:T.Exports.Count) $(Json $res)"
        # (c) DeleteChild gate passes, the deadline passes before DeleteChild: DeleteChild not started, backup kept
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 41' 19
        $null = $global:T.ScanSleepSeq.Add(0); $null = $global:T.ScanSleepSeq.Add(3300)
        $res = Remove-TcTreeItem -Path 'TIRT^Task 41' -ConfirmName 'Task 41' -DryRun $false
        Check 'r3-M1-deadline-between-gate-and-DeleteChild' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 41') -and $null -ne $res.data.exportPath -and $null -eq $res.data.PSObject.Properties['writeCalled']) (Json $res)
        # (d) DeleteChild returns after the deadline: no readback LookupTreeItem; unverified, backup info kept
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 42' 19
        $global:T.DeleteSleepMs = 3300
        $res = Remove-TcTreeItem -Path 'TIRT^Task 42' -ConfirmName 'Task 42' -DryRun $false
        $after = @($global:T.Lookups | Select-Object -Skip $global:T.LookupsAtDelete)
        Check 'r3-M1-no-readback-after-deadline-unverified' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $res.data.writeCalled -eq $true -and $res.data.verified -eq $false -and $res.data.verificationSkipped -eq $true -and $null -ne $res.data.exportPath -and $null -ne $res.data.backupPath -and $after.Count -eq 0 -and $res.error.message -match 'not verified') "after=$($after -join ';') $(Json $res)"
        # (e) a lookup runs past the deadline: the next COM call (parent lookup, ProduceXml backup) is not started
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 43' 19
        $global:T.LookupSleep['TIRT^Task 43'] = 3300
        $res = Remove-TcTreeItem -Path 'TIRT^Task 43' -ConfirmName 'Task 43' -DryRun $false
        Check 'r3-M1-no-COM-after-deadline-before-the-gates' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and @($global:T.Produce | Where-Object { $_ -like "*|True" }).Count -eq 0 -and $global:T.Exports.Count -eq 0 -and $global:T.ScanCalls.Count -eq 0 -and $global:T.Nodes.ContainsKey('TIRT^Task 43')) "produce=$($global:T.Produce.Count) $(Json $res)"
    }
    finally {
        & $mod { param($d, $r) $script:TcTreeItemCallDeadlineSec = $d; $script:TcComRetryDelayMs = $r } $origDeadline2 $origDelay
    }
    # Invoke-TcComRetry itself: a passed call deadline refuses the call before the script block runs; none set -> runs
    $ran = $false
    $err = & $mod { $prev = $script:TcComCallDeadline; try { $script:TcComCallDeadline = [DateTime]::UtcNow.AddSeconds(-1); Invoke-TcComRetry -OperationName 'x' -ScriptBlock { $global:RanCom = $true }; 'no-throw' } catch { $_.Exception.Message } finally { $script:TcComCallDeadline = $prev } }
    $global:RanCom = $false
    $ok = & $mod { Invoke-TcComRetry -OperationName 'x' -ScriptBlock { 42 } }
    Check 'r3-M1-Invoke-TcComRetry-refuses-after-deadline' ([string]$err -match '^CALL_DEADLINE_EXCEEDED' -and -not $global:RanCom -and $ok -eq 42 -and $null -eq (& $mod { $script:TcComCallDeadline })) "err=$err ok=$ok"
    $mapped = & $mod { (ConvertTo-TcAdsErrorCode -InputObject "CALL_DEADLINE_EXCEEDED: 'ExportChild x' not started (mock), original error: RPC_E_CALL_REJECTED 0x80010001").Code }
    Check 'r3-M1-code-maps-and-passes-through' ($mapped -eq 'CALL_DEADLINE_EXCEEDED' -and (& $mod { $script:TcTreeItemPassThroughCodes }) -contains 'CALL_DEADLINE_EXCEEDED') "mapped=$mapped"

    # N1 (review r2): the Export result uses the size the shared check read (one read), not a second Get-Item
    Reset-Mock
    $hold = & $mod { ${function:Test-TcTreeItemExportFile} }
    try {
        & $mod { function script:Test-TcTreeItemExportFile { [CmdletBinding()] param([string]$FilePath) @{ Ok = $true; Length = [long]77 } } }
        $res = Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 'r3-n1.xti')
        Check 'r3-N1-export-size-from-the-one-check' ($res.success -and $res.data.fileSize -eq 77) (Json $res)
    }
    finally { & $mod { param($f) Set-Item -Path function:script:Test-TcTreeItemExportFile -Value $f } $hold }

    # --- #325: a node name with ' not found' in it: the module's own errors quote 'LookupTreeItem <Path>' and were read
    #     as TREEITEM_NOT_FOUND -> DeleteChild reported success / verified for a node that is still there.
    #     [inference] the timing is a mock; 'Item ... not found' + 0x98510001 is measured (2026-10-28, 4026 VS2022).
    $nf = 'TIRT^Task not found'
    $origDeadline3 = & $mod { $script:TcTreeItemCallDeadlineSec.Clone() }
    $origDelay3 = & $mod { $script:TcComRetryDelayMs }
    try {
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 3; 'Remove-TcTreeItem' = 3 }; $script:TcComRetryDelayMs = 50 }
        Reset-Mock
        $null = Add-MockNode $nf 19
        $global:T.DeleteMode = 'noop'; $global:T.BusyReadbackMs = 3300
        $res = Remove-TcTreeItem -Path $nf -ConfirmName 'Task not found' -DryRun $false
        Check '325-delete-busy-readback-deadline-no-false-success' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $res.data.writeCalled -eq $true -and $res.data.verified -eq $false -and $res.data.verificationSkipped -eq $true -and $global:T.Nodes.ContainsKey($nf)) (Json $res)
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 145; 'Remove-TcTreeItem' = 265 }; $script:TcComRetryDelayMs = 0 }
        # IDE_BUSY (5 attempts rejected) while the node exists: never 'not found'
        Reset-Mock
        $null = Add-MockNode $nf 19
        $global:T.LookupThrows = [System.Runtime.InteropServices.COMException]::new('Call was rejected by callee. (RPC_E_CALL_REJECTED 0x80010001)', -2147418111)
        $r1 = Get-TcTreeItem -Path $nf
        $thrown = & $mod { param($s, $p) try { $null = Find-TcTreeItemNoThrow -SysManager $s -Path $p; 'returned' } catch { $_.Exception.Message } } $global:T.Sm $nf
        Check '325-busy-lookup-is-IDE_BUSY' ((-not $r1.success) -and $r1.error.code -eq 'IDE_BUSY' -and [string]$thrown -like 'IDE_BUSY:*') "$thrown | $(Json $r1)"
    }
    finally {
        & $mod { param($d, $r) $script:TcTreeItemCallDeadlineSec = $d; $script:TcComRetryDelayMs = $r } $origDeadline3 $origDelay3
    }
    # the same name, really missing: still TREEITEM_NOT_FOUND / a verified deletion; also a name that holds a module code
    Reset-Mock
    foreach ($p in $nf, 'TIRT^IDE_BUSY: x') {
        $res = Get-TcTreeItem -Path $p
        $none = & $mod { param($s, $q) $null -eq (Find-TcTreeItemNoThrow -SysManager $s -Path $q) } $global:T.Sm $p
        Check "325-really-missing-$p" ((-not $res.success) -and $res.error.code -eq 'TREEITEM_NOT_FOUND' -and $res.data.nearestPath -eq 'TIRT' -and $none) (Json $res)
    }
    $null = Add-MockNode $nf 19
    $res = Remove-TcTreeItem -Path $nf -ConfirmName 'Task not found' -DryRun $false
    Check '325-really-deleted-verified' ($res.success -and $res.data.verified -eq $true -and -not $global:T.Nodes.ContainsKey($nf)) (Json $res)

    # --- #327: ExportChild / DeleteChild call deadline and MODAL_SCAN_INCOMPLETE hint. [inference] mock timings.
    function New-Scan([string]$Reason, [int]$ScanPid = 4242, [string]$Msg = 'mock') { & $mod { param($r, $p, $m) New-TcModalScanIncomplete -ProcessId $p -Reason $r -TimeoutSec 30 -Message $m } $Reason $ScanPid $Msg }
    $origDeadline4 = & $mod { $script:TcTreeItemCallDeadlineSec.Clone() }
    $origDelay4 = & $mod { $script:TcComRetryDelayMs }
    $fbx = 'TIPC^P^P Project^POUs^FB_X'
    try {
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 3; 'Remove-TcTreeItem' = 3 }; $script:TcComRetryDelayMs = 50 }
        # 1. DeleteChild rejected as busy, the deadline passes before the retry: writeCalled, verified, verificationSkipped
        #    and BUILD_REQUIRED say the same thing
        Reset-Mock
        $null = Add-MockNode $fbx 604
        $global:T.DeleteMode = 'busy'; $global:T.DeleteSleepMs = 3300
        $res = Remove-TcTreeItem -Path $fbx -ConfirmName 'FB_X' -DryRun $false
        $d = $res.data
        Check '327-1-busy-delete-deadline-contract' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and @($global:T.Mods | Where-Object { $_ -like 'DeleteChild*' }).Count -eq 1 -and $d.writeCalled -eq $true -and $d.verified -eq $false -and $d.verificationSkipped -eq $true -and $d.buildRequired -match 'Remove-TcTreeItem' -and $null -ne $d.exportPath -and $global:T.Nodes.ContainsKey($fbx)) (Json $res)
        # 2. slow Get-TcSysManager (2 s) + slow first lookup (2.5 s): the deadline counts from the start of the cmdlet,
        #    nothing that goes through Invoke-TcComRetry starts after it
        foreach ($what in 'Export', 'Remove') {
            Reset-Mock
            $global:T.SmSleepMs = 2000; $global:T.LookupSleep['TIRT^PlcTask'] = 2500
            $global:T.Watch = [System.Diagnostics.Stopwatch]::StartNew()
            $res = if ($what -eq 'Export') { Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's327-2.xti') } else { Remove-TcTreeItem -Path 'TIRT^PlcTask' -ConfirmName 'PlcTask' -DryRun $false }
            $late = @($global:T.ComStarts | Where-Object { $_.Ms -gt 3000 })
            $left = & $mod { $null -eq $script:TcComCallDeadline }
            Check "327-2-no-com-after-deadline-$what" ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $late.Count -eq 0 -and $global:T.ComStarts.Count -eq 1 -and $left) "starts=$(($global:T.ComStarts | ForEach-Object { "$($_.Op)@$($_.Ms)" }) -join '; ') $(Json $res)"
        }
        # 3. the second scan only got what was left of the call deadline: the hint does not say 'raise ModalScanTimeoutSec'
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 5; 'Remove-TcTreeItem' = 5 } }
        foreach ($v in 30, 60) {
            Reset-Mock
            $null = Add-MockNode 'TIRT^Task 51' 19
            $global:T.ExportSleepMs = 1500
            $null = $global:T.DialogSeq.Add($null); $null = $global:T.DialogSeq.Add((New-Scan 'timeout'))
            $res = Remove-TcTreeItem -Path 'TIRT^Task 51' -ConfirmName 'Task 51' -DryRun $false -ModalScanTimeoutSec $v
            $h = [string]$res.error.hint
            Check "327-3-cut-scan-hint-$v" ($res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.data.modalScan.reason -eq 'timeout' -and $res.data.modalScan.timeoutSec -eq 1 -and $h -notmatch '-ModalScanTimeoutSec \d' -and $h.Contains('Remove-TcTreeItem') -and $h -match "\b1 s" -and $h -match "\b$v s" -and $h -notmatch '<cmd>|<sec>|<cut>') "timeoutSec=$($res.data.modalScan.timeoutSec) $h"
        }
    }
    finally {
        & $mod { param($d, $r) $script:TcTreeItemCallDeadlineSec = $d; $script:TcComRetryDelayMs = $r } $origDeadline4 $origDelay4
    }
    # --- #327 review: DeleteChild was called and its outcome is not known -> verified false, verificationSkipped true,
    #     BUILD_REQUIRED below TIPC, the error code as it is, and a hint that does not say 'rerun' first
    $gone = Start-Process -FilePath "$env:SystemRoot\System32\cmd.exe" -ArgumentList '/c exit' -PassThru -WindowStyle Hidden; $gone.WaitForExit(); $gonePid = $gone.Id
    $origDelay5 = & $mod { $script:TcComRetryDelayMs }
    function Test-Unconfirmed($Res, [string]$Code) {
        $x = $Res.data; $hh = [string]$Res.error.hint
        (-not $Res.success) -and $Res.error.code -eq $Code -and $x.writeCalled -eq $true -and $x.verified -eq $false -and $x.verificationSkipped -eq $true -and
            $x.buildRequired -match 'Remove-TcTreeItem' -and $null -ne $x.exportPath -and $hh.Contains('data.verified = false') -and $hh.Contains("Get-TcTreeItem -Path '$fbx'") -and $hh.Contains('TREEITEM_NOT_FOUND') -and
            [string]$Res.error.message -match 'not verified' -and [string]$Res.error.message -notmatch 'not attempted'
    }
    try {
        & $mod { $script:TcComRetryDelayMs = 0 }
        # (name, Readback, ReadbackPaths, DeleteMode, IDE pid, expected code)
        foreach ($case in @(
                @('readback-busy', 'busy', @(), 'ok', 0, 'IDE_BUSY'),
                @('readback-ide-crashed', 'rpc', @(), 'ok', $gonePid, 'IDE_CRASHED'),
                @('readback-rpc-ide-alive', 'rpc', @(), 'ok', $PID, 'TREEITEM_VERIFY_FAILED'),
                @('readback-all-notfound', 'notfound', @(), 'noop', 0, 'TREEITEM_VERIFY_FAILED'),
                @('readback-all-null', 'null', @(), 'noop', 0, 'TREEITEM_VERIFY_FAILED'),
                @('parent-lookup-busy', 'busy', @('TIPC^P^P Project^POUs'), 'ok', 0, 'IDE_BUSY'),
                @('parent-lookup-rpc', 'rpc', @('TIPC^P^P Project^POUs'), 'ok', $PID, 'TREEITEM_VERIFY_FAILED'),
                @('delete-rpc-ide-alive', '', @(), 'rpc', $PID, 'TREEITEM_DELETE_FAILED'),
                @('delete-rpc-ide-crashed', '', @(), 'rpc', $gonePid, 'IDE_CRASHED'),
                @('delete-unspecified-error', '', @(), 'efail', 0, 'TREEITEM_DELETE_FAILED'),
                @('delete-busy-retries-used-up', '', @(), 'busy', 0, 'IDE_BUSY'))) {
            Reset-Mock
            $null = Add-MockNode $fbx 604
            $global:T.Readback = $case[1]; $global:T.ReadbackPaths = $case[2]; $global:T.DeleteMode = $case[3]
            & $mod { param($p) $script:TcIdeProcessId = $(if ($p -gt 0) { $p } else { $null }) } $case[4]
            $res = Remove-TcTreeItem -Path $fbx -ConfirmName 'FB_X' -DryRun $false
            & $mod { $script:TcIdeProcessId = $null }
            Check "327r-unconfirmed-$($case[0])" (Test-Unconfirmed $res $case[5]) "$($res.error.code) | $($res.error.message) | v=$($res.data.verified) vs=$($res.data.verificationSkipped) br=$($res.data.buildRequired) | $($res.error.hint)"
        }
        # a dialog seen while DeleteChild ran: the call was made, the message must not say 'not attempted'
        Reset-Mock
        $null = Add-MockNode $fbx 604
        $global:T.DeleteMode = 'dialog'
        $res = Remove-TcTreeItem -Path $fbx -ConfirmName 'FB_X' -DryRun $false
        & $mod { $script:TcLastModalDialog = $null }
        Check '327r-unconfirmed-delete-dialog' ((Test-Unconfirmed $res 'IDE_MODAL_DIALOG') -and $res.data.dialog.title -eq 'TcXaeShell') (Json $res)
        # outside TIPC: the same fields, no BUILD_REQUIRED
        Reset-Mock
        $null = Add-MockNode 'TIRT^Task 61' 19
        $global:T.Readback = 'busy'
        $res = Remove-TcTreeItem -Path 'TIRT^Task 61' -ConfirmName 'Task 61' -DryRun $false
        Check '327r-unconfirmed-outside-tipc' ($res.error.code -eq 'IDE_BUSY' -and $res.data.verified -eq $false -and $res.data.verificationSkipped -eq $true -and $null -eq $res.data.PSObject.Properties['buildRequired']) (Json $res)
        # XAE refused it (TE1000 5.2.1.3 p.58: E_NOTIMPL, E_ACCESSDENIED; the logged-in text): the node is still there,
        # nothing changed -> no BUILD_REQUIRED, not 'unconfirmed'
        foreach ($case in @(@('notimpl', 'TREEITEM_DELETE_FAILED'), @('throw', 'TREEITEM_DELETE_FAILED'), @('loggedin', 'PLC_LOGGED_IN'))) {
            Reset-Mock
            $null = Add-MockNode $fbx 604
            $global:T.DeleteMode = $case[0]
            $res = Remove-TcTreeItem -Path $fbx -ConfirmName 'FB_X' -DryRun $false
            Check "327r-refused-$($case[0])" ((-not $res.success) -and $res.error.code -eq $case[1] -and $null -eq $res.data.PSObject.Properties['buildRequired'] -and $null -eq $res.data.PSObject.Properties['verificationSkipped'] -and $global:T.Nodes.ContainsKey($fbx)) (Json $res)
        }
        # a normal deletion stays verified, whatever the parent is (top-level node, PLC node, folder, project, device, nested)
        foreach ($p in 'TIRT^Task 62', 'TIPC^P2', 'TIPC^P^P Project^F', 'TIPC^P^P Project^POUs^FB_X', 'TIPC^P^P Project^POUs^MAIN^M1', 'TIID^Device 1 (EtherCAT)', 'TIID^Device 2 (EtherCAT)^Term 1 (EK1100)^Term 2 (EL1004)', 'TINC^NC-Task 1 SAF', 'TINC^NC-Task 2 SAF^Axes^Axis 1', 'TIRC^TcCOM Objects^Obj (Type)') {
            Reset-Mock
            $parts = $p -split '\^'
            for ($i = 0; $i -lt $parts.Count; $i++) { $q = ($parts[0..$i]) -join '^'; if (-not $global:T.Nodes.ContainsKey($q)) { $null = Add-MockNode $q 1 } }
            $res = Remove-TcTreeItem -Path $p -ConfirmName $parts[-1] -DryRun $false
            $last = [string]$global:T.Lookups[$global:T.Lookups.Count - 1]
            Check "327r-normal-delete-verified-$p" ($res.success -and $res.data.verified -eq $true -and $null -eq $res.data.PSObject.Properties['verificationSkipped'] -and $last -eq (($parts[0..($parts.Count - 2)]) -join '^')) "last=$last $(Json $res)"
        }
    }
    finally { & $mod { param($r) $script:TcComRetryDelayMs = $r; $script:TcIdeProcessId = $null } $origDelay5 }
    # the parent lookup of the readback is under the same call deadline; so is the project scan of Get-TcSysManager
    try {
        & $mod { $script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 3; 'Remove-TcTreeItem' = 3 }; $script:TcComRetryDelayMs = 50 }
        Reset-Mock
        $null = Add-MockNode $fbx 604
        $global:T.DeleteMode = 'ok'; $global:T.SlowReadbackMs = 3300
        $res = Remove-TcTreeItem -Path $fbx -ConfirmName 'FB_X' -DryRun $false
        $after = @($global:T.Lookups | Select-Object -Skip $global:T.LookupsAtDelete)
        Check '327r-parent-lookup-not-started-after-deadline' ((-not $res.success) -and $res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $res.data.verified -eq $false -and $res.data.verificationSkipped -eq $true -and $res.data.buildRequired -match 'Remove-TcTreeItem' -and ($after -join ';') -eq $fbx) "after=$($after -join ';') $(Json $res)"
        foreach ($what in 'Export', 'Remove') {
            Reset-Mock
            $global:T.SmBusy = $true; $global:T.SmSleepMs = 3300
            $res = if ($what -eq 'Export') { Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's327r.xti') } else { Remove-TcTreeItem -Path 'TIRT^PlcTask' -ConfirmName 'PlcTask' -DryRun $false }
            & $mod { $script:TcLastSysManagerError = $null }
            Check "327r-sysmanager-scan-under-deadline-$what" ($res.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and $global:T.SmAttempts -eq 1 -and $global:T.Lookups.Count -eq 0) "attempts=$($global:T.SmAttempts) $(Json $res)"
        }
    }
    finally { & $mod { param($d, $r) $script:TcTreeItemCallDeadlineSec = $d; $script:TcComRetryDelayMs = $r } $origDeadline4 $origDelay5 }
    # the deadline clock does not follow the system time: with the clock 1 h ahead of UtcNow (= the system time was set
    # back 1 h after the module was loaded) the deadline still passes, in every function that sets or reads it
    $ck = & $mod {
        $base = $script:TcComClockBase; $prev = $script:TcComCallDeadline
        try {
            $script:TcComClockBase = $base.AddHours(1)
            $script:TcComCallDeadline = $null
            $o = @{ Ahead = ((Get-TcComClockUtc) - [DateTime]::UtcNow).TotalSeconds }
            $null = Set-TcComCallDeadline -Command 'Remove-TcTreeItem' -Watch ([System.Diagnostics.Stopwatch]::StartNew())
            $o.SetAhead = ($script:TcComCallDeadline - [DateTime]::UtcNow).TotalSeconds - $script:TcTreeItemCallDeadlineSec['Remove-TcTreeItem']
            $o.PassedEarly = Test-TcComCallDeadlinePassed
            $script:TcComCallDeadline = (Get-TcComClockUtc).AddSeconds(-1)
            $o.Passed = Test-TcComCallDeadlinePassed
            $o.Retry = try { Invoke-TcComRetry -OperationName 'x' -ScriptBlock { 'ran' } } catch { $_.Exception.Message }
            $o
        }
        finally { $script:TcComClockBase = $base; $script:TcComCallDeadline = $prev }
    }
    Check '327r-deadline-clock-ignores-system-time' ([Math]::Abs($ck.Ahead - 3600) -lt 60 -and [Math]::Abs($ck.SetAhead - 3600) -lt 60 -and $ck.PassedEarly -eq $false -and $ck.Passed -eq $true -and [string]$ck.Retry -like 'CALL_DEADLINE_EXCEEDED:*') ($ck | ConvertTo-Json -Compress)

    # 2b. Get-TcSysManager itself hits the deadline (it returns $null and keeps the message): not NO_PROJECT
    $r = & $mod {
        $old = $script:TcLastSysManagerError
        try { $script:TcLastSysManagerError = "CALL_DEADLINE_EXCEEDED: 'Scan solution projects' not started (attempt 3) - the call deadline passed, previous attempt: RPC_E_CALL_REJECTED"; New-TcNoSysManagerResult }
        finally { $script:TcLastSysManagerError = $old }
    }
    Check '327-2-sysmanager-scan-hits-deadline' ($r.error.code -eq 'CALL_DEADLINE_EXCEEDED' -and -not [string]::IsNullOrWhiteSpace($r.error.hint)) (Json $r)
    # 4. reason error: a stop condition, and Get-TcIdeModalDialog (not strict) does not clear it; pid unknown -> Connect-TcIde
    $stop = & $mod { $script:TcHintFragments['MODAL_SCAN_INCOMPLETE_TREEITEM_ERROR'] }
    foreach ($case in @(@('pid-known', 4242), @('pid-unknown', 0))) {
        foreach ($cmd in 'Export-TcTreeItem', 'Remove-TcTreeItem') {
            Reset-Mock
            $global:T.Dialog = New-Scan 'error' $case[1] 'window 0x1 could not be read'
            $res = if ($cmd -eq 'Export-TcTreeItem') { Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath (Join-Path $work 's327-4.xti') -ModalScanTimeoutSec 60 } else { Remove-TcTreeItem -Path 'TIRT^PlcTask' -ConfirmName 'PlcTask' -DryRun $false }
            $h = [string]$res.error.hint
            Check "327-4-error-hint-$($case[0])-$cmd" ($res.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $res.data.modalScan.reason -eq 'error' -and -not [string]::IsNullOrEmpty($stop) -and $h.Contains($stop.Replace('<cmd>', $cmd)) -and $h.Contains('data.modalScan.message') -and $h.Contains('Connect-TcIde') -eq ($case[1] -eq 0) -and $h -notmatch '-ModalScanTimeoutSec \d') $h
        }
    }
    # n4: every text that names the call deadline has the value of $script:TcTreeItemCallDeadlineSec
    $root = Join-Path $PSScriptRoot '..\..'
    $de = [int]$origDeadline4['Export-TcTreeItem']; $dr = [int]$origDeadline4['Remove-TcTreeItem']
    $hintDl = [string](& $mod { Get-TcErrorHint -Code 'CALL_DEADLINE_EXCEEDED' })
    Check '327-n4-hint-deadlines' ($hintDl.Contains("Export-TcTreeItem $de s") -and $hintDl.Contains("Remove-TcTreeItem $dr s")) $hintDl
    foreach ($pair in @(@('Export-TcTreeItem', $de), @('Remove-TcTreeItem', $dr))) {
        $help = (Get-Help $pair[0] -Full | Out-String -Width 4000) -replace '\s+', ' '
        $nums = @([regex]::Matches($help, 'call deadline of (\d+) s') | ForEach-Object { [int]$_.Groups[1].Value })
        Check "327-n4-help-deadline-$($pair[0])" ($nums.Count -ge 2 -and @($nums | Where-Object { $_ -ne $pair[1] }).Count -eq 0) ($nums -join ',')
    }
    $texts = @(
        @('docs\troubleshooting.md', "``Export-TcTreeItem`` $de s"), @('docs\troubleshooting.md', "``Remove-TcTreeItem`` $dr s"),
        @('docs\troubleshooting.md', "Export $de s"), @('docs\troubleshooting.md', "Remove $dr s"), @('docs\troubleshooting.md', "$de / $dr s"),
        @('docs\known-limitations.md', "$de / $dr s"), @('adapters\claude-code\SKILL.md', "$de s"), @('adapters\claude-code\SKILL.md', "$dr s"),
        @('mcp-server\tools.json', "$de s call deadline"), @('mcp-server\tools.json', "$dr s call"))
    foreach ($x in $texts) {
        $c = [System.IO.File]::ReadAllText((Join-Path $root $x[0]), [System.Text.Encoding]::UTF8)
        Check "327-n4-text-$($x[0])-$($x[1])" ($c.Contains($x[1])) ''
    }

    # --- 2.7 hint table and tools.json ---
    $codes = 'TREEITEM_NOT_FOUND', 'TREEITEM_PATH_INVALID', 'TREEITEM_READ_FAILED', 'TREEITEM_ALREADY_EXISTS', 'TREEITEM_CREATE_FAILED', 'TREEITEM_VERIFY_FAILED',
        'TREEITEM_DELETE_NAME_MISMATCH', 'TREEITEM_DELETE_FAILED', 'TREEITEM_INVALID_VALUE', 'TREEITEM_BACKUP_FAILED', 'TREEITEM_EXPORT_FAILED', 'TREEITEM_IMPORT_FAILED', 'XML_MERGE_FAILED'
    $missingHints = @(& $mod { param($c) $c | Where-Object { [string]::IsNullOrWhiteSpace((Get-TcErrorHint -Code $_)) } } $codes)
    Check 'hints-present' ($missingHints.Count -eq 0) ($missingHints -join ', ')
    $tools = (Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\mcp-server\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json).tools
    $want = @{ LookupTreeItem = 'ro'; ProduceXml = 'ro'; CreateChild = 'destructive'; ConsumeXml = 'destructive'; DeleteChild = 'destructive'; ImportChild = 'destructive'; ExportChild = 'plain' }
    foreach ($k in $want.Keys) {
        $t = @($tools | Where-Object { $_.name -eq $k })
        $ok = $t.Count -eq 1
        if ($ok) {
            switch ($want[$k]) {
                'ro' { $ok = ($t[0].annotations.readOnlyHint -eq $true) }
                'destructive' { $ok = ($t[0].annotations.destructiveHint -eq $true -and $t[0].inputSchema.properties.DryRun.default -eq $true) }
                'plain' { $ok = ($t[0].annotations.readOnlyHint -eq $false -and $t[0].annotations.destructiveHint -eq $false) }
            }
        }
        Check "tools-json-$k" $ok ($t | ConvertTo-Json -Depth 3 -Compress)
    }
    $del = @($tools | Where-Object { $_.name -eq 'DeleteChild' })[0]
    # #321: ModalScanTimeoutSec in the MCP schema; the node-side timeout covers the worst case at the
    # schema maximum: per gate the prepare cap (60 s) + the scan, plus 60 s for lookups / backup / COM calls
    $exp = @($tools | Where-Object { $_.name -eq 'ExportChild' })[0]
    $prepCap = 60
    foreach ($pair in @(@($exp, 1), @($del, 2))) {
        $t = $pair[0]; $gates = $pair[1]
        $ms = $t.inputSchema.properties.ModalScanTimeoutSec
        $ok = ($null -ne $ms -and $ms.type -eq 'integer' -and $ms.minimum -eq 1 -and $ms.maximum -eq 60 -and $ms.default -eq 30 -and @($t.inputSchema.required) -notcontains 'ModalScanTimeoutSec')
        Check "321-tools-json-$($t.name)-schema" $ok ($ms | ConvertTo-Json -Compress)
        # #321 review M1: the module stops starting gates / COM calls at its call deadline; the node-side
        # timeout is that deadline + 35 s (30 s for the last COM call and readback, 5 s bridge / runspace overhead),
        # and the deadline holds every gate at the schema maximum
        $cmdName = if ($t.name -eq 'ExportChild') { 'Export-TcTreeItem' } else { 'Remove-TcTreeItem' }
        $dl = & $mod { param($c) $script:TcTreeItemCallDeadlineSec[$c] } $cmdName
        $reserve = & $mod { $script:TcTreeItemAfterDeadlineSec }
        Check "321-tools-json-$($t.name)-timeout-is-deadline-plus-reserve" ($null -ne $dl -and $reserve -eq 35 -and [int]$t.timeoutMs -eq ([int]$dl + [int]$reserve) * 1000) "timeoutMs=$($t.timeoutMs) deadline=$dl reserve=$reserve"
        Check "321-tools-json-$($t.name)-deadline-holds-full-gates" ([int]$dl -ge $gates * ($prepCap + [int]$ms.maximum)) "deadline=$dl gates=$gates"
    }
    Check '321-tools-json-descriptions' ($exp.description -match 'MODAL_SCAN_INCOMPLETE' -and $exp.description -match 'ModalScanTimeoutSec' -and $del.description -match 'MODAL_SCAN_INCOMPLETE' -and $del.description -match 'ModalScanTimeoutSec') ''
    # the 60 s prepare cap used above is the one of Find-TcIdeModalDialog (no module override set; capped at 60, #321 review M1)
    $prepDefault = & $mod { $script:TcUiaScanPrepareTimeoutSec }
    $prepCapNow = & $mod { Get-TcUiaPrepareCapSec }
    Check '321-prepare-cap-is-60' ($null -eq $prepDefault -and $prepCapNow -eq 60) "TcUiaScanPrepareTimeoutSec=$prepDefault cap=$prepCapNow"
    Check 'tools-json-deletechild-confirmname-required' (@($del.inputSchema.required) -contains 'ConfirmName' -and @($del.inputSchema.required) -contains 'Path') (@($del.inputSchema.required) -join ',')
}
catch {
    Check 'unexpected-exception' $false "$($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $env:TCAUTO_STATE_DIR -Recurse -Force -ErrorAction SilentlyContinue
}

"failed: $fail"
exit $fail
