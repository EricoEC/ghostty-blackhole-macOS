#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build_mac"
DMG_NAME="BlackHole-v1.0-macOS.dmg"
DMG_PATH="$PROJECT_DIR/$DMG_NAME"

echo "=== Packaging DMG for BlackHole ==="

# 确保先构建最新的 .app
"$PROJECT_DIR/build_macos.sh"

PACKAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/blackhole-dmg.XXXXXXXX")"
STAGE_DIR="$PACKAGE_DIR/stage"
MOUNT_DIR="$PACKAGE_DIR/mount"
cleanup() {
    if [[ -d "$MOUNT_DIR/BlackHole.app" ]]; then
        hdiutil detach "$MOUNT_DIR" || return
    fi
    rm -rf "$PACKAGE_DIR"
}
trap cleanup EXIT
mkdir -p "$STAGE_DIR" "$MOUNT_DIR"

echo "Copying BlackHole.app to stage..."
ditto --norsrc --noextattr --noqtn "$BUILD_DIR/BlackHole.app" "$STAGE_DIR/BlackHole.app"
codesign --verify --strict "$STAGE_DIR/BlackHole.app"

echo "Creating /Applications symlink..."
ln -s /Applications "$STAGE_DIR/Applications"

echo "Creating DMG using hdiutil..."
hdiutil create -volname "BlackHole" \
    -srcfolder "$STAGE_DIR" \
    -format UDZO \
    "$PACKAGE_DIR/$DMG_NAME"
hdiutil verify "$PACKAGE_DIR/$DMG_NAME"
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$PACKAGE_DIR/$DMG_NAME"
codesign --verify --strict "$MOUNT_DIR/BlackHole.app"
hdiutil detach "$MOUNT_DIR"
mv -f "$PACKAGE_DIR/$DMG_NAME" "$DMG_PATH"

echo "=== DMG Successfully Created: $DMG_PATH ==="
ls -lh "$DMG_PATH"
