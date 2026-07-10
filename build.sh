#!/bin/bash
# Build the Transcribelo .app from vendored whisper.cpp libs + Swift sources.
# Run from the project root: ./build.sh
set -e
cd "$(dirname "$0")"

SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macosx14.0"
SRC="Transcribelo"
BRIDGE="$SRC/Transcribelo-Bridging-Header.h"
INCLUDE="$SRC/vendor/whisper/include"
LIB="$SRC/vendor/whisper/lib"
OUT="build"
APP="$OUT/Transcribelo.app"

mkdir -p "$OUT"

SOURCES=$(find "$SRC" -name '*.swift' | sort)
LIBS="$LIB/libwhisper.a $LIB/libggml.a $LIB/libggml-metal.a $LIB/libggml-cpu.a $LIB/libggml-blas.a $LIB/libggml-base.a"

echo "▶ Compiling Swift + linking whisper.cpp (static, Metal)…"
swiftc \
  -target "$TARGET" -sdk "$SDK" \
  -O -whole-module-optimization \
  -suppress-warnings \
  -import-objc-header "$BRIDGE" \
  -I "$INCLUDE" \
  $SOURCES \
  -Xlinker -all_load \
  $LIBS \
  -framework Metal -framework MetalKit -framework Accelerate \
  -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
  -framework AppKit -framework SwiftUI -framework Carbon \
  -framework CoreGraphics -framework Foundation -framework ApplicationServices \
  -framework ServiceManagement \
  -lc++ \
  -o "$OUT/Transcribelo"

echo "▶ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/Transcribelo" "$APP/Contents/MacOS/Transcribelo"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
cp "$SRC/Resources/ggml-metal.metal" "$APP/Contents/Resources/ggml-metal.metal"
cp "$SRC/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "▶ Code signing…"
# Prefer the stable self-signed "Transcribelo Developer" or "VoiceFlow Developer" identity so macOS TCC
# permission grants persist across rebuilds (adhoc signing uses the cdhash,
# which changes every build and invalidates Microphone/Accessibility grants).
if security find-identity -p codesigning -v 2>/dev/null | grep -q "Transcribelo Developer"; then
  codesign --force --sign "Transcribelo Developer" "$APP"
  echo "   Signed with stable identity 'Transcribelo Developer' → perms persist across rebuilds."
elif security find-identity -p codesigning -v 2>/dev/null | grep -q "VoiceFlow Developer"; then
  codesign --force --sign "VoiceFlow Developer" "$APP"
  echo "   Signed with stable identity 'VoiceFlow Developer' → perms persist across rebuilds."
else
  echo "   ⚠️  No stable developer identity found; falling back to ad-hoc signing."
  echo "       Perms will NOT persist across rebuilds."
  codesign --force --sign - "$APP"
fi

echo "✅ Built: $APP"
echo "   Launch with: open \"$APP\""