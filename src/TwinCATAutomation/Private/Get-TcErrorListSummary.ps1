function Get-TcErrorListSummary {
    <#
    .SYNOPSIS
        Reads the IDE Error List once (Get-TcBuildErrors -IncludeWarnings) and classifies its rows
        the way Build-TcProject reports them; shared by Build-TcProject, Test-TcPlcProject,
        Save-TcArchive and New-TcBootProject (only the first two split off runtime log rows,
        -SplitRuntimeLog, #66).
    .DESCRIPTION
        Every error row gets a 'category' (Get-TcErrorItemCategory: code / library / other, #23), so
        errorItems has the same shape in both cmdlets:
          @{ severity; code; description; project; file; line; column; category }
        Returned PSCustomObject:
          errorItems         every error row of the Error List (@() when it could not be read)
          codeErrors         errorItems with category 'code'
          libraryErrorItems  errorItems with category 'library'
          nonLibraryErrors   errorItems with category code or other
          warningItems       the warning rows (@() when not readable)
          codeWarnings       warningItems without Library Manager rows and without rows that have no file
          errorCount         number of code errors when the Error List was read, else -FallbackErrorCount
          libraryErrorCount  number of library errors, $null when the Error List was not readable
          warningCount       counts.warnings of the Error List (else the number of warning rows when
                             there are any, else -FallbackWarningCount)
          errorListError     $null, or the error code of the failed Error List read
          errorListMessage   its message
          severityUnknown    rows whose severity could not be isolated (Get-TcBuildErrors)
          unclassifiedCount  number of those rows
          unclassified       those rows
          truncated          Get-TcBuildErrors data.truncated: not every row could be read ($false when
                             the Error List was not readable)
          scanCleanupWarning Get-TcBuildErrors data.scanCleanupWarning (#75), else $null
          incomplete         $true when Get-TcBuildErrors returned ERRORLIST_INCOMPLETE (#117): the rows that
                             were read are still in errorItems / warningItems (#138)
          missingRows        Get-TcBuildErrors data.missingRows (@() when complete)
          scope              Get-TcBuildErrors data.scope ($null when not read)
          warningsIncomplete $true when only warnings (or messages) were read short: errorListError stays
                             $null (the error rows are complete), Build-TcProject adds WARNINGS_INCOMPLETE
          warningsIncompleteReason  why the warnings are not the whole list (the COM isolation text, or errorListNote), else $null
          errorListNote      text for that non-blocking case, else $null
          runtimeMessages    only with -SplitRuntimeLog (else @()): runtime / system log rows ("'<source>' (<n>): ...",
                             e.g. TcUnit / ADSLOGSTR output, 'TCOM Server', 'TwinCAT System'; Get-TcRuntimeLogKind
                             'runtime', #66), error and warning rows, category 'runtime'; they are then NOT in
                             errorItems / warningItems and never count as build errors
          ambiguousRows      only with -SplitRuntimeLog: rows with that prefix that also have a file, line,
                             compiler code or a library message: kept in errorItems / warningItems (fail closed),
                             each with a 'note'
          loadErrorItems     errorItems that XAE wrote while loading a project file (Test-TcProjectLoadErrorItem,
                             #275): no compiler code, File = a bare object / project file name. Still in errorItems /
                             codeErrors (category unchanged); the callers decide what they mean
          errorListSource    Get-TcBuildErrors data.source ('ErrorList(COM)' / 'ErrorList(UIA)'), $null when not read
          errorListFallbackReason  Get-TcBuildErrors data.fallbackReason: why COM was not used (only after a UIA read), else $null
          rowCap / errorsTruncated / warningsTruncated / errorsTotal / warningsTotal   only with -MaxRowsPerSeverity (re #345): the COM read
                             fetched the first rows only; errorsTotal / warningsTotal are the full counts, $null / $false when nothing was capped
          partialLoadErrorItems  load error rows (Test-TcProjectLoadErrorItem) of a FAILED COM read whose error rows were read to the end
                             (data.partialRead.errorsComplete; it gave up later, in the warnings), else @(). They are NOT in errorItems /
                             loadErrorItems; only Test-TcPlcProject uses them (refs #279)
          comRead            Get-TcBuildErrors data.comRead (where the read time went, also of a failed read), else $null
          blankRows          Get-TcBuildErrors data.comRead.blankRows ({ errors; warnings; messages; seen; waitedMs }, re #345) when a row came back
                             without text, else $null. Error rows that stayed that way: errorListError is set, errorCount is $null (neither the
                             rows that had text nor the fallback is the number of errors); they are in no list here
          staticAnalysisItems errorItems with a TE1200 Static Analysis code SA<nnnn> (Test-TcStaticAnalysisItem, #275)
        errorListError = ERRORLIST_INCOMPLETE only when the ERROR rows are not proven complete
        (Get-TcErrorListReadState: errors / total shortfall, Errors total unreadable, or a filtered
        scope with a shortfall); callers then treat the code as not verified (codeVerified = $null).
        The code of Build-TcProject before this function existed (complete-automation-interface task
        3.7); Build-TcProject keeps its own success decision.
    .PARAMETER TimeoutSec
        Get-TcBuildErrors -TimeoutSec; 0 (default) = its own default.
    .PARAMETER SplitRuntimeLog
        Move runtime / system log rows to runtimeMessages (#66). Opt-in: only Build-TcProject and
        Test-TcPlcProject use it. Save-TcArchive compares the error rows before / after and must see
        every new row, so it (and New-TcBootProject) keep every row in errorItems (review #150 F1).
    .PARAMETER ExpectErrors
        The build / check failed (LastBuildInfo > 0, CheckAllObjects False): passed to Get-TcBuildErrors, a COM list
        without an error row is then not accepted (UIA reads instead).
    .PARAMETER ZeroErrorsKnown
        CheckAllObjects returned True (Test-TcPlcProject): passed to Get-TcBuildErrors, 0 error rows are then consistent and need no build summary.
    .PARAMETER BuildPaneText
        Build pane text of the build just run (Build-TcProject), passed to Get-TcBuildErrors for the COM cross-check and codes.
    .PARAMETER RequireBuildSummary
        The caller decides success from the list (Build-TcProject): COM only with an end summary in -BuildPaneText (Get-TcBuildErrors).
    .PARAMETER Source
        COM (default) = the COM read only, no UI Automation fallback (Get-TcBuildErrors -Source COM: a read it cannot prove is
        ERRORLIST_UNVERIFIED / ERRORLIST_UNAVAILABLE, the screen is not touched). Auto = COM, then UIA.
        UIA = the UI Automation scan only. Callers that have no build pane of their own to prove the list is not filtered
        (Save-TcArchive, New-TcBootProject, Clear-TcProject) use it: the UIA readback compares the rows with the button totals.
    .PARAMETER MaxRowsPerSeverity
        Fetch at most this many Error rows and this many Warning rows over COM (Build-TcProject: 500, re #345); 0 = every row.
    .PARAMETER ErrorsStableMs
        > 0 (Build-TcProject, with -RequireBuildSummary, re #345): the list never stood still before this read; it counts only when the
        Error rows were read twice, at least this long apart, with the same result.
    .PARAMETER FallbackErrorCount
        errorCount when the Error List cannot be read (Build-TcProject: LastBuildInfo).
    .PARAMETER FallbackWarningCount
        warningCount when the Error List reports neither a count nor warning rows.
    #>
    [CmdletBinding()]
    param(
        [Parameter()][int]$TimeoutSec = 0,
        [Parameter()][int]$FallbackErrorCount = 0,
        [Parameter()][int]$FallbackWarningCount = 0,
        [Parameter()][switch]$SplitRuntimeLog,
        [Parameter()][switch]$ExpectErrors,
        [Parameter()][switch]$ZeroErrorsKnown,
        [Parameter()][AllowNull()][string]$BuildPaneText = $null,
        [Parameter()][switch]$RequireBuildSummary,
        [Parameter()][ValidateSet('COM', 'Auto', 'UIA')][string]$Source = 'COM',
        [Parameter()][int]$MaxRowsPerSeverity = 0,
        [Parameter()][int]$ErrorsStableMs = 0
    )
    $errorCount = $FallbackErrorCount
    $warningCount = $FallbackWarningCount
    $errorItems = @()
    $warningItems = @()
    $errorListError = $null
    $errorListMessage = $null
    $severityUnknown = $false
    $unclassified = @()
    $truncated = $false
    # extra parameters only when set: the COM read (item 88) cross-checks with them (Get-TcBuildErrors)
    $elArgs = @{ IncludeWarnings = $true }
    if ($TimeoutSec -gt 0) { $elArgs['TimeoutSec'] = $TimeoutSec }
    if ($ExpectErrors) { $elArgs['ExpectErrors'] = $true }
    if ($ZeroErrorsKnown) { $elArgs['ZeroErrorsKnown'] = $true }
    if (-not [string]::IsNullOrWhiteSpace($BuildPaneText)) { $elArgs['BuildPaneText'] = $BuildPaneText }
    if ($RequireBuildSummary) { $elArgs['RequireBuildSummary'] = $true }
    if ($Source -ne 'COM') { $elArgs['Source'] = $Source }

    # re #335: the Build pane stands in for an unreadable Error List only for a standalone GetBuildErrors (Get-TcBuildErrors reads this flag):
    # the callers that decide success or compare rows keep their own fallbacks. A script flag, not a parameter: it is no part of the tool contract.
    $script:TcBuildErrorsNoPaneFallback = $true
    $script:TcBuildErrorsRowCap = [Math]::Max(0, $MaxRowsPerSeverity)   # re #345: the COM read fetches at most this many rows per severity
    $script:TcBuildErrorsStableMs = [Math]::Max(0, $ErrorsStableMs)    # re #345: the list never stood still; the Error rows must read the same twice, this long apart
    try { $el = Get-TcBuildErrors @elArgs }
    finally { $script:TcBuildErrorsNoPaneFallback = $false; $script:TcBuildErrorsRowCap = 0; $script:TcBuildErrorsStableMs = 0 }
    $rs = Get-TcErrorListReadState -Result $el
    $errorListNote = $null
    $rowCap = $null
    if ($null -ne $el.data -and $null -ne $el.data.PSObject.Properties['rowCap']) { $rowCap = $el.data.rowCap }
    $elComRead = $null
    if ($null -ne $el.data -and $null -ne $el.data.PSObject.Properties['comRead']) { $elComRead = $el.data.comRead }
    if ($rs.usable) {
        # Success, or ERRORLIST_INCOMPLETE: the rows that were read are kept either way (#138), so a
        # failed build still lists the code errors that were read.
        $errorItems = @($el.data.errors)
        if ($null -ne $el.data.counts.errors) { $errorCount = [int]$el.data.counts.errors } else { $errorCount = $errorItems.Count }
        if ($null -ne $el.data.PSObject.Properties['warnings']) { $warningItems = @($el.data.warnings) }
        if ($null -ne $el.data.counts.warnings) { $warningCount = [int]$el.data.counts.warnings }
        elseif ($warningItems.Count -gt 0) { $warningCount = $warningItems.Count }
        elseif ($null -ne $el.data.PSObject.Properties['warningsIncomplete'] -and [bool]$el.data.warningsIncomplete) { $warningCount = $null }   # not reached: unknown, not 0
        if ($null -ne $el.data.PSObject.Properties['severityUnknown']) { $severityUnknown = [bool]$el.data.severityUnknown }
        if ($null -ne $el.data.PSObject.Properties['unclassified']) { $unclassified = @($el.data.unclassified) }
        if ($null -ne $el.data.PSObject.Properties['truncated']) { $truncated = [bool]$el.data.truncated }
        if (-not $rs.errorsComplete) {
            $errorListError = [string]$el.error.code
            $errorListMessage = [string]$el.error.message
        }
        elseif ($rs.incomplete) { $errorListNote = $rs.note }
    }
    else {
        $errorListError = [string]$el.error.code
        $errorListMessage = [string]$el.error.message
    }
    # re #345: rows without text were not read. The COM read does not hand them on; a row of any other source stops here: never an error item,
    # a stale row or a log row
    $isBlank = { param($i) [string]::IsNullOrWhiteSpace([string]$i.description) }
    $blankRows = $null
    if ($null -ne $elComRead -and $null -ne $elComRead.PSObject.Properties['blankRows'] -and $null -ne $elComRead.blankRows) {
        $br = $elComRead.blankRows
        if ([int]$br.errors + [int]$br.warnings + [int]$br.messages + [int]$br.seen -gt 0) { $blankRows = $br }
    }
    $blankLeft = @($errorItems | Where-Object { $null -ne $_ -and (& $isBlank $_) }).Count
    if ($blankLeft -gt 0) {
        $errorItems = @($errorItems | Where-Object { $null -ne $_ -and -not (& $isBlank $_) })
        $blankRows = [PSCustomObject]@{ errors = $blankLeft; warnings = 0; messages = 0; seen = $blankLeft; waitedMs = 0 }
        if ($null -eq $errorListError) {
            $errorListError = 'ERRORLIST_UNVERIFIED'
            $errorListMessage = "ERRORLIST_UNVERIFIED: $blankLeft Error row(s) came back without text"
        }
    }
    $partialLoadErrorItems = @()
    if (-not $rs.usable -and $null -ne $el.data -and $null -ne $el.data.PSObject.Properties['partialRead'] -and [bool]$el.data.partialRead.errorsComplete) {
        $partialLoadErrorItems = @($el.data.errors | Where-Object { Test-TcProjectLoadErrorItem $_ })
        foreach ($item in $partialLoadErrorItems) { $item | Add-Member -NotePropertyName 'category' -NotePropertyValue (Get-TcErrorItemCategory $item) -Force }
    }

    # Runtime / system log rows (#66, Get-TcRuntimeLogKind), only with -SplitRuntimeLog: TcUnit /
    # ADSLOGSTR output or a 'TCOM Server' / 'TwinCAT System' row is not a build message, so it leaves
    # errorItems / warningItems for runtimeMessages (category 'runtime') and never counts as a build
    # error. A row with the log prefix that also has a file, line, code or library message cannot be
    # told apart: it stays where it was (fail closed) and gets a 'note'.
    $runtimeMessages = @()
    $ambiguousRows = @()
    $ambiguousNote = "looks like a runtime / system log row ('<source>' (<n>): ...) but has a file, line, compiler code or library message, so it is kept as a build row (#66)"
    $splitRuntime = {
        param([object[]]$Rows)
        $kept = @()
        foreach ($r in @($Rows)) {
            if ($null -eq $r) { continue }
            $kind = Get-TcRuntimeLogKind $r
            if ($kind -eq 'runtime') {
                $r | Add-Member -NotePropertyName 'category' -NotePropertyValue 'runtime' -Force
                Set-Variable -Name runtimeMessages -Value (@($runtimeMessages) + $r) -Scope 1
            }
            else {
                if ($kind -eq 'ambiguous') {
                    $r | Add-Member -NotePropertyName 'note' -NotePropertyValue $ambiguousNote -Force
                    Set-Variable -Name ambiguousRows -Value (@($ambiguousRows) + $r) -Scope 1
                }
                $kept += $r
            }
        }
        $kept
    }
    if ($SplitRuntimeLog) {
        $errorItems = @(& $splitRuntime $errorItems)
        $warningItems = @(& $splitRuntime $warningItems)
    }

    # Rows that are not compiler warnings (#336) stay in warningItems (the Error List as it is, #66) but do not count in warningCount, which has
    # to match the "Build complete -- N errors, M warnings" line of the build: the XAE build-result rows of earlier failed builds
    # (xaeLogItems) and the project-setting warnings on a .plcproj file (projectSettingItems, Test-TcProjectSettingWarningRow)
    $xaeLogItems = @()
    $projectSettingItems = @()
    foreach ($w in @($warningItems)) {
        if (Test-TcXaeBuildLogRow $w) { $xaeLogItems += $w }
        elseif (Test-TcProjectSettingWarningRow $w) { $projectSettingItems += $w }
    }
    # Get-TcBuildErrors (COM) already leaves them out of counts.warnings (#336); only a count taken from the rows (no counts.warnings: UIA
    # without a button total, or the fallback) still has them in
    $countsHadThem = ($rs.usable -and $null -ne $el.data.counts.warnings -and $null -ne $el.data.PSObject.Properties['projectSettingItems'])
    $notCounted = $xaeLogItems.Count + $projectSettingItems.Count
    if ($notCounted -gt 0 -and $null -ne $warningCount -and -not $countsHadThem) { $warningCount = [Math]::Max(0, [int]$warningCount - $notCounted) }

    # Category per item (#23): "Library Manager" rows are missing / unresolved libraries, not PLC
    # code errors; they stay listed after a successful build and never fail it on their own.
    foreach ($item in $errorItems) {
        $item | Add-Member -NotePropertyName 'category' -NotePropertyValue (Get-TcErrorItemCategory $item) -Force
    }
    $codeErrors = @($errorItems | Where-Object { $_.category -eq 'code' })
    $libraryErrorItems = @($errorItems | Where-Object { $_.category -eq 'library' })
    $nonLibraryErrors = @($errorItems | Where-Object { $_.category -ne 'library' })
    $loadErrorItems = @($errorItems | Where-Object { Test-TcProjectLoadErrorItem $_ })
    $staticAnalysisItems = @($errorItems | Where-Object { Test-TcStaticAnalysisItem $_ })
    $libraryErrorCount = $null
    if ($null -eq $errorListError) {
        $errorCount = $codeErrors.Count
        $libraryErrorCount = $libraryErrorItems.Count
    }
    elseif ($rs.usable) {
        # errors read in part: at least what was read, never fewer than the fallback count
        $errorCount = [Math]::Max($codeErrors.Count, $FallbackErrorCount)
    }
    # No number when the rows are known to be too few: empty rows, a list that kept changing, or fewer rows (none) than the check / the build summary says
    $noCount = ($null -ne $blankRows -and [int]$blankRows.errors -gt 0)
    if ($null -ne $errorListError -and $null -ne $el.data -and $null -ne $el.data.PSObject.Properties['comReason'] -and
        [string]$el.data.comReason -match '^(expected-errors-none-read|fewer-errors-than-build-summary|com-read-failed:(list-changing|count-))') { $noCount = $true }
    if ($noCount) { $errorCount = $null }
    # Warnings: also drop rows without a file (the XAE build-summary row "... build for platform ...
    # failed" is listed as a Warning without project/file/line and survives the next successful build).
    $codeWarnings = @($warningItems | Where-Object { -not (Test-TcLibraryManagerItem $_) -and -not [string]::IsNullOrWhiteSpace([string]$_.file) -and -not (Test-TcProjectSettingWarningRow $_) })

    $scanWarning = $null
    if ($null -ne $el.data -and $null -ne $el.data.PSObject.Properties['scanCleanupWarning']) { $scanWarning = [string]$el.data.scanCleanupWarning }
    $elSource = $null
    $elFallback = $null
    if ($null -ne $el.data) {
        if ($null -ne $el.data.PSObject.Properties['source']) { $elSource = [string]$el.data.source }
        if ($null -ne $el.data.PSObject.Properties['fallbackReason']) { $elFallback = [string]$el.data.fallbackReason }
        # Source COM (default): a rejected COM read has no fallback, its reason is data.comReason (same meaning: why COM was not used)
        elseif ($null -ne $el.data.PSObject.Properties['comReason']) { $elFallback = [string]$el.data.comReason }
    }

    [PSCustomObject]@{
        errorItems         = $errorItems
        codeErrors         = $codeErrors
        libraryErrorItems  = $libraryErrorItems
        nonLibraryErrors   = $nonLibraryErrors
        warningItems       = $warningItems
        codeWarnings       = $codeWarnings
        errorCount         = $errorCount
        libraryErrorCount  = $libraryErrorCount
        warningCount       = $warningCount
        errorListError     = $errorListError
        errorListMessage   = $errorListMessage
        severityUnknown    = $severityUnknown
        unclassifiedCount  = $unclassified.Count
        unclassified       = $unclassified
        truncated          = $truncated
        scanCleanupWarning = $scanWarning
        incomplete         = [bool]$rs.incomplete
        missingRows        = @($rs.missingRows)
        scope              = $rs.scope
        warningsIncomplete = [bool]($rs.incomplete -and $rs.errorsComplete -and $rs.warningsIncomplete)
        warningsIncompleteReason = $(if ($rs.incomplete -and $rs.errorsComplete -and $rs.warningsIncomplete) { if ($null -ne $rs.reason) { [string]$rs.reason } else { [string]$rs.note } } else { $null })
        errorListNote      = $errorListNote
        runtimeMessages    = @($runtimeMessages)
        xaeLogItems        = @($xaeLogItems)
        projectSettingItems = @($projectSettingItems)
        ambiguousRows      = @($ambiguousRows)
        loadErrorItems     = $loadErrorItems
        partialLoadErrorItems = @($partialLoadErrorItems)
        staticAnalysisItems = $staticAnalysisItems
        errorListSource    = $elSource
        errorListFallbackReason = $elFallback
        rowCap             = $rowCap
        errorsTruncated    = [bool]($null -ne $rowCap -and [bool]$rowCap.errorsTruncated)
        warningsTruncated  = [bool]($null -ne $rowCap -and [bool]$rowCap.warningsTruncated)
        errorsTotal        = $(if ($null -ne $rowCap) { [int]$rowCap.errorsTotal } else { $null })
        warningsTotal      = $(if ($null -ne $rowCap) { [int]$rowCap.warningsTotal } else { $null })
        comRead            = $elComRead
        blankRows          = $blankRows
    }
}
