#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DEST="$HOME/Library/Input Methods/TyperetInputMethod.app"
APP_BUILD="${TYPERET_IME_BUILD_DIR:-/tmp/typeret-input-method-build}/TyperetInputMethod.app"
OLD_REPO_APP_BUILD="$ROOT_DIR/build/TyperetInputMethod.app"
HITOOLBOX_PLIST="$HOME/Library/Preferences/com.apple.HIToolbox.plist"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
BACKUP_DIR="${ARTIFACT_DIR:-/tmp/typeret-ime-reset}"

# This is the only script that intentionally edits HIToolbox preferences and
# restarts TextInputMenuAgent. Do not move these operations into build/install.

if [ "${TYPERET_RESET_CONFIRM:-}" != "delete-typeret" ]; then
  echo "Refusing to reset typeret input sources without TYPERET_RESET_CONFIRM=delete-typeret." >&2
  echo "This script removes typeret from System Settings input sources." >&2
  exit 2
fi

mkdir -p "$BACKUP_DIR"

pkill -f TyperetInputMethod 2>/dev/null || true
killall imklaunchagent 2>/dev/null || true
killall TextInputMenuAgent 2>/dev/null || true

"$LSREGISTER" -u "$APP_BUILD" >/dev/null 2>&1 || true
"$LSREGISTER" -u "$OLD_REPO_APP_BUILD" >/dev/null 2>&1 || true
"$LSREGISTER" -u "$APP_DEST" >/dev/null 2>&1 || true

if [ -f "$HITOOLBOX_PLIST" ]; then
  cp "$HITOOLBOX_PLIST" "$BACKUP_DIR/com.apple.HIToolbox.before.plist"
  python3 - "$HITOOLBOX_PLIST" <<'PY'
import plistlib
import sys
from pathlib import Path

path = Path(sys.argv[1])
with path.open("rb") as f:
    data = plistlib.load(f)

def is_typeret_entry(item):
    if not isinstance(item, dict):
        return False
    values = [str(value).lower() for value in item.values()]
    return any("app.typeret.inputmethod" in value or "typeret" in value for value in values)

changed = False
for key in ("AppleEnabledInputSources", "AppleSelectedInputSources"):
    value = data.get(key)
    if isinstance(value, list):
        filtered = [item for item in value if not is_typeret_entry(item)]
        if len(filtered) != len(value):
            data[key] = filtered
            changed = True

current = data.get("AppleCurrentKeyboardLayoutInputSourceID")
if isinstance(current, str) and ("typeret" in current.lower() or "app.typeret.inputmethod" in current.lower()):
    data["AppleCurrentKeyboardLayoutInputSourceID"] = "com.apple.keylayout.ABC"
    changed = True

if changed:
    with path.open("wb") as f:
        plistlib.dump(data, f, fmt=plistlib.FMT_BINARY)
PY
fi

rm -rf "$APP_DEST"
rm -rf "$OLD_REPO_APP_BUILD"

killall cfprefsd 2>/dev/null || true
killall imklaunchagent 2>/dev/null || true
killall TextInputMenuAgent 2>/dev/null || true
killall System\ Settings 2>/dev/null || true

echo "typeret reset complete. HIToolbox backup: $BACKUP_DIR/com.apple.HIToolbox.before.plist"
