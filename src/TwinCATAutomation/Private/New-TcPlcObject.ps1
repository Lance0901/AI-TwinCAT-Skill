# #354: time limits of one Add-TcPou / Add-TcDut / Add-TcGvl / Add-TcInterface / Add-TcPouMember call.
# CallDeadlineSec: end of the modal-dialog scans, counted from the start of the cmdlet. SaveReserveSec: kept free
# for the scan before Project.Save (5 s + 60 s retry + 5 s preparation), so CreateChild is not called when that
# scan could no longer run. Project.Save has its own 60 s on top; mcp-server/tools.json timeoutMs =
# 240 + 60 + 30 s margin (mcp-server/test/tools.test.js compares them).
$script:TcPlcObjectCallDeadlineSec = 240
$script:TcPlcObjectSaveReserveSec = 75

function Get-TcPlcObjectDeadline {
    <#
    .SYNOPSIS
        Now + $script:TcPlcObjectCallDeadlineSec: the -Deadline an Add-Tc* cmdlet passes on (#354).
    #>
    [CmdletBinding()]
    param()
    (Get-Date).AddSeconds($script:TcPlcObjectCallDeadlineSec)
}

function New-TcPlcObjectDialogResult {
    <#
    .SYNOPSIS
        Failed result of an Add-Tc* cmdlet for New-TcPlcObject's @{ ModalDialog; DialogScan }: nothing was created.
        IDE_MODAL_DIALOG for a dialog; MODAL_SCAN_INCOMPLETE with a hint that names -ModalScanTimeoutSec for a
        scan that did not finish (#354).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Created,
        [Parameter(Mandatory)][string]$Operation,
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][int]$ModalScanTimeoutSec
    )
    $data = [PSCustomObject]@{ dialogScan = $Created.DialogScan }
    if (Test-TcModalScanIncomplete $Created.ModalDialog) {
        return New-TcModalScanIncompleteResult -Scan $Created.ModalDialog -Operation $Operation -Data $data -HintSuffix (Get-TcTreeItemScanHint -Command $Command -TimeoutSec $ModalScanTimeoutSec -Scan $Created.ModalDialog)
    }
    New-TcModalDialogResult -Dialog $Created.ModalDialog -Operation $Operation -Data $data
}

