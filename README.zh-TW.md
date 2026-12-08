# GameSpecTester — 遊戲系統需求測試工具

[English](README.md) | **繁體中文** | [日本語](README.ja.md)

執行（或附加到）你指定的遊戲，量測它實際使用的 CPU、GPU、記憶體、顯示記憶體、磁碟讀寫與 FPS，
再把量測結果換算成「最低配備」與「建議配備」，輸出 HTML 報告與文字版規格。

不需要安裝任何東西：使用 Windows 10 / 11 內建的 PowerShell 5.1 即可執行。
顯示語言會依照 Windows 的顯示語言自動選擇（English、繁體中文、日本語），也可以用 `-Lang en | zh-TW | ja` 指定。

## 快速開始

1. 把遊戲的 `.exe` 拖到 `Start-Test.bat` 上（或直接雙擊 `Start-Test.bat` 依提示輸入）。
2. 進入遊戲的**實際遊玩場景**玩 3–5 分鐘（不要停在主選單）。
3. 關閉遊戲，或回到工具視窗按 `Q`。報告會自動開啟。

結果存放在 `results\<遊戲>\<時間>_<名稱>\`：

| 檔案 | 內容 |
|---|---|
| `report.html` | 完整報告（需求、量測摘要、圖表、推估依據） |
| `requirements.txt` | 文字版最低／建議配備 |
| `samples.csv` | 每秒取樣的原始資料 |
| `frames.csv` | PresentMon 逐幀資料（有擷取 FPS 時） |
| `session.json` | 供 `-Combine` 合併使用 |

## 啟用 FPS 擷取（強烈建議）

沒有 FPS，工具只能告訴你「重現這台電腦的表現需要什麼硬體」，無法換算到 30／60 FPS，報告的可信度會標為「低」。

FPS 由 Intel 開源的 [PresentMon](https://github.com/GameTechDev/PresentMon)（MIT 授權）擷取：

1. 到 <https://github.com/GameTechDev/PresentMon/releases> 下載主控台版 `PresentMon-x.x.x-x64.exe`（已用 2.3.1 測試）。
2. 放進本資料夾的 `tools\` 子資料夾。
3. 執行時工具會詢問是否以系統管理員身分重新啟動，請選「是」（PresentMon 讀取 ETW 事件需要管理員權限）。遊戲本身仍會以一般權限啟動。

## 得到較準確結果的做法

單次量測只反映「當下那組畫質設定」。建議量測兩次再合併：

```powershell
# 1) 遊戲設成最低畫質 → 代表最低配備
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label low  -Settings "1080p 最低畫質" -Duration 300

# 2) 遊戲設成高畫質 → 代表建議配備
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label high -Settings "1080p 高畫質" -Duration 300

# 3) 合併成一份報告（最低配備取自第一次、建議配備取自第二次）
.\GameSpecTester.ps1 -Combine -MinRun .\results\MyGame\<時間>_low -RecRun .\results\MyGame\<時間>_high
```

其他提高準確度的重點：

- 量測時關閉 FPS 上限與垂直同步，否則 GPU／CPU 不會跑滿，FPS 也不代表硬體極限（工具偵測到疑似上限時會警告）。
- 選遊戲中負載最重的場景（大城鎮、大型戰鬥），至少量 3–5 分鐘。
- 關掉瀏覽器等背景程式。
- 用 `-CoreLimit 2` 可以把遊戲限制在 2 個核心上執行，**實測**低核心數 CPU 還能不能維持目標 FPS。

## Steam／Epic 等啟動器的遊戲

啟動器會另外開出真正的遊戲行程，所以要告訴工具行程名稱（工作管理員 →「詳細資料」中的名稱，不含 `.exe`）：

```powershell
# 讓工具用啟動網址開遊戲
.\GameSpecTester.ps1 -GamePath "steam://rungameid/1245620" -ProcessName eldenring -Duration 300

