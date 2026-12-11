# tcAuto PR #355 第八輪：先在磁碟上加探針 PRG 再跑

- 專案：Lance0901/AI-TwinCAT-Skill（tcAuto）PR #355，head f2699dd（不合併）
- 派工：Dev-G16 msg_b9ed71a2b9cd
- 線：UmRT_Default 199.5.42.250.1.1
- 副本：C:\T\t339v（sln C:\T\t339v\ScienTech-Polar2\ScienTech-Polar2.sln）
- tcAuto：跑的時候是 f2699ddffc81，跑完已換回 d1b266847521（ReloadRuntime 讀回確認）
- 日期：2026-12-11

## 結論

**流程全部跑通，sShort／nValue 截圖成功、圖上的值是完整的。** 但兩個預期的失敗 case 沒有觸發：sLong 沒回 output-truncated，fValue 沒回 output-not-comparable。

原因是四個都是 PRG 第一層變數，tcAuto 直接拿宣告表來佐證（pathViews kind=pou-declaration、reason=null），根本沒走 `=>` 那條判斷。所以 `=>` 的 reason 邏輯這輪等於沒驗到。另外，宣告表 Value 欄太窄，sShort 在那欄只看得到 `'ABCD...`；工具卻還是判 inView=true。

## 改了哪些檔（只在 IDE 沒開時改，沒推任何 repo）

| 檔案 | 改動 | 改前 |
|---|---|---|
| ScienTech_Polar2\PRG_InlineProbe.TcPOU | 新增。PROGRAM 內有 `_Probe : FB_InlineProbe` 和 sShort STRING(80)、sLong STRING(300)、nValue DINT、fValue LREAL；實作四行 `_Probe(x => x);` | 新檔 |
| ScienTech_Polar2\ScienTech_Polar2.plcproj | 在 FB_InlineProbe 的 Compile 後面加一條 `PRG_InlineProbe.TcPOU` 的 Compile | 65115 bytes，521B5937…CBD99 |
| ScienTech_Polar2\Modules\MAIN.TcPOU | 在 `// Update output signal` 後面加 `PRG_InlineProbe();` | 1595 bytes，B6A4AB93…F5DA1 |
| FB_InlineProbe.TcPOU | 沒改（第七輪就有） | — |

改前的檔案備份在 r8\pre\，改後的在 r8\post\。

## 各步結果

| 步驟 | 結果 | 說明 |
|---|---|---|
| 0 記 .opt SHA、備份 | PASS | 47D31991…920A，18690 bytes，備份在 r8\opt.bak |
| 1 ConnectIde | PASS | IDE 67268 由 tcAuto 自己開（11:22:09，ownedBySession=true），connectSec 96.1，modalScanRetried=true。adjusted=true、value 255、previousValue null。開著時 .opt 變成 4B0BEC04…F3FA（18864 bytes）。第一次呼叫因為 sln 路徑多寫一層，回 FILE_NOT_FOUND，沒開 IDE |
| 2 Build | PASS | 0 error／145 warn；completeBuild、coverageComplete、codeVerified 都是 true。檔案格式沒報錯，不用修 |
| 3 SetTarget + EnableConfig | PASS | SetTarget 03:26:11Z：local-umrt，platformMapReliable=true。EnableConfig（TimeoutSec=180）03:26:48–03:27:37Z，約 49 s；system Run，851／852／853 都是 Run，bootPackage match，沒有 dialog，沒有 crash |
| 4 CaptureOnlineView 四行 | 部分 PASS | 細節見下一節 |
| 5 ReadVariable | PASS | sShort = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123'（STRING(80)），nValue = 12345（DINT），和截圖一致 |
| 6 DisconnectIde Quit | PASS | 約 9.3 s，modalScanRetried=false。restored=true、sha256Match=true；自算 SHA 47D31991…920A（18690 bytes），對得回第 0 步 |
| 7 收尾 | PASS | 見「收尾」一節 |

## 截圖結果（pou-probe.png，sha256 6aec3817…2f612a）

