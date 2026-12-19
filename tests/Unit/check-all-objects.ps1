# Unit: task 3.7 (complete-automation-interface phase 2): Test-TcPlcProject (MCP CheckAllObjects) and
# the Error List summary it shares with Build-TcProject (Get-TcErrorListSummary).
# No IDE / runtime: a mock '<Plc> Project' node whose CheckAllObjects() returns what XAE returned in the
# probe (verification/phase2-probe.md 3.7: True, or False without an exception), and a mocked
# Get-TcBuildErrors that returns Error List rows.
#   powershell.exe -NoProfile -File tests/Unit/check-all-objects.ps1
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

$PrjPath = 'TIPC^plc^plc Project'
$global:C = @{}
function New-Row($code, $desc, $file, $line) {
    [PSCustomObject]@{ severity = 'Error'; code = $code; description = $desc; project = 'plc'; file = $file; line = $line; column = 0 }
}
# rows as the probe saw them (phase2-probe.md 3.7)
$rowSyntax = { New-Row 'C0007' "Expression expected instead of ';'" 'FB_P2Probe.TcPOU@M_Two (Impl)' 1 }
$rowTask = { New-Row 'C0046' "Identifier 'NoSuchProg' not defined" 'PlcTask.TcTTO' 0 }
$rowStale = { New-Row '' "'TwinCAT Measurement' (Scope): Error creating Archive" '' $null }
$rowLib = { New-Row '' "Library 'Tc3_Foo' 1.0.0.0 has not been installed" 'plc.Library Manager' 0 }
# a compiler code without a file: category other, but not stale (it has a code)
$rowCodeNoFile = { New-Row 'C0077' 'Unknown type: FB_Gone' '' $null }
$warnRow = [PSCustomObject]@{ severity = 'Warning'; code = 'C0373'; description = 'unused variable'; project = 'plc'; file = 'MAIN.TcPOU'; line = 3; column = 0 }

function Reset-Mock {
    $global:C.Mode = 'true'; $global:C.Dialog = $null; $global:C.Calls = 0; $global:C.ElCalls = [System.Collections.ArrayList]::new()
    $global:C.Rows = @(); $global:C.Warnings = @($warnRow); $global:C.ElFails = $false; $global:C.ElResult = $null
    $global:C.NoMethod = $false; $global:C.PlcList = $null; $global:C.PlcListThrows = $null
    $global:C.ChildCalls = 0; $global:C.ChildHook = $null; $global:C.Lookups = [System.Collections.ArrayList]::new()
    # what the walk over the project tree sees: POUs (folder) > FB_Ok > M_One; PlcTask
    $fb = New-Node 'FB_Ok' 604 @((New-Node 'M_One' 609))
    Set-Tree @((New-Node 'POUs' 601 @($fb)), (New-Node 'PlcTask' 654))
}
# a tree item as the walk reads it: ItemType, ChildCount, Child(i) (1-based); PathName only for what it reports
function New-Node([string]$Name, $Type, [object[]]$Kids = @()) {
    $n = [PSCustomObject]@{ Name = $Name; PathName = ''; ItemType = $Type; ChildCount = @($Kids).Count; Kids = @($Kids) }
    $n | Add-Member ScriptMethod Child { param($i) $global:C.ChildCalls++; if ($null -ne $global:C.ChildHook) { $h = & $global:C.ChildHook $this $i; if ($h -eq 'null') { return $null } }; return , $this.Kids[$i - 1] }
    $n
}
function Set-NodePath($Node, [string]$Path) { $Node.PathName = $Path; foreach ($k in @($Node.Kids)) { Set-NodePath $k "$Path^$($k.Name)" } }
function Set-Tree([object[]]$Kids) {
    $global:C.Prj.Kids = @($Kids); $global:C.Prj.ChildCount = @($Kids).Count; $global:C.Prj.ItemType = 600
    foreach ($k in @($Kids)) { Set-NodePath $k "$PrjPath^$($k.Name)" }
}
function New-PrjNode {
    $n = New-Node 'plc Project' 600
    $n.PathName = $PrjPath
    $n | Add-Member ScriptMethod CheckAllObjects {
        $global:C.Calls++
        switch ($global:C.Mode) {
            'true' { return $true }
            'false' { return $false }
            'throw' { throw [System.Runtime.InteropServices.COMException]::new('Error_CheckAllObjectsFailed', -2147467259) }
        }
    }
    $n
}
$global:C.Prj = New-PrjNode
$global:C.PrjNoMethod = [PSCustomObject]@{ Name = 'plc Project'; PathName = $PrjPath; ItemType = 600 }
$sm = New-Object PSObject
$sm | Add-Member ScriptMethod LookupTreeItem {
    param($p)
    $null = $global:C.Lookups.Add([string]$p)
    if ($p -ne 'TIPC^plc^plc Project') { throw [System.Runtime.InteropServices.COMException]::new("Item '$p' not found", [int]0x98510001) }
    if ($global:C.NoMethod) { return , $global:C.PrjNoMethod }
    Write-Output -NoEnumerate $global:C.Prj
}
$global:C.Sm = $sm

