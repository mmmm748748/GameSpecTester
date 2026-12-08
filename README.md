# GameSpecTester

**English** | [繁體中文](README.zh-TW.md) | [日本語](README.ja.md)

Launch (or attach to) a game of your choice and measure the CPU, GPU, RAM, VRAM, disk activity and FPS it actually uses.
The measurements are then turned into estimated **minimum** and **recommended** system requirements, written as an HTML report and a plain-text spec sheet.

Nothing to install: it runs on the PowerShell 5.1 that ships with Windows 10 / 11.
The display language follows Windows (English, 繁體中文 or 日本語) and can be set with `-Lang en | zh-TW | ja`.

## Quick start

1. Drag the game's `.exe` onto `Start-Test.bat` (or double-click `Start-Test.bat` and answer the prompts).
2. Play **real gameplay** for 3–5 minutes (not the main menu).
3. Close the game, or press `Q` in the tool's window. The report opens automatically.

Results are saved under `results\<game>\<time>_<label>\`:

| File | Contents |
|---|---|
| `report.html` | Full report: requirements, measurement summary, charts, how the estimate was made |
| `requirements.txt` | Minimum / recommended requirements as plain text |
| `samples.csv` | Raw 1-second samples |
| `frames.csv` | PresentMon per-frame data (when FPS was captured) |
| `session.json` | Used by `-Combine` |

## Enable FPS capture (strongly recommended)

Without FPS, the tool can only say what hardware reproduces *this PC's* performance; it cannot scale to 30 / 60 FPS, and the report is rated low confidence.

FPS is captured with Intel's open-source [PresentMon](https://github.com/GameTechDev/PresentMon) (MIT licence):

1. Download the console build `PresentMon-x.x.x-x64.exe` from <https://github.com/GameTechDev/PresentMon/releases> (tested with 2.3.1).
2. Put it in the `tools\` folder.
3. When the tool asks to restart as administrator, accept: PresentMon needs admin rights to read ETW events. The game itself is still started without admin rights.

## Getting more reliable results

One run only reflects the settings used for that run. Measure twice and merge:

```powershell
# 1) Lowest settings -> minimum requirements
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label low  -Settings "1080p Low"  -Duration 300

# 2) High settings -> recommended requirements
.\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Label high -Settings "1080p High" -Duration 300

# 3) Merge into one report (minimum from run 1, recommended from run 2)
.\GameSpecTester.ps1 -Combine -MinRun .\results\MyGame\<time>_low -RecRun .\results\MyGame\<time>_high
```

Also:

- Turn off the in-game FPS cap and v-sync, otherwise the GPU / CPU never run flat out and FPS does not reflect the hardware limit (the tool warns when it suspects a cap).
- Pick the heaviest scenes (big towns, large battles) and measure at least 3–5 minutes.
- Close browsers and other background apps.
- `-CoreLimit 2` pins the game to 2 CPU cores so you can **actually test** whether a low-core-count CPU still reaches the target FPS.

## Games started by a launcher (Steam, Epic, ...)

The launcher starts a separate game process, so tell the tool its name (as shown in Task Manager > Details, without `.exe`):

```powershell
# Let the tool start the game from a launch URL
.\GameSpecTester.ps1 -GamePath "steam://rungameid/1245620" -ProcessName eldenring -Duration 300

