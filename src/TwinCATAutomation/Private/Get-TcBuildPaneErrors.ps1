# Output-window Build pane as a fallback source of Get-TcBuildErrors (re #335).
#
# Main source stays the Error List read through COM (Get-TcErrorListViaCom). When that read is ERRORLIST_UNAVAILABLE (COM error,
# timeout, Error List not creatable) or stopped early (partial), Get-TcBuildErrors -Source COM asks Get-TcBuildPaneResult for the
# errors / warnings of the LAST build from the build pane text instead. Nothing here touches a window: the pane is read through
# the DTE Output window object (Get-TcBuildOutputPane, also in a hidden IDE), SolutionBuild.BuildState / LastBuildInfo are two
# property reads.
#
# What the result is (data.source = 'BuildPane', never mixed up with 'ErrorList(COM)'):
#   - errors / warnings parsed from the compiler lines of the pane (ConvertFrom-TcBuildPaneLines), file / line / code / text;
#     line is the PANE line (4026: whole object file, not the Error List line inside the Impl section, measured 2026-11-23)
#   - static analysis (TE1200, SAxxxx): only the LAST section ('Additional code checks...' / 'Static analysis...'), like the Error List
#   - messages are not in the pane (counts.messages = $null)
#   - only accepted as THE LAST BUILD of this IDE: the pane text is cut to its last build, it needs an end summary, SolutionBuild.BuildState
#     is Done and its LastBuildInfo agrees with that summary (data.paneRead.freshBy). A pane that is older than the last build, a build
#     still running or a pane without summary is not used (reason in data.paneFallback.reason, the COM failure is returned as before)
#   - the error lines have to add up to the summary of that build (errors N / failed projects), else not used
# File encoding: ASCII.

# MSBuild / VS end line of one build = a match of $script:TcBuildSummaryMsbuildPattern (Get-TcErrorListCom.ps1, loaded later: read at call time), the summary line ('========== Build: 1 succeeded, 0 failed ... =========='). The elapsed-time line
# '========== Build completed at 4:57 AM and took 22.641 seconds ==========' that follows it (measured 2026-11-29, VS2022 + 4026) is NOT an end line: it has no comma list
# PLC compiler end line with the warning count: 'Build complete -- 0 errors, 24 warnings : Ready for download'
$script:TcBuildPanePlcWarningsPattern = '(?im)^\s*Build complete\s*--\s*\d+\s+errors?\s*,\s*(?<w>\d+)\s+warnings?\b'
# End line of a static analysis section: 'Static analysis complete -- 190 errors, 0 warnings', 'Additional code checks complete -- 342 errors' (English in zh-TW VS2022 too)
$script:TcBuildPaneSaSummaryPattern = '(?im)^\s*(?:Additional code checks|Static analysis)\s+(?:complete|could not be completed[^-\r\n]*)\s*--\s*(?<e>\d+)\s+errors?'
# Banner of one compile of a PLC application: '------ Build started: Application: AxisInterface_Type01_Library.AxisInterface -------' (English in zh-TW VS2022, measured 2026-11-29)
$script:TcBuildPaneAppBannerPattern = '(?i)^\s*-{3,}\s*Build started:\s*Application:\s*(?<app>.+?)\s*-{3,}\s*$'

function Get-TcBuildPaneLastBuild {
    <#
    .SYNOPSIS
        The text of the LAST build of a build pane: { text; delimited; builds }.
    .DESCRIPTION
        The Build pane is cleared by the IDE at the start of a build, but this function does not rely on it: the lines after the
        second-to-last '========== ... ==========' line up to the last one are the last build (delimited = $true, builds = number
        of such lines). Without any such line (PLC compiler only) the whole text is returned and delimited = $false (not provably one build).
        Lines after the last end line (a build that started afterwards) are dropped.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return [PSCustomObject]@{ text = ''; delimited = $false; builds = 0 } }
    $lines = @($Text -split "`n" | ForEach-Object { $_.TrimEnd("`r") })
    $ends = [System.Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $lines.Count; $i++) { if ([regex]::IsMatch($lines[$i], $script:TcBuildSummaryMsbuildPattern)) { $ends.Add($i) } }
    if ($ends.Count -eq 0) { return [PSCustomObject]@{ text = ($lines -join "`n"); delimited = $false; builds = 0 } }
    $from = 0
    if ($ends.Count -ge 2) { $from = $ends[$ends.Count - 2] + 1 }
    $to = $ends[$ends.Count - 1]
    [PSCustomObject]@{ text = (@($lines[$from..$to]) -join "`n"); delimited = $true; builds = $ends.Count }
}

