#!/bin/bash
# Download a whisper.cpp ggml model into the app's Application Support models dir.
# Usage: scripts/download_model.sh [model-name]   (default: ggml-small-q5_1)
set -e
cd "$(dirname "$0")/.."

MODEL="${1:-ggml-small-q5_1}"
DIR="$HOME/Library/Application Support/Transcribelo/models"
URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${MODEL}.bin"

mkdir -p "$DIR"
echo "Downloading $MODEL from:"
echo "  $URL"
echo "  -> $DIR/${MODEL}.bin"

curl -L --fail --progress-bar \
  -A "Mozilla/5.0" \
  -o "$DIR/${MODEL}.bin.partial" "$URL"

mv "$DIR/${MODEL}.bin.partial" "$DIR/${MODEL}.bin"
echo "✅ Installed $MODEL"
echo "   Start the app and select it in Settings > Models, or it will be auto-selected."