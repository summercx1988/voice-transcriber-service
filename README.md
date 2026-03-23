# Voice Transcriber Service

Swift-based voice transcription service for `stock-notes-app`.

## What It Does

- Captures audio using `AVAudioEngine`
- Exposes a local WebSocket server (default port `8765`)
- Calls local `whisper.cpp` for transcription
- Returns `transcript`, `audio_saved`, and `error` events to Electron

## Requirements

- macOS 13+
- Swift 5.9+
- `whisper.cpp` binary and model files

## Quick Start

```bash
# from this repository root
./scripts/setup-whisper.sh
swift build
cp .build/debug/voice-transcriber-service ./voice-transcriber-service
```

## Runtime Layout

The executable expects:

- `./whisper.cpp/main`
- `./whisper.cpp/models/ggml-medium.bin`

If you prefer custom paths, override them in:

- `~/.voice-transcriber/config.json`

## WebSocket Messages

Client to server:

- `start`
- `stop`
- `ping`
- `transcribe_file`

Server to client:

- `transcript`
- `audio_saved`
- `status`
- `error`