& $mod {
    $script:TcIdeProcessId = $null; $script:TcIdeConnected = $true; $script:TcSolutionPath = 'C:\mock\Check.sln'
    function script:Assert-TcConnection { }
    function script:Get-TcSysManager { [CmdletBinding()] param([switch]$Refresh) , $global:C.Sm }
    function script:Find-TcIdeModalDialog { [CmdletBinding()] param([int]$ProcessId = 0, [int]$TimeoutSec = 5, [int]$PrepareTimeoutSec = 0) $global:C.Dialog }
    function script:Get-TcPlcProjectList { [CmdletBinding()] param($SysManager) if ($null -ne $global:C.PlcListThrows -and $global:C.Calls -gt 0) { throw $global:C.PlcListThrows }; if ($null -ne $global:C.PlcList) { return @($global:C.PlcList) }; @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = 'TIPC^plc^plc Project'; adsPort = 851 }) }
    function script:Resolve-TcPlcProjectPath { [CmdletBinding()] param($SysManager, [switch]$RequireSingle) 'TIPC^plc^plc Project' }
    $script:RealGetTcBuildErrors = ${function:Get-TcBuildErrors}   # the COM cases below put the real one back
    function script:Get-TcBuildErrors {
        [CmdletBinding()] param([int]$TimeoutSec = 30, [switch]$IncludeWarnings, [switch]$IncludeMessages, [switch]$ExpectErrors, [switch]$ZeroErrorsKnown, [string]$BuildPaneText, [switch]$RequireBuildSummary, [ValidateSet("Auto", "UIA")][string]$Source)
        $null = $global:C.ElCalls.Add("$TimeoutSec|$IncludeWarnings")
        if ($null -ne $global:C.ElResult) { return (& $global:C.ElResult) }
        if ($global:C.ElFails) { return [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'ERRORLIST_UNAVAILABLE'; message = 'Error List window not found (mock)' } } }
        # fresh objects each read (Get-TcErrorListSummary adds 'category' to them)
        $errs = @($global:C.Rows | ForEach-Object { & $_ })
        [PSCustomObject]@{ success = $true; data = [PSCustomObject]@{ counts = [PSCustomObject]@{ errors = $errs.Count; warnings = @($global:C.Warnings).Count; messages = 0 }; errors = $errs; warnings = @($global:C.Warnings) } }
    }
}
function Get-BuildRequiredReason { & $mod { $e = Get-TcBuildRequired; if ($null -eq $e) { return $null }; [string]$e.reason } }
function Reset-BuildRequired { & $mod { $null = Clear-TcBuildRequired } }

