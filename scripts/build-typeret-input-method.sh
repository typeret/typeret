#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE_DIR="$ROOT_DIR"
CONFIGURATION="${CONFIGURATION:-release}"
DEV_BUILD="${TYPERET_DEV_BUILD:-1}"
APP_VERSION="${TYPERET_APP_VERSION:-0.1.0}"
BUILD_VERSION="${TYPERET_BUILD_VERSION:-$(date +%Y%m%d%H%M%S)}"
IME_BUILD_DIR="${TYPERET_IME_BUILD_DIR:-/tmp/typeret-input-method-build}"
DEFAULT_CODESIGN_IDENTITY="typeret Local Code Signing"
CODESIGN_IDENTITY="${TYPERET_CODESIGN_IDENTITY:-$DEFAULT_CODESIGN_IDENTITY}"
CODESIGN_KEYCHAIN="${TYPERET_CODESIGN_KEYCHAIN:-}"
CODESIGN_STRICT="${TYPERET_CODESIGN_STRICT:-0}"
CODESIGN_HARDENED_RUNTIME="${TYPERET_CODESIGN_HARDENED_RUNTIME:-auto}"
BUNDLE_SPLITTER_MODEL="${TYPERET_BUNDLE_SPLITTER_MODEL:-auto}"
SPLITTER_MODEL_DIR="${TYPERET_BOUNDARY_SPLITTER_MODEL_DIR:-}"

case "$DEV_BUILD" in
  1)
    "$ROOT_DIR/scripts/swift-package.sh" build --package-path "$PACKAGE_DIR" -c "$CONFIGURATION" -Xswiftc -DTYPERET_DEV_BUILD --product TyperetInputMethod
    "$ROOT_DIR/scripts/swift-package.sh" build --package-path "$PACKAGE_DIR" -c "$CONFIGURATION" -Xswiftc -DTYPERET_DEV_BUILD --product TyperetSetup
    ;;
  0)
    "$ROOT_DIR/scripts/swift-package.sh" build --package-path "$PACKAGE_DIR" -c "$CONFIGURATION" --product TyperetInputMethod
    "$ROOT_DIR/scripts/swift-package.sh" build --package-path "$PACKAGE_DIR" -c "$CONFIGURATION" --product TyperetSetup
    ;;
  *)
    echo "error: invalid TYPERET_DEV_BUILD=$DEV_BUILD (expected 0 or 1)" >&2
    exit 2
    ;;
esac

# Build the local MLX ModernBERT boundary splitter sidecar (`typeret-boundary-splitter`)
# used by Cloud 31B auto-chunking (`auto_chunk.enabled`).
SPLITTER_PACKAGE_DIR="$ROOT_DIR/swift-boundary-splitter"
if [ -z "${EXTERNAL_TOOLCHAINS_DIR:-}" ] && command -v xcodebuild >/dev/null 2>&1; then
  METAL_TOOLCHAIN_DIR="$(xcodebuild -showComponent MetalToolchain 2>/dev/null | sed -n 's/^Toolchain Search Path: //p' | head -n 1 || true)"
  if [ -n "$METAL_TOOLCHAIN_DIR" ] && [ -d "$METAL_TOOLCHAIN_DIR" ]; then
    export EXTERNAL_TOOLCHAINS_DIR="$METAL_TOOLCHAIN_DIR"
  fi
fi
swift build -c release --package-path "$SPLITTER_PACKAGE_DIR"
SPLITTER_BIN_DIR="$(swift build -c release --package-path "$SPLITTER_PACKAGE_DIR" --show-bin-path)"
SPLITTER_BIN="$SPLITTER_BIN_DIR/typeret-boundary-splitter"
if [ ! -x "$SPLITTER_BIN" ]; then
  echo "Swift boundary splitter binary is missing: $SPLITTER_BIN" >&2
  exit 2