function Select-TcBuildPaneLastPasses {
    <#
    .SYNOPSIS
        The pane text of the last build with every PLC application compiled once: { text; droppedPasses }.
    .DESCRIPTION
        A build with Static Analysis compiles the application twice in the same pane (measured 2026-11-29, 4026 + TE1200 Light, broken code:
        two '------ Build started: Application: X -------' blocks, each with the same error lines and its own 'Build complete -- 6 errors, 23 warnings').
        The Error List holds the last compile only, so the earlier block of an application that has a later one is dropped. Different applications
        (several PLC projects) all stay. Panes without such a banner are returned as they are.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return [PSCustomObject]@{ text = ''; droppedPasses = 0 } }
    $lines = @($Text -split "`n" | ForEach-Object { $_.TrimEnd("`r") })
    $starts = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], $script:TcBuildPaneAppBannerPattern)
        if ($m.Success) { $starts.Add([PSCustomObject]@{ index = $i; app = $m.Groups['app'].Value.Trim().ToLowerInvariant() }) }
    }
    if ($starts.Count -lt 2) { return [PSCustomObject]@{ text = ($lines -join "`n"); droppedPasses = 0 } }
    $lastOfApp = @{}
    for ($k = 0; $k -lt $starts.Count; $k++) { $lastOfApp[$starts[$k].app] = $k }
    $kept = [System.Collections.Generic.List[string]]::new()
    $dropped = 0
    for ($k = 0; $k -lt $starts.Count; $k++) {
        if ($lastOfApp[$starts[$k].app] -ne $k) { $dropped++; continue }
        $to = if ($k + 1 -lt $starts.Count) { $starts[$k + 1].index - 1 } else { $lines.Count - 1 }
        foreach ($ln in $lines[$starts[$k].index..$to]) { $kept.Add($ln) }
    }
    [PSCustomObject]@{ text = ($kept -join "`n"); droppedPasses = $dropped }
}

function Get-TcBuildPaneWarningTotal {
    <#
    .SYNOPSIS
        Sum of the warning counts of the 'Build complete -- N errors, M warnings' lines of a build pane text, $null when none has one.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $sum = $null
    foreach ($m in [regex]::Matches($Text, $script:TcBuildPanePlcWarningsPattern)) { $sum = [int]$sum + [int]$m.Groups['w'].Value }
    return $sum
}

