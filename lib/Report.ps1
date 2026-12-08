# GameSpecTester - report generation (HTML + plain text)
# (dot-sourced by GameSpecTester.ps1 after lib\I18n.ps1)

function ConvertTo-Html-Text { param($Text) return [System.Net.WebUtility]::HtmlEncode([string]$Text) }

function Format-Num {
    param($Value, [int]$Digits = 1, [string]$Empty = '–')
    if ($null -eq $Value) { return $Empty }
    return ([double]$Value).ToString("N$Digits", [Globalization.CultureInfo]::InvariantCulture)
}

function Get-BottleneckText {
    param([string]$Code)
    switch ($Code) {
        'gpu'        { T 'bottleneck.gpu' }
        'cpu-thread' { T 'bottleneck.cpuThread' }
        'cpu-multi'  { T 'bottleneck.cpuMulti' }
        'cpu-frame'  { T 'bottleneck.cpuFrame' }
        'cap'        { T 'bottleneck.cap' }
        default      { T 'bottleneck.none' }
    }
}

function Get-ConfidenceText {
    param([string]$Code)
    switch ($Code) { 'high' { T 'confidence.high' } 'medium' { T 'confidence.medium' } default { T 'confidence.low' } }
}

function Get-TierName { param([string]$Tier) if ($Tier -eq 'min') { T 'tier.min' } else { T 'tier.rec' } }

function Get-SpecRows {
    <# Returns the rows of one requirement block as @{k; v; s} (label, value, small print). #>
    param($Est, $Session, $Run)
    $sys = $Session.sys; $game = $Session.game
    $rows = @()

    if ($game.is64 -eq 0) { $os = T 'spec.osAny' } else { $os = T 'spec.os64' }
    $rows += @{ k = (T 'spec.os'); v = $os; s = (T 'spec.osSmall' $sys.osCaption) }

    $pctSt = [math]::Round(100 * $Est.cpu.relSt); $pctMt = [math]::Round(100 * $Est.cpu.relMt)
    $cpuNames = @($Est.cpu.names | Where-Object { $_ })
    $gpuNames = @($Est.gpu.names | Where-Object { $_ })
    if ($cpuNames.Count -gt 0) { $cpuV = T 'spec.orEquivalent' ($cpuNames -join ' / ') }
    else { $cpuV = T 'spec.relative' $sys.cpuName ([math]::Max($pctSt, $pctMt)) }
    $rows += @{ k = (T 'spec.cpu'); v = $cpuV; s = (T 'spec.cpuSmall' $pctSt $pctMt $Est.cpu.threads) }

    $rows += @{ k = (T 'spec.ram'); v = (T 'spec.ramValue' $Est.ramGB); s = (T 'spec.ramSmall' (Format-Num $Run.stats.ram.wsPeakGB 2) (Format-Num $Run.stats.ram.privPeakGB 2)) }

    $pctG = [math]::Round(100 * $Est.gpu.rel)
    if ($gpuNames.Count -gt 0) { $gpuV = T 'spec.orEquivalent' ($gpuNames -join ' / ') }
    else { $gpuV = T 'spec.relative' $sys.gpuName $pctG }
    $rows += @{ k = (T 'spec.gpu'); v = $gpuV; s = (T 'spec.gpuSmall' $pctG) }

    $rows += @{ k = (T 'spec.vram'); v = (T 'spec.vramValue' $Est.vramGB); s = (T 'spec.vramSmall' (Format-Num $Run.stats.vram.peakGB 2)) }

    if ($game.apiText) { $rows += @{ k = (T 'spec.api'); v = $game.apiText; s = (T 'spec.apiSmall') } }

    if ($game.installGB -gt 0) {
        $st = T 'spec.storageValue' ([math]::Ceiling($game.installGB))
        $ss = T 'spec.storageSmall' (Format-Num $game.installGB 1)
        if ($Est.tier -eq 'rec' -and $Run.stats.io.readP95MBs -ge 20) { $st += (T 'spec.storageSsd'); $ss += (T 'spec.storageIo' (Format-Num $Run.stats.io.readP95MBs 0)) }
        $rows += @{ k = (T 'spec.storage'); v = $st; s = $ss }
    }
    return , $rows
}

