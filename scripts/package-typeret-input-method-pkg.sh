#!/usr/bin/env bash
set -euo pipefail

# Build the release installer package for the typeret input method.
# The package installs TyperetInputMethod.app into /Library/Input Methods for all
# users. It only refreshes LaunchServices metadata in postinstall; registering,
# enabling, or selecting input sources, editing HIToolbox preferences, and TCC
# grants remain outside the normal install path (see AGENTS.md).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_SOURCE="${TYPERET_IME_BUILD_DIR:-/tmp/typeret-input-method-build}/TyperetInputMethod.app"
OUTPUT_DIR="${TYPERET_PKG_OUTPUT_DIR:-$ROOT_DIR/build/pkg}"
PKG_IDENTIFIER="app.typeret.inputmethod.typeret"
PKG_SIGN_IDENTITY="${TYPERET_PKG_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${TYPERET_PKG_NOTARY_PROFILE:-}"
SKIP_BUILD="${TYPERET_PKG_SKIP_BUILD:-0}"

if [ -n "$NOTARY_PROFILE" ] && [ -z "$PKG_SIGN_IDENTITY" ]; then
  echo "TYPERET_PKG_NOTARY_PROFILE requires TYPERET_PKG_SIGN_IDENTITY (Developer ID Installer)." >&2
  exit 2
fi
if [ -n "$NOTARY_PROFILE" ] && [ "$SKIP_BUILD" != "1" ] && [ -z "${TYPERET_CODESIGN_IDENTITY:-}" ]; then
  echo "TYPERET_PKG_NOTARY_PROFILE requires TYPERET_CODESIGN_IDENTITY (Developer ID Application)." >&2
  exit 2
fi

if [ "$SKIP_BUILD" != "1" ]; then
  if [ -n "$NOTARY_PROFILE" ]; then
    CONFIGURATION=release TYPERET_DEV_BUILD=0 TYPERET_CODESIGN_STRICT=1 "$ROOT_DIR/scripts/build-typeret-input-method.sh" >/dev/null
  else
    CONFIGURATION=release TYPERET_DEV_BUILD=0 "$ROOT_DIR/scripts/build-typeret-input-method.sh" >/dev/null
  fi
fi

if [ ! -d "$APP_SOURCE" ]; then
  echo "typeret app bundle is missing: $APP_SOURCE" >&2
  echo "Run 'just build-only' first, or set TYPERET_PKG_SKIP_BUILD=0." >&2
  exit 2
fi

if /usr/libexec/PlistBuddy -c 'Print :TyperetDevelopmentBuild' "$APP_SOURCE/Contents/Info.plist" >/dev/null 2>&1; then
  echo "Refusing to package a development build (TyperetDevelopmentBuild is set in $APP_SOURCE/Contents/Info.plist)." >&2
  echo "Rebuild with TYPERET_DEV_BUILD=0 or run without TYPERET_PKG_SKIP_BUILD=1." >&2
  exit 2
fi

verify_notarizable_app() {
  local app="$1"
  local target info
  for target in \
    "$app/Contents/MacOS/typeret-boundary-splitter" \
    "$app"
  do
    codesign --verify --strict "$target"
    info="$(codesign -dvv "$target" 2>&1)"
    if ! printf '%s\n' "$info" | grep -F "Authority=Developer ID Application:" >/dev/null; then
      echo "Notarization requires Developer ID Application signature on: $target" >&2
      exit 2
    fi
    if ! printf '%s\n' "$info" | grep -E '^CodeDirectory .*flags=.*\bruntime\b' >/dev/null; then
      echo "Notarization requires Hardened Runtime on: $target" >&2
      exit 2
    fi
    if ! printf '%s\n' "$info" | grep -E '^Timestamp=' >/dev/null; then
      echo "Notarization requires a secure timestamp on: $target" >&2
      exit 2
    fi
  done
}

if [ -n "$NOTARY_PROFILE" ]; then
  verify_notarizable_app "$APP_SOURCE"
fi

APP_PLIST="$APP_SOURCE/Contents/Info.plist"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PLIST")"
VERSION="${TYPERET_PKG_VERSION:-$APP_VERSION}"
if ! printf '%s' "$VERSION" | grep -Eq '^[0-9]+(\.[0-9]+)*$'; then
  echo "Invalid package version (expected numeric form like 0.1.0): $VERSION" >&2
  exit 2
fi

OUTPUT_PKG="$OUTPUT_DIR/TyperetInputMethod-$VERSION.pkg"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/typeret-pkg.XXXXXX")"
cleanup() {
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$WORK_DIR/root/Library/Input Methods" "$WORK_DIR/scripts"
ditto "$APP_SOURCE" "$WORK_DIR/root/Library/Input Methods/TyperetInputMethod.app"

cat > "$WORK_DIR/scripts/postinstall" <<'POSTINSTALL'
#!/bin/sh
set -eu

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
APP_DEST="/Library/Input Methods/TyperetInputMethod.app"

# Keep LaunchServices metadata fresh after replacing the bundle. Do not touch
# input-source registration or selection state, HIToolbox preferences, or TCC.
if [ -d "$APP_DEST" ] && [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "$APP_DEST" >/dev/null 2>&1 || true
fi

exit 0
POSTINSTALL
chmod +x "$WORK_DIR/scripts/postinstall"

# --root staging keeps the package non-relocatable, so Installer always writes
# to /Library/Input Methods instead of chasing an existing copy elsewhere.
pkgbuild \
  --identifier "$PKG_IDENTIFIER" \
  --version "$VERSION" \
  --root "$WORK_DIR/root" \
  --install-location "/" \
  --scripts "$WORK_DIR/scripts" \
  --ownership recommended \
  "$WORK_DIR/TyperetInputMethod-component.pkg"

mkdir -p "$OUTPUT_DIR"
rm -f "$OUTPUT_PKG"

build_args=(
  --package "$WORK_DIR/TyperetInputMethod-component.pkg"
  --identifier "$PKG_IDENTIFIER"
  --version "$VERSION"
)
if [ -n "$PKG_SIGN_IDENTITY" ]; then
  build_args+=(--sign "$PKG_SIGN_IDENTITY" --timestamp)
fi
productbuild "${build_args[@]}" "$OUTPUT_PKG"

if [ -n "$NOTARY_PROFILE" ]; then
  xcrun notarytool submit "$OUTPUT_PKG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUTPUT_PKG"
  xcrun stapler validate "$OUTPUT_PKG"
fi

echo "$OUTPUT_PKG"
