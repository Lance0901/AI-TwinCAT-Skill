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

function Get-TcPlcEntryPairing {
    <#
    .SYNOPSIS
        The one match of PLC tree items (Get-TcPlcProjectList) to .plcproj SolutionContexts entries (Get-TcBuildCoverage
        projects). Every other match uses its result: the Disabled state (Resolve-TcPlcCoverageNodes: Build-TcProject,
        Set-TcSolutionPlatform #67, the login state of a build), the coverage of the tree (Find-TcPlcNodesWithoutCoverage) and
        the PLCs of the IDE checked against the disk (Get-TcIdePlcIdentities). Never throws, never touches the IDE.
    .DESCRIPTION
        PR #362 review of round 13: three matches had a name fallback of their own, so a disabled tree item of A\Main lent its
        Disabled state to the entry of B\Main (another path, not built) and the build said complete. One rule now, one to one:
        1. both paths known (a tree item's projectFile: ProduceXml PlcProjectDef/ProjectPath, absolute, measured 2026-11-03 on
           4026 + VS2022; an entry's uniqueName against the .sln folder; Get-TcLongPath, no trailing slash, lower case): the
           same path only. Two different known paths never pair, whatever the names (no state - built, skipped, disabled - is
           carried across paths).
        2. a tree item with a path, no entry of that path: the only unclaimed entry of its name whose path is not known.
        3. a tree item without a path: an unclaimed entry of its name.
        The name passes are reported as ambiguous (Ambiguous, the Disabled state is then not taken from any item) where the
        name is not a safe key: a disabled item without path whose name more than one entry has; an enabled item without path
        whose name no entry has (its .plcproj has another name: the name of a disabled item might be that file's); an entry
        whose name more than one item without path has; two items or two entries of the same known path.
    .OUTPUTS
        @{ Nodes (tree items, $null dropped); Entries; NodeEntry (int[] per item, -1 = none); EntryNode (int[] per entry,
           -1 = none); NodePaths / EntryPaths (normalised or $null); ByName (bool, a pair came from a name pass);
           Ambiguous (string[]) }
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $entries = @($Entries)
    $nodes = @(@($PlcList) | Where-Object { $null -ne $_ })
    $slnDir = $null
    if (-not [string]::IsNullOrWhiteSpace($SolutionPath)) {
        try { $slnDir = [IO.Path]::GetDirectoryName($SolutionPath) } catch { $slnDir = $null }
    }
    # $null only where no path is given at all. A path that is given but empty once trailing slashes / blanks are cleaned, or that
    # cannot be resolved, is a known path that matches nothing (PR #362 review of round 14: such a value was taken as "no path" and
    # let a name match through): a unique '?unresolvable:' value, never equal to another path, never matched by name.
    $pathOf = {
        param([string]$Raw, [string]$Base)
        if ($Raw.Length -eq 0) { return $null }
        $bad = "?unresolvable:$([guid]::NewGuid())"
        $t = $Raw.TrimEnd('\', '/', ' ', "`t")
        if ($t.Length -eq 0) { return $bad }
        if (-not [IO.Path]::IsPathRooted($t)) { if ([string]::IsNullOrEmpty($Base)) { return $null }; $t = Join-Path $Base $t }
        try { return (Get-TcLongPath $t).TrimEnd('\', '/').ToLowerInvariant() } catch { return $bad }
    }
    $entryPaths = [object[]]::new($entries.Count)
    for ($i = 0; $i -lt $entries.Count; $i++) { $entryPaths[$i] = & $pathOf ([string]$entries[$i].uniqueName) $slnDir }
    $nodePaths = [object[]]::new($nodes.Count)
    for ($j = 0; $j -lt $nodes.Count; $j++) {
        $pf = [string]$nodes[$j].projectFile
        $nodePaths[$j] = & $pathOf $pf $(if ([IO.Path]::IsPathRooted($pf.Trim())) { $null } else { [IO.Directory]::GetCurrentDirectory() })
    }
    $nodeEntry = [int[]]::new($nodes.Count); for ($j = 0; $j -lt $nodes.Count; $j++) { $nodeEntry[$j] = -1 }
    $entryNode = [int[]]::new($entries.Count); for ($i = 0; $i -lt $entries.Count; $i++) { $entryNode[$i] = -1 }
    $byName = $false
    $amb = @()
    for ($j = 0; $j -lt $nodes.Count; $j++) {
        if ($null -eq $nodePaths[$j]) { continue }
        for ($k = $j + 1; $k -lt $nodes.Count; $k++) {
            if ($nodePaths[$k] -eq $nodePaths[$j]) { $amb += "PLC tree items '$($nodes[$j].name)' and '$($nodes[$k].name)' have the same .plcproj path ($($nodes[$j].projectFile))" }
        }
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        if ($null -eq $entryPaths[$i]) { continue }
        for ($k = $i + 1; $k -lt $entries.Count; $k++) {
            if ($entryPaths[$k] -eq $entryPaths[$i]) { $amb += ".plcproj entries '$($entries[$i].uniqueName)' and '$($entries[$k].uniqueName)' have the same path" }
        }
    }
    # 1. path
    for ($j = 0; $j -lt $nodes.Count; $j++) {
        if ($null -eq $nodePaths[$j]) { continue }
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if ($entryNode[$i] -lt 0 -and $entryPaths[$i] -eq $nodePaths[$j]) { $entryNode[$i] = $j; $nodeEntry[$j] = $i; break }
        }
    }
    # 2. an item with a path, no entry of that path: the only unclaimed entry of its name without a known path
    for ($j = 0; $j -lt $nodes.Count; $j++) {
        if ($null -eq $nodePaths[$j] -or $nodeEntry[$j] -ge 0) { continue }
        $c = @(for ($i = 0; $i -lt $entries.Count; $i++) { if ($entryNode[$i] -lt 0 -and $null -eq $entryPaths[$i] -and [string]$entries[$i].name -ieq [string]$nodes[$j].name) { $i } })
        if ($c.Count -eq 1) { $entryNode[$c[0]] = $j; $nodeEntry[$j] = $c[0]; $byName = $true }
    }
    # 3. an item without a path: an unclaimed entry of its name
    for ($j = 0; $j -lt $nodes.Count; $j++) {
        if ($null -ne $nodePaths[$j]) { continue }
        $n = $nodes[$j]
        $same = @(for ($i = 0; $i -lt $entries.Count; $i++) { if ([string]$entries[$i].name -ieq [string]$n.name) { $i } })
        if ($n.disabled -eq $true -and $same.Count -gt 1) { $amb += "disabled PLC '$($n.name)' matches $($same.Count) .plcproj entries ($(($same | ForEach-Object { $entries[$_].uniqueName }) -join ', '))" }
        if ($n.disabled -ne $true -and $same.Count -eq 0) { $amb += "enabled PLC '$($n.name)' matches no .plcproj entry (its project file has another name)" }
        foreach ($i in $same) {
            if ($entryNode[$i] -lt 0) { $entryNode[$i] = $j; $nodeEntry[$j] = $i; $byName = $true; break }
        }
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $hit = @(for ($j = 0; $j -lt $nodes.Count; $j++) { if ($null -eq $nodePaths[$j] -and [string]$nodes[$j].name -ieq [string]$entries[$i].name) { $j } })
        if ($hit.Count -gt 1) { $amb += ".plcproj entry '$($entries[$i].uniqueName)' matches $($hit.Count) PLC tree items" }
    }
    [PSCustomObject]@{ Nodes = $nodes; Entries = $entries; NodeEntry = $nodeEntry; EntryNode = $entryNode; NodePaths = $nodePaths; EntryPaths = $entryPaths; ByName = $byName; Ambiguous = $amb }
}

function Resolve-TcPlcCoverageNodes {
    <#
    .SYNOPSIS
        The tree item per .plcproj entry, from Get-TcPlcEntryPairing (the one match). Shared by Build-TcProject (#104, the
        Disabled state and the login state) and Set-TcSolutionPlatform (#67). Never throws, never touches the IDE.
    .DESCRIPTION
        An ambiguous name match (Get-TcPlcEntryPairing Ambiguous) is an Error and gives no Nodes: the caller then takes no
        Disabled state from any item (fail closed). The caller words the message; Get-TcPlcMatchErrorText gives the common
        start. An entry without an item keeps $null (callers count it as enabled); there is no name fallback after this.
    .OUTPUTS
        @{ MatchBy ('path' | 'name' (a pair came from a name pass) | $null on Error); Error ($null or the reasons, '; '-joined);
           Nodes (object[], the matched item per entry index or $null) }
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $pr = Get-TcPlcEntryPairing -Entries $Entries -PlcList $PlcList -SolutionPath $SolutionPath
    $nodes = [object[]]::new($pr.Entries.Count)
    if (@($pr.Ambiguous).Count -gt 0) {
        return [PSCustomObject]@{ MatchBy = $null; Error = (@($pr.Ambiguous) -join '; '); Nodes = $nodes }
    }
    for ($i = 0; $i -lt $pr.Entries.Count; $i++) { if ($pr.EntryNode[$i] -ge 0) { $nodes[$i] = $pr.Nodes[$pr.EntryNode[$i]] } }
    [PSCustomObject]@{ MatchBy = $(if ($pr.ByName) { 'name' } else { 'path' }); Error = $null; Nodes = $nodes }
}

function Get-TcIdePlcIdentities {
    <#
    .SYNOPSIS
        The PLCs the IDE knows, one identity per PLC, from Get-TcPlcEntryPairing: a tree item and its entry are one identity
        (PR #362 review of round 12: they accounted for two .tsproj PLCs). Its path is the entry's, else the item's: an item
        without path never overrides the path the entry knows. An item without entry (entryIndex -1) and an entry without item
        are identities of their own. Never throws, never touches the IDE.
    .OUTPUTS
        PSCustomObject[]: name, path (normalised or $null), node (the tree item or $null), entryIndex (-1 = no entry),
        disabled (the tree item's; $false for an entry without item), used ($false; Find-TcDiskPlcsWithoutCoverage marks it).
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $pr = Get-TcPlcEntryPairing -Entries $Entries -PlcList $PlcList -SolutionPath $SolutionPath
    $ids = @()
    for ($j = 0; $j -lt $pr.Nodes.Count; $j++) {
        $e = $pr.NodeEntry[$j]
        $path = $pr.NodePaths[$j]
        if ($e -ge 0 -and $null -ne $pr.EntryPaths[$e]) { $path = $pr.EntryPaths[$e] }
        $ids += [PSCustomObject]@{ name = [string]$pr.Nodes[$j].name; path = $path; node = $pr.Nodes[$j]; entryIndex = $e; disabled = ($pr.Nodes[$j].disabled -eq $true); used = $false }
    }
    for ($i = 0; $i -lt $pr.Entries.Count; $i++) {
        if ($pr.EntryNode[$i] -ge 0) { continue }
        $ids += [PSCustomObject]@{ name = [string]$pr.Entries[$i].name; path = $pr.EntryPaths[$i]; node = $null; entryIndex = $i; disabled = $false; used = $false }
    }
    return $ids
}

function Find-TcPlcNodesWithoutCoverage {
    <#
    .SYNOPSIS
        The ENABLED PLC tree items (Get-TcPlcProjectList) that have no .plcproj entry in the SolutionContexts of the
        active configuration (Get-TcBuildCoverage projects). Never throws, never touches the IDE.
    .DESCRIPTION
        re #345 round 5 (measured 2026-12-17, 4026 VS2022, an IDE that had just opened the solution): SolutionContexts
        listed 2 of 3 PLC projects, or none, so "every entry built" did not mean "every PLC compiled".
        The pairing is Get-TcPlcEntryPairing: a tree item that pairs with no entry is missing. An entry nobody claimed does
        not cover an item left without projectFile (PR #362 final review item 2): it may be another PLC, and nothing ties it
        to that item. Disabled items claim entries but are never reported missing.
    .OUTPUTS
        PSCustomObject[] of the uncovered enabled nodes (empty array when none).
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $missing = @()
    foreach ($id in @(Get-TcIdePlcIdentities -Entries $Entries -PlcList $PlcList -SolutionPath $SolutionPath)) {
        if ($null -ne $id.node -and $id.entryIndex -lt 0 -and -not $id.disabled) { $missing += ,$id.node }
    }
    return $missing
}

function Get-TcSlnTsProjFilesStrict {
    <#
    .SYNOPSIS
        Build-TcProject only (PR #362 review of round 11): the .tsproj files the .sln references, like Get-TcSlnTsProjFiles, but a
        .sln that does not exist or cannot be read, and a reference that cannot be resolved or is not on disk, are an error, not
        skipped. Get-TcSlnTsProjFiles (other callers) is unchanged. Never throws.
    .OUTPUTS
        @{ Files = string[]; Error = $null or what could not be read / resolved ('; '-joined) }
    #>
    param([AllowNull()][string]$SolutionFile)
    $r = [PSCustomObject]@{ Files = @(); Error = $null }
    if ([string]::IsNullOrWhiteSpace($SolutionFile)) { $r.Error = 'no .sln path is known'; return $r }
    if (-not (Test-Path -LiteralPath $SolutionFile -PathType Leaf)) { $r.Error = "the .sln '$SolutionFile' does not exist"; return $r }
    $lines = @()
    try { $lines = [System.IO.File]::ReadAllLines($SolutionFile) }
    catch { $r.Error = "the .sln '$SolutionFile' could not be read ($($_.Exception.Message))"; return $r }
    $dir = [System.IO.Path]::GetDirectoryName($SolutionFile)
    $files = @()
    $bad = @()
    foreach ($line in $lines) {
        $m = [regex]::Match($line, '^\s*Project\("\{[^}]*\}"\)\s*=\s*"[^"]*"\s*,\s*"([^"]+\.tsproj)"', 'IgnoreCase')
        if (-not $m.Success) { continue }
        $ref = $m.Groups[1].Value
        try {
            $full = if ([System.IO.Path]::IsPathRooted($ref)) { [System.IO.Path]::GetFullPath($ref) } else { [System.IO.Path]::GetFullPath((Join-Path $dir $ref)) }
        }
        catch { $bad += "the .sln reference '$ref' cannot be resolved ($($_.Exception.Message))"; continue }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { $bad += "the .sln references '$ref', which is not on disk ($full)"; continue }
        if (@($files | Where-Object { $_ -ieq $full }).Count -eq 0) { $files += $full }
    }
    $r.Files = $files
    if ($bad.Count -gt 0) { $r.Error = $bad -join '; ' }
    return $r
}

function Get-TcTsprojPlcProjects {
    <#
    .SYNOPSIS
        The PLC projects a .tsproj lists on disk: Name and PrjFilePath of every /TcSmProject/Project/Plc/Project
        (measured in C:\T\tc345p ScienTech-Polar2.tsproj 2026-12-19: the three PLCs ScienTech_Polar2, RobustSolutionFramework,
        FrameworkUnitTest with Name and PrjFilePath relative to the .tsproj folder). projectFile is absolute, $null when not known.
    .DESCRIPTION
        A PLC kept in an independent project file is <Project File="<Plc>.xti"/> in the .tsproj, the file in _Config\PLC
        (measured 2026-11-01, 4026 VS2022, openspec complete-automation-interface phase3-probe question 20). Its Name and
        PrjFilePath are read from the first Project element with a Name in that .xti; the layout of the .xti itself was not
        measured: a PrjFilePath is taken only where it names an existing file (against the .xti folder, then the .tsproj
        folder); a PrjFilePath that names no existing file throws (PR #362 review of round 12). projectFile is $null only where no
        PrjFilePath is given (declared ''): such a PLC is matched by a unique name only. Throws when the .tsproj or an .xti is not
        readable XML, an .xti is not found, or a Project element has neither Name nor File: a PLC is never left out unread.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $xml = New-Object System.Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($Path)
    $dir = [IO.Path]::GetDirectoryName($Path)
    # The PrjFilePath of a PLC: '' only where the attribute is not there. Trailing slashes / blanks are cleaned; a value that is
    # empty then ('\', '//', '  ', '') names no file: an error, never "no path" (PR #362 review of round 14).
    $declaredPath = {
        param($El, [string]$PlcName, [string]$Where = 'the .tsproj')
        if (-not $El.HasAttribute('PrjFilePath')) { return '' }
        $raw = [string]$El.GetAttribute('PrjFilePath')
        $f = $raw.TrimEnd('\', '/', ' ', "`t")
        if ($f.Length -eq 0) { throw "the PrjFilePath '$raw' of the PLC '$PlcName' in $Where names no file" }
        return $f
    }
    $out = @()
    foreach ($node in @($xml.SelectNodes('/TcSmProject/Project/Plc/Project'))) {
        $n = [string]$node.GetAttribute('Name')
        if (-not [string]::IsNullOrWhiteSpace($n)) {
            $f = & $declaredPath $node $n
            $abs = $null
            if (-not [string]::IsNullOrWhiteSpace($f)) {
                # PR #362 review of round 13: Get-TcLongPath also normalises a path that is not on disk; a .plcproj the .tsproj names must exist
                $abs = $(if ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $dir $f })
                if (-not (Test-Path -LiteralPath $abs -PathType Leaf)) { throw "the PrjFilePath '$f' of the PLC '$n' is not on disk ($abs)" }
            }
            $out += [PSCustomObject]@{ name = $n; projectFile = $abs; declared = $f; tsproj = $Path; xti = $null }
            continue
        }
        $x = [string]$node.GetAttribute('File')
        if ([string]::IsNullOrWhiteSpace($x)) { throw "a PLC <Project> element has neither Name nor File" }
        $cands = @((Join-Path $dir $x), (Join-Path (Join-Path $dir '_Config\PLC') $x))
        if ([IO.Path]::IsPathRooted($x)) { $cands = @($x) }
        $xf = @($cands | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) | Select-Object -First 1
        if ($null -eq $xf) { throw "the independent project file '$x' of a PLC is not found ($($cands -join ', '))" }
        $xx = New-Object System.Xml.XmlDocument
        $xx.XmlResolver = $null
        try { $xx.Load($xf) } catch { throw "the independent project file '$x' of a PLC is not readable XML ($($_.Exception.Message))" }
        $pn = $xx.SelectSingleNode('//Project[@Name]')
        if ($null -eq $pn -or [string]::IsNullOrWhiteSpace([string]$pn.GetAttribute('Name'))) { throw "the independent project file '$x' of a PLC has no Project element with a Name" }
        $f = & $declaredPath $pn ([string]$pn.GetAttribute('Name')) "the independent project file '$x'"
        $abs = $null
        if (-not [string]::IsNullOrWhiteSpace($f)) {
            # PR #362 review of round 12: a PrjFilePath the .xti gives must be found; dropping it for a name let a PLC of another path stand in
            $tries = if ([IO.Path]::IsPathRooted($f)) { @($f) } else { @((Join-Path ([IO.Path]::GetDirectoryName($xf)) $f), (Join-Path $dir $f)) }
            $abs = @($tries | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf }) | Select-Object -First 1
            if ($null -eq $abs) { throw "the PrjFilePath '$f' of the PLC '$([string]$pn.GetAttribute('Name'))' in the independent project file '$x' is not on disk ($($tries -join ', '))" }
        }
        $out += [PSCustomObject]@{ name = [string]$pn.GetAttribute('Name'); projectFile = $abs; declared = $f; tsproj = $Path; xti = $xf }
    }
    return $out
}

function Find-TcDiskPlcsWithoutCoverage {
    <#
    .SYNOPSIS
        re #345 round 10 (7-2, an IDE that had just opened the solution): SolutionContexts AND the PLC tree both lacked
        RobustSolutionFramework, so Find-TcPlcNodesWithoutCoverage had nothing to report and the build said complete.
        The .tsproj files on disk (Get-TcSlnTsProjFilesStrict, Get-TcTsprojPlcProjects, .xti included) do not depend on the IDE:
        every PLC they list must be accounted for by one PLC the IDE knows (Get-TcIdePlcIdentities: a tree item and its entry
        are one identity), one to one (an identity accounts for one PLC on disk only):
        1. path: the identity of the same normalised .plcproj path
        2. the PLC on disk has a path, the IDE knows none for that PLC: the only unused identity of that name without a path
        3. the PLC on disk gives no path (no PrjFilePath): the only unused identity of that name
        Both paths known and different: never. One that is not accounted for is returned as missing. The .sln, a .tsproj or an
        .xti that cannot be read or resolved, and a PrjFilePath that cannot be resolved, give error (the caller then cannot prove
        the coverage). PR #362 review of round 11: a tree name alone let a PLC of another path through, a missing .sln / .tsproj
        was skipped, an .xti PLC was not listed. Review of round 12: a built entry and the pathless tree item of the same PLC
        accounted for two PLCs on disk; an .xti PrjFilePath not on disk was dropped for a name. Never throws, never touches the IDE.
    .OUTPUTS
        @{ tsproj = string[]; plcs = string[] (names on disk); missing = object[] (name, projectFile); error = $null or why }
    #>
    param([object[]]$Entries, [object[]]$PlcList, [string]$SolutionPath)
    $r = [PSCustomObject]@{ tsproj = @(); plcs = @(); missing = @(); error = $null }
    $sl = Get-TcSlnTsProjFilesStrict -SolutionFile $SolutionPath
    $files = @($sl.Files)
    $r.tsproj = $files
    $errors = @()
    if ($null -ne $sl.Error) { $errors += $sl.Error }
    $disk = @()
    foreach ($t in $files) {
        try { $disk += @(Get-TcTsprojPlcProjects -Path $t) }
        catch { $errors += "$([IO.Path]::GetFileName($t)): $($_.Exception.Message)" }
    }
    $r.plcs = @($disk | ForEach-Object { $_.name })
    if ($errors.Count -gt 0) { $r.error = "the PLC projects on disk could not be read ($($errors -join '; '))"; return $r }
    $normPath = {
        param([string]$Path)
        if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
        try { return (Get-TcLongPath ($Path.TrimEnd('\', '/'))).TrimEnd('\', '/').ToLowerInvariant() } catch { return $null }
    }
    $items = @($disk | ForEach-Object { [PSCustomObject]@{ d = $_; path = (& $normPath $_.projectFile); done = $false } })
    # a PLC on disk that gives a .plcproj path that cannot be resolved proves nothing (never matched by name instead)
    $bad = @($items | Where-Object { $null -eq $_.path -and -not [string]::IsNullOrWhiteSpace([string]$_.d.declared) } | ForEach-Object { "$([IO.Path]::GetFileName([string]$_.d.tsproj)): the PrjFilePath '$($_.d.declared)' of the PLC '$($_.d.name)' cannot be resolved" })
    if ($bad.Count -gt 0) { $r.error = "the PLC projects on disk could not be read ($($bad -join '; '))"; return $r }
    $ids = @(Get-TcIdePlcIdentities -Entries $Entries -PlcList $PlcList -SolutionPath $SolutionPath)
    # 1. path: the identity of the same normalised .plcproj path
    foreach ($it in $items) {
        if ($null -eq $it.path) { continue }
        $o = @($ids | Where-Object { -not $_.used -and $null -ne $_.path -and $_.path -eq $it.path }) | Select-Object -First 1
        if ($null -ne $o) { $o.used = $true; $it.done = $true }
    }
    # 2. a path on disk, the IDE knows no path for that PLC: the only unused identity of that name without path
    foreach ($it in $items) {
        if ($it.done -or $null -eq $it.path) { continue }
        $c = @($ids | Where-Object { -not $_.used -and $null -eq $_.path -and $_.name -ieq [string]$it.d.name })
        if ($c.Count -eq 1) { $c[0].used = $true; $it.done = $true }
    }
    # 3. no path given on disk: the only unused identity of that name
    foreach ($it in $items) {
        if ($it.done -or $null -ne $it.path) { continue }
        $c = @($ids | Where-Object { -not $_.used -and $_.name -ieq [string]$it.d.name -and -not ([string]$_.path).StartsWith('?unresolvable:') })
        if ($c.Count -eq 1) { $c[0].used = $true; $it.done = $true }
    }
    foreach ($it in $items) { if (-not $it.done) { $r.missing += [PSCustomObject]@{ name = $it.d.name; projectFile = $it.d.projectFile } } }
    return $r
}

function Get-TcPlcMatchErrorText {
    # Common wording of a failed Resolve-TcPlcCoverageNodes; -Consequence is what the caller does.
    param([string]$Reasons, [string]$Consequence)
    "PLC tree items cannot be matched one to one to the .plcproj entries, neither by .plcproj path (a PLC node without ProjectPath, or no one-to-one path match) nor by name, so $($Consequence): $Reasons"
}
