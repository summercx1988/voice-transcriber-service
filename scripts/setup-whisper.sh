#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER_DIR="$ROOT_DIR/whisper.cpp"
MODEL_PATH="$WHISPER_DIR/models/ggml-medium.bin"

if [ ! -d "$WHISPER_DIR" ]; then
  git clone https://github.com/ggerganov/whisper.cpp.git "$WHISPER_DIR"
fi

cd "$WHISPER_DIR"
git submodule update --init --recursive

if [ ! -x "$WHISPER_DIR/main" ]; then
  make -j"$(sysctl -n hw.ncpu)"
fi

mkdir -p "$WHISPER_DIR/models"
if [ ! -f "$MODEL_PATH" ]; then
  curl -L -o "$MODEL_PATH" \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium.bin"
fi

echo "Whisper setup complete:"
echo "  binary: $WHISPER_DIR/main"
echo "  model : $MODEL_PATH"
