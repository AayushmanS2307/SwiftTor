#!/usr/bin/env bash
set -euo pipefail

# Developer ID Signing, Notarization & Stapling script for SwiftTor.
# Requires environment variables:
#   DEVELOPER_ID_APP="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE="swifttor-notary"   # created via: xcrun notarytool store-credentials

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

RAW_APP_PATH="${1:-$ROOT_DIR/build/macOS26/Release/SwiftTor-macOS26.app}"
APP_PATH="${RAW_APP_PATH%/}"

if [ ! -d "$APP_PATH" ]; then
  echo "ERROR: App bundle not found at: $APP_PATH" >&2
  exit 1
fi
case "$APP_PATH" in
  *.app) ;;
  *) echo "ERROR: Expected a .app bundle path, got: $APP_PATH" >&2; exit 1 ;;
esac

: "${DEVELOPER_ID_APP:?Set DEVELOPER_ID_APP to your Developer ID Application certificate name}"
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to your xcrun notarytool keychain profile name}"

ZIP_DIR=""
cleanup_zip() {
  if [ -n "$ZIP_DIR" ] && [ -d "$ZIP_DIR" ]; then
    rm -rf "$ZIP_DIR"
  fi
}
trap cleanup_zip EXIT

sign_extension() {
  local appex="$1"
  local name
  name="$(basename "$appex")"
  local ent=""
  case "$name" in
    SwiftTorFinderSync*.appex) ent="$ROOT_DIR/AppShell/Extensions/FinderSync/SwiftTorFinderSync.entitlements" ;;
    TorrentQuickLook*.appex)   ent="$ROOT_DIR/AppShell/Extensions/QuickLookPreview/QuickLookPreview.entitlements" ;;
    TorrentShare*.appex)       ent="$ROOT_DIR/AppShell/Extensions/ShareExtension/ShareExtension.entitlements" ;;
    SwiftTorWidgets*.appex)    ent="$ROOT_DIR/AppShell/Extensions/SwiftTorWidgets/SwiftTorWidgets.entitlements" ;;
    *)
      echo "ERROR: Unrecognized embedded extension '$name'; refusing to sign without matching entitlements." >&2
      exit 1
      ;;
  esac
  echo "  -> Signing extension $name with $(basename "$ent")..."
  codesign --force --options runtime --timestamp \
    --entitlements "$ent" \
    --sign "$DEVELOPER_ID_APP" \
    "$appex"
}

echo "1) Signing $APP_PATH inside-out with Hardened Runtime..."
PLUGINS_DIR="$APP_PATH/Contents/PlugIns"
if [ -d "$PLUGINS_DIR" ]; then
  for appex in "$PLUGINS_DIR"/*.appex; do
    [ -d "$appex" ] || continue
    sign_extension "$appex"
  done
fi

if [ "$(basename "$APP_PATH")" = "SwiftTor-AppKit.app" ]; then
  codesign --force --options runtime --timestamp \
    --sign "$DEVELOPER_ID_APP" \
    "$APP_PATH"
else
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT_DIR/AppShell/Resources/SwiftTor.entitlements" \
    --sign "$DEVELOPER_ID_APP" \
    "$APP_PATH"
fi

echo "2) Verifying signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

echo "3) Archiving for notarization..."
ZIP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/swifttor-notary.XXXXXX")"
ZIP_PATH="$ZIP_DIR/$(basename "${APP_PATH%.app}").zip"
ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"

echo "4) Submitting to Apple Notary Service..."
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait

echo "5) Stapling and validating notarization ticket..."
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"

echo "Done! Signed & notarized bundle ready at: $APP_PATH"
