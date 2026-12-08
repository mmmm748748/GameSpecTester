<#
.SYNOPSIS
  GameSpecTester - launch (or attach to) a game, measure the CPU / GPU / RAM / VRAM / FPS it really uses,
  and estimate its minimum and recommended system requirements.
  Display language: English, 繁體中文, 日本語 (-Lang en | zh-TW | ja; default follows the Windows display language).

.EXAMPLE
  .\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Duration 300 -Settings "1080p Low" -Label low

.EXAMPLE
  # Steam / Epic games: give the launch URL (or start the game yourself) and the real game process name
  .\GameSpecTester.ps1 -GamePath "steam://rungameid/1245620" -ProcessName eldenring -Duration 300

.EXAMPLE
  # Merge a low-settings run and a high-settings run into one report
  .\GameSpecTester.ps1 -Combine -MinRun .\results\MyGame\20260101_120000_low -RecRun .\results\MyGame\20260101_121000_high

.EXAMPLE
  .\GameSpecTester.ps1 -GamePath "D:\Games\MyGame\MyGame.exe" -Lang ja
#>
[CmdletBinding()]
param(
    [string]$GamePath,            # game .exe / .lnk, or a launch URL (steam://rungameid/...)
    [string]$GameArgs,            # arguments passed to the game
    [string]$ProcessName,         # process to monitor (without .exe); defaults to the exe name
    [int]$Duration = 0,           # measured seconds (excluding warm-up); 0 = until the game exits or Q is pressed
    [int]$WarmupSec = 20,         # seconds ignored at the start (loading screens)
    [int]$WaitSec = 180,          # max seconds to wait for the game process to appear
    [string]$Label = 'run',       # name of this run, e.g. low / high
    [string]$Settings,            # description of the graphics settings, shown in the report
    [string]$OutDir,
    [int]$MinFps = 30,            # target FPS for the minimum tier
    [int]$RecFps = 60,            # target FPS for the recommended tier
    [string]$PresentMonPath,      # PresentMon console app (default: tools\PresentMon*.exe, then PATH)
    [switch]$NoFps,               # do not capture FPS
    [int]$CoreLimit = 0,          # pin the game to N CPU cores (measure low-core-count CPUs for real)
    [string]$InstallDir,          # game install folder (for the storage requirement)
    [double]$CpuSingleScore,      # override this PC's hardware scores (when it is not in data\hardware_db.json)
    [double]$CpuMultiScore,
    [double]$GpuScore,
    [switch]$Combine,             # merge mode
    [string]$MinRun,
    [string]$RecRun,
    [ValidateSet('auto', 'en', 'zh-TW', 'ja')][string]$Lang = 'auto',
    [switch]$NoOpen,              # do not open the report when done
    [switch]$NoElevate            # do not offer to restart as administrator
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
. (Join-Path $root 'lib\I18n.ps1')
$Lang = Initialize-I18n -Root $root -Lang $Lang
. (Join-Path $root 'lib\Analyze.ps1')
. (Join-Path $root 'lib\Report.ps1')
if (-not ('GST.Native' -as [type])) {
    Add-Type -Path (Join-Path $root 'lib\Native.cs') -ReferencedAssemblies System, System.Core
}
$templatePath = Join-Path $root 'lib\report_template.html'
$dbPath = Join-Path $root 'data\hardware_db.json'
$warnings = New-Object 'System.Collections.Generic.List[string]'

function Write-Info { param([string]$Text) Write-Host $Text -ForegroundColor Cyan }
function Write-Warn { param([string]$Text) Write-Host "[!] $Text" -ForegroundColor Yellow }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-Interactive {
    try { return ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) } catch { return $false }
}

