# PR #355 第十一輪 REPORT（0fb6b45，UmRT_Default）

- 派工：Dev-G16 msg_ccdc438ef8fb
- 線：UmRT_Default 199.5.42.250.1.1（local-umrt）
- 副本：C:\T\t339v（沿用 r10 探針，另加 PRG_DeclWidth／PRG_DeclWidthN 量宣告表欄寬；原檔在 r11\pre）
- tcAuto：0fb6b45d64e5（CI run 48717013739 綠），收尾換回 d1b266847521
- IDE：41636（ConnectIde 自己開，ownedBySession=true）

## 結論

這輪改的都有驗到，都 PASS：

- `_Probe(sShort => sShort)` 現在回 pou-output-line，r10 回 pou-line 的問題修好了。
- 宣告表被截時回 fallbackFrom=declaration-value-cut。
- 不在畫面內回 VALUE_NOT_IN_VIEW，hint 沒有 DTE 字樣。
- 量測常數跟實測差約 4 px。

剩下一個問題：宣告表 Value 欄的截斷門檻工具抓太保守。工具判「約 5 字」就算截斷，實際上字串含引號 7 字、數字 6 位都還完整。結果是 sC、sD、n6 明明看得到，工具卻說看不到。

## 步驟

| 步 | 結果 | 細節 |
|---|---|---|
| ReloadRuntime 0fb6b45 | PASS | runtime.commit 0fb6b45d64e5 |
| ConnectIde | PASS | IDE 41636 可見，MSL adjusted=true／80，129.1 s |
| Build | PASS | 第 1 次 MODAL_SCAN_INCOMPLETE（dialog=null，處理一次），第 2 次 0 error／145 warn |
| SetTarget | PASS | local-umrt，OS(x64) |
| EnableConfig TimeoutSec=180 Force | PASS | 05:21:58–05:22:45Z，851／852／853 Run，無 crash |
| CaptureOnlineView p0–p7 | 見下表 | |
| ReadVariable | PASS | 05:24:09Z aN[1]=12345、sShort='ABCDEFGHIJKLMNOPQRSTUVWXYZ0123'，跟截圖一致 |
| DisconnectIde Quit | PASS | 05:25:08–18Z，modalScanRetried=false、budget 5、無 MODAL_SCAN；restored=true、sha256Match=true |
| 自算 .opt SHA | PASS | 47D3199187F5E52DA70031536854869686EB4707C32F0EB2C9B701DF6563920A，18690 bytes，同開跑前 |
| SetSystemState Config | PASS | 讀回 Config |
| ReloadRuntime d1b2668 | PASS | current.commit d1b266847521 |

## CaptureOnlineView

| # | 路徑 | 回傳 | 判定 |
|---|---|---|---|
| p0 | aN[1]（未 ConnectAds） | NOT_CONNECTED | PASS |
| p1 | sShort | success，pou-output-line，line 1；fallbackFrom=declaration-value-cut（宣告表約 5 字）；settled，frames 4 | PASS |
| p2 | aS[1] | success，pou-output-line，line 5，30 字 | PASS |
| p3 | aN[1] | success，line 7，12345；sameImageAs p2 | PASS |
| p4 | aS[2] | VALUE_NOT_IN_VIEW／output-truncated（260 字，顯示 80），hint 無 DTE | PASS |
| p5 | aF[1] | VALUE_NOT_IN_VIEW／output-not-comparable，hint 無 DTE | PASS |
| p6 | sA–sE（宣告表字串） | 工具判 sA、sB 在畫面；sC–sE 判 declaration-value-cut | 太保守：圖上 sC 'ABCD'、sD 'ABCDE' 完整，sE 才被截成 'ABCD...'；frames 28／9936 ms，接近 10 s 上限 |
| p7 | n5–n7（宣告表數字） | 工具判只有 n5 在畫面 | 太保守：圖上 n6 123456 完整，n7 才被截成 '1234...'；frames 12／4249 ms |

## 量測（100%）

細節：r11\measure.md

| 項目 | 實測 | 工具常數 |
|---|---|---|
| 字寬 | 9.0 | 9.0 |
| STRING 框寬 | 671（跟宣告 STRING(80) 走，不跟值長度） | 7.983×80+35 = 673.6 |
| aS[1] 右緣 | 截圖 1667（+1 邊框） | 自算約 1672，差約 4 px |
| 宣告表 Value 欄 | 字串最多 7 字含引號、數字最多 6 位；x 約 1870–1928 | 約 5 |
| Solution Explorer | 收合（auto-hide，左條約 20 px，編輯器左緣約 x 50） | |

工具回傳沒有估值欄位，右緣估值是我拿常數自己算的。

## 工具問題

1. 宣告表截斷門檻太保守（約 5），實際字串 7 字含引號、數字 6 位才截。會把看得到的值判成看不到。
2. p6 settle 用了 9936 ms，貼近 10 s 上限，宣告表變數多的 POU 可能逾時。
3. 回傳沒有右緣估值欄位，沒法直接對工具的計算結果。

## 收尾

- IDE 41636 已 Quit（行程不在）。
- Default 回 Config。
- tcAuto 換回 d1b266847521。
- TcSystemServiceUm 前後都是 13784／66680／76240，沒變；沒有 TcXaeShell／devenv。
- C:\T\t339v 留著（含探針）。

## 證據

- C:\Temp\tcauto-355-verify\r11\（steps.log、shots、measure.md）
- fork lance-team/evidence：evidence/355-0fb6b45/r11/
