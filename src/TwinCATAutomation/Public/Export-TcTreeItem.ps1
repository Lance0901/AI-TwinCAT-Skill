function Export-TcTreeItem {
    <#
    .SYNOPSIS
        Exports one tree item and its subtree to an .xti file (.zip for a PLC folder) (ITcSmTreeItem.ExportChild). Does not change the configuration.
    .DESCRIPTION
        Generic tree tool (MCP ExportChild). ITcSmTreeItem::ExportChild(bstrName, bstrFile) (TE1000
        Automation Interface manual v1.7.0, 5.2.1.4, p.58) exports a direct child (empty name = the item
        itself) to an .xti file; the target folder must exist and the file must not exist yet
        (E_INVALIDARG otherwise). This cmdlet takes the full path of the item and calls
        <parent>.ExportChild(<item name>, FilePath) (a top-level item: <item>.ExportChild('', FilePath)).
        Import the file again with Import-TcTreeItem (MCP ImportChild); templates for I/O devices and
        axes work this way (TE1000 v1.7.0 6.3.2 "Using Templates", p.198).
        A PLC folder below TIPC (ItemType 601) needs a .zip file name: XAE refuses .xti there with
        "The filename '...' doesn't specify a zip archive!" (measured 2026-10-30 4026 VS2022 XAE 3.1.4026.22 on a PLC folder (ItemType 601) only; other TIPC nodes not measured;
        not in TE1000 5.2.1.4). Other TIPC nodes are passed to XAE as given (XAE reports its own error);
        nodes outside TIPC use .xti.
        Checks first: FilePath is a valid absolute file path (not-absolute / invalid-path: characters
        such as < > | " * ?, or no file name such as C:\), folder exists (folder-missing), file does
        not exist (file-exists); after the lookup a PLC folder (601) below TIPC needs .zip
        (plc-requires-zip, data.itemType) -> TREEITEM_EXPORT_FAILED with data.reason. IDE_MODAL_DIALOG when a dialog is
        open (nothing exported); MODAL_SCAN_INCOMPLETE when the dialog scan did not finish within
        ModalScanTimeoutSec, could not look at every IDE window (strict scan), or the call deadline of 145 s
        left no time for it (reason no-budget) - nothing exported, data.modalScan; never read as "no
        dialog", no dialog is answered. Read back: the file must exist and not be empty
        (data.exported=true, data.fileSize).
    .PARAMETER Path
        Full tree path of the item to export, e.g. "TIRT^PlcTask". No wildcards.
    .PARAMETER FilePath
        Absolute path of the file to write: .xti, or .zip for a PLC folder below TIPC (measured
        2026-10-30 4026 VS2022 on a PLC folder only; other TIPC nodes not measured). Its folder must
        exist, the file must not.
    .PARAMETER ModalScanTimeoutSec
        Upper bound in seconds (a whole number 1..60, default 30) of the UI Automation scan for a modal
        dialog right before ExportChild (#321: the 5 s of the other tree tools ran out on a solution with
        several PLC projects, NB1 2026-11-12). Only a slow scan waits longer; a scan that finds nothing
        returns as soon as it is done. The scan preparation (UIA load, first call in a process) has its own
        cap of 60 s on top; both stay within the call deadline of 145 s. A scan that still does not finish
        -> MODAL_SCAN_INCOMPLETE, nothing exported.
    .EXAMPLE
        Export-TcTreeItem -Path 'TIRT^PlcTask' -FilePath 'C:\Temp\PlcTask.xti'
    .EXAMPLE
        Export-TcTreeItem -Path 'TIPC^Plc^Plc Project^POUs' -FilePath 'C:\Temp\POUs.zip'
        POUs is a PLC folder (ItemType 601).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$FilePath,

        # [double] + ValidateScript, not [int] + ValidateRange: [int] rounds 0.9 to 1 before it is validated
        # (#321 review m1); the MCP schema stays integer 1..60 (Export-ToolSchema.ps1 $schemaOverrides)
        [Parameter()]
        [ValidateScript({ Test-TcModalScanTimeoutArg -Value $_ })]
        [double]$ModalScanTimeoutSec = 30
    )
    $callWatch = [System.Diagnostics.Stopwatch]::StartNew()   # #321 review M1: call deadline
    $scanSec = [int]$ModalScanTimeoutSec

    $data = [PSCustomObject]@{ path = $Path; filePath = $FilePath; exported = $false }
    # Path checks inside try: an invalid path (bad characters, a root such as C:\) must become
    # TREEITEM_EXPORT_FAILED invalid-path, not an EXECUTION_ERROR thrown by Test-Path / GetDirectoryName.
    $bad = $null
    try {
        $bad = Test-TcTreeItemFilePath -FilePath $FilePath
        if ($null -eq $bad -and (Test-Path -LiteralPath $FilePath)) { $bad = @{ Reason = 'file-exists'; Message = "'$FilePath' already exists (ExportChild does not overwrite, TE1000 5.2.1.4)" } }
        if ($null -eq $bad -and -not (Test-Path -LiteralPath ([System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($FilePath))) -PathType Container)) {
            $bad = @{ Reason = 'folder-missing'; Message = "the folder of '$FilePath' does not exist (TE1000 5.2.1.4)" }
        }
    }
    catch { $bad = @{ Reason = 'invalid-path'; Message = "-FilePath '$FilePath' cannot be checked: $($_.Exception.Message)" } }
    if ($null -ne $bad) {
        $data | Add-Member -NotePropertyName reason -NotePropertyValue $bad.Reason
        return New-TcResult -Success $false -ErrorCode 'TREEITEM_EXPORT_FAILED' -Data $data -ErrorMessage "$($bad.Message); nothing was exported." -Hint (Get-TcErrorHint -Code 'TREEITEM_EXPORT_FAILED')
    }

    # #321 review r2 (M1): no Invoke-TcComRetry call of this cmdlet starts after the call deadline. Set before
    # Get-TcSysManager (it may scan the projects) and counted from $callWatch, like the gate budget (#327)
    $prevComDeadline = Set-TcComCallDeadline -Command 'Export-TcTreeItem' -Watch $callWatch
    try {
        try { Assert-TcConnection } catch {
            return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
        }
        $sm = Get-TcSysManager
        if ($null -eq $sm) { return New-TcNoSysManagerResult }

        $r = Resolve-TcTreeItem -SysManager $sm -Path $Path -Data $data
        if ($null -ne $r.Result) { return $r.Result }
        $item = $r.Item
        $nodeName = try { [string]$item.Name } catch { Get-TcTreePathLeaf -Path $Path }
        if ([string]::IsNullOrEmpty($nodeName)) { $nodeName = Get-TcTreePathLeaf -Path $Path }
        $parentPath = Get-TcTreePathParent -Path $Path
        # A PLC folder below TIPC: XAE refuses any file name but .zip ("doesn't specify a zip
        # archive"); measured 2026-10-30 4026 VS2022 on a PLC folder (601) only, so only that type is
        # refused here; other TIPC nodes go to XAE as given.
        $itemType = try { [int]$item.ItemType } catch { -1 }
        if ($Path -like 'TIPC^*' -and $itemType -eq 601 -and [System.IO.Path]::GetExtension($FilePath) -ine '.zip') {
            $data | Add-Member -NotePropertyName reason -NotePropertyValue 'plc-requires-zip'
            $data | Add-Member -NotePropertyName itemType -NotePropertyValue $itemType
            $zip = [System.IO.Path]::ChangeExtension($FilePath, '.zip')
            # Single quotes doubled: the hint is a ready-to-run command line.
            return New-TcResult -Success $false -ErrorCode 'TREEITEM_EXPORT_FAILED' -Data $data `
                -ErrorMessage "'$Path' is a PLC folder (ItemType 601): XAE only exports it to a .zip file ('$FilePath' would be refused with 'doesn't specify a zip archive', measured 2026-10-30); nothing was exported." `
                -Hint "A PLC folder is exported to a .zip file (measured 2026-10-30 4026 VS2022): rerun Export-TcTreeItem -Path '$($Path.Replace("'", "''"))' -FilePath '$($zip.Replace("'", "''"))'. Import it again with Import-TcTreeItem (the .zip file)."
        }
        # The parent is looked up BEFORE the gate (#321 review r2: a slow parent lookup after the gate let
        # ExportChild start after the deadline); the gate is the last step before ExportChild.
        $parent = $null
        if ($null -ne $parentPath) {
            $rp = Resolve-TcTreeItem -SysManager $sm -Path $parentPath -Data $data -ParameterName 'Path (parent)'
            if ($null -ne $rp.Result) { return $rp.Result }
            $parent = $rp.Item
        }
        # strict scan (#321 review B1), prepare + scan within the time left until the call deadline (M1)
        $dlg = Get-TcTreeItemDialogResult -Operation "ExportChild '$Path'" -Data $data -TimeoutSec $scanSec -Strict `
            -BudgetSec (Get-TcTreeItemCallBudgetSec -Command 'Export-TcTreeItem' -Watch $callWatch) `
            -HintCommand 'Export-TcTreeItem'
        if ($null -ne $dlg) { return $dlg }
        # No deadline (CODING_STANDARDS.md section 1), same as CreateChild in New-TcPlcObject: an open
        # dialog was ruled out just above and Connect-TcIde turns on ITcAutomationSettings.SilentMode
        # (XAE answers prompts with the default). ExportChild only writes a file; not timed yet (task 2.8).
        if ($null -eq $parentPath) {
            Invoke-TcComRetry -OperationName "ExportChild $Path" -ScriptBlock { $item.ExportChild('', $FilePath) } | Out-Null
        }
        else {
            Invoke-TcComRetry -OperationName "ExportChild $Path" -ScriptBlock { $parent.ExportChild($nodeName, $FilePath) } | Out-Null
        }
        # same check as the DeleteChild backup (#321 review B2); its length is the reported size (one read, r2 N1)
        $chk = Test-TcTreeItemExportFile -FilePath $FilePath
        if (-not $chk.Ok) {
            $data | Add-Member -NotePropertyName reason -NotePropertyValue 'file-not-written'
            return New-TcResult -Success $false -ErrorCode 'TREEITEM_EXPORT_FAILED' -Data $data `
                -ErrorMessage "$($chk.Message)." -Hint (Get-TcErrorHint -Code 'TREEITEM_EXPORT_FAILED')
        }
        $data.exported = $true
        $data | Add-Member -NotePropertyName fileSize -NotePropertyValue ([long]$chk.Length)
        New-TcResult -Success $true -Data $data
    }
    catch {
        New-TcTreeItemErrorResult -ErrorRecord $_ -DefaultCode 'TREEITEM_EXPORT_FAILED' -Data $data -Operation "ExportChild '$Path'"
    }
    finally { $script:TcComCallDeadline = $prevComDeadline }
}
