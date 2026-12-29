#!/bin/bash
# Black Hole for macOS 打包 DMG 脚本
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/.build"
APP="$BUILD_DIR/BlackHole.app"
DMG_NAME="BlackHole-v3.2.0-macOS.dmg"
DMG_PATH="$PROJECT_DIR/release/$DMG_NAME"
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

echo "=== Packaging DMG for Black Hole for macOS ==="

# 确保先构建最新的 .app
if [ ! -d "$APP" ]; then
    echo "未找到 $APP，正在执行构建..."
    "$PROJECT_DIR/Scripts/build_macos.sh"
fi

rm -f "$DMG_PATH"
mkdir -p "$STAGE_DIR" "$PROJECT_DIR/release"

echo "-- 复制 BlackHole.app 到暂存目录..."
ditto --noextattr --norsrc "$APP" "$STAGE_DIR/BlackHole.app"
codesign --verify --deep --strict "$STAGE_DIR/BlackHole.app"

echo "-- 创建 /Applications 快捷方式..."
ln -s /Applications "$STAGE_DIR/Applications"

echo "-- 使用 hdiutil 生成压缩 DMG..."
hdiutil create -volname "BlackHole" \
    -srcfolder "$STAGE_DIR" \
    -ov -format UDZO \
    "$DMG_PATH"

echo "=== DMG 打包完成: $DMG_PATH ==="
ls -lh "$DMG_PATH"
