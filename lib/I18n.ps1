# GameSpecTester - localisation
# Strings live in lang\<code>.json. English is the fallback for any key a translation is missing.

$script:I18nStrings = @{}
$script:I18nFallback = @{}
$script:I18nLang = 'en'
$script:I18nSupported = @('zh-TW', 'en', 'ja')

function Resolve-Lang {
    param([string]$Lang)
    if (-not $Lang -or $Lang -eq 'auto') {
        try { $Lang = (Get-UICulture).Name } catch { $Lang = 'en' }
    }
    $l = $Lang.ToLowerInvariant()
    if ($l -like 'zh*') { return 'zh-TW' }
    if ($l -like 'ja*') { return 'ja' }
    return 'en'
}

function Read-LangFile {
    param([string]$Path)
    $h = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $h }
    $o = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = [string]$p.Value }
    return $h
}

function Initialize-I18n {
    param([string]$Root, [string]$Lang)
    $script:I18nLang = Resolve-Lang $Lang
    $script:I18nFallback = Read-LangFile (Join-Path $Root 'lang\en.json')
    $script:I18nStrings = Read-LangFile (Join-Path $Root "lang\$($script:I18nLang).json")
    return $script:I18nLang
}

function Get-Lang { return $script:I18nLang }

function T {
    <# T 'key' [format args...] - returns the localised string, formatted with -f when args are given. #>
    # Deliberately no param() block: any [Parameter()] attribute makes this an advanced function,
    # which rejects the extra positional format arguments.
    $Key = [string]$args[0]
    $fmt = @()
    if ($args.Count -gt 1) { $fmt = $args[1..($args.Count - 1)] }
    $s = $script:I18nStrings[$Key]
    if ($null -eq $s) { $s = $script:I18nFallback[$Key] }
    if ($null -eq $s) { return "[$Key]" }
    if ($fmt.Count -gt 0) { return ($s -f $fmt) }
    return $s
}
