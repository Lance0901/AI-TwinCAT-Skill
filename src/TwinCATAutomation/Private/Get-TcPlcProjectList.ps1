function Get-TcPlcProjectList {
    <#
    .SYNOPSIS
        Lists every PLC project of the open solution with its tree paths and ADS port.
    .DESCRIPTION
        Enumerates the children of TIPC. For each PLC node "TIPC^<Plc>":
          name         <Plc>
          nodePath     TIPC^<Plc>              (exposes Login / Logoff on 4026)
          projectPath  TIPC^<Plc>^<Plc> Project (exposes Login(nFlags))
          adsPort      <AdsPort> of the PLC node's ProduceXml ($null when not present); the
                       first value in 800..899 wins (PLC runtime ports), else the first one.
          disabled     ITcSmTreeItem.Disabled <> 0 (SMDS_NOT_DISABLED = 0; InfoSys "How to
                       disable/enable a tree item"
                       https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425861515.html).
                       A disabled PLC is not activated, so Enable-TcConfig skips it.
                       $null when Disabled cannot be read (#67 N3). Callers: Enable-TcConfig
                       refuses before anything is done (BUILD_SELECTION_UNKNOWN); the solution
                       platform switch (Set-TcSolutionPlatform) returns BUILD_SELECTION_UNKNOWN;
                       Build-TcProject (#104) counts it as enabled (kept in the coverage, which
                       only makes the coverage check stricter); Resolve-TcPlcProjectPath keeps it
                       as a candidate.
        The "<Plc> Project" child is not always enumerable (on 4026 only "<Plc> Instance"
        is listed), so projectPath is built from the name like Resolve-TcPlcProjectPath.
          projectFile  absolute path of the .plcproj: <PlcProjectDef>...<ProjectPath> of the PLC
                       node's ProduceXml (measured 2026-11-03, 4026 + VS2022 + local UmRT, through
                       the registered tcauto MCP); $null when missing or not an absolute path.
                       Build-TcProject matches its coverage entries by this path (#104).
        The ADS port source was measured on 4026 + VS2022 (2026-10-21): the PLC node XML
        contains <AdsPort>851</AdsPort> / <AdsPort>852</AdsPort> per PLC; the
        "<Plc> Project" XML has none. InfoSys does not document this element (measured).
    .PARAMETER SysManager
        ITcSysManager (Get-TcSysManager).
    .OUTPUTS
        PSCustomObject[] @{ name; nodePath; projectPath; adsPort; disabled; projectFile }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $SysManager
    )

    $sm = $SysManager
    $tipc = Invoke-TcComRetry -OperationName 'LookupTreeItem TIPC' -ScriptBlock { Write-Output -NoEnumerate $sm.LookupTreeItem('TIPC') }
    if ($null -eq $tipc) { return @() }
    # #363: a read that ends without an error but with nothing (an IDE that is still loading) is repeated, 5 s for the whole list
    $limitMs = Get-TcRereadLimitMs -MaxMs 5000
    $pauseMs = [int][math]::Max(1, 500 * (Get-TcTimeScale -Value $script:TcContextRereadTimeScale))
    $rereadSw = [System.Diagnostics.Stopwatch]::StartNew()
    $count = $null
    while ($true) {
        $count = Invoke-TcComRetry -OperationName 'TIPC.ChildCount' -ScriptBlock { Read-TcComValue -Object $tipc -Name 'ChildCount' }
        if ($null -ne $count) { break }
        # not 0: that would say "no PLC project"
        if ($rereadSw.ElapsedMilliseconds + $pauseMs -gt $limitMs) { throw 'TIPC.ChildCount could not be read' }
        Start-Sleep -Milliseconds $pauseMs
    }

    $list = @()
    for ($i = 1; $i -le [int]$count; $i++) {
        while ($true) {
            $info = Invoke-TcComRetry -OperationName "TIPC.Child($i)" -ScriptBlock {
                $n = $tipc.Child($i)
                $xml = $null
                if ($null -ne $n) { try { $xml = [string]$n.ProduceXml($false) } catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; $xml = $null } }
                # not readable -> $null (#67 N3), never 0 (= enabled); [int]$null would be 0
                $dis = $null
                $v = Read-TcComValue -Object $n -Name 'Disabled'
                if ($null -ne $v) { try { $dis = [int]$v } catch { $dis = $null } }
                @{ Name = [string](Read-TcComValue -Object $n -Name 'Name'); Path = [string](Read-TcComValue -Object $n -Name 'PathName'); Xml = $xml; Disabled = $dis }
            }
            if (-not [string]::IsNullOrWhiteSpace($info.Path) -and $null -ne $info.Disabled) { break }
            if ($rereadSw.ElapsedMilliseconds + $pauseMs -gt $limitMs) { break }
            Start-Sleep -Milliseconds $pauseMs
        }
        $port = $null
        if (-not [string]::IsNullOrWhiteSpace($info.Xml)) {
            $ports = @([regex]::Matches($info.Xml, '<AdsPort>(\d+)</AdsPort>') | ForEach-Object { [int]$_.Groups[1].Value })
            $plcPorts = @($ports | Where-Object { $_ -ge 800 -and $_ -le 899 })
            if ($plcPorts.Count -gt 0) { $port = $plcPorts[0] } elseif ($ports.Count -gt 0) { $port = $ports[0] }
        }
        $projectFile = $null
        if (-not [string]::IsNullOrWhiteSpace($info.Xml)) {
            $pm = [regex]::Match($info.Xml, '(?s)<PlcProjectDef\b.*?<ProjectPath>([^<]+)</ProjectPath>')
            if ($pm.Success) {
                $pf = [System.Net.WebUtility]::HtmlDecode($pm.Groups[1].Value).Trim()
                # only an absolute path is usable (the base of a relative one is not known here)
                if (-not [string]::IsNullOrWhiteSpace($pf) -and [IO.Path]::IsPathRooted($pf)) { $projectFile = $pf }
            }
        }
        # round 6 step 7-3 (re #345, measured 2026-12-17, an IDE that had just opened the solution): Name answered '' once while
        # PathName / ProduceXml of the same item were read. The node's name is the last part of its PathName (TIPC^<Plc>).
        if ([string]::IsNullOrWhiteSpace($info.Name) -and -not [string]::IsNullOrWhiteSpace($info.Path)) {
            $tail = ([string]$info.Path).Split('^')[-1]
            if (-not [string]::IsNullOrWhiteSpace($tail)) { $info.Name = $tail }
        }
        $list += [PSCustomObject]@{
            name        = $info.Name
            nodePath    = $info.Path
            projectPath = "$($info.Path)^$($info.Name) Project"
            adsPort     = $port
            disabled    = $(if ($null -eq $info.Disabled) { $null } else { $info.Disabled -ne 0 })
            projectFile = $projectFile
        }
    }
    return $list
}

