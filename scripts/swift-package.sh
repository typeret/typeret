#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODULE_CACHE_DIR="$ROOT_DIR/.build/ModuleCache"
SWIFTPM_CACHE_DIR="$ROOT_DIR/.build/SwiftPMCache"

if [[ $# -eq 0 ]]; then
  echo "usage: $0 <swift-package-command> [arguments...]" >&2
  exit 2
fi

mkdir -p "$MODULE_CACHE_DIR" "$SWIFTPM_CACHE_DIR"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE_DIR"
export SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE_DIR"

command="$1"
shift

swiftpm_options=(--cache-path "$SWIFTPM_CACHE_DIR")
if [[ "${CODEX_SANDBOX:-}" == "seatbelt" ]]; then
  swiftpm_options+=(--disable-sandbox)
fi

exec swift "$command" "${swiftpm_options[@]}" "$@"
