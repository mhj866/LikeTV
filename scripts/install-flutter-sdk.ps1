# 优先从官方 release 索引安装 Windows x64 stable SDK，并校验 SHA-256；
# 索引不可用时克隆官方 stable 分支，由 Flutter 工具下载对应依赖。
[CmdletBinding()]
param([string]$InstallParent = 'D:\Programs')
$ErrorActionPreference = 'Stop'
$sdkDirectory = Join-Path $InstallParent 'flutter'
$flutterCommand = Join-Path $sdkDirectory 'bin\flutter.bat'

if (-not (Test-Path $flutterCommand)) {
    if (Test-Path $sdkDirectory) {
        throw "目标目录已存在但不是有效 SDK，请检查：$sdkDirectory"
    }
    $releaseBase = 'https://storage.googleapis.com/flutter_infra_release/flutter'
    try {
        $releaseIndex = Invoke-RestMethod -Uri "$releaseBase/releases/releases_windows.json" -TimeoutSec 30
    } catch {
        # 官方索引不可用时，采用 Flutter 官方支持的 Git 安装方式。
        # 首次运行 flutter 会下载此 stable 分支对应的 Dart 与引擎。
        Write-Host '官方归档索引不可用，改用 Flutter 官方 GitHub stable 分支。'
        New-Item -ItemType Directory -Path $InstallParent -Force | Out-Null
        & git clone --depth 1 --branch stable https://github.com/flutter/flutter.git $sdkDirectory
        if ($LASTEXITCODE -ne 0) { throw '官方 Flutter 仓库下载失败。' }
    }
    if ($releaseIndex) {
    $stableHash = $releaseIndex.current_release.stable
    $release = $releaseIndex.releases | Where-Object {
        $_.hash -eq $stableHash -and $_.channel -eq 'stable' -and $_.archive -match 'windows' -and $_.archive -notmatch 'arm64'
    } | Select-Object -First 1
    if (-not $release -or -not $release.sha256) { throw '官方索引缺少 stable 版本或校验信息。' }
    $archivePath = Join-Path $env:TEMP (Split-Path $release.archive -Leaf)
    Write-Host "下载 Flutter $($release.version) stable：$($release.archive)"
    & curl.exe --fail --location --retry 3 --connect-timeout 30 --speed-time 90 --speed-limit 1024 --output $archivePath "$releaseBase/$($release.archive)"
    if ($LASTEXITCODE -ne 0) { throw 'Flutter SDK 下载失败。' }
    Write-Host '校验 SDK SHA-256…'
    $actualHash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
    if ($actualHash -ne $release.sha256) { throw 'SDK SHA-256 不匹配，停止安装。' }
    New-Item -ItemType Directory -Path $InstallParent -Force | Out-Null
    Write-Host "解压到 $sdkDirectory…"
    Expand-Archive -LiteralPath $archivePath -DestinationPath $InstallParent
    }
}

$flutterBin = Join-Path $sdkDirectory 'bin'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $flutterBin) {
    [Environment]::SetEnvironmentVariable('Path', "$flutterBin;$userPath", 'User')
}
$env:Path = "$flutterBin;$env:Path"
Write-Host "SDK 已安装，用户 PATH 已配置：$flutterBin"
# Flutter 依赖 Git。当前应用携带完整的 Git for Windows 运行时，复制为
# D 盘独立目录，避免新终端依赖应用临时注入的 PATH。
$gitDirectory = Join-Path $InstallParent 'Git'
$gitCommand = Join-Path $gitDirectory 'cmd\git.exe'
if (-not (Test-Path $gitCommand)) {
    $existingGit = (Get-Command git -ErrorAction Stop).Source
    $gitRuntime = Split-Path (Split-Path $existingGit -Parent) -Parent
    if (-not (Test-Path (Join-Path $gitRuntime 'cmd\git.exe'))) {
        throw '未找到完整 Git for Windows 运行时，请安装 Git 后重试。'
    }
    if (Test-Path $gitDirectory) { throw "Git 目标目录已存在，请检查：$gitDirectory" }
    Copy-Item -LiteralPath $gitRuntime -Destination $gitDirectory -Recurse
}
$gitBin = Join-Path $gitDirectory 'cmd'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $gitBin) {
    [Environment]::SetEnvironmentVariable('Path', "$gitBin;$userPath", 'User')
}
$env:Path = "$gitBin;$env:Path"
& $gitCommand --version
& $flutterCommand --version
if ($LASTEXITCODE -ne 0) { throw 'Flutter 版本检查失败。' }
& $flutterCommand doctor -v
if ($LASTEXITCODE -ne 0) { Write-Host 'SDK 已安装；请根据上面的 doctor 输出补齐目标平台工具链。' }

# 完成本教学项目的原生工程生成、静态分析与测试。
Set-Location (Split-Path $PSScriptRoot -Parent)
& (Join-Path $PSScriptRoot 'bootstrap.ps1')