function Get-TestSystemInfo {
    $cpus = @(Get-CimInstance Win32_Processor)
    $cs = Get-CimInstance Win32_ComputerSystem
    $os = Get-CimInstance Win32_OperatingSystem
    $cores = 0; $threads = 0
    foreach ($c in $cpus) { $cores += $c.NumberOfCores; $threads += $c.NumberOfLogicalProcessors }

    # Win32_VideoController.AdapterRAM is a 32-bit value (caps at 4 GB) - read the real size from the registry.
    $vramByName = @{}
    $classKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    try {
        foreach ($k in (Get-ChildItem $classKey -ErrorAction SilentlyContinue)) {
            try {
                $p = Get-ItemProperty $k.PSPath -ErrorAction Stop
                $bytes = 0
                if ($null -ne $p.'HardwareInformation.qwMemorySize') { $bytes = [double]$p.'HardwareInformation.qwMemorySize' }
                elseif ($p.'HardwareInformation.MemorySize' -is [byte[]]) { $bytes = [double][BitConverter]::ToUInt32($p.'HardwareInformation.MemorySize', 0) }
                elseif ($null -ne $p.'HardwareInformation.MemorySize') { $bytes = [double]$p.'HardwareInformation.MemorySize' }
                if ($p.DriverDesc -and $bytes -gt 0) { $vramByName[[string]$p.DriverDesc] = $bytes }
            } catch { }
        }
    } catch { }

    $best = $null; $bestBytes = -1
    foreach ($g in @(Get-CimInstance Win32_VideoController)) {
        $b = 0
        if ($vramByName.ContainsKey([string]$g.Name)) { $b = $vramByName[[string]$g.Name] } elseif ($g.AdapterRAM) { $b = [double]$g.AdapterRAM }
        if ($b -gt $bestBytes) { $best = $g; $bestBytes = $b }
    }
    $display = ''
    if ($best -and $best.CurrentHorizontalResolution) { $display = "$($best.CurrentHorizontalResolution) x $($best.CurrentVerticalResolution) @ $($best.CurrentRefreshRate) Hz" }

    return @{
        cpuName   = ([string]$cpus[0].Name).Trim() -replace '\s+', ' '
        cpuCores  = $cores; cpuThreads = $threads
        gpuName   = $(if ($best) { [string]$best.Name } else { T 'common.unknown' })
        gpuDriver = $(if ($best) { [string]$best.DriverVersion } else { '' })
        gpuVramGB = [math]::Round([math]::Max([double]0, [double]$bestBytes) / 1GB, 1)
        ramGB     = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        osCaption = ([string]$os.Caption).Trim(); osVersion = [string]$os.Version
        display   = $display
        scores    = @{ st = 0; mt = 0; gpu = 0 }
    }
}

function Set-SystemScores {
    param($Sys, $Db)
    if ($Db) {
        $c = Find-HardwareMatch $Db.cpus $Sys.cpuName
        if ($c) { $Sys.scores.st = [double]$c.st; $Sys.scores.mt = [double]$c.mt }
        $g = Find-HardwareMatch $Db.gpus $Sys.gpuName
        if ($g) { $Sys.scores.gpu = [double]$g.score }
    }
    if ($CpuSingleScore -gt 0) { $Sys.scores.st = $CpuSingleScore }
    if ($CpuMultiScore -gt 0) { $Sys.scores.mt = $CpuMultiScore }
    if ($GpuScore -gt 0) { $Sys.scores.gpu = $GpuScore }
}

function Get-GraphicsApiText {
    param([int]$ProcId)
    try {
        $mods = @([Diagnostics.Process]::GetProcessById($ProcId).Modules | ForEach-Object { $_.ModuleName.ToLowerInvariant() })
    } catch { return '' }
    if ($mods.Count -eq 0) { return '' }
    if ($mods -contains 'd3d12.dll' -or $mods -contains 'd3d12core.dll') { return 'DirectX 12' }
    if ($mods -contains 'vulkan-1.dll') { return 'Vulkan' }
    if ($mods -contains 'd3d11.dll') { return 'DirectX 11' }
    if ($mods -contains 'd3d10.dll' -or $mods -contains 'd3d10core.dll') { return 'DirectX 10' }
    if ($mods -contains 'd3d9.dll') { return 'DirectX 9' }
    if ($mods -contains 'opengl32.dll') { return 'OpenGL' }
    return ''
}

function Get-DriveKind {
    param([string]$Path)
    try {
        $letter = ([IO.Path]::GetPathRoot($Path)).Substring(0, 1)
        $disk = Get-Partition -DriveLetter $letter -ErrorAction Stop | Get-Disk | Get-PhysicalDisk
        $d = @($disk)[0]
        return (T 'env.driveValue' $letter $d.MediaType $d.FriendlyName)
    } catch { return '' }
}

function Get-FolderSizeGB {
    param([string]$Path)
    try {
        $sum = 0.0
        foreach ($f in [IO.Directory]::EnumerateFiles($Path, '*', [IO.SearchOption]::AllDirectories)) {
            try { $sum += (New-Object IO.FileInfo($f)).Length } catch { }
        }
        return [math]::Round($sum / 1GB, 3)
    } catch { return 0 }
}

