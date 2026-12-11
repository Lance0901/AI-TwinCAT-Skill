# PR #355 第十輪 REPORT（f403956，UmRT_Default）

- 派工：Dev-G16 msg_eea8fec8e94b
- 線：UmRT_Default 199.5.42.250.1.1（local-umrt）
- 副本：C:\T\t339v（PRG_InlineProbe 改成 8 行 `=>`，宣告 s1～s8；前後檔在 r10\pre、r10\post）
- tcAuto：f403956a4899（CI run 48710296652 綠），收尾換回 d1b266847521
- IDE：94040（ConnectIde 自己開，ownedBySession=true）

## 結論

三個修正裡，NOT_CONNECTED 和 MonitoringStringLength=80 有驗到並 PASS；declaration-value-cut 和 output-off-screen 這輪都沒有被觸發，只能算沒驗到。

- NOT_CONNECTED：沒連 ADS 先截圖，回 NOT_CONNECTED，沒開任何視窗。PASS。
- MSL 80：ConnectIde adjusted=true、值 80；aS[2]（260 字）回 output-truncated「editor shows first 80」；aF[1] 回 output-not-comparable。PASS。
- declaration-value-cut：sShort 這張圖上宣告表 Value 欄確實是 `'ABCD...`，但工具這次改用實作區第 1 行當佐證（kind=pou-line，值完整），回傳沒有 declaration-value-cut 字樣。工具有避開被截的宣告表，但沒法證明「只有宣告表能佐證時會回 declaration-value-cut」。
- output-off-screen：=> 右框右緣最遠 2075 px，編輯器右緣 2560，空 485 px，沒有超出，所以沒觸發。

## 步驟

| 步 | 結果 | 細節 |
|---|---|---|
| ReloadRuntime f403956 | PASS | GetStatus runtime.commit f403956a4899 |
| ConnectIde | PASS | IDE 94040 可見，MSL adjusted=true／80，原 .opt SHA 47D31991…920A |
| Build | PASS | 0 error／145 warn |
| SetTarget | PASS | local-umrt，OS(x64)，platformChanged=false |
| EnableConfig TimeoutSec=180 | PASS | 04:24:39–04:25:28Z，851／852／853 Run，無 crash |
| CaptureOnlineView ×6 | 見下表 | |
| ReadVariable | PASS | aN[1]=12345、sShort='ABCDEFGHIJKLMNOPQRSTUVWXYZ0123'（STRING(80)），跟截圖一致 |
| SetSystemState Config | PASS | 讀回 Config，held |
| DisconnectIde Quit | PASS | restored=true、sha256Match=true；modalScanRetried=false |
| 自算 .opt SHA | PASS | 47D3199187F5E52DA70031536854869686EB4707C32F0EB2C9B701DF6563920A，18690 bytes |
| ReloadRuntime d1b2668 | PASS | current.commit d1b266847521 |

## CaptureOnlineView

| # | 路徑 | success | reason／kind | 判定 |
|---|---|---|---|---|
| p0 | aN[1]（未 ConnectAds） | false | NOT_CONNECTED | PASS |
| p1 | aS[1] | true | pou-output-line，line 5，30 字，settled，frames 5 | PASS |
| p2 | aS[2] | false | ONLINE_VIEW_FAILED／output-truncated（260 字，只顯示 80），沒出圖 | PASS（錯誤碼有問題，見下） |
| p3 | aN[1] | true | pou-output-line，line 7，12345 | PASS |
| p4 | aF[1] | false | ONLINE_VIEW_FAILED／output-not-comparable（LREAL 被四捨五入），沒出圖 | PASS |
| p5 | sShort | true | **pou-line**（不是 pou-output-line），line 1，值完整 | declaration-value-cut 沒觸發 |

細節：r10\cap-log.md

## 量測（p5 圖，100% 縮放）

| 項目 | 實測 | 工具用值 | 判斷 |
|---|---|---|---|
| 程式碼字寬 | 9.0 px | 8.8 | 偏小 0.2 px，長行會累積誤差（100 字差 20 px） |
| 文字起點 x | 絕對 524（相對編輯器左緣 76） | 127 | 對不上，原點不明 |
| STRING 框寬 | 673 px（含邊框） | 約 658 | 偏小 15 px |
| => 右框右緣 | 2075（相對 1627） | 約 1619 | 偏小 8 px |
| 宣告表 s1～s8 截斷起點 | 量不到 | 5 | s1～s8 不在宣告表可見範圍；規則不准 GUI 捲動 |
| 捲軸 | 宣告表捲軸約 21 px；程式碼窗格無捲軸 | 預留 60 | 夠 |

裁切圖：r10\crop\m1～m6；數字：r10\measure.md

估算整體偏小約 8 px，在 60 px 預留內；但起點 127 對不上任何原點，建議 worker 確認這個值的定義。

## 工具問題

1. p2／p4 的 error.code 是 ONLINE_VIEW_FAILED，hint 文字講「DTE 打不開視窗」，跟 reason（output-truncated／output-not-comparable）不符，會讓人查錯方向。
2. p5 line 1 `_Probe(sShort => sShort)` 也是 => 輸出行，kind 卻回 pou-line，不是 pou-output-line；不確定是刻意（宣告名與輸出名相同）還是判斷錯。

## 收尾

- IDE 94040 已 Quit（行程不在）。
- Default 回 Config。
- tcAuto 換回 d1b266847521。
- TcSystemServiceUm 前後都是 13784／66680／76240，沒變。
- C:\T\t339v 留著（含 r10 探針）。

## 證據

- C:\Temp\tcauto-355-verify\r10\
- fork lance-team/evidence：evidence/355-f403956/r10/
