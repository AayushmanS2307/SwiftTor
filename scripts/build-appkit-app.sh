#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/build/AppKit/Release/SwiftTor-AppKit.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

cd "$ROOT"
swift build -c release --product SwiftTorAppKit

BIN="$(swift build -c release --product SwiftTorAppKit --show-bin-path)/SwiftTorAppKit"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$BIN" "$MACOS_DIR/SwiftTor-AppKit"
chmod +x "$MACOS_DIR/SwiftTor-AppKit"

ICON_SRC="$ROOT/build/macOS26/Release/SwiftTor-macOS26.app/Contents/Resources/AppIcon.icns"
if [[ ! -f "$ICON_SRC" ]]; then
  ICON_SRC="$ROOT/build/macOS15/Release/SwiftTor-macOS15.app/Contents/Resources/AppIcon.icns"
fi
if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$RES_DIR/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>SwiftTor AppKit</string>
    <key>CFBundleExecutable</key>
    <string>SwiftTor-AppKit</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.swifttor.appkit</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SwiftTor AppKit</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>SwiftTor uses the local network for peer discovery (LSD) and LAN transfers.</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>Magnet Link</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>magnet</string>
            </array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>torrent</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>BitTorrent File</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Default</string>
        </dict>
    </array>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Checking forbidden framework linkage..."
LINKED_LIBS="$(otool -L "$MACOS_DIR/SwiftTor-AppKit")"
if printf '%s\n' "$LINKED_LIBS" | grep -iE "SwiftUI|Charts|_AVKit_SwiftUI|_QuickLook_SwiftUI" >&2; then
  echo "ERROR: SwiftTor-AppKit unexpectedly linked a forbidden SwiftUI/Charts framework!" >&2
  exit 1
fi
echo "Confirmed: ZERO SwiftUI/Charts framework linkage."
echo "AppKit app bundle ready: $APP_DIR"