fi
METALLIB_PATH="$SPLITTER_BIN_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib"
if [ ! -f "$METALLIB_PATH" ]; then
  METALLIB_PATH="$(find "$SPLITTER_BIN_DIR" -name default.metallib -type f | head -n 1 || true)"
fi
if [ -z "$METALLIB_PATH" ] || [ ! -f "$METALLIB_PATH" ]; then
  echo "MLX Metal library (default.metallib) is missing under $SPLITTER_BIN_DIR" >&2
  exit 2
fi

BIN_DIR="$("$ROOT_DIR/scripts/swift-package.sh" build --package-path "$PACKAGE_DIR" -c "$CONFIGURATION" --show-bin-path)"
IME_APP="$IME_BUILD_DIR/TyperetInputMethod.app"

rm -rf "$IME_APP"
mkdir -p "$IME_APP/Contents/MacOS" "$IME_APP/Contents/Resources"
mkdir -p "$IME_APP/Contents/Resources/en.lproj" "$IME_APP/Contents/Resources/Japanese.lproj"

APP_ICON_SRC="$ROOT_DIR/Resources/AppIcon.icns"
MENUBAR_ICON_SRC="$ROOT_DIR/Resources/typeret-menubar.tiff"
STATIC_DICTIONARY_SRC="$ROOT_DIR/Resources/typeret-static-dictionary.bin"
STATIC_DICTIONARY_LICENSE_SRC="$ROOT_DIR/Resources/typeret-static-dictionary.LICENSE"
THIRD_PARTY_LICENSES_SRC="$ROOT_DIR/Resources/THIRD_PARTY_LICENSES.txt"
TERMS_LEXICON_SRC="$ROOT_DIR/Resources/typeret-terms-lexicon.json"
for icon_asset in "$APP_ICON_SRC" "$MENUBAR_ICON_SRC"; do
  if [ ! -f "$icon_asset" ]; then
    echo "Required icon asset is missing: $icon_asset" >&2
    exit 2
  fi
done
for dictionary_asset in "$STATIC_DICTIONARY_SRC" "$STATIC_DICTIONARY_LICENSE_SRC" "$THIRD_PARTY_LICENSES_SRC" "$TERMS_LEXICON_SRC"; do
  if [ ! -f "$dictionary_asset" ]; then
    echo "Required dictionary/lexicon asset is missing: $dictionary_asset" >&2
    exit 2
  fi
done

cp "$BIN_DIR/TyperetInputMethod" "$IME_APP/Contents/MacOS/TyperetInputMethod"
cp "$SPLITTER_BIN" "$IME_APP/Contents/MacOS/typeret-boundary-splitter"
cp "$METALLIB_PATH" "$IME_APP/Contents/MacOS/mlx.metallib"
cp "$APP_ICON_SRC" "$IME_APP/Contents/Resources/AppIcon.icns"
cp "$MENUBAR_ICON_SRC" "$IME_APP/Contents/Resources/typeret-menubar.tiff"
cp "$STATIC_DICTIONARY_SRC" "$IME_APP/Contents/Resources/typeret-static-dictionary.bin"
cp "$STATIC_DICTIONARY_LICENSE_SRC" "$IME_APP/Contents/Resources/typeret-static-dictionary.LICENSE"
cp "$THIRD_PARTY_LICENSES_SRC" "$IME_APP/Contents/Resources/THIRD_PARTY_LICENSES.txt"
cp "$TERMS_LEXICON_SRC" "$IME_APP/Contents/Resources/typeret-terms-lexicon.json"
chmod 755 "$IME_APP/Contents/MacOS/TyperetInputMethod" "$IME_APP/Contents/MacOS/typeret-boundary-splitter"

should_bundle_splitter_model=0
case "$BUNDLE_SPLITTER_MODEL" in
  auto)
    if [ "$DEV_BUILD" = "0" ]; then
      should_bundle_splitter_model=1
    fi
    ;;
  1|true|yes)
    should_bundle_splitter_model=1
    ;;
  0|false|no)
    should_bundle_splitter_model=0
    ;;
  *)
    echo "error: invalid TYPERET_BUNDLE_SPLITTER_MODEL=$BUNDLE_SPLITTER_MODEL (expected auto, 0, or 1)" >&2
    exit 2
    ;;
