function Import-TcTreeItem {
    <#
    .SYNOPSIS
        Imports an .xti / XML file (.zip for a PLC node) as a child of a tree item (ITcSmTreeItem.ImportChild). Dry-run by default; backs up the parent and reads back.
    .DESCRIPTION
        Generic tree tool (MCP ImportChild). ITcSmTreeItem::ImportChild(bstrFile, bstrBefore, bReconnect,
        bstrName) (TE1000 Automation Interface manual v1.7.0, 5.2.1.6, p.59): loads the file, inserts the
        item as a child, reassigns variable IDs and, when bReconnect is not false, restores mappings.
        Samples: TE1000 v1.7.0 6.3.2 "Using Templates" (p.198-199), e.g. TIID ImportChild(file, "", true,
        "SomeName"). Export a file with Export-TcTreeItem (MCP ExportChild). A PLC folder below TIPC
        is exported to and imported from a .zip file (measured 2026-10-30 4026 VS2022 on a PLC folder
        only: ExportChild refuses .xti there, ImportChild of that .zip worked; other TIPC nodes not
        measured).
        Checks first (nothing imported on failure): FilePath is a valid absolute file path and exists
        (TREEITEM_IMPORT_FAILED, data.reason not-absolute / invalid-path / file-missing), Path exists
        (TREEITEM_NOT_FOUND), a child named Name does not exist yet (TREEITEM_ALREADY_EXISTS), Before is
        an existing child (LookupTreeItem Path^Before). Without Name the expected name is read from
        the .xti file (data.expectedName: the <Name> of the item, __FILENAME__ = the file name without
        extension, as XAE does; $null for a .zip or a file without it, then data.warnings says no
        clash check was done) and checked the same way, in dry-run too (XAE would otherwise rename the
        item silently, e.g. Task28 -> Task28_1).
        DryRun (default true): ImportChild is NOT called; data.dryRun=true, data.currentChildren,
        data.fileSize.
        DryRun=false: ProduceXml backup of the PARENT (data.backupPath), IDE_MODAL_DIALOG when a dialog
        is open (nothing imported), ImportChild, then the imported item is looked up again (returned
        item, else Path^Name, else a new child name) and the parent's ProduceXml read back: it may only
        have gained entries (data.parentUnchanged; ChildCount +1 is expected), and the child names
        must be the old ones plus exactly one (data.childrenAfter; skipped with a warning when the
        list is cut at the name limit). data.verified=true,
        data.importedPath / importedName; a name other than Name (or data.expectedName) is listed in
        data.warnings. Not found, or a parent field changed (data.unexpectedChanges) ->
        TREEITEM_VERIFY_FAILED.
        XAE refusing the call -> TREEITEM_IMPORT_FAILED. Below TIPC: BUILD_REQUIRED code-changed.
    .PARAMETER Path
        Full tree path of the PARENT, e.g. "TIRT" or "TIID". No wildcards.
    .PARAMETER FilePath
        Absolute path of the .xti / XML file to import; .zip for a PLC folder below TIPC (measured
        2026-10-30 4026 VS2022 on a PLC folder only; other TIPC nodes not measured).
    .PARAMETER Before
        Optional name of an existing child before which the item is inserted (bstrBefore).
    .PARAMETER Reconnect
        bReconnect (default true): re-establish existing mapping information.
    .PARAMETER Name
        Optional new name of the imported item (bstrName); empty keeps the name from the file
        (data.expectedName, checked for an existing child).
    .PARAMETER DryRun
        Default true: only report the plan. false: back up the parent, import, read back.
    .EXAMPLE
        Import-TcTreeItem -Path 'TIRT' -FilePath 'C:\Temp\PlcTask.xti' -Name 'PlcTask Copy' -DryRun $false
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter()]
        [string]$Before = '',

        [Parameter()]
        [bool]$Reconnect = $true,

        [Parameter()]
        [string]$Name = '',

        [Parameter()]
        [bool]$DryRun = $true
    )

    $data = [PSCustomObject]@{ path = $Path; filePath = $FilePath; before = $Before; reconnect = $Reconnect; name = $Name; dryRun = $DryRun }
    # Path checks inside try: an invalid path must become TREEITEM_IMPORT_FAILED invalid-path, not an
    # EXECUTION_ERROR thrown by Test-Path / Get-Item.
    $bad = $null
    $size = [long]0
    try {
        $bad = Test-TcTreeItemFilePath -FilePath $FilePath
        if ($null -eq $bad -and -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { $bad = @{ Reason = 'file-missing'; Message = "'$FilePath' does not exist" } }
        if ($null -eq $bad) { $size = [long](Get-Item -LiteralPath $FilePath -ErrorAction Stop).Length }
    }
    catch { $bad = @{ Reason = 'invalid-path'; Message = "-FilePath '$FilePath' cannot be checked: $($_.Exception.Message)" } }
    if ($null -ne $bad) {
        $data | Add-Member -NotePropertyName reason -NotePropertyValue $bad.Reason
        return New-TcResult -Success $false -ErrorCode 'TREEITEM_IMPORT_FAILED' -Data $data -ErrorMessage "$($bad.Message); nothing was imported." -Hint (Get-TcErrorHint -Code 'TREEITEM_IMPORT_FAILED')
    }
    if ($Name.Contains('^')) {
        return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' -Data $data -ErrorMessage "-Name must not contain '^' (got '$Name')."
    }
    $data | Add-Member -NotePropertyName fileSize -NotePropertyValue $size

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
    }
    $sm = Get-TcSysManager
    if ($null -eq $sm) { return New-TcNoSysManagerResult }

    $stage = 'lookup'
    try {
        $r = Resolve-TcTreeItem -SysManager $sm -Path $Path -Data $data
        if ($null -ne $r.Result) { return $r.Result }
        $parent = $r.Item
        $childrenBefore = @(Get-TcTreeItemChildNames -Item $parent)
        $data | Add-Member -NotePropertyName currentChildren -NotePropertyValue $childrenBefore
        # Without -Name XAE keeps the name from the file and renames silently on a clash (Task28 ->
        # Task28_1, measured 2026-10-30): check the name read from the .xti the same way.
        $expectedName = $Name
        if ([string]::IsNullOrEmpty($Name)) {
            $expectedName = Get-TcXtiItemName -FilePath $FilePath
            $data | Add-Member -NotePropertyName expectedName -NotePropertyValue $expectedName
            if ([string]::IsNullOrEmpty($expectedName)) {
                $why = if ([System.IO.Path]::GetExtension($FilePath) -ieq '.zip') { 'a .zip file does not tell the name of the item' } else { 'the file does not name the item (no <Name> below its first element)' }
                $data | Add-Member -NotePropertyName warnings -NotePropertyValue @("$why, so no name clash check was done; pass -Name to have it checked") -Force
            }
        }
        if (-not [string]::IsNullOrEmpty($expectedName)) {
            if ($null -ne (Find-TcTreeItemNoThrow -SysManager $sm -Path "$Path^$expectedName")) {
                $how = if ([string]::IsNullOrEmpty($Name)) { " (the name in '$FilePath'; pass -Name to import it under another name)" } else { '' }
                return New-TcResult -Success $false -ErrorCode 'TREEITEM_ALREADY_EXISTS' -Data $data `
                    -ErrorMessage "'$Path^$expectedName' already exists$how; nothing was imported." -Hint (Get-TcErrorHint -Code 'TREEITEM_ALREADY_EXISTS')
            }
        }
        # -Before is looked up directly: currentChildren is cut at $script:TcTreeItemMaxChildNames.
        if (-not [string]::IsNullOrEmpty($Before) -and $null -eq (Find-TcTreeItemNoThrow -SysManager $sm -Path "$Path^$Before")) {
            $list = if ($childrenBefore.Count -gt 0) { ($childrenBefore | ForEach-Object { "'$_'" }) -join ', ' } else { '(none)' }
            return New-TcResult -Success $false -ErrorCode 'TREEITEM_NOT_FOUND' -Data $data `
                -ErrorMessage "-Before '$Before' is not a child of '$Path'; nothing was imported." `
                -Hint "-Before must be the name of an existing child of '$Path': $list. Leave it empty to append."
        }

        if ($DryRun) { return New-TcResult -Success $true -Data $data }

        $stage = 'backup'
        $parentBefore = Get-TcTreeItemXmlText -Item $parent -Path $Path
        $bk = Invoke-TcTreeItemBackup -Item $parent -Path $Path -Data $data -Tag 'parent' -Xml $parentBefore
        if ($null -ne $bk.Result) { return $bk.Result }
        Add-TcBackupToData -Data $data -Backup $bk.Backup

        $stage = 'import'
        $isPlc = Test-TcTreePathIsPlc -Path $Path
        $imported = $null
        $dlg = Get-TcTreeItemDialogResult -Operation "ImportChild '$FilePath' into '$Path'" -Data $data
        if ($null -ne $dlg) { return $dlg }
        try {
            # No deadline (CODING_STANDARDS.md section 1), same as CreateChild in New-TcPlcObject: an open
            # dialog was ruled out just above and Connect-TcIde turns on ITcAutomationSettings.SilentMode
            # (XAE answers prompts with the default). ImportChild is not timed yet (task 2.8).
            $imported = Invoke-TcComRetry -OperationName "ImportChild $Path" -ScriptBlock {
                Write-Output -NoEnumerate $parent.ImportChild($FilePath, $Before, $Reconnect, $Name)
            }
        }
        catch {
            $res = New-TcTreeItemErrorResult -ErrorRecord $_ -DefaultCode 'TREEITEM_IMPORT_FAILED' -Data $data -Operation "ImportChild '$FilePath' into '$Path'"
            if ($isPlc -and $_.Exception.Message -match '^IDE_') { $res = Register-TcCodeChange -Result $res -Change "Import-TcTreeItem $Path [failed]" }
            return $res
        }

        $stage = 'verify'
        $candidates = [System.Collections.Generic.List[string]]::new()
        if ($null -ne $imported) {
            $ip = [string](Read-TcComValueRetry -Object $imported -Name 'PathName')
            $iname = [string](Read-TcComValueRetry -Object $imported -Name 'Name')
            if (-not [string]::IsNullOrWhiteSpace($ip)) { $candidates.Add($ip) }
            if (-not [string]::IsNullOrWhiteSpace($iname)) { $candidates.Add("$Path^$iname") }
        }
        if (-not [string]::IsNullOrEmpty($Name)) { $candidates.Add("$Path^$Name") }
        $afterNames = @(Get-TcTreeItemChildNames -Item $parent)
        foreach ($n in $afterNames) { if ($childrenBefore -notcontains $n) { $candidates.Add("$Path^$n") } }
        $found = $null
        foreach ($c in $candidates) {
            $hit = Find-TcTreeItemNoThrow -SysManager $sm -Path $c
            if ($null -ne $hit) { $found = $hit; $data | Add-Member -NotePropertyName importedPath -NotePropertyValue $c; break }
        }
        if ($null -eq $found) {
            $data | Add-Member -NotePropertyName verified -NotePropertyValue $false
            $res = New-TcResult -Success $false -ErrorCode 'TREEITEM_VERIFY_FAILED' -Data $data `
                -ErrorMessage "ImportChild returned, but no imported item is found below '$Path' (looked for: $(@($candidates) -join ', '))." -Hint (Get-TcErrorHint -Code 'TREEITEM_VERIFY_FAILED')
        }
        else {
            $s = Invoke-TcComRetry -OperationName 'Read imported item' -ScriptBlock { Get-TcTreeItemSummary -Item $found }
            $data | Add-Member -NotePropertyName importedName -NotePropertyValue $s.name
            $data | Add-Member -NotePropertyName itemType -NotePropertyValue $s.itemType
            $data | Add-Member -NotePropertyName verified -NotePropertyValue $true
            if (-not [string]::IsNullOrEmpty($expectedName) -and $s.name -cne $expectedName) {
                $data.warnings = @(@($data.warnings) + @("XAE named the imported item '$($s.name)', not '$expectedName'"))
            }
            $res = Test-TcTreeItemParentUnchanged -Parent $parent -Path $Path -BeforeXml $parentBefore -Data $data -Operation 'ImportChild'
            if ($null -eq $res) { $res = Test-TcTreeItemChildrenAdded -Before $childrenBefore -After $afterNames -Path $Path -Data $data -Operation 'ImportChild' }
            if ($null -eq $res) { $res = New-TcResult -Success $true -Data $data }
        }
        if ($isPlc) { $res = Register-TcCodeChange -Result $res -Change "Import-TcTreeItem $Path" }
        return $res
    }
    catch {
        $code = if ($stage -eq 'import') { 'TREEITEM_IMPORT_FAILED' } elseif ($stage -eq 'verify') { 'TREEITEM_VERIFY_FAILED' } else { 'TREEITEM_READ_FAILED' }
        New-TcTreeItemErrorResult -ErrorRecord $_ -DefaultCode $code -Data $data -Operation "ImportChild '$FilePath' into '$Path' ($stage)"
    }
}
