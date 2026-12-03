#Requires -Version 5.1
<#
.SYNOPSIS
    为 yt-dlp 创建独立虚拟环境，并安装全功能版本及常用插件。

.DESCRIPTION
    - 自动查找 Python（优先 py 启动器，其次 python 命令），要求 3.11 及以上。
    - 在脚本目录下创建 .venv，不污染系统 Python。
    - 安装 yt-dlp[default,curl-cffi]（含全部可选依赖）、yt-dlp-ejs、yt-dlp-get-pot、bgutil-ytdlp-pot-provider。
    - 已存在的 .venv 会复用并升级依赖；使用 -ForceRecreate 可重建。
    - 安装完成后自动验证版本，并检查 ffmpeg、node/deno 等外部依赖。

.EXAMPLE
    .\install.ps1

.EXAMPLE
    .\install.ps1 -ForceRecreate

.EXAMPLE
    .\install.ps1 -IndexUrl https://pypi.tuna.tsinghua.edu.cn/simple
#>
[CmdletBinding()]
param(
    [string]$VenvDir,
    [string]$IndexUrl = '',
    [switch]$ForceRecreate
)

$ErrorActionPreference = 'Stop'

if (-not $VenvDir) { $VenvDir = Join-Path $PSScriptRoot '.venv' }

function Write-Step {
    param([string]$Text)
    Write-Host "`n==> $Text" -ForegroundColor Cyan
}

function Assert-LastExitCode {
    param([string]$Message)
    if ($LASTEXITCODE -ne 0) {
        throw "$Message (exit code: $LASTEXITCODE)"
    }
}

Write-Step '检查 Python 环境'

$pythonExe = $null
$pythonPrefix = @()
$pythonVersion = $null

$candidates = @(
    @{ Exe = 'py'; Args = @('-3') },
    @{ Exe = 'python'; Args = @() }
)

foreach ($candidate in $candidates) {
    if (-not (Get-Command $candidate.Exe -ErrorAction SilentlyContinue)) { continue }

    $output = $null
    try {
        $candidateArgs = @($candidate.Args)
        $output = & $candidate.Exe @candidateArgs -c "import sys; print('%d.%d.%d' % sys.version_info[:3])" 2>$null
    }
    catch {
        continue
    }

    if ($LASTEXITCODE -eq 0 -and $output) {
        $pythonExe = $candidate.Exe
        $pythonPrefix = @($candidate.Args)
        $pythonVersion = ($output | Select-Object -First 1).Trim()
        break
    }
}

if (-not $pythonExe) {
    throw '未找到可用的 Python。请先安装 Python 3.11 或更高版本：https://www.python.org/downloads/windows/'
}

$versionOk = $false
try {
    $versionOk = ([version]$pythonVersion -ge [version]'3.11')
}
catch {
    $versionOk = $false
}

if (-not $versionOk) {
    throw "当前 Python 版本为 $pythonVersion，yt-dlp 需要 3.11 或更高版本。请升级后重试。"
}

Write-Host "使用 Python $pythonVersion ($pythonExe $($pythonPrefix -join ' '))" -ForegroundColor Green

Write-Step "准备虚拟环境: $VenvDir"

$venvPython = Join-Path $VenvDir 'Scripts\python.exe'

if ($ForceRecreate -and (Test-Path $VenvDir)) {
    Write-Host '移除旧的虚拟环境...' -ForegroundColor Yellow
    Remove-Item -Path $VenvDir -Recurse -Force
}

if (-not (Test-Path $venvPython)) {
    & $pythonExe @pythonPrefix -m venv $VenvDir
    Assert-LastExitCode '创建虚拟环境失败'
    Write-Host '虚拟环境创建完成' -ForegroundColor Green
}
else {
    Write-Host '检测到已有虚拟环境，直接复用' -ForegroundColor Green
}

Write-Step '升级 pip / setuptools / wheel'

& $venvPython -m pip install --upgrade --disable-pip-version-check pip setuptools wheel
Assert-LastExitCode '升级 pip 失败，请检查网络或使用 -IndexUrl 指定镜像源'

Write-Step '安装 yt-dlp 全功能版本及插件'

$packages = @(
    'yt-dlp[default,curl-cffi]'
    'yt-dlp-ejs'
    'yt-dlp-get-pot'
    'bgutil-ytdlp-pot-provider'
)

$installArgs = @('-m', 'pip', 'install', '--upgrade', '--disable-pip-version-check') + $packages
if ($IndexUrl) {
    $installArgs += @('-i', $IndexUrl)
}

& $venvPython @installArgs
Assert-LastExitCode '安装 yt-dlp 失败，请检查网络或使用 -IndexUrl 指定镜像源'

Write-Step '验证安装'

$ytDlp = Join-Path $VenvDir 'Scripts\yt-dlp.exe'
if (-not (Test-Path $ytDlp)) {
    throw "安装似乎未完成，找不到 $ytDlp"
}

$ytVersion = & $ytDlp --version
Assert-LastExitCode 'yt-dlp 启动失败'
Write-Host "yt-dlp 版本: $ytVersion" -ForegroundColor Green

$plugLines = & $venvPython -m pip --disable-pip-version-check list --format=freeze |
    Where-Object { $_ -match '^(yt-dlp|bgutil)' }
foreach ($line in $plugLines) {
    Write-Host "  $line" -ForegroundColor DarkGray
}

Write-Step '检查外部依赖'

if (Get-Command ffmpeg -ErrorAction SilentlyContinue) {
    $ffmpegLine = (& ffmpeg -version 2>$null | Select-Object -First 1)
    Write-Host "ffmpeg: $ffmpegLine" -ForegroundColor Green
}
else {
    Write-Warning '未检测到 ffmpeg，合并最佳视频+音频会失败。可执行: winget install Gyan.FFmpeg'
}

$jsRuntime = @()
foreach ($rt in @('node', 'deno', 'bun')) {
    if (Get-Command $rt -ErrorAction SilentlyContinue) { $jsRuntime += $rt }
}
if ($jsRuntime.Count -gt 0) {
    Write-Host "JS 运行时: $($jsRuntime -join ', ')" -ForegroundColor Green
}
else {
    Write-Warning '未检测到 node/deno/bun，YouTube 部分内容可能无法解析。建议安装 Node.js 或 Deno。'
}

Write-Host ''
Write-Host '安装完成。' -ForegroundColor Green
Write-Host '下一步：'
Write-Host "  1. 把下载链接写入 $(Join-Path $PSScriptRoot 'link.txt')，每行一个"
Write-Host "  2. 将 cookie 文件命名为 <域名关键字>.cookie 放在脚本同目录"
Write-Host "  3. 运行 .\download.ps1"