function New-TcPlcObject {
    <#
    .SYNOPSIS
        Creates a PLC object (POU / DUT / GVL / ITF, or a member of a POU) and reads it back.
    .DESCRIPTION
        ITcSmTreeItem::CreateChild(name, subType, '', vInfo) on the folder item, InfoSys:
        https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425844363.html
        -SubType is the ItemType value of the new object from InfoSys "ITcSmTreeItem Item
        Types" (https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425810699.html):
        602 Program, 603 Function, 604 Function block, 605 DUT enum, 606 DUT struct,
        607 DUT union, 623 DUT alias, 615 GVL. The CreateChild page confirms 603 / 604 as
        CreateChild sub types; the others are measured (2026-10-25, 4024 and 4026). The parent
        must be a PLC folder (TREEITEMTYPE_PLCFOLDER, e.g. TIPC^<Plc>^<Plc> Project^POUs) or the
        <Plc> Project node. vInfo is passed through unchanged (see Add-TcPou / Add-TcDut /
        Add-TcGvl). Add-TcInterface uses sub type 618 below a folder. Add-TcPouMember passes a
        POU / interface / property as -ParentPath (method 609, ITF method 610, property 611 /
        ITF property 612, accessor 613 / 614, action 608; TE1000 v1.7.0 6.5.5 p.229-231) with
        -SkipProjectNameCheck (it checks the children of the parent itself) and, for an action,
        -NoDeclaration.
        Steps; each failure throws a message that starts with the step name:
          1. exists    nothing at "<ParentPath>^<Name>", and no top-level PLC object with -Name
                       in the <Plc> Project that contains -ParentPath (Find-TcPlcNameConflict:
                       POU / DUT / GVL / ITF in any folder; methods, actions, properties and
                       folders do not count). Above -MaxNodes tree nodes only the target path is
                       checked (DuplicateCheckScope 'folder' instead of 'project').
                       -SkipProjectNameCheck: only the target path (DuplicateCheckScope 'parent').
          -  dialog    a modal dialog in the IDE, or a scan that did not finish
                       (Find-TcIdeModalDialogColdRetry: 5 s, then once more up to
                       -ModalScanTimeoutSec, #354): returns @{ ModalDialog; DialogScan } without
                       calling CreateChild; the caller returns New-TcPlcObjectDialogResult
                       (IDE_MODAL_DIALOG / MODAL_SCAN_INCOMPLETE).
                       Invoke-TcComRetry only classifies a call after it returned, so a dialog
                       must be caught before the synchronous CreateChild.
          2. create    CreateChild (no deadline: it returns within 1 s on 4024 and 4026 when no
                       dialog is up, measured 2026-10-25 TcXaeShell.DTE.15.0 /
                       VisualStudio.DTE.17.0)
          3. lookup    LookupTreeItem("<ParentPath>^<Name>")
          4. kind      ItemType of the new item equals -SubType
          5. language  only with -ExpectedLanguage: ITcSmTreeItem.Language read back (see
                       Get-TcPlcObjectKind) equals it
          6. declare   with -Declaration: DeclarationText = Declaration, read back and compared
                       (line endings and trailing white space ignored); with
                       -DeclarationPattern: the declaration read back matches the regex.
                       -NoDeclaration: skipped, DeclarationText is not read (an action has
                       none, measured 2026-10-31 4026 VS2022, self-built client)
        From step 3 on the object has been created and stays in the tree: the messages say so
        and name the way out (Write-TcPouCode -PouPath <path> to correct it, or delete it in XAE).
        Returns @{ Item; Path; ItemType; Declaration; Language; DuplicateCheckScope;
        DuplicateCheckSkippedNodes; DuplicateCheckNote; DialogScan } or @{ ModalDialog; DialogScan }
        (DialogScan = $script:TcLastModalScanInfo of the dialog step).
    .PARAMETER SysManager
        ITcSysManager object (from Get-TcSysManager).
    .PARAMETER ParentPath
        Tree path of the parent folder.
    .PARAMETER Name
        Name of the new object.
    .PARAMETER SubType
        CreateChild sub type (see above).
    .PARAMETER VInfo
        CreateChild vInfo ($null = none).
    .PARAMETER Declaration
        Optional declaration text written after the object is created.
    .PARAMETER DeclarationPattern
        Optional regex the declaration read back must match (e.g. the return type of a Function).
    .PARAMETER ExpectedLanguage
        Optional language name (ST, LD ...) the new object must report.
    .PARAMETER SkipProjectNameCheck
        Do not walk the PLC project for a top-level object named -Name; only the target path is
        checked (members: their names are scoped to the parent, the caller checks its children).
    .PARAMETER NoDeclaration
        Do not read or write DeclarationText (actions).
    .PARAMETER MaxNodes
        Node limit of the project-wide name check (default 3000).
    .PARAMETER Progress
        Optional hashtable; CreateCalled = $true is set right before CreateChild, so a caller
        whose call failed knows whether the PLC project may have changed (#65 BUILD_REQUIRED).
        CreateFailed = $true is set when CreateChild itself returned an error (not an IDE_*
        busy / crash / modal / timeout classification): XAE refused the call, nothing was
        created, so the caller records no BUILD_REQUIRED (task 1.8). When that error is XAE's
        "... affects a device you are currently logged into" the exception is rethrown as
        "PLC_LOGGED_IN: ..." (ConvertTo-TcAdsErrorCode -> PLC_LOGGED_IN).
    .PARAMETER ModalScanTimeoutSec
        Upper bound of the second dialog scan before CreateChild (#354).
    .PARAMETER Deadline
        End of the whole Add-Tc* call (Get-TcPlcObjectDeadline; default: counted from here). The dialog
        scan ends $script:TcPlcObjectSaveReserveSec before it; later than that nothing is created
        (ModalDialog = incomplete record, reason 'no-budget').
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $SysManager,

        [Parameter(Mandatory)]
        [string]$ParentPath,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [int]$SubType,

        [Parameter()]
        [AllowNull()]
        $VInfo = $null,

        [Parameter()]
        [string]$Declaration,

        [Parameter()]
        [string]$DeclarationPattern,

        [Parameter()]
        [string]$ExpectedLanguage,

        [Parameter()]
        [switch]$SkipProjectNameCheck,

        [Parameter()]
        [switch]$NoDeclaration,

        [Parameter()]
        [ValidateRange(1, 100000)]
        [int]$MaxNodes = 3000,

        [Parameter()]
        [hashtable]$Progress,

        [Parameter()]
        [ValidateRange(1, 60)]
        [int]$ModalScanTimeoutSec = 60,

        [Parameter()]
        [AllowNull()]
        [Nullable[DateTime]]$Deadline = $null
    )

    if ($null -eq $Deadline) { $Deadline = Get-TcPlcObjectDeadline }
    $createDeadline = $Deadline.AddSeconds(-$script:TcPlcObjectSaveReserveSec)
    $sm = $SysManager
    $ideErrorPattern = 'IDE_BUSY|IDE_CRASHED|IDE_MODAL_DIALOG|IDE_TIMEOUT'
    $path = "$ParentPath^$Name"
    $stays = "The object was created and stays in the tree: correct it with Write-TcPouCode -PouPath '$path', or delete it in XAE before creating it again."

    # 1. exists: the target path itself, then the same name in the PLC project of -ParentPath
    if ($SkipProjectNameCheck) { $conflict = @{ Hits = [string[]]@(); Scope = 'parent'; Skipped = 0; Note = $null } }
    else { $conflict = Find-TcPlcNameConflict -SysManager $sm -ParentPath $ParentPath -Name $Name -MaxNodes $MaxNodes }
    if ($conflict.Hits.Count -gt 0) {
        $first = $conflict.Hits[0]
        throw "exists: an object named '$Name' already exists at '$($conflict.Hits -join "', '")'. Pick another name, or change it with Write-TcPouCode -PouPath '$first'."
    }
    $existing = $null
    try { $existing = Invoke-TcComRetry -OperationName "LookupTreeItem $path" -ScriptBlock { Write-Output -NoEnumerate $sm.LookupTreeItem($path) } }
    catch {
        if ($_.Exception.Message -match $ideErrorPattern) { throw }
        $existing = $null
    }
    if ($null -ne $existing) { throw "exists: '$path' already exists. Pick another name, or change it with Write-TcPouCode -PouPath '$path'." }

    $parent = Invoke-TcComRetry -OperationName "LookupTreeItem $ParentPath" -ScriptBlock { Write-Output -NoEnumerate $sm.LookupTreeItem($ParentPath) }

    # dialog check right before the synchronous CreateChild (it cannot be interrupted)
    $dialog = Find-TcIdeModalDialogColdRetry -RetryTimeoutSec $ModalScanTimeoutSec -Deadline $createDeadline
    $dialogScan = $script:TcLastModalScanInfo
    if ($null -eq $dialog -and (Get-Date) -ge $createDeadline) {
        # no time left for the scan before Project.Save: the object would stay in XAE memory, not in the .plcproj
        $dialog = New-TcModalScanIncomplete -Reason 'no-budget' -Message "the scan finished, but less than $($script:TcPlcObjectSaveReserveSec) s of this call are left, not enough to check for dialogs again and save the project file after CreateChild"
    }
    if ($null -ne $dialog) { return @{ ModalDialog = $dialog; DialogScan = $dialogScan } }

    # 2. create
    $vi = $VInfo
    if ($null -ne $Progress) { $Progress['CreateCalled'] = $true }
    try {
        $null = Invoke-TcComRetry -OperationName "CreateChild $Name" -ScriptBlock { Write-Output -NoEnumerate $parent.CreateChild($Name, $SubType, '', $vi) }
    }
    catch {
        $msg = [string]$_.Exception.Message
        # IDE_* (busy / crashed / modal / timeout): the call may have run inside XAE, so the
        # caller stays conservative (#65). A plain error returned by CreateChild itself means
        # XAE refused it: nothing was created (CreateFailed, no BUILD_REQUIRED record).
        if ($msg -notmatch $ideErrorPattern) {
            if ($null -ne $Progress) { $Progress['CreateFailed'] = $true }
            # XAE refuses to add objects while the PLC is logged in: "Cannot add an object because
            # it affects a device you are currently logged into" (measured 2026-10-29, 4026 XAE in
            # VS2022 VisualStudio.DTE.17.0, Add-TcGvl after Enable-TcConfig -Force left the PLC
            # logged in; phase0-1.7 finding 4). Matched on English key words; a localized XAE may
            # word it differently and then stays *_CREATE_FAILED.
            if ($msg -match $script:TcPlcLoggedInPattern) {
                throw "PLC_LOGGED_IN: XAE refused to add '$Name' because the PLC is logged in (nothing was created). Original error: $msg"
            }
        }
        throw
    }

    # 3. lookup
    $item = $null
    try { $item = Invoke-TcComRetry -OperationName "LookupTreeItem $path" -ScriptBlock { Write-Output -NoEnumerate $sm.LookupTreeItem($path) } }
    catch {
        throw "lookup: CreateChild returned but '$path' cannot be found ($($_.Exception.Message)). CreateChild may still have created it under another path: check with Get-TcProjectTree -PlcOnly, then correct it with Write-TcPouCode or delete it in XAE."
    }
    if ($null -eq $item) { throw "lookup: CreateChild returned but '$path' cannot be found. CreateChild may still have created it under another path: check with Get-TcProjectTree -PlcOnly, then correct it with Write-TcPouCode or delete it in XAE." }

    # 4. kind (and 5. language)
    $kind = $null
    try { $kind = Get-TcPlcObjectKind -Item $item }
    catch { throw "kind: reading ItemType of '$path' failed ($($_.Exception.Message)). $stays" }
    $itemType = [int]$kind.ItemType
    if ($itemType -ne $SubType) { throw "kind: '$path' was created with ItemType $itemType, expected $SubType. $stays" }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedLanguage) -and $kind.Language -ne $ExpectedLanguage) {
        throw "language: '$path' reports language '$($kind.Language)', expected '$ExpectedLanguage'. $stays"
    }

    # 6. declare
    $decl = $null
    if ($NoDeclaration) { $decl = $null }
    elseif (-not [string]::IsNullOrWhiteSpace($Declaration)) {
        $d = $Declaration
        try {
            Invoke-TcComRetry -OperationName 'Set DeclarationText' -ScriptBlock { $item.DeclarationText = $d } | Out-Null
            $decl = [string](Invoke-TcComRetry -OperationName 'Get DeclarationText' -ScriptBlock { Read-TcComValue -Object $item -Name 'DeclarationText' })
        }
        catch { throw "declare: '$path' was created but writing / reading its declaration failed ($($_.Exception.Message)). $stays" }
        $norm = { param([string]$s) (($s -replace "`r`n", "`n") -split "`n" | ForEach-Object { $_.TrimEnd() }) -join "`n" }
        if ((& $norm $decl).Trim() -ne (& $norm $Declaration).Trim()) {
            throw "declare: '$path' was created but its declaration reads back different from what was written (read it with Get-TcPouCode -PouPath '$path'). $stays"
        }
    }
    else {
        try { $decl = [string](Invoke-TcComRetry -OperationName 'Get DeclarationText' -ScriptBlock { Read-TcComValue -Object $item -Name 'DeclarationText' }) }
        catch { throw "declare: '$path' was created but reading its declaration failed ($($_.Exception.Message)). $stays" }
    }
    if (-not $NoDeclaration -and -not [string]::IsNullOrWhiteSpace($DeclarationPattern) -and $decl -notmatch $DeclarationPattern) {
        throw "declare: '$path' was created but its declaration does not match '$DeclarationPattern' (read back: $decl). $stays"
    }

    return @{
        Item = $item; Path = $path; ItemType = $itemType; Declaration = $decl; Language = $kind.Language
        DuplicateCheckScope = $conflict.Scope; DuplicateCheckSkippedNodes = $conflict.Skipped; DuplicateCheckNote = $conflict.Note
        DialogScan = $dialogScan
    }
}

