function Add-TcPou {
    <#
    .SYNOPSIS
        Adds a POU (Program, Function Block, or Function) to the PLC project.
    .PARAMETER Name
        POU name (e.g., FB_Motor, FC_Add, MAIN).
    .PARAMETER Type
        POU type: Program, FunctionBlock, or Function.
    .PARAMETER ReturnType
        Return type for Functions (e.g., INT, BOOL). Ignored for Program/FunctionBlock.
    .PARAMETER PlcProjectPath
        Tree path of the folder the POU is created in, e.g. TIPC^<Plc>^<Plc> Project^POUs
        (same format on 4024 and 4026). Auto-detected if omitted: <Plc> Project^POUs, or the
        <Plc> Project node itself when it has no POUs folder (see data.folderPath).
    .PARAMETER ModalScanTimeoutSec
        Upper bound in seconds (1..60, default 60) of the second modal-dialog scan (#354, same name and
        default as Build-TcProject) before CreateChild and again before Project.Save. The first scan has 5 s; only when
        it runs out of time is the IDE scanned once more with this budget: a large solution in a visible IDE
        needs 12-21 s per scan (Polar2, 2026-12-10 / 12-11, G16, VS2022 and XAE 4026.22). Both scans share
        the 240 s of the call. Still incomplete before CreateChild -> MODAL_SCAN_INCOMPLETE, nothing created;
        before Project.Save -> MODAL_SCAN_INCOMPLETE with data.createdInMemory = $true: the object exists in
        XAE, the .plcproj is not saved, do not add it again. data.dialogScan / data.projectSaved.dialogScan: retried, complete,
        budgetSec, scanMs, elapsedMs.
    .NOTES
        Project file (#76): CreateChild writes the new .TcPOU at once but changes the .plcproj
        only in XAE memory. After the readback the project file is saved (Save-TcPlcProject:
        DTE Project.Save of the .tsproj, deadline -> PROJECT_SAVE_TIMEOUT) and the .plcproj is
        read back from disk: success only when it has a <Compile Include> with the object's
        relative path (<folders>\<Name>.TcPOU, e.g. POUs\FB_Motor.TcPOU; data.projectSaved: plc,
        tsproj, plcproj, savedFiles, verifiedFiles [file, preExisting], plcprojChanged,
        lastWriteBefore / lastWriteAfter, saveSec, warning). What else Project.Save writes
        (measured 2026-10-28, 4026 VisualStudio.DTE.17.0): a dirty plain text document was NOT
        saved; whether unsaved content of a PLC editor (a POU edited in the GUI) is written was
        NOT verified. Otherwise PROJECT_SAVE_FAILED (or PROJECT_SAVE_TIMEOUT / IDE_MODAL_DIALOG / IDE_*),
        data.objectPath / createdInMemory / savedToDisk = false: the POU exists only in XAE memory
        (closing the solution without saving would drop it).
        BUILD_REQUIRED (#65): after CreateChild was called (success, or a failure from the
        lookup / kind / language / declare step on, or CreateChild failing with an IDE_* busy /
        crash / modal / timeout error) the solution
        is recorded as 'code-changed' (Register-TcCodeChange): Enable-TcConfig and
        Enter-TcPlcOnline refuse until a complete Build-TcProject. data.buildRequired /
        data.stateWarning as in Build-TcProject. A failure before CreateChild, or an error
        returned by CreateChild itself (XAE refused it, nothing created), records nothing.
        PLC_LOGGED_IN: XAE refuses CreateChild while the PLC is logged in ("... affects a device
        you are currently logged into", measured 2026-10-29, 4026 XAE in VS2022): call
        Exit-TcPlcOnline first, then add the object again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [Parameter(Mandatory)]
        [ValidateSet('Program', 'FunctionBlock', 'Function')]
        [string]$Type,

        [Parameter()]
        [string]$ReturnType = 'BOOL',

        [Parameter()]
        [string]$PlcProjectPath,

        [Parameter()]
        [ValidateRange(1, 60)]
        [int]$ModalScanTimeoutSec = 60
    )

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED'
    }
    # PR #209 review B1: this cmdlet saves the project file (DTE Project.Save, which writes the in-memory
    # .tsproj / .plcproj): refused BEFORE anything is changed in XAE while reset-required applies
    $resetRefusal = Get-TcResetRequiredSaveRefusal -Operation 'Add-TcPou'
    if ($null -ne $resetRefusal) { return $resetRefusal }

    $sm = Get-TcSysManager
    if ($null -eq $sm) {
        return New-TcNoSysManagerResult
    }

    # Sub types = the ItemType values of InfoSys "ITcSmTreeItem Item Types"
    # (https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425810699.html); the
    # CreateChild page confirms 603 / 604 as CreateChild sub types, 602 is measured (2026-10-25,
    # 4024 TcXaeShell.DTE.15.0 and 4026 VisualStudio.DTE.17.0).
    $pouSubTypes = @{
        'Program'       = 602   # TREEITEMTYPE_PLCPOUPROG
        'Function'      = 603   # TREEITEMTYPE_PLCPOUFUNC
        'FunctionBlock' = 604   # TREEITEMTYPE_PLCPOUFB
    }
    # vInfo = IEC language as integer (IECLANGUAGETYPES); a Function takes string[2]
    # { language, return type } (InfoSys ITcSmTreeItem::CreateChild,
    # https://infosys.beckhoff.com/content/1033/tcautomationinterface/12425844363.html; that
    # page lists 604 and 603, 602 takes the same integer - measured 2026-10-25 on 4024 and 4026).
    # IECLANGUAGE_ST = 1: TCatSysManagerLib 3.4.0.0 interop enum IECLANGUAGETYPES, read by
    # reflection 2026-10-25 (6 is LD). A declaration string as vInfo is parsed as a language
    # name and fails with "Requested value '...' was not found" (E_FAIL, measured 2026-10-25 on 4024).
    $iecLanguageSt = 1

    $deadline = Get-TcPlcObjectDeadline   # #354: shared by the dialog scans before CreateChild and Project.Save
    $createProgress = @{}   # CreateCalled: set by New-TcPlcObject (#65)
    try {
        # Find POUs folder (TIPC^<Plc>^<Plc> Project^POUs on 4024 and 4026)
        $folderInfo = Resolve-TcPlcProjectFolder -SysManager $sm -FolderName 'POUs' -ExplicitPath $PlcProjectPath

        $subType = $pouSubTypes[$Type]
        # assigned in the branches: an if-expression would unroll the array into object[]
        $vInfo = $iecLanguageSt
        $declPattern = $null
        if ($Type -eq 'Function') {
            [string[]]$vInfo = @([string]$iecLanguageSt, $ReturnType)
            # read back: the header XAE writes is "FUNCTION <name> :<type>" (measured 2026-10-25,
            # 4024 TcXaeShell.DTE.15.0 and 4026 VisualStudio.DTE.17.0)
            $declPattern = '(?im)^\s*FUNCTION\s+' + [regex]::Escape($Name) + '\s*:\s*' + [regex]::Escape($ReturnType) + '(?![A-Za-z0-9_])'
        }

        # the language is read back from the new item (ITcSmTreeItem.Language) and must be ST
        $created = New-TcPlcObject -SysManager $sm -ParentPath $folderInfo.Path -Name $Name -SubType $subType -VInfo $vInfo -ExpectedLanguage 'ST' -DeclarationPattern $declPattern -Progress $createProgress -ModalScanTimeoutSec $ModalScanTimeoutSec -Deadline $deadline
        if ($created.ContainsKey('ModalDialog')) {
            return New-TcPlcObjectDialogResult -Created $created -Operation "CreateChild $Name" -Command 'Add-TcPou' -ModalScanTimeoutSec $ModalScanTimeoutSec
        }
        $kind = Get-TcPlcObjectKind -ItemType $created.ItemType

        # #76: CreateChild only changes the .plcproj in XAE memory; save the project file and
        # read the new <Compile Include> back from disk before reporting success.
        $save = Invoke-TcPlcObjectSave -ObjectPath $created.Path -ExpectFile "$Name.TcPOU" -What "POU '$Name'" -ModalScanTimeoutSec $ModalScanTimeoutSec -Deadline $deadline
        if ($null -ne $save.Error) { return Register-TcCodeChange -Result $save.Error -Change "Add-TcPou $Name [created, project file not saved]" }

        $ok = New-TcResult -Success $true -Data ([PSCustomObject]@{
            name        = $Name
            type        = $Type
            path        = $created.Path
            folderPath  = $folderInfo.Path
            objectKind  = $kind.ObjectKind
            itemType    = $created.ItemType
            language    = $created.Language
            declaration = $created.Declaration
            duplicateCheckScope        = $created.DuplicateCheckScope
            duplicateCheckSkippedNodes = $created.DuplicateCheckSkippedNodes
            duplicateCheckNote         = $created.DuplicateCheckNote
            dialogScan                 = $created.DialogScan
            projectSaved               = $save.Saved
        })
        Register-TcCodeChange -Result $ok -Change "Add-TcPou $Name"
    }
    catch {
        $res = New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'POU_CREATE_FAILED' -MessagePrefix 'Failed to add POU'
        # conservative (#65): CreateChild was called, the object may exist in the tree; not when
        # CreateChild itself returned an error (CreateFailed: XAE refused, e.g. PLC_LOGGED_IN, task 1.8)
        if ($createProgress['CreateCalled'] -and -not $createProgress['CreateFailed']) { return Register-TcCodeChange -Result $res -Change "Add-TcPou $Name [failed after CreateChild]" }
        $res
    }
}
