# tcAuto PR #355 第七輪：探針 POU 補 `=>` 成功截圖

- 專案：Lance0901/AI-TwinCAT-Skill（tcAuto）PR #355，head f2699dd（不合併）
- 派工：Dev-G16 msg_f7f13d0f243c
- 線：UmRT_Default 199.5.42.250.1.1
- 副本：C:\T\t339v（sln C:\T\t339v\ScienTech-Polar2\ScienTech-Polar2.sln）
- tcAuto：跑時 f2699ddffc81，跑完換回 d1b266847521（ReloadRuntime 讀回）
- 日期：2026-12-11

## 結論

**沒做完，停在第 3 步。** 調 255 和還原 .opt 這輪再確認一次有效；探針 POU 只加成 FB，加 PRG 時 AddPou 連兩次 MODAL_SCAN_INCOMPLETE（dialog=null），依規則停手。`=>` 成功截圖仍沒拿到，失敗 case 也沒跑。

## 各步結果

| 步驟 | 結果 | 說明 |
|---|---|---|
| 1 記 .opt SHA、備份 | PASS | 47D31991…920A，18690 bytes，r7\opt.bak |
| 2 ConnectIde | PASS | IDE 82772（自己開、可見、ownedBySession=true），connectSec 92.3；adjusted=true、value 255、previousValue null；IDE 開著時 .opt 變 4B0BEC04…F3FA |
| 3 加探針 POU | 只做一半 | FB_InlineProbe 加好（第一次 MODAL_SCAN，重掃 dialog=null 後重跑成功）；PRG_InlineProbe 重掃後重跑仍 MODAL_SCAN_INCOMPLETE → 停 |
| 4 SetTarget／Build／EnableConfig／登入 | NOT RUN | |
| 5 CaptureOnlineView 四行 | NOT RUN | |
| 6 DisconnectIde Quit | PASS | 約 7.6 s，modalScanRetried=false；restored=true、sha256Match=true；自算 SHA 47D31991…920A 一致 |
| 7 收尾 | PASS | 見下 |

## 卡住的地方

- AddPou 第一段 modal 掃描只給 5 s，這個大 solution 的可見 IDE 一次 UIA 掃描要 19–21 s（GetIdeModalDialog 實測 21130 ms、19358 ms）。
- AddPou 沒有 ModalScanTimeoutSec，也沒有像 BuildProject／DisconnectIde 那樣的第二段掃描，所以只要 IDE 掃得慢就一定擋。
- 停手當下 CPU 29%，機上只有 IDE 82772，畫面沒有對話框（stop-addpou-modalscan.png）。
- 根因是推測：同一個 IDE 的 FB 那次重跑過了、PRG 那次沒過，差在哪沒查。
- 建議：AddPou（和其他會先掃 modal 的編輯類工具）加 ModalScanTimeoutSec 或兩段掃描，比照 BuildProject。

## output-not-adjusted

這輪不驗：已用單元測試覆蓋（online-screenshot-333 I2／L3、monitoring-opt-340 M4，CI run 48698647023 success）。

## 收尾

- IDE 82772 已 Quit，機上沒有 TcXaeShell／devenv。
- .opt 由工具還原，自算 SHA 對回原檔，沒用到 opt.bak。
- Default 這輪沒 Activate，讀回 Config。
- tcAuto 換回 d1b266847521。
- TcSystemServiceUm／TcMcGst PID 前後相同（Default 76240／96556、AI1 13784／53444、AI2 66680／105320、殘留 TcMcGst 6056）。
- C:\T\t339v 留著；**已含 FB_InlineProbe**（plcproj 和 FB_InlineProbe.TcPOU 已存檔；宣告是 WritePouCode 寫的，有沒有存進檔案沒另外確認）。下一輪要用這個副本，先決定保留或重新匯出。
- 開跑前四件事（Default／t339v／f2699dd／IDE 82772）的 status 送不出去：handoff 還沒回之前，Orca 擋 send --type status。內容存在 r7\status.md。

## 證據（C:\Temp\tcauto-355-verify\r7\）

- stop-addpou-modalscan.png：停手時 IDE 82772 視窗（PrintWindow）
- connect1.json：ConnectIde 回傳
- addpou-log.txt：AddPou／GetIdeModalDialog 時間軸
- disconnect.txt：DisconnectIde 回傳、還原、收尾讀回
- sha-step1／2／3.txt、pids-before／after.txt、status.md
