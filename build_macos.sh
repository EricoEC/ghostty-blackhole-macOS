#!/bin/bash
set -e

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJECT_DIR/build_mac"
APP_NAME="BlackHole"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

echo "=== Building BlackHole for macOS (Apple Silicon & Intel) ==="
mkdir -p "$BUILD_DIR"

echo "1. Compiling C++ and Objective-C++ core..."
clang++ -O3 -std=c++17 -c "$PROJECT_DIR/src/fragment_shader_builder.cpp" \
    -o "$BUILD_DIR/fragment_shader_builder.o"

clang++ -O3 -std=c++17 -c "$PROJECT_DIR/src/mac/desktop_transport_mac.cpp" \
    -I"$PROJECT_DIR/src" \
    -I/opt/homebrew/include \
    -o "$BUILD_DIR/desktop_transport_mac.o"

clang++ -O3 -std=c++17 -fobjc-arc -c "$PROJECT_DIR/src/mac/BlackHoleEngine.mm" \
    -I"$PROJECT_DIR/src" \
    -I"$PROJECT_DIR/src/mac" \
    -I/opt/homebrew/include \
    -o "$BUILD_DIR/BlackHoleEngine.o"

echo "2. Compiling Swift Application & Linking..."
swiftc -O -parse-as-library \
    -import-objc-header "$PROJECT_DIR/src/mac/BlackHole-Bridging-Header.h" \
    "$PROJECT_DIR/src/mac/BlackHoleApp.swift" \
    "$BUILD_DIR/fragment_shader_builder.o" \
    "$BUILD_DIR/desktop_transport_mac.o" \
    "$BUILD_DIR/BlackHoleEngine.o" \
    -L/opt/homebrew/lib \
    -lglfw \
    -lc++ \
    -framework AppKit \
    -framework SwiftUI \
    -framework OpenGL \
    -framework ScreenCaptureKit \
    -framework CoreMedia \
    -framework CoreVideo \
    -framework CoreGraphics \
    -o "$BUILD_DIR/BlackHole_bin"

echo "3. Assembling $APP_NAME.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/BlackHole_bin" "$APP_BUNDLE/Contents/MacOS/BlackHole"
cp "$PROJECT_DIR/src/mac/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$PROJECT_DIR/src/mac/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/blackhole.glsl" "$APP_BUNDLE/Contents/Resources/"
cp "$PROJECT_DIR/blackhole_presets.txt" "$APP_BUNDLE/Contents/Resources/"
cp -R "$PROJECT_DIR/shaders" "$APP_BUNDLE/Contents/Resources/"

echo "4. Codesigning bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "=== Build Complete: $APP_BUNDLE ==="