- 回傳：success=true，settled=true（13 frames，4.8 s），foregroundTouched=false，variablesInView=true，valuesUnchangedAcrossShot=true，monitoringStringLength known／255。
- pathViews：四個都是 kind=pou-declaration、line=null、reason=null。

| 變數 | 預期 | 工具回的 | 圖上看到的 |
|---|---|---|---|
| sShort | 成功、值完整 | 成功（宣告表） | 宣告表 Value 欄只露出 `'ABCD...`；實作第 1 行 `_Probe(sShort` 後面的框有完整 30 字；`=> sShort` 右邊的框被視窗右緣切掉 |
| nValue | 成功、值完整 | 成功（宣告表） | 宣告表和第 3 行 `=> nValue` 都是完整的 12345 |
| sLong | output-truncated | 成功（宣告表），reason=null | 第 2 行顯示到 `L025-` 就被截斷，有 ▸ 符號；`=> sLong` 右邊的框被切掉 |
| fValue | output-not-comparable | 成功（宣告表），reason=null | 宣告表和第 4 行 `=> fValue` 都是 3.25 |

### 發現

1. **探針設計沒打到 `=>` 判斷。** 第一層 POU 變數會先用宣告表當佐證，所以 output-truncated／output-not-comparable 這兩條路徑沒被走到。要驗的話，變數要放在宣告表當不了佐證的地方，例如 GVL 成員或 struct 第二層，然後只在 `=>` 右邊出現。
2. **宣告表佐證沒檢查欄寬。** sShort 在宣告表只顯示 `'ABCD...`，sLong 顯示 `'L000...`，工具還是判 inView=true。「圖上值要完整」這條，在宣告表上其實不成立；sShort 是靠實作第 1 行才看得到全值。
3. **錯誤碼會誤導。** 第一次 CaptureOnlineView 在 ConnectAds 之前呼叫，回的 error.code 是 SYMBOL_NOT_FOUND，但 data.failed 實際上是 NOT_CONNECTED。ConnectAds（851）之後重拍就成功了。
4. **IDE Quit 前 .opt 已經被改寫。** DisconnectIde 回的 sha256BeforeRestore 是 FC3B60BE…A9BB，跟剛調完 255 時的 4B0BEC04…F3FA 不一樣，代表 IDE 執行期間有改寫 .opt。不過還原後 SHA 對得上，沒有影響。

## output-not-adjusted

這輪不驗：已用單元測試覆蓋（online-screenshot-333 I2／L3、monitoring-opt-340 M4，CI run 48698647023 success）。

## AddPou 掃描逾時

這輪不處理。探針改成直接寫在磁碟上，沒用到 AddPou。

## 收尾

- IDE 67268 已 Quit；機上沒有 TcXaeShell／devenv。
- Default 已切回 Config（SetSystemState 讀回 Config，GetSystemState 再讀一次也是 Config）。
- tcAuto 已換回 d1b266847521。
- TcSystemServiceUm 前後一樣：Default 76240、AI1 13784、AI2 66680。
- TcMcGst：AI1 53444、AI2 105320、殘留的 6056 都沒變。Default 的 96556 變成 39824，新的是 11:28:49 起來的，剛好是切 Config 那一刻（03:28:48Z），所以是 Default 自己換掉的子行程，不是別線的行程不見。
- .opt 由工具還原，自算 SHA 對得回原檔，沒用到 opt.bak。
- C:\T\t339v 留著，**現在含 FB_InlineProbe、PRG_InlineProbe，MAIN 裡也多了呼叫**。要還原就用 r8\pre\ 的檔。
- 開跑前的四件事 status 送不出去，因為 handoff 回覆前 Orca 會擋 send --type status。內容是：Default／t339v／f2699dd／IDE 67268，存在 r8\status.md。

## 證據（C:\Temp\tcauto-355-verify\r8\）

- pou-probe.png：PRG_InlineProbe 線上畫面
- capture-summary.json、readvariable.json、connect.json、build.json、enable.json
- sha-step1／2／3.txt、pids-before／after.txt、status.md
- pre\、post\：改檔前後
