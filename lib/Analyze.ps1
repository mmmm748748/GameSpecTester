# GameSpecTester - statistics and requirement estimation
# (dot-sourced by GameSpecTester.ps1 after lib\I18n.ps1)

function ConvertTo-SafeNumber {
    param($Value, [int]$Digits = 2)
    if ($null -eq $Value) { return $null }
    $d = [double]$Value
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return $null }
    return [math]::Round($d, $Digits)
}

function Get-Percentile {
    param([double[]]$Values, [double]$P)
    if ($null -eq $Values -or $Values.Count -eq 0) { return $null }
    $a = [double[]]$Values.Clone()
    [Array]::Sort($a)
    $rank = $P / 100.0 * ($a.Count - 1)
    $lo = [int][math]::Floor($rank); $hi = [int][math]::Ceiling($rank)
    if ($lo -eq $hi) { return $a[$lo] }
    return $a[$lo] + ($a[$hi] - $a[$lo]) * ($rank - $lo)
}

function Get-SeriesStats {
    param([double[]]$Values)
    if ($null -eq $Values -or $Values.Count -eq 0) { return @{ avg = $null; p95 = $null; max = $null; min = $null } }
    $sum = 0.0; $mx = [double]::MinValue; $mn = [double]::MaxValue
    foreach ($v in $Values) { $sum += $v; if ($v -gt $mx) { $mx = $v }; if ($v -lt $mn) { $mn = $v } }
    return @{ avg = $sum / $Values.Count; p95 = (Get-Percentile $Values 95); max = $mx; min = $mn }
}

function Get-TierUp {
    # smallest tier >= value
    param([double]$Value, [double[]]$Tiers)
    foreach ($t in $Tiers) { if ($t -ge ($Value - 0.0001)) { return $t } }
    return $Tiers[$Tiers.Count - 1]
}

function Get-NextTier {
    param([double]$Value, [double[]]$Tiers)
    foreach ($t in $Tiers) { if ($t -gt $Value) { return $t } }
    return $Tiers[$Tiers.Count - 1]
}

$script:RamTiers  = [double[]](4, 8, 12, 16, 24, 32, 48, 64, 96, 128)
$script:VramTiers = [double[]](1, 2, 3, 4, 6, 8, 10, 12, 16, 20, 24, 32)

function Get-Column {
    param($Samples, [string]$Name)
    $list = New-Object 'System.Collections.Generic.List[double]'
    foreach ($s in $Samples) { $v = $s.$Name; if ($null -ne $v) { $list.Add([double]$v) } }
    return , $list.ToArray()
}

