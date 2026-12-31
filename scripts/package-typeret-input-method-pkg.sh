#!/usr/bin/env bash
set -euo pipefail

# Build the release installer package for the typeret input method.
# The package installs TyperetInputMethod.app into /Library/Input Methods for
# all users (Apple Silicon, macOS 14.0+), presents Japanese welcome and
# completion screens with minimal clicks, refreshes LaunchServices and the
# system IntlDataCache via root Carbon TIS so typeret appears in Keyboard
# Settings immediately without logout, restarts an existing system-installed
# IME on upgrade, and launches the guided onboarding window on interactive
# first-time installs (never editing com.apple.HIToolbox, killing
# TextInputMenuAgent/imklaunchagent, or touching TCC state).

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_SOURCE="${TYPERET_IME_BUILD_DIR:-/tmp/typeret-input-method-build}/TyperetInputMethod.app"
INSTALLER_RESOURCES_DIR="$ROOT_DIR/Resources/installer"
OUTPUT_DIR="${TYPERET_PKG_OUTPUT_DIR:-$ROOT_DIR/build/pkg}"
PKG_IDENTIFIER="app.typeret.inputmethod.typeret"
PKG_SIGN_IDENTITY="${TYPERET_PKG_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${TYPERET_PKG_NOTARY_PROFILE:-}"
SKIP_BUILD="${TYPERET_PKG_SKIP_BUILD:-0}"
UPDATE_MANIFEST_OUTPUT="${TYPERET_UPDATE_MANIFEST_OUTPUT:-}"
UPDATE_DOWNLOAD_URL="${TYPERET_UPDATE_DOWNLOAD_URL:-}"
UPDATE_RELEASE_NOTES="${TYPERET_UPDATE_RELEASE_NOTES:-}"
UPDATE_RELEASE_NOTES_FILE="${TYPERET_UPDATE_RELEASE_NOTES_FILE:-}"
UPDATE_RELEASE_NOTES_URL="${TYPERET_UPDATE_RELEASE_NOTES_URL:-}"

if [ -n "$NOTARY_PROFILE" ] && [ -z "$PKG_SIGN_IDENTITY" ]; then
  echo "TYPERET_PKG_NOTARY_PROFILE requires TYPERET_PKG_SIGN_IDENTITY (Developer ID Installer)." >&2
  exit 2
fi
if [ -n "$NOTARY_PROFILE" ] && [ "$SKIP_BUILD" != "1" ] && [ -z "${TYPERET_CODESIGN_IDENTITY:-}" ]; then
  echo "TYPERET_PKG_NOTARY_PROFILE requires TYPERET_CODESIGN_IDENTITY (Developer ID Application)." >&2
  exit 2
fi

for required_resource in \
  "$INSTALLER_RESOURCES_DIR/background.png" \
  "$INSTALLER_RESOURCES_DIR/welcome.html" \
  "$INSTALLER_RESOURCES_DIR/conclusion.html"
do
  if [ ! -f "$required_resource" ]; then
    echo "Required installer UI resource is missing: $required_resource" >&2
    exit 2
  fi
done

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

APP_EXEC_SOURCE="$APP_SOURCE/Contents/MacOS/TyperetInputMethod"
if [ ! -x "$APP_EXEC_SOURCE" ]; then
  echo "typeret executable is missing: $APP_EXEC_SOURCE" >&2
  exit 2
fi
for required_flag in \
  "--refresh-system-input-sources" \
  "--register-input-source" \
  "--check-input-source-enabled" \
  "--uninstall-system"
do
  if ! LC_ALL=C grep -aFq -- "$required_flag" "$APP_EXEC_SOURCE"; then
    echo "Refusing to package stale TyperetInputMethod binary missing required CLI flag: $required_flag" >&2
    echo "Rebuild without TYPERET_PKG_SKIP_BUILD=1." >&2
    exit 2
  fi
done

SETUP_EXEC_SOURCE="$APP_SOURCE/Contents/Helpers/TyperetSetup.app/Contents/MacOS/TyperetSetup"
if [ ! -x "$SETUP_EXEC_SOURCE" ]; then
  echo "typeret setup helper executable is missing: $SETUP_EXEC_SOURCE" >&2
  echo "Rebuild without TYPERET_PKG_SKIP_BUILD=1." >&2
  exit 2
fi

