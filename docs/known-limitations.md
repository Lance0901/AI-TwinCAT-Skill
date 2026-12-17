# 已知限制(beta)

這份清單列出目前版本已知、還沒修好的問題,以及真機驗證的範圍。每條都寫:現象、影響、繞過方式、issue。錯誤碼的細節在 [troubleshooting.md](troubleshooting.md)。

遇到這裡沒列的問題,請到 [GitHub issues](https://github.com/Lance0901/AI-TwinCAT-Skill/issues) 開 issue,附上 **tool 名稱、傳入的參數、完整回傳 JSON**(含 `error.code`、`error.hint`、`data`),以及 XAE 版本 / IDE(ProgId)/ target。回報機制之後會做成 MCP tool(#78)。

## 讀取 / 監看

### WatchVariable 多路徑時,讀不到的路徑回 null 但整體 success(#60、#139)

- **現象**:`WatchVariable` 一次給多個 `Path`,其中某些路徑讀不到時,sample 裡該路徑的值是 `null`、沒有 error / code,整個呼叫仍回 `success: true`,頂層也沒有部分失敗標記;`Until` 用的路徑讀不到時只回 `untilMet: false`。
- **影響**:呼叫端如果只看 `success`,會把讀取失敗當成值為 null(或 FALSE / 0)的正常結果。
- **繞過**:拿到 `null` 一律視為**讀取失敗**,不要當成 PLC 的值;需要確定時先用 `ReadVariable` 確認路徑讀得到。
- **已修**:`ReadVariable` / `QuickRead` 多路徑已改成 fail closed(任一路徑失敗回 `PARTIAL_READ_FAILED`,頂層有 `partial` / `failedPaths`),見 [troubleshooting.md「PARTIAL_READ_FAILED」](troubleshooting.md#partial_read_failed)。`WatchVariable` 在 #139 的修正裡也改成 fail closed(任一輪讀不到回 `WATCH_READ_FAILED`,sample 帶 error、頂層 `partial` / `failedPaths`),見 [troubleshooting.md「WATCH_READ_FAILED」](troubleshooting.md#watch_read_failed);**尚待真機驗證**,驗過之後這條移除。
- **Issue**:[#139](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/139)(來源 [#60](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/60))

### 舊版回報、2026-11-08 實測未重現:UmRT 假 Run、Reset 殺 `TcSystemServiceUm`(#26)

- **舊版說法**:(1) 本機 Usermode Runtime 跑約 30 分鐘後 PLC task 不再循環,但 `GetPlcState` / `GetSystemState` 仍回 Run;(2) 對 UmRT 送 `SetPlcState State=Reset` 會結束 `TcSystemServiceUm`。兩條原始紀錄都沒有日期與環境。
- **實測 2026-11-08**(4026 VS2022 + 本機 UmRT,registered tcauto 534f1d2,細節見 [#26](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/26) 留言與 [troubleshooting.md「已知限制」](troubleshooting.md#已知限制)):(1) `TcSystemServiceUm` 行程跑 47 分、Activate 後 32 分,`_TaskInfo[1].CycleCount` 每分鐘穩定增加約 25000,state 一直是 Run;(2) port 851 Reset 兩次都回 `currentState = Stop`,`TcSystemServiceUm` 同一個 pid 持續存在,system 仍 Run,`SetPlcState State=Run` 可恢復。兩條都沒有重現,所以沒有加防護。
- **影響**:沒有已確認的影響。測試只涵蓋約 47 分鐘與兩次 Reset,更長時間、其他 runtime build 沒測。
- **建議**:長時間測試可以定期讀 `TwinCAT_SystemInfoVarList._TaskInfo[n].CycleCount` 確認有在增加;沒增加就當 runtime 異常,重新 `EnableConfig Force=true`(必要時照 [agent-brief-realmachine.md](agent-brief-realmachine.md)「UmRT 復原」重啟 `TcSystemServiceUm`)。UmRT 真的消失請看下面 crash 那一條(#21)。
- **Issue**:[#26](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/26)

## 專案 / 程式碼

### NewProject:MCP 暫時下架(#70)

- **現象**:`Solution.Create` 會關掉 IDE 目前開著的 solution(未存的改動會丟掉,#70 記錄的風險),而且 `New-TcProject` 還沒有經過 tcauto 本身驗證。template 路徑已修好(從安裝目錄解析,對照 InfoSys):2026-11-05 實測,4024 32-bit XAE Shell 與 4026.22 XAE in VS2022,建專案用自建 client、Build 用 registered tcauto,兩版都建立並 Build 成功。
- **影響**:MCP server **暫時不提供 `NewProject` tool**(`tools.json` 不再列出);cmdlet `New-TcProject` 保留,但 IDE 已開著 solution 時直接回 `SOLUTION_ALREADY_OPEN`,不呼叫 `Solution.Create`。
- **繞過**:在 XAE 手動建立新專案,再 `ConnectIde SolutionPath=<新 .sln>` 接上。
- **Issue**:[#70](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/70)

### ResetSolution 會丟掉 XAE editor 中未存的程式碼(設計如此)

- **現象**:`ResetSolution` 會關閉並重新開啟 solution;XAE editor 裡還沒存檔的程式碼不會被保存(`Reset-TcSolution` 從不自動存 editor 內容,#76)。
- **影響**:在 XAE 手動改了程式但沒存,就呼叫 `ResetSolution`,那些改動會消失。
- **繞過**:
  - 在 **XAE 裡手動改**程式:改完先 **Save All**,再呼叫 `ResetSolution`。
  - 用**外部編輯器改磁碟檔**(`.TcPOU` / `.TcGVL` / `.plcproj`):**不要**在 XAE 按 Save All(會用 XAE 記憶體裡的舊版本蓋掉你的檔案),直接 `ResetSolution` 讓 XAE 重新讀檔。做法見 troubleshooting「磁碟改檔的正確做法」。
- **Issue**:#76(設計說明)

## IDE 連線

### ConnectIde 沒給 ProgId 可能用錯版本的 XAE 開 solution(#72)

- **現象**:電腦上裝了多個 XAE / Visual Studio 時,`ConnectIde` 不給 `ProgId`,可能接到或啟動另一個版本的 IDE 來開 solution。
- **影響**:solution 被別的 XAE 版本開啟,可能觸發升級提示、Build 結果不同,或接到使用者自己開著的 IDE。
- **繞過**:**一律明確給 `ProgId`**(例如 4024 專案用 32-bit XAE Shell `TcXaeShell.DTE.15.0`(XAE 4026.x + Remote Manager 4024.x)、4026 專案用 64-bit XAE Shell `TcXaeShell.DTE.17.0` 或 VS2022 `VisualStudio.DTE.17.0`),並給 `SolutionPath`。
- **Issue**:[#72](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/72)

### bridge 重啟後 `ownedBySession` 可能誤報 false(#73)

- **現象**:`IDE_MODAL_DIALOG` 或逾時讓 MCP bridge 重啟後,本 session 啟動的 IDE 的 `data.ownedBySession` 可能變成 false。
- **影響**:`DisconnectIde Quit=true Kill=true` 會回 `IDE_NOT_OWNED`,不會殺掉自己啟動的 IDE。
- **現況**:launch 紀錄已持久化到 `launched-ides.json`(troubleshooting「啟動紀錄持久化(#73 / #149)」),目前只有 mock 驗證，還沒有真機驗證。紀錄檔讀不到或壞掉時仍會回 false(fail closed)。
- **繞過**:自己記下 `ConnectIde` 回傳的 `ideProcessId`;收尾時用這個 pid 確認要關的是自己啟動的 IDE,再 `DisconnectIde Quit=true`。不要關別人的 IDE。
- **Issue**:[#73](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/73)

### 冷啟動第一次 modal dialog 掃描可能逾時回 null(#42)

- **現象**:IDE 冷啟動後第一次掃描 modal dialog(`GetIdeModalDialog`,以及其他 tool 內部的 dialog 檢查)可能逾時,結果是 `null`。
- **影響**:`null` 不代表「確定沒有 dialog」。
- **繞過**:冷啟動後第一次拿到 `null` 時再呼叫一次 `GetIdeModalDialog`;仍有疑慮就看 XAE 視窗。
- **Issue**:[#42](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/42)

## Activate / Runtime

### UmRT 在 Activate(set-config)階段偶發 crash(#21)

- **現象**:`EnableConfig` 進行到 Activate 的 set-config 階段時,本機 UmRT 的 `TcSystemServiceUm` 偶發 crash(實測 2026-10-28 18:19,`TcSystemServiceUm` 3.1.0.2649,faulting module `TcOsSys.dll`,exception code 0xc0000005)。
- **影響**:模組等不到目標狀態,回 `SYSTEM_STATE_TIMEOUT`,**不會假成功**;但這次 Activate 沒有完成,PLC 不在 Run。
- **繞過**:照 [agent-brief-realmachine.md](agent-brief-realmachine.md)「UmRT 復原」重啟 `TcSystemServiceUm`,再重跑 `EnableConfig Force=true`。
- **Issue**:[#21](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/21);逐次真機紀錄見 [verification/issue21-umrt-crash-records.md](../openspec/changes/complete-automation-interface/verification/issue21-umrt-crash-records.md)

### UmRT 第二種 crash 簽名:ntdll.dll stack overflow(#21)

- **現象**:`EnableConfig` 的 set-config 階段,`TcSystemServiceUm` 3.1.0.2649 崩潰,faulting module `ntdll.dll`,exception code 0xc00000fd(stack overflow),offset 0x1cfa8(實測 2026-10-29 11:57,4026 VS2022,本機 UmRT)。前兆是 `TCNC.bootdata` 先變成 0 bytes。和上一條 `TcOsSys.dll` 0xc0000005 是不同簽名。
- **影響**:同上,target 消失,等不到目標狀態(模組現在偵測到 runtime 消失會提早回 `RUNTIME_CRASHED`,但這條路徑只有單元測試,見下方「未實測」)。
- **繞過**:同上,照「UmRT 復原」重啟 `TcSystemServiceUm` 後重跑 `EnableConfig Force=true`。
- **Issue**:追蹤在 [#21](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/21),補充說明見 [issuecomment-6487701546](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/21#issuecomment-6487701546),紀錄見 [verification/issue21-umrt-crash-records.md](../openspec/changes/complete-automation-interface/verification/issue21-umrt-crash-records.md)

### Activate 前無法預檢 license(#49)

- **現象**:target 的 license 不足(trial 到期、沒涵蓋專案用到的 TF)時,只有 Activate 之後 runtime 才回報;XAE 的「Target system reports a fatal error ... (10000) >> license not found <<」會跳到所有連這個 target 的 XAE。
- **影響**:模組回 `LICENSE_MISSING`(dialog 不按、lifecycle block 照記),但 runtime 已被要求 Activate,停在 Config。
- **繞過**:跑 lifecycle 前請使用者在 XAE 的 License 節點確認;出現 `LICENSE_MISSING` 時由使用者續 trial / 啟用 license,讀回後同意才 `ClearLifecycleBlock`。
- **為什麼不預檢**:InfoSys 沒有 Activate 前唯讀判定的方法([license check 是 runtime 啟動的一部分](https://infosys.beckhoff.com/content/1033/tc3_security_management/3297369483.html)),細節見 `docs/troubleshooting.md`「LICENSE_MISSING」與 [#49](https://github.com/Lance0901/AI-TwinCAT-Skill/issues/49)。

### PLC login 中不能新增物件(`PLC_LOGGED_IN`)

- **現象**:PLC 處於 login 狀態時,`AddPou` / `AddGvl` / `AddDut` 會被 XAE 拒絕(「Cannot add an object because it affects a device you are currently logged into」),模組回 `PLC_LOGGED_IN`,不會建立任何物件,也不記 BUILD_REQUIRED(實測 2026-10-29,4026 VS2022,registered tcauto)。`AddLibrary` 在 login 中可以成功(實測 2026-10-29)。
- **影響**:`EnableConfig Force` 和 `RunTestCycle` 結束時 PLC 都停在 login,接著直接 `AddPou` 等會失敗。
- **繞過**:先 `PlcLogout`,再新增物件;新增完 `BuildProject` 再 `EnableConfig`。

### Interface property 的 Get / Set 不支援(`POU_MEMBER_UNSUPPORTED`)

- **現象**:`AddPouMember` 不在 interface property 底下建 Get / Set(ItemType 654 / 655);`GetPouCode` / `WritePouCode` 遇到這種物件只讀 ItemType 就回 `POU_MEMBER_UNSUPPORTED`。
- **原因**:建立後讀它的 `DeclarationText` 讓 VS2022 crash 兩次(實測 2026-10-31 4026 VS2022 自建 client,`devenv.exe` KERNELBASE.dll exception 0xe06d7363;細節 [verification/phase2-probe.md](../openspec/changes/complete-automation-interface/verification/phase2-probe.md))。64-bit XAE Shell、4024 是否一樣還不知道。
- **繞過**:interface property 不加 accessor;在實作該 interface 的 FB 裡建 Get / Set(`AddPouMember ParentPath=<FB path>^<property> Kind=Get`)並讀寫它。

### `WritePouCode` 不能清空 declaration

- **現象**:`Declaration ""` 回 `POU_WRITE_FAILED`(reason `empty-not-supported`),什麼都不寫。`Implementation ""` 會清空實作並讀回確認(實測 2026-10-31 4026 VS2022 自建 client 的 COM 行為;模組路徑只有單元測試)。
- **繞過**:declaration 一律給完整內容。

### `GetLibraries` 的 `frozen` 只代表 .plcproj 有固定版本

- **現象**:`frozen` 只看磁碟上 .plcproj 的 `<PlaceholderResolution><Resolution>` 版本是不是 `*`。用固定版本加入的 placeholder(`AddPlaceholder Version=3.5.1.0`),XAE 直接寫固定版本的 Resolution,沒有 freeze 過也讀成 `frozen = true`;DefaultResolution 是固定版本、但 .plcproj 沒有 Resolution 的(例如 `#Tc2_Standard`)讀成 `frozen = false`(registered tcauto 實測 2026-10-31 4026 VS2022)。只在 XAE 記憶體、還沒存的改動看不到。
- **繞過**:`frozen` 當成「.plcproj 有沒有固定版本」來讀，不要當成「呼叫過 FreezePlaceholder」;實際解析的版本看 `effectiveResolution`。

### `FreezePlaceholder All=true` 可能改掉 library 版本

- **現象**:XAE 凍結的版本不一定是目前的 effective 版本:`#Tc2_System` 3.10.1.0 → 3.9.1.0、`#CBML` 4.0.0.0(CODESYS)→ 3.5.13.0(3S)(4026 VS2022);`VisuDialogs` 3.5.12.0 → 4.8.0.0(4024 XAE,回 success、沒有 warning)。模組讀回只檢查不是 `*`,抓不到。XAE 隱含加入、.plcproj 沒有 `<PlaceholderReference>` 的 placeholder(4026 的 `#Tc3_GlobalTypes`)不會被寫，模組回 `LIBRARY_VERIFY_FAILED`,但其他 placeholder 已經改了並存檔(registered tcauto 實測 2026-10-31,細節 [verification/phase2-3.8.md](../openspec/changes/complete-automation-interface/verification/phase2-3.8.md) 7)。
- **繞過**:不要用 `All=true`;一個一個 `FreezePlaceholder Placeholder=<name>`(單一 freeze 的版本和 effective 相同，實測)。已經跑過 `All` 就用 `data.backupFiles` 的 .plcproj 複製回去再 `ResetSolution`。
- **模組修正(2026-10-31)**:凍結後逐一比對 `<Resolution>` 和凍結前的 EffectiveResolution;不同時先用 `SetEffectiveResolution` 釘回，仍不同回 `LIBRARY_VERSION_CHANGED`(`data.versionChanges[]`、`data.changed[]`、`data.restore`),不再回 success。dry-run 的 `targets[].willFreezeTo` / `versionWillChange` 只在 `All` 且 DefaultResolution 有明確版本時給值,`*`、沒有 DefaultResolution、單一 `Placeholder` 都是 `null`(不知道;2026-11-01 重測時舊的預告在這些情況不準，見 phase2-3.8-retest.md N5),dry-run 一律加 warning 說實寫會比對並釘回(2026-11-01 4026 / 4024 實測 `pinned` 成功)。`All` 跳過隱含 placeholder 與沒有 EffectiveResolution 的(`data.skipped[]`),不算 `notFrozen`。見 troubleshooting「LIBRARY_VERSION_CHANGED」。
- **真機重測(registered tcauto 實測 2026-11-01,4026 VS2022、4024 XAE)**:`All=true` 實寫後 `.plcproj` 的 `<Resolution>` 等於凍結前 effective(4026 `pinned [CBML, Tc2_System]` → 3.10.1.0、4.0.0.0 (CODESYS);4024 `pinned [VisuDialogs]` → 3.5.12.0),`SetEffectiveResolution` 釘回有效;`#Tc3_GlobalTypes` 進 `skipped[]`,單一呼叫在呼叫前擋下(`implicit-placeholder`)。`LIBRARY_VERSION_CHANGED` 沒有觸發過(釘回都成功)。**dry-run 預告不準**:DefaultResolution 是 `*` 的(CBML、VisuDialogs)預告不變、實寫要釘回;單一路徑的 Tc2_System 預告會變、實寫沒變。看實寫回傳的 `pinned` / `changed`,不要看 dry-run。細節 [verification/phase2-3.8-retest.md](../openspec/changes/complete-automation-interface/verification/phase2-3.8-retest.md) P2 / P3。

### `AddPlcTask` 建的 task 沒有存進專案檔

- **現象**:`AddPlcTask` 回 `verified=true`,但 .tsproj / .plcproj 沒有寫(只在 XAE 記憶體);接著 `ResetSolution`(含 `SaveProjectChanges=true`)後 TIRT 與 PLC 底下的新 task 都消失，`ResetSolution` 也沒偵測到(registered tcauto 實測 2026-10-31 4026 VS2022)。
- **繞過**:AddPlcTask 之後跑一個會存專案檔的 tool(例如 `AddGvl` / `AddPou`,或 `GenerateBootProject`),再確認 .tsproj 有 task 名稱、.plcproj 有 `<Compile Include="<task>.TcTTO">`;在那之前不要 `ResetSolution`。
- **模組修正(2026-10-31)**:`AddPlcTask` 讀回後自己存檔(同 `AddPou`),並從磁碟讀回 `.plcproj` 的 `<task>.TcTTO`、`.tsproj` 的 task 名稱才 success(`data.projectSaved`)。`LinkProgramToTask` / `UnlinkProgramFromTask` 不需要:650 當下就改寫 `.TcTTO`(實測)。
- **真機重測(registered tcauto 實測 2026-11-01,4026 VS2022、4024 XAE)**:`.tsproj` 有 inline `<Task Id=... Priority=... CycleTime=...><Name><task></Name>`、`.plcproj` 有 `<Compile Include="<task>.TcTTO">`,`ResetSolution` 後 TIRT 與 PLC 底下的 task 都還在。兩份副本的 task 都是 inline 格式，`<Task File=...>` 讀回路徑沒有走到;save-verify 失敗的 rollback 不改 code 觸發不了，只有單元測試(cycle-time 讀回不符的 rollback 有實測)。細節 [verification/phase2-3.8-retest.md](../openspec/changes/complete-automation-interface/verification/phase2-3.8-retest.md) P4。

### `SaveAsLibrary` 會存 .plcproj

- **現象**:tool 說明寫不改專案，實際會把 XAE 記憶體裡還沒存的改動寫進 .plcproj(4026 VS2022、4024 XAE,registered tcauto 實測 2026-10-31)。
- **繞過**:為了產生 library 暫時改的 project info 等設定，SaveAsLibrary 之後要改回去並再存一次。
- **模組說明已改**(2026-10-31):cmdlet 說明、`tools.json`、SKILL.md 寫明會存 .plcproj;回傳 `data.projectSaved`(= `data.projectFileWritten`,呼叫前後 `data.projectFile` 的 LastWriteTime 比較;找不到 .plcproj 時 null)。行為本身是 XAE 的，模組不擋。

## 真機驗證範圍(實測 2026-10-28 ~ 2026-10-31)

MCP 共 <!-- generated:mcp-tool-count -->85<!-- /generated --> 個 `mcp-server/tools.json` tool 加 <!-- generated:composite-count -->6<!-- /generated --> 個 `mcp-server/lib/composites.js` 匯出的複合 tool,兩份名稱沒有重複(數字由 `scripts/Update-GeneratedDocs.ps1` 產生,清單看這兩個檔)。`RunTestCycle` 在 `tools.json`(不是 composite)。`NewProject` 不在 MCP 上(見上方 #70)。

測試方式分兩種,下表分開標示:

- **registered tcauto**:用已註冊的 `mcp__tcauto__*` MCP 呼叫,對**本機 UmRT** 實際跑。
- **自建 client**:subagent 自己寫的 MCP client,只當輔助證據,不算 registered 驗證。

環境:**4026 VS2022**(`VisualStudio.DTE.17.0`)、**4026 XAE**(64-bit XAE Shell)、**4024 專案**(32-bit XAE Shell `TcXaeShell.DTE.15.0`,XAE 4026.x + Remote Manager 4024.x)。步驟見 [agent-brief-realmachine.md](agent-brief-realmachine.md),逐項紀錄見 [verification/phase0.md](../openspec/changes/complete-automation-interface/verification/phase0.md)。

### 已實測(registered tcauto,39 個)

| tool | 日期 | 環境 | 備註 |
|---|---|---|---|
| `ConnectIde` | 2026-10-28、10-29 | 4024 XAE、4026 XAE、4026 VS2022 | |
| `SetTarget` | 2026-10-28、10-29 | 4024 XAE(NoPlatformSwitch)、4026 VS2022 | |
| `BuildProject` | 2026-10-28、10-29 | 4024 XAE、4026 XAE、4026 VS2022 | |
| `EnableConfig` | 2026-10-28、10-29 | 4024 XAE、4026 VS2022 | 9~10 步全 success;set-config 偶發 UmRT crash,見上方 #21 |
| `ConnectAds` | 2026-10-28、10-29 | 4026 VS2022 | |
| `ReadVariable` | 2026-10-28 | 4026 VS2022 | |
| `WriteVariable` | 2026-10-28 | 4026 VS2022 | |
| `GetPouCode` | 2026-10-28 | 4026 VS2022 | |
| `WritePouCode` | 2026-10-28、10-29 | 4026 VS2022 | |
| `AddPou` | 2026-10-28、10-29 | 4026 VS2022 | login 中回 `PLC_LOGGED_IN`(10-29) |
| `AddDut` | 2026-10-28、10-29 | 4026 VS2022 | login 中回 `PLC_LOGGED_IN`(10-29) |
| `AddGvl` | 2026-10-28、10-29 | 4026 VS2022 | login 中回 `PLC_LOGGED_IN`;logout 後成功 |
| `AddLibrary` | 2026-10-28、10-29 | 4026 VS2022(registered);4024 XAE(10-29 registered,10-28 自建 client) | 成功 / 不存在(`LIBRARY_ADD_FAILED`)/ 重複(`alreadyPresent`)三條路徑 |
| `ResetSolution` | 2026-10-28 | 4026 VS2022 | |
| `DisconnectIde` | 2026-10-28、10-29 | 4024 XAE、4026 VS2022 | |
| `GetBuildErrors` | 2026-10-28 | 4026 VS2022 | |
| `PlcLogin` | 2026-10-28 | 4026 VS2022 | |
| `PlcLogout` | 2026-10-28、10-29 | 4026 VS2022 | logoutVia treeItem.Logoff |
| `GetProjectTree` | 2026-10-28 | 4026 VS2022 | |
| `GetSymbols` | 2026-10-28 | 4026 VS2022 | |
| `GetIdeInfo` | 2026-10-28 | 4026 VS2022 | |
| `OpenProject` | 2026-10-28 | 4026 VS2022 | 重開同一個 sln,約 6.8 s |
| `CleanProject` | 2026-10-28 | 4026 VS2022 | cleanVerified=true |
| `GetIoTree` | 2026-10-28 | 4026 VS2022 | 該專案 TIID 底下沒有子節點 |
| `GetSystemState` | 2026-10-28 | 4026 VS2022 | |
| `GetPlcState` | 2026-10-28 | 4026 VS2022 | |
| `SetPlcState` | 2026-10-28 | 4026 VS2022 | Stop -> Run |
| `SetSystemState` | 2026-10-28 | 4026 VS2022 | Config、Run->Run 重啟 |
| `DisconnectAds` | 2026-10-28 | 4026 VS2022 | 之後 `ReadVariable` 回 NOT_CONNECTED |
| `WatchVariable` | 2026-10-28 | 4026 VS2022 | 取樣與 Until |
| `SendPlcProgram` | 2026-10-28 | 4026 VS2022 | 程式碼沒改時不下載(downloaded=false),下載後 PLC 停在 Stop |
| `IoScan` | 2026-10-28、10-29 | 4026 VS2022、4024 XAE | Run 模式回 `IO_SCAN_REQUIRES_CONFIG`;Config 模式沒有裝置時 devices=[] 帶 warning |
| `NewTestCase` | 2026-10-29 | 4026 VS2022、4024 XAE | WaitUntil 與只用 WaitMs(回傳帶 warning)都測過 |
| `RunTest` | 2026-10-29 | 4026 VS2022、4024 XAE | Pass / Fail / WaitUntil 逾時;WaitMs-only 結果帶 warning |
| `RunTestCycle` | 2026-10-29 | 4026 VS2022 | 結束後 PLC 在 Stop |
| `RunLifecycle`(複合) | 2026-10-29 | 4026 VS2022 | 帶 Platform,5 步全 success,`data.warning` 為 null |
| `QuickRead`(複合) | 2026-10-28 | 4026 VS2022 | |
| `GetStatus`(複合) | 2026-10-28 | 4026 VS2022 | |
| `GetIdeModalDialog`(複合) | 2026-10-28 | 4026 VS2022 | dialog=null |

### 部分實測(失敗路徑 registered,成功路徑只有自建 client)

| tool | 狀態 |
|---|---|
| `SetVariableLink` | registered tcauto 2026-10-28(4026 VS2022)只測了 PLC 路徑錯 -> `TREEITEM_NOT_FOUND`。**成功路徑只有自建 client 測過**(離線 EK1100 + EL1004),registered 還沒測,要等第 1 期 `CreateChild` 才能建離線 I/O |
| `RemoveVariableLink` | 新 tool。registered tcauto 2026-10-29(4026 VS2022)只測了 `TREEITEM_NOT_FOUND`(`missingEnd` PlcVariable)。**成功路徑只有自建 client 測過**,同上等 `CreateChild` |

### 第 1 期通用 tree tool(task 2.8,7 個)

registered tcauto 實測 2026-10-30 4026 VS2022 XAE 3.1.4026.22,離線(副本 `C:\Temp\Verify-4026-axis`)。逐項紀錄見 [verification/phase1-2.8.md](../openspec/changes/complete-automation-interface/verification/phase1-2.8.md)。

| tool | cmdlet | 狀態 |
|---|---|---|
| `LookupTreeItem` | `Get-TcTreeItem` | 已實測。PathName 區分大小寫;找不到時 hint 列出最近的父節點和它的 children。`childCount` / `children` / `nearestChildren` 只算直接子節點:EtherCAT device 的 `Child(i)` 會連 coupler 底下的 Term 一起回(實測 2026-11-08,4024 BFH-1650 Device 1 原始 ChildCount 9),模組依 PathName 的父路徑排除(#177 / #182) |
| `ProduceXml` | `Get-TcTreeItemXml` | 已實測。`Recursive` 在 Task / PLC folder 上輸出相同(參數說明已改成這個實測結果) |
| `ConsumeXml` | `Set-TcTreeItemXml` | 已實測。改 `TIRT^PlcTask` CycleTime:`verified=true`、備份含 `.TcTTO`、衍生欄位不誤報;錯誤 XML 全部 `XML_MERGE_FAILED` / `TREEITEM_INVALID_VALUE`,沒寫入 |
| `ExportChild` | `Export-TcTreeItem` | 已實測。TIPC 底下的 PLC folder 要用 `.zip` 檔名,`.xti` 會被 XAE 拒絕(實測 2026-10-30 4026 VS2022 僅 PLC folder;其他 TIPC 節點未測);模組只對 PLC folder(601)先擋(`plc-requires-zip`,hint 給 `.zip` 檔名;重測通過)。POU(`TestCam`,602)給 `.xti` 也被 XAE 拒絕、給 `.zip` 成功(重測 2026-10-30 實測) |
| `CreateChild` | `New-TcTreeItem` | 已實測(重測 2026-10-30):TIRT Task(SubType 1)與 TIPC PLC folder(601)都 `verified=true`、`parentUnchanged=true`、有 `childrenAfter`(#1 修正通過) |
| `ImportChild` | `Import-TcTreeItem` | 已實測(重測 2026-10-30):改名匯入 `verified=true`;Name 空白且撞名時 dry-run 回 `TREEITEM_ALREADY_EXISTS` 帶 `expectedName`;XAE 用 .xti 寫死的 `<Name>` 當匯入名稱;PLC folder 的 `.zip` 能匯回(#1、#4 修正通過) |
| `DeleteChild` | `Remove-TcTreeItem` | 已實測(重測 2026-10-30):TIRT 獨立 Task `verified=true`、`.xti` 備份、沒有 `.TcTTO` warning;TIPC PLC folder 預設產生 `.zip` 備份、`verified=true`,該 `.zip` 能用 ImportChild 還原(#2、#3 修正通過) |

#321(待真機驗證):`ExportChild` / `DeleteChild` 的 dialog 掃描上限改成 `ModalScanTimeoutSec`(預設 30 s,原本固定 5 s),改用 strict 掃描，整次呼叫有 145 / 265 s 上限;只有 mock / 單元測試(含 WPF fixture 視窗),還沒在多 PLC Project 的 solution 上用 tcauto MCP 量過實際掃描耗時，也還沒確認 strict 掃描在 VS2022 / XAE Shell 上不會把正常狀態誤判成 `MODAL_SCAN_INCOMPLETE`。呼叫上限(145 / 265 s)之後不再開始經 `Invoke-TcComRetry` 的 COM 呼叫(`CALL_DEADLINE_EXCEEDED`;直接讀節點屬性不受管,#327);ExportChild / DeleteChild 本身是同步 COM,到整次呼叫的 MCP 逾時(180 / 300 s)仍沒回來時回 `BRIDGE_TIMEOUT`,結果未知。

沒測到：`PLC_LOGGED_IN`(UmRT 沒在跑，不能 Login)、DeleteChild 的 `parent-mismatch`、ConsumeXml 的 `repeated-count-mismatch`、有 mapping 節點的 `Reconnect`。

### 第 2 期新 tool(task 3.8,17 個)

registered tcauto 實測 2026-10-31 本機，離線(沒有 Activate / Login):**4026 VS2022**(TwinCAT 3.1.4026.22,副本 `C:\Temp\Verify-4026-axis`)每個 tool 都跑 dry-run(有的話)、實寫、讀回、錯誤路徑;**4024 XAE**(32-bit XAE Shell,專案 3.1.4024.71,副本 `C:\Temp\Verify-4024-bfh`)每個 tool 跑一次成功路徑。逐項紀錄與「發現的問題」P1–P8 見 [verification/phase2-3.8.md](../openspec/changes/complete-automation-interface/verification/phase2-3.8.md)。多數 hint 還有 cmdlet 名稱或 PowerShell 參數寫法，有幾條轉換壞掉(例如 `DryRun=true $false`、`PlcOnly=and`),見 P1。

| tool | cmdlet | 狀態 |
|---|---|---|
| `AddInterface` | `Add-TcInterface` | 已實測(4026、4024)。EXTENDS 讀回正確、.plcproj 讀回 |
| `AddPouMember` | `Add-TcPouMember` | 已實測(4026、4024)。非 PUBLIC 讀回 `METHOD PRIVATE M : BOOL` / `PROPERTY PROTECTED P : INT` / `METHOD INTERNAL ...`;ITF property 的 Get 在建立前就擋 |
| `GetLibraries` | `Get-TcLibraries` | 已實測(4026、4024)。`frozen` 的意思見上方「`frozen` 只代表 .plcproj 有固定版本」 |
| `AddPlaceholder` | `Add-TcLibraryPlaceholder` | 已實測(4026、4024) |
| `RemoveReference` | `Remove-TcLibraryReference` | 已實測(4026、4024)。帶不帶 `#` 都可 |
| `InstallLibrary` | `Install-TcLibrary` | 已實測(4026、4024,只用自己產生的 library;結束時 repository 與開始前相同)。dry-run 不檢查 repository 名稱(P8) |
| `UninstallLibrary` | `Uninstall-TcLibrary` | 已實測(4026、4024)。備份目錄內容正確;把備份目錄手動複製回 repository XAE 不認，要用 InstallLibrary 安裝備份裡的 `.library` 還原。萬用字元防呆已用 registered tcauto 實測(2026-11-01,4026 VS2022 + 本機 UmRT):`Version=*`(dry-run 與 `DryRun=false`)、`LibraryName=Tc2_*`、`Distributor=Beckhoff*` 都回 `LIBRARY_INVALID_ARGUMENT` reason `wildcard`,message / hint 是 MCP 寫法;repository(排除 `cache`)目錄與 SHA-256、`GetLibraries Repository=true` 473 筆前後相同(phase2-3.8-retest.md N6) |
| `FreezePlaceholder` | `Lock-TcLibraryPlaceholder` | 已實測(4026、4024)。單一 placeholder 正確;`All=true` 的改版本(P2、P3)已修並在 2026-11-01 重測通過(釘回有效、隱含 placeholder 跳過),dry-run 預告不準，見上方「`FreezePlaceholder All=true` 可能改掉 library 版本」 |
| `CheckAllObjects` | `Test-TcPlcProject` | 已實測(4026 passed / CHECK_FAILED 兩條;4024 支援，副本本身沒被引用的 FB 有錯，只走到 CHECK_FAILED) |
| `AddPlcTask` | `Add-TcPlcTask` | 已實測(4026、4024)。父節點只多 ChildCount;Priority 超出 XAE 接受範圍會被換成別的值 → 讀回不符、回滾;cycle time 不是 base time 倍數時離線照收、沒警告;沒存檔(P4)已修並在 2026-11-01 重測通過(ResetSolution 後 task 仍在),見上方。線上 CycleCount 沒測 |
| `LinkProgramToTask` | `Add-TcTaskProgram` | 已實測(4026、4024)。650 `parentUnchanged=true` |
| `UnlinkProgramFromTask` | `Remove-TcTaskProgram` | 已實測(4026、4024)。650 的 `.zip` 匯不出("No content in ZIP file."),`.TcTTO` 複製回去 + `ResetSolution` 可還原(task 已存檔的前提下) |
| `ExportPlcOpen` | `Export-TcPlcOpen` | 已實測(4026、4024)。頂層資料夾 selection 讀回 `folder` 正確;**整專案匯出的讀回只列 GVL、ITF method 不列在 members**(P5) |
| `ImportPlcOpen` | `Import-TcPlcOpen` | 已實測(4026 四種 Option + 還原;4024 Rename)。Skip / Rename / None 與 dry-run 一致;`_1` 已存在時 XAE 用 `_2`;**Replace 預告會多報 ITF method 被刪**(P6);PLCopen 備份與 diskOnly 的磁碟檔都能還原;不同資料夾的同名物件 XAE 也當衝突 |
| `GenerateBootProject` | `New-TcBootProject` | 已實測(4026 `TwinCAT OS (x64)`、4024 `TwinCAT RT (x64)`)。boot 檔讀回和實際變動相同，target Boot 目錄不變;只測 `bActivate=false` |
| `SaveAsLibrary` | `Save-TcPlcLibrary` | 已實測(4026、4024)。**會存 .plcproj**,見上方(P7);從沒 build 過的專案沒測 |
| `SaveArchive` | `Save-TcArchive` | 已實測(4026 Solution 回 `ARCHIVE_INCOMPLETE`(Scope 專案)、Configuration 成功;4024 兩種都成功)。"Error creating Archive" 在呼叫期間同步出現;載入 archive 不在範圍內 |

`GetPouCode` / `WritePouCode` 的 task 3.6 新行為:`FB_X.M_Run` 點號寫法(含 `FB_X.P.Set`)與 `Implementation ""` 清空(`cleared=true`)已 registered 實測(2026-10-31 4026 VS2022);`POU_AMBIGUOUS` 與 654 / 655 的 `POU_MEMBER_UNSUPPORTED` 仍只有單元測試(專案裡沒有這種物件，也不能建 654 / 655)。

合計:已實測 63(39 + 第 1 期 7 + 第 2 期 17)+ 部分實測 2(`SetVariableLink`、`RemoveVariableLink`)= 65。

### 未實測 / 只有單元測試

- **`RUNTIME_CRASHED` 提早退出**(`EnableConfig` / `SetSystemState` 偵測到 target 消失就提早回):只有單元測試(`tests/Unit/runtime-crashed.ps1`)。真機要等 UmRT 自然 crash 才能驗證,不能故意 `Stop-Process TcSystemServiceUm` 模擬。
- **`ImportPlcOpen` Replace 後用 `.zip` 還原**:磁碟檔副本複製回去 + `ResetSolution` 已實測可還原 ITF property(2026-10-31 4026 VS2022);`ImportChild` 匯回備份 `.zip` 這條沒測。
- **`GenerateBootProject` solution / project platform 不同時的資料夾**:模組兩個 `_Boot\<platform>\Plc` 都查;XAE 實際寫哪一個沒實測(3.8 的 4026 / 4024 副本兩者都相同)。
- **`AddPlcTask` 線上行為**:cycle time 不是 base time 倍數時 Activate 後怎麼處理、新 task 的 CycleCount 有沒有增加，都要 Activate 才能測，沒測。
- **PLC task 的 CycleCount 線上驗證未實測**(UmRT 的 TcSystemServiceUm 不在，實測 2026-11-01):`AddPlcTask` 只回 verifyHint,沒有用 CycleCount 確認新 task 在跑。
- **`NewTestCase` 給 `WaitUntil` 時回傳不帶 `waitMs`**:只有單元測試。
- **`SetVariableLink` / `RemoveVariableLink` 成功路徑**:registered 未測(見上表)。
- **`NewProject`**:MCP 暫時下架,cmdlet 保留;2026-11-05 在 4024 / 4026.22 實測建專案 + Build 成功(自建 client + registered tcauto),但還沒經過 tcauto 本身(見 #70)。

### 第 3 期新 tool(task 4.6 registered 實測)

設計依據是自建 client 的 probe([phase3-probe.md](../openspec/changes/complete-automation-interface/verification/phase3-probe.md));task 4.6 用 **registered tcauto** 在 4026 VS2022(3.1.4026.22)與 4024 32-bit XAE Shell(3.1.4024.71)+ 本機 UmRT 實測([phase3-4.6.md](../openspec/changes/complete-automation-interface/verification/phase3-4.6.md),2026-11-01)。下表「registered 實測」的 tool 已不只有單元測試。4.6 找到的 B1 / B2 / N2 / N4 已在模組修正，修正後用 registered tcauto 重測 PASS(實測 2026-11-01,e3cf28c,4026 VS2022 + 4024 XAE Shell + 本機 UmRT,phase3-4.6.md「Retest(e3cf28c)」);重測時新發現 N6(移除最後一個 variant 誤報 `VARIANT_VERIFY_FAILED`),已修,並用 registered tcauto 重測 PASS(實測 2026-11-02,見 `SetVariantConfig` 列);N1 / N3 / N5 是測試資料或環境的限制，保留在下表。

| tool | cmdlet | 狀態 / 已知限制 |
|---|---|---|
| `AddNcTask` | `Add-TcNcTask` | registered 實測：只有 `NC_TASK_ALREADY_EXISTS`(兩個副本都已有 task)。從零建 NC task 的成功路徑沒實測，名稱預期加 ` SAF` |
| `AddNcAxis` | `Add-TcNcAxis` | registered 實測(4026 / 4024):建立、同名擋、Simulation encoder、`axisId` = Run 時 `NcToPlc.AxisId`,DcTimeStamp 遞增。只有 Continuous 軸實測;模擬軸「會不會動」沒測(要有 MC_Power / MC_MoveAbsolute 的測試 POU) |
| `SetNcAxisParameter` | `Set-TcNcAxisParameter` | registered 實測：MaxVelocity / Deceleration / Jerk 寫入讀回、DriveType 7 ↔ 5、`NC_INVALID_SUBTYPE`(送出前擋)、矛盾值 warnings。寫入後 `ItemSubTypeName` 空白時的還原路徑沒跑到;`PvParameter` 對 NC 參數的作用不明，不支援依 variant 設參數 |
| `LinkNcAxis` | `Connect-TcNcAxisToPlc` | **B1 已修，registered 實測 2026-11-01(e3cf28c,4026 VS2022 / 4024 XAE Shell)**:4.6 實測時 PLC instance 在真 COM 上列舉不到子節點(`ChildCount 0`),一律 `NC_PLC_VARIABLE_NOT_FOUND`。現在用 `TIRT` 的 task 名稱拼 `<instance>^<task> Inputs` / `Outputs` 直接 lookup;`TIRT` 在真 COM 列舉得到 task 名稱(實測：4026 `PlcTask`、4024 `PlcTask` + `MotionTask`),兩條 link 都取自同一個 task(`PlcTask`),找不到時 `data.triedPaths` 列出試過的 path。實測 link 成功(兩邊 `linked`)、Activate 後 `NcToPlc.AxisId` = 新軸 id;同一對再 link 回 success `alreadyLinked true`(冪等，什麼都不寫);任一端接在別處回 `NC_AXIS_ALREADY_LINKED`(`data.existingLinks`)。**modal rollback 沒在真機觸發過** |
| `AddTcComModule` | `Add-TcComModule` | registered 實測：GUID / TypeName、名稱 ` (TypeName)` 後綴、4024 `_Obj1`。只有 `TcNtpExternalTimeProvider` 在 UmRT 上 Activate 過;**一個 runtime 只能有一個 NTP instance**(4.6 N1,測試資料的限制;第二個 `Register ExternalTime failed, HR=98110708`,XAE 跳 fatal error dialog,實測);其他 module 會不會要授權沒測 |
| `GetTcComParameter` | `Get-TcComModuleParameter` | registered 實測(清單、offline、`Online`)。TIME 的 `value` 是 ms 數字(N2 已修，實測 2026-11-01 e3cf28c 4026 VS2022:`PollInterval` `value 1000`、`rawHex E8030000`;之前 `value` null);`-Online` 走 ModuleManager(要 IDE) |
| `SetTcComParameter` | `Set-TcComModuleParameter` | registered 實測：BOOL / UINT / DINT 寫入讀回、範圍檢查、online 寫入不改專案、`TCCOM_ONLINE_CONFIG_MISMATCH`。TIME 可寫整數 ms 或 `T#5S` 這類 literal(N2 已修，實測 2026-11-01 e3cf28c 4026 VS2022:`T#5S` → `88130000` / 5000、`4321` → `E1100000` / 4321 讀回相符，`T#5s1m` → `TCCOM_PARAM_INVALID_VALUE` 沒寫;只測 offline,online TIME 寫入沒測);其他不支援型別的 hint 已和 message 一致;enum 只收整數;struct / array 不能寫(4.6 N3:4024 的 NTP `ClientEnable` 在 struct `ClientPara` 裡，無法用 tool 關掉);`TCCOM_PARAM_SIZE_MISMATCH` 在真機觸發不了 |
| `SetTcComContext` | `Set-TcComModuleContext` | registered 實測(Context Id 1 ← PlcTask、ContextId 0 擋) |
| `GetVariants` | `Get-TcProjectVariants` | registered 實測(4026 空字串、4024 `$null` 都當成沒有 variant)。真 COM 的「讀取失敗」觸發不了 |
| `SetVariantConfig` | `Set-TcProjectVariantConfig` | registered 實測(新增 / 移除 / group、備份 `.tsproj`)。「未知節點保留」只有單元測試;備份只複製 DTE / `.sln` 決定的那一個 `.tsproj`(B2 已修，實測 2026-11-01 e3cf28c 4026 VS2022:資料夾有 3 個 `.tsproj`,`backupFiles` 只有 1 個);**N6 已修,已實測**:移除最後一個 variant 時寫入 `<ProjectVariants></ProjectVariants>`,XAE 讀回空字串(實測 2026-11-01 4026 VS2022,phase3-4.6.md Retest),舊版逐字比對文件而誤報 `VARIANT_VERIFY_FAILED`(variant 實際已移除)。現在讀回改比語意:variant 清單、group 清單(名稱與成員),再比其餘內容(未知節點,review S6);`''` / `$null` 和空的 `<ProjectVariants/>` 都算「沒有 variant、沒有 group」。不同的部分列在 `data.verifyDifferences`(`variants` / `groups` / `document`)。修正後用 registered tcauto 重測 PASS(實測 2026-11-02,4026 VS2022 + 本機 UmRT,phase3-4.6.md「N6 Retest」):移除最後一個 variant 回 success、`verified true`,XAE 仍讀回 `configXml ""`;同一 group 兩個 variant 依序移到 0,group 一起刪掉並回 success(warning「group ... is removed」);item 層的 `PvDisable` / `PvParameter` 不在範圍內 |
| `SwitchVariant` | `Set-TcCurrentVariant` | registered 實測(大小寫擋、`[Group1]` → `EnableConfig` `VARIANT_GROUP_ACTIVE`)。group 狀態下 Activate 會不會真的寫進 target 沒確認(probe 第 18 題),模組一律擋 |
| `SetIndependentFile` | `Set-TcIndependentFile` | registered 實測：NC 軸 / TcCOM / PLC(4026)、I/O device(4024)的 `.xti` 與 `.tsproj` 參照;PlcTask `INDEPENDENT_FILE_UNSUPPORTED`。**B2 已修，registered 實測 2026-11-01(e3cf28c,4026 VS2022,副本原樣 3 個 `.tsproj`)**:要存的 `.tsproj` 依序取自 DTE 專案 `FullName`、`.sln` 參照、資料夾掃描(`data.tsprojSource`);NC 軸 Enabled=true / false 都成功,`tsprojSource dte`,`.xti` 出現 / 消失、`.tsproj` `<Axis File=.../>` 跟著增減。真 COM 上 DTE `Solution.Projects` 的 `FullName` 是 `.tsproj` 完整長檔名，但大小寫照 DTE 自己的寫法(`C:\temp\...`,磁碟是 `C:\Temp`),不是 8.3(自建唯讀 COM 讀取，不是 registered tool);4024 的 `tsprojSource` 沒重測;`Get-TcTreeItem` 沒有 `saveInOwnFile` 欄位;「Enable Multiple Files」全域選項的影響沒查 |
| `GetAdsRoutes` | `Get-TcAdsRoutes` | registered 實測(target = UmRT 與本機)。只看得到目前 target 的 route 表 |
| `FindAdsTargets` | `Find-TcAdsTarget` | registered 實測(`ROUTE_SEARCH_REQUIRES_LOCAL_TARGET`;本機約 4.1 s)。本機搜尋一台都沒找到，原因(防火牆 / UmRT 不回 broadcast)沒查 |
| `AddAdsRoute` | `Add-TcAdsRoute` | registered 只實測 dry-run 與參數檢查(`ROUTE_PASSWORD_MISSING`、`PasswordEnv` 名稱 `INVALID_PARAMS`、ProjectRoute dry-run);`ROUTE_PASSWORD_MISSING` 的 message 不再出現 PowerShell 才有的 `-Password`(4.6 N4 已修，實測 2026-11-01 e3cf28c 4026 VS2022 registered dry-run:message「AddRoute needs a password source: PasswordEnv names the environment variable ...」,hint 是 MCP 寫法);**AddRoute / AddProjectRoute 沒送過**(沒有第二台 target);`NoEncryption` 的語意、static / temporary 選項、是否要先 BroadcastSearch 都不明 |
| 刪除 ADS route | — | **不支援**:AI 不能刪 route,要改 StaticRoutes.xml 並重啟 TwinCAT service(會停掉本機 UmRT)。路徑:XAR `C:\Program Files (x86)\Beckhoff\TwinCAT\3.1\Target\StaticRoutes.xml`(要 admin);UmRT `C:\ProgramData\Beckhoff\TwinCAT\3.1\Runtimes\<name>\3.1\Target\StaticRoutes.xml`(probe 第 26 題)。做法見 troubleshooting「ADS route」 |
| 密碼遮罩 | 通用 tree tool / 備份 | 只有單元測試。比對元素 / attribute 名稱 `*Password` / `*Pwd`;`TISY`(LogonPassword)在 4026.22 / 4024.71 都 `TREEITEM_NOT_FOUND`(4.6 N5),真機的密碼欄位在哪個節點不知道;AddRoute 之後 TIRR 會不會讀回密碼沒實測 |
| `EnableConfig` / `GenerateBootProject` 的 variant boot 目錄(#89) | `Enable-TcConfig` / `New-TcBootProject` | registered 實測(4026 / 4024):Variant1 → Build → `EnableConfig Force=true` → Run,bootPackage 比對 `_Boot\Variant1\<platform>`;`GenerateBootProject` 讀回 `_Boot\Variant1\<platform>\Plc` |

### Build 窗格的 `warning:` 只驗過英文(zh-TW VS2022、英文 XAE 4024)

- **現象**:`BuildProject` 的 `data.warningLines` 靠 compiler 輸出的英文 `warning:` 比對(在行首、`)` + `:` 之後、或 ` :` 之後;不要求編譯代碼,4024 XAE 的 `MAIN.TcPOU(41) : warning: The code 'LT_Read;` 沒有代碼)。實測 2026-11-09:zh-TW VS2022(4026)與英文 XAE 4024 都輸出英文 `warning:`,周圍的 UI 行(`組建: 成功或已更新`)才有翻譯;其他語言沒驗證過,可能漏抓。
- **繞過**:警告數量以 `data.warnings` / `data.warningItems`(Error List)為準,`warningLines` 當補充;`data.buildPaneMessages` 有整份窗格(最後 400 行 / 32000 字元)可自己看。
