# Error List via COM (DTE2.ToolWindows.ErrorList.ErrorItems), the primary source of Get-TcBuildErrors
# (item 88, re #320 / #329 / #300). The UI Automation scan (Get-TcIdeErrorList.ps1) is the fallback.
#
# What was measured (2026-11-23, G16 report item88, VS2022 4026 zh-TW, XAE 64-bit 4026, XAE 32-bit TcXaeShell 15.0):
#  - early binding (C#, ErrorListComReader.cs) reads the full list in the IDE's own process space of the call,
#    same row counts as the UIA scan, no Error List window shown, no foreground change; 529 rows 0.96 s.
#    PowerShell late binding reads a fake 0 (that was the old "ErrorItems is always 0").
#  - ErrorItems follows the Errors / Warnings / Messages buttons (ShowErrors / ShowWarnings / ShowMessages) and the
#    scope filter. The scope is NOT a property of the COM object, but the Error List window caption carries it:
#    'Error List' / 'Error List - Current Project (<proj>)' / '... - Current Document' / '... - Open Documents'
#    (zh-TW: the localized title + the same suffix). Entire Solution = the bare caption. A filtered scope answers 0 or a few
#    rows WITHOUT an error, so a partial scope must never be read as "no errors" (fail closed: UIA fallback).
#  - Standalone reads (no pane of THIS build, PR #332 report item 8, 實測 2026-11-24): the search box text made the COM list empty and
#    GetBuildErrors answered success + 0 errors for a list with 6. Such a read is compared with the LAST build summary of the pane
#    (Get-TcErrorListComVerdict -Standalone); 0 rows that nothing proves are not accepted (errors-zero-unverified).
#  - NOT visible to COM: the Error List search box text and the VS2022 column filters (review #332 M1). A list filtered
#    that way looks like a whole list. Callers whose result decides success (Build-TcProject) therefore accept a COM list
#    only with the end summary line of THIS build's output pane (-RequireBuildSummary); the callers that have no pane
#    (Clear-TcProject, Save-TcArchive, New-TcBootProject) read through UIA, which compares the rows with the button totals.
#  - ErrorLevel (vsBuildErrorLevel): Low = 1, Medium = 2, High = 4
#    (https://learn.microsoft.com/en-us/dotnet/api/envdte80.vsbuilderrorlevel, checked 2026-11-23; the first version of this
#    comment said High 1 / Low 3, which is wrong). 4024 (TcXaeShell 15.0, DTE 15.0) shows error 4 / warning 2 / message 1
#    (= High / Medium / Low, 實測 2026-11-23). 4026 (DTE 17.0) shows 2 for errors, warnings and messages alike (1 only for
#    'Related position' rows, 實測 2026-11-23; no InfoSys source), so there the level cannot give the severity.
#    The severity of EVERY row comes from reading one Show* flag at a time; where the host's levels are known (DTE 15) they
#    only cross-check it (a row whose level disagrees with its flag rejects the COM read, review #332 S4).
#    Which flag exposes the level-1 'Related position' rows of 4026 is not recorded (未測): data.comRead.levelCounts
#    lists the levels seen per severity so the first real run can tell.
#  - Description has no compiler code; FileName is the full path + ' (Impl)' / ' (Decl)' (4026) or the full path (4024);
#    Project is the .plcproj path relative to the solution; Column is always 1; Line like the UIA scan.
#  - Error List window not created yet (review #332 S7, Lance via Dev-G16: "allow creating a hidden tab, readable from
#    the background"): looked up in DTE.Windows; when missing it is created through ToolWindows.ErrorList (no Activate,
#    no SetFocus, never made visible) and read like any other, through the same checks (scope caption, isolation, summary).
#    After the read (flags back first) the window is put back to hidden / auto-hidden and the readback decides:
#    data.comRead.errorListCreated = $true says this read made the tab, errorListHidden = $false says it could not be hidden
#    again (reported as is, 真機未測 2026-11-23). Creation failed -> reason 'errorlist-create-failed', the UIA scan runs.
#  - Deadline (CODING_STANDARDS 1): the read has a cooperative budget (-MaxMs for the fixed work plus 15 ms per fetched row, at
#    most -CapMs; PR #332 real-machine report item 2: 32 rows took 4.7-5.5 s, 202 rows 7.0 s, 529 rows ran out of a flat 7.5 s; rows read
#    before it runs out are kept, marked partial). Checked between COM calls, compile and the
#    pane work included; one COM call that blocks in the IDE (modal dialog) cannot be interrupted, as with
#    Invoke-TcComRetry. Moving it to a background runspace was not done: an abandoned read keeps the user's Show* flags
#    changed (the restore sits in its finally block), which is worse than a late return. Retries are one extra attempt at
#    most and stop at $script:TcComCallDeadline.
#  - File encoding: UTF-8 with BOM (the zh-TW Error List title is still built from code points; the hints of Get-TcErrorListComHint are zh-TW text).

# vsBuildErrorLevel values per IDE host (key = DTE.Version major). 15 = TcXaeShell 15.0 (VS2017 shell); 17.x maps nothing.
$script:TcErrorLevelSeverityByDteMajor = @{
    15 = @{ 4 = 'Error'; 2 = 'Warning'; 1 = 'Message' }
}

# zh-TW pieces as code points (this file stays ASCII)
$script:TcZhErrorListTitle = -join @([char]0x932f, [char]0x8aa4, [char]0x6e05, [char]0x55ae)   # Error List

# Scope part of the Error List window caption (Window.Caption). Entire Solution = the bare window title.
$script:TcErrorListEntireCaptionPattern = '^(Error List|' + $script:TcZhErrorListTitle + ')$'
$script:TcErrorListScopeCaptionPattern = '^(Error List|' + $script:TcZhErrorListTitle + ')\s+-\s+(?<scope>.+)$'

# End summary lines of the build pane (Get-TcBuildOutputPane text of one build):
#   PLC compiler   'Build complete -- 0 errors' (實測, add-semantic-linter verification/xae-corrupt-file-behavior.md)
#   MSBuild / VS   '========== Build: 0 succeeded or up-to-date, 2 failed, 0 skipped ==========' (實測 2026-11-23/24, 4026 XAE + VS2022 + 4024, PR #332 report)
#                  '========== Build: 1 succeeded, 0 failed, 0 up-to-date, 0 skipped ==========' (older VS form, documented)
#   zh-TW VS2022   '========= <Build>: <succeeded-or-up-to-date> 2 <unit>, <Failed> 0 <unit>, <skipped> 0 <unit> ==========' (實測 2026-11-09 / 2026-11-24)
# The MSBuild / VS line is read WITHOUT its words (PR #332 real-machine report item 3: the first pattern wanted 'N succeeded,' and
# did not match 'N succeeded or up-to-date,'): after the '=====' and a label up to the colon (ASCII or full-width), the line is a
# comma list (ASCII or full-width comma) of '<words> N <words>' parts and the SECOND number is the failed count - in every form
# seen (VS 2017-2022 English and zh-TW; the old four-part form also has failed second). Any label counts (Build / Rebuild All /
# Clean): a Clean line of an unrelated action has 0 failed or is a real failure, never a false 'no error'.
$script:TcBuildSummaryPlcPattern = '(?im)^\s*Build complete\s*--\s*(?<e>\d+)\s+errors?\b'
$script:TcBuildSummaryMsbuildPattern = '(?m)^\s*={2,}[^=:\uFF1A\r\n]*[:\uFF1A]\s*[^\d,\uFF0C\r\n]*\d+[^\d,\uFF0C\r\n]*[,\uFF0C]\s*[^\d,\uFF0C\r\n]*(?<f>\d+)'

# Per process: $null (not tried) or @{ ok; reason; at; idePid }. A failure is retried after $script:TcErrorListComRetryAfterSec
# or when another IDE process is connected (review #332 N5).
$script:TcErrorListComTypeState = $null
$script:TcErrorListComRetryAfterSec = 30
$script:TcErrorListComDefaultMaxMs = 10000
$script:TcErrorListComSettleMs = 100
# time each FETCHED row adds to the budget (measured about 12 ms per row on 4026 / VS2022, 2026-11-23, PR #332 report item 2)
$script:TcErrorListComPerRowMs = 15

function ConvertFrom-TcErrorListScopeCaption {
    <#
    .SYNOPSIS
        { kind = 'entire' | 'partial' | 'unknown'; scope } of an Error List window caption.
    .DESCRIPTION
        entire   the bare title ('Error List' / zh-TW title): scope Entire Solution
        partial  '<title> - <scope>' ('Current Project (X)', 'Current Document', 'Open Documents', ...): the list is filtered
        unknown  no caption, or a title this module does not know (other UI language): not provably the entire solution
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Caption)
    if ([string]::IsNullOrWhiteSpace($Caption)) { return [PSCustomObject]@{ kind = 'unknown'; scope = $null } }
    $c = $Caption.Trim()
    if ($c -match $script:TcErrorListEntireCaptionPattern) { return [PSCustomObject]@{ kind = 'entire'; scope = $null } }
    if ($c -match $script:TcErrorListScopeCaptionPattern) { return [PSCustomObject]@{ kind = 'partial'; scope = [string]$Matches['scope'] } }
    return [PSCustomObject]@{ kind = 'unknown'; scope = $null }
}

function ConvertFrom-TcErrorLevel {
    <#
    .SYNOPSIS
        'Error' / 'Warning' / 'Message' for an ErrorItem.ErrorLevel of the given IDE host, or $null when the host's
        levels do not tell the severity (4026: every row is 2) or the value is not a known one.
    .PARAMETER DteMajor
        Major of DTE.Version (15 = TcXaeShell 15.0 / 4024, 17 = VS2022 and the 64-bit XAE of 4026); $null = unknown host.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$Level, [AllowNull()][object]$DteMajor)
    if ($null -eq $DteMajor) { return $null }
    $map = $script:TcErrorLevelSeverityByDteMajor[[int]$DteMajor]
    if ($null -eq $map) { return $null }
    if (-not $map.ContainsKey($Level)) { return $null }
    return [string]$map[$Level]
}

function Get-TcErrorLevelMismatchCount {
    <#
    .SYNOPSIS
        Cross-check of the Show*-flag severity against the host's ErrorLevel table: the number of rows whose ErrorLevel is not
        the level the host uses for the severity of the flag that exposed them. 0 for a host without a table (4026).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$DteMajor,
        [AllowNull()][object[]]$ErrorRows,
        [AllowNull()][object[]]$WarningRows,
        [AllowNull()][object[]]$MessageRows
    )
    if ($null -eq $DteMajor) { return 0 }
    $map = $script:TcErrorLevelSeverityByDteMajor[[int]$DteMajor]
    if ($null -eq $map) { return 0 }
    $bad = 0
    foreach ($pair in @(@('Error', $ErrorRows), @('Warning', $WarningRows), @('Message', $MessageRows))) {
        $want = $null
        foreach ($k in $map.Keys) { if ([string]$map[$k] -eq [string]$pair[0]) { $want = [int]$k } }
        foreach ($r in @($pair[1])) { if ($null -ne $r -and [int]$r.Level -ne $want) { $bad++ } }
    }
    return $bad
}

function ConvertTo-TcErrorListComFile {
    <#
    .SYNOPSIS
        UIA-compatible 'file' of an ErrorItem.FileName: the base name, the ' (Impl)' / ' (Decl)' suffix and an
        '@<member>' part kept as the UIA grid shows them ('Main.TcPOU (Impl)', 'FB_X.TcPOU@Method (Impl)', 4024: 'MAIN.TcPOU').
        filePath = the full path without the suffix. Both $null for an empty name.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$FileName)
    if ([string]::IsNullOrWhiteSpace($FileName)) { return [PSCustomObject]@{ file = $null; filePath = $null; part = $null } }
    $t = $FileName.Trim()
    $part = $null
    if ($t -match '^(?<name>.*?)\s+\((?<part>Impl|Decl)\)$') { $t = $Matches['name']; $part = $Matches['part'] }
    $slash = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    $base = if ($slash -ge 0) { $t.Substring($slash + 1) } else { $t }
    $file = if ($null -ne $part) { "$base ($part)" } else { $base }
    return [PSCustomObject]@{ file = $file; filePath = $t; part = $part }
}

