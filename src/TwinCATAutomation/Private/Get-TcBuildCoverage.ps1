function Get-TcBuildCoverage {
    <#
    .SYNOPSIS
        Reads which PLC projects the active solution configuration builds (#28).
    .DESCRIPTION
        DTE: Solution.SolutionBuild.ActiveConfiguration.SolutionContexts. Each
        SolutionContext names a project (ProjectName = unique name, e.g.
        'Demo\FrameworkUnitTest\FrameworkUnitTest.plcproj'), the project configuration /
        platform it maps to and ShouldBuild: "whether the current project is built when the
        solution configuration associated with this SolutionContext is selected"
        (https://learn.microsoft.com/en-us/previous-versions/visualstudio/visual-studio-2013/1a52ztxh(v=vs.120)).
        ShouldBuild = false is the DTE view of a missing Build.0 line in the .sln; the .sln
        text is not parsed. Only .plcproj contexts are returned (the .tsproj and other
        projects are not PLC projects). Measured 2026-10-21 on 4026 + VS2022: the PLC
        projects of a TwinCAT solution are listed as their own contexts next to the .tsproj.
    .OUTPUTS
        @{ configuration = '<name>|<solution platform>', '<name>' when the solution platform is
           not readable here, or $null; error = $null or message;
           projects = @( @{ name; uniqueName; configuration; platform; shouldBuild; status } ) }
        status is 'skipped' when ShouldBuild is false, 'pending' when true (decided after the
        build), 'unreadable' when ShouldBuild was not read as a bool (shouldBuild $null, #67 M1:
        Build-TcProject does not start then, BUILD_COVERAGE_UNKNOWN).
    #>
    [CmdletBinding()]
    param()

    $result = @{ configuration = $null; error = $null; projects = @() }
    try {
        $rows = Invoke-TcComRetry -MaxRetries 3 -OperationName 'SolutionBuild.ActiveConfiguration.SolutionContexts' -ScriptBlock {
            $ac = $script:TcDte.Solution.SolutionBuild.ActiveConfiguration
            $out = @()
            $out += ,@{ Kind = 'config'; Name = [string]$ac.Name; Platform = $(try { [string]$ac.PlatformName } catch { '' }) }
            foreach ($ctx in $ac.SolutionContexts) {
                # only a real bool (#67 M1); anything else stays $null (status 'unreadable')
                $sbv = $null
                try { $v = $ctx.ShouldBuild; if ($v -is [bool]) { $sbv = $v } } catch { $sbv = $null }
                $out += ,@{
                    Kind          = 'ctx'
                    ProjectName   = [string]$ctx.ProjectName
                    Configuration = [string]$ctx.ConfigurationName
                    Platform      = [string]$ctx.PlatformName
                    ShouldBuild   = $sbv
                }
            }
            Write-Output -NoEnumerate $out
        }
    }
    catch {
        if ($_.Exception.Message -match 'IDE_CRASHED|IDE_MODAL_DIALOG') { throw }
        $result.error = $_.Exception.Message
        return $result
    }

    $projects = @()
    foreach ($r in @($rows)) {
        if ($r.Kind -eq 'config') {
            # SolutionConfiguration2.PlatformName is the SOLUTION platform
            # (https://learn.microsoft.com/en-us/dotnet/api/envdte80.solutionconfiguration2?view=visualstudiosdk-2022);
            # it is non-empty in TcXaeShell.DTE.15.0 and $null through the PowerShell COM binder in
            # VisualStudio.DTE.17.0 (VS2022) (measured 2026-10-22, TwinCAT 3.1.4026.22, same reading
            # as Get-TcSolutionPlatform 'PlatformName'); then only the name is kept.
            # The platform of the PLC contexts is NOT used for the label: that is the project
            # platform ('TwinCAT OS (ARMT2)' under solution 'TwinCAT OS (x64)', #58).
            # Build-TcProject reports the solution configuration from Get-TcSolutionPlatform.
            $result.configuration = $r.Name
            if (-not [string]::IsNullOrWhiteSpace($r.Name) -and -not [string]::IsNullOrWhiteSpace($r.Platform)) {
                $result.configuration = "$($r.Name)|$($r.Platform)"
            }
            continue
        }
        if ($r.ProjectName -notmatch '(?i)\.plcproj$') { continue }
        $projects += [PSCustomObject]@{
            name          = [IO.Path]::GetFileNameWithoutExtension($r.ProjectName)
            uniqueName    = $r.ProjectName
            configuration = $r.Configuration
            platform      = $r.Platform
            shouldBuild   = $r.ShouldBuild
            status        = if ($null -eq $r.ShouldBuild) { 'unreadable' } elseif ($r.ShouldBuild) { 'pending' } else { 'skipped' }
        }
    }
    $result.projects = $projects
    return $result
}

function Find-TcBuildCoverageEntry {
    <#
    .SYNOPSIS
        Finds a PLC project entry (Get-TcBuildCoverage / Build-TcProject data.projects) by name.
    .DESCRIPTION
        Matches the .plcproj file name without extension, the unique name, or the PLC tree
        name given as 'TIPC^<Plc>' / 'TIPC^<Plc>^<Plc> Project' (the second segment), all
        case-insensitively. $null when nothing matches.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Projects,
        [Parameter(Mandatory)][string]$Name
    )
    $n = $Name.Trim()
    if ($n -match '^TIPC\^([^\^]+)') { $n = $Matches[1] }
    foreach ($p in $Projects) {
        if ($n -ieq [string]$p.name -or $n -ieq [string]$p.uniqueName) { return $p }
    }
    return $null
}

function Resolve-TcPlcCoverageNodes {
    <#
    .SYNOPSIS
        Matches PLC tree items (Get-TcPlcProjectList) to .plcproj SolutionContexts entries
        (Get-TcBuildCoverage projects) one to one. Shared by Build-TcProject (#104) and
        Set-TcSolutionPlatform (#67). Never throws, never touches the IDE.
    .DESCRIPTION
        1st: by .plcproj path. The PLC node's projectFile (ProduceXml PlcProjectDef/ProjectPath,
        absolute, measured 2026-11-03 on 4026 + VS2022) against the entry's uniqueName (relative
        to the solution directory, or absolute), both through Get-TcLongPath (GetFullPath + 8.3
        long name), case-insensitive. Used only when every node has a projectFile, every node
        matches exactly one entry and no entry matches two nodes.
        2nd: by name (.plcproj file name without extension = TIPC child name). The name is not a
        reliable key (two folders with PLC.plcproj; an enabled node 'Main' whose file is
        Legacy.plcproj next to a disabled node 'Legacy'), so it must be one to one, else fail
        closed: a disabled node that matches more than one entry, an enabled node that matches no
        entry, or an entry that matches more than one node -> Error (no Nodes). The caller words
        the message; Get-TcPlcMatchErrorText gives the common start. An entry without a
        matching node keeps $null (callers count it as enabled).
    .OUTPUTS
        @{ MatchBy ('path' | 'name' | $null on Error); Error ($null or the reasons, '; '-joined);
           Nodes (object[], the matched node per entry index or $null) }
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $entries = @($Entries)
    $plcList = @($PlcList)
    $nodes = [object[]]::new($entries.Count)
    $normPath = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        try { return (Get-TcLongPath $Path).TrimEnd('\', '/').ToLowerInvariant() } catch { return $null }
    }
    $slnDir = $null
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
        try { $slnDir = [IO.Path]::GetDirectoryName($SolutionPath) } catch { $slnDir = $null }
    }
    $entryPaths = [object[]]::new($entries.Count)
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $u = [string]$entries[$i].uniqueName
        $abs = $null
        if (-not [string]::IsNullOrWhiteSpace($u)) {
            if ([IO.Path]::IsPathRooted($u)) { $abs = $u }
            elseif ($null -ne $slnDir) { $abs = Join-Path $slnDir $u }
        }
        $entryPaths[$i] = & $normPath $abs
    }
    $pathOk = (@($plcList | Where-Object { $null -eq (& $normPath ([string]$_.projectFile)) }).Count -eq 0)
    if ($pathOk) {
        foreach ($n in $plcList) {
            $np = & $normPath ([string]$n.projectFile)
            $hits = @(for ($i = 0; $i -lt $entries.Count; $i++) { if ($null -ne $entryPaths[$i] -and $entryPaths[$i] -eq $np) { $i } })
            if ($hits.Count -ne 1 -or $null -ne $nodes[$hits[0]]) { $pathOk = $false; break }
            $nodes[$hits[0]] = $n
        }
    }
    if ($pathOk) { return [PSCustomObject]@{ MatchBy = 'path'; Error = $null; Nodes = $nodes } }

    $nodes = [object[]]::new($entries.Count)
    $ambiguous = @()
    foreach ($n in $plcList) {
        $hits = @($entries | Where-Object { [string]$_.name -ieq [string]$n.name })
        if ($n.disabled -eq $true -and $hits.Count -gt 1) { $ambiguous += "disabled PLC '$($n.name)' matches $($hits.Count) .plcproj entries ($(($hits | ForEach-Object { $_.uniqueName }) -join ', '))" }
        if ($n.disabled -ne $true -and $hits.Count -eq 0) { $ambiguous += "enabled PLC '$($n.name)' matches no .plcproj entry (its project file has another name)" }
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $hit = @($plcList | Where-Object { [string]$_.name -ieq [string]$entries[$i].name })
        if ($hit.Count -gt 1) { $ambiguous += ".plcproj entry '$($entries[$i].uniqueName)' matches $($hit.Count) PLC tree items" }
        elseif ($hit.Count -eq 1) { $nodes[$i] = $hit[0] }
    }
    if ($ambiguous.Count -gt 0) {
        return [PSCustomObject]@{
            MatchBy = $null
            Error   = ($ambiguous -join '; ')
            Nodes   = [object[]]::new($entries.Count)
        }
    }
    [PSCustomObject]@{ MatchBy = 'name'; Error = $null; Nodes = $nodes }
}