function Find-TcPlcProject {
    <#
    .SYNOPSIS
        Picks one entry of Get-TcPlcProjectList by name or tree path.
    .DESCRIPTION
        -Spec may be the PLC name ('FrameworkUnitTest'), the PLC node path
        ('TIPC^FrameworkUnitTest'), the project path ('TIPC^FrameworkUnitTest^FrameworkUnitTest
        Project') or any deeper path below it; compared case-insensitively. Returns $null
        when nothing matches.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$List,
        [Parameter(Mandatory)][string]$Spec
    )
    $s = $Spec.Trim()
    foreach ($p in $List) {
        if ($s -ieq $p.name -or $s -ieq $p.nodePath -or $s -ieq $p.projectPath) { return $p }
    }
    foreach ($p in $List) {
        if ($s.StartsWith("$($p.nodePath)^", [StringComparison]::OrdinalIgnoreCase)) { return $p }
    }
    # The list can be empty right after a restart (TIPC not enumerable yet): a full tree path
    # is then used as given, port unknown (old behaviour).
    if (@($List).Count -eq 0 -and $s -match '^TIPC\^([^\^]+)') {
        $plc = $Matches[1]
        $proj = if ($s -match '^TIPC\^[^\^]+\^') { $s } else { "TIPC^$plc^$plc Project" }
        return [PSCustomObject]@{ name = $plc; nodePath = "TIPC^$plc"; projectPath = $proj; adsPort = $null; disabled = $false }
    }
    return $null
}
