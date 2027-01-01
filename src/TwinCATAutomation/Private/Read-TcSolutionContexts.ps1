# One reader of DTE SolutionConfigurations / SolutionContexts (#363). Set-TcTarget, Build-TcProject, Get-TcIdeInfo, Connect-TcIde and
# Reset-TcSolution all read the contexts through it.
#
# Measured 2026-12-25 (VS2022 VisualStudio.DTE.17.0 + TwinCAT 4026, solution with 14 configurations x 4 projects, two fresh IDEs): for
# about 60 s after Connect-TcIde returned, a PowerShell foreach over these collections gave $null instead of some items (12 of 392
# contexts; whole configurations as well), the .NET IEnumerable did the same (8 of 392); Count + Item(i) through IDispatch, read in the
# same passes, gave every item and every property (0 of 392 missing, no HRESULT). So the collections are read with Count + Item(i).
# One pass over all 56 contexts took 1.4 .. 7.6 s in that time and about 0.2 s later.

function Read-TcComValue {
    <#
    .SYNOPSIS
        One property of a COM object through Get-TcComMember (InvokeMember, which reports a failing getter; the PowerShell COM
        adapter answers $null). $null when the object is $null or the member cannot be read; a busy / dead-RPC error is thrown
        (Test-TcComMustRethrow), so call it inside an Invoke-TcComRetry script block.
    #>
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Object) { return $null }
    try { return , (Get-TcComMember -Object $Object -Name $Name) }
    catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; return $null }
}

function Read-TcComValueRetry {
    <#
    .SYNOPSIS
        Read-TcComValue for code that is NOT inside an Invoke-TcComRetry script block: a busy IDE is retried (Invoke-TcComRetry), and
        when it stays busy IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG / IDE_TIMEOUT is thrown. $null when the object is $null or the
        member cannot be read for another reason.
    .DESCRIPTION
        '$item.Name' must not be used for a COM object: a getter the IDE rejects (0x80010001) gives $null without an error, and
        [string]$null is '', [int]$null is 0. Every read, the first one too, runs in Invoke-TcComRetry: under its modal dialog
        watchdog and the call deadline ($script:TcComCallDeadline). Measured 2027-01-01 (VS2022): about 33 ms per read, 1 ms without.
    #>
    param([AllowNull()][object]$Object, [Parameter(Mandatory)][string]$Name, [int]$MaxRetries = 5, [string]$OperationName)
    if ($null -eq $Object) { return $null }
    $__rvObject = $Object
    $__rvName = $Name
    if ([string]::IsNullOrWhiteSpace($OperationName)) { $OperationName = "Read $Name" }
    return , (Invoke-TcComRetry -MaxRetries $MaxRetries -OperationName $OperationName -ScriptBlock { Write-Output -NoEnumerate (Read-TcComValue -Object $__rvObject -Name $__rvName) })
}

function Read-TcChildCount {
    <#
    .SYNOPSIS
        ITcSmTreeItem.ChildCount as [int]; throws when it cannot be read (never 0). Call it inside an Invoke-TcComRetry script block.
    #>
    param([Parameter(Mandatory)][object]$Item)
    $n = Read-TcComValue -Object $Item -Name 'ChildCount'
    if ($null -eq $n -or [string]::IsNullOrWhiteSpace([string]$n)) { throw 'ChildCount of a tree item could not be read (no value); its children are unknown' }
    return [int]$n
}

function Read-TcChildName {
    <#
    .SYNOPSIS
        ITcSmTreeItem.Name of a child; throws when it cannot be read (never ''). Call it inside an Invoke-TcComRetry script block.
    #>
    param([Parameter(Mandatory)][object]$Item)
    $n = [string](Read-TcComValue -Object $Item -Name 'Name')
    if ([string]::IsNullOrWhiteSpace($n)) { throw 'Name of a tree item could not be read (no value); the list of children would be incomplete' }
    return $n
}

function Get-TcChildItem {
    <#
    .SYNOPSIS
        ITcSmTreeItem.Child(-Index); throws when it gives nothing (a skipped child would read as "no such child"). Call it inside an
        Invoke-TcComRetry script block.
    #>
    param([Parameter(Mandatory)][object]$Item, [Parameter(Mandatory)][int]$Index)
    $c = $null
    $why = 'no value'
    try { $c = $Item.Child($Index) } catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; $why = $_.Exception.Message }
    if ($null -eq $c) { throw "Child $Index of a tree item could not be read ($why); the list of children would be incomplete" }
    Write-Output -NoEnumerate $c
}