function Get-InstallRoot {
    param([string]$ExePath)
    if (-not $ExePath) { return '' }
    if ($ExePath -match '^(.*\\steamapps\\common\\[^\\]+)') { return $Matches[1] }
    $dir = Split-Path -Parent $ExePath
    # Unreal / Unity style layouts keep the real exe a few levels below the install root
    if ($dir -match '^(.*)\\(Binaries|bin)\\(Win64|Win32|x64|x86)$') {
        $up = Split-Path -Parent $Matches[1]
        if ($up -and (Split-Path -Parent $up)) { return $up }
        return $Matches[1]
    }
    return $dir
}

function Get-Downsampled {
    param([double[]]$Values, [int]$Step, [int]$Digits = 2)
    if ($null -eq $Values -or $Values.Length -eq 0) { return @() }
    if ($Step -lt 1) { $Step = 1 }
    $count = [int]$Values.Length
    $out = New-Object 'System.Collections.Generic.List[double]'
    for ($i = 0; $i -lt $count; $i += $Step) {
        [double]$sum = 0.0; [int]$n = 0
        $end = $i + $Step; if ($end -gt $count) { $end = $count }
        for ($j = $i; $j -lt $end; $j++) { $sum += [double]$Values[$j]; $n++ }
        [double]$avg = $sum / $n
        $out.Add([double][math]::Round($avg, [int]$Digits))
    }
    return , $out.ToArray()
}

function Get-ChartSeries {
    param($Samples, $FrameStats, [int]$MaxPoints = 400)
    $n = [int]$Samples.Count   # note: @($genericList) throws "Argument types do not match" on PowerShell 5.1
    $step = [int][math]::Max(1, [math]::Ceiling($n / $MaxPoints))
    $series = @{
        t         = Get-Downsampled (Get-Column $Samples 't') $step 0
        cpuCores  = Get-Downsampled (Get-Column $Samples 'cpuCores') $step 2
        cpuThread = Get-Downsampled (Get-Column $Samples 'cpuThread') $step 0
        gpuUtil   = Get-Downsampled (Get-Column $Samples 'gpuUtil') $step 0
        ramGB     = Get-Downsampled (Get-Column $Samples 'ramWsGB') $step 2
        vramGB    = Get-Downsampled (Get-Column $Samples 'vramGB') $step 2
        fpsT      = @(); fps = @()
    }
    if ($FrameStats -and $FrameStats.SecT.Count -gt 1) {
        $fstep = [int][math]::Max(1, [math]::Ceiling($FrameStats.SecT.Count / $MaxPoints))
        $series.fpsT = Get-Downsampled $FrameStats.SecT $fstep 0
        $series.fps = Get-Downsampled $FrameStats.SecFps $fstep 1
    }
    return $series
}

function Save-Session {
    param($Session, [string]$Dir)
    $json = ConvertTo-Json -InputObject $Session -Depth 12
    [IO.File]::WriteAllText((Join-Path $Dir 'session.json'), $json, (New-Object Text.UTF8Encoding($true)))
}