verify_notarizable_app() {
  local app="$1"
  local target info
  for target in \
    "$app/Contents/Helpers/TyperetSetup.app" \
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

mkdir -p "$WORK_DIR/root/Library/Input Methods" "$WORK_DIR/scripts" "$WORK_DIR/resources"
ditto "$APP_SOURCE" "$WORK_DIR/root/Library/Input Methods/TyperetInputMethod.app"
ditto "$INSTALLER_RESOURCES_DIR" "$WORK_DIR/resources"

INSTALL_KBYTES="$(du -sk "$WORK_DIR/root" | awk '{print $1}')"
if ! printf '%s' "$INSTALL_KBYTES" | grep -Eq '^[0-9]+$' || [ "$INSTALL_KBYTES" -le 0 ]; then
  echo "Failed to compute payload installKBytes: $INSTALL_KBYTES" >&2
  exit 2
fi

cat > "$WORK_DIR/scripts/preinstall" <<'PREINSTALL'
#!/bin/sh
set -eu
PATH='/usr/bin:/bin:/usr/sbin:/sbin'
export PATH

APP_DEST='/Library/Input Methods/TyperetInputMethod.app'
EXPECTED_BUNDLE_ID='app.typeret.inputmethod.typeret'

fail() {
  echo "typeret preinstall: $*" >&2
  exit 1
}

[ "${3:-}" = "/" ] || fail "installation target must be the running system volume (/)"

for parent_dir in '/Library' '/Library/Input Methods'; do
  if [ -L "$parent_dir" ]; then
    fail "unexpected symlink: $parent_dir"
  fi
  if [ -e "$parent_dir" ] && [ ! -d "$parent_dir" ]; then
    fail "unexpected non-directory: $parent_dir"
  fi
done

if [ -L "$APP_DEST" ]; then
  fail "unexpected symlink at $APP_DEST"
fi
if [ -e "$APP_DEST" ] && [ ! -d "$APP_DEST" ]; then
  fail "unexpected file type at $APP_DEST"
fi

if [ ! -d "$APP_DEST" ]; then
  if [ -n "${INSTALLER_TEMP:-}" ] && [ -d "$INSTALLER_TEMP" ] && [ ! -L "$INSTALLER_TEMP" ]; then
    : > "$INSTALLER_TEMP/typeret_fresh_install" || true
  fi
  exit 0
fi

EXISTING_PLIST="$APP_DEST/Contents/Info.plist"
[ -f "$EXISTING_PLIST" ] && [ ! -L "$EXISTING_PLIST" ] || fail "existing app Info.plist is missing or a symlink"
EXISTING_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$EXISTING_PLIST" 2>/dev/null || true)"
[ "$EXISTING_ID" = "$EXPECTED_BUNDLE_ID" ] || fail "unexpected existing bundle identifier: $EXISTING_ID"

exit 0
PREINSTALL
chmod +x "$WORK_DIR/scripts/preinstall"

cat > "$WORK_DIR/scripts/postinstall" <<'POSTINSTALL'
#!/bin/sh
set -eu
PATH='/usr/bin:/bin:/usr/sbin:/sbin'
export PATH

LSREGISTER='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
APP_DEST='/Library/Input Methods/TyperetInputMethod.app'
APP_EXEC="$APP_DEST/Contents/MacOS/TyperetInputMethod"
SETUP_APP="$APP_DEST/Contents/Helpers/TyperetSetup.app"
PROC_PATTERN='^/Library/Input Methods/TyperetInputMethod\.app/Contents/'

if [ -L "$APP_DEST" ] || [ ! -d "$APP_DEST" ] || [ ! -x "$APP_EXEC" ]; then
  echo "typeret postinstall: installed bundle is missing or invalid: $APP_DEST" >&2
  exit 1
fi

if ! /usr/bin/codesign --verify --deep --strict "$APP_DEST"; then
  echo "typeret postinstall: installed bundle failed codesign verification: $APP_DEST" >&2
  exit 1
fi

# Refresh LaunchServices metadata so macOS sees the updated bundle immediately.
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "$APP_DEST" >/dev/null 2>&1 || true
fi

# Refresh the system-wide IntlDataCache as root via official Carbon TIS APIs so
# sandboxed System Settings (KeyboardSettings.appex) lists typeret immediately
# under Keyboard -> Input Sources without requiring logout/relogin.
"$APP_EXEC" --refresh-system-input-sources || true

CONSOLE_USER="$(/usr/bin/stat -f %Su /dev/console 2>/dev/null || true)"
CONSOLE_UID=''
if [ -n "$CONSOLE_USER" ] && [ "$CONSOLE_USER" != 'root' ] && [ "$CONSOLE_USER" != 'loginwindow' ]; then
  CONSOLE_UID="$(/usr/bin/id -u "$CONSOLE_USER" 2>/dev/null || true)"
fi

case "$CONSOLE_UID" in
  ''|*[!0-9]*)
    CONSOLE_UID=''
    ;;
