[CmdletBinding()]
param([switch]$LiveWeather, [switch]$Build)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$env:Path = "D:\Programs\Git\cmd;D:\Programs\flutter\bin;$env:Path"
$env:PUB_CACHE = 'D:\Programs\PubCache'
flutter pub get
if ($LASTEXITCODE -ne 0) { throw '依赖下载失败。' }
dart format lib test tool
if ($LASTEXITCODE -ne 0) { throw '格式化失败。' }
flutter analyze
if ($LASTEXITCODE -ne 0) { throw '静态分析失败。' }
flutter test
if ($LASTEXITCODE -ne 0) { throw '测试失败。' }
if ($LiveWeather) {
    dart run tool/weather_smoke.dart
    if ($LASTEXITCODE -ne 0) { throw '真实天气接口验证失败。' }
}
if ($Build) {
    flutter build apk --debug
    if ($LASTEXITCODE -ne 0) { throw 'Android 编译失败。' }
    flutter build web --debug
    if ($LASTEXITCODE -ne 0) { throw 'Web 编译失败。' }
}