function Read-Session {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) { $Path = Join-Path $Path 'session.json' }
    if (-not (Test-Path -LiteralPath $Path)) { throw (T 'err.noSession' $Path) }
    return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Find-PresentMon {
    if ($PresentMonPath) {
        if (Test-Path -LiteralPath $PresentMonPath) { return (Resolve-Path -LiteralPath $PresentMonPath).Path }
        Write-Warn (T 'warn.pmPathMissing' $PresentMonPath)
        return $null
    }
    $local = @(Get-ChildItem -Path (Join-Path $root 'tools') -Filter 'PresentMon*.exe' -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    if ($local.Count -gt 0) { return $local[0].FullName }
    foreach ($n in 'PresentMon.exe', 'PresentMon-x64.exe', 'PresentMon64a.exe') {
        $c = Get-Command $n -ErrorAction SilentlyContinue
        if ($c) { return $c.Source }
    }
    return $null
}

function Get-PresentMonMajor {
    param([string]$Path)
    try {
        $vi = (Get-Item -LiteralPath $Path).VersionInfo
        foreach ($v in $vi.ProductVersion, $vi.FileVersion) { if ($v -match '^\s*(\d+)\.') { return [int]$Matches[1] } }
    } catch { }
    if ((Split-Path -Leaf $Path) -match 'PresentMon-(\d+)\.') { return [int]$Matches[1] }
    return 2
}

# =====================================================================================================
#  Combine mode
# =====================================================================================================
if ($Combine) {
    if (-not $MinRun -or -not $RecRun) { throw (T 'err.combineArgs') }
    $a = Read-Session $MinRun; $b = Read-Session $RecRun
    $db = Get-HardwareDb $dbPath
    $sys = $a.sys
    if ($a.sys.cpuName -ne $b.sys.cpuName -or $a.sys.gpuName -ne $b.sys.gpuName) { $warnings.Add((T 'warn.combineHw')) }
    $estMin = Get-SpecEstimate -Stats $a.runs[0].stats -Sys $a.sys -Db $db -TargetFps $MinFps -Tier 'min'
    $estRec = Get-SpecEstimate -Stats $b.runs[0].stats -Sys $b.sys -Db $db -TargetFps $RecFps -Tier 'rec'
    # the recommended tier should never come out below the minimum tier
    if ($estRec.ramGB -lt $estMin.ramGB) { $estRec.ramGB = $estMin.ramGB }
    if ($estRec.vramGB -lt $estMin.vramGB) { $estRec.vramGB = $estMin.vramGB }

    $game = $b.game
    if ($a.game.installGB -gt $game.installGB) { $game.installGB = $a.game.installGB }
    if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Resolve-Path -LiteralPath $MinRun).Path) ("{0}_combined" -f (Get-Date -Format 'yyyyMMdd_HHmmss')) }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $session = @{
        tool = 'GameSpecTester'; version = '1.1'; created = (Get-Date -Format 'yyyy-MM-dd HH:mm'); lang = $Lang
        game = $game; sys = $sys; minFps = $MinFps; recFps = $RecFps; combined = $true
        fpsSource = $b.fpsSource
        runs = @($a.runs[0], $b.runs[0]); est = @{ min = $estMin; rec = $estRec }
        warnings = $warnings.ToArray()
    }
    Save-Session $session $OutDir
    $paths = Write-Report -Session $session -OutDir $OutDir -TemplatePath $templatePath
    Write-Host ''
    Write-Host (Get-RequirementsText $session)
    Write-Info (T 'msg.report' $paths.html)
    if (-not $NoOpen) { Start-Process $paths.html }
    return
}

# =====================================================================================================
#  Measure mode
# =====================================================================================================
Write-Host ''
Write-Host (T 'msg.banner') -ForegroundColor Green

if (-not $GamePath -and -not $ProcessName) {
    if (-not (Test-Interactive)) { throw (T 'err.noTarget') }
    Write-Host (T 'prompt.intro1')
    Write-Host (T 'prompt.intro2')
    $GamePath = (Read-Host (T 'prompt.gamePath')).Trim().Trim('"')
    $ProcessName = (Read-Host (T 'prompt.processName')).Trim()
    $d = (Read-Host (T 'prompt.duration')).Trim()
    if ($d -match '^\d+$') { $Duration = [int]$d }
    $Settings = (Read-Host (T 'prompt.settings')).Trim()
    if (-not $GamePath -and -not $ProcessName) { throw (T 'err.noGame') }
}
if ($GamePath) { $GamePath = $GamePath.Trim().Trim('"') }
if ($ProcessName) { $ProcessName = ($ProcessName -replace '\.exe$', '').Trim() }

$isUrl = ($GamePath -match '^[a-zA-Z][a-zA-Z0-9+.\-]*://')
$exePath = ''
if ($GamePath -and -not $isUrl) {
    if (-not (Test-Path -LiteralPath $GamePath)) { throw (T 'err.gameNotFound' $GamePath) }
    $GamePath = (Resolve-Path -LiteralPath $GamePath).Path
    $exePath = $GamePath
    if ([IO.Path]::GetExtension($GamePath) -eq '.lnk') {
        try { $exePath = (New-Object -ComObject WScript.Shell).CreateShortcut($GamePath).TargetPath } catch { $exePath = '' }
    }
}
if (-not $ProcessName) {
    if ($exePath -and [IO.Path]::GetExtension($exePath) -eq '.exe') { $ProcessName = [IO.Path]::GetFileNameWithoutExtension($exePath) }
    else { throw (T 'err.needProcessName') }
}