esac

if [ -n "$CONSOLE_UID" ]; then
  CONSOLE_HOME="$(/usr/bin/dscl . -read "/Users/$CONSOLE_USER" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -n 's/^NFSHomeDirectory:[[:space:]]*//p' || true)"
  USER_LOCAL_RUNNING=0
  if [ -n "$CONSOLE_HOME" ]; then
    USER_LOCAL_PREFIX="$CONSOLE_HOME/Library/Input Methods/TyperetInputMethod.app/Contents/MacOS/"
    if /bin/ps -u "$CONSOLE_UID" -o command= 2>/dev/null | /usr/bin/awk -v p="$USER_LOCAL_PREFIX" 'index($0, p) == 1 { found = 1; exit } END { exit !found }'; then
      USER_LOCAL_RUNNING=1
    fi
  fi

  # Enumerate only the system-installed IME server processes (excluding
  # --onboarding windows and short-lived CLI helper invocations).
  list_system_ime_pids() {
    /bin/ps -u "$CONSOLE_UID" -o pid=,command= 2>/dev/null | /usr/bin/awk -v exec_path="$APP_EXEC" '
      {
        pid = $1
        cmd = $0
        sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", cmd)
        if (cmd == exec_path || (index(cmd, exec_path " ") == 1 && cmd !~ /(^| )--(register-input-source|check-input-source-enabled|refresh-system-input-sources|uninstall-system)( |$)/)) {
          print pid
        }
      }
    ' || true
  }

  WAS_RUNNING=0
  if [ -n "$(list_system_ime_pids)" ]; then
    WAS_RUNNING=1
  fi

  # Stop all processes launched from the system-installed /Library bundle
  # (IME server, boundary splitter sidecar, and any old onboarding window),
  # never touching any developer bundle under ~/Library/Input Methods.
  # Track exact old PIDs so an immediate macOS IMK respawn with a new PID is
  # neither killed nor misdetected as a stuck old process.
  OLD_PIDS="$(/usr/bin/pgrep -u "$CONSOLE_UID" -f "$PROC_PATTERN" 2>/dev/null || true)"
  if [ -n "$OLD_PIDS" ]; then
    for old_pid in $OLD_PIDS; do
      /bin/kill -KILL "$old_pid" >/dev/null 2>&1 || true
    done
    i=0
    while [ "$i" -lt 30 ]; do
      STILL_ALIVE=0
      for old_pid in $OLD_PIDS; do
        if /bin/kill -0 "$old_pid" >/dev/null 2>&1; then
          STILL_ALIVE=1
          break
        fi
      done
      if [ "$STILL_ALIVE" = '0' ]; then
        break
      fi
      /bin/sleep 0.1
      i=$((i + 1))
    done
    for old_pid in $OLD_PIDS; do
      if /bin/kill -0 "$old_pid" >/dev/null 2>&1; then
        echo "typeret postinstall: failed to stop old TyperetInputMethod process (PID $old_pid) before upgrade relaunch" >&2
        exit 1
      fi
    done
  fi

  if [ "$USER_LOCAL_RUNNING" = '1' ] && [ "$WAS_RUNNING" = '0' ]; then
    echo "typeret postinstall: skipping input-source registration and launch because a user-local TyperetInputMethod process is running"
  else
    FRESH_INSTALL=0
    if [ -n "${INSTALLER_TEMP:-}" ] && [ -f "$INSTALLER_TEMP/typeret_fresh_install" ] && [ ! -L "$INSTALLER_TEMP/typeret_fresh_install" ]; then
      FRESH_INSTALL=1
    fi

    # Register and enable typeret Japanese via official Carbon TIS APIs inside
    # the console user's GUI session without touching preference plists, system
    # input daemons, or privacy databases.
    if [ "$FRESH_INSTALL" = '1' ]; then
      /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -Hu "$CONSOLE_USER" \
        "$APP_EXEC" --register-input-source --reactivate-input-source || true
    else
      /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -Hu "$CONSOLE_USER" \
        "$APP_EXEC" --register-input-source || true
    fi

    # Verify enablement in a fresh process so macOS's in-process TIS cache cannot
    # report a false positive on OS releases that ignore programmatic TIS enable.
    ENABLED_AFTER=0
    if /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -Hu "$CONSOLE_USER" \
      "$APP_EXEC" --check-input-source-enabled; then
      ENABLED_AFTER=1
    fi

    if [ "$ENABLED_AFTER" = '1' ] || [ "$WAS_RUNNING" = '1' ]; then
      # Avoid launching a duplicate instance if macOS already respawned the
      # system-installed IME server after the old process exited.
      if [ -z "$(list_system_ime_pids)" ]; then
        if ! /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -Hu "$CONSOLE_USER" \
          /usr/bin/open -g "$APP_DEST"; then
          if [ "$WAS_RUNNING" = '1' ]; then
            echo "typeret postinstall: failed to relaunch upgraded TyperetInputMethod bundle: $APP_DEST" >&2
            exit 1
          fi
        fi
      fi
      if [ "$WAS_RUNNING" = '1' ]; then
        i=0
        while [ "$i" -lt 50 ]; do
          if [ -n "$(list_system_ime_pids)" ]; then
            break
          fi
          /bin/sleep 0.1
          i=$((i + 1))
        done
        if [ -z "$(list_system_ime_pids)" ]; then
          echo "typeret postinstall: upgraded TyperetInputMethod did not come back up: $APP_DEST" >&2
          exit 1
        fi
      fi
    fi

    # Launch the standalone setup helper app (distinct bundle ID app.typeret.setup)
    # on interactive GUI installs when this is a fresh installation or typeret
    # Japanese is not yet enabled, so users can finish input-source setup,
    # drag-and-drop Accessibility permission, and try typing live via IMK.
    if [ "${COMMAND_LINE_INSTALL:-}" != '1' ] && { [ "$FRESH_INSTALL" = '1' ] || [ "$ENABLED_AFTER" != '1' ]; }; then
      if [ -d "$SETUP_APP" ] && [ ! -L "$SETUP_APP" ]; then
        /bin/launchctl asuser "$CONSOLE_UID" /usr/bin/sudo -Hu "$CONSOLE_USER" \
          /usr/bin/open "$SETUP_APP" >/dev/null 2>&1 || true
      fi
    fi
  fi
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

