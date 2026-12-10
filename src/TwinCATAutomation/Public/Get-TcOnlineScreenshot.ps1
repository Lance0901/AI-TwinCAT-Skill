function Get-TcOnlineScreenshot {
    <#
    .SYNOPSIS
        Read-only: with the PLC logged in, opens a Watch window (1..4) or the online view of a POU, and saves a PNG of the IDE window as verification evidence, with the value of every variable read right after the shot (#333).
    .DESCRIPTION
        Evidence tool: the PNG shows the online screen, data.values has the same variables as text, so a
        report can attach both. It only reads. It never writes a value, forces, changes the PLC state, logs in, or
        asks the user to bring the IDE to the foreground (the window is painted into a bitmap with PrintWindow; the
        window is not activated, shown or restored).

        Order (every refusal happens before the first DTE call that changes the IDE view):
          1. not connected to an IDE                          NOT_CONNECTED
          2. modal dialog open / scan unfinished              IDE_MODAL_DIALOG / MODAL_SCAN_INCOMPLETE
          3. PLC project unknown / ambiguous                  PLC_PROJECT_NOT_FOUND / PLC_PROJECT_AMBIGUOUS
          4. PLC not logged in (or login state unreadable)    PLC_NOT_LOGGED_IN (data.loggedIn false | null). Never logs in.
          5. a variable is not readable                       SYMBOL_NOT_FOUND (data.failed[] path / code; nothing opened, no image)
          6. the view could not be opened                     ONLINE_VIEW_FAILED
          7. no window / the capture failed or is blank       SCREENSHOT_FAILED (no file is left behind)
             #340: the IDE main window is resolved once per call (DTE.MainWindow.HWnd, the window remembered at
             connect, else the largest unowned top-level window of the IDE process) and must be at least
             400 x 300 px (data.window: hwnd, source, width, height); a smaller window is reason window-too-small.
        Success needs the PNG on disk, not blank, and the values read after it. A blank image is never reported as a screenshot.

        View = Watch (#340): the existing Watch window is photographed first (data.watchImagePath), but TcAuto cannot
        read or add its expressions (PLC.AddWatch takes only the editor selection, measured 2026-11-29 TcXaeShell
        4026.22; typing into it would be GUI automation), so that image never proves a value. The evidence image is
        the online view of the POU / GVL each variable is declared in, found from the first segment of the path below
        the .plcproj folder (MAIN.x -> MAIN.TcPOU, GVL_Module.y -> GVL_Module.TcGVL): data.view = Pou,
        data.watchFallback = true, data.watchFallbackReason, one image per file in data.images[] (imagePath = the
        first), data.pathsWithoutView[] = paths with no file / no capture. No POU / GVL image at all ->
        ONLINE_VIEW_FAILED and no file is left (the Watch image is removed too): an empty Watch image is not evidence.

        data: imagePath, width, height, view (Pou: the evidence image is always a POU / GVL online view), requestedView,
        watchIndex, command (the DTE command that opened the view), images[] { file, paths, imagePath, width, height,
        command }, watchFallback, watchFallbackReason, watchImagePath, watchCommand, watchError, pathsWithoutView[],
        plcProjectPath, loggedIn (true), values[] { path, value, type, readAt (ISO 8601) } (same conversion as
        Read-TcVariable: IEC literal for TIME/DATE, enum name in name), valuesReadAfterShot (true: read after the
        image was saved, so a fast-changing variable can differ from the picture), foregroundTouched (always false), variablesInView (false: TcAuto cannot check which values the picture shows, see viewNote).
    .PARAMETER Path
        Variable path(s) to show, e.g. "MAIN.fbCylinder.eState". Every path must be readable (ADS) before anything is opened.
    .PARAMETER View
        Watch (default) or Pou. Pou opens the file -PouFile (its online values show when logged in). Watch photographs
        Watch 1..4 (-WatchIndex) and then the online views of the POU / GVL that declare the variables (#340, see above).
    .PARAMETER WatchIndex
        Which Watch window, 1..4. Default 1.
    .PARAMETER PouFile
        View = Pou: absolute path of the .TcPOU file to open.
    .PARAMETER OutPath
        PNG file to write; absolute, ends in .png, folder exists, file does not exist. Default:
        %TEMP%\TcAuto\screenshots\online-<yyyyMMdd-HHmmss>.png (folder is created).
    .PARAMETER ModalScanTimeoutSec
        Upper bound in seconds (1..60, default 60) of the second modal-dialog scan before anything is opened (#340,
        same as Build-TcProject / Disconnect-TcIde). The first scan has 5 s; only when it runs out of time is the IDE
        scanned once more with this budget. Still incomplete -> MODAL_SCAN_INCOMPLETE (data.modalScanBudgetSec).
    .PARAMETER PlcProjectPath
        PLC name, node path or project path; optional with one PLC project (several: PLC_PROJECT_AMBIGUOUS).
    .EXAMPLE
        Get-TcOnlineScreenshot -Path 'MAIN.nCounter','MAIN.bRun' -WatchIndex 2
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]]$Path,

        [Parameter()]
        [ValidateSet('Watch', 'Pou')]
        [string]$View = 'Watch',

        [Parameter()]
        [ValidateRange(1, 4)]
        [int]$WatchIndex = 1,

        [Parameter()]
        [string]$PouFile,

        [Parameter()]
        [string]$OutPath,

        [Parameter()]
        [string]$PlcProjectPath,

        # #340: upper bound of the retry of the modal-dialog scan before anything is opened (1..60, default 60, as Build-TcProject #352)
        [Parameter()]
        [ValidateRange(1, 60)]
        [int]$ModalScanTimeoutSec = 60
    )

    $Path = @($Path | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($Path.Count -eq 0) {
        return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' -ErrorMessage '-Path needs at least one variable path.'
    }
    if ($View -eq 'Pou') {
        if ([string]::IsNullOrWhiteSpace($PouFile) -or -not [System.IO.Path]::IsPathRooted($PouFile)) {
            return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' -ErrorMessage "-View Pou needs -PouFile, the absolute path of a .TcPOU file (got '$PouFile')."
        }
        if (-not (Test-Path -LiteralPath $PouFile -PathType Leaf)) {
            return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' -ErrorMessage "-PouFile '$PouFile' does not exist."
        }
    }
    if ([string]::IsNullOrWhiteSpace($OutPath)) {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) 'TcAuto\screenshots'
        $OutPath = Join-Path $dir ("online-{0}.png" -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
        try { if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force } } catch { }
    }
    $bad = Test-TcOutputFilePath -FilePath $OutPath -Extensions @('.png')
    if ($null -ne $bad) {
        return New-TcResult -Success $false -ErrorCode 'INVALID_PARAMS' -ErrorMessage "-OutPath: $($bad.Message)"
    }

    try { Assert-TcConnection } catch {
        return New-TcResult -Success $false -ErrorMessage $_.Exception.Message -ErrorCode 'NOT_CONNECTED' -Hint (Get-TcErrorHint -Code 'NOT_CONNECTED_IDE')
    }
    $sm = Get-TcSysManager
    if ($null -eq $sm) { return New-TcNoSysManagerResult }

    try {
        # 2. modal dialog: unknown is never "no dialog" (#42); #340: 5 s, then once more up to -ModalScanTimeoutSec
        $dialog = Find-TcIdeModalDialogColdRetry -RetryTimeoutSec $ModalScanTimeoutSec
        if ($null -ne $dialog) {
            if (Test-TcModalScanIncomplete $dialog) {
                $hs = ([string]$script:TcHintFragments['MODAL_SCAN_INCOMPLETE_CAPTURE']) -replace '<sec>', [string]$ModalScanTimeoutSec
                return New-TcModalScanIncompleteResult -Scan $dialog -Operation 'Get-TcOnlineScreenshot' -HintSuffix $hs -Data ([PSCustomObject]@{ modalScanBudgetSec = $ModalScanTimeoutSec })
            }
            return New-TcModalDialogResult -Dialog $dialog -Operation 'Get-TcOnlineScreenshot'
        }

        # 3. which PLC (same resolution as Enter-TcPlcOnline)
        $plcList = @(Get-TcPlcProjectList -SysManager $sm)
        if ([string]::IsNullOrWhiteSpace($PlcProjectPath)) {
            try { $PlcProjectPath = Resolve-TcPlcProjectPath -SysManager $sm -RequireSingle }
            catch {
                if ($_.Exception.Message -match '^(PLC_PROJECT_NOT_FOUND|PLC_PROJECT_AMBIGUOUS)') {
                    $code = $Matches[1]
                    return New-TcResult -Success $false -ErrorCode $code -Hint (Get-TcErrorHint -Code $code) `
                        -ErrorMessage ($_.Exception.Message -replace '^PLC_PROJECT_[A-Z_]+:\s*', '') -Data ([PSCustomObject]@{ plcProjects = $plcList })
                }
                throw
            }
        }
        $plcEntry = Find-TcPlcProject -List $plcList -Spec $PlcProjectPath
        if ($null -eq $plcEntry) {
            return New-TcResult -Success $false -ErrorCode 'PLC_PROJECT_NOT_FOUND' -Hint (Get-TcErrorHint -Code 'PLC_PROJECT_NOT_FOUND') `
                -ErrorMessage "PLC project '$PlcProjectPath' not found. PLC projects: $(($plcList | ForEach-Object { $_.projectPath }) -join ', ')" `
                -Data ([PSCustomObject]@{ plcProjects = $plcList })
        }

        # 4. login state: read only, never logs in
        $ls = Get-TcPlcLoginState -SysManager $sm -Plc $plcEntry
        if ($ls.loggedIn -ne $true) {
            $why = if ($ls.loggedIn -eq $false) { 'the PLC is not logged in' } else { "the login state could not be read ($($ls.error))" }
            return New-TcResult -Success $false -ErrorCode 'PLC_NOT_LOGGED_IN' -Hint (Get-TcErrorHint -Code 'PLC_NOT_LOGGED_IN') `
                -ErrorMessage "No screenshot: $why (PLC '$($plcEntry.name)'). This tool never logs in." `
                -Data ([PSCustomObject]@{ plcName = $plcEntry.name; loggedIn = $ls.loggedIn; loginStateSource = $ls.source; loginStateError = $ls.error })
        }

        # 5. every variable must be readable before anything is opened
        $pre = Read-TcVariable -Path $Path
        $preEntries = if ($Path.Count -eq 1) { @($pre.data) } else { @($pre.data) }
        $failed = @($preEntries | Where-Object { $null -ne $_ -and $null -ne $_.PSObject.Properties['error'] } | ForEach-Object {
                [PSCustomObject]@{ path = [string]$_.path; code = $(if ($null -ne $_.PSObject.Properties['code']) { [string]$_.code } else { $null }); error = [string]$_.error }
            })
        if (-not $pre.success -and $failed.Count -eq 0) {
            # the single-path failure result has no entry: error.* of the read result
            $failed = @([PSCustomObject]@{ path = [string]$Path[0]; code = [string]$pre.error.code; error = [string]$pre.error.message })
        }
        if ($failed.Count -gt 0) {
            $list = ($failed | ForEach-Object { "$($_.path) ($($_.code))" }) -join ', '
            return New-TcResult -Success $false -ErrorCode 'SYMBOL_NOT_FOUND' -Hint (Get-TcErrorHint -Code 'SYMBOL_NOT_FOUND') `
                -ErrorMessage "No screenshot: $($failed.Count) of $($Path.Count) variables could not be read: $list." `
                -Data ([PSCustomObject]@{ failed = $failed })
        }

        # 6.-7. open the view(s) and capture them without touching the foreground; #340: one main window for every image
        $window = Resolve-TcIdeCaptureWindow
        $captures = @()
        $watchFallback = $false; $watchFallbackReason = $null; $watchImagePath = $null; $watchCommand = $null; $watchError = $null
        $pathsWithoutView = @()
        $sideOut = {
            # a second image next to OutPath: <name>-<suffix>.png, never an existing file
            param([string]$Suffix)
            $base = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($OutPath), [System.IO.Path]::GetFileNameWithoutExtension($OutPath))
            $c = "$base-$Suffix.png"
            if (Test-Path -LiteralPath $c) { $c = "$base-$Suffix-$([guid]::NewGuid().ToString('N').Substring(0, 8)).png" }
            $c
        }
        if ($View -eq 'Pou') {
            $s = Save-TcOnlineViewImage -View Pou -PouFile $PouFile -OutPath $OutPath -Window $window
            if (-not $s.ok) { return $s.failure }
            $captures += [PSCustomObject]@{ file = $PouFile; paths = @($Path); imagePath = $OutPath; width = $s.img.width; height = $s.img.height; command = $s.command }
        }
        else {
            # #340: the existing Watch window is photographed first (data.watchImagePath), but TcAuto cannot read or add
            # its expressions (PLC.AddWatch takes only the editor selection; DTE has no Watch API; typing into it is GUI
            # automation, not done), so it never proves the values. The evidence is the online view of the POU / GVL
            # each variable is declared in (first segment of the path), like View=Pou.
            $watchFallback = $true
            $watchFallbackReason = 'the Watch window contents cannot be read or set through DTE (PLC.AddWatch takes only the editor selection), so the online views of the POU / GVL that declare the variables were captured instead'
            $wOut = & $sideOut "watch$WatchIndex"
            $s = Save-TcOnlineViewImage -View Watch -WatchIndex $WatchIndex -OutPath $wOut -Window $window
            if ($s.ok) { $watchImagePath = $wOut; $watchCommand = $s.command } else { $watchError = $s.failure.error }
            $src = Find-TcOnlineSourceFile -PlcProjectFile $plcEntry.projectFile -Path $Path
            $pathsWithoutView = @($src.missing)
            $viewFailures = @()
            foreach ($g in $src.groups) {
                $out = if ($captures.Count -eq 0) { $OutPath } else { & $sideOut ([string]($captures.Count + 1)) }
                $s = Save-TcOnlineViewImage -View Pou -PouFile $g.file -OutPath $out -Window $window
                if ($s.ok) { $captures += [PSCustomObject]@{ file = $g.file; paths = @($g.paths); imagePath = $out; width = $s.img.width; height = $s.img.height; command = $s.command } }
                else { $viewFailures += [PSCustomObject]@{ file = $g.file; paths = @($g.paths); code = $s.failure.error.code; error = $s.failure.error.message }; $pathsWithoutView += @($g.paths) }
            }
            if ($captures.Count -eq 0) {
                # no picture shows a value: an empty Watch image is not evidence (#340), nothing is left on disk
                if ($null -ne $watchImagePath) { Remove-Item -LiteralPath $watchImagePath -Force -ErrorAction SilentlyContinue }
                $why = if (@($src.groups).Count -eq 0) { "no .TcPOU / .TcGVL named after the first segment of any path was found below the PLC project ($($plcEntry.projectFile))" } else { "no online view of $(@($src.groups).Count) POU / GVL file(s) could be captured: $(($viewFailures | ForEach-Object { "$([System.IO.Path]::GetFileName($_.file)) ($($_.code))" }) -join ', ')" }
                return New-TcResult -Success $false -ErrorCode 'ONLINE_VIEW_FAILED' -Hint (Get-TcErrorHint -Code 'ONLINE_VIEW_FAILED') `
                    -ErrorMessage "No evidence image: the Watch window cannot show the variables and $why." `
                    -Data ([PSCustomObject]@{ view = 'Watch'; watchIndex = $WatchIndex; watchFallback = $true; watchFallbackReason = $watchFallbackReason; pathsWithoutView = @($pathsWithoutView); viewFailures = @($viewFailures); watchError = $watchError; plcProjectFile = $plcEntry.projectFile })
            }
        }

        # the values the picture is about: read right after the shot
        $post = Read-TcVariable -Path $Path
        $postEntries = @($post.data)
        if (-not $post.success) {
            return New-TcResult -Success $false -ErrorCode 'SYMBOL_NOT_FOUND' -Hint (Get-TcErrorHint -Code 'SYMBOL_NOT_FOUND') `
                -ErrorMessage "The image was saved ($OutPath) but a variable could not be read after it: $($post.error.message)" `
                -Data ([PSCustomObject]@{ imagePath = $OutPath; failed = @($postEntries) })
        }
        $readAt = (Get-Date).ToString('o')
        $values = @($postEntries | ForEach-Object {
                $o = [ordered]@{ path = [string]$_.path; value = $_.value; type = $_.type; readAt = $readAt }
                if ($null -ne $_.PSObject.Properties['name']) { $o['name'] = $_.name }
                [PSCustomObject]$o
            })
        $first = $captures[0]
        New-TcResult -Success $true -Data ([PSCustomObject][ordered]@{
                imagePath            = $first.imagePath
                width                = $first.width
                height               = $first.height
                view                 = 'Pou'
                requestedView        = $View
                watchIndex           = $(if ($View -eq 'Watch') { $WatchIndex } else { $null })
                command              = $first.command
                images               = @($captures)
                watchFallback        = $watchFallback
                watchFallbackReason  = $watchFallbackReason
                watchImagePath       = $watchImagePath
                watchCommand         = $watchCommand
                watchError           = $watchError
                pathsWithoutView     = @($pathsWithoutView)
                plcProjectPath       = $plcEntry.projectPath
                loggedIn             = $true
                values               = $values
                valuesReadAfterShot  = $true
                variablesInView      = $false
                viewNote             = 'The POU / GVL online view shows the variables it declares (and the ones its code uses); a variable that is scrolled out of view or a member of a collapsed structure is only in data.values.'
                window               = $window
                foregroundTouched    = $false
            })
    }
    catch {
        New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'SCREENSHOT_FAILED' -MessagePrefix 'Online screenshot failed'
    }
}