function ConvertTo-TcErrorListComProject {
    <#
    .SYNOPSIS
        UIA-compatible 'project' of an ErrorItem.Project: the project file name without extension
        ('AxisInterface_Type01_Library\AxisInterface\AxisInterface.plcproj' -> 'AxisInterface'), $null when empty.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Project)
    if ([string]::IsNullOrWhiteSpace($Project)) { return $null }
    $t = $Project.Trim()
    $slash = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    $leaf = if ($slash -ge 0) { $t.Substring($slash + 1) } else { $t }
    if ($leaf -match '^(?<n>.+)\.(plcproj|tsproj|tmcproj|sln)$') { return [string]$Matches['n'] }
    return $leaf
}

function ConvertTo-TcErrorListComItem {
    <#
    .SYNOPSIS
        One COM row -> the public item shape of Get-TcBuildErrors (severity, code, description, project, file, line,
        column) plus filePath. code is $null (Resolve-TcErrorItemCode fills it from the build pane); column is $null
        like the UIA scan (the COM column is a constant 1).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Row, [Parameter(Mandatory)][string]$Severity)
    $f = ConvertTo-TcErrorListComFile -FileName ([string]$Row.FileName)
    [PSCustomObject]@{
        severity    = $Severity
        code        = $null
        description = [string]$Row.Description
        project     = ConvertTo-TcErrorListComProject -Project ([string]$Row.Project)
        file        = $f.file
        line        = [int]$Row.Line
        column      = $null
        filePath    = $f.filePath
    }
}

function ConvertFrom-TcBuildPaneDiagnostics {
    <#
    .SYNOPSIS
        The compiler lines of the build pane text as { severity ('Error'|'Warning'), file, line, code, text }.
    .DESCRIPTION
        Line forms (Get-TcBuildWarningLines): '<file>(<line>) : error: C0046: <text>' (TwinCAT PLC compiler) and
        '<file>(<line>,<col>): error C0046: <text>' (MSBuild); the code (Cxxxx / SAxxxx) is optional. The pane line
        number is NOT the Error List line on 4026 (whole object file vs. line inside the Impl section, measured
        2026-11-23: 209-211 vs 45-47), so callers match on file + text and use the line only to choose between equals.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text)
    $out = [System.Collections.Generic.List[object]]::new()
    if ([string]::IsNullOrWhiteSpace($Text)) { return , $out.ToArray() }
    $rx = [regex]'(?i)^\s*(?<file>.+?)\((?<line>\d+)(?:,\d+)?\)\s*:\s*(?<sev>error|warning)\b\s*:?\s*(?:(?<code>[A-Za-z]{1,3}\d{3,5})\b\s*:?\s*)?(?<text>.*?)\s*$'
    # saBlock: number of the static analysis section the line is in (0 = before any). See Select-TcCurrentPaneDiagnostics.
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
                line     = [int]$m.Groups['line'].Value
                code     = $(if ($m.Groups['code'].Success) { $m.Groups['code'].Value.ToUpperInvariant() } else { $null })
                text     = $m.Groups['text'].Value
                saBlock  = $saBlock
            })
    }
    return , $out.ToArray()
}

# Start line of a static analysis section of the PLC compiler in the build pane (English in every UI language seen).
# 實測 2026-11-28 (VS2022 zh-TW + XAE 4026, TE1200 project, one BuildProject): the pane has 'Additional code checks ...' (342 SA error
# lines, 'Additional code checks complete -- 342 errors') and later 'Static analysis...' (190 SA error lines, 'Static analysis complete --
# 190 errors'); the Error List keeps only the 190 rows of the last section. Counting both made 529 pane errors against 190 rows.
$script:TcPaneStaticAnalysisStartPattern = '^\s*(Additional code checks|Static analysis)\s*\.\.\.\s*$'

function Select-TcCurrentPaneDiagnostics {
    <#
    .SYNOPSIS
        The pane lines (ConvertFrom-TcBuildPaneDiagnostics) the Error List can be compared with: every compiler line, but of the static
        analysis lines (code SAxxxx) only those of the LAST static analysis section of the pane.
    .DESCRIPTION
        One build can run the TE1200 checks twice ('Additional code checks ...' while compiling, 'Static analysis...' after it); the Error
        List shows the rows of the last run only (實測 2026-11-28, see $script:TcPaneStaticAnalysisStartPattern). SA lines outside any
        section (saBlock 0) are kept when no section exists. Non-SA lines are never dropped (a compile error is always in the list).
    #>
    [CmdletBinding()]
    param([AllowNull()][object[]]$PaneLines)
    $lines = @($PaneLines | Where-Object { $null -ne $_ })
    $isSa = { param($l) -not [string]::IsNullOrWhiteSpace([string]$l.code) -and ([string]$l.code) -match '^SA\d' }
    $last = 0
    foreach ($l in $lines) {
        if ((& $isSa $l) -and $null -ne $l.PSObject.Properties['saBlock'] -and [int]$l.saBlock -gt $last) { $last = [int]$l.saBlock }
    }
    if ($last -eq 0) { return , $lines }
    return , @($lines | Where-Object { -not (& $isSa $_) -or [int]$_.saBlock -eq $last })
}

function ConvertFrom-TcBuildPaneSummary {
    <#
    .SYNOPSIS
        The end summary of the build pane of ONE build: { found; errors; failedProjects; lines }.
    .DESCRIPTION
        errors          sum of the 'Build complete -- N errors' lines (PLC compiler), $null when there is none
        failedProjects  sum of the failed counts of the MSBuild summary lines (English and zh-TW), $null when there is none
        found           at least one of them. Another UI language of the PLC line / no summary line -> found = $false (not proven).
        -LastOnly       the pane text is not known to be of ONE build (Get-TcErrorListViaCom without -BuildPaneText reads the
                        pane as it is): only the LAST 'Build complete' count and the LAST MSBuild failed count are taken,
                        not the sum of every build in the pane.
        Review #332 M1: the only proof a COM list may stand for "no error" besides the row count itself.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Text, [switch]$LastOnly)
    $errors = $null
    $failed = $null
    $lines = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrWhiteSpace($Text)) {
        foreach ($ln in ($Text -split "`n")) {
            $l = $ln.TrimEnd("`r")
            $m = [regex]::Match($l, $script:TcBuildSummaryPlcPattern)
            if ($m.Success) {
                if ($LastOnly) { $errors = [int]$m.Groups['e'].Value } else { $errors = [int]$errors + [int]$m.Groups['e'].Value }
                $lines.Add($l.Trim()); continue
            }
            $m = [regex]::Match($l, $script:TcBuildSummaryMsbuildPattern)
            if ($m.Success) {
                if ($LastOnly) { $failed = [int]$m.Groups['f'].Value } else { $failed = [int]$failed + [int]$m.Groups['f'].Value }
                $lines.Add($l.Trim())
            }
        }
    }
    [PSCustomObject]@{ found = ($null -ne $errors -or $null -ne $failed); errors = $errors; failedProjects = $failed; lines = $lines.ToArray() }
}

function Get-TcErrorListFileKey {
    # base name of a file column / pane file without ' (Impl)' / ' (Decl)' and without '@<member>', lower case
    param([AllowNull()][string]$File)
    if ([string]::IsNullOrWhiteSpace($File)) { return '' }
    $t = $File.Trim() -replace '\s+\((Impl|Decl)\)$', ''
    $slash = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    if ($slash -ge 0) { $t = $t.Substring($slash + 1) }
    $at = $t.IndexOf('@')
    if ($at -ge 0) { $t = $t.Substring(0, $at) }
    return $t.ToLowerInvariant()
}

function Get-TcPaneIndexKey {
    # severity | file key | text (case sensitive, trimmed): the key a COM row and a pane line share
    param([string]$Severity, [AllowNull()][string]$File, [AllowNull()][string]$Text)
    return ($Severity + '|' + (Get-TcErrorListFileKey -File $File) + '|' + ([string]$Text).Trim())
}

function New-TcPaneLineIndex {
    <#
    .SYNOPSIS
        Pane lines (ConvertFrom-TcBuildPaneDiagnostics) grouped by Get-TcPaneIndexKey: ordinal Dictionary key -> List of lines.
        Built once, so the code lookup of N rows is O(N), not O(N x pane lines) (review #332 S6).
    #>
    [CmdletBinding()]
    param([AllowNull()][object[]]$PaneLines)
    $idx = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[object]]]::new([System.StringComparer]::Ordinal)
    foreach ($l in @($PaneLines)) {
        if ($null -eq $l) { continue }
        $k = Get-TcPaneIndexKey -Severity ([string]$l.severity) -File ([string]$l.file) -Text ([string]$l.text)
        if (-not $idx.ContainsKey($k)) { $idx[$k] = [System.Collections.Generic.List[object]]::new() }
        $idx[$k].Add($l)
    }
    return , $idx
}

function Resolve-TcErrorItemCode {
    <#
    .SYNOPSIS
        The compiler code (Cxxxx / SAxxxx) of one COM item from the build pane lines, or $null when it cannot be
        told (no matching line, or matching lines with different codes).
    .DESCRIPTION
        Candidates = pane lines of the same severity, same file (base name) and the same text. Several candidates:
        those with the same line number win; the result is the code only when the remaining candidates agree on one.
        Never inferred from the description text (the old UIA inference stays in the UIA path only).
    .PARAMETER Index
        New-TcPaneLineIndex of the pane lines (pass it when resolving many items); built from -PaneLines when omitted.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item, [AllowNull()][object[]]$PaneLines, [AllowNull()][object]$Index = $null)
    if ($null -eq $Index) { $Index = New-TcPaneLineIndex -PaneLines $PaneLines }
    if ($Index.Count -eq 0) { return $null }
    if ((Get-TcErrorListFileKey -File ([string]$Item.file)) -eq '') { return $null }
    $k = Get-TcPaneIndexKey -Severity ([string]$Item.severity) -File ([string]$Item.file) -Text ([string]$Item.description)
    if (-not $Index.ContainsKey($k)) { return $null }
    $cand = @($Index[$k])
    $sameLine = @($cand | Where-Object { [int]$_.line -eq [int]$Item.line })
    if ($sameLine.Count -gt 0) { $cand = $sameLine }
    $codes = @($cand | ForEach-Object { $_.code } | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
    if ($codes.Count -eq 1 -and @($cand | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.code) }).Count -eq 0) { return [string]$codes[0] }
    return $null
}

