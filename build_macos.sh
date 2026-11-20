#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build_mac"
APP_NAME="BlackHole"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
MIN_MACOS=12.3

echo "=== Building BlackHole for macOS (Apple Silicon & Intel) ==="
for arch in arm64 x86_64; do
    ARCH_DIR="$BUILD_DIR/$arch"
    TARGET="$arch-apple-macos$MIN_MACOS"
    mkdir -p "$ARCH_DIR"

    echo "1. Compiling C++ and Objective-C++ core ($arch)..."
    clang++ -target "$TARGET" -isysroot "$SDK_PATH" -O3 -std=c++17 \
        -c "$PROJECT_DIR/src/fragment_shader_builder.cpp" -o "$ARCH_DIR/fragment_shader_builder.o"
    clang++ -target "$TARGET" -isysroot "$SDK_PATH" -O3 -std=c++17 \
        -c "$PROJECT_DIR/src/mac/desktop_transport_mac.cpp" -o "$ARCH_DIR/desktop_transport_mac.o"
    clang++ -target "$TARGET" -isysroot "$SDK_PATH" -O3 -std=c++17 -fobjc-arc \
        -c "$PROJECT_DIR/src/mac/BlackHoleEngine.mm" -o "$ARCH_DIR/BlackHoleEngine.o"

    echo "2. Compiling Swift application and linking ($arch)..."
    swiftc -target "$TARGET" -sdk "$SDK_PATH" -O -parse-as-library \
        -import-objc-header "$PROJECT_DIR/src/mac/BlackHole-Bridging-Header.h" \
        "$PROJECT_DIR/src/mac/BlackHoleApp.swift" \
        "$ARCH_DIR/fragment_shader_builder.o" \
        "$ARCH_DIR/desktop_transport_mac.o" \
        "$ARCH_DIR/BlackHoleEngine.o" \
        -lc++ \
        -framework AppKit \
        -framework Carbon \
        -framework SwiftUI \
        -framework OpenGL \
        -framework ScreenCaptureKit \
        -framework CoreMedia \
        -framework CoreVideo \
        -framework CoreGraphics \
        -o "$ARCH_DIR/BlackHole"
done

echo "3. Assembling $APP_NAME.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

lipo -create "$BUILD_DIR/arm64/BlackHole" "$BUILD_DIR/x86_64/BlackHole" \
    -output "$APP_BUNDLE/Contents/MacOS/BlackHole"
cp "$PROJECT_DIR/src/mac/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$PROJECT_DIR/src/mac/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/blackhole.glsl" "$PROJECT_DIR/blackhole_presets.txt" "$APP_BUNDLE/Contents/Resources/"
cp -R "$PROJECT_DIR/shaders" "$APP_BUNDLE/Contents/Resources/"

echo "4. Codesigning bundle..."
codesign --force --sign - "$APP_BUNDLE"
codesign --verify --strict "$APP_BUNDLE"

echo "=== Build Complete: $APP_BUNDLE ==="
