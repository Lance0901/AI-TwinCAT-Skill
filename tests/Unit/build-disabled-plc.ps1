# Unit: Build-TcProject coverage with PLC projects that are disabled in the TwinCAT project (#104),
# no IDE needed. The DTE / SolutionContexts / Error List / TIPC tree are mocked in the module scope;
# the real Build-TcProject, Get-TcErrorListSummary and Set/Clear-TcBuildRequired run (state file in
# a temp TCAUTO_STATE_DIR). Covers:
#   (a) 2 enabled built + 2 disabled skipped -> completeBuild true, disabledProjects has both
#   (b) 1 enabled skipped + 1 disabled skipped -> unchanged: completeBuild false,
#       PROJECT_SKIPPED_BY_CONFIGURATION listing only the enabled one
#   (c) -ExpectedProject naming a disabled project -> EXPECTED_PROJECT_DISABLED, build not started
#   (d) Get-TcPlcProjectList throws -> old behaviour (all enabled) + data.disabledCheckError
#   plus: a disabled project that IS built stays 'built'; a coverage entry without a tree item is
#   enabled; every PLC disabled + skipped -> not complete (nothing compiled), BUILD_REQUIRED neither
#   recorded nor cleared; a name match that is not one to one fails closed (review M1: two
#   PLC.plcproj, enabled 'Main' with Legacy.plcproj next to a disabled 'Legacy'); an empty PLC
#   list; IDE_CRASHED / IDE_MODAL_DIALOG from the PLC list stop before the build. The match by
#   .plcproj path (Get-TcPlcProjectList projectFile from PlcProjectDef/ProjectPath): swapped names
#   (enabled 'Main' with Legacy.plcproj, disabled 'Legacy' with Main.plcproj), a node without
#   ProjectPath or a path that is not one to one falls back to the name match, 8.3 vs long path.
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Unit/build-disabled-plc.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$stateRoot = Join-Path $env:TEMP ("tcauto-unit-dis-{0}" -f [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stateRoot -Force
$env:TCAUTO_STATE_DIR = Join-Path $stateRoot 'state'
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
# 8.3 TEMP on CI runners (#43): the state keys are long paths
$stateRoot = & $mod { param($p) Get-TcLongPath $p } $stateRoot
$env:TCAUTO_STATE_DIR = Join-Path $stateRoot 'state'
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 600) { $Detail = $Detail.Substring(0, 600) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 6 }
$sln = Join-Path $stateRoot 'Demo\Demo.sln'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $sln) -Force
Set-Content -LiteralPath $sln -Value '' -Encoding ASCII

# --- the real Get-TcPlcProjectList reads projectFile from the PLC node XML (PlcProjectDef/ProjectPath,
# measured 2026-11-03, 4026 + VS2022), before it is mocked below
function New-PlcNode([string]$Name, [int]$Disabled, [string]$Xml) {
    $n = [PSCustomObject]@{ Name = $Name; PathName = "TIPC^$Name"; Disabled = $Disabled; Xml = $Xml }
    $n | Add-Member -MemberType ScriptMethod -Name ProduceXml -Value { param($x) $this.Xml }
    $n
}
$nodes = @(
    (New-PlcNode 'Main' 0 '<TreeItem><PlcProjectDef><ProjectPath>C:\Sol\Main\Legacy.plcproj</ProjectPath></PlcProjectDef><AdsPort>851</AdsPort></TreeItem>'),
    (New-PlcNode 'Legacy' 1 '<TreeItem><PlcProjectDef><Name>x</Name><ProjectPath>C:\Sol\R&amp;D\Main.plcproj</ProjectPath></PlcProjectDef><AdsPort>852</AdsPort></TreeItem>'),
    (New-PlcNode 'Rel' 0 '<TreeItem><PlcProjectDef><ProjectPath>Rel\Rel.plcproj</ProjectPath></PlcProjectDef></TreeItem>'),
    (New-PlcNode 'None' 0 '<TreeItem><AdsPort>853</AdsPort><ProjectPath>C:\not\in\def.plcproj</ProjectPath></TreeItem>')
)
$tipc = [PSCustomObject]@{ ChildCount = $nodes.Count; Nodes = $nodes }
$tipc | Add-Member -MemberType ScriptMethod -Name Child -Value { param($i) $this.Nodes[$i - 1] }
$smList = [PSCustomObject]@{ Tipc = $tipc }
$smList | Add-Member -MemberType ScriptMethod -Name LookupTreeItem -Value { param($p) $this.Tipc }
$list = @(& $mod { param($s) Get-TcPlcProjectList -SysManager $s } $smList)
Check 'Get-TcPlcProjectList projectFile: absolute PlcProjectDef/ProjectPath, XML-decoded' ($list[0].projectFile -eq 'C:\Sol\Main\Legacy.plcproj' -and $list[1].projectFile -eq 'C:\Sol\R&D\Main.plcproj' -and $list[1].disabled -eq $true) (J $list)
Check 'Get-TcPlcProjectList projectFile: relative path or no PlcProjectDef -> null' ($null -eq $list[2].projectFile -and $null -eq $list[3].projectFile -and $list[3].adsPort -eq 853) (J $list)
# round 6 step 7-3 (re #345): the tree item answered Name = '' once; the PLC must still be named (the last part of its PathName)
$nn = New-PlcNode 'ScienTech_Polar2' 0 '<TreeItem><PlcProjectDef><ProjectPath>C:\Sol\P\P.plcproj</ProjectPath></PlcProjectDef></TreeItem>'; $nn.Name = ''
$tipc2 = [PSCustomObject]@{ ChildCount = 1; Nodes = @($nn) }
$tipc2 | Add-Member -MemberType ScriptMethod -Name Child -Value { param($i) $this.Nodes[$i - 1] }
$sm2 = [PSCustomObject]@{ Tipc = $tipc2 }
$sm2 | Add-Member -MemberType ScriptMethod -Name LookupTreeItem -Value { param($p) $this.Tipc }
$l2 = @(& $mod { param($s) Get-TcPlcProjectList -SysManager $s } $sm2)
Check 'N1 Get-TcPlcProjectList: an empty Name -> the name from the PathName (TIPC^ScienTech_Polar2), projectPath built from it' ($l2[0].name -eq 'ScienTech_Polar2' -and $l2[0].projectPath -eq 'TIPC^ScienTech_Polar2^ScienTech_Polar2 Project') (J $l2)

& $mod {
    param($s)
    $script:TcSolutionPath = $s
    $script:UtProjects = @()
    $script:UtPlcList = @()
    $script:UtPlcListThrows = $null
    $script:UtBuildStarted = $false
    function script:Assert-TcConnection { }
    function script:Get-TcSysManager { [PSCustomObject]@{ Mock = $true } }
    function script:Find-TcIdeModalDialog { $null }
    function script:Get-TcSolutionPlatform { [PSCustomObject]@{ platform = 'TwinCAT OS (x64)'; configuration = 'Release'; projectPlatform = 'TwinCAT OS (x64)'; platformSource = 'ActiveConfig' } }
    function script:Get-TcBuildCoverage {
        # fresh objects per call: Build-TcProject marks them (disabled / status)
        $projects = @($script:UtProjects | ForEach-Object {
            [PSCustomObject]@{
                name = $_.name; uniqueName = $(if ($_.unique) { $_.unique } else { "Demo\$($_.name)\$($_.name).plcproj" }); configuration = 'Release'
                platform = 'TwinCAT OS (x64)'; shouldBuild = $_.build; status = $(if ($_.build) { 'pending' } else { 'skipped' })
            }
        })
        @{ configuration = 'Release|TwinCAT OS (x64)'; error = $null; projects = $projects }
    }
    function script:Get-TcPlcProjectList {
        param($SysManager)
        if ($script:UtPlcListThrows) { throw [string]$script:UtPlcListThrows }
        @($script:UtPlcList | ForEach-Object {
            [PSCustomObject]@{ name = $_.name; nodePath = "TIPC^$($_.name)"; projectPath = "TIPC^$($_.name)^$($_.name) Project"; adsPort = 851; disabled = [bool]$_.disabled; projectFile = $_.file }
        })
    }
    function script:Get-TcBuildErrors {
        [CmdletBinding()]
        param([switch]$IncludeWarnings, [int]$TimeoutSec = 30, [switch]$ExpectErrors, [switch]$ZeroErrorsKnown, [string]$BuildPaneText, [switch]$RequireBuildSummary, [ValidateSet("Auto", "UIA")][string]$Source)
        New-TcResult -Success $true -Data ([PSCustomObject]@{
            counts = [PSCustomObject]@{ errors = 0; warnings = 0; messages = 0 }; errors = @(); warnings = @()
        })
    }
    $sb = [PSCustomObject]@{ Mock = $true; Polls = 0 }
    $sb | Add-Member -MemberType ScriptMethod -Name Build -Value { param($wait) $this.Polls = 0; $script:UtBuildStarted = $true }
    $sb | Add-Member -MemberType ScriptProperty -Name BuildState -Value { $this.Polls++; if ($this.Polls -le 1) { 2 } else { 3 } }
    $sb | Add-Member -MemberType ScriptProperty -Name LastBuildInfo -Value { 0 }
    $script:TcDte = [PSCustomObject]@{ Solution = [PSCustomObject]@{ SolutionBuild = $sb }; ToolWindows = $null }
} $sln

