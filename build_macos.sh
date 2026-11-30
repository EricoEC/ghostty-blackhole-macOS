#!/bin/bash
# Black Hole for macOS 构建脚本：输出 build_mac/BlackHole.app（Apple Silicon + Intel 通用二进制）。
#   ./build_macos.sh            构建
#   ./build_macos.sh --install  构建并安装到 /Applications，然后启动
# 签名：设置 BLACKHOLE_SIGN_IDENTITY 为钥匙串里的代码签名证书名。每次都用同一张证书签名，
# macOS 才会保留“屏幕与系统音频录制”授权；临时签名（默认）每次构建后都需要重新授权。
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build_mac"
APP="$BUILD_DIR/BlackHole.app"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
MIN_MACOS=13.0
SIGN_IDENTITY="${BLACKHOLE_SIGN_IDENTITY:--}"

CXXFLAGS=(-std=c++17 -O2 -Wall -Wno-deprecated-declarations -Wno-four-char-constants -DGL_SILENCE_DEPRECATION
          -I"$PROJECT_DIR/src/compat" -I"$PROJECT_DIR/src/common" -I"$PROJECT_DIR/src/renderer")
RENDERER_SOURCES=(
    src/common/fragment_shader_builder.cpp
    src/common/movement_settings.cpp
    src/common/bloom_renderer.cpp
    src/common/desktop_transport.cpp
    src/common/config_io.cpp
    src/renderer/frame_limiter_mac.cpp
    src/renderer/mac_gl.mm
    src/renderer/capture_sck.mm
    src/renderer/gl_texture_mac.mm
    src/renderer/formula_texture_mac.mm
    src/renderer/main_mac.mm
)
APP_SOURCES=(
    src/app/BlackHoleApp.swift
    src/app/BlackHoleMenuView.swift
    src/app/ConfigStore.swift
    src/app/IdleDetector.swift
    src/app/RendererController.swift
)

echo "=== Building Black Hole for macOS ==="
for arch in arm64 x86_64; do
    TARGET="$arch-apple-macos$MIN_MACOS"
    OBJ_DIR="$BUILD_DIR/$arch"
    mkdir -p "$OBJ_DIR"
    objects=()
    echo "-- renderer ($arch)"
    for source in "${RENDERER_SOURCES[@]}"; do
        object="$OBJ_DIR/$(basename "${source%.*}").o"
        extra=""
        [[ "$source" == *.mm ]] && extra="-fobjc-arc"
        clang++ -target "$TARGET" -isysroot "$SDK_PATH" "${CXXFLAGS[@]}" ${extra} \
            -c "$PROJECT_DIR/$source" -o "$object"
        objects+=("$object")
    done
    clang++ -target "$TARGET" -isysroot "$SDK_PATH" "${objects[@]}" -o "$OBJ_DIR/blackhole-renderer" \
        -framework Cocoa -framework OpenGL -framework ScreenCaptureKit -framework CoreMedia \
        -framework CoreVideo -framework IOSurface -framework CoreText -framework Carbon

    echo "-- menu bar app ($arch)"
    app_sources=()
    for source in "${APP_SOURCES[@]}"; do app_sources+=("$PROJECT_DIR/$source"); done
    swiftc -target "$TARGET" -sdk "$SDK_PATH" -O -parse-as-library "${app_sources[@]}" \
        -framework AppKit -framework SwiftUI -framework Carbon -framework ServiceManagement -framework IOKit \
        -o "$OBJ_DIR/BlackHole"
done

echo "-- assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$BUILD_DIR/arm64/BlackHole" "$BUILD_DIR/x86_64/BlackHole" -output "$APP/Contents/MacOS/BlackHole"
lipo -create "$BUILD_DIR/arm64/blackhole-renderer" "$BUILD_DIR/x86_64/blackhole-renderer" \
    -output "$APP/Contents/MacOS/blackhole-renderer"
cp "$PROJECT_DIR/src/app/Info.plist" "$APP/Contents/Info.plist"
cp "$PROJECT_DIR/src/app/AppIcon.icns" "$APP/Contents/Resources/"
cp "$PROJECT_DIR/Resources/blackhole.glsl" "$PROJECT_DIR/Resources/blackhole_presets.txt" \
   "$PROJECT_DIR/Resources/blackhole_advanced.txt" "$APP/Contents/Resources/"
cp -R "$PROJECT_DIR/Resources/shaders" "$APP/Contents/Resources/"

echo "-- signing ($SIGN_IDENTITY)"
find "$APP" -name ".DS_Store" -delete 2>/dev/null || true
find "$APP" -name "._*" -delete 2>/dev/null || true
dot_clean "$APP" 2>/dev/null || true
xattr -cr "$APP"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP/Contents/MacOS/blackhole-renderer"
codesign --force --options runtime --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    echo "注意：当前为临时签名，安装新构建后需要在系统设置中重新允许屏幕录制。"
fi
echo "=== Build Complete: $APP ==="

if [[ "${1:-}" == "--install" ]]; then
    pkill -x BlackHole 2>/dev/null || true
    pkill -x blackhole-renderer 2>/dev/null || true
    sleep 1
    rm -rf /Applications/BlackHole.app
    ditto "$APP" /Applications/BlackHole.app
    open /Applications/BlackHole.app
    echo "=== Installed to /Applications/BlackHole.app ==="
fi
