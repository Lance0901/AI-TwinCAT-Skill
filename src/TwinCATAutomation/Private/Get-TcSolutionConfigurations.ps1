function Get-TcSolutionConfigurations {
    <#
    .SYNOPSIS
        Lists every solution configuration of the connected IDE with its real solution
        platform and the project platform of every project under it.
    .DESCRIPTION
        Two different platform names exist per solution configuration:
          - the SOLUTION platform: SolutionConfiguration2.PlatformName
            https://learn.microsoft.com/en-us/dotnet/api/envdte80.solutionconfiguration2?view=visualstudiosdk-2022
          - the PROJECT platform of each project: SolutionContext.PlatformName
            https://learn.microsoft.com/en-us/dotnet/api/envdte.solutioncontext.platformname?view=visualstudiosdk-2022
            (ITcSysManager.ConfigurationManager.ActiveTargetPlatform, "the project's active
            TwinCAT target platform", ITcConfigManager
            https://infosys.beckhoff.com/content/1033/tc3_automationinterface/21840531467.html;
            that it reads the project platform and not the solution platform is 實測 2026-10-22
            (COM probe, solution 'TwinCAT OS (x64)' -> 'TwinCAT OS (ARMT2)'), not InfoSys text)
        A solution platform may map to a project platform with another name, e.g. solution
        'Release|TwinCAT OS (x64)' -> tsproj / plcproj 'TwinCAT OS (ARMT2)' (ShouldBuild=False).
        The target platform decides what the configuration is compiled for, the Configuration
        Manager whether a sub-project is built (InfoSys "Setting the TwinCAT target platform"
        https://infosys.beckhoff.com/content/1033/tc3_automationinterface/650882187.html).

        SolutionPlatform (實測 2026-10-22, TcXaeShell.DTE.15.0 and VisualStudio.DTE.17.0,
        TwinCAT 3.1.4026.22):
          'PlatformName'  $cfg.PlatformName (late bound) is non-empty: TcXaeShell 15.0.
          'sln'           $cfg.PlatformName is $null (VS2022: IDispatch answers
                          DISP_E_UNKNOWNNAME): the left side of the lines of the .sln
                          GlobalSection(SolutionConfigurationPlatforms) ('Release|TwinCAT OS (x64)
                          = Release|TwinCAT OS (x64)') is mapped by index. The COM enumeration
                          order equals the .sln line order (verified on three solutions). Only
                          used when the .sln has exactly as many lines as COM items, every
                          index has the same configuration name, the solution is saved
                          (Solution.Saved read back $true) and the .sln row at the index of the
                          active configuration equals Solution.Properties('ActiveConfig').
          'unknown'       neither: SolutionPlatform = $null (callers may fall back to the
                          project platform of the contexts). SlnUnusableReason says why the
                          .sln was not used (#110; the first that applies):
                            'unsaved'          Solution.Saved read back $false: after
                                               ConsumeXml <Disabled> and before a save every
                                               item is 'unknown' with this reason; a
                                               Build-TcProject wrote the .sln back and the
                                               items were 'sln' again (實測 2026-11-04,
                                               VS2022 VisualStudio.DTE.17.0 + TwinCAT 4026,
                                               registered tcauto, #110). Not every edit sets
                                               it: Solution.Saved stays True after an unsaved
                                               CreateChild (docs/troubleshooting.md
                                               "磁碟改檔的正確做法")
                            'sln-unreadable'   no .sln path, file missing / unreadable, or no
                                               SolutionConfigurationPlatforms section
                            'sln-mismatch'     .sln row count or a configuration name at an
                                               index differs from the COM items
                            'saved-unknown'    Solution.Saved gave no value: may be unsaved
                            'anchor-mismatch'  ActiveConfig not readable, or the .sln row at
                                               the active configuration's index differs from it
                          $null on every item when the .sln was used or not needed.
        Read with Read-TcSolutionContexts (#363): repeated while a name or value is missing; what is
        still missing after 30 s stays '' / $null in the items (Get-TcConfigurationItemGaps).
        Throws on a COM failure (mapped by Invoke-TcComRetry: IDE_BUSY, IDE_CRASHED ...).
    .OUTPUTS
        [PSCustomObject[]] @{ Index (0-based); Name; SolutionPlatform;
            SolutionPlatformSource ('PlatformName' | 'sln' | 'unknown');
            SlnUnusableReason ($null | 'unsaved' | 'sln-unreadable' | 'sln-mismatch' |
                'saved-unknown' | 'anchor-mismatch'; the same on every item);
            Contexts = @(@{ ProjectName; ConfigurationName; PlatformName;
                ShouldBuild ($true / $false, or $null when it was not read as a bool) });
            ContextsRead ($false: SolutionContexts could not be read, Contexts is then empty);
            Com (the SolutionConfiguration COM object, for Activate()) }
    #>
    [CmdletBinding()]
    param()

    if ($null -eq $script:TcDte) { return @() }

    # Count + Item(i), read again while anything is missing (#363); what is still missing stays $null in the items
    $items = @((Read-TcSolutionContexts -Scope All -MaxMs 30000 -MaxRetries 5 -OperationName 'SolutionConfigurations').Rows)

    # .sln SolutionConfigurationPlatforms, only read when a PlatformName is missing.
    $slnRows = $null
    $anchor = $null
    if (@($items | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.PlatformName) }).Count -gt 0) {
        $anchor = Invoke-TcComRetry -MaxRetries 2 -OperationName 'Solution (FullName / Saved / ActiveConfig)' -ScriptBlock {
            # Read-TcComValue: a busy IDE is retried; $null = no value
            $sol = Read-TcComValue -Object $script:TcDte -Name 'Solution'
            $fullName = [string](Read-TcComValue -Object $sol -Name 'FullName')
            $saved = Read-TcComValue -Object $sol -Name 'Saved'
            if ($null -ne $saved) { $saved = [bool]$saved }
            $activeConfig = $null
            $props = Read-TcComValue -Object $sol -Name 'Properties'
            try { if ($null -ne $props) { $activeConfig = [string](Read-TcComValue -Object $props.Item('ActiveConfig') -Name 'Value') } }
            catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw } }
            $activeCom = Read-TcComValue -Object (Read-TcComValue -Object $sol -Name 'SolutionBuild') -Name 'ActiveConfiguration'
            [PSCustomObject]@{ FullName = $fullName; Saved = $saved; ActiveConfig = $activeConfig; ActiveCom = $activeCom }
        }
        $slnRows = Get-TcSlnConfigurationPlatforms -Path $anchor.FullName
    }
    # Why the .sln is not used (#110): reported in the result, the decision itself is unchanged.
    $slnReason = $null
    $slnUsable = ($null -ne $slnRows -and @($slnRows).Count -eq $items.Count)
    if ($null -ne $anchor) {
        if ($null -eq $slnRows) { $slnReason = 'sln-unreadable' }
        elseif (-not $slnUsable) { $slnReason = 'sln-mismatch' }
    }
    if ($slnUsable) {
        for ($k = 0; $k -lt $items.Count; $k++) {
            if (-not ([string]$slnRows[$k].Configuration -ieq [string]$items[$k].Name)) { $slnUsable = $false; $slnReason = 'sln-mismatch'; break }
        }
    }
    # Unsaved solution: the .sln on disk may not be what the IDE has loaded. Named first: it is
    # also the likely cause of a row count / name difference.
    if ($null -ne $anchor -and $anchor.Saved -eq $false) { $slnUsable = $false; $slnReason = 'unsaved' }
    # Saved without a value: it may be unsaved, so the .sln is not trusted either.
    elseif ($null -ne $anchor -and $null -eq $anchor.Saved -and $slnUsable) { $slnUsable = $false; $slnReason = 'saved-unknown' }
    # Anchor: the .sln row at the index of the active configuration must equal ActiveConfig
    # ('<Config>|<SolutionPlatform>', correct on both hosts). The active COM item is found by
    # object identity, else by Name + its contexts (several identical items: the ActiveConfig
    # row must be at one of them). No anchor -> unusable.
    if ($slnUsable) {
        $ac = [string]$anchor.ActiveConfig
        $idx = @()
        if ($null -ne $anchor.ActiveCom) {
            $idx = @($items | Where-Object { [object]::ReferenceEquals($_.Com, $anchor.ActiveCom) } | ForEach-Object { $_.Index })
            if ($idx.Count -ne 1) {
                $ar = (Read-TcSolutionContexts -Scope Config -Config $anchor.ActiveCom -MaxMs 5000 -OperationName 'ActiveConfiguration.SolutionContexts').Rows[0]
                $sig = Get-TcConfigSignature -Name $ar.Name -Contexts @($ar.Contexts)
                $idx = @($items | Where-Object { (Get-TcConfigSignature -Name $_.Name -Contexts $_.Contexts) -eq $sig } | ForEach-Object { $_.Index })
            }
        }
        $hit = @($idx | Where-Object { ("$($slnRows[$_].Configuration)|$($slnRows[$_].Platform)") -ieq $ac })
        if ([string]::IsNullOrWhiteSpace($ac) -or $hit.Count -eq 0) { $slnUsable = $false; $slnReason = 'anchor-mismatch' }
    }
    if ($slnUsable) { $slnReason = $null }

    $out = @()
    foreach ($it in $items) {
        $plat = $null
        $src = 'unknown'
        if (-not [string]::IsNullOrWhiteSpace([string]$it.PlatformName)) { $plat = [string]$it.PlatformName; $src = 'PlatformName' }
        elseif ($slnUsable) { $plat = [string]$slnRows[$it.Index].Platform; $src = 'sln' }
        $out += [PSCustomObject]@{
            Index                  = $it.Index
            Name                   = $it.Name
            SolutionPlatform       = $plat
            SolutionPlatformSource = $src
            SlnUnusableReason      = $slnReason
            Contexts               = @($it.Contexts)
            ContextsRead           = $it.ContextsRead
            Com                    = $it.Com
        }
    }
    # Enumerated: callers collect with @(Get-TcSolutionConfigurations).
    $out
}

function Get-TcSlnConfigurationPlatforms {
    <#
    .SYNOPSIS
        Parses GlobalSection(SolutionConfigurationPlatforms) of a .sln file. Never throws.
    .OUTPUTS
        [PSCustomObject[]] @{ Configuration; Platform } in file order, or $null when the
        file or the section is missing.
    #>
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try { $lines = [System.IO.File]::ReadAllLines($Path) } catch { return $null }
    $rows = New-Object System.Collections.ArrayList
    $inSection = $false
    $found = $false
    foreach ($line in $lines) {
        $t = $line.Trim()
        if (-not $inSection) {
            if ($t -match '^GlobalSection\(SolutionConfigurationPlatforms\)') { $inSection = $true; $found = $true }
            continue
        }
        if ($t -match '^EndGlobalSection') { break }
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $left = ($t -split '=', 2)[0].Trim()
        $parts = $left -split '\|', 2
        if ($parts.Count -lt 2) { continue }
        $null = $rows.Add([PSCustomObject]@{ Configuration = $parts[0].Trim(); Platform = $parts[1].Trim() })
    }
    if (-not $found) { return $null }
    Write-Output -NoEnumerate $rows.ToArray()
}

function Get-TcConfigSignature {
    # Name + every context (project, configuration, platform, ShouldBuild) as one string.
    param([string]$Name, [object[]]$Contexts)
    $parts = @(@($Contexts) | ForEach-Object { "$($_.ProjectName)/$($_.ConfigurationName)/$($_.PlatformName)/$($_.ShouldBuild)" })
    "$Name::" + ($parts -join ';')
}

function Select-TcTsprojContext {
    <#
    .SYNOPSIS
        Picks the TwinCAT project (.tsproj) context(s) out of SolutionContexts rows. The one
        definition of "project platform" used by Get-TcSolutionPlatform and
        Set-TcSolutionPlatform: no .tsproj context -> $null (-All: empty array).
    #>
    param([object[]]$Contexts, [switch]$All)
    $ts = @(@($Contexts) | Where-Object { $null -ne $_ -and [string]$_.ProjectName -match '(?i)\.tsproj$' })
    if ($All) { Write-Output -NoEnumerate $ts; return }
    if ($ts.Count -gt 0) { return $ts[0] }
    return $null
}
