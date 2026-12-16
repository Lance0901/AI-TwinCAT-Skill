# #327: the clock of the call deadline. UTC when the module was loaded + a Stopwatch, so a system time that is set
# back (or forward) while a call runs does not move the deadline. Only compare it with values from this function.
$script:TcComClockBase = [DateTime]::UtcNow
$script:TcComClockWatch = [System.Diagnostics.Stopwatch]::StartNew()
function Get-TcComClockUtc {
    <#
    .SYNOPSIS
        Monotonic UTC DateTime for $script:TcComCallDeadline (#327).
    #>
    [CmdletBinding()]
    param()
    $script:TcComClockBase.Add($script:TcComClockWatch.Elapsed)
}

# #321 review r2 (M1): call deadline (DateTime of Get-TcComClockUtc) checked by Invoke-TcComRetry before every attempt; $null = none.
# Export-TcTreeItem / Remove-TcTreeItem set it for their own run (Set-TcComCallDeadline) and restore the old value.
$script:TcComCallDeadline = $null

# Busy / dead-RPC classification shared by Invoke-TcComRetry and the code that runs inside its
# script block and must not swallow these errors (Get-TcTreeItemDirectChild, #184 review).
$script:TcComBusyPattern = '0x80010001|RPC_E_CALL_REJECTED|0x8001010A|RPC_E_SERVERCALL_RETRYLATER'
$script:TcComBusyHResults = @([int64]0x80010001, [int64]0x8001010A)
$script:TcComDeadRpcPattern = '0x800706BE|0x800706BA|0x80010108|RPC_S_CALL_FAILED|RPC_S_SERVER_UNAVAILABLE|RPC_E_DISCONNECTED'
$script:TcComDeadRpcHResults = @([int64]0x800706BE, [int64]0x800706BA, [int64]0x80010108)

function Get-TcComRpcFailureKind {
    <#
    .SYNOPSIS
        { Busy; DeadRpc } of an exception: RPC_E_CALL_REJECTED / RPC_E_SERVERCALL_RETRYLATER (busy) or
        RPC_S_CALL_FAILED / RPC_S_SERVER_UNAVAILABLE / RPC_E_DISCONNECTED (dead RPC).
    .DESCRIPTION
        Walks the whole InnerException chain (MethodInvocationException wraps COMException) and matches
        the message ($script:TcComBusyPattern / TcComDeadRpcPattern) and the HResult.
    .PARAMETER Exception
        The exception to classify.
    #>
    [CmdletBinding()]
    param([Parameter()][AllowNull()][object]$Exception)
    $busy = $false
    $dead = $false
    $ex = $Exception
    while ($null -ne $ex) {
        $msg = try { [string]$ex.Message } catch { '' }
        if ($msg -match $script:TcComBusyPattern) { $busy = $true }
        if ($msg -match $script:TcComDeadRpcPattern) { $dead = $true }
        $hr = $ex.PSObject.Properties['HResult']
        if ($null -ne $hr -and $null -ne $hr.Value) {
            try {
                $v = ([int64]$hr.Value -band 0xFFFFFFFF)
                if ($script:TcComBusyHResults -contains $v) { $busy = $true }
                if ($script:TcComDeadRpcHResults -contains $v) { $dead = $true }
            }
            catch { }
        }
        $ex = try { $ex.InnerException } catch { $null }
    }
    [PSCustomObject]@{ Busy = $busy; DeadRpc = $dead }
}

function Test-TcComMustRethrow {
    <#
    .SYNOPSIS
        $true when an error caught inside an Invoke-TcComRetry script block must be rethrown, not skipped.
    .DESCRIPTION
        True for a busy or dead-RPC COM error (Get-TcComRpcFailureKind: Invoke-TcComRetry retries it or
        reports IDE_BUSY / IDE_CRASHED) and for an error Invoke-TcComRetry already classified
        (IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG / IDE_TIMEOUT).
    .PARAMETER ErrorRecord
        The caught error ($_).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$ErrorRecord)
    $ex = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception } else { $ErrorRecord }
    $msg = try { [string]$ex.Message } catch { '' }
    if ($msg -match 'IDE_BUSY|IDE_CRASHED|IDE_MODAL_DIALOG|IDE_TIMEOUT') { return $true }
    $k = Get-TcComRpcFailureKind -Exception $ex
    return ($k.Busy -or $k.DeadRpc)
}