esac

if [ "$should_bundle_splitter_model" = "1" ]; then
  has_splitter_model_files() {
    local dir="$1"
    [ -f "$dir/mlx_splitter.safetensors" ] \
      && [ -f "$dir/mlx_splitter_meta.json" ] \
      && [ -f "$dir/tokenizer.json" ]
  }

  resolved_splitter_model_dir=""
  if [ -n "$SPLITTER_MODEL_DIR" ]; then
    if has_splitter_model_files "$SPLITTER_MODEL_DIR"; then
      resolved_splitter_model_dir="$SPLITTER_MODEL_DIR"
    else
      echo "Required boundary splitter model files are missing in TYPERET_BOUNDARY_SPLITTER_MODEL_DIR=$SPLITTER_MODEL_DIR" >&2
      exit 2
    fi
  else
    for candidate_dir in \
      "$ROOT_DIR/Resources/boundary-splitter" \
      "$ROOT_DIR/../build/issue0018-phase2-v6.3-mlx4" \
      "$HOME/Library/Application Support/typeret/boundary-splitter"
    do
      if has_splitter_model_files "$candidate_dir"; then
        resolved_splitter_model_dir="$candidate_dir"
        break
      fi
    done
  fi

  if [ -z "$resolved_splitter_model_dir" ]; then
    echo "Required boundary splitter model files (mlx_splitter.safetensors, mlx_splitter_meta.json, tokenizer.json) were not found." >&2
    echo "Set TYPERET_BOUNDARY_SPLITTER_MODEL_DIR or install them under ~/Library/Application Support/typeret/boundary-splitter." >&2
    exit 2
  fi

  mkdir -p "$IME_APP/Contents/Resources/boundary-splitter"
  cp "$resolved_splitter_model_dir/mlx_splitter.safetensors" "$IME_APP/Contents/Resources/boundary-splitter/mlx_splitter.safetensors"
  cp "$resolved_splitter_model_dir/mlx_splitter_meta.json" "$IME_APP/Contents/Resources/boundary-splitter/mlx_splitter_meta.json"
  cp "$resolved_splitter_model_dir/tokenizer.json" "$IME_APP/Contents/Resources/boundary-splitter/tokenizer.json"
fi

