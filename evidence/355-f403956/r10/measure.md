# r10 第 5 步量測（p5-sShort.png，100% 縮放，絕對像素座標）

編輯器窗格 x 448..2560（寬 2113）。

| 項目 | 實測 | 工具用值 | 裁切圖 | 說明 |
|---|---|---|---|---|
| 程式碼字寬 | 9.0 px | 8.8 | crop/m1-m2-textstart-charwidth.png | "_Probe(sShort" 13 字，524→框左邊 641 = 117 px；aS[1] 少 1 字，框左移 9 px |
| 文字起點 x | 524（相對編輯器左緣 76） | 127 | 同上 | 127 對不上兩種原點 |
| STRING 框寬 | 641→1313，含邊框 673 px | 約 658 | crop/m3-stringbox-641-1313.png | line 2／6 長字串框 632→1304 也是 673 |
| => 右框右緣 line 1 | 2075（相對 1627） | 約 1619 | crop/m4-right-box-edge-2075.png | line 5 2066；line 2／6 2057 |
| 宣告表 s1～s8 截斷起點 | 量不到 | 5 | crop/m5-decl-table.png | 宣告表只顯示 _Probe～aS 6 列，s1～s8 在畫面外；不能用 GUI 捲動 |
| 右側捲軸 | 宣告表捲軸 2508..2528 約 21 px | 預留 60 | crop/m6-decl-scrollbar-2508-2528.png | 程式碼窗格無垂直捲軸；右框 2075 到窗格右緣 2560 空 485 px |

另：宣告表 Value 欄 sShort 顯示 'ABCD...'，sLong 'L000...'（欄寬只約 60 px）。