function Set-Scenario($Projects, $PlcList, [string]$Throws = $null) {
    & $mod { param($p, $l, $t) $script:UtProjects = @($p); $script:UtPlcList = @($l); $script:UtPlcListThrows = $t; $script:UtBuildStarted = $false } $Projects $PlcList $Throws
}
function Get-BuildStarted { & $mod { $script:UtBuildStarted } }
function Get-Entry { & $mod { Get-TcBuildRequired } }
function Reset-State {
    & $mod { $script:TcBuildRequiredLocal = @{} }
    Remove-Item -Path (Join-Path $env:TCAUTO_STATE_DIR 'build-required.json*') -Force -ErrorAction SilentlyContinue
}
function P([string]$Name, [bool]$Build) { @{ name = $Name; build = $Build } }
function T([string]$Name, [bool]$Disabled) { @{ name = $Name; disabled = $Disabled } }
function Status($r) { (@($r.data.projects | ForEach-Object { "$($_.name)=$($_.status)/$($_.disabled)" })) -join ',' }

# --- (a) issue #104 shape: 2 enabled built + 2 disabled skipped
Reset-State
& $mod { Set-TcBuildRequired -Kind 'unverified-build' -Reason 'unit: previous incomplete build' -WarningAction SilentlyContinue } | Out-Null
Set-Scenario @((P 'RobustSolutionFramework' $true), (P 'FrameworkUnitTest' $true), (P 'RobustSolutionDemoProject' $false), (P 'Polar_II_ChamberDemo' $false)) `
             @((T 'RobustSolutionFramework' $false), (T 'FrameworkUnitTest' $false), (T 'RobustSolutionDemoProject' $true), (T 'Polar_II_ChamberDemo' $true))
$r = Build-TcProject -ExpectedProject 'RobustSolutionFramework', 'FrameworkUnitTest' -WarningAction SilentlyContinue
$d = $r.data
Check '(a) success, completeBuild true, coverageComplete true, codeVerified true' ($r.success -and $d.completeBuild -eq $true -and $d.coverageComplete -eq $true -and $d.codeVerified -eq $true) (J $d)
Check '(a) disabledProjects lists both disabled ones' ((@($d.disabledProjects) -join ',') -eq 'RobustSolutionDemoProject,Polar_II_ChamberDemo') (J $d.disabledProjects)
Check '(a) skippedProjects empty, no warningCode, no buildRequired' (@($d.skippedProjects).Count -eq 0 -and $null -eq $d.PSObject.Properties['warningCode'] -and $null -eq $d.PSObject.Properties['buildRequired']) (J $d)
Check '(a) project status / disabled flags' ((Status $r) -eq 'RobustSolutionFramework=built/False,FrameworkUnitTest=built/False,RobustSolutionDemoProject=disabled/True,Polar_II_ChamberDemo=disabled/True') (Status $r)
Check '(a) no disabledCheckError, matched by name (the mock nodes have no ProjectPath)' ($null -eq $d.PSObject.Properties['disabledCheckError'] -and $d.disabledMatchBy -eq 'name') (J $d)
Check '(a) complete build cleared BUILD_REQUIRED' ($null -eq (Get-Entry)) (J (Get-Entry))

# --- (b) 1 enabled skipped + 1 disabled skipped: #28 protection unchanged
Reset-State
Set-Scenario @((P 'plc' $true), (P 'plc2' $false), (P 'demo' $false)) @((T 'plc' $false), (T 'plc2' $false), (T 'demo' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check '(b) success but completeBuild false, coverageComplete false, codeVerified false' ($r.success -and $d.completeBuild -eq $false -and $d.coverageComplete -eq $false -and $d.codeVerified -eq $false) (J $d)
Check '(b) PROJECT_SKIPPED_BY_CONFIGURATION, CODE_NOT_VERIFIED' ((@($d.warningCodes) -join ',') -eq 'PROJECT_SKIPPED_BY_CONFIGURATION,CODE_NOT_VERIFIED' -and $d.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION') (J $d.warningCodes)
Check '(b) skippedProjects only the enabled one, warning names only it' ((@($d.skippedProjects) -join ',') -eq 'plc2' -and $d.warning -match 'plc2' -and $d.warning -notmatch 'demo') "$(J $d.skippedProjects) $($d.warning)"
Check '(b) disabledProjects = demo' ((@($d.disabledProjects) -join ',') -eq 'demo') (J $d.disabledProjects)
Check '(b) BUILD_REQUIRED recorded' ($null -ne $d.buildRequired -and $null -ne (Get-Entry)) (J $d)
Set-Scenario @((P 'plc' $true), (P 'plc2' $false), (P 'demo' $false)) @((T 'plc' $false), (T 'plc2' $false), (T 'demo' $true))
$r = Build-TcProject -ExpectedProject 'plc2' -WarningAction SilentlyContinue
Check '(b) -ExpectedProject enabled+skipped -> PROJECT_SKIPPED_BY_CONFIGURATION, not started' ((-not $r.success) -and $r.error.code -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and -not (Get-BuildStarted)) (J $r)

# --- (c) -ExpectedProject naming a disabled project
Reset-State
foreach ($built in $false, $true) {
    Set-Scenario @((P 'plc' $true), (P 'demo' $built)) @((T 'plc' $false), (T 'demo' $true))
    $r = Build-TcProject -ExpectedProject 'plc', 'demo' -WarningAction SilentlyContinue
    Check "(c) disabled expected (shouldBuild=$built) -> EXPECTED_PROJECT_DISABLED, hint, not started" ((-not $r.success) -and $r.error.code -eq 'EXPECTED_PROJECT_DISABLED' -and $r.error.message -match 'demo' -and -not [string]::IsNullOrWhiteSpace([string]$r.error.hint) -and -not (Get-BuildStarted)) (J $r)
    Check "(c) shouldBuild=$built data.disabledProjects / projects[].disabled" ($r.data.projects[1].disabled -eq $true -and (@($r.data.disabledProjects) -join ',') -eq $(if ($built) { '' } else { 'demo' })) (J $r.data)
}
Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @((T 'plc' $false), (T 'demo' $true))
$r = Build-TcProject -ExpectedProject 'TIPC^demo' -WarningAction SilentlyContinue
Check '(c) TIPC^<Plc> form -> EXPECTED_PROJECT_DISABLED too' ($r.error.code -eq 'EXPECTED_PROJECT_DISABLED') (J $r.error)
Check '(c) nothing recorded (build not started)' ($null -eq (Get-Entry)) (J (Get-Entry))

# --- (d) Get-TcPlcProjectList throws: old behaviour + disabledCheckError
Reset-State
Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @((T 'plc' $false), (T 'demo' $true)) 'TIPC not readable (unit mock)'
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check '(d) disabledCheckError set' ($d.disabledCheckError -match 'TIPC not readable') (J $d)
Check '(d) old behaviour: demo skipped, PROJECT_SKIPPED_BY_CONFIGURATION, completeBuild false' ((Status $r) -eq 'plc=built/False,demo=skipped/False' -and $d.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $d.completeBuild -eq $false -and @($d.disabledProjects).Count -eq 0) "$(Status $r) $(J $d.warningCodes)"
Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @((T 'plc' $false), (T 'demo' $true)) 'TIPC not readable (unit mock)'
$r = Build-TcProject -ExpectedProject 'demo' -WarningAction SilentlyContinue
Check '(d) -ExpectedProject demo -> old PROJECT_SKIPPED_BY_CONFIGURATION + disabledCheckError' ($r.error.code -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $r.data.disabledCheckError -match 'TIPC not readable') (J $r)

# --- extra: disabled but built stays built; unmatched entry is enabled; all disabled -> not complete
Reset-State
Set-Scenario @((P 'plc' $true), (P 'demo' $true)) @((T 'plc' $false), (T 'demo' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'disabled + built -> status built, disabled true, completeBuild true' ((Status $r) -eq 'plc=built/False,demo=built/True' -and $r.data.completeBuild -eq $true -and @($r.data.disabledProjects).Count -eq 0) "$(Status $r) $(J $r.data.disabledProjects)"
Set-Scenario @((P 'plc' $true), (P 'Other' $false)) @((T 'plc' $false), (T 'OtherRenamed' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'coverage entry without a matching tree item -> enabled, still skipped' ((Status $r) -eq 'plc=built/False,Other=skipped/False' -and $r.data.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $r.data.completeBuild -eq $false) (Status $r)
Set-Scenario @((P 'PLC' $true), (P 'DEMO' $false)) @((T 'plc' $false), (T 'demo' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'name match is case-insensitive' ((Status $r) -eq 'PLC=built/False,DEMO=disabled/True' -and $r.data.completeBuild -eq $true) (Status $r)
Reset-State
Set-Scenario @((P 'demo' $false), (P 'demo2' $false)) @((T 'demo' $true), (T 'demo2' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'every PLC disabled + skipped -> coverageComplete false, codeVerified false, CODE_NOT_VERIFIED, no PROJECT_SKIPPED' ($r.success -and $d.coverageComplete -eq $false -and $d.codeVerified -eq $false -and $d.completeBuild -eq $false -and (@($d.warningCodes) -join ',') -eq 'CODE_NOT_VERIFIED' -and $d.warning -match 'every PLC project is disabled') (J $d)
Check 'every PLC disabled + skipped -> BUILD_REQUIRED not recorded (like a solution without PLC project)' ($null -eq $d.PSObject.Properties['buildRequired'] -and $null -eq (Get-Entry)) (J (Get-Entry))
& $mod { Set-TcBuildRequired -Kind 'platform-switch' -Reason 'unit: platform switched' -WarningAction SilentlyContinue } | Out-Null
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'every PLC disabled + skipped -> an existing entry is not cleared either' ($r.data.completeBuild -eq $false -and $null -ne (Get-Entry) -and $null -eq $r.data.PSObject.Properties['buildRequired']) (J (Get-Entry))

# --- M1: the name match must be one to one, else fail closed (every entry enabled + disabledCheckError)
function PU([string]$Name, [bool]$Build, [string]$Unique) { @{ name = $Name; build = $Build; unique = $Unique } }
# A: two folders with PLC.plcproj; tree node 'PLC' disabled, 'Line2' enabled (its file is the second PLC.plcproj)
Reset-State
Set-Scenario @((PU 'PLC' $false 'Demo\PLC\PLC.plcproj'), (PU 'PLC' $false 'Demo\Line2\PLC.plcproj')) @((T 'PLC' $true), (T 'Line2' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
# PR #362 final review item 2: Line2 (no path, no entry of its name) is missing too - a leftover entry no longer stands in for it by count
Check 'M1 A: two PLC.plcproj + disabled PLC / enabled Line2 -> both skipped (not disabled), Line2 missing, completeBuild false' ((Status $r) -eq 'PLC=skipped/False,PLC=skipped/False,Line2=missing/False' -and $d.completeBuild -eq $false -and @($d.disabledProjects).Count -eq 0 -and $d.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION') "$(Status $r) $(J $d.warningCodes)"
Check 'M1 A: disabledCheckError names the ambiguity' ($d.disabledCheckError -match 'one to one' -and $d.disabledCheckError -match "disabled PLC 'PLC' matches 2" -and $d.disabledCheckError -match "enabled PLC 'Line2' matches no") ([string]$d.disabledCheckError)
Check 'M1 A: BUILD_REQUIRED recorded' ($null -ne $d.buildRequired -and $null -ne (Get-Entry)) (J $d)
# B: enabled node 'Main' whose file is Legacy.plcproj; a disabled node 'Legacy' with file OldDemo.plcproj
Reset-State
Set-Scenario @((PU 'Legacy' $false 'Demo\Main\Legacy.plcproj'), (PU 'OldDemo' $false 'Demo\Legacy\OldDemo.plcproj')) @((T 'Main' $false), (T 'Legacy' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'M1 B: enabled Main (Legacy.plcproj) is not marked disabled by the disabled node Legacy (and, without a path, is missing: PR #362 item 2)' ((Status $r) -eq 'Legacy=skipped/False,OldDemo=skipped/False,Main=missing/False' -and $d.completeBuild -eq $false -and @($d.disabledProjects).Count -eq 0 -and (@($d.skippedProjects) -join ',') -eq 'Legacy,OldDemo') "$(Status $r)"
Check 'M1 B: disabledCheckError names the unmatched enabled node' ($d.disabledCheckError -match "enabled PLC 'Main' matches no") ([string]$d.disabledCheckError)
Set-Scenario @((PU 'Legacy' $false 'Demo\Main\Legacy.plcproj'), (PU 'OldDemo' $false 'Demo\Legacy\OldDemo.plcproj')) @((T 'Main' $false), (T 'Legacy' $true))
$r = Build-TcProject -ExpectedProject 'Legacy' -WarningAction SilentlyContinue
Check 'M1 B: -ExpectedProject Legacy -> PROJECT_SKIPPED_BY_CONFIGURATION (not EXPECTED_PROJECT_DISABLED)' ($r.error.code -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $r.data.disabledCheckError -match 'one to one') (J $r.error)
# an entry matching two tree items (case-only duplicates)
Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @((T 'plc' $false), (T 'demo' $true), (T 'DEMO' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
# round 6 review: the one entry covers one node only, the enabled DEMO is missing (it was taken as covered before)
Check 'M1: an entry matching two tree items -> fail closed' ((Status $r) -eq 'plc=built/False,demo=skipped/False,DEMO=missing/False' -and $r.data.completeBuild -eq $false -and $r.data.disabledCheckError -match "entry 'Demo\\demo\\demo.plcproj' matches 2") "$(Status $r) $($r.data.disabledCheckError)"
# no disabled node at all: no one-to-one check, no disabledCheckError. PR #362 final review item 2: an enabled node with another file name and
# no readable .plcproj path (Main, file Legacy.plcproj) is no longer covered by the leftover entry: nothing ties Legacy.plcproj to Main (it was
# complete before). With its path (ProduceXml ProjectPath, absolute on 4026 + VS2022) it is matched by path (R6e, plc).
Set-Scenario @((P 'plc' $true), (P 'Legacy' $true)) @((T 'plc' $false), (T 'Main' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'no disabled node -> no disabledCheckError; Main without path is missing, not complete' ($null -eq $r.data.PSObject.Properties['disabledCheckError'] -and $r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Main') (J $r.data)

# --- S2: Get-TcPlcProjectList returns nothing -> every entry enabled, old behaviour
Reset-State
Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @()
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'empty PLC list -> all enabled, demo skipped, PROJECT_SKIPPED_BY_CONFIGURATION, no disabledCheckError' ((Status $r) -eq 'plc=built/False,demo=skipped/False' -and $r.data.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $r.data.completeBuild -eq $false -and $null -eq $r.data.PSObject.Properties['disabledCheckError']) "$(Status $r)"
# --- S2: IDE_CRASHED / IDE_MODAL_DIALOG from the PLC list -> error, build not started
foreach ($code in 'IDE_CRASHED', 'IDE_MODAL_DIALOG') {
    Reset-State
    Set-Scenario @((P 'plc' $true), (P 'demo' $false)) @((T 'plc' $false), (T 'demo' $true)) "${code}: the IDE is gone (unit mock)"
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check "PLC list throws $code -> success false, build not started, nothing recorded" ((-not $r.success) -and $r.error.message -match $code -and -not (Get-BuildStarted) -and $null -eq (Get-Entry)) (J $r)
}


# --- match by .plcproj path (PLC node ProduceXml PlcProjectDef/ProjectPath, Get-TcPlcProjectList projectFile)
$slnDir = Split-Path -Parent $sln
function TF([string]$Name, [bool]$Disabled, [string]$File) { @{ name = $Name; disabled = $Disabled; file = $File } }
# swapped names: enabled node 'Main' uses Legacy.plcproj, disabled node 'Legacy' uses Main.plcproj.
# By name the enabled Legacy.plcproj would be marked disabled (false success); by path it is not.
Reset-State
Set-Scenario @((PU 'Legacy' $false 'Main\Legacy.plcproj'), (PU 'Main' $true 'Legacy\Main.plcproj')) `
             @((TF 'Main' $false (Join-Path $slnDir 'Main\Legacy.plcproj')), (TF 'Legacy' $true (Join-Path $slnDir 'Legacy\Main.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'path: swapped names -> enabled Legacy.plcproj skipped, disabled Main.plcproj built + disabled' ((Status $r) -eq 'Legacy=skipped/False,Main=built/True' -and $d.disabledMatchBy -eq 'path' -and @($d.disabledProjects).Count -eq 0) "$(Status $r) by=$($d.disabledMatchBy)"
Check 'path: swapped names -> completeBuild false + PROJECT_SKIPPED_BY_CONFIGURATION for Legacy, no disabledCheckError' ($d.completeBuild -eq $false -and $d.warningCode -eq 'PROJECT_SKIPPED_BY_CONFIGURATION' -and (@($d.skippedProjects) -join ',') -eq 'Legacy' -and $null -eq $d.PSObject.Properties['disabledCheckError']) (J $d.warningCodes)
# path match, issue shape: disabled + skipped by path -> complete
Reset-State
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'demo' $false 'demo\demo.plcproj')) `
             @((TF 'plc' $false (Join-Path $slnDir 'PLC\PLC.PLCPROJ')), (TF 'demo' $true (Join-Path $slnDir 'demo\..\demo\demo.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'path: case-insensitive + GetFullPath -> demo disabled, completeBuild true, by path' ((Status $r) -eq 'plc=built/False,demo=disabled/True' -and $r.data.completeBuild -eq $true -and $r.data.disabledMatchBy -eq 'path') "$(Status $r) by=$($r.data.disabledMatchBy)"
# a PLC node without ProjectPath -> back to the name match
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'demo' $false 'demo\demo.plcproj')) `
             @((TF 'plc' $false $null), (TF 'demo' $true (Join-Path $slnDir 'demo\demo.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'path: a node without ProjectPath -> name match (disabledMatchBy name)' ((Status $r) -eq 'plc=built/False,demo=disabled/True' -and $r.data.disabledMatchBy -eq 'name') "$(Status $r) by=$($r.data.disabledMatchBy)"
# a node path that matches no entry: PR #362 review of round 13 - no name match across known paths any more (it used to switch every node to the
# name match); demo still matches by path, the plc node (elsewhere\plc.plcproj) pairs with nothing
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'demo' $false 'demo\demo.plcproj')) `
             @((TF 'plc' $false (Join-Path $slnDir 'elsewhere\plc.plcproj')), (TF 'demo' $true (Join-Path $slnDir 'demo\demo.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
# round 6 review: for coverage the node with a path is missing (an entry of another path does not stand in), disabled marking still by name
Check 'path: a node path without entry -> no name match across paths (disabledMatchBy path), that node missing' ($r.data.disabledMatchBy -eq 'path' -and (Status $r) -eq 'plc=built/False,demo=disabled/True,plc=missing/False' -and $r.data.completeBuild -eq $false) "$(Status $r) by=$($r.data.disabledMatchBy)"
# two nodes on one path: PR #362 review of round 13 - ambiguous, fail closed (it used to fall back to the name match)
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'demo' $false 'demo\demo.plcproj')) `
             @((TF 'plc' $false (Join-Path $slnDir 'demo\demo.plcproj')), (TF 'demo' $true (Join-Path $slnDir 'demo\demo.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'path: two nodes on one path -> ambiguous, disabledMatchBy null, disabledCheckError, demo not disabled' ($null -eq $r.data.disabledMatchBy -and $r.data.disabledCheckError -match 'same .plcproj path' -and @($r.data.disabledProjects).Count -eq 0) "by=$($r.data.disabledMatchBy) $($r.data.disabledCheckError)"
# path not one to one AND name not one to one -> fail closed
Set-Scenario @((PU 'PLC' $false 'PLC\PLC.plcproj'), (PU 'PLC' $false 'Line2\PLC.plcproj')) `
             @((TF 'PLC' $true $null), (TF 'Line2' $false (Join-Path $slnDir 'Line2\PLC.plcproj')))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'path and name both ambiguous -> fail closed, disabledMatchBy null, disabledCheckError' ($null -eq $r.data.disabledMatchBy -and $r.data.disabledCheckError -match 'neither by .plcproj path' -and @($r.data.disabledProjects).Count -eq 0 -and $r.data.completeBuild -eq $false) "by=$($r.data.disabledMatchBy) $($r.data.disabledCheckError)"
# 8.3 short path of the node vs the long uniqueName of the entry
$longDir = Join-Path $slnDir 'Long Folder Name For Demo PLC'
$null = New-Item -ItemType Directory -Path $longDir -Force
$longFile = Join-Path $longDir 'DemoProjectWithLongName.plcproj'
Set-Content -LiteralPath $longFile -Value '' -Encoding ASCII
$shortFile = (& cmd.exe /c "for %I in (`"$longFile`") do @echo %~sI" | Select-Object -First 1)
if (-not [string]::IsNullOrWhiteSpace($shortFile)) { $shortFile = $shortFile.Trim() } else { $shortFile = $longFile }
"INFO 8.3 path: $shortFile (equals the long path when 8.3 names are off on this volume)"
Reset-State
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'DemoProjectWithLongName' $false 'Long Folder Name For Demo PLC\DemoProjectWithLongName.plcproj')) `
             @((TF 'plc' $false (Join-Path $slnDir 'plc\plc.plcproj')), (TF 'OtherName' $true $shortFile))
$r = Build-TcProject -WarningAction SilentlyContinue
Check '8.3 node path matches the long entry path (by path, the names differ)' ((Status $r) -eq 'plc=built/False,DemoProjectWithLongName=disabled/True' -and $r.data.disabledMatchBy -eq 'path' -and $r.data.completeBuild -eq $true) "$(Status $r) by=$($r.data.disabledMatchBy) short=$shortFile"

# --- round 5 7-4 / 7-1 / 7-5 (re #345, measured 2026-12-17 on 4026 VS2022, an IDE that had just opened the solution): the
# SolutionContexts of the active configuration listed 2 of the 3 PLC projects (7-4) or none (7-1, 7-5); the build said
# coverageComplete true for the 2. An enabled PLC of the TwinCAT tree without an entry is not proven compiled.
Reset-State
Set-Scenario @((P 'RobustSolutionFramework' $true), (P 'FrameworkUnitTest' $true)) `
             @((T 'ScienTech_Polar2' $false), (T 'RobustSolutionFramework' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'R5 7-4: 2 of 3 PLC projects in SolutionContexts -> coverageComplete false, completeBuild false, codeVerified not true' ($r.success -and $d.coverageComplete -eq $false -and $d.completeBuild -eq $false -and $d.codeVerified -ne $true -and @($d.warningCodes) -contains 'CODE_NOT_VERIFIED') (J $d)
Check 'R5 7-4: the missing PLC is listed (status missing, missingProjects) and the warning names it' ((Status $r) -eq 'RobustSolutionFramework=built/False,FrameworkUnitTest=built/False,ScienTech_Polar2=missing/False' -and (@($d.missingProjects) -join ',') -eq 'ScienTech_Polar2' -and $d.warning -match 'ScienTech_Polar2') "$(Status $r) $($d.warning)"
Check 'R5 7-4: BUILD_REQUIRED recorded' ($null -ne $d.buildRequired -and $null -ne (Get-Entry)) (J $d)
Reset-State
Set-Scenario @() @((T 'ScienTech_Polar2' $false), (T 'RobustSolutionFramework' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'R5 7-1: no PLC project in SolutionContexts, 3 in the tree -> not "no PLC project", all 3 missing, codeVerified null, BUILD_REQUIRED recorded' ($r.success -and $d.completeBuild -eq $false -and $null -eq $d.codeVerified -and (@($d.missingProjects) -join ',') -eq 'ScienTech_Polar2,RobustSolutionFramework,FrameworkUnitTest' -and $d.warning -notmatch 'has no PLC project' -and $null -ne (Get-Entry)) (J $d)
# by path: the node knows its .plcproj and no entry has that path -> missing, even with an unclaimed entry left
$slnDir2 = Split-Path -Parent $sln
Reset-State
Set-Scenario @((PU 'plc' $true 'plc\plc.plcproj'), (PU 'other' $true 'other\other.plcproj')) `
             @((@{ name = 'plc'; disabled = $false; file = (Join-Path $slnDir2 'plc\plc.plcproj') }), (@{ name = 'Line2'; disabled = $false; file = (Join-Path $slnDir2 'Line2\Line2.plcproj') }))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'R5: an enabled node whose .plcproj path has no entry -> missing (an entry of another path does not stand in)' ($r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Line2') "$(Status $r)"
# a disabled PLC without an entry does not count
Reset-State
Set-Scenario @((P 'plc' $true)) @((T 'plc' $false), (T 'demo' $true))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'R5: a disabled PLC without an entry -> not missing, complete' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0) "$(Status $r)"
# the PLC tree cannot be read: whether every PLC is in the list is not known -> not complete
Reset-State
Set-Scenario @((P 'plc' $true)) @((T 'plc' $false)) 'TIPC not readable (unit mock)'
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'R5: PLC tree not readable -> coverageComplete false, completeBuild false (not known whether a PLC is missing)' ($r.success -and $r.data.coverageComplete -eq $false -and $r.data.completeBuild -eq $false -and $r.data.disabledCheckError -match 'TIPC not readable') (J $r.data)
# -ExpectedProject that is only in the tree: not "not in the solution"; after the build it is not confirmed
Reset-State
Set-Scenario @((P 'plc' $true)) @((T 'plc' $false), (T 'late' $false))
$r = Build-TcProject -ExpectedProject 'late' -WarningAction SilentlyContinue
Check 'R5: -ExpectedProject of a missing PLC -> BUILD_COVERAGE_UNKNOWN after the build' ((-not $r.success) -and $r.error.code -eq 'BUILD_COVERAGE_UNKNOWN') (J $r.error)

# --- round 6 review item 1 (re #345): the node/entry match must not let one entry stand in for two nodes.
# E = SolutionContexts entry (name, uniqueName relative to the .sln), N = PLC tree node (name, disabled, projectFile).
function E([string]$Name, [string]$Unique) { [PSCustomObject]@{ name = $Name; uniqueName = $Unique } }
function N([string]$Name, [bool]$Disabled, [string]$File) { [PSCustomObject]@{ name = $Name; disabled = $Disabled; projectFile = $(if ($File) { Join-Path $slnDir2 $File } else { $null }) } }
function Missing($Entries, $Nodes) { (@(& $mod { param($e, $n, $s) Find-TcPlcNodesWithoutCoverage -Entries $e -PlcList $n -SolutionPath $s } @($Entries) @($Nodes) $sln | ForEach-Object { $_.name })) -join ',' }
# a: Line2 knows its path B\Line2.plcproj, no entry has it; the only entry is Line1's, whose file is also named Line2.plcproj
$m = Missing @((E 'Line2' 'A\Line2.plcproj')) @((N 'Line1' $false 'A\Line2.plcproj'), (N 'Line2' $false 'B\Line2.plcproj'))
Check 'R6a a node with a path takes only the entry of that path (no name fallback onto an entry of another path) -> Line2 missing' ($m -eq 'Line2') "missing='$m'"
# b: one entry, two nodes without path whose names both match it
$m = Missing @((E 'plc' 'plc\plc.plcproj')) @((N 'plc' $false $null), (N 'PLC' $false $null))
Check 'R6b one entry matched by name covers one node only -> the second is missing' ($m -eq 'PLC') "missing='$m'"
# c: the entry Sim (no name match) is not lent to the enabled Machine; neither node knows its path (the disabled SimPLC is never missing)
$m = Missing @((E 'Sim' 'Sim\Sim.plcproj')) @((N 'Machine' $false $null), (N 'SimPLC' $true $null))
Check 'R6c a leftover entry does not cover an enabled node without path -> Machine missing' ($m -eq 'Machine') "missing='$m'"
# d: the name match finds an entry that a path match used already (the name node listed first)
$m = Missing @((E 'Line1' 'Line1\Line1.plcproj')) @((N 'Line1' $false $null), (N 'Main' $false 'Line1\Line1.plcproj'))
Check 'R6d the name match skips an entry a path match took -> Line1 missing' ($m -eq 'Line1') "missing='$m'"
# still covered: path case / ..\ differences, a disabled node with a path. PR #362 final review item 2: the leftover entry x\Other.plcproj no longer
# covers Legacy (no path, no entry of its name): nothing ties it to Legacy, it may be another PLC -> Legacy missing (it used to be counted covered)
$m = Missing @((E 'plc' 'PLC\PLC.PLCPROJ'), (E 'demo' 'demo\demo.plcproj'), (E 'x' 'x\Other.plcproj')) @((N 'plc' $false 'plc\..\plc\plc.plcproj'), (N 'demo' $true 'demo\demo.plcproj'), (N 'Legacy' $false $null))
Check 'R6e path case and ..\ still match; a leftover entry does not cover a node without path -> Legacy missing' ($m -eq 'Legacy') "missing='$m'"
# through Build-TcProject: case a gives completeBuild false and names Line2
Reset-State
Set-Scenario @((PU 'Line2' $true 'A\Line2.plcproj')) @((@{ name = 'Line1'; disabled = $false; file = (Join-Path $slnDir2 'A\Line2.plcproj') }), (@{ name = 'Line2'; disabled = $false; file = (Join-Path $slnDir2 'B\Line2.plcproj') }))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'R6a Build-TcProject: completeBuild false, missingProjects Line2' ($r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Line2') "$(Status $r)"

# PR #362 final review item 2: Line2 has a readable name but no usable .plcproj path; the configuration has Line1 and OtherPLC (a PLC of another
# TwinCAT project), not Line2. The entry nobody claimed must not stand in for Line2 by count: Line2 is missing, the build is not complete.
Reset-State
Set-Scenario @((P 'Line1' $true), (P 'OtherPLC' $true)) @((T 'Line1' $false), (T 'Line2' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'R6f Build-TcProject: an unrelated leftover entry (OtherPLC) does not cover Line2 -> completeBuild false, missingProjects Line2' ($r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Line2' -and $r.data.coverageComplete -ne $true) "$(Status $r) | complete=$($r.data.completeBuild) coverage=$($r.data.coverageComplete) missing=$(@($r.data.missingProjects) -join ',')"
$m = Missing @((E 'Line1' 'Line1\Line1.plcproj'), (E 'OtherPLC' 'Other\OtherPLC.plcproj')) @((N 'Line1' $false $null), (N 'Line2' $false $null))
Check 'R6g Find-TcPlcNodesWithoutCoverage: a node without path and without an entry of its name is missing, leftover entries are not counted' ($m -eq 'Line2') "missing='$m'"

# re #345 round 10 (7-2, measured 2026-12-19, a new IDE 76140 built right after the solution opened): SolutionContexts AND the PLC tree both
# lacked RobustSolutionFramework; the build said completeBuild true with 2 of 3 PLCs. The .tsproj on disk (the .sln references it) lists all 3:
# it is the source that does not depend on the IDE. The real Build-TcProject reads the real .sln / .tsproj; only the IDE reads are mocked.
$tsDir = Join-Path $slnDir2 'Demo'
$null = New-Item -ItemType Directory -Path $tsDir -Force
$tsproj = Join-Path $tsDir 'Demo.tsproj'
function Write-Tsproj([string[]]$Plcs, [string]$Raw = $null) {
    $body = if (-not [string]::IsNullOrEmpty($Raw)) { $Raw } else {
        '<?xml version="1.0"?><TcSmProject><Project ProjectGUID="{5C8CDEE7-4302-4D5A-8C55-713EAD1B0EDB}"><Plc>' +
        (($Plcs | ForEach-Object { "<Project GUID=`"{00000000-0000-0000-0000-000000000000}`" Name=`"$_`" PrjFilePath=`"$_\$_.plcproj`" AmsPort=`"851`"/>" }) -join '') +
        '</Plc></Project></TcSmProject>' }
    Set-Content -LiteralPath $tsproj -Value $body -Encoding UTF8
    # the .plcproj files are on disk (PR #362 review of round 13: a PrjFilePath that names no file is not verified)
    foreach ($pl in @($Plcs)) { $pf = Join-Path $tsDir "$pl\$pl.plcproj"; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $pf) -Force; Set-Content -LiteralPath $pf -Value '<Project/>' -Encoding UTF8 }
    Set-Content -LiteralPath $sln -Value ('Project("{B1E792BE-AA5F-4E3C-8C82-674BF9C0715B}") = "Demo", "Demo\Demo.tsproj", "{5C8CDEE7-4302-4D5A-8C55-713EAD1B0EDB}"') -Encoding ASCII
}
$three = @('ScienTech_Polar2', 'RobustSolutionFramework', 'FrameworkUnitTest')
Write-Tsproj $three
Reset-State
Set-Scenario @((P 'ScienTech_Polar2' $true), (P 'FrameworkUnitTest' $true)) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
$d = $r.data
Check 'D1 7-2: contexts and PLC tree both lack RobustSolutionFramework, the .tsproj lists it -> missing, completeBuild false, codeVerified null' ($r.success -and $d.completeBuild -eq $false -and $d.coverageComplete -eq $false -and $null -eq $d.codeVerified -and (@($d.missingProjects) -join ',') -eq 'RobustSolutionFramework' -and @($d.tsprojPlcs.plcs).Count -eq 3 -and $null -ne (Get-Entry)) "$(Status $r) | complete=$($d.completeBuild) coverage=$($d.coverageComplete) verified=$($d.codeVerified) missing=$(@($d.missingProjects) -join ',') disk=$(J $d.tsprojPlcs)"
Reset-State
Set-Scenario @((P 'ScienTech_Polar2' $true), (P 'RobustSolutionFramework' $true), (P 'FrameworkUnitTest' $true)) @((T 'ScienTech_Polar2' $false), (T 'RobustSolutionFramework' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'D2 7-1: all 3 in contexts, tree and .tsproj -> complete as before' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0 -and $null -eq $r.data.tsprojPlcs.error) "$(Status $r) disk=$(J $r.data.tsprojPlcs)"
Reset-State
Set-Scenario @((P 'ScienTech_Polar2' $true), (P 'RobustSolutionFramework' $true), (P 'FrameworkUnitTest' $true)) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'D3 the tree lacks a PLC that has a SolutionContexts entry of the same .plcproj path (built): covered, complete' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0) "$(Status $r)"
Write-Tsproj @() '<TcSmProject><Project><Plc>'
Reset-State
Set-Scenario @((P 'ScienTech_Polar2' $true), (P 'FrameworkUnitTest' $true)) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'D4 a .tsproj that is not readable XML proves nothing: not complete, codeVerified null, the error is reported' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'could not be read') "complete=$($r.data.completeBuild) verified=$($r.data.codeVerified) disk=$(J $r.data.tsprojPlcs)"
Set-Content -LiteralPath $sln -Value '' -Encoding ASCII
Remove-Item -LiteralPath $tsproj -Force

# PR #362 review of round 11 (counter-examples of the .tsproj check; real .sln / .tsproj / .xti files, the public Build-TcProject, only the IDE mocked).
# Write-Sln: the .sln references these .tsproj paths (relative to the .sln folder); Write-Ts: a .tsproj with <Plc><Project .../> elements (raw XML)
function Write-Sln([string[]]$Refs) {
    $lines = @($Refs | ForEach-Object { "Project(`"{B1E792BE-AA5F-4E3C-8C82-674BF9C0715B}`") = `"$([IO.Path]::GetFileNameWithoutExtension($_))`", `"$_`", `"{5C8CDEE7-4302-4D5A-8C55-713EAD1B0EDB}`"" })
    Set-Content -LiteralPath $sln -Value $lines -Encoding ASCII
}
function Write-Ts([string]$Rel, [string]$PlcXml, [switch]$NoFiles) {
    $f = Join-Path $slnDir2 $Rel
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $f) -Force
    Set-Content -LiteralPath $f -Value ('<?xml version="1.0"?><TcSmProject><Project><Plc>' + $PlcXml + '</Plc></Project></TcSmProject>') -Encoding UTF8
    # the .plcproj of every PrjFilePath is written too (a real project has them; -NoFiles: a counter-example without them)
    if (-not $NoFiles) {
        foreach ($m in [regex]::Matches($PlcXml, 'PrjFilePath="([^"]+)"')) {
            try { $pf = Join-Path (Split-Path -Parent $f) ($m.Groups[1].Value.TrimEnd('\', '/')); $null = New-Item -ItemType Directory -Path (Split-Path -Parent $pf) -Force; Set-Content -LiteralPath $pf -Value '<Project/>' -Encoding UTF8 } catch { }
        }
    }
}
function TN([string]$Name, [string]$Rel) { @{ name = $Name; disabled = $false; file = $(if ($Rel) { Join-Path $slnDir2 $Rel } else { $null }) } }
function Show($r) { "$(Status $r) | complete=$($r.data.completeBuild) verified=$($r.data.codeVerified) missing=$(@($r.data.missingProjects) -join ',') disk=$(J $r.data.tsprojPlcs)" }
$r11Files = @()
# E1: two .tsproj, each with a PLC named Main (A\Main\Main.plcproj, B\Main\Main.plcproj); the tree and the contexts have only A's
Write-Sln @('A\A.tsproj', 'B\B.tsproj')
Write-Ts 'A\A.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
Write-Ts 'B\B.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
$r11Files += 'A', 'B'
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj')) @((TN 'Main' 'A\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E1 two .tsproj with a PLC Main each, tree and contexts only A''s: B''s Main is missing (a name does not stand in for another path), not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# E2: one .tsproj, its Main is C\Main\Main.plcproj; the tree item Main and the entry are Other\Main.plcproj
Write-Sln @('C\C.tsproj')
Write-Ts 'C\C.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
$r11Files += 'C'
Reset-State
Set-Scenario @((PU 'Main' $true 'Other\Main.plcproj')) @((TN 'Main' 'Other\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E2 the .tsproj''s Main has another .plcproj path than the tree item Main: missing, not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# E3: the .sln does not exist
Reset-State
Set-Scenario @((P 'plc' $true)) @((T 'plc' $false))
& $mod { param($s) $script:TcSolutionPath = $s } (Join-Path $slnDir2 'absent.sln')
$r = Build-TcProject -WarningAction SilentlyContinue
& $mod { param($s) $script:TcSolutionPath = $s } $sln
Check 'E3 the .sln does not exist: the PLC projects on disk are not known -> codeVerified null, not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'sln') (Show $r)
# E4: the .sln references D.tsproj (ScienTech_Polar2, FrameworkUnitTest) and E.tsproj, which is not on disk (RobustSolutionFramework would be in it)
Write-Sln @('D\D.tsproj', 'E\E.tsproj')
Write-Ts 'D\D.tsproj' '<Project Name="ScienTech_Polar2" PrjFilePath="ScienTech_Polar2\ScienTech_Polar2.plcproj"/><Project Name="FrameworkUnitTest" PrjFilePath="FrameworkUnitTest\FrameworkUnitTest.plcproj"/>'
$r11Files += 'D'
Reset-State
Set-Scenario @((PU 'ScienTech_Polar2' $true 'D\ScienTech_Polar2\ScienTech_Polar2.plcproj'), (PU 'FrameworkUnitTest' $true 'D\FrameworkUnitTest\FrameworkUnitTest.plcproj')) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E4 one of the two .tsproj the .sln references is not on disk: not complete, codeVerified null, the reference named' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'E\.tsproj') (Show $r)
# E5: two embedded PLCs and RobustSolutionFramework in an independent file (<Project File="RobustSolutionFramework.xti"/>, _Config\PLC\, measured
# 2026-11-01 phase3-probe question 20); the tree and the contexts lack it
$xtiTs = '<Project Name="ScienTech_Polar2" PrjFilePath="ScienTech_Polar2\ScienTech_Polar2.plcproj"/><Project File="RobustSolutionFramework.xti"/><Project Name="FrameworkUnitTest" PrjFilePath="FrameworkUnitTest\FrameworkUnitTest.plcproj"/>'
Write-Sln @('F\F.tsproj')
Write-Ts 'F\F.tsproj' $xtiTs
$xti = Join-Path $slnDir2 'F\_Config\PLC\RobustSolutionFramework.xti'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $xti) -Force
Set-Content -LiteralPath $xti -Value '<?xml version="1.0"?><TcSmItem><Project GUID="{D1F70DB5-3536-488A-83E6-E4C0D6DDBD8B}" Name="RobustSolutionFramework" PrjFilePath="..\..\RobustSolutionFramework\RobustSolutionFramework.plcproj" AmsPort="852"/></TcSmItem>' -Encoding UTF8
$r11Files += 'F'
# the .plcproj the .xti names is on disk (a PrjFilePath that is not on disk is F3)
$plcF = Join-Path $slnDir2 'F\RobustSolutionFramework\RobustSolutionFramework.plcproj'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $plcF) -Force
Set-Content -LiteralPath $plcF -Value '<Project/>' -Encoding UTF8
Reset-State
Set-Scenario @((PU 'ScienTech_Polar2' $true 'F\ScienTech_Polar2\ScienTech_Polar2.plcproj'), (PU 'FrameworkUnitTest' $true 'F\FrameworkUnitTest\FrameworkUnitTest.plcproj')) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E5 a PLC in an independent .xti, missing from tree and contexts: read from the .xti, missing, not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'RobustSolutionFramework' -and @($r.data.tsprojPlcs.plcs).Count -eq 3) (Show $r)
# E5b: the same, the .xti cannot be read (not on disk): not verified, never left out
Remove-Item -LiteralPath $xti -Force
Reset-State
Set-Scenario @((PU 'ScienTech_Polar2' $true 'F\ScienTech_Polar2\ScienTech_Polar2.plcproj'), (PU 'FrameworkUnitTest' $true 'F\FrameworkUnitTest\FrameworkUnitTest.plcproj')) @((T 'ScienTech_Polar2' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E5b the independent .xti of a PLC cannot be read: codeVerified null, not complete, the .xti named' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'RobustSolutionFramework\.xti') (Show $r)
# E6 (control): the three PLCs (one of them .xti) all in tree and contexts -> complete
Set-Content -LiteralPath $xti -Value '<?xml version="1.0"?><TcSmItem><Project Name="RobustSolutionFramework" PrjFilePath="..\..\RobustSolutionFramework\RobustSolutionFramework.plcproj"/></TcSmItem>' -Encoding UTF8
Reset-State
Set-Scenario @((PU 'ScienTech_Polar2' $true 'F\ScienTech_Polar2\ScienTech_Polar2.plcproj'), (PU 'RobustSolutionFramework' $true 'F\RobustSolutionFramework\RobustSolutionFramework.plcproj'), (PU 'FrameworkUnitTest' $true 'F\FrameworkUnitTest\FrameworkUnitTest.plcproj')) @((T 'ScienTech_Polar2' $false), (T 'RobustSolutionFramework' $false), (T 'FrameworkUnitTest' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'E6 control: all three (one in an .xti) in tree and contexts -> complete' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0 -and $null -eq $r.data.tsprojPlcs.error) (Show $r)
# F (PR #362 review of round 12): the tree item and the entry of one PLC are one witness, not two; a path the disk gives must resolve.
# F1 / F2: E1 / E2 with a tree item without path (the codex variants)
Write-Sln @('A\A.tsproj', 'B\B.tsproj')
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F1 E1 with a tree item without path: A''s entry and the pathless tree item are one PLC, B''s Main is missing, not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
Write-Sln @('C\C.tsproj')
Reset-State
Set-Scenario @((PU 'Main' $true 'Other\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F2 E2 with a tree item without path: the pathless tree item does not override the entry''s other path, C''s Main is missing' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# F3: an .xti names a PrjFilePath that is not on disk; a built Main of another path must not stand in
Write-Sln @('G\G.tsproj')
Write-Ts 'G\G.tsproj' '<Project File="RobustSolutionFramework.xti"/>'
$xtiG = Join-Path $slnDir2 'G\_Config\PLC\RobustSolutionFramework.xti'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $xtiG) -Force
Set-Content -LiteralPath $xtiG -Value '<?xml version="1.0"?><TcSmItem><Project Name="RobustSolutionFramework" PrjFilePath="..\..\RobustSolutionFramework\RobustSolutionFramework.plcproj"/></TcSmItem>' -Encoding UTF8
$r11Files += 'G'
Reset-State
Set-Scenario @((PU 'RobustSolutionFramework' $true 'Other\RobustSolutionFramework.plcproj')) @((TN 'RobustSolutionFramework' 'Other\RobustSolutionFramework.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F3 the .xti''s PrjFilePath is not on disk: not verified (the path is not dropped for a name), the .plcproj named' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'RobustSolutionFramework\.plcproj') (Show $r)
# F4 (control): one .tsproj, one entry of the right path, a tree item without path -> complete
Write-Sln @('A\A.tsproj')
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F4 control: one entry of the right path and a tree item without path -> complete' ($r.data.completeBuild -eq $true -and $r.data.codeVerified -eq $true -and @($r.data.missingProjects).Count -eq 0 -and $null -eq $r.data.tsprojPlcs.error) (Show $r)
# F5: A's Main has a path, H's Main gives none (Name only); the tree item and the entry of A must not account for both
Write-Sln @('A\A.tsproj', 'H\H.tsproj')
Write-Ts 'H\H.tsproj' '<Project Name="Main"/>'
$r11Files += 'H'
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj')) @((TN 'Main' 'A\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F5 a second Main on disk without PrjFilePath, one PLC Main (tree item + entry of A) in the IDE: the second is missing' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# F6: a .tsproj PrjFilePath that is not a valid path: not verified, never matched by name
Write-Sln @('J\J.tsproj')
Write-Ts 'J\J.tsproj' '<Project Name="Main" PrjFilePath="Main\Ma|in.plcproj"/>'
$r11Files += 'J'
Reset-State
Set-Scenario @((PU 'Main' $true 'Other\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F6 a PrjFilePath that cannot be resolved: not verified, not matched by name' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and -not [string]::IsNullOrEmpty([string]$r.data.tsprojPlcs.error)) (Show $r)
# F7 (control): an .xti PLC whose .xti gives no PrjFilePath at all, one PLC of that name in the IDE -> matched by its unique name, complete
Set-Content -LiteralPath $xtiG -Value '<?xml version="1.0"?><TcSmItem><Project Name="RobustSolutionFramework"/></TcSmItem>' -Encoding UTF8
Write-Sln @('G\G.tsproj')
Reset-State
Set-Scenario @((PU 'RobustSolutionFramework' $true 'Other\RobustSolutionFramework.plcproj')) @((TN 'RobustSolutionFramework' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F7 control: an .xti without PrjFilePath, the only PLC of its name in the IDE -> complete' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0 -and $null -eq $r.data.tsprojPlcs.error) (Show $r)
# F8: two tree items Main without path, one entry (A), A and B on disk: one tree item has no entry -> missing
Write-Sln @('A\A.tsproj', 'B\B.tsproj')
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj')) @((TN 'Main' ''), (TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F8 two pathless tree items Main and one entry: not complete' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and @($r.data.missingProjects).Count -ge 1) (Show $r)
# F9: embedded Main and an .xti Main of another (existing) path in one .tsproj; the IDE has one Main (entry of the embedded one, pathless tree item)
Write-Sln @('K\K.tsproj')
Write-Ts 'K\K.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/><Project File="Main2.xti"/>'
$xtiK = Join-Path $slnDir2 'K\_Config\PLC\Main2.xti'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $xtiK) -Force
$plcK = Join-Path $slnDir2 'K\X\Main.plcproj'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $plcK) -Force
Set-Content -LiteralPath $plcK -Value '<Project/>' -Encoding UTF8
Set-Content -LiteralPath $xtiK -Value '<?xml version="1.0"?><TcSmItem><Project Name="Main" PrjFilePath="..\..\X\Main.plcproj"/></TcSmItem>' -Encoding UTF8
$r11Files += 'K'
Reset-State
Set-Scenario @((PU 'Main' $true 'K\Main\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F9 an embedded Main and an .xti Main of another path, one Main in the IDE: the .xti one is missing' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# F10: a disabled pathless tree item Main whose entry is Other\Main.plcproj; the .tsproj's Main is C\Main\Main.plcproj -> missing
Write-Sln @('C\C.tsproj')
Reset-State
Set-Scenario @((PU 'Main' $false 'Other\Main.plcproj')) @(@{ name = 'Main'; disabled = $true; file = $null })
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'F10 a disabled pathless tree item paired with an entry of another path does not account for the .tsproj''s Main' ($r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# G (PR #362 review of round 13): one match (Get-TcPlcEntryPairing) for the Disabled state, the tree coverage and the disk; known paths that
# differ never pair, whatever the names (no built / skipped / disabled state across paths); a PrjFilePath must name an existing file.
function TD([string]$Name, [string]$Rel) { $t = TN $Name $Rel; $t.disabled = $true; $t }
function Xti([string]$TsRel, [string]$XtiName, [string]$Body) {
    $x = Join-Path (Split-Path -Parent (Join-Path $slnDir2 $TsRel)) "_Config\PLC\$XtiName"
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $x) -Force
    Set-Content -LiteralPath $x -Value ('<?xml version="1.0"?><TcSmItem>' + $Body + '</TcSmItem>') -Encoding UTF8
}
function PlcFile([string]$Rel) { $pf = Join-Path $slnDir2 $Rel; $null = New-Item -ItemType Directory -Path (Split-Path -Parent $pf) -Force; Set-Content -LiteralPath $pf -Value '<Project/>' -Encoding UTF8 }
# G1 (codex r13 blocker): A\Main disabled tree item, B\Main has the only Main entry (not built); Extra built. A's Disabled state must not reach B.
Write-Sln @('A\A.tsproj', 'B\B.tsproj')
Write-Ts 'A\A.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
Write-Ts 'B\B.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
Reset-State
Set-Scenario @((PU 'Main' $false 'B\Main\Main.plcproj'), (PU 'Extra' $true 'Extra\Extra.plcproj')) @((TD 'Main' 'A\Main\Main.plcproj'), (TN 'Extra' 'Extra\Extra.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G1 a disabled A\Main does not lend its Disabled state to B\Main (another path): B stays skipped, not complete' ($r.data.completeBuild -eq $false -and (@($r.data.skippedProjects) -join ',') -eq 'Main' -and @($r.data.disabledProjects).Count -eq 0) (Show $r)
# G2 (codex r13 major): an embedded PrjFilePath that names no file; a leftover built entry of that path must not verify it
Write-Sln @('A\A.tsproj')
Write-Ts 'A\A.tsproj' '<Project Name="Main" PrjFilePath="Gone\Main.plcproj"/>' -NoFiles
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Gone\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G2 an embedded PrjFilePath that is not on disk: not verified, the path named' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'Gone') (Show $r)
# G3 (codex r13 minor): a trailing slash on the PrjFilePath of an .xti and of an embedded PLC: both found
Write-Sln @('K\K.tsproj')
Write-Ts 'K\K.tsproj' '<Project File="Main2.xti"/>'
PlcFile 'K\X\Main.plcproj'
Xti 'K\K.tsproj' 'Main2.xti' '<Project Name="Main" PrjFilePath="..\..\X\MAIN.plcproj\"/>'
Reset-State
Set-Scenario @((PU 'Main' $true 'K\X\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G3 an .xti PrjFilePath with a trailing slash names the existing file -> complete' ($r.data.completeBuild -eq $true -and $null -eq $r.data.tsprojPlcs.error) (Show $r)
Write-Ts 'K\K.tsproj' '<Project Name="Main" PrjFilePath=".\X\MAIN.plcproj\"/>'
Reset-State
Set-Scenario @((PU 'Main' $true 'K\X\Main.plcproj')) @((TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G3b an embedded PrjFilePath with a trailing slash -> complete (as the .xti one)' ($r.data.completeBuild -eq $true -and $null -eq $r.data.tsprojPlcs.error) (Show $r)
# G4: two Main (A, B), A disabled (tree item and entry by path, skipped), B built: the Disabled state stays on A -> complete
Write-Sln @('A\A.tsproj', 'B\B.tsproj')
Write-Ts 'A\A.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
Reset-State
Set-Scenario @((PU 'Main' $false 'A\Main\Main.plcproj'), (PU 'Main' $true 'B\Main\Main.plcproj')) @((TD 'Main' 'A\Main\Main.plcproj'), (TN 'Main' 'B\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G4 control: two Main, A disabled + skipped, B built, both by path -> A disabled, complete' ($r.data.completeBuild -eq $true -and (Status $r) -eq 'Main=disabled/True,Main=built/False' -and $r.data.disabledMatchBy -eq 'path') (Show $r)
# G5: the same, the disabled tree item has no path: which Main is disabled is not known -> no Disabled state, not complete
Reset-State
Set-Scenario @((PU 'Main' $false 'A\Main\Main.plcproj'), (PU 'Main' $true 'B\Main\Main.plcproj')) @((TD 'Main' ''), (TN 'Main' 'B\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G5 two Main, the disabled one without path: ambiguous, A stays skipped, not complete' ($r.data.completeBuild -eq $false -and (Status $r) -eq 'Main=skipped/False,Main=built/False' -and $r.data.disabledCheckError -match "disabled PLC 'Main' matches 2") (Show $r)
# G6: two Main, A disabled by path; the enabled B tree item has no path and B's entry is the only other Main: B pairs by name, complete
Reset-State
Set-Scenario @((PU 'Main' $false 'A\Main\Main.plcproj'), (PU 'Main' $true 'B\Main\Main.plcproj')) @((TD 'Main' 'A\Main\Main.plcproj'), (TN 'Main' ''))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G6 control: two Main, A disabled by path, B enabled without path -> A disabled, B built, complete' ($r.data.completeBuild -eq $true -and (Status $r) -eq 'Main=disabled/True,Main=built/False') (Show $r)
# G7: two Main, B's .plcproj is not on disk; both built in the IDE -> not verified
Write-Ts 'B\B.tsproj' '<Project Name="Main" PrjFilePath="Main\Gone.plcproj"/>' -NoFiles
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj'), (PU 'Main' $true 'B\Main\Gone.plcproj')) @((TN 'Main' 'A\Main\Main.plcproj'), (TN 'Main' 'B\Main\Gone.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G7 two Main, B''s .plcproj not on disk (both built in the IDE): not verified' ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match 'Gone') (Show $r)
# G8: G1 with B in an .xti (embedded A disabled, .xti B not built): B stays skipped
Write-Ts 'B\B.tsproj' '<Project File="Main.xti"/>'
PlcFile 'B\Main\Main.plcproj'
Xti 'B\B.tsproj' 'Main.xti' '<Project Name="Main" PrjFilePath="..\..\Main\Main.plcproj"/>'
Reset-State
Set-Scenario @((PU 'Main' $false 'B\Main\Main.plcproj'), (PU 'Extra' $true 'Extra\Extra.plcproj')) @((TD 'Main' 'A\Main\Main.plcproj'), (TN 'Extra' 'Extra\Extra.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'G8 G1 with B in an .xti: A''s Disabled state does not reach B, not complete' ($r.data.completeBuild -eq $false -and (@($r.data.skippedProjects) -join ',') -eq 'Main') (Show $r)
# H (PR #362 review of round 14): a PrjFilePath that is there but names no file once trailing slashes / blanks are cleaned is not "no path":
# not verified, never matched by name to a built Main of another .tsproj (B's entry, the .sln references only A)
Write-Sln @('A\A.tsproj')
$hCases = @(
    @{ id = 'H1'; what = 'embedded PrjFilePath "\"'; ts = '<Project Name="Main" PrjFilePath="\"/>'; xti = $null },
    @{ id = 'H2'; what = '.xti PrjFilePath "//"'; ts = '<Project File="Main.xti"/>'; xti = '<Project Name="Main" PrjFilePath="//"/>' },
    @{ id = 'H3'; what = 'embedded PrjFilePath "  "'; ts = '<Project Name="Main" PrjFilePath="  "/>'; xti = $null },
    @{ id = 'H3b'; what = '.xti PrjFilePath "  "'; ts = '<Project File="Main.xti"/>'; xti = '<Project Name="Main" PrjFilePath="  "/>' },
    @{ id = 'H4'; what = 'embedded PrjFilePath ""'; ts = '<Project Name="Main" PrjFilePath=""/>'; xti = $null }
)
foreach ($hc in $hCases) {
    Write-Ts 'A\A.tsproj' $hc.ts -NoFiles
    if ($null -ne $hc.xti) { Xti 'A\A.tsproj' 'Main.xti' $hc.xti }
    Reset-State
    Set-Scenario @((PU 'Main' $true 'B\Main\Main.plcproj')) @((TN 'Main' ''))
    $r = Build-TcProject -WarningAction SilentlyContinue
    Check "$($hc.id) $($hc.what) names no file: not verified, the PLC named, not matched by name to B's built Main" ($r.data.completeBuild -eq $false -and $null -eq $r.data.codeVerified -and [string]$r.data.tsprojPlcs.error -match "PLC 'Main'") (Show $r)
}
# H5: the same rule on the IDE side: an entry whose uniqueName is only a slash is a known path that matches nothing, not "no path"; the tree item
# A\Main (path) does not take it by name
Write-Ts 'A\A.tsproj' '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>'
Reset-State
Set-Scenario @((PU 'Main' $true '\')) @((TN 'Main' 'A\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'H5 an entry whose uniqueName is "\" is not paired by name with the tree item A\Main: Main missing, not complete' ($r.data.completeBuild -eq $false -and (@($r.data.missingProjects) -join ',') -eq 'Main') (Show $r)
# H6 (control): the entry of A\Main with a trailing slash in its uniqueName still pairs by path -> complete
Reset-State
Set-Scenario @((PU 'Main' $true 'A\Main\Main.plcproj\')) @((TN 'Main' 'A\Main\Main.plcproj'))
$r = Build-TcProject -WarningAction SilentlyContinue
Check 'H6 control: a trailing slash on the entry''s uniqueName still pairs by path -> complete' ($r.data.completeBuild -eq $true -and @($r.data.missingProjects).Count -eq 0) (Show $r)
$r11Files += 'G', 'K', 'X'

# M (PR #362 review of round 13 matrix): one Main on disk (M\Main\Main.plcproj, embedded or in an .xti) and a built Extra; tree item x entry.
# Expected completeBuild per entry kind (same path built, same name other path built, no Main entry, same path skipped): 1 = true.
Write-Sln @('M\M.tsproj')
PlcFile 'M\Main\Main.plcproj'
Xti 'M\M.tsproj' 'Main.xti' '<Project Name="Main" PrjFilePath="..\..\Main\Main.plcproj"/>'
$r11Files += 'M'
$treeKinds = [ordered]@{
    'same path'          = { @((TN 'Main' 'M\Main\Main.plcproj')) }
    'no path'            = { @((TN 'Main' '')) }
    'other path'         = { @((TN 'Main' 'Other\Main.plcproj')) }
    'no Main item'       = { @() }
    'same path disabled' = { @((TD 'Main' 'M\Main\Main.plcproj')) }
    'Alias same path'    = { @((TN 'Alias' 'M\Main\Main.plcproj')) }
}
$entryKinds = @(
    { @((PU 'Main' $true 'M\Main\Main.plcproj')) },
    { @((PU 'Main' $true 'Other\Main.plcproj')) },
    { @() },
    { @((PU 'Main' $false 'M\Main\Main.plcproj')) }
)
$expect = @{ 'same path' = '1000'; 'no path' = '1000'; 'other path' = '0000'; 'no Main item' = '1000'; 'same path disabled' = '1111'; 'Alias same path' = '1000' }
foreach ($fmt in 'embedded', 'xti') {
    Write-Ts 'M\M.tsproj' $(if ($fmt -eq 'embedded') { '<Project Name="Main" PrjFilePath="Main\Main.plcproj"/>' } else { '<Project File="Main.xti"/>' })
    foreach ($tk in $treeKinds.Keys) {
        $row = ''
        foreach ($ek in $entryKinds) {
            Reset-State
            Set-Scenario (@(& $ek) + @((PU 'Extra' $true 'Extra\Extra.plcproj'))) (@(& $treeKinds[$tk]) + @((TN 'Extra' 'Extra\Extra.plcproj')))
            $r = Build-TcProject -WarningAction SilentlyContinue
            $row += $(if ($r.data.completeBuild -eq $true) { '1' } else { '0' })
        }
        Check "M $fmt / $tk : $row (expected $($expect[$tk]))" ($row -eq $expect[$tk]) $row
    }
}
Set-Content -LiteralPath $sln -Value '' -Encoding ASCII
foreach ($d in $r11Files) { Remove-Item -LiteralPath (Join-Path $slnDir2 $d) -Recurse -Force -ErrorAction SilentlyContinue }

# round 6 step 7-3: a missing PLC whose name could not be read is still listed, under its .plcproj (or tree path), never as ''
Reset-State
Set-Scenario @() @((@{ name = ''; disabled = $false; file = (Join-Path $slnDir2 'ScienTech_Polar2\ScienTech_Polar2.plcproj') }), (T 'RobustSolutionFramework' $false), (@{ name = ''; disabled = $false; file = $null }))
$r = Build-TcProject -WarningAction SilentlyContinue
$mp = @($r.data.missingProjects)
Check 'N2 missing PLCs without a name: 3 listed, none empty; the first by its .plcproj path, the one without a path by its tree path' ($mp.Count -eq 3 -and @($mp | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) }).Count -eq 0 -and $mp[0] -like '*ScienTech_Polar2.plcproj' -and $mp[2] -eq 'TIPC^' -and $r.data.completeBuild -eq $false -and $r.data.warning -notmatch 'project\(s\) ,') "$(J $mp) $($r.data.warning)"

# --- round 5 item 3 (re #345): data.buildAutoShow is there on every build that got past the options, also when nothing was changed. 5 of 5 builds of
# round 5 had no such field, so it could not be told whether the options were off already or could not be read.
Reset-State
Set-Scenario @((P 'plc' $true)) @((T 'plc' $false))
$r = Build-TcProject -WarningAction SilentlyContinue
$a = $r.data.buildAutoShow
Check 'AS1 options page not readable (the mock DTE has none): buildAutoShow read false, the error kept, nothing suppressed, restored true' ($null -ne $a -and $a.read -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$a.error) -and @($a.suppressed).Count -eq 0 -and $a.restored -eq $true) (J $r.data.buildAutoShow)
$r = & $mod {
    $realD = ${function:Disable-TcBuildAutoShow}; $realR = ${function:Restore-TcBuildAutoShow}
    function script:Disable-TcBuildAutoShow { param($Dte) [PSCustomObject]@{ read = $true; before = [ordered]@{ ShowOutputWindowBeforeBuild = $false; ShowTaskListAfterBuild = $false }; changed = @(); error = $null } }
    function script:Restore-TcBuildAutoShow { param($Dte, $State) [PSCustomObject]@{ restored = $true; changed = @(); error = $null } }
    try { Build-TcProject -WarningAction SilentlyContinue }
    finally { Set-Item function:script:Disable-TcBuildAutoShow $realD; Set-Item function:script:Restore-TcBuildAutoShow $realR }
}
$a = $r.data.buildAutoShow
Check 'AS2 both options were off already: buildAutoShow read true, before false / false, nothing suppressed, restored true' ($null -ne $a -and $a.read -eq $true -and $a.before.ShowOutputWindowBeforeBuild -eq $false -and $a.before.ShowTaskListAfterBuild -eq $false -and @($a.suppressed).Count -eq 0 -and $a.restored -eq $true) (J $a)
$r = & $mod {
    $realD = ${function:Disable-TcBuildAutoShow}; $realR = ${function:Restore-TcBuildAutoShow}
    function script:Disable-TcBuildAutoShow { param($Dte) [PSCustomObject]@{ read = $true; before = [ordered]@{ ShowOutputWindowBeforeBuild = $true; ShowTaskListAfterBuild = $false }; changed = @('ShowOutputWindowBeforeBuild'); error = $null } }
    function script:Restore-TcBuildAutoShow { param($Dte, $State) [PSCustomObject]@{ restored = $true; changed = @($State.changed); error = $null } }
    try { Build-TcProject -WarningAction SilentlyContinue }
    finally { Set-Item function:script:Disable-TcBuildAutoShow $realD; Set-Item function:script:Restore-TcBuildAutoShow $realR }
}
$a = $r.data.buildAutoShow
Check 'AS3 one option on: suppressed names it, restored true (as before)' ((@($a.suppressed) -join ',') -eq 'ShowOutputWindowBeforeBuild' -and $a.restored -eq $true -and $a.read -eq $true) (J $a)

Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
"failed: $fail"
exit $fail
