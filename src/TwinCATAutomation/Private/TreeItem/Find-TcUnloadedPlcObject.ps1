# refs #279: the last check before CheckAllObjects (Test-TcPlcProject) may say passed = true. An object whose file XAE could not load shows
# ItemType 0 in GetProjectTree. Measured 2026-12-16, 4026 VS2022, 5 kinds of damage: all 5 showed 0 there, two of them (no
# <Declaration> element, no </Declaration> end tag) while CheckAllObjects returned True and the Error List had no row about them.
# NOT known: GetProjectTree does [int]$item.ItemType, and PowerShell turns a getter that throws into $null and that into 0, so the 0 may be a
# real 0 or an exception. Here the first is 'unloaded', the second 'node-unreadable' (not verified); neither is a pass.
# This walk itself has not run on an IDE yet (unit tests only).
#
# Time limit: a whole solution (4975 nodes, 3 PLC projects) took 64.6 / 32.7 / 32.5 s through Get-TcProjectTree (measured 2026-12-16), which
# reads Name / PathName / ItemType / ItemSubType / ChildCount / Child(i) per node. This walk reads ItemType / ChildCount / Child(i) of ONE PLC
# project, so it should need less (not measured). 120 s = the slowest measured walk and nearly the same again.
$script:TcTreeScanMaxSec = 120
$script:TcTreeScanMaxDepth = 64          # levels below the project node; the deepest measured was 7 (a guard against a tree that never ends)

function Find-TcUnloadedPlcObject {
    <#
    .SYNOPSIS
        Walks the tree below a '<Plc> Project' node and returns the objects with ItemType 0 (XAE could not load them):
        { complete; reason; nodes; sec; maxSec; unloaded[] (tree paths); unreadable[] (at most 20 tree paths) }.
    .DESCRIPTION
        complete = $true only when every node was reached and read within the limits; anything else has a reason and proves nothing:
        'timeout', 'depth-limit', 'node-unreadable' (ItemType / ChildCount / Child(i) failed or was $null), 'no-children' (the project
        node had none: the tree was not there), 'com-error: ...' (IDE_BUSY after the retries, any other COM failure).
        A $null ItemType is unreadable, never 0: PowerShell reads a property whose getter throws as $null, and [int]$null is 0.
        A node that cannot be read does not stop the walk (a broken object further on still decides).
        A busy IDE is retried by Invoke-TcComRetry; the state of the walk is kept outside its script block, so a retry goes on with the node
        it was at. IDE_CRASHED / IDE_MODAL_DIALOG are rethrown. The limit is checked between COM calls, a call that hangs is not cut off.
    .PARAMETER Item
        The '<Plc> Project' tree item.
    .PARAMETER Path
        Its tree path (the start of a reported path when PathName cannot be read).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Item,
        [Parameter(Mandatory)][string]$Path
    )
    $maxSec = [double]$script:TcTreeScanMaxSec
    $maxDepth = [int]$script:TcTreeScanMaxDepth
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $unloaded = [System.Collections.Generic.List[string]]::new()
    $unreadable = [System.Collections.Generic.List[string]]::new()
    $w = @{ nodes = 0; timeout = $false; deep = $false; noChildren = $false; error = $null }
    $newFrame = { param($i, [string]$p, [int]$d) [PSCustomObject]@{ Item = $i; Path = $p; Depth = $d; TypeRead = $false; Count = -1; Next = 1 } }
    $stack = [System.Collections.Generic.Stack[object]]::new()
    $stack.Push((& $newFrame $Item $Path 0))
    # $null = could not be read; busy / dead RPC is thrown (Invoke-TcComRetry)
    $readMember = {
        param($o, [string]$n)
        $v = $null
        try {
            $v = $o.$n
            # the getter may have thrown: InvokeMember says so, a busy IDE gets its retry
            if ($null -eq $v -and $o -is [System.__ComObject]) { $v = Get-TcComMember -Object $o -Name $n }
        }
        catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; $v = $null }
        $v
    }
    try {
        $null = Invoke-TcComRetry -OperationName 'Walk the PLC project tree' -TimeoutSec ([Math]::Max(1, [int]$maxSec) + 60) -ScriptBlock {
            while ($stack.Count -gt 0) {
                if ($watch.Elapsed.TotalSeconds -gt $maxSec) { $w.timeout = $true; break }
                $f = $stack.Peek()
                if (-not $f.TypeRead) {
                    $type = & $readMember $f.Item 'ItemType'
                    if ($null -eq $type) { $unreadable.Add($f.Path) }
                    elseif ([int]$type -eq 0) {
                        $p = [string](& $readMember $f.Item 'PathName')
                        $unloaded.Add($(if ([string]::IsNullOrWhiteSpace($p)) { $f.Path } else { $p }))
                    }
                    $f.TypeRead = $true
                    $w.nodes++
                }
                if ($f.Count -lt 0) {
                    $n = & $readMember $f.Item 'ChildCount'
                    if ($null -eq $n) { $unreadable.Add("$($f.Path) (ChildCount)"); $null = $stack.Pop(); continue }
                    $f.Count = [int]$n
                    if ($f.Depth -eq 0 -and $f.Count -eq 0) { $w.noChildren = $true }
                    if ($f.Count -gt 0 -and $f.Depth -ge $maxDepth) { $w.deep = $true; $null = $stack.Pop(); continue }
                }
                if ($f.Next -gt $f.Count) { $null = $stack.Pop(); continue }
                $childPath = "$($f.Path)^Child($($f.Next))"
                $child = $null
                try { $child = $f.Item.Child($f.Next) }
                catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw } }
                $f.Next++
                if ($null -eq $child) { $unreadable.Add($childPath); continue }
                $stack.Push((& $newFrame $child $childPath ($f.Depth + 1)))
            }
        }
    }
    catch {
        $mapped = ConvertTo-TcAdsErrorCode -InputObject $_
        if ($null -ne $mapped -and @('IDE_CRASHED', 'IDE_MODAL_DIALOG') -contains $mapped.Code) { throw }
        $w.error = [string]$_.Exception.Message
    }
    $watch.Stop()
    $reason = $null
    if ($null -ne $w.error) { $reason = "com-error: $($w.error)" }
    elseif ($w.timeout) { $reason = "timeout: not finished after $maxSec s" }
    elseif ($unreadable.Count -gt 0) { $reason = "node-unreadable: $($unreadable.Count) node(s), first $($unreadable[0])" }
    elseif ($w.deep) { $reason = "depth-limit: the tree is deeper than $maxDepth levels" }
    elseif ($w.noChildren) { $reason = 'no-children: the PLC project node has no child' }
    [PSCustomObject]@{
        complete   = ($null -eq $reason)
        reason     = $reason
        nodes      = [int]$w.nodes
        sec        = [Math]::Round($watch.Elapsed.TotalSeconds, 2)
        maxSec     = $maxSec
        unloaded   = $unloaded.ToArray()
        unreadable = @($unreadable | Select-Object -First 20)
    }
}