function Find-TcPlcNodesWithoutCoverage {
    <#
    .SYNOPSIS
        The ENABLED PLC tree items (Get-TcPlcProjectList) that have no .plcproj entry in the SolutionContexts of the
        active configuration (Get-TcBuildCoverage projects). Never throws, never touches the IDE.
    .DESCRIPTION
        re #345 round 5 (measured 2026-12-17, 4026 VS2022, an IDE that had just opened the solution): SolutionContexts
        listed 2 of 3 PLC projects, or none, so "every entry built" did not mean "every PLC compiled".
        Every entry covers at most one node, matched in two passes over all nodes (round 6 review, re #345):
        1. a node with projectFile takes only the unclaimed entry of the same path (the same normalisation as
           Resolve-TcPlcCoverageNodes; an entry whose path cannot be built - no uniqueName or no solution path - may
           be taken by name instead). No entry of that path: the node is missing, an entry of the same name but
           another path does not stand in.
        2. a node without projectFile takes an unclaimed entry of the same name.
        Nothing else: an entry nobody claimed does not cover a node left without projectFile (PR #362 final review
        item 2). It may be another PLC (another TwinCAT project of the solution), and nothing ties it to that node;
        counting it covered a PLC that was not in the build. Such a node (a PLC whose .plcproj has another name and
        whose path could not be read) is missing: the build is not complete (fail closed).
        Disabled nodes claim entries but are never reported missing.
    .OUTPUTS
        PSCustomObject[] of the uncovered enabled nodes (empty array when none).
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $entries = @($Entries)
    $normPath = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        try { return (Get-TcLongPath $Path).TrimEnd('\', '/').ToLowerInvariant() } catch { return $null }
    }
    $slnDir = $null
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
        try { $slnDir = [IO.Path]::GetDirectoryName($SolutionPath) } catch { $slnDir = $null }
    }
    $entryPaths = @(foreach ($e in $entries) {
        $u = [string]$e.uniqueName
        $abs = $null
        if (-not [string]::IsNullOrWhiteSpace($u)) {
            if ([IO.Path]::IsPathRooted($u)) { $abs = $u } elseif ($null -ne $slnDir) { $abs = Join-Path $slnDir $u }
        }
        & $normPath $abs
    })
    $claimed = New-Object 'bool[]' $entries.Count
    $nodes = @(@($PlcList) | Where-Object { $null -ne $_ } | ForEach-Object {
        [PSCustomObject]@{ Node = $_; Path = (& $normPath ([string]$_.projectFile)); Covered = $false }
    })
    $take = {
        param($o, [scriptblock]$Match)
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if (-not $claimed[$i] -and (& $Match $i)) { $claimed[$i] = $true; $o.Covered = $true; return }
        }
    }
    # 1. path: a node that knows its .plcproj accepts only that path (or an entry of unknown path with its name)
    foreach ($o in $nodes) {
        if ($null -eq $o.Path) { continue }
        & $take $o { param($i) $entryPaths[$i] -eq $o.Path }
        if (-not $o.Covered) { & $take $o { param($i) $null -eq $entryPaths[$i] -and [string]$entries[$i].name -ieq [string]$o.Node.name } }
    }
    # 2. name: nodes without a path, unclaimed entries only
    foreach ($o in $nodes) {
        if ($null -ne $o.Path -or $o.Covered) { continue }
        & $take $o { param($i) [string]$entries[$i].name -ieq [string]$o.Node.name }
    }
    $missing = @()
    foreach ($o in $nodes) {
        if (-not $o.Covered -and $o.Node.disabled -ne $true) { $missing += ,$o.Node }
    }
    return $missing
}

