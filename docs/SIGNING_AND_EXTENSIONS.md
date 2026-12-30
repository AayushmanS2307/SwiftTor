# SwiftTor Signing, Extensions & TLS Guide

This guide documents how to sign **SwiftTor** (macOS 15 & macOS 26), activate its 4 embedded `.appex` plugins and Manifest V3 browser extension, and configure optional TLS for `LocalRESTServer`.

> **Security note:** Never commit personal Apple IDs, Team IDs, signing certificates, `.key`, `.pem`, `.crt`, `.p12` files, or API tokens/passphrases. Use `scripts/sign-and-package.sh --help` for the safe signing wrapper.

---

## 1. Targets & Bundle Identifiers

### macOS App (`AppShell/SwiftTor.xcodeproj`)

| Target / Product | Bundle Identifier | Min OS | Entitlements File |
| --- | --- | --- | --- |
| `SwiftTor-macOS15` | `com.swifttor.app.macos15` | macOS 15.0 | `AppShell/Resources/SwiftTor.entitlements` |
| `SwiftTor-macOS26` | `com.swifttor.app.macos26` | macOS 26.0 | `AppShell/Resources/SwiftTor.entitlements` |
| `SwiftTorFinderSync-macOS15` / `-macOS26` | `com.swifttor.app.macos{15,26}.findersync` | 15.0 / 26.0 | `AppShell/Extensions/FinderSync/SwiftTorFinderSync.entitlements` |
| `TorrentQuickLook-macOS15` / `-macOS26` | `com.swifttor.app.macos{15,26}.quicklookpreview` | 15.0 / 26.0 | `AppShell/Extensions/QuickLookPreview/QuickLookPreview.entitlements` |
| `TorrentShare-macOS15` / `-macOS26` | `com.swifttor.app.macos{15,26}.shareextension` | 15.0 / 26.0 | `AppShell/Extensions/ShareExtension/ShareExtension.entitlements` |
| `SwiftTorWidgets-macOS15` / `-macOS26` | `com.swifttor.app.macos{15,26}.swifttorwidgets` | 15.0 / 26.0 | `AppShell/Extensions/SwiftTorWidgets/SwiftTorWidgets.entitlements` |

All 4 extensions are already wired into the `Embed Foundation Extensions` build phase and embedded under `Contents/PlugIns/`. Currently the Xcode project uses ad-hoc signing (`CODE_SIGN_IDENTITY = "-"`) with no Team ID or App Group / iCloud KV entitlement.

The pure AppKit frontend (`SwiftTor-AppKit.app`, bundle ID `com.swifttor.appkit`, built via `scripts/build-appkit-app.sh`) is a standalone SwiftPM executable bundle with no embedded `.appex` plugins and no SwiftUI/Charts linkage.

---

## 2. Signing & Entitlements Setup (macOS + 4 `.appex` Plugins)

### Step 1: Select Your Signing Team in Xcode

