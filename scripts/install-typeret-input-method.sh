#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_SOURCE="${TYPERET_IME_BUILD_DIR:-/tmp/typeret-input-method-build}/TyperetInputMethod.app"
OLD_REPO_APP_SOURCE="$ROOT_DIR/build/TyperetInputMethod.app"
APP_DEST="$HOME/Library/Input Methods/TyperetInputMethod.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Keep normal installs limited to replacing the app bundle and restarting the
# typeret process so code changes take effect. Do not register, enable, select, edit
# HIToolbox preferences, open System Settings, restart TextInputMenuAgent, or
# restart imklaunchagent here; those operations can duplicate or remove input
# sources and belong only to explicit setup/reset tasks.

if [ ! -d "$APP_SOURCE" ]; then
  echo "typeret build artifact is missing: $APP_SOURCE" >&2
  echo "Run 'just build-only' before installing, or use 'just build'." >&2
  exit 2
fi

mkdir -p "$(dirname "$APP_DEST")"
rm -rf "$APP_DEST"
ditto "$APP_SOURCE" "$APP_DEST"

# Keep this LaunchServices refresh. Without it, macOS can keep stale IME bundle
# metadata after a build while the input source remains enabled.
"$LSREGISTER" -u "$OLD_REPO_APP_SOURCE" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$APP_DEST" >/dev/null 2>&1 || true
rm -rf "$OLD_REPO_APP_SOURCE"

# The current macOS launcher privately excludes exit status 9 from its abnormal
# termination accounting, so SIGKILL avoids accumulating observed launcher
# strikes during planned replacement. This is current-OS behavior, not a public
# contract; the explicit relaunch below is the load-bearing guarantee.
if pgrep -x TyperetInputMethod >/dev/null 2>&1; then
  pkill -KILL -x TyperetInputMethod 2>/dev/null || true
  for _ in {1..50}; do
    if ! pgrep -x TyperetInputMethod >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
  if pgrep -x TyperetInputMethod >/dev/null 2>&1; then
    echo "Failed to stop the old TyperetInputMethod process after SIGKILL." >&2
    exit 1
  fi
fi

if ! open -n -g "$APP_DEST"; then
  echo "Failed to request launch of the installed TyperetInputMethod bundle: $APP_DEST" >&2
  exit 1
fi

for _ in {1..50}; do
  if pgrep -x TyperetInputMethod >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done

TYPERET_PIDS="$(pgrep -x TyperetInputMethod || true)"
if [ -z "$TYPERET_PIDS" ]; then
  echo "Failed to launch TyperetInputMethod from the installed bundle: $APP_DEST" >&2
  exit 1
fi

echo "TyperetInputMethod is running after install (PID(s): ${TYPERET_PIDS//$'\n'/, })."
echo "$APP_DEST"
