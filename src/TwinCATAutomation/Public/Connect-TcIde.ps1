function Connect-TcIde {
    <#
    .SYNOPSIS
        Connects to a running TwinCAT 3 IDE instance via the Running Object Table.
    .DESCRIPTION
        Obtains the EnvDTE and ITcSysManager interfaces. Enumerates every DTE
        registered in the ROT (XAE Shell 15.0 / 17.0 and VS2022 alike) and picks one:
          - with -SolutionPath: ONLY the instance that already has that .sln open
            (path compared case-insensitively after normalisation; selectedBy
            'solution-match'). An empty IDE or one with another solution is never
            reused - it belongs to whoever opened it (opening the target there would
            hijack it and -Quit would close it) - so otherwise a new IDE is launched
            (selectedBy 'launched'). #281 C: that instance is attached only when TcAuto may work
            in it (launched by TcAuto, or bound with -ProcessId earlier in this module instance and
            not released by Disconnect-TcIde; an own one is preferred); otherwise nothing is
            attached, changed or launched (both IDEs could save the same project files and overwrite each other's changes; inference, not measured):
            IDE_ATTACH_CONSENT_REQUIRED, data.reason 'solution-open-in-non-owned-ide',
            data.solution, data.candidates; after the user agreed: -ProcessId <pid> -SolutionPath.
            Not with -TakeOverOrphan (its own ownership checks). Exception (#29): an instance whose DTE is blocked (busy
            RPC_E_CALL_REJECTED, or an empty Version with a modal dialog up) is checked without
            COM (Find-TcBlockedSolutionIde): a session record of that process with this
            solution, or a dialog text naming a path inside the solution folder, is strong
            evidence - nothing is launched, the instance is attached (selectedBy
            'solution-blocked', ITcSysManager $null, data.attached = true; #281 C: only an instance
            TcAuto may work in, else IDE_ATTACH_CONSENT_REQUIRED with the #29 fields, attached false) and Find-TcIdeModalDialog
            / Reset-TcSolution work on it right away; a main window title starting with the
            solution name is weak evidence (same-named copies look alike) - nothing is launched
            and nothing is attached (data.attached = false). Either way IDE_MODAL_DIALOG (dialog
            found; data.dialog, ideProcessId, rotDisplayName, windowTitle, matchedBy, probe) or
            IDE_BUSY (no dialog) is returned; after the dialog is closed the same Connect-TcIde
            call connects normally. Every successful connect with a solution writes the session
            record (Save-TcIdeSolutionRecord; Open-TcProject / New-TcProject update it). A
            record / module state contradicted by the window title or the dialog paths, or two
            IDEs with strong evidence, attach nothing (data.notAttachedReason). The previous
            connection (TcDte / TcIdeConnected / TcSysManager) is cleared first, so a call that
            fails before an IDE is chosen leaves no connection at all; a failure after that
            (modal check, Solution.Open) leaves the chosen IDE connected;
          - without -SolutionPath (and without -ProcessId / -TakeOverOrphan, #281): an instance
            with a TwinCAT project loaded, otherwise the first (busy ones last), is chosen; it is
            attached only when TcAuto may work in it - launched by TcAuto (also by an earlier
            bridge, launched-ides.json) or bound with -ProcessId earlier in this module instance
            and not released by Disconnect-TcIde since. Otherwise (also an IDE found only by
            GetActiveObject) nothing is attached or changed: IDE_ATTACH_CONSENT_REQUIRED,
            data.candidates = every running IDE not launched by this TcAuto session / not
            consented { processId; progId; solutionPath; startTime; mainWindowTitle } - also
            when an own IDE runs next to the chosen one. No IDE running: launched as before.
        For every ROT entry DTE.Version and Solution.FullName are read: an instance
        that stays busy (RPC_E_CALL_REJECTED) after a short retry is kept as a
        last-resort candidate (solution '<busy>', only used without -SolutionPath); an
        instance failing with any other COM error (dead RPC server 0x800706BA, E_FAIL
        0x80004005 - typically an IDE that is shutting down) is skipped. When no DTE
        instance qualifies a new IDE is launched (#72, data.progIdSelectedBy): the single -ProgId
        given ('explicit'); else the IDE of the TwinCAT build the .tsproj files of -SolutionPath
        were saved with (root attribute TcVersion; 'tsproj-version', evidence in
        data.solutionVersion): build >= 4026 -> TcXaeShell.DTE.17.0, else VisualStudio.DTE.17.0
        (only with the TwinCAT XAE integrated); build < 4026 -> TcXaeShell.DTE.15.0; launched only
        when the TwinCAT XAE Base version found in its install folder (via the ProgID's
        LocalServer32) EQUALS the TcVersion, revision included. #225: a build < 4026 project with no
        such XAE opens in TcXaeShell.DTE.15.0 (XAE >= 4026) when the Remote Manager folder of exactly
        the project version (<TwinCATDir>\3.1\Components\Base\Build_<build>.<revision>) is installed
        ('remote-manager-match', data.solutionVersion.remoteManager; the folder must hold a .dll) and,
        once the solution is open, the IDE's TcRemoteManager.Version read back equals the TcVersion
        (data.remoteManagerVerified / remoteManagerVersion; not readable -> remoteManagerVerified
        false + remoteManagerWarning; different -> REMOTE_MANAGER_MISMATCH: nothing saved, COM
        released, the IDE kept owned by pid for Disconnect-TcIde -Quit -Kill). A solution without any .tsproj (or no -SolutionPath)
        and a single registered IDE -> 'only-one-registered'. Otherwise nothing is launched:
        IDE_VERSION_NOT_REGISTERED (build known, no IDE confirmed for it) or PROGID_REQUIRED (the
        version of a .tsproj unreadable / conflicting, XAE build not confirmable, several IDEs). #136:
        an IDE this session launched for -SolutionPath that can still be alive is waited for (max
        60 s, also with -NoLaunch) and attached (selectedBy 'session-launched') - never a second
        IDE for the same .sln, not even with -LaunchIfBlocked; if it does not answer, its pid is
        not confirmed or -ProgId names another ProgID, IDE_LAUNCH_PENDING. The pid of a launched
        IDE is taken from the ROT entry holding the identical DTE object (data.pidSource
        'rot-identity') or the DTE main window; a pid only guessed from the start time is never
        owned or attached (IDE_LAUNCH_PENDING, data.pidConfirmed = false). A launched IDE is polled (500 ms, max
        60 s) until DTE.Version and DTE.Solution are readable, then UserControl is
        set so it stays visible; if it never becomes ready it is quit / killed again
        (no orphan) and IDE_LAUNCH_FAILED is returned.
        When -SolutionPath is specified, the solution is opened automatically after
        connecting and ITcSysManager is obtained in one step (up to 10 x 1 s).
        Before touching the solution the IDE process is checked for a modal dialog
        (Find-TcIdeModalDialog); if one is open IDE_MODAL_DIALOG is returned.
    .PARAMETER Hidden
        Only for an IDE this call launches: keep it hidden (DTE.UserControl stays false: no main window, no foreground change; the
        Error List is read through COM as usual). data.hidden = $true. The IDE then lives only as long as this process holds it:
        it closes when the process ends without Disconnect-TcIde (ReloadRuntime, bridge restart, MCP client closed; unsaved
        changes are lost, no orphan takeover). Disconnect-TcIde without -Quit hands it to the user (UserControl = true, it becomes
        visible) instead of letting it close. Ignored when an existing IDE is attached.
    .PARAMETER ProgId
        COM ProgID to connect to / launch. When given, only running instances with this ProgID
        are candidates (#280: none -> this ProgID is launched, -NoLaunch: IDE_NOT_FOUND with
        data.requestedProgId; an instance of another ProgID is never used) and only this ProgID
        is used for launching. Without it the IDE to
        launch is derived from the .tsproj TcVersion of -SolutionPath; on a machine with several
        IDEs pass -SolutionPath or -ProgId (else PROGID_REQUIRED). An IDE this session launched
        for the same solution with another ProgID is not attached (IDE_LAUNCH_PENDING,
        data.progIdMismatch).
    .PARAMETER SolutionPath
        Path to a .sln file. If specified, the IDE will open this solution
        automatically after connecting (or connect to an instance already
        running this solution - #281 C: only one TcAuto launched or the user consented to with
        -ProcessId, else IDE_ATTACH_CONSENT_REQUIRED).
    .PARAMETER NoLaunch
        If set, do not launch a new IDE instance if none is running. With -SolutionPath an IDE
        this session launched for that solution and that is still starting is still waited for
        (up to 60 s) before IDE_LAUNCH_PENDING is returned.
    .PARAMETER LaunchIfBlocked
        With -SolutionPath: ignore a blocked IDE that matches only by window title
        (matchedBy 'window-title', i.e. a same-named solution that may be someone else's) and
        go on as if it were not there (launch unless -NoLaunch). A blocked IDE recognised by
        strong evidence (module-state, session-record, dialog-path) is still reported.
    .PARAMETER TakeOverOrphan
        With -SolutionPath (#196): take over the IDE that another TcAuto session launched for that
        solution after that session ended (IDE_LAUNCH_PENDING probe 'other-session', hostState
        'gone'), so this session owns it (Disconnect-TcIde -Quit / -Kill). Only when the launch record
        of that .sln names a host process (bridge) that is gone AND an owner process (MCP server,
        ownerPid) that is gone too - a restarted bridge of a running session is refused
        (owner-alive / owner-unverifiable) -, its pid is confirmed, the ROT has that pid's
        DTE with this .sln open and no modal dialog is up; otherwise nothing is attached
        (ORPHAN_TAKEOVER_REFUSED with data.reason, IDE_MODAL_DIALOG / MODAL_SCAN_INCOMPLETE, or
        LAUNCH_RECORD_UNAVAILABLE). #201: a known reload prompt (kind reload-prompt) of that IDE
        is answered without reloading (solution: Ignore only, project: No, file: WM_CLOSE; at most
        5 prompts) only when: -SolutionPath given, a launch record of that .sln, its host and owner
        processes gone, its pid confirmed, -ProgId (when given) the launch ProgID, the pid's DTE in
        the ROT, and either that DTE answered with this .sln open or - DTE blocked - the dialog
        text names only files inside the solution folder, or (no drive path in the text at all)
        the solution name in quotes ('<name>'). Then the DTE is read again and BUILD_REQUIRED
        kind reset-required is recorded for the .sln (Build-TcProject, Enable-TcConfig,
        Enter-TcPlcOnline, New-TcBootProject, Save-TcPlcLibrary and every project-file save
        refuse with RESET_REQUIRED until Reset-TcSolution reopened it from disk). On success
        data.reloadPromptAttempts, data.diskChangesNotLoaded = true, data.resetRequired (the
        record: the field that says a prompt of this .sln was answered, now or by an earlier
        takeover) and data.nextStep; every takeover also lists unsaved editor documents
        (data.dirtyDocuments, Document.Saved = false; data.dirtyDocumentsError when unreadable;
        editor documents only - unsaved projects and the .sln are not listed here, Reset-TcSolution
        reads those too): Reset-TcSolution would close them without saving and refuses
        (UNSAVED_CHANGES, #175) while anything is unsaved unless -Force. Any other dialog (also one found after the attach), a prompt
        without that evidence or one that stays up: IDE_MODAL_DIALOG with the
        IDE_MODAL_DIALOG_ORPHAN hint (nothing attached, so not Reset-TcSolution /
        Disconnect-TcIde); every failed exit carries data.reloadPromptAttempts /
        data.resetRequired like the success. Only after the attach, the modal check and the project scan have
        passed does the record get this process as owner plus a takeovers[] entry;
        data.takenOver = true, data.previousOwner. Use it only after the user confirmed nobody still
        works in that IDE.
    .PARAMETER ProcessId
        #210: bind ONLY the IDE with this process id (selectedBy 'process-id'). Nothing is ever
        launched and no other instance is used: the pid must be a running process with a DTE in
        the ROT (else IDE_PID_NOT_FOUND, data.reason process-not-found / not-in-rot / invalid-pid).
        -ProgId given and the ROT entry of that pid has another ProgID, or -SolutionPath given and
        that IDE has another solution open: IDE_PID_MISMATCH (data.reason progid / solution);
        an IDE with no solution open gets -SolutionPath opened. A busy DTE (RPC_E_CALL_REJECTED or
        an empty Version) is not attached: IDE_MODAL_DIALOG (dialog found), MODAL_SCAN_INCOMPLETE
        or IDE_BUSY with data.attached = false; close the dialog and call again. Ownership is not
        changed: an IDE this session did not launch stays data.ownedBySession = false, and
        Disconnect-TcIde -Quit refuses to quit it (IDE_NOT_OWNED). Not with -TakeOverOrphan
        (INVALID_PARAMS); -NoLaunch / -LaunchIfBlocked have no effect. Reset-TcSolution reconnects
        with the same -ProcessId (never to another IDE that has the same .sln open). #281: also
        the way to give consent after IDE_ATTACH_CONSENT_REQUIRED (only once the user agreed):
        the IDE bound by -ProcessId is remembered in module memory, so a later Connect-TcIde
        without -ProcessId (with or without -SolutionPath, #281 C; Start-TcLifecycle,
        Reset-TcSolution) attaches it as well, until Disconnect-TcIde
        releases the connection (then -ProcessId is needed again).
    .EXAMPLE
        Connect-TcIde
        Connect-TcIde -ProgId "VisualStudio.DTE.17.0"
        Connect-TcIde -SolutionPath "C:\Projects\MyProject.sln"
        Connect-TcIde -ProcessId 12345 -SolutionPath "C:\Projects\MyProject.sln"
    .OUTPUTS
        data.progId       ProgID actually used (parsed from the ROT moniker, else DTE.RegistryRoot)
        data.progIdSelectedBy  explicit | running-instance | tsproj-version | remote-manager-match | only-one-registered
        data.ideProcessId pid of the connected IDE (0 when it could not be determined)
        data.pidSource    rot-identity | main-window | known-pid | start-time (guess) | ''
        data.candidates   every DTE instance seen in the ROT: @{ progId; solution; pid }
        data.connectSec   seconds the whole call took (every successful path)
        data.solutionContextsComplete / solutionLoadWarning   #363: after the open the call waits (90 s; 15 s for a solution
                          that was already open) until the PLC tree and the SolutionContexts of all configurations are
                          read completely twice in a row; not by then: success with the warning (what is missing)
        data.targetKind   (#307, when ITcSysManager is available) kind of the IDE target data.amsNetId:
                          local-umrt | local-xar | remote | unknown (uncertain is never local-umrt);
                          data.targetKindSource says what decided it
        data.solutionPlatform / solutionConfiguration  active solution platform and
                          configuration ($null when unreadable); see Set-TcTarget -Platform
        data.projectPlatform  project platform the .tsproj is built for under the active
                          solution platform (may differ from solutionPlatform, e.g. solution
                          'TwinCAT OS (x64)' -> project 'TwinCAT OS (ARMT2)')
        data.launchSec    seconds from starting a new IDE until its DTE answered (only when selectedBy = 'launched')
        data.monitoringStringLength  #340: { adjusted, value, previousValue, effectiveLength, optionsFile, originalSha256,
                          backupFile, reason }. Before it launches an IDE while no other TcXaeShell / devenv runs, the
                          PLC options file gets MonitoringStringLength 80 (inline values on the right of => then show up
                          to 80 characters in CaptureOnlineView); Disconnect-TcIde -Quit restores the original. An attached IDE is
                          never changed (adjusted false, not-launched-by-tcauto). docs/troubleshooting.md "MonitoringStringLength".
        data.monitoringOptRecovery   #340: a change left by an IDE that no longer runs, restored (or not) at the start of this call
        data.ownedBySession  this session (or an earlier module instance / bridge, launched-ides.json) launched the IDE
        data.launchRecordWarning  launched-ides.json could not be read / written (only when that happened)
        data.takenOver / data.previousOwner  -TakeOverOrphan only (#196): true, and the ended owner
                          { hostPid; hostStartTime; moduleInstanceId; ownerId; hostState; ownerPid; ownerState } (selectedBy 'orphan-takeover')
        data.reusedEmptyOrphan / data.previousOwner  #235 (selectedBy 'empty-orphan-reuse'): -SolutionPath
                          without -TakeOverOrphan found the IDE that an ENDED TcAuto session launched for
                          this .sln (valid, confirmed launch record; host and owner gone; -ProgId equal; the
                          ProgID Resolve-TcLaunchProgId picks for the .sln equal to the record's) with no
                          solution and no document open, no dialog, and never a solution opened in it by
                          TcAuto (launch record solutionOpened / ide-solutions record): the launch record
                          is given this session as owner FIRST (takeovers[] reason 'empty-orphan-reuse';
                          a session that loses that race opens nothing: IDE_LAUNCH_PENDING), then it is
                          attached and the .sln opened in it; ownedBySession = true, also when a later step
                          fails (that result carries reusedEmptyOrphan). A dialog / incomplete scan there:
                          IDE_MODAL_DIALOG (hint IDE_MODAL_DIALOG_EMPTY_ORPHAN) / MODAL_SCAN_INCOMPLETE,
                          nothing attached or launched; a solution opened in it before: IDE_LAUNCH_PENDING
                          (data.notReusedReason 'solution-was-opened', -TakeOverOrphan after asking the
                          user); any other mismatch: a new IDE is launched as before. An IDE without launch
                          record is never reused. data.solutionPlatformWarning: the platform stayed
                          unreadable 15 s after Solution.Open on that IDE.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ProgId,

        [Parameter()]
        [string]$SolutionPath,

        [Parameter()]
        [switch]$NoLaunch,

        [Parameter()]
        [switch]$LaunchIfBlocked,

        [Parameter()]
        [switch]$TakeOverOrphan,

        [Parameter()]
        [int]$ProcessId,

        [Parameter()]
        [switch]$Hidden
    )

    $swTotal = [System.Diagnostics.Stopwatch]::StartNew()
    $launchSec = $null
    $launchedHidden = $false

    # Forget the pid / HWND of a previous connection: Invoke-TcComRetry checks that pid after an
    # RPC failure, and a stale pid (IDE that has since exited) would turn a busy call against the
    # new instance into a false IDE_CRASHED.
    # An IDE this session launched stays 'owned' (Disconnect-TcIde -Kill) whatever a later
    # Connect-TcIde (a failed one included) finds: Add-TcLaunchedIde / Test-TcLaunchedIde keep the
    # pid + start time of every IDE this module launched, independent of TcIdeSelectedBy, and
    # (#73 / #149) launched-ides.json keeps them across a bridge restart / ReloadModule.
    # Also kept for #29: the IDE this module was connected to and its solution
    # (Find-TcBlockedSolutionIde 'module-state': recognises our own blocked IDE without file I/O).
    # #127 F1: a session-record write that was skipped earlier (lock busy) is retried first
    Sync-TcIdeSolutionRecordPending
    $script:TcLaunchRecordWarning = $null   # #73: set by a failed read / write of launched-ides.json during this call
    $previousIdePid = 0
    if ($null -ne $script:TcIdeProcessId) { try { $previousIdePid = [int]$script:TcIdeProcessId } catch { $previousIdePid = 0 } }
    $previousSolution = [string]$script:TcSolutionPath
    $previousIdeStart = $script:TcIdeStartTime   # module-state needs pid AND start time (no recycled pid)
    $script:TcIdeSelectedBy = $null
    $script:TcIdeLaunchedHidden = $false
    $script:TcIdeProcessId = $null
    $script:TcIdeStartTime = $null
    $script:TcIdeMainHwnd = 0
    $script:TcSolutionPath = $null
    # The old connection is dropped as well: a Connect-TcIde that fails before it binds an IDE
    # must not leave TcDte pointing at the previous IDE (a hint such as Reset-TcSolution would
    # then act on that one). Reset-TcSolution saves and restores its own state around its
    # reconnect. Settings / SilentMode belong to that IDE too.
    $script:TcDte = $null
    $script:TcIdeConnected = $false
    $script:TcSysManager = $null
    # The settings RCW is not released here: Reset-TcSolution restores it when its reconnect
    # fails. The SilentMode ORIGINAL value of that IDE is not lost: Connect-TcIde keeps it per
    # IDE process (Get-TcIdeSilentOriginal, also in silent-originals.json, #233) and reuses it the
    # next time it connects to that process.
    $script:TcAutomationSettings = $null
    $script:TcSilentMode = $false
    $script:TcSilentModeOriginal = $null
    $script:TcSilentOriginalUnknown = $false
    # #340: MonitoringStringLength (PLC text editor inline values) belongs to one IDE: forgotten here, set again below
    # for an IDE this call launches (or the IDE an earlier launch raised it for). A backup left by an IDE that no
    # longer runs (killed, closed with its last COM client, TcAuto ended before the quit) is put back first.
    $script:TcMonitoringOptState = $null
    $monitoringOpt = $null
    $monitoringOptRecovery = $null
    try { $monitoringOptRecovery = Resume-TcMonitoringOptResidual }
    catch { $monitoringOptRecovery = [PSCustomObject]@{ action = 'restore-failed'; ideProcessId = $null; ownerProcessId = $null; restore = $null; reason = $_.Exception.Message } }

    # #210: -ProcessId binds exactly one IDE process; a takeover picks its IDE from the launch record
    $byProcessId = $PSBoundParameters.ContainsKey('ProcessId')
    if ($byProcessId -and $TakeOverOrphan) {
        return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' `
            -ErrorMessage '-ProcessId and -TakeOverOrphan exclude each other (a takeover finds its IDE from the launch record); nothing was attached.'
    }

    # Validate SolutionPath if provided. -LiteralPath (#224): [ ] in a folder name are not wildcards.
    $normalizedSolutionPath = $null
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
        if (-not (Test-Path -LiteralPath $SolutionPath -PathType Leaf)) {
            return New-TcResult -Success $false -ErrorMessage "Solution file not found: $SolutionPath" -ErrorCode 'FILE_NOT_FOUND'
        }
        $SolutionPath = (Resolve-Path -LiteralPath $SolutionPath).ProviderPath
        $normalizedSolutionPath = Get-TcLongPath $SolutionPath   # 8.3 short names expanded (#63)
    }

    $progIds = @($script:TcKnownIdeProgIds)
    if (-not [string]::IsNullOrWhiteSpace($ProgId)) {
        $progIds = @($ProgId)
    }

    $dte = $null
    $usedProgId = $null
    $selectionReason = $null
    $launchTime = $null
    # #72: how the ProgID was chosen: explicit (-ProgId), running-instance (an IDE found in the
    # ROT), tsproj-version / remote-manager-match (#225) / only-one-registered (launch, Resolve-TcLaunchProgId)
    $progIdSelectedBy = $null
    $progIdEvidence = $null

    # --- Enumerate ALL running IDE instances via ROT ---
    # (Marshal.GetActiveObject only returns ONE per ProgID; ROT enumeration finds ALL)
    $rotEntries = @(Get-AllComObjects -IncludeDisplayName)
    Write-Verbose "ROT enumeration found $($rotEntries.Count) DTE instance(s)"

    # Build candidate list; every COM property read is guarded.
    # - DTE.Version and Solution.FullName are read with a short busy-retry. An instance
    #   that is still busy afterwards (modal dialog, loading) is KEPT as a last-resort
    #   candidate with solution '<busy>', so a single busy IDE is reused instead of
    #   launching a second one.
    # - Instances failing with any other error are skipped: an IDE that is shutting
    #   down stays in the ROT for a while and answers RPC_S_SERVER_UNAVAILABLE
    #   (0x800706BA) or E_FAIL (0x80004005); picking it makes Solution.Open return null.
    $readyCandidates = @()
    $busyCandidates = @()
    $unreadableCandidates = @()
    foreach ($entry in $rotEntries) {
        $obj = $entry['Object']
        if ($null -eq $obj) { continue }

        $solution = $null
        $isBusy = $false
        try {
            $solution = Invoke-TcComRetry -MaxRetries 3 -OperationName 'Read DTE.Version / Solution.FullName' -ScriptBlock {
                $ver = [string](Read-TcComValue -Object $obj -Name 'Version')
                if ([string]::IsNullOrWhiteSpace($ver)) { throw 'DTE.Version is empty (stale ROT entry)' }
                # '$sol.FullName' gives $null without an error when the IDE is busy, which read as "no solution open"
                $sol = Read-TcComValue -Object $obj -Name 'Solution'
                if ($null -eq $sol) { '' }
                else {
                    $full = Read-TcComValue -Object $sol -Name 'FullName'
                    if ($null -eq $full) { throw 'Solution.FullName could not be read' }
                    [string]$full
                }
            }
        }
        catch {
            $mappedErr = ConvertTo-TcAdsErrorCode -InputObject $_
            if ($null -ne $mappedErr -and $mappedErr.Code -eq 'IDE_BUSY') {
                $isBusy = $true
                $solution = '<busy>'
                Write-Verbose "DTE '$($entry['DisplayName'])' is busy, keeping it as last-resort candidate ($($_.Exception.Message))"
            }
            else {
                Write-Verbose "Skipping DTE '$($entry['DisplayName'])': Version/Solution unreadable, probably shutting down ($($_.Exception.Message))"
                # #29: an IDE showing a modal dialog can also answer an EMPTY DTE.Version instead of
                # RPC_E_CALL_REJECTED (measured 2026-10-25, 4024 32-bit XAE Shell with the XAE
                # "project file ... modified outside of TwinCAT XAE" prompt up). Kept aside: it only
                # counts as the blocked owner of -SolutionPath when a modal dialog is found in it.
                $unreadableCandidates += [PSCustomObject]@{
                    progId      = $entry['ProgId']
                    solution    = '<unreadable>'
                    pid         = $entry['ProcessId']
                    busy        = $false
                    unreadable  = $true
                    displayName = [string]$entry['DisplayName']
                    Object      = $obj
                }
                continue
            }
        }

        $candidateProgId = $entry['ProgId']
        if ([string]::IsNullOrWhiteSpace($candidateProgId) -and -not $isBusy) {
            $candidateProgId = try { [string]$obj.RegistryRoot } catch { $null }
        }

        $hasTcProject = $false
        if (-not $isBusy) {
            try {
                $sol = $obj.Solution
                if ($null -ne $sol -and $sol.Projects.Count -gt 0) {
                    for ($i = 1; $i -le $sol.Projects.Count; $i++) {
                        try {
                            $smProbe = $sol.Projects.Item($i).Object
                            if ($null -ne $smProbe) { $hasTcProject = $true; break }
                        }
                        catch { continue }
                    }
                }
            }
            catch { }
        }

        $normalizedSolution = $null
        if (-not $isBusy -and -not [string]::IsNullOrWhiteSpace($solution)) {
            $normalizedSolution = try { Get-TcLongPath $solution } catch { $solution }
        }

        $candidate = [PSCustomObject]@{
            progId             = $candidateProgId
            solution           = $solution
            pid                = $entry['ProcessId']
            hasTcProject       = $hasTcProject
            normalizedSolution = $normalizedSolution
            busy               = $isBusy
            displayName        = [string]$entry['DisplayName']
            Object             = $obj
        }
        if ($isBusy) { $busyCandidates += $candidate } else { $readyCandidates += $candidate }
    }
    # Busy instances are sorted last: only chosen when no readable instance exists.
    $candidates = @($readyCandidates) + @($busyCandidates)

    # #280: with -ProgId ONLY instances of that ProgID are candidates; none -> an empty pool (that
    # ProgID is launched, -NoLaunch: IDE_NOT_FOUND), never an instance of another ProgID.
    $pool = $candidates
    if (-not [string]::IsNullOrWhiteSpace($ProgId)) {
        $pool = @($candidates | Where-Object { $_.progId -and ($_.progId -ieq $ProgId) })
    }

    # #281 C (review): with -ProgId X the pool above holds only X instances, but the .sln may be open
    # in an IDE of another ProgID Y. When that IDE is not one TcAuto may work in (Test-TcIdeAttachAllowed)
    # and no allowed IDE of the pool has it open, launching X would open the same .sln in a second IDE:
    # IDE_ATTACH_CONSENT_REQUIRED instead (data.requestedProgId = X, candidates show progId Y), before
    # anything is bound, set, written or launched. Ready IDEs are compared by their solution path; a
    # blocked / unreadable one (#29) counts only on strong evidence of Find-TcBlockedSolutionIde
    # (weak evidence: unchanged, handled by #29 below for the pool). An allowed (own / consented) Y
    # with the .sln open is not changed by this check: X is launched as before.
    if ($null -ne $normalizedSolutionPath -and -not $byProcessId -and -not $TakeOverOrphan -and -not [string]::IsNullOrWhiteSpace($ProgId)) {
        $inPool = { param($c) [bool]($c.progId -and ($c.progId -ieq $ProgId)) }
        $slnOpen = { param($c) [bool]($c.normalizedSolution -and [string]::Equals([string]$c.normalizedSolution, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase)) }
        $poolAllowed = @($pool | Where-Object { (& $slnOpen $_) -and (Test-TcIdeAttachAllowed -ProcessId $_.pid) })
        if ($poolAllowed.Count -eq 0) {
            $otherOpen = @($readyCandidates | Where-Object { -not (& $inPool $_) -and (& $slnOpen $_) -and -not (Test-TcIdeAttachAllowed -ProcessId $_.pid) })
            if ($otherOpen.Count -gt 0) {
                return New-TcAttachConsentResult -Candidates $otherOpen -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds `
                    -Reason 'solution-open-in-non-owned-ide' -Solution $normalizedSolutionPath -HintCode 'IDE_ATTACH_CONSENT_REQUIRED_SOLUTION'
            }
            $otherBlocked = @(@($busyCandidates) + @($unreadableCandidates) | Where-Object { -not (& $inPool $_) })
            if ($otherBlocked.Count -gt 0) {
                $xBlocked = @(Find-TcBlockedSolutionIde -Candidates $otherBlocked -SolutionPath $normalizedSolutionPath -PreviousProcessId $previousIdePid -PreviousStartTime $previousIdeStart -PreviousSolution $previousSolution -KnownSolutions @($readyCandidates | ForEach-Object { $_.normalizedSolution } | Where-Object { $_ }))
                $xStrong = @($xBlocked | Where-Object { $_.Strong -and -not (Test-TcIdeAttachAllowed -ProcessId ([int]$_.Candidate.pid)) })
                if ($xStrong.Count -gt 0) {
                    $xHit = $xStrong[0]
                    $xc = $xHit.Candidate
                    $xScanIncomplete = Test-TcModalScanIncomplete $xHit.Dialog
                    $xDiag = [PSCustomObject][ordered]@{
                        ideProcessId      = [int]$xc.pid
                        rotDisplayName    = $xc.displayName
                        windowTitle       = $xHit.WindowTitle
                        matchedBy         = $xHit.MatchedBy
                        corroboratedBy    = $xHit.CorroboratedBy
                        probe             = $(if ($xc.busy) { 'busy (RPC_E_CALL_REJECTED after 3 attempts)' } else { 'unreadable (DTE.Version empty)' })
                        launchedBySession = $false
                    }
                    if (-not $xScanIncomplete -and $null -ne $xHit.Dialog) { $xDiag = Add-TcModalDialogData -Dialog $xHit.Dialog -Data $xDiag }
                    else { $xDiag | Add-Member -NotePropertyName 'dialog' -NotePropertyValue $null }
                    if ($xScanIncomplete) {
                        $xDiag | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false
                        $xDiag | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue (ConvertTo-TcModalScanInfo -Scan $xHit.Dialog)
                    }
                    $xExtra = [ordered]@{}
                    foreach ($prop in $xDiag.PSObject.Properties) { $xExtra[$prop.Name] = $prop.Value }
                    return New-TcAttachConsentResult -Candidates @($xStrong | ForEach-Object { $_.Candidate }) -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds `
                        -Reason 'solution-open-in-non-owned-ide' -Solution $normalizedSolutionPath -HintCode 'IDE_ATTACH_CONSENT_REQUIRED_SOLUTION' -Extra $xExtra
                }
            }
        }
    }

    $chosen = $null
    if ($byProcessId) {
        # --- #210: -ProcessId: exactly this IDE process or a failure; never a launch, never another
        # instance (every exit below returns, so the #136 / #29 / launch paths are not reached).
        # Ownership is not touched here: selectedBy 'process-id' becomes 'launched' below only when
        # this session launched that pid (Test-TcLaunchedIde), as for solution-match.
        $pidCandidates = @(@($readyCandidates) + @($busyCandidates) + @($unreadableCandidates))
        $pidSummary = @($pidCandidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
        $pidFail = {
            param([string]$Code, [string]$Reason, [string]$Message, [hashtable]$Extra)
            $d = [PSCustomObject]@{
                requestedProcessId = $ProcessId
                reason             = $Reason
                attached           = $false
                launched           = $false
                ownedBySession     = $false
                candidates         = $pidSummary
                connectSec         = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
            }
            if ($null -ne $Extra) { foreach ($k in $Extra.Keys) { $d | Add-Member -NotePropertyName $k -NotePropertyValue $Extra[$k] -Force } }
            New-TcResult -Success $false -ErrorMessage "${Code}: $Message Nothing was launched or attached." `
                -ErrorCode $Code -Hint (Get-TcErrorHint -Code $Code) -Data $d
        }
        if ($ProcessId -le 0) {
            return & $pidFail 'IDE_PID_NOT_FOUND' 'invalid-pid' "-ProcessId $ProcessId is not a process id." $null
        }
        $pidProc = $null
        try { $pidProc = Get-Process -Id $ProcessId -ErrorAction Stop } catch { $pidProc = $null }
        if ($null -eq $pidProc) {
            return & $pidFail 'IDE_PID_NOT_FOUND' 'process-not-found' "no process with id $ProcessId is running." $null
        }
        $pidProcName = [string]$pidProc.Name
        $hit = @($pidCandidates | Where-Object { $null -ne $_.pid -and [int]$_.pid -eq $ProcessId }) | Select-Object -First 1
        if ($null -eq $hit) {
            return & $pidFail 'IDE_PID_NOT_FOUND' 'not-in-rot' "process $ProcessId ($pidProcName) has no DTE in the Running Object Table (not a Visual Studio / XAE IDE, or still starting)." @{ processName = $pidProcName }
        }
        $hitProgId = [string]$hit.progId
        $pidFacts = @{ processName = $pidProcName; ideProcessId = $ProcessId; progId = $hitProgId; solution = $hit.solution; launchedBySession = (Test-TcLaunchedIde -ProcessId $ProcessId) }
        if (-not [string]::IsNullOrWhiteSpace($ProgId) -and -not ($hitProgId -ieq $ProgId)) {
            return & $pidFail 'IDE_PID_MISMATCH' 'progid' "IDE pid $ProcessId is registered as '$hitProgId', not the requested -ProgId '$ProgId'." $pidFacts
        }
        if ($hit.busy -or ($null -ne $hit.PSObject.Properties['unreadable'] -and $hit.unreadable)) {
            # Blocked DTE: its solution is unknown, so it is not attached (data.attached = false).
            $pidData = [PSCustomObject]@{
                requestedProcessId = $ProcessId
                ideProcessId       = $ProcessId
                processName        = $pidProcName
                progId             = $hitProgId
                rotDisplayName     = $hit.displayName
                probe              = $(if ($hit.busy) { 'busy (RPC_E_CALL_REJECTED after 3 attempts)' } else { 'unreadable (DTE.Version empty)' })
                attached           = $false
                launched           = $false
                launchedBySession  = $pidFacts.launchedBySession
                ownedBySession     = $false
                solution           = $normalizedSolutionPath
                candidates         = $pidSummary
                connectSec         = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
            }
            $pidDialog = Find-TcIdeModalDialog -ProcessId $ProcessId
            if (Test-TcModalScanIncomplete $pidDialog) {
                return New-TcModalScanIncompleteResult -Scan $pidDialog -Operation "Connect-TcIde -ProcessId $ProcessId (DTE blocked; not attached)" -Data $pidData `
                    -HintSuffix ([string](Get-TcErrorHint -Code 'IDE_PID_BLOCKED')).Replace('<pid>', [string]$ProcessId)
            }
            if ($null -ne $pidDialog) {
                return New-TcModalDialogResult -Dialog $pidDialog -Operation "Connect-TcIde -ProcessId $ProcessId (not attached)" -HintCode 'IDE_PID_BLOCKED' -Data $pidData
            }
            return New-TcResult -Success $false `
                -ErrorMessage "IDE_BUSY: IDE pid $ProcessId rejects every DTE call (RPC_E_CALL_REJECTED or an empty Version) and no modal dialog was found; not attached." `
                -ErrorCode 'IDE_BUSY' -Hint (Get-TcErrorHint -Code 'IDE_PID_BLOCKED') -Data $pidData
        }
        if ($null -ne $normalizedSolutionPath -and -not [string]::IsNullOrWhiteSpace([string]$hit.normalizedSolution) -and
            -not [string]::Equals([string]$hit.normalizedSolution, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase)) {
            $pidFacts['requestedSolution'] = $normalizedSolutionPath
            return & $pidFail 'IDE_PID_MISMATCH' 'solution' "IDE pid $ProcessId has '$($hit.solution)' open, not '$normalizedSolutionPath'; the open solution is never replaced." $pidFacts
        }
        $chosen = $hit
        $selectionReason = 'process-id'
        # #281: an explicit -ProcessId is the user's consent to work in that IDE: a later
        # Connect-TcIde without parameters (Start-TcLifecycle) may attach it (module memory only)
        Add-TcIdeAttachConsent -ProcessId $ProcessId
    }
    elseif ($pool.Count -gt 0) {
        if ($null -ne $normalizedSolutionPath) {
            # With -SolutionPath only the instance that already has THAT solution open is reused.
            # An empty IDE, one with another solution, or a busy one (solution unknown) belongs to
            # whoever opened it: opening the target solution there would hijack it, and a later
            # Disconnect-TcIde -Quit would close it. When no instance matches, a new IDE is
            # launched (tests/Integration/multi-ide.ps1 covers the three-IDE desktop).
            $solMatches = @($pool | Where-Object {
                    $_.normalizedSolution -and ([string]::Equals($_.normalizedSolution, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase))
                })
            if ($solMatches.Count -gt 0) {
                if ($TakeOverOrphan) {
                    # replaced by the takeover below (Resolve-TcOrphanTakeover has its own ownership checks)
                    $chosen = $solMatches[0]
                }
                else {
                    # #281 C (owner 2026-11-13: ask first): the IDE that has this .sln open is attached
                    # only when TcAuto may work in it (launched by TcAuto / bound with -ProcessId before,
                    # Test-TcIdeAttachAllowed); an own one is preferred when several have it open.
                    # Otherwise IDE_ATTACH_CONSENT_REQUIRED before anything is bound, set or written,
                    # and no second IDE is launched (both IDEs could save the same project files and overwrite
                    # each other's changes; inference, not measured).
                    $chosen = @($solMatches | Where-Object { Test-TcIdeAttachAllowed -ProcessId $_.pid }) | Select-Object -First 1
                    if ($null -eq $chosen) {
                        return New-TcAttachConsentResult -Candidates $solMatches -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds `
                            -Reason 'solution-open-in-non-owned-ide' -Solution $normalizedSolutionPath -HintCode 'IDE_ATTACH_CONSENT_REQUIRED_SOLUTION'
                    }
                }
                $selectionReason = 'solution-match'
            }
        }
        else {
            # No SolutionPath: prefer an instance that already has a TwinCAT project,
            # otherwise the first usable instance (busy ones last).
            $chosen = $pool | Where-Object { $_.hasTcProject } | Select-Object -First 1
            if ($null -ne $chosen) { $selectionReason = 'twincat-project-loaded' }
            if ($null -eq $chosen) {
                $chosen = $pool | Select-Object -First 1
                $selectionReason = if ($chosen.busy) { 'busy-instance' } else { 'first-instance' }
            }
            # #281 (owner spec: "the IDE selected for attach was not launched by TcAuto -> do not
            # attach"): without -SolutionPath / -ProcessId / -TakeOverOrphan the IDE chosen above
            # (same order as always) is attached only when TcAuto may work in it: launched by
            # TcAuto (Test-TcLaunchedIde) or chosen before with -ProcessId (consent memory). The
            # pool is NOT narrowed to such IDEs first. Otherwise IDE_ATTACH_CONSENT_REQUIRED
            # listing every pool IDE that is not allowed, returned before the chosen IDE is bound
            # or changed (no COM setter, no state file of that IDE).
            if (-not $TakeOverOrphan -and -not (Test-TcIdeAttachAllowed -ProcessId $chosen.pid)) {
                $notAllowed = @($pool | Where-Object { -not (Test-TcIdeAttachAllowed -ProcessId $_.pid) })
                return New-TcAttachConsentResult -Candidates $notAllowed -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds
            }
        }
    }

    if ($null -ne $chosen) {
        $dte = $chosen.Object
        $usedProgId = $chosen.progId
        $progIdSelectedBy = if (-not [string]::IsNullOrWhiteSpace($ProgId) -and $usedProgId -ieq $ProgId) { 'explicit' } else { 'running-instance' }
        Write-Verbose "Connected to DTE pid=$($chosen.pid) progId=$usedProgId solution='$($chosen.solution)' ($selectionReason)"
    }

    # --- #196: explicit takeover of an IDE whose launching TcAuto session has ended ---
    # Every condition is checked by Resolve-TcOrphanTakeover; any failure is returned as it is
    # (never another selection path). The record is rewritten under the lock (fail closed) only
    # after the attach, the modal check and the project scan below have passed (#196 review M2):
    # a Connect-TcIde that fails on the way never moves the ownership.
    $takeover = $null
    $orphan = $null
    # #235: the empty IDE of an ended session reused by this call (@{ Candidate; Record; Previous }),
    # owner already written (PR #268 review S3); $notReusedReason: why such an IDE was NOT reused
    $emptyReuse = $null
    $notReusedReason = $null
    if ($TakeOverOrphan) {
        $orphan = Resolve-TcOrphanTakeover -SolutionPath $normalizedSolutionPath -ProgId $ProgId -Candidates $candidates -UnreadableCandidates $unreadableCandidates
        if ($null -ne $orphan.Result) { return $orphan.Result }
        $chosen = $orphan.Candidate   # adopted below (shared with the #235 empty-orphan reuse)
    }

    # --- #136: this session already launched an IDE for -SolutionPath and it can still be alive ---
    # (cold VS2022 start: the first Connect-TcIde answered MODAL_SCAN_INCOMPLETE before the
    # solution was opened, so neither solution-match nor the session record knows it). Checked
    # before the #29 blocked-IDE evidence: never launch a second IDE for the same .sln (not with
    # -LaunchIfBlocked either). Wait for that IDE (Wait-TcSessionLaunchedIde, max 60 s, also with
    # -NoLaunch) and attach to it, or return IDE_LAUNCH_PENDING / IDE_MODAL_DIALOG. Not attached:
    #  - its pid is not confirmed (ROT identity / main window) - another IDE that came up at the same
    #    time must never be taken for it (#147 M2);
    #  - -ProgId names another ProgID than the one it was launched with (data.progIdMismatch, M1).
    # Released only when it meanwhile has ANOTHER solution open or its process is gone.
    if ($null -eq $chosen -and $null -eq $orphan -and $null -ne $normalizedSolutionPath) {
        $own = Find-TcSessionLaunchedIde -Solution $normalizedSolutionPath
        # #152 R3-1: a record of ANOTHER session no longer blocks this .sln when that IDE (same pid,
        # read above from the ROT - no new COM call) now has another solution open; when its host
        # is gone, also when it has no solution open. A live host with an empty solution may still
        # be cold-starting: kept. A busy / unreadable IDE (solution unknown): kept.
        if ($null -ne $own -and $null -ne $own.otherSession) {
            $op = 0; try { $op = [int]$own.otherSession.processId } catch { $op = 0 }
            $seen = @($readyCandidates | Where-Object { $op -gt 0 -and [int]$_.pid -eq $op }) | Select-Object -First 1
            if ($null -ne $seen) {
                $seenSol = [string]$seen.normalizedSolution
                $release = if (-not [string]::IsNullOrWhiteSpace($seenSol)) { -not [string]::Equals($seenSol, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase) } else { $own.otherSession.hostState -eq 'gone' -and $own.otherSession.ownerState -in 'none', 'gone' }   # #196 review: a restarted bridge of a running server still blocks
                if ($release) {
                    Write-Verbose "Launch record of another session (IDE pid $op) does not block '$normalizedSolutionPath': that IDE now has '$seenSol' open"
                    $keepPending = $false
                    # #235: that IDE has NO solution and its session (host + owner) has ended: the
                    # cold start of that session failed (MODAL_SCAN_INCOMPLETE) before Solution.Open.
                    # Reuse it instead of launching a second one, with every -TakeOverOrphan check
                    # (Resolve-TcOrphanTakeover -EmptySolution: valid + confirmed record, -ProgId, ready
                    # DTE without solution, never a solution opened by TcAuto (review S1), no dialog after
                    # a complete scan, no document). A dialog / an incomplete scan is returned (nothing
                    # attached, nothing launched); solution-was-opened keeps the IDE_LAUNCH_PENDING
                    # answer below (ask the user, -TakeOverOrphan); any other refusal goes on as before
                    # (launch). An IDE without launch record (the user's) never gets here.
                    if ([string]::IsNullOrWhiteSpace($seenSol)) {
                        $empty = Resolve-TcOrphanTakeover -SolutionPath $normalizedSolutionPath -ProgId $ProgId -Candidates $candidates -UnreadableCandidates $unreadableCandidates -EmptySolution
                        if ($null -eq $empty.Result) {
                            # Review S2: the IDE this call would LAUNCH (#72 TcVersion / #225 Remote Manager
                            # choice) must be the one the record names; its evidence is kept so the
                            # remote-manager-match readback below runs on this path too.
                            $reusePick = Resolve-TcLaunchProgId -ProgId $ProgId -SolutionPath $normalizedSolutionPath
                            if ($null -ne $reusePick.errorCode -or -not ([string]$reusePick.progId -ieq [string]$empty.Record.progId)) {
                                $notReusedReason = 'progid-not-selected'
                                Write-Verbose "Empty IDE pid $op not reused: it runs $($empty.Record.progId), the solution needs $(if ($null -ne $reusePick.errorCode) { $reusePick.errorCode } else { $reusePick.progId }) (#72 / #225)"
                            }
                            else {
                                # Review S3: the owner is written BEFORE the attach / Solution.Open, under the
                                # lock with a re-check: of two sessions that decided to reuse it, only one
                                # gets it; the other opens nothing. A later failure leaves an EMPTY IDE owned
                                # by this session (Disconnect-TcIde -Quit closes it).
                                $ep = [int]$empty.Candidate.pid
                                $tk = Set-TcLaunchRecordTakeover -Record $empty.Record -Reason 'empty-orphan-reuse'
                                $raceData = [PSCustomObject]@{
                                    ideProcessId = 0; otherSessionProcessId = $ep; pidConfirmed = $false; progId = [string]$empty.Record.progId; probe = 'other-session'
                                    reason = $(if ($null -ne $tk.Failure) { 'launch-record-write-failed' } else { [string]$tk.Refusal })
                                    reusedEmptyOrphan = $false; launchedBySession = $false; ownedBySession = $false; attached = $false; launched = $false
                                    solution = $normalizedSolutionPath; launchId = [string]$empty.Record.launchId
                                    candidates = @($candidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
                                    connectSec = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
                                }
                                if ($null -ne $tk.Failure) {
                                    $raceData | Add-Member -NotePropertyName 'launchRecordWarning' -NotePropertyValue $tk.Failure
                                    return New-TcResult -Success $false `
                                        -ErrorMessage "LAUNCH_RECORD_UNAVAILABLE: the empty IDE (pid $ep) of an ended TcAuto session could not be taken over: its launch record could not be written ($($tk.Failure)); nothing was attached or opened, no second IDE was launched." `
                                        -ErrorCode 'LAUNCH_RECORD_UNAVAILABLE' -Hint (Get-TcErrorHint -Code 'LAUNCH_RECORD_UNAVAILABLE') -Data $raceData
                                }
                                if (-not $tk.TakenOver) {
                                    return New-TcResult -Success $false `
                                        -ErrorMessage "IDE_LAUNCH_PENDING: the empty IDE (pid $ep) that an ended TcAuto session launched for '$normalizedSolutionPath' was taken by another TcAuto session at the same time ($($tk.Refusal)); nothing was attached or opened here and no second IDE was launched." `
                                        -ErrorCode 'IDE_LAUNCH_PENDING' -Hint (([string](Get-TcErrorHint -Code 'IDE_LAUNCH_PENDING')).Replace('<pid>', [string]$ep)) -Data $raceData
                                }
                                Add-TcLaunchedIde -ProcessId $ep
                                $null = Register-TcSessionLaunch -Solution $normalizedSolutionPath -ProgId ([string]$empty.Record.progId) -Dte $empty.Candidate.Object -ProcessId $ep -LaunchId ([string]$empty.Record.launchId) -Restored
                                $emptyReuse = @{ Candidate = $empty.Candidate; Record = $empty.Record; Previous = $tk.Previous }
                                $chosen = $empty.Candidate
                                $progIdSelectedBy = $reusePick.selectedBy
                                $progIdEvidence = $reusePick.evidence
                            }
                        }
                        elseif ([string]$empty.Result.error.code -in 'IDE_MODAL_DIALOG', 'MODAL_SCAN_INCOMPLETE') { return $empty.Result }
                        elseif ([string]$empty.Result.data.reason -eq 'solution-was-opened') {
                            $keepPending = $true; $notReusedReason = 'solution-was-opened'
                            Write-Verbose "Empty IDE pid $op not reused: $($empty.Result.error.message)"
                        }
                        else {
                            $notReusedReason = [string]$empty.Result.data.reason
                            Write-Verbose "Empty IDE pid $op of the ended session not reused ($($empty.Result.error.code) $($empty.Result.data.reason)); launching as before (#235)"
                        }
                    }
                    if (-not $keepPending) { $own = $null }
                }
            }
        }
        if ($null -ne $own) {
            $mismatch = $null
            if (-not [string]::IsNullOrWhiteSpace($ProgId) -and -not ([string]$own.progId -ieq $ProgId)) {
                $mismatch = [PSCustomObject]@{ requested = $ProgId; launched = [string]$own.progId }
            }
            # #152 M1: launched by another live TcAuto session -> blocks a second launch, never attached / owned
            $other = $own.otherSession
            $wait = if ($null -eq $mismatch -and $null -eq $other) { Wait-TcSessionLaunchedIde -Record $own } else { $null }
            if ($null -ne $wait -and $wait.state -eq 'ready') {
                $dte = $wait.entry['Object']
                $usedProgId = [string]$wait.entry['ProgId']
                if ([string]::IsNullOrWhiteSpace($usedProgId)) { $usedProgId = [string]$own.progId }
                $selectionReason = 'session-launched'
                $progIdSelectedBy = if (-not [string]::IsNullOrWhiteSpace($ProgId)) { 'explicit' } else { 'running-instance' }
                $chosen = [PSCustomObject]@{ pid = [int]$own.processId; progId = $usedProgId; solution = $wait.solution }
                Write-Verbose "Attached to IDE pid $($own.processId) launched by this session for '$normalizedSolutionPath' (#136)"
            }
            elseif ($null -ne $wait -and $wait.state -in 'other-solution', 'gone') {
                Clear-TcSessionLaunchedIde -Solution $normalizedSolutionPath   # no longer the IDE of this solution
            }
            else {
                # Still starting / blocked / not ours to attach: a CONFIRMED pid is kept (no DTE
                # calls), so Get-TcIdeModalDialog -ProcessId and Disconnect-TcIde -Quit -Kill can act
                # on it; nothing is launched.
                $ownPid = if ($null -ne $other) { 0 } else { [int]$own.processId }
                if ($ownPid -gt 0) {
                    $script:TcIdeProcessId = $ownPid
                    $script:TcIdeSelectedBy = 'launched'
                    try { $script:TcIdeStartTime = (Get-Process -Id $ownPid -ErrorAction Stop).StartTime } catch { $script:TcIdeStartTime = $null }
                }
                $probe = if ($null -ne $other) { 'other-session' } elseif ($null -ne $mismatch) { 'progid-mismatch' } else { $wait.state }
                $pendingData = [PSCustomObject]@{
                    ideProcessId      = $ownPid
                    ideStartTime      = $(if ($null -ne $own.processKey) { ($own.processKey -split '\|', 2)[1] } else { $null })
                    pidConfirmed      = ($ownPid -gt 0)
                    progId            = [string]$own.progId
                    progIdMismatch    = $mismatch
                    probe             = $probe
                    waitedSec         = $(if ($null -ne $wait) { $wait.waitedSec } else { 0 })
                    launchedBySession = ($null -eq $other)
                    ownedBySession    = ($ownPid -gt 0)
                    attached          = $false
                    launched          = $false
                    solution          = $normalizedSolutionPath
                    candidates        = @($candidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
                    connectSec        = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
                }
                # m2: a pid only guessed (restored pid-unconfirmed record) is reported apart, never as ideProcessId
                if ($null -ne $own.guessedRecord) { $pendingData | Add-Member -NotePropertyName 'guessedProcessId' -NotePropertyValue ([int]$own.guessedRecord.pid) }
                if ($null -ne $other) { $pendingData | Add-Member -NotePropertyName 'otherSession' -NotePropertyValue $other }
                if ($null -ne $notReusedReason) { $pendingData | Add-Member -NotePropertyName 'notReusedReason' -NotePropertyValue $notReusedReason }
                if ($probe -eq 'dialog') {
                    return New-TcModalDialogResult -Dialog $wait.dialog -Operation "Connect-TcIde -SolutionPath (IDE pid $ownPid launched by this session for this solution; no second IDE launched)" -Data $pendingData
                }
                if ($probe -eq 'scan-incomplete') {
                    $pendingData | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false
                    $pendingData | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue (ConvertTo-TcModalScanInfo -Scan $wait.dialog)
                }
                $why = switch ($probe) {
                    'progid-mismatch' { "it was launched as $($own.progId), not the requested -ProgId $ProgId; it is not attached" }
                    'pid-unconfirmed' { 'its process id is not confirmed (the ROT has no entry with that DTE object yet), so no IDE is attached' }
                    'other-session' {
                        if ($other.hostState -eq 'gone' -and $other.ownerState -in 'none', 'gone') { "it was launched by another TcAuto session that has ended (host pid $($other.hostPid) is gone); it is not attached and not owned here (Connect-TcIde -TakeOverOrphan can take it over)" }
                        elseif ($other.hostState -eq 'gone') { "it was launched by another TcAuto session whose bridge (host pid $($other.hostPid)) is gone but whose MCP server is still running or cannot be verified (owner pid $($other.ownerPid), ownerState $($other.ownerState)); it is not attached and not owned here" }
                        else { "it was launched by another TcAuto session that is still running or cannot be verified (host pid $($other.hostPid), hostState $($other.hostState)); it is not attached and not owned here" }
                    }
                    default { "its DTE did not answer within $($wait.waitedSec) s ($probe)" }
                }
                # N5: <pid> = the process the caller should look at (own pid, the other session's IDE, or the guessed pid)
                $hintPid = if ($ownPid -gt 0) { [string]$ownPid } elseif ($null -ne $other) { [string]$other.processId } elseif ($null -ne $own.guessedRecord) { [string]([int]$own.guessedRecord.pid) } else { '<data.ideProcessId>' }
                $hint = ([string](Get-TcErrorHint -Code 'IDE_LAUNCH_PENDING')).Replace('<pid>', $hintPid)
                # #196: an ended session's IDE can be taken over explicitly
                if ($null -ne $other -and $other.hostState -eq 'gone' -and $other.ownerState -in 'none', 'gone') { $hint = ([string]$script:TcHintFragments['IDE_LAUNCH_PENDING_ORPHAN']).Replace('<pid>', $hintPid) + $hint }
                if ($null -ne $script:TcLaunchRecordWarning) { $pendingData | Add-Member -NotePropertyName 'launchRecordWarning' -NotePropertyValue $script:TcLaunchRecordWarning -Force }
                return New-TcResult -Success $false `
                    -ErrorMessage "IDE_LAUNCH_PENDING: $(if ($null -ne $other) { 'another TcAuto session' } else { 'this session' }) launched an IDE$(if ($ownPid -gt 0) { " (pid $ownPid)" }) for '$normalizedSolutionPath' that may still be running, but $why. No second IDE was launched." `
                    -ErrorCode 'IDE_LAUNCH_PENDING' -Hint $hint -Data $pendingData
            }
        }
    }

    # --- #196: attach the orphan IDE that Resolve-TcOrphanTakeover accepted (owner written after the
    # attach, the modal check and the project scan) / #235: the reused empty IDE (owner already written) ---
    if ($null -ne $orphan) {
        $oc = $orphan.Candidate
        $chosen = $oc
        $dte = $oc.Object
        $usedProgId = $oc.progId
        if ([string]::IsNullOrWhiteSpace($usedProgId)) { $usedProgId = [string]$orphan.Record.progId }
        $selectionReason = 'orphan-takeover'
        $progIdSelectedBy = if (-not [string]::IsNullOrWhiteSpace($ProgId)) { 'explicit' } else { 'running-instance' }
        Write-Verbose "Taking over IDE pid $($oc.pid) for '$normalizedSolutionPath' from the ended TcAuto session (host pid $($orphan.Record.hostPid)) once the attach has passed (#196)"
    }
    elseif ($null -ne $emptyReuse) {
        $oc = $emptyReuse.Candidate
        $chosen = $oc
        $dte = $oc.Object
        $usedProgId = $oc.progId
        if ([string]::IsNullOrWhiteSpace($usedProgId)) { $usedProgId = [string]$emptyReuse.Record.progId }
        $selectionReason = 'empty-orphan-reuse'
        Write-Verbose "Reusing the empty IDE pid $($oc.pid) for '$normalizedSolutionPath' from the ended TcAuto session (host pid $($emptyReuse.Previous.hostPid)), owned by this session (#235)"
    }

    # --- #29: the IDE that has -SolutionPath open may be blocked (modal dialog / busy) ---
    # Its DTE answered RPC_E_CALL_REJECTED or an empty Version, so it never matched above.
    # Launching a second IDE for the same .sln (or, with -NoLaunch, answering IDE_NOT_FOUND) would
    # be wrong: identify it without COM (Find-TcBlockedSolutionIde) and report it instead.
    #  - strong evidence: module-state / session-record corroborated by a current fact (a title
    #    that starts with the solution name while no same-named .sln is known elsewhere, or a
    #    dialog path inside the folder) and not contradicted, or an uncontradicted dialog-path.
    #    The blocked instance is ATTACHED (module state points at it, ITcSysManager stays $null)
    #    so that Find-TcIdeModalDialog and Reset-TcSolution can act on it right away;
    #  - weak / contradicted / ambiguous evidence (title only, stale record, two strong IDEs):
    #    nothing is launched and nothing is attached - another agent's IDE must never become ours
    #    (a later Disconnect-TcIde -Quit would close it).
    if ($null -eq $chosen -and $null -ne $normalizedSolutionPath) {
        $busyPool = @($pool | Where-Object { $_.busy })
        $unreadablePool = @($unreadableCandidates)
        if (-not [string]::IsNullOrWhiteSpace($ProgId)) {
            # #280: as $pool - only that ProgID, no fall back to the others
            $unreadablePool = @($unreadablePool | Where-Object { $_.progId -and ($_.progId -ieq $ProgId) })
        }
        $busyPool = @($busyPool) + @($unreadablePool)
        if ($busyPool.Count -gt 0) {
            $blocked = @(Find-TcBlockedSolutionIde -Candidates $busyPool -SolutionPath $normalizedSolutionPath -PreviousProcessId $previousIdePid -PreviousStartTime $previousIdeStart -PreviousSolution $previousSolution -KnownSolutions @($readyCandidates | ForEach-Object { $_.normalizedSolution } | Where-Object { $_ }))
            # -LaunchIfBlocked: the caller knows the title-only match is someone else's IDE.
            if ($LaunchIfBlocked) { $blocked = @($blocked | Where-Object { $_.Strong }) }
            if ($blocked.Count -gt 0) {
                $hit = $blocked[0]
                $bc = $hit.Candidate
                # #42: the dialog scan of the blocked IDE may not have completed (unknown, not "no dialog")
                $hitScanIncomplete = Test-TcModalScanIncomplete $hit.Dialog
                $hitDialog = if ($hitScanIncomplete) { $null } else { $hit.Dialog }
                $blockedPid = [int]$bc.pid
                # Two IDEs with strong evidence for the same .sln: ambiguous, attach none.
                $strongCount = @($blocked | Where-Object { $_.Strong }).Count
                $attach = [bool]$hit.Strong -and $strongCount -eq 1
                # #281 C: the blocked IDE that would be attached on strong evidence must be one TcAuto
                # may work in (Test-TcIdeAttachAllowed); otherwise nothing is attached or launched:
                # IDE_ATTACH_CONSENT_REQUIRED with the #29 diagnostics (dialog, matchedBy, ...).
                if ($attach -and -not $TakeOverOrphan -and -not (Test-TcIdeAttachAllowed -ProcessId $blockedPid)) {
                    $diag = [PSCustomObject][ordered]@{
                        ideProcessId      = $blockedPid
                        rotDisplayName    = $bc.displayName
                        windowTitle       = $hit.WindowTitle
                        matchedBy         = $hit.MatchedBy
                        corroboratedBy    = $hit.CorroboratedBy
                        probe             = $(if ($bc.busy) { 'busy (RPC_E_CALL_REJECTED after 3 attempts)' } else { 'unreadable (DTE.Version empty)' })
                        launchedBySession = $false
                    }
                    # same dialog shape as the other #29 results (Add-TcModalDialogData); #42: an incomplete scan is reported as such
                    if ($null -ne $hitDialog) { $diag = Add-TcModalDialogData -Dialog $hitDialog -Data $diag }
                    else { $diag | Add-Member -NotePropertyName 'dialog' -NotePropertyValue $null }
                    if ($hitScanIncomplete) {
                        $diag | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false
                        $diag | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue (ConvertTo-TcModalScanInfo -Scan $hit.Dialog)
                    }
                    $consentExtra = [ordered]@{}
                    foreach ($prop in $diag.PSObject.Properties) { $consentExtra[$prop.Name] = $prop.Value }
                    return New-TcAttachConsentResult -Candidates @($bc) -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds `
                        -Reason 'solution-open-in-non-owned-ide' -Solution $normalizedSolutionPath -HintCode 'IDE_ATTACH_CONSENT_REQUIRED_SOLUTION' -Extra $consentExtra
                }
                if ($attach) {
                    $script:TcDte = $bc.Object
                    $script:TcProgId = $bc.progId
                    $script:TcIdeConnected = $true
                    $script:TcSysManager = $null
                    $script:TcLastModalDialog = $hitDialog
                    $script:TcSolutionPath = $normalizedSolutionPath
                    $script:TcIdeProcessId = $blockedPid
                    $script:TcIdeSelectedBy = if (Test-TcLaunchedIde -ProcessId $blockedPid) { 'launched' } else { 'solution-blocked' }
                    $script:TcIdeMainHwnd = 0
                    try { $p = Get-Process -Id $blockedPid -ErrorAction Stop; $script:TcIdeMainHwnd = [long]$p.MainWindowHandle; $script:TcIdeStartTime = $p.StartTime } catch { $script:TcIdeStartTime = $null }
                }

                $whyNot = if ($strongCount -gt 1) { "$strongCount IDEs match with strong evidence" } elseif ($null -ne $hit.Contradiction) { [string]$hit.Contradiction } else { "window title '$($hit.WindowTitle)' only: could also be a same-named solution in another folder" }
                $evidence = if ($attach) { "has the solution open, matched by $($hit.MatchedBy)" } else { "may have the solution open (matched by $($hit.MatchedBy), but $whyNot; not attached)" }
                $blockedData = [PSCustomObject]@{
                    progId            = $bc.progId
                    ideProcessId      = $blockedPid
                    rotDisplayName    = $bc.displayName
                    windowTitle       = $hit.WindowTitle
                    matchedBy         = $hit.MatchedBy
                    probe             = $(if ($bc.busy) { 'busy (RPC_E_CALL_REJECTED after 3 attempts)' } else { 'unreadable (DTE.Version empty)' })
                    attached          = $attach
                    notAttachedReason = $(if ($attach) { $null } else { $whyNot })
                    corroboratedBy    = $hit.CorroboratedBy
                    launchedBySession = (Test-TcLaunchedIde -ProcessId $blockedPid)
                    ownedBySession    = ($attach -and $script:TcIdeSelectedBy -eq 'launched')
                    launched          = $false
                    solution          = $normalizedSolutionPath
                    blockedCandidates = @($blocked | ForEach-Object { [PSCustomObject]@{ pid = $_.Candidate.pid; progId = $_.Candidate.progId; windowTitle = $_.WindowTitle; matchedBy = $_.MatchedBy; strong = [bool]$_.Strong; contradiction = $_.Contradiction; corroboratedBy = $_.CorroboratedBy; dialogTitle = $(if ($null -ne $_.Dialog -and -not (Test-TcModalScanIncomplete $_.Dialog)) { $_.Dialog.Title } else { $null }); dialogScanComplete = (-not (Test-TcModalScanIncomplete $_.Dialog)) } })
                    candidates        = @($candidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
                    connectSec        = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
                }
                if (-not $attach) {
                    $weakText = if ($null -ne $hitDialog) { "shows the modal dialog '$($hitDialog.Title)'" }
                    elseif ($hitScanIncomplete) { 'rejects every DTE call (RPC_E_CALL_REJECTED) and the modal-dialog scan did not complete (unknown whether a dialog is up)' }
                    else { 'rejects every DTE call (RPC_E_CALL_REJECTED) and no modal dialog was found' }
                    # #127 F2: same dialog shape as the strong path (New-TcModalDialogResult)
                    if ($null -ne $hitDialog) { $blockedData = Add-TcModalDialogData -Dialog $hitDialog -Data $blockedData }
                    else { $blockedData | Add-Member -NotePropertyName 'dialog' -NotePropertyValue $null }
                    if ($hitScanIncomplete) {
                        $blockedData | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false
                        $blockedData | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue (ConvertTo-TcModalScanInfo -Scan $hit.Dialog)
                    }
                    $weakCode = if ($null -ne $hitDialog) { 'IDE_MODAL_DIALOG' } elseif ($hitScanIncomplete) { 'MODAL_SCAN_INCOMPLETE' } else { 'IDE_BUSY' }
                    $weakHint = Get-TcErrorHint -Code $(if ($blockedData.launchedBySession) { 'IDE_BLOCKED_OWN' } else { 'IDE_BLOCKED_SAME_NAME' })
                    if ($hitScanIncomplete) { $weakHint = ([string]$script:TcHintFragments['IDE_BLOCKED_SCAN_INCOMPLETE']).Replace('<pid>', [string]$blockedPid) + $weakHint }
                    return New-TcResult -Success $false `
                        -ErrorMessage "IDE_BLOCKED_SAME_NAME (weak / ambiguous evidence): the IDE pid $blockedPid $evidence and $weakText. No second IDE was launched and nothing was attached." `
                        -ErrorCode $weakCode -Hint $weakHint -Data $blockedData
                }
                # attached: a dialog -> IDE_MODAL_DIALOG, an incomplete scan -> MODAL_SCAN_INCOMPLETE (#42)
                if ($null -ne $hit.Dialog) {
                    return New-TcModalDialogResult -Dialog $hit.Dialog -Operation "Connect-TcIde -SolutionPath (IDE pid $blockedPid $evidence; no second IDE launched)" -Data $blockedData
                }
                return New-TcResult -Success $false `
                    -ErrorMessage "IDE_BUSY: the IDE pid $blockedPid $evidence, but it rejects every DTE call (RPC_E_CALL_REJECTED 0x80010001 after 3 attempts) and no modal dialog was found. No second IDE was launched." `
                    -ErrorCode 'IDE_BUSY' -Hint (Get-TcErrorHint -Code 'IDE_BUSY') -Data $blockedData
            }
        }
    }

    # --- Fallback: try GetActiveObject for specific ProgIDs (if ROT enumeration returned nothing) ---
    if ($null -eq $dte -and $rotEntries.Count -eq 0) {
        foreach ($candidateProgId in $progIds) {
            $candidateObj = Get-ComObject -ProgId $candidateProgId
            if ($null -ne $candidateObj) {
                if (-not $TakeOverOrphan) {
                    # #281: the same gate as the ROT selection above, with and without -SolutionPath.
                    # The pid comes from the DTE main window only (no setter; a start-time guess is
                    # never used), before this IDE is bound or changed (no COM setter, no state file).
                    $gaoInfo = Get-TcIdeProcessId -Dte $candidateObj -ProgId $candidateProgId
                    $gaoPid = 0
                    if ($null -ne $gaoInfo -and [string]$gaoInfo.Source -in 'main-window', 'known-pid') { try { $gaoPid = [int]$gaoInfo.ProcessId } catch { $gaoPid = 0 } }
                    if (-not (Test-TcIdeAttachAllowed -ProcessId $gaoPid)) {
                        $gaoSol = $null
                        try { $gaoSol = [string](Invoke-TcComRetry -MaxRetries 1 -OperationName 'Solution.FullName (consent candidate)' -ScriptBlock { $s = $candidateObj.Solution; if ($null -ne $s) { [string]$s.FullName } else { '' } }) } catch { $gaoSol = $null }
                        $candidateObj = $null
                        if ($null -eq $normalizedSolutionPath) {
                            return New-TcAttachConsentResult -Candidates @([PSCustomObject]@{ pid = $gaoPid; progId = $candidateProgId; solution = $gaoSol; busy = $false }) -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds
                        }
                        # #281 C: -SolutionPath open in this non-owned IDE -> ask; another / no / unreadable
                        # solution -> this IDE is not used (it belongs to whoever opened it): launch / -NoLaunch below
                        $gaoNorm = $null
                        if (-not [string]::IsNullOrWhiteSpace($gaoSol)) { $gaoNorm = try { Get-TcLongPath $gaoSol } catch { $gaoSol } }
                        if ($null -ne $gaoNorm -and [string]::Equals([string]$gaoNorm, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase)) {
                            return New-TcAttachConsentResult -Candidates @([PSCustomObject]@{ pid = $gaoPid; progId = $candidateProgId; solution = $gaoSol; busy = $false }) -ProgId $ProgId -ConnectSec $swTotal.Elapsed.TotalSeconds `
                                -Reason 'solution-open-in-non-owned-ide' -Solution $normalizedSolutionPath -HintCode 'IDE_ATTACH_CONSENT_REQUIRED_SOLUTION'
                        }
                        Write-Verbose "Fallback: IDE via GetActiveObject ($candidateProgId, pid $gaoPid) not launched by TcAuto and without '$normalizedSolutionPath' open: not used"
                        continue
                    }
                }
                $dte = $candidateObj
                $usedProgId = $candidateProgId
                $selectionReason = 'get-active-object'
                $progIdSelectedBy = if (-not [string]::IsNullOrWhiteSpace($ProgId)) { 'explicit' } else { 'running-instance' }
                Write-Verbose "Fallback: found IDE via GetActiveObject ($candidateProgId)"
                break
            }
        }
    }

    # --- Strategy 4: Launch new instance if not found ---
    if ($null -eq $dte) {
        if ($NoLaunch) {
            # #280: with -ProgId, instances of other ProgIDs are not used (data.candidates lists them)
            $nfMessage = if ([string]::IsNullOrWhiteSpace($ProgId)) { 'No running TwinCAT IDE instance found.' } else { "No running TwinCAT IDE instance with ProgID '$ProgId' found (instances of other ProgIDs are not used)." }
            return New-TcResult -Success $false -ErrorMessage $nfMessage -ErrorCode 'IDE_NOT_FOUND' `
                -Data ([PSCustomObject]@{ requestedProgId = $(if ([string]::IsNullOrWhiteSpace($ProgId)) { $null } else { $ProgId }); candidates = @($candidates | Select-Object progId, solution, pid) })
        }

        # #72: -ProgId, else the IDE of the TwinCAT build the solution's .tsproj was saved with
        # (TcVersion), else the only registered IDE; otherwise nothing is launched (never the
        # first registered ProgID: that opened 4026 solutions in the 4024 XAE).
        $pick = Resolve-TcLaunchProgId -ProgId $ProgId -SolutionPath $normalizedSolutionPath
        $progIdEvidence = $pick.evidence
        if ($null -ne $pick.errorCode) {
            $pickData = [PSCustomObject]@{
                registeredProgIds = @($pick.registered)
                solutionVersion   = $pick.evidence
                candidates        = @($candidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
                # #229: set when only the Remote Manager folder of the project version is missing
                remoteManagerInstall = $pick.remoteManagerInstall
            }
            return New-TcResult -Success $false -ErrorMessage $pick.errorMessage -ErrorCode $pick.errorCode `
                -Hint (Get-TcLaunchHint -Pick $pick -Hint (Get-TcErrorHint -Code $pick.errorCode)) -Data $pickData
        }
        $launchProgId = $pick.progId
        $progIdSelectedBy = $pick.selectedBy

        # Launch. Right after CreateInstance the DTE is not usable yet: touching
        # MainWindow.Visible at that point fails with "property 'Visible' cannot be
        # found" and leaves an orphan IDE. Poll until Version + Solution are readable
        # (500 ms, max 60 s), then set UserControl so the IDE stays visible and does
        # not close when the COM reference is released.
        # #340: the IDE reads MonitoringStringLength when it starts: raise it before the launch when no other IDE runs
        # (Invoke-TcMonitoringOptPatch; never throws on purpose, a failure only means "not adjusted")
        try { $monitoringOpt = Invoke-TcMonitoringOptPatch }
        catch { $monitoringOpt = [PSCustomObject]@{ adjusted = $false; value = $null; previousValue = $null; effectiveLength = $null; optionsFile = $null; originalSha256 = $null; patchedSha256 = $null; backupFile = $null; reason = "error: $($_.Exception.Message)" } }
        $undoMonitoringOpt = {
            # the launch failed: put the original options file back now (nothing else is waiting for it)
            if (-not $monitoringOpt.adjusted) { return '' }
            $u = Restore-TcMonitoringOpt
            if ($null -ne $u -and $u.restored) { return ' The MonitoringStringLength change was undone (options file SHA256 matches the original).' }
            " MonitoringStringLength restore FAILED: $(if ($null -ne $u) { $u.error } else { 'no record' })."
        }
        $swLaunch = [System.Diagnostics.Stopwatch]::StartNew()
        $launchTime = [DateTime]::Now
        try {
            Write-Verbose "Launching IDE via ProgID $launchProgId"
            $dte = New-TcIdeInstance -ProgId $launchProgId
        }
        catch {
            $launchErr = $_.Exception.Message
            $undoNote = & $undoMonitoringOpt
            return New-TcResult -Success $false -ErrorMessage "Failed to launch TwinCAT IDE ($launchProgId): $launchErr$undoNote" `
                -ErrorCode 'IDE_LAUNCH_FAILED' -Hint (Get-TcErrorHint -Code 'IDE_LAUNCH_FAILED')
        }

        $launchTimeoutSec = 60
        $launchDeadline = [DateTime]::Now.AddSeconds($launchTimeoutSec)
        $launchReady = $false
        $lastLaunchError = ''
        while ([DateTime]::Now -lt $launchDeadline) {
            try {
                $launchReady = [bool](Invoke-TcComRetry -MaxRetries 1 -OperationName 'IDE launch poll' -ScriptBlock {
                    $v = [string]$dte.Version
                    (-not [string]::IsNullOrWhiteSpace($v)) -and ($null -ne $dte.Solution)
                })
            }
            catch {
                # busy, "property not found", RPC not ready ... all mean "not yet"
                $launchReady = $false
                $lastLaunchError = $_.Exception.Message
            }
            if ($launchReady) { break }
            Start-Sleep -Milliseconds 500
        }

        if (-not $launchReady) {
            $killed = @(Stop-TcLaunchedIde -Dte $dte -ProgId $launchProgId -StartedAfter $launchTime)
            $dte = $null
            $killedNote = if ($killed.Count -gt 0) { " Orphan process(es) stopped: $($killed -join ', ')." } else { '' }
            $undoNote = & $undoMonitoringOpt
            return New-TcResult -Success $false `
                -ErrorMessage "TwinCAT IDE ($launchProgId) was launched but DTE did not become ready within $launchTimeoutSec s (last error: $lastLaunchError).$killedNote$undoNote" `
                -ErrorCode 'IDE_LAUNCH_FAILED' -Hint (Get-TcErrorHint -Code 'IDE_LAUNCH_FAILED')
        }

        $launchSec = [math]::Round($swLaunch.Elapsed.TotalSeconds, 1)
        # -Hidden: UserControl stays false, so the main window is never shown and never takes the foreground (an IDE started through
        # COM has no visible main window; UserControl = true makes it visible and it cannot be hidden again:
        # https://learn.microsoft.com/en-us/dotnet/api/envdte._dte.usercontrol). The cost: an IDE that is not under user control
        # shuts down when its last automation client lets go (same page), i.e. when this process ends (ReloadRuntime, a bridge
        # restart, the MCP client closing) - unsaved changes are lost and it cannot be taken over as an orphan later.
        if ($Hidden) { $launchedHidden = $true }
        else {
            try { $dte.UserControl = $true } catch { Write-Verbose "DTE.UserControl could not be set ($($_.Exception.Message))" }
        }
        try { $dte.SuppressUI = $false } catch { }
        $usedProgId = $launchProgId
        $selectionReason = 'launched'
        # #147 M2: the pid of the launched IDE comes from the ROT entry whose object IS this DTE
        # (moniker '!<ProgId>:<pid>'), polled briefly; Get-TcIdeProcessId below may confirm it via
        # the DTE's own main window instead. A pid only guessed from the start time is never owned.
        $rotDeadline = [DateTime]::Now.AddSeconds($script:TcLaunchRotWaitSec)
        while ($true) {
            $rotHit = Find-TcRotEntryForDte -Dte $dte
            if ($null -ne $rotHit -and [int]$rotHit['ProcessId'] -gt 0) {
                $chosen = [PSCustomObject]@{ pid = [int]$rotHit['ProcessId']; progId = $launchProgId; solution = '' }
                break
            }
            if ([DateTime]::Now -ge $rotDeadline) { break }
            Start-Sleep -Milliseconds 500
        }
    }

    if ([string]::IsNullOrWhiteSpace($usedProgId)) {
        $usedProgId = try { [string]$dte.RegistryRoot } catch { 'DTE' }
    }

    # Store in module scope
    $script:TcDte = $dte
    $script:TcProgId = $usedProgId
    $script:TcIdeConnected = $true
    $script:TcLastModalDialog = $null
    # Who chose this instance; Disconnect-TcIde -Quit -Kill only kills an IDE this session launched.
    $script:TcIdeSelectedBy = $selectionReason

    # IDE process id + main window handle (for Find-TcIdeModalDialog / the COM watchdog)
    $knownPid = 0
    if ($null -ne $chosen -and $null -ne $chosen.pid) { try { $knownPid = [int]$chosen.pid } catch { $knownPid = 0 } }
    $ideInfo = Get-TcIdeProcessId -Dte $dte -ProgId $usedProgId -KnownPid $knownPid -StartedAfter $launchTime
    $script:TcIdeProcessId = if ($ideInfo.ProcessId -gt 0) { [int]$ideInfo.ProcessId } else { $null }
    $script:TcIdeMainHwnd = [long]$ideInfo.MainHwnd
    $ideProcessId = if ($null -ne $script:TcIdeProcessId) { $script:TcIdeProcessId } else { 0 }
    # 'rot-identity' (ROT entry of this very DTE), 'main-window' (DTE.MainWindow.HWnd), 'known-pid',
    # 'start-time' (a guess: the youngest IDE process started since the launch)
    $pidSource = if ($selectionReason -eq 'launched' -and $null -ne $chosen -and $ideInfo.Source -eq 'known-pid') { 'rot-identity' } else { [string]$ideInfo.Source }
    if ($selectionReason -eq 'launched') {
        $launchId = [guid]::NewGuid().ToString('N')
        # #340: the raised MonitoringStringLength now belongs to this IDE process (restored once it no longer runs);
        # with a guessed pid the record names that pid, without any pid it waits for this TcAuto process to end
        if ($null -ne $monitoringOpt -and $monitoringOpt.adjusted -and $ideProcessId -gt 0) {
            try { Set-TcMonitoringOptIde -ProcessId $ideProcessId -StartTime $(try { (Get-Process -Id $ideProcessId -ErrorAction Stop).StartTime } catch { $null }) }
            catch { Write-Warning "Connect-TcIde: the MonitoringStringLength record could not be bound to IDE pid $ideProcessId ($($_.Exception.Message))" }
        }
        if ($ideProcessId -gt 0 -and $pidSource -in 'rot-identity', 'main-window') {
            Add-TcLaunchedIde -ProcessId $ideProcessId
            # #136: remembered with the solution it was launched for (Find-TcSessionLaunchedIde)
            if ($null -ne $normalizedSolutionPath) { $null = Register-TcSessionLaunch -Solution $normalizedSolutionPath -ProgId $usedProgId -Dte $dte -ProcessId $ideProcessId -LaunchTime $launchTime -LaunchId $launchId }
            # #73 / #149: persisted, so a restarted bridge / ReloadModule still owns it
            $null = Save-TcLaunchRecord -LaunchId $launchId -ProcessId $ideProcessId -PidSource $pidSource -ProgId $usedProgId -Solution $normalizedSolutionPath -LaunchTime $launchTime
        }
        else {
            # #147 M2: the pid could only be guessed (or not found at all): it might be the user's
            # IDE that came up at the same time. Nothing is owned or attached; the DTE object is kept
            # in the launch record so a retry recognises the IDE once the ROT lists it.
            if ($null -ne $normalizedSolutionPath) {
                $null = Register-TcSessionLaunch -Solution $normalizedSolutionPath -ProgId $usedProgId -Dte $dte -ProcessId 0 -LaunchTime $launchTime -LaunchId $launchId
                # #149: persisted as 'pid-unconfirmed' (guessed pid): after a bridge restart it only
                # keeps a second IDE from being launched for this .sln, it never makes an IDE owned
                $null = Save-TcLaunchRecord -LaunchId $launchId -ProcessId $ideProcessId -PidSource 'pid-unconfirmed' -ProgId $usedProgId -Solution $normalizedSolutionPath -LaunchTime $launchTime
            }
            $script:TcDte = $null; $script:TcIdeConnected = $false; $script:TcIdeSelectedBy = $null
            $script:TcIdeProcessId = $null; $script:TcIdeMainHwnd = 0; $script:TcIdeStartTime = $null
            return New-TcResult -Success $false `
                -ErrorMessage "IDE_LAUNCH_PENDING: an IDE ($usedProgId) was launched, but its process id could not be confirmed (no ROT entry with this DTE object, no main window; pid source '$pidSource'). Nothing was attached and the IDE is not treated as owned by this session." `
                -ErrorCode 'IDE_LAUNCH_PENDING' -Hint (([string](Get-TcErrorHint -Code 'IDE_LAUNCH_PENDING')).Replace('<pid>', '<data.ideProcessId>')) `
                -Data ([PSCustomObject]@{
                    ideProcessId      = 0
                    guessedProcessId  = $ideProcessId
                    pidConfirmed      = $false
                    pidSource         = $pidSource
                    progId            = $usedProgId
                    progIdSelectedBy  = $progIdSelectedBy
                    probe             = 'pid-unconfirmed'
                    launchedBySession = $true
                    ownedBySession    = $false
                    attached          = $false
                    launched          = $true
                    solution          = $normalizedSolutionPath
                    connectSec        = [math]::Round($swTotal.Elapsed.TotalSeconds, 1)
                    launchRecordWarning = $script:TcLaunchRecordWarning
                })
        }
    }
    if ($ideProcessId -gt 0 -and (Test-TcLaunchedIde -ProcessId $ideProcessId)) { $script:TcIdeSelectedBy = 'launched' }
    # Start time of that process: Disconnect-TcIde -Kill compares it so a recycled pid is never killed.
    $script:TcIdeStartTime = $null
    if ($ideProcessId -gt 0) { try { $script:TcIdeStartTime = (Get-Process -Id $ideProcessId -ErrorAction Stop).StartTime } catch { $script:TcIdeStartTime = $null } }
    Write-Verbose "IDE process id $ideProcessId, main HWND $($ideInfo.MainHwnd)"

    $candidateSummary = @($candidates | ForEach-Object { [PSCustomObject]@{ progId = $_.progId; solution = $_.solution; pid = $_.pid } })
    # PR #209 review M2: data of every failed -TakeOverOrphan exit after the attach (the attach is
    # released there: nothing attached / taken over), with the same reloadPromptAttempts /
    # resetRequired / stateWarning fields as the exits in Resolve-TcOrphanTakeover; $null without
    # -TakeOverOrphan (those exits keep their data). -Data: extra fields to start from.
    $orphanFailData = {
        param([object]$Data)
        if ($null -eq $orphan) {
            if ($null -ne $emptyReuse) {
                # #235 / PR #268 review N1: the reused empty IDE is owned by this session already
                # (owner written before the attach): it stays attached like an IDE this call launched
                if ($null -eq $Data) { $Data = [PSCustomObject]@{} }
                $Data | Add-Member -NotePropertyName 'reusedEmptyOrphan' -NotePropertyValue $true -Force
                $Data | Add-Member -NotePropertyName 'ownedBySession' -NotePropertyValue $true -Force
                $Data | Add-Member -NotePropertyName 'ideProcessId' -NotePropertyValue ([int]$emptyReuse.Candidate.pid) -Force
                $Data | Add-Member -NotePropertyName 'previousOwner' -NotePropertyValue $emptyReuse.Previous -Force
            }
            return $Data
        }
        if ($null -eq $Data) { $Data = [PSCustomObject]@{} }
        foreach ($kv in @(@('takenOver', $false), @('attached', $false), @('ownedBySession', $false), @('ideProcessId', [int]$orphan.Candidate.pid), @('launchId', [string]$orphan.Record.launchId), @('otherSession', $orphan.OtherSession))) {
            $Data | Add-Member -NotePropertyName $kv[0] -NotePropertyValue $kv[1] -Force
        }
        Add-TcOrphanResetData -Data $Data -Prompts @($orphan.ReloadPrompts) -SolutionPath $normalizedSolutionPath -StateWarning ([string]$orphan.ResetRequiredWarning)
    }

    # A modal dialog (Assertion Failed, VS account settings, fatal error ...) blocks every
    # DTE call forever (no RPC_E_CALL_REJECTED), so check before Solution.Open / project scan.
    $dialog = Find-TcIdeModalDialogColdRetry   # #230: one longer retry when the first scan timed out
    $modalScanRetried = [bool]$script:TcLastModalScanRetried
    if ($null -ne $dialog) {
        $dlgData = [PSCustomObject]@{ progId = $usedProgId; progIdSelectedBy = $progIdSelectedBy; selectedBy = $selectionReason; ownedBySession = ($script:TcIdeSelectedBy -eq 'launched'); ideProcessId = $ideProcessId; candidates = $candidateSummary; launchRecordWarning = $script:TcLaunchRecordWarning; takenOver = $false; previousOwner = $null }
        if ($null -ne $orphan) {
            # #196 review: nothing stays attached. PR #209 review M2: so the hint must not send the caller
            # to Reset-TcSolution (IDE_MODAL_DIALOG_RELOAD -> NOT_CONNECTED, the #201 dead end)
            Reset-TcOrphanTakeoverAttach
            return New-TcModalDialogResult -Dialog $dialog -Operation "Connect-TcIde -TakeOverOrphan (IDE pid $ideProcessId; dialog after the attach, attach released, not taken over)" `
                -HintCode 'IDE_MODAL_DIALOG_ORPHAN' -Data (& $orphanFailData $dlgData)
        }
        if ($null -ne $emptyReuse) { $dlgData = & $orphanFailData $dlgData }   # #235: owned, stays attached
        return New-TcModalDialogResult -Dialog $dialog -Operation 'Connect-TcIde (Solution.Open / project scan)' -Data $dlgData
    }

    # Automation Interface silent mode: ITcAutomationSettings.SilentMode = true makes XAE answer
    # its own message boxes with the default button instead of blocking. Verified 2026-10-19 on
    # TwinCAT 3.1.4024 (32-bit XAE): with SilentMode the "Application 'Port_851' does not exist on
    # device ... create it and proceed with download?" prompt of Login(1) is answered Yes and the
    # program is downloaded to an empty runtime; without it Login blocks forever.
    # Done after the pid is known (COM watchdog / crash detection) and the modal check passed.
    # The original value is kept so Disconnect-TcIde (without -Quit) can restore it.
    # #233: kept per IDE process in memory AND in silent-originals.json (TcSilentOriginalStore.ps1),
    # so a later PowerShell process (new tool call, restarted MCP bridge) restores the real original.
    # Without a record a SilentMode that reads TRUE is not taken for the original: it may be the true
    # an earlier TcAuto process set and never restored. It is reported as unknown
    # (data.silentModeOriginalUnknown) and Disconnect-TcIde restores false, the value a newly started
    # IDE has (InfoSys does not state a default; measured 2026-11-13 on freshly started IDEs, XAE
    # 4026: TcXaeShell.DTE.15.0 (32-bit, 4024 project), VisualStudio.DTE.17.0 and TcXaeShell.DTE.17.0
    # (64-bit) all read false). Restoring false is the safe
    # side: XAE then shows its prompts to the user instead of answering them with the default button.
    # An original whose getter fails is handled the same way (PR #266 review 1): this call sets true.
    $silentMode = $false
    $script:TcSilentModeOriginal = $null
    $script:TcSilentOriginalUnknown = $false
    $silentOriginalReport = $null; $silentOriginalSource = $null; $silentOriginalUnknown = $false
    $script:TcSilentOriginalWarning = $null
    try {
        $settings = Invoke-TcComRetry -OperationName 'GetObject TcAutomationSettings' -ScriptBlock { Write-Output -NoEnumerate $dte.GetObject('TcAutomationSettings') }
        if ($null -ne $settings) {
            # The original is read once per IDE process: on a later connect the IDE already shows
            # the SilentMode = true we set, so the remembered value is used instead.
            $procKey = if ($ideProcessId -gt 0) { Get-TcIdeProcessKey -ProcessId $ideProcessId } else { $null }
            if ($null -eq $procKey) {
                # no pid / start time: the original is kept for this connection only (not persisted)
                $script:TcSilentOriginalWarning = "SilentMode original kept in memory only: the IDE process $(if ($ideProcessId -gt 0) { "pid $ideProcessId has no readable start time" } else { 'id is unknown' }); a later process cannot restore it"
                Write-Verbose $script:TcSilentOriginalWarning
            }
            $inMemory = ($null -ne $procKey -and $null -ne $script:TcSilentOriginals -and $script:TcSilentOriginals.ContainsKey($procKey))
            $silentOriginal = if ($null -ne $procKey) { Get-TcIdeSilentOriginal -ProcessId $ideProcessId } else { $null }
            $recordToWrite = $null   # what this call stores before it sets true (written below)
            if ($silentOriginal -is [string]) {
                # 'assumed-false': an earlier connect found true without a record. 'unknown' (written
                # before PR #266 review item 1): its getter failed. Both: still unknown, restored to false.
                $silentOriginalSource = if ($silentOriginal -eq 'assumed-false') { 'unknown-was-true' } else { 'unreadable' }
                $silentOriginal = $false; $silentOriginalUnknown = $true
                if ($silentOriginalSource -eq 'unreadable') { $recordToWrite = 'assumed-false' }
            }
            elseif ($null -ne $silentOriginal) {
                $silentOriginalSource = if ($inMemory) { 'memory' } else { 'state-file' }
                $silentOriginalReport = [bool]$silentOriginal
            }
            else {
                $current = $null
                try { $raw = Invoke-TcComRetry -OperationName 'SilentMode read (original)' -ScriptBlock { Read-TcComValue -Object $settings -Name 'SilentMode' }; if ($null -ne $raw) { $current = [bool]$raw } }
                catch { $current = $null; Write-Verbose "SilentMode original value unreadable ($($_.Exception.Message))" }
                if ($null -eq $current -or $current) {
                    # PR #266 review 1: unreadable, or true without a record: unknown. This call sets
                    # true below, so leaving it unrestored would keep the IDE in SilentMode for good:
                    # restored to false (see above), in every later process too.
                    $silentOriginal = $false; $silentOriginalUnknown = $true
                    $silentOriginalSource = if ($null -eq $current) { 'unreadable' } else { 'unknown-was-true' }
                    $recordToWrite = 'assumed-false'
                }
                else {
                    $silentOriginal = $false; $silentOriginalSource = 'read'; $silentOriginalReport = $false
                    $recordToWrite = $false
                }
            }
            # Stored BEFORE the setter: a process that ends right after setting true still leaves the record.
            $wroteRecord = $false
            if ($null -ne $recordToWrite -and $null -ne $procKey) { $null = Set-TcIdeSilentOriginal -ProcessId $ideProcessId -Value $recordToWrite; $wroteRecord = $true }
            try { Invoke-TcComRetry -OperationName 'SilentMode' -ScriptBlock { $settings.SilentMode = $true } | Out-Null }
            catch {
                # nothing was changed in the IDE: nothing to restore, no record of this call kept
                if ($wroteRecord) { $null = Set-TcIdeSilentOriginal -ProcessId $ideProcessId -Value $null }
                $silentOriginal = $null; $silentOriginalReport = $null; $silentOriginalUnknown = $false
                throw
            }
            $script:TcSilentModeOriginal = $silentOriginal
            $script:TcSilentOriginalUnknown = $silentOriginalUnknown
            $script:TcAutomationSettings = $settings
            $silentMode = [bool](Invoke-TcComRetry -OperationName 'SilentMode read' -ScriptBlock { Read-TcComValue -Object $settings -Name 'SilentMode' })
        }
    }
    catch {
        Write-Verbose "TcAutomationSettings.SilentMode could not be enabled ($($_.Exception.Message))"
    }
    $script:TcSilentMode = $silentMode

    # --- Auto-open solution if -SolutionPath specified and not already open ---
    $openedByThisCall = $false
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
        # A busy IDE must not read as "no solution open": Solution.Open would then reload the open one without its unsaved changes
        # (the same for a FullName without a value: with no solution open it is '', never $null, measured 2027-01-01 on VS2022)
        $currentSln = $null
        try {
            for ($slnTry = 1; $slnTry -le 3; $slnTry++) {
                $currentSln = Read-TcComValueRetry -Object (Read-TcComValueRetry -Object $dte -Name 'Solution') -Name 'FullName'
                if ($null -ne $currentSln) { break }
                if ($slnTry -lt 3) { Start-Sleep -Milliseconds ([int][math]::Max(1, 300 * (Get-TcTimeScale -Value $script:TcContextRereadTimeScale))) }
            }
            if ($null -eq $currentSln) { throw 'Solution.FullName could not be read (no value in 3 reads): whether a solution is open, perhaps with unsaved changes, is unknown' }
        }
        catch {
            if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
            return New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'PROJECT_OPEN_FAILED' -MessagePrefix 'The open solution could not be read; nothing was opened' -Data (& $orphanFailData $null)
        }
        $currentNormalized = if ([string]::IsNullOrWhiteSpace($currentSln)) { '' } else { try { Get-TcLongPath $currentSln } catch { $currentSln } }
        if (-not [string]::Equals($currentNormalized, $normalizedSolutionPath, [StringComparison]::OrdinalIgnoreCase)) {
            try {
                Write-Verbose "Opening solution: $SolutionPath"
                Invoke-TcComRetry -OperationName 'Solution.Open' -ScriptBlock { $dte.Solution.Open($normalizedSolutionPath) } | Out-Null
                $openedByThisCall = $true
            }
            catch {
                if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
                return New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'PROJECT_OPEN_FAILED' -MessagePrefix 'Failed to open solution' -Data (& $orphanFailData $null)
            }

            # Poll until the solution is open and has projects (max 60 s, 500 ms interval).
            # The DTE frequently answers RPC_E_CALL_REJECTED while a large solution is
            # loading, so each poll iteration is a single attempt: a busy answer just
            # means "not ready yet" and the loop continues; only the overall deadline
            # ends the wait. Any other COM error aborts immediately.
            $openTimeoutSec = 60
            $openDeadline = [DateTime]::Now.AddSeconds($openTimeoutSec)
            $solutionReady = $false
            $busyPolls = 0
            while ([DateTime]::Now -lt $openDeadline) {
                try {
                    $solutionReady = [bool](Invoke-TcComRetry -MaxRetries 1 -OperationName 'Solution load poll' -ScriptBlock {
                        [bool]($dte.Solution.IsOpen -and $dte.Solution.Projects.Count -gt 0)
                    })
                }
                catch {
                    $mappedPoll = ConvertTo-TcAdsErrorCode -InputObject $_
                    if ($null -ne $mappedPoll -and $mappedPoll.Code -eq 'IDE_BUSY') {
                        $busyPolls++
                        Write-Verbose "Solution load poll: IDE busy ($busyPolls), still waiting..."
                        $solutionReady = $false
                    }
                    else {
                        if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
                        return New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'PROJECT_OPEN_FAILED' -MessagePrefix 'Solution did not become ready' -Data (& $orphanFailData $null)
                    }
                }
                if ($solutionReady) { break }
                Start-Sleep -Milliseconds 500
            }

            if (-not $solutionReady) {
                if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
                return New-TcResult -Success $false `
                    -ErrorMessage "Solution '$SolutionPath' did not finish loading within $openTimeoutSec s (Solution.IsOpen / Projects.Count never became ready; IDE busy on $busyPolls poll(s))." `
                    -ErrorCode 'PROJECT_OPEN_TIMEOUT' `
                    -Hint (Get-TcErrorHint -Code 'PROJECT_OPEN_TIMEOUT') -Data (& $orphanFailData $null)
            }
            # The IDE has this solution open from now on: record it right away (#29), so a later
            # Connect-TcIde recognises it even if the steps below fail or a dialog comes up.
            if ($ideProcessId -gt 0) { Save-TcIdeSolutionRecord -ProcessId $ideProcessId -Solution $normalizedSolutionPath }
        }
    }

    # Try to obtain ITcSysManager (force refresh after potential solution open).
    # Right after Solution.Open the project objects can still be $null for a few
    # seconds, so retry up to 10 x 1 s whenever a solution with projects is loaded.
    $script:TcSysManager = $null
    $sysManagerAvailable = $false
    $hasProjects = $false
    try { $hasProjects = [bool]($dte.Solution.Projects.Count -gt 0) } catch { $hasProjects = $false }
    $smAttempts = if ($hasProjects -or -not [string]::IsNullOrWhiteSpace($SolutionPath)) { 10 } else { 1 }
    # #241: pause from $script:TcSysManagerRetryMs (1000 = 1 s, clamped to 0..1000 so it never waits longer; only unit tests lower it)
    $smRetryMs = 1000
    if ($null -ne $script:TcSysManagerRetryMs) { try { $smRetryMs = [Math]::Min(1000, [Math]::Max(0, [int]$script:TcSysManagerRetryMs)) } catch { $smRetryMs = 1000 } }
    for ($smTry = 1; $smTry -le $smAttempts; $smTry++) {
        $smProbe = $null
        try { $smProbe = Get-TcSysManager -Refresh }
        catch {
            if ($_.Exception.Message -match 'IDE_CRASHED') {
                if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
                return New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'IDE_CRASHED' -MessagePrefix 'Connect-TcIde (ITcSysManager scan)' -Data (& $orphanFailData $null)
            }
            $smProbe = $null
        }
        if ($null -ne $smProbe) {
            $sysManagerAvailable = $true
            break
        }
        if ($smTry -lt $smAttempts) {
            Write-Verbose "ITcSysManager not available yet (attempt $smTry/$smAttempts), retrying in $($smRetryMs / 1000) s..."
            Start-Sleep -Milliseconds $smRetryMs
        }
    }

    # Right after Solution.Open / the project scan the DTE occasionally answers $null for Version
    # and Solution.FullName although the solution is loaded (multi-ide.ps1 saw solution = null
    # 128 ms before a ROT read of the same instance returned the path). Retry briefly; when the
    # solution was opened / matched by -SolutionPath it is reported as that path.
    $ideVersion = ''
    $ideSolution = ''
    for ($readTry = 1; $readTry -le 3; $readTry++) {
        try { $ideVersion = [string]$dte.Version } catch { $ideVersion = '' }
        try { $ideSolution = [string]$dte.Solution.FullName } catch { $ideSolution = '' }
        if (-not [string]::IsNullOrWhiteSpace($ideVersion) -and -not [string]::IsNullOrWhiteSpace($ideSolution)) { break }
        if ($readTry -lt 3) { Start-Sleep -Milliseconds 300 }
    }
    if ([string]::IsNullOrWhiteSpace($ideVersion)) { $ideVersion = 'unknown' }
    if ([string]::IsNullOrWhiteSpace($ideSolution) -and -not [string]::IsNullOrWhiteSpace($SolutionPath)) { $ideSolution = $normalizedSolutionPath }

    # Remembered for Reset-TcSolution (Solution.Close + reopen); only a solution that is really open.
    if (-not [string]::IsNullOrWhiteSpace($ideSolution)) {
        $script:TcSolutionPath = try { Get-TcLongPath ([string]$ideSolution) } catch { [string]$ideSolution }
        # Remembered across processes: a later Connect-TcIde can recognise this IDE while a modal
        # dialog blocks its DTE (#29, Find-TcBlockedSolutionIde 'session-record').
        if ($ideProcessId -gt 0) {
            Save-TcIdeSolutionRecord -ProcessId $ideProcessId -Solution $script:TcSolutionPath
            # PR #268 review S1: an IDE that had a solution open is never reused as an empty orphan.
            # -TakeOverOrphan: not before the takeover is written below (a refused takeover changes nothing).
            if ($null -eq $orphan) { $null = Set-TcLaunchRecordSolutionOpened -ProcessId $ideProcessId }
        }
    }

    # #196 review M2: -TakeOverOrphan writes the new owner only now - attach, modal check and project
    # scan have passed. A refusal / failed write releases the connection (nothing attached or owned).
    if ($null -ne $orphan) {
        $oc = $orphan.Candidate
        $tk = Set-TcLaunchRecordTakeover -Record $orphan.Record -Reason 'orphan-takeover'
        if ($null -ne $tk.Failure -or -not $tk.TakenOver) {
            Reset-TcOrphanTakeoverAttach
            $tkData = & $orphanFailData ([PSCustomObject]@{
                takenOver = $false; attached = $false; ownedBySession = $false; launched = $false; solution = $normalizedSolutionPath
                ideProcessId = [int]$oc.pid; launchId = [string]$orphan.Record.launchId; otherSession = $orphan.OtherSession
                candidates = $candidateSummary
            })
            if ($null -ne $tk.Failure) {
                $tkData | Add-Member -NotePropertyName 'reason' -NotePropertyValue 'launch-record-write-failed'
                $tkData | Add-Member -NotePropertyName 'launchRecordWarning' -NotePropertyValue $tk.Failure
                return New-TcResult -Success $false `
                    -ErrorMessage "LAUNCH_RECORD_UNAVAILABLE: the takeover of IDE pid $($oc.pid) could not be written to the launch records ($($tk.Failure)); nothing was attached or taken over." `
                    -ErrorCode 'LAUNCH_RECORD_UNAVAILABLE' -Hint (Get-TcErrorHint -Code 'LAUNCH_RECORD_UNAVAILABLE') -Data $tkData
            }
            $tkData | Add-Member -NotePropertyName 'reason' -NotePropertyValue ([string]$tk.Refusal)
            return New-TcResult -Success $false `
                -ErrorMessage "ORPHAN_TAKEOVER_REFUSED ($($tk.Refusal)): the launch record of IDE pid $($oc.pid) changed, or its host / owner process is no longer gone, when it was rewritten. No launch record was changed (the IDE's SilentMode stays true)." `
                -ErrorCode 'ORPHAN_TAKEOVER_REFUSED' -Hint (Get-TcErrorHint -Code 'ORPHAN_TAKEOVER_REFUSED') -Data $tkData
        }
        $takeover = $tk.Previous
        Add-TcLaunchedIde -ProcessId ([int]$oc.pid)
        $null = Set-TcLaunchRecordSolutionOpened -ProcessId ([int]$oc.pid)   # PR #268 review S1
        $null = Register-TcSessionLaunch -Solution $normalizedSolutionPath -ProgId ([string]$orphan.Record.progId) -Dte $oc.Object -ProcessId ([int]$oc.pid) -LaunchId ([string]$orphan.Record.launchId) -Restored
        $script:TcIdeSelectedBy = 'launched'
        Write-Verbose "Took over IDE pid $($oc.pid) for '$normalizedSolutionPath' from the ended TcAuto session (host pid $($takeover.hostPid)) (#196)"
    }

    # #340: MonitoringStringLength of this IDE (CaptureOnlineView counts a value on the right of => only when it is known
    # and the value is not longer): launched by this call -> the patch result; an IDE an earlier TcAuto launch raised it
    # for (record of this pid) -> that value; anything else -> not adjusted.
    $monRec = $null
    if (-not ($selectionReason -eq 'launched' -and $null -ne $monitoringOpt) -and $ideProcessId -gt 0) {
        try { $monRec = Read-TcMonitoringOptRecord } catch { $monRec = $null }
        if ($null -ne $monRec -and [int]$monRec.ideProcessId -ne $ideProcessId) { $monRec = $null }
    }
    $monitoringReport = if ($selectionReason -eq 'launched' -and $null -ne $monitoringOpt) {
        [PSCustomObject][ordered]@{ adjusted = [bool]$monitoringOpt.adjusted; value = $monitoringOpt.value; previousValue = $monitoringOpt.previousValue
            effectiveLength = $monitoringOpt.effectiveLength; optionsFile = $monitoringOpt.optionsFile; originalSha256 = $monitoringOpt.originalSha256
            backupFile = $monitoringOpt.backupFile; reason = $monitoringOpt.reason }
    }
    elseif ($null -ne $monRec) {
        [PSCustomObject][ordered]@{ adjusted = $true; value = [int]$monRec.value; previousValue = $monRec.previousValue; effectiveLength = [int]$monRec.value
            optionsFile = [string]$monRec.optionsFile; originalSha256 = [string]$monRec.originalSha256; backupFile = (Get-TcMonitoringOptBackupFile)
            reason = 'raised when TcAuto launched this IDE earlier (record of this pid); restored after it exits' }
    }
    else {
        [PSCustomObject][ordered]@{ adjusted = $false; value = $null; previousValue = $null; effectiveLength = $null; optionsFile = $null; originalSha256 = $null
            backupFile = $null; reason = "not-launched-by-tcauto: this call attached an IDE it did not launch (selectedBy '$selectionReason'); its options are not changed" }
    }
    $script:TcMonitoringOptState = if ($ideProcessId -gt 0) {
        [PSCustomObject]@{ ideProcessId = $ideProcessId; effectiveLength = $monitoringReport.effectiveLength; adjusted = $monitoringReport.adjusted
            value = $monitoringReport.value; reason = $monitoringReport.reason }
    } else { $null }

    $data = [PSCustomObject]@{
        progId              = $usedProgId
        progIdSelectedBy    = $progIdSelectedBy
        version             = $ideVersion
        solution            = $ideSolution
        sysManagerAvailable = $sysManagerAvailable
        selectedBy          = $selectionReason
        ownedBySession      = ($script:TcIdeSelectedBy -eq 'launched')
        ideProcessId        = $ideProcessId
        pidSource           = $pidSource
        silentMode          = $script:TcSilentMode
        # #233: the value Disconnect-TcIde restores ($null = not known; with silentModeOriginalUnknown false is restored)
        silentModeOriginal  = $silentOriginalReport
        silentModeOriginalUnknown = $silentOriginalUnknown
        silentModeOriginalSource  = $silentOriginalSource
        candidates          = $candidateSummary
    }
    if ($null -ne $script:TcSilentOriginalWarning) { $data | Add-Member -NotePropertyName 'silentModeStateWarning' -NotePropertyValue $script:TcSilentOriginalWarning }
    # #123: the session record could not be updated (lock busy): say so, the old one is not used
    $recWarn = if ($ideProcessId -gt 0) { Get-TcIdeSolutionRecordWarning -ProcessId $ideProcessId } else { $null }
    if ($null -ne $recWarn) { $data | Add-Member -NotePropertyName 'sessionRecordWarning' -NotePropertyValue $recWarn }
    # #73: the launch record file could not be read / written during this call (ownership may not survive a bridge restart)
    if ($null -ne $script:TcLaunchRecordWarning) { $data | Add-Member -NotePropertyName 'launchRecordWarning' -NotePropertyValue $script:TcLaunchRecordWarning }
    # #235: the empty IDE of an ended TcAuto session was reused (no prompt answered, no document open)
    if ($null -ne $emptyReuse) {
        $data | Add-Member -NotePropertyName 'reusedEmptyOrphan' -NotePropertyValue $true
        $data | Add-Member -NotePropertyName 'previousOwner' -NotePropertyValue $emptyReuse.Previous
    }
    # #196: -TakeOverOrphan took the IDE over from an ended TcAuto session
    elseif ($null -ne $takeover) {
        $data | Add-Member -NotePropertyName 'takenOver' -NotePropertyValue $true
        $data | Add-Member -NotePropertyName 'previousOwner' -NotePropertyValue $takeover
        # #201: reload prompts of the orphan were answered without reloading: the IDE still has the
        # old in-memory state while the files on disk changed. PR #209 review M2 / m4: the
        # reset-required record is persistent, so a takeover that is retried after a failure (the
        # prompt answered by the earlier call) still reports it (data.resetRequired: the field that
        # says "answered"; data.reloadPromptAttempts lists this call's attempts only)
        $data = Add-TcOrphanResetData -Data $data -Prompts @($orphan.ReloadPrompts) -SolutionPath $normalizedSolutionPath -StateWarning ([string]$orphan.ResetRequiredWarning)
        # PR #209 review M1: the ended session may have left unsaved editor content in the IDE; the
        # Reset-TcSolution that loads the disk state closes every document WITHOUT saving
        # (Documents.CloseAll(vsSaveChangesNo)), so they are listed here and Reset-TcSolution refuses
        # while any exists (UNSAVED_CHANGES, #175) unless -Force. Read after the
        # modal check above passed; a read failure never fails the takeover (dirtyDocumentsError).
        $dirty = Get-TcDirtyDocuments -Dte $oc.Object
        if ($null -ne $dirty.Error) { $data | Add-Member -NotePropertyName 'dirtyDocumentsError' -NotePropertyValue $dirty.Error }
        else { $data | Add-Member -NotePropertyName 'dirtyDocuments' -NotePropertyValue @($dirty.Documents) }
        if ($null -ne $data.PSObject.Properties['resetRequired']) {
            $data | Add-Member -NotePropertyName 'diskChangesNotLoaded' -NotePropertyValue $true
            $data | Add-Member -NotePropertyName 'nextStep' -NotePropertyValue 'A reload prompt of the taken-over IDE was answered without reloading (data.resetRequired, now or by an earlier takeover attempt; data.reloadPromptAttempts lists the attempts of this call only): the IDE keeps its in-memory solution while files on disk changed. Build-TcProject, Enable-TcConfig, PLC login, boot project, library save and every project-file save refuse with RESET_REQUIRED until Reset-TcSolution (MCP: ResetSolution, without -SaveProjectChanges) reopened the solution from disk; or quit the IDE with Disconnect-TcIde -Quit (-Kill) if it is no longer needed. Reset-TcSolution closes every document without saving: while anything is unsaved (data.dirtyDocuments not empty, data.dirtyDocumentsError set, or an unsaved project / solution) it refuses with UNSAVED_CHANGES and closes nothing; ask the user, and only with their consent call it again with -Force (-DiscardProjectChanges is not that consent). If it then returns PROJECT_UNSAVED_CHANGES (PLC objects in XAE missing from the .plcproj on disk), follow its hint: -DiscardProjectChanges keeps the disk version, -SaveProjectChanges the XAE version.'
        }
    }
    $script:TcIdeLaunchedHidden = $launchedHidden
    if ($selectionReason -eq 'launched' -and $null -ne $launchSec) {
        $data | Add-Member -NotePropertyName 'hidden' -NotePropertyValue $launchedHidden
        $data | Add-Member -NotePropertyName 'launchSec' -NotePropertyValue $launchSec
    }
    # #72: what the launched ProgID was derived from (.tsproj TcVersion per project, .sln VisualStudioVersion)
    if ($null -ne $progIdEvidence) { $data | Add-Member -NotePropertyName 'solutionVersion' -NotePropertyValue $progIdEvidence }
    # #363: the DTE answers "open, with projects" long before the solution can be read completely; Set-TcTarget right after this call
    # then failed with BUILD_SELECTION_UNKNOWN. Wait for it: 90 s when this call opened the solution (never past 300 s of the MCP limit
    # 360 s), 15 s when it was already open. Not loaded by then is a warning, not an error.
    if (-not [string]::IsNullOrWhiteSpace([string]$ideSolution)) {
        $loadMaxSec = if ($openedByThisCall) { 90 } else { 15 }
        $load = Get-TcSolutionLoadWarning -SolutionPath ([string]$ideSolution) -TimeoutSec ([math]::Max(1, [math]::Min($loadMaxSec, 300 - [int]$swTotal.Elapsed.TotalSeconds)))
        if ($null -ne $load.Crashed) {
            if ($null -ne $orphan) { Reset-TcOrphanTakeoverAttach }   # #196 review: nothing stays attached
            return New-TcAdsErrorResult -ErrorRecord ([Exception]::new([string]$load.Crashed)) -DefaultCode 'IDE_CRASHED' -MessagePrefix 'Connect-TcIde (waiting for the solution to load)' -Data (& $orphanFailData $null)
        }
        $data | Add-Member -NotePropertyName 'solutionContextsComplete' -NotePropertyValue $load.ContextsComplete
        if ($null -ne $load.Warning) { $data | Add-Member -NotePropertyName 'solutionLoadWarning' -NotePropertyValue $load.Warning }
    }
    # Active solution platform / configuration ($null when unreadable or no solution).
    $solPlatform = Get-TcSolutionPlatform
    # PR #268 review N3 (measured 2026-11-13, VS2022 4026, MCP): right after Solution.Open on a reused
    # empty IDE the active solution configuration read back $null once (GetIdeInfo 1 s later had it).
    # Read again until it has a value, max $script:TcReusePlatformWaitSec (default 15 s); amsNetId comes
    # from ITcSysManager and was not affected.
    if ($null -ne $emptyReuse -and [string]::IsNullOrWhiteSpace([string]$solPlatform.platform)) {
        $platWaitSec = 15; if ($null -ne $script:TcReusePlatformWaitSec) { $platWaitSec = [int]$script:TcReusePlatformWaitSec }
        $platPollMs = 500; if ($null -ne $script:TcReusePlatformPollMs) { $platPollMs = [int]$script:TcReusePlatformPollMs }
        $platSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ([string]::IsNullOrWhiteSpace([string]$solPlatform.platform) -and $platSw.Elapsed.TotalSeconds -lt $platWaitSec) {
            Start-Sleep -Milliseconds $platPollMs
            $solPlatform = Get-TcSolutionPlatform
        }
        if ([string]::IsNullOrWhiteSpace([string]$solPlatform.platform)) {
            $data | Add-Member -NotePropertyName 'solutionPlatformWarning' -NotePropertyValue "the active solution platform could not be read within $platWaitSec s after Solution.Open; read it again with Get-TcIdeInfo before Set-TcTarget / Build-TcProject"
        }
    }
    $data | Add-Member -NotePropertyName 'solutionPlatform' -NotePropertyValue $solPlatform.platform
    $data | Add-Member -NotePropertyName 'solutionConfiguration' -NotePropertyValue $solPlatform.configuration
    $data | Add-Member -NotePropertyName 'projectPlatform' -NotePropertyValue $solPlatform.projectPlatform

    # #225 PR #255 review (fail closed): remote-manager-match chose the 32-bit TcXaeShell only because
    # the Remote Manager folder of the project version exists. Read back which Remote Manager
    # version the IDE really uses (TcRemoteManager.Version, read only) now that the solution is
    # open: equal -> remoteManagerVerified; not readable -> success with remoteManagerVerified
    # false + remoteManagerWarning; different -> REMOTE_MANAGER_MISMATCH. On a mismatch nothing is
    # saved or written: the COM references are released at once (every IDE tool answers
    # NOT_CONNECTED), the IDE this call launched stays owned by pid only (Disconnect-TcIde -Quit
    # -Kill closes it without saving, like an IDE whose launch is pending).
    if ($progIdSelectedBy -eq 'remote-manager-match' -and $null -ne $progIdEvidence -and $null -ne $progIdEvidence.PSObject.Properties['remoteManager']) {
        $rmCheck = Test-TcRemoteManagerMatch -Dte $script:TcDte -RemoteManager $progIdEvidence.remoteManager
        $data | Add-Member -NotePropertyName 'remoteManagerVerified' -NotePropertyValue ([bool]$rmCheck.verified)
        $data | Add-Member -NotePropertyName 'remoteManagerVersion' -NotePropertyValue $rmCheck.actual
        if ($rmCheck.mismatch) {
            $data | Add-Member -NotePropertyName 'expected' -NotePropertyValue $rmCheck.expected
            $data | Add-Member -NotePropertyName 'actual' -NotePropertyValue $rmCheck.actual
            $data | Add-Member -NotePropertyName 'connected' -NotePropertyValue $false
            $script:TcSysManager = $null; $script:TcDte = $null; $script:TcIdeConnected = $false   # pid / selectedBy 'launched' kept
            return New-TcResult -Success $false -ErrorCode 'REMOTE_MANAGER_MISMATCH' -Hint (Get-TcErrorHint -Code 'REMOTE_MANAGER_MISMATCH') -Data $data `
                -ErrorMessage "REMOTE_MANAGER_MISMATCH: '$normalizedSolutionPath' (TcVersion $($rmCheck.expected)) was opened in $usedProgId (pid $ideProcessId) chosen by remote-manager-match ($($progIdEvidence.remoteManager.path)), but the IDE uses Remote Manager $($rmCheck.actual). Nothing was saved; the COM connection was released, the IDE keeps running (owned by this session: Disconnect-TcIde -Quit -Kill closes it without saving)."
        }
        if (-not $rmCheck.verified) {
            $data | Add-Member -NotePropertyName 'remoteManagerWarning' -NotePropertyValue "Remote Manager version of the IDE not readable ($($rmCheck.error)): could not confirm that $usedProgId loaded the project with Remote Manager $($rmCheck.expected). Check Get-TcIdeInfo data.remoteManagerVersion before saving the project."
        }
    }

    # Add target info if ITcSysManager is available
    if ($sysManagerAvailable) {
        try {
            $amsNetId = Invoke-TcComRetry -OperationName 'GetTargetNetId' -ScriptBlock { $script:TcSysManager.GetTargetNetId() }
            Save-TcIdeTargetNetId $amsNetId
            $data | Add-Member -NotePropertyName 'amsNetId' -NotePropertyValue $amsNetId
        }
        catch { }
        # #307: kind of the target the IDE has (local-umrt | local-xar | remote | unknown; never throws)
        $tkProp = $data.PSObject.Properties['amsNetId']
        $tk = Get-TcTargetKind -AmsNetId $(if ($null -ne $tkProp) { [string]$tkProp.Value } else { '' })
        $data | Add-Member -NotePropertyName 'targetKind' -NotePropertyValue $tk.targetKind
        $data | Add-Member -NotePropertyName 'targetKindSource' -NotePropertyValue $tk.targetKindSource
    }
    else {
        $nextAction = if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
            "Solution opened but ITcSysManager was not available after $smAttempts attempt(s) - no TwinCAT project found in '$SolutionPath', or the IDE is still loading it. Verify the .sln contains a TwinCAT project, or rerun Connect-TcIde -SolutionPath."
        }
        else {
            'No TwinCAT project loaded. Use Connect-TcIde -SolutionPath "path\to\project.sln" to open a project, or call Open-TcProject.'
        }
        $data | Add-Member -NotePropertyName 'warning' -NotePropertyValue $nextAction
    }

    $data | Add-Member -NotePropertyName 'connectSec' -NotePropertyValue ([math]::Round($swTotal.Elapsed.TotalSeconds, 1))
    $data | Add-Member -NotePropertyName 'modalScanRetried' -NotePropertyValue ([bool]$modalScanRetried) -Force   # #230
    # #340: MonitoringStringLength of this IDE, and a leftover change that was put back (or could not be) at the start of this call
    $data | Add-Member -NotePropertyName 'monitoringStringLength' -NotePropertyValue $monitoringReport -Force
    if ($null -ne $monitoringOptRecovery) { $data | Add-Member -NotePropertyName 'monitoringOptRecovery' -NotePropertyValue $monitoringOptRecovery -Force }
    New-TcResult -Success $true -Data $data
}
