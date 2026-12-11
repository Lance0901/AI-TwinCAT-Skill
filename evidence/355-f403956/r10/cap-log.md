# r10 CaptureOnlineView log
- 12:24 SetTarget 199.5.42.250.1.1 OS(x64) ok, local-umrt, platformChanged=false
- 12:24:39–12:25:28 EnableConfig Force TimeoutSec=180 success; 851/852/853 Run; bootPackage match
- p0 aN[1] before ConnectAds: success=false code=NOT_CONNECTED, failed[0].code NOT_CONNECTED, nothing opened (PASS)
- p1 aS[1] 04:25:39–04:25:44Z success=true kind=pou-output-line line=5 inView=true reason=null valueLength=30 msl=80 settled=true frames=5 value='ABCDEFGHIJKLMNOPQRSTUVWXYZ0123' unchangedAcrossShot=true variablesInView=true sha256 412222bb… 2578x1038 → PASS
- p2 aS[2] 04:26:18–04:26:37Z success=false code=ONLINE_VIEW_FAILED reason="output-truncated: line 6 => , value 260 chars, editor shows first 80 (MonitoringStringLength)" 沒出圖 → 符合預期 PASS（但錯誤碼是 ONLINE_VIEW_FAILED，hint 文字講 DTE 打不開，與實際原因不符）
- p3 aN[1] 04:26:41–04:27:04Z success=true kind=pou-output-line line=7 inView=true valueLength=5 value=12345 settled=true frames=4 sha256 dfa69fe8… → PASS
- p4 aF[1] 04:27:07–04:27:15Z success=false code=ONLINE_VIEW_FAILED reason="output-not-comparable: line 8 =>, LREAL rounded (MonitoringFloatPrecision)" 沒出圖 → 符合預期 PASS
- p5 sShort 04:27:19–04:27:21Z success=true kind=pou-line(不是 pou-output-line) line=1 inView=true reason=null value='ABCDEFGHIJKLMNOPQRSTUVWXYZ0123' STRING(80) settled=true frames=3 sha256 971c2d20… ；回傳裡沒有 declaration-value-cut 字樣（宣告表那條判定只能從結果推：沒走 pou-declaration）
