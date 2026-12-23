#!/usr/bin/env bash
# macOS：bash scripts/bootstrap.sh。已有源码/权限声明会保留。
set -euo pipefail
cd "$(dirname "$0")/.."
command -v flutter >/dev/null || { echo '请安装 Flutter 3.35+ 并加入 PATH'; exit 1; }
flutter create --project-name like_tv --org com.example --platforms android,ios .
flutter pub get
dart format lib test
flutter analyze
flutter test
echo '初始化完成。iOS 请配置 Xcode 签名，然后 flutter run。'
