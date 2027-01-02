# TcAuto MCP

> **TL;DR(繁中)**:把 `TwinCATAutomation` PowerShell 模組 <!-- generated:cmdlet-count -->88<!-- /generated --> 個 cmdlet 中的 <!-- generated:mcp-tool-count -->85<!-- /generated --> 個(`NewProject` 暫時下架,#70;`Get-TcIdeModalDialog` 由複合 tool `GetIdeModalDialog` 提供,#86;`Start-TcLifecycle` 由複合 tool `RunLifecycle` 提供,#27)加 <!-- generated:composite-count -->6<!-- /generated --> 個複合 tool,透過 MCP(stdio)暴露給 Claude Desktop、Claude Code 或任何 MCP client。Server 只開一個常駐的 Windows PowerShell 5.1(STA)子程序,IDE COM 參考與 ADS 連線在呼叫之間都保留,所以 `ConnectIde` → `BuildProject` → `EnableConfig` → `ReadVariable` 可以當成一連串獨立的 tool call 來用。安裝:`cd mcp-server && npm install`;設定見下方 Configure;錯誤碼表沿用 [docs/troubleshooting.md](../docs/troubleshooting.md);已知限制與真機驗證範圍見 [docs/known-limitations.md](../docs/known-limitations.md)。

Exposes the `TwinCATAutomation` module (<!-- generated:mcp-tool-count -->85<!-- /generated --> of its <!-- generated:cmdlet-count -->88<!-- /generated --> cmdlets: `New-TcProject` / `NewProject` is temporarily not offered, #70; `Get-TcIdeModalDialog` is the `GetIdeModalDialog` composite tool, #86; `Start-TcLifecycle` is the `RunLifecycle` composite tool, #27) plus <!-- generated:composite-count -->6<!-- /generated --> composite tools over the Model Context Protocol (stdio transport). One long-lived Windows PowerShell 5.1 (STA) child process holds the module's COM (DTE, `ITcSysManager`) and ADS state, so tool calls are stateful across the whole session: connect once, then build, activate and read variables as separate calls.

## Requirements

| Requirement | Notes |
|---|---|
| Windows 10/11 | COM Automation Interface and `TwinCAT.Ads.dll` are Windows-only |
| Node.js >= 22 | Developer install only (a customer PC uses the `node.exe` of the release zip). `node --version`. The version CI runs `npm test` on (22 and 24); Node 18 and 20 are end-of-life (https://nodejs.org/en/about/previous-releases), and `npm test` needs >= 21 for the glob in `node --test` |
| Windows PowerShell 5.1 | `powershell.exe`, **not** `pwsh`. Default path `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`; override with `TWINCAT_MCP_POWERSHELL` |
| TwinCAT 3.1 XAE | Verified on 4026 (32-bit XAE Shell, 64-bit XAE Shell, VS2022 integration); 4024 projects open in a 4026 XAE |
| Module path | `src/TwinCATAutomation/TwinCATAutomation.psm1`; resolved relative to the server by default, override with `TWINCAT_MODULE_PATH` |

## Install

```powershell
cd mcp-server
npm install
npm test          # unit tests against a mock bridge, no TwinCAT needed
```

## Configure

Register the **launcher**, never `index.js` of a checkout (a project `.mcp.json` or `node mcp-server/index.js` is not a supported setup: the client would run whatever branch the checkout has, `ReloadRuntime` cannot switch it, and a project-scope entry conflicts with the user-scope one). The launcher (`launcher/tcauto-launcher.mjs`, node built-ins only) runs `runtime\<version>\mcp-server\index.js` as a child, forwards JSON-RPC both ways and adds the tool `ReloadRuntime`, which switches to the version `runtime\current.json` names after the next install without a client reconnect (#162). Install root: `%LOCALAPPDATA%\TwinCATAutomation`, or `TCAUTO_RUNTIME_ROOT`.

- **Customer PC (no Node.js, no git):** the release zip's `Install-TcAuto.ps1` installs a pinned `node.exe`, the launcher and the runtime and registers `tcauto` in Claude Code (user scope), Claude Desktop (standard and MSIX) and Codex (#20, #165). No Release is published yet; build the zip with `scripts\Build-TcAutoRelease.ps1`.
- **Developer:** `powershell -NoProfile -File scripts\Install-TcAutoRuntime.ps1` in the checkout, then register `node <install root>\launcher\tcauto-launcher.mjs` once, e.g. `claude mcp add --scope user tcauto -- node "$env:LOCALAPPDATA\TwinCATAutomation\launcher\tcauto-launcher.mjs"`. Later: rerun the script, call `ReloadRuntime`.

Step by step, the config file locations per client (Claude Desktop MSIX: `%LOCALAPPDATA%\Claude-Data\claude_<publisherId>\`, not `%APPDATA%\Claude\`), upgrade, uninstall and log locations: [docs/setup-mcp.md](../docs/setup-mcp.md); rules and error codes: `docs/troubleshooting.md` "ReloadRuntime" and "安裝器錯誤碼". Any other MCP client: command `node`, argument `<install root>\launcher\tcauto-launcher.mjs`, optional `env` from the table below. The server speaks MCP over stdin/stdout and logs only to stderr.

## Environment variables

All variables are read in `lib/config.js`.

| Variable | Default | Purpose |
|---|---|---|
| `TWINCAT_MODULE_PATH` | `<repo>/src/TwinCATAutomation/TwinCATAutomation.psm1` | Module imported by the PowerShell bridge |
| `TWINCAT_MCP_POWERSHELL` | `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` | PowerShell 5.1 executable to spawn |
| `TWINCAT_MCP_VERBOSE` | unset | `1` forwards `Write-Verbose` output as `debug` log notifications and echoes bridge stderr to the server's stderr |
| `TCAUTO_OWNER_ID` | set by the server | not read from the server's own environment: the server creates one GUID at start and passes it to every PowerShell bridge it spawns (first start, restart, ReloadModule), so the module takes over only the IDEs its own earlier bridges launched (#152, `docs/troubleshooting.md` "啟動紀錄持久化(#73 / #149)"). A server restart (client reconnect, crash) makes a new id: earlier IDEs then count as another session's. Started by the launcher (#162), the server uses the launcher's id instead (one per launcher process, kept across `ReloadRuntime`). **Never set it yourself** (user / system environment, a manual PowerShell): that lets different sessions claim each other's IDEs - a forbidden workaround, like editing `launched-ides.json` by hand |
| `TCAUTO_LAUNCHER_OWNER_ID` / `TCAUTO_LAUNCHER_PID` | set by the launcher | #162: the launcher's owner id and pid, passed to the runtime it starts. Used only when `TCAUTO_LAUNCHER_PID` is the server's parent pid (else ignored, the server makes its own id); removed from the server's environment before the bridge starts. Same rule as `TCAUTO_OWNER_ID`: never set them yourself |
| `TCAUTO_RUNTIME_ROOT` | `%LOCALAPPDATA%\TwinCATAutomation` (install script) / parent of the launcher folder (launcher) | #162: install root holding `runtime\` and `launcher\` for `scripts\Install-TcAutoRuntime.ps1` and the launcher (tests use their own folder) |
| `TWINCAT_MCP_EAGER` | unset | `1` starts the PowerShell bridge at server start instead of on the first tool call |
| `TWINCAT_MCP_TOOLS_JSON` | `<mcp-server>/tools.json` | Alternate tool catalog |
| `TCAUTO_TRACE_FILE` | unset (off) | Absolute path: after every tool call the server appends one JSON line (tool, args, success, errorCode, ...; `blockedBy`: `consent:<kind>` on a call the consent gate refused, else null) for AI behaviour evals and debugging; see `docs/setup-mcp.md` "Tool-call trace" |
| `TWINCAT_MCP_PROGRESS_INTERVAL_MS` | `10000` | How often `notifications/progress` is sent during a tool call when the client supplied a `progressToken` (see [Client request timeout](#client-request-timeout)) |
| `TWINCAT_MCP_MODAL_PROBE` | on | `0` / `false` / `off` / `no` disables the modal-dialog probe that watches the IDE during `BuildProject`, `EnableConfig`, `PlcLogin`, `SendPlcProgram`, `RunTestCycle`, `OpenProject`, `ConnectIde` and returns `IDE_MODAL_DIALOG` instead of waiting for `BRIDGE_TIMEOUT` |
| `TWINCAT_MCP_MODAL_PROBE_INTERVAL_SEC` | `5` | Probe scan interval in seconds (1..60); the first scan happens after one interval and a dialog is reported after `TWINCAT_MCP_PROBE_CONFIRM_SCANS` consecutive scans with the same title |
| `TWINCAT_MCP_PROBE_CONFIRM_SCANS` | `2` | Consecutive scans (1..10) that must see the same kill-worthy dialog before the probe reports it |
| `TWINCAT_MCP_PROBE_SCAN_TIMEOUT_SEC` | `4` | Seconds (1..30) after which one probe scan is abandoned (UIA stuck on a busy XAE UI thread); an abandoned scan only delays detection by one interval |
| `TWINCAT_MCP_PROBE_SCAN_SCRIPT` | `<dir of TWINCAT_MODULE_PATH>/Private/Find-TcIdeModalDialog.ps1` | File the probe dot-sources for `$script:TcUiaDialogScan` (the module's UIA dialog scan, single source of truth); the probe exits with an error if it is missing |

Testing only (replace the `powershell.exe` spawn with any command, e.g. the mock bridge in `test/fixtures/`):

| Variable | Purpose |
|---|---|
| `TWINCAT_MCP_BRIDGE_COMMAND` | Executable to spawn instead of `powershell.exe` |
| `TWINCAT_MCP_BRIDGE_ARGS` | JSON array of arguments for that executable |
| `TWINCAT_MCP_PROBE_COMMAND` | Executable to spawn instead of `powershell.exe bridge/modal-probe.ps1` (e.g. `test/fixtures/mock-modal-probe.js`) |
| `TWINCAT_MCP_PROBE_ARGS` | JSON array of arguments for that executable; the probe argument tail `-ProcessId N -IntervalSec S -ConfirmScans C -ScanScript F [-MainHwnd H] [-MaxLifetimeSec L] [-ScanTimeoutSec T]` is appended |
| `TWINCAT_MCP_SKIP_PID_CHECK` | `1` skips the `tasklist` check that `data.lastIde.ideProcessId` is still a live `TcXaeShell.exe` / `devenv.exe` before it is named in a `BRIDGE_TIMEOUT` / `BRIDGE_DIED` hint (mock IDE pids) |

Flags accept `1`, `true`, `yes`, `on` (case-insensitive).

## Tools (82)

Tool names equal the CLI action names (`ConnectIde` = `Connect-TcIde`). Parameters are the cmdlet parameters, passed as JSON (`switch` → boolean, `string[]` → array, `hashtable` → object; object keys must be non-empty and must not differ only in case, since PowerShell 5.1 cannot convert such JSON). `Timeout` is the per-call limit after which the bridge is killed; for tools with `TimeoutSec` / `TimeoutMs` / `DurationMs` parameters it grows to at least that value plus 30 s, capped at 2 h (schema `minimum` / `maximum` are enforced first).

### Composite tools

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `RunLifecycle` | composite | — | 7200 s cap; each step keeps its own catalog timeout | `ConnectIde` → `SetTarget` (only with `TargetAmsNetId` and/or `Platform`; without a saved target in the .tsproj, `EnableConfig` otherwise activates on the IDE default local runtime; `Platform` alone reuses the AmsNetId `ConnectIde` reported, `AMS_NETID_REQUIRED` if it reported none; `TargetAmsNetId` without `Platform` calls `SetTarget` with `NoPlatformSwitch=true`; `Platform` is optional: `EnableConfig` compares the solution platform with the platform the target reports through TARGETINFO and switches + rebuilds, but a target that answers ADS 0x702 (the UmRT of TwinCAT 3.1.4026.21-22) reports none, so pass `Platform` = the target platform there, e.g. `"TwinCAT OS (x64)"` for a UmRT / Usermode Runtime, else `EnableConfig` fails with `ACTIVATE_FAILED`; `Platform` goes to `SetTarget`, before `BuildProject`, and to `EnableConfig`, which then finds the platforms equal and adds no "-Platform was not given" warning) → `BuildProject` (unless `SkipBuild`; `ExpectedProject`, `BuildTimeoutSec` 5..7200 optional) → `EnableConfig` (`Force`; `NoLogin`, `TimeoutSec` 10..3600, `PlcProjectPath` optional) → `ConnectAds` (`AdsPort`, else the port of EnableConfig `data.plcs` when they have exactly one distinct port, else 851; with `PlcProjectPath`, an `AdsPort` that is not one of the selected PLC ports: `PLC_PORT_MISMATCH`) → `GetPlcState` (must be Run unless `NoLogin`, else `RUNTIME_STATE_MISMATCH`); stops at the first failing step with that step's error, `data.steps[]` ({name, success, code, durationMs, result}) / `data.failedStep` tell where; `data.plcProjects`, `adsPort`, `loggedIn`, `plcState`, `lifecycleBlock`. PowerShell equivalent: `Start-TcLifecycle` (#27). **Destructive** (`annotations.destructiveHint`): restarts TwinCAT, downloads and starts the PLC program; confirm with the user first |
| `QuickRead` | composite | `Path` | 120 s | `ReadVariable`; on `NOT_CONNECTED` runs `ConnectAds` (auto-detected AmsNetId) and reads again; `connectedOnDemand` at the top level (also `data.connectedOnDemand` for one path; with several paths `data` stays the array of entries, and `partial` / `failedPaths` of `ReadVariable` stay at the top level: any failed path is `success: false`, `PARTIAL_READ_FAILED`, #60). Read-only |
| `GetStatus` | composite | — | 120 s | Bridge state (IDE/ADS connected, AmsNetId; `data.bridge.modulePath` / `moduleCommit` (40-character git sha read from the `.git` files when the module was loaded; from `tcauto-source.json` in an installed runtime; else `null`) / `moduleDirty` / `moduleSource` / `loadedAt`, #41; `data.bridge.runtime` = where the server runs from: `source` installed / git-checkout, `version`, `commit`, `branch`, `dirty`, `installedAt`, `runtimeRoot`, `launcherPid`, `ownerIdFrom`, #162) + `GetIdeInfo` + `GetSystemState` + `GetPlcState`; `NOT_CONNECTED` before `ConnectIde`. Read-only |
| `ReloadModule` | composite (bridge op `retire`, no cmdlet) | — | 210 s | #41: retire the PowerShell bridge and import the module again in a new one, from `ModulePath` (optional; only `src\TwinCATAutomation\TwinCATAutomation.psm1` of the main checkout the server started from or of one of its git worktrees, else `RELOAD_PATH_NOT_ALLOWED`) or from the path loaded now. Refused with `RELOAD_LIFECYCLE_BLOCKED` while the module holds a lifecycle block in memory (#68). In-memory BUILD_REQUIRED entries are written to `build-required.json` first; `RELOAD_BUILD_REQUIRED` when that is not possible. IDE / ADS are released first (`DisconnectIde` without `Quit`): `ConnectIde` again afterwards. `data.previous` / `data.current` = `{modulePath, moduleCommit, moduleDirty, moduleSource, loadedAt}` (git checkout: `moduleCommit` is HEAD only, uncommitted changes are not reflected, `moduleDirty` is `null`; installed runtime: both from its `tcauto-source.json`); an import failure returns `RELOAD_FAILED` and loads the previous path again (`data.restored`). Only the module reloads: `index.js`, `bridge.ps1` and the tool list stay those of the running server. In an installed runtime (#162) only the loaded module can be reloaded; switch versions with `ReloadRuntime` |
| `ReloadRuntime` | launcher (`launcher/tcauto-launcher.mjs`, only when the server was started by it; not counted above) | — | none (bounded by the retire 150 s + start 60 s) | #162: switch to the runtime version `runtime\current.json` names (install it first with `scripts\Install-TcAutoRuntime.ps1`): the running runtime retires its bridge like `ReloadModule` (`RELOAD_LIFECYCLE_BLOCKED` / `RELOAD_BUILD_REQUIRED`: nothing changes), then the new runtime starts, the client's `initialize` is replayed and `notifications/tools/list_changed` is sent. `RUNTIME_RELOAD_BUSY` while another tool call runs; calls during the reload get `RUNTIME_RELOADING`. `data.previous` / `data.current` = `{version, commit, dirty, branch, installedAt, runtimeDir}`; `ConnectIde` again afterwards |
| `GetIdeModalDialog` | composite (module-private `Find-TcIdeModalDialog`; the public cmdlet `Get-TcIdeModalDialog` returns the same `data.dialog`) | — | 90 s | Probe the XAE window for a blocking modal dialog; with `data.scanComplete` `true`, `data.dialog` is `null` (no dialog) or `{title, text, kind, reloadTarget, hwnd, buttons}`; a scan that did not finish within `TimeoutSec` is `success: false`, code `MODAL_SCAN_INCOMPLETE`, `data.scanComplete` `false`, `data.modalScan` (unknown, not "no dialog", #42) (`kind` `reload-prompt` = the "File has been changed outside the environment. Reload the new file?" prompt, `reloadTarget` `file`: a file open in an editor was changed on disk; or the XAE "The project file ... has been modified outside of TwinCAT XAE. Do you want to reload the project?" prompt, `reloadTarget` `project`: a `.plcproj` was rewritten on disk. For both call `ResetSolution` (it answers Yes to the project prompt and only reconnects; it dismisses the file prompt and reopens the solution). Else `unknown`, `reloadTarget` `null`. `buttons` = `[{id, name}]` of a Win32 message box, by control id: 1 OK, 2 Cancel, 6 Yes, 7 No; a VS2022 WPF message box (`Microsoft.VisualStudio.MessageBox`) has no control id, its full text is returned and each button carries `automationId` (`OKButton`, `YesButton`, `NoButton`, `CancelButton`)). Uses the IDE pid from `ConnectIde`; after a `BRIDGE_TIMEOUT` / `BRIDGE_DIED` it falls back to `data.lastIde.ideProcessId`, and `ProcessId` (integer ≥ 1) overrides both. Read-only |

Tools carry MCP `annotations` (`readOnlyHint`, `destructiveHint`, …) in `tools/list` when `tools.json` defines them; the composites above set their own.

### Connection

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `ConnectIde` | `Connect-TcIde` | — | 360 s (#249: worst case of a cold launch; an attach returns in seconds) | Attach to a running XAE / VS (ROT) that TcAuto launched or the user consented to with `ProcessId` (else `IDE_ATTACH_CONSENT_REQUIRED`: ask the user first, #281; also with `SolutionPath` when that .sln is already open in such an IDE - no second IDE is started, #281 C; `ProgId` is strict, #280), launch one if none; optional `SolutionPath`, `ProgId`, `NoLaunch`; returns `ideProcessId`, `amsNetId`, `selectedBy`, `ownedBySession` (true when this session launched the IDE: `DisconnectIde Kill=true` is allowed) |
| `DisconnectIde` | `Disconnect-TcIde` | — | 120 s | Release DTE/COM references; `Quit=true` also closes the IDE, only one this session launched (`data.ownedBySession`); any other IDE → `IDE_NOT_OWNED` before anything is closed, connection kept (#227). With `Quit=true` a modal dialog is checked first (→ `IDE_QUIT_FAILED` with `data.dialog`, `data.quit=false`, `data.disconnected=false`: nothing attempted and nothing released, the connection stays, so a reload-prompt can be cleared with `ResetSolution` and `DisconnectIde Quit=true` retried; otherwise `Kill=true` or `taskkill`); a failed `DTE.Quit` is `IDE_QUIT_FAILED` too (`success:false`, the IDE still runs, `data.ideProcessId`). After a failure the bridge keeps the IDE pid / `selectedBy`, so `Quit=true Kill=true` can follow directly without `ConnectIde`. `Kill=true` (only with `Quit=true`) kills the IDE process in those cases (`data.killed`; the pid must still be a `TcXaeShell` / `devenv` process with the start time `ConnectIde` saw, else it is treated as stale and not killed; a pid that already exited gives `alreadyExited: true`), but only an IDE this session launched (`data.ownedBySession: true`, which stays true after `ResetSolution`'s internal reconnect even though `selectedBy` then says `solution-match`); otherwise `IDE_NOT_OWNED` and nothing is killed. `Kill` without `Quit` → `INVALID_PARAMS` |
| `ResetSolution` | `Reset-TcSolution` | — | 180 s | XAE project prompt for a rewritten `.plcproj` ("The project file ... has been modified outside of TwinCAT XAE. Do you want to reload the project?", `GetIdeModalDialog` `reloadTarget: "project"`): answered **Yes** by control id (Win32 box) or UI Automation Invoke on `YesButton` (VS2022 WPF box), any UI language, XAE reloads the project, only `ConnectIde` runs again (`data.answeredYes: true`, `data.reopenedSolution: false`). Otherwise: dismiss the reload prompt if up, `Documents.CloseAll` (no save), `Solution.Close`, `Solution.Open` of the same `.sln` on the same IDE, `ConnectIde` again (20-25 s measured): XAE reloads every project file from disk. Use after `.TcPOU` / `.plcproj` files were changed on disk while open in an XAE editor (otherwise the modal "File has been changed outside the environment" blocks every call); a file not open in an editor is picked up within ~5 s without it. Optional `SolutionPath`, `TimeoutSec`; data has `dismissedReloadPrompt`, `reloadTarget` (`file` / `project` / null), `answeredYes`, `reopenedSolution`, `closedDocuments`, `sameIde`, `selectedBy`, `ownedBySession`, `openSec`, `connectSec`, `totalSec`; any other modal dialog returns `IDE_MODAL_DIALOG` |
| `GetIdeInfo` | `Get-TcIdeInfo` | — | 120 s | IDE version, edition, open solution; cheap connectivity check |
| `GetAutomationVersion` | `Get-TcAutomationVersion` | — | 120 s | Read-only, offline (#30): module version, source repo, commit, install time. Installed copy: from `tcauto-install-manifest.json` (`installed=true`); server started from the repo: `installed=false`, commit read from the `.git` files (no git process). `Verify=true` checks the installed files against the manifest SHA256 (`INSTALL_MANIFEST_MISMATCH` / `INSTALL_MANIFEST_NOT_FOUND` / `INSTALL_MANIFEST_INVALID`) |
| `ConnectAds` | `Connect-TcAds` | — | 120 s | Open ADS; `AmsNetId` auto-detected from the IDE target, `Port` default 851 |
| `DisconnectAds` | `Disconnect-TcAds` | — | 120 s | Close ADS and forget the endpoint (disables auto-reconnect) |

### Field report

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `ReportIssue` | `New-TcIssueReport` | `Title` | 120 s | #78: de-identified, pre-filled GitHub new-issue URL (`data.url`) + the same title / body as text (`data.body`, complete); `readOnlyHint`. Creates nothing, no GitHub / network call, no token, no IDE / ADS access, not refused by `LIFECYCLE_BLOCKED`. Masks user names in paths, machine names, URLs / hosts, AMS NetIds, IP / MAC, e-mail, object keys, project paths (-> file name; other folders masked), the open solution's name, secrets (`data.masks`); `ExtraMask` hides customer / site names; solution file name only with `IncludeSolutionName`; inputs are masked first and the masked text is cut at a word boundary afterwards; URL capped at `MaxUrlLength` (7000, `[truncated]`, `data.truncated`). Only the user opens and submits the URL |

### Project

`NewProject` (`New-TcProject`) is temporarily not offered over MCP (#70: `Solution.Create` closes the solution the IDE has open, and the cmdlet has not been verified through tcauto itself; measured 2026-11-05 on the 4024 32-bit XAE Shell and 4026.22 XAE in VS2022: create with a self-made client, Build with the registered tcauto, both succeed); create the project in XAE and use `ConnectIde SolutionPath=...`. See [docs/known-limitations.md](../docs/known-limitations.md).

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `OpenProject` | `Open-TcProject` | `Path` | 180 s | Open a `.sln` and wait until the TwinCAT project is loaded |
| `GetProjectTree` | `Get-TcProjectTree` | — | 120 s | Project tree as JSON incl. `<Plc> Project` POUs/DUTs/GVLs; `Depth` (1-10, default 4), `PlcOnly` (TIPC subtree only) |
| `AddPou` | `Add-TcPou` | `Name`, `Type` | 330 s | Add a Program / FunctionBlock / Function; `ModalScanTimeoutSec` (all Add* PLC object tools, default 60, #354) bounds the second dialog scan before the create and before the project save |
| `AddGvl` | `Add-TcGvl` | `Name` | 330 s | Add a Global Variable List; `Variables` is an array in declaration order `[{"name":"bStart","type":"BOOL"}]`, the order read back is verified (`MEMBER_ORDER_MISMATCH`, #47) |
| `AddDut` | `Add-TcDut` | `Name`, `DutType` | 330 s | Add a STRUCT / ENUM / ALIAS / UNION; `Fields` is an array in declaration order (Struct / Union `[{"name":"bStart","type":"BOOL"}]`, Enum `[{"name":"eIdle","value":0}]`), the order read back is verified (`MEMBER_ORDER_MISMATCH`, #47) |
| `AddLibrary` | `Add-TcLibrary` | `Name` | 120 s | Add a library reference |
| `AddInterface` | `Add-TcInterface` | `Name` | 330 s | Add an INTERFACE (`Extends` as one string); read back and saved like `AddPou` (not yet verified through the registered server, task 3.8) |
| `AddPouMember` | `Add-TcPouMember` | `ParentPath`, `Kind` | 330 s | Add a Method / Property / Action below a PROGRAM / FUNCTION_BLOCK / INTERFACE, or Get / Set below a property; `Access` checked by the module (`POU_MEMBER_INVALID`), same name `POU_MEMBER_EXISTS`, Get / Set of an interface property `POU_MEMBER_UNSUPPORTED`; `data.path` is the `PouPath` for `GetPouCode` / `WritePouCode` (not yet verified through the registered server, task 3.8) |
| `GetLibraries` | `Get-TcLibraries` | — | 120 s | Read-only: library references and placeholders (placeholder fields from `EffectiveResolution`; `frozen` read from the .plcproj on disk); `Repository=true` lists the installed libraries (ScanLibraries), `Filter` = name wildcard (not yet verified through the registered server, task 3.8) |
| `AddPlaceholder` | `Add-TcLibraryPlaceholder` | `Placeholder` | 120 s | Add a library placeholder (`LibraryName` / `Version` / `Distributor`; without `LibraryName` the device placeholder decides); existing -> success `alreadyPresent`; read back from References and the saved .plcproj (task 3.8 pending) |
| `RemoveReference` | `Remove-TcLibraryReference` | `Name` | 120 s | Destructive, `DryRun` default true: remove a library reference or placeholder (`#` optional; `Kind` = Library / Placeholder when both share the name, Library is refused then because it is not measured); backs up the .plcproj to `.tcauto-backup`, reads back References and the .plcproj; `LIBRARY_NOT_FOUND` (task 3.8 pending) |
| `InstallLibrary` | `Install-TcLibrary` | `LibraryPath` | 120 s | Destructive (machine-wide repository), `DryRun` default true: install a .library / .compiled-library (`Repository` default System, never overwrites); the file name `<name>_<version>` is only a dry-run hint (`alreadyInstalled` + warning), XAE decides on a real run (`LIBRARY_ALREADY_INSTALLED`); ScanLibraries readback (task 3.8 pending) |
| `UninstallLibrary` | `Uninstall-TcLibrary` | `LibraryName`, `Version`, `Distributor` | 120 s | Destructive (machine-wide repository), `DryRun` default true: uninstall one exact version (no wildcards); `LIBRARY_NOT_INSTALLED`; copies the repository version folder to `.tcauto-backup\<timestamp>\library-repo\<name>\<version>` first (`LIBRARY_BACKUP_FAILED` = not uninstalled); ScanLibraries readback (task 3.8 pending) |
| `FreezePlaceholder` | `Lock-TcLibraryPlaceholder` | — | 120 s | Destructive, `DryRun` default true: freeze `Placeholder` or `All=true` (exactly one) to the current version; backs up the .plcproj, verifies `<PlaceholderResolution>` in the saved .plcproj no longer says `*` (task 3.8 pending) |
| `AddPlcTask` | `Add-TcPlcTask` | `Name`, `CycleTimeUs` | 120 s | `DryRun` default true: create the TIRT task (SubType 1), set `TaskDef/CycleTime` = `CycleTimeUs*10` (100 ns units) and `Priority` (ConsumeXml), then the same-name PLC task (CreateChild 621, XAE links it to `TIRT^<Name>`). Reads back CycleTime / Priority / ItemType 621 / LinkedTask; a failed create step or a value that differs deletes what this call created (`data.rollback`, `data.rolledBack`; `TASK_CREATE_FAILED` / `TASK_VERIFY_FAILED`); then saves the project: a failed save keeps both tasks in XAE memory (`PROJECT_SAVE_FAILED`, `data.createdInMemory`); a readback that could not be done or threw (`data.unreadable`, e.g. a locked .tsproj) keeps both tasks too (`TASK_VERIFY_FAILED`, `rolledBack` false). Name taken -> `TASK_ALREADY_EXISTS`. `data.verifyHint`: after EnableConfig read `TwinCAT_SystemInfoVarList._TaskInfo[n].CycleCount` twice (n = PLC task index, not the TIRT order) |
| `LinkProgramToTask` | `Add-TcTaskProgram` | `ProgramName` | 120 s | `DryRun` default true: CreateChild 650 below `<Plc> Project^<PlcTask>` (default `PlcTask`). XAE accepts any name (measured 2026-10-31 4026 VS2022, self-built client), so the module checks: a PROGRAM (602) of exactly that name, else `TASK_PROGRAM_INVALID` (`data.reason` not-found / not-a-program / case-mismatch); already linked -> `TASK_PROGRAM_ALREADY_LINKED`; task missing -> `TASK_NOT_FOUND`. Backs up the .TcTTO, reads the child back |
| `UnlinkProgramFromTask` | `Remove-TcTaskProgram` | `ProgramName` | 120 s | Destructive, `DryRun` default true: remove a program call (exact name, else `TASK_PROGRAM_NOT_LINKED`) after a .TcTTO backup and an ExportChild .zip of the call; reads back that one call less is listed |
| `ExportPlcOpen` | `Export-TcPlcOpen` | `FilePath` | 120 s | Writes a file, project unchanged: `PlcOpenExport` on `<Plc> Project`. `Selection` = array, one object / folder per element, `.` between levels (`POUs.FB_A`), empty = whole project; `^` or a member alone -> `PLCOPEN_FAILED` (`data.reason`); existing file -> `PLCOPEN_FILE_EXISTS` unless `Overwrite=true` (old file kept as `.bak`, put back on failure). Readback: the file parses, `data.objects`, every selection is in it (`PLCOPEN_VERIFY_FAILED`) |
| `ImportPlcOpen` | `Import-TcPlcOpen` | `FilePath` | 120 s | Destructive, `DryRun` default true: parse the file, compare names with the project (`data.conflicts`) and preview `Option` (None: conflict -> `PLCOPEN_CONFLICT`, XAE not called; Skip: `willSkip`; Rename: `<name>_1`; Replace: the whole object is replaced, children the file lacks are deleted, `willReplace[].deletedChildren`). Real run: Replace is refused while the object index is incomplete (`index-incomplete`); it first exports the objects to a PLCopen XML backup (required, `PLCOPEN_BACKUP_FAILED` = nothing imported; `data.backup.restore` = the Import-TcPlcOpen Replace command that restores them; interface properties without Get / Set are not exported, so such an object also needs its disk file backup, `data.backup.diskOnly`), ExportChild .zip best effort (warning only); readback `renamed` / `skipped` / `replaced` / `added`; then the project is saved and the .plcproj read back (`PROJECT_SAVE_FAILED` / `PROJECT_SAVE_TIMEOUT`); records BUILD_REQUIRED (measured 2026-10-31 4026 VS2022, self-built client) |
| `SaveAsLibrary` | `Save-TcPlcLibrary` | `FilePath` | 120 s | Writes a file and also saves the .plcproj (unsaved XAE changes reach the disk, measured 2026-10-31 with 4026 VS2022 and 4024 XAE, registered tcauto; `data.projectSaved`): `SaveAsLibrary(path, false)` on `<Plc> Project`, `.library` / `.compiled-library`; not installed (use InstallLibrary), no encryption. Existing file -> `LIBRARY_SAVE_FILE_EXISTS` unless `Overwrite=true` (old file kept as `.bak`, put back on failure). Readback: file exists, not empty, written by this call (5-7 s measured 2026-10-31 4026 VS2022, self-built client) |
| `SaveArchive` | `Save-TcArchive` | `FilePath` | 120 s | Writes a file, project unchanged: `Kind` Solution (default, `.tnzip`, TcArchivePersist) or Configuration (`.tszip`, ITcSysManager9) of the state in XAE memory, not the disk files. A missing project came back S_OK with only an Error List row (measured), so the Error List is read before and after: a new error row -> `ARCHIVE_INCOMPLETE` (`data.errorItems`, file kept), unreadable -> `ARCHIVE_UNVERIFIED`. `data.entries` = ZIP entries (name, size; max 200, `entriesTruncated`). Save only, no load |
| `SetTarget` | `Set-TcTarget` | `AmsNetId` | 120 s | Set the target system AmsNetId (always first: `data.targetSet=true`, also in an error result) and make the solution platform follow the target: `Platform` (e.g. `"TwinCAT OS (x64)"` for a UmRT / Usermode Runtime or TwinCAT/BSD, `"TwinCAT RT (x64)"` for a Windows RT target) with `Configuration` (default `Release`) activates that solution platform (`data.platformCheck` = `parameter`); without it the platform the target reports through TARGETINFO (ADS port 200, IG 0x700) is activated (`target`), or `PLATFORM_UNKNOWN` when the target answers ADS 0x702 / is unreachable (`unknown`, `data.adsError`); `NoPlatformSwitch=true` only sets the NetId (`disabled`). data: `platform` / `platformChanged` / `targetPlatform` / `targetPlatformSource` and, after a switch, `configuration` / `previousPlatform` / `availablePlatforms` / `platformMap` / `platformMapReliable` / `platformMapReason` (`false` + the actual cause when a solution platform name is not readable (VS2022 `PlatformName` read back empty and the .sln not usable) or duplicated: those entries are keyed `<unknown #N>` / `<duplicate #N>`; unknown entries are left out of `availablePlatforms`, a duplicate's name is listed once; save the solution, then run `SetTarget` again: File > Save All in XAE, or `BuildProject` (measured 2026-11-04, VS2022 VisualStudio.DTE.17.0 + TwinCAT 4026, registered tcauto: the build wrote the .sln back and the next `SetTarget` was reliable again; not tested on XAE Shell)); `PLATFORM_NOT_FOUND` (lists the available solution platforms) / `PLATFORM_PROJECT_MISMATCH` (the .tsproj under that solution platform is built for another project platform; nothing switched, `data.platformMap`) / `PLATFORM_SET_FAILED` (`data.restored`). `SetTargetNetId` alone never changes the platform |

### Code

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `GetPouCode` | `Get-TcPouCode` | `PouName` | 120 s | Read declaration and implementation of a POU (`PouPath` optional, auto-detected; format `TIPC^<Plc>^<Plc> Project^POUs^<Pou>`; `POU_NOT_FOUND` if missing) |
| `WritePouCode` | `Write-TcPouCode` | `PouName` | 120 s | Write `Declaration` and/or `Implementation` into a POU (`PouPath` optional, auto-detected) |

### Build and deploy

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `BuildProject` | `Build-TcProject` | — | 910 s | Build and wait (`Build($false)` + `BuildState` polling, `TimeoutSec` default 600 -> `BUILD_TIMEOUT`; `data.buildSec`); on `BUILD_FAILED` read `data.codeErrors[]` (description/file/line from the Error List); `data.errors` counts code errors only (#23, breaking: no longer the Library Manager rows), unresolved libraries -> `LIBRARY_UNRESOLVED` unless `AllowUnresolvedLibrary` (#45; never `completeBuild=true`, so EnableConfig / PlcLogin keep refusing with `BUILD_REQUIRED`, #61), `data.codeVerified` / `CODE_NOT_VERIFIED` (never `codeVerified=true` when a PLC project was skipped by the configuration, #58); `data.solutionConfiguration` / `solutionPlatform` = solution platform as in `GetIdeInfo`, `data.projectPlatform` = .tsproj project platform |
| `CleanProject` | `Clear-TcProject` | — | 300 s | Clean the solution and wait (`Clean($false)` + `BuildState` polling, `TimeoutSec` default 300 -> `CLEAN_TIMEOUT`); `data.nullReads` counts `$null` answers for `Solution` / `SolutionBuild` before the clean (#18 once hit a null-valued expression there, cause not confirmed); `LastBuildInfo` 0 -> success, `data.cleanVerified=true`; unreadable -> `CLEAN_UNVERIFIED`; > 0 with only unresolved-library Error List rows -> `LIBRARY_UNRESOLVED` (`data.libraryErrorItems`; a later `BuildProject` success may be false, #45), with `AllowUnresolvedLibrary=true` success + `warningCode=LIBRARY_UNRESOLVED`, `cleanVerified=false`; any other error -> `CLEAN_FAILED` (`data.errorItems`) |
| `CheckAllObjects` | `Test-TcPlcProject` | — | 600 s | Read-only: `CheckAllObjects()` on `<Plc> Project` checks every object, also the unreferenced ones `BuildProject` skips (measured 2026-10-31 4026 VS2022, self-built client). `True` -> success, `errorItems=[]`; `False` -> `CHECK_FAILED`, `errorItems` in the BuildProject shape, rows with neither file nor code in `staleErrorItems`. `True` while the Error List cannot be read is not a pass: success with `passed=null`, `codeVerified=null`, `warningCode=CODE_NOT_VERIFIED` (#279); only `passed=true` is a pass; `checkReturned` is the raw return value, not the verdict. Before `passed=true` the project tree of that PLC is walked (limit 120 s, `treeScan`): an object with item type 0 (XAE could not load it, `unloadedObjects`) -> `PROJECT_LOAD_ERRORS`, `passed=false`, also when the Error List has no row about it (new: unit tested only, not yet run on an IDE); a walk that did not finish -> not verified as above. The same when XAE truncated its own list (`errorListTruncatedByIde`): `ResetSolution` does not clear that row (measured 2026-12-16), report it. Generates no code; never sets or clears BUILD_REQUIRED |
| `GenerateBootProject` | `New-TcBootProject` | — | 600 s | `GenerateBootProject($false)` on the PLC root `TIPC^<Plc>`: writes only the project's `_Boot\<solution platform>\Plc\Port_<port>.*` (target Boot folder unchanged; `bActivate=true` is not offered, use BuildProject + EnableConfig). **Saves the project files** (unsaved changes go to .plcproj / .tsproj, `data.warnings`). Compiles by itself; a compile error is E_FAIL without information, so the Error List is read: `BOOTPROJECT_FAILED` with `data.errorItems`. Readback: `Port_<port>.app` newer than before (`data.bootFiles`, else `BOOTPROJECT_VERIFY_FAILED`). BUILD_REQUIRED unchanged (measured 2026-10-31 4026 VS2022, self-built client) |
| `GetBuildErrors` | `Get-TcBuildErrors` | — | 120 s | Read the XAE Error List via UI Automation: `errors[]` and `warnings[]` (`IncludeWarnings` defaults to true), `IncludeMessages` adds `messages[]`; counts also parsed from zh-TW button names |
| `EnableConfig` | `Enable-TcConfig` | — | 1415 s | Activate without dialogs; `Force=true` runs Config → Activate → Run → Login+Download → PLC Run, `NoLogin=true` stops after system Run; `TimeoutSec` default 300 (dialog scans included), `ModalScanTimeoutSec` default 60 for the second dialog scan at every check (#354, `data.dialogScans[]`); before Activate the solution platform is compared with the target platform (TARGETINFO) or `Platform` and switched + rebuilt on a mismatch (steps `platform-fix` / `platform-fix-build`, `data.platformFixed`), `NoPlatformFix=true` returns `PLATFORM_MISMATCH` instead; neither known -> `data.platformCheck` = `skipped` + `data.warning`; `ACTIVATE_FAILED` when XAE's Check config failed (`LastBuildInfo > 0`, usually a solution platform that differs from the target platform: pass `Platform`) |
| `PlcLogin` | `Enter-TcPlcOnline` | — | 300 s | Login (`LoginMode` Regular/Download/OnlineChange, no SILENT, never flag 3) + download, no dialogs; see docs/troubleshooting.md "LOGIN_FAILED" |
| `PlcLogout` | `Exit-TcPlcOnline` | — | 120 s | Logout, runtime keeps running |
| `SendPlcProgram` | `Send-TcPlcProgram` | — | 300 s | Download the compiled program (alias of `PlcLogin`) |

### Runtime

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `GetSystemState` | `Get-TcSystemState` | — | 120 s | TwinCAT Run/Config over port 10000; pass the `AmsNetId` from `ConnectIde` for a non-local target |
| `SetSystemState` | `Set-TcSystemState` | `State` | 180 s | Switch Run/Config via ADS WriteControl and poll until reached |
| `GetPlcState` | `Get-TcPlcState` | — | 120 s | PLC runtime state on the connected ADS port |
| `SetPlcState` | `Set-TcPlcState` | `State` | 180 s | Run / Stop / Reset and wait; Reset leaves the PLC in Stop, `Run` recovers it (an older report that Reset kills `TcSystemServiceUm` on a UmRT did not reproduce: 實測 2026-11-08, 4026 VS2022 + local UmRT, #26) |

### ADS variables

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `ReadVariable` | `Read-TcVariable` | `Path` (array) | 120 s | Read one or more symbols (one path: `data` is the entry; several: `data` is an array of entries, a failed path is `{path, error, code, hint}` inside it; any failed path -> `success: false`, `PARTIAL_READ_FAILED`, with top-level `partial` / `failedPaths`, #60); TIME/DATE types return the IEC literal (`"T#6s"`) plus the raw integer in `ms`/`ns`/`unix`, enums the integer plus `name`, STRUCTs raw bytes plus `size`; auto-reconnects after `EnableConfig` (`data.reconnected`) |
| `WriteVariable` | `Write-TcVariable` | `Path`, `Value` | 120 s | Write one symbol; JSON value converted to the PLC type (TIME/TOD: `"T#6s"` or integer ms, DATE/DT: `"DT#2026-10-20-12:30:00"`/ISO 8601 or seconds, enum: integer or member name); `data.written` is the converted value (normalized literal for time types); STRUCT/ARRAY -> `TYPE_MISMATCH` |
| `WatchVariable` | `Watch-TcVariable` | `Path` | 120 s | Poll one or more paths every `IntervalMs` for `DurationMs`, or until `Until` (`"<Path> <op> <value>"`, op `== != > < >= <=`) holds / `UntilTimeoutMs`; only the last `KeepLast` samples are returned; samples carry the `ReadVariable` conversion (`ms`/`ns`/`unix`, `name`); fail closed (#139): a read that failed in any round is `success: false`, `WATCH_READ_FAILED` (`data` still complete plus `failedReads` / `lastErrors`, the failed read is `null` with `errors` / `error` + `code` in the sample), `partial` / `failedPaths` at the top level (`false` / `[]` when every read worked) |
| `GetSymbols` | `Get-TcSymbols` | — | 120 s | List PLC symbols, optional `Filter` substring; `data` is always an array (`[]` when nothing matches) |

### I/O

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `IoScan` | `Invoke-TcIoScan` | `Apply` | 180 s | Scan I/O devices (target in Config, else IO_SCAN_REQUIRES_CONFIG); Apply=true adds them to the I/O tree |
| `GetIoTree` | `Get-TcIoTree` | — | 120 s | Current I/O device tree (TIID) as JSON; each node has `disabled` / `disabledState` (ITcSmTreeItem.Disabled) |
| `SetVariableLink` | `Set-TcVariableLink` | `PlcVariable`, `IoChannel` | 120 s | Link a PLC variable to an I/O variable (full tree paths; verified via ProduceMappingInfo) |
| `RemoveVariableLink` | `Remove-TcVariableLink` | `PlcVariable` | 120 s | Remove a variable link (verified via ProduceMappingInfo) |

### System configuration (phase 3; unit tests only, registered verification is task 4.6)

All modifying tools here default to `DryRun=true` and carry `destructiveHint: true`; each backs up before the write (`.tcauto-backup`), checks for a modal dialog right before every COM write and reads back (an unverified write is an error, never `success: true`).

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `AddNcTask` | `Add-TcNcTask` | — | 120 s | CreateChild 1 on TINC; only one NC task per TINC (`NC_TASK_ALREADY_EXISTS`, measured 0x98510002); name read back (XAE appends ` SAF`) |
| `AddNcAxis` | `Add-TcNcAxis` | `Name` | 120 s | CreateChild below `<task>^Axes` (`AxisType` Continuous / Discrete / Stepper / Encoder); a new axis is a simulation axis, the encoder is read back (`data.simulation`); a duplicate name is refused (`NC_AXIS_ALREADY_EXISTS`, XAE would accept it); no task -> `NC_TASK_NOT_FOUND` |
| `SetNcAxisParameter` | `Set-TcNcAxisParameter` | `Axis` | 120 s | ConsumeXml `MaxVelocity` / `Acceleration` / `Deceleration` / `Jerk` / `EncoderType` / `DriveType` / `ControllerType`; validated first (XAE stores wrong values with S_OK), every field read back (`NC_AXIS_PARAM_VERIFY_FAILED`); an unnamed type number -> `NC_INVALID_SUBTYPE` and the old type is sent back |
| `LinkNcAxis` | `Connect-TcNcAxisToPlc` | `Axis`, `PlcVariable` | 120 s | Two struct links (`<var>.NcToPlc` <-> `<axis>^Outputs^ToPlc`, `<axis>^Inputs^FromPlc` <-> `<var>.PlcToNc`) with LinkVariables, verified via ProduceMappingInfo; needs a build (`NC_PLC_VARIABLE_NOT_FOUND`); an end linked elsewhere -> `NC_AXIS_ALREADY_LINKED` |
| `AddTcComModule` | `Add-TcComModule` | `Name` | 120 s | CreateChild in `TIRC^TcCOM Objects` from `ClassId` (GUID) or `TypeName` (exactly one); XAE renames it `<Name> (<type>)` / `_ObjN`, so a taken name is refused first (`TCCOM_MODULE_ALREADY_EXISTS`) and `createdPath` / `createdName` / `classId` / `oidHex` / `contextIds` come from the readback; unknown class -> `TCCOM_CLASS_NOT_FOUND` |
| `GetTcComParameter` | `Get-TcComModuleParameter` | `Module` | 120 s | Read-only. No `Name` / `ParameterId`: the parameter list of the ProduceXml (name, id, bit size, base type, project value). With one: `GetModulePara` decoded (`value`, `rawHex`); `Online=true`: `GetOnlineModulePara` from the running object (`TCCOM_OBJECT_NOT_FOUND` when not running) |
| `SetTcComParameter` | `Set-TcComModuleParameter` | `Module`, `Value` | 120 s | Value converted to exactly the parameter size and range checked (`TCCOM_PARAM_INVALID_VALUE`); offline `SetModulePara` (backup, bytes read back, BUILD_REQUIRED); `Online=true`: `SetOnlineModulePara`, the project is NOT changed (restored by the next Activate) |
| `SetTcComContext` | `Set-TcComModuleContext` | `Module`, `Task` | 120 s | `SetModuleContext` with the TMC Context Id (not 0; legal ids read from the ProduceXml) and the task's ObjectId, read back with `GetModuleContext` (`TCCOM_CONTEXT_INVALID` / `TCCOM_CONTEXT_VERIFY_FAILED`) |
| `GetVariants` | `Get-TcProjectVariants` | — | 120 s | Read-only: `current`, `currentIsGroup`, `variants[]`, `groups[]`, `configXml`, `itemsXml`; no variants (4024 `$null`, 4026 '') -> empty arrays; `VARIANT_NOT_SUPPORTED` when the properties are missing |
| `SetVariantConfig` | `Set-TcProjectVariantConfig` | — | 120 s | `AddVariant` / `RemoveVariant` (arrays), optional `Group`; ProjectVariantConfig is replaced as a whole, so it is read, changed, written back in one document and read back; backs up the old document and the .tsproj; removing the current variant -> `VARIANT_IS_CURRENT` |
| `SwitchVariant` | `Set-TcCurrentVariant` | `Name` | 120 s | Case-sensitive (`VARIANT_NOT_FOUND`); `[Group1]` is accepted but `EnableConfig` then returns `VARIANT_GROUP_ACTIVE`; '' clears it; read back; BUILD_REQUIRED recorded |
| `SetIndependentFile` | `Set-TcIndependentFile` | `Path`, `Enabled` | 120 s | `SaveInOwnFile`: the setter writes the .xti at once, so the backup is made before it; unchanged readback -> `INDEPENDENT_FILE_UNSUPPORTED` (PlcTask, Axes, TINC, TIRR); then a project save with a deadline and the .xti on disk compared before / after (`createdFiles` / `removedFiles`) |
| `GetAdsRoutes` | `Get-TcAdsRoutes` | — | 120 s | Read-only: TIRR ProduceXml of the CURRENT target: `target`, `actualRoutes[]`, `staticRoutes[]`, `projectRoutes[]` (passwords would be masked) |
| `FindAdsTargets` | `Find-TcAdsTarget` | — | 120 s | BroadcastSearch, or `Search` (IPv4 / host); XAE searches only when the target is the local system -> `ROUTE_SEARCH_REQUIRES_LOCAL_TARGET` (the target is not switched for you); synchronous about 4 s; an empty list proves nothing |
| `AddAdsRoute` | `Add-TcAdsRoute` | `Name`, `NetId` | 120 s | **Not measured** (no second target). AddRoute (`Address` or `HostName`, `UserName`, `PasswordEnv` = name of an environment variable of the server process, Process scope only, named `TCAUTO_ROUTE_PW` or `TCAUTO_ROUTE_PW_<SUFFIX>` (else `INVALID_PARAMS`); set it in the server `env`) or `ProjectRoute=true` (AddProjectRoute, no credentials). The password is never a tool input and never appears in data / errors / backups. Same NetId -> `ROUTE_ALREADY_EXISTS`; TIRR read back (`ROUTE_VERIFY_FAILED`). No remove tool: the Automation Interface cannot delete routes (StaticRoutes.xml + service restart, see docs/troubleshooting.md) |

### Generic tree items (not yet verified on a real target, task 2.8)

Prefer the dedicated tools. The modifying ones default to `DryRun=true` and carry `destructiveHint: true`; with `DryRun=false` they back up `ProduceXml` to `<solution dir>\.tcauto-backup\<yyyyMMdd-HHmmss>\` (`data.backupPath`) and read back (`data.verified`).

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `LookupTreeItem` | `Get-TcTreeItem` | `Path` | 120 s | Read-only: name, type, `disabled` / `disabledState`, children of one tree item; TREEITEM_NOT_FOUND names the nearest parent |
| `ProduceXml` | `Get-TcTreeItemXml` | `Path` | 120 s | Read-only: XML description (`data.xml`) |
| `CreateChild` | `New-TcTreeItem` | `Path`, `Name` | 120 s | Create a child (`SubType`, `Before`, `VInfo`); dry-run by default |
| `ConsumeXml` | `Set-TcTreeItemXml` | `Path`, `Xml` | 120 s | Write a `<TreeItem>` fragment; every leaf path must exist (XML_MERGE_FAILED); dry-run by default |
| `DeleteChild` | `Remove-TcTreeItem` | `Path`, `ConfirmName` | 120 s | Delete a tree item; ConfirmName must equal its name (TREEITEM_DELETE_NAME_MISMATCH); dry-run by default |
| `ExportChild` | `Export-TcTreeItem` | `Path`, `FilePath` | 120 s | Export to a new .xti file |
| `ImportChild` | `Import-TcTreeItem` | `Path`, `FilePath` | 120 s | Import an .xti file as a child; dry-run by default |

### Testing

| Tool | Cmdlet | Required params | Timeout | Description |
|---|---|---|---|---|
| `NewTestCase` | `New-TcTestCase` | `Name`, `Assertions` | 120 s | Build a test case object (`Setup` / `Teardown` writes, `Assertions` `{Path, Operator, Expected}`); no IDE/PLC access |
| `RunTest` | `Invoke-TcTest` | `TestCase` | 120 s | Run one test case against the connected PLC |
| `RunTestCycle` | `Invoke-TcTestCycle` | `TestCases` | 2850 s + test cases | Build → Activate → Login → run all tests → Stop (`SkipBuild`, `KeepRunning`) |

## Result format

Every call returns a `CallToolResult` whose `content[0].text` is the module's raw JSON (`ConvertTo-Json -Depth 10`), `isError = !success`, and `structuredContent` is the same object:

```json
{ "success": true, "data": { "path": "MAIN.nCounter", "value": 42, "type": "UDINT", "reconnected": false } }
{ "success": false, "error": { "code": "ADS_PORT_NOT_FOUND", "message": "...", "hint": "..." }, "data": { ... } }
```

Every executed call also gets a top-level `order: {seq, startedAt, finishedAt}`; when `data` is an object the same fields are also in `data.seq` / `data.startedAt` / `data.finishedAt`. Array data (`GetSymbols`, `ReadVariable` / `QuickRead` with several paths, `GetProjectTree`) stays an array with every element and carries the order only in `order` (#57). Tool calls sent in parallel in one turn arrive in no guaranteed order; the server runs them one at a time in arrival order, so use `order.seq` to see the real order. PowerShell cmdlet names inside `error.hint` (e.g. `Connect-TcIde -SolutionPath <sln>`) are rewritten to tool names (`ConnectIde SolutionPath=<sln>`) before the result is returned; quoted values stay whole (`Set-TcTarget -Platform 'TwinCAT OS (x64)'` becomes `SetTarget Platform='TwinCAT OS (x64)'`).

Module error codes and `error.hint` pass through (apart from that rewrite); the table is in [docs/troubleshooting.md](../docs/troubleshooting.md). Codes added by the server or bridge:

| Code | Source | Meaning / next step |
|---|---|---|
| `INVALID_PARAMS` | server / bridge | Unknown parameter, wrong JSON type, missing required parameter, or a `ValidateSet` / `ValidateRange` violation |
| `UNKNOWN_TOOL` | server | Tool name not in `tools.json` or the composite list |
| `INVALID_CMDLET` | bridge | Cmdlet not exported by the module (names are never evaluated as script; not reachable through a well-formed `tools.json`) |
| `BRIDGE_TIMEOUT` | server | Call exceeded its timeout; the PowerShell child was **killed and restarted, all IDE/ADS state is lost**. `data.lastIde` is the last successful `ConnectIde` (`{ideProcessId, selectedBy, solution, ideMainHwnd}`, or `null`) and `data.bridgeRestarted` is `true`; `error.hint` names that IDE (see below) |
| `BRIDGE_DIED` | server | The child exited while idle or mid-call; the next call restarts it. Same `data.lastIde` / `data.bridgeRestarted` / hint as `BRIDGE_TIMEOUT`. A message ending in `this call was not executed; safe to retry after reconnecting` means the call was still queued (behind a timed-out or crashed call, or during shutdown) and never reached PowerShell |
| `IDE_MODAL_DIALOG` | server (probe) | Also returned by the module itself when its pre-call check sees a dialog. Server-side variant: the modal-dialog probe saw a kill-worthy dialog (modal or Win32 `#32770`, IDE main window blocked: disabled, `BlockedByModalWindow`, or owning a modal / `#32770` child; no progress bar; same title in two consecutive scans) in the IDE while `BuildProject` / `EnableConfig` / `PlcLogin` / `SendPlcProgram` / `RunTestCycle` / `OpenProject` / `ConnectIde` was blocked (`ConnectIde` to a different `SolutionPath` only logs it, see Known limits); `message` is `<title> \| <first 200 chars of text>`. The bridge was killed (all IDE/ADS state lost) unless the call was still queued. `data.dialogTitle`, `data.dialogText`, `data.ideProcessId` (the watched pid), `data.lastIde` (snapshot at detection, `null` during `ConnectIde`), `data.bridgeRestarted`; the hint says to dismiss the dialog (or `taskkill` an IDE this session owns, `lastIde.ownedBySession` true, #237, after asking the user and after confirming with `Get-Process` name and start time that the pid is still that IDE, #269), then `ConnectIde` |
| `IDE_QUIT_FAILED` | module | `DisconnectIde Quit=true` could not quit the IDE: modal dialog (`data.dialog`, quit not attempted, connection kept: `reload-prompt` → `ResetSolution` then quit again) or `DTE.Quit` rejected (COM references released); the IDE process (`data.ideProcessId`) still runs, `data.quitError` says why. Use `GetIdeModalDialog` / `ResetSolution`, `DisconnectIde Quit=true Kill=true` for an IDE this session launched (`data.ownedBySession`), else `taskkill` that pid. The pid is kept, so `Kill=true` can follow without reconnecting. Also returned when `Kill=true` could not make the process exit within 10 s |
| `IDE_NOT_OWNED` | module | `DisconnectIde Quit=true` (with or without `Kill=true`) on an IDE this session did not launch (`data.ownedBySession=false`): nothing is closed or killed, the connection is kept (#227). Release it with `DisconnectIde` (no `Quit`); whether that IDE is closed is the user's decision. `data.launchRecordWarning` = the launch records were unreadable, retry later |
| `INSTALL_MANIFEST_MISMATCH` | module | `GetAutomationVersion Verify=true`: installed files differ from the SHA256 in `tcauto-install-manifest.json` (`data.verify.mismatched` / `missing` / `extra` / `unreadable`: a locked or inaccessible file is not a pass). Report `data.verify`; rerun `TwinCATSetup-<tool>.ps1 -Verify`, then the installer |
| `INSTALL_MANIFEST_NOT_FOUND` | module | `GetAutomationVersion Verify=true` but no manifest: the server runs the module from the repository (`data.source=source-tree`) or an install from before #30 |
| `INSTALL_MANIFEST_INVALID` | module | The manifest cannot be read (bad JSON, `schemaVersion` / `files` missing or newer, a `files[].path` outside the install folder). Rerun the installer |
| `CANCELLED` | server | The client cancelled the request (`notifications/cancelled`) while the call was still queued; nothing was executed. A call already handed to PowerShell cannot be cancelled and returns its real result |
| `MODULE_IMPORT_FAILED` | server / bridge | `powershell.exe` could not be spawned, or `Import-Module` of `TWINCAT_MODULE_PATH` failed (check the path and that `powershell.exe` is 5.1) |
| `INTERNAL_ERROR` | server | Unexpected exception inside the server or a composite step |
| `NO_RESULT` | bridge | The cmdlet emitted no object with a `success` property |
| `INVALID_REQUEST` | bridge | Malformed bridge request (not reachable through the MCP server) |

`BRIDGE_TIMEOUT` and `BRIDGE_DIED` keep the identity of the IDE the bridge was talking to, because the restarted bridge no longer knows it (the IDE itself keeps running, usually behind a modal dialog). The server remembers `data.ideProcessId` / `selectedBy` / `ownedBySession` / `solution` of the last successful `ConnectIde` (also when it ran inside `RunLifecycle`) plus the IDE main window handle (`ideMainHwnd`, read with one `op:"state"` right after it, used by the modal-dialog probe), forgets it as soon as a new `ConnectIde` starts and on a successful `DisconnectIde`. Before the pid goes into a hint it is checked with `tasklist`: it must still be a running `TcXaeShell.exe` / `devenv.exe` (both the 32-bit and the 64-bit TcXaeShell, ProgId `TcXaeShell.DTE.15.0` / `.17.0`, run as `TcXaeShell.exe`; Visual Studio 2022 is `devenv.exe`), otherwise `lastIde` is dropped (`null`) and the generic hint is used, so a recycled pid is never offered for `taskkill`. The hint depends on whether this session owns the IDE (`ownedBySession` from `ConnectIde`, #237; `selectedBy` alone does not decide it: `orphan-takeover` and `session-launched` IDEs are owned too):

| `data.lastIde` | `error.hint` |
|---|---|
| `ownedBySession == true` | `The IDE (pid N, launched by this server) is probably blocked by a modal dialog. Dismiss the dialog if you can; otherwise kill it with `taskkill /PID N /T /F`, but first confirm pid N is still that IDE (...): `powershell -NoProfile -Command "Get-Process -Id N \| Select-Object Name, StartTime"`. DisconnectIde Quit=true Kill=true cannot kill it here: the restarted bridge has no IDE state. Then ConnectIde again. Unsaved changes in that IDE will be lost; ask the user before killing it.` (the server keeps only the pid, a pid can be reused: #269) (for another `selectedBy`, e.g. `orphan-takeover`: `pid N, owned by this session, selectedBy 'orphan-takeover'`) |
| `ownedBySession` `false` or missing (fail closed) | `The IDE (pid N) is not owned by this session (opened by the user or another session); check its window for a modal dialog, dismiss it (or ask the user to), then ConnectIde again.` |
| `null` (no `ConnectIde` yet, or the pid is no longer an XAE) | the generic hint: check `GetIdeModalDialog` after `ConnectIde`, then `ConnectIde` again |

```json
{ "success": false,
  "error": { "code": "BRIDGE_TIMEOUT", "message": "Build-TcProject did not finish within 600000 ms; PowerShell bridge killed",
             "hint": "The IDE (pid 18324, launched by this server) is probably blocked by a modal dialog. Dismiss the dialog if you can; otherwise kill it with `taskkill /PID 18324 /T /F`, but first confirm pid 18324 is still that IDE (...). ... Unsaved changes in that IDE will be lost; ask the user before killing it." },
  "data": { "lastIde": { "ideProcessId": 18324, "selectedBy": "launched", "ownedBySession": true, "solution": "C:\\path\\to\\MyProject.sln", "ideMainHwnd": 1312048 }, "bridgeRestarted": true } }
```

`GetIdeModalDialog` can inspect that IDE before reconnecting: without `ProcessId` it uses `data.lastIde.ideProcessId` whenever the restarted bridge has no pid of its own.

## Client request timeout

The server-side timeouts above only bound the PowerShell call. The MCP **client** has its own request timeout, and the MCP SDK default is **60 s**: `ConnectIde` (36–90 s when it has to launch XAE and open a solution), `BuildProject` and `EnableConfig` routinely exceed it, in which case the client reports a timeout while the server happily finishes the call (the next tool call then sees the finished state).

To keep long calls alive the server sends `notifications/progress` every 10 s (`TWINCAT_MCP_PROGRESS_INTERVAL_MS`) **when the client supplied a `progressToken`** in the request (`params._meta.progressToken`); without a token nothing is sent. The notification carries `progress` = elapsed milliseconds (strictly increasing, no `total`) and `message` = `"<tool> running <n>s"`.

Cancelling a request (`notifications/cancelled`) only helps while the call is still waiting in the queue: it is dropped with `CANCELLED`. Once the request has been written to PowerShell it runs to completion (a DTE/ADS call cannot be interrupted) and the result is returned as usual.

| Client | How to survive a long call |
|---|---|
| `@modelcontextprotocol/sdk` client | `client.callTool(params, undefined, { onprogress: () => {}, resetTimeoutOnProgress: true, timeout: 3600000 })` — `onprogress` makes the SDK attach a `progressToken`, `resetTimeoutOnProgress` restarts the timer on every progress notification |
| Claude Code | Environment variable `MCP_TOOL_TIMEOUT` in milliseconds, e.g. `MCP_TOOL_TIMEOUT=3600000` (longer than the longest default timeout above, `RunTestCycle` 2850 s; more for long test cases; set it in the shell that starts `claude`, or in `settings.json` `env`). `MCP_TIMEOUT` is the separate server-startup timeout |
| Claude Desktop | No per-tool timeout setting is documented as of this writing. If a call is cut off, prefer the fine-grained tools (`ConnectIde`, `BuildProject`, `EnableConfig`, … as separate calls) over `RunLifecycle`, and call `GetStatus` afterwards: the bridge keeps running and finishes the call even when the client stopped waiting |

## Typical session

The tool names below are what Claude calls; each one is an independent MCP tool call and the bridge keeps the state in between.

```
GetStatus                                  -> NOT_CONNECTED, hint: Run ConnectIde first
ConnectIde      {"SolutionPath": "C:\\path\\to\\MyProject.sln"}
GetIdeModalDialog                          -> data.dialog == null (nothing blocking)
BuildProject                               -> on BUILD_FAILED read data.errorItems
EnableConfig    {"Force": true}            -> Config -> Activate -> Run -> Login+Download -> PLC Run
ConnectAds                                 -> AmsNetId auto-detected
ReadVariable    {"Path": ["MAIN.nCounter"]}
WriteVariable   {"Path": "MAIN.bEnable", "Value": true}
```

Or in one call:

```
RunLifecycle    {"SolutionPath": "C:\\path\\to\\MyProject.sln"}
RunLifecycle    {"SolutionPath": "C:\\path\\to\\MyProject.sln", "TargetAmsNetId": "199.5.42.250.1.1"}
RunLifecycle    {"SolutionPath": "C:\\path\\to\\MyProject.sln", "TargetAmsNetId": "199.5.42.250.1.1", "Platform": "TwinCAT OS (x64)"}
QuickRead       {"Path": ["MAIN.nCounter"]}
```

Pass `Platform` (third example) when the target does not report its platform through TARGETINFO (ADS 0x702, e.g. the local UmRT of 3.1.4026.21-22) so the solution platform matches the target (`"TwinCAT OS (x64)"` for a UmRT / Usermode Runtime; measured 2026-10-21: 4026 XAE fails Activate with `ACTIVATE_FAILED` on a mismatch). A target that supports TARGETINFO needs no `Platform`: `EnableConfig` switches and rebuilds by itself. Pass `TargetAmsNetId` (second example) when the .tsproj has no saved target or should run on another runtime than the IDE default (UmRT, remote CX); omit it to keep the target the IDE already has.

Do not add waits between calls: `EnableConfig`, `SetSystemState`, `SetPlcState` and `RunTestCycle` poll until the target state is reached.

## Logging

| Module stream | MCP notification |
|---|---|
| `Write-Warning` | `notifications/message`, level `warning`, `logger: "tcauto"` |
| `Write-Verbose` / `Write-Debug` | level `debug`, only with `TWINCAT_MCP_VERBOSE=1` |
| `Write-Information` | level `info` |
| bridge stderr | level `error` |

Log lines never end up inside the result object. The server itself logs to its own stderr only (Claude Desktop writes it to `mcp-server-tcauto.log`: `%LOCALAPPDATA%\Claude\Logs\` for the MSIX package, `%APPDATA%\Claude\logs\` for the standard install; see [docs/setup-mcp.md](../docs/setup-mcp.md)).

## Known limits

- A DTE call blocked by a modal dialog still cannot be interrupted, but for `BuildProject`, `EnableConfig`, `PlcLogin`, `SendPlcProgram`, `RunTestCycle`, `OpenProject` and `ConnectIde` (also as `RunLifecycle` steps) the modal-dialog probe detects the dialog (two consecutive 5 s scans must see the same title, so typically 10–15 s after it appears; only a modal or Win32 `#32770` window while the IDE main window is blocked counts: `IsEnabled` false, `WindowInteractionState` `BlockedByModalWindow`, or a modal / `#32770` window owned by the main window, since the WPF XAE main window stays enabled behind a modal; progress boxes never do) and returns `IDE_MODAL_DIALOG` with its title and text instead of waiting for the 600 s `BRIDGE_TIMEOUT`; the bridge is killed either way, losing IDE and ADS state. The timeout path remains for tools that are not probed, for calls made before any `ConnectIde` (no IDE pid known), and when UI Automation itself hangs on the dialog. The IDE process survives and the interrupted DTE operation may still complete inside it once the dialog is dismissed (killing PowerShell does not cancel it); `data.lastIde` / `data.ideProcessId` / `error.hint` tell you which pid to inspect or kill. Window selection and dialog text come from the module's own scan (`$script:TcUiaDialogScan` in `src/TwinCATAutomation/Private/Find-TcIdeModalDialog.ps1`, dot-sourced by the probe), so the probe reads exactly what `Get-TcIdeModalDialog` reads. That scan only sees top-level windows of the IDE process; a dialog owned by the main window (UIA shows it as a child of the main window) is picked up by the probe's own fallback, which reads the Win32 caption and `Text` elements only (Windows 11 message boxes expose their message differently, so `dialogText` can be empty there). Titles are the Win32 caption (the UIA Name of a WPF window such as XAE Help > About is its content text) and are cut at 200 characters. The list of known dialogs is in [docs/troubleshooting.md](../docs/troubleshooting.md).
- `ConnectIde` with a `SolutionPath` different from `lastIde.solution` may launch a new IDE, so a dialog in the **previous** IDE is only logged (stderr + `warning` notification "... the call was not aborted"), never turned into `IDE_MODAL_DIALOG`; if that `ConnectIde` actually reuses the blocked IDE it ends in `BRIDGE_TIMEOUT`. `NoLaunch`, the same solution, or neither parameter → the call is aborted as usual.
- The probe cannot outlive the server: its stdin is a pipe from Node that is never written to, and EOF (server gone) makes it exit within ~250 ms; `-MaxLifetimeSec` (call timeout + 60 s) is a second safety net.
- MCP clients time out long calls on their side (SDK default 60 s); see [Client request timeout](#client-request-timeout).
- `GetBuildErrors` (and the `errorItems` / `warningItems` of `BuildProject`) need the XAE tool window to be named `Error List` (English UI) or `錯誤清單` (zh-TW VS2022); the summary-button counts are parsed from English and zh-TW names (including the VS2022 `0 / 2` "shown / total" form, total reported), other languages return `ERRORLIST_UNAVAILABLE`. In VS2022 the scope filter is switched to Entire Solution before the rows are read.
- One PowerShell session, one call at a time: concurrent tool calls are queued FIFO.
- Cancellation (`notifications/cancelled`) is honoured only for calls still waiting in that queue (`CANCELLED`, nothing executed). A call that has already been sent to PowerShell cannot be interrupted: it runs to the end (build, activation, download included) and its result is returned; cancel it by waiting, not by assuming it stopped.
- Per-call timeouts are capped at 2 h; `TimeoutSec` / `TimeoutMs` / `DurationMs` beyond the schema `maximum` are rejected with `INVALID_PARAMS`.
- If the server process is killed (client crash, `taskkill` of `node`) while the bridge is inside a DTE call, that `powershell.exe` becomes an orphan until the call returns (or forever, behind a modal dialog); the next server start spawns a fresh bridge and does not clean the old one up. Look for `powershell.exe ... -File ...\bridge\bridge.ps1` in Task Manager.
- An XAE that `ConnectIde` launched (`selectedBy: "launched"`) is **not** closed when the server exits; it keeps running with the solution open. Close it with `DisconnectIde {"Quit": true}` before the session ends, or kill the pid from `data.lastIde`.
- `scriptblock` parameters are not exposed (`WatchVariable` `Until` is a string condition since 2026-10-20).
- stdio transport only; Streamable HTTP is not provided yet.

## Manual end-to-end script

`scripts/lifecycle-client.mjs` drives the server as an MCP client against a real IDE and runtime: `RunLifecycle` -> `GetSystemState` -> `ReadVariable` (task cycle counter read twice, must increase) -> `DisconnectIde {"Quit": true}`; exit code = number of failed steps.

```powershell
node scripts/lifecycle-client.mjs --sln C:\Temp\RobustDemo-b\RobustSolutionFrameworkDemo.sln --progid VisualStudio.DTE.17.0 --netid 199.5.42.250.1.1 --platform "TwinCAT OS (x64)"
```

`--expect-fail <CODE> [--fail-platform <platform>]` first runs `RunLifecycle` once with `Platform=<fail-platform>` and requires that error code (e.g. `--expect-fail ACTIVATE_FAILED --fail-platform "TwinCAT RT (x64)"` against a UmRT without TARGETINFO; a runtime with TARGETINFO makes `EnableConfig` fix the platform, so that expectation no longer holds there). `--read <path>` changes the variable (default `TwinCAT_SystemInfoVarList._TaskInfo[1].CycleCount`). Env: `TWINCAT_MODULE_PATH`, `TWINCAT_MCP_POWERSHELL`. 2026-10-21 on VS2022 (4026 XAE) / local UmRT: 7/7 PASS.

## Regenerate tools.json

`tools.json` is generated from the module's cmdlet metadata. After changing a cmdlet's parameters:

```powershell
npm run generate-tools   # runs scripts/Export-ToolSchema.ps1 with powershell.exe (needs a policy that runs local scripts, e.g. RemoteSigned; tools.json has no timestamp, #25)
npm test
```

Commit the regenerated `tools.json` together with the module change.

## Architecture

```
MCP client (Claude Desktop / Claude Code)
   │ stdio, JSON-RPC
   ▼
index.js            tools/list, tools/call, logging; validation + per-call timeout (lib/tools.js)
   │ lib/bridge.js: newline-delimited JSON on stdin/stdout, FIFO queue, kill+restart on timeout
   ▼
powershell.exe -STA  bridge/bridge.ps1  → Import-Module TwinCATAutomation.psm1
                                           holds DTE / ITcSysManager / TcAdsClient across calls

index.js ── lib/modal-probe.js, only during long DTE calls once an IDE pid is known:
powershell.exe -STA  bridge/modal-probe.ps1 -ProcessId <IDE pid> -ScanScript <module scan> [-MainHwnd <hwnd>]
                                           UI Automation scan every 5 s (module's $script:TcUiaDialogScan);
                                           one JSON line on a kill-worthy dialog -> bridge killed, IDE_MODAL_DIALOG;
                                           exits by itself when Node's stdin pipe closes
```

Composite tools (`lib/composites.js`) chain catalog tools through the same validation and timeout path. The wire protocol between Node and PowerShell, parameter conversion rules and the result/log line format are specified in [PROTOCOL.md](PROTOCOL.md).
