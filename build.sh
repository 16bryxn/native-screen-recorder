#!/bin/zsh
set -e

APP_NAME="Native Screen Recorder"
ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/$APP_NAME.app"
CONTENTS="$APP/Contents"
BINARY="$CONTENTS/MacOS/NativeScreenRecorder"

rm -rf "$BUILD"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

echo "Compiling for Apple Silicon…"

xcrun swiftc \
  "$ROOT/NativeScreenRecorder.swift" \
  -o "$BINARY" \
  -framework SwiftUI \
  -framework ScreenCaptureKit \
  -framework AVFoundation \
  -framework AVKit \
  -framework AppKit \
  -parse-as-library \
  -target arm64-apple-macos15.0

cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

chmod +x "$BINARY"

echo
echo "Checking executable:"
ls -lh "$BINARY"
echo
echo "App created:"
echo "$APP"
echo
echo "Opening it…"

open "$APP"
