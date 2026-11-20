#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build_mac"
DMG_NAME="BlackHole-v1.0-macOS.dmg"
DMG_PATH="$PROJECT_DIR/$DMG_NAME"
STAGE_DIR="$BUILD_DIR/dmg_stage"

echo "=== Packaging DMG for BlackHole ==="

# 确保先构建最新的 .app
"$PROJECT_DIR/build_macos.sh"

rm -rf "$STAGE_DIR" "$DMG_PATH"
mkdir -p "$STAGE_DIR"

echo "Copying BlackHole.app to stage..."
cp -R "$BUILD_DIR/BlackHole.app" "$STAGE_DIR/"

echo "Creating /Applications symlink..."
ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating DMG using hdiutil..."
hdiutil create -volname "BlackHole" \
    -srcfolder "$STAGE_DIR" \
    -ov -format UDZO \
    "$DMG_PATH"

echo "=== DMG Successfully Created: $DMG_PATH ==="
ls -lh "$DMG_PATH"
