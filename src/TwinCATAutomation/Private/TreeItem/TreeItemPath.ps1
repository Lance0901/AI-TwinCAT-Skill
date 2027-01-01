# Generic tree item primitives (complete-automation-interface phase 1, task 2.2): path checks and
# ITcSysManager.LookupTreeItem wrapper shared by Get-TcTreeItem, Get-TcTreeItemXml, New-TcTreeItem,
# Set-TcTreeItemXml, Remove-TcTreeItem, Export-TcTreeItem and Import-TcTreeItem.
# TE1000 Automation Interface manual v1.7.0
# (https://download.beckhoff.com/download/document/automation/twincat3/TC3_Automation_Interface_EN.pdf):
#   5.1.1.3 ITcSysManager::LookupTreeItem (p.38): path name separated by '^', TSM_E_ITEMNOTFOUND when it
#           cannot be resolved (numeric value 0x98510001 is measured, see ConvertTo-TcTsmErrorCode).
#   5.2.1   ITcSmTreeItem (p.56): Name, PathName, ItemType, ItemSubType, ItemSubTypeName, ChildCount, Child.
#   ITcSmTreeItem.Disabled (RW): a DISABLED_STATE value although the property table says BOOL
#           (https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425809675.html);
#           DISABLED_STATE: SMDS_NOT_DISABLED = 0, SMDS_DISABLED = 1, SMDS_PARENT_DISABLED = 2 (read-only,
#           set when a parent is disabled) (https://infosys.beckhoff.com/content/1033/tc3_automationinterface/21842771467.html).

# Top-level abbreviations that are probed when not even the first path segment resolves. Taken from the
# paths used in TE1000 v1.7.0 samples (TIPC, TIID, TIRC, TIRS, TIRT 6.3.1, TINC 6.3.2); only the ones
# that LookupTreeItem actually resolves are reported. TIRR = route settings (6.3.11 p.211; its
# ItemName is 'Routes', measured 2026-11-01 4026 VS2022, verification/phase3-probe.md question 22).
$script:TcTreeRootCandidates = @('TIPC', 'TIID', 'TIRC', 'TIRS', 'TIRT', 'TINC', 'TIRR')

# Upper bound of child names listed in data / hints (a TIID with hundreds of terminals stays readable).
$script:TcTreeItemMaxChildNames = 200

# #321 review M1: call deadline in seconds of Export-TcTreeItem / Remove-TcTreeItem, counted from the start of
# the cmdlet. Every modal-dialog gate only gets the time left until it (prepare + scan, Find-TcIdeModalDialogWithin);
# with less than 2 s left the gate does not scan and the operation is refused (MODAL_SCAN_INCOMPLETE reason
# no-budget). The same deadline is set for Invoke-TcComRetry ($script:TcComCallDeadline, review r2): no COM call
# that goes through it - the project scan of Get-TcSysManager, lookup, ProduceXml, ExportChild, DeleteChild, a busy
# retry, the readback - starts after it (CALL_DEADLINE_EXCEEDED; after DeleteChild was called: not verified, backups
# reported). Plain property reads of a tree item (Name, ItemType, ChildCount, Child(i)) do not go through
# Invoke-TcComRetry and are not stopped by it (#327). The MCP tool timeout
# (tools.json timeoutMs, Export-ToolSchema.ps1) runs over the WHOLE call: deadline + $script:TcTreeItemAfterDeadlineSec
# (35 s), so the last COM call, started before the deadline, has the rest of that time to return (less what the
# bridge spent before the cmdlet started); there is no separate timeout per COM call. ExportChild / DeleteChild
# themselves cannot be interrupted (synchronous COM, CODING_STANDARDS section 1): one still running when the
# bridge timeout ends is cut (BRIDGE_TIMEOUT) and its outcome is unknown. Both deadlines hold every gate at the
# ModalScanTimeoutSec maximum (60 s) plus the 60 s prepare cap (Export 1 gate = 120 s, Remove 2 gates = 240 s).
# Unit tests lower them (tests/Unit/tree-item-tools.ps1, modal-scan-incomplete.ps1 W6).
$script:TcTreeItemCallDeadlineSec = @{ 'Export-TcTreeItem' = 145; 'Remove-TcTreeItem' = 265 }
$script:TcTreeItemAfterDeadlineSec = 35