function Get-RequirementsText {
    param($Session)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine((T 'txt.title' $Session.game.name))
    [void]$sb.AppendLine((T 'txt.header' $Session.created $Session.sys.cpuName $Session.sys.gpuName $Session.sys.ramGB))
    [void]$sb.AppendLine('')
    $pairs = @(@('min', 0), @('rec', ($Session.runs.Count - 1)))
    foreach ($p in $pairs) {
        $est = $Session.est.($p[0]); $run = $Session.runs[$p[1]]
        $setting = ''
        if ($run.settings) { $setting = T 'txt.settingPart' $run.settings }
        [void]$sb.AppendLine((T 'txt.tierLine' (Get-TierName $p[0]) $est.targetFps $setting (Get-ConfidenceText $est.confidence)))
        foreach ($r in (Get-SpecRows $est $Session $run)) { [void]$sb.AppendLine(("  {0}: {1}" -f $r.k, $r.v)) }
        [void]$sb.AppendLine('')
    }
    return $sb.ToString()
}

function Get-Tile {
    param($Key, $Value, $Unit, $Detail)
    return "<div class=`"tile`"><div class=`"k`">$Key</div><div class=`"v`">$Value<span>$Unit</span></div><div class=`"d`">$Detail</div></div>"
}

function Get-RunSectionHtml {
    param($Session, $Run, [int]$Index)
    $s = $Run.stats
    $h = New-Object System.Text.StringBuilder
    $title = T 'run.title'
    if ($Session.runs.Count -gt 1) { $title = T 'run.titleLabel' (ConvertTo-Html-Text $Run.label) }
    [void]$h.AppendLine("<h2>$title</h2>")
    $meta = @(T 'run.measured' $s.measuredSec)
    if ($s.warmupSec -gt 0) { $meta += T 'run.warmup' $s.warmupSec }
    if ($Run.settings) { $meta += T 'run.settings' (ConvertTo-Html-Text $Run.settings) }
    if ($s.coreLimit -gt 0) { $meta += T 'run.coreLimit' $s.coreLimit }
    if ($s.fps -and $s.fps.presentMode) { $meta += T 'run.presentMode' (ConvertTo-Html-Text $s.fps.presentMode) }
    [void]$h.AppendLine("<p class=`"sub`">$($meta -join (T 'sep'))</p>")

    [void]$h.AppendLine('<div class="tiles">')
    if ($s.fps) {
        [void]$h.AppendLine((Get-Tile (T 'tile.avgFps') (Format-Num $s.fps.avg 1) '' (T 'tile.median' (Format-Num $s.fps.median 1))))
        [void]$h.AppendLine((Get-Tile (T 'tile.p1low') (Format-Num $s.fps.p1low 1) '' (T 'tile.p01low' (Format-Num $s.fps.p01low 1))))
    }
    else {
        [void]$h.AppendLine((Get-Tile (T 'tile.avgFps') '–' '' (T 'tile.noFps')))
    }
    [void]$h.AppendLine((Get-Tile (T 'tile.cpu') (Format-Num $s.cpu.coresP95 2) (T 'unit.cores') (T 'tile.avgMax' (Format-Num $s.cpu.coresAvg 2) (Format-Num $s.cpu.coresMax 2))))
    [void]$h.AppendLine((Get-Tile (T 'tile.thread') (Format-Num $s.cpu.threadP95 0) '%' (T 'tile.avgPct' (Format-Num $s.cpu.threadAvg 0))))
    [void]$h.AppendLine((Get-Tile (T 'tile.gpu') (Format-Num $s.gpu.utilP95 0) '%' (T 'tile.avgPct' (Format-Num $s.gpu.utilAvg 0))))
    [void]$h.AppendLine((Get-Tile (T 'tile.ram') (Format-Num $s.ram.wsPeakGB 2) 'GB' (T 'tile.commit' (Format-Num $s.ram.privPeakGB 2))))
    [void]$h.AppendLine((Get-Tile (T 'tile.vram') (Format-Num $s.vram.peakGB 2) 'GB' (T 'tile.vramSystem' (Format-Num $s.vram.adapterPeakGB 2) (Format-Num $s.vram.adapterTotalGB 0))))
    [void]$h.AppendLine('</div>')
    [void]$h.AppendLine("<p class=`"sub`" style=`"margin-top:12px`">$(T 'run.bottleneck') <b style=`"color:var(--ink)`">$(Get-BottleneckText $s.bottleneck)</b></p>")
    [void]$h.AppendLine("<div class=`"charts`" id=`"charts-$Index`" style=`"margin-top:12px`"></div>")
    return $h.ToString()
}

