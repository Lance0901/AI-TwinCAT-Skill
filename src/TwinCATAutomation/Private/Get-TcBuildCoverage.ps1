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

function Get-TcIdePlcIdentities {
    <#
    .SYNOPSIS
        The PLCs the IDE knows: every PLC tree item (Get-TcPlcProjectList) and every .plcproj SolutionContexts entry
        (Get-TcBuildCoverage projects) merged into one identity per PLC. Shared by Find-TcPlcNodesWithoutCoverage and
        Find-TcDiskPlcsWithoutCoverage, so a tree item and the entry of the same PLC are one witness, never two (PR #362
        review of round 12: a built entry and a pathless tree item of the same PLC accounted for two .tsproj PLCs).
        Never throws, never touches the IDE.
    .DESCRIPTION
        Every entry pairs with at most one tree item, in two passes over all items (round 6 review, re #345):
        1. an item with projectFile takes only the unclaimed entry of the same path (Get-TcLongPath, no trailing slash,
           lower case; an entry's uniqueName against the .sln folder), else an unclaimed entry of unknown path and the
           same name. An entry of the same name but another known path never pairs with it.
        2. an item without projectFile takes an unclaimed entry of the same name.
        Each pair is one identity; its path is the entry's (else the item's): an item without path never overrides the
        path the entry knows. An item left without an entry is an identity without entry (entryIndex -1); an entry left
        without an item is an identity without item.
    .OUTPUTS
        PSCustomObject[]: name, path (normalised or $null), node (the tree item or $null), entryIndex (-1 = no entry),
        disabled (the tree item's, else the entry's), used ($false; Find-TcDiskPlcsWithoutCoverage marks it).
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
        [PSCustomObject]@{ Node = $_; Path = (& $normPath ([string]$_.projectFile)); Entry = -1 }
    })
    $take = {
        param($o, [scriptblock]$Match)
        for ($i = 0; $i -lt $entries.Count; $i++) {
            if (-not $claimed[$i] -and (& $Match $i)) { $claimed[$i] = $true; $o.Entry = $i; return }
        }
    }
    # 1. path: an item that knows its .plcproj accepts only that path (or an entry of unknown path with its name)
    foreach ($o in $nodes) {
        if ($null -eq $o.Path) { continue }
        & $take $o { param($i) $entryPaths[$i] -eq $o.Path }
        if ($o.Entry -lt 0) { & $take $o { param($i) $null -eq $entryPaths[$i] -and [string]$entries[$i].name -ieq [string]$o.Node.name } }
    }
    # 2. name: items without a path, unclaimed entries only
    foreach ($o in $nodes) {
        if ($null -ne $o.Path -or $o.Entry -ge 0) { continue }
        & $take $o { param($i) [string]$entries[$i].name -ieq [string]$o.Node.name }
    }
    $ids = @()
    foreach ($o in $nodes) {
        $path = $o.Path
        if ($o.Entry -ge 0 -and $null -ne $entryPaths[$o.Entry]) { $path = $entryPaths[$o.Entry] }
        $ids += [PSCustomObject]@{ name = [string]$o.Node.name; path = $path; node = $o.Node; entryIndex = $o.Entry; disabled = ($o.Node.disabled -eq $true); used = $false }
    }
    for ($i = 0; $i -lt $entries.Count; $i++) {
        if ($claimed[$i]) { continue }
        $ids += [PSCustomObject]@{ name = [string]$entries[$i].name; path = $entryPaths[$i]; node = $null; entryIndex = $i; disabled = ($entries[$i].disabled -eq $true); used = $false }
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
        The pairing is Get-TcIdePlcIdentities: a tree item that pairs with no entry is missing. An entry nobody claimed does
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
    $out = @()
    foreach ($node in @($xml.SelectNodes('/TcSmProject/Project/Plc/Project'))) {
        $n = [string]$node.GetAttribute('Name')
        if (-not [string]::IsNullOrWhiteSpace($n)) {
            $f = [string]$node.GetAttribute('PrjFilePath')
            $abs = $null
            if (-not [string]::IsNullOrWhiteSpace($f)) { $abs = $(if ([IO.Path]::IsPathRooted($f)) { $f } else { Join-Path $dir $f }) }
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
        $f = [string]$pn.GetAttribute('PrjFilePath')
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
        try { return (Get-TcLongPath $Path).TrimEnd('\', '/').ToLowerInvariant() } catch { return $null }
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
        $c = @($ids | Where-Object { -not $_.used -and $_.name -ieq [string]$it.d.name })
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