function Test-TcTreePath {
    <#
    .SYNOPSIS
        Returns $null when -Path is an acceptable full tree path, else the reason.
    .DESCRIPTION
        Rejected: empty / whitespace, wildcards (* or ?; the modifying tools must never act on a
        pattern), an empty segment (leading / trailing '^' or '^^').
    .PARAMETER Path
        Tree path to check.
    #>
    [CmdletBinding()]
    param([Parameter()][AllowNull()][AllowEmptyString()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return 'path is empty' }
    if ($Path.IndexOfAny([char[]]@('*', '?')) -ge 0) { return "wildcards (* ?) are not accepted, give the full tree path: '$Path'" }
    if ($Path.StartsWith('^') -or $Path.EndsWith('^') -or $Path.Contains('^^')) { return "empty path segment in '$Path'" }
    return $null
}

function Get-TcTreePathParent {
    <#
    .SYNOPSIS
        Parent tree path ('TIRT^PlcTask' -> 'TIRT'); $null for a top-level path.
    .PARAMETER Path
        Full tree path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $i = $Path.LastIndexOf('^')
    if ($i -lt 1) { return $null }
    return $Path.Substring(0, $i)
}

function Get-TcTreePathLeaf {
    <#
    .SYNOPSIS
        Last segment of a tree path ('TIRT^PlcTask' -> 'PlcTask').
    .PARAMETER Path
        Full tree path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $i = $Path.LastIndexOf('^')
    if ($i -lt 0) { return $Path }
    return $Path.Substring($i + 1)
}

function Get-TcTreeItemDirectChild {
    <#
    .SYNOPSIS
        The direct children of a tree item in Child(i) order: [PSCustomObject]@{ Item; Path }[] (#177, #182).
    .DESCRIPTION
        ITcSmTreeItem.Child(i) (1-based, up to ChildCount) of an EtherCAT device also returns the terminals
        below a coupler (measured 2026-11-08, 4024 TcXaeShell 32-bit, BFH-1650: Device 1 ChildCount 9 =
        Term 7 (EK1200) + its 8 terminals, whose PathName is TIID^Device 1 (EtherCAT)^Term 7 (EK1200)^...).
        Shared by Get-TcIoTree, Get-TcTreeItem (LookupTreeItem) and Get-TcTreeItemChildNames -DirectOnly
        (nearestChildren of TREEITEM_NOT_FOUND).
        Rules, in this order:
        1. A child whose PathName cannot be read (or is empty) is kept: it cannot be placed, and dropping
           it would hide a real child.
        2. -ParentPath given: a child is kept when its PathName without the last '^' segment equals
           -ParentPath (case-insensitive); every other child (a grandchild) is skipped.
        3. -ParentPath empty (the parent's PathName could not be read and the caller has no path for it):
           a child is kept when its PathName has the fewest '^' segments of all readable child paths. A
           grandchild always has more segments than a direct child, so it is skipped as soon as one
           direct child has a readable PathName. Limit: when no direct child has a readable PathName,
           the shallowest readable paths are grandchildren and they are kept.
        A busy or dead-RPC COM error (RPC_E_CALL_REJECTED 0x80010001 ...) and IDE_BUSY / IDE_CRASHED /
        IDE_MODAL_DIALOG / IDE_TIMEOUT from ChildCount, Child(i) or PathName are rethrown
        (Test-TcComMustRethrow): inside Invoke-TcComRetry the raw COM error is retried or classified,
        never turned into a missing child (#184 review). Any other failure of Child(i) (throws or
        returns $null) skips that child and is counted in -Stats.Unreadable. A ChildCount that cannot be
        read for another reason gives no children and sets -Stats.ChildCountUnreadable. ChildCount and
        PathName are read with Read-TcComValue, because '$item.ChildCount' gives $null without an error
        when the IDE rejects the getter. Call this function inside Invoke-TcComRetry.
    .PARAMETER Item
        ITcSmTreeItem.
    .PARAMETER ParentPath
        Full tree path of -Item: its PathName, or the path the caller used to reach it when PathName
        cannot be read. Empty = unknown (rule 3).
    .PARAMETER Stats
        Optional hashtable; receives Unreadable (number of Child(i) that could not be read) and
        ChildCountUnreadable ($true when ChildCount could not be read).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Item,
        [Parameter()][AllowNull()][AllowEmptyString()][string]$ParentPath,
        [Parameter()][hashtable]$Stats
    )
    $count = 0
    $unreadable = 0
    $countUnreadable = $false
    try {
        $raw = Read-TcComValue -Object $Item -Name 'ChildCount'
        if ($null -eq $raw) { $countUnreadable = $true } else { $count = [int]$raw }
    }
    catch {
        if (Test-TcComMustRethrow -ErrorRecord $_) { throw }
        $count = 0
        $countUnreadable = $true
    }
    $all = [System.Collections.Generic.List[object]]::new()
    for ($i = 1; $i -le $count; $i++) {
        try {
            $c = $Item.Child($i)
            if ($null -eq $c) { $unreadable++; continue }
            $p = [string](Read-TcComValue -Object $c -Name 'PathName')
            $all.Add([PSCustomObject]@{ Item = $c; Path = $p })
        }
        catch {
            if (Test-TcComMustRethrow -ErrorRecord $_) { throw }
            $unreadable++
            continue
        }
    }
    if ($null -ne $Stats) {
        $Stats['Unreadable'] = $unreadable
        $Stats['ChildCountUnreadable'] = $countUnreadable
    }
    $minDepth = -1
    if ([string]::IsNullOrEmpty($ParentPath)) {
        foreach ($k in $all) {
            if ([string]::IsNullOrEmpty($k.Path)) { continue }
            $d = $k.Path.Split('^').Count
            if ($minDepth -lt 0 -or $d -lt $minDepth) { $minDepth = $d }
        }
    }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($k in $all) {
        if ([string]::IsNullOrEmpty($k.Path)) { $out.Add($k); continue }
        if ([string]::IsNullOrEmpty($ParentPath)) {
            if ($k.Path.Split('^').Count -eq $minDepth) { $out.Add($k) }
            continue
        }
        $cut = $k.Path.LastIndexOf('^')
        if ($cut -gt 0 -and $k.Path.Substring(0, $cut) -ieq $ParentPath) { $out.Add($k) }
    }
    return $out.ToArray()
}

function Get-TcTreeItemDirectChildInfo {
    <#
    .SYNOPSIS
        { Names; Count; Unreadable; Truncated; RawChildCount } of the direct children of a tree item (#187).
    .DESCRIPTION
        Same counting as LookupTreeItem (Get-TcTreeItem): Count = readable direct children + Child(i) that
        could not be read; Names are cut at -Max (default $script:TcTreeItemMaxChildNames); Truncated when
        Count > Names.Count or something was unreadable. RawChildCount is ITcSmTreeItem.ChildCount as XAE
        reports it (an EtherCAT device also counts the terminals below a coupler, measured 2026-11-08,
        4024 TcXaeShell 32-bit, BFH-1650: Device 1 = 9, 1 direct child); -1 when it cannot be read.
        Unreadable is -1 when ChildCount cannot be read (as LookupTreeItem's childrenUnreadable). Busy COM
        errors are rethrown (Get-TcTreeItemDirectChild).
    .PARAMETER Item
        ITcSmTreeItem.
    .PARAMETER Path
        Path the caller used to reach -Item; the parent path when PathName cannot be read.
    .PARAMETER Max
        Maximum number of names.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item, [Parameter()][AllowNull()][AllowEmptyString()][string]$Path, [int]$Max = 0)
    if ($Max -le 0) { $Max = $script:TcTreeItemMaxChildNames }
    Invoke-TcComRetry -OperationName "Direct children of $Path" -ScriptBlock {
        $own = [string](Read-TcComValue -Object $Item -Name 'PathName')
        if ([string]::IsNullOrWhiteSpace($own)) { $own = $Path }
        $stats = @{}
        $direct = @(Get-TcTreeItemDirectChild -Item $Item -ParentPath $own -Stats $stats)
        $unreadable = [int]$stats['Unreadable']
        $names = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $direct) {
            if ($names.Count -ge $Max) { break }
            # a Name without a value is left out of Names: Count stays higher, so Truncated says so
            $n = [string](Read-TcComValue -Object $k.Item -Name 'Name')
            if (-not [string]::IsNullOrWhiteSpace($n)) { $names.Add($n) }
        }
        $raw = -1
        if (-not $stats['ChildCountUnreadable']) { $v = Read-TcComValue -Object $Item -Name 'ChildCount'; if ($null -ne $v) { $raw = [int]$v } }
        $count = $direct.Count + $unreadable
        [PSCustomObject]@{
            Names         = $names.ToArray()
            Count         = $count
            Unreadable    = $(if ($stats['ChildCountUnreadable']) { -1 } else { $unreadable })
            Truncated     = (($count -gt $names.Count) -or ($unreadable -ne 0) -or [bool]$stats['ChildCountUnreadable'])
            RawChildCount = $raw
        }
    }
}

function Get-TcTreeItemChildNames {
    <#
    .SYNOPSIS
        Names of the children of a tree item (ITcSmTreeItem.ChildCount / Child(i), 1-based).
    .DESCRIPTION
        At most -Max names, in Child(i) order. Busy COM errors are retried (Invoke-TcComRetry; IDE_* when
        the IDE stays busy). A Child(i) that fails otherwise is skipped; a ChildCount or Name without a
        value throws (not with -DirectOnly, which only feeds hints). Returns a string array. Without -DirectOnly every Child(i) is listed as XAE returns it (the CreateChild /
        ImportChild / task program checks compare the same raw list before and after, and the task
        program tools rely on their own parent-mismatch check). -DirectOnly lists only the direct
        children (Get-TcTreeItemDirectChild, #182): used for nearestChildren of TREEITEM_NOT_FOUND.
    .PARAMETER Item
        ITcSmTreeItem.
    .PARAMETER Max
        Maximum number of names (default $script:TcTreeItemMaxChildNames).
    .PARAMETER DirectOnly
        Leave out the grandchildren that Child(i) of an EtherCAT device returns below a coupler.
    .PARAMETER ParentPath
        -DirectOnly only: the path the caller used to reach -Item, used as the parent path when
        PathName cannot be read (or is empty). Without it an unreadable PathName falls back to
        Get-TcTreeItemDirectChild rule 3.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item, [int]$Max = 0, [switch]$DirectOnly, [Parameter()][AllowNull()][AllowEmptyString()][string]$ParentPath)
    if ($Max -le 0) { $Max = $script:TcTreeItemMaxChildNames }
    $list = Invoke-TcComRetry -OperationName 'Child names of a tree item' -ScriptBlock {
        $names = [System.Collections.Generic.List[string]]::new()
        if ($DirectOnly) {
            # PowerShell variable names are case-insensitive: $own must not be named $parentPath.
            $own = [string](Read-TcComValue -Object $Item -Name 'PathName')
            if ([string]::IsNullOrWhiteSpace($own)) { $own = $ParentPath }
            foreach ($k in (Get-TcTreeItemDirectChild -Item $Item -ParentPath $own)) {
                if ($names.Count -ge $Max) { break }
                $n = [string](Read-TcComValue -Object $k.Item -Name 'Name')
                if (-not [string]::IsNullOrWhiteSpace($n)) { $names.Add($n) }
            }
        }
        else {
            $count = Read-TcChildCount -Item $Item
            for ($i = 1; $i -le $count -and $names.Count -lt $Max; $i++) {
                $c = $null
                try { $c = $Item.Child($i) } catch { if (Test-TcComMustRethrow -ErrorRecord $_) { throw }; continue }
                if ($null -ne $c) { $names.Add((Read-TcChildName -Item $c)) }
            }
        }
        Write-Output -NoEnumerate $names.ToArray()
    }
    return $list
}

# DISABLED_STATE value -> name (InfoSys link in the header).
$script:TcDisabledStateNames = @{ 0 = 'SMDS_NOT_DISABLED'; 1 = 'SMDS_DISABLED'; 2 = 'SMDS_PARENT_DISABLED' }

function Get-TcTreeItemDisabledState {
    <#
    .SYNOPSIS
        { disabled; disabledState } of a tree item from ITcSmTreeItem.Disabled (#172).
    .DESCRIPTION
        disabledState: the DISABLED_STATE name (SMDS_NOT_DISABLED / SMDS_DISABLED /
        SMDS_PARENT_DISABLED); disabled: $true for SMDS_DISABLED and SMDS_PARENT_DISABLED (the item is
        not active either way), $false for SMDS_NOT_DISABLED. Both $null when Disabled cannot be read
        or holds a value that is not one of the three: never guessed. A busy COM error is thrown: call it
        inside Invoke-TcComRetry.
    .PARAMETER Item
        ITcSmTreeItem.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item)
    $v = $null
    $raw = Read-TcComValue -Object $Item -Name 'Disabled'
    if ($null -ne $raw) { try { $v = [int]$raw } catch { $v = $null } }
    if ($null -eq $v -or -not $script:TcDisabledStateNames.ContainsKey($v)) {
        return [PSCustomObject]@{ disabled = $null; disabledState = $null }
    }
    [PSCustomObject]@{ disabled = ($v -ne 0); disabledState = $script:TcDisabledStateNames[$v] }
}

function Get-TcTreeItemSummary {
    <#
    .SYNOPSIS
        { name; path; itemType; subType; subTypeName; type; childCount; disabled; disabledState } of a tree item.
    .DESCRIPTION
        type: name from $script:TcPlcItemTypeNames (Get-TcProjectTree) when the ItemType is known,
        else the number as text. disabled / disabledState: Get-TcTreeItemDisabledState.
        Unreadable properties are -1 / $null. A busy COM error is thrown: call it inside Invoke-TcComRetry.
    .PARAMETER Item
        ITcSmTreeItem.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item)
    $num = { param($n) $v = Read-TcComValue -Object $Item -Name $n; if ($null -eq $v) { -1 } else { [int]$v } }
    $name = Read-TcComValue -Object $Item -Name 'Name'
    $path = Read-TcComValue -Object $Item -Name 'PathName'
    $itemType = & $num 'ItemType'
    $subType = & $num 'ItemSubType'
    $subTypeName = Read-TcComValue -Object $Item -Name 'ItemSubTypeName'
    $childCount = & $num 'ChildCount'
    $type = [string]$itemType
    if ($null -ne $script:TcPlcItemTypeNames -and $script:TcPlcItemTypeNames.ContainsKey($itemType)) { $type = $script:TcPlcItemTypeNames[$itemType] }
    $dis = Get-TcTreeItemDisabledState -Item $Item
    [PSCustomObject]@{
        name        = $name
        path        = $path
        itemType    = $itemType
        subType     = $subType
        subTypeName = $subTypeName
        type        = $type
        childCount    = $childCount
        disabled      = $dis.disabled
        disabledState = $dis.disabledState
    }
}

function Find-TcTreeItemNoThrow {
    <#
    .SYNOPSIS
        LookupTreeItem that returns $null for TSM_E_ITEMNOTFOUND instead of throwing.
    .DESCRIPTION
        Any other exception (IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG / CALL_DEADLINE_EXCEEDED from
        Invoke-TcComRetry, other COM errors) is rethrown, whatever the node is called (#325:
        ConvertTo-TcTsmErrorCode never reads "not found" out of a module error that quotes -Path).
    .PARAMETER SysManager
        ITcSysManager.
    .PARAMETER Path
        Full tree path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$SysManager, [Parameter(Mandatory)][string]$Path)
    try {
        $item = Invoke-TcComRetry -OperationName "LookupTreeItem $Path" -ScriptBlock { Write-Output -NoEnumerate $SysManager.LookupTreeItem($Path) }
        Write-Output -NoEnumerate $item
    }
    catch {
        $code = ConvertTo-TcTsmErrorCode -InputObject $_ -DefaultCode 'OTHER'
        if ($code -eq 'TREEITEM_NOT_FOUND') { return $null }
        throw
    }
}

