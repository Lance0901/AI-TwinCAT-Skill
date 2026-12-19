# The two Visual Studio options that make a build bring tool windows up (PR #332 round 3, A-3: a minimized VS2022 was restored and got
# the foreground on the FIRST BuildProject of a session, not on later ones; the screenshot after it shows the Error List with the 6
# errors in front). Tools > Options > Projects and Solutions > General:
#   ShowOutputWindowBeforeBuild  "Show Output window when build starts"
#   ShowTaskListAfterBuild       "Always show Error List if build finishes with errors"
# DTE.Properties('Environment', 'ProjectsAndSolution') (https://learn.microsoft.com/en-us/visualstudio/extensibility/internals/
# options-page-reference or the "Determining the names of property items on Options pages" list, page Environment / ProjectsAndSolution).
# 初判 (not reproduced on a visible minimized IDE by the author): the first build shows those windows because they are not on screen
# yet; showing a tool window restores the main frame. Build-TcProject turns both off for the build and puts the user's values back
# afterwards (read back), so the build does not touch the window. A host without the page (property read fails) is left as it is.
#
# Busy IDE (measured 2026-12-16, VS2022 hidden, first build after the start: RPC_E_CALL_REJECTED from here, IDE_BUSY without one retry): every step
# goes through Invoke-TcComRetry. Reading the user's values and each write are retried on their own: a retry of the whole function would read the
# 'false' it wrote itself as the user's value and never put the option back on.

$script:TcBuildAutoShowNames = @('ShowOutputWindowBeforeBuild', 'ShowTaskListAfterBuild')

function Get-TcProjectsAndSolutionProperties {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Dte)
    # DTE.Properties is a parameterized property: GetProperty with two arguments through IDispatch (read and written on VS2022 17,
    # 實測 2026-11-28); a unit-test mock has it as a script method
    if ($Dte -is [System.__ComObject]) { return , (Get-TcComMember -Object $Dte -Name 'Properties' -Arguments @('Environment', 'ProjectsAndSolution')) }
    return , ($Dte.Properties('Environment', 'ProjectsAndSolution'))
}

function Disable-TcBuildAutoShow {
    <#
    .SYNOPSIS
        Turns ShowOutputWindowBeforeBuild / ShowTaskListAfterBuild off for one build. Returns
        @{ read; before = @{ name = bool }; changed = @(names); error }; pass it to Restore-TcBuildAutoShow.
        Never throws (an RPC failure / dead IDE rethrows through Test-TcComMustRethrow, after the retries; what was
        already turned off is put back first, the caller has no state then).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Dte)
    $state = [PSCustomObject]@{ read = $false; before = [ordered]@{}; changed = @(); error = $null }
    try {
        # nothing is written in this block: reading again after a busy call is harmless
        $null = Invoke-TcComRetry -OperationName 'Read the build window options' -TimeoutSec 60 -ScriptBlock {
            $props = Get-TcProjectsAndSolutionProperties -Dte $Dte
            foreach ($n in $script:TcBuildAutoShowNames) {
                $item = Get-TcComMember -Object $props -Name 'Item' -Arguments @($n) -Method
                $state.before[$n] = [bool](Get-TcComMember -Object $item -Name 'Value')
            }
        }
        $state.read = $true
        foreach ($n in $script:TcBuildAutoShowNames) {
            if (-not $state.before[$n]) { continue }
            # noted before the write: when the call fails it is not known whether the IDE took it, and writing the old value back does no harm
            $state.changed = @($state.changed) + $n
            $null = Invoke-TcComRetry -OperationName "Turn $n off" -TimeoutSec 60 -ScriptBlock {
                $props = Get-TcProjectsAndSolutionProperties -Dte $Dte
                Set-TcComValue -Object (Get-TcComMember -Object $props -Name 'Item' -Arguments @($n) -Method) -Value $false
            }
        }
    }
    catch {
        if (Test-TcComMustRethrow -ErrorRecord $_) {
            $why = $_
            try { $null = Restore-TcBuildAutoShow -Dte $Dte -State $state } catch { Write-Warning "Build-TcProject: Visual Studio options $(@($state.changed) -join ', ') could not be set back ($($_.Exception.Message))" }
            throw $why
        }
        $state.error = $_.Exception.Message
    }
    return $state
}

function Restore-TcBuildAutoShow {
    <#
    .SYNOPSIS
        Writes back what Disable-TcBuildAutoShow changed and reads it back: @{ restored; changed; error }.
        restored = $true when nothing was changed or every changed option reads back its old value.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Dte, [AllowNull()]$State)
    $out = [PSCustomObject]@{ restored = $true; changed = @(); error = $null }
    if ($null -eq $State -or @($State.changed).Count -eq 0) { return $out }
    $out.changed = @($State.changed)
    try {
        # writes fixed values (State.before), so doing all of it again after a busy call changes nothing
        $null = Invoke-TcComRetry -OperationName 'Put the build window options back' -TimeoutSec 60 -ScriptBlock {
            $out.restored = $true
            $props = Get-TcProjectsAndSolutionProperties -Dte $Dte
            foreach ($n in @($State.changed)) {
                $item = Get-TcComMember -Object $props -Name 'Item' -Arguments @($n) -Method
                Set-TcComValue -Object $item -Value ([bool]$State.before[$n])
                if ([bool](Get-TcComMember -Object $item -Name 'Value') -ne [bool]$State.before[$n]) { $out.restored = $false }
            }
        }
    }
    catch {
        if (Test-TcComMustRethrow -ErrorRecord $_) { throw }
        $out.restored = $false
        $out.error = $_.Exception.Message
    }
    return $out
}

function Set-TcComValue {
    # Property.Value = <v> through IDispatch (a real COM object), ordinary assignment otherwise (unit-test mocks)
    param([Parameter(Mandatory)]$Object, $Value)
    if ($Object -is [System.__ComObject]) {
        [void][System.__ComObject].InvokeMember('Value', [Reflection.BindingFlags]::SetProperty, $null, $Object, @($Value))
        return
    }
    $Object.Value = $Value
}