function Get-TcTsprojPlcProjects {
    <#
    .SYNOPSIS
        The PLC projects a .tsproj lists on disk: Name and PrjFilePath of every /TcSmProject/Project/Plc/Project[@Name]
        (the element Get-TcTsprojPlcName reads; measured in C:\T\tc345p ScienTech-Polar2.tsproj 2026-12-19: the three PLCs
        ScienTech_Polar2, RobustSolutionFramework, FrameworkUnitTest with PrjFilePath relative to the .tsproj folder).
        projectFile is absolute (a relative PrjFilePath against the .tsproj folder), $null without PrjFilePath.
        A PLC kept in an independent project file (.xti) has no Name there and is not listed. Throws when the file is
        not readable XML.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($Path)
    $dir = [IO.Path]::GetDirectoryName($Path)
    $out = @()
    foreach ($node in @($xml.SelectNodes('/TcSmProject/Project/Plc/Project[@Name]'))) {
        $n = [string]$node.GetAttribute('Name')
        if ([string]::IsNullOrWhiteSpace($n)) { continue }
        $f = [string]$node.GetAttribute('PrjFilePath')
        $abs = $null
        if (-not [string]::IsNullOrWhiteSpace($f)) { $abs = $(if ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $dir $f }) }
        $out += [PSCustomObject]@{ name = $n; projectFile = $abs; tsproj = $Path }
    }
    return $out
}

