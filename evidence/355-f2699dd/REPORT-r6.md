# tcAuto #355 第六輪：f2699dd 自動調 MonitoringStringLength（G16 UmRT_Default）

- PR：https://github.com/Lance0901/AI-TwinCAT-Skill/pull/355，測試用 PR 版 runtime（head f2699ddffc81）；PR 沒動、沒合併
- 派工：Dev-G16 msg_68b8e25563da（停手版已回 msg_f870225409df）；重跑 msg_25dd7ea234e7（Lance-GM 同意獨佔 Default 的 IDE）
- 線：UmRT_Default 199.5.42.250.1.1（local-umrt）
- 副本：C:\T\t339v（sln C:\T\t339v\ScienTech-Polar2\ScienTech-Polar2.sln）
- IDE：TcXaeShell 60200，自己開的可見 IDE（ownedBySession=true，connectSec 128.9）
- 時間：2026-12-11 10:54–11:10（+08）

## 結論

- **調整與還原有效。** tcAuto 自己開 IDE 時把 MonitoringStringLength 設成 255（adjusted=true），DisconnectIde Quit 後把 .opt 還原，SHA256 對回原檔 47D31991…920A，我自己重算一致。
- **截圖沒拿到。** CaptureOnlineView 拍 MAIN 第 1 行 `=>` 的 UtcDateTime 三次都回 ONLINE_VIEW_FAILED（output-changed-across-shot）。這個值含毫秒、每讀都變，工具依設計拒絕。工具已認得長度 255、值長 17，判斷本身正確。MAIN 其他 `=>` 都是 struct，沒有不會變的純量可改拍。
- **第 4 步（adjusted=false → output-not-adjusted）做不出。** IDE 開著時再 ConnectIde，工具綁回同一個 60200，沿用「這個 pid 是我開的」紀錄，回 adjusted=true。要做出 false 只能開第二個 IDE 或手改 .opt，spec 都禁止。

## 逐點

| # | 步驟 | 結果 | 證據／數值 |
|---|---|---|---|
| 1 | 開工前沒有 IDE、記 .opt SHA、備份 | PASS | pids-before-rerun.txt 無 TcXaeShell／devenv；sha-step1.txt 47D31991…920A，18690 bytes；r6\opt.bak |
| 2a | ConnectIde 調成 255 | PASS | connect1.json：adjusted=true、value 255、previousValue null、originalSha256 47D31991…920A |
| 2b | IDE 開著時 .opt | 已改 | sha-step2.txt：4B0BEC04…F3FA，18864 bytes |
| 2c | SetTarget → Build → EnableConfig → ConnectAds 851 | PASS | Build 0 error／145 warn；EnableConfig TimeoutSec=180，851／852／853 Run，沒 crash |
| 2d | CaptureOnlineView View=Pou，MAIN 第 1 行 `=>` UtcDateTime | **FAIL（值跳動，工具拒絕）** | 見表下 |
| 2e | ReadVariable 對值 | 有讀 | seq 9：MAIN._SystemContext.UtcDateTime = "20261211030321505"，STRING(20)，17 字元 |
| 3 | DisconnectIde Quit=true → 還原 | PASS | disconnect3.txt：restored=true、sha256Match=true；自算 sha-step3.txt 47D31991…920A，18690 bytes |
| 4 | adjusted=false → output-not-adjusted | **做不出** | connect2-and-capture3.txt，原因見下 |
| 5 | 收尾 | 完成 | 見「收尾狀態」 |

**2d 細節**

- seq 6、7：ONLINE_VIEW_FAILED，output-changed-across-shot。
- seq 8：漏帶 PlcProjectPath，回 PLC_PROJECT_AMBIGUOUS（機上有 3 個 PLC）。
- seq 10：帶 PlcProjectPath=ScienTech_Polar2，仍是 output-changed-across-shot。
- 錯誤原文：

```
No evidence image: after the shot none of the 1 path(s) shows its value: MAIN._SystemContext.UtcDateTime (output-changed-across-shot: the value read before and after the shot differs, so the inline value on the right of => in MAIN.TcPOU line 1 cannot be matched to it).
```

- pathViews：kind pou-output-line、line 1、inView false、valueLength 17、monitoringStringLength 255、visibleImplementationLines 30。
- 工具在拍照前後各讀一次值，兩次不同就不交圖，所以沒有留下任何圖。
- spec 說可改用不會變的純量，但 MAIN 其他 `=>` 都是 struct，沒有可改拍的。

**第 4 步做不出的原因**

- seq 11：IDE 60200 還開著時 ConnectIde NoLaunch，selectedBy solution-match、pidSource known-pid、ownedBySession true、connectSec 1.3。
- 回 adjusted=true、255，reason："raised when TcAuto launched this IDE earlier (record of this pid); restored after it exits"。
- monitoringOptRecovery：action pending，ideProcessId 60200，ownerProcessId 70632，"the IDE it was made for (pid 60200) still runs; restored after it exits"。
- 同一個 session 重連同一個 pid，工具不會回 adjusted=false。要拿到 false，得開第二個 IDE（IDE A 開著時）或先手改 .opt，spec 都不准，所以沒跑那次截圖。

## 流程備註

- 第一次開工（10:40–10:45）因不明 devenv 86660 停手，已回 msg_f870225409df；那個 devenv 收掉後從第 1 步重來。
- f2699dd 裝在 runtime\f2699ddffc81（install.log）；current.json 換過去後 ReloadRuntime，GetStatus 讀回 commit f2699dd 才開 IDE。
- Activate 前要送的 status 留在 r6\status-pre-activate.txt。
- 沒寫任何 PLC 值；只 ReadVariable 純量，沒讀 struct 路徑；截圖只用 CaptureOnlineView；沒用 DTE／COM／raw ADS／GUI。
- DisconnectIde Quit 約 10 s，modalScanRetried=false，沒卡 MODAL_SCAN。

## 各線 PID

| 線 | 前（pids-before-rerun） | 後（pids-after.txt） |
|---|---|---|
| Default 199.5 | TcSystemServiceUm 76240／TcMcGst 33816 | 76240／TcMcGst 96556（11:05:07 起，切 Config 時 UmRT 自己重起的子行程，跟前幾輪一樣） |
| AI1 199.6 | 13784／53444 | 13784／53444 |
| AI2 199.7 | 66680／105320 | 66680／105320 |
| AI3 199.8 | 停 | 停 |
| 其他 | TcMcGst 6056（11-26 起，不是我的，沒動） | 同 |

IDE 60200 已 Quit，機上沒有 TcXaeShell／devenv。

## 收尾狀態

- .opt：工具已還原，SHA256 47D3199187F5E52DA70031536854869686EB4707C32F0EB2C9B701DF6563920A，對回原檔，不需要用 opt.bak。
- Default：SetSystemState seq 13 Run → Config；GetSystemState seq 14 讀回 Config。
- tcauto：current.json 換回 d1b266847521，ReloadRuntime 讀回 commit d1b266847521567aa5c56abe00a691d55ca15301。
- 副本 C:\T\t339v 留著。
- 證據：C:\Temp\tcauto-355-verify\r6\，同時推到 fork Lance0901 lance-team/evidence 的 evidence/355-f2699dd/
  - connect1.json
  - connect2-and-capture3.txt
  - disconnect3.txt
  - sha-step1.txt、sha-step2.txt、sha-step3.txt
  - pids-before-rerun.txt、pids-after.txt
  - 沒有圖（CaptureOnlineView 沒交圖）