# ---- PresentMon / elevation
$pmPath = $null
if (-not $NoFps) { $pmPath = Find-PresentMon }
$isAdmin = Test-Admin
if ($pmPath -and -not $isAdmin) {
    $relaunch = $false
    if (-not $NoElevate -and (Test-Interactive)) {
        $ans = (Read-Host (T 'prompt.elevate')).Trim()
        $relaunch = ($ans -eq '' -or $ans -match '^[Yy]')
    }
    if ($relaunch) {
        $al = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"", '-NoElevate')
        $strs = @{ GamePath = $GamePath; GameArgs = $GameArgs; ProcessName = $ProcessName; Label = $Label; Settings = $Settings
                   OutDir = $OutDir; PresentMonPath = $PresentMonPath; InstallDir = $InstallDir; Lang = $Lang }
        foreach ($k in $strs.Keys) { if ($strs[$k]) { $al += "-$k"; $al += ('"' + ([string]$strs[$k]).Replace('"', '\"') + '"') } }
        $nums = @{ Duration = $Duration; WarmupSec = $WarmupSec; WaitSec = $WaitSec; MinFps = $MinFps; RecFps = $RecFps; CoreLimit = $CoreLimit
                   CpuSingleScore = $CpuSingleScore; CpuMultiScore = $CpuMultiScore; GpuScore = $GpuScore }
        foreach ($k in $nums.Keys) { $al += "-$k"; $al += [string]$nums[$k] }
        if ($NoOpen) { $al += '-NoOpen' }
        Start-Process powershell.exe -Verb RunAs -ArgumentList $al
        Write-Info (T 'msg.relaunched')
        return
    }
    Write-Warn (T 'warn.noAdmin')
    $pmPath = $null
}
if (-not $pmPath -and -not $NoFps -and $isAdmin) { Write-Warn (T 'warn.noPresentMon') }

# ---- system
Write-Info (T 'msg.readingSystem')
$db = Get-HardwareDb $dbPath
if (-not $db) { Write-Warn (T 'warn.noDb' $dbPath) }
$sys = Get-TestSystemInfo
Set-SystemScores $sys $db
Write-Host (T 'msg.sysCpu' $sys.cpuName $sys.cpuCores $sys.cpuThreads $sys.scores.st $sys.scores.mt)
Write-Host (T 'msg.sysGpu' $sys.gpuName $sys.gpuVramGB $sys.scores.gpu)
Write-Host (T 'msg.sysRam' $sys.ramGB $sys.display)

# ---- launch / attach
$names = @($ProcessName)
$selfExclude = @($PID)
$roots = @()
$existing = [GST.Native]::FindTree($names, $null, $selfExclude)
if ($existing.Count -gt 0) {
    Write-Info (T 'msg.attach' $ProcessName)
}
elseif ($GamePath) {
    Write-Info (T 'msg.launch' $GamePath)
    if ($isUrl) { Start-Process $GamePath }
    elseif ($isAdmin -and -not $GameArgs) {
        # We are elevated only for PresentMon; start the game through the shell so it runs un-elevated.
        Start-Process explorer.exe -ArgumentList ('"' + $GamePath + '"')
    }
    else {
        $sp = @{ FilePath = $GamePath; PassThru = $true }
        if ($exePath) { $sp.WorkingDirectory = (Split-Path -Parent $exePath) }
        if ($GameArgs) { $sp.ArgumentList = $GameArgs }
        if ($isAdmin) { Write-Warn (T 'warn.elevatedGame') }
        $proc = Start-Process @sp
        if ($proc) { $roots = @($proc.Id) }
    }
}
else {
    Write-Info (T 'msg.waitStart' $ProcessName)
}

$tracked = @()
$waitSw = [Diagnostics.Stopwatch]::StartNew()
while ($true) {
    $tracked = [GST.Native]::FindTree($names, [int[]]$roots, [int[]]$selfExclude)
    if ($tracked.Count -gt 0) { break }
    if ($waitSw.Elapsed.TotalSeconds -ge $WaitSec) { throw (T 'err.waitTimeout' $WaitSec $ProcessName) }
    Start-Sleep -Milliseconds 500
}

# ---- output folder
$gameName = $ProcessName
if ($exePath -and (Test-Path -LiteralPath $exePath)) {
    try { $pn = (Get-Item -LiteralPath $exePath).VersionInfo.ProductName; if ($pn -and $pn.Trim()) { $gameName = $pn.Trim() } } catch { }
}
if (-not $OutDir) {
    $safe = ($ProcessName -replace '[^\w\-\.]', '_')
    $safeLabel = ($Label -replace '[^\w\-\.]', '_')
    $OutDir = Join-Path $root ("results\{0}\{1}_{2}" -f $safe, (Get-Date -Format 'yyyyMMdd_HHmmss'), $safeLabel)
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).Path
$framesCsv = Join-Path $OutDir 'frames.csv'

