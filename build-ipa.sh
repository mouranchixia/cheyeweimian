#!/usr/bin/env bash
# 火影转盘 · 一键打包 unsigned .ipa
# 需要 macOS + Xcode 命令行工具 (或在 GitHub Actions 的 macos runner 上运行)
set -euo pipefail
cd "$(dirname "$0")"

APP="NarutoWheel"
OUT="build"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

echo "==> iOS SDK: $SDK"
xcrun --sdk iphoneos --show-sdk-version

rm -rf "$OUT"
mkdir -p "$OUT/$APP.app"

echo "==> 编译 arm64 二进制"
xcrun swiftc \
  -sdk "$SDK" \
  -target arm64-apple-ios14.0 \
  -O \
  -module-name "$APP" \
  -o "$OUT/$APP.app/$APP" \
  main.swift \
  -framework UIKit -framework WebKit

echo "==> 组装 App 包"
cp Info.plist "$OUT/$APP.app/Info.plist"
mkdir -p "$OUT/$APP.app/www"
cp -R www/. "$OUT/$APP.app/www/"
cp AppIcon/*.png "$OUT/$APP.app/"

# 每次构建写入一个新的 build 号, 方便 Sideloadly 覆盖安装
BUILD_NO="$(date +%Y%m%d%H%M)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NO}" "$OUT/$APP.app/Info.plist"

echo "==> 临时签名 (ad-hoc), Sideloadly 安装时会用你的 Apple ID 重签"
codesign --force --sign - --timestamp=none "$OUT/$APP.app" || echo "(ad-hoc 签名跳过, 不影响后续重签)"

mkdir -p "$OUT/Payload"
mv "$OUT/$APP.app" "$OUT/Payload/"

echo "==> 打包 ipa"
(cd "$OUT" && zip -qry "$APP.ipa" Payload)

echo
echo "=============================================="
echo " 完成: $(cd "$OUT" && pwd)/$APP.ipa"
file "$OUT/Payload/$APP.app/$APP" || true
echo "=============================================="