# Or start the game yourself and let the tool attach to it
.\GameSpecTester.ps1 -ProcessName eldenring -Duration 300
```

## Parameters

| Parameter | Description |
|---|---|
| `-GamePath` | Game `.exe` / `.lnk`, or a launch URL |
| `-GameArgs` | Arguments passed to the game |
| `-ProcessName` | Process to monitor (default: the exe name); child processes are included |
| `-Duration` | Seconds to measure, excluding warm-up; `0` = until the game exits or `Q` is pressed |
| `-WarmupSec` | Seconds ignored at the start, default 20 (loading screens) |
| `-Label` / `-Settings` | Name / graphics settings of this run, shown in the report |
| `-MinFps` / `-RecFps` | Target FPS of the minimum / recommended tier, default 30 / 60 |
| `-CoreLimit N` | Pin the game to N CPU cores |
| `-InstallDir` | Game install folder (if auto-detection of the storage size is wrong) |
| `-PresentMonPath` | Location of PresentMon (default: `tools\`, then PATH) |
| `-Lang` | `auto` (default, follows Windows), `en`, `zh-TW`, `ja` |
| `-NoFps` / `-NoElevate` / `-NoOpen` | No FPS capture / don't offer to elevate / don't open the report |
| `-CpuSingleScore` / `-CpuMultiScore` / `-GpuScore` | Set this PC's scores manually if it is not in the database |
| `-Combine -MinRun -RecRun` | Merge two runs |

## How the estimate works

The game process (and its children) is sampled once per second:

| Metric | Source |
|---|---|
| CPU usage (cores), busiest single thread | `GetProcessTimes` / `GetThreadTimes` |
| RAM (working set, commit) | Process memory counters |
| GPU usage, VRAM | Windows "GPU Engine" / "GPU Process Memory" performance counters (same source as Task Manager) |
| FPS, 1% low, GPU / CPU busy | PresentMon per-frame data |

Scaling:

```
scale         = target FPS / average FPS on this PC
GPU needed    = this GPU's score × GPU load (P95) × scale / headroom
CPU single    = this CPU's single-thread score × busiest thread (P95) × scale / headroom
CPU multi     = this CPU's multi-thread score × cores used (P95) / logical cores × scale / headroom
RAM           = game peak + system reserve (min: +2.5 GB; rec: ×1.5 + 4 GB), rounded up to a common size
VRAM          = game peak (rec: ×1.25), rounded up to a common size
```

Bottleneck detection: GPU load ≥ 90% means GPU-bound; busiest thread ≥ 90% means single-thread-bound. If PresentMon shows the per-frame CPU work filling the frame time (CPU busy ≥ 90%) while the GPU has headroom, the game is also treated as CPU-bound and the single-thread requirement scales with the target FPS. A very steady average sitting on 30 / 60 / 120 / 144 FPS etc. triggers an FPS-cap / v-sync warning.

The minimum tier has no headroom; the recommended tier keeps 15% GPU and 20% CPU headroom. When scaling down, CPU cost is scaled by the 0.85th power (each frame has a fixed CPU cost).
Finally, the approximate scores in `data\hardware_db.json` are used to find the lowest model of each vendor that meets the requirement.

## Limitations (please read)

- The result is **extrapolated from one PC**, not tested on a range of hardware. A rigorous minimum spec still needs verification on real hardware close to that spec.
- The further the target FPS is from what this PC reached, the larger the extrapolation error (the report shows a confidence rating).
- If this PC's VRAM fills up, the game may use more on a card with more VRAM, so the VRAM requirement may be underestimated.
- The scores in `hardware_db.json` are approximate and only map the requirement to common models. Edit or extend them as you like.
- Games with anti-cheat may block process inspection; run as administrator. Some anti-cheat also blocks `-CoreLimit`.
- `-CoreLimit` does not model hybrid (P-core / E-core) CPUs precisely.

## Adding a language

Copy `lang\en.json` to `lang\<code>.json`, translate the values (keep the `{0}` placeholders), and add the code to `Resolve-Lang` in `lib\I18n.ps1` and to the `-Lang` `ValidateSet` in `GameSpecTester.ps1`. Missing keys fall back to English.

## Files

```
GameSpecTester.ps1        Main script
Start-Test.bat            Double-click / drag-and-drop launcher
lib\Native.cs             Sampling and PresentMon CSV parsing (compiled at run time)
lib\Analyze.ps1           Statistics and requirement estimation
lib\Report.ps1            Report generation
lib\I18n.ps1              Localisation
lib\report_template.html  Report template
lang\*.json               UI strings (en, zh-TW, ja)
data\hardware_db.json     Approximate CPU / GPU benchmark scores
tools\                    Put the PresentMon executable here
results\                  Measurement results
```

## Licence

MIT — see [LICENSE](LICENSE). PresentMon is a separate project by Intel under its own MIT licence and is not included in this repository.
