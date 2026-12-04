#Requires -Version 5.1
<#
.SYNOPSIS
    批量调用 yt-dlp 下载 link.txt 中的链接，按域名自动匹配 cookie 文件。

.DESCRIPTION
    - link.txt 每行一个链接，空行和以 # 开头的行会被忽略。
    - 脚本目录下的 *.cookie 文件按文件名作为域名关键字匹配，例如 youtube.cookie 匹配 www.youtube.com，
      pornhub.cookie 匹配 www.pornhub.com，xhamster.cookie 匹配 m.xhamster.com。
    - 多个关键字同时命中时取最长的一个，避免短关键字误匹配。
    - 已下载完成的条目记录在 download-archive.txt，重复运行会自动跳过。

.EXAMPLE
    .\download.ps1
    .\download.ps1 -LinkFile .\link.txt -OutputDir D:\videos
    .\download.ps1 -Force      # 忽略已下载记录，重新下载
#>
[CmdletBinding()]
param(
    [string]$LinkFile,
    [string]$OutputDir,
    [string]$CookiesDir,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

if (-not $LinkFile) { $LinkFile = Join-Path $PSScriptRoot 'link.txt' }
if (-not $OutputDir) { $OutputDir = Join-Path $PSScriptRoot 'downloads' }
if (-not $CookiesDir) { $CookiesDir = $PSScriptRoot }

$ytDlp = Join-Path $PSScriptRoot '.venv\Scripts\yt-dlp.exe'
if (-not (Test-Path $ytDlp)) {
    throw "找不到 yt-dlp: $ytDlp"
}
if (-not (Test-Path $LinkFile)) {
    throw "找不到链接文件: $LinkFile"
}

New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null

# 收集 cookie 映射：文件名(去扩展名, 小写) -> 完整路径
$cookieMap = @{}
Get-ChildItem -Path $CookiesDir -Filter '*.cookie' -File | ForEach-Object {
    $cookieMap[$_.BaseName.ToLowerInvariant()] = $_.FullName
}

function Get-CookieForUrl {
    param([string]$Url)

    $hostName = ([Uri]$Url).Host.ToLowerInvariant()
    $bestKey = $null

    foreach ($key in $cookieMap.Keys) {
        if ($hostName.Contains($key)) {
            if (-not $bestKey -or $key.Length -gt $bestKey.Length) {
                $bestKey = $key
            }
        }
    }

    if ($bestKey) { return $cookieMap[$bestKey] }
    return $null
}

$archiveFile = Join-Path $PSScriptRoot 'download-archive.txt'
$doneFile = Join-Path $PSScriptRoot 'done.csv'

# 读取已完成记录（done.csv 第一列 原始链接），跳过已成功下载的链接
$doneUrls = @{}
if (Test-Path $doneFile) {
    Get-Content -Path $doneFile -Encoding utf8 |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ -and $_ -ne '原始链接,备注' } |
        ForEach-Object { $doneUrls[($_ -split ',')[0].Trim()] = $true }
}

$links = Get-Content -Path $LinkFile -Encoding utf8 |
    ForEach-Object { $_.Trim() } |
    Where-Object { $_ -and -not $_.StartsWith('#') }

$skipped = 0
$links = @($links | Where-Object {
    if ($doneUrls.ContainsKey($_)) { $skipped++; return $false }
    return $true
})

$hasNode = [bool](Get-Command node -ErrorAction SilentlyContinue)

$total = @($links).Count
$failed = @()

Write-Host "共 $total 个链接，其中 $skipped 个已下载成功将跳过，输出目录: $OutputDir" -ForegroundColor Cyan

$index = 0
foreach ($url in $links) {
    $index++

    $parsed = $null
    if (-not [Uri]::TryCreate($url, [UriKind]::Absolute, [ref]$parsed) -or $parsed.Scheme -notin 'http', 'https') {
        Write-Warning "[$index/$total] 跳过无效链接: $url"
        $failed += $url
        continue
    }

    $ytArgs = @(
        '--newline'
        '--continue'
        '--retries', '10'
        '--fragment-retries', '10'
        '--concurrent-fragments', '4'
        '-f', 'bv*+ba/b'
        '--merge-output-format', 'mp4'
        '-P', $OutputDir
        '-o', '%(extractor)s/%(title)s [%(id)s].%(ext)s'
    )
    if ($hasNode) { $ytArgs += @('--js-runtimes', 'node') }
    if (-not $Force) { $ytArgs += @('--download-archive', $archiveFile) }

    $cookie = Get-CookieForUrl -Url $url
    if ($cookie) {
        $ytArgs += @('--cookies', $cookie)
        Write-Host "[$index/$total] $url  (cookie: $(Split-Path $cookie -Leaf))" -ForegroundColor Yellow
    }
    else {
        Write-Host "[$index/$total] $url" -ForegroundColor Gray
    }

    $ytArgs += $url

    & $ytDlp @ytArgs
    if ($LASTEXITCODE -eq 0) {
        # 真正下载成功才记录到 done.csv
        Add-Content -Path $doneFile -Value (('{0},' -f $url)) -Encoding utf8
    }
    else {
        Write-Warning "[$index/$total] 下载失败 (exit $LASTEXITCODE): $url"
        $failed += $url
    }
}

$ok = $total - $failed.Count
Write-Host "`n完成: 成功 $ok / $total" -ForegroundColor Cyan
if ($failed.Count -gt 0) {
    Write-Host "失败链接:" -ForegroundColor Red
    $failed | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
    exit 1
}

