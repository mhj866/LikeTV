# 修复包缓存缺失，并验证 Android Studio 当前选择的 Edge / Web 目标。
[CmdletBinding()]
param([switch]$VerifyOnly)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$flutterCommand = 'D:\Programs\flutter\bin\flutter.bat'
$env:Path = "D:\Programs\Git\cmd;D:\Programs\flutter\bin;$env:Path"

# 检查包根目录的 pubspec，不假设纯原生插件也有 Dart lib 目录。
if (Test-Path '.dart_tool\package_config.json') {
    $configUri = [Uri](Join-Path (Get-Location) '.dart_tool\package_config.json')
    $packageConfiguration = Get-Content '.dart_tool\package_config.json' -Raw | ConvertFrom-Json
    $missingPackages = @($packageConfiguration.packages | Where-Object {
        $packageRoot = [Uri]::new($configUri, $_.rootUri).LocalPath
        -not (Test-Path (Join-Path $packageRoot 'pubspec.yaml'))
    })
    Write-Host "当前配置中缺失的包：$($missingPackages.Count)"
    $missingPackages | Select-Object -First 12 -ExpandProperty name | Write-Host
}

if (-not $VerifyOnly) {
$env:PUB_CACHE = 'D:\Programs\PubCache'
New-Item -ItemType Directory -Path $env:PUB_CACHE -Force | Out-Null
[Environment]::SetEnvironmentVariable('PUB_CACHE', $env:PUB_CACHE, 'User')
Write-Host "使用独立依赖缓存：$env:PUB_CACHE"

& $flutterCommand pub get
if ($LASTEXITCODE -ne 0) { throw '依赖下载失败。' }
& $flutterCommand create --project-name like_tv --org com.example --platforms web .
if ($LASTEXITCODE -ne 0) { throw 'Web 配置生成失败。' }
& $flutterCommand analyze
if ($LASTEXITCODE -ne 0) { throw '静态分析未通过。' }
& $flutterCommand test
if ($LASTEXITCODE -ne 0) { throw '测试未通过。' }
& $flutterCommand build web --debug
if ($LASTEXITCODE -ne 0) { throw 'Web 编译未通过。' }
}

# 只检查，不通过再次切换缓存来掩盖配置中的缺失。
$configUri = [Uri](Join-Path (Get-Location) '.dart_tool\package_config.json')
$packageConfiguration = Get-Content '.dart_tool\package_config.json' -Raw | ConvertFrom-Json
foreach ($package in $packageConfiguration.packages) {
    $packageRoot = [Uri]::new($configUri, $package.rootUri).LocalPath
    if (-not (Test-Path (Join-Path $packageRoot 'pubspec.yaml'))) {
        throw "依赖目录仍然不存在：$($package.name)"
    }
}
foreach ($dartPackageFile in @(
    'vector_math-2.4.0\lib\vector_math_64.dart',
    'material_color_utilities-0.13.0\lib\material_color_utilities.dart',
    'characters-1.4.1\lib\characters.dart',
    'geolocator-14.1.1\lib\geolocator.dart'
)) {
    if (-not (Test-Path (Join-Path 'D:\Programs\PubCache\hosted\pub.dev' $dartPackageFile))) {
        throw "日志所引用的 Dart 依赖仍然缺失：$dartPackageFile"
    }
}
Write-Host '依赖路径检查通过。'
Write-Host '请重启 Android Studio，使新的 PUB_CACHE 生效，再选择 Edge 或 Android 设备运行。'