function Get-TcUnmatchedPaneErrorCount {
    <#
    .SYNOPSIS
        How many error lines of the pane of THIS build have no error row (same file, same text) in the COM list.
        A filter that hides the compile errors but shows other rows (a Library Manager row) fails here (review #332 M1).
    #>
    [CmdletBinding()]
    param([AllowNull()][object[]]$PaneLines, [AllowNull()][object[]]$ErrorItems)
    $have = [System.Collections.Generic.Dictionary[string, int]]::new([System.StringComparer]::Ordinal)
    foreach ($i in @($ErrorItems)) {
        if ($null -eq $i) { continue }
        $k = Get-TcPaneIndexKey -Severity 'Error' -File ([string]$i.file) -Text ([string]$i.description)
        $n = 0
        if ($have.TryGetValue($k, [ref]$n)) { $have[$k] = $n + 1 } else { $have[$k] = 1 }
    }
    $missing = 0
    foreach ($l in @($PaneLines)) {
        if ($null -eq $l -or [string]$l.severity -ne 'Error') { continue }
        $k = Get-TcPaneIndexKey -Severity 'Error' -File ([string]$l.file) -Text ([string]$l.text)
        $n = 0
        if ($have.TryGetValue($k, [ref]$n) -and $n -gt 0) { $have[$k] = $n - 1 } else { $missing++ }
    }
    return $missing
}

function Get-TcErrorListComVerdict {
    <#
    .SYNOPSIS
        Decides whether a COM read may stand for the whole Error List: { accept; reason; notes; flagsRestored }.
        Fail closed: anything that cannot be proven falls back to the UIA scan (the result carries the reason).
    .DESCRIPTION
        A COM read is rejected when
          - it failed (reason com-read-failed:<why>; errorlist-create-failed when the Error List window did not exist and could not be created)
          - the Error List scope is not provably Entire Solution (scope-not-entire / scope-unknown): the list is filtered
            and a filtered list answers 0 rows without an error
          - isolation (severity by one Show* flag at a time) does not add up (sum of the three reads != all-flags count), or the
            warnings / messages were not read to the end (othersUnfinished), AND the error rows were capped / not complete.
            Only the Error view decides (re #345, owner decision after round 12, every caller): with the error rows read whole the
            read is accepted with warningsIncomplete = $true and warningsIncompleteReason (severity-isolation-mismatch: ... /
            others-unfinished: ...); the summary of the build no longer has to give the same error count (#340 needed that).
            Exception (re #345, a PLC that keeps writing log rows): with -RequireBuildSummary and Com.errorsConfirmed (the reader
            read the Error rows twice with the same result) old runtime Error rows no longer block; the error rows that have a file and are
            no log rows must be at least as many as the summary of THIS build has errors (a compile error that was not read fails here)
          - -RequireErrorsConfirmed (the list never stood still before the read) and the reader did not confirm the Error rows
          - fewer Error rows came back (-ErrorItems) than the Error view counted (-ErrorRows) and the rows were not capped (error-rows-short)
          - an Error row was read whole (Count before and after the rows the same) after the first result of the Error view, but never in two
            readings in a row that were the same (Com.errorsUnconfirmed > 0, errors-unconfirmed; PR #362 final review item 3)
          - an Error row came back without text (-BlankErrors, blank-error-rows, re #345): checked before everything else. Warning / message rows
            without text only set warningsIncomplete
          - the host's ErrorLevel table (DTE 15) disagrees with the flag a row was read under (error-level-mismatch)
          - the caller knows the build / check failed (-ExpectErrors) and no error row was read
          - -RequireBuildSummary and the pane of THIS build has no end summary (build-summary-missing), or the summary says
            more errors than rows were read (fewer-errors-than-build-summary)
          - the fresh build pane (-PaneLines of THIS build) lists more error lines than error rows were read, or an error
            line has no row with the same file and text (build-pane-error-not-in-list)
        Not a reason: a row count of 0 on its own (a clean build can have an empty list) - the scope check above is what
        tells an empty list from a hidden one, and for -RequireBuildSummary callers the pane summary does.
        What COM cannot see: the search box text and column filters of the Error List (review #332 M1); only the pane
        cross-checks above catch them, which is why the deciding callers require the summary.
    .PARAMETER Com
        Read-TcErrorListCom result: ok, reason, caption, allCount, flagsRestored.
    .PARAMETER ErrorRows
        Number of rows read under ShowErrors only.
    .PARAMETER LevelMismatchRows
        Rows whose ErrorLevel disagrees with the host's table (Get-TcErrorLevelMismatchCount).
    .PARAMETER IsolatedTotal
        Sum of the three isolated reads.
    .PARAMETER ExpectErrors
        The caller knows at least one error exists (LastBuildInfo > 0, CheckAllObjects False).
    .PARAMETER PaneLines
        ConvertFrom-TcBuildPaneDiagnostics of a pane that belongs to THIS build, or $null (no cross-check).
    .PARAMETER ErrorItems
        The error items of the COM read (for the pane line match).
    .PARAMETER RequireBuildSummary
        The result decides success: a COM list is accepted only with a parsed end summary in -PaneSummary.
    .PARAMETER PaneSummary
        ConvertFrom-TcBuildPaneSummary of the pane of THIS build.
    .PARAMETER Standalone
        The caller has no proof of its own and no pane of THIS build (GetBuildErrors called by itself). PR #332 real-machine
        report item 8: with text in the Error List search box the COM list is empty and looked like a clean build
        (success, 0 errors, although 6 existed). COM cannot see that filter, so a standalone read is accepted only when
          - -StaleSummary (the end summary of the LAST build pane, ConvertFrom-TcBuildPaneSummary -LastOnly) does not say more
            errors / failed projects than rows were read (fewer-errors-than-last-build-summary), or
          - it has error rows (a filter can only hide rows; the rows are the lower bound, data.comRead.verifiedBy = 'none' and a note), or
          - something else says 0 is true: the caller (-ZeroErrorsKnown, CheckAllObjects returned True) or a summary that says 0.
        Zero error rows and nothing proving them -> 'errors-zero-unverified', the UIA scan reads (it compares the rows with the
        button totals, which a search text does not change) and reports ERRORLIST_INCOMPLETE / ERRORLIST_UNAVAILABLE instead of a clean 0.
    .PARAMETER StaleSummary
        ConvertFrom-TcBuildPaneSummary -LastOnly of the pane as it is now (it may belong to an earlier build).
    .PARAMETER ZeroErrorsKnown
        The caller knows there is no error (CheckAllObjects returned True): 0 error rows are consistent, not unverified.
    .PARAMETER RequireErrorsConfirmed
        Accept only a read whose Error rows were read twice (Com.errorsConfirmed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Com,
        [int]$ErrorRows = 0,
        [int]$LevelMismatchRows = 0,
        [int]$IsolatedTotal = 0,
        [switch]$RowsTruncated,
        [switch]$ExpectErrors,
        [AllowNull()][object[]]$PaneLines = $null,
        [AllowNull()][object[]]$ErrorItems = $null,
        [switch]$RequireBuildSummary,
        [AllowNull()][object]$PaneSummary = $null,
        [switch]$Standalone,
        [AllowNull()][object]$StaleSummary = $null,
        [switch]$ZeroErrorsKnown,
        [switch]$RequireErrorsConfirmed,
        [int]$BlankErrors = 0,
        [int]$BlankWarnings = 0,
        [int]$BlankMessages = 0
    )
    $notes = [System.Collections.Generic.List[string]]::new()
    $flagsOk = $true
    if ($null -ne $Com.PSObject.Properties['flagsRestored']) { $flagsOk = [bool]$Com.flagsRestored }
    $restoreText = 'the Error List Errors / Warnings / Messages buttons could not be set back to their earlier state'
    if ($null -ne $Com.PSObject.Properties['restoreNote'] -and -not [string]::IsNullOrWhiteSpace([string]$Com.restoreNote)) { $restoreText += " ($([string]$Com.restoreNote))" }
    $by = $null
    $warnWhy = $null
    $verdict = { param([bool]$Accept, [string]$Reason) [PSCustomObject]@{ accept = $Accept; reason = $Reason; notes = $notes.ToArray(); flagsRestored = $flagsOk; verifiedBy = $by; warningsIncomplete = ($null -ne $warnWhy); warningsIncompleteReason = $warnWhy } }
    # re #345: an Error row without text was not read: not a compile error, not a log row, not a stale row - unknown. First, so no proof below can take it.
    if ($BlankErrors -gt 0) { return (& $verdict $false "blank-error-rows: $BlankErrors of $ErrorRows Error row(s) came back without text (the IDE had not filled them, data.comRead.blankRows), so what they say is not known") }
    # re #345 (only the Error view decides): fewer Error rows came back than the Error view counted, and the rows were not capped. The sum of the
    # three views used to catch this (unit test X3 of build-errorlist-com-m1-332); it is a rule of the Error rows themselves now.
    if ([bool]$Com.ok -and -not $RowsTruncated -and $null -ne $ErrorItems -and @($ErrorItems).Count -lt $ErrorRows) {
        return (& $verdict $false "error-rows-short: the Error view counted $ErrorRows row(s), only $(@($ErrorItems).Count) came back and the rows were not capped")
    }
    # PR #362 final review item 3: a row read whole once and never again is not "seen" by the reader (a row read while the list was refilled, round 6),
    # so the read does not wait for it - but it can be a real load error that comes and goes. Not verified, at once (the read is not made longer).
    # Measured: rounds 7-9 had errorsUnconfirmed > 0 in 2 of about 128 reads, both already list-changing (ERRORLIST_UNVERIFIED).
    if ([bool]$Com.ok -and $null -ne $Com.PSObject.Properties['errorsUnconfirmed'] -and [int]$Com.errorsUnconfirmed -gt 0) {
        return (& $verdict $false "errors-unconfirmed: $([int]$Com.errorsUnconfirmed) Error row(s) were read whole once after the first result and never again (data.comRead.listRefilled.errorsUnconfirmed); a row that came and went can be a load error")
    }
    if (-not [bool]$Com.ok -and [string]$Com.reason -eq 'expected-errors-none-read') { return (& $verdict $false 'expected-errors-none-read: the build / check failed, but the Error List showed no error row until the time was over') }
    if (-not [bool]$Com.ok) {
        if ([string]$Com.reason -eq 'errorlist-create-failed') { return (& $verdict $false 'errorlist-create-failed') }
        $why = [string]$Com.reason
        if (-not [string]::IsNullOrWhiteSpace([string]$Com.error)) { $why += ": $([string]$Com.error)" }
        if (-not $flagsOk) { $why += "; $restoreText" }
        return (& $verdict $false "com-read-failed:$why")
    }
    if ($null -ne $Com.PSObject.Properties['created'] -and [bool]$Com.created -and $null -ne $Com.PSObject.Properties['hiddenRestored'] -and -not [bool]$Com.hiddenRestored) {
        $notes.Add('the Error List window was created by this read and could not be set back to hidden / auto-hidden (it may be visible)')
    }
    $scope = ConvertFrom-TcErrorListScopeCaption -Caption ([string]$Com.caption)
    if ($scope.kind -eq 'partial') { return (& $verdict $false "scope-not-entire: the Error List caption is '$([string]$Com.caption)' (scope '$($scope.scope)'), the list is filtered") }
    if ($scope.kind -eq 'unknown') { return (& $verdict $false "scope-unknown: the Error List caption '$([string]$Com.caption)' is not a known Entire Solution caption") }
    $confirmed = ($RequireBuildSummary -and $null -ne $Com.PSObject.Properties['errorsConfirmed'] -and [bool]$Com.errorsConfirmed)
    if ($RequireErrorsConfirmed -and -not $confirmed) { return (& $verdict $false 'errors-not-confirmed: the Error List never stood still before the read, and the Error rows were not read twice with the same result') }
    if ($confirmed) {
        # re #345: rows came in during the read, the Error rows were read twice and did not change. Runtime log rows are no build errors (#66), so
        # they are not held against the summary; a compile error the summary knows must be among the rows.
        $known = $null
        if ($null -ne $PaneSummary -and [bool]$PaneSummary.found -and $null -ne $PaneSummary.errors) { $known = [int]$PaneSummary.errors }
        if ($null -eq $known) { return (& $verdict $false 'build-summary-missing: rows came in during the read and the build pane of this build gives no error count to hold the Error rows against') }
        $buildRows = @($ErrorItems | Where-Object { $null -ne $_ -and (Get-TcRuntimeLogKind $_) -ne 'runtime' -and -not [string]::IsNullOrWhiteSpace([string]$_.file) }).Count
        if ($known -gt $buildRows) {
            return (& $verdict $false "fewer-errors-than-build-summary: the build summary says $known error(s), only $buildRows of the $ErrorRows error row(s) read can be one (a file, no runtime log row)")
        }
        $warnWhy = "rows came in while the Error List was read (one flag at a time = $IsolatedTotal, all flags on = $([int]$Com.allCount)); the $ErrorRows error row(s) were read twice and did not change, so only the warning / message rows are in doubt"
        $notes.Add("warning / message rows not verified: $warnWhy")
    }
    elseif (($null -ne $Com.PSObject.Properties['othersUnfinished'] -and [bool]$Com.othersUnfinished) -or $IsolatedTotal -ne [int]$Com.allCount) {
        # Only the Error view decides (re #345, owner decision after round 12, Build / Check / GetBuildErrors alike). The warning / message rows
        # that were not read to the end (others-unfinished), or three views that do not add up to the all-on count (severity-isolation-mismatch),
        # only mark the warnings / messages incomplete. Measured: every mismatch of rounds 5-7 was an all-on count behind (7 against 107 / 256,
        # Polar2 0 against 147, #340) or a log row that came in during the read (2026-12-16), never an Error row the Error view lacked; an Error row
        # that leaves the Error view (round 5, up to 7.0 s) is caught by the Error rows' own rules (two readings in a row, 15 s watched), and
        # the all-on count drops with it, so the sum never showed it. The Error rows must still be read whole (not capped): else closed.
        $isoText = $(if ($null -ne $Com.PSObject.Properties['othersUnfinished'] -and [bool]$Com.othersUnfinished) {
                "others-unfinished: the warning / message rows were not read to the end in time (all flags on = $([int]$Com.allCount))"
            } else { "severity-isolation-mismatch: errors+warnings+messages read one flag at a time = $IsolatedTotal, all flags on = $([int]$Com.allCount)" })
        $errorsReadWhole = (-not $RowsTruncated) -and ($null -eq $Com.PSObject.Properties['errorsComplete'] -or [bool]$Com.errorsComplete)
        if (-not $errorsReadWhole) { return (& $verdict $false "$isoText; the $ErrorRows Error row(s) were not read whole (capped), so nothing else stands for them") }
        $warnWhy = "$isoText; only the Error rows decide and the $ErrorRows Error row(s) were read whole, so only the warning / message rows are in doubt"
        $notes.Add("warning / message rows not verified: $warnWhy")
    }
    if ($BlankWarnings + $BlankMessages -gt 0) {
        $blankText = "blank-rows: $(@($(if ($BlankWarnings -gt 0) { "$BlankWarnings of $([Math]::Max($BlankWarnings, [int]$Com.warningCount)) warning row(s)" }), $(if ($BlankMessages -gt 0) { "$BlankMessages of $([Math]::Max($BlankMessages, [int]$Com.messageCount)) message row(s)" })) -ne $null -join ' and ') came back without text and are not listed"
        $warnWhy = $(if ($null -ne $warnWhy) { "$warnWhy; $blankText" } else { $blankText })
        $notes.Add($blankText)
    }
    if ($LevelMismatchRows -gt 0) {
        return (& $verdict $false "error-level-mismatch: $LevelMismatchRows row(s) have an ErrorLevel that does not fit the Show* flag they were read under")
    }
    if ($ExpectErrors -and $ErrorRows -eq 0) {
        return (& $verdict $false 'expected-errors-none-read: the build / check failed but the COM list has no error row')
    }
    if ($ExpectErrors) { $by = 'caller-expects-errors' }
    elseif ($ZeroErrorsKnown -and $ErrorRows -eq 0) { $by = 'caller-confirmed-no-errors' }
    if ($Standalone -and -not $RequireBuildSummary) {
        if ($null -ne $StaleSummary -and [bool]$StaleSummary.found) {
            if ($null -ne $StaleSummary.errors -and [int]$StaleSummary.errors -gt $ErrorRows) {
                return (& $verdict $false "fewer-errors-than-last-build-summary: the last build summary in the build pane says $([int]$StaleSummary.errors) error(s), the COM list has $ErrorRows error row(s) (an Error List search text or column filter hides rows from COM)")
            }
            if ($null -ne $StaleSummary.failedProjects -and [int]$StaleSummary.failedProjects -gt 0 -and $ErrorRows -eq 0) {
                return (& $verdict $false "fewer-errors-than-last-build-summary: the last build summary says $([int]$StaleSummary.failedProjects) project(s) failed, the COM list has no error row (an Error List search text or column filter hides rows from COM)")
            }
            if ($null -eq $by) { $by = 'last-build-summary' }
        }
        elseif ($null -eq $by) {
            if ($ErrorRows -eq 0) {
                return (& $verdict $false 'errors-zero-unverified: the COM list has no error row and nothing proves that it is the whole list (no build summary in the build pane, the caller knows nothing about the build); an Error List search text or column filter shows 0 rows too')
            }
            $by = 'none'
            $notes.Add('no build summary in the build pane to compare with: an Error List search text or column filter cannot be ruled out, the error rows read are a lower bound')
        }
    }
    if ($RequireBuildSummary) {
        $by = 'build-summary'
        if ($null -eq $PaneSummary -or -not [bool]$PaneSummary.found) {
            return (& $verdict $false 'build-summary-missing: the build pane of this build has no end summary line (Build complete -- N errors / Build: ... failed), so a filtered Error List (search box, column filter) cannot be ruled out')
        }
        if ($null -ne $PaneSummary.errors -and [int]$PaneSummary.errors -gt $ErrorRows) {
            return (& $verdict $false "fewer-errors-than-build-summary: the build summary says $([int]$PaneSummary.errors) error(s), the COM list has $ErrorRows error row(s)")
        }
        if ($null -ne $PaneSummary.failedProjects -and [int]$PaneSummary.failedProjects -gt 0 -and $ErrorRows -eq 0) {
            return (& $verdict $false "fewer-errors-than-build-summary: the build summary says $([int]$PaneSummary.failedProjects) project(s) failed, the COM list has no error row")
        }
    }
    if ($null -ne $PaneLines) {
        # static analysis lines of an earlier section of the same build are not in the Error List (Select-TcCurrentPaneDiagnostics)
        $current = Select-TcCurrentPaneDiagnostics -PaneLines $PaneLines
        $dropped = @($PaneLines | Where-Object { $null -ne $_ -and $_.severity -eq 'Error' }).Count - @($current | Where-Object { $_.severity -eq 'Error' }).Count
        if ($dropped -gt 0) { $notes.Add("$dropped static analysis error line(s) of an earlier static analysis section of this build pane were not compared (the Error List keeps the last section only)") }
        $paneErrors = @($current | Where-Object { $_.severity -eq 'Error' }).Count
        if ($paneErrors -gt $ErrorRows) {
            return (& $verdict $false "fewer-errors-than-build-pane: the build pane lists $paneErrors error line(s) (last static analysis section only), the COM list has $ErrorRows error row(s)")
        }
        $unmatched = 0
        if ($RowsTruncated) { $notes.Add('the error rows were capped (re #345): the build pane lines were not matched one by one against the rows read') }
        else { $unmatched = Get-TcUnmatchedPaneErrorCount -PaneLines $current -ErrorItems $ErrorItems }
        if ($unmatched -gt 0) {
            return (& $verdict $false "build-pane-error-not-in-list: $unmatched error line(s) of the build pane have no row with the same file and text in the COM list")
        }
    }
    if (-not $flagsOk) { $notes.Add($restoreText) }
    return (& $verdict $true $null)
}

function Get-TcErrorListComFailureCode {
    <#
    .SYNOPSIS
        Error code of a COM read that was not accepted (Get-TcBuildErrors -Source COM, the default; no UIA fallback):
        ERRORLIST_UNAVAILABLE when the list was not read (COM error, timeout, helper, Error List not creatable),
        ERRORLIST_UNVERIFIED when it was read but is not provably the whole list (filter, summary, isolation).
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Reason)
    $r = [string]$Reason
    # re #345: rows were there and the IDE kept clearing the list: never replaced by the build pane, the same as blank-error-rows
    if ($r -match '^com-read-failed:list-changing') { return 'ERRORLIST_UNVERIFIED' }
    if ($r -match '^(com-error|com-read-failed|com-helper-unavailable|com-budget-exceeded|com-unavailable|errorlist-create-failed)') { return 'ERRORLIST_UNAVAILABLE' }
    return 'ERRORLIST_UNVERIFIED'
}

function Get-TcErrorListComHint {
    <#
    .SYNOPSIS
        The next step for a COM read that was not accepted, by its reason (data.comReason). Never asks to click anything in
        the IDE on its own: the user decides; Source=Auto (UIA, brings the IDE window to the front) is named as the opt-in.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Reason)
    $r = [string]$Reason
    $uia = 'Source=Auto 會改用 UI Automation 掃 Error List,但會把 IDE 視窗帶到前景，只在使用者同意時用。'
    if ($r -match '^blank-error-rows') { return 'Error List 有錯誤列讀回來是空的(筆數在 data.comRead.blankRows):讀到時限 IDE 都沒給出一份完整的清單,這些列是什麼錯誤不知道。重跑 GetBuildErrors;不要把讀到的筆數當成錯誤總數。' }
    if ($r -match '^scope-(not-entire|unknown)') { return "Error List 的範圍不是「整個方案」(Entire Solution,data.comReason 有視窗標題):請使用者在 IDE 的 Error List 把範圍選回整個方案再重跑,tcAuto 不會自己切。$uia" }
    if ($r -match '^(fewer-errors-than-last-build-summary|errors-zero-unverified)') { return "單獨讀 Error List 時證明不了是整份清單(搜尋框有字、欄位篩選，或窗格沒有 build 摘要):先跑 BuildProject(用這次 build 的摘要驗證),或請使用者清空 Error List 搜尋框與篩選後重跑 GetBuildErrors。不要把這次結果當成 0 個錯誤。$uia" }
    if ($r -match '^(build-summary-missing|fewer-errors-than-build-summary|fewer-errors-than-build-pane|build-pane-error-not-in-list|expected-errors-none-read)') { return "Error List 的列和這次 build 窗格對不上(data.comReason 有數字):多半是 Error List 搜尋框或欄位篩選藏了列。請使用者清空後重跑 BuildProject;持續出現就把 data.comReason 回報。$uia" }
    if ($r -match '^(com-read-failed:list-changing|severity-isolation-mismatch|others-unfinished|error-rows-short|errors-unconfirmed|error-level-mismatch|errors-not-confirmed)') { return 'Error List 在讀取途中變了(build 或 Check 還在寫入?):等 IDE 閒下來再重跑 GetBuildErrors;持續出現就回報 data.comReason。' }
    if ($r -match '^(com-read-failed:timeout|com-budget-exceeded|com-read-failed:count-)') { return "COM 讀取在時限內沒讀完(清單大或 IDE 忙):加大 TimeoutSec(預設 75)或 IncludeWarnings=false 再重跑。data.partial = true 時 data.errors 是已讀到的列，不是整份清單。" }
    if ($r -match '^com-helper-unavailable') { return "COM 讀取元件編譯失敗(找不到 IDE 的 EnvDTE.dll,見 data.comReason):回報這段訊息。$uia" }
    if ($r -match '^errorlist-create-failed') { return "IDE 沒有 Error List 視窗，背景也建不出來：請使用者在 IDE 開一次「檢視 > 錯誤清單」(View > Error List)再重跑。" }
    if ($r -match '^com-read-failed:flags-') { return '切 Error List 的錯誤/警告/訊息按鈕沒有生效(IDE 忙或清單被鎖住):等 IDE 閒下來重跑;data.comFlagsRestored = false 時請使用者看一下這三顆按鈕是否和原本一樣。' }
    return 'COM 呼叫失敗或 IDE 忙(data.comReason):先 GetIdeModalDialog 看有沒有對話框擋著，沒有就稍後重跑 GetBuildErrors。'
}

function Get-TcCheckUnverifiedNextStep {
    <#
    .SYNOPSIS
        The next step for CheckAllObjects (Test-TcPlcProject) when the Error List could not prove its True, by the COM reason
        (data.errorListFallbackReason) or 'list-truncated-by-ide'. Own text (refs #279): Get-TcErrorListComHint names parameters of
        GetBuildErrors that CheckAllObjects does not have, and GetBuildErrors alone does not repeat the check.
    #>
    [CmdletBinding()]
    param([AllowNull()][string]$Reason)
    $r = [string]$Reason
    $stopLog = 'PLC 或 target 在寫 log 時先停掉(PlcLogout、SetSystemState 切到 Config,或關掉寫 log 的程式;target 是實機時先問使用者)'
    if ($r -match '^list-truncated-by-ide') { return "XAE 自己截斷了 Error List,少了哪些列不知道。$stopLog。ResetSolution 清不掉那一列(實測 2026-12-16,4026 VS2022),只重跑 CheckAllObjects 也還是未驗證。重開 IDE、PlcLogout、切 Config 能不能清掉都沒試過。把這個結果回報使用者,不要當成通過;不要只清空 Error List:載入錯誤列也會一起不見。" }
    if ($r -match '^blank-error-rows') { return 'Error List 有錯誤列讀回來是空的(筆數在 data.errorListBlankRows):讀到時限 IDE 都沒給出一份完整的清單。重跑 CheckAllObjects;每次都有空白列就回報 data.errorListBlankRows。' }
    if ($r -match '^tree-scan-incomplete') { return '專案樹沒有掃完(原因在 data.treeScan.reason):先用 GetIdeModalDialog 看有沒有對話框擋著,等 IDE 閒下來再重跑 CheckAllObjects;每次都掃不完就回報 data.treeScan。' }
    if ($r -match '^(com-read-failed:(timeout|count-|list-changing)|com-budget-exceeded|severity-isolation-mismatch|others-unfinished|error-rows-short|errors-unconfirmed|error-level-mismatch)') { return "Error List 沒讀完,或讀的時候還在變。$stopLog,等清單不再增加後重跑 CheckAllObjects。" }
    if ($r -match '^scope-') { return 'Error List 的範圍不是「整個方案」:請使用者在 IDE 的 Error List 選回整個方案(Entire Solution),再重跑 CheckAllObjects。' }
    if ($r -match '^(fewer-errors-than-last-build-summary|errors-zero-unverified)') { return 'Error List 的錯誤列比上一次 build 摘要少:先跑 BuildProject 更新摘要,並請使用者確認 Error List 搜尋框和欄位篩選是空的,再重跑 CheckAllObjects。' }
    if ($r -match '^com-helper-unavailable') { return 'COM 讀取元件編譯失敗(原因在 data.errorListFallbackReason):重跑 CheckAllObjects 也不會好,把這段訊息回報。' }
    if ($r -match '^errorlist-create-failed') { return 'IDE 沒有 Error List 視窗:請使用者開一次「檢視 > 錯誤清單」(View > Error List),再重跑 CheckAllObjects。' }
    return '先用 GetIdeModalDialog 看有沒有對話框擋著,等 IDE 閒下來再重跑 CheckAllObjects;持續出現就回報 data.errorListFallbackReason。'
}

function Get-TcErrorListComAssemblyPaths {
    <#
    .SYNOPSIS
        EnvDTE.dll / EnvDTE80.dll of the connected IDE (...\Common7\IDE\PublicAssemblies next to the IDE exe), else of an
        installed TcXaeShell / VS2022; $null when none is found.
    #>
    [CmdletBinding()]
    param([int]$IdeProcessId = 0)
    $dirs = [System.Collections.Generic.List[string]]::new()
    if ($IdeProcessId -gt 0) {
        try {
            $exe = [string](Get-Process -Id $IdeProcessId -ErrorAction Stop).MainModule.FileName
            if (-not [string]::IsNullOrWhiteSpace($exe)) { $dirs.Add((Join-Path (Split-Path -Parent $exe) 'PublicAssemblies')) }
        }
        catch { Write-Verbose "Get-TcErrorListComAssemblyPaths: IDE exe path not readable ($($_.Exception.Message))" }
    }
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    if (-not [string]::IsNullOrWhiteSpace($pf86)) { $dirs.Add((Join-Path $pf86 'Beckhoff\TcXaeShell\Common7\IDE\PublicAssemblies')) }
    foreach ($pf in @($env:ProgramFiles, $pf86)) {
        if ([string]::IsNullOrWhiteSpace($pf)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $pf 'Microsoft Visual Studio') -Directory -ErrorAction SilentlyContinue)) {
            foreach ($ed in @(Get-ChildItem -LiteralPath $d.FullName -Directory -ErrorAction SilentlyContinue)) {
                $dirs.Add((Join-Path $ed.FullName 'Common7\IDE\PublicAssemblies'))
            }
        }
    }
    foreach ($dir in $dirs) {
        $a = Join-Path $dir 'EnvDTE.dll'
        $b = Join-Path $dir 'EnvDTE80.dll'
        if ((Test-Path -LiteralPath $a -PathType Leaf) -and (Test-Path -LiteralPath $b -PathType Leaf)) {
            # VS2022 EnvDTE80 type-forwards DTE2 / ErrorList to Microsoft.VisualStudio.Interop (same folder): compile and load need it too
            $c = Join-Path $dir 'Microsoft.VisualStudio.Interop.dll'
            if (Test-Path -LiteralPath $c -PathType Leaf) { return @($a, $b, $c) }
            return @($a, $b)
        }
    }
    return $null
}

function Initialize-TcErrorListComTypes {
    <#
    .SYNOPSIS
        Compiles ErrorListComReader.cs once per process (Add-Type). Returns { ok; reason }.
        A failure is cached only for $script:TcErrorListComRetryAfterSec seconds and for the IDE process it happened with
        (assemblies of another IDE, or a transient load error, may work later, review #332 N5).
    #>
    [CmdletBinding()]
    param([int]$IdeProcessId = 0)
    $st = $script:TcErrorListComTypeState
    if ($null -ne $st) {
        if ($st.ok) { return $st }
        $age = ([DateTime]::UtcNow - [DateTime]$st.at).TotalSeconds
        if ($age -lt [double]$script:TcErrorListComRetryAfterSec -and [int]$st.idePid -eq $IdeProcessId) { return $st }
    }
    $state = [PSCustomObject]@{ ok = $false; reason = $null; at = [DateTime]::UtcNow; idePid = $IdeProcessId }
    if (([System.Management.Automation.PSTypeName]'TcAutomation.ErrorListComReader').Type) {
        $state.ok = $true
        $script:TcErrorListComTypeState = $state
        return $state
    }
    try {
        $csPaths = @((Join-Path $PSScriptRoot 'ErrorListComCore.cs'), (Join-Path $PSScriptRoot 'ErrorListComReader.cs'))
        foreach ($cs in $csPaths) {
            if (-not (Test-Path -LiteralPath $cs -PathType Leaf)) { throw "$([IO.Path]::GetFileName($cs)) not found next to the module ($cs)" }
        }
        $paths = Get-TcErrorListComAssemblyPaths -IdeProcessId $IdeProcessId
        # the compiled assembly binds EnvDTE / EnvDTE80 (and Interop) by identity at the first call: they are not in the GAC,
        # so load them from the IDE folder first (measured 2026-11-23: without this the first Read fails with FileNotFoundException)
        if ($null -ne $paths) { foreach ($p in $paths) { [void][System.Reflection.Assembly]::LoadFrom($p) } }
        $refs = if ($null -ne $paths) { @($paths) } else { @('EnvDTE', 'EnvDTE80') }
        Add-Type -Path $csPaths -ReferencedAssemblies $refs -ErrorAction Stop
        $state.ok = $true
    }
    catch {
        $state.reason = "com-helper-unavailable: $($_.Exception.Message)"
    }
    $script:TcErrorListComTypeState = $state
    return $state
}

function ConvertTo-TcErrorListComStage {
    <#
    .SYNOPSIS
        The steps of a COM Error List read (TcAutomation.ErrorListComStage) as data.comRead.stages (re #345): name, complete ($false = the
        read ended there), ms, count (last row count seen, $null = none read), rowsRead / rowPasses / rowMs, countMs (refilterMs is part
        of it), flagSetMs, sleepMs.
    #>
    [CmdletBinding()]
    param([AllowNull()]$Stages)
    foreach ($s in @($Stages)) {
        if ($null -eq $s) { continue }
        [PSCustomObject]@{
            name       = [string]$s.Name
            complete   = [bool]$s.Complete
            ms         = [Math]::Round([double]$s.Ms, 1)
            count      = $(if ([int]$s.Count -ge 0) { [int]$s.Count } else { $null })
            rowsRead   = [int]$s.RowsRead
            rowPasses  = [int]$s.RowPasses
            rowMs      = [Math]::Round([double]$s.RowMs, 1)
            countMs    = [Math]::Round([double]$s.CountMs, 1)
            refilterMs = [Math]::Round([double]$s.RefilterMs, 1)
            flagSetMs  = [Math]::Round([double]$s.FlagSetMs, 1)
            sleepMs    = [Math]::Round([double]$s.SleepMs, 1)
        }
    }
}

function Read-TcErrorListCom {
    <#
    .SYNOPSIS
        Calls the C# reader on the connected DTE (through Invoke-TcComRetry: busy / dead RPC retried once, IDE_* classified).
        Returns { ok; reason; error; caption; allCount; errorCount; warningCount; messageCount; partial; errorsComplete;
        warningsComplete; messagesComplete; flagsRestored; flagsChanged; flagsBefore; flagsAfter; restoreNote; created;
        hiddenRestored; ms; budgetMs; timing; stages; attempts; callMs; blankErrors; blankWarnings; blankMessages; blankSeen; blankWaitMs;
        errors; warnings; messages }. blank* (re #345): rows that still had no text at the end, the most one pass met, the time spent waiting for them.
        ms / timing / stages belong to the last attempt, callMs to the whole call (all attempts and the waits between them), re #345.
        Never throws: an exception of Invoke-TcComRetry (IDE_BUSY, IDE_CRASHED, IDE_MODAL_DIALOG, CALL_DEADLINE_EXCEEDED)
        becomes ok = $false with the text in error, and flagsRestored of the last attempt is kept (review #332 S1).
        Mocked in unit tests.
    .DESCRIPTION
        Retry rule (S1): the flags of the FIRST attempt are passed to every later one, so a retry never reads the user's view
        from a state the helper changed. An attempt that changed the flags and could not put them back is not retried.
        Budget: -MaxMs covers the fixed work (flags, polls); every row that is fetched adds its own time up to -CapMs
        (PR #332 real-machine report item 2: 529 rows need more than a flat 7.5 s). A read that runs out of time keeps the rows
        it has (partial = $true, errors / warnings / messages hold them), it never answers with an empty list.
        -FetchWarnings:$false / -FetchMessages:$false: those rows are only counted (the count still enters the isolation sum).
        -ReadLevel:$false: ErrorItem.ErrorLevel is not read (hosts without a level table, one COM call less per row).
        -ConfirmErrors / -ConfirmMinMs / -ConfirmAlways (re #345, a build): rows that arrive during the read cost a second look at the Error rows instead of a
        whole second round (result errorsConfirmed, warningsChanged); see the header of ErrorListComCore.cs.
    #>
    [CmdletBinding()]
    param(
        [int]$MaxMs,
        [int]$CapMs = 0,
        [bool]$FetchWarnings = $true,
        [bool]$FetchMessages = $true,
        [bool]$ReadLevel = $true,
        [int]$MaxRowsPerSeverity = 0,
        [bool]$ConfirmErrors = $false,
        [int]$ConfirmMinMs = 0,
        [bool]$ConfirmAlways = $false
    )
    $dte = $script:TcDte
    $settle = [int]$script:TcErrorListComSettleMs
    $perRowMs = [int]$script:TcErrorListComPerRowMs
    $cap = [Math]::Max($MaxMs, $CapMs)
    $opts = [TcAutomation.ErrorListComOptions]::new()
    $opts.SettleMs = $settle
    $opts.MaxMs = $MaxMs
    $opts.CapMs = $cap
    $opts.PerRowMs = $perRowMs
    $opts.FetchWarnings = $FetchWarnings
    $opts.FetchMessages = $FetchMessages
    $opts.ReadLevel = $ReadLevel
    $opts.MaxRowsPerSeverity = [Math]::Max(0, $MaxRowsPerSeverity)
    $opts.ConfirmErrors = $ConfirmErrors
    $opts.ConfirmMinMs = [Math]::Max(0, $ConfirmMinMs)
    $opts.ConfirmAlways = $ConfirmAlways
    $opts.ErrorsMaxMs = [int]$script:TcErrorListErrorsMaxMs
    $opts.RetryMs = [int]$script:TcErrorListRetryMs
    $opts.ErrorsExpected = [bool]$script:TcErrorListErrorsExpected
    $opts.ZeroHoldMs = [int]$script:TcErrorListZeroHoldMs
    $opts.ErrorsObserveMs = [int]$script:TcErrorListErrorsObserveMs
    $opts.AllCatchUpMs = [int]$script:TcErrorListAllCatchUpMs
    $ctx = @{ orig = $null; last = $null; created = $false; hiddenOk = $true; attempts = 0 }
    $callWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $prevDeadline = $script:TcComCallDeadline
    $mine = (Get-TcComClockUtc).AddMilliseconds([Math]::Max(1000, $cap * 2))
    if ($null -eq $prevDeadline -or $mine -lt [DateTime]$prevDeadline) { $script:TcComCallDeadline = $mine }
    $r = $null
    $thrown = $null
    try {
        $r = Invoke-TcComRetry -MaxRetries 2 -OperationName 'ErrorList.ErrorItems' -ScriptBlock {
            $ctx.attempts++
            if ($ctx.attempts -gt 1) {
                # the second attempt gets the time the first one left, so both stay inside one limit
                $left = [int][Math]::Max(1000, $cap - $callWatch.ElapsedMilliseconds)
                $opts.CapMs = $left; $opts.MaxMs = [Math]::Min($MaxMs, $left)
            }
            $res = [TcAutomation.ErrorListComReader]::Read($dte, $opts, [bool[]]$ctx.orig)
            $ctx.last = $res
            # a retry finds the window the first attempt created (hidden again): the creation is not lost
            if ($res.Created) { $ctx.created = $true }
            if (-not $res.HiddenRestored) { $ctx.hiddenOk = $false }
            if ($null -eq $ctx.orig -and $res.FlagsRead) { $ctx.orig = [bool[]]@($res.FlagsBefore) }
            $kind = Get-TcComRpcFailureKind -Exception ([PSCustomObject]@{ Message = [string]$res.Error; HResult = [int]$res.HResult; InnerException = $null })
            if ($res.Reason -eq 'com-error' -and ($kind.Busy -or $kind.DeadRpc)) {
                # damaged view: never read the flags again, hand the result back as it is
                if ($res.FlagsChanged -and -not $res.FlagsRestored) { return $res }
                # busy / dead RPC reaches Invoke-TcComRetry (retry, IDE_BUSY / IDE_CRASHED)
                throw [System.Runtime.InteropServices.COMException]::new([string]$res.Error, [int]$res.HResult)
            }
            $res
        }
    }
    catch { $thrown = $_ }
    finally { $script:TcComCallDeadline = $prevDeadline }
    $callMs = [Math]::Round($callWatch.Elapsed.TotalMilliseconds, 1)
    $rowsOf = { param($list) @(@($list) | Where-Object { $null -ne $_ }) }
    if ($null -eq $r) {
        $last = $ctx.last
        $msg = if ($null -ne $thrown) { [string]$thrown.Exception.Message } else { 'no result' }
        $restored = $true
        $changed = $false
        # re #345: the numbers of the last attempt are kept (its rows are not: the caller gets no list from a read that was given up)
        $lastMs = 0; $lastTiming = ''; $lastStage = ''; $lastStages = @(); $lastAll = -1
        if ($null -ne $last) {
            $restored = [bool]$last.FlagsRestored; $changed = [bool]$last.FlagsChanged
            $lastMs = [Math]::Round([double]$last.Ms, 1); $lastTiming = [string]$last.Timing; $lastStage = [string]$last.Stage; $lastAll = [int]$last.AllCount
            $lastStages = @(ConvertTo-TcErrorListComStage -Stages $last.Stages)
        }
        return [PSCustomObject]@{
            ok = $false; reason = 'com-error'; error = $msg; caption = ''; allCount = $lastAll
            errorCount = -1; warningCount = -1; messageCount = -1
            partial = $false; errorsComplete = $false; warningsComplete = $false; messagesComplete = $false
            flagsRestored = $restored; flagsChanged = $changed; flagsBefore = @(if ($null -ne $ctx.orig) { $ctx.orig }); flagsAfter = @(); restoreNote = ''
            ms = $lastMs; budgetMs = $cap; timing = $lastTiming; stage = $lastStage; stages = $lastStages; attempts = [int]$ctx.attempts; callMs = $callMs
            errorsTruncated = $false; warningsTruncated = $false; messagesTruncated = $false
            errorsConfirmed = $false; warningsChanged = $false; othersUnfinished = $false
            blankErrors = 0; blankWarnings = 0; blankMessages = 0; blankSeen = 0; blankWaitMs = 0; indexErrors = 0; falseZeros = 0; zeroHeldMs = 0
            errorsObservedMs = 0; errorsSeen = 0; errorsCameAndWent = 0; errorsLacking = @(); errorsUnconfirmed = 0
            created = [bool]$ctx.created; hiddenRestored = [bool]$ctx.hiddenOk
            errors = @(); warnings = @(); messages = @()
        }
    }
    [PSCustomObject]@{
        ok            = [bool]$r.Ok
        reason        = [string]$r.Reason
        error         = [string]$r.Error
        caption       = [string]$r.Caption
        allCount      = [int]$r.AllCount
        errorCount    = [int]$r.ErrorCount
        warningCount  = [int]$r.WarningCount
        messageCount  = [int]$r.MessageCount
        partial       = [bool]$r.Partial
        errorsComplete   = [bool]$r.ErrorsComplete
        warningsComplete = [bool]$r.WarningsComplete
        messagesComplete = [bool]$r.MessagesComplete
        errorsConfirmed  = [bool]$r.ErrorsConfirmed
        warningsChanged  = [bool]$r.WarningsChanged
        othersUnfinished = [bool]$r.OthersUnfinished
        blankErrors      = [int]$r.BlankErrors
        blankWarnings    = [int]$r.BlankWarnings
        blankMessages    = [int]$r.BlankMessages
        blankSeen        = [int]$r.BlankSeen
        blankWaitMs      = [Math]::Round([double]$r.BlankWaitMs, 0)
        indexErrors      = [int]$r.IndexErrors
        falseZeros       = [int]$r.FalseZeros
        zeroHeldMs       = [Math]::Round([double]$r.ZeroHeldMs, 0)
        errorsObservedMs = [Math]::Round([double]$r.ErrorsObservedMs, 0)
        errorsSeen       = [int]$r.ErrorsSeen
        errorsCameAndWent = [int]$r.ErrorsCameAndWent
        # re #345 round 6: the rows the last result lacked (at most 5) and the keys never seen in two readings in a row
        errorsLacking    = @($r.ErrorsLacking | ForEach-Object { [PSCustomObject]@{ description = [string]$_.Description; file = [string]$_.FileName; line = [int]$_.Line; project = [string]$_.Project; readings = [int]$_.Readings } })
        errorsUnconfirmed = [int]$r.ErrorsUnconfirmed
        flagsRestored = [bool]$r.FlagsRestored
        flagsChanged  = [bool]$r.FlagsChanged
        flagsBefore   = @($r.FlagsBefore)
        flagsAfter    = @($r.FlagsAfter)
        restoreNote   = [string]$r.RestoreNote
        created       = [bool]($ctx.created -or $r.Created)
        hiddenRestored = [bool]($ctx.hiddenOk -and $r.HiddenRestored)
        ms            = [Math]::Round([double]$r.Ms, 1)
        budgetMs      = [int]$r.BudgetMs
        timing        = [string]$r.Timing
        stage         = [string]$r.Stage
        stages        = @(ConvertTo-TcErrorListComStage -Stages $r.Stages)
        attempts      = [int]$ctx.attempts
        callMs        = $callMs
        errorsTruncated   = [bool]$r.ErrorsTruncated
        warningsTruncated = [bool]$r.WarningsTruncated
        messagesTruncated = [bool]$r.MessagesTruncated
        errors        = & $rowsOf $r.Errors
        warnings      = & $rowsOf $r.Warnings
        messages      = & $rowsOf $r.Messages
    }
}

function Get-TcErrorListViaCom {
    <#
    .SYNOPSIS
        The COM read of the Error List as the data of a Get-TcBuildErrors result.
        Returns { accepted; reason; data; partial; elapsedMs; flagsRestored; errorListCreated; errorListHidden }: accepted = $true
        -> data is complete and may be returned as is; $false -> reason says why the UIA scan must read instead (data is $null;
        flagsRestored $false when the user's Error List buttons could not be put back). partial = the rows a COM read that did
        not finish had read (errors / warnings / messages / counts / *Complete / reason), $null when none: the caller shows
        them if the UIA scan cannot do better, marked partial. errorListCreated = this read created the Error List tab;
        errorListHidden = $false when that new tab could not be hidden / auto-hidden again (also on rejections).
    .PARAMETER ExpectErrors
        The caller knows the build / check failed (see Get-TcErrorListComVerdict).
    .PARAMETER ZeroErrorsKnown
        The caller knows there is no error (CheckAllObjects returned True): 0 error rows need no further proof.
    .PARAMETER BuildPaneText
        Build pane text of THIS build (Build-TcProject): cross-checked against the error rows and used for the codes.
        Without it the pane is read here for the codes and for the standalone check (the pane may belong to an earlier build:
        matches on file + text, the last summary only, see Get-TcErrorListComVerdict -Standalone).
    .PARAMETER RequireBuildSummary
        The caller decides success from the result (Build-TcProject): accept only with an end summary of -BuildPaneText.
    .PARAMETER MaxMs
        Budget of the fixed work of the COM path (compile of the helper, flags, polls, pane); checked between steps.
    .PARAMETER CapMs
        Hard cap of the whole COM path including the time each fetched row adds (default = MaxMs: no extension).
    .PARAMETER ErrorsStableMs
        > 0 (with -RequireBuildSummary): the list never stood still before this read; accepted only when the Error rows were read twice,
        at least this long apart, with the same result.
    #>
    [CmdletBinding()]
    param(
        [bool]$IncludeWarnings = $true,
        [bool]$IncludeMessages = $false,
        [int]$MaxMs = 0,
        [int]$CapMs = 0,
        [switch]$ExpectErrors,
        [switch]$ZeroErrorsKnown,
        [AllowNull()][string]$BuildPaneText = $null,
        [switch]$RequireBuildSummary,
        [int]$MaxRowsPerSeverity = 0,
        [int]$ErrorsStableMs = 0
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $flagsRestored = $true
    $comTiming = $null
    $errorListCreated = $false
    $errorListHidden = $true
    $partial = $null
    $reject = { param([string]$Why) [PSCustomObject]@{ accepted = $false; reason = $Why; data = $null; partial = $partial; comRead = $comTiming; elapsedMs = [int]$sw.ElapsedMilliseconds; flagsRestored = $flagsRestored; errorListCreated = $errorListCreated; errorListHidden = $errorListHidden } }
    if ($null -eq $script:TcDte) { return (& $reject 'com-unavailable: no DTE connection') }
    if ($MaxMs -le 0) { $MaxMs = [int]$script:TcErrorListComDefaultMaxMs }
    $capEff = [Math]::Max($MaxMs, $CapMs)
    try {
        # a deciding caller needs the summary of THIS build before anything is read (cheap, and no flag is touched without it)
        $paneSummary = $null
        if ($RequireBuildSummary) {
            $paneSummary = ConvertFrom-TcBuildPaneSummary -Text $BuildPaneText
            if (-not $paneSummary.found) {
                return (& $reject 'build-summary-missing: the build pane of this build has no end summary line (Build complete -- N errors / Build: ... failed), so a filtered Error List (search box, column filter) cannot be ruled out')
            }
        }
        $idePid = 0
        if ($null -ne $script:TcIdeProcessId) { try { $idePid = [int]$script:TcIdeProcessId } catch { $idePid = 0 } }
        $ts = Initialize-TcErrorListComTypes -IdeProcessId $idePid
        if (-not $ts.ok) { return (& $reject ([string]$ts.reason)) }
        # re #345: the time before the read (helper compile, DTE.Version, build pane) can use up the limit: comRead says so (stage 'prepare')
        $notStarted = {
            [PSCustomObject]@{
                reason = 'budget-exceeded'; stage = 'prepare'; readMs = $null; budgetMs = $capEff; timing = ''
                expected = [PSCustomObject]@{ all = $null; errors = $null; warnings = $null; messages = $null }; rowsRead = 0
                prepareMs = [int]$sw.ElapsedMilliseconds; callMs = $null; attempts = 0; stages = @()
            }
        }
        if ($sw.ElapsedMilliseconds -gt $capEff) { $comTiming = & $notStarted; return (& $reject "com-budget-exceeded: $([int]$sw.ElapsedMilliseconds) ms used before the read (budget $capEff ms)") }

        $dteMajor = $null
        try {
            $ver = [string](Invoke-TcComRetry -MaxRetries 2 -OperationName 'DTE.Version' -ScriptBlock { $script:TcDte.Version })
            if ($ver -match '^(\d+)\.') { $dteMajor = [int]$Matches[1] }
        }
        catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw } }
        # ErrorLevel only where the host has a level table (it is the cross-check there); one COM call less per row elsewhere
        $readLevel = ($null -ne $dteMajor -and $null -ne $script:TcErrorLevelSeverityByDteMajor[$dteMajor])

        # The build pane is read BEFORE the list (#336): the compiler codes come from it, and a read that stops early (timeout) keeps its rows
        # with codes too. The pane may be older than the list when the caller gave none: no count cross-check from its lines then.
        $paneText = $BuildPaneText
        if ([string]::IsNullOrWhiteSpace($paneText)) {
            try {
                $pr = Invoke-TcComRetry -MaxRetries 2 -OperationName 'Read build output' -ScriptBlock { Get-TcBuildOutputPane }
                if ($null -ne $pr -and [string]$pr.status -eq 'read') { $paneText = [string]$pr.text }
            }
            catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw } }
        }
        $paneLines = $null
        if (-not [string]::IsNullOrWhiteSpace($paneText)) { $paneLines = ConvertFrom-TcBuildPaneDiagnostics -Text $paneText }
        if ($sw.ElapsedMilliseconds -gt $capEff) { $comTiming = & $notStarted; return (& $reject "com-budget-exceeded: $([int]$sw.ElapsedMilliseconds) ms used before the read (budget $capEff ms)") }

        # the row cap is passed only when asked for: a caller that wants every row calls the reader exactly as before
        $readArgs = @{ MaxMs = [Math]::Max(500, $MaxMs - [int]$sw.ElapsedMilliseconds); CapMs = [Math]::Max(500, $capEff - [int]$sw.ElapsedMilliseconds)
            FetchWarnings = $IncludeWarnings; FetchMessages = $IncludeMessages; ReadLevel = $readLevel }
        if ($MaxRowsPerSeverity -gt 0) { $readArgs['MaxRowsPerSeverity'] = $MaxRowsPerSeverity }
        if ($RequireBuildSummary) {
            $readArgs['ConfirmErrors'] = $true
            $readArgs['ConfirmMinMs'] = [int]$script:TcErrorListConfirmMs
            if ($ErrorsStableMs -gt 0) { $readArgs['ConfirmMinMs'] = $ErrorsStableMs; $readArgs['ConfirmAlways'] = $true }
        }
        $prepareMs = [int]$sw.ElapsedMilliseconds
        # A failed check / build has Error rows: an empty list is read again until the limit (a script flag, like TcBuildErrorsStableMs)
        $script:TcErrorListErrorsExpected = [bool]$ExpectErrors
        if ($RequireBuildSummary -and $null -ne $paneSummary -and ([int]$paneSummary.errors -gt 0 -or [int]$paneSummary.failedProjects -gt 0)) { $script:TcErrorListErrorsExpected = $true }
        try { $com = Read-TcErrorListCom @readArgs }
        finally { $script:TcErrorListErrorsExpected = $false }
        if ($null -eq $com) { return (& $reject 'com-read-failed:no result') }
        # re #345: where the read time went, also (above all) when the read fails: refilter / Count / per-row / wait, and the step it was in
        $getProp = { param($o, [string]$n, $d) if ($null -ne $o.PSObject.Properties[$n]) { $o.$n } else { $d } }
        # re #345: a row without text was not read. Counted here from the rows as well, so no reader can hand one on
        $blankOf = { param($list) @(@($list) | Where-Object { $null -ne $_ -and [string]::IsNullOrWhiteSpace([string]$_.Description) }).Count }
        $textOf = { param($list) @(@($list) | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.Description) }) }
        $blankRows = [PSCustomObject]@{
            errors   = [Math]::Max([int](& $getProp $com 'blankErrors' 0), (& $blankOf $com.errors))
            warnings = [Math]::Max([int](& $getProp $com 'blankWarnings' 0), (& $blankOf $com.warnings))
            messages = [Math]::Max([int](& $getProp $com 'blankMessages' 0), (& $blankOf $com.messages))
            seen     = [int](& $getProp $com 'blankSeen' 0)
            waitedMs = (& $getProp $com 'blankWaitMs' 0)
        }
        # the same cause, seen in other ways: the list was shorter than its Count, or stood at 0 for a moment
        $listRefilled = [PSCustomObject]@{ indexErrors = [int](& $getProp $com 'indexErrors' 0); falseZeros = [int](& $getProp $com 'falseZeros' 0); zeroHeldMs = (& $getProp $com 'zeroHeldMs' 0)
            errorsObservedMs = (& $getProp $com 'errorsObservedMs' 0); errorsSeen = [int](& $getProp $com 'errorsSeen' 0); errorsCameAndWent = [int](& $getProp $com 'errorsCameAndWent' 0)
            errorsLacking = @(& $getProp $com 'errorsLacking' @()); errorsUnconfirmed = [int](& $getProp $com 'errorsUnconfirmed' 0) }
        $rowsWithText = @{ Error = @(& $textOf $com.errors); Warning = @(& $textOf $com.warnings); Message = @(& $textOf $com.messages) }
        $readWhole = ([bool]$com.ok -and $blankRows.errors -eq 0)
        $comTiming = [PSCustomObject]@{
            reason   = [string](& $getProp $com 'reason' '')
            stage    = [string](& $getProp $com 'stage' '')
            readMs   = (& $getProp $com 'ms' $null)
            budgetMs = (& $getProp $com 'budgetMs' $null)
            timing   = [string](& $getProp $com 'timing' '')
            expected = [PSCustomObject]@{ all = $(if ([int](& $getProp $com 'allCount' -1) -ge 0) { [int]$com.allCount } else { $null }); errors = $(if ([int](& $getProp $com 'errorCount' -1) -ge 0) { [int]$com.errorCount } else { $null }); warnings = $(if ([int](& $getProp $com 'warningCount' -1) -ge 0) { [int]$com.warningCount } else { $null }); messages = $(if ([int](& $getProp $com 'messageCount' -1) -ge 0) { [int]$com.messageCount } else { $null }) }
            rowsRead = ($rowsWithText.Error.Count + $rowsWithText.Warning.Count + $rowsWithText.Message.Count)
            blankRows = $blankRows
            listRefilled = $listRefilled
            prepareMs = $prepareMs
            callMs   = (& $getProp $com 'callMs' $null)
            attempts = (& $getProp $com 'attempts' $null)
            stages   = @(& $getProp $com 'stages' @())
        }
        if ($null -ne $com.PSObject.Properties['flagsRestored']) { $flagsRestored = [bool]$com.flagsRestored }
        if ($null -ne $com.PSObject.Properties['created']) { $errorListCreated = [bool]$com.created }
        if ($null -ne $com.PSObject.Properties['hiddenRestored']) { $errorListHidden = [bool]$com.hiddenRestored }
        $errorsTruncated = ($null -ne $com.PSObject.Properties['errorsTruncated'] -and [bool]$com.errorsTruncated)
        $warningsTruncated = ($null -ne $com.PSObject.Properties['warningsTruncated'] -and [bool]$com.warningsTruncated)

        $items = @{ Error = [System.Collections.Generic.List[object]]::new(); Warning = [System.Collections.Generic.List[object]]::new(); Message = [System.Collections.Generic.List[object]]::new() }
        foreach ($r in $rowsWithText.Error) { $items.Error.Add((ConvertTo-TcErrorListComItem -Row $r -Severity 'Error')) }
        foreach ($r in $rowsWithText.Warning) { $items.Warning.Add((ConvertTo-TcErrorListComItem -Row $r -Severity 'Warning')) }
        foreach ($r in $rowsWithText.Message) { $items.Message.Add((ConvertTo-TcErrorListComItem -Row $r -Severity 'Message')) }
        # Compiler codes from the build pane (Error and Warning rows); no match -> $null. One index for all rows (S6). Done before the partial
        # result is built: a read that stopped early keeps rows with their codes (#336, the rows had code = null before).
        if ($null -ne $paneLines -and @($paneLines).Count -gt 0) {
            $paneIndex = New-TcPaneLineIndex -PaneLines $paneLines
            foreach ($sev in @('Error', 'Warning')) {
                foreach ($it in $items[$sev]) { $it.code = Resolve-TcErrorItemCode -Item $it -PaneLines $paneLines -Index $paneIndex }
            }
        }
        if (-not $readWhole -and $items.Error.Count + $items.Warning.Count + $items.Message.Count -gt 0) {
            # the read did not finish: what it read is kept, marked partial (never an empty list that hides it)
            $partial = [PSCustomObject]@{
                reason           = $(if ($blankRows.errors -gt 0) { 'blank-error-rows' } else { [string]$com.reason })
                errors           = $items.Error.ToArray()
                warnings         = $items.Warning.ToArray()
                messages         = $items.Message.ToArray()
                errorsComplete   = ([bool]$com.errorsComplete -and $blankRows.errors -eq 0)
                warningsComplete = ([bool]$com.warningsComplete -and $blankRows.warnings -eq 0)
                messagesComplete = ([bool]$com.messagesComplete -and $blankRows.messages -eq 0)
                expected         = [PSCustomObject]@{ errors = $(if ([int]$com.errorCount -ge 0) { [int]$com.errorCount } else { $null }); warnings = $(if ([int]$com.warningCount -ge 0) { [int]$com.warningCount } else { $null }); messages = $(if ([int]$com.messageCount -ge 0) { [int]$com.messageCount } else { $null }) }
                readMs           = $com.ms
                timing           = [string]$com.timing
            }
        }
        $isolatedTotal = 0
        $levelMismatch = 0
        $levelCounts = 'not-read'
        if ($com.ok) {
            $isolatedTotal = [int]$com.errorCount + [int]$com.warningCount + [int]$com.messageCount
            if ($readLevel) {
                $levelMismatch = Get-TcErrorLevelMismatchCount -DteMajor $dteMajor -ErrorRows $rowsWithText.Error -WarningRows $rowsWithText.Warning -MessageRows $rowsWithText.Message
                $lc = [System.Collections.Generic.List[string]]::new()
                foreach ($pair in @(@('Error', $rowsWithText.Error), @('Warning', $rowsWithText.Warning), @('Message', $rowsWithText.Message))) {
                    foreach ($g in @(@($pair[1]) | Group-Object -Property Level | Sort-Object Name)) { $lc.Add("$($pair[0])[level $($g.Name)]=$($g.Count)") }
                }
                $levelCounts = $lc -join ' '
            }
        }

        $freshPane = -not [string]::IsNullOrWhiteSpace($BuildPaneText)
        # a complete read that ended a hair after the budget (the restore of the buttons runs after the work, #336) is still the whole list: it
        # is thrown away only when it is clearly late (more than 300 ms or 10 % over)
        if ($com.ok -and $sw.ElapsedMilliseconds -gt ($capEff + [Math]::Max(300, [int]($capEff / 10)))) { return (& $reject "com-budget-exceeded: $([int]$sw.ElapsedMilliseconds) ms used after the read (budget $capEff ms)") }
        # PR #332 report item 8: a read of GetBuildErrors by itself has no pane of THIS build; the last summary of the pane is
        # the only thing that can show rows hidden by a search text (Get-TcErrorListComVerdict -Standalone)
        $standalone = ($com.ok -and -not $freshPane)
        $staleSummary = $null
        if ($standalone) { $staleSummary = ConvertFrom-TcBuildPaneSummary -Text $paneText -LastOnly }

        $verdict = Get-TcErrorListComVerdict -Com $com -ErrorRows ([int]$com.errorCount) -LevelMismatchRows $levelMismatch -IsolatedTotal $isolatedTotal `
            -ExpectErrors:$ExpectErrors -PaneLines $(if ($freshPane) { $paneLines } else { $null }) -ErrorItems $items.Error.ToArray() `
            -RequireBuildSummary:$RequireBuildSummary -PaneSummary $paneSummary -RowsTruncated:$errorsTruncated `
            -Standalone:$standalone -StaleSummary $staleSummary -ZeroErrorsKnown:$ZeroErrorsKnown -RequireErrorsConfirmed:($ErrorsStableMs -gt 0) `
            -BlankErrors $blankRows.errors -BlankWarnings $blankRows.warnings -BlankMessages $blankRows.messages
        if (-not $verdict.accept) { return (& $reject ([string]$verdict.reason)) }

        $unresolvedCodes = @($items.Error | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.code) }).Count

        # #336: warnings that are not compiler warnings stay in data.warnings (the Error List as it is) but are not counted, so counts.warnings
        # matches the "Build complete -- N errors, M warnings" line (and Build-TcProject data.warnings): the XAE build-result rows of earlier failed
        # builds (xaeLogItems) and the project-setting warnings on a .plcproj file (projectSettingItems). Only rows that were fetched can be told.
        $xaeLogItems = @($items.Warning | Where-Object { Test-TcXaeBuildLogRow $_ })
        $projectSettingItems = @($items.Warning | Where-Object { -not (Test-TcXaeBuildLogRow $_) -and (Test-TcProjectSettingWarningRow $_) })
        $notCounted = $xaeLogItems.Count + $projectSettingItems.Count
        # -1 = not reached (the time was over): not known, not 0
        $counts = [PSCustomObject]@{ errors = [int]$com.errorCount; warnings = $(if ([int]$com.warningCount -lt 0) { $null } else { [Math]::Max(0, [int]$com.warningCount - $notCounted) }); messages = $(if ([int]$com.messageCount -lt 0) { $null } else { [int]$com.messageCount }) }
        $data = [PSCustomObject]@{
            counts    = $counts
            errors    = $items.Error.ToArray()
            truncated = [bool]($errorsTruncated -or $warningsTruncated)
            source    = 'ErrorList(COM)'
            scope     = [PSCustomObject]@{ before = [string]$com.caption; after = [string]$com.caption; entire = $true; switched = $false }
        }
        if ($IncludeWarnings) { $data | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $items.Warning.ToArray() }
        if ([bool]$verdict.warningsIncomplete) {
            # re #340 / #345: only the Error rows decide, warnings / messages not verified (Get-TcErrorListReadState -> WARNINGS_INCOMPLETE)
            $data | Add-Member -NotePropertyName 'warningsIncomplete' -NotePropertyValue $true
            $data | Add-Member -NotePropertyName 'warningsIncompleteReason' -NotePropertyValue ([string]$verdict.warningsIncompleteReason)
        }
        if ($errorsTruncated -or $warningsTruncated) {
            # re #345: the rows were capped (MaxRowsPerSeverity); counts.* is the full count, errors / warnings the first rows
            $data | Add-Member -NotePropertyName 'rowCap' -NotePropertyValue ([PSCustomObject]@{
                    maxRowsPerSeverity = $MaxRowsPerSeverity
                    errorsTruncated    = $errorsTruncated
                    warningsTruncated  = $warningsTruncated
                    errorsTotal        = [int]$com.errorCount
                    warningsTotal      = [int]$com.warningCount
                    errorsRead         = $items.Error.Count
                    warningsRead       = $items.Warning.Count
                })
        }
        $data | Add-Member -NotePropertyName 'xaeLogItems' -NotePropertyValue $xaeLogItems
        $data | Add-Member -NotePropertyName 'projectSettingItems' -NotePropertyValue $projectSettingItems
        if ($IncludeMessages) { $data | Add-Member -NotePropertyName 'messages' -NotePropertyValue $items.Message.ToArray() }
        $notes = [System.Collections.Generic.List[string]]::new()
        foreach ($n in @($verdict.notes)) { $notes.Add([string]$n) }
        if ($errorListCreated -and $errorListHidden) { $notes.Add('the Error List window did not exist: this read created it and put it back to hidden / auto-hidden (read back); the IDE window list was changed, the visible layout is as before') }
        $data | Add-Member -NotePropertyName 'comRead' -NotePropertyValue ([PSCustomObject]@{
                severityBy        = 'ShowFlags'
                levelCheck        = $(if ($readLevel) { 'agreed' } else { 'no-table' })
                levelCounts       = $levelCounts
                dteMajor          = $dteMajor
                readMs            = $com.ms
                budgetMs          = [int]$com.budgetMs
                timing            = [string]$com.timing
                prepareMs         = $comTiming.prepareMs
                callMs            = $comTiming.callMs
                attempts          = $comTiming.attempts
                stages            = $comTiming.stages
                blankRows         = $blankRows
                rows              = ($items.Error.Count + $items.Warning.Count + $items.Message.Count)
                flagsRestored     = [bool]$com.flagsRestored
                errorListCreated  = $errorListCreated
                errorListHidden   = $errorListHidden
                layoutChanged     = $errorListCreated
                verifiedBy        = [string]$verdict.verifiedBy
                errorsWithoutCode = $unresolvedCodes
                paneCrossCheck    = [bool]$freshPane
                buildSummary      = $(if ($null -ne $paneSummary) { [string]($paneSummary.lines -join ' | ') } elseif ($null -ne $staleSummary) { [string]($staleSummary.lines -join ' | ') } else { $null })
                notes             = $notes.ToArray()
            })
        return [PSCustomObject]@{ accepted = $true; reason = $null; data = $data; partial = $null; elapsedMs = [int]$sw.ElapsedMilliseconds; flagsRestored = $flagsRestored; errorListCreated = $errorListCreated; errorListHidden = $errorListHidden }
    }
    catch {
        # IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG from Invoke-TcComRetry: the COM source is not usable now; the UIA
        # scan decides what it can still read (it reports ERRORLIST_UNAVAILABLE when it cannot)
        return (& $reject "com-error: $($_.Exception.Message)")
    }
}

# re #345: after a build the Error List can keep growing (a PLC / target that writes log rows into it). The row-by-row read of a list
# that grows does not end (measured 2026-12-01: still not read 36 s after the build, number of rows unknown), so Build-TcProject first waits until the row count stands still.
$script:TcErrorListSettlePollMs = 1000       # one Count read per poll
$script:TcErrorListSettleStableMs = 5000     # the count must not change for this long
$script:TcErrorListSettleMaxMs = 30000       # give up after this long (ERRORLIST_NOT_SETTLED)
$script:TcErrorListSettleSampleRows = 5      # when it never settles: the first rows that came in
# review of PR #362: a count that dropped to 0 during the wait counts as settled only when the 0 lasts this long (XAE cleared the list and can fill it
# again: measured 2026-12-16, 202 -> 0 for 21.5 s, then 202 again). Otherwise the wait ends not settled and the build is ERRORLIST_NOT_SETTLED.
$script:TcErrorListSettleZeroAfterDropMs = 25000
# The second look at the Error rows (only when rows arrived during the read) waits this long in the Error view first. Measured 2026-12-16 (VS2022 + XAE
# 4026, about 450 - 500 rows, with and without a log): the first Count after a button change takes 0.74 s (median) to 0.88 s; 5 s = more than 5 times that,
# and the time the list must stand still after a build. How long a view can lack a few rows was never measured.
$script:TcErrorListConfirmMs = 5000
# How the rows are read (re #345, the only place to change the numbers). Measured 2026-12-17 (VS2022 + XAE 4026, after CheckAllObjects): the IDE clears the list and
# fills it again while it is read, rows come back empty (481 of 485 Error rows once), an index is out of range, a Count is 0. So the list is taken and read from the
# first row again until two readings in a row are whole and the same: 3.3 s to 15.6 s in the 10 readings of a list with rows, up to 211 readings that did not count.
$script:TcErrorListErrorsMaxMs = 60000       # the Error rows are read by then or the list is not verified; a limit, not a wait (15.6 s is the worst of 10, not the worst there is)
$script:TcErrorListRetryMs = 0               # pause before a reading that has to be made again (0 as measured)
$script:TcErrorListZeroHoldMs = 2000         # no Error row: the list must stay empty this long. Two readings are not enough: 15 of 43 double checks 100 ms apart met a Count of 0 in a list with rows; the longest such 0 was shorter than 0.7 s
# re #345 round 5 (measured 2026-12-17, 9 runs of 60 s after a build, every 0.5 s): the list never stood still, a load error row of the Error view was missing
# for up to 7.0 s at a time (and the all-on Count stood still for up to 17.5 s before it changed again). After the first result the Error rows are watched this long
# more and the result must have every Error row seen in that time (2 x 7.0 s, rounded up). Part of TcErrorListErrorsMaxMs, not on top of it.
$script:TcErrorListErrorsObserveMs = 15000
# re #345 round 6 (FUT, 2026-12-17: all-on 7, 7, 7 under 7 error + 100 warning rows read whole): an all-on Count equal to the Error rows and below the sum
# of the three views is counted again every 500 ms this long (both rounds together, only while the budget lasts) until it equals the sum. Round 5 measured
# the all-on Count standing for up to 17.5 s. Nothing is taken on the sum alone: the all-on Count has to reach it.
$script:TcErrorListAllCatchUpMs = 20000
$script:TcErrorListRowCap = 500              # rows read per severity after a build (data.rowCap)
$script:TcBuildErrorListReadTimeoutSec = 75  # limit of the whole read (Build-TcProject, Test-TcPlcProject): the Error rows (TcErrorListErrorsMaxMs) and what warnings, messages and the sum check need after it

function Get-TcErrorListRowCount {
    <#
    .SYNOPSIS
        Rows of the Error List as the IDE shows it now (no flag is written, no window touched); $null when there is no Error List window or it
        cannot be read. Never throws. Build-TcProject counts before the build: fewer rows after it = XAE cleared the list and is filling it again.
        Mocked in unit tests.
    #>
    [CmdletBinding()]
    param()
    $w = $null
    try { $w = Wait-TcErrorListSettled -PollMs 1 -StableMs 1 -MaxWaitMs 50 -SampleRows 0 }
    catch { Write-Verbose "Get-TcErrorListRowCount: $($_.Exception.Message)" }
    if ($null -eq $w -or -not $w.ok -or $w.skipped -or $null -eq $w.startCount) { return $null }
    return [int]$w.startCount
}

function Wait-TcErrorListSettled {
    <#
    .SYNOPSIS
        Waits until the row count of the Error List of the connected IDE has not changed for StableMs (a Count read every PollMs, no
        flag is written, no window is touched). Returns { ok; skipped; settled; reason; error; startCount; endCount; polls; waitedMs;
        counts; decreased (a count was lower than the one before: XAE rewrote the list, it did not only grow); flagsBefore { errors; warnings; messages } (the buttons of the counted view: a severity that is switched off is not seen by the wait); newRows }. newRows (only when it never settled): the first rows after the first Count as { category; description; file; line },
        category 'runtime' (log row "'<source>' (<n>): ...") / 'ambiguous' / 'build' / 'blank' (no text: not known).
        A busy IDE (RPC_E_CALL_REJECTED) is asked again until MaxWaitMs is over (busyRetries = how often).
        Never throws: ok = $false (COM error, helper not compiled) is not a reason to stop, the read after it reports its own failure.
        Mocked in unit tests.
    #>
    [CmdletBinding()]
    param(
        [int]$PollMs = 0,
        [int]$StableMs = 0,
        [int]$MaxWaitMs = 0,
        [int]$SampleRows = -1
    )
    if ($PollMs -le 0) { $PollMs = [int]$script:TcErrorListSettlePollMs }
    if ($StableMs -le 0) { $StableMs = [int]$script:TcErrorListSettleStableMs }
    if ($MaxWaitMs -le 0) { $MaxWaitMs = [int]$script:TcErrorListSettleMaxMs }
    if ($SampleRows -lt 0) { $SampleRows = [int]$script:TcErrorListSettleSampleRows }
    $fail = { param([string]$Why, [string]$Err) [PSCustomObject]@{ ok = $false; skipped = $false; settled = $true; reason = $Why; error = $Err; startCount = $null; endCount = $null; polls = 0; waitedMs = 0; counts = ''; flagsBefore = $null; newRows = @() } }
    if ($null -eq $script:TcDte) { return [PSCustomObject]@{ ok = $true; skipped = $true; settled = $true; reason = 'no-dte'; error = ''; startCount = $null; endCount = $null; polls = 0; waitedMs = 0; counts = ''; flagsBefore = $null; newRows = @() } }
    $idePid = 0
    if ($null -ne $script:TcIdeProcessId) { try { $idePid = [int]$script:TcIdeProcessId } catch { $idePid = 0 } }
    $ts = Initialize-TcErrorListComTypes -IdeProcessId $idePid
    if (-not $ts.ok) { return (& $fail 'com-helper-unavailable' ([string]$ts.reason)) }
    # the compiled helper of an older / replaced build (or a test double of the reader) may not have the wait: not a reason to stop
    if (-not ([System.Management.Automation.PSTypeName]'TcAutomation.ErrorListSettleOptions').Type) { return (& $fail 'com-helper-unavailable' 'ErrorListSettleOptions is not in the compiled helper') }
    $o = [TcAutomation.ErrorListSettleOptions]::new()
    $o.PollMs = $PollMs; $o.StableMs = $StableMs; $o.MaxWaitMs = $MaxWaitMs; $o.SampleRows = $SampleRows
    # the property is new: a compiled helper of an older build may not have it (then the old rule)
    if ($null -ne $o.PSObject.Properties['ZeroAfterDropMs']) { $o.ZeroAfterDropMs = [int]$script:TcErrorListSettleZeroAfterDropMs }
    $dte = $script:TcDte
    $prevDeadline = $script:TcComCallDeadline
    $mine = (Get-TcComClockUtc).AddMilliseconds($MaxWaitMs + 15000)
    if ($null -eq $prevDeadline -or $mine -lt [DateTime]$prevDeadline) { $script:TcComCallDeadline = $mine }
    $r = $null
    try { $r = [TcAutomation.ErrorListComReader]::WaitSettled($dte, $o) }
    catch { return (& $fail 'com-error' ([string]$_.Exception.Message)) }
    finally { $script:TcComCallDeadline = $prevDeadline }
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($row in @($r.NewRows)) {
        if ($null -eq $row) { continue }
        $it = ConvertTo-TcErrorListComItem -Row $row -Severity 'Unknown'
        $kind = Get-TcRuntimeLogKind $it
        $rows.Add([PSCustomObject]@{ category = $(if ([string]::IsNullOrWhiteSpace([string]$it.description)) { 'blank' } elseif ($null -eq $kind) { 'build' } else { [string]$kind }); description = [string]$it.description; file = $it.file; line = $it.line })
    }
    [PSCustomObject]@{
        ok = [bool]$r.Ok; skipped = [bool]$r.Skipped; settled = [bool]$r.Settled; reason = [string]$r.Reason; error = [string]$r.Error
        startCount = [int]$r.StartCount; endCount = [int]$r.EndCount; polls = [int]$r.Polls
        waitedMs = [Math]::Round([double]$r.WaitedMs, 0); counts = [string]$r.Counts; decreased = [bool]$r.Decreased; busyRetries = [int]$r.BusyRetries; newRows = $rows.ToArray()
        # Errors / Warnings / Messages buttons of the view that was counted ($null when they could not be read)
        flagsBefore = $(if ($r.FlagsRead) { [PSCustomObject]@{ errors = [bool]$r.FlagsBefore[0]; warnings = [bool]$r.FlagsBefore[1]; messages = [bool]$r.FlagsBefore[2] } } else { $null })
    }
}
