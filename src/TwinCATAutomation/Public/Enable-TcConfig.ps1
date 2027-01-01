function Enable-TcConfig {
    <#
    .SYNOPSIS
        Activates the TwinCAT configuration; with -Force runs the full gated
        Config -> Activate -> Run -> Login -> PLC Run cycle (no dialog popups).
    .DESCRIPTION
        Without -Force only ITcSysManager::ActivateConfiguration() is called.

        A current project variant that is a group ('[Group1]') returns VARIANT_GROUP_ACTIVE before
        anything is checked or activated (a group cannot be activated, VM manual v1.4 p.7; XAE does
        not refuse it itself, phase3-probe.md question 18). Switch with Set-TcCurrentVariant first.

        Before ActivateConfiguration() (both modes) the active solution platform
        (Get-TcSolutionPlatform) is compared with a reference platform
        (data.platformCheck):
          'target'     the platform the IDE target reports through TARGETINFO
                       (Get-TcTargetPlatform: port 200 IG 0x700, InfoSys "Runtime type (ADS)"
                       https://infosys.beckhoff.com/content/1033/tc170x_tc3_usermode_runtime/11687997963.html);
          'parameter'  TARGETINFO not readable, -Platform given: -Platform;
          'skipped'    TARGETINFO not readable and no -Platform (TcSystemServiceUm.exe
                       3.1.0.2649 / TwinCAT 3.1.4026.21-22 and the Windows XAR answer ADS
                       error 0x702): nothing is compared, Activate runs as before, a warning
                       is written (Write-Warning and data.warning, same hint as
                       PLATFORM_UNKNOWN). Also used when the solution platform is unreadable.
        The check passes only when the active solution platform AND the project platform of
        the .tsproj under it (Get-TcSolutionPlatform projectPlatform; only the solution
        platform is compared when it is unreadable) equal the reference: a solution platform
        name can map to a project platform with another name (solution 'TwinCAT OS (x64)'
        -> project 'TwinCAT OS (ARMT2)').
        When they differ:
          platform-fix        the solution configuration '<active configuration>|<target
                              platform>' is activated (same helper as Set-TcTarget); with
                              -NoPlatformFix PLATFORM_MISMATCH is returned instead and
                              nothing is activated. With -NoPlatformFix it is
                              PLATFORM_PROJECT_MISMATCH instead (data.platformMap,
                              requestedProjectPlatform; nothing switched) when the solution
                              platform name already matches but its .tsproj is built for another
                              project platform, or when the .tsproj under '<configuration>|<wanted>'
                              is (read-only look-up with Get-TcSolutionConfigurations; unreadable
                              -> PLATFORM_MISMATCH): a switch cannot fix either. Platform missing from the solution ->
                              PLATFORM_NOT_FOUND; its .tsproj built for another project
                              platform -> PLATFORM_PROJECT_MISMATCH (nothing switched,
                              data.platformMap); activation failed -> PLATFORM_SET_FAILED.
                              A switch that would change which PLC projects are built (a PLC
                              disabled only in the active configuration, measured 2026-11-03,
                              4026 VS2022 + TcXaeShell 64-bit, #67) ->
                              BUILD_SELECTION_CHANGED (data.buildSelectionChanges; nothing
                              switched, or switched back: data.restored); not checkable ->
                              BUILD_SELECTION_UNKNOWN. Either stops here: no Build, no
                              Activate, no Login. While an earlier switch left a changed build
                              selection that could not be undone (BUILD_REQUIRED kind
                              build-selection) nothing at all is done: BUILD_SELECTION_CHANGED
                              (data.buildSelectionGuard) until Set-TcTarget switches back.
        A PLC whose Disabled cannot be read (Get-TcPlcProjectList disabled = $null, #67) stops
        Enable-TcConfig before anything else (before the platform check, Activate, Login):
        BUILD_SELECTION_UNKNOWN, data.plcsWithoutDisabled; it would otherwise be activated, logged in
        and downloaded without knowing whether the user disabled it.
          platform-fix-build  Build-TcProject (same build as the cmdlet), because the PLC
                              output of the old platform must not be activated; a failing
                              build stops here with its code (BUILD_FAILED ...), and a
                              successful build that is not complete (data.completeBuild is
                              not true, e.g. codeVerified = false) stops here with
                              BUILD_REQUIRED (#61) before set-config / activate.
        Both steps are recorded in data.steps and are not part of the -TimeoutSec budget.
        The post-Activate LastBuildInfo check below (ACTIVATE_FAILED) stays in place and
        still catches a mismatch on the 'skipped' path.
        After the platform check (both modes) nothing is activated while the BUILD_REQUIRED
        state of the solution has an entry (Private/Set-TcBuildRequired.ps1): a solution
        platform switch, or (#56) a Build-TcProject that finished without a complete success
        (LIBRARY_UNRESOLVED, BUILD_FAILED, BUILD_STATUS_UNKNOWN, success with completeBuild =
        false), or (#65) a change of the PLC code / project by Write-TcPouCode, Add-TcPou,
        Add-TcDut, Add-TcGvl, Add-TcLibrary, New-TcProject or Reset-TcSolution, with no complete
        Build-TcProject since; error.hint starts with the recorded kinds and reasons
        ('Recorded: code-changed (PLC code changed by Write-TcPouCode MAIN [...])').
        Only a complete build lifts that entry (the platform-fix-build, or a separate
        Build-TcProject, with data.completeBuild = true: coverageComplete and codeVerified =
        true). After a build the module recorded as not verified (codeVerified not true, e.g.
        unresolved libraries) nothing is activated, downloaded or started until a complete build
        (#61; there is no -AllowUnresolvedLibrary here; solutions never built through the module
        are not covered, see the next sentence).
        A solution never built or changed through the module has no entry:
        Activate compiles it without a check (known limit, docs/troubleshooting.md BUILD_REQUIRED).

        With -Force every step is gated on the previous one and recorded in
        data.steps (@{ step; ok; elapsedMs; detail }). The first failing step stops
        the cycle: the result is success=false with that step's error code + hint and
        the steps completed so far.
          1. set-config     Set-TcSystemState -State Config (ADS WriteControl, port 10000)
          2. activate       ActivateConfiguration() (COM, retried when the IDE is busy);
                            then SolutionBuild.LastBuildInfo is read: > 0 means XAE's
                            "Check config" failed silently (4026: active solution
                            platform differs from the target platform) -> ACTIVATE_FAILED
                            (same check without -Force)
          3. set-run        Set-TcSystemState -State Run  (waits until port 10000 = Run)
                            set-config / set-run: RUNTIME_CRASHED of Set-TcSystemState (local
                            UmRT process gone, ADS 0x7) is returned with its code and hint,
                            its data in data.runtimeCrash
          2b. boot-package  The project's _Boot\<platform> package is compared (SHA-256) with
                            the Boot folder of the target when the target runs on this PC
                            (Get-TcBootPackageDiff: CurrentConfig.xml, CurrentConfig.tszip,
                            CurrentConfig\*.tpzip, Plc\Port_*.app). A mismatch means Activate
                            did not write the new configuration: BOOT_PACKAGE_MISMATCH
                            (data.bootPackage lists every file with size / time / hash).
                            Remote targets: data.bootPackage.status = 'unavailable', step ok.
                            With a current project variant the package is in
                            _Boot\<Variant>\<platform> (#89, measured 2026-11-01, phase3-probe.md
                            question 18); that folder is a candidate too, the newest wins.
                            Also done without -Force.
          4. login          Enter-TcPlcOnline for EVERY PLC project of the solution (or the
                            ones given with -PlcProjectPath), skipped with -NoLogin
          5. wait-plc-port  Wait until each PLC's ADS port (<AdsPort> of the PLC node:
                            851, 852, ...) answers (= program loaded). With -NoLogin only
                            10 s are spent; no port is then not an error (step ok, detail
                            'skipped (no PLC port, -NoLogin)').
          6. set-plc-run    WriteControl Run on each PLC port, then wait-plc-run until the
                            port = Run (skipped with -NoLogin). The module ADS session
                            is used only when it points at <netId>:<that port>; otherwise a
                            temporary client sends Run and the session (e.g. port
                            10000 or another NetId) is left untouched.
          6b. verify        Final readback: port 10000 must still be Run and every PLC port
                            Run (-NoLogin: system only), and no modal dialog may be up
                            (e.g. "Target system reports a fatal error"). Otherwise
                            RUNTIME_STATE_MISMATCH (data.finalCheck). A runtime can reach
                            Run and fall back to Config when a PLC fails to start (ADS 1809
                            "symbol version invalid", #32), so nothing earlier counts as
                            proof.
          7. reconnect      Re-open the module ADS session if one existed before the
                            restart (skipped when step 6 already auto-reconnected it).
        Fail closed (#68): every success=false result has activated, restarted, loggedIn,
        reconnected and platformFixed = $false; what really happened is in activateSent,
        activateReturned, runSent, runReached, loginCompleted, platformSwitched, requestedState and
        reachedState (last system state read back). Once set-config (a Set-TcSystemState with
        data.requestSent = $true) or ActivateConfiguration() was sent, EVERY failure records a
        lifecycle block for the target (data.lifecycleBlock), for example ACTIVATE_TIMEOUT,
        ACTIVATE_FAILED, IDE_CRASHED, IDE_MODAL_DIALOG, LICENSE_MISSING, CYCLE_TIMEOUT, LOGIN_FAILED,
        NOT_CONNECTED / BUILD_REQUIRED of the nested login, STATE_SET_FAILED,
        ADS_RECONNECT_FAILED, SYSTEM_STATE_*, RUNTIME_STATE_MISMATCH, BOOT_PACKAGE_MISMATCH,
        PLC_*; only LIFECYCLE_BLOCKED of a nested command is not recorded again. Failures before
        that (BUILD_REQUIRED, PLATFORM_*, a -PlcProjectPath that names no PLC project ->
        PLC_PROJECT_NOT_FOUND, checked before set-config) record nothing. While one exists Enable-TcConfig returns
        LIFECYCLE_BLOCKED before anything is read or changed. Only Clear-TcLifecycleBlock (after
        the user agreed) removes it.
        When a step after Activate fails (set-run, wait-plc-port, wait-plc-run, verify),
        data.diagnostics is filled: dialog (modal dialog title/text), errorList (first error
        rows of the XAE Error List), bootPackage (fresh comparison). A Boot package
        mismatch turns the code into BOOT_PACKAGE_MISMATCH.
        LICENSE_MISSING (#49): a modal dialog, an Error List row or the step error text with the
        runtime's license failure ('(10000)' and a license word, Private/LicenseMissing.ps1)
        replaces the code (also BOOT_PACKAGE_MISMATCH; not IDE_CRASHED / RUNTIME_CRASHED) before
        the lifecycle block is written: data.licenseMissing { evidence; originalCode }. The dialog
        is never pressed. A license dialog already up before set-config: LICENSE_MISSING, nothing
        sent, no block.
        -TimeoutSec is ONE overall deadline for the whole cycle: every wait gets the
        remaining time (min 1 s), and a step that would start after the deadline
        fails with CYCLE_TIMEOUT.
        The AmsNetId is taken from ITcSysManager.GetTargetNetId(), falling back to
        the AmsNetId cached by Connect-TcAds.
    .PARAMETER Force
        Run the full cycle described above instead of only activating.
    .PARAMETER NoLogin
        With -Force: skip login/download (steps 4 and 6). Step 5 then only waits up
        to 10 s for a boot project to bring port 851 up; if it does not, the step is
        recorded as skipped and the cycle still succeeds (plcState = $null).
    .PARAMETER TimeoutSec
        Overall time limit for the whole -Force cycle (single deadline). Default 300.
        The platform-fix / platform-fix-build steps run before the deadline starts.
        #354: was 120; the modal-dialog scans (see -ModalScanTimeoutSec) share this time, and a large
        solution in a visible IDE needs 12-21 s for each of them.
    .PARAMETER ModalScanTimeoutSec
        Upper bound in seconds (1..60, default 60) of the second modal-dialog scan at every gate (#354, same
        name and default as Build-TcProject): before set-config, activate and login, before the Login() of
        each PLC, and the final check (verify); without -Force before activate. The first scan has 5 s; only
        when it runs out of time is the IDE scanned once more with this budget, with -Force at most the rest
        of -TimeoutSec. Before #354 the gates had 5 s and the final check at most 15 s: Polar2 in a visible
        IDE needs 12-21 s per scan (2026-12-10 / 12-11, G16, VS2022 and XAE 4026.22), so the call failed
        after the PLC was already in Run and left a lifecycle block. Still incomplete ->
        MODAL_SCAN_INCOMPLETE, the next step is not started. data.dialogScans shows every scan.
    .PARAMETER NoPlatformFix
        Do not switch the solution platform: a known mismatch returns PLATFORM_MISMATCH
        before anything is activated.
    .PARAMETER ActivateTimeoutSec
        Deadline of ActivateConfiguration() (default 180; with -Force also bounded by the rest of
        -TimeoutSec). The call runs on its own thread (Invoke-TcActivateWithDeadline); when it does
        not return in time ACTIVATE_TIMEOUT is returned with data.activateDiagnostics (dialog,
        ideAlive, ideResponding, runtimeAlive, systemState) instead of waiting forever.
    .PARAMETER PlcProjectPath
        PLC project(s) to log into and start (name like 'FrameworkUnitTest' or tree path).
        Default: every PLC project under TIPC.
    .PARAMETER Platform
        Reference platform used only when the target does not report one through
        TARGETINFO, e.g. 'TwinCAT OS (x64)' for a Usermode Runtime (UmRT) or TwinCAT/BSD,
        'TwinCAT RT (x64)' for a Windows RT target. A platform the target reports wins.
    .EXAMPLE
        Enable-TcConfig
        Activate only (TwinCAT keeps its current state).
    .EXAMPLE
        Enable-TcConfig -Force
        Config -> Activate -> Run -> Login/download -> PLC Run, reconnecting ADS afterwards.
    .EXAMPLE
        Enable-TcConfig -Force -NoLogin -TimeoutSec 180
        Restart TwinCAT with the new configuration without logging in; waits briefly
        for a boot project on 851 but does not fail when there is none.
    .OUTPUTS
        data: activated, restarted, loggedIn, reconnected (all $false on a failure), activateSent,
        activateReturned, runSent, runReached, loginCompleted, platformSwitched, requestedState,
        reachedState, lifecycleBlock (only when a block was recorded), plcState (last AdsState seen
        on the first PLC port, 851 in a one-PLC solution), plcs[] (@{ name; projectPath;
        adsPort; loggedIn; state }), bootPackage, finalCheck (@{ systemState; plcs;
        dialog; ok }), diagnostics (only on a failure after Activate), dialogsSeen (#231: modal
        dialogs the watchdog saw while ActivateConfiguration() ran, also on success: @{ title; text;
        buttons (names); firstSeen; lastSeen (ISO 8601); durationSec (lastSeen - firstSeen, a
        lower bound: the scans run every ~2 s, so the dialog may have been up to about two scan
        intervals (~4 s) longer); scans }, one entry per dialog seen in consecutive scans, @() when
        none or Activate was not reached, at most 20 entries; the activate step detail then ends
        with "; dialogs seen during Activate: N ('<title>' <durationSec> s, ..., +M more)" (first 3
        titles); nothing is clicked), dialogsDropped (#231: dialogs not recorded in dialogsSeen
        because of the 20-entry cap, int, 0 when none, also on failures), dialogScans (#354: one entry per
        modal-dialog gate reached: @{ step ('set-config' | 'activate' | 'login' | 'login:<PLC>' | 'verify');
        retried; complete; budgetSec (limit of the last scan made); scanMs (the scan that finished);
        elapsedMs }), amsNetId,
        ideMemoryMB, solutionPlatform (active solution platform
        at Activate time, after an automatic fix; $null when unreadable), projectPlatform
        (project platform of the ACTIVE .tsproj; $null without .tsproj), platformMap,
        platformMapReliable / platformMapReason and requestedProjectPlatform (only after a
        failed platform-fix: solution platform -> project platforms, '<unknown #N>' keys and
        platformMapReliable = $false when a solution platform is unknown (#110); .tsproj
        project platform under the requested solution platform),
        targetPlatform
        ($null when not readable) / targetPlatformSource ('adsTargetInfo' | 'unavailable'),
        platformCheck ('target' | 'parameter' | 'skipped'), platformFixed (bool: the
        solution platform was switched and rebuilt), buildSelection / buildSelectionChanges /
        restored (only after a platform-fix attempt, see Set-TcTarget; $null otherwise),
        warning (only set on the 'skipped' path), steps[].
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [switch]$NoLogin,

        [Parameter()]
        [ValidateRange(10, 3600)]
        [int]$TimeoutSec = 300,

        [Parameter()]
        [switch]$NoPlatformFix,

        [Parameter()]
        [string]$Platform,

        [Parameter()]
        [string[]]$PlcProjectPath,

        [Parameter()]
        [ValidateRange(10, 3600)]
        [int]$ActivateTimeoutSec = 180,

        [Parameter()]
        [ValidateRange(1, 60)]
        [int]$ModalScanTimeoutSec = 60
    )

    # #236: the body below runs dot-sourced (same scope, its 'return's end the block) so that
    # (a) the in-flight marker written before the first runtime-changing request ($inflight) is
    # removed on every way out - a marker left behind by a KILLED process becomes a lifecycle block
    # (Private/LifecycleInflight.ps1) - and (b) an exception escaping after that request still
    # records a block (fail closed, #68). The body is not re-indented to keep the diff readable.
    # Note: $PSBoundParameters is empty inside a dot-sourced script block; the body does not use it.
    $inflight = $null
    $runtimeChangeSent = $false
    $netId = $null; $blockRequested = $null; $reachedState = $null; $reachedNote = $null
    $cycleEnded = $false   # body returned or threw (catch); still $false in finally = pipeline stopped (Ctrl+C)
    try {
        $cycleResult = . {

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
    }

    $sm = Get-TcSysManager
    if ($null -eq $sm) {
        return New-TcNoSysManagerResult
    }

    # #68: an earlier postcondition failure on this target is unresolved: do nothing at all
    $blocked = Test-TcLifecycleBlock -AmsNetId (Resolve-TcLifecycleNetId -SysManager $sm) -Command 'Enable-TcConfig'
    if ($null -ne $blocked) { $blocked.data | Add-Member -NotePropertyName 'activated' -NotePropertyValue $false -Force; return $blocked }

    # #201: TakeOverOrphan answered a reload prompt 'do not reload': the IDE holds the old in-memory
    # solution; building / downloading it (or saving it back) is refused until Reset-TcSolution
    $resetGuard = Get-TcResetRequiredGuard
    if ($null -ne $resetGuard) { return New-TcResetRequiredResult -Guard $resetGuard -Operation 'Enable-TcConfig' -Data ([PSCustomObject]@{ activated = $false }) }
    # #67: a platform switch left a changed PLC build selection that could not be undone
    $selGuard = Get-TcBuildSelectionGuard
    if ($null -ne $selGuard) { return New-TcBuildSelectionGuardResult -Guard $selGuard -Operation 'Enable-TcConfig' -Data ([PSCustomObject]@{ activated = $false }) }
    # VM manual v1.4 p.7: a selected variant group cannot be activated; XAE does not refuse it itself
    # (measured 2026-11-01 4026 VS2022, self-built client, verification/phase3-probe.md question 18).
    # Review S2: read with Invoke-TcComRetry; IDE_* keep their code, any other read error stops here
    # (it must not look like "no variant": the boot folder and the group check depend on it).
    $cv = $null
    try { $cv = Read-TcCurrentVariant -SysManager $sm }
    catch { return New-TcTreeItemErrorResult -ErrorRecord $_ -DefaultCode 'VARIANT_READ_FAILED' -Operation 'Enable-TcConfig (CurrentProjectVariant)' }
    if ($null -ne $cv.Error) {
        return New-TcResult -Success $false -ErrorCode 'VARIANT_READ_FAILED' -Data ([PSCustomObject]@{ activated = $false }) `
            -ErrorMessage "CurrentProjectVariant could not be read ($($cv.Error)); nothing was activated." -Hint (Get-TcErrorHint -Code 'VARIANT_READ_FAILED')
    }
    $variantGroup = Test-TcVariantGroupActive -Current $cv.Value
    if ($null -ne $variantGroup) { return $variantGroup }
    # #89: a variant project has its boot package in _Boot\<Variant>\<Platform>
    $currentVariant = [string]$cv.Value

    # #67 S-D: a PLC whose Disabled cannot be read would be activated / logged in / downloaded
    # without knowing whether it is disabled: fail closed before anything is done. A list that
    # cannot be read at all is handled later as before.
    $disList = $null
    try { $disList = @(Get-TcPlcProjectList -SysManager $sm) } catch { $disList = $null }
    if ($null -ne $disList) {
        $noDis = @($disList | Where-Object { $_.disabled -isnot [bool] } | ForEach-Object { [string]$_.name })
        if ($noDis.Count -gt 0) {
            return New-TcResult -Success $false -ErrorCode 'BUILD_SELECTION_UNKNOWN' -Hint (Get-TcDisabledUnreadableHint) `
                -Data ([PSCustomObject]@{ activated = $false; plcsWithoutDisabled = $noDis }) `
                -ErrorMessage "Not activated: Disabled of PLC project(s) $($noDis -join ', ') could not be read (ITcSmTreeItem.Disabled), so it is not known whether they would be activated, logged in and downloaded; nothing was done (#67)."
        }
    }

    # --- cycle state (read by the nested helpers below via dynamic scope) ---
    $steps = New-Object System.Collections.ArrayList
    $activated = $false
    $restarted = $false
    $loggedIn = $false
    $reconnected = $false
    $plcState = $null
    $netId = $null
    $wasConnected = [bool]$script:TcAdsConnected
    $origNetId = $script:TcAdsAmsNetId
    $origPort = $script:TcAdsPort
    $ideMemoryMB = $null
    $solutionPlatform = $null
    $projectPlatform = $null
    $requestedProjectPlatform = $null
    $platformMap = $null
    $platformMapReliable = $null
    $platformMapReason = $null
    $buildSelection = $null
    $buildSelectionChanges = $null
    $platformRestored = $null
    $targetPlatform = $null
    $targetPlatformSource = $null
    $platformFixed = $false
    $platformCheck = 'skipped'
    $platformWarning = $null
    $plcs = @()
    $skippedPlcs = @()
    $bootPackage = $null
    $finalCheck = $null
    $diagnostics = $null
    $dialogsSeen = @()            # #231: dialogs the Activate watchdog saw (Get-TcActivateDialogsSeen)
    $dialogScans = New-Object System.Collections.ArrayList   # #354: every modal-dialog gate (data.dialogScans)
    $deadline = $null             # end of -TimeoutSec, set right before set-config (-Force only)
    $dialogsDropped = 0           # #231: entries beyond the cap of 20 (Get-TcActivateDialogsDropped)
    # #68 postcondition facts (kept on failure, where activated / restarted / ... are always $false)
    $runtimeChangeSent = $false   # set-config (-Force) or ActivateConfiguration() was sent
    $activateSent = $false
    $runSent = $false
    $reachedState = $null         # last system state read back (port 10000)
    $reachedNote = $null          # #114 N2: why reachedState is empty ('unreachable' / 'runtime-gone'), for the block
    $requestedState = $(if ($Force) { 'Run' } else { 'Activated' })
    # state the step that failed actually requested (lifecycle block record, side finding 2): Config
    # during set-config, Activated during activate / boot-package, Run from set-run on
    $blockRequested = $requestedState

    function Add-TcStepRecord {
        param([string]$Name, [bool]$Ok, [System.Diagnostics.Stopwatch]$Watch, [string]$Detail)
        $null = $steps.Add([PSCustomObject]@{
            step      = $Name
            ok        = $Ok
            elapsedMs = [int]$Watch.ElapsedMilliseconds
            detail    = $Detail
        })
    }

    # #231: detail of a successful activate step, with the dialogs the watchdog saw
    function Get-TcActivateDoneDetail {
        $sum = Get-TcActivateDialogSummary -Dialogs $dialogsSeen -Dropped $dialogsDropped
        if ($null -eq $sum) { 'ActivateConfiguration() done' } else { "ActivateConfiguration() done; $sum" }
    }

    # -Failed (#68): every "done" field is $false on a failure result; the facts stay in
    # activateSent / activateReturned / runSent / runReached / loginCompleted / platformSwitched /
    # reachedState (same values on success and failure).
    function Get-TcCycleData {
        param([switch]$Failed)
        [PSCustomObject]@{
            activated   = ($activated -and -not $Failed)
            restarted   = ($restarted -and -not $Failed)
            loggedIn    = ($loggedIn -and -not $Failed)
            reconnected = ($reconnected -and -not $Failed)
            activateSent     = $activateSent
            activateReturned = $activated
            runSent          = $runSent
            runReached       = $restarted
            loginCompleted   = $loggedIn
            platformSwitched = $platformFixed
            requestedState   = $requestedState
            reachedState     = $reachedState
            plcState    = $plcState
            amsNetId    = $netId
            ideMemoryMB = $ideMemoryMB
            solutionPlatform = $solutionPlatform
            projectPlatform = $projectPlatform
            requestedProjectPlatform = $requestedProjectPlatform
            platformMap = $platformMap
            platformMapReliable = $platformMapReliable
            platformMapReason = $platformMapReason
            buildSelection = $buildSelection
            buildSelectionChanges = $buildSelectionChanges
            restored    = $platformRestored
            targetPlatform = $targetPlatform
            targetPlatformSource = $targetPlatformSource
            platformFixed = ($platformFixed -and -not $Failed)
            platformCheck = $platformCheck
            warning     = $platformWarning
            plcs        = @($plcs)
            skippedPlcs = @($skippedPlcs)
            bootPackage = $bootPackage
            finalCheck  = $finalCheck
            diagnostics = $diagnostics
            dialogsSeen = @($dialogsSeen)
            dialogsDropped = [int]$dialogsDropped
            dialogScans = @($dialogScans.ToArray())
            steps       = @($steps.ToArray())
        }
    }

    # Project _Boot\<platform> vs the target's Boot folder (step boot-package). Sets
    # $bootPackage of the cmdlet scope; returns a failure result on a mismatch, else $null.
    function Test-TcBootPackage {
        param([string]$TargetNetId)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        # _Boot\<platform>: the project platform first (what the old SolutionContexts reading returned).
        $plat = $projectPlatform
        if ([string]::IsNullOrWhiteSpace($plat)) { $plat = $solutionPlatform }
        if ([string]::IsNullOrWhiteSpace($plat)) { $cur = Get-TcSolutionPlatform; $plat = if ([string]::IsNullOrWhiteSpace($cur.projectPlatform)) { $cur.platform } else { $cur.projectPlatform } }
        $bp = $null
        $ports = @()
        try { $ports = @(Get-TcPlcProjectList -SysManager $sm | Where-Object { -not $_.disabled -and $null -ne $_.adsPort } | ForEach-Object { [int]$_.adsPort }) } catch { $ports = @() }
        try { $bp = Get-TcBootPackageDiff -SolutionPath $script:TcSolutionPath -Platform $plat -AmsNetId $TargetNetId -AdsPorts $ports -Variant $currentVariant }
        catch { Write-Verbose "Enable-TcConfig: boot package check failed ($($_.Exception.Message))" }
        Set-Variable -Name bootPackage -Value $bp -Scope 1
        if ($null -eq $bp -or $bp.status -ne 'mismatch') {
            $why = if ($null -eq $bp) { 'check failed' } elseif ($bp.status -eq 'match') { "$(@($bp.files).Count) file(s) identical ($($bp.targetKind))" } else { "not compared: $($bp.reason)" }
            Add-TcStepRecord -Name 'boot-package' -Ok $true -Watch $sw -Detail $why
            return $null
        }
        $msg = "Boot package on the target ($($bp.targetDir)) differs from the project package ($($bp.localDir)) after Activate: $($bp.mismatches -join ', '). The target keeps an old configuration; the runtime would start with a stale CurrentConfig (ADS 1809 'symbol version invalid' / 'symbol description does not match')."
        Add-TcStepRecord -Name 'boot-package' -Ok $false -Watch $sw -Detail $msg
        return (New-TcStepFailure -Message $msg -Code 'BOOT_PACKAGE_MISMATCH')
    }

    # Failure of a step after Activate: collect modal dialog, Error List errors and a fresh
    # Boot package comparison into data.diagnostics; a Boot package mismatch wins as code.
    function New-TcRuntimeFailure {
        # -DialogScan: a scan result the caller already has (a dialog record, an incomplete-scan
        # record, or 'none' = scanned, no dialog); then no second scan is made (#42).
        param([string]$Message, [string]$Code, [string]$Hint, [object]$DialogScan)
        $plainMessage = $Message
        # #194: collection shared with Set-TcSystemState (Private/Get-TcRuntimeFailureDiagnostics.ps1)
        # PR #200 review: the modal scan first (unbounded as before: after a timeout the dialog is what
        # explains it); the DTE platform read only when it found no dialog, else the cached platform
        $scan = if ($null -ne $DialogScan) { $DialogScan } else { Get-TcDiagnosticsDialogScan }
        $plat = $projectPlatform
        if ([string]::IsNullOrWhiteSpace($plat)) { $plat = $solutionPlatform }
        if ([string]::IsNullOrWhiteSpace($plat)) {
            if (Test-TcDiagnosticsDialogClear $scan) { try { $cur = Get-TcSolutionPlatform; $plat = if ([string]::IsNullOrWhiteSpace($cur.projectPlatform)) { $cur.platform } else { $cur.projectPlatform } } catch { } }
            else { $plat = Get-TcCachedSolutionPlatform }
        }
        $ports = @($plcs | Where-Object { $null -ne $_.adsPort } | ForEach-Object { [int]$_.adsPort })
        $diag = Get-TcRuntimeFailureDiagnostics -DialogScan $scan -Deadline $deadline -SolutionPath $script:TcSolutionPath -Platform $plat -AmsNetId $netId -AdsPorts $ports -Variant $currentVariant
        Set-Variable -Name diagnostics -Value $diag -Scope 1
        $extra = @()
        if ($null -ne $diag.dialog) { $extra += "dialog: $($diag.dialog.title) | $(([string]$diag.dialog.text) -replace '\s+', ' ')" }
        if (@($diag.errorList).Count -gt 0) { $extra += "Error List: $(@($diag.errorList | Select-Object -First 3) -join ' / ')" }
        if ($null -ne $diag.bootPackage -and $diag.bootPackage.status -eq 'mismatch') {
            $extra += "Boot package mismatch: $($diag.bootPackage.mismatches -join ', ')"
            # IDE_CRASHED / IDE_MODAL_DIALOG say more about what to do next: keep them
            if ($Code -notin @('IDE_CRASHED', 'IDE_MODAL_DIALOG')) {
                $Code = 'BOOT_PACKAGE_MISMATCH'
                $Hint = $null
            }
        }
        elseif (@($diag.errorList | Where-Object { $_ -match $script:TcSymbolVersionPattern }).Count -gt 0 -and $Code -ne 'IDE_MODAL_DIALOG') {
            $extra += 'symbol description / application mismatch (ADS 1809)'
        }
        if ($extra.Count -gt 0) { $Message = "$Message [diagnostics: $($extra -join '; ')]" }
        # #49: the full dialog text and every Error List row, not only the 3 rows in the message
        New-TcStepFailure -Message $Message -Code $Code -Hint $Hint -Evidence @(Get-TcDialogLicenseEvidence -Diagnostics $diag) -LicenseMessage $plainMessage -ErrorListEvidence (Get-TcErrorListLicenseEvidence -Diagnostics $diag)
    }

    # SolutionBuild.LastBuildInfo (number of failed projects), $null when unreadable.
    function Read-TcLastBuildInfo {
        try {
            # [int]$null would read a rejected getter as 0 = "no project failed"
            $raw = Invoke-TcComRetry -MaxRetries 2 -OperationName 'LastBuildInfo' -ScriptBlock {
                Read-TcComValue -Object (Read-TcComValue -Object (Read-TcComValue -Object $script:TcDte -Name 'Solution') -Name 'SolutionBuild') -Name 'LastBuildInfo'
            }
            if ($null -eq $raw) { Write-Verbose 'Enable-TcConfig: LastBuildInfo has no value'; return $null }
            return [int]$raw
        }
        catch {
            Write-Verbose "Enable-TcConfig: LastBuildInfo not readable ($($_.Exception.Message))"
            return $null
        }
    }

    # 4026: when XAE's "Check config" fails (typically: active solution platform 'TwinCAT RT
    # (x64)' differs from the target platform 'TwinCAT OS (x64)' of a UmRT), SilentMode
    # auto-dismisses the warning box, the Output window only shows 'Check config failed!',
    # ActivateConfiguration() returns WITHOUT throwing and nothing is written to the target.
    # The only trace through COM is SolutionBuild.LastBuildInfo > 0 (measured 2026-10-21,
    # XAE 4026.22 in VS2022). Must run right after ActivateConfiguration(): it captures the
    # watchdog's $script:TcLastModalDialog before the next Invoke-TcComRetry resets it.
    # Returns $null when the activation looks good, else @{ Message; Hint }.
    function Get-TcActivateCheckFailure {
        param($FailedBefore)
        $dlg = $script:TcLastModalDialog
        $failed = Read-TcLastBuildInfo
        if ($null -eq $failed -or $failed -le 0) { return $null }
        $plat = if ([string]::IsNullOrWhiteSpace($solutionPlatform)) { '<unknown>' } else { $solutionPlatform }
        $tgt = if ([string]::IsNullOrWhiteSpace($targetPlatform)) { "not readable from the target; a Usermode Runtime (UmRT) is 'TwinCAT OS (x64)', a Windows RT target 'TwinCAT RT (x64)'" } else { "'$targetPlatform' reported by the target" }
        $msg = "ActivateConfiguration() returned but XAE reported $failed failed project(s) ('Check config failed!' in the Output window); nothing was written to the target. Most common cause: active solution platform '$plat' does not match the target platform ($tgt)."
        if ($null -ne $FailedBefore) { $msg += " (LastBuildInfo before Activate: $FailedBefore.)" }
        if ($null -ne $dlg) {
            $dlgText = [string]$dlg.Text
            if ($dlgText.Length -gt 300) { $dlgText = $dlgText.Substring(0, 300) }
            $msg += " Dialog seen during Activate: $([string]$dlg.Title) | $dlgText"
        }
        $id = $netId
        if ([string]::IsNullOrWhiteSpace($id)) {
            try { $id = [string]$sm.GetTargetNetId() } catch { $id = $null }
        }
        if ([string]::IsNullOrWhiteSpace($id)) { $id = '<id>' }
        $hint = Get-TcErrorHint -Code 'ACTIVATE_FAILED'
        if ($null -ne $hint) { $hint = $hint.Replace('<id>', $id) }
        return @{ Message = $msg; Hint = $hint }
    }

    # Reads the IDE working set before Activate (a 32-bit XAE crashes with OutOfMemory
    # around 1.5 GB in the CODESYS Visu engine). Warns, never fails.
    function Read-TcIdeMemoryBeforeActivate {
        $mem = Get-TcIdeMemoryInfo
        if ($null -eq $mem) { return }
        Set-Variable -Name ideMemoryMB -Value $mem.MemoryMB -Scope 1
        if ($mem.Is32Bit -and $mem.MemoryMB -gt 1500) {
            Write-Warning "Enable-TcConfig: the 32-bit XAE uses $($mem.MemoryMB) MB (limit ~2-4 GB); ActivateConfiguration() may crash it with OutOfMemoryException. Consider quitting the IDE first (Disconnect-TcIde -Quit for an IDE this session launched; otherwise ask the user) and a fresh Connect-TcIde."
        }
    }

    function New-TcStepFailure {
        # -Evidence: extra texts (e.g. the full dialog text) checked for the #49 license failure.
        # -LicenseMessage: the text checked instead of -Message (New-TcRuntimeFailure: the message
        # BEFORE the diagnostics were appended, so rows of different sources are never joined).
        # -ErrorListEvidence (PR #259 S1): an Error List row with the license failure; it may be
        # stale, so it never changes the code: data.licenseErrorListEvidence + a note after the hint.
        param([string]$Message, [string]$Code, [string]$Hint, [string[]]$Evidence, [AllowNull()][string]$LicenseMessage, [AllowNull()][string]$ErrorListEvidence)
        # #49: the runtime reported a missing license (dialog up now / step error text):
        # LICENSE_MISSING replaces the generic code BEFORE the lifecycle block is written, so the
        # block records it too. The dialog is not touched.
        $licEvidence = $null
        # a dead IDE / runtime is not a license problem: IDE_CRASHED / RUNTIME_CRASHED keep their code
        if ($Code -notin @('LIFECYCLE_BLOCKED', 'IDE_CRASHED', 'RUNTIME_CRASHED')) {
            $licText = if ($PSBoundParameters.ContainsKey('LicenseMessage')) { $LicenseMessage } else { $Message }
            $licEvidence = Get-TcLicenseFailureEvidence -Texts (@($Evidence) + $licText)
        }
        $licOriginal = $Code
        if ($null -ne $licEvidence -and $Code -ne 'LICENSE_MISSING') { $Code = 'LICENSE_MISSING'; $Hint = $null }
        $params = @{ Success = $false; ErrorMessage = $Message; ErrorCode = $Code; Data = (Get-TcCycleData -Failed); LifecycleNetId = [string]$netId }
        if ([string]::IsNullOrWhiteSpace($Hint)) { $Hint = Get-TcErrorHint -Code $Code }
        $licRow = if ($Code -ne 'LICENSE_MISSING' -and -not [string]::IsNullOrWhiteSpace($ErrorListEvidence)) { $ErrorListEvidence } else { $null }
        if ($null -ne $licRow) { $Hint = "$Hint $script:TcLicenseErrorListNote".Trim() }
        if (-not [string]::IsNullOrWhiteSpace($Hint)) { $params['Hint'] = $Hint }
        $res = New-TcResult @params
        if ($Code -eq 'LICENSE_MISSING') { Add-TcLicenseMissingData -Result $res -Evidence $licEvidence -OriginalCode $licOriginal }
        elseif ($null -ne $licRow) { Add-TcLicenseErrorListReference -Result $res -Evidence $licRow }
        # #68: a failed postcondition after a runtime-changing request blocks the target
        if ($runtimeChangeSent -and $Code -ne 'LIFECYCLE_BLOCKED') {
            $failedStep = @($steps | Where-Object { -not $_.ok } | Select-Object -Last 1 | ForEach-Object { [string]$_.step })
            $res = Add-TcLifecycleBlockResult -Result $res -Command 'Enable-TcConfig' -AmsNetId $netId -RequestedState $blockRequested -ReachedState $reachedState -ReadbackNote $reachedNote -Step ($failedStep -join '')
        }
        $res
    }

    # #354: data.dialogScans entry from $script:TcLastModalScanInfo ($null = the scan threw)
    function Add-TcDialogScanRecord {
        param([string]$Step, [AllowNull()][object]$Info)
        $null = $dialogScans.Add([PSCustomObject][ordered]@{
            step      = $Step
            retried   = $(if ($null -ne $Info) { [bool]$Info.retried } else { $false })
            complete  = $(if ($null -ne $Info) { [bool]$Info.complete } else { $false })
            budgetSec = $(if ($null -ne $Info) { [int]$Info.budgetSec } else { $null })
            scanMs    = $(if ($null -ne $Info) { $Info.scanMs } else { $null })
            elapsedMs = $(if ($null -ne $Info) { $Info.elapsedMs } else { $null })
        })
    }

    # #354: the dialog scan of every gate: 5 s, then once more up to min(-ModalScanTimeoutSec, rest of
    # -TimeoutSec). Returns what Find-TcIdeModalDialog returns; a throw is an incomplete scan.
    function Find-TcCycleModalDialog {
        param([string]$Step, [switch]$RetryAnyReason)
        $found = $null
        try { $found = Find-TcIdeModalDialogColdRetry -RetryTimeoutSec $ModalScanTimeoutSec -Deadline $deadline -RetryAnyReason:$RetryAnyReason }
        catch { $script:TcLastModalScanInfo = $null; $found = New-TcModalScanIncomplete -Reason 'error' -Message $_.Exception.Message }
        Add-TcDialogScanRecord -Step $Step -Info $script:TcLastModalScanInfo
        $found
    }

    function Get-TcCycleScanHintSuffix { ([string]$script:TcHintFragments['MODAL_SCAN_INCOMPLETE_ENABLE']).Replace('<sec>', [string]$ModalScanTimeoutSec) }

    # A modal dialog (Assertion Failed, fatal error ...) makes ActivateConfiguration()
    # block forever, so it is checked BEFORE each COM step. Returns a failure result
    # (code IDE_MODAL_DIALOG, data.dialogTitle/dialogText) or $null. #354: the scan may take long, so
    # the -TimeoutSec deadline is checked again after it (CYCLE_TIMEOUT, the step is not started).
    function Test-TcStepModalDialog {
        param([string]$Name)
        $scanWatch = [System.Diagnostics.Stopwatch]::StartNew()
        $dlg = Find-TcCycleModalDialog -Step $Name
        if ($null -eq $dlg) {
            if ($null -eq $deadline) { return $null }
            return (Test-TcCycleDeadline -Name $Name)
        }
        if (Test-TcModalScanIncomplete $dlg) {
            # #42: unknown is not "no dialog": the step is not attempted
            $info = ConvertTo-TcModalScanInfo -Scan $dlg
            Add-TcStepRecord -Name $Name -Ok $false -Watch $scanWatch -Detail "not started: modal dialog scan incomplete ($($info.reason))"
            $res = New-TcStepFailure -Message "MODAL_SCAN_INCOMPLETE: step '$Name' not attempted - the modal-dialog scan of the IDE did not complete ($($info.reason): $($info.message)); it is unknown whether a dialog blocks the IDE." -Code 'MODAL_SCAN_INCOMPLETE' -Hint "$(Get-TcErrorHint -Code 'MODAL_SCAN_INCOMPLETE') $(Get-TcCycleScanHintSuffix)"
            $res.data | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false -Force
            $res.data | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue $info -Force
            return $res
        }
        Add-TcStepRecord -Name $Name -Ok $false -Watch $scanWatch -Detail "not started: IDE shows modal dialog '$($dlg.Title)'"
        $short = [string]$dlg.Text
        if ($short.Length -gt 200) { $short = $short.Substring(0, 200) }
        $res = New-TcStepFailure -Message "IDE_MODAL_DIALOG: step '$Name' not attempted - the IDE shows a modal dialog: $($dlg.Title) | $short" -Code 'IDE_MODAL_DIALOG' -Evidence @("$([string]$dlg.Title) | $([string]$dlg.Text)")
        $res.data | Add-Member -NotePropertyName 'dialogTitle' -NotePropertyValue ([string]$dlg.Title) -Force
        $res.data | Add-Member -NotePropertyName 'dialogText' -NotePropertyValue ([string]$dlg.Text) -Force
        return $res
    }

    # Before ActivateConfiguration(): XAE refuses to activate when the active solution
    # platform differs from the target platform (measured on 4026 XAE: ACTIVATE_FAILED);
    # the target decides the platform. Reference = TARGETINFO of the
    # target, else -Platform, else nothing (platformCheck 'skipped' + warning, old
    # behaviour). On a mismatch: switch the solution platform and rebuild (steps
    # platform-fix, platform-fix-build), or PLATFORM_MISMATCH with -NoPlatformFix.
    # Sets solutionPlatform / targetPlatform / targetPlatformSource / platformCheck /
    # platformWarning / platformFixed of the cmdlet scope. Returns a failure result or $null.
    function Invoke-TcPlatformCheck {
        param([string]$TargetNetId)
        $sol = Get-TcSolutionPlatform
        Set-Variable -Name solutionPlatform -Value $sol.platform -Scope 1
        Set-Variable -Name projectPlatform -Value $sol.projectPlatform -Scope 1
        $tp = $null
        if (-not [string]::IsNullOrWhiteSpace($TargetNetId)) {
            $tp = Get-TcTargetPlatform -AmsNetId $TargetNetId
            Set-Variable -Name targetPlatform -Value $tp.targetPlatform -Scope 1
            Set-Variable -Name targetPlatformSource -Value $tp.source -Scope 1
        }
        else {
            Set-Variable -Name targetPlatformSource -Value 'unavailable' -Scope 1
        }

        $wanted = $null
        $srcText = $null
        if ($null -ne $tp -and -not [string]::IsNullOrWhiteSpace($tp.targetPlatform)) {
            $wanted = [string]$tp.targetPlatform
            $srcText = "target $($tp.source)"
            Set-Variable -Name platformCheck -Value 'target' -Scope 1
        }
        elseif (-not [string]::IsNullOrWhiteSpace($Platform)) {
            $wanted = $Platform
            $srcText = 'parameter -Platform'
            Set-Variable -Name platformCheck -Value 'parameter' -Scope 1
        }

        if ($null -eq $wanted -or [string]::IsNullOrWhiteSpace($sol.platform)) {
            Set-Variable -Name platformCheck -Value 'skipped' -Scope 1
            $why = if ($null -eq $wanted) {
                $ads = if ($null -ne $tp -and -not [string]::IsNullOrWhiteSpace($tp.adsError)) { " (ADS $($tp.adsError))" } else { '' }
                "the target platform is not readable$ads and -Platform was not given"
            } else { 'the active solution platform is not readable' }
            $hint = Get-TcErrorHint -Code 'PLATFORM_UNKNOWN'
            if ($null -ne $hint -and $null -ne $tp -and -not [string]::IsNullOrWhiteSpace($tp.adsError)) { $hint = $hint.Replace('ADS 0x702', "ADS $($tp.adsError)") }
            $warn = "Enable-TcConfig: solution platform check skipped: $why; activating without it (a mismatch shows up as ACTIVATE_FAILED). $hint"
            Set-Variable -Name platformWarning -Value $warn -Scope 1
            Write-Warning $warn
            return $null
        }
        # Both must match: the solution platform name and the project platform the .tsproj is
        # built for under it (unreadable project platform: only the solution platform counts).
        $projOk = [string]::IsNullOrWhiteSpace([string]$sol.projectPlatform) -or ([string]$sol.projectPlatform -ieq $wanted)
        if (([string]$sol.platform -ieq $wanted) -and $projOk) { return $null }
        $solText = if ([string]::IsNullOrWhiteSpace([string]$sol.projectPlatform) -or ([string]$sol.projectPlatform -ieq [string]$sol.platform)) { "'$($sol.platform)'" } else { "'$($sol.platform)' (project platform '$($sol.projectPlatform)')" }

        $swFix = [System.Diagnostics.Stopwatch]::StartNew()
        if ($NoPlatformFix) {
            Add-TcStepRecord -Name 'platform-fix' -Ok $false -Watch $swFix -Detail "not done (-NoPlatformFix): solution $solText <> '$wanted' ($srcText)"
            $idText = if ([string]::IsNullOrWhiteSpace($TargetNetId)) { '<id>' } else { $TargetNetId }
            if ([string]$sol.platform -ieq $wanted) {
                # Same solution platform name, other project platform: switching cannot help
                # (Set-TcTarget -Platform would return the same), the project settings must change.
                $hint = Get-TcErrorHint -Code 'PLATFORM_PROJECT_MISMATCH'
                if ($null -ne $hint) { $hint = $hint.Replace('<id>', $idText).Replace('<platform>', $wanted) }
                Set-Variable -Name requestedProjectPlatform -Value $sol.projectPlatform -Scope 1
                return New-TcStepFailure -Message "Active solution platform '$($sol.platform)' has the target's name ($srcText) but its .tsproj is built for project platform '$($sol.projectPlatform)'. Activating would not build for a '$wanted' target; nothing was activated (-NoPlatformFix)." -Code 'PLATFORM_PROJECT_MISMATCH' -Hint $hint
            }
            # Read-only look at '<configuration>|<wanted>': when its .tsproj is built for another
            # project platform, Set-TcTarget -Platform would only return PLATFORM_PROJECT_MISMATCH,
            # so say that now. Unreadable -> the plain PLATFORM_MISMATCH below.
            $confNow = if ([string]::IsNullOrWhiteSpace($sol.configuration)) { 'Release' } else { [string]$sol.configuration }
            $mapNote = $null
            try {
                $res = Resolve-TcPlatformTarget -Configs @(Get-TcSolutionConfigurations) -Platform $wanted -Configuration $confNow
                # #110 N4: an unreliable map is named in the PLATFORM_MISMATCH hint below too
                $mapNote = Get-TcPlatformMapHintNote -Reliable $res.PlatformMapReliable -Reason $res.PlatformMapReason -Code $res.PlatformMapCode
                if (@($res.Candidates).Count -gt 0) {
                    $pc = Test-TcCandidateProjects -Candidates $res.Candidates -Platform $wanted
                    if ($pc.ProjectCheck -eq 'mismatch') {
                        $e = New-TcProjectMismatchError -SameConfig $res.SameConfig -Platform $wanted -Configuration $confNow -BadText $pc.BadText
                        Set-Variable -Name requestedProjectPlatform -Value $pc.RequestedProjectPlatform -Scope 1
                        Set-Variable -Name platformMap -Value $res.PlatformMap -Scope 1
                        Set-Variable -Name platformMapReliable -Value $res.PlatformMapReliable -Scope 1
                        Set-Variable -Name platformMapReason -Value $res.PlatformMapReason -Scope 1
                        $h = ([string]$e.hint).Replace('<id>', $idText)
                        return New-TcStepFailure -Message "Active solution platform $solText differs from '$wanted' ($srcText), and switching would not help: $([string]$e.message) (-NoPlatformFix: nothing was activated.)" -Code 'PLATFORM_PROJECT_MISMATCH' -Hint $h
                    }
                }
            }
            catch { Write-Verbose "Enable-TcConfig: project platform look-up skipped ($($_.Exception.Message))" }
            $hint = Get-TcErrorHint -Code 'PLATFORM_MISMATCH'
            if ($null -ne $hint) { $hint = $hint.Replace('<id>', $idText).Replace('<platform>', $wanted) }
            if ($null -ne $mapNote) { $hint = "$hint $mapNote" }
            return New-TcStepFailure -Message "Active solution platform $solText differs from '$wanted' ($srcText). ActivateConfiguration() would fail with 'Check config failed!'; nothing was activated (-NoPlatformFix)." -Code 'PLATFORM_MISMATCH' -Hint $hint
        }

        $conf = if ([string]::IsNullOrWhiteSpace($sol.configuration)) { 'Release' } else { [string]$sol.configuration }
        $srcArg = if ($null -ne $tp -and $wanted -eq [string]$tp.targetPlatform) { $srcText } else { $null }
        $r = Set-TcSolutionPlatform -Platform $wanted -Configuration $conf -PlatformSource $srcArg
        # #67: the build selection is reported on success and failure; BUILD_SELECTION_CHANGED /
        # BUILD_SELECTION_UNKNOWN stop below like any failed switch (no Build, no Activate)
        Set-Variable -Name buildSelection -Value $r.buildSelection -Scope 1
        Set-Variable -Name buildSelectionChanges -Value @($r.buildSelectionChanges) -Scope 1
        Set-Variable -Name platformRestored -Value $r.restored -Scope 1
        $swp = $r.PSObject.Properties['stateWarning']
        if ($null -ne $swp -and -not [string]::IsNullOrWhiteSpace([string]$swp.Value)) {
            # BUILD_REQUIRED only in memory (state file not writable): reported on the success AND
            # the failure path (a failed switch that could not be undone records it too), still
            # enforced in this process
            Set-Variable -Name platformWarning -Value ([string]$swp.Value) -Scope 1
        }
        if (-not $r.success) {
            Set-Variable -Name platformMap -Value $r.platformMap -Scope 1
            Set-Variable -Name platformMapReliable -Value $r.platformMapReliable -Scope 1
            Set-Variable -Name platformMapReason -Value $r.platformMapReason -Scope 1
            # projectPlatform stays the ACTIVE one (unchanged / restored); the one under the
            # requested solution platform goes to requestedProjectPlatform.
            if (-not [string]::IsNullOrWhiteSpace([string]$r.projectPlatform)) { Set-Variable -Name projectPlatform -Value $r.projectPlatform -Scope 1 }
            Set-Variable -Name requestedProjectPlatform -Value $r.requestedProjectPlatform -Scope 1
            Add-TcStepRecord -Name 'platform-fix' -Ok $false -Watch $swFix -Detail "$solText -> '$wanted' ($srcText) failed: $([string]$r.error.message)"
            $code = if ([string]::IsNullOrWhiteSpace([string]$r.error.code)) { 'PLATFORM_SET_FAILED' } else { [string]$r.error.code }
            $hp = $r.error.PSObject.Properties['hint']
            $hint = if ($null -ne $hp) { [string]$hp.Value } else { $null }
            if ($null -ne $hint) { $hint = $hint.Replace('<id>', $(if ([string]::IsNullOrWhiteSpace($TargetNetId)) { '<id>' } else { $TargetNetId })) }
            return New-TcStepFailure -Message "Automatic solution platform switch to '$wanted' ($srcText) failed: $([string]$r.error.message)" -Code $code -Hint $hint
        }
        Set-Variable -Name solutionPlatform -Value $r.platform -Scope 1
        Set-Variable -Name projectPlatform -Value $r.projectPlatform -Scope 1
        Set-Variable -Name platformFixed -Value $true -Scope 1
        Add-TcStepRecord -Name 'platform-fix' -Ok $true -Watch $swFix -Detail "$solText -> $($r.platform) (project platform $($r.projectPlatform); $srcText, configuration $($r.configuration))"

        # The PLC output of the old platform must not be activated: same build as Build-TcProject.
        $swBuild = [System.Diagnostics.Stopwatch]::StartNew()
        $b = Build-TcProject -ModalScanTimeoutSec $ModalScanTimeoutSec
        $bsw = if ($null -ne $b.data) { $b.data.PSObject.Properties['stateWarning'] } else { $null }
        if ($null -ne $bsw -and -not [string]::IsNullOrWhiteSpace([string]$bsw.Value)) {
            # keep both: the switch's and the build's state warning (review N6)
            $joined = if ([string]::IsNullOrWhiteSpace($platformWarning)) { [string]$bsw.Value }
                      elseif ($platformWarning -eq [string]$bsw.Value) { $platformWarning }
                      else { "$platformWarning | $([string]$bsw.Value)" }
            Set-Variable -Name platformWarning -Value $joined -Scope 1
        }
        if (-not $b.success) {
            Add-TcStepRecord -Name 'platform-fix-build' -Ok $false -Watch $swBuild -Detail ([string]$b.error.message)
            # The platform IS switched now: running Enable-TcConfig again would find the platforms
            # equal and skip this build, so the module keeps BUILD_REQUIRED until a COMPLETE build
            # (Build-TcProject data.completeBuild: coverageComplete and codeVerified = $true).
            $f = New-TcStepFailureFromResult -Result $b -Prefix "Build after the automatic platform switch to '$($r.platform)' failed (the solution platform stays switched; Enable-TcConfig refuses to activate until a complete Build-TcProject)" -DefaultCode 'BUILD_FAILED'
            $platHint = "The solution platform was switched to '$($r.platform)'. A complete Build-TcProject (data.completeBuild = true: coverageComplete and codeVerified = true) must succeed before Enable-TcConfig activates again (with unresolved libraries: install them in the XAE Library Manager first). $([string]$f.error.hint)".TrimEnd()
            $f.error | Add-Member -NotePropertyName 'hint' -NotePropertyValue $platHint -Force
            return $f
        }
        $verdict = Format-TcBuildVerdict -Data $b.data
        $cbp = $b.data.PSObject.Properties['completeBuild']
        if ($null -eq $cbp -or $cbp.Value -ne $true) {
            # #61: a successful build that does not prove the code compiled (codeVerified not true,
            # e.g. CODE_NOT_VERIFIED, a skipped PLC project) must never be activated. Build-TcProject
            # recorded BUILD_REQUIRED (unverified-build) and did not clear an earlier entry; refuse
            # here, before set-config, with the verdict in the message.
            Add-TcStepRecord -Name 'platform-fix-build' -Ok $false -Watch $swBuild -Detail "Build-TcProject after the platform switch succeeded ($($b.data.buildSec) s) but is not complete; $verdict"
            $wcs = @($(if ($null -ne $b.data.PSObject.Properties['warningCodes']) { $b.data.warningCodes } else { @() }))
            $cv = if ($null -eq $b.data.codeVerified) { 'null' } else { ([string]$b.data.codeVerified).ToLowerInvariant() }
            $msg = "Not activated: the build after the automatic platform switch to '$($r.platform)' succeeded but did not prove that the PLC code was compiled (codeVerified=$cv, warningCodes=[$($wcs -join ', ')]; $verdict). A build that is not complete (#61) is not activated, downloaded or started."
            # next step per cause (warningCodes / codeVerified / coverageComplete), then the general BUILD_REQUIRED hint
            $covp = $b.data.PSObject.Properties['coverageComplete']
            $nextSteps = @()
            if ($wcs -contains 'LIBRARY_UNRESOLVED') { $nextSteps += 'install the missing library (data.libraryErrorItems of Build-TcProject) in the XAE Library Manager first' }
            if ($wcs -contains 'PROJECT_SKIPPED_BY_CONFIGURATION') { $nextSteps += 'a PLC project was skipped by the active solution configuration (data.skippedProjects): tick Build for it in the Configuration Manager' }
            if ($wcs -contains 'CODE_NOT_VERIFIED') {
                if ($null -eq $b.data.codeVerified -and [string]$b.data.errorListError -eq 'ERRORLIST_INCOMPLETE') { $nextSteps += 'the Error List was read only in part (data.missingRows / data.errorListScope of Build-TcProject): set the Error List scope filter to Entire Solution, turn on Errors / Warnings / Messages and clear its search box, then build again' }
                elseif ($null -eq $b.data.codeVerified) { $nextSteps += 'the Error List could not be read (data.errorListError of Build-TcProject): make it readable (Error List window open, English or zh-TW UI), then build again' }
                elseif ($wcs -notcontains 'PROJECT_SKIPPED_BY_CONFIGURATION' -and $null -ne $covp -and $covp.Value -ne $true) { $nextSteps += 'the solution has no PLC project that took part in the build: add one or build a solution with a PLC project' }
                else { $nextSteps += 'the Error List has code rows without a file/line (data.errorItems): fix or clear them' }
            }
            if ($nextSteps.Count -eq 0) { $nextSteps += 'read data.warningCodes / data.codeVerified / data.coverageComplete of Build-TcProject and fix what made the build incomplete' }
            $hint = "$(($nextSteps | ForEach-Object { $_.Substring(0,1).ToUpperInvariant() + $_.Substring(1) }) -join '; '). Then run Build-TcProject until data.completeBuild = true and retry Enable-TcConfig. $(Get-TcErrorHint -Code 'BUILD_REQUIRED')".TrimEnd()
            return New-TcStepFailure -Message $msg -Code 'BUILD_REQUIRED' -Hint $hint
        }
        Add-TcStepRecord -Name 'platform-fix-build' -Ok $true -Watch $swBuild -Detail "Build-TcProject after the platform switch succeeded ($($b.data.buildSec) s); $verdict"
        return $null
    }

    # Resolves the IDE target AmsNetId (ITcSysManager.GetTargetNetId, then the ADS session), $null when unknown.
    function Resolve-TcCycleNetId {
        $id = $null
        try { $id = Invoke-TcComRetry -OperationName 'GetTargetNetId' -ScriptBlock { $sm.GetTargetNetId() }; Save-TcIdeTargetNetId $id } catch { Write-Verbose "Enable-TcConfig: GetTargetNetId failed: $($_.Exception.Message)" }
        if ([string]::IsNullOrWhiteSpace($id)) { $id = $script:TcAdsAmsNetId }
        if ([string]::IsNullOrWhiteSpace($id)) { return $null }
        return [string]$id
    }

    # A platform switch (Set-TcTarget / platform-fix) or a build that was not a complete success
    # (#56), without a complete build since then. Platform switch: the PLC output may still be
    # that of the previous platform (inferred, not measured). Unverified build: Activate would
    # compile again without anybody checking the result (measured 2026-10-26, TcXaeShell 4024,
    # TwinCAT_Festo copy, local UmRT: activated + success after LIBRARY_UNRESOLVED). Code changed
    # (#65, Write-TcPouCode / Add-TcPou / ...): Activate would compile the change unchecked. The
    # hint names the recorded kinds and cmdlets (Get-TcBuildRequiredHint). A solution never built
    # or changed through the module has no entry and is not refused (known limit). Returns a
    # failure or $null.
    function Test-TcBuildRequired {
        $req = Get-TcBuildRequired
        if ($null -eq $req) { return $null }
        $at = if ([string]::IsNullOrWhiteSpace([string]$req.at)) { '' } else { " at $($req.at)" }
        $sln = if ([string]::IsNullOrWhiteSpace([string]$req.solution)) { 'unknown solution' } else { [string]$req.solution }
        # Why the last successful build of this session did not count (complete = coverageComplete
        # and codeVerified = true; an -AllowUnresolvedLibrary build never counts, #61).
        $last = ''
        $lv = $script:TcLastBuildVerdict
        if ($null -ne $lv -and -not $lv.completeBuild) {
            $last = " The last successful Build-TcProject ($($lv.at)) did not count as complete: $(Format-TcBuildVerdict -Data $lv)."
        }
        Add-TcStepRecord -Name 'build-required' -Ok $false -Watch ([System.Diagnostics.Stopwatch]::StartNew()) -Detail "$($req.reason)$at ($sln); no complete Build-TcProject since.$last"
        return New-TcStepFailure -Message "Not activated: $($req.reason)$at ($sln) and no complete Build-TcProject since; $(Get-TcBuildRequiredConsequence -Entry $req).$last" -Code 'BUILD_REQUIRED' -Hint (Get-TcBuildRequiredHint -Entry $req)
    }

    # "completeBuild=..., codeVerified=..., coverageComplete=..., warningCodes=[...]" of a
    # Build-TcProject result data / $script:TcLastBuildVerdict.
    function Format-TcBuildVerdict {
        param([object]$Data)
        $fmt = { param($v) if ($null -eq $v) { 'null' } else { ([string]$v).ToLowerInvariant() } }
        $wc = @()
        if ($null -ne $Data.PSObject.Properties['warningCodes']) { $wc = @($Data.warningCodes) }
        $cb = if ($null -ne $Data.PSObject.Properties['completeBuild']) { $Data.completeBuild } else { $null }
        "completeBuild=$(& $fmt $cb), codeVerified=$(& $fmt $Data.codeVerified), coverageComplete=$(& $fmt $Data.coverageComplete), warningCodes=[$($wc -join ', ')]"
    }

    # Failure of a nested cmdlet result: keep its code + hint
    function New-TcStepFailureFromResult {
        param([object]$Result, [string]$Prefix, [string]$DefaultCode)
        $code = $DefaultCode
        $hint = $null
        $msg = ''
        if ($null -ne $Result -and $null -ne $Result.error) {
            if (-not [string]::IsNullOrWhiteSpace($Result.error.code)) { $code = $Result.error.code }
            $msg = [string]$Result.error.message
            $hp = $Result.error.PSObject.Properties['hint']
            if ($null -ne $hp) { $hint = [string]$hp.Value }
        }
        New-TcStepFailure -Message "${Prefix}: $msg" -Code $code -Hint $hint
    }

    # RUNTIME_CRASHED from Set-TcSystemState: its crash data (lastError, lastState,
    # servicePidAtStart, runtimeName, unreachableMs) goes to data.runtimeCrash unchanged.
    function Add-TcRuntimeCrashData {
        param([object]$Result, [object]$StateResult)
        if ($null -eq $StateResult -or $null -eq $StateResult.error -or [string]$StateResult.error.code -ne 'RUNTIME_CRASHED') { return }
        if ($null -eq $Result.data) { return }
        $Result.data | Add-Member -NotePropertyName 'runtimeCrash' -NotePropertyValue $StateResult.data -Force
    }

    # #114 N2: why a Set-TcSystemState result has no read-back state: 'runtime-gone' (RUNTIME_CRASHED),
    # 'unreachable' (its last read failed), else $null. Kept in the block Enable-TcConfig records.
    function Get-TcReadbackNote {
        param([object]$StateResult)
        if ($null -eq $StateResult) { return $null }
        if ($null -ne $StateResult.error -and [string]$StateResult.error.code -eq 'RUNTIME_CRASHED') { return 'runtime-gone' }
        if ($null -eq $StateResult.data) { return $null }
        foreach ($n in @('readbackState', 'currentState')) {
            $p = $StateResult.data.PSObject.Properties[$n]
            if ($null -ne $p -and -not [string]::IsNullOrWhiteSpace([string]$p.Value)) { return $(if ([string]$p.Value -eq 'Unreachable') { 'unreachable' } else { $null }) }
        }
        $null
    }

    # readbackState (else currentState) of a Set-TcSystemState result, $null when there is none
    function Get-TcReadbackState {
        param([object]$StateResult)
        if ($null -eq $StateResult -or $null -eq $StateResult.data) { return $null }
        # the runtime is gone: its last value seen before is not a read-back state (side finding 2)
        if ($null -ne $StateResult.error -and [string]$StateResult.error.code -eq 'RUNTIME_CRASHED') { return $null }
        foreach ($n in @('readbackState', 'currentState')) {
            $p = $StateResult.data.PSObject.Properties[$n]
            # #114: 'Unreachable' (the last read failed) is not a read-back state either
            if ($null -ne $p -and -not [string]::IsNullOrWhiteSpace([string]$p.Value)) { return $(if ([string]$p.Value -eq 'Unreachable') { $null } else { [string]$p.Value }) }
        }
        $null
    }

    # ------------------------------------------------------------------
    # Activate only (no -Force): behaviour unchanged
    # ------------------------------------------------------------------
    if (-not $Force) {
        $netId = Resolve-TcCycleNetId
        $fail = Invoke-TcPlatformCheck -TargetNetId $netId
        if ($null -ne $fail) { return $fail }
        $fail = Test-TcBuildRequired
        if ($null -ne $fail) { return $fail }
        $fail = Test-TcStepModalDialog -Name 'activate'
        if ($null -ne $fail) { return $fail }
        Read-TcIdeMemoryBeforeActivate
        $failedBefore = Read-TcLastBuildInfo
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $inflight = Enter-TcLifecycleInflight -Command 'Enable-TcConfig' -AmsNetId $netId -RequestedState 'Activated' -Step 'activate'
        $runtimeChangeSent = $true
        $activateSent = $true
        try {
            Invoke-TcActivateWithDeadline -TimeoutSec $ActivateTimeoutSec -AmsNetId $netId
            $dialogsSeen = @(Get-TcActivateDialogsSeen)
            $dialogsDropped = Get-TcActivateDialogsDropped
        }
        catch {
            $dialogsSeen = @(Get-TcActivateDialogsSeen)
            $dialogsDropped = Get-TcActivateDialogsDropped
            Add-TcStepRecord -Name 'activate' -Ok $false -Watch $sw -Detail $_.Exception.Message
            $mapped = ConvertTo-TcAdsErrorCode -InputObject $_
            $code = if ($_.Exception.Message -match 'IDE_CRASHED') { 'IDE_CRASHED' } elseif ($_.Exception.Message -match '^ACTIVATE_TIMEOUT') { 'ACTIVATE_TIMEOUT' } elseif ($null -ne $mapped) { $mapped.Code } else { 'ACTIVATION_FAILED' }
            $hint = if ($code -eq 'ACTIVATE_TIMEOUT') { Get-TcErrorHint -Code 'ACTIVATE_TIMEOUT' } elseif ($null -ne $mapped) { $mapped.Hint } else { $null }
            $res = New-TcStepFailure -Message "Activation failed: $($_.Exception.Message)" -Code $code -Hint $hint
            if ($code -eq 'ACTIVATE_TIMEOUT' -and $null -ne $script:TcLastActivateDiagnostics) {
                $res.data | Add-Member -NotePropertyName 'activateDiagnostics' -NotePropertyValue $script:TcLastActivateDiagnostics -Force
            }
            return $res
        }
        $checkFail = Get-TcActivateCheckFailure -FailedBefore $failedBefore
        if ($null -ne $checkFail) {
            Add-TcStepRecord -Name 'activate' -Ok $false -Watch $sw -Detail $checkFail.Message
            return New-TcStepFailure -Message $checkFail.Message -Code 'ACTIVATE_FAILED' -Hint $checkFail.Hint
        }
        $activated = $true
        Add-TcStepRecord -Name 'activate' -Ok $true -Watch $sw -Detail (Get-TcActivateDoneDetail)
        $fail = Test-TcBootPackage -TargetNetId $netId
        if ($null -ne $fail) { return $fail }

        $data = Get-TcCycleData
        $data | Add-Member -NotePropertyName 'message' -NotePropertyValue 'Configuration activated. Call with -Force to restart TwinCAT, download and start the PLC.'
        return New-TcResult -Success $true -Data $data
    }

    # ------------------------------------------------------------------
    # Full gated cycle (-Force)
    # ------------------------------------------------------------------
    # One overall deadline (set after the platform check below): each wait gets the
    # remaining budget (min 1 s).

    function Get-TcRemainingSec {
        $left = [int][Math]::Ceiling(($deadline - (Get-Date)).TotalSeconds)
        if ($left -lt 1) { 1 } else { $left }
    }

    # Returns a failure result when the deadline has passed before step $Name starts, else $null.
    function Test-TcCycleDeadline {
        param([string]$Name)
        if ((Get-Date) -lt $deadline) { return $null }
        Add-TcStepRecord -Name $Name -Ok $false -Watch ([System.Diagnostics.Stopwatch]::StartNew()) -Detail "not started: -TimeoutSec $TimeoutSec s budget exhausted"
        New-TcStepFailure -Message "Enable-TcConfig -Force exceeded -TimeoutSec $TimeoutSec s before step '$Name'." -Code 'CYCLE_TIMEOUT'
    }

    # Resolve AmsNetId (same source as Set-TcSystemState, then the cached ADS session)
    $netId = Resolve-TcCycleNetId
    if ([string]::IsNullOrWhiteSpace($netId)) {
        return New-TcStepFailure -Message 'AmsNetId could not be determined from the IDE target or a previous Connect-TcAds.' -Code 'AMS_NETID_REQUIRED'
    }
    # Solution platform vs target platform (may switch + rebuild; not part of -TimeoutSec)
    $fail = Invoke-TcPlatformCheck -TargetNetId $netId
    if ($null -ne $fail) { return $fail }
    $fail = Test-TcBuildRequired
    if ($null -ne $fail) { return $fail }
    # S-B (#68 review 2): a -PlcProjectPath that names no PLC project is refused before anything
    # is changed (PLC_PROJECT_NOT_FOUND, no lifecycle block). A list that cannot be read here is
    # resolved after set-run as before.
    if (@($PlcProjectPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        $preList = $null
        try { $preList = @(Get-TcPlcProjectList -SysManager $sm) } catch { $preList = $null; Write-Verbose "Enable-TcConfig: PLC project list not readable before set-config ($($_.Exception.Message))" }
        if ($null -ne $preList) {
            foreach ($spec in $PlcProjectPath) {
                if ([string]::IsNullOrWhiteSpace($spec)) { continue }
                if ($null -eq (Find-TcPlcProject -List $preList -Spec $spec)) {
                    Add-TcStepRecord -Name 'plc-project' -Ok $false -Watch ([System.Diagnostics.Stopwatch]::StartNew()) -Detail "'$spec' not found before set-config"
                    $names = (($preList | ForEach-Object { $_.name }) -join ', ')
                    return New-TcStepFailure -Message "PLC project '$spec' not found; nothing was changed. PLC projects: $(($preList | ForEach-Object { $_.projectPath }) -join ', ')" -Code 'PLC_PROJECT_NOT_FOUND' `
                        -Hint "Check the -PlcProjectPath name '$spec': it matches no PLC project of the solution (names: $names). Use one of these names or a tree path from Get-TcProjectTree, then call Enable-TcConfig again; nothing was changed, so no lifecycle block was recorded." 
                }
            }
        }
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)

    # 1. set-config
    $fail = Test-TcCycleDeadline -Name 'set-config'
    if ($null -ne $fail) { return $fail }
    # #42 review: modal check BEFORE the first runtime change. A dialog or an incomplete scan stops
    # here with the target untouched (no lifecycle block); the pre-activate gate below stays for a
    # dialog that comes up while set-config runs (that one does record a block).
    $fail = Test-TcStepModalDialog -Name 'set-config'
    if ($null -ne $fail) { return $fail }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # #236: one marker for the whole cycle (set-config .. verify); requestedState = the cycle's goal
    $inflight = Enter-TcLifecycleInflight -Command 'Enable-TcConfig' -AmsNetId $netId -RequestedState $requestedState -Step 'set-config .. verify'
    $runtimeChangeSent = $true
    $blockRequested = 'Config'
    # -State Config: Set-TcSystemState collects no stuck-in-Config diagnostics (#194, -State Run only)
    $r = Set-TcSystemState -State Config -AmsNetId $netId -TimeoutSec (Get-TcRemainingSec)
    $reachedState = Get-TcReadbackState -StateResult $r
    $reachedNote = Get-TcReadbackNote -StateResult $r
    if (-not $r.success) {
        # nit-3: Set-TcSystemState reports whether its WriteControl was called (data.requestSent);
        # without it (connect failed, ADS assembly missing, refused ...) nothing reached the runtime
        $rsp = if ($null -ne $r.data) { $r.data.PSObject.Properties['requestSent'] } else { $null }
        if ($null -eq $rsp -or $rsp.Value -ne $true) { $runtimeChangeSent = $false }
        Add-TcStepRecord -Name 'set-config' -Ok $false -Watch $sw -Detail ([string]$r.error.message)
        $res = New-TcStepFailureFromResult -Result $r -Prefix 'Failed to switch to Config' -DefaultCode 'CONFIG_SWITCH_FAILED'
        Add-TcRuntimeCrashData -Result $res -StateResult $r
        return $res
    }
    Add-TcStepRecord -Name 'set-config' -Ok $true -Watch $sw -Detail "system state $($r.data.currentState)"
    $blockRequested = 'Activated'

    # 2. activate
    $fail = Test-TcCycleDeadline -Name 'activate'
    if ($null -ne $fail) { return $fail }
    $fail = Test-TcStepModalDialog -Name 'activate'
    if ($null -ne $fail) { return $fail }
    Read-TcIdeMemoryBeforeActivate
    $failedBefore = Read-TcLastBuildInfo
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $activateSent = $true
    try {
        Invoke-TcActivateWithDeadline -TimeoutSec ([Math]::Min($ActivateTimeoutSec, (Get-TcRemainingSec))) -AmsNetId $netId
        $dialogsSeen = @(Get-TcActivateDialogsSeen)
        $dialogsDropped = Get-TcActivateDialogsDropped
    }
    catch {
        $dialogsSeen = @(Get-TcActivateDialogsSeen)
        $dialogsDropped = Get-TcActivateDialogsDropped
        Add-TcStepRecord -Name 'activate' -Ok $false -Watch $sw -Detail $_.Exception.Message
        $mapped = ConvertTo-TcAdsErrorCode -InputObject $_
        $code = if ($_.Exception.Message -match 'IDE_CRASHED') { 'IDE_CRASHED' } elseif ($_.Exception.Message -match '^ACTIVATE_TIMEOUT') { 'ACTIVATE_TIMEOUT' } elseif ($null -ne $mapped) { $mapped.Code } else { 'ACTIVATION_FAILED' }
        $hint = if ($code -eq 'ACTIVATE_TIMEOUT') { Get-TcErrorHint -Code 'ACTIVATE_TIMEOUT' } elseif ($null -ne $mapped) { $mapped.Hint } else { $null }
        $res = New-TcStepFailure -Message "Activation failed: $($_.Exception.Message)" -Code $code -Hint $hint
        if ($code -eq 'ACTIVATE_TIMEOUT' -and $null -ne $script:TcLastActivateDiagnostics) {
            $res.data | Add-Member -NotePropertyName 'activateDiagnostics' -NotePropertyValue $script:TcLastActivateDiagnostics -Force
        }
        return $res
    }
    # Check config failed silently (LastBuildInfo > 0): stop the cycle here like any failing step.
    $checkFail = Get-TcActivateCheckFailure -FailedBefore $failedBefore
    if ($null -ne $checkFail) {
        Add-TcStepRecord -Name 'activate' -Ok $false -Watch $sw -Detail $checkFail.Message
        return New-TcStepFailure -Message $checkFail.Message -Code 'ACTIVATE_FAILED' -Hint $checkFail.Hint
    }
    $activated = $true
    Add-TcStepRecord -Name 'activate' -Ok $true -Watch $sw -Detail (Get-TcActivateDoneDetail)

    # 2b. boot-package
    $fail = Test-TcBootPackage -TargetNetId $netId
    if ($null -ne $fail) { return $fail }

    # 3. set-run (Set-TcSystemState waits until port 10000 reports Run)
    $fail = Test-TcCycleDeadline -Name 'set-run'
    if ($null -ne $fail) { return $fail }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $runSent = $true
    $blockRequested = 'Run'
    # #194: the set-run failure gets data.diagnostics from New-TcRuntimeFailure below; the nested
    # Set-TcSystemState must not collect (and time) them a second time or change the hint
    $script:TcSystemStateSkipDiagnostics = $true
    try { $r = Set-TcSystemState -State Run -AmsNetId $netId -TimeoutSec (Get-TcRemainingSec) }
    finally { $script:TcSystemStateSkipDiagnostics = $false }
    $reachedState = Get-TcReadbackState -StateResult $r
    $reachedNote = Get-TcReadbackNote -StateResult $r
    if (-not $r.success) {
        Add-TcStepRecord -Name 'set-run' -Ok $false -Watch $sw -Detail ([string]$r.error.message)
        if ([string]$r.error.code -eq 'RUNTIME_CRASHED') {
            # the runtime is gone: no Error List / Boot package diagnostics (they would only add
            # time and could rewrite the code), pass code + hint + crash data on as they are
            $res = New-TcStepFailureFromResult -Result $r -Prefix 'Failed to switch to Run' -DefaultCode 'RUNTIME_CRASHED'
            Add-TcRuntimeCrashData -Result $res -StateResult $r
            return $res
        }
        $code = if ([string]::IsNullOrWhiteSpace([string]$r.error.code)) { 'RUN_SWITCH_FAILED' } else { [string]$r.error.code }
        $hp = if ($null -ne $r.error) { $r.error.PSObject.Properties['hint'] } else { $null }
        return New-TcRuntimeFailure -Message "Failed to switch to Run: $([string]$r.error.message)" -Code $code -Hint $(if ($null -ne $hp) { [string]$hp.Value } else { $null })
    }
    $restarted = $true
    Add-TcStepRecord -Name 'set-run' -Ok $true -Watch $sw -Detail "system state $($r.data.currentState) (sent $($r.data.sentAdsState), held $($r.data.readbackState))"

    # PLC projects of the solution (or -PlcProjectPath): name, tree path, ADS port
    try { $null = Get-TcSysManager -Refresh }
    catch {
        if ($_.Exception.Message -match 'IDE_CRASHED') {
            return New-TcStepFailure -Message ([string]$_.Exception.Message) -Code 'IDE_CRASHED'
        }
    }
    $allPlcs = @()
    try { $allPlcs = @(Get-TcPlcProjectList -SysManager (Get-TcSysManager)) }
    catch {
        if ($_.Exception.Message -match 'IDE_CRASHED|IDE_MODAL_DIALOG') { return New-TcStepFailureFromResult -Result (New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'PLC_PROJECT_NOT_FOUND' -MessagePrefix 'Reading the PLC projects failed') -Prefix 'PLC lookup' -DefaultCode 'PLC_PROJECT_NOT_FOUND' }
        Write-Verbose "Enable-TcConfig: PLC project list not readable ($($_.Exception.Message)); using port 851"
    }
    $selected = @()
    if (@($PlcProjectPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count -gt 0) {
        foreach ($spec in $PlcProjectPath) {
            if ([string]::IsNullOrWhiteSpace($spec)) { continue }
            $hit = Find-TcPlcProject -List $allPlcs -Spec $spec
            if ($null -eq $hit) {
                return New-TcStepFailure -Message "PLC project '$spec' not found. PLC projects: $(($allPlcs | ForEach-Object { $_.projectPath }) -join ', ')" -Code 'PLC_PROJECT_NOT_FOUND'
            }
            $selected += $hit
        }
    }
    else {
        # disabled PLC projects (ITcSmTreeItem.Disabled) are not activated: not logged in, not waited for
        $selected = @($allPlcs | Where-Object { -not $_.disabled })
        $skippedPlcs = @($allPlcs | Where-Object { $_.disabled } | ForEach-Object { $_.name })
        if ($skippedPlcs.Count -gt 0) { Write-Verbose "Enable-TcConfig: disabled PLC project(s) skipped: $($skippedPlcs -join ', ')" }
    }
    $plcs = @($selected | ForEach-Object {
        [PSCustomObject]@{
            name        = $_.name
            projectPath = $_.projectPath
            adsPort     = if ($null -ne $_.adsPort) { [int]$_.adsPort } else { 851 }
            loggedIn    = $false
            state       = $null
        }
    })
    if ($plcs.Count -eq 0) {
        # no PLC found under TIPC: keep the old single-PLC behaviour on port 851
        $plcs = @([PSCustomObject]@{ name = $null; projectPath = $null; adsPort = 851; loggedIn = $false; state = $null })
    }

    # 4. login (Enter-TcPlcOnline -LoginMode Regular: PLC_LOGIN_FLAGS REGULAR = 1, prompts answered by ITcAutomationSettings.SilentMode)
    if (-not $NoLogin) {
        $fail = Test-TcCycleDeadline -Name 'login'
        if ($null -ne $fail) { return $fail }
        # e.g. "Target system reports a fatal error" shown by the XAE after Activate
        $fail = Test-TcStepModalDialog -Name 'login'
        if ($null -ne $fail) { return $fail }
        # REGULAR (1) + global SilentMode: XAE decides (downloads when the runtime has no application,
        # otherwise attaches). Verified 2026-10-19 on an empty UmRT and on a re-deploy
        # (lifecycle-smoke 37/37 twice). FORCEDOWNLOAD | SILENT (260) also deployed to the
        # empty runtime, but on the following cycle ActivateConfiguration() blocked for
        # 250 s: the 32-bit XAE crashed (OutOfMemoryException in the CODESYS Visu engine,
        # Windows event 1026), unrelated to the login flag. Regular is used here.
        # Every PLC project is logged in on its own (multi-PLC solutions, #32).
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $loginDetails = @()
        foreach ($p in $plcs) {
            $fail = Test-TcCycleDeadline -Name 'login'
            if ($null -ne $fail) { return $fail }
            $tLogin = Get-TcRemainingSec
            # #354: the dialog scan right before Login() inside Enter-TcPlcOnline uses the same budget and deadline
            $script:TcLoginModalScan = @{ RetrySec = $ModalScanTimeoutSec; Deadline = $deadline; HintSuffix = (Get-TcCycleScanHintSuffix); Info = $null }
            $loginScan = $script:TcLoginModalScan
            try { $r = if ($null -ne $p.projectPath) { Enter-TcPlcOnline -LoginMode Regular -PlcProjectPath $p.projectPath -TimeoutSec $tLogin } else { Enter-TcPlcOnline -LoginMode Regular -TimeoutSec $tLogin } }
            finally { $script:TcLoginModalScan = $null }
            if ($null -ne $loginScan.Info) { Add-TcDialogScanRecord -Step "login:$($p.name)" -Info $loginScan.Info }
            if (-not $r.success) {
                Add-TcStepRecord -Name 'login' -Ok $false -Watch $sw -Detail "$($p.name): $([string]$r.error.message)"
                $res = New-TcStepFailureFromResult -Result $r -Prefix "PLC login/download of '$($p.name)' (port $($p.adsPort)) failed" -DefaultCode 'LOGIN_FAILED'
                if ([string]$r.error.code -eq 'MODAL_SCAN_INCOMPLETE' -and $null -ne $r.data) {
                    $res.data | Add-Member -NotePropertyName 'scanComplete' -NotePropertyValue $false -Force
                    $res.data | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue $r.data.modalScan -Force
                }
                return $res
            }
            # #232: loggedIn is the login state Enter-TcPlcOnline read back, never "Login() did not throw"
            $lp = if ($null -ne $r.data) { $r.data.PSObject.Properties['loggedIn'] } else { $null }
            if ($null -eq $lp -or $lp.Value -ne $true) {
                $lv = if ($null -eq $lp) { 'missing' } elseif ($null -eq $lp.Value) { 'unknown' } else { [string]$lp.Value }
                $detail = "$($p.name): login returned success but loggedIn read back $lv"
                Add-TcStepRecord -Name 'login' -Ok $false -Watch $sw -Detail $detail
                # New-TcStepFailure, not New-TcRuntimeFailure: the runtime-failure diagnostics may replace the
                # code (e.g. BOOT_PACKAGE_MISMATCH); this is a login readback failure and keeps LOGIN_FAILED + hint
                return New-TcStepFailure -Message "PLC login of '$($p.name)' (port $($p.adsPort)) not verified: $detail" -Code 'LOGIN_FAILED' -Hint (Get-TcErrorHint -Code 'LOGIN_FAILED')
            }
            $p.loggedIn = $true
            $loginDetails += "$($p.name):$($p.adsPort) $([string]$r.data.message)"
        }
        $loggedIn = $true
        Add-TcStepRecord -Name 'login' -Ok $true -Watch $sw -Detail ($loginDetails -join ' | ')
    }

    # 5. wait-plc-port: each PLC port reachable = program loaded
    $fail = Test-TcCycleDeadline -Name 'wait-plc-port'
    if ($null -ne $fail) { return $fail }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $portDetails = @()
    $noPortDetails = @()
    foreach ($p in $plcs) {
        $tPort = Get-TcRemainingSec
        if ($NoLogin) {
            # No download was done: only a boot project can bring the port up. Short probe, not an error.
            $tPort = [Math]::Min(10, $tPort)
        }
        $wait = Wait-TcAdsState -AmsNetId $netId -Port $p.adsPort -TargetState Any -TimeoutSec $tPort
        $p.state = $wait.State
        if (-not $wait.Reached) {
            $detail = "port $($p.adsPort) not reachable within $tPort s"
            if ($wait.LastError) { $detail += " (last error: $($wait.LastError))" }
            if ($NoLogin) { $noPortDetails += $detail; continue }
            Add-TcStepRecord -Name 'wait-plc-port' -Ok $false -Watch $sw -Detail $detail
            $plcState = $plcs[0].state
            return New-TcRuntimeFailure -Message "PLC program '$($p.name)' not loaded: $detail" -Code 'PLC_NOT_LOADED'
        }
        $portDetails += "port $($p.adsPort) state $($wait.State)"
    }
    $plcState = $plcs[0].state
    if ($portDetails.Count -eq 0 -and $NoLogin) {
        Add-TcStepRecord -Name 'wait-plc-port' -Ok $true -Watch $sw -Detail 'skipped (no PLC port, -NoLogin)'
    }
    else {
        $all = @($portDetails) + @($noPortDetails | ForEach-Object { "$_ (-NoLogin)" })
        Add-TcStepRecord -Name 'wait-plc-port' -Ok $true -Watch $sw -Detail ($all -join ', ')
    }

    # 6. set-plc-run + wait-plc-run, per PLC port
    $reconnectedInStep6 = $false
    if (-not $NoLogin) {
        foreach ($p in $plcs) {
            $port = [int]$p.adsPort
            $fail = Test-TcCycleDeadline -Name 'set-plc-run'
            if ($null -ne $fail) { return $fail }
            $sw = [System.Diagnostics.Stopwatch]::StartNew()

            # Use the module session only when it targets this NetId on this PLC port. A
            # session on port 10000 (or another NetId / PLC) would otherwise receive
            # WriteControl Run and restart TwinCAT itself / start the wrong target.
            $sessionIsPlc = (-not [string]::IsNullOrWhiteSpace($script:TcAdsAmsNetId)) -and
                            ($script:TcAdsPort -eq $port) -and
                            ($script:TcAdsAmsNetId -eq $netId)

            if ($sessionIsPlc) {
                $r = Set-TcPlcState -State Run -TimeoutSec (Get-TcRemainingSec)
                if (-not $r.success) {
                    Add-TcStepRecord -Name 'set-plc-run' -Ok $false -Watch $sw -Detail "port ${port}: $([string]$r.error.message)"
                    return New-TcStepFailureFromResult -Result $r -Prefix "Failed to start PLC '$($p.name)' (port $port)" -DefaultCode 'STATE_SET_FAILED'
                }
                $reconnectedInStep6 = $reconnectedInStep6 -or [bool]$script:TcAdsReconnected
                $note = if ([bool]$script:TcAdsReconnected) { ', module session auto-reconnected' } else { '' }
                Add-TcStepRecord -Name 'set-plc-run' -Ok $true -Watch $sw -Detail "WriteControl Run sent via module session ${netId}:${port}, state $($r.data.currentState)$note"  # tcauto-allow(writecontrol): step detail text, the call is Set-TcPlcState
            }
            else {
                $sessionDesc = if ([string]::IsNullOrWhiteSpace($script:TcAdsAmsNetId)) { 'none' } else { "$($script:TcAdsAmsNetId):$($script:TcAdsPort)" }
                $tmpClient = $null
                try {
                    $tmpClient = New-TcAdsClient -AmsNetId $netId -Port $port
                    $before = $tmpClient.ReadState()
                    if ([int]$before.AdsState -eq 0) {
                        Add-TcStepRecord -Name 'set-plc-run' -Ok $false -Watch $sw -Detail "port $port reports AdsState Invalid (no program)"
                        return New-TcRuntimeFailure -Message "PLC runtime port $port ('$($p.name)') reports AdsState Invalid - no PLC program has been downloaded." -Code 'PLC_NOT_LOADED'
                    }
                    if ([int]$before.AdsState -eq 5) {
                        # Boot project autostart already put the PLC in Run; WriteControl Run would
                        # answer ADS 0x712 "invalid state".
                        Add-TcStepRecord -Name 'set-plc-run' -Ok $true -Watch $sw -Detail "port $port already in Run (boot project autostart), WriteControl skipped"  # tcauto-allow(writecontrol): step detail text, nothing is sent here
                    }
                    else {
                        $runInfo = New-Object TwinCAT.Ads.StateInfo
                        $runInfo.AdsState = [Enum]::ToObject([TwinCAT.Ads.AdsState], 5)  # AdsState.Run
                        $runInfo.DeviceState = 0
                        $tmpClient.WriteControl($runInfo)  # tcauto-allow(writecontrol): step set-plc-run of the gated cycle; wait-plc-run and verify read it back
                        Add-TcStepRecord -Name 'set-plc-run' -Ok $true -Watch $sw -Detail "WriteControl Run sent via temporary ${netId}:${port} client (module session '$sessionDesc' untouched)"  # tcauto-allow(writecontrol): step detail text of the marked call above
                    }
                }
                catch {
                    Add-TcStepRecord -Name 'set-plc-run' -Ok $false -Watch $sw -Detail "Run via temporary ${netId}:${port} client failed: $($_.Exception.Message)"
                    $err = New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'STATE_SET_FAILED' -MessagePrefix "WriteControl Run on ${netId}:${port} failed"  # tcauto-allow(writecontrol): error message text of the marked call above
                    $hp = $err.error.PSObject.Properties['hint']
                    return New-TcRuntimeFailure -Message "Failed to start PLC '$($p.name)': $([string]$err.error.message)" -Code ([string]$err.error.code) -Hint $(if ($null -ne $hp) { [string]$hp.Value } else { $null })
                }
                finally {
                    if ($null -ne $tmpClient) { try { $tmpClient.Dispose() } catch { } }
                }
            }

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $tPlcRun = Get-TcRemainingSec
            $wait = Wait-TcAdsState -AmsNetId $netId -Port $port -TargetState Run -TimeoutSec $tPlcRun
            $p.state = $wait.State
            $plcState = $plcs[0].state
            if (-not $wait.Reached) {
                $detail = "PLC '$($p.name)' (port $port) did not reach Run within $tPlcRun s (last state: $($wait.State))"
                if ($wait.LastError) { $detail += " (last error: $($wait.LastError))" }
                Add-TcStepRecord -Name 'wait-plc-run' -Ok $false -Watch $sw -Detail $detail
                return New-TcRuntimeFailure -Message $detail -Code 'PLC_RUN_TIMEOUT'
            }
            Add-TcStepRecord -Name 'wait-plc-run' -Ok $true -Watch $sw -Detail "port $port state $($wait.State)"
        }
    }

    # 6b. verify: final readback of the system and every PLC port + modal dialog check
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # One read of port 10000 and every PLC port: @{ System; Plcs; Bad }; sets the state of each entry of $plcs.
    function Read-TcVerifyState {
        $sysState = $null
        $sysErr = $null
        $probe = $null
        try {
            $probe = New-TcAdsClient -AmsNetId $netId -Port 10000
            $sysState = $probe.ReadState().AdsState.ToString()
        }
        catch { $sysErr = $_.Exception.Message }
        finally { if ($null -ne $probe) { try { $probe.Dispose() } catch { } } }
        $plcChecks = @()
        $bad = @()
        if ($sysState -ne 'Run') { $bad += "system (port 10000) $(if ($sysState) { $sysState } else { "unreachable: $sysErr" })" }
        foreach ($p in $plcs) {
            $st = $null
            $probe = $null
            try {
                $probe = New-TcAdsClient -AmsNetId $netId -Port ([int]$p.adsPort)
                $st = $probe.ReadState().AdsState.ToString()
            }
            catch { $st = $null }
            finally { if ($null -ne $probe) { try { $probe.Dispose() } catch { } } }
            $p.state = $st
            $plcChecks += [PSCustomObject]@{ name = $p.name; adsPort = $p.adsPort; state = $st }
            if (-not $NoLogin -and $st -ne 'Run') { $bad += "PLC '$($p.name)' port $($p.adsPort) $(if ($st) { $st } else { 'unreachable' })" }
        }
        @{ System = $sysState; Plcs = $plcChecks; Bad = $bad }
    }
    $vs = Read-TcVerifyState
    # #114 N1: an unreachable port 10000 is not a read-back state (empty, the note says why)
    $reachedState = $(if ($vs.System) { $vs.System } else { $null })
    $reachedNote = $(if ($vs.System) { $null } else { 'unreachable' })
    $plcState = $plcs[0].state
    # #42: success only after a COMPLETE scan found no dialog. One retry with a larger budget
    # before an incomplete scan fails the readback (the first scan may have paid a cold start).
    # The retry shares the one -TimeoutSec of the whole call: Min(-ModalScanTimeoutSec, remaining)
    # (#354: was Min(15, remaining)); under 1 s left the first (incomplete) result stands.
    $dlg = Find-TcCycleModalDialog -Step 'verify' -RetryAnyReason
    # #354: the scan can take more than a minute, so a good state is read once more after it and that read
    # decides; a state that was already bad before the scan stays the failure.
    if (@($vs.Bad).Count -eq 0) {
        $vs = Read-TcVerifyState
        $reachedState = $(if ($vs.System) { $vs.System } else { $null })
        $reachedNote = $(if ($vs.System) { $null } else { 'unreachable' })
        $plcState = $plcs[0].state
    }
    $sysState = $vs.System
    $plcChecks = @($vs.Plcs)
    $bad = @($vs.Bad)
    $dlgScanIncomplete = Test-TcModalScanIncomplete $dlg
    $dlgInfo = if ($null -ne $dlg -and -not $dlgScanIncomplete) { [PSCustomObject]@{ title = [string]$dlg.Title; text = [string]$dlg.Text } } else { $null }
    $onlyScanBad = ($bad.Count -eq 0 -and $dlgScanIncomplete)
    if ($dlgScanIncomplete) { $bad += "modal dialog scan incomplete ($([string]$dlg.Reason))" }
    elseif ($null -ne $dlg) { $bad += "modal dialog '$($dlg.Title)'" }
    $finalCheck = [PSCustomObject]@{ systemState = $sysState; plcs = $plcChecks; dialog = $dlgInfo; dialogScanComplete = (-not $dlgScanIncomplete); ok = ($bad.Count -eq 0) }
    if ($dlgScanIncomplete) { $finalCheck | Add-Member -NotePropertyName 'modalScan' -NotePropertyValue (ConvertTo-TcModalScanInfo -Scan $dlg) }
    if ($bad.Count -gt 0) {
        $detail = "final readback: $($bad -join ', ')"
        Add-TcStepRecord -Name 'verify' -Ok $false -Watch $sw -Detail $detail
        $verifyCode = if ($onlyScanBad) { 'MODAL_SCAN_INCOMPLETE' } else { 'RUNTIME_STATE_MISMATCH' }
        # the verify scan result is reused: no second dialog scan on top of the -TimeoutSec budget
        $verifyHint = if ($onlyScanBad) { "$(Get-TcErrorHint -Code 'MODAL_SCAN_INCOMPLETE') $(Get-TcCycleScanHintSuffix)" } else { $null }
        return New-TcRuntimeFailure -Message "Cycle steps reported success but the $detail." -Code $verifyCode -Hint $verifyHint -DialogScan $(if ($null -eq $dlg) { 'none' } else { $dlg })
    }
    Add-TcStepRecord -Name 'verify' -Ok $true -Watch $sw -Detail "system Run; $((($plcChecks | ForEach-Object { "port $($_.adsPort) $($_.state)" }) -join ', '))"

    # 7. reconnect the module ADS session that existed before the restart
    if ($reconnectedInStep6) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $reconnected = $true
        Add-TcStepRecord -Name 'reconnect' -Ok $true -Watch $sw -Detail 'already reconnected in step 6'
    }
    elseif ($wasConnected -and -not [string]::IsNullOrWhiteSpace($origNetId) -and $origPort -gt 0) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $state = Connect-TcAdsSession -AmsNetId $origNetId -Port $origPort
            $reconnected = $true
            Add-TcStepRecord -Name 'reconnect' -Ok $true -Watch $sw -Detail "ADS session ${origNetId}:${origPort} reconnected (state $state)"
        }
        catch {
            Add-TcStepRecord -Name 'reconnect' -Ok $false -Watch $sw -Detail $_.Exception.Message
            $err = New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'ADS_RECONNECT_FAILED' -MessagePrefix "ADS reconnect to ${origNetId}:${origPort} failed"
            return New-TcStepFailureFromResult -Result $err -Prefix 'Cycle completed but ADS reconnect failed' -DefaultCode 'ADS_RECONNECT_FAILED'
        }
    }

    $data = Get-TcCycleData
    $plcText = (($plcs | ForEach-Object { "port $($_.adsPort) $(if ($_.state) { $_.state } else { 'not present' })" }) -join ', ')
    $summary = if ($NoLogin) {
        if ($null -ne $plcState) { "Configuration activated, TwinCAT restarted, PLC port(s) reachable ($plcText, no login)." }
        else { "Configuration activated, TwinCAT restarted (no login; $plcText - no boot project)." }
    }
    else { "Configuration activated, TwinCAT restarted, program(s) downloaded, PLC state $plcText (verified by readback)." }
    $data | Add-Member -NotePropertyName 'message' -NotePropertyValue $summary
    New-TcResult -Success $true -Data $data
        }
        $cycleEnded = $true
    }
    catch {
        $cycleEnded = $true
        # #236 / #68: the request may have changed the runtime and nothing was read back
        if ($runtimeChangeSent) {
            $null = Set-TcLifecycleBlock -AmsNetId $netId -Command 'Enable-TcConfig' -ErrorCode 'UNHANDLED_EXCEPTION' -Message $_.Exception.Message `
                -RequestedState $blockRequested -ReachedState $reachedState -ReadbackNote $reachedNote -Step 'after the runtime-changing request (exception)'
        }
        throw
    }
    finally {
        # a stopped pipeline (Ctrl+C) skips catch but runs finally: same fail-closed record
        if (-not $cycleEnded -and $runtimeChangeSent) {
            $null = Set-TcLifecycleBlock -AmsNetId $netId -Command 'Enable-TcConfig' -ErrorCode 'INTERRUPTED' -Message 'Enable-TcConfig was stopped (pipeline stopped, e.g. Ctrl+C) after its runtime-changing request; nothing was read back.' `
                -RequestedState $blockRequested -ReachedState $reachedState -ReadbackNote $reachedNote -Step 'stopped after the runtime-changing request'
        }
        Exit-TcLifecycleInflight -Token $inflight
    }
    $cycleResult
}