function Find-TcDiskPlcsWithoutCoverage {
    <#
    .SYNOPSIS
        re #345 round 10 (7-2, an IDE that had just opened the solution): SolutionContexts AND the PLC tree both lacked
        RobustSolutionFramework, so Find-TcPlcNodesWithoutCoverage had nothing to report and the build said complete.
        The .tsproj files on disk (referenced by the .sln, Get-TcSlnTsProjFiles; Get-TcTsprojPlcProjects) do not depend
        on the IDE: every PLC they list must be a PLC tree item (same name; the tree match then decides) or have a
        SolutionContexts entry of the same .plcproj path (an entry whose path cannot be built: the same name). One that
        has neither is returned as missing. Never throws, never touches the IDE.
    .OUTPUTS
        @{ tsproj = string[]; plcs = string[] (names on disk); missing = object[] (name, projectFile); error = $null or why the
        .tsproj could not be read (the caller then cannot prove the coverage) }
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $r = [PSCustomObject]@{ tsproj = @(); plcs = @(); missing = @(); error = $null }
    $files = @()
    try { $files = @(Get-TcSlnTsProjFiles -SolutionFile $SolutionPath) } catch { $r.error = "the .sln could not be read ($($_.Exception.Message))"; return $r }
    $r.tsproj = $files
    $disk = @()
    $errors = @()
    foreach ($t in $files) {
        try { $disk += @(Get-TcTsprojPlcProjects -Path $t) }
        catch { $errors += "$([IO.Path]::GetFileName($t)): $($_.Exception.Message)" }
    }
    if ($errors.Count -gt 0) { $r.error = "the .tsproj could not be read ($($errors -join '; '))"; return $r }
    $r.plcs = @($disk | ForEach-Object { $_.name })
    $normPath = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        try { return (Get-TcLongPath $Path).TrimEnd('\', '/').ToLowerInvariant() } catch { return $null }
    }
    $slnDir = $null
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) { try { $slnDir = [IO.Path]::GetDirectoryName($SolutionPath) } catch { $slnDir = $null } }
    $entryInfo = @(foreach ($e in @($Entries)) {
        $u = [string]$e.uniqueName
        $abs = $null
        if (-not [string]::IsNullOrWhiteSpace($u)) { if ([IO.Path]::IsPathRooted($u)) { $abs = $u } elseif ($null -ne $slnDir) { $abs = Join-Path $slnDir $u } }
        [PSCustomObject]@{ name = [string]$e.name; path = (& $normPath $abs) }
    })
    $treeNames = @(@($PlcList) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_.name })
    foreach ($d in $disk) {
        if (@($treeNames | Where-Object { $_ -ieq $d.name }).Count -gt 0) { continue }
        $dp = & $normPath $d.projectFile
        $hit = @($entryInfo | Where-Object { ($null -ne $dp -and $_.path -eq $dp) -or ($null -eq $_.path -and $_.name -ieq $d.name) })
        if ($hit.Count -gt 0) { continue }
        $r.missing += [PSCustomObject]@{ name = $d.name; projectFile = $d.projectFile }
    }
    return $r
}

function Get-TcPlcMatchErrorText {
    # Common wording of a failed Resolve-TcPlcCoverageNodes; -Consequence is what the caller does.
    param([string]$Reasons, [string]$Consequence)
    "PLC tree items cannot be matched one to one to the .plcproj entries, neither by .plcproj path (a PLC node without ProjectPath, or no one-to-one path match) nor by name, so $($Consequence): $Reasons"
}