function Get-TcComItemList {
    <#
    .SYNOPSIS
        The items of a DTE collection as an array, an item that was not given as $null (never dropped). A COM collection is read with
        Count + Item(1..Count), never with foreach (see the top of this file); anything else (unit-test mocks) is enumerated.
        $null when the collection itself or its Count cannot be read. Throws a busy / dead-RPC error.
    #>
    param([AllowNull()][object]$Collection)
    if ($null -eq $Collection) { return $null }
    $list = [System.Collections.ArrayList]::new()
    if ($Collection -is [System.__ComObject]) {
        $n = Read-TcComValue -Object $Collection -Name 'Count'
        if ($null -eq $n) { return $null }
        for ($i = 1; $i -le [int]$n; $i++) {
            $item = $null
            try { $item = Get-TcComMember -Object $Collection -Name 'Item' -Arguments @($i) -Method }
            catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; $item = $null }
            $null = $list.Add($item)
        }
    }
    else { foreach ($item in $Collection) { $null = $list.Add($item) } }
    Write-Output -NoEnumerate $list.ToArray()
}

function Read-TcConfigurationRow {
    # One SolutionConfiguration with its contexts as plain values; ContextsRead $false = SolutionContexts could not be read.
    param([AllowNull()][object]$Config, [int]$Index)
    $rows = [System.Collections.ArrayList]::new()
    $items = Get-TcComItemList -Collection (Read-TcComValue -Object $Config -Name 'SolutionContexts')
    foreach ($ctx in @($items)) {
        if ($null -eq $items) { break }
        # only a real bool (#67 M1): [bool]$null would read a failed getter as False
        $sb = Read-TcComValue -Object $ctx -Name 'ShouldBuild'
        $null = $rows.Add([PSCustomObject]@{
                ProjectName       = [string](Read-TcComValue -Object $ctx -Name 'ProjectName')
                ConfigurationName = [string](Read-TcComValue -Object $ctx -Name 'ConfigurationName')
                PlatformName      = [string](Read-TcComValue -Object $ctx -Name 'PlatformName')
                ShouldBuild       = $(if ($sb -is [bool]) { $sb } else { $null })
            })
    }
    [PSCustomObject]@{
        Index        = $Index
        Name         = [string](Read-TcComValue -Object $Config -Name 'Name')
        PlatformName = [string](Read-TcComValue -Object $Config -Name 'PlatformName')
        ContextsRead = ($null -ne $items)
        Contexts     = $rows.ToArray()
        Com          = $Config
    }
}

function Read-TcConfigurationRows {
    # One pass (no re-read) over -Config, the active configuration or all of them. Call it inside Invoke-TcComRetry.
    param([ValidateSet('Active', 'All', 'Config')][string]$Scope, [AllowNull()][object]$Config)
    $out = [System.Collections.ArrayList]::new()
    if ($Scope -eq 'Config') { $null = $out.Add((Read-TcConfigurationRow -Config $Config -Index 0)) }
    else {
        $sb = Read-TcComValue -Object (Read-TcComValue -Object $script:TcDte -Name 'Solution') -Name 'SolutionBuild'
        if ($Scope -eq 'Active') { $null = $out.Add((Read-TcConfigurationRow -Config (Read-TcComValue -Object $sb -Name 'ActiveConfiguration') -Index 0)) }
        else {
            $cfgs = Get-TcComItemList -Collection (Read-TcComValue -Object $sb -Name 'SolutionConfigurations')
            if ($null -eq $cfgs) { throw 'SolutionBuild.SolutionConfigurations could not be read' }
            $i = 0
            foreach ($c in $cfgs) { $null = $out.Add((Read-TcConfigurationRow -Config $c -Index $i)); $i++ }
        }
    }
    Write-Output -NoEnumerate $out.ToArray()
}

