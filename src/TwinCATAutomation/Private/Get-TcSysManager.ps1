function Get-TcSysManager {
    <#
    .SYNOPSIS
        Retrieves ITcSysManager from the current DTE connection.
    .DESCRIPTION
        Gets the ITcSysManager interface from the first TwinCAT project in the open solution.
        Returns $null if no TwinCAT project is loaded.
        Never throws for a crash / busy / modal dialog: it also returns $null then, and
        records the exception message in $script:TcLastSysManagerError so the caller can
        report the real cause via New-TcNoSysManagerResult instead of NO_PROJECT. The
        variable is cleared on every scan that completes without an exception.
    .PARAMETER Refresh
        Force re-scan of solution projects, clearing the cached ITcSysManager.
    .PARAMETER MaxRetries
        Attempts of the scan (Invoke-TcComRetry -MaxRetries). Default 5; 1 for a caller that
        polls under its own deadline (Reset-TcSolution readback, #135).
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [switch]$Refresh,

        [Parameter()]
        [ValidateRange(1, 20)]
        [int]$MaxRetries = 5
    )

    Assert-TcConnection

    if ($Refresh) {
        $script:TcSysManager = $null
        Write-Verbose 'Get-TcSysManager: cache cleared, re-scanning projects.'
    }

    if ($null -ne $script:TcSysManager) {
        return ,$script:TcSysManager
    }

    # Reset before each scan: a value is only kept when the scan below throws.
    $script:TcLastSysManagerError = $null

    try {
        # All DTE/COM access wrapped in Invoke-TcComRetry (IDE busy -> backoff retry)
        $sysManager = Invoke-TcComRetry -OperationName 'Scan solution projects' -MaxRetries $MaxRetries -ScriptBlock {
            $found = $null
            # Read-TcComValue: a plain property read gives $null without an error when the IDE is busy ("no TwinCAT project")
            $solution = Read-TcComValue -Object $script:TcDte -Name 'Solution'
            $projects = Read-TcComValue -Object $solution -Name 'Projects'
            $count = [int](Read-TcComValue -Object $projects -Name 'Count')
            if ($count -eq 0) {
                Write-Verbose 'Get-TcSysManager: No solution or no projects loaded.'
                return $null
            }

            # Find the TwinCAT project (iterate to find one with ITcSysManager)
            for ($i = 1; $i -le $count; $i++) {
                $project = $projects.Item($i)
                try {
                    $candidate = Read-TcComValue -Object $project -Name 'Object'
                    if ($null -ne $candidate) {
                        $found = $candidate
                        Write-Verbose "Get-TcSysManager: Found ITcSysManager in project '$($project.Name)'."
                        break
                    }
                }
                catch {
                    # IDE busy / dead RPC must bubble up so the retry wrapper can back off or detect a crash
                    if ($_.Exception.Message -match '0x80010001|RPC_E_CALL_REJECTED|0x8001010A|RPC_E_SERVERCALL_RETRYLATER|0x800706BE|0x800706BA|0x80010108') { throw }
                    # Not a TwinCAT project, continue
                    continue
                }
            }

            if ($null -eq $found) {
                Write-Verbose "Get-TcSysManager: Scanned $count project(s), none have ITcSysManager."
            }
            Write-Output -NoEnumerate $found
        }

        if ($null -ne $sysManager) {
            $script:TcSysManager = $sysManager
        }
        return ,$sysManager
    }
    catch {
        # Never throw (callers do `$sm = Get-TcSysManager` without try, and every cmdlet must
        # return a {success,error} result). Crash / busy / modal dialog are not "no TwinCAT
        # project", so keep the message for New-TcNoSysManagerResult to report the real code.
        $script:TcLastSysManagerError = [string]$_.Exception.Message
        Write-Verbose "Get-TcSysManager: Error scanning projects: $_"
        return $null
    }
}