function Test-TcBuildPaneFresh {
    <#
    .SYNOPSIS
        Is the pane (its last build, with its end summary) the build the IDE ran last? { fresh; reason; by; buildState; lastBuildInfo }
    .DESCRIPTION
        The pane has no timestamp, so it is tied to the solution: SolutionBuild.BuildState must be 3 (Done; 2 = a build is running, 1 = no
        build in this IDE: a pane cannot be of a build then) and SolutionBuild.LastBuildInfo (projects that failed) has to say what the end
        summary says: MSBuild summary -> the same failed count; PLC summary only -> failed > 0 exactly when the summary has errors.
        A pane left from an earlier build that ended differently is rejected. Not provable: a pane of an earlier build that failed the same
        way while a newer build did not run (the Error List shows that older build too, it is still the last build of this IDE).
        -State / -Failed: the values (unit tests); read from the connected IDE when omitted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Summary,
        [AllowNull()][object]$State = $null,
        [AllowNull()][object]$Failed = $null
    )
    $state = $State
    $failed = $Failed
    if ($null -eq $state) {
        try {
            $info = Invoke-TcComRetry -MaxRetries 2 -OperationName 'SolutionBuild state' -ScriptBlock {
                $sb = Read-TcComValue -Object (Read-TcComValue -Object $script:TcDte -Name 'Solution') -Name 'SolutionBuild'
                $s = Read-TcComValue -Object $sb -Name 'BuildState'
                if ($null -eq $s) { throw 'SolutionBuild.BuildState could not be read' }
                $f = $null
                $f = Read-TcComValue -Object $sb -Name 'LastBuildInfo'   # $null = unreadable, never 0
                [PSCustomObject]@{ state = [int]$s; failed = $(if ($null -ne $f) { [int]$f } else { $null }) }
            }
            $state = $info.state
            $failed = $info.failed
        }
        catch {
            if (Test-TcComMustRethrow -ErrorRecord $_) { throw }
            return [PSCustomObject]@{ fresh = $false; reason = "pane-freshness-unreadable: $($_.Exception.Message)"; by = $null; buildState = $null; lastBuildInfo = $null }
        }
    }
    $mk = { param([bool]$Ok, [string]$Why, [string]$By) [PSCustomObject]@{ fresh = $Ok; reason = $Why; by = $By; buildState = $state; lastBuildInfo = $failed } }
    if ([int]$state -eq 2) { return (& $mk $false 'pane-build-in-progress: SolutionBuild.BuildState = 2 (InProgress), the pane is not the end of a build' $null) }
    if ([int]$state -ne 3) { return (& $mk $false "pane-no-build-in-this-ide: SolutionBuild.BuildState = $state (not Done), no build was run in this IDE that the pane could belong to" $null) }
    if ($null -eq $failed) { return (& $mk $false 'pane-freshness-unknown: SolutionBuild.LastBuildInfo not readable, the pane cannot be tied to the last build' $null) }
    if ($null -ne $Summary.failedProjects) {
        if ([int]$Summary.failedProjects -ne [int]$failed) {
            return (& $mk $false "pane-older-than-last-build: the pane summary says $([int]$Summary.failedProjects) project(s) failed, SolutionBuild.LastBuildInfo says $([int]$failed)" $null)
        }
        return (& $mk $true $null 'BuildState+LastBuildInfo=msbuild-summary')
    }
    if ($null -ne $Summary.errors) {
        if (([int]$Summary.errors -gt 0) -ne ([int]$failed -gt 0)) {
            return (& $mk $false "pane-older-than-last-build: the pane summary says $([int]$Summary.errors) error(s), SolutionBuild.LastBuildInfo says $([int]$failed) failed project(s)" $null)
        }
        return (& $mk $true $null 'BuildState+LastBuildInfo=plc-summary')
    }
    return (& $mk $false 'pane-no-summary: no end summary line in the last build of the pane' $null)
}

function ConvertTo-TcBuildPaneItem {
    <#
    .SYNOPSIS
        One pane diagnostic (ConvertFrom-TcBuildPaneDiagnostics) in the public item shape of Get-TcBuildErrors
        { severity; code; description; project; file; line; column; filePath }. project / column are $null (the pane has neither).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Line)
    $f = ConvertTo-TcErrorListComFile -FileName ([string]$Line.file)
    [PSCustomObject]@{
        severity    = [string]$Line.severity
        code        = $(if ([string]::IsNullOrWhiteSpace([string]$Line.code)) { $null } else { [string]$Line.code })
        description = [string]$Line.text
        project     = $null
        file        = $f.file
        line        = $(if ($null -ne $Line.line) { [int]$Line.line } else { $null })
        column      = $null
        filePath    = $f.filePath
    }
}