# ---- CPU core limit
$affinityMask = [long]0
if ($CoreLimit -gt 0) {
    $stepBits = 1
    if ($sys.cpuThreads -ge 2 * $sys.cpuCores) { $stepBits = [int]($sys.cpuThreads / $sys.cpuCores) }
    for ($i = 0; $i -lt $CoreLimit; $i++) { $bit = $i * $stepBits; if ($bit -lt $sys.cpuThreads) { $affinityMask = $affinityMask -bor ([long]1 -shl $bit) } }
    Write-Info (T 'msg.coreLimit' $CoreLimit $affinityMask)
}
$affinityDone = New-Object 'System.Collections.Generic.HashSet[int]'
function Set-GameAffinity {
    param([int[]]$Pids)
    if ($affinityMask -eq 0) { return }
    foreach ($p in $Pids) {
        if ($affinityDone.Contains($p)) { continue }
        try { [Diagnostics.Process]::GetProcessById($p).ProcessorAffinity = [IntPtr]$affinityMask; [void]$affinityDone.Add($p) }
        catch { if ($affinityDone.Count -eq 0) { Write-Warn (T 'warn.affinity' $p $_.Exception.Message) }; [void]$affinityDone.Add($p) }
    }
}

# ---- PresentMon
$pmProc = $null; $pmMajor = 2; $pmSession = 'GameSpecTester'
$fpsSource = T 'fps.none'
[GST.Native]::ResetSampling()
[void][GST.Native]::SampleGpu([int[]]$tracked)   # first call initialises the counter categories (takes a few seconds)
$sw = [Diagnostics.Stopwatch]::StartNew()
if ($pmPath) {
    $pmMajor = Get-PresentMonMajor $pmPath
    if ($pmMajor -ge 2) { $pmArgs = "--output_file `"$framesCsv`" --session_name $pmSession --stop_existing_session --no_console_stats --no_track_input" }
    else { $pmArgs = "-output_file `"$framesCsv`" -session_name $pmSession -stop_existing_session -no_top" }
    try {
        $pmProc = Start-Process -FilePath $pmPath -ArgumentList $pmArgs -WindowStyle Hidden -PassThru
        $sw.Restart()   # t = 0 is the moment PresentMon starts recording, so frame times and samples share one clock
        Start-Sleep -Milliseconds 1200
        if ($pmProc.HasExited) { Write-Warn (T 'warn.pmExited' $pmProc.ExitCode); $pmProc = $null }
        else { $fpsSource = T 'fps.source' $pmMajor (Split-Path -Leaf $pmPath); $selfExclude += $pmProc.Id; Write-Info (T 'msg.pmStarted') }
    } catch { Write-Warn (T 'warn.pmFailed' $_.Exception.Message); $pmProc = $null }
}

function Stop-PresentMon {
    if (-not $pmProc) { return }
    try {
        if (-not $pmProc.HasExited) {
            if ($pmMajor -ge 2) { $a = "--terminate_existing_session --session_name $pmSession" } else { $a = "-terminate_existing -session_name $pmSession" }
            Start-Process -FilePath $pmPath -ArgumentList $a -WindowStyle Hidden -Wait
            if (-not $pmProc.WaitForExit(8000)) { $pmProc.Kill() }
        }
    } catch { try { $pmProc.Kill() } catch { } }
}

# ---- sampling loop
Write-Host ''
if ($Duration -gt 0) { Write-Info (T 'msg.startTimed' $WarmupSec $Duration) }
else { Write-Info (T 'msg.startOpen' $WarmupSec) }

Set-GameAffinity $tracked
$everPids = New-Object 'System.Collections.Generic.HashSet[int]'
foreach ($p in $tracked) { [void]$everPids.Add($p) }
$samples = New-Object 'System.Collections.Generic.List[object]'
# prime the delta counters right before the loop so the first sample covers exactly one interval
[void][GST.Native]::SampleGpu([int[]]$tracked)
[void][GST.Native]::SampleProcs([int[]]$tracked, $true)
$prevT = $sw.Elapsed.TotalSeconds
$prevSys = [GST.Native]::SystemTimes()
$tick = [int][math]::Floor($prevT)
$gone = 0; $mainPid = 0; $mainName = $ProcessName; $apiText = ''; $is64 = -1
$gpuErrShown = $false; $cpuUnreadable = 0
$redirected = $false
try { $redirected = [Console]::IsOutputRedirected } catch { $redirected = $true }
$stopReason = T 'stop.gameClosed'
$phaseWarm = T 'phase.warmup'; $phaseMeasure = T 'phase.measure'; $statusFmt = T 'status.line'

try {
    while ($true) {
        $tick++
        $sleep = [int]($tick * 1000 - $sw.ElapsedMilliseconds)
        if ($sleep -gt 0) { Start-Sleep -Milliseconds $sleep } else { $tick = [int][math]::Floor($sw.Elapsed.TotalSeconds) }

        if ($tick % 3 -eq 0) {
            $tracked = [GST.Native]::FindTree($names, [int[]]$tracked, [int[]]$selfExclude)
            foreach ($p in $tracked) { [void]$everPids.Add($p) }
            Set-GameAffinity $tracked
        }

        $ps = [GST.Native]::SampleProcs([int[]]$tracked, $true)
        $now = $sw.Elapsed.TotalSeconds
        $dt = $now - $prevT; $prevT = $now
        $gs = [GST.Native]::SampleGpu([int[]]$tracked)
        $st = [GST.Native]::SystemTimes()
        $mem = [GST.Native]::MemoryStatus()

        if ($ps.Alive -eq 0) {
            $gone++
            # a launcher may hand over to another process: rescan immediately before giving up
            $tracked = [GST.Native]::FindTree($names, $null, [int[]]$selfExclude)
            if ($gone -ge 3 -and $tracked.Count -eq 0) { break }
            $prevSys = $st
            continue
        }
        $gone = 0
        if ($dt -le 0.05) { continue }
        if ($ps.Readable -lt $ps.Alive) { $cpuUnreadable++ }
        if (-not $gs.Ok -and -not $gpuErrShown) { $gpuErrShown = $true; Write-Warn (T 'warn.gpuCounter' $gs.Error) }

        $dTot = $st[1] - $prevSys[1]; $sysCpu = 0.0
        if ($dTot -gt 0) { $sysCpu = 100.0 * (1.0 - ($st[0] - $prevSys[0]) / $dTot) }
        $prevSys = $st
        $mainPid = $ps.MainPid; if ($ps.MainName) { $mainName = $ps.MainName }

        $s = [pscustomobject]@{
            t             = [math]::Round($now, 1)
            cpuCores      = [math]::Round($ps.CpuDeltaSec / $dt, 3)
            cpuThread     = [math]::Round([math]::Min(100.0, 100.0 * $ps.MaxThreadDeltaSec / $dt), 1)
            sysCpu        = [math]::Round([math]::Max(0.0, $sysCpu), 1)
            ramWsGB       = [math]::Round($ps.WorkingSet / 1GB, 3)
            ramPrivGB     = [math]::Round($ps.PrivateBytes / 1GB, 3)
            sysRamUsedGB  = [math]::Round(($mem[0] - $mem[1]) / 1GB, 2)
            gpuUtil       = $(if ($gs.Ok) { [math]::Round($gs.ProcUtilMax, 1) } else { $null })
            gpuUtilTotal  = $(if ($gs.Ok) { [math]::Round($gs.TotalUtil3D, 1) } else { $null })
            vramGB        = $(if ($gs.Ok) { [math]::Round($gs.ProcDedicated / 1GB, 3) } else { $null })
            vramSharedGB  = $(if ($gs.Ok) { [math]::Round($gs.ProcShared / 1GB, 3) } else { $null })
            adapterVramGB = $(if ($gs.Ok) { [math]::Round($gs.AdapterDedicated / 1GB, 3) } else { $null })
            ioReadMBs     = [math]::Round($ps.IoReadDelta / 1MB / $dt, 2)
            ioWriteMBs    = [math]::Round($ps.IoWriteDelta / 1MB / $dt, 2)
            threads       = $ps.Threads
            procs         = $ps.Alive
        }
        $samples.Add($s)

        if ($samples.Count -eq 10 -or ($apiText -eq '' -and $samples.Count % 30 -eq 0)) {
            if ($is64 -lt 0) { $is64 = [GST.Native]::Is64BitProcess($mainPid) }
            $apiText = Get-GraphicsApiText $mainPid
        }

        $phase = $phaseMeasure; if ($now -lt $WarmupSec) { $phase = $phaseWarm }
        $line = ($statusFmt -f $phase, [TimeSpan]::FromSeconds($now), $s.cpuCores, $s.cpuThread, $s.ramWsGB, [double]$s.gpuUtil, [double]$s.vramGB)
        if ($redirected) { if ($samples.Count % 10 -eq 0) { Write-Host $line } }
        else { Write-Host ("`r" + $line + '   ') -NoNewline }

        if ($Duration -gt 0 -and $now -ge ($WarmupSec + $Duration)) { $stopReason = T 'stop.duration'; break }
        try {
            if (-not [Console]::IsInputRedirected -and [Console]::KeyAvailable) {
                if ([Console]::ReadKey($true).Key -eq 'Q') { $stopReason = T 'stop.userQ'; break }
            }
        } catch { }
    }
}
finally {
    Write-Host ''
    Stop-PresentMon
}

Write-Info (T 'msg.finished' $stopReason $samples.Count)
if ($samples.Count -lt 5) { throw (T 'err.tooFewSamples') }
if ($cpuUnreadable -gt 0) { $warnings.Add((T 'warn.cpuUnreadable')) }
$samples | Export-Csv -LiteralPath (Join-Path $OutDir 'samples.csv') -NoTypeInformation -Encoding UTF8

# ---- frames
$frameData = $null; $frameStats = $null
if ($pmProc -and (Test-Path -LiteralPath $framesCsv)) {
    $pidArr = New-Object int[] $everPids.Count; $everPids.CopyTo($pidArr)
    $frameData = [GST.Native]::ParseFrames($framesCsv, $pidArr, [string[]]@($names + $mainName))
    if ($frameData.Error) {
        Write-Warn (T 'warn.fpsUnusable' $frameData.Error)
        $warnings.Add((T 'warn.pmNoCapture' $frameData.Error)); $frameData = $null
    }
    else {
        $lastT = $samples[$samples.Count - 1].t + 1.0
        $frameStats = [GST.Native]::ComputeFrameStats($frameData, $WarmupSec, $lastT)
        if ($frameStats.Frames -lt 30) { $frameStats = [GST.Native]::ComputeFrameStats($frameData, 0, $lastT) }
        if ($frameStats.Frames -lt 30) { Write-Warn (T 'warn.fpsTooFew'); $frameStats = $null }
    }
}
elseif ($pmProc) { $warnings.Add((T 'warn.pmNoOutput')) }
if (-not $frameStats -and $pmProc) { $fpsSource += (T 'fps.noData') }

# ---- stats + estimate
$stats = Get-RunStats -Samples $samples -WarmupSec $WarmupSec -FrameStats $frameStats -FrameData $frameData -Sys $sys -CoreLimit $CoreLimit
if ($CoreLimit -gt 0) { $warnings.Add((T 'warn.coreLimited' $CoreLimit)) }
$estMin = Get-SpecEstimate -Stats $stats -Sys $sys -Db $db -TargetFps $MinFps -Tier 'min'
$estRec = Get-SpecEstimate -Stats $stats -Sys $sys -Db $db -TargetFps $RecFps -Tier 'rec'

# ---- game facts
if (-not $exePath -and $mainPid) { try { $exePath = [Diagnostics.Process]::GetProcessById($mainPid).MainModule.FileName } catch { } }
$installRoot = $InstallDir
if (-not $installRoot) { $installRoot = Get-InstallRoot $exePath }
$installGB = 0
if ($installRoot -and (Test-Path -LiteralPath $installRoot)) {
    Write-Info (T 'msg.folderSize' $installRoot)
    $installGB = Get-FolderSizeGB $installRoot
}
$game = @{
    name = $gameName; exe = $(if ($exePath) { $exePath } else { $GamePath }); processName = $mainName
    is64 = $is64; apiText = $apiText; installDir = $installRoot; installGB = $installGB
    driveType = $(if ($installRoot) { Get-DriveKind $installRoot } else { '' })
}

$run = @{
    label = $Label; settings = $Settings; started = (Get-Date).AddSeconds(-$sw.Elapsed.TotalSeconds).ToString('yyyy-MM-dd HH:mm:ss')
    stats = $stats; series = (Get-ChartSeries $samples $frameStats); outDir = $OutDir
}
$session = @{
    tool = 'GameSpecTester'; version = '1.1'; created = (Get-Date -Format 'yyyy-MM-dd HH:mm'); lang = $Lang
    game = $game; sys = $sys; minFps = $MinFps; recFps = $RecFps; combined = $false
    fpsSource = $fpsSource
    runs = @($run); est = @{ min = $estMin; rec = $estRec }
    warnings = $warnings.ToArray()
}
Save-Session $session $OutDir
$paths = Write-Report -Session $session -OutDir $OutDir -TemplatePath $templatePath

Write-Host ''
Write-Host '---------------------------------------------------------------' -ForegroundColor Green
Write-Host (Get-RequirementsText $session)
if ($stats.fps) { Write-Host (T 'msg.summaryFps' $stats.fps.avg $stats.fps.p1low (Get-BottleneckText $stats.bottleneck)) }
else { Write-Host (T 'msg.summaryNoFps' (Get-BottleneckText $stats.bottleneck)) }
foreach ($w in $warnings) { Write-Warn $w }
Write-Host '---------------------------------------------------------------' -ForegroundColor Green
Write-Info (T 'msg.report' $paths.html)
Write-Info (T 'msg.data' $OutDir)
if (-not $NoOpen) { try { Start-Process $paths.html } catch { } }
