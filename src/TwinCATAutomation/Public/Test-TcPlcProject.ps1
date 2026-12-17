function Test-TcPlcProject {
    <#
    .SYNOPSIS
        Checks the syntax of EVERY object of the PLC project (ITcPlcIECProject2.CheckAllObjects), also the ones no build compiles; returns the Error List rows like BuildProject. Rows XAE wrote while loading a project file (no compiler code, File = a bare object file) make it PROJECT_LOAD_ERRORS (passed false) even when CheckAllObjects returns True (#275). Before it passes, the project tree of this PLC is walked: an object with item type 0 (not loaded by XAE, data.unloadedObjects) is PROJECT_LOAD_ERRORS too (new, unit tested only, not yet run on an IDE). True while the Error List cannot be read, XAE cut it short, or the walk did not finish is NOT a pass: success with passed null, codeVerified null, warningCode CODE_NOT_VERIFIED (#279); only passed true is a pass. Generates no code, never changes BUILD_REQUIRED.
    .DESCRIPTION
        Use it after editing code that nothing calls yet (a new function block, a library project):
        Build-TcProject only compiles the objects that are referenced, so a syntax error in an
        unreferenced function block leaves the build successful (errors 0), while CheckAllObjects
        returns False and lists the error (measured 2026-10-31 4026 VS2022, self-built client,
        openspec/changes/complete-automation-interface/verification/phase2-probe.md 3.7). InfoSys PLC
        command "Check all objects": checks the syntax of all objects, not only the used ones, and
        generates no code (https://infosys.beckhoff.com/content/1033/tc3_plc_intro/2531345035.html).
        API: CheckAllObjects() on the '<Plc> Project' node, late bound (TE1000 Automation Interface
        manual v1.7.0, 5.28.2 p.123-124 and 6.5.7 p.233-234). Only that node has the method: on the
        PLC root 'TIPC^<Plc>' PowerShell throws MethodNotFound (English PowerShell: "does not
        contain a method named 'CheckAllObjects'"; the text is localized, e.g. zh-TW) (measured
        2026-10-31 4026 VS2022 XAE 3.1.4026.18, self-built client). The module decides by the
        error id MethodNotFound, not by the text.
        Steps: the PLC project is resolved (-PlcProjectPath; several PLC projects without it ->
        PLC_PROJECT_AMBIGUOUS), a modal dialog in the IDE returns IDE_MODAL_DIALOG (nothing called),
        then CheckAllObjects(), then the Error List is read (Get-TcBuildErrors -IncludeWarnings, the
        same rows and categories as Build-TcProject: Get-TcErrorListSummary). The list is read through COM
        first (item 88, data.errorListSource 'ErrorList(COM)'; a failed check with no error row there, or a
        filtered Error List scope, falls back to UI Automation: data.errorListFallbackReason).
        Result:
          True  -> success, data.passed = $true, data.errorItems = @() (error rows still shown in
                   the Error List go to data.staleErrorItems with a warning), warnings in
                   data.warningItems / data.codeWarnings. Except (#275): Error List rows that XAE wrote
                   while loading a project file (Test-TcProjectLoadErrorItem: no compiler code, File = a
                   bare object file name such as FB_A.TcPOU) -> PROJECT_LOAD_ERRORS, data.passed = $false,
                   data.checkReturned = $true, data.errorItems = data.loadErrorItems = those rows,
                   data.loadErrorFiles; other rows stay in data.staleErrorItems.
          False -> CHECK_FAILED, data.passed = $false, data.errorItems = the error rows of the Error
                   List except the stale ones (same shape as BuildProject errorItems, category
                   code / library / other), data.codeErrors / data.libraryErrorItems; stale rows
                   (category other AND no code: no file and no compiler code) in
                   data.staleErrorItems. A row with a code but no file stays in errorItems. A
                   syntax error gives False, not an exception (measured 2026-10-31 4026 VS2022 XAE
                   3.1.4026.18, self-built client: C0007 in FB_P2Probe.TcPOU@M_Two (Impl), line 1).
                   Rows without file and code stay in the Error List from earlier operations
                   (measured, same environment: "'TwinCAT Measurement' ... Error creating Archive"
                   after a failed archive), so they are not counted as results of this check.
          An exception from CheckAllObjects (TE1000 5.28.2 lists E_FAIL Error_CheckAllObjectsFailed;
          not seen in the probe) -> CHECK_FAILED with data.passed = $null and data.callError; the
          method missing -> CHECK_UNAVAILABLE. IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG keep their code.
        data.checkReturned is the raw return value of CheckAllObjects() ($null: exception / no boolean), on every result
        after the call; it is NOT the verdict. data.passed is the verdict and is written last: a result that failed on
        the way (IDE_CRASHED while the PLC list was read) has passed = $null whatever CheckAllObjects() returned.
        The project tree (refs #279, Find-TcUnloadedPlcObject): when everything else says pass, the tree below '<Plc> Project' is
        walked and every item type read. Item type 0 = XAE could not load the object -> PROJECT_LOAD_ERRORS, data.passed = $false,
        data.unloadedObjects = the tree paths (no Error List row needed: measured 2026-12-16, 4026 VS2022, a .TcPOU without the
        <Declaration> element or without the </Declaration> end tag gives True and no row, GetProjectTree shows item type 0; this
        walk itself has not run on an IDE yet, and the 0 may also be a property read that failed -> not verified). Walk not finished (time limit 120 s, a
        node that cannot be read, IDE busy) -> NOT verified as below, data.treeScan.reason. Not walked when the result is already
        failed or not verified. data.treeScan { complete; reason; nodes; sec; maxSec; unreadable }.
        By design this also covers load rows hidden from COM by the Error List search box or a column filter (0/0/0 with 6 errors
        in the list, measured 2026-11-24), because the tree does not depend on the list; that combination was NOT tried on an IDE.
        Error List not readable, or its error rows not proven complete (data.errorListError), or cut short by XAE itself
        (a 'Message truncated due to maximum output task items reached.' row, data.errorListTruncatedByIde = $true):
          True  -> NOT verified (#279): a broken object that nothing references shows only as a load
                   row in the Error List, so True alone proves nothing about it. Same fields as
                   Build-TcProject: success = $true, data.warningCodes / warningCode =
                   CODE_NOT_VERIFIED, data.warning with the reason, data.codeVerified = $null; and
                   data.passed = $null, data.checkReturned = $true, data.errors = $null. Never read
                   it as passed. Load rows among error rows that were read to the end (the read gave up later, in
                   the warnings) -> PROJECT_LOAD_ERRORS as above.
          False -> CHECK_FAILED, data.passed = $false (the return value is enough for a failure).
        data.codeVerified has the value of data.passed (the field name and meaning of $null of
        Build-TcProject); it says nothing about generated code and never replaces a build.
        BUILD_REQUIRED: CheckAllObjects generates no code (InfoSys link above; measured 2026-10-31
        4026 VS2022 XAE 3.1.4026.18, self-built client: no file of the solution directory changed, _Boot and _CompileInfo included),
        so this cmdlet neither sets nor clears BUILD_REQUIRED and records no code change. A
        successful check does NOT replace Build-TcProject before Enable-TcConfig / Enter-TcPlcOnline.
        Not verified through the registered MCP server yet (task 3.8).
    .PARAMETER PlcProjectPath
        PLC name or tree path ('TIPC^<Plc>^<Plc> Project') when the solution has more than one PLC
        project (otherwise PLC_PROJECT_AMBIGUOUS).
    .OUTPUTS
        data: treeScan, unloadedObjects (only when the tree was walked), plcProjectPath, passed ($true / $false / $null = not verified), codeVerified, checkSec, errors (code error count), warnings (warning count),
        errorItems, codeErrors, libraryErrorItems, staleErrorItems, runtimeMessages (runtime / system
        log rows '<source>' (<number>): ..., e.g. TcUnit output; never in errorItems, #66), warningItems, codeWarnings;
        errorListBlankRows { errors; warnings; messages; seen; waitedMs } (rows that came back without text, re #345; errors > 0 = the
        Error List was not read: errorListError, errors $null, never in staleErrorItems),
        errorListError, errorListComRead (where the time of a failed Error List read went), callError, checkReturned
        (raw return value, not the verdict), errorListTruncatedByIde,
        warningTexts, warningCodes / warningCode / warning only when they apply.
    .EXAMPLE
        Test-TcPlcProject
    .EXAMPLE
        Test-TcPlcProject -PlcProjectPath FrameworkUnitTest
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$PlcProjectPath
    )

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
    }
    $sm = Get-TcSysManager
    if ($null -eq $sm) { return New-TcNoSysManagerResult }

    $data = [PSCustomObject]@{ plcProjectPath = $null; passed = $null }
    try {
        $spec = Resolve-TcPlcProjectSpec -SysManager $sm -PlcProjectPath $PlcProjectPath
        if ($null -ne $spec.Result) { return $spec.Result }
        $prjPath = $spec.PlcProjectPath
        $data.plcProjectPath = $prjPath
        $r = Resolve-TcTreeItem -SysManager $sm -Path $prjPath -Data $data -ParameterName 'PlcProjectPath'
        if ($null -ne $r.Result) { return $r.Result }
        $prj = $r.Item

        $dialog = Find-TcIdeModalDialog
        if ($null -ne $dialog) {
            return New-TcModalDialogResult -Dialog $dialog -Operation 'CheckAllObjects' -Data $data
        }

        $callError = $null
        $ret = $null
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            # No deadline (CODING_STANDARDS.md section 1): an open dialog was ruled out just above,
            # Connect-TcIde turns on ITcAutomationSettings.SilentMode, and CheckAllObjects returned in
            # 0.7-2.2 s without any dialog in every probe call (measured 2026-10-31 4026 VS2022,
            # self-built client, phase2-probe.md 3.7). The MCP tool timeout bounds it from outside.
            $ret = Invoke-TcComRetry -OperationName 'CheckAllObjects' -ScriptBlock { $prj.CheckAllObjects() }
        }
        catch {
            if ($null -ne (Get-TcTreeItemPassThroughError -ErrorRecord $_)) { throw }
            $msg = $_.Exception.Message
            # Decided by the error id: the message is localized (zh-TW PowerShell does not say
            # "does not contain a method named"); the English text is only a fallback.
            $noMethod = ([string]$_.FullyQualifiedErrorId -eq 'MethodNotFound') -or
                ($_.Exception -is [System.Management.Automation.MethodException] -and $msg -match "does not contain a method named 'CheckAllObjects'")
            if ($noMethod) {
                return New-TcResult -Success $false -ErrorCode 'CHECK_UNAVAILABLE' -Data $data `
                    -ErrorMessage "'$prjPath' has no CheckAllObjects method (ITcPlcIECProject2 not available in this XAE): $msg" `
                    -Hint (Get-TcErrorHint -Code 'CHECK_UNAVAILABLE')
            }
            $callError = $msg
        }
        $sw.Stop()
        $passed = $null
        if ($null -eq $callError) {
            $v = @($ret)
            if ($v.Count -eq 1 -and $v[0] -is [bool]) { $passed = [bool]$v[0] }
            elseif ($v.Count -eq 1 -and $null -ne $v[0]) {
                try { $passed = [System.Convert]::ToBoolean($v[0]) } catch { $callError = "CheckAllObjects returned '$($v[0])', not a boolean" }
            }
            else { $callError = 'CheckAllObjects returned no value' }
        }
        # The raw return value only. data.passed stays $null until every decision is made (below): an exception on the way
        # (IDE_CRASHED while the PLC list is read) must not leave a passed = true in a failed result (refs #279).
        $checkReturned = $passed
        $data | Add-Member -NotePropertyName checkReturned -NotePropertyValue $checkReturned
        $data | Add-Member -NotePropertyName checkSec -NotePropertyValue ([Math]::Round($sw.Elapsed.TotalSeconds, 2))
        if ($null -ne $callError) { $data | Add-Member -NotePropertyName callError -NotePropertyValue $callError }

        # Error List: the full budget on every path, as Build-TcProject (#107: 8 s on the passed
        # path was too short for the VS2022 Error List scan; an upper bound, not a wait).
        # item 88: COM first; CheckAllObjects returned False -> a COM list without an error row is not accepted (UIA reads)
        $els = Get-TcErrorListSummary -TimeoutSec $script:TcBuildErrorListReadTimeoutSec -SplitRuntimeLog -ExpectErrors:($passed -eq $false) -ZeroErrorsKnown:($passed -eq $true)
        if ($null -ne $els.errorListSource) { $data | Add-Member -NotePropertyName errorListSource -NotePropertyValue $els.errorListSource -Force }
        if ($null -ne $els.errorListFallbackReason) { $data | Add-Member -NotePropertyName errorListFallbackReason -NotePropertyValue $els.errorListFallbackReason -Force }
        # stale = left over from earlier operations: no file (category other) AND no compiler code
        $isStale = { param($i) $i.category -eq 'other' -and [string]::IsNullOrWhiteSpace([string]$i.code) }
        $located = @($els.errorItems | Where-Object { -not (& $isStale $_) })
        $stale = @($els.errorItems | Where-Object { & $isStale $_ })
        $warningTexts = @()
        # #275 (measured 2026-11-13, 4026 VS2022): rows XAE wrote while loading a project file (no compiler
        # code, File = a bare object file name) stay in the Error List while CheckAllObjects returns True.
        # They are current (gone after the file is fixed and the solution reopened), not stale: no pass.
        # Rows of other PLC projects (review #275 F3 / S2): with ONE PLC project every load row is its own;
        # with several, a row is left out only when its Error List 'project' column names ANOTHER PLC
        # (tree name or .plcproj file name; measured 2026-11-13: the column is the PLC name, 'AxisInterface' /
        # 'PLC1'). A row that matches no PLC, or a PLC list that cannot be read, counts as own (fail closed).
        $plcName = ([string]$prjPath -split '\^')[1]
        $otherNames = @()
        try {
            $plcs = @(Get-TcPlcProjectList -SysManager $sm)
            if ($plcs.Count -gt 1) {
                $own = @($plcs | Where-Object { [string]$_.name -ieq $plcName -or [string]$_.projectPath -ieq [string]$prjPath })
                $ownNames = @($plcName) + @($own | ForEach-Object { [string]$_.name; if (-not [string]::IsNullOrWhiteSpace([string]$_.projectFile)) { [IO.Path]::GetFileNameWithoutExtension([string]$_.projectFile) } })
                foreach ($pl in @($plcs | Where-Object { $own -notcontains $_ })) {
                    foreach ($nm in @([string]$pl.name, $(if (-not [string]::IsNullOrWhiteSpace([string]$pl.projectFile)) { [IO.Path]::GetFileNameWithoutExtension([string]$pl.projectFile) }))) {
                        if (-not [string]::IsNullOrWhiteSpace($nm) -and -not ($ownNames -icontains $nm)) { $otherNames += $nm }
                    }
                }
            }
        }
        catch {
            if ($null -ne (Get-TcTreeItemPassThroughError -ErrorRecord $_)) { throw }
            Write-Verbose "Test-TcPlcProject: PLC project list not readable ($($_.Exception.Message)); every load row counts as own"
        }
        # refs #279: a COM read that gave up after the error rows were read to the end (a PLC that writes log rows while the
        # warnings are read): its load rows are proven, they decide; the rest of the list stays unknown.
        $loadSource = @($els.loadErrorItems)
        $partialLoad = ($checkReturned -eq $true -and $null -ne $els.errorListError -and $loadSource.Count -eq 0 -and @($els.partialLoadErrorItems).Count -gt 0)
        if ($partialLoad) { $loadSource = @($els.partialLoadErrorItems) }
        $loadSplit = Split-TcLoadErrorRows -Rows $loadSource -ExcludeNames $otherNames
        $loadRows = @($loadSplit.Kept)
        $otherLoad = @($loadSplit.Excluded)
        if ($passed -eq $true -and $loadRows.Count -gt 0) {
            $passed = $false
            $located = $loadRows
            $stale = @($els.errorItems | Where-Object { -not (Test-TcProjectLoadErrorItem $_) -and $otherLoad -notcontains $_ })
            if ($stale.Count -gt 0) { $warningTexts += "the Error List also shows $($stale.Count) other error row(s) (data.staleErrorItems) that CheckAllObjects did not report" }
        }
        # #279: True with an Error List that was not read (or whose error rows are not proven complete) is no pass:
        # a broken object that nothing references is only visible there. Not verified, like Build-TcProject.
        # The same when XAE itself cut the list short: what it left out can be such a row.
        $cutByIde = (@(@($els.errorItems) + @($els.warningItems) + @($els.runtimeMessages) | Where-Object { Test-TcErrorListCutRow $_ }).Count -gt 0)
        if ($cutByIde) { $data | Add-Member -NotePropertyName errorListTruncatedByIde -NotePropertyValue $true }
        $notVerified = ($passed -eq $true -and ($null -ne $els.errorListError -or $cutByIde))
        # refs #279: True and a clean, complete Error List: the tree has the last word. Some damage leaves no row at all, and a search text
        # hides rows from COM; the item type of the object is 0 in both cases. Last, because it costs a COM walk over the whole PLC project.
        $treeScan = $null
        $unloaded = @()
        if ($passed -eq $true -and -not $notVerified) {
            $treeScan = Find-TcUnloadedPlcObject -Item $prj -Path $prjPath
            $unloaded = @($treeScan.unloaded)
            $data | Add-Member -NotePropertyName treeScan -NotePropertyValue ($treeScan | Select-Object complete, reason, nodes, sec, maxSec, unreadable)
            $data | Add-Member -NotePropertyName unloadedObjects -NotePropertyValue $unloaded
            if ($unloaded.Count -gt 0) { $passed = $false }
            elseif (-not $treeScan.complete) { $notVerified = $true }
        }
        $scanOpen = ($notVerified -and $null -ne $treeScan)
        if ($notVerified) { $passed = $null }
        $data | Add-Member -NotePropertyName codeVerified -NotePropertyValue $passed
        if ($otherLoad.Count -gt 0) { $warningTexts += "the Error List shows $($otherLoad.Count) project load error row(s) of other PLC project(s) (data.otherLoadErrorItems); they do not count for '$prjPath'" }
        if ($passed -eq $true -or $notVerified -or $unloaded.Count -gt 0) {
            $data | Add-Member -NotePropertyName errorItems -NotePropertyValue @()
            $data | Add-Member -NotePropertyName codeErrors -NotePropertyValue @()
            $data | Add-Member -NotePropertyName libraryErrorItems -NotePropertyValue @()
            # #275 N1: other-PLC load rows are in otherLoadErrorItems only
            $stale = @($els.errorItems | Where-Object { $otherLoad -notcontains $_ })
            if ($stale.Count -gt 0) { $warningTexts += "CheckAllObjects returned True, but the Error List still shows $($stale.Count) error row(s) (data.staleErrorItems); they are not results of this check" }
            $data | Add-Member -NotePropertyName errors -NotePropertyValue $(if ($notVerified) { $null } else { $unloaded.Count })
        }
        elseif ($checkReturned -eq $true) {
            # #275: CheckAllObjects said True, only the load rows count
            $data | Add-Member -NotePropertyName errorItems -NotePropertyValue $located
            $data | Add-Member -NotePropertyName codeErrors -NotePropertyValue $located
            $data | Add-Member -NotePropertyName libraryErrorItems -NotePropertyValue @()
            $data | Add-Member -NotePropertyName errors -NotePropertyValue $located.Count
        }
        else {
            $data | Add-Member -NotePropertyName errorItems -NotePropertyValue $located
            $data | Add-Member -NotePropertyName codeErrors -NotePropertyValue $els.codeErrors
            $data | Add-Member -NotePropertyName libraryErrorItems -NotePropertyValue $els.libraryErrorItems
            $data | Add-Member -NotePropertyName errors -NotePropertyValue $(if ($null -eq $els.errorListError) { @($els.codeErrors).Count } else { $null })
        }
        $data | Add-Member -NotePropertyName staleErrorItems -NotePropertyValue $stale
        $data | Add-Member -NotePropertyName loadErrorItems -NotePropertyValue $loadRows
        if ($otherLoad.Count -gt 0) { $data | Add-Member -NotePropertyName otherLoadErrorItems -NotePropertyValue $otherLoad }
        # #66: runtime / system log rows ('<source>' (<number>): ..., e.g. TcUnit / ADSLOGSTR) are no check results
        $data | Add-Member -NotePropertyName runtimeMessages -NotePropertyValue @($els.runtimeMessages)
        $data | Add-Member -NotePropertyName warnings -NotePropertyValue $(if ($null -eq $els.errorListError -and -not $notVerified) { $els.warningCount } else { $null })
        $data | Add-Member -NotePropertyName warningItems -NotePropertyValue $els.warningItems
        $data | Add-Member -NotePropertyName codeWarnings -NotePropertyValue $els.codeWarnings
        if ($null -ne $els.errorListError) {
            $data | Add-Member -NotePropertyName errorListError -NotePropertyValue $els.errorListError
            if ($null -ne $els.comRead) { $data | Add-Member -NotePropertyName errorListComRead -NotePropertyValue $els.comRead }
            if ($partialLoad -and $loadRows.Count -gt 0) { $warningTexts += "the Error List was not read to the end ($($els.errorListError): $([string]$els.errorListFallbackReason)); its error rows were, and data.loadErrorItems are among them; warnings are unknown" }
            elseif (-not $notVerified) { $warningTexts += "the Error List could not be read ($($els.errorListError): $($els.errorListMessage)); the result comes from the CheckAllObjects return value only" }
        }
        if ($null -ne $els.blankRows) { $data | Add-Member -NotePropertyName errorListBlankRows -NotePropertyValue $els.blankRows }
        if ($els.incomplete) { $data | Add-Member -NotePropertyName missingRows -NotePropertyValue @($els.missingRows) }
        if ($null -ne $els.errorListNote) {
            # warnings (only) read short (#138): the error rows are complete, not a blocking failure
            $data | Add-Member -NotePropertyName errorListNote -NotePropertyValue $els.errorListNote
            $warningTexts += $(if ($els.warningsIncomplete) { "$($els.errorListNote) (WARNINGS_INCOMPLETE)" } else { [string]$els.errorListNote })
        }
        if ($els.severityUnknown) {
            $data | Add-Member -NotePropertyName severityUnknown -NotePropertyValue $true
            $data | Add-Member -NotePropertyName unclassified -NotePropertyValue @($els.unclassified)
        }
        if ($null -ne $els.scanCleanupWarning) { $data | Add-Member -NotePropertyName scanCleanupWarning -NotePropertyValue $els.scanCleanupWarning }
        if ($warningTexts.Count -gt 0) { $data | Add-Member -NotePropertyName warningTexts -NotePropertyValue $warningTexts }

        if ($scanOpen) {
            Add-TcBuildWarning -Data $data -Code 'CODE_NOT_VERIFIED' -Text "Test-TcPlcProject: CheckAllObjects on '$prjPath' returned True and the Error List shows no load error, but the walk over the project tree did not finish ($($treeScan.reason); $($treeScan.nodes) node(s) in $($treeScan.sec) s, data.treeScan), so an object XAE could not load may be missed: not verified, not a pass (passed = null, codeVerified = null, CODE_NOT_VERIFIED). $(Get-TcCheckUnverifiedNextStep -Reason 'tree-scan-incomplete')"
            return New-TcResult -Success $true -Data $data
        }
        if ($notVerified) {
            $how = if ($null -eq $els.errorListError) { "was truncated by XAE itself ('Message truncated due to maximum output task items reached.', data.errorListTruncatedByIde)" }
                elseif ($els.incomplete) { "was read only in part ($($els.errorListError), data.missingRows)" } else { "could not be read ($($els.errorListError))" }
            $reason = [string]$els.errorListFallbackReason
            # own text: the hints of GetBuildErrors name parameters that this cmdlet does not have
            $next = Get-TcCheckUnverifiedNextStep -Reason $(if ($null -eq $els.errorListError) { 'list-truncated-by-ide' } else { $reason })
            $why = if ([string]::IsNullOrWhiteSpace($reason)) { '' } else { " Reason: $reason." }
            Add-TcBuildWarning -Data $data -Code 'CODE_NOT_VERIFIED' -Text "Test-TcPlcProject: CheckAllObjects on '$prjPath' returned True but the Error List $how, so objects XAE could not load would not show: not verified, not a pass (passed = null, codeVerified = null, CODE_NOT_VERIFIED).$why $next"
            return New-TcResult -Success $true -Data $data
        }
        $data.passed = $passed   # the verdict, last: $true / $false, $null only with data.callError
        if ($passed -eq $true) { return New-TcResult -Success $true -Data $data }
        if ($unloaded.Count -gt 0) {
            $list = @($unloaded | Select-Object -First 5) -join ', '
            if ($unloaded.Count -gt 5) { $list += " ... (+$($unloaded.Count - 5) more)" }
            $part = if ($treeScan.complete) { '' } else { " The tree was not walked to the end ($($treeScan.reason)), there may be more." }
            return New-TcResult -Success $false -ErrorCode 'PROJECT_LOAD_ERRORS' -Hint (Get-TcErrorHint -Code 'PROJECT_LOAD_ERRORS') -Data $data `
                -ErrorMessage "CheckAllObjects on '$prjPath' returned True and the Error List has no load error row, but XAE could not load $($unloaded.Count) object(s) of the project tree (item type 0, data.unloadedObjects): $list; those objects were not checked.$part"
        }
        if ($checkReturned -eq $true) {
            $files = @($loadRows | ForEach-Object { ([string]$_.file).Trim() } | Select-Object -Unique)
            $data | Add-Member -NotePropertyName loadErrorFiles -NotePropertyValue $files
            $first = @($loadRows | Select-Object -First 2 | ForEach-Object { "$(([string]$_.description -split "[`r`n]+")[0].Trim()) ($(([string]$_.file).Trim()))" }) -join '; '
            return New-TcResult -Success $false -ErrorCode 'PROJECT_LOAD_ERRORS' -Hint (Get-TcErrorHint -Code 'PROJECT_LOAD_ERRORS') -Data $data `
                -ErrorMessage "CheckAllObjects on '$prjPath' returned True, but XAE could not load $($files.Count) project file(s): $($files -join ', ') ($($loadRows.Count) Error List row(s) without a compiler code, data.loadErrorItems); those objects were not checked. $first"
        }

        if ($null -ne $callError) {
            $msg = "CheckAllObjects on '$prjPath' failed: $callError"
        }
        else {
            $msg = "CheckAllObjects on '$prjPath' returned False"
            if ($null -ne $els.errorListError -and $els.incomplete) { $msg += "; the Error List was read only in part ($($els.errorListError), data.missingRows), so the errors listed may not be all of them" }
            elseif ($null -ne $els.errorListError) { $msg += "; the Error List could not be read ($($els.errorListError)), so the errors are not listed" }
            elseif ($located.Count -eq 0) { $msg += '; the Error List shows no error row except stale ones (no file and no code)' }
            else {
                $parts = @()
                foreach ($item in @($located | Select-Object -First 3)) {
                    $loc = [IO.Path]::GetFileName([string]$item.file)
                    if ($null -ne $item.line -and $item.line -gt 0) { $loc += ":$($item.line)" }
                    $codeText = if ([string]::IsNullOrWhiteSpace($item.code)) { '' } else { "$($item.code) " }
                    $parts += "$codeText$($item.description) ($loc)"
                }
                $msg += ": $($located.Count) error(s). " + ($parts -join '; ')
                if ($located.Count -gt 3) { $msg += " ... (+$($located.Count - 3) more)" }
            }
        }
        New-TcResult -Success $false -ErrorCode 'CHECK_FAILED' -ErrorMessage $msg -Hint (Get-TcErrorHint -Code 'CHECK_FAILED') -Data $data
    }
    catch {
        $errData = $data
        # no verdict when something failed on the way, whatever CheckAllObjects() returned (data.checkReturned)
        $errData.passed = $null
        if ($null -ne $errData.PSObject.Properties['codeVerified']) { $errData.codeVerified = $null }
        if ($null -ne $script:TcLastModalDialog) {
            $errData | Add-Member -NotePropertyName dialogTitle -NotePropertyValue ([string]$script:TcLastModalDialog.Title) -Force
            $errData | Add-Member -NotePropertyName dialogText -NotePropertyValue ([string]$script:TcLastModalDialog.Text) -Force
        }
        New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'CHECK_FAILED' -MessagePrefix 'CheckAllObjects failed' -Data $errData
    }
}
