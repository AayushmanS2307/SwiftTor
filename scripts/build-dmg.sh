#!/usr/bin/env bash
set -euo pipefail

# Builds compressed drag-to-Applications DMG installers for SwiftTor macOS releases.
# Usage:
#   ./scripts/build-dmg.sh --macos26
#   ./scripts/build-dmg.sh --macos15
#   ./scripts/build-dmg.sh --appkit
#   ./scripts/build-dmg.sh --all

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_15=0
BUILD_26=0
BUILD_APPKIT=0
STAGE_DIR=""

cleanup_stage() {
  if [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ]; then
    rm -rf "$STAGE_DIR"
  fi
  STAGE_DIR=""
}
trap cleanup_stage EXIT

while [ "$#" -gt 0 ]; do
  case "$1" in
    --macos15) BUILD_15=1; shift ;;
    --macos26) BUILD_26=1; shift ;;
    --appkit) BUILD_APPKIT=1; shift ;;
    --all) BUILD_15=1; BUILD_26=1; shift ;;
    -h|--help)
      echo "Usage: scripts/build-dmg.sh [--macos15 | --macos26 | --appkit | --all]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$BUILD_15" -eq 0 ] && [ "$BUILD_26" -eq 0 ] && [ "$BUILD_APPKIT" -eq 0 ]; then
  BUILD_26=1
fi

package_dmg() {
  local label="$1"
  local app_path="$2"
  local dmg_path="$3"
  [ -d "$app_path" ] || { echo "ERROR: App bundle missing at $app_path (build it first)." >&2; exit 1; }

  mkdir -p "$(dirname "$dmg_path")"
  STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/swifttor-dmg.XXXXXX")"

  ditto "$app_path" "$STAGE_DIR/$(basename "$app_path")"
  ln -s /Applications "$STAGE_DIR/Applications"
  rm -f "$dmg_path"
  hdiutil create -volname "$label" -srcfolder "$STAGE_DIR" -ov -format UDZO "$dmg_path"
  cleanup_stage
  echo "Created $dmg_path ($(stat -f '%z' "$dmg_path") bytes)"
}

if [ "$BUILD_15" -eq 1 ]; then
  package_dmg "SwiftTor (macOS 15)" "$ROOT_DIR/build/macOS15/Release/SwiftTor-macOS15.app" "$ROOT_DIR/build/SwiftTor-macOS15.dmg"
fi
if [ "$BUILD_26" -eq 1 ]; then
  package_dmg "SwiftTor (macOS 26)" "$ROOT_DIR/build/macOS26/Release/SwiftTor-macOS26.app" "$ROOT_DIR/build/SwiftTor-macOS26.dmg"
fi
if [ "$BUILD_APPKIT" -eq 1 ]; then
  package_dmg "SwiftTor AppKit" "$ROOT_DIR/build/AppKit/Release/SwiftTor-AppKit.app" "$ROOT_DIR/build/SwiftTor-AppKit.dmg"
fi
