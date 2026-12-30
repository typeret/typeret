# typeret (macOS Input Method)

macOS native Japanese Input Method (`TyperetInputMethod.app`) powered by InputMethodKit and the typeret cloud conversion API (`https://api.typeret.app/v1`).

- Website & installer downloads: https://typeret.app
- Privacy Policy: https://typeret.app/privacy/
- Terms of Service: https://typeret.app/terms/

## Architecture

- **`Sources/TyperetInputMethod/`**: macOS InputMethodKit (`IMKInputController`) app, Settings UI (`General` / `User Dictionary`), bounded Accessibility editing-context & screen-terms acquisition, and floating auto-dictionary banner.
- **`Sources/TyperetInputMethodCore/`**: Platform-independent input session state machine, romaji-to-kana projection, Mozc-derived local Tab candidate generator, F6–F9 direct conversion, bracket replacement, user dictionary store (`~/.config/typeret/dictionary.json`), and Cloud API client.
- **`swift-boundary-splitter/`**: Local Apple Silicon MLX sidecar (`typeret-boundary-splitter`) for streaming clause-boundary detection during long-sentence auto-chunking.
- **`Resources/`**:
  - `typeret-static-dictionary.bin`: Memory-mapped static Japanese reading dictionary derived from Mozc OSS dictionary data (reproducible via `scripts/generate-typeret-static-dictionary.py`).
  - `typeret-terms-lexicon.json`: Bundled lexicon for deterministic screen-vocabulary extraction.
  - `THIRD_PARTY_LICENSES.txt` & `typeret-static-dictionary.LICENSE`: Full third-party OSS and dictionary license notices (also bundled in `TyperetInputMethod.app/Contents/Resources/`).

## Requirements

- macOS 14+ (Apple Silicon recommended for MLX boundary splitter)
- Xcode / Swift 6.2+ toolchain (with Metal Toolchain for `swift-boundary-splitter`)
- Python 3.10+ (for verification and packaging scripts)
- [`just`](https://github.com/casey/just) (optional task runner)

## Build & Install (Development)

```bash
# Optional: create a stable local code-signing identity so macOS Accessibility
# permissions persist across rebuilds.
just setup-codesign-identity

# Build and install into ~/Library/Input Methods/TyperetInputMethod.app
# (does not modify macOS input source registration or TCC state).
just build

# First-time setup (build, install, register, and enable typeret Japanese):
just setup
```

> Note: Development builds (`TYPERET_DEV_BUILD=1`, default for `just build`) write structured event logs to `~/Library/Logs/typeret/events.jsonl`. Release installer packages (`TYPERET_DEV_BUILD=0` via `just package`) keep structured logs strictly in memory and write zero files under `~/Library/Logs/typeret`.

## Build Release Installer (`.pkg`)

```bash
just package
just test-pkg
```

The installer `.pkg` is written to `build/pkg/TyperetInputMethod-<version>.pkg` and installs `TyperetInputMethod.app` into `/Library/Input Methods`. Release builds (`TYPERET_DEV_BUILD=0`) bundle the MLX 4-bit boundary splitter model (`mlx_splitter.safetensors`, `mlx_splitter_meta.json`, `tokenizer.json`) into `Contents/Resources/boundary-splitter/` from `TYPERET_BOUNDARY_SPLITTER_MODEL_DIR` (or auto-detected from `Resources/boundary-splitter` / `~/Library/Application Support/typeret/boundary-splitter`).

For signed and notarized distribution:

```bash
TYPERET_CODESIGN_IDENTITY="Developer ID Application: ..." \
TYPERET_PKG_SIGN_IDENTITY="Developer ID Installer: ..." \
TYPERET_PKG_NOTARY_PROFILE="typeret-notary" \
just package
```

## Testing

```bash
# Offline guardrail & dictionary & pkg-verifier checks
just check-offline

# Full macOS check (Swift core tests, headless sim E2E, Info.plist checks, .pkg verification)
just check
```

## License

Licensed under the [Apache License, Version 2.0](LICENSE).

## Third-Party Licenses

See:
- [`Resources/THIRD_PARTY_LICENSES.txt`](Resources/THIRD_PARTY_LICENSES.txt) — `mlx-swift`, `MLX`, `mlx-c`, `nlohmann/json`, `sbintuitions/modernbert-ja-310m`, `metal-cpp`, `swift-numerics`
- [`Resources/typeret-static-dictionary.LICENSE`](Resources/typeret-static-dictionary.LICENSE) — Mozc OSS Dictionary (BSD-3-Clause, including NAIST / ICOT / Okinawa Dictionary notices)