function Get-RunStats {
    <# Turns raw 1 Hz samples (+ optional PresentMon frame stats) into the summary used for estimation. #>
    param($Samples, [double]$WarmupSec, $FrameStats, $FrameData, $Sys, [int]$CoreLimit = 0)

    $used = @($Samples | Where-Object { $_.t -ge $WarmupSec })
    $warmApplied = $true
    if ($used.Count -lt 5) { $used = @($Samples | ForEach-Object { $_ }); $warmApplied = $false }
    if ($used.Count -eq 0) { return $null }

    $cores  = Get-SeriesStats (Get-Column $used 'cpuCores')
    $thr    = Get-SeriesStats (Get-Column $used 'cpuThread')
    $sysCpu = Get-SeriesStats (Get-Column $used 'sysCpu')
    $ws     = Get-SeriesStats (Get-Column $used 'ramWsGB')
    $priv   = Get-SeriesStats (Get-Column $used 'ramPrivGB')
    $sysRam = Get-SeriesStats (Get-Column $used 'sysRamUsedGB')
    $gpu    = Get-SeriesStats (Get-Column $used 'gpuUtil')
    $gpuAll = Get-SeriesStats (Get-Column $used 'gpuUtilTotal')
    $vram   = Get-SeriesStats (Get-Column $used 'vramGB')
    $vramSh = Get-SeriesStats (Get-Column $used 'vramSharedGB')
    $vramAd = Get-SeriesStats (Get-Column $used 'adapterVramGB')
    $ioR    = Get-SeriesStats (Get-Column $used 'ioReadMBs')
    $ioW    = Get-SeriesStats (Get-Column $used 'ioWriteMBs')

    $gpuOk = ($null -ne $gpu.avg)
    $logical = [int]$Sys.cpuThreads
    $effLogical = $logical
    if ($CoreLimit -gt 0 -and $CoreLimit -lt $logical) { $effLogical = $CoreLimit }

    $saturated = $false
    if ($Sys.gpuVramGB -gt 0 -and $null -ne $vramAd.max) { $saturated = ($vramAd.max -ge 0.92 * $Sys.gpuVramGB) }

    $fps = $null
    if ($FrameStats -and $FrameStats.Frames -ge 30) {
        $fps = @{
            avg          = ConvertTo-SafeNumber $FrameStats.AvgFps 1
            median       = ConvertTo-SafeNumber $FrameStats.MedianFps 1
            p1low        = ConvertTo-SafeNumber $FrameStats.P1LowFps 1
            p01low       = ConvertTo-SafeNumber $FrameStats.P01LowFps 1
            frames       = $FrameStats.Frames
            durationSec  = ConvertTo-SafeNumber $FrameStats.DurationSec 1
            maxFrameMs   = ConvertTo-SafeNumber $FrameStats.MaxFrameMs 1
            gpuBusyRatio = $(if ($FrameStats.GpuBusyRatio -ge 0) { ConvertTo-SafeNumber $FrameStats.GpuBusyRatio 3 } else { $null })
            cpuBusyRatio = $(if ($FrameStats.CpuBusyRatio -ge 0) { ConvertTo-SafeNumber $FrameStats.CpuBusyRatio 3 } else { $null })
            runtime      = $(if ($FrameData) { $FrameData.Runtime } else { '' })
            presentMode  = $(if ($FrameData) { $FrameData.PresentMode } else { '' })
            app          = $(if ($FrameData) { $FrameData.App } else { '' })
        }
    }

    # ---- bottleneck
    $gpuLoad = 0.0
    if ($gpuOk) { $gpuLoad = [double]$gpu.p95 }
    if ($fps -and $null -ne $fps.gpuBusyRatio) { $gpuLoad = [math]::Max($gpuLoad, 100.0 * $fps.gpuBusyRatio) }
    # A very steady average sitting right on a common limit while the GPU has headroom usually means a frame cap / v-sync.
    $capSuspect = $false
    if ($fps -and $gpuLoad -lt 85 -and $fps.p1low -ge 0.85 * $fps.avg) {
        foreach ($c in 30, 60, 72, 75, 90, 100, 120, 144, 165, 240) { if ([math]::Abs($fps.avg - $c) -le 0.025 * $c) { $capSuspect = $true } }
    }
    $bottleneck = 'none'
    if ($gpuLoad -ge 90) { $bottleneck = 'gpu' }
    elseif ($null -ne $thr.p95 -and $thr.p95 -ge 90) { $bottleneck = 'cpu-thread' }
    elseif ($capSuspect) { $bottleneck = 'cap' }
    elseif ($fps -and $null -ne $fps.cpuBusyRatio -and $fps.cpuBusyRatio -ge 0.9 -and $gpuLoad -lt 85) { $bottleneck = 'cpu-frame' }
    elseif ($null -ne $cores.p95 -and $cores.p95 -ge 0.9 * $effLogical) { $bottleneck = 'cpu-multi' }

    return @{
        sampleCount   = $used.Count
        measuredSec   = $used.Count
        warmupSec     = $(if ($warmApplied) { $WarmupSec } else { 0 })
        coreLimit     = $CoreLimit
        cpu  = @{
            coresAvg = ConvertTo-SafeNumber $cores.avg; coresP95 = ConvertTo-SafeNumber $cores.p95; coresMax = ConvertTo-SafeNumber $cores.max
            threadAvg = ConvertTo-SafeNumber $thr.avg 1; threadP95 = ConvertTo-SafeNumber $thr.p95 1; threadMax = ConvertTo-SafeNumber $thr.max 1
            sysAvg = ConvertTo-SafeNumber $sysCpu.avg 1; sysP95 = ConvertTo-SafeNumber $sysCpu.p95 1
        }
        ram  = @{
            wsAvgGB = ConvertTo-SafeNumber $ws.avg; wsPeakGB = ConvertTo-SafeNumber $ws.max; privPeakGB = ConvertTo-SafeNumber $priv.max
            sysUsedPeakGB = ConvertTo-SafeNumber $sysRam.max
        }
        gpu  = @{
            ok = $gpuOk
            utilAvg = ConvertTo-SafeNumber $gpu.avg 1; utilP95 = ConvertTo-SafeNumber $gpu.p95 1; utilMax = ConvertTo-SafeNumber $gpu.max 1
            totalAvg = ConvertTo-SafeNumber $gpuAll.avg 1; totalP95 = ConvertTo-SafeNumber $gpuAll.p95 1
            load = ConvertTo-SafeNumber $gpuLoad 1
        }
        vram = @{
            avgGB = ConvertTo-SafeNumber $vram.avg; peakGB = ConvertTo-SafeNumber $vram.max; sharedPeakGB = ConvertTo-SafeNumber $vramSh.max
            adapterPeakGB = ConvertTo-SafeNumber $vramAd.max; adapterTotalGB = $Sys.gpuVramGB; saturated = $saturated
        }
        io   = @{ readAvgMBs = ConvertTo-SafeNumber $ioR.avg; readP95MBs = ConvertTo-SafeNumber $ioR.p95; readMaxMBs = ConvertTo-SafeNumber $ioR.max; writeAvgMBs = ConvertTo-SafeNumber $ioW.avg }
        fps  = $fps
        bottleneck = $bottleneck
        fpsCapSuspect = $capSuspect
    }
}

