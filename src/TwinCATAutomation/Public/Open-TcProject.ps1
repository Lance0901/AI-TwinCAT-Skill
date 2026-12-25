function Open-TcProject {
    <#
    .SYNOPSIS
        Opens an existing TwinCAT solution file in the connected IDE.
    .DESCRIPTION
        Waits up to 90 s until the PLC tree and the SolutionContexts of all configurations are read completely
        (data.solutionContextsComplete, #363). Not by then: success with data.solutionLoadWarning.
    .PARAMETER Path
        Path to the .sln or .tsproj file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        return New-TcResult -Success $false -ErrorMessage "File not found: $Path" -ErrorCode 'FILE_NOT_FOUND'
    }

    $openSw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $script:TcDte.Solution.Open($Path)

        # Remembered for Reset-TcSolution (Solution.Close + reopen).
        $openedSln = try { [string]$script:TcDte.Solution.FullName } catch { '' }
        if ([string]::IsNullOrWhiteSpace($openedSln)) { $openedSln = (Resolve-Path -LiteralPath $Path).Path }
        $script:TcSolutionPath = try { Get-TcLongPath $openedSln } catch { $openedSln }
        # The IDE now has ANOTHER solution: update the #29 session record, or a later
        # Connect-TcIde would take this IDE for the previous solution while it is blocked.
        if ($null -ne $script:TcIdeProcessId) {
            Save-TcIdeSolutionRecord -ProcessId ([int]$script:TcIdeProcessId) -Solution $script:TcSolutionPath
            $null = Set-TcLaunchRecordSolutionOpened -ProcessId ([int]$script:TcIdeProcessId)   # PR #268 review S1
        }

        # Refresh ITcSysManager
        $script:TcSysManager = $null
        $sm = Get-TcSysManager

        # #363: Solution.Open returns before the solution can be read completely (MCP limit of this tool: 180 s)
        $load = Get-TcSolutionLoadWarning -SolutionPath $script:TcSolutionPath -TimeoutSec ([math]::Max(1, [math]::Min(90, 150 - [int]$openSw.Elapsed.TotalSeconds)))
        if ($null -ne $load.Crashed) { throw $load.Crashed }
        if ($null -eq $sm) { $sm = Get-TcSysManager }

        $data = [PSCustomObject]@{
            solution            = $script:TcDte.Solution.FullName
            sysManagerAvailable = ($null -ne $sm)
        }
        $data | Add-Member -NotePropertyName 'solutionContextsComplete' -NotePropertyValue $load.ContextsComplete
        if ($null -ne $load.Warning) { $data | Add-Member -NotePropertyName 'solutionLoadWarning' -NotePropertyValue $load.Warning }
        # #123: the record could not be updated (lock busy): say so, the old one is not used
        $recWarn = if ($null -ne $script:TcIdeProcessId) { Get-TcIdeSolutionRecordWarning -ProcessId ([int]$script:TcIdeProcessId) } else { $null }
        if ($null -ne $recWarn) { $data | Add-Member -NotePropertyName 'sessionRecordWarning' -NotePropertyValue $recWarn }
        New-TcResult -Success $true -Data $data
    }
    catch {
        New-TcResult -Success $false -ErrorMessage "Failed to open project: $_" -ErrorCode 'PROJECT_OPEN_FAILED'
    }
}