cat > "$IME_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>TyperetInputMethod</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>app.typeret.inputmethod.typeret</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>typeret Input Method</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>__TYPERET_BUILD_VERSION__</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>InputMethodConnectionName</key>
  <string>app.typeret.inputmethod.typeret_Connection</string>
  <key>InputMethodServerControllerClass</key>
  <string>TyperetInputController</string>
  <key>InputMethodServerDelegateClass</key>
  <string>TyperetInputController</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>TISIntendedLanguage</key>
  <string>ja</string>
  <key>tsInputMethodIconFileKey</key>
  <string>typeret-menubar.tiff</string>
  <key>ComponentInputModeDict</key>
  <dict>
    <key>tsInputModeListKey</key>
    <dict>
      <key>com.apple.inputmethod.Japanese</key>
      <dict>
        <key>TISIconIsTemplate</key>
        <true/>
        <key>TISInputSourceID</key>
        <string>app.typeret.inputmethod.typeret.Japanese</string>
        <key>TISIntendedLanguage</key>
        <string>ja</string>
        <key>tsInputModeAlternateMenuIconFileKey</key>
        <string>typeret-menubar.tiff</string>
        <key>tsInputModeDefaultStateKey</key>
        <true/>
        <key>tsInputModeIsVisibleKey</key>
        <true/>
        <key>tsInputModeJISKeyboardShortcutKey</key>
        <integer>1</integer>
        <key>tsInputModeKeyEquivalentKey</key>
        <string>J</string>
        <key>tsInputModeKeyEquivalentModifiersKey</key>
        <integer>4608</integer>
        <key>tsInputModeMenuIconFileKey</key>
        <string>typeret-menubar.tiff</string>
        <key>tsInputModePaletteIconFileKey</key>
        <string>typeret-menubar.tiff</string>
        <key>tsInputModePrimaryInScriptKey</key>
        <true/>
        <key>tsInputModeScriptKey</key>
        <string>smJapanese</string>
      </dict>
      <key>com.apple.inputmethod.Roman</key>
      <dict>
        <key>TISInputSourceID</key>
        <string>app.typeret.inputmethod.typeret.Roman</string>
        <key>TISIntendedLanguage</key>
        <string>en</string>
        <key>tsInputModeDefaultStateKey</key>
        <true/>
        <key>tsInputModeIsVisibleKey</key>
        <true/>
        <key>tsInputModeJISKeyboardShortcutKey</key>
        <integer>3</integer>
        <key>tsInputModePrimaryInScriptKey</key>
        <false/>
        <key>tsInputModeScriptKey</key>
        <string>smRoman</string>
      </dict>
    </dict>
    <key>tsVisibleInputModeOrderedArrayKey</key>
    <array>
      <string>com.apple.inputmethod.Japanese</string>
      <string>com.apple.inputmethod.Roman</string>
    </array>
  </dict>
  <key>tsInputMethodCharacterRepertoireKey</key>
  <array>
    <string>Latn</string>
    <string>Hira</string>
    <string>Kana</string>
  </array>
</dict>
</plist>
PLIST

cat > "$IME_APP/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleName" = "typeret Input Method";
"com.apple.inputmethod.Japanese" = "typeret Japanese";
STRINGS

cat > "$IME_APP/Contents/Resources/Japanese.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleName" = "typeret Input Method";
"com.apple.inputmethod.Japanese" = "typeret 日本語";
STRINGS

SETUP_APP="$IME_APP/Contents/Helpers/TyperetSetup.app"
mkdir -p "$SETUP_APP/Contents/MacOS" "$SETUP_APP/Contents/Resources"
cp "$BIN_DIR/TyperetSetup" "$SETUP_APP/Contents/MacOS/TyperetSetup"
cp "$APP_ICON_SRC" "$SETUP_APP/Contents/Resources/AppIcon.icns"
chmod 755 "$SETUP_APP/Contents/MacOS/TyperetSetup"

cat > "$SETUP_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>ja</string>
  <key>CFBundleExecutable</key>
  <string>TyperetSetup</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>app.typeret.setup</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>typeret セットアップ</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>__TYPERET_BUILD_VERSION__</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

python3 - "$IME_APP/Contents/Info.plist" "$SETUP_APP/Contents/Info.plist" "$APP_VERSION" "$BUILD_VERSION" "$DEV_BUILD" <<'PY'
import plistlib
import re
import sys
from pathlib import Path

ime_plist_path = Path(sys.argv[1])
setup_plist_path = Path(sys.argv[2])
app_version = sys.argv[3]
build_version = sys.argv[4]
dev_build = sys.argv[5] == "1"

if not re.fullmatch(r"[0-9]+(\.[0-9]+)*", app_version):
    raise SystemExit(f"error: invalid TYPERET_APP_VERSION={app_version!r} (expected numeric form like 0.1.0)")

with ime_plist_path.open("rb") as f:
    data = plistlib.load(f)
data["CFBundleShortVersionString"] = app_version
data["CFBundleVersion"] = build_version
if dev_build:
    data["TyperetDevelopmentBuild"] = True
else:
    data.pop("TyperetDevelopmentBuild", None)
with ime_plist_path.open("wb") as f:
    plistlib.dump(data, f)

with setup_plist_path.open("rb") as f:
    setup_data = plistlib.load(f)
setup_data["CFBundleShortVersionString"] = app_version
setup_data["CFBundleVersion"] = build_version
with setup_plist_path.open("wb") as f:
    plistlib.dump(setup_data, f)