function Invoke-TcComRetry {
    <#
    .SYNOPSIS
        Runs a COM/DTE call with exponential-backoff retry when the IDE reports busy,
        and a modal-dialog watchdog while the call is running.
    .DESCRIPTION
        Executes -ScriptBlock synchronously on the caller's thread (dynamic scoping:
        $sm, $dte, parameters ... of the caller are visible inside it). If it throws
        an exception whose message (or HResult) matches RPC_E_CALL_REJECTED
        (0x80010001) or RPC_E_SERVERCALL_RETRYLATER (0x8001010A), waits 1, 2, 4, 8,
        16 ... seconds and retries, up to -MaxRetries attempts in total. Any other
        exception is rethrown immediately.

        Watchdog: when the IDE process id is known ($script:TcIdeProcessId, set by
        Connect-TcIde) a background runspace scans the IDE for a modal dialog every
        2 s (same UI Automation scan as Find-TcIdeModalDialog). It only records what
        it sees in $script:TcLastModalDialog (@{ Title; Text; Kind; ReloadTarget; Hwnd;
        Buttons } via Add-TcDialogKind: Kind from Get-TcModalDialogKind, ReloadTarget 'file' /
        'project' for a reload prompt) - it never touches any window.
          - call failed + dialog seen  -> throws "IDE_MODAL_DIALOG: <Title> | <Text>"
          - call failed + ran longer than -TimeoutSec -> throws "IDE_TIMEOUT: ..."
          - call failed, busy exhausted -> throws "IDE_BUSY: ..."
          - call failed with RPC_S_CALL_FAILED (0x800706BE) / RPC_S_SERVER_UNAVAILABLE
            (0x800706BA) / RPC_E_DISCONNECTED (0x80010108) (or busy) and the IDE process
            no longer exists -> throws "IDE_CRASHED: ..." and resets the module IDE state
            ($script:TcIdeConnected, TcDte, TcSysManager, TcIdeProcessId, TcAutomationSettings,
            TcSilentMode, TcSilentModeOriginal) to disconnected; $script:TcLastIdeCrash records
            "<time> <original message>" for Assert-TcConnection. Only a failing Get-Process
            counts as "gone" (a throwing HasExited read is treated as alive)
          - call succeeded + dialog seen -> result returned, warning written
        Limitation: a DTE call that is blocked by a modal dialog (e.g. the XAE
        "Assertion Failed" box) does NOT return and cannot be interrupted from here;
        callers check Find-TcIdeModalDialog BEFORE issuing such calls.

        Internal variables are prefixed with __tc to avoid shadowing caller variables.
    .PARAMETER ScriptBlock
        The COM call(s) to execute.
    .PARAMETER MaxRetries
        Total number of attempts. Default 5.
    .PARAMETER OperationName
        Name used in verbose/error messages.
    .PARAMETER TimeoutSec
        Expected upper bound of the call. It cannot abort the synchronous call; when
        the call eventually fails after running longer than this, the error is
        reported as IDE_TIMEOUT. Default 120.
    .EXAMPLE
        $item = Invoke-TcComRetry -OperationName 'LookupTreeItem' -ScriptBlock { Write-Output -NoEnumerate $sm.LookupTreeItem('TIPC') }
        COM objects that are enumerable (tree items) must be emitted with
        Write-Output -NoEnumerate or ,$x inside the script block, otherwise they are
        unrolled into their children before this wrapper sees them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [scriptblock]$ScriptBlock,

        [Parameter()]
        [ValidateRange(1, 20)]
        [int]$MaxRetries = 5,

        [Parameter()]
        [string]$OperationName = 'COM call',

        [Parameter()]
        [ValidateRange(1, 86400)]
        [int]$TimeoutSec = 120
    )

    # #241: first backoff from $script:TcComRetryDelayMs (1000 = 1 s, clamped to 0..1000 so it never waits longer; only unit tests lower it)
    $__tcDelayMs = 1000
    if ($null -ne $script:TcComRetryDelayMs) { try { $__tcDelayMs = [Math]::Min(1000, [Math]::Max(0, [int]$script:TcComRetryDelayMs)) } catch { $__tcDelayMs = 1000 } }
    $__tcStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

    # --- watchdog (only when the IDE pid is known; never fails the call) ---
    $script:TcLastModalDialog = $null
    $__tcSync = $null
    $__tcWatchPs = $null
    $__tcWatchRs = $null
    $__tcIdePid = 0
    if ($null -ne $script:TcIdeProcessId) { try { $__tcIdePid = [int]$script:TcIdeProcessId } catch { $__tcIdePid = 0 } }
    if ($__tcIdePid -gt 0 -and $null -ne $script:TcUiaDialogScan) {
        try {
            $__tcSync = [hashtable]::Synchronized(@{ Stop = $false; Dialog = $null; Error = $null })
            $__tcMainHwnd = [long]0
            if ($null -ne $script:TcIdeMainHwnd) { try { $__tcMainHwnd = [long]$script:TcIdeMainHwnd } catch { $__tcMainHwnd = 0 } }
            if ($__tcMainHwnd -eq 0) {
                # DTE.MainWindow.HWnd was 0 at connect time (fresh IDE); ask the process once and remember it.
                try { $__tcMainHwnd = [long](Get-Process -Id $__tcIdePid -ErrorAction Stop).MainWindowHandle } catch { $__tcMainHwnd = 0 }
                if ($__tcMainHwnd -ne 0) { $script:TcIdeMainHwnd = $__tcMainHwnd }
            }
            $__tcWatchRs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $__tcWatchRs.ApartmentState = [System.Threading.ApartmentState]::STA
            $__tcWatchRs.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
            $__tcWatchRs.Open()
            $__tcWatchPs = [PowerShell]::Create()
            $__tcWatchPs.Runspace = $__tcWatchRs
            $__tcWatchScript = @'
param($Sync, $ScanText, $TargetPid, $MainHwnd)
$scan = [scriptblock]::Create($ScanText)
# First scan after 2 s: short calls never pay for a UIA scan.
$next = [DateTime]::Now.AddSeconds(2)
while (-not $Sync.Stop) {
    if ([DateTime]::Now -ge $next) {
        try {
            $hit = & $scan $TargetPid $MainHwnd 500
            if ($null -ne $hit -and -not [string]::IsNullOrWhiteSpace([string]$hit.Title)) {
                $Sync.Dialog = @{ Title = [string]$hit.Title; Text = [string]$hit.Text }
                break
            }
        }
        catch { $Sync.Error = $_.Exception.Message }
        $next = [DateTime]::Now.AddSeconds(2)
    }
    Start-Sleep -Milliseconds 200
}
'@
            $null = $__tcWatchPs.AddScript($__tcWatchScript).AddArgument($__tcSync).AddArgument($script:TcUiaDialogScan.ToString()).AddArgument($__tcIdePid).AddArgument($__tcMainHwnd)
            $null = $__tcWatchPs.BeginInvoke()
        }
        catch {
            Write-Verbose "Invoke-TcComRetry [$OperationName]: watchdog not started ($($_.Exception.Message))"
            $__tcSync = $null
            if ($null -ne $__tcWatchPs) { try { $__tcWatchPs.Dispose() } catch { } }
            if ($null -ne $__tcWatchRs) { try { $__tcWatchRs.Dispose() } catch { } }
            $__tcWatchPs = $null
            $__tcWatchRs = $null
        }
    }

    try {
        $__tcLastError = $null
        for ($__tcAttempt = 1; $__tcAttempt -le $MaxRetries; $__tcAttempt++) {
            # #321 review r2 (M1): a call deadline set by the caller ($script:TcComCallDeadline, Get-TcComClockUtc) - no
            # attempt, first or retry, starts after it (the MCP bridge kills the call a fixed time later)
            if ($null -ne $script:TcComCallDeadline -and (Get-TcComClockUtc) -ge $script:TcComCallDeadline) {
                $__tcOrig = if ($null -ne $__tcLastError) { ", previous attempt: $__tcLastError" } else { '' }
                throw "CALL_DEADLINE_EXCEEDED: '$OperationName' not started (attempt $__tcAttempt) - the call deadline passed$__tcOrig"
            }
            try {
                # COM tree items (ITcSmTreeItem) expose _NewEnum, so PowerShell would unroll
                # them into their children on output. Callers emit COM objects with
                # Write-Output -NoEnumerate (or ,$x); here the collected result is passed on
                # unenumerated as well.
                $__tcResult = & $ScriptBlock
                if ($null -ne $__tcSync -and $null -ne $__tcSync.Dialog) {
                    $script:TcLastModalDialog = Add-TcDialogKind -Dialog $__tcSync.Dialog
                    Write-Warning "Invoke-TcComRetry [$OperationName]: a modal dialog was seen while the call ran ($($__tcSync.Dialog.Title)); the call still returned."
                }
                Write-Output -NoEnumerate $__tcResult
                return
            }
            catch {
                # Inspect the whole exception chain (MethodInvocationException wraps COMException)
                $__tcKind = Get-TcComRpcFailureKind -Exception $_.Exception
                $__tcIsBusy = $__tcKind.Busy
                $__tcIsDeadRpc = $__tcKind.DeadRpc

                # IDE process gone after an RPC failure -> the XAE crashed (e.g. 32-bit OutOfMemory).
                if (($__tcIsDeadRpc -or $__tcIsBusy) -and $__tcIdePid -gt 0) {
                    $__tcIdeGone = $false
                    # Only "no such process" counts as gone; a HasExited read that throws
                    # (access denied etc.) leaves the process treated as alive.
                    $__tcProc = $null
                    try { $__tcProc = Get-Process -Id $__tcIdePid -ErrorAction Stop }
                    catch { $__tcIdeGone = $true }
                    if (-not $__tcIdeGone -and $null -ne $__tcProc) {
                        try { if ($__tcProc.HasExited) { $__tcIdeGone = $true } } catch { }
                    }
                    if ($__tcIdeGone) {
                        $__tcOrigMsg = $_.Exception.Message
                        $__tcCrashMsg = [string]$__tcOrigMsg
                        if ($__tcCrashMsg.Length -gt 200) { $__tcCrashMsg = $__tcCrashMsg.Substring(0, 200) }
                        $script:TcLastIdeCrash = "$([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss')) $__tcCrashMsg"
                        $script:TcAutomationSettings = $null
                        $script:TcSilentMode = $false
                        $script:TcSilentModeOriginal = $null
                        $script:TcSilentOriginalUnknown = $false
                        $script:TcIdeConnected = $false
                        if ($null -ne $script:TcSysManager) { try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($script:TcSysManager) | Out-Null } catch { } }
                        if ($null -ne $script:TcDte) { try { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($script:TcDte) | Out-Null } catch { } }
                        $script:TcSysManager = $null
                        $script:TcDte = $null
                        $script:TcIdeProcessId = $null
                        $script:TcIdeStartTime = $null
                        $script:TcIdeSelectedBy = $null
                        $script:TcIdeMainHwnd = 0
                        throw "IDE_CRASHED: the IDE process (pid $__tcIdePid) no longer exists after '$OperationName' failed ($([int]$__tcStopwatch.Elapsed.TotalSeconds) s, original error: $__tcOrigMsg). The XAE crashed; module IDE state was reset."
                    }
                }

                $__tcDialog = $null
                if ($null -ne $__tcSync -and $null -ne $__tcSync.Dialog) { $__tcDialog = Add-TcDialogKind -Dialog $__tcSync.Dialog }
                if ($null -ne $__tcDialog) {
                    $script:TcLastModalDialog = $__tcDialog
                    $__tcText = [string]$__tcDialog.Text
                    if ($__tcText.Length -gt 200) { $__tcText = $__tcText.Substring(0, 200) }
                    throw "IDE_MODAL_DIALOG: $($__tcDialog.Title) | $__tcText (operation '$OperationName', original error: $($_.Exception.Message))"
                }

                if (-not $__tcIsBusy) {
                    if ($__tcStopwatch.Elapsed.TotalSeconds -gt $TimeoutSec) {
                        throw "IDE_TIMEOUT: '$OperationName' did not return within $TimeoutSec s (took $([int]$__tcStopwatch.Elapsed.TotalSeconds) s, original error: $($_.Exception.Message))"
                    }
                    throw
                }

                if ($__tcAttempt -ge $MaxRetries) {
                    throw "IDE_BUSY: '$OperationName' failed after $MaxRetries attempts - the IDE rejected the call (RPC_E_CALL_REJECTED 0x80010001). A modal dialog or license window is probably blocking the XAE. Original error: $($_.Exception.Message)"
                }

                Write-Verbose "Invoke-TcComRetry [$OperationName] attempt $__tcAttempt/$MaxRetries - IDE busy, retrying in $($__tcDelayMs / 1000) s..."
                $__tcLastError = $_.Exception.Message
                Start-Sleep -Milliseconds $__tcDelayMs
                $__tcDelayMs = $__tcDelayMs * 2
            }
        }
    }
    finally {
        if ($null -ne $__tcSync) {
            $__tcSync.Stop = $true
            if ($null -ne $__tcSync.Dialog -and $null -eq $script:TcLastModalDialog) { $script:TcLastModalDialog = Add-TcDialogKind -Dialog $__tcSync.Dialog }
        }
        if ($null -ne $__tcWatchPs) {
            # Never block on Stop(): a scan stuck inside UIA would hang the caller.
            try { $null = $__tcWatchPs.BeginStop($null, $null) } catch { }
            # Dispose after a short grace period so a normal loop exit is cleaned up
            # synchronously; a stuck scan is abandoned (its runspace is collected later).
            $__tcGrace = [DateTime]::Now.AddMilliseconds(500)
            while ($__tcWatchPs.InvocationStateInfo.State -eq 'Running' -and [DateTime]::Now -lt $__tcGrace) { Start-Sleep -Milliseconds 50 }
            if ($__tcWatchPs.InvocationStateInfo.State -ne 'Running') {
                try { $__tcWatchPs.Dispose() } catch { }
                if ($null -ne $__tcWatchRs) { try { $__tcWatchRs.Dispose() } catch { } }
            }
        }
    }
}
