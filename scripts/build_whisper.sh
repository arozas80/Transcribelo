#!/bin/bash
# Build whisper.cpp as static arm64 libs with Metal, then vendor libs/headers and
# produce a self-contained ggml-metal.metal (local headers inlined) for the app.
#
# No Xcode needed — uses Command Line Tools + cmake. The Metal *CLI* compiler is NOT
# used (not present in CLT); instead ggml-metal.metal is compiled at runtime by Metal.
set -e
cd "$(dirname "$0")/.."

ROOT="$(pwd)"
WHISPER="$ROOT/whisper.cpp"
DEST="$ROOT/Transcribelo/vendor/whisper"

# 1. Configure + build only the `whisper` target (this skips the `ggml-metal-lib`
#    custom target that calls `xcrun -sdk macosx metal`, which is unavailable in CLT).
cmake -S "$WHISPER" -B "$WHISPER/build" \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=OFF \
  -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_SERVER=OFF \
  -DGGML_OPENMP=OFF \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_OSX_ARCHITECTURES=arm64

cmake --build "$WHISPER/build" --target whisper --config Release -j8

# 2. Vendor static libs + headers.
mkdir -p "$DEST/lib" "$DEST/include"
cp "$WHISPER/build/src/libwhisper.a"              "$DEST/lib/"
cp "$WHISPER/build/ggml/src/libggml.a"             "$DEST/lib/"
cp "$WHISPER/build/ggml/src/libggml-base.a"       "$DEST/lib/"
cp "$WHISPER/build/ggml/src/libggml-cpu.a"        "$DEST/lib/"
cp "$WHISPER/build/ggml/src/ggml-metal/libggml-metal.a" "$DEST/lib/"
cp "$WHISPER/build/ggml/src/ggml-blas/libggml-blas.a"    "$DEST/lib/"
cp "$WHISPER/include/whisper.h"                    "$DEST/include/"
cp "$WHISPER"/ggml/include/*.h                    "$DEST/include/"

# 3. Produce a self-contained ggml-metal.metal: inline ggml-common.h and
#    ggml-metal-impl.h into the .metal source (Metal's runtime compiler cannot
#    resolve local #includes; only <...> system headers).
mkdir -p "$ROOT/Transcribelo/Resources"
sed -e '/#include "ggml-common.h"/r '"$WHISPER"'/ggml/src/ggml-common.h' \
    -e '/#include "ggml-common.h"/d' \
    "$WHISPER/ggml/src/ggml-metal/ggml-metal.metal" > /tmp/vf_metal_step1.metal
sed -e '/#include "ggml-metal-impl.h"/r '"$WHISPER"'/ggml/src/ggml-metal/ggml-metal-impl.h' \
    -e '/#include "ggml-metal-impl.h"/d' \
    /tmp/vf_metal_step1.metal > "$ROOT/Transcribelo/Resources/ggml-metal.metal"
rm -f /tmp/vf_metal_step1.metal

echo "✅ whisper.cpp vendored to $DEST"
echo "   self-contained metal: $ROOT/Transcribelo/Resources/ggml-metal.metal"