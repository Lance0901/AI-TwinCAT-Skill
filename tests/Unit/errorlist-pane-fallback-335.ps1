# Unit: Build pane of the Output window as the fallback of Get-TcBuildErrors when the COM read of the Error List fails (re #335).
# No IDE / runtime: the COM reader, the pane read and SolutionBuild are MOCKED; the pane parsing, the freshness decision and the
# Get-TcBuildErrors decision are the real code. Real-machine numbers (hidden IDE, forced COM timeout): PR body of #335.
#   A  Get-TcBuildPaneLastBuild: the last build of a pane with several builds, a pane without end line, empty text
#   B  Test-TcBuildPaneFresh: BuildState / LastBuildInfo against the end summary (stale pane, running build, no build)
#   C  Get-TcBuildPaneResult: errors / warnings / code / file / line, SA last section only, summary cross-check, warnings note
#   D  Get-TcBuildErrors -Source COM: COM timeout / partial / unavailable -> pane; UNVERIFIED stays; no pane -> the old failure with reason;
#      callers that decide success (Get-TcErrorListSummary) never get it; the screen is never touched
#   powershell.exe -NoProfile -File tests/Unit/errorlist-pane-fallback-335.ps1
# Exit code = number of failed checks.
$ErrorActionPreference = 'Stop'
$tcUnit335OwnDir = $false
if ([string]::IsNullOrWhiteSpace($env:TCAUTO_STATE_DIR)) {
    $env:TCAUTO_STATE_DIR = Join-Path $env:TEMP ("tcauto-unit-335-{0}" -f [guid]::NewGuid().ToString('N'))
    $tcUnit335OwnDir = $true
}
. (Join-Path $PSScriptRoot 'lib\UnitIsolation.ps1') -Caller $PSCommandPath -CallerArgs $PSBoundParameters; if ($null -ne $TcUnitChildExit) { exit $TcUnitChildExit }   # #118: own TCAUTO_STATE_DIR, never the real state
Import-Module (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\TwinCATAutomation.psm1') -Force -WarningAction SilentlyContinue
$mod = Get-Module TwinCATAutomation
$fail = 0
function Check([string]$Name, [bool]$Ok, [string]$Detail) {
    if ($Detail.Length -gt 600) { $Detail = $Detail.Substring(0, 600) }
    "{0} {1} {2}" -f $(if ($Ok) { 'PASS' } else { 'FAIL' }), $Name, $Detail
    if (-not $Ok) { $script:fail++ }
}
function J($o) { $o | ConvertTo-Json -Compress -Depth 6 }

# panes
$sep = '========== Build: 1 succeeded, 0 failed, 0 up-to-date, 0 skipped =========='
$sepFail = '========== Build: 0 succeeded, 1 failed, 0 up-to-date, 0 skipped =========='
$oldBuild = "------ Build started: Application: A.B -------`nC:\p\Old.TcPOU(9) : error: C0046: Identifier 'old' not defined`nBuild complete -- 1 errors, 0 warnings`n$sepFail"
$cleanBuild = "------ Build started: Application: A.B -------`nGenerate code...`nBuild complete -- 0 errors, 2 warnings : Ready for download`n$sep"
$failPane = "------ Build started: Application: A.B -------`nC:\p\Main.TcPOU(209) : error: C0046: Identifier 'a' not defined`nC:\p\FB_X.TcPOU(31) : error: C0018: 'b' is no valid assignment target`nC:\p\Main.TcPOU(210) : warning: C0195: Unused thing`nBuild complete -- 2 errors, 1 warnings`n$sepFail"
# TE1200: two static analysis sections in one build, the Error List keeps the last one
$saPane = @(
    '------ Build started: Application: A.B -------',
    'C:pMain.TcPOU(209) : error: C0046: Identifier ''a'' not defined',
    'Build complete -- 1 errors, 0 warnings',
    'Additional code checks ...',
    'C:pb_x.tcpou(10) : error: sa0001: first section one',
    'c:pb_x.tcpou(11) : error: sa0001: first section two',
    'c:pb_x.tcpou(12) : warning: sa0002: first section warning',
    'additional code checks complete -- 2 errors',
    'additional code checks ...',
    'additional code checks complete -- 2 errors',
    'static analysis...',
    'c:pb_x.tcpou(10) : error: sa0001: first section one',
    'c:pb_x.tcpou(12) : warning: sa0002: first section warning',
    'static analysis complete -- 1 errors, 1 warnings',
    $sepfail) -join "`r`n"
$saok = @(
    '------ build started: application: a.b -------',
    'build complete -- 0 errors, 1 warnings : ready for download',
    'additional code checks ...',
    'c:pb_x.tcpou(10) : error: sa0033: unused variable ''x''',
    'additional code checks complete -- 1 errors',
    'static analysis...',
    'c:pb_x.tcpou(10) : error: sa0033: unused variable ''x''',
    'c:pb_y.tcpou(7) : error: sa0033: unused variable ''y''',
    'c:pb_y.tcpou(3) : warning: c0195: conversion',
    'static analysis complete -- 2 errors, 0 warnings',
    '========== build: 2 succeeded or up-to-date, 0 failed, 0 skipped ==========') -join "`r`n"

try {
    # --- A: last build of the pane ---
    $lb = { param($t) & $mod { param($x) Get-TcBuildPaneLastBuild -Text $x } $t }
    $r = & $lb "$oldBuild`n$cleanBuild"
    Check 'A1 two builds in the pane: the last one only (the old error line is not in it)' ($r.delimited -and $r.builds -eq 2 -and $r.text -match 'Ready for download' -and $r.text -notmatch 'Old\.TcPOU') (J $r)
    $r = & $lb $cleanBuild
    Check 'A2 one build: the whole build, delimited' ($r.delimited -and $r.builds -eq 1 -and $r.text -match 'Build complete') (J $r)
    $r = & $lb "$cleanBuild`n------ Build started: Application: A.B -------`nGenerate code..."
    Check 'A3 lines of a build that started after the last end line are dropped' ($r.text -notmatch 'Generate code\.\.\.$' -or $r.text -notmatch 'Build started.*\n.*Generate code\.\.\.\s*$') (J $r)
    $r = & $lb "Generate code...`nBuild complete -- 0 errors, 0 warnings"
    Check 'A4 PLC compiler only (no end line): whole text, delimited = $false' (-not $r.delimited -and $r.text -match 'Build complete') (J $r)
    $r = & $lb ''
    Check 'A5 empty text -> empty, not delimited' ($r.text -eq '' -and -not $r.delimited) (J $r)

    # --- B: freshness ---
    $fresh = { param($sum, $st, $fl) & $mod { param($a, $b, $c) Test-TcBuildPaneFresh -Summary $a -State $b -Failed $c } $sum $st $fl }
    $sumPlc0 = [PSCustomObject]@{ found = $true; errors = 0; failedProjects = $null }
    $sumPlc2 = [PSCustomObject]@{ found = $true; errors = 2; failedProjects = $null }
    $sumMs1 = [PSCustomObject]@{ found = $true; errors = $null; failedProjects = 1 }
    $r = & $fresh $sumPlc0 3 0
    Check 'B1 Done, LastBuildInfo 0, PLC summary 0 errors -> fresh' ($r.fresh -and $r.by -match 'plc-summary') (J $r)
    $r = & $fresh $sumPlc2 3 0
    Check 'B2 PLC summary 2 errors but LastBuildInfo 0 (the pane is older than the last build) -> not fresh' (-not $r.fresh -and $r.reason -match '^pane-older-than-last-build') (J $r)
    $r = & $fresh $sumPlc0 3 1
    Check 'B3 PLC summary 0 errors but LastBuildInfo 1 -> not fresh' (-not $r.fresh -and $r.reason -match '^pane-older-than-last-build') (J $r)
    $r = & $fresh $sumMs1 3 1
    Check 'B4 MSBuild summary 1 failed, LastBuildInfo 1 -> fresh' ($r.fresh -and $r.by -match 'msbuild-summary') (J $r)
    $r = & $fresh $sumMs1 3 2
    Check 'B5 MSBuild summary 1 failed, LastBuildInfo 2 -> not fresh' (-not $r.fresh) (J $r)
    $r = & $fresh $sumPlc0 2 0
    Check 'B6 build in progress (BuildState 2) -> not fresh' (-not $r.fresh -and $r.reason -match '^pane-build-in-progress') (J $r)
    $r = & $fresh $sumPlc0 1 0
    Check 'B7 BuildState 1 (no build in this IDE) -> not fresh' (-not $r.fresh -and $r.reason -match '^pane-no-build-in-this-ide') (J $r)
    # unreadable LastBuildInfo: the explicit values path cannot express null, so use the real read against a fake DTE
    & $mod {
        $script:TcDte = [PSCustomObject]@{ Solution = [PSCustomObject]@{ SolutionBuild = [PSCustomObject]@{ BuildState = 3; LastBuildInfo = 1 } } }
        function script:Invoke-TcComRetry { [CmdletBinding()] param([scriptblock]$ScriptBlock, [int]$MaxRetries, [string]$OperationName, [int]$TimeoutSec) if ($OperationName -eq 'Read build output') { return $global:PaneRead }; & $ScriptBlock }
        function script:Get-TcBuildOutputPane { [CmdletBinding()] param($Dte) $global:PaneRead }
    }
    $r = & $mod { Test-TcBuildPaneFresh -Summary ([PSCustomObject]@{ found = $true; errors = 2; failedProjects = $null }) }
    Check 'B8 state read from the IDE (fake DTE: Done, 1 failed) + PLC summary 2 errors -> fresh' ($r.fresh -and $r.buildState -eq 3 -and $r.lastBuildInfo -eq 1) (J $r)

    # --- C: Get-TcBuildPaneResult ---
    $res = { param($h) & $mod { param($x) Get-TcBuildPaneResult @x } $h }
    $r = & $res @{ PaneText = $failPane; State = 3; Failed = 1; ComReason = 'com-read-failed:timeout' }
    Check 'C1 failed build: used, source BuildPane, 2 error lines + 1 warning line, counts = summary' ($r.used -and $r.data.source -eq 'BuildPane' -and $r.data.counts.errors -eq 2 -and $r.data.counts.warnings -eq 1 -and @($r.data.errors).Count -eq 2 -and @($r.data.warnings).Count -eq 1 -and $r.data.paneRead.summaryErrors -eq 2 -and $r.data.paneRead.summaryWarnings -eq 1 -and $r.data.paneRead.warningsMatchSummary -eq $true) (J $r)
    $e0 = $r.data.errors[0]
    Check 'C2 item shape: severity / code / description / file (base name) / line / filePath, project and column null' ($e0.severity -eq 'Error' -and $e0.code -eq 'C0046' -and $e0.description -eq "Identifier 'a' not defined" -and $e0.file -eq 'Main.TcPOU' -and $e0.line -eq 209 -and $e0.filePath -eq 'C:\p\Main.TcPOU' -and $null -eq $e0.project -and $null -eq $e0.column) (J $e0)
    Check 'C3 the data says it is the pane (paneRead.comReason, notes about line / messages) and counts.messages is null' ($r.data.paneRead.comReason -eq 'com-read-failed:timeout' -and (@($r.data.paneRead.notes) -join ' ') -match 'line of the Build pane' -and $null -eq $r.data.counts.messages) (J $r.data.paneRead)
    $r = & $res @{ PaneText = "$oldBuild`n$failPane"; State = 3; Failed = 1 }
    Check 'C4 pane with an older build before it: only the last build counts (2 errors, not 3)' ($r.used -and $r.data.counts.errors -eq 2) (J $r.data.counts)
    $r = & $res @{ PaneText = $saPane; State = 3; Failed = 1 }
    Check 'C5 two static analysis sections: only the last one (SA errors 1, not 3), compile error kept; the note says what was dropped' ($r.used -and $r.data.counts.errors -eq 2 -and @($r.data.errors | Where-Object { $_.code -eq 'SA0001' }).Count -eq 1 -and @($r.data.errors | Where-Object { $_.code -eq 'C0046' }).Count -eq 1 -and $r.data.paneRead.droppedStaticAnalysisLines -eq 3 -and (@($r.data.paneRead.notes) -join ' ') -match 'earlier static analysis section') (J $r)
    $r = & $res @{ PaneText = $saOk; State = 3; Failed = 0 }
    Check 'C5b real shape (measured 4026 + TE1200 Light): compiler summary 0 errors, 2 SA errors in the last section (the build succeeded, the list has them): used, errors 2 = the SA end line, warning 1, compiler warnings 0 vs summary 1 -> noted' ($r.used -and $r.data.counts.errors -eq 2 -and @($r.data.errors | Where-Object { $_.code -eq 'SA0033' }).Count -eq 2 -and $r.data.paneRead.droppedStaticAnalysisLines -eq 1 -and $r.data.paneRead.staticAnalysisLastSectionOnly -eq $true) (J $r)
    $r = & $res @{ PaneText = ($saOk -replace 'Static analysis complete -- 2 errors', 'Static analysis complete -- 5 errors'); State = 3; Failed = 0 }
    Check 'C5c the SA section end line says 5, the pane has 2 SA lines: not used' (-not $r.used -and $r.reason -match '^pane-errors-differ-from-summary: 2 static analysis') (J $r)
    $r = & $res @{ PaneText = $failPane; State = 3; Failed = 0 }
    Check 'C6 LastBuildInfo 0 against a pane that says 2 errors: not used (pane is not the last build)' (-not $r.used -and $r.reason -match '^pane-older-than-last-build') (J $r)
    $r = & $res @{ PaneText = ($failPane -replace '(?m)^C:\\p\\FB_X.*\r?\n', ''); State = 3; Failed = 1 }
    Check 'C7 summary says 2 errors but the pane has 1 error line: not used (never a list that does not add up)' (-not $r.used -and $r.reason -match '^pane-errors-differ-from-summary') (J $r)
    $r = & $res @{ PaneText = "Generate code...`nsomething else"; State = 3; Failed = 0 }
    Check 'C8 no end summary: not used (pane-no-summary)' (-not $r.used -and $r.reason -match '^pane-no-summary') (J $r)
    $r = & $res @{ PaneText = $cleanBuild; State = 3; Failed = 0 }
    Check 'C9 clean build: used, 0 errors, 0 warning lines against "2 warnings" in the summary -> counts follow the lines, warningsMatchSummary = false + note' ($r.used -and $r.data.counts.errors -eq 0 -and $r.data.paneRead.warningsMatchSummary -eq $false -and (@($r.data.paneRead.notes) -join ' ') -match 'end summary says 2') (J $r.data.paneRead)
    $r = & $res @{ PaneText = $cleanBuild; State = 3; Failed = 0; ExpectErrors = $true }
    Check 'C10 -ExpectErrors and a pane without an error line: not used' (-not $r.used -and $r.reason -match '^pane-expected-errors-none') (J $r)
    $r = & $res @{ PaneText = $failPane; State = 3; Failed = 1; IncludeWarnings = $false }
    Check 'C11 -IncludeWarnings:$false: no data.warnings, counts.warnings from the summary' ($null -eq $r.data.PSObject.Properties['warnings'] -and $r.data.counts.warnings -eq 1) (J $r.data.counts)
    $msbuildOnly = "1>------ Build started: Project: A, Configuration: Release x64 ------`n1>C:\p\Main.TcPOU(40,3): error C0046: Identifier 'z' not defined`n========== Build: 0 succeeded, 1 failed, 0 up-to-date, 0 skipped =========="
    $r = & $res @{ PaneText = $msbuildOnly; State = 3; Failed = 1 }
    Check 'C12 MSBuild form only (no PLC summary): the failed count decides; error line parsed with its code' ($r.used -and $r.data.counts.errors -eq 1 -and $r.data.errors[0].code -eq 'C0046') (J $r)
    # real 4026 pane shapes (measured 2026-11-29, AxisInterface): a warning without '(line)', a message that continues on the next line
    $real = "Build started at 4:56 AM...`n------ Build started: Application: A.B -------`nC:\p\Basic Function\FB_Json.TcPOU@JsonStrToObj : warning: C0297: Possible Stack Overflow. Stack Size Usage for 'x': 101288 of 49152`nC:\p\Main.TcPOU@Test(17) : warning: C0139: The code 'arAxisCtrl_gb[1].SyncMode.CamProfile;`n' has no effect. Is this the intent?`nBuild complete -- 0 errors, 2 warnings : Ready for download`n`n------ Build started: Project: A, Configuration: Release TwinCAT OS (x64) ------`n========== Build: 2 succeeded or up-to-date, 0 failed, 0 skipped ==========`n========== Build completed at 4:57 AM and took 22.641 seconds =========="
    $r = & $res @{ PaneText = $real; State = 3; Failed = 0 }
    Check 'C16 real pane: warning without (line) counted (line null), the two-line message is one warning, the "Build completed at" line is not an end line: 2 = summary 2' ($r.used -and $r.data.counts.warnings -eq 2 -and $r.data.paneRead.warningsMatchSummary -eq $true -and $null -eq $r.data.warnings[0].line -and $r.data.warnings[1].line -eq 17 -and $r.data.paneRead.buildsInPane -eq 1) (J $r.data.paneRead)
    $r = & $res @{ PaneText = "$failPane`n$real"; State = 3; Failed = 0 }
    Check 'C17 a failed build and then the real (clean) one in the pane: the last one only' ($r.used -and $r.data.counts.errors -eq 0 -and $r.data.paneRead.buildsInPane -eq 2) (J $r.data.paneRead)
    $clean = "Clean started`n========== Clean: 2 succeeded, 0 failed, 0 skipped =========="
    $r = & $res @{ PaneText = $clean; State = 3; Failed = 0 }
    Check 'C18 the output of a Clean is not a build with 0 errors' (-not $r.used -and $r.reason -match '^pane-is-clean-output') (J $r)
    # SA project, broken code (measured 2026-11-29, 4026): the application is compiled twice in one pane, each block with the same errors
    $compile = { param($w) @('------ Build started: Application: A.B -------', 'Typify code...', 'C:\p\Main.TcPOU(166) : error: C0046: Identifier ''a'' not defined', 'C:\p\Main.TcPOU(167) : error: C0018: ''a'' is no valid assignment target', 'C:\p\Main.TcPOU(168) : error: C0032: Cannot convert type', $w, 'Build complete -- 3 errors, 23 warnings : No download possible') }
    $saBroken = (@(& $compile 'C:\p\X.TcPOU(1) : warning: C0195: w1') + @(& $compile 'C:\p\Y.TcPOU(2) : warning: C0195: w2') + @(
        'Static analysis...', 'C:\p\FB_X.TcPOU(10) : error: SA0033: Unused Variable ''x''', 'C:\p\FB_X.TcPOU(11) : error: SA0033: Unused Variable ''y''',
        'Static analysis could not be completed because of build errors -- 2 errors, 0 warnings',
        '------ Build started: Project: A, Configuration: Release ------', 'Error: x', '========== Build: 0 succeeded or up-to-date, 2 failed, 0 skipped ==========', '========== Build completed at 6:43 AM and took 14.537 seconds ==========')) -join "`r`n"
    $r = & $res @{ PaneText = $saBroken; State = 3; Failed = 2 }
    Check 'C19 compiled twice (Static Analysis, broken code): the last compile only: 3 compile errors + 2 SA = 5 (not 8), summary 3 (not 6), 1 compile warning line' ($r.used -and $r.data.counts.errors -eq 5 -and $r.data.paneRead.summaryErrors -eq 3 -and $r.data.paneRead.droppedCompilePasses -eq 1 -and @($r.data.warnings).Count -eq 1 -and (@($r.data.paneRead.notes) -join ' ') -match 'earlier compile pass') (J $r)
    Check 'C20 warnings that the summary counts but the pane does not print (23 vs 1 line): counts.warnings = 23 (the summary), warnings rows 1 + warningsPartial, not matching, warningsNotInPane 22, the note says why and that it is an initial reading' ($r.data.counts.warnings -eq 23 -and $r.data.warningsPartial -eq $true -and $r.data.paneRead.warningsMatchSummary -eq $false -and $r.data.paneRead.warningsNotInPane -eq 22 -and $r.data.paneRead.summaryWarnings -eq 23 -and (@($r.data.paneRead.notes) -join ' ') -match 'prints only those of the objects') (J $r.data.paneRead)
    $twoApps = (@('------ Build started: Application: A.One -------', 'C:\p\A.TcPOU(1) : error: C0046: one', 'Build complete -- 1 errors, 0 warnings', '------ Build started: Application: A.Two -------', 'C:\p\B.TcPOU(1) : error: C0046: two', 'Build complete -- 1 errors, 0 warnings', $sepFail)) -join "`n"
    $r = & $res @{ PaneText = $twoApps; State = 3; Failed = 1 }
    Check 'C21 two different applications in one build: both stay (2 errors, summary 2)' ($r.used -and $r.data.counts.errors -eq 2 -and $r.data.paneRead.summaryErrors -eq 2 -and $r.data.paneRead.droppedCompilePasses -eq 0) (J $r.data.paneRead)
    $r = & $res @{ PaneText = ($saBroken -replace 'could not be completed because of build errors -- 2 errors', 'could not be completed because of build errors -- 9 errors'); State = 3; Failed = 2 }
    Check 'C22 the failed-build SA end line is read: 9 on it against 2 SA lines -> not used' (-not $r.used -and $r.reason -match '^pane-errors-differ-from-summary: 2 static analysis') (J $r)
    # read from the IDE
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1BD8A850-02D1-11D1-BEE7-00A0C913D1F8}'; text = $failPane; error = $null }
    $r = & $res @{}
    Check 'C13 pane read through Get-TcBuildOutputPane (fake DTE Done / 1 failed): used, paneName / paneGuid recorded' ($r.used -and $r.data.paneRead.paneName -eq 'Build' -and $r.data.paneRead.paneGuid -match '1BD8A850') (J $r.data.paneRead)
    $global:PaneRead = [PSCustomObject]@{ status = 'not-found'; text = ''; error = 'no pane' }
    $r = & $res @{}
    Check 'C14 pane not found: not used (pane-unreadable)' (-not $r.used -and $r.reason -match '^pane-unreadable') (J $r)
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1}'; text = '   '; error = $null }
    $r = & $res @{}
    Check 'C15 empty pane: not used (pane-empty)' (-not $r.used -and $r.reason -match '^pane-empty') (J $r)

    # --- D: Get-TcBuildErrors ---
    & $mod {
        $script:TcIdeConnected = $true
        $script:TcIdeProcessId = $PID
        function script:Get-TcErrorListViaCom {
            [CmdletBinding()] param([bool]$IncludeWarnings, [bool]$IncludeMessages, [int]$MaxMs, [int]$CapMs, [switch]$ExpectErrors, [switch]$ZeroErrorsKnown, [AllowNull()][string]$BuildPaneText, [switch]$RequireBuildSummary, [int]$MaxRowsPerSeverity = 0)
            $global:ViaComCalls++
            $global:ViaComResult
        }
        function script:Initialize-TcUiaScanTypes { [CmdletBinding()] param([int]$TimeoutSec) $global:UiaCalls++; $true }
        function script:Invoke-TcUiaScan { [CmdletBinding()] param([scriptblock]$Script, [object[]]$Arguments, [int]$TimeoutSec, [ref]$TimedOut, [ref]$ErrorOut) $global:UiaCalls++; $null }
    }
    $global:ViaComCalls = 0
    $global:UiaCalls = 0
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1BD8A850-02D1-11D1-BEE7-00A0C913D1F8}'; text = $failPane; error = $null }
    $partialRows = [PSCustomObject]@{ reason = 'timeout'; errors = @([PSCustomObject]@{ severity = 'Error' }); warnings = @(); messages = @(); errorsComplete = $false; warningsComplete = $false; messagesComplete = $false; expected = $null; readMs = 1; timing = '' }
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'com-read-failed:timeout'; data = $null; partial = $partialRows; elapsedMs = 5000; flagsRestored = $false; errorListCreated = $false; errorListHidden = $true }
    $r = Get-TcBuildErrors -TimeoutSec 5
    Check 'D1 COM read timed out (3 partial rows): success from the pane, source BuildPane, 2 errors / 1 warning, counts = summary, fallbackReason = the COM reason' ($r.success -and $r.data.source -eq 'BuildPane' -and $r.data.counts.errors -eq 2 -and $r.data.counts.warnings -eq 1 -and $r.data.fallbackReason -match '^com-read-failed:timeout' -and $r.data.paneRead.comPartialRows -eq 1) (J $r)
    Check 'D2 the partial COM rows are not mixed in (data.partial absent), the buttons that COM could not restore are reported (comFlagsRestored = $false)' ($null -eq $r.data.PSObject.Properties['partial'] -and $r.data.comFlagsRestored -eq $false) (J $r.data)
    Check 'D3 no UI Automation (no foreground change): the UIA helpers were never called' ($global:UiaCalls -eq 0) "$($global:UiaCalls)"
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'com-error: IDE busy'; data = $null; partial = $null; elapsedMs = 10; flagsRestored = $true; errorListCreated = $false; errorListHidden = $true }
    $r = Get-TcBuildErrors -TimeoutSec 5
    Check 'D4 COM error (ERRORLIST_UNAVAILABLE) -> pane too, no partial rows' ($r.success -and $r.data.source -eq 'BuildPane' -and $r.data.paneRead.comPartialRows -eq 0) (J $r.data.paneRead)
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'errorlist-create-failed'; data = $null; partial = $null; elapsedMs = 10; flagsRestored = $true; errorListCreated = $false; errorListHidden = $true }
    $r = Get-TcBuildErrors -TimeoutSec 5
    Check 'D5 Error List window cannot be created (hidden IDE without one) -> pane' ($r.success -and $r.data.source -eq 'BuildPane') (J $r.data.paneRead)
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'fewer-errors-than-last-build-summary: x'; data = $null; partial = $null; elapsedMs = 10; flagsRestored = $true; errorListCreated = $false; errorListHidden = $true }
    $r = Get-TcBuildErrors -TimeoutSec 5
    Check 'D6 the list was read but not proven whole (ERRORLIST_UNVERIFIED): the pane does not replace it' (-not $r.success -and $r.error.code -eq 'ERRORLIST_UNVERIFIED' -and $null -eq $r.data.PSObject.Properties['paneFallback']) (J $r.error)
    $global:ViaComResult = [PSCustomObject]@{ accepted = $false; reason = 'com-read-failed:timeout'; data = $null; partial = $partialRows; elapsedMs = 5000; flagsRestored = $true; errorListCreated = $false; errorListHidden = $true }
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1}'; text = "Generate code..."; error = $null }
    $r = Get-TcBuildErrors -TimeoutSec 5
    Check 'D7 pane has no summary: the old failure (ERRORLIST_UNAVAILABLE, partial rows marked partial) + data.paneFallback.used = $false with the reason' (-not $r.success -and $r.error.code -eq 'ERRORLIST_UNAVAILABLE' -and $r.data.partial -eq $true -and $r.data.paneFallback.used -eq $false -and $r.data.paneFallback.reason -match '^pane-no-summary') (J $r.data)
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1}'; text = $failPane; error = $null }
    & $mod { $script:TcBuildErrorsNoPaneFallback = $true }
    $r = Get-TcBuildErrors -TimeoutSec 5
    & $mod { $script:TcBuildErrorsNoPaneFallback = $false }
    Check 'D8 internal callers (the flag Get-TcErrorListSummary sets): the old failure, no paneFallback' (-not $r.success -and $r.error.code -eq 'ERRORLIST_UNAVAILABLE' -and $null -eq $r.data.PSObject.Properties['paneFallback']) (J $r.data)
    $before = $global:ViaComCalls
    $els = & $mod { Get-TcErrorListSummary -TimeoutSec 5 }
    Check 'D9 Get-TcErrorListSummary (Build / Test-TcPlcProject / Save-TcArchive callers) never takes the pane: errorListError stays ERRORLIST_UNAVAILABLE, no rows from the pane' ($els.errorListError -eq 'ERRORLIST_UNAVAILABLE' -and $els.errorListSource -ne 'BuildPane') (J @{ e = $els.errorListError; s = $els.errorListSource })
    $r = Get-TcBuildErrors -TimeoutSec 5 -ExpectErrors
    Check 'D10 -ExpectErrors with a pane that has the errors: still used' ($r.success -and $r.data.counts.errors -eq 2) (J $r.data.counts)
    $global:PaneRead = [PSCustomObject]@{ status = 'read'; name = 'Build'; guid = '{1}'; text = $cleanBuild; error = $null }
    & $mod { $script:TcDte.Solution.SolutionBuild.LastBuildInfo = 0 }
    $r = Get-TcBuildErrors -TimeoutSec 5 -ExpectErrors
    Check 'D11 -ExpectErrors with a clean pane: not used, the old failure' (-not $r.success -and $r.data.paneFallback.reason -match '^pane-expected-errors-none') (J $r.data)

    # --- E: source files never touch the screen ---
    $src = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\..\src\TwinCATAutomation\Private\Get-TcBuildPaneErrors.ps1') -Raw
    $windowCalls = '(?i)(ExecuteCommand|\.Activate\(|\.Visible\s*=|UserControl\s*=|SetForegroundWindow|ShowWindow|SetFocus|\.Show\()'
    Check 'E1 Get-TcBuildPaneErrors.ps1 reads only: no ExecuteCommand / Activate / Visible / UserControl / foreground call' ($src -notmatch $windowCalls) ([regex]::Match($src, $windowCalls).Value)
}
finally {
    if ($tcUnit335OwnDir -and (Test-Path -LiteralPath $env:TCAUTO_STATE_DIR) -and ((Split-Path -Leaf $env:TCAUTO_STATE_DIR) -like 'tcauto-unit-335-*')) {
        Remove-Item -LiteralPath $env:TCAUTO_STATE_DIR -Recurse -Force -ErrorAction SilentlyContinue
    }
}
"failed: $fail"
exit $fail
