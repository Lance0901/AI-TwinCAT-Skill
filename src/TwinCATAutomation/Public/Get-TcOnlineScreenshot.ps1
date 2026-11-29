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
        Success needs the PNG on disk, not blank, and the values read after it. A blank image is never reported as a screenshot.

        data: imagePath, width, height, view, watchIndex, command (the DTE command that opened the view),
        plcProjectPath, loggedIn (true), values[] { path, value, type, readAt (ISO 8601) } (same conversion as
        Read-TcVariable: IEC literal for TIME/DATE, enum name in name), valuesReadAfterShot (true: read after the
        image was saved, so a fast-changing variable can differ from the picture), foregroundTouched (always false), variablesInView (false: the variables are only in values[], see viewNote; DTE cannot add a variable to a Watch window, measured 2026-11-29 TcXaeShell 4026.22).
    .PARAMETER Path
        Variable path(s) to show, e.g. "MAIN.fbCylinder.eState". Every path must be readable (ADS) before anything is opened.
    .PARAMETER View
        Watch (default) or Pou. Watch opens Watch 1..4 (-WatchIndex), Pou opens the file -PouFile (its online values show when logged in).
    .PARAMETER WatchIndex
        Which Watch window, 1..4. Default 1.
    .PARAMETER PouFile
        View = Pou: absolute path of the .TcPOU file to open.
    .PARAMETER OutPath
        PNG file to write; absolute, ends in .png, folder exists, file does not exist. Default:
        %TEMP%\TcAuto\screenshots\online-<yyyyMMdd-HHmmss>.png (folder is created).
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
        [string]$PlcProjectPath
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
        # 2. modal dialog: unknown is never "no dialog" (#42)
        $dialog = Find-TcIdeModalDialog
        if ($null -ne $dialog) {
            if (Test-TcModalScanIncomplete $dialog) { return New-TcModalScanIncompleteResult -Scan $dialog -Operation 'Get-TcOnlineScreenshot' }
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

        # 6. open the view
        $opened = Open-TcOnlineView -Dte $script:TcDte -View $View -WatchIndex $WatchIndex -PouFile $PouFile
        if (-not $opened.opened) {
            return New-TcResult -Success $false -ErrorCode 'ONLINE_VIEW_FAILED' -Hint (Get-TcErrorHint -Code 'ONLINE_VIEW_FAILED') `
                -ErrorMessage "The $View view could not be opened: $($opened.error)" `
                -Data ([PSCustomObject]@{ view = $View; watchIndex = $WatchIndex; error = $opened.error })
        }

        # 7. capture without touching the foreground
        $hwnd = 0L
        try { $hwnd = [long](Invoke-TcComRetry -OperationName 'MainWindow.HWnd' -ScriptBlock { $script:TcDte.MainWindow.HWnd }) } catch {
            if ($_.Exception.Message -match 'IDE_MODAL_DIALOG|IDE_TIMEOUT|IDE_CRASHED|IDE_BUSY') { throw }
            $hwnd = 0L
        }
        if ($hwnd -le 0 -and $null -ne $script:TcIdeProcessId) {
            try { $hwnd = [long](Get-Process -Id ([int]$script:TcIdeProcessId) -ErrorAction Stop).MainWindowHandle } catch { $hwnd = 0L }
        }
        if ($hwnd -le 0) {
            return New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                -ErrorMessage 'No screenshot: the IDE main window has no handle (DTE.MainWindow.HWnd = 0).' -Data ([PSCustomObject]@{ reason = 'no-window'; command = $opened.command })
        }
        $img = $null
        try { $img = Save-TcWindowImage -Hwnd $hwnd -Path $OutPath }
        catch {
            if (Test-Path -LiteralPath $OutPath) { Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue }
            return New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                -ErrorMessage "No screenshot: the window capture failed: $($_.Exception.Message)" -Data ([PSCustomObject]@{ reason = 'capture-error'; hwnd = $hwnd; command = $opened.command })
        }
        if ($img.blank) {
            Remove-Item -LiteralPath $OutPath -Force -ErrorAction SilentlyContinue
            return New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                -ErrorMessage "No screenshot: the captured window image is blank ($($img.width)x$($img.height), $($img.sampledColors) colour(s) sampled); a blank image is not evidence." `
                -Data ([PSCustomObject]@{ reason = 'blank'; hwnd = $hwnd; width = $img.width; height = $img.height; sampledColors = $img.sampledColors; command = $opened.command })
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
        New-TcResult -Success $true -Data ([PSCustomObject][ordered]@{
                imagePath            = $OutPath
                width                = $img.width
                height               = $img.height
                view                 = $View
                watchIndex           = $(if ($View -eq 'Watch') { $WatchIndex } else { $null })
                command              = $opened.command
                plcProjectPath       = $plcEntry.projectPath
                loggedIn             = $true
                values               = $values
                valuesReadAfterShot  = $true
                variablesInView      = $false
                viewNote             = $(if ($View -eq 'Watch') { 'The Watch window was opened but DTE has no command to add a variable to it (PLC.AddWatch needs a selected variable): the image shows the window as it is; the variables are only in data.values.' } else { 'The POU online view shows the variables the POU declares; a variable that is not declared there or is scrolled out of view is only in data.values.' })
                foregroundTouched    = $false
            })
    }
    catch {
        New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'SCREENSHOT_FAILED' -MessagePrefix 'Online screenshot failed'
    }
}
