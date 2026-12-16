function Invoke-TcTestCycle {
    <#
    .SYNOPSIS
        Full test cycle: Build -> Activate -> Login -> Start -> Connect ADS -> Execute Tests -> Report -> Stop.
    .DESCRIPTION
        Correct order: Build → Activate (Config→Run) → Login(1)+Download → Start PLC → Connect ADS → Tests.
        ADS port 851 only becomes available AFTER Login+Download, so Connect ADS must come after Login.
    .PARAMETER TestCases
        Array of test case objects from New-TcTestCase.
    .PARAMETER SkipBuild
        Skip the build step (if already built).
    .PARAMETER KeepRunning
        Don't stop the PLC after tests complete.
    .NOTES
        No -AllowUnresolvedLibrary (#61): a build that does not prove the PLC code was compiled
        (codeVerified not true, e.g. unresolved libraries) is never activated, so the cycle
        stops at Build (LIBRARY_UNRESOLVED) or at Activate (BUILD_REQUIRED).
        A failing Activate returns ACTIVATION_FAILED (the Enable-TcConfig code is in the message),
        except RUNTIME_CRASHED (local UmRT process gone), which is returned as it is with
        data.runtimeCrash.
        Test cases that wait with the deprecated WaitMs: each result has data.warning (as
        Invoke-TcTest) and the report lists them in data.warnings ("<name>: <warning>").
        #68: the IDE is NOT reconnected after Activate (Connect-TcIde after Activate is a forbidden
        fallback, adapters/claude-code/SKILL.md): Enable-TcConfig -Force already refreshed the
        ITcSysManager reference and read back system Run and every PLC port (step verify), and the
        AmsNetId is the one cached before Activate (else data.amsNetId of Enable-TcConfig).
        While a lifecycle block exists for the target nothing runs (no Build either):
        LIFECYCLE_BLOCKED (data.lifecycleBlock); an ACTIVATION_FAILED whose Enable-TcConfig
        recorded a block carries it in data.lifecycleBlock.
        A failing PLC Run (step Run) or PLC Stop (step Stop) ends the cycle with success = false and
        that step's error code / hint / data.lifecycleBlock; the steps that did not run are listed
        in data.steps with success = $false and status 'NOT RUN'.
        #354: the login after Activate scans the IDE for a modal dialog like Enable-TcConfig does
        (5 s, then once more up to 60 s); scan and Login() share 300 s. A failing login ends the
        cycle too, but the PLC is NOT stopped: Enable-TcConfig -Force started it, data.plcState is
        its state read after the failure (port 851, $null = not readable), and the hint says how to
        go on without another TwinCAT restart.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [PSCustomObject[]]$TestCases,

        [Parameter()]
        [switch]$SkipBuild,

        [Parameter()]
        [switch]$KeepRunning
    )

    $cycleStart = [DateTime]::Now
    $steps = @()

    # Cache AmsNetId before Activate (which restarts TwinCAT and may invalidate COM references)
    $cachedAmsNetId = $null
    if ($null -ne $script:TcSysManager) {
        try { $cachedAmsNetId = $script:TcSysManager.GetTargetNetId() } catch { }
    }

    # #68: an unresolved failed postcondition on this target: run nothing (not even the build)
    $blockId = if (-not [string]::IsNullOrWhiteSpace($cachedAmsNetId)) { [string]$cachedAmsNetId } else { [string]$script:TcAdsAmsNetId }
    $blocked = Test-TcLifecycleBlock -AmsNetId $blockId -Command 'Invoke-TcTestCycle'
    if ($null -ne $blocked) { $blocked.data | Add-Member -NotePropertyName 'steps' -NotePropertyValue @() -Force; return $blocked }

    # Step 1: Build
    if (-not $SkipBuild) {
        $buildResult = Build-TcProject
        $steps += [PSCustomObject]@{ step = 'Build'; success = $buildResult.success }

        if (-not $buildResult.success) {
            # keep the Build error code + hint (LIBRARY_UNRESOLVED, BUILD_TIMEOUT, ...)
            $code = if ([string]::IsNullOrWhiteSpace([string]$buildResult.error.code)) { 'BUILD_FAILED' } else { [string]$buildResult.error.code }
            $hp = $buildResult.error.PSObject.Properties['hint']
            $buildHint = if ($null -ne $hp -and -not [string]::IsNullOrWhiteSpace([string]$hp.Value)) { [string]$hp.Value } else { Get-TcErrorHint -Code $code }
            $params = @{
                Success      = $false
                ErrorMessage = "Build failed: $($buildResult.error.message)"
                ErrorCode    = $code
                Data         = ([PSCustomObject]@{
                    steps       = $steps
                    buildErrors = $buildResult.data
                })
            }
            if (-not [string]::IsNullOrWhiteSpace($buildHint)) { $params['Hint'] = $buildHint }
            return New-TcResult @params
        }
    }

    # Step 2: Activate Configuration (Config → Activate → Run via ADS, no dialogs)
    $activateResult = Enable-TcConfig -Force
    $steps += [PSCustomObject]@{ step = 'Activate'; success = $activateResult.success }
    if (-not $activateResult.success) {
        # code stays ACTIVATION_FAILED; the Enable-TcConfig code (e.g. BUILD_REQUIRED) is in the message, its hint is kept.
        # Exception RUNTIME_CRASHED (local UmRT gone, task 1.8): passed on as it is, with data.runtimeCrash.
        $ahp = $activateResult.error.PSObject.Properties['hint']
        $aCode = [string]$activateResult.error.code
        $aData = [PSCustomObject]@{ steps = $steps }
        if ($aCode -eq 'RUNTIME_CRASHED' -and $null -ne $activateResult.data -and $null -ne $activateResult.data.PSObject.Properties['runtimeCrash']) {
            $aData | Add-Member -NotePropertyName 'runtimeCrash' -NotePropertyValue $activateResult.data.runtimeCrash
        }
        if ($null -ne $activateResult.data -and $null -ne $activateResult.data.PSObject.Properties['lifecycleBlock']) {
            $aData | Add-Member -NotePropertyName 'lifecycleBlock' -NotePropertyValue $activateResult.data.lifecycleBlock
        }
        $aParams = @{
            Success      = $false
            ErrorMessage = "Activation failed ($aCode): $($activateResult.error.message)"
            ErrorCode    = $(if ($aCode -eq 'RUNTIME_CRASHED' -or $aCode -eq 'LIFECYCLE_BLOCKED') { $aCode } else { 'ACTIVATION_FAILED' })
            Data         = $aData
        }
        if ($null -ne $ahp -and -not [string]::IsNullOrWhiteSpace([string]$ahp.Value)) { $aParams['Hint'] = [string]$ahp.Value }
        return New-TcResult @aParams
    }

    # No IDE reconnect after Activate (#68): Enable-TcConfig -Force refreshed the ITcSysManager
    # reference itself and its verify step read back system Run, so there is nothing to wait for.
    if ([string]::IsNullOrWhiteSpace($cachedAmsNetId) -and $null -ne $activateResult.data -and $null -ne $activateResult.data.PSObject.Properties['amsNetId']) {
        $cachedAmsNetId = [string]$activateResult.data.amsNetId
    }

    # Step 3: Login + Download (Login(1) under SilentMode, auto-downloads program)
    # This makes PLC port 851 available with symbols
    # #354: same dialog scan as the login inside Enable-TcConfig (its budget is gone by now): one retry, and the
    # scans share one deadline with Login(). Counted in the RunTestCycle timeout (mcp-server/test/tools.test.js).
    $loginBudgetSec = 300
    $script:TcLoginModalScan = @{ RetrySec = 60; Deadline = (Get-Date).AddSeconds($loginBudgetSec); HintSuffix = ''; Info = $null }
    try { $loginResult = Enter-TcPlcOnline }
    finally { $script:TcLoginModalScan = $null }
    $steps += [PSCustomObject]@{ step = 'Login'; success = $loginResult.success }
    if (-not $loginResult.success) {
        # The Enter-TcPlcOnline error code + hint are kept (BUILD_REQUIRED, PLC_PROJECT_AMBIGUOUS, ...), like the Build step.
        # #354: Enable-TcConfig left the PLC in Run. It is not stopped here (no tests ran, the user decides); the
        # result says so, and the hint starts with how to go on: a new cycle would restart TwinCAT once more.
        $steps += [PSCustomObject]@{ step = 'Tests'; success = $false; status = 'NOT RUN' }
        if (-not $KeepRunning) { $steps += [PSCustomObject]@{ step = 'Stop'; success = $false; status = 'NOT RUN' } }
        $plcNow = $null
        if (-not [string]::IsNullOrWhiteSpace($cachedAmsNetId)) {
            try {
                $now = Wait-TcAdsState -AmsNetId $cachedAmsNetId -Port 851 -TargetState Any -TimeoutSec 5
                if ($now.Reached) { $plcNow = [string]$now.State }
            }
            catch { Write-Verbose "Invoke-TcTestCycle: PLC state after the failed login not readable ($($_.Exception.Message))" }
        }
        $lData = [PSCustomObject]@{ plcState = $plcNow }
        if ($null -ne $loginResult.data) {
            foreach ($n in @('scanComplete', 'modalScan', 'dialogTitle', 'dialogText')) {
                $dp = $loginResult.data.PSObject.Properties[$n]
                if ($null -ne $dp) { $lData | Add-Member -NotePropertyName $n -NotePropertyValue $dp.Value }
            }
        }
        $fail = New-TcCycleStepFailure -StepResult $loginResult -Prefix 'Login failed' -DefaultCode 'LOGIN_FAILED' -Steps $steps -Data $lData
        $stateText = if ($plcNow -eq 'Run') { 'the PLC (port 851) is still in Run' }
                     elseif ($null -ne $plcNow) { "the PLC (port 851) reads $plcNow now" }
                     else { 'the PLC state (port 851) could not be read now, it was Run when Activate was verified' }
        $fail.error.message = "$($fail.error.message) Activate had restarted TwinCAT before; $stateText. No test ran and this command did not stop the PLC."
        $loginHint = ([string]$script:TcHintFragments['TESTCYCLE_LOGIN_FAILED'] + ' ' + [string]$fail.error.hint).Trim()
        $fail.error | Add-Member -NotePropertyName 'hint' -NotePropertyValue $loginHint -Force
        return $fail
    }

    # Step 4: Wait for PLC runtime port 851 to become reachable after Login+Download
    # (replaces blind sleep; port 851 only exists once the program is loaded)
    if (-not [string]::IsNullOrWhiteSpace($cachedAmsNetId)) {
        $waitPort = Wait-TcAdsState -AmsNetId $cachedAmsNetId -Port 851 -TargetState Any -TimeoutSec 30
        Write-Verbose "PLC port 851 wait: reached=$($waitPort.Reached) state=$($waitPort.State) elapsed=$($waitPort.ElapsedMs)ms"
    }
    else {
        Start-Sleep -Seconds 1  # No AmsNetId known: fall back to settle delay
    }

    # Step 5: Connect ADS (AFTER Login+Download — port 851 now has symbols)
    $adsParams = @{}
    if (-not [string]::IsNullOrWhiteSpace($cachedAmsNetId)) {
        $adsParams['AmsNetId'] = $cachedAmsNetId
    }
    $adsResult = Connect-TcAds @adsParams
    $steps += [PSCustomObject]@{ step = 'ConnectAds'; success = $adsResult.success }
    if (-not $adsResult.success) {
        return New-TcResult -Success $false `
            -ErrorMessage "ADS connection failed: $($adsResult.error.message)" `
            -ErrorCode 'ADS_CONNECT_FAILED' -Data ([PSCustomObject]@{ steps = $steps })
    }

    # Step 6: Start PLC via ADS, then poll port 851 until it reports Run
    $runResult = Set-TcPlcState -State Run
    $steps += [PSCustomObject]@{ step = 'Run'; success = $runResult.success }
    $runNetId = if (-not [string]::IsNullOrWhiteSpace($cachedAmsNetId)) { $cachedAmsNetId } else { $script:TcAdsAmsNetId }
    if (-not $runResult.success) {
        # #68: fail closed - no tests, no Stop; the step's code / hint / lifecycleBlock are kept
        $steps += [PSCustomObject]@{ step = 'Tests'; success = $false; status = 'NOT RUN' }
        if (-not $KeepRunning) { $steps += [PSCustomObject]@{ step = 'Stop'; success = $false; status = 'NOT RUN' } }
        return (New-TcCycleStepFailure -StepResult $runResult -Prefix 'PLC Run failed' -DefaultCode 'STATE_SET_FAILED' -Steps $steps)
    }
    if (-not [string]::IsNullOrWhiteSpace($runNetId)) {
        $waitRun = Wait-TcAdsState -AmsNetId $runNetId -Port 851 -TargetState Run -TimeoutSec 30
        Write-Verbose "PLC Run wait: reached=$($waitRun.Reached) state=$($waitRun.State) elapsed=$($waitRun.ElapsedMs)ms"
    }
    else {
        Start-Sleep -Milliseconds 500  # Let PLC initialize
    }

    # Step 7: Execute tests
    $testResults = @()
    $passed = 0
    $failed = 0

    foreach ($tc in $TestCases) {
        $result = Invoke-TcTest -TestCase $tc
        if ($result.success) {
            $testResults += $result.data
            if ($result.data.result -eq 'Pass') { $passed++ } else { $failed++ }
        }
        else {
            $errEntry = [PSCustomObject]@{
                name   = $tc.name
                result = 'Error'
                reason = $result.error.message
            }
            $tw = Get-TcWaitMsWarning -TestCase $tc
            if ($null -ne $tw) { $errEntry | Add-Member -NotePropertyName 'warning' -NotePropertyValue $tw }
            $testResults += $errEntry
            $failed++
        }
    }
    # WaitMs deprecation (task 1.8): each result carries its own warning; the report lists them once
    $warnings = @($testResults | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['warning'] -and -not [string]::IsNullOrWhiteSpace([string]$_.warning) } |
        ForEach-Object { "$($_.name): $($_.warning)" })

    # Step 8: Stop PLC (unless KeepRunning); a failed Stop fails the cycle (#68)
    $stopResult = $null
    if (-not $KeepRunning) {
        $stopResult = Set-TcPlcState -State Stop
        $steps += [PSCustomObject]@{ step = 'Stop'; success = [bool]$stopResult.success }
    }

    $cycleElapsed = ([DateTime]::Now - $cycleStart).TotalMilliseconds

    # Generate report
    $report = [PSCustomObject]@{
        timestamp  = $cycleStart.ToString('o')
        durationMs = [math]::Round($cycleElapsed)
        total      = $TestCases.Count
        passed     = $passed
        failed     = $failed
        steps      = $steps
        results    = $testResults
    }
    if ($warnings.Count -gt 0) { $report | Add-Member -NotePropertyName 'warnings' -NotePropertyValue $warnings }

    if ($null -ne $stopResult -and -not $stopResult.success) {
        return (New-TcCycleStepFailure -StepResult $stopResult -Prefix 'PLC Stop after the tests failed' -DefaultCode 'STATE_SET_FAILED' -Steps $steps -Data $report)
    }
    New-TcResult -Success ($failed -eq 0) -Data $report
}