try {
    # ===== True: success, errorItems empty, warnings returned, Error List still read
    Reset-Mock; Reset-BuildRequired
    $r = Test-TcPlcProject
    Check 'True -> success, passed true' ($r.success -and $r.data.passed -eq $true -and $global:C.Calls -eq 1) (J $r)
    Check 'True -> errorItems is an empty array' ($null -ne $r.data.PSObject.Properties['errorItems'] -and @($r.data.errorItems).Count -eq 0 -and @($r.data.codeErrors).Count -eq 0) (J $r.data)
    Check 'True -> Error List read anyway (full budget, 75 s, #107 / #345), warnings returned' ($global:C.ElCalls.Count -eq 1 -and $global:C.ElCalls[0] -eq '75|True' -and @($r.data.warningItems).Count -eq 1 -and $r.data.warnings -eq 1 -and @($r.data.codeWarnings).Count -eq 1) "$($global:C.ElCalls -join ';') $(J $r.data.warningItems)"
    Check 'True -> plcProjectPath, checkSec' ($r.data.plcProjectPath -eq $PrjPath -and $null -ne $r.data.checkSec) (J $r.data)

    Reset-Mock; $global:C.Rows = @($rowStale)
    $r = Test-TcPlcProject
    Check 'True with a leftover row -> success, row in staleErrorItems + warning' ($r.success -and @($r.data.errorItems).Count -eq 0 -and @($r.data.staleErrorItems).Count -eq 1 -and @($r.data.warningTexts).Count -eq 1) (J $r.data)

    # ===== #275: XAE load-error rows (bare object file, no compiler code; 實測 2026-11-13 4026 VS2022, see
    # build-load-errors-275.ps1) are current errors, not stale: CheckAllObjects True is no pass then
    $rowLoad = { New-Row $null 'Parts of the XML data do not conform to the schema:' 'FB_B275A.TcPOU' 1 }
    $rowLoad2 = { New-Row $null "Tag 'Declaration' is missing in 'C:\temp\b275\axis\AxisInterface_Type01_Library\AxisInterface\FB_B275B.TcPOU' at line 7." 'FB_B275B.TcPOU' 1 }
    Reset-Mock; $global:C.Rows = @($rowLoad, $rowLoad2, $rowStale)
    $r = Test-TcPlcProject
    Check '#275 True + load rows -> PROJECT_LOAD_ERRORS, passed false, checkReturned true' ((-not $r.success) -and $r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and $r.data.checkReturned -eq $true) (J $r)
    Check '#275 True + load rows -> errorItems / loadErrorItems = the 2 load rows, the no-file row stays stale' (@($r.data.errorItems).Count -eq 2 -and @($r.data.loadErrorItems).Count -eq 2 -and @($r.data.staleErrorItems).Count -eq 1 -and $r.error.message -match 'FB_B275A\.TcPOU') (J $r.data)
    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowSyntax, $rowLoad)
    $r = Test-TcPlcProject
    Check '#275 False + load row -> CHECK_FAILED stays, loadErrorItems 1' ($r.error.code -eq 'CHECK_FAILED' -and @($r.data.loadErrorItems).Count -eq 1 -and @($r.data.errorItems).Count -eq 2) (J $r.data)
    # review F3 / S2: only a row that names ANOTHER PLC of the solution is left out
    $rowLoadOther = { [PSCustomObject]@{ severity = 'Error'; code = $null; description = 'Parts of the XML data do not conform to the schema:'; project = 'plc2'; file = 'FB_Other.TcPOU'; line = 1; column = 0 } }
    $rowLoadOtherNull = { [PSCustomObject]@{ severity = 'Error'; code = $null; description = 'Parts of the XML data do not conform to the schema: ...'; project = $null; file = 'FB_Other.TcPOU'; line = 0; column = 0 } }
    $twoPlcs = @(
        [PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = 'TIPC^plc^plc Project'; adsPort = 851; projectFile = 'C:\mock\plc\plc.plcproj' }
        [PSCustomObject]@{ name = 'plc2'; nodePath = 'TIPC^plc2'; projectPath = 'TIPC^plc2^plc2 Project'; adsPort = 852; projectFile = 'C:\mock\plc2\plc2.plcproj' }
    )
    Reset-Mock; $global:C.PlcList = $twoPlcs; $global:C.Rows = @($rowLoadOther, $rowLoadOtherNull)
    $r = Test-TcPlcProject
    Check '#275 two PLCs, load rows of plc2 (and its null-project twin) -> success, otherLoadErrorItems 2 + warning' ($r.success -and $r.data.passed -eq $true -and @($r.data.loadErrorItems).Count -eq 0 -and @($r.data.otherLoadErrorItems).Count -eq 2 -and (@($r.data.warningTexts) -join ' ') -match 'other PLC') (J $r.data)
    Check '#275 N1: other-PLC load rows are not also in staleErrorItems' (@($r.data.staleErrorItems).Count -eq 0) (J $r.data.staleErrorItems)
    # S2: single PLC whose node name differs from the Error List project column -> the row is its own (fail closed)
    Reset-Mock; $global:C.Rows = @($rowLoadOther)
    $r = Test-TcPlcProject
    Check '#275 S2: one PLC, project column differs from the node name -> PROJECT_LOAD_ERRORS (no false pass)' ((-not $r.success) -and $r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and @($r.data.loadErrorItems).Count -eq 1) (J $r)
    # S2: two PLCs, a project column that matches neither -> counts as own
    $rowLoadUnknown = { [PSCustomObject]@{ severity = 'Error'; code = $null; description = 'x'; project = 'SomethingElse'; file = 'FB_X.TcPOU'; line = 1; column = 0 } }
    Reset-Mock; $global:C.PlcList = $twoPlcs; $global:C.Rows = @($rowLoadUnknown)
    $r = Test-TcPlcProject
    Check '#275 S2: two PLCs, project column matches no PLC -> own, PROJECT_LOAD_ERRORS' ($r.error.code -eq 'PROJECT_LOAD_ERRORS') (J $r.error)
    Reset-Mock
    $r = Test-TcPlcProject
    Check '#275 True without load rows -> loadErrorItems present and empty' ($r.success -and $null -ne $r.data.PSObject.Properties['loadErrorItems'] -and @($r.data.loadErrorItems).Count -eq 0) (J $r.data)

    # ===== False: CHECK_FAILED with the error rows
    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowSyntax, $rowStale)
    $r = Test-TcPlcProject
    Check 'False -> CHECK_FAILED, passed false' ((-not $r.success) -and $r.error.code -eq 'CHECK_FAILED' -and $r.data.passed -eq $false) (J $r.error)
    Check 'False -> errorItems has the located row, the stale row is separate' (@($r.data.errorItems).Count -eq 1 -and $r.data.errorItems[0].code -eq 'C0007' -and @($r.data.staleErrorItems).Count -eq 1 -and $r.data.errors -eq 1) (J $r.data)
    Check 'False -> message names the error, hint names the next cmdlet' ($r.error.message -match 'C0007' -and $r.error.message -match 'FB_P2Probe' -and $r.error.hint -match 'Test-TcPlcProject') "$($r.error.message) | $($r.error.hint)"
    Check 'False -> Error List read with the default timeout' ($global:C.ElCalls[0] -eq '0|True' -or $global:C.ElCalls[0] -eq '75|True') ($global:C.ElCalls -join ';')

    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowTask, $rowLib)
    $r = Test-TcPlcProject
    Check 'False with a task row (line 0) and a library row -> both in errorItems, split into codeErrors / libraryErrorItems' ($r.error.code -eq 'CHECK_FAILED' -and @($r.data.errorItems).Count -eq 2 -and @($r.data.codeErrors).Count -eq 1 -and @($r.data.libraryErrorItems).Count -eq 1) (J $r.data)

    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowCodeNoFile, $rowStale)
    $r = Test-TcPlcProject
    Check 'False: a row with a code but no file stays in errorItems; only the no-file no-code row is stale' (@($r.data.errorItems).Count -eq 1 -and $r.data.errorItems[0].code -eq 'C0077' -and $r.data.errorItems[0].category -eq 'other' -and @($r.data.staleErrorItems).Count -eq 1 -and [string]::IsNullOrEmpty($r.data.staleErrorItems[0].code) -and $r.error.message -match 'C0077') (J $r.data)

    # ===== #66: runtime / system log rows ("'<source>' (<number>): ...", no file / line / code) go to
    # data.runtimeMessages, not errorItems / staleErrorItems (Test-TcPlcProject uses -SplitRuntimeLog)
    $rowTcUnit = { New-Row '' "11/6/2026 9:11:28 AM 520 ms | 'PlcTask' (350): | Successful tests: 6" '' $null }   # real row (實測 2026-11-06, PR #150)
    $rowTcom = { New-Row '' "'TCOM Server' (10): NtpType Register ExternalTime failed, HR=98110708" '' $null }
    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowSyntax, $rowTcUnit, $rowTcom, $rowStale)
    $r = Test-TcPlcProject
    Check '#66 False: log rows in runtimeMessages, errorItems = C0007, the Measurement row stays stale' ($r.error.code -eq 'CHECK_FAILED' -and @($r.data.errorItems).Count -eq 1 -and $r.data.errorItems[0].code -eq 'C0007' -and @($r.data.runtimeMessages).Count -eq 2 -and @($r.data.runtimeMessages | Where-Object { $_.category -ne 'runtime' }).Count -eq 0 -and @($r.data.staleErrorItems).Count -eq 1 -and $r.data.staleErrorItems[0].description -match 'TwinCAT Measurement' -and $r.error.message -notmatch 'Successful tests') (J $r.data)
    Reset-Mock; $global:C.Rows = @($rowTcUnit)
    $r = Test-TcPlcProject
    Check '#66 True: a log row is no stale error row, it is in runtimeMessages' ($r.success -and @($r.data.staleErrorItems).Count -eq 0 -and @($r.data.runtimeMessages).Count -eq 1 -and $null -eq $r.data.PSObject.Properties['warningTexts']) (J $r.data)
    $s = & $mod { Get-TcErrorListSummary }
    Check '#66 summary without -SplitRuntimeLog keeps the log row in errorItems (Save-TcArchive / New-TcBootProject)' (@($s.errorItems).Count -eq 1 -and $s.errorItems[0].category -eq 'other' -and @($s.runtimeMessages).Count -eq 0) (J $s)

    # ===== errorItems: the same shape and category rule as Build-TcProject (Get-TcErrorListSummary)
    Reset-Mock; $global:C.Mode = 'false'; $global:C.Rows = @($rowSyntax, $rowTask, $rowLib)
    $r = Test-TcPlcProject
    $s = & $mod { Get-TcErrorListSummary }
    $want = @('severity', 'code', 'description', 'project', 'file', 'line', 'column', 'category')
    $shapeOk = $true
    foreach ($it in @($r.data.errorItems)) { if ((Compare-Object $want @($it.PSObject.Properties.Name)).Count -ne 0) { $shapeOk = $false } }
    Check 'errorItems fields = Build errorItems fields (incl. category)' $shapeOk (J $r.data.errorItems)
    $catCheck = (J @($r.data.errorItems | ForEach-Object { "$($_.code)/$($_.category)" })) -eq (J @($s.errorItems | ForEach-Object { "$($_.code)/$($_.category)" }))
    Check 'categories equal the shared summary that Build-TcProject uses' $catCheck "$(J @($r.data.errorItems | ForEach-Object { $_.category })) vs $(J @($s.errorItems | ForEach-Object { $_.category }))"
    $catRule = @($s.errorItems | Where-Object { $_.category -ne (& $mod { param($i) Get-TcErrorItemCategory -Item $i } $_) }).Count -eq 0
    Check 'summary categories follow Get-TcErrorItemCategory' $catRule (J $s.errorItems)
    Check 'summary counts: code 2, library 1, errorCount 2' (@($s.codeErrors).Count -eq 2 -and @($s.libraryErrorItems).Count -eq 1 -and $s.errorCount -eq 2 -and $s.libraryErrorCount -eq 1) (J $s)
    $global:C.ElFails = $true
    $s = & $mod { Get-TcErrorListSummary -FallbackErrorCount 3 -FallbackWarningCount 2 }
    Check 'summary: unreadable Error List -> fallback counts, errorListError, libraryErrorCount null' ($s.errorListError -eq 'ERRORLIST_UNAVAILABLE' -and $s.errorCount -eq 3 -and $s.warningCount -eq 2 -and $null -eq $s.libraryErrorCount -and @($s.errorItems).Count -eq 0) (J $s)

    # ===== #279: Error List not readable. True proves nothing then (a broken, unreferenced object only shows as a load row):
    # not verified, with the fields Build-TcProject uses (codeVerified null, CODE_NOT_VERIFIED), never passed true
    Reset-Mock; $global:C.ElFails = $true
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check '#279 unreadable + True -> passed null, checkReturned true, codeVerified null, success true like Build-TcProject' ($r.success -and $null -ne $r.data.PSObject.Properties['passed'] -and $null -eq $r.data.passed -and $r.data.checkReturned -eq $true -and $null -ne $r.data.PSObject.Properties['codeVerified'] -and $null -eq $r.data.codeVerified) (J $r.data)
    Check '#279 unreadable + True -> warningCodes = CODE_NOT_VERIFIED, errorListError, the warning names the reason' ((@($r.data.warningCodes) -join ',') -eq 'CODE_NOT_VERIFIED' -and $r.data.warningCode -eq 'CODE_NOT_VERIFIED' -and $r.data.errorListError -eq 'ERRORLIST_UNAVAILABLE' -and $r.data.warning -match 'ERRORLIST_UNAVAILABLE' -and $r.data.warning -match 'not verified') (J $r.data)
    Check '#279 unreadable + True -> errors / warnings are unknown (null), never 0' ($null -ne $r.data.PSObject.Properties['errors'] -and $null -eq $r.data.errors -and $null -eq $r.data.warnings) (J $r.data)
    $json = ($r | ConvertTo-Json -Depth 6 -Compress)
    Check '#279 the JSON a client gets has passed:null and codeVerified:null (not missing, not true)' ($json -match '"passed":null' -and $json -match '"codeVerified":null') $json
    Reset-Mock; $global:C.Mode = 'false'; $global:C.ElFails = $true
    $r = Test-TcPlcProject
    Check '#279 unreadable + False -> still CHECK_FAILED with passed false (not "not verified"), message says so' ((-not $r.success) -and $r.error.code -eq 'CHECK_FAILED' -and $r.data.passed -eq $false -and $r.data.codeVerified -eq $false -and $r.error.message -match 'could not be read' -and $null -eq $r.data.errors -and $null -eq $r.data.PSObject.Properties['warningCodes']) (J $r)
    Reset-Mock
    $r = Test-TcPlcProject
    Check '#279 readable + True -> passed true, codeVerified true, no warningCodes' ($r.success -and $r.data.passed -eq $true -and $r.data.codeVerified -eq $true -and $null -eq $r.data.PSObject.Properties['warningCodes']) (J $r.data)
    Reset-Mock; $global:C.Rows = @($rowLoad)
    $r = Test-TcPlcProject
    Check '#279 readable + True + load row -> PROJECT_LOAD_ERRORS, passed false, codeVerified false' ($r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and $r.data.codeVerified -eq $false) (J $r)
    # read through COM but not proven whole / given up: the reason and the read timing reach the caller
    Reset-Mock
    $global:C.ElResult = { [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'ERRORLIST_UNVERIFIED'; message = 'not the whole list (mock)' }; data = [PSCustomObject]@{ source = 'ErrorList(COM)'; comReason = 'scope-not-entire: filtered'; comRead = [PSCustomObject]@{ reason = ''; stage = 'done'; readMs = 4100 } } } }
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check '#279 ERRORLIST_UNVERIFIED + True -> passed null, the reason and the read timing are in data' ($r.success -and $null -eq $r.data.passed -and $r.data.errorListError -eq 'ERRORLIST_UNVERIFIED' -and $r.data.errorListFallbackReason -match 'scope-not-entire' -and $r.data.errorListComRead.readMs -eq 4100 -and $r.data.warning -match 'scope-not-entire') (J $r.data)
    # error rows read only in part: no load row among them proves nothing; a load row among them is a failure
    $global:C.ElResult = { [PSCustomObject]@{ success = $false; error = [PSCustomObject]@{ code = 'ERRORLIST_INCOMPLETE'; message = 'partial (mock)' }; data = [PSCustomObject]@{ counts = [PSCustomObject]@{ errors = 3; warnings = 0; messages = 0 }; errors = @($global:C.Rows | ForEach-Object { & $_ }); warnings = @(); incomplete = $true; missingRows = @([PSCustomObject]@{ severity = 'errors'; expected = 3; read = 1 }) } } }
    $global:C.Rows = @($rowStale)
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check '#279 error rows incomplete + True -> passed null, ERRORLIST_INCOMPLETE' ($r.success -and $null -eq $r.data.passed -and $r.data.errorListError -eq 'ERRORLIST_INCOMPLETE' -and @($r.data.warningCodes) -contains 'CODE_NOT_VERIFIED') (J $r.data)

    # ===== refs #279: passed is written only when every decision is made; the raw return value has its own field (checkReturned)
    foreach ($m in @(@('true', $true), @('false', $false))) {
        Reset-Mock; $global:C.Mode = $m[0]; $global:C.PlcListThrows = 'IDE_CRASHED: the IDE process is gone (mock)'
        $r = Test-TcPlcProject
        Check "refs #279 IDE_CRASHED after the Error List was read, CheckAllObjects $($m[0]) -> failed, passed null (not $($m[0])), checkReturned keeps the raw value" ((-not $r.success) -and $r.error.code -eq 'IDE_CRASHED' -and $global:C.ElCalls.Count -eq 1 -and $null -ne $r.data.PSObject.Properties['passed'] -and $null -eq $r.data.passed -and $r.data.checkReturned -eq $m[1] -and -not [bool]$r.data.codeVerified) (J $r)
    }
    Reset-Mock
    $r = Test-TcPlcProject
    Check 'refs #279 checkReturned is on every result: pass' ($r.data.passed -eq $true -and $r.data.checkReturned -eq $true) (J $r.data)
    Reset-Mock; $global:C.Mode = 'false'
    $r = Test-TcPlcProject
    Check 'refs #279 checkReturned is on every result: CheckAllObjects False stays CHECK_FAILED, passed false, codeVerified false' ($r.error.code -eq 'CHECK_FAILED' -and $r.data.passed -eq $false -and $r.data.codeVerified -eq $false -and $r.data.checkReturned -eq $false) (J $r.data)

    # ===== refs #279: the path Check really takes: the real Get-TcBuildErrors (Source COM) -> Get-TcErrorListViaCom, only the reader is a mock
    & $mod {
        ${function:script:Get-TcBuildErrors} = $script:RealGetTcBuildErrors
        $script:TcIdeProcessId = $PID
        function script:Initialize-TcErrorListComTypes { [CmdletBinding()] param([int]$IdeProcessId) [PSCustomObject]@{ ok = $true; reason = $null } }
        function script:Get-TcBuildOutputPane { [CmdletBinding()] param($Dte) [PSCustomObject]@{ status = 'unreadable'; text = '' } }
        function script:Read-TcErrorListCom {
            [CmdletBinding()] param([int]$MaxMs, [int]$CapMs, [bool]$FetchWarnings = $true, [bool]$FetchMessages = $true, [bool]$ReadLevel = $true, [int]$MaxRowsPerSeverity = 0)
            $null = $global:C.ElCalls.Add('COM'); $global:C.Com
        }
        $script:TcDte = [PSCustomObject]@{ Version = '17.0' }
    }
    function ComRow([string]$Desc, [string]$File = '', [int]$Line = 0, [string]$Project = 'A\plc.plcproj') { [PSCustomObject]@{ Level = 2; Description = $Desc; FileName = $File; Line = $Line; Column = 1; Project = $Project } }
    function Set-Com([hashtable]$o) {
        $d = @{ ok = $true; reason = ''; error = ''; caption = 'Error List'; flagsRestored = $true; flagsChanged = $true; flagsBefore = @($true, $true, $true); ms = 100; budgetMs = 30000; timing = 'x'; stage = 'done'
            errorsComplete = $true; warningsComplete = $true; messagesComplete = $true; errors = @(); warnings = @(); messages = @() }
        foreach ($k in $o.Keys) { $d[$k] = $o[$k] }
        if (-not $d.ContainsKey('errorCount')) { $d.errorCount = @($d.errors).Count }
        if (-not $d.ContainsKey('warningCount')) { $d.warningCount = @($d.warnings).Count }
        if (-not $d.ContainsKey('messageCount')) { $d.messageCount = 0 }
        if (-not $d.ContainsKey('allCount')) { $d.allCount = $d.errorCount + $d.warningCount + $d.messageCount }
        $global:C.Com = [PSCustomObject]$d
    }
    $loadRow = ComRow 'Parts of the XML data do not conform to the schema:' 'C:\p\FB_B275A.TcPOU' 1
    $otherRow = ComRow 'Parts of the XML data do not conform to the schema:' 'C:\q\FB_Other.TcPOU' 1 'B\plc2.plcproj'
    # the Error rows are read, the warnings (a PLC that writes log) are not
    $late = @{ ok = $false; reason = 'timeout'; stage = 'warnings'; errorsComplete = $true; warningsComplete = $false; messagesComplete = $false; warningCount = 900; messageCount = -1; allCount = 901 }
    Reset-Mock; Set-Com ($late + @{ errors = @($loadRow); warnings = @((ComRow 'log 1')) })
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: Error rows complete with a load row, then timeout in the warnings -> PROJECT_LOAD_ERRORS, passed false, the row is listed (not thrown away)' ($global:C.ElCalls -contains 'COM' -and $r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and $r.data.codeVerified -eq $false -and @($r.data.loadErrorItems).Count -eq 1 -and @($r.data.loadErrorFiles) -contains 'FB_B275A.TcPOU' -and $r.data.errorItems[0].category -eq 'code') (J $r)
    Check 'COM: the same result still says that the list was not read to the end (errorListError, warnings null)' ($r.data.errorListError -eq 'ERRORLIST_UNAVAILABLE' -and $null -eq $r.data.warnings -and (@($r.data.warningTexts) -join ' ') -match 'data.loadErrorItems' -and (@($r.data.warningTexts) -join ' ') -notmatch 'return value only') (J $r.data.warningTexts)
    Reset-Mock; $global:C.PlcList = @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = $PrjPath; adsPort = 851 }, [PSCustomObject]@{ name = 'plc2'; nodePath = 'TIPC^plc2'; projectPath = 'TIPC^plc2^plc2 Project'; adsPort = 852 })
    Set-Com ($late + @{ errors = @($otherRow) })
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: the only load row belongs to another PLC, then timeout -> not verified, the row in otherLoadErrorItems' ($r.success -and $null -eq $r.data.passed -and @($r.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and @($r.data.loadErrorItems).Count -eq 0 -and @($r.data.otherLoadErrorItems).Count -eq 1) (J $r.data)
    Reset-Mock; Set-Com ($late + @{ errors = @((ComRow 'some old row')) })
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: Error rows complete without a load row, then timeout -> not verified' ($r.success -and $null -eq $r.data.passed -and $null -eq $r.data.codeVerified) (J $r.data)
    Reset-Mock; Set-Com @{ ok = $false; reason = 'timeout'; stage = 'errors'; errorsComplete = $false; warningsComplete = $false; messagesComplete = $false; errors = @($loadRow); errorCount = -1; warningCount = -1; messageCount = -1; allCount = 900 }
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: timeout inside the Error rows (errorsComplete false) -> not verified, the unproven rows do not decide' ($r.success -and $null -eq $r.data.passed) (J $r.data)
    Reset-Mock; $global:C.Mode = 'false'; Set-Com ($late + @{ errors = @($loadRow) })
    $r = Test-TcPlcProject
    Check 'COM: the same partial read with CheckAllObjects False -> CHECK_FAILED as before' ($r.error.code -eq 'CHECK_FAILED' -and $r.data.passed -eq $false -and $r.data.checkReturned -eq $false) (J $r)

    # XAE cuts its own list (row text measured 2026-12-01, VS2022 zh-TW + XAE 4026, pr343-verify A8 / A10 / A14: severity Error, no file, no code)
    $cutRow = ComRow "12/1/2026 12:18:06 PM 517 ms | 'TwinCAT XAE': Message truncated due to maximum output task items reached."
    Reset-Mock; Set-Com @{ errors = @($cutRow) }
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: XAE truncated its own list -> not verified (passed null, CODE_NOT_VERIFIED), errorListTruncatedByIde, errors / warnings unknown' ($r.success -and $null -eq $r.data.passed -and $null -eq $r.data.codeVerified -and @($r.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and $r.data.errorListTruncatedByIde -eq $true -and $null -eq $r.data.errors -and $null -eq $r.data.warnings -and $r.data.warning -match 'truncated' -and $r.data.warning -match 'CheckAllObjects') (J $r.data)
    Reset-Mock; Set-Com @{ errors = @($cutRow, $loadRow) }
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'COM: XAE truncated its list and a load row was read -> PROJECT_LOAD_ERRORS' ($r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and @($r.data.loadErrorItems).Count -eq 1) (J $r)
    Reset-Mock; $global:C.Mode = 'false'; Set-Com @{ errors = @($cutRow, (ComRow "Identifier 'x' not defined" 'C:\p\MAIN.TcPOU (Impl)' 4)) }
    $r = Test-TcPlcProject
    Check 'COM: XAE truncated its list and CheckAllObjects False -> CHECK_FAILED, passed false' ($r.error.code -eq 'CHECK_FAILED' -and $r.data.passed -eq $false) (J $r)

    # the next step in the warning is one that Check has: no parameter it does not know, always "run CheckAllObjects again"
    $texts = & $mod { @('com-read-failed:timeout', 'com-read-failed:count-unstable', 'com-budget-exceeded: x', 'severity-isolation-mismatch: x', 'error-level-mismatch: x', 'scope-not-entire: x', 'scope-unknown: x', 'fewer-errors-than-last-build-summary: x',
                'errors-zero-unverified: x', 'com-helper-unavailable: x', 'errorlist-create-failed', 'com-read-failed:flags-not-set', 'com-error: x', 'list-truncated-by-ide', '') | ForEach-Object { [PSCustomObject]@{ why = $_; text = [string](Get-TcCheckUnverifiedNextStep -Reason $_) } } }
    $bad = @($texts | Where-Object { $_.text -notmatch 'CheckAllObjects' -or $_.text -match 'TimeoutSec|IncludeWarnings|Source=|GetBuildErrors' })
    Check 'next step per reason: names CheckAllObjects, never TimeoutSec / IncludeWarnings / Source / GetBuildErrors' (@($texts).Count -eq 15 -and $bad.Count -eq 0) (J $bad)
    $bad = @($texts | Where-Object { $_.why -match 'timeout|count-|budget|mismatch|truncated' -and ($_.text -notmatch 'log' -or $_.text -notmatch 'PlcLogout') })
    Check 'next step when the list was still changing / too long / cut: stop the log first' ($bad.Count -eq 0) (J $bad)
    # measured 2026-12-16: the cut row is still there after Reset-TcSolution and the next check is not verified again
    $cut = [string]@($texts | Where-Object { $_.why -eq 'list-truncated-by-ide' })[0].text
    Check 'next step of a cut list: ResetSolution was measured NOT to clear the row; it is no advice, the untried ways are marked as untried' ($cut -match 'ResetSolution 清不掉' -and $cut -match '沒試過' -and $cut -notmatch '再 ResetSolution') $cut
    Reset-Mock; Set-Com ($late + @{ errors = @() })
    $r = Test-TcPlcProject -WarningAction SilentlyContinue
    Check 'the warning of a timed out read: stop the log, run CheckAllObjects again, no TimeoutSec / GetBuildErrors' ($r.data.warning -match 'log' -and $r.data.warning -match 'CheckAllObjects' -and $r.data.warning -notmatch 'TimeoutSec|IncludeWarnings|GetBuildErrors') $r.data.warning

    # ===== refs #279: before passed = true the project tree of this PLC is walked. A broken object has ItemType 0 there (measured 2026-12-16, 4026
    # VS2022: 5 kinds of damage, two of them - no <Declaration> element, no </Declaration> end tag - with True and no Error List row at all)
    $broken = { New-Node 'FB_Broken' 0 @((New-Node 'P_Value' 611)) }
    Reset-Mock; Set-Com @{}
    $r = Test-TcPlcProject
    Check 'tree: True, 0/0/0 and every object loaded -> passed true, data.treeScan says how many nodes and how long' ($r.success -and $r.data.passed -eq $true -and $r.data.codeVerified -eq $true -and $r.data.treeScan.complete -eq $true -and $r.data.treeScan.nodes -eq 5 -and $null -ne $r.data.treeScan.sec -and @($r.data.unloadedObjects).Count -eq 0) (J $r.data)
    Reset-Mock; Set-Com @{}; Set-Tree @((New-Node 'POUs' 601 @((New-Node 'FB_Ok' 604), (& $broken))))
    $r = Test-TcPlcProject
    Check 'tree: True, 0/0/0 (a file XAE wrote no row for, or a row hidden by a search text) and ItemType 0 -> PROJECT_LOAD_ERRORS, passed false' ((-not $r.success) -and $r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and $r.data.codeVerified -eq $false -and $r.data.checkReturned -eq $true) (J $r)
    Check 'tree: the path of the object is in data.unloadedObjects and in the message, data.errors counts it' ((@($r.data.unloadedObjects) -join ',') -eq "$PrjPath^POUs^FB_Broken" -and $r.error.message.Contains("$PrjPath^POUs^FB_Broken") -and $r.data.errors -eq 1 -and $r.data.treeScan.complete -eq $true) (J $r)
    Reset-Mock; Set-Com @{ errors = @((ComRow "'TwinCAT Measurement' (Scope): Error creating Archive")) }; Set-Tree @((& $broken))
    $r = Test-TcPlcProject
    Check 'tree: a leftover Error List row stays in staleErrorItems next to the broken object' ($r.error.code -eq 'PROJECT_LOAD_ERRORS' -and @($r.data.staleErrorItems).Count -eq 1 -and @($r.data.errorItems).Count -eq 0) (J $r.data)

    # the walk is paid for only when everything else says pass
    Reset-Mock; $global:C.Mode = 'false'; Set-Com @{ errors = @((ComRow "Identifier 'x' not defined" 'C:\p\MAIN.TcPOU (Impl)' 4)) }
    $rFalse = Test-TcPlcProject; $n1 = $global:C.ChildCalls
    Reset-Mock; Set-Com @{ errors = @($loadRow) }
    $rLoad = Test-TcPlcProject; $n2 = $global:C.ChildCalls
    Reset-Mock; Set-Com ($late + @{ errors = @() })
    $rOpen = Test-TcPlcProject -WarningAction SilentlyContinue; $n3 = $global:C.ChildCalls
    Check 'tree: not walked when the result is already failed (False / load row) or not verified' ($n1 + $n2 + $n3 -eq 0 -and $rFalse.error.code -eq 'CHECK_FAILED' -and $rLoad.error.code -eq 'PROJECT_LOAD_ERRORS' -and $null -eq $rOpen.data.passed -and $null -eq $rOpen.data.PSObject.Properties['treeScan']) "$n1 $n2 $n3"
    Reset-Mock; Set-Com @{}; $global:C.PlcList = @([PSCustomObject]@{ name = 'plc'; nodePath = 'TIPC^plc'; projectPath = $PrjPath; adsPort = 851 }, [PSCustomObject]@{ name = 'plc2'; nodePath = 'TIPC^plc2'; projectPath = 'TIPC^plc2^plc2 Project'; adsPort = 852 })
    $r = Test-TcPlcProject
    Check 'tree: only the PLC of this check is walked' ($r.data.passed -eq $true -and $global:C.ChildCalls -gt 0 -and @($global:C.Lookups | Where-Object { $_ -match 'plc2' -or $_ -eq 'TIPC' }).Count -eq 0) ($global:C.Lookups -join ',')

    # a walk that did not see everything proves nothing: not verified, and the warning says that it is the walk
    function Check-NoScan([string]$Name, [string]$Reason) {
        $r = Test-TcPlcProject -WarningAction SilentlyContinue
        Check "tree: $Name -> passed null, CODE_NOT_VERIFIED, the warning names the tree walk" ($r.success -and $null -ne $r.data.PSObject.Properties['passed'] -and $null -eq $r.data.passed -and $null -eq $r.data.codeVerified -and @($r.data.warningCodes) -contains 'CODE_NOT_VERIFIED' -and $r.data.treeScan.complete -eq $false -and $r.data.treeScan.reason -match $Reason -and $r.data.warning -match 'project tree' -and $r.data.warning -match 'CheckAllObjects' -and $r.data.warning -notmatch 'could not be read') (J $r.data)
    }
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { Start-Sleep -Milliseconds 80 }
    & $mod { $script:SavedScanSec = $script:TcTreeScanMaxSec; $script:TcTreeScanMaxSec = 0.1 }
    Check-NoScan 'time limit reached' '^timeout'
    & $mod { $script:TcTreeScanMaxSec = 1 }
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { param($n, $i) if ($n.Name -eq 'plc Project' -and $i -eq 2) { Start-Sleep -Milliseconds 1100 } }
    Set-Tree @((& $broken), (New-Node 'A' 601), (New-Node 'B' 601))
    $r = Test-TcPlcProject
    Check 'tree: a broken object seen before the time limit decides -> PROJECT_LOAD_ERRORS, treeScan.complete false' ($r.error.code -eq 'PROJECT_LOAD_ERRORS' -and $r.data.passed -eq $false -and $r.data.treeScan.complete -eq $false -and $r.error.message -match 'not walked to the end') (J $r)
    & $mod { $script:TcTreeScanMaxSec = $script:SavedScanSec }
    Reset-Mock; Set-Com @{}; $global:C.Prj.Kids[0].Kids[0].ItemType = $null
    Check-NoScan 'an ItemType that cannot be read (null is not 0)' '^node-unreadable'
    Reset-Mock; Set-Com @{}; $g = New-Node 'FB_Getter' 604; $g.PSObject.Properties.Remove('ItemType'); $g | Add-Member ScriptProperty ItemType { throw 'E_FAIL (mock)' }; Set-Tree @($g)
    Check-NoScan 'an ItemType getter that throws (PowerShell reads it as null)' '^node-unreadable'
    Reset-Mock; Set-Com @{}; $global:C.Prj.Kids[0].ChildCount = $null
    Check-NoScan 'a ChildCount that cannot be read' '^node-unreadable'
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { param($n, $i) if ($n.Name -eq 'FB_Ok') { throw 'E_FAIL (mock)' } }
    Check-NoScan 'a Child(i) that throws' '^node-unreadable'
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { param($n, $i) if ($n.Name -eq 'FB_Ok') { 'null' } }
    Check-NoScan 'a Child(i) that is null' '^node-unreadable'
    Reset-Mock; Set-Com @{}; Set-Tree @()
    Check-NoScan 'a PLC project without any child (the tree was not there)' '^no-children'
    Reset-Mock; Set-Com @{}; & $mod { $script:SavedDepth = $script:TcTreeScanMaxDepth; $script:TcTreeScanMaxDepth = 2 }
    Check-NoScan 'deeper than the depth limit' '^depth-limit'
    & $mod { $script:TcTreeScanMaxDepth = $script:SavedDepth; $script:TcComRetryDelayMs = 0 }
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { throw [System.Runtime.InteropServices.COMException]::new('call rejected (0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001) }
    Check-NoScan 'the IDE stays busy' 'IDE_BUSY'
    Reset-Mock; Set-Com @{}; $global:C.BusyLeft = 2; $global:C.ChildHook = { param($n, $i) if ($n.Name -eq 'FB_Ok' -and $global:C.BusyLeft -gt 0) { $global:C.BusyLeft--; throw [System.Runtime.InteropServices.COMException]::new('call rejected (0x80010001 (RPC_E_CALL_REJECTED))', [int]0x80010001) } }
    $r = Test-TcPlcProject
    Check 'tree: busy twice, then answers -> goes on where it was (every node counted once), passed true' ($r.data.passed -eq $true -and $r.data.treeScan.nodes -eq 5 -and $global:C.BusyLeft -eq 0) (J $r.data.treeScan)
    Reset-Mock; Set-Com @{}; $global:C.ChildHook = { throw 'IDE_CRASHED: the IDE process is gone (mock)' }
    $r = Test-TcPlcProject
    Check 'tree: IDE_CRASHED during the walk -> failed with that code, passed null' ((-not $r.success) -and $r.error.code -eq 'IDE_CRASHED' -and $null -eq $r.data.passed) (J $r)
    $lim = & $mod { $script:TcTreeScanMaxSec }
    $mcpMs = [int](@((Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\mcp-server\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json).tools | Where-Object { $_.name -eq 'CheckAllObjects' })[0].timeoutMs)
    Check 'tree: the limit is above the slowest measured walk (64.6 s) and fits into the MCP timeout twice with the Check and the Error List read' ($lim -ge 100 -and ($lim + 25 + 30) * 1000 * 2 -le $mcpMs) "limit $lim s, MCP $mcpMs ms"

    $desc = [string]@((Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\mcp-server\tools.json') -Raw -Encoding UTF8 | ConvertFrom-Json).tools | Where-Object { $_.name -eq 'CheckAllObjects' })[0].description
    Check 'refs #279: the tool description names the tree walk and no longer says that a search text goes undetected' ($desc -match 'project tree' -and $desc -notmatch 'Not detected') $desc
    & $mod { $script:TcDte = $null; $script:TcIdeProcessId = $null }

    # ===== BUILD_REQUIRED is never changed
    Reset-Mock; Reset-BuildRequired
    $null = & $mod { Register-TcCodeChange -Result $null -Change 'Write-TcPouCode MAIN [implementation]' }
    $before = Get-BuildRequiredReason
    $r = Test-TcPlcProject
    $after = Get-BuildRequiredReason
    Check 'True does not clear BUILD_REQUIRED' ($r.success -and $null -ne $before -and $before -eq $after) "$before | $after"
    Reset-Mock; Reset-BuildRequired
    $global:C.Mode = 'false'; $global:C.Rows = @($rowSyntax)
    $r = Test-TcPlcProject
    Check 'False records nothing (no BUILD_REQUIRED, no data.buildRequired)' ($null -eq (Get-BuildRequiredReason) -and $null -eq $r.data.PSObject.Properties['buildRequired']) (J $r.data)
    $global:C.Mode = 'true'; $global:C.Rows = @()
    $r = Test-TcPlcProject
    Check 'True records nothing either' ($r.success -and $null -eq (Get-BuildRequiredReason) -and $null -eq $r.data.PSObject.Properties['buildRequired']) (J $r.data)

    # ===== modal dialog: nothing called
    Reset-Mock; $global:C.Dialog = [PSCustomObject]@{ Title = 'Microsoft Visual Studio'; Text = 'Assertion Failed'; Kind = 'unknown'; Buttons = @('OK') }
    $r = Test-TcPlcProject
    Check 'modal dialog -> IDE_MODAL_DIALOG, CheckAllObjects not called' ((-not $r.success) -and $r.error.code -eq 'IDE_MODAL_DIALOG' -and $global:C.Calls -eq 0) (J $r.error)

    # ===== exception / method missing
    Reset-Mock; $global:C.Mode = 'throw'
    $r = Test-TcPlcProject
    Check 'exception -> CHECK_FAILED, passed null, callError' ($r.error.code -eq 'CHECK_FAILED' -and $null -eq $r.data.passed -and $r.data.callError -match 'Error_CheckAllObjectsFailed') (J $r)
    Reset-Mock; $global:C.NoMethod = $true
    $r = Test-TcPlcProject
    Check 'no CheckAllObjects method -> CHECK_UNAVAILABLE (decided by MethodNotFound, any UI language)' ($r.error.code -eq 'CHECK_UNAVAILABLE' -and $r.error.hint -match 'Build-TcProject') "$(J $r.error) uiCulture=$([System.Threading.Thread]::CurrentThread.CurrentUICulture.Name)"

    # ===== PLC project resolution
    Reset-Mock
    $r = Test-TcPlcProject -PlcProjectPath 'nosuchplc'
    Check 'unknown -PlcProjectPath -> PLC_PROJECT_NOT_FOUND, nothing called' ($r.error.code -eq 'PLC_PROJECT_NOT_FOUND' -and $global:C.Calls -eq 0) (J $r.error)
    $r = Test-TcPlcProject -PlcProjectPath 'plc'
    Check '-PlcProjectPath by PLC name' ($r.success -and $r.data.plcProjectPath -eq $PrjPath) (J $r.data)

    # ===== hint table / tools.json
    $hints = & $mod { @{ f = (Get-TcErrorHint -Code 'CHECK_FAILED'); u = (Get-TcErrorHint -Code 'CHECK_UNAVAILABLE') } }
    Check 'hints exist for CHECK_FAILED / CHECK_UNAVAILABLE' (-not [string]::IsNullOrWhiteSpace($hints.f) -and -not [string]::IsNullOrWhiteSpace($hints.u)) (J $hints)
    $tj = Join-Path $PSScriptRoot '..\..\mcp-server\tools.json'
    $tools = @((Get-Content -LiteralPath $tj -Raw -Encoding UTF8 | ConvertFrom-Json).tools)
    $t = @($tools | Where-Object { $_.name -eq 'CheckAllObjects' })[0]
    Check 'tools.json CheckAllObjects: Test-TcPlcProject, readOnly' ($null -ne $t -and $t.cmdlet -eq 'Test-TcPlcProject' -and $t.annotations.readOnlyHint -eq $true -and $null -ne $t.inputSchema.properties.PlcProjectPath) (J $t.annotations)
}
catch {
    Check 'unexpected-exception' $false "$($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
}
finally {
    & $mod { $script:TcIdeConnected = $false; $script:TcSolutionPath = $null }
    Remove-Item -LiteralPath $env:TCAUTO_STATE_DIR -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\TCAUTO_STATE_DIR -ErrorAction SilentlyContinue
}

"failed: $fail"
exit [Math]::Min($fail, 255)