1. Open `AppShell/SwiftTor.xcodeproj` in Xcode (Xcode 26/27+).
2. Confirm your Apple account is added in **Xcode → Settings → Accounts** and note your 10-character **Team ID** (also visible at <https://developer.apple.com/account> → *Membership details*).
3. Select the project root in the Navigator and, for **every** target you plan to build (`SwiftTor-macOS15` or `SwiftTor-macOS26`, plus its 4 matching `.appex` targets):
   - Open **Signing & Capabilities**.
   - Check **Automatically manage signing** and pick your **Team**.
   - If your team already owns a conflicting identifier, change the host bundle ID prefix consistently across the host app and all 4 embedded extensions (extensions **must** share the host app's reverse-DNS prefix).

### Step 2: Add the App Group Entitlement (`group.com.swifttor.shared`)

1. Under **Signing & Capabilities** on the host app **and** all 4 extension targets, click **+ Capability → App Groups**.
2. Add and check `group.com.swifttor.shared`. (If using a Personal Team or custom prefix, use `group.<your-prefix>.swifttor.shared` consistently across all targets.)
3. This adds the following key to each `.entitlements` file:

```xml
<key>com.apple.security.application-groups</key>
<array>
    <string>group.com.swifttor.shared</string>
</array>
```

> **Codebase wiring status:** `TorrentManager.swift` already writes `finder-badges.json` and `widget-status.json` to both `Application Support/SwiftTor/` and the App Group container (`group.com.swifttor.shared`) when available, and syncs `restPort`, `restUseTLS`, and `restToken` to `UserDefaults(suiteName: "group.com.swifttor.shared")`. `SwiftTorFinderSync.swift` and `SwiftTorWidgets.swift` already check the App Group container first (falling back to `Application Support/SwiftTor/`), and widget intents honor `restPort`, `restUseTLS`, and `Authorization: Bearer <token>`.
>
> **Security note for signed builds:** Before distributing signed builds with authenticated widget actions enabled, migrate `restToken` from App Group `UserDefaults` to a shared Keychain access group.

### Step 3: Enable iCloud Key-Value Store (`CloudSyncManager`)

`CloudSyncManager` (`Sources/TorrentEngine/CloudSyncManager.swift`) checks `FileManager.default.ubiquityIdentityToken != nil` and writes to `NSUbiquitousKeyValueStore.default`. Without this entitlement, iCloud sync gracefully no-ops.

1. On `SwiftTor-macOS15` and/or `SwiftTor-macOS26` in **Signing & Capabilities**, click **+ Capability → iCloud**.
2. Check **Key-value storage**.
3. Xcode adds (requires a paid Apple Developer Program membership):

```xml
<key>com.apple.developer.ubiquity-kvstore-identifier</key>
<string>$(TeamIdentifierPrefix)$(CFBundleIdentifier)</string>
```

If syncing settings across both `macos15` and `macos26`, set the same explicit identifier string on all participating targets (e.g., `$(TeamIdentifierPrefix)com.swifttor.shared`).

### Step 4: Build & Verify via `scripts/sign-and-package.sh`

```bash
# Signed build (all macOS targets) using Xcode automatic signing:
./scripts/sign-and-package.sh --team <TEAM_ID> --all

# Signed macOS 26 build with an explicit identity:
DEVELOPMENT_TEAM=<TEAM_ID> ./scripts/sign-and-package.sh --macos26 --identity "Developer ID Application"

# Unsigned / ad-hoc local build (no Team ID invented or bypassed):
./scripts/sign-and-package.sh --unsigned --macos26

# Validate arguments without building:
./scripts/sign-and-package.sh --dry-run --team <TEAM_ID> --all
```

For full **Developer ID** distribution with Hardened Runtime, notarization, and stapling, run [`scripts/release-notarize.sh`](../scripts/release-notarize.sh) after setting `DEVELOPER_ID_APP` and storing credentials via `xcrun notarytool store-credentials`.

### Step 5: Activate & Verify the 4 macOS `.appex` Plugins

After installing the signed `.app` into `/Applications` and launching it once so `pluginkit` registers its embedded extensions:

```bash
# Inspect registered SwiftTor extensions:
pluginkit -m -v -D | grep -i swifttor
```

1. **Finder Sync (`SwiftTorFinderSync`, `com.apple.FinderSync`)**
   - Go to **System Settings → General → Login Items & Extensions → Finder Extensions** (or **Extensions → Finder**) and toggle **SwiftTor Finder Badges** ON.
   - Displays `downloading`, `seeding`, and `paused` badges in `~/Downloads` (plus parent directories reported in `finder-badges.json`, up to 16 watched folders), using `group.com.swifttor.shared` when signed with the App Group entitlement.
2. **Quick Look Preview (`TorrentQuickLook`, `com.apple.quicklook.preview`)**
   - Declared for UTType `org.bittorrent.torrent`.
   - Enable under **System Settings → General → Login Items & Extensions → Quick Look**.
   - Select any `.torrent` file in Finder and press **Space** to preview name, info hash, size, piece geometry, privacy flag, up to 10 trackers, and up to 100 files (files larger than 16 MiB display a limit notice instead of loading into memory).
3. **Share Extension (`TorrentShare`, `com.apple.share-services`)**
   - Enable under **System Settings → General → Login Items & Extensions → Sharing** (**Send to SwiftTor**).
   - `Info.plist` declares both `NSExtensionActivationSupportsWebURLWithMaxCount = 5` and `NSExtensionActivationSupportsFileWithMaxCount = 5`. `TorrentShareViewController.swift` accepts `magnet:` URLs, `.torrent` file URLs, `org.bittorrent.torrent` file representations (copied with a 16 MiB cap and 1-hour temp cleanup), and plain-text `magnet:` links, forwarding directly to the enclosing SwiftTor `.app` bundle via `NSWorkspace.shared.open(_:withApplicationAt:configuration:completionHandler:)`.
4. **Widgets & Controls (`SwiftTorWidgets`, `com.apple.widgetkit-extension`)**
   - Open **Notification Center / Edit Widgets** (macOS 15+) and search for **SwiftTor Speeds** (`systemSmall`, `systemMedium`).
   - On macOS 26+, **Control Center** also exposes **SwiftTor Turtle Mode** (`com.swifttor.control.turtle`) and **SwiftTor Pause All** (`com.swifttor.control.pauseall`) `ControlWidget` buttons.

If an extension does not appear after replacing an unsigned build, reset registration and relaunch the app:

```bash
pluginkit -r /Applications/SwiftTor-macOS26.app/Contents/PlugIns/*.appex
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/SwiftTor-macOS26.app
```

---

## 3. Loading the Manifest V3 Browser Extension (`AppShell/BrowserExtension/`)

The extension ships as unpacked Manifest V3 files (v1.1.0):

- `manifest.json` — MV3, permissions `contextMenus`, `storage`, `activeTab`, `host_permissions`: `["http://127.0.0.1/*", "https://127.0.0.1/*"]`
- `background.js` — adds a **"Download with SwiftTor"** right-click link context menu posting `{ uri }` to `http(s)://127.0.0.1:<port>/api/v1/magnets`
- `popup.html` / `popup.js` — lets you set the REST API port (default `8089`), optional Bearer token, **Use HTTPS / TLS** toggle (`useTLS`), and send a pasted `magnet:` link

### Chrome, Brave, Arc, Edge, and Chromium Browsers

1. Open `chrome://extensions` (or `brave://extensions`, `edge://extensions`).
2. Enable **Developer mode** (top-right toggle).
3. Click **Load unpacked** and select `AppShell/BrowserExtension/`.
4. Click the SwiftTor Bridge toolbar icon, confirm the REST API port (default `8089`), and paste your Bearer token if authentication is enabled in SwiftTor **Settings → Automation**.
5. Right-click any `magnet:` link and choose **Download with SwiftTor**.

### Firefox & Safari Notes

- **Firefox:** MV3 works for temporary loading via `about:debugging#/runtime/this-firefox` → **Load Temporary Add-on** → `manifest.json`, though Firefox prefers `background.scripts` alongside/instead of `service_worker` for persistent packaging.
- **Safari:** Convert into a signed Safari Web Extension target using:
  ```bash
  xcrun safari-web-extension-converter AppShell/BrowserExtension
  ```
  then sign the generated macOS host app + extension with your Team ID.
- **HTTPS / TLS:** The extension already includes `"https://127.0.0.1/*"` in `host_permissions` and a **Use HTTPS / TLS** checkbox in the popup. Enable it to match `EngineSettings.restUseTLS` (for self-signed certs, trust the certificate in Keychain Access or use Tailscale HTTPS).

---

## 4. Optional Self-Signed TLS / `.p12` Setup for `LocalRESTServer`

`LocalRESTServer` listens on `127.0.0.1:8089` by default and refuses LAN binding (`0.0.0.0`) unless a non-empty Bearer token is configured. TLS settings (`EngineSettings.restUseTLS`, `restTLSCertPath`, `restTLSPassphrase` — passphrase stored in macOS Keychain via `MacKeychain`) accept a PKCS#12 (`.p12`) identity bundle.

### Generate a Local Development `.p12` Certificate

Run `./scripts/sign-and-package.sh --tls-cert-help` at any time to print these commands. They are **never** run automatically and certificates are **never** auto-trusted:

```bash
mkdir -p "$HOME/.config/swifttor/tls"
chmod 700 "$HOME/.config/swifttor/tls"

# Replace 192.168.1.50 with your Mac's LAN IP (or omit it for loopback-only testing)
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
  -sha256 -days 365 -nodes \
  -keyout "$HOME/.config/swifttor/tls/swifttor-dev.key" \
  -out "$HOME/.config/swifttor/tls/swifttor-dev.crt" \
  -subj "/CN=SwiftTor Local Dev" \
  -addext "subjectAltName=DNS:localhost,IP:127.0.0.1,IP:192.168.1.50" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth"

# Prompts interactively for an export passphrase (keep it out of shell history)
openssl pkcs12 -export \
  -inkey "$HOME/.config/swifttor/tls/swifttor-dev.key" \
  -in "$HOME/.config/swifttor/tls/swifttor-dev.crt" \
  -out "$HOME/.config/swifttor/tls/swifttor-dev.p12"

chmod 600 "$HOME/.config/swifttor/tls/swifttor-dev.key" \
          "$HOME/.config/swifttor/tls/swifttor-dev.p12"
```

### Manual Trust (Only If You Choose Self-Signed HTTPS)

- **macOS:** Double-click `swifttor-dev.crt` to import it into **Keychain Access** (`login` keychain), open **Trust**, and set **Secure Sockets Layer (SSL)** to *Always Trust* (or delete it afterward).
- In SwiftTor **Settings → Automation**, enable TLS, set the `.p12` path, and enter the export passphrase (saved in macOS Keychain, not plaintext `settings.json`).

### Recommended Alternative: Tailscale (Zero Self-Signed Certs)

For remote access from another Mac or browser outside your LAN, **Tailscale** avoids manual cert generation and trust altogether:

1. Install Tailscale on your Mac and client device.
2. Enable **LAN Access** in SwiftTor **Settings → Automation** with a strong Bearer token (still required — `LocalRESTServer` refuses unauthenticated non-loopback exposure).
3. Connect directly to your Mac's Tailscale IP (`http://100.x.y.z:8089`) — all traffic is already WireGuard-encrypted end-to-end.
4. Optionally enable **Tailscale HTTPS** (`tailscale serve https / http://127.0.0.1:8089`) to terminate real Let's Encrypt TLS on `https://<mac>.<tailnet>.ts.net` with zero self-signed trust warnings in browsers.

### REST / SSE Endpoints Quick Reference

When authentication is configured, send `Authorization: Bearer <token>` on `/api/*` requests (never pass tokens in query strings):

- `GET /api/v1/torrents`, `GET /api/v1/torrents/<hex>`, `GET /api/v1/events` (SSE stream, ~1s ticks)
- `POST /api/v1/magnets`, `POST /api/v1/torrents/upload` (base64 JSON or raw `.torrent` bytes)
- `POST /api/v1/torrents/<hex>/{pause,resume,remove,recheck,file-priority,override}`
- `POST /api/v1/pause-all`, `POST /api/v1/resume-all`, `POST /api/v1/toggle-turtle`, `POST /api/v1/limits`
- `GET` / `POST /api/v1/glass` (sync `LiquidGlassConfig` including `tintHex`)
