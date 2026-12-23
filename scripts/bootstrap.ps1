# 在仓库根目录运行：powershell -ExecutionPolicy Bypass -File scripts/bootstrap.ps1
# 使用已安装的 Flutter SDK 生成与该版本匹配的原生工程/Gradle wrapper。
# flutter create 默认保留已有文件，切勿添加 --overwrite。
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw '未找到 Flutter。请安装 Flutter 3.35+，将 flutter/bin 加入 PATH，然后重试。'
}
flutter create --project-name like_tv --org com.example --platforms android,ios .
if ($LASTEXITCODE -ne 0) { throw 'Flutter 原生工程初始化失败。' }
flutter pub get
if ($LASTEXITCODE -ne 0) { throw '依赖下载失败，请检查网络。' }
dart format lib test
if ($LASTEXITCODE -ne 0) { throw '源码格式化失败。' }
flutter analyze
if ($LASTEXITCODE -ne 0) { throw '静态检查未通过。' }
flutter test
if ($LASTEXITCODE -ne 0) { throw '测试未通过。' }
Write-Host '初始化完成。使用 flutter devices 查看设备，然后 flutter run。'