PY

codesign_identity_exists() {
  local identity="$1"
  local -a find_args
  find_args=(-v -p codesigning)
  if [ -n "$CODESIGN_KEYCHAIN" ]; then
    find_args+=("$CODESIGN_KEYCHAIN")
  fi

  security find-identity "${find_args[@]}" 2>/dev/null | grep -F "\"$identity\"" >/dev/null
}

use_hardened_runtime() {
  local identity="$1"
  case "$CODESIGN_HARDENED_RUNTIME" in
    1|true|yes)
      return 0
      ;;
    0|false|no)
      return 1
      ;;
    auto)
      [[ "$identity" == "Developer ID Application:"* ]]
      return
      ;;
    *)
      echo "error: invalid TYPERET_CODESIGN_HARDENED_RUNTIME=$CODESIGN_HARDENED_RUNTIME (expected auto, 0, or 1)" >&2
      exit 2
      ;;
  esac
}

sign_target() {
  local target="$1"
  local identity="$2"
  local -a sign_args
  sign_args=(--force --sign "$identity")
  if [ -n "$CODESIGN_KEYCHAIN" ]; then
    sign_args+=(--keychain "$CODESIGN_KEYCHAIN")
  fi
  if use_hardened_runtime "$identity"; then
    sign_args+=(--options runtime --timestamp)
  else
    sign_args+=(--timestamp=none)
  fi
  codesign "${sign_args[@]}" "$target"
}

sign_app() {
  local app="$1"
  local identity="$2"
  local main_exec=""
  if [ -f "$app/Contents/Info.plist" ]; then
    main_exec="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist" 2>/dev/null || true)"
  fi

  # Sign nested helper app bundles inside Contents/Helpers/ first (inside-out).
  if [ -d "$app/Contents/Helpers" ]; then
    local helper_app
    for helper_app in "$app/Contents/Helpers"/*.app; do
      [ -d "$helper_app" ] || continue
      sign_app "$helper_app" "$identity"
    done
  fi

  # Sign every nested helper/code file inside Contents/MacOS/ (including
  # typeret-boundary-splitter and mlx.metallib) explicitly before
  # signing the outer bundle. Inside-out signing avoids --deep pitfalls and
  # ensures every helper carries Hardened Runtime + secure timestamp for
  # Apple Notarization.
  if [ -d "$app/Contents/MacOS" ]; then
    local helper helper_name
    for helper in "$app/Contents/MacOS"/*; do
      [ -f "$helper" ] || continue
      helper_name="$(basename "$helper")"
      if [ "$helper_name" = "$main_exec" ]; then
        continue
      fi
      sign_target "$helper" "$identity"
    done
  fi

  sign_target "$app" "$identity"
}

if command -v codesign >/dev/null 2>&1; then
  if [ "$CODESIGN_IDENTITY" = "-" ]; then
    echo "warning: TYPERET_CODESIGN_IDENTITY=-; signing typeret bundles ad-hoc. Accessibility grants may need to be re-added after rebuilds." >&2
    sign_app "$IME_APP" "-"
  elif codesign_identity_exists "$CODESIGN_IDENTITY"; then
    sign_app "$IME_APP" "$CODESIGN_IDENTITY"
  elif [ "$CODESIGN_STRICT" = "1" ]; then
    echo "error: code signing identity not found: $CODESIGN_IDENTITY" >&2
    echo "Run 'just setup-codesign-identity' or set TYPERET_CODESIGN_IDENTITY to an existing code signing identity." >&2
    exit 1
  else
    echo "warning: code signing identity not found: $CODESIGN_IDENTITY" >&2
    echo "warning: signing typeret bundles ad-hoc. Accessibility grants may need to be re-added after rebuilds." >&2
    echo "warning: run 'just setup-codesign-identity' to create a stable local signing identity." >&2
    sign_app "$IME_APP" "-"
  fi
fi

echo "$IME_APP"
