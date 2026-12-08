# GameSpecTester — ゲーム動作環境テストツール

[English](README.md) | [繁體中文](README.zh-TW.md) | **日本語**

指定したゲームを起動（または実行中のゲームに接続）し、実際に使用している CPU、GPU、メモリー、ビデオメモリー、ディスク I/O、FPS を計測します。
計測結果から **最低動作環境** と **推奨動作環境** を推定し、HTML レポートとテキスト形式の仕様書を出力します。

インストール不要：Windows 10 / 11 に標準搭載の PowerShell 5.1 で動作します。
表示言語は Windows の表示言語に合わせて自動選択されます（English、繁體中文、日本語）。`-Lang en | zh-TW | ja` で指定することもできます。

## クイックスタート

1. ゲームの `.exe` を `Start-Test.bat` にドラッグします（または `Start-Test.bat` をダブルクリックして質問に答えます）。
2. **実際のゲームプレイ**を 3〜5 分行います（メインメニューではなく）。
3. ゲームを閉じるか、ツールのウィンドウで `Q` を押します。レポートが自動的に開きます。

結果は `results\<ゲーム>\<日時>_<ラベル>\` に保存されます：

| ファイル | 内容 |
|---|---|
| `report.html` | 完全なレポート（動作環境、計測の概要、グラフ、推定の根拠） |
| `requirements.txt` | 最低／推奨動作環境のテキスト版 |
| `samples.csv` | 1 秒ごとのサンプルの生データ |
| `frames.csv` | PresentMon のフレーム単位データ（FPS を取得した場合） |
| `session.json` | `-Combine` で使用 |

## FPS の取得を有効にする（強く推奨）

FPS がないと、「この PC での動作を再現するのに必要なハードウェア」しか分からず、30／60 FPS への換算ができません。レポートの信頼度は「低」になります。

FPS は Intel のオープンソースツール [PresentMon](https://github.com/GameTechDev/PresentMon)（MIT ライセンス）で取得します：

1. <https://github.com/GameTechDev/PresentMon/releases> からコンソール版 `PresentMon-x.x.x-x64.exe` をダウンロードします（2.3.1 で動作確認済み）。
2. `tools\` フォルダーに置きます。
3. 管理者として再起動するか聞かれたら「はい」を選びます（PresentMon が ETW イベントを読むには管理者権限が必要です）。ゲーム自体は通常の権限で起動されます。

## より正確な結果を得るには

1 回の計測はその時の画質設定だけを反映します。2 回計測して統合することをお勧めします：

```powershell
# 1) 最低画質 → 最低動作環境
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label low  -Settings "1080p 最低画質" -Duration 300

# 2) 高画質 → 推奨動作環境
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label high -Settings "1080p 高画質" -Duration 300

# 3) 1 つのレポートに統合（最低は 1 回目、推奨は 2 回目から）
.\GameSpecTester.ps1 -Combine -MinRun .\results\MyGame\<日時>_low -RecRun .\results\MyGame\<日時>_high
```

その他のポイント：

- ゲーム内の FPS 上限と垂直同期をオフにしてください。オンのままだと GPU／CPU がフルに使われず、FPS がハードウェアの限界を表しません（上限が疑われる場合は警告が出ます）。
- 負荷が最も高いシーン（大きな街、大規模な戦闘など）を選び、少なくとも 3〜5 分計測してください。
- ブラウザーなどのバックグラウンドアプリを閉じてください。
- `-CoreLimit 2` でゲームを 2 コアに制限し、コア数の少ない CPU で目標 FPS を維持できるかを**実測**できます。

## ランチャーから起動するゲーム（Steam、Epic など）

ランチャーは別のゲームプロセスを起動するため、そのプロセス名（タスクマネージャー →「詳細」に表示される名前、`.exe` なし）を指定してください：

```powershell
# 起動 URL からツールにゲームを起動させる
.\GameSpecTester.ps1 -GamePath "steam://rungameid/1245620" -ProcessName eldenring -Duration 300

