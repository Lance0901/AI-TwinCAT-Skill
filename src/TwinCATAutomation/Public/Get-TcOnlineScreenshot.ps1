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
          5. a variable is not readable                       SYMBOL_NOT_FOUND (data.failed[] path / code; nothing opened, no image);
                                                              every failure NOT_CONNECTED (no ConnectAds) -> NOT_CONNECTED
          6. no path shows its value whole in a view          VALUE_NOT_IN_VIEW (data.pathViews[].reason; nothing opened or the image removed)
             the view could not be opened                     ONLINE_VIEW_FAILED
          7. no window / the capture failed or is blank       SCREENSHOT_FAILED (no file is left behind)
             #340: the IDE main window is resolved once per call (DTE.MainWindow.HWnd, the window remembered at
             connect, else the largest unowned top-level window of the IDE process) and must be at least
             400 x 300 px (data.window: hwnd, source, width, height); a smaller window is reason window-too-small.
        Success needs the PNG on disk, not blank, and the values read after it. A blank image is never reported as a screenshot.
        #340 (PR #355 Verify 2026-12-11: a frame taken right after the view command was blank or showed <???> values):
        every image is the last of frames taken every 250 ms, saved once 3 frames in a row are steady and at least
        1 s passed (images[].settled, frames, settleMs). Steady = no change, a change inside 24 x 24 px or back to the
        frame before the last (something blinking, images[].ignoredBlinks; r3 2026-12-11: with identical frames only it
        never settled). Still changing after 10 s (live values) -> the last frame, settled = false,
        data.imagesSettled = false, images[].lastChange = the last change that counted (pixels and box). images[].sha256 (pixels) and capturedAt identify the frame;
        sameImageAs names an earlier capture of this session with the same pixels (the IDE showed exactly the same
        screen, e.g. static values: the file is still written by this call). values[].unchangedAcrossShot /
        data.valuesUnchangedAcrossShot: same value before and after the shot, so the picture taken in between shows it.
        A structure / array value is omitted from values (valueOmitted = not-a-scalar, size): its raw bytes made the
        MCP result too large (2.6 MB struct, stdout overflow).

        Which view shows a value (#340, data.pathViews[] { path, file, kind, line, inView, reason }):
          - a value that is a structure / FB / array never shows (collapsed row, no inline value): not-a-scalar
          - a first-level variable of a GVL / POU (GVL_Module.bRun, MAIN.nCount): the declaration table of that file
            (kind gvl-top-level | pou-declaration, valueLength) only when the shown text has at most 7 characters for a
            STRING (quotes included: 'ABCDE' whole, 'ABCDEF' cut) or 6 for anything else (123456 whole, 1234567 cut)
            before and after the shot: the Value column of a default layout is about 58 px wide (PR #355 Verify r11
            2026-12-11, 100 % scaling; counted, the font is proportional; a column the user widened is not known).
            Longer, or REAL / LREAL / enumeration: declaration-value-cut, then the := / => lines below are searched
            (relative path in the POU itself); a line found then carries fallbackFrom = that reason.
          - anything deeper (GVL_Module.Arr[1].n, MAIN.fb.x): the GVL table shows it collapsed, so only a POU
            implementation line that writes the exact expression counts (kind pou-line): case-insensitive, a fixed
            index literally ([1] = [1], [i] never), not in a comment, not the formal parameter name of a call (in
            _Probe(sShort => sShort) the first sShort is the FB output, PR #355 Verify r10), with :=, the value not longer than
            MonitoringStringLength (unknown: the editor default 10; else line-value-cut) and its box inside the window
            (else line-off-screen, estimate below). First the POU named by the first
            segment (path relative to it), then every other .TcPOU below the .plcproj folder (sorted). The line must be
            within the lines a freshly opened editor shows: floor((window height - 461) / 19), data.visibleImplementationLines
            (measured 2026-12-11 TcXaeShell 4026.22, 2578 x 1038 window: line 1 at y 408, 53 px below the last line,
            19 px per line; a file already open and scrolled keeps its own position).
          - without such a := line, a visible line with the expression on the right of => (an output assignment; the
            editor shows the first MonitoringStringLength characters of a scalar there, default 10, PR #355 Verify r3
            2026-12-11) counts (kind pou-output-line, valueLength, monitoringStringLength) only when TcAuto knows that
            length for the connected IDE (Connect-TcIde launched it and raised it, data.monitoringStringLength) and the
            value read before and after the shot is the same and not longer. Else output-not-adjusted /
            output-truncated / output-not-comparable (REAL / LREAL, enumeration) / output-changed-across-shot /
            output-off-screen / output-line-not-visible. No pixels are read for this.
          - horizontal estimate (PR #355 Verify r8 / r10 2026-12-11, 100 % scaling, window pixels): a STRING inline
            box is MonitoringStringLength characters wide whatever the value (7.983 px x N + 35: 673 px at 80, about
            2070 px at 255), code is 9.0 px per character from x 524 (Solution Explorer docked on the left). Right edge
            of the box = 524 + 9.0 x characters up to the end of the expression + one STRING box per variable before
            it (a call target, keyword or typed literal gets none); past window width - 60 -> line-off-screen /
            output-off-screen. r10 line 1 _Probe(sShort => sShort at 80: estimate 2078, measured 2075. A line entry
            carries estimatedValueRightPx (that estimate), to compare with the picture.
          Else reason line-not-visible / not-written-in-a-pou / no-source-file.
        Paths without a view are in data.pathsWithoutView[]; no path with a view -> VALUE_NOT_IN_VIEW (data.pathViews)
        and no file is left. variablesInView = every path is in an image. View = Pou looks only at -PouFile.

        View = Watch (#340): the existing Watch window is photographed first (data.watchImagePath), but TcAuto cannot
        read or add its expressions (PLC.AddWatch takes only the editor selection, measured 2026-11-29 TcXaeShell
        4026.22; typing into it would be GUI automation), so that image never proves a value. The evidence images
        are the online views above, one per file in data.images[] (imagePath = the first): data.view = Pou,
        data.watchFallback = true, data.watchFallbackReason. When no path has a view the Watch window is not captured.

        data: imagePath, width, height, view (Pou: the evidence image is always a POU / GVL online view), requestedView,
        watchIndex, command (the DTE command that opened the view), images[] { file, paths, imagePath, width, height,
        command, capturedAt, settled, frames, settleMs, ignoredBlinks, lastChange, sha256, sameImageAs }, watchFallback, watchFallbackReason, watchImagePath, watchCommand, watchError, pathViews[],
        pathsWithoutView[], visibleImplementationLines, plcProjectPath, loggedIn (true), values[] { path, value, type,
        readAt (ISO 8601) } (same conversion as Read-TcVariable: IEC literal for TIME/DATE, enum name in name),
        valuesReadAfterShot (true: read after the image was saved, so a fast-changing variable can differ from the
        picture), valuesUnchangedAcrossShot, imagesSettled, watchImage { settled, sha256, capturedAt, sameImageAs },
        watchImageNote, variablesInView, monitoringStringLength { known, effectiveLength, adjusted, value, reason }, viewNote,
        window, foregroundTouched (always false).
    .PARAMETER Path
        Variable path(s) to show, e.g. "MAIN.fbCylinder.eState". Every path must be readable (ADS) before anything is opened.
    .PARAMETER View
        Watch (default) or Pou. Pou captures the file -PouFile when it shows a value (see above). Watch photographs
        Watch 1..4 (-WatchIndex) and then the online views of the POU / GVL that show the values (#340, see above).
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
            # #340 (PR #355 Verify r8; the same since #333): no ADS connection is not a missing symbol
            if (@($failed | Where-Object { $_.code -ne 'NOT_CONNECTED' }).Count -eq 0) {
                return New-TcResult -Success $false -ErrorCode 'NOT_CONNECTED' -Hint (Get-TcErrorHint -Code 'NOT_CONNECTED') `
                    -ErrorMessage "No screenshot: no ADS connection to read the $($Path.Count) variable(s) ($list); nothing was opened." `
                    -Data ([PSCustomObject]@{ failed = $failed })
            }
            return New-TcResult -Success $false -ErrorCode 'SYMBOL_NOT_FOUND' -Hint (Get-TcErrorHint -Code 'SYMBOL_NOT_FOUND') `
                -ErrorMessage "No screenshot: $($failed.Count) of $($Path.Count) variables could not be read: $list." `
                -Data ([PSCustomObject]@{ failed = $failed })
        }

        # 6.-7. open the view(s) and capture them without touching the foreground; #340: one main window for every image
        $window = Resolve-TcIdeCaptureWindow
        if ([long]$window.hwnd -le 0) {
            return New-TcResult -Success $false -ErrorCode 'SCREENSHOT_FAILED' -Hint (Get-TcErrorHint -Code 'SCREENSHOT_FAILED') `
                -ErrorMessage "No usable IDE main window to capture ($($window.reason)); nothing was opened." `
                -Data ([PSCustomObject]@{ reason = $window.reason; window = $window })
        }
        # #340: which file's online view shows the value of each path, and on which line (Resolve-TcOnlineEvidence)
        $scalar = @{}
        foreach ($e in $preEntries) {
            if ($null -eq $e) { continue }
            $v = $e.value
            $scalar[[string]$e.path] = ($null -eq $v -or $v -is [string] -or $v -is [System.ValueType])
        }
        $visibleLines = Get-TcVisibleImplementationLines -WindowHeight ([int]$window.height)
        # #340: a value on the right of => is in the picture only when the editor shows it whole: TcAuto knows the
        # MonitoringStringLength of this IDE (it raised it when it launched the IDE, Connect-TcIde) and the value is not longer
        $monitoring = Get-TcMonitoringEffectiveLength
        $outputText = @{}; $quotedText = @{}
        foreach ($e in $preEntries) {
            if ($null -eq $e) { continue }
            $outputText[[string]$e.path] = ConvertTo-TcInlineValueText -Entry $e
            if ($e.value -is [string] -and [string]$e.type -match '^\s*W?STRING') { $quotedText[[string]$e.path] = $true }
        }
        # #340: the declaration table counts only short values, inline values only when whole and inside the window
        $pathViews = @(Resolve-TcOnlineEvidence -PlcProjectFile $plcEntry.projectFile -Path $Path -Scalar $scalar -VisibleLines $visibleLines `
                -PouFile $(if ($View -eq 'Pou') { $PouFile } else { $null }) -OutputText $outputText -QuotedText $quotedText `
                -MonitoringLength $(if ($monitoring.known) { [int]$monitoring.effectiveLength } else { 0 }) -MonitoringReason ([string]$monitoring.reason) `
                -WindowWidth ([int]$window.width))
        $pathsWithoutView = @($pathViews | Where-Object { -not $_.inView } | ForEach-Object { $_.path })
        $captures = @()
        $watchImage = $null
        $imageInfo = {
            # #340: when the frame was taken, whether it had stopped changing, and an earlier capture of this module
            # session with the same pixels (the IDE showed exactly the same screen then: a static screen, not a reused file)
            param($Img, [string]$File)
            $hash = if ($null -ne $Img.PSObject.Properties['sha256']) { [string]$Img.sha256 } else { $null }
            $same = $null
            if (-not [string]::IsNullOrEmpty($hash)) {
                $prev = @($script:TcOnlineCaptureLog | Where-Object { $_.sha256 -eq $hash }) | Select-Object -Last 1
                if ($null -ne $prev) { $same = [PSCustomObject]@{ imagePath = $prev.imagePath; capturedAt = $prev.capturedAt } }
                $script:TcOnlineCaptureLog = @(@($script:TcOnlineCaptureLog) + [PSCustomObject]@{ sha256 = $hash; imagePath = $File; capturedAt = $Img.capturedAt } | Select-Object -Last 100)
            }
            [PSCustomObject]@{
                capturedAt = $(if ($null -ne $Img.PSObject.Properties['capturedAt']) { $Img.capturedAt } else { $null })
                settled = $(if ($null -ne $Img.PSObject.Properties['settled']) { [bool]$Img.settled } else { $null })
                frames = $(if ($null -ne $Img.PSObject.Properties['frames']) { $Img.frames } else { $null })
                settleMs = $(if ($null -ne $Img.PSObject.Properties['settleMs']) { $Img.settleMs } else { $null })
                ignoredBlinks = $(if ($null -ne $Img.PSObject.Properties['ignoredBlinks']) { $Img.ignoredBlinks } else { $null })
                lastChange = $(if ($null -ne $Img.PSObject.Properties['lastChange']) { $Img.lastChange } else { $null })
                sha256 = $hash; sameImageAs = $same
            }
        }
        $watchFallback = $false; $watchFallbackReason = $null; $watchImagePath = $null; $watchCommand = $null; $watchError = $null
        $sideOut = {
            # a second image next to OutPath: <name>-<suffix>.png, never an existing file
            param([string]$Suffix)
            $base = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($OutPath), [System.IO.Path]::GetFileNameWithoutExtension($OutPath))
            $c = "$base-$Suffix.png"
            if (Test-Path -LiteralPath $c) { $c = "$base-$Suffix-$([guid]::NewGuid().ToString('N').Substring(0, 8)).png" }
            $c
        }
        $noView = {
            # no picture shows a value: nothing is left on disk (#340)
            param([string]$Why, $ViewFailures, [string]$Code = 'ONLINE_VIEW_FAILED')
            foreach ($c in $captures) { Remove-Item -LiteralPath $c.imagePath -Force -ErrorAction SilentlyContinue }
            if ($null -ne $watchImagePath) { Remove-Item -LiteralPath $watchImagePath -Force -ErrorAction SilentlyContinue }
            New-TcResult -Success $false -ErrorCode $Code -Hint (Get-TcErrorHint -Code $Code) `
                -ErrorMessage "No evidence image: $Why" `
                -Data ([PSCustomObject]@{ view = $View; watchIndex = $(if ($View -eq 'Watch') { $WatchIndex } else { $null }); watchFallback = $watchFallback; watchFallbackReason = $watchFallbackReason
                    pathViews = @($pathViews); pathsWithoutView = @($pathsWithoutView); visibleImplementationLines = $visibleLines; viewFailures = @($ViewFailures); watchError = $watchError; plcProjectFile = $plcEntry.projectFile })
        }
        if ($View -eq 'Watch') {
            # #340: the existing Watch window is photographed first (data.watchImagePath), but TcAuto cannot read or add
            # its expressions (PLC.AddWatch takes only the editor selection; DTE has no Watch API; typing into it is GUI
            # automation, not done), so it never proves the values. The evidence is the online view of the POU / GVL
            # that shows each value (data.pathViews), like View=Pou.
            $watchFallback = $true
            $watchFallbackReason = 'the Watch window contents cannot be read or set through DTE (PLC.AddWatch takes only the editor selection), so the online views of the POU / GVL that show the values were captured instead'
        }
        $shown = @($pathViews | Where-Object { $_.inView })
        if ($shown.Count -eq 0) {
            return (& $noView "none of the $($Path.Count) path(s) shows its value in a POU / GVL online view: $(($pathViews | ForEach-Object { "$($_.path) ($($_.reason))" }) -join '; ')." @() 'VALUE_NOT_IN_VIEW')
        }
        if ($View -eq 'Watch') {
            $wOut = & $sideOut "watch$WatchIndex"
            $s = Save-TcOnlineViewImage -View Watch -WatchIndex $WatchIndex -OutPath $wOut -Window $window
            if ($s.ok) { $watchImagePath = $wOut; $watchCommand = $s.command; $watchImage = & $imageInfo $s.img $wOut } else { $watchError = $s.failure.error }
        }
        # one image per file, in the order of the paths
        $files = @(); foreach ($pv in $shown) { if ($files -notcontains $pv.file) { $files += $pv.file } }
        $viewFailures = @()
        foreach ($f in $files) {
            $fp = @($shown | Where-Object { $_.file -eq $f } | ForEach-Object { $_.path })
            $out = if ($captures.Count -eq 0) { $OutPath } else { & $sideOut ([string]($captures.Count + 1)) }
            $s = Save-TcOnlineViewImage -View Pou -PouFile $f -OutPath $out -Window $window
            if ($s.ok) {
                $i = & $imageInfo $s.img $out
                $captures += [PSCustomObject][ordered]@{ file = $f; paths = $fp; imagePath = $out; width = $s.img.width; height = $s.img.height; command = $s.command
                    capturedAt = $i.capturedAt; settled = $i.settled; frames = $i.frames; settleMs = $i.settleMs; ignoredBlinks = $i.ignoredBlinks; lastChange = $i.lastChange; sha256 = $i.sha256; sameImageAs = $i.sameImageAs }
            }
            else {
                $viewFailures += [PSCustomObject]@{ file = $f; paths = $fp; code = $s.failure.error.code; error = $s.failure.error.message }
                foreach ($pv in $pathViews) { if ($fp -contains $pv.path) { $pv.inView = $false; $pv.reason = "capture-failed: $($s.failure.error.code)" } }
                $pathsWithoutView += $fp
            }
        }
        if ($captures.Count -eq 0) {
            if ($View -eq 'Pou' -and $viewFailures.Count -eq 1) { return $s.failure }
            return (& $noView "no online view of $($files.Count) POU / GVL file(s) could be captured: $(($viewFailures | ForEach-Object { "$([System.IO.Path]::GetFileName($_.file)) ($($_.code))" }) -join ', ')." $viewFailures)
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
        $preByPath = @{}; foreach ($e in $preEntries) { if ($null -ne $e) { $preByPath[[string]$e.path] = $e.value } }
        $values = @($postEntries | ForEach-Object {
                $p = [string]$_.path
                $o = [ordered]@{ path = $p; value = $_.value; type = $_.type; readAt = $readAt }
                if ($null -ne $_.PSObject.Properties['name']) { $o['name'] = $_.name }
                if ($scalar.ContainsKey($p) -and -not $scalar[$p]) {
                    # #340: a structure / array comes back as its raw bytes (Read-TcVariable); a 2.6 MB struct made the
                    # result too large for the MCP stdio transport (PR #355 Verify, stdout overflow). It is never in a picture.
                    $o['value'] = $null; $o['valueOmitted'] = 'not-a-scalar'
                    if ($null -ne $_.PSObject.Properties['size']) { $o['size'] = $_.size }
                }
                else {
                    # #340: the same value before and after the shot = the picture (taken in between) shows the current value
                    $same = $preByPath.ContainsKey($p) -and ((ConvertTo-Json -InputObject $preByPath[$p] -Compress -Depth 3) -eq (ConvertTo-Json -InputObject $_.value -Compress -Depth 3))
                    $o['unchangedAcrossShot'] = $same
                }
                [PSCustomObject]$o
            })
        # #340: a value on the right of => counts only when it is the same before and after the shot and still not longer than
        # MonitoringStringLength (the picture taken in between then shows exactly the value read)
        $postByPath = @{}; foreach ($e in $postEntries) { if ($null -ne $e) { $postByPath[[string]$e.path] = $e } }
        # #340 PR #355 Verify r8: also a declaration-table / := value must still be short enough after the shot
        $lineLimit = if ($monitoring.known) { [int]$monitoring.effectiveLength } else { [int]$script:TcMonitoringStringLengthEditorDefault }
        foreach ($pv in $pathViews) {
            if (-not $pv.inView) { continue }
            $postText = if ($postByPath.ContainsKey($pv.path)) { ConvertTo-TcInlineValueText -Entry $postByPath[$pv.path] } else { $null }
            if ($pv.kind -in 'pou-declaration', 'gvl-top-level') {
                if ($null -eq $postText) { continue }
                $postShown = if ($postByPath[$pv.path].value -is [string] -and [string]$postByPath[$pv.path].type -match '^\s*W?STRING') { "'$postText'" } else { [string]$postText }
                $postMax = if ($postShown.StartsWith("'")) { $script:TcDeclarationStringMaxChars } else { $script:TcDeclarationNumberMaxChars }
                if ($postShown.Length -gt $postMax) {
                    $pv.inView = $false; $pv.reason = "declaration-value-cut: the value read after the shot is shown as $($postShown.Length) characters, the $($pv.kind) Value column of $([System.IO.Path]::GetFileName($pv.file)) shows $postMax"
                    if ($pathsWithoutView -notcontains $pv.path) { $pathsWithoutView += $pv.path }
                }
                continue
            }
            if ($pv.kind -eq 'pou-line') {
                if ($null -ne $postText -and ([string]$postText).Length -gt $lineLimit) {
                    $pv.inView = $false; $pv.reason = "line-value-cut: the value read after the shot has $(([string]$postText).Length) characters, the editor shows the first $lineLimit (MonitoringStringLength)"
                    if ($pathsWithoutView -notcontains $pv.path) { $pathsWithoutView += $pv.path }
                }
                continue
            }
            if ($pv.kind -ne 'pou-output-line') { continue }
            $vo = @($values | Where-Object { $_.path -eq $pv.path }) | Select-Object -First 1
            $why = $null
            if ($null -eq $vo -or -not $vo.unchangedAcrossShot) { $why = "output-changed-across-shot: the value read before and after the shot differs, so the inline value on the right of => in $([System.IO.Path]::GetFileName($pv.file)) line $($pv.line) cannot be matched to it" }
            elseif ($null -eq $postText -or ([string]$postText).Length -gt [int]$monitoring.effectiveLength) { $why = "output-truncated: the value read after the shot has $(([string]$postText).Length) characters, the editor shows the first $($monitoring.effectiveLength) (MonitoringStringLength)" }
            if ($null -ne $why) { $pv.inView = $false; $pv.reason = $why; if ($pathsWithoutView -notcontains $pv.path) { $pathsWithoutView += $pv.path } }
        }
        if (@($pathViews | Where-Object { $_.inView }).Count -eq 0) {
            return (& $noView "after the shot none of the $($Path.Count) path(s) shows its value: $(($pathViews | ForEach-Object { "$($_.path) ($($_.reason))" }) -join '; ')." @() 'VALUE_NOT_IN_VIEW')
        }
        $unchanged = -not (@($values | Where-Object { $null -ne $_.PSObject.Properties['unchangedAcrossShot'] -and -not $_.unchangedAcrossShot }).Count -gt 0)
        $settledAll = -not (@($captures | Where-Object { $_.settled -eq $false }).Count -gt 0)
        $first = $captures[0]
        New-TcResult -Success $true -Data ([PSCustomObject][ordered]@{
                imagePath                  = $first.imagePath
                width                      = $first.width
                height                     = $first.height
                view                       = 'Pou'
                requestedView              = $View
                watchIndex                 = $(if ($View -eq 'Watch') { $WatchIndex } else { $null })
                command                    = $first.command
                images                     = @($captures)
                watchFallback              = $watchFallback
                watchFallbackReason        = $watchFallbackReason
                watchImagePath             = $watchImagePath
                watchCommand               = $watchCommand
                watchError                 = $watchError
                watchImage                 = $watchImage
                watchImageNote             = $(if ($null -ne $watchImagePath) { 'Taken before this call opened any POU / GVL view: the editor area shows the document that was in front before the call (e.g. the file of the previous call), and the Watch window only expressions someone added by hand. Not evidence of the values.' } else { $null })
                pathViews                  = @($pathViews)
                pathsWithoutView           = @($pathsWithoutView)
                visibleImplementationLines = $visibleLines
                plcProjectPath             = $plcEntry.projectPath
                loggedIn                   = $true
                values                     = $values
                valuesReadAfterShot        = $true
                valuesUnchangedAcrossShot  = $unchanged
                imagesSettled              = $settledAll
                variablesInView            = ($pathsWithoutView.Count -eq 0)
                monitoringStringLength     = $monitoring
                viewNote                   = "variablesInView is true when every path is in an image (data.pathViews): a first-level GVL / POU variable in its declaration table, anything deeper only on a POU implementation line that writes it with := (on the right of => only when MonitoringStringLength is known and the value is not longer) within lines 1..$visibleLines of a freshly opened editor (window height $($window.height) px; a file that was already open and scrolled can show other lines)."
                window                     = $window
                foregroundTouched          = $false
            })
    }
    catch {
        New-TcAdsErrorResult -ErrorRecord $_ -DefaultCode 'SCREENSHOT_FAILED' -MessagePrefix 'Online screenshot failed'
    }
}
