<#
.SYNOPSIS
    Unified CLI entry point for TwinCATAutomation module.
.DESCRIPTION
    Routes operations to module cmdlets. Accepts operation name and JSON parameters,
    returns JSON output. Designed for AI tool integration.
.PARAMETER Operation
    The operation to execute (e.g., NewProject, ConnectIde, BuildProject).
.PARAMETER Params
    JSON string of parameters to pass to the operation.
.EXAMPLE
    pwsh Invoke-TwinCATAutomation.ps1 --operation ConnectIde --params '{"SolutionPath":"C:\\Projects\\MyProject\\MyProject.sln"}'
    (NewProject only works on an IDE with no solution open, otherwise SOLUTION_ALREADY_OPEN, #70.)
#>
param(
    [Parameter(Mandatory = $false)]
    [Alias('operation')]
    [string]$Op,

    [Parameter(Mandatory = $false)]
    [Alias('params')]
    [string]$P
)

$ErrorActionPreference = 'Stop'

# Import the module
$modulePath = Join-Path $PSScriptRoot 'src' 'TwinCATAutomation' 'TwinCATAutomation.psm1'
Import-Module $modulePath -Force

# Operation name to cmdlet mapping
$operationMap = @{
    # IDE Connection
    'ConnectIde'      = 'Connect-TcIde'
    'DisconnectIde'   = 'Disconnect-TcIde'
    'ResetSolution'   = 'Reset-TcSolution'
    'GetIdeInfo'      = 'Get-TcIdeInfo'
    'GetIdeModalDialog' = 'Get-TcIdeModalDialog'
    'GetAutomationVersion' = 'Get-TcAutomationVersion'
    'GetProjectVersion' = 'Get-TcProjectVersion'
    'CaptureOnlineView' = 'Get-TcOnlineScreenshot'
    'LintProject'     = 'Invoke-TcLintProject'
    'LintCandidate'   = 'Invoke-TcLintCandidate'
    'GetPackageInfo'  = 'Get-TcPackageInfo'
    'InstallPackage'  = 'Install-TcPackage'
    # Project Management
    'NewProject'      = 'New-TcProject'
    'OpenProject'     = 'Open-TcProject'
    'GetProjectTree'  = 'Get-TcProjectTree'
    'AddPou'          = 'Add-TcPou'
    'AddGvl'          = 'Add-TcGvl'
    'AddDut'          = 'Add-TcDut'
    'AddLibrary'      = 'Add-TcLibrary'
    'AddInterface'    = 'Add-TcInterface'
    'AddPouMember'    = 'Add-TcPouMember'
    # Library Manager (the modifying ones except AddPlaceholder default to DryRun)
    'GetLibraries'    = 'Get-TcLibraries'
    'AddPlaceholder'  = 'Add-TcLibraryPlaceholder'
    'RemoveReference' = 'Remove-TcLibraryReference'
    'InstallLibrary'  = 'Install-TcLibrary'
    'UninstallLibrary' = 'Uninstall-TcLibrary'
    'FreezePlaceholder' = 'Lock-TcLibraryPlaceholder'
    # PLC tasks and program calls (DryRun by default)
    'AddPlcTask'      = 'Add-TcPlcTask'
    'LinkProgramToTask' = 'Add-TcTaskProgram'
    'UnlinkProgramFromTask' = 'Remove-TcTaskProgram'
    # PLCopen XML (Import defaults to DryRun)
    'ExportPlcOpen'   = 'Export-TcPlcOpen'
    'ImportPlcOpen'   = 'Import-TcPlcOpen'
    # Library file and archives (write a file, the project is not changed)
    'SaveAsLibrary'   = 'Save-TcPlcLibrary'
    'SaveArchive'     = 'Save-TcArchive'
    # PLC Code
    'WritePouCode'    = 'Write-TcPouCode'
    'GetPouCode'      = 'Get-TcPouCode'
    # I/O Configuration
    'IoScan'          = 'Invoke-TcIoScan'
    'GetIoTree'       = 'Get-TcIoTree'
    'SetVariableLink' = 'Set-TcVariableLink'
    'RemoveVariableLink' = 'Remove-TcVariableLink'
    # NC axes (DryRun by default)
    'AddNcTask'       = 'Add-TcNcTask'
    'AddNcAxis'       = 'Add-TcNcAxis'
    'SetNcAxisParameter' = 'Set-TcNcAxisParameter'
    'LinkNcAxis'      = 'Connect-TcNcAxisToPlc'
    # TcCOM modules (the modifying ones default to DryRun)
    'AddTcComModule'  = 'Add-TcComModule'
    'GetTcComParameter' = 'Get-TcComModuleParameter'
    'SetTcComParameter' = 'Set-TcComModuleParameter'
    'SetTcComContext' = 'Set-TcComModuleContext'
    # Project variants (the modifying ones default to DryRun)
    'GetVariants'     = 'Get-TcProjectVariants'
    'SetVariantConfig' = 'Set-TcProjectVariantConfig'
    'SwitchVariant'   = 'Set-TcCurrentVariant'
    'SetIndependentFile' = 'Set-TcIndependentFile'
    # ADS routes (AddAdsRoute defaults to DryRun; there is no remove, see docs/troubleshooting.md)
    'GetAdsRoutes'    = 'Get-TcAdsRoutes'
    'FindAdsTargets'  = 'Find-TcAdsTarget'
    'AddAdsRoute'     = 'Add-TcAdsRoute'
    # Generic tree items (prefer the dedicated tools; the modifying ones default to DryRun)
    'LookupTreeItem'  = 'Get-TcTreeItem'
    'ProduceXml'      = 'Get-TcTreeItemXml'
    'CreateChild'     = 'New-TcTreeItem'
    'ConsumeXml'      = 'Set-TcTreeItemXml'
    'DeleteChild'     = 'Remove-TcTreeItem'
    'ExportChild'     = 'Export-TcTreeItem'
    'ImportChild'     = 'Import-TcTreeItem'
    # Build & Deploy
    'BuildProject'    = 'Build-TcProject'
    'CleanProject'    = 'Clear-TcProject'
    'CheckAllObjects' = 'Test-TcPlcProject'
    'GenerateBootProject' = 'New-TcBootProject'
    'GetBuildErrors'  = 'Get-TcBuildErrors'
    'SetTarget'       = 'Set-TcTarget'
    'EnableConfig'    = 'Enable-TcConfig'
    # Full lifecycle in one call; on MCP the composite RunLifecycle serves it (Export-ToolSchema.ps1 $excludedTools)
    'StartLifecycle'  = 'Start-TcLifecycle'
    'SendPlcProgram'  = 'Send-TcPlcProgram'
    # ADS Communication
    'ConnectAds'      = 'Connect-TcAds'
    'DisconnectAds'   = 'Disconnect-TcAds'
    'ReadVariable'    = 'Read-TcVariable'
    'WriteVariable'   = 'Write-TcVariable'
    'WatchVariable'   = 'Watch-TcVariable'
    'GetSymbols'      = 'Get-TcSymbols'
    # Runtime Control
    'GetPlcState'     = 'Get-TcPlcState'
    'SetPlcState'     = 'Set-TcPlcState'
    'PlcLogin'        = 'Enter-TcPlcOnline'
    'PlcLogout'       = 'Exit-TcPlcOnline'
    'GetSystemState'  = 'Get-TcSystemState'
    'SetSystemState'  = 'Set-TcSystemState'
    'ClearLifecycleBlock' = 'Clear-TcLifecycleBlock'
    # Field report (#78): offline, no GitHub call
    'ReportIssue'     = 'New-TcIssueReport'
    # Automated Testing
    'NewTestCase'     = 'New-TcTestCase'
    'RunTest'         = 'Invoke-TcTest'
    'RunTestCycle'    = 'Invoke-TcTestCycle'
    # Meta
    'ListOperations'  = $null
}

function Invoke-Operation {
    param([string]$OperationName, [string]$ParamsJson)

    if ([string]::IsNullOrWhiteSpace($OperationName)) {
        return New-TcResult -Success $false -ErrorMessage 'No operation specified. Use --operation <name>.' -ErrorCode 'NO_OPERATION'
    }

    if ($OperationName -eq 'ListOperations') {
        $ops = $operationMap.Keys | Where-Object { $_ -ne 'ListOperations' } | Sort-Object | ForEach-Object {
            [PSCustomObject]@{ operation = $_; cmdlet = $operationMap[$_] }
        }
        return New-TcResult -Success $true -Data $ops
    }

    if (-not $operationMap.ContainsKey($OperationName)) {
        return New-TcResult -Success $false -ErrorMessage "Unknown operation: $OperationName" -ErrorCode 'INVALID_OPERATION'
    }

    $cmdletName = $operationMap[$OperationName]
    $cmdParams = @{}

    if (-not [string]::IsNullOrWhiteSpace($ParamsJson)) {
        try {
            $parsed = $ParamsJson | ConvertFrom-Json
            $parsed.PSObject.Properties | ForEach-Object {
                $cmdParams[$_.Name] = $_.Value
            }
        }
        catch {
            return New-TcResult -Success $false -ErrorMessage "Invalid JSON params: $_" -ErrorCode 'INVALID_PARAMS'
        }
    }

    try {
        & $cmdletName @cmdParams
    }
    catch {
        New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'EXECUTION_ERROR'
    }
}

$result = Invoke-Operation -OperationName $Op -ParamsJson $P
$result | ConvertTo-Json -Depth 20 -Compress