function Get-TcBuildPaneResult {
    <#
    .SYNOPSIS
        errors / warnings of the last build from the Output window Build pane: { used; reason; data }.
        used = $false -> reason says why the pane could not stand in (data = $null); the caller returns its own failure.
    .PARAMETER ComReason
        Why the COM read of the Error List was not used (recorded in data.paneRead.comReason).
    .PARAMETER ComPartial
        The partial rows of a COM read that stopped early (only their counts are recorded; the pane replaces them).
    .PARAMETER PaneText
        Pane text of the build the caller just ran (Build-TcProject); read from the IDE when omitted.
    .PARAMETER ExpectErrors
        The caller knows the build failed: a pane without an error line is not used.
    .PARAMETER State / Failed
        SolutionBuild.BuildState / LastBuildInfo (unit tests); read from the IDE when omitted.
    #>
    [CmdletBinding()]
    param(
        [bool]$IncludeWarnings = $true,
        [bool]$IncludeMessages = $false,
        [AllowNull()][string]$ComReason = $null,
        [AllowNull()][object]$ComPartial = $null,
        [AllowNull()][string]$PaneText = $null,
        [switch]$ExpectErrors,
        [AllowNull()][object]$State = $null,
        [AllowNull()][object]$Failed = $null
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $no = { param([string]$Why) [PSCustomObject]@{ used = $false; reason = $Why; data = $null } }
    $paneName = $null
    $paneGuid = $null
    $text = $PaneText
    if ([string]::IsNullOrWhiteSpace($text)) {
        $pr = $null
        try { $pr = Invoke-TcComRetry -MaxRetries 2 -OperationName 'Read build output' -ScriptBlock { Get-TcBuildOutputPane } }
        catch {
            if (Test-TcComMustRethrow -ErrorRecord $_) { return (& $no "pane-read-failed: $($_.Exception.Message)") }
            return (& $no "pane-read-failed: $($_.Exception.Message)")
        }
        if ($null -eq $pr -or [string]$pr.status -ne 'read') {
            $why = if ($null -ne $pr) { "$([string]$pr.status): $([string]$pr.error)" } else { 'no result' }
            return (& $no "pane-unreadable: $why")
        }
        $text = [string]$pr.text
        $paneName = [string]$pr.name
        $paneGuid = [string]$pr.guid
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return (& $no 'pane-empty: the Build pane has no text (no build in this IDE, or the pane was cleared)') }

    $last = Get-TcBuildPaneLastBuild -Text $text
    # an application compiled twice in the build (Static Analysis): the Error List holds the last compile only
    $passes = Select-TcBuildPaneLastPasses -Text $last.text
    $paneText = $passes.text
    $summary = ConvertFrom-TcBuildPaneSummary -Text $paneText
    if (-not [bool]$summary.found) { return (& $no 'pane-no-summary: the last build in the Build pane has no end summary line (Build complete -- N errors / ========== Build: ... failed), it is not a finished build or not a language this module knows') }
    # the output of a Clean has the same end line ('========== Clean: 2 succeeded, 0 failed ... =========='): it is not a build with 0 errors
    if (($summary.lines -join ' ') -match '(?i)\bclean\b') { return (& $no 'pane-is-clean-output: the last operation in the Build pane is a Clean, not a build') }
    $fresh = Test-TcBuildPaneFresh -Summary $summary -State $State -Failed $Failed
    if (-not [bool]$fresh.fresh) { return (& $no ([string]$fresh.reason)) }

    $all = ConvertFrom-TcBuildPaneLines -Text $paneText   # returns ,array: no @() around the call
    $all = @($all)
    $current = Select-TcCurrentPaneDiagnostics -PaneLines $all
    $current = @($current)
    $isErr = { param($l) [string]$l.severity -eq 'Error' }
    $droppedSa = @($all | Where-Object { & $isErr $_ }).Count - @($current | Where-Object { & $isErr $_ }).Count
    $droppedSaWarn = @($all | Where-Object { -not (& $isErr $_) }).Count - @($current | Where-Object { -not (& $isErr $_) }).Count
    $errors = @($current | Where-Object { & $isErr $_ } | ForEach-Object { ConvertTo-TcBuildPaneItem -Line $_ })
    $warnings = @($current | Where-Object { -not (& $isErr $_) } | ForEach-Object { ConvertTo-TcBuildPaneItem -Line $_ })

    # The error lines have to add up to the end summaries of the same build. Two kinds of summary (measured 2026-11-28, 4026 + TE1200 Light):
    #   compiler   'Build complete -- N errors, M warnings' counts the compiler errors only (0 with 190 SA errors in the list: the build succeeded)
    #   SA section 'Static analysis complete -- N errors, M warnings' (or 'Additional code checks complete -- ...') counts the SAnnnn lines of that section
    $isSa = { param($l) -not [string]::IsNullOrWhiteSpace([string]$l.code) -and [string]$l.code -match '^SA\d' }
    $saErrorCount = @($current | Where-Object { (& $isErr $_) -and (& $isSa $_) }).Count
    $compErrorCount = $errors.Count - $saErrorCount
    $saSummary = $null
    foreach ($m in [regex]::Matches($paneText, $script:TcBuildPaneSaSummaryPattern)) { $saSummary = [int]$m.Groups['e'].Value }
    if ($null -ne $summary.errors) {
        if ($compErrorCount -ne [int]$summary.errors) {
            return (& $no "pane-errors-differ-from-summary: $compErrorCount compiler error line(s) in the pane, the end summary says $([int]$summary.errors)")
        }
    }
    elseif ($null -ne $summary.failedProjects) {
        if (([int]$summary.failedProjects -gt 0) -ne ($compErrorCount -gt 0)) {
            return (& $no "pane-errors-differ-from-summary: $compErrorCount compiler error line(s) in the pane, the end summary says $([int]$summary.failedProjects) project(s) failed")
        }
    }
    if ($null -ne $saSummary -and $saErrorCount -ne $saSummary) {
        return (& $no "pane-errors-differ-from-summary: $saErrorCount static analysis error line(s) in the last section, its end line says $saSummary")
    }
    if ($ExpectErrors -and $errors.Count -eq 0) { return (& $no 'pane-expected-errors-none: the caller knows the build failed, the pane has no error line') }

    $summaryWarnings = Get-TcBuildPaneWarningTotal -Text $paneText
    $notes = [System.Collections.Generic.List[string]]::new()
    if ($droppedSa -gt 0 -or $droppedSaWarn -gt 0) { $notes.Add("$droppedSa error / $droppedSaWarn warning line(s) of an earlier static analysis section of this build were not counted (the Error List keeps the last section only)") }
    if ($passes.droppedPasses -gt 0) { $notes.Add("$($passes.droppedPasses) earlier compile pass(es) of an application that was compiled again in the same build (Static Analysis) were not counted (the Error List holds the last compile only)") }
    if (-not [bool]$last.delimited) { $notes.Add('the pane has no "========== ... ==========" end line: the whole pane text was taken as one build') }
    $notes.Add('line is the line of the Build pane (4026: the whole object file), not the line inside the POU as the Error List shows it; project and column are null; messages are not in the pane')
    $warnMatch = $null
    if ($null -ne $summaryWarnings) {
        $compWarnings = @($current | Where-Object { -not (& $isErr $_) -and -not (& $isSa $_) }).Count
        $warnMatch = ($compWarnings -eq [int]$summaryWarnings)
        if (-not $warnMatch) { $notes.Add("the pane has $compWarnings compiler warning line(s), the end summary says $([int]$summaryWarnings): the compiler counts every warning of the build but prints only those of the objects it compiled in this pass (measured 2026-11-29: after a clean build, an incremental build with an error printed none of the 23; the Error List then holds the printed ones). Initial reading, not confirmed against the Error List screen") }
    }

    # counts.warnings: the compiler counts every warning of the build but prints only those of the objects it compiled (measured 2026-11-29: an
    # incremental build printed 8 of its 23, the Error List had all 23 + 2 non-compiler rows), so the count is the summary number when it is higher
    # than the printed lines; data.warnings then holds the printed rows only (data.warningsPartial)
    $saWarn = $warnings.Count - $(if ($null -ne $summaryWarnings) { $compWarnings } else { $warnings.Count })
    $warnCount = $warnings.Count
    if ($null -ne $summaryWarnings -and [int]$summaryWarnings -gt $compWarnings) { $warnCount = [int]$summaryWarnings + $saWarn }
    $counts = [PSCustomObject]@{
        errors   = $errors.Count
        warnings = $(if ($IncludeWarnings) { $warnCount } elseif ($null -ne $summaryWarnings) { [int]$summaryWarnings } else { $warnings.Count })
        messages = $null
    }
    $data = [PSCustomObject]@{
        counts    = $counts
        errors    = $errors
        truncated = $false
        source    = 'BuildPane'
    }
    if ($IncludeWarnings) { $data | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $warnings }
    if ($IncludeWarnings -and $warnCount -gt $warnings.Count) { $data | Add-Member -NotePropertyName 'warningsPartial' -NotePropertyValue $true }
    if ($IncludeMessages) { $data | Add-Member -NotePropertyName 'messages' -NotePropertyValue @() }
    $data | Add-Member -NotePropertyName 'paneRead' -NotePropertyValue ([PSCustomObject]@{
            comReason          = $ComReason
            comPartialRows     = $(if ($null -ne $ComPartial) { @($ComPartial.errors).Count + @($ComPartial.warnings).Count + @($ComPartial.messages).Count } else { 0 })
            paneName           = $paneName
            paneGuid           = $paneGuid
            delimited          = [bool]$last.delimited
            buildsInPane       = [int]$last.builds
            freshBy            = [string]$fresh.by
            buildState         = $fresh.buildState
            lastBuildInfo      = $fresh.lastBuildInfo
            summaryLines       = @($summary.lines)
            summaryErrors      = $summary.errors
            summaryFailed      = $summary.failedProjects
            summaryWarnings    = $summaryWarnings
            warningsMatchSummary = $warnMatch
            warningsNotInPane    = $(if ($null -ne $summaryWarnings) { [Math]::Max(0, [int]$summaryWarnings - $compWarnings) } else { $null })
            droppedCompilePasses = [int]$passes.droppedPasses
            staticAnalysisLastSectionOnly = ($droppedSa -gt 0 -or $droppedSaWarn -gt 0 -or (@($current | Where-Object { [string]$_.code -match '^SA\d' }).Count -gt 0))
            droppedStaticAnalysisLines = ($droppedSa + $droppedSaWarn)
            readMs             = [int]$sw.ElapsedMilliseconds
            notes              = $notes.ToArray()
        })
    return [PSCustomObject]@{ used = $true; reason = $null; data = $data }
}

function ConvertFrom-TcBuildPaneLines {
    <#
    .SYNOPSIS
        The compiler lines of the build pane text as { severity; file; line; code; text; saBlock } (the shape of ConvertFrom-TcBuildPaneDiagnostics).
    .DESCRIPTION
        Same line forms as ConvertFrom-TcBuildPaneDiagnostics, but the '(<line>)' part is optional: the PLC compiler writes
        '<file>@<member> : warning: C0297: Possible Stack Overflow ...' without one (measured 2026-11-29, 4026: 1 of the 24 warnings of the
        end summary; the line-number-only parser counted 23). line is $null for those. A message can continue on the next pane line
        (C0139 'The code ...;<newline>' has no effect'): only the first line is the diagnostic, the continuation is not a line of its own.
        Static analysis sections are numbered like ConvertFrom-TcBuildPaneDiagnostics (Select-TcCurrentPaneDiagnostics keeps the last one).
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    $out = [System.Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) { return , $out.ToArray() }
    $rx = [regex]'(?i)^\s*(?<file>.+?)(?:\((?<line>\d+)(?:,\d+)?\))?\s*:\s*(?<sev>error|warning)\b\s*:?\s*(?:(?<code>[A-Za-z]{1,3}\d{3,5})\b\s*:?\s*)?(?<text>.*?)\s*$'
    $saBlock = 0
    foreach ($ln in ($Text -split "`n")) {
        $l = $ln.TrimEnd("`r")
        if ($l.Trim() -eq '') { continue }
        if ($l -match $script:TcPaneStaticAnalysisStartPattern) { $saBlock++; continue }
        $m = $rx.Match($l)
        if (-not $m.Success) { continue }
        $out.Add([PSCustomObject]@{
                severity = $(if ($m.Groups['sev'].Value -ieq 'error') { 'Error' } else { 'Warning' })
                file     = $m.Groups['file'].Value.Trim()
                line     = $(if ($m.Groups['line'].Success) { [int]$m.Groups['line'].Value } else { $null })
                code     = $(if ($m.Groups['code'].Success) { $m.Groups['code'].Value.ToUpperInvariant() } else { $null })
                text     = $m.Groups['text'].Value
                saBlock  = $saBlock
            })
    }
    return , $out.ToArray()
}