# 或是自己先開好遊戲，工具直接附加
.\GameSpecTester.ps1 -ProcessName eldenring -Duration 300
```

## 參數

| 參數 | 說明 |
|---|---|
| `-GamePath` | 遊戲 `.exe`／`.lnk`，或啟動網址 |
| `-GameArgs` | 傳給遊戲的啟動參數 |
| `-ProcessName` | 要監控的行程名稱（預設為執行檔名稱）；其子行程會一併計入 |
| `-Duration` | 有效量測秒數（不含暖機）；`0` = 量到遊戲關閉或按 `Q` |
| `-WarmupSec` | 開頭略過的秒數，預設 20（避開載入畫面） |
| `-Label`／`-Settings` | 這次量測的名稱／畫質說明，會寫進報告 |
| `-MinFps`／`-RecFps` | 最低／建議配備的目標 FPS，預設 30／60 |
| `-CoreLimit N` | 把遊戲限制在 N 個 CPU 核心上執行 |
| `-InstallDir` | 遊戲安裝資料夾（自動判斷不準時用來計算儲存空間） |
| `-PresentMonPath` | PresentMon 的位置（預設找 `tools\` 與 PATH） |
| `-Lang` | `auto`（預設，跟隨 Windows）、`en`、`zh-TW`、`ja` |
| `-NoFps`／`-NoElevate`／`-NoOpen` | 不擷取 FPS／不詢問提權／結束後不自動開報告 |
| `-CpuSingleScore`／`-CpuMultiScore`／`-GpuScore` | 本機硬體不在資料庫時，手動指定分數 |
| `-Combine -MinRun -RecRun` | 合併兩次量測 |

## 推估方式

每秒取樣一次遊戲行程（含子行程）：

| 項目 | 來源 |
|---|---|
| CPU 使用量（核心數）、最忙碌的單一執行緒 | `GetProcessTimes`／`GetThreadTimes` |
| RAM（工作集、認可） | 行程記憶體計數 |
| GPU 使用率、VRAM | Windows「GPU Engine」「GPU Process Memory」效能計數器（與工作管理員相同來源） |
| FPS、1% Low、GPU／CPU busy | PresentMon 逐幀資料 |

換算：

```
換算倍率   = 目標 FPS ÷ 本機平均 FPS
GPU 需求   = 本機 GPU 分數 × GPU 負載(P95) × 換算倍率 ÷ 餘裕
CPU 單核   = 本機單核分數 × 最忙執行緒(P95) × 換算倍率 ÷ 餘裕
CPU 多核   = 本機多核分數 × 使用核心數(P95)/邏輯核心數 × 換算倍率 ÷ 餘裕
RAM        = 遊戲峰值 + 系統保留（最低 2.5 GB；建議 ×1.5 + 4 GB），進位到常見容量
VRAM       = 遊戲峰值（建議 ×1.25），進位到常見容量
```

瓶頸判斷：GPU 負載 ≥ 90% 視為 GPU 受限；最忙執行緒 ≥ 90% 視為單核受限；若 PresentMon 顯示每幀的 CPU 工作佔滿幀時間（CPU busy ≥ 90%）而 GPU 仍有餘裕，同樣視為 CPU 受限，此時單核需求會隨目標 FPS 等比例放大。平均 FPS 穩定落在 30／60／120／144 等數值附近時，會警告疑似開了 FPS 上限或垂直同步。

最低配備不留餘裕；建議配備 GPU 留 15%、CPU 留 20%。向下換算時 CPU 以 0.85 次方縮放（每幀有固定成本）。
最後用 `data\hardware_db.json` 的近似跑分，找出各廠牌中滿足需求的最低階型號。

## 限制（請務必知道）

- 這是**由一台電腦的量測外推**出來的估計，不是在多種硬體上實測的結果。真正嚴謹的最低配備仍需要在接近該規格的實機上驗證。
- 目標 FPS 與本機實際 FPS 差距越大，外推誤差越大（報告會標示可信度）。
- 本機 VRAM 用滿時，遊戲在更大 VRAM 的顯示卡上可能會用更多，VRAM 需求會被低估。
- `hardware_db.json` 的分數是近似值，僅用來把效能需求對應到常見型號，可自行修改或擴充。
- 有反作弊保護的遊戲可能擋住行程資訊讀取；請以系統管理員身分執行。部分反作弊也可能不允許 `-CoreLimit`。
- 不支援混合架構 CPU（P／E 核心）上精確的 `-CoreLimit` 模擬。

## 新增語言

把 `lang\en.json` 複製成 `lang\<代碼>.json` 並翻譯內容（保留 `{0}` 等佔位符），再把代碼加進 `lib\I18n.ps1` 的 `Resolve-Lang` 與 `GameSpecTester.ps1` 的 `-Lang` `ValidateSet`。缺少的字串會自動使用英文。

## 檔案結構

```
GameSpecTester.ps1        主程式
Start-Test.bat            雙擊／拖放啟動
lib\Native.cs             取樣與 PresentMon CSV 解析（執行時自動編譯）
lib\Analyze.ps1           統計與配備推估
lib\Report.ps1            報告產生
lib\I18n.ps1              多語系
lib\report_template.html  報告版型
lang\*.json               介面字串（en、zh-TW、ja）
data\hardware_db.json     CPU／GPU 近似跑分資料庫
tools\                    放 PresentMon 執行檔
results\                  量測結果
```

## 授權

MIT — 見 [LICENSE](LICENSE)。PresentMon 是 Intel 的獨立專案（MIT 授權），不包含在本 repo 中。
