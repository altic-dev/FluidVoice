# TinyASR vendor package

Vendored macOS static library of [tinyasr](https://github.com/dkaraush/tinyasr) —
the lightweight multilingual ASR library (INT4 Zipformer RNN-T models, Silero VAD,
punctuation, word timestamps) that ships on-device in Telegram. It exposes a C API
(`include/tinyasr.h`, `include/tinylid.h` upstream) consumed from Swift via the
`TinyASRBridge` Clang target, which re-exports those headers over the
`TinyASRBinary` XCFramework in `Artifacts/TinyASR.xcframework` (the same shape
as `Vendor/WebRTCAudioProcessing`).

## Revision and rebuild

`Artifacts/TinyASR.xcframework` is a universal (arm64 + x86_64) macOS slice built
from upstream revision `27a9038d667b49350b529dfcadb45c210f98be75` with
`cargo build --release --features c-api` per architecture, `strip -x`, `lipo`, and
`xcodebuild -create-xcframework`. To rebuild after a Rust/Xcode upgrade or to bump
the revision, update `PINNED_REVISION` in `BridgeSources/rebuild_xcframework.sh` and run:

```bash
bash BridgeSources/rebuild_xcframework.sh
```

Requires a Rust toolchain with the `aarch64-apple-darwin` and `x86_64-apple-darwin`
targets. Only the library and headers are vendored — ASR model files are **not** in
this repository. FluidVoice downloads language packs at runtime from
[Hugging Face `TelegramMessenger/TinyASR`](https://huggingface.co/TelegramMessenger/TinyASR),
the same hosting the Whisper GGUF downloads already use.

## Licensing

- tinyasr (library and model files) is GPL-3.0-or-later; see `Notices/TINYASR-LICENSE`.
  FluidVoice is GPLv3, so the orders compose.
- Upstream models were trained primarily on YODAS v3 (CC BY 3.0) — see the upstream
  README for per-source attribution. Voice activity detection uses Silero VAD (MIT).