# または自分でゲームを起動し、ツールを接続させる
.\GameSpecTester.ps1 -ProcessName eldenring -Duration 300
```

## パラメーター

| パラメーター | 説明 |
|---|---|
| `-GamePath` | ゲームの `.exe`／`.lnk`、または起動 URL |
| `-GameArgs` | ゲームに渡す起動引数 |
| `-ProcessName` | 監視するプロセス名（既定：実行ファイル名）。子プロセスも含まれます |
| `-Duration` | 計測秒数（ウォームアップを除く）。`0` = ゲーム終了または `Q` まで |
| `-WarmupSec` | 最初に除外する秒数。既定は 20（ロード画面を避けるため） |
| `-Label`／`-Settings` | 今回の計測の名前／画質設定。レポートに表示されます |
| `-MinFps`／`-RecFps` | 最低／推奨動作環境の目標 FPS。既定は 30／60 |
| `-CoreLimit N` | ゲームを N 個の CPU コアに制限 |
| `-InstallDir` | ゲームのインストールフォルダー（ストレージ容量の自動判定が正しくない場合） |
| `-PresentMonPath` | PresentMon の場所（既定：`tools\`、次に PATH） |
| `-Lang` | `auto`（既定、Windows に従う）、`en`、`zh-TW`、`ja` |
| `-NoFps`／`-NoElevate`／`-NoOpen` | FPS を取得しない／管理者昇格を聞かない／レポートを自動で開かない |
| `-CpuSingleScore`／`-CpuMultiScore`／`-GpuScore` | この PC がデータベースにない場合にスコアを手動指定 |
| `-Combine -MinRun -RecRun` | 2 回の計測を統合 |

## 推定の仕組み

ゲームプロセス（子プロセスを含む）を 1 秒ごとにサンプリングします：

| 項目 | 取得元 |
|---|---|
| CPU 使用量（コア数）、最も忙しい単一スレッド | `GetProcessTimes`／`GetThreadTimes` |
| RAM（ワーキングセット、コミット） | プロセスのメモリーカウンター |
| GPU 使用率、VRAM | Windows の「GPU Engine」「GPU Process Memory」パフォーマンスカウンター（タスクマネージャーと同じ取得元） |
| FPS、1% Low、GPU／CPU busy | PresentMon のフレーム単位データ |

換算方法：

```
換算倍率     = 目標 FPS ÷ この PC の平均 FPS
GPU 要件     = この GPU のスコア × GPU 負荷(P95) × 換算倍率 ÷ 余裕
CPU シングル = シングルスレッドスコア × 最も忙しいスレッド(P95) × 換算倍率 ÷ 余裕
CPU マルチ   = マルチスレッドスコア × 使用コア数(P95)/論理コア数 × 換算倍率 ÷ 余裕
RAM          = ゲームのピーク + システム予約（最低 +2.5 GB／推奨 ×1.5 + 4 GB）、一般的な容量に切り上げ
VRAM         = ゲームのピーク（推奨 ×1.25）、一般的な容量に切り上げ
```

ボトルネックの判定：GPU 負荷 ≥ 90% は GPU 律速、最も忙しいスレッド ≥ 90% はシングルスレッド律速とみなします。PresentMon で各フレームの CPU 処理がフレーム時間を占有（CPU busy ≥ 90%）し、GPU に余力がある場合も CPU 律速とみなし、シングルスレッド要件を目標 FPS に比例して拡大します。平均 FPS が 30／60／120／144 などに安定して張り付いている場合は、FPS 上限または垂直同期の警告を出します。

最低動作環境は余裕なし、推奨動作環境は GPU に 15%、CPU に 20% の余裕を確保します。下方向に換算する場合、CPU は 0.85 乗で換算します（各フレームに固定の CPU コストがあるため）。
最後に `data\hardware_db.json` の概算スコアを使い、要件を満たすメーカーごとの最も下位のモデルを選びます。

## 制限事項（必ずお読みください）

- 結果は**1 台の PC での計測から外挿**した推定値であり、さまざまなハードウェアで実測したものではありません。厳密な最低動作環境は、その仕様に近い実機での検証が必要です。
- 目標 FPS とこの PC の実際の FPS の差が大きいほど、外挿の誤差は大きくなります（レポートに信頼度を表示します）。
- この PC の VRAM が満杯になった場合、VRAM の多い GPU ではゲームがさらに多く使う可能性があるため、VRAM 要件が過小評価されることがあります。
- `hardware_db.json` のスコアは概算で、要件を一般的なモデルに対応付けるためだけのものです。自由に編集・追加してください。
- アンチチートで保護されたゲームではプロセス情報の読み取りがブロックされることがあります。管理者として実行してください。`-CoreLimit` がブロックされる場合もあります。
- ハイブリッド構成の CPU（P コア／E コア）では `-CoreLimit` を正確に再現できません。

## 言語の追加

`lang\en.json` を `lang\<コード>.json` にコピーして値を翻訳し（`{0}` などのプレースホルダーは残す）、`lib\I18n.ps1` の `Resolve-Lang` と `GameSpecTester.ps1` の `-Lang` の `ValidateSet` にコードを追加します。訳されていないキーは英語で表示されます。

## ファイル構成

```
GameSpecTester.ps1        メインスクリプト
Start-Test.bat            ダブルクリック／ドラッグ＆ドロップ用ランチャー
lib\Native.cs             サンプリングと PresentMon CSV の解析（実行時にコンパイル）
lib\Analyze.ps1           統計と動作環境の推定
lib\Report.ps1            レポート生成
lib\I18n.ps1              多言語対応
lib\report_template.html  レポートのテンプレート
lang\*.json               UI の文字列（en、zh-TW、ja）
data\hardware_db.json     CPU／GPU の概算ベンチマークスコア
tools\                    PresentMon の実行ファイルを置く場所
results\                  計測結果
```

## ライセンス

MIT — [LICENSE](LICENSE) を参照してください。PresentMon は Intel による別プロジェクト（MIT ライセンス）で、このリポジトリには含まれていません。