function Find-TcPlcNameConflict {
    <#
    .SYNOPSIS
        Lists the top-level PLC objects named -Name in the <Plc> Project that contains -ParentPath.
    .DESCRIPTION
        The project node is the part of -ParentPath up to the first segment that equals the
        previous segment + " Project" (TIPC^<Plc>^<Plc> Project^POUs -> TIPC^<Plc>^<Plc> Project;
        a PLC named "Machine Project" gives TIPC^Machine Project^Machine Project Project). So a
        second PLC in the solution is checked on its own, never against the first one. Without
        such a segment nothing is walked and Scope is 'folder' (only the target path is checked).
        Walk: the project node and every PLC folder (ItemType 601) below it; children of POUs,
        DUTs etc. (methods, actions, properties, accessors) are not visited. A hit is a child
        whose Name equals -Name (case-insensitive, as IEC identifiers) and whose ItemType is a
        top-level object (602-607, 615, 618, 623); every hit is returned, not only the first.
        A node that cannot be read is counted in Skipped (the check is fail-open for it; Add-*
        report it as data.duplicateCheckSkippedNodes). RPC busy (0x80010001 RPC_E_CALL_REJECTED,
        0x8001010A RPC_E_SERVERCALL_RETRYLATER) and IDE_* errors are not skipped but rethrown, so
        Invoke-TcComRetry retries the walk. When more than -MaxNodes nodes would be visited the
        walk stops and Scope is 'folder': the hits found so far still count, the rest of the
        project is not checked (Note says so).
        Measured cost: see docs/troubleshooting.md "POU_CREATE_FAILED".
        IDE_BUSY / IDE_CRASHED / IDE_MODAL_DIALOG / IDE_TIMEOUT are rethrown.
        Returns @{ Hits = [string[]] paths; Scope = 'project' | 'folder'; Visited; Skipped;
        ProjectPath; Note } (Note is $null for Scope 'project').
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $SysManager,

        [Parameter(Mandatory)]
        [string]$ParentPath,

        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter()]
        [int]$MaxNodes = 3000
    )

    $sm = $SysManager
    $ideErrorPattern = 'IDE_BUSY|IDE_CRASHED|IDE_MODAL_DIALOG|IDE_TIMEOUT'
    $segments = $ParentPath -split '\^'
    $projPath = $null
    for ($i = 1; $i -lt $segments.Count; $i++) {
        if ($segments[$i] -ieq ($segments[$i - 1] + ' Project')) { $projPath = ($segments[0..$i] -join '^'); break }
    }
    if ($null -eq $projPath) {
        return @{ Hits = [string[]]@(); Scope = 'folder'; Visited = 0; Skipped = 0; ProjectPath = $null
            Note = "'$ParentPath' is not below a '<Plc>^<Plc> Project' node: only the target path was checked for the name." }
    }
    # RPC busy / IDE_* inside the walk: rethrow so Invoke-TcComRetry retries (or reports) the walk
    $retryPattern = '0x80010001|0x8001010A|RPC_E_CALL_REJECTED|RPC_E_SERVERCALL_RETRYLATER|' + $ideErrorPattern
    $topLevel = @(602, 603, 604, 605, 606, 607, 615, 618, 623)

    $walk = $null
    try {
        $walk = Invoke-TcComRetry -OperationName "Name check below $projPath" -ScriptBlock {
            $__hits = [System.Collections.Generic.List[string]]::new()
            $__visited = 0
            $__skipped = 0
            $__over = $false
            $__queue = New-Object System.Collections.Queue
            $__queue.Enqueue($sm.LookupTreeItem($projPath))
            while ($__queue.Count -gt 0 -and -not $__over) {
                $__node = $__queue.Dequeue()
                # Read-TcComValue: '$__node.ChildCount' gives $null (0 children) without an error when the IDE is busy
                $__cnt = Read-TcComValue -Object $__node -Name 'ChildCount'
                if ($null -eq $__cnt) { $__skipped++; continue }
                $__cnt = [int]$__cnt
                for ($__j = 1; $__j -le $__cnt; $__j++) {
                    $__visited++
                    if ($__visited -gt $MaxNodes) { $__over = $true; break }
                    try {
                        $__c = $__node.Child($__j)
                        $__t = Read-TcComValue -Object $__c -Name 'ItemType'
                        if ($null -eq $__t) { $__skipped++; continue }
                        $__t = [int]$__t
                        if ($__t -eq 601) { $__queue.Enqueue($__c); continue }
                        if ($topLevel -notcontains $__t) { continue }
                        $__n = [string](Read-TcComValue -Object $__c -Name 'Name')
                        if ([string]::IsNullOrWhiteSpace($__n)) { $__skipped++; continue }
                        if ($__n -ieq $Name) {
                            $__hp = [string](Read-TcComValue -Object $__c -Name 'PathName')
                            $__hits.Add($(if ([string]::IsNullOrWhiteSpace($__hp)) { "$projPath^...^$__n" } else { $__hp }))
                        }
                    }
                    catch {
                        if ($_.Exception.ToString() -match $retryPattern) { throw }
                        $__skipped++
                    }
                }
            }
            @{ Hits = [string[]]$__hits.ToArray(); Visited = $__visited; Skipped = $__skipped; Over = $__over }
        }
    }
    catch {
        if ($_.Exception.Message -match $ideErrorPattern) { throw }
        # project node not readable: fall back to the target folder only
        return @{ Hits = [string[]]@(); Scope = 'folder'; Visited = 0; Skipped = 1; ProjectPath = $projPath
            Note = "'$projPath' could not be walked ($($_.Exception.Message)): only the target path was checked for the name." }
    }
    if ($walk.Over) {
        $note = "More than $MaxNodes nodes below '$projPath': the name check stopped there, objects further on were not checked (only the target path for sure)."
        Write-Warning $note
        return @{ Hits = [string[]]$walk.Hits; Scope = 'folder'; Visited = $walk.Visited; Skipped = $walk.Skipped; ProjectPath = $projPath; Note = $note }
    }
    return @{ Hits = [string[]]$walk.Hits; Scope = 'project'; Visited = $walk.Visited; Skipped = $walk.Skipped; ProjectPath = $projPath; Note = $null }
}
