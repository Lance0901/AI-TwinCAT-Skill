# PR #355 第十二輪 REPORT（0d773ec，UmRT_Default）

- 派工：Dev-G16 msg_1d1e12a692aa
- 線：UmRT_Default 199.5.42.250.1.1（local-umrt）
- 副本：C:\T\t339v（沿用 r11 探針）
- tcAuto：0d773ecd6e53（CI run 48723714862 綠），收尾換回 d1b266847521
- IDE：44628（ConnectIde 自己開，ownedBySession=true）

## 結論

這輪改的兩件事都 PASS：

- 宣告表截斷門檻：sA–sD（含引號 4–7 字）、n5／n6（5／6 位）都判在畫面內；sE（8 字）、n7（7 位）判 declaration-value-cut。跟 r11 圖上實際截斷的位置一致，r11 的「太保守」修好了。
- estimatedValueRightPx：aS[1] 2070、sShort 2079。Solution Explorer 收起，實測右緣 1667／1676，差 403，比預期約 397 多 6 px（就是 r11 量到的常數誤差）。

另外：sA–sE 連拍兩次結果相同；sShort 仍回 pou-output-line 並帶 fallbackFrom；.opt 還原一致；Quit 沒被 MODAL_SCAN 擋。

要回報：ConnectIde 期間出現一個不是我的 devenv 7644（`devenv.exe -Embedding`，14:04:31 起，父行程 svchost 1952），沒動它。

## 步驟

| 步 | 結果 | 細節 |
|---|---|---|
| ReloadRuntime 0d773ec | PASS | runtime.commit 0d773ecd6e53 |
| ConnectIde | PASS | 14:05，IDE 44628 可見，59 s，MSL adjusted=true／80 |
| Build | PASS | 第 1 次 ERRORLIST_NOT_SETTLED（count-unstable，65.5 s），第 2 次 0 error／0 warn，16.2 s |
| SetTarget | PASS | 不帶參數回 PLATFORM_UNKNOWN 0x702；帶 NoPlatformSwitch=true 過 |
| EnableConfig TimeoutSec=180 | PASS | 14:09:04–14:09:50，851／852／853 Run，boot 8 檔一致，無 dialog、無 crash；warning：platform check skipped |
| ConnectAds | PASS | 851 Run |
| CaptureOnlineView ×5 | 見下表 | |
| ReadVariable | PASS | aN[1]=12345（DINT）、sShort='ABCDEFGHIJKLMNOPQRSTUVWXYZ0123'（STRING(80)），跟圖一致 |
| DisconnectIde Quit | PASS | modalScanRetried=false、budget 5、無 MODAL_SCAN；restored=true、sha256Match=true |
| 自算 .opt SHA | PASS | 47D3199187F5E52DA70031536854869686EB4707C32F0EB2C9B701DF6563920A，18690 bytes，同開跑前 |
| SetSystemState Config | PASS | 14:11:26 Run→Config |
| ReloadRuntime d1b2668 | PASS | current.commit d1b266847521 |

## CaptureOnlineView

全部 success、view=Pou、foregroundTouched=false、MSL 80、unchangedAcrossShot=true。

| # | 路徑 | 回傳 | settled／frames／ms | 判定 |
|---|---|---|---|---|
| c1 | sA–sE | sA–sD pou-declaration inView（4／5／6／7 字）；sE declaration-value-cut（顯示 8 字、欄寬含引號 7）；variablesInView=false | true／4／1106 | PASS |
| c2 | sA–sE 第二次 | 同 c1；lastChange=null | true／4／1154 | PASS，兩次一致 |
| c3 | n5–n7 | n5、n6 inView；n7 declaration-value-cut（顯示 7、欄寬 6） | true／4／1211 | PASS |
| c4 | aS[1] | pou-output-line line 5，30 字，estimatedValueRightPx=2070，無 fallbackFrom | true／5／2085 | PASS |
| c5 | sShort | pou-output-line line 1，estimatedValueRightPx=2079，fallbackFrom=declaration-value-cut（32 字對 7） | true／10／3685 | PASS |

r11 的宣告表 settle 9936 ms，這輪 c1 只要 1106 ms。

## 量測（100%）

細節：r12\measure.md

| 項目 | 實測 | 工具 |
|---|---|---|
| Solution Explorer | 收起（auto-hide） | 起點固定 524 |
| aS[1] 右緣 | 1667 | 2070（差 403） |
| sShort 右緣 | 1676 | 2079（差 403） |

預期偏大約 397（524−127），實際 403，多 6 px。

## 工具問題

1. Build 第 1 次回 ERRORLIST_NOT_SETTLED（count-unstable），重跑就過。不是 MODAL_SCAN。
2. SetTarget 在 UmRT 上不帶參數回 PLATFORM_UNKNOWN 0x702，要帶 NoPlatformSwitch=true。
3. estimatedValueRightPx 常數誤差約 6 px（偏大），對「在不在畫面內」的判斷影響不大。
4. 每次截圖都多產一張 -watch1.png，沒當證據用。

## 收尾

- IDE 44628 已 Quit（行程不在）。
- Default 回 Config。
- tcAuto 換回 d1b266847521。
- TcSystemServiceUm 前後都是 13784（AI1）／66680（AI2）／76240（Default），沒變。
- 不明 devenv 7644（-Embedding，14:04:31，父 svchost 1952）：開跑前沒有，不是我記的 PID，沒收。
- C:\T\t339v 留著（含探針）。

## 證據

- C:\Temp\tcauto-355-verify\r12\（steps.log、c1–c5 png、measure.md）
- fork lance-team/evidence：evidence/355-0d773ec/r12/