function Get-TcTreeItemNotFoundDetail {
    <#
    .SYNOPSIS
        Nearest existing ancestor of a missing path and its children: { nearestPath; children; missingSegment }.
    .DESCRIPTION
        Walks up from the parent of -Path until LookupTreeItem resolves. When not even the first segment
        resolves, nearestPath is $null and children lists the top-level abbreviations that resolve
        ($script:TcTreeRootCandidates). missingSegment is the first segment below nearestPath.
    .PARAMETER SysManager
        ITcSysManager.
    .PARAMETER Path
        The full tree path that was not found.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$SysManager, [Parameter(Mandatory)][string]$Path)
    $segments = @($Path -split '\^')
    for ($n = $segments.Count - 1; $n -ge 1; $n--) {
        $prefix = ($segments[0..($n - 1)]) -join '^'
        $item = Find-TcTreeItemNoThrow -SysManager $SysManager -Path $prefix
        if ($null -ne $item) {
            return [PSCustomObject]@{
                nearestPath    = $prefix
                children       = @(Get-TcTreeItemChildNames -Item $item -DirectOnly -ParentPath $prefix)
                missingSegment = $segments[$n]
            }
        }
    }
    $roots = [System.Collections.Generic.List[string]]::new()
    foreach ($r in $script:TcTreeRootCandidates) {
        try { if ($null -ne (Find-TcTreeItemNoThrow -SysManager $SysManager -Path $r)) { $roots.Add($r) } } catch { continue }
    }
    [PSCustomObject]@{ nearestPath = $null; children = @($roots.ToArray()); missingSegment = $segments[0] }
}