function Get-TcContextGaps {
    <#
    .SYNOPSIS
        What a pass of Read-TcConfigurationRows could not read.
    .OUTPUTS
        @{ Any (something is missing: read again); Unnamed (int: contexts without a project name); UnreadConfigs (int: configurations
           that are $null, have no name or whose SolutionContexts could not be read);
           Text ($null, or which contexts / configurations have no name; index 0-based like data.platformMap '<unknown #n>') }
    #>
    param([AllowEmptyCollection()][object[]]$Rows, [switch]$IgnoreShouldBuild)
    $any = $false
    $ctxText = [System.Collections.Generic.List[string]]::new()
    $cfgText = [System.Collections.Generic.List[string]]::new()
    $unnamed = 0
    foreach ($r in @($Rows)) {
        $label = if ([string]::IsNullOrWhiteSpace($r.Name)) { "#$($r.Index)" } else { "#$($r.Index) '$($r.Name)'" }
        if ($null -eq $r.Com -or [string]::IsNullOrWhiteSpace($r.Name) -or -not $r.ContextsRead) { $cfgText.Add($label); $any = $true }
        $pos = @()
        for ($i = 0; $i -lt @($r.Contexts).Count; $i++) {
            $c = $r.Contexts[$i]
            if ([string]::IsNullOrWhiteSpace($c.ProjectName)) { $pos += ($i + 1); $any = $true; continue }
            if ([string]::IsNullOrWhiteSpace($c.ConfigurationName) -or [string]::IsNullOrWhiteSpace($c.PlatformName)) { $any = $true }
            if (-not $IgnoreShouldBuild -and $null -eq $c.ShouldBuild) { $any = $true }
        }
        if ($pos.Count -gt 0) { $unnamed += $pos.Count; $ctxText.Add("$label 第 $($pos -join '、') 筆") }
    }
    $list = { param($l) $t = @($l | Select-Object -First 10) -join '; '; if ($l.Count -gt 10) { "$t; ..." } else { $t } }
    $text = @()
    if ($unnamed -gt 0) { $text += "有 $unnamed 筆 context 讀不到名稱($(& $list $ctxText))" }
    if ($cfgText.Count -gt 0) { $text += "有 $($cfgText.Count) 個 configuration 讀不到($(& $list $cfgText))" }
    [PSCustomObject]@{ Any = $any; Unnamed = $unnamed; UnreadConfigs = $cfgText.Count; Text = $(if ($text.Count -gt 0) { $text -join ';' } else { $null }) }
}

function Get-TcRereadLimitMs {
    # Time left for re-reads: -MaxMs, and what is left of the budget of the calling operation ($TcContextRereadBudget of
    # Set-TcSolutionPlatform, found through dynamic scope: @{ Watch; LimitMs }). Scaled by $script:TcContextRereadTimeScale (unit tests).
    param([int]$MaxMs)
    $scale = Get-TcTimeScale -Value $script:TcContextRereadTimeScale
    $left = $MaxMs * $scale
    $b = Get-Variable -Name TcContextRereadBudget -ValueOnly -ErrorAction Ignore
    if ($null -ne $b) { $left = [math]::Min($left, $b.LimitMs * $scale - $b.Watch.ElapsedMilliseconds) }
    [int][math]::Max(0, $left)
}

function Read-TcSolutionContexts {
    <#
    .SYNOPSIS
        SolutionContexts of the active / all / one configuration, the whole list read again while anything in it is missing (#363).
    .DESCRIPTION
        A busy IDE is retried by Invoke-TcComRetry. A pass that ends without an error but with a missing item or value is repeated as a
        whole after 500 ms (the next pass may miss another item, so a single one is never patched), until nothing is missing or the
        time is up; no pass starts that would, taking as long as the last one, end after the limit. What is still missing is reported
        (Gaps), never guessed: the callers fail closed on it (#67).
    .OUTPUTS
        @{ Rows (Read-TcConfigurationRow); Gaps (Get-TcContextGaps); Reads }. Throws like Invoke-TcComRetry.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('Active', 'All', 'Config')][string]$Scope,
        [AllowNull()][object]$Config,
        [int]$MaxMs = 15000,
        [int]$MaxRetries = 3,
        [string]$OperationName = 'SolutionContexts',
        [switch]$IgnoreShouldBuild
    )
    $limit = Get-TcRereadLimitMs -MaxMs $MaxMs
    $pause = [int][math]::Max(1, 500 * (Get-TcTimeScale -Value $script:TcContextRereadTimeScale))
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    for ($reads = 1; ; $reads++) {
        $start = $sw.ElapsedMilliseconds
        $rows = Invoke-TcComRetry -MaxRetries $MaxRetries -OperationName $OperationName -ScriptBlock { Read-TcConfigurationRows -Scope $Scope -Config $Config }
        $gaps = Get-TcContextGaps -Rows $rows -IgnoreShouldBuild:$IgnoreShouldBuild
        $pass = $sw.ElapsedMilliseconds - $start
        if (-not $gaps.Any -or $sw.ElapsedMilliseconds + $pause + $pass -gt $limit) { break }
        Write-Verbose "Read-TcSolutionContexts ($Scope): pass $reads incomplete ($($gaps.Text)); reading everything again."
        Start-Sleep -Milliseconds $pause
    }
    [PSCustomObject]@{ Rows = $rows; Gaps = $gaps; Reads = $reads }
}