cat > "$WORK_DIR/Distribution.xml" <<DIST
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>typeret</title>
    <welcome file="welcome.html" mime-type="text/html"/>
    <conclusion file="conclusion.html" mime-type="text/html"/>
    <background file="background.png" mime-type="image/png" alignment="bottomleft" scaling="none"/>
    <background-darkAqua file="background.png" mime-type="image/png" alignment="bottomleft" scaling="none"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="14.0"/>
        </allowed-os-versions>
    </volume-check>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <options customize="never" require-scripts="false" rootVolumeOnly="true" hostArchitectures="arm64"/>
    <choices-outline>
        <line choice="default">
            <line choice="$PKG_IDENTIFIER"/>
        </line>
    </choices-outline>
    <choice id="default"/>
    <choice id="$PKG_IDENTIFIER" visible="false">
        <pkg-ref id="$PKG_IDENTIFIER"/>
    </choice>
    <pkg-ref id="$PKG_IDENTIFIER" version="$VERSION" onConclusion="none" installKBytes="$INSTALL_KBYTES">#TyperetInputMethod-component.pkg</pkg-ref>
</installer-gui-script>
DIST

mkdir -p "$OUTPUT_DIR"
rm -f "$OUTPUT_PKG"

build_args=(
  --distribution "$WORK_DIR/Distribution.xml"
  --resources "$WORK_DIR/resources"
  --package-path "$WORK_DIR"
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

if [ -n "$UPDATE_MANIFEST_OUTPUT" ]; then
  manifest_args=(
    "$ROOT_DIR/scripts/generate-update-manifest.py"
    --pkg "$OUTPUT_PKG"
    --output "$UPDATE_MANIFEST_OUTPUT"
  )
  if [ -n "$UPDATE_DOWNLOAD_URL" ]; then
    manifest_args+=(--url "$UPDATE_DOWNLOAD_URL")
  fi
  if [ -n "$UPDATE_RELEASE_NOTES" ]; then
    manifest_args+=(--release-notes "$UPDATE_RELEASE_NOTES")
  fi
  if [ -n "$UPDATE_RELEASE_NOTES_FILE" ]; then
    manifest_args+=(--release-notes-file "$UPDATE_RELEASE_NOTES_FILE")
  fi
  if [ -n "$UPDATE_RELEASE_NOTES_URL" ]; then
    manifest_args+=(--release-notes-url "$UPDATE_RELEASE_NOTES_URL")
  fi
  if [ -n "$NOTARY_PROFILE" ]; then
    manifest_args+=(--require-notarized)
  fi
  python3 "${manifest_args[@]}" >/dev/null
fi

echo "$OUTPUT_PKG"