function Format-TcTreeItemNotFoundHint {
    <#
    .SYNOPSIS
        Hint text for TREEITEM_NOT_FOUND from Get-TcTreeItemNotFoundDetail output.
    .PARAMETER Path
        The missing path.
    .PARAMETER Detail
        Output of Get-TcTreeItemNotFoundDetail.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][object]$Detail)
    $kids = @($Detail.children)
    $list = if ($kids.Count -gt 0) { ($kids | ForEach-Object { "'$_'" }) -join ', ' } else { '(none)' }
    # Cmdlet names only, never 'Tool (Cmdlet)': the MCP server rewrites each cmdlet name (and its
    # -Param value) into the tool name, which made 'LookupTreeItem (LookupTreeItem)' (phase1-2.8.md #5).
    if ($null -eq $Detail.nearestPath) {
        return "'$Path' not found: the first segment '$($Detail.missingSegment)' does not exist. Top-level nodes that resolve: $list. Use Get-TcTreeItem on one of them, or Get-TcProjectTree."
    }
    return "'$Path' not found: nearest existing parent is '$($Detail.nearestPath)', '$($Detail.missingSegment)' is not one of its children: $list. Use Get-TcTreeItem -Path '$($Detail.nearestPath)' to browse."
}

function New-TcTreeItemNotFoundResult {
    <#
    .SYNOPSIS
        TREEITEM_NOT_FOUND result whose hint names the nearest existing parent and its children.
    .DESCRIPTION
        data gets nearestPath / nearestChildren. When the lookup of the ancestors itself fails the hint
        falls back to the static table entry.
    .PARAMETER SysManager
        ITcSysManager.
    .PARAMETER Path
        The missing path.
    .PARAMETER Data
        Data object of the failing cmdlet (PSCustomObject); nearestPath / nearestChildren are added.
    .PARAMETER ParameterName
        Parameter that carried the path (message only).
    .PARAMETER Message
        Original exception message, if any.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$SysManager,
        [Parameter(Mandatory)][string]$Path,
        [Parameter()][object]$Data,
        [Parameter()][string]$ParameterName = 'Path',
        [Parameter()][string]$Message
    )
    if ($null -eq $Data) { $Data = [PSCustomObject]@{} }
    $hint = $null
    try {
        $detail = Get-TcTreeItemNotFoundDetail -SysManager $SysManager -Path $Path
        $Data | Add-Member -NotePropertyName nearestPath -NotePropertyValue $detail.nearestPath -Force
        $Data | Add-Member -NotePropertyName nearestChildren -NotePropertyValue @($detail.children) -Force
        $hint = Format-TcTreeItemNotFoundHint -Path $Path -Detail $detail
    }
    catch {
        $hint = Get-TcErrorHint -Code 'TREEITEM_NOT_FOUND'
    }
    $msg = "-$ParameterName tree item not found: $Path"
    if (-not [string]::IsNullOrWhiteSpace($Message)) { $msg += " ($Message)" }
    New-TcResult -Success $false -ErrorCode 'TREEITEM_NOT_FOUND' -ErrorMessage $msg -Hint $hint -Data $Data
}