function Get-HardwareDb {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Find-HardwareMatch {
    param($List, [string]$Name)
    if (-not $List -or -not $Name) { return $null }
    foreach ($e in $List) { if ($Name -match $e.match) { return $e } }
    return $null
}

function Select-CpuCandidates {
    param($Db, [double]$ReqSt, [double]$ReqMt, [int]$Threads)
    $out = @()
    foreach ($vendor in 'Intel', 'AMD') {
        $c = @($Db.cpus | Where-Object { $_.vendor -eq $vendor } | Sort-Object mt, st |
               Where-Object { $_.st -ge $ReqSt -and $_.mt -ge $ReqMt -and $_.threads -ge $Threads } | Select-Object -First 1)
        if ($c.Count -gt 0) { $out += $c[0] }
    }
    return , $out
}

function Select-GpuCandidates {
    param($Db, [double]$ReqScore, [double]$ReqVram)
    $out = @()
    foreach ($vendor in 'NVIDIA', 'AMD', 'Intel') {
        $c = @($Db.gpus | Where-Object { $_.vendor -eq $vendor } | Sort-Object score |
               Where-Object { $_.score -ge $ReqScore -and $_.vram -ge $ReqVram } | Select-Object -First 1)
        if ($c.Count -gt 0) { $out += $c[0] }
    }
    return , $out
}

function Get-SpecEstimate {
    <#
      Translates the measured load of one run into the hardware needed to hit $TargetFps.
        min : hardware running flat out (no headroom) at the target frame rate
        rec : 15-20 % headroom at the target frame rate
      Without FPS data there is nothing to scale against, so "min" = reproduce what this PC did
      and "rec" = 1.5x that. The result carries a confidence rating that says so.
    #>
    param($Stats, $Sys, $Db, [double]$TargetFps, [ValidateSet('min', 'rec')][string]$Tier)

    $notes = New-Object 'System.Collections.Generic.List[string]'
    $hasFps = ($null -ne $Stats.fps -and $Stats.fps.avg -gt 0)

    if ($hasFps) {
        $scale = $TargetFps / [double]$Stats.fps.avg
        if ($Tier -eq 'min') { $hrGpu = 1.0; $hrCpu = 1.0 } else { $hrGpu = 0.85; $hrCpu = 0.80 }
    }
    else {
        if ($Tier -eq 'min') { $scale = 1.0 } else { $scale = 1.5 }
        $hrGpu = 1.0; $hrCpu = 1.0
    }
    # CPU cost per frame has a fixed part (simulation, audio, streaming), so scale it down more gently than the GPU.
    $cpuScale = $scale
    if ($scale -lt 1) { $cpuScale = [math]::Pow($scale, 0.85) }

    $logical = [math]::Max(1, [int]$Sys.cpuThreads)
    $gpuFrac = 0.0
    if ($Stats.gpu.ok) { $gpuFrac = [double]$Stats.gpu.load / 100.0 }
    $gpuFrac = [math]::Min(1.0, [math]::Max(0.03, $gpuFrac))
    $thrFrac = [math]::Min(1.0, [math]::Max(0.05, [double]$Stats.cpu.threadP95 / 100.0))
    $coreFrac = [math]::Min(1.0, [math]::Max(0.02, [double]$Stats.cpu.coresP95 / $logical))
    if ($hasFps -and $Stats.bottleneck -eq 'cpu-frame') {
        # PresentMon says the CPU side of each frame fills the whole frame time: the frame rate is CPU-limited even though
        # no single thread reads 100 % (work is handed between threads), so single-thread speed must scale with the FPS target.
        $thrFrac = [math]::Max($thrFrac, [math]::Min(1.0, [double]$Stats.fps.cpuBusyRatio))
        $notes.Add((T 'note.cpuFrame' (100 * [double]$Stats.fps.cpuBusyRatio)))
    }
    if ($Stats.fpsCapSuspect) { $notes.Add((T 'note.fpsCap' $Stats.fps.avg)) }

    $relGpu = $gpuFrac * $scale / $hrGpu
    $relSt = $thrFrac * $cpuScale / $hrCpu
    $relMt = $coreFrac * $cpuScale / $hrCpu

    $threadsNeeded = [int][math]::Max(2, [math]::Ceiling([double]$Stats.cpu.coresP95 * [math]::Min(1.0, $cpuScale)))
    if ($Tier -eq 'rec') { $threadsNeeded = [int][math]::Max(4, $threadsNeeded + 2) }

    # ---- memory
    $gameMem = [math]::Max([double]$Stats.ram.wsPeakGB, 0.8 * [double]$Stats.ram.privPeakGB)
    if ($Tier -eq 'min') { $ramGB = Get-TierUp ($gameMem + 2.5) $script:RamTiers }
    else { $ramGB = Get-TierUp ($gameMem * 1.5 + 4.0) $script:RamTiers }

    $vramPeak = 0.0
    if ($null -ne $Stats.vram.peakGB) { $vramPeak = [double]$Stats.vram.peakGB }
    if ($Tier -eq 'min') { $vramGB = Get-TierUp $vramPeak $script:VramTiers }
    else {
        $vramGB = Get-TierUp ($vramPeak * 1.25) $script:VramTiers
        if ($Stats.vram.saturated) { $vramGB = [math]::Max($vramGB, (Get-NextTier (Get-TierUp $vramPeak $script:VramTiers) $script:VramTiers)) }
    }
    if ($Stats.vram.saturated) { $notes.Add((T 'note.vramSaturated' $Stats.vram.adapterPeakGB $Sys.gpuVramGB)) }

    # ---- named hardware
    $cpuNames = @(); $gpuNames = @()
    $reqSt = $null; $reqMt = $null; $reqGpu = $null
    if ($Db -and $Sys.scores.st -gt 0 -and $Sys.scores.mt -gt 0) {
        $reqSt = $relSt * $Sys.scores.st; $reqMt = $relMt * $Sys.scores.mt
        $cands = Select-CpuCandidates $Db $reqSt $reqMt $threadsNeeded
        $cpuNames = @($cands | ForEach-Object { $_.name })
        if ($cpuNames.Count -eq 0) { $notes.Add((T 'note.cpuOverDb')) }
    }
    if ($Db -and $Sys.scores.gpu -gt 0) {
        $reqGpu = $relGpu * $Sys.scores.gpu
        $cands = Select-GpuCandidates $Db $reqGpu $vramGB
        # an integrated GPU is only worth listing when the requirement is genuinely low
        $gpuNames = @($cands | Where-Object { $_.vendor -ne 'Intel' -or $reqGpu -le 3000 } | ForEach-Object { $_.name })
        if ($gpuNames.Count -eq 0) { $notes.Add((T 'note.gpuOverDb')) }
    }

    # ---- confidence
    $level = 3
    if (-not $hasFps) { $level = 1; $notes.Add((T 'note.noFps')) }
    else {
        if ($scale -gt 2.0 -or $scale -lt 0.4) {
            $level = [math]::Min($level, 2)
            $notes.Add((T 'note.scaleFar' $Stats.fps.avg $TargetFps $scale))
        }
        if ($scale -gt 1.0) { $notes.Add((T 'note.extrapolated' $TargetFps)) }
    }
    if ($Stats.measuredSec -lt 60) { $level = [math]::Min($level, 1); $notes.Add((T 'note.shortRun' $Stats.measuredSec)) }
    elseif ($Stats.measuredSec -lt 180) { $level = [math]::Min($level, 2) }
    if ($Stats.vram.saturated) { $level = [math]::Min($level, 2) }
    if ($Stats.fpsCapSuspect) { $level = [math]::Min($level, 2) }
    if (-not ($Sys.scores.gpu -gt 0)) { $level = [math]::Min($level, 2); $notes.Add((T 'note.gpuUnknown')) }
    if (-not ($Sys.scores.st -gt 0)) { $level = [math]::Min($level, 2); $notes.Add((T 'note.cpuUnknown')) }
    if (-not $Stats.gpu.ok) { $level = 1; $notes.Add((T 'note.noGpuCounter')) }
    $confidence = @('', 'low', 'medium', 'high')[$level]

    return @{
        tier = $Tier; targetFps = $TargetFps; hasFps = $hasFps
        fpsScale = ConvertTo-SafeNumber $scale 3
        cpu = @{
            relSt = ConvertTo-SafeNumber $relSt 3; relMt = ConvertTo-SafeNumber $relMt 3
            reqSt = ConvertTo-SafeNumber $reqSt 0; reqMt = ConvertTo-SafeNumber $reqMt 0
            threads = $threadsNeeded; names = $cpuNames
        }
        gpu = @{ rel = ConvertTo-SafeNumber $relGpu 3; reqScore = ConvertTo-SafeNumber $reqGpu 0; names = $gpuNames }
        vramGB = $vramGB; ramGB = $ramGB
        confidence = $confidence
        notes = $notes.ToArray()
    }
}