function Write-Report {
    param($Session, [string]$OutDir, [string]$TemplatePath)

    $sys = $Session.sys; $game = $Session.game
    $sep = T 'sep'
    $h = New-Object System.Text.StringBuilder
    [void]$h.AppendLine("<h1>$(T 'report.h1' (ConvertTo-Html-Text $game.name))</h1>")
    [void]$h.AppendLine("<p class=`"sub`">$(T 'report.sub' (ConvertTo-Html-Text $Session.created) (ConvertTo-Html-Text $sys.cpuName) (ConvertTo-Html-Text $sys.gpuName) $sys.ramGB)</p>")

    # ---- requirement cards
    [void]$h.AppendLine("<h2>$(T 'report.reqTitle')</h2><div class=`"grid2`">")
    $pairs = @(@('min', 0), @('rec', ($Session.runs.Count - 1)))
    foreach ($p in $pairs) {
        $est = $Session.est.($p[0]); $run = $Session.runs[$p[1]]
        [void]$h.AppendLine('<section class="card spec">')
        [void]$h.AppendLine("<h3>$(Get-TierName $p[0])</h3>")
        $basis = T 'report.target' $est.targetFps
        if ($run.settings) { $basis += $sep + (ConvertTo-Html-Text $run.settings) }
        elseif ($Session.runs.Count -gt 1) { $basis += $sep + (T 'report.basedOn' (ConvertTo-Html-Text $run.label)) }
        [void]$h.AppendLine("<div class=`"sub`">$basis</div><dl>")
        foreach ($r in (Get-SpecRows $est $Session $run)) {
            [void]$h.AppendLine("<dt>$(ConvertTo-Html-Text $r.k)</dt><dd>$(ConvertTo-Html-Text $r.v)<small>$(ConvertTo-Html-Text $r.s)</small></dd>")
        }
        [void]$h.AppendLine("</dl><span class=`"badge $($est.confidence)`"><i></i>$(T 'report.confidence' (Get-ConfidenceText $est.confidence))</span>")
        [void]$h.AppendLine('</section>')
    }
    [void]$h.AppendLine('</div>')

    # ---- per-run measurements
    for ($i = 0; $i -lt $Session.runs.Count; $i++) { [void]$h.AppendLine((Get-RunSectionHtml $Session $Session.runs[$i] $i)) }

    # ---- derivation
    $cols = @('deriv.tier', 'deriv.target', 'deriv.localFps', 'deriv.scale', 'deriv.gpu', 'deriv.st', 'deriv.mt', 'deriv.scores')
    [void]$h.Append('<h2>' + (T 'deriv.title') + '</h2><div class="card tablewrap"><table><thead><tr>')
    for ($c = 0; $c -lt $cols.Count; $c++) {
        $cls = ''; if ($c -gt 0) { $cls = ' class="num"' }
        [void]$h.Append("<th$cls>$(T $cols[$c])</th>")
    }
    [void]$h.AppendLine('</tr></thead><tbody>')
    foreach ($p in $pairs) {
        $est = $Session.est.($p[0]); $run = $Session.runs[$p[1]]
        $fpsAvg = '–'; if ($run.stats.fps) { $fpsAvg = Format-Num $run.stats.fps.avg 1 }
        $scores = "$(Format-Num $est.gpu.reqScore 0) / $(Format-Num $est.cpu.reqSt 0) / $(Format-Num $est.cpu.reqMt 0)"
        [void]$h.AppendLine("<tr><td>$(Get-TierName $p[0])</td><td class=`"num`">$($est.targetFps)</td><td class=`"num`">$fpsAvg</td><td class=`"num`">$(Format-Num $est.fpsScale 2)x</td><td class=`"num`">$(T 'deriv.pctOfLocal' ([math]::Round(100*$est.gpu.rel)))</td><td class=`"num`">$(T 'deriv.pctOfLocal' ([math]::Round(100*$est.cpu.relSt)))</td><td class=`"num`">$(T 'deriv.pctOfLocal' ([math]::Round(100*$est.cpu.relMt)))</td><td class=`"num`">$scores</td></tr>")
    }
    [void]$h.AppendLine('</tbody></table></div>')
    [void]$h.AppendLine("<p class=`"sub`" style=`"margin-top:8px`">$(T 'deriv.formula')</p>")

    # ---- notes
    $notes = New-Object 'System.Collections.Generic.List[string]'
    foreach ($p in $pairs) {
        foreach ($n in @($Session.est.($p[0]).notes)) {
            if (-not $n) { continue }
            $line = T 'notes.tierPrefix' (Get-TierName $p[0]) $n
            if (-not $notes.Contains($line)) { $notes.Add($line) }
        }
    }
    foreach ($n in @($Session.warnings)) { if ($n) { $notes.Add([string]$n) } }
    $notes.Add((T 'notes.disclaimer1')); $notes.Add((T 'notes.disclaimer2')); $notes.Add((T 'notes.disclaimer3'))
    [void]$h.AppendLine("<h2>$(T 'notes.title')</h2><div class=`"card`"><ul class=`"notes`">")
    foreach ($n in $notes) { [void]$h.AppendLine("<li>$(ConvertTo-Html-Text $n)</li>") }
    [void]$h.AppendLine('</ul></div>')

    # ---- environment
    [void]$h.AppendLine("<h2>$(T 'env.title')</h2><div class=`"card tablewrap`"><table><tbody>")
    $envRows = @(
        @((T 'env.exe'), $game.exe), @((T 'env.process'), $game.processName),
        @((T 'env.cpu'), (T 'env.cpuValue' $sys.cpuName $sys.cpuCores $sys.cpuThreads)),
        @((T 'env.gpu'), (T 'env.gpuValue' $sys.gpuName $sys.gpuVramGB $sys.gpuDriver)),
        @((T 'env.ram'), "$($sys.ramGB) GB"), @((T 'env.os'), (T 'env.osValue' $sys.osCaption $sys.osVersion)),
        @((T 'env.display'), $sys.display), @((T 'env.drive'), $game.driveType),
        @((T 'env.fpsSource'), $Session.fpsSource),
        @((T 'env.scores'), (T 'env.scoresValue' $sys.scores.gpu $sys.scores.st $sys.scores.mt))
    )
    foreach ($r in $envRows) { if ($r[1]) { [void]$h.AppendLine("<tr><th>$(ConvertTo-Html-Text $r[0])</th><td>$(ConvertTo-Html-Text $r[1])</td></tr>") } }
    [void]$h.AppendLine('</tbody></table></div>')
    [void]$h.AppendLine("<footer>$(T 'report.footer' '<code>samples.csv</code>' '<code>frames.csv</code>' '<code>session.json</code>')</footer>")

    # ---- chart data (labels are formatted here so the page script needs no translation logic)
    $i18n = @{
        fpsTitle = (T 'chart.fpsTitle'); fpsSub = (T 'chart.fpsSub')
        minTarget = (T 'chart.minTarget' $Session.minFps); recTarget = (T 'chart.recTarget' $Session.recFps)
        cpuTitle = (T 'chart.cpuTitle'); cpuSub = (T 'chart.cpuSub' $sys.cpuThreads)
        threadTitle = (T 'chart.threadTitle'); threadSub = (T 'chart.threadSub')
        gpuTitle = (T 'chart.gpuTitle'); gpuSub = (T 'chart.gpuSub')
        ramTitle = (T 'chart.ramTitle'); ramSub = (T 'chart.ramSub')
        vramTitle = (T 'chart.vramTitle'); vramSub = (T 'chart.vramSub')
        unitCores = (T 'unit.cores')
    }
    $data = @{
        minFps = $Session.minFps; recFps = $Session.recFps; cpuThreads = $sys.cpuThreads; i18n = $i18n
        runs = @($Session.runs | ForEach-Object { @{ label = $_.label; series = $_.series } })
    }
    $json = ConvertTo-Json -InputObject $data -Depth 8 -Compress
    $json = $json.Replace('</', '<\/')   # never let data close the <script> element

    $tpl = [IO.File]::ReadAllText($TemplatePath, [Text.Encoding]::UTF8)
    $html = $tpl.Replace('{{LANG}}', (T 'html.lang')).Replace('{{TITLE}}', (ConvertTo-Html-Text (T 'report.title' $game.name))).Replace('{{BODY}}', $h.ToString()).Replace('{{DATA_JSON}}', $json)
    $htmlPath = Join-Path $OutDir 'report.html'
    [IO.File]::WriteAllText($htmlPath, $html, (New-Object Text.UTF8Encoding($true)))

    $txtPath = Join-Path $OutDir 'requirements.txt'
    [IO.File]::WriteAllText($txtPath, (Get-RequirementsText $Session), (New-Object Text.UTF8Encoding($true)))
    return @{ html = $htmlPath; txt = $txtPath }
}