function Resolve-TcTreeItem {
    <#
    .SYNOPSIS
        Checks -Path (Test-TcTreePath) and looks it up: @{ Item = <ITcSmTreeItem>; Result = $null } or
        @{ Item = $null; Result = <failed result> }.
    .DESCRIPTION
        Failed results: TREEITEM_PATH_INVALID (wildcard, empty segment) or TREEITEM_NOT_FOUND
        (New-TcTreeItemNotFoundResult). Exceptions other than "not found" (IDE_BUSY ...) are rethrown.
    .PARAMETER SysManager
        ITcSysManager.
    .PARAMETER Path
        Full tree path.
    .PARAMETER Data
        Data object attached to a failed result.
    .PARAMETER ParameterName
        Parameter name used in the message (default Path).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$SysManager,
        [Parameter()][AllowEmptyString()][AllowNull()][string]$Path,
        [Parameter()][object]$Data,
        [Parameter()][string]$ParameterName = 'Path'
    )
    $bad = Test-TcTreePath -Path $Path
    if ($null -ne $bad) {
        return @{ Item = $null; Result = (New-TcResult -Success $false -ErrorCode 'TREEITEM_PATH_INVALID' -Data $Data `
                    -ErrorMessage "-$ParameterName $bad" -Hint (Get-TcErrorHint -Code 'TREEITEM_PATH_INVALID')) }
    }
    $msg = $null
    $item = $null
    try {
        $item = Invoke-TcComRetry -OperationName "LookupTreeItem $Path" -ScriptBlock { Write-Output -NoEnumerate $SysManager.LookupTreeItem($Path) }
    }
    catch {
        $code = ConvertTo-TcTsmErrorCode -InputObject $_ -DefaultCode 'OTHER'
        if ($code -ne 'TREEITEM_NOT_FOUND') { throw }
        $msg = $_.Exception.Message
        $item = $null
    }
    if ($null -eq $item) {
        return @{ Item = $null; Result = (New-TcTreeItemNotFoundResult -SysManager $SysManager -Path $Path -Data $Data -ParameterName $ParameterName -Message $msg) }
    }
    return @{ Item = $item; Result = $null }
}

# Error codes a tree item cmdlet passes through unchanged (instead of its own default code), and that
# Invoke-TcTreeItemBackup and the best-effort catches rethrow instead of turning them into a warning.
$script:TcTreeItemPassThroughCodes = @('IDE_MODAL_DIALOG', 'IDE_CRASHED', 'IDE_TIMEOUT', 'IDE_BUSY', 'PLC_LOGGED_IN', 'CALL_DEADLINE_EXCEEDED')

function Get-TcTreeItemPassThroughError {
    <#
    .SYNOPSIS
        ConvertTo-TcAdsErrorCode result (@{ Code; Hint; Message }) when the error maps to one of
        $script:TcTreeItemPassThroughCodes, else $null. Never throws.
    .PARAMETER ErrorRecord
        ErrorRecord, exception or message.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()][object]$ErrorRecord)
    if ($null -eq $ErrorRecord) { return $null }
    $mapped = $null
    try { $mapped = ConvertTo-TcAdsErrorCode -InputObject $ErrorRecord } catch { $mapped = $null }
    if ($null -ne $mapped -and $script:TcTreeItemPassThroughCodes -contains $mapped.Code) { return $mapped }
    return $null
}

function Test-TcTreeItemFilePath {
    <#
    .SYNOPSIS
        Checks the -FilePath of ExportChild / ImportChild without throwing: $null when usable, else
        @{ Reason = 'not-absolute' | 'invalid-path'; Message }.
    .DESCRIPTION
        invalid-path: characters invalid in a path or in a file name (e.g. < > | " * ?), a path that
        GetFullPath rejects (e.g. a ':' inside a segment), or a path without a file name (a root such
        as C:\ or a path ending in a separator). Existence is checked by the caller.
    .PARAMETER FilePath
        The path to check.
    #>
    [CmdletBinding()]
    param([Parameter()][AllowNull()][AllowEmptyString()][string]$FilePath)
    $notAbsolute = @{ Reason = 'not-absolute'; Message = "-FilePath must be an absolute path (got '$FilePath')" }
    if ([string]::IsNullOrWhiteSpace($FilePath)) { return $notAbsolute }
    try {
        if ($FilePath.IndexOfAny([System.IO.Path]::GetInvalidPathChars()) -ge 0) { throw 'it contains characters that are invalid in a path' }
        if (-not [System.IO.Path]::IsPathRooted($FilePath)) { return $notAbsolute }
        $full = [System.IO.Path]::GetFullPath($FilePath)
        $leaf = [System.IO.Path]::GetFileName($full)
        if ([string]::IsNullOrEmpty($leaf)) { throw 'it has no file name (a root folder, or a path ending in a separator)' }
        if ($leaf.IndexOfAny([System.IO.Path]::GetInvalidFileNameChars()) -ge 0) { throw 'the file name contains characters that are invalid in a file name' }
        if ([string]::IsNullOrEmpty([System.IO.Path]::GetDirectoryName($full))) { throw 'it has no folder' }
    }
    catch {
        return @{ Reason = 'invalid-path'; Message = "-FilePath '$FilePath' is not a valid file path: $($_.Exception.Message)" }
    }
    return $null
}

function Get-TcTreeItemDialogResult {
    <#
    .SYNOPSIS
        IDE_MODAL_DIALOG result when a modal dialog is open in the IDE (Find-TcIdeModalDialog), else $null.
    .DESCRIPTION
        Called right before each synchronous modifying COM call of the tree tools (ConsumeXml,
        CreateChild, DeleteChild, ExportChild, ImportChild), as New-TcPlcObject does before CreateChild:
        Invoke-TcComRetry only classifies a call after it returned, so a dialog has to be caught
        before a call that cannot be interrupted (CODING_STANDARDS.md section 1).
    .PARAMETER Operation
        The operation that was NOT attempted (message).
    .PARAMETER Data
        Data attached to the result.
    .PARAMETER TimeoutSec
        Upper bound of the UI Automation scan (phase 2 of Find-TcIdeModalDialog), 1..60, default 5
        (the Find-TcIdeModalDialog default; every caller that does not pass it keeps that). The
        prepare phase (UIA load, type compile) is NOT part of it: it has its own cap
        ($script:TcUiaScanPrepareTimeoutSec, default 60 s). A longer value only waits longer for a
        slow scan; a scan that does not finish in time is still MODAL_SCAN_INCOMPLETE (#321).
    .PARAMETER HintCommand
        Cmdlet with -ModalScanTimeoutSec to name in the MODAL_SCAN_INCOMPLETE hint when the scan did not
        complete (Get-TcTreeItemScanHint: the next step depends on why). Not used for a dialog.
    .PARAMETER BudgetSec
        #321 review M1: seconds left until the caller's call deadline. Given: prepare + scan together stay within
        it (Find-TcIdeModalDialogWithin, scan at most -TimeoutSec); under 2 s nothing is scanned and the result is
        MODAL_SCAN_INCOMPLETE reason no-budget. Not given: Find-TcIdeModalDialog as before.
    .PARAMETER Strict
        #321 review B1: Find-TcIdeModalDialog -Strict (unknown / gone IDE process, unreadable windows -> incomplete;
        untitled modal -> dialog). Used by the ExportChild / DeleteChild gates.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Operation,
        [Parameter()][object]$Data,
        [Parameter()][ValidateRange(1, 60)][int]$TimeoutSec = 5,
        [Parameter()][string]$HintCommand,
        [Parameter()][double]$BudgetSec,
        [Parameter()][switch]$Strict
    )
    if ($PSBoundParameters.ContainsKey('BudgetSec')) {
        $wp = @{ BudgetSec = $BudgetSec; MaxScanSec = $TimeoutSec }
        if ($Strict) { $wp['Strict'] = $true }
        $dialog = Find-TcIdeModalDialogWithin @wp
    }
    else {
        $fp = @{ TimeoutSec = $TimeoutSec }
        if ($Strict) { $fp['Strict'] = $true }   # only when set: mocks of Find-TcIdeModalDialog without -Strict keep working
        $dialog = Find-TcIdeModalDialog @fp
    }
    if ($null -eq $dialog) { return $null }
    # Incomplete scan (#42): unknown, never "no dialog" -> MODAL_SCAN_INCOMPLETE, nothing attempted.
    if ((Test-TcModalScanIncomplete $dialog) -and -not [string]::IsNullOrWhiteSpace($HintCommand)) {
        $p = @{ Scan = $dialog; Operation = $Operation; HintSuffix = (Get-TcTreeItemScanHint -Command $HintCommand -TimeoutSec $TimeoutSec -Scan $dialog -Strict:$Strict) }
        if ($null -ne $Data) { $p['Data'] = $Data }
        return New-TcModalScanIncompleteResult @p
    }
    $p = @{ Dialog = $dialog; Operation = $Operation }
    if ($null -ne $Data) { $p['Data'] = $Data }
    return New-TcModalDialogResult @p
}

function Set-TcComCallDeadline {
    <#
    .SYNOPSIS
        Sets $script:TcComCallDeadline (checked by Invoke-TcComRetry) to the start of -Watch + the call deadline
        of -Command (#321 review r2, M1) and returns the previous value for the caller's finally block. An
        earlier deadline already set (an outer caller) is kept.
    .DESCRIPTION
        #327: -Watch is the stopwatch Get-TcTreeItemCallBudgetSec uses for the dialog gates, so the gates and
        the COM calls have the same deadline however late in the cmdlet this is called. Call it before the
        first COM call (Get-TcSysManager may scan the projects, with busy retries).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Command, [Parameter(Mandatory)][System.Diagnostics.Stopwatch]$Watch)
    $prev = $script:TcComCallDeadline
    $mine = (Get-TcComClockUtc).AddSeconds((Get-TcTreeItemCallBudgetSec -Command $Command -Watch $Watch))
    if ($null -eq $prev -or $mine -lt [DateTime]$prev) { $script:TcComCallDeadline = $mine }
    return $prev   # a DateTime or $null (not wrapped: @($null) would read as a deadline)
}

function Test-TcComCallDeadlinePassed {
    <#
    .SYNOPSIS
        $true when a call deadline is set ($script:TcComCallDeadline) and has passed.
    #>
    [CmdletBinding()]
    param()
    ($null -ne $script:TcComCallDeadline -and (Get-TcComClockUtc) -ge [DateTime]$script:TcComCallDeadline)
}

function Get-TcTreeItemCallBudgetSec {
    <#
    .SYNOPSIS
        Seconds left until the call deadline of -Command ($script:TcTreeItemCallDeadlineSec, #321 review M1),
        measured by -Watch (started when the cmdlet started). Negative once it has passed.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Command, [Parameter(Mandatory)][System.Diagnostics.Stopwatch]$Watch)
    $dl = 0
    if ($null -ne $script:TcTreeItemCallDeadlineSec -and $script:TcTreeItemCallDeadlineSec.ContainsKey($Command)) { $dl = [double]$script:TcTreeItemCallDeadlineSec[$Command] }
    $dl - $Watch.Elapsed.TotalSeconds
}

function Test-TcTreeItemExportFile {
    <#
    .SYNOPSIS
        @{ Ok = $true; Length } when -FilePath (written by ExportChild) exists and is not empty, else
        @{ Ok = $false; Reason = 'missing' | 'empty'; Message }. One check (one file read) for Export-TcTreeItem
        and the backup export of Remove-TcTreeItem (#321 review B2: a 0-byte backup used to count as a backup;
        review r2 N1: the reported fileSize is the length read here, not a second read).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$FilePath)
    $fi = $null
    try { $fi = Get-Item -LiteralPath $FilePath -ErrorAction Stop } catch { $fi = $null }
    if ($null -eq $fi -or $fi.PSIsContainer) { return @{ Ok = $false; Reason = 'missing'; Message = "ExportChild returned but '$FilePath' does not exist" } }
    $len = [long]$fi.Length
    if ($len -le 0) { return @{ Ok = $false; Reason = 'empty'; Message = "ExportChild returned but '$FilePath' is empty (0 bytes)" } }
    return @{ Ok = $true; Length = $len }
}

function Test-TcModalScanTimeoutArg {
    <#
    .SYNOPSIS
        ValidateScript of -ModalScanTimeoutSec (#321 review m1): a whole number 1..60, checked on the value as
        given (a [int] parameter would round 0.9 to 1 and 60.1 to 60 before ValidateRange runs). Throws with
        the reason, so the binding error names it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowNull()][object]$Value)
    $d = [double]::NaN
    $ok = $false
    try { $d = [double]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture); $ok = $true } catch { $ok = $false }
    if (-not $ok -or [double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -ne [Math]::Floor($d) -or $d -lt 1 -or $d -gt 60) {
        throw "ModalScanTimeoutSec must be a whole number from 1 to 60 (got '$Value')."
    }
    $true
}

function Get-TcTreeItemScanHint {
    <#
    .SYNOPSIS
        MODAL_SCAN_INCOMPLETE hint suffix of the cmdlets with -ModalScanTimeoutSec (#321): the general
        hint says "rescan, then rerun"; the rerun scans again with this call's budget, so it names the
        parameter that raises it.
    .DESCRIPTION
        #327: two cases where raising it is the wrong advice have their own text:
        - timeout, but the scan got less than -TimeoutSec (Find-TcIdeModalDialogWithin cut it to what was left
          of the call deadline): rerun as it is.
        - error (the strict scan could not look at every window): rerun once, the same message again -> stop and
          tell the user. Get-TcIdeModalDialog is not strict, so its "no dialog" does not clear it. IDE process
          id unknown -> Connect-TcIde first.
          Without -Strict (Add-TcPou / Add-TcDut / Add-TcGvl / Add-TcInterface / Add-TcPouMember, #354) the text does
          not say "strict" and does not advise a longer scan either.
    .PARAMETER Command
        The cmdlet to rerun (the MCP server rewrites the name to the tool name).
    .PARAMETER TimeoutSec
        The ModalScanTimeoutSec of this call.
    .PARAMETER Scan
        The incomplete-scan record (New-TcModalScanIncomplete).
    .PARAMETER Strict
        The scan was a strict one (Find-TcIdeModalDialog -Strict); only the text for reason error depends on it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Command, [Parameter(Mandatory)][int]$TimeoutSec, [Parameter(Mandatory)][object]$Scan, [Parameter()][switch]$Strict)
    $info = ConvertTo-TcModalScanInfo -Scan $Scan
    $keys = if ($info.reason -eq 'error' -and -not $Strict) { 'MODAL_SCAN_INCOMPLETE_OBJECT_ERROR' }
    elseif ($info.reason -eq 'error') {
        'MODAL_SCAN_INCOMPLETE_TREEITEM_ERROR'
        if ($info.ideProcessId -le 0) { 'MODAL_SCAN_INCOMPLETE_TREEITEM_NO_PID' }
    }
    elseif ($info.reason -eq 'timeout' -and $info.timeoutSec -lt $TimeoutSec) { 'MODAL_SCAN_INCOMPLETE_TREEITEM_CUT' }
    elseif ($TimeoutSec -lt 60) { 'MODAL_SCAN_INCOMPLETE_TREEITEM' }
    else { 'MODAL_SCAN_INCOMPLETE_TREEITEM_MAX' }
    $text = (@($keys) | ForEach-Object { [string]$script:TcHintFragments[$_] }) -join ' '
    $text.Replace('<cmd>', $Command).Replace('<sec>', [string]$TimeoutSec).Replace('<cut>', [string]$info.timeoutSec)
}

function New-TcTreeItemErrorResult {
    <#
    .SYNOPSIS
        Failed result for an exception thrown inside a tree item cmdlet.
    .DESCRIPTION
        The codes in $script:TcTreeItemPassThroughCodes are kept (Get-TcTreeItemPassThroughError):
        IDE_MODAL_DIALOG (with the watchdog record: New-TcModalDialogResult) / IDE_CRASHED / IDE_TIMEOUT /
        IDE_BUSY / PLC_LOGGED_IN; TSM_E_ITEMNOTFOUND becomes TREEITEM_NOT_FOUND; everything else
        -DefaultCode. Hint from the central table; PLC_LOGGED_IN gets $script:TcTreeItemPlcLoggedInHint
        (PlcLogout, then rerun the same tool, named by -Operation).
    .PARAMETER ErrorRecord
        The caught ErrorRecord.
    .PARAMETER DefaultCode
        Code when nothing more specific matches.
    .PARAMETER Data
        Data attached to the result.
    .PARAMETER Operation
        Operation name used in the message.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$ErrorRecord,
        [Parameter(Mandatory)][string]$DefaultCode,
        [Parameter()][object]$Data,
        [Parameter()][string]$Operation = 'tree item operation'
    )
    $message = if ($ErrorRecord -is [System.Management.Automation.ErrorRecord]) { $ErrorRecord.Exception.Message } else { [string]$ErrorRecord }
    # an XAE message may quote the ConsumeXml fragment: never return a password from it
    $message = [string](ConvertTo-TcMaskedXml -Xml $message)
    $code = $null
    $mapped = Get-TcTreeItemPassThroughError -ErrorRecord $ErrorRecord
    if ($null -ne $mapped) {
        $code = $mapped.Code
        if ($code -eq 'IDE_MODAL_DIALOG' -and $null -ne $script:TcLastModalDialog) {
            $p = @{ Dialog = $script:TcLastModalDialog; Operation = $Operation }
            if ($null -ne $Data) { $p['Data'] = $Data }
            return New-TcModalDialogResult @p
        }
        $hint = $mapped.Hint
        # The central PLC_LOGGED_IN hint names Add-TcPou / AddPou; a tree tool reruns itself.
        if ($code -eq 'PLC_LOGGED_IN') { $hint = ([string]$script:TcTreeItemPlcLoggedInHint).Replace('{operation}', $Operation) }
    }
    else {
        $code = ConvertTo-TcTsmErrorCode -InputObject $ErrorRecord -DefaultCode $DefaultCode
        if (@('LINK_INVALID_ITEM_TYPE', 'LINK_TYPE_MISMATCH') -contains $code) { $code = $DefaultCode }
        $hint = Get-TcErrorHint -Code $code
    }
    $p = @{ Success = $false; ErrorCode = $code; ErrorMessage = "$Operation failed: $message" }
    if (-not [string]::IsNullOrWhiteSpace($hint)) { $p['Hint'] = $hint }
    if ($null -ne $Data) { $p['Data'] = $Data }
    New-TcResult @p
}

function Test-TcTreeItemDeleteRefused {
    <#
    .SYNOPSIS
        $true when XAE itself refused ITcSmTreeItem.DeleteChild, so the item is still there (#327 review).
    .DESCRIPTION
        Refused = HRESULT E_NOTIMPL 0x80004001 (the parent does not support it) or E_ACCESSDENIED 0x80070005 (the
        file cannot be edited), the two error codes TE1000 v1.7.0 5.2.1.3 (p.58) lists, or the XAE text "you are
        currently logged in" ($script:TcPlcLoggedInPattern; measured for CreateChild, [inference] for DeleteChild).
        Everything else leaves the outcome open: a broken RPC call, E_FAIL, and every error Invoke-TcComRetry
        throws itself (IDE_*, CALL_DEADLINE_EXCEEDED), whatever original error or tree path it quotes.
    .PARAMETER ErrorRecord
        The caught ErrorRecord.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord)
    if ($ErrorRecord.Exception.Message -cmatch $script:TcModuleErrorPattern) { return $false }
    if (@([int]0x80004001, [int]0x80070005) -contains (Get-TcExceptionHResult -InputObject $ErrorRecord)) { return $true }
    return ($ErrorRecord.Exception.Message -match $script:TcPlcLoggedInPattern)
}

function New-TcTreeItemDeleteUnconfirmedResult {
    <#
    .SYNOPSIS
        Failed result of Remove-TcTreeItem when DeleteChild was called and nobody knows whether the item is gone.
    .DESCRIPTION
        #327 review: data.verified = false, data.verificationSkipped = true, and below TIPC BUILD_REQUIRED. The code
        is the one of New-TcTreeItemErrorResult (IDE_BUSY, IDE_CRASHED, ...). Its hint and, for a dialog, its
        message ("not attempted", "rerun") are for a call that was not made, so both are replaced;
        CALL_DEADLINE_EXCEEDED keeps its own hint, which covers writeCalled.
    .PARAMETER ErrorRecord
        The caught ErrorRecord of DeleteChild or of the readback.
    .PARAMETER DefaultCode
        Code when nothing more specific matches.
    .PARAMETER Data
        Data object of the call.
    .PARAMETER Path
        Full tree path of the item.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,
        [Parameter(Mandatory)][string]$DefaultCode,
        [Parameter(Mandatory)][object]$Data,
        [Parameter(Mandatory)][string]$Path
    )
    $Data | Add-Member -NotePropertyName verified -NotePropertyValue $false -Force
    $Data | Add-Member -NotePropertyName verificationSkipped -NotePropertyValue $true -Force
    $res = New-TcTreeItemErrorResult -ErrorRecord $ErrorRecord -DefaultCode $DefaultCode -Data $Data -Operation "DeleteChild '$Path'"
    $cause = [string](ConvertTo-TcMaskedXml -Xml $ErrorRecord.Exception.Message)
    $hint = if ($res.error.code -eq 'CALL_DEADLINE_EXCEEDED') { $res.error.hint } else { ([string]$script:TcHintFragments['TREEITEM_DELETE_UNCONFIRMED']).Replace('<path>', $Path) }
    $res = New-TcResult -Success $false -ErrorCode $res.error.code -Data $res.data -Hint $hint `
        -ErrorMessage "DeleteChild '$Path' was called, but the deletion is not verified (backups: data.backupPath, data.exportPath): $cause"
    if (Test-TcTreePathIsPlc -Path $Path) { $res = Register-TcCodeChange -Result $res -Change "Remove-TcTreeItem $Path [not verified]" }
    return $res
}

function Get-TcTreeItemXmlText {
    <#
    .SYNOPSIS
        ITcSmTreeItem.ProduceXml(bRecursive) as string (TE1000 v1.7.0 5.2.1.8, p.61: root node TreeItem), passwords masked.
    .DESCRIPTION
        Every *Password / *Pwd element or attribute value is replaced by *** (ConvertTo-TcMaskedXml),
        so no tree tool returns or backs up a password: AddRoute takes a plain <Password> (TE1000
        6.3.17 p.220) and TISY <BootSettings><LogonPassword> "is stored in the project" (6.3.18
        p.222). The TIRR ProduceXml had none (measured 2026-11-01, phase3-probe.md question 22).
    .PARAMETER Item
        ITcSmTreeItem.
    .PARAMETER Recursive
        bRecursive argument (default $false, as used by Invoke-TcIoScan; $true includes the subtree).
    .PARAMETER Path
        Path for the operation name only.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Item, [Parameter()][bool]$Recursive = $false, [Parameter()][string]$Path = '')
    $xml = Invoke-TcComRetry -OperationName "ProduceXml $Path" -ScriptBlock { $Item.ProduceXml($Recursive) }
    return [string](ConvertTo-TcMaskedXml -Xml ([string]$xml))
}

function Test-TcTreePathIsPlc {
    <#
    .SYNOPSIS
        True for a path below TIPC: a change there is recorded as BUILD_REQUIRED code-changed (#65).
    .PARAMETER Path
        Full tree path.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    return ($Path -ieq 'TIPC' -or $Path -like 'TIPC^*')
}

function Test-TcTreeItemChildrenAdded {
    <#
    .SYNOPSIS
        After CreateChild / ImportChild: the parent's child names must be the old ones plus exactly
        one new name. Returns $null when that holds (or cannot be checked), else TREEITEM_VERIFY_FAILED.
    .DESCRIPTION
        Closes the gap of the ChildCount +1 allowance in Test-TcTreeItemParentUnchanged: a net +1
        could also be one child removed and two added. Every name of -Before must still be in -After
        and -After must have exactly one more name (data.childrenAfter; on a failure
        data.missingChildren / addedChildren). When either list may be cut at
        $script:TcTreeItemMaxChildNames the check is skipped and data.warnings says so.
    .PARAMETER Before
        Child names before the call (Get-TcTreeItemChildNames).
    .PARAMETER After
        Child names after the call.
    .PARAMETER Path
        Parent path (message).
    .PARAMETER Data
        Data object of the cmdlet.
    .PARAMETER Operation
        'CreateChild' / 'ImportChild' (message).
    #>
    [CmdletBinding()]
    param(
        [Parameter()][AllowEmptyCollection()][string[]]$Before = @(),
        [Parameter()][AllowEmptyCollection()][string[]]$After = @(),
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][object]$Data,
        [Parameter(Mandatory)][string]$Operation
    )
    $b = @($Before)
    $a = @($After)
    $max = [int]$script:TcTreeItemMaxChildNames
    if ($b.Count -ge $max -or $a.Count -ge $max) {
        $wp = $Data.PSObject.Properties['warnings']
        $old = if ($null -ne $wp -and $null -ne $wp.Value) { @($wp.Value) } else { @() }
        $Data | Add-Member -NotePropertyName warnings -Force -NotePropertyValue @($old + @("the child list of '$Path' is cut at $max names; the check 'old children kept, exactly one added' was skipped"))
        return $null
    }
    $Data | Add-Member -NotePropertyName childrenAfter -NotePropertyValue $a -Force
    $missing = @($b | Where-Object { $a -cnotcontains $_ })
    $added = @($a | Where-Object { $b -cnotcontains $_ })
    if ($missing.Count -eq 0 -and $added.Count -eq 1 -and $a.Count -eq $b.Count + 1) { return $null }
    $Data | Add-Member -NotePropertyName verified -NotePropertyValue $false -Force
    $Data | Add-Member -NotePropertyName missingChildren -NotePropertyValue $missing -Force
    $Data | Add-Member -NotePropertyName addedChildren -NotePropertyValue $added -Force
    $msg = "$Operation returned, but the children of '$Path' are not the old ones plus one: $($b.Count) before, $($a.Count) after; missing: " +
        $(if ($missing.Count -gt 0) { ($missing | ForEach-Object { "'$_'" }) -join ', ' } else { '(none)' }) + '; added: ' +
        $(if ($added.Count -gt 0) { ($added | ForEach-Object { "'$_'" }) -join ', ' } else { '(none)' })
    New-TcResult -Success $false -ErrorCode 'TREEITEM_VERIFY_FAILED' -Data $Data -ErrorMessage $msg -Hint (Get-TcErrorHint -Code 'TREEITEM_VERIFY_FAILED')
}

function Get-TcTreeItemExportExtension {
    <#
    .SYNOPSIS
        File extension of the DeleteChild ExportChild backup: '.zip' below TIPC (a node inside a PLC
        project), else '.xti'.
    .DESCRIPTION
        For a node below TIPC XAE refuses any other file name: "The filename '...xti' doesn't specify
        a zip archive! (ITcSmTreeItem:ExportChild)"; the same node exported to a .zip file and
        imported again with ImportChild (registered tcauto measured 2026-10-30, 4026 VS2022 XAE
        3.1.4026.22, a PLC folder below TIPC^<Plc>^<Plc> Project; phase1-2.8.md issue #2). Measured on
        a PLC folder only; other TIPC nodes not measured. The backup uses .zip for every TIPC node
        anyway: a failed export stops DeleteChild (nothing is deleted), so a wrong guess is safe.
        Export-TcTreeItem refuses a non-.zip name only for a PLC folder (601). TE1000 v1.7.0 5.2.1.4
        does not mention it.
    .PARAMETER Path
        Full tree path of the node to export.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if ($Path -like 'TIPC^*') { return '.zip' }
    return '.xti'
}
