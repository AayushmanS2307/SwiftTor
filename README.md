# SwiftTor

Native Apple Silicon BitTorrent client written in pure Swift 6 with both a **SwiftUI** UI (`macOS 15+` & `macOS 26+` with customizable Liquid Glass) and a **pure AppKit** UI (zero SwiftUI linkage), plus a headless CLI (`swifttor-cli`).

## Highlights

- **Pure Swift BitTorrent engine** (`Bencode`, `TorrentCore`, `TorrentNetwork`, `TorrentEngine`):
  - HTTP/HTTPS & UDP trackers, Kademlia DHT (BEP 42/44/46), PEX, LSD, uTP/LEDBAT, MSE/PE encryption, BEP 27 private torrents, BEP 55 holepunch framing & active rendezvous initiation, magnet links (v1/v2/BEP 53), `.torrent` creator (v1/v2/hybrid).
  - Write-coalescing RAM disk cache, `pread` / `mmap` seeding reads, APFS copy-on-write clone moves, safe delete to Trash, archive auto-extraction (`.zip`/`.tar`/`.7z`/`.rar` via system `ditto` or optional Homebrew tools), SOCKS5 / Tor / I2P proxy hooks, VPN interface kill switch.
  - Automation & Remote Control: watch folder, RSS/Atom regex auto-downloader, Prowlarr/Jackett search, Cloud Debrid integration (TorBox / Real-Debrid), local REST API & Web UI (with optional PKCS#12 TLS, SSE `/api/v1/events`, Bonjour `_swifttor._tcp`, qBittorrent v2 / Transmission RPC compatibility), and macOS Keychain secret storage.
  - macOS integration: CoreSpotlight indexing, interactive completion notifications, Touch ID secret gating, thermal & battery/Low Power Mode throttling, Finder Sync, Quick Look Preview, Share Extension, and WidgetKit scaffolds.
- **Themes & Contrast** (shared across SwiftUI and AppKit):
  - 9 built-in themes: **System**, **Graphite**, **Midnight**, **OLED Black**, **Nord**, **Solarized Dark**, **Solarized Light**, **Paper**, and **Forest**.
  - Contrast presets (**Standard**, **Increased**, **High**), fine-tune slider (`0–100%`), automatic macOS Accessibility *Increase Contrast* following, custom accent override, and live WCAG contrast ratio readout.
  - Menu bar icon stays native/template while the menu bar tray popover follows the active theme.
- **Dual Native Frontends**:
  - **SwiftUI** (`SwiftTor-macOS15.app`, `SwiftTor-macOS26.app`): Native macOS SwiftUI interface (7 Settings tabs on macOS 15; 8 on macOS 26 with the **Glass** tab) with optional macOS 26 **Liquid Glass** customization (Off/Subtle/Frosted/Crystal Clear/Midnight presets, Frosted/Clear, intensity, refraction angle, tint strength & color, per-region toggles, JSON export/import).
  - **Pure AppKit** (`SwiftTor-AppKit.app`): Full feature parity (7 Settings tabs: General, Bandwidth, Network, Seeding, Automation, Appearance, Help) using AppKit (`NSOutlineView`, `NSTableView`, `NSSplitViewController`, CoreGraphics charts & piece heatmap) with **zero SwiftUI/Charts framework linkage** and solid themed surfaces (no Liquid Glass).

## Requirements

- macOS 15+ (Apple Silicon recommended; macOS 26+ for Liquid Glass enhancements)
- Swift 6.0+ / Xcode Command Line Tools (Xcode required for the SwiftUI `.xcodeproj` app shells and embedded `.appex` extensions)

## Install via Homebrew

Install prebuilt Apple Silicon (`arm64`, macOS 15+) releases from [`AayushmanS2307/homebrew-tap`](https://github.com/AayushmanS2307/homebrew-tap):

```bash
brew tap AayushmanS2307/tap

# On Homebrew 7+, trust the third-party tap before installing:
brew trust aayushmans2307/tap

# SwiftUI app (auto-selects macOS 15 build on Sequoia, macOS 26 Liquid Glass build on Tahoe+)
brew install --cask swifttor

# Pure AppKit app (single macOS 15+ binary, zero SwiftUI/Charts linkage, no Liquid Glass)
brew install --cask swifttor-appkit

# Headless CLI / daemon
brew install swifttor-cli
```

**Caveats:**
- `swifttor` and `swifttor-appkit` both install `/Applications/SwiftTor.app` and conflict with each other.
- Release binaries are currently ad-hoc signed (not Apple Developer ID notarized). If macOS Gatekeeper warns on first launch, run `xattr -cr /Applications/SwiftTor.app`.
- Embedded `.appex` extensions (Finder Sync, Quick Look, Share, Widgets) require a signed build with your own Apple Developer Team ID to activate system-wide.
- For `swifttor-cli`, pass your REST API Bearer token via `SWIFTTOR_REST_TOKEN` rather than CLI args (and prefer TLS `.p12` or Tailscale when exposing `0.0.0.0`).
- Optional tools: install `sevenzip` / `unrar` for `.7z`/`.rar` extraction or `tor` / `i2pd` for `.onion`/`.i2p` proxy routing.

## Build & Test

### Run Unit & Integration Tests
```bash
swift test
```

### Build Pure AppKit App
```bash
./scripts/build-appkit-app.sh
# Output: build/AppKit/Release/SwiftTor-AppKit.app (verified zero SwiftUI/Charts linkage)
```

### Build SwiftUI Apps (macOS 15 & macOS 26)
Unsigned / ad-hoc local builds:
```bash
./scripts/sign-and-package.sh --unsigned --all
# Outputs:
#   build/macOS15/Release/SwiftTor-macOS15.app
#   build/macOS26/Release/SwiftTor-macOS26.app
```

Signed builds (required for system-wide Finder Sync, Quick Look, Share, Widgets, App Groups, and iCloud entitlements):
```bash
./scripts/sign-and-package.sh --team <TEAM_ID> --all
```
See [docs/SIGNING_AND_EXTENSIONS.md](docs/SIGNING_AND_EXTENSIONS.md) for signing, PKCS#12 TLS, and notarization details.

### Build CLI
```bash
swift build -c release --product swifttor-cli
# Commands:
#   swifttor-cli inspect <file.torrent>
#   swifttor-cli magnet  "<magnet:?xt=urn:btih:...>"
#   swifttor-cli daemon  [port=8089] [bearer-token]   # or set SWIFTTOR_REST_TOKEN
```

## Project Layout

```text
Package.swift
Sources/
  Bencode/          Zero-dependency Bencode codec
  TorrentCore/      BitTorrent models, wire framing, piece picker, blocklist, magnet parser
  TorrentNetwork/   Trackers, DHT, LSD, TCP/uTP peers, MSE/PE, SOCKS5, port mapping
  TorrentEngine/    PieceStore, TorrentSession, ResumeStore, Keychain, REST/Web UI, stats
  SwiftTorUI/       Native SwiftUI frontend (macOS 15 & macOS 26 Liquid Glass)
  SwiftTorAppKit/   Pure AppKit frontend (zero SwiftUI linkage)
  SwiftTorCLI/      Headless CLI executable
AppShell/
  SwiftTor.xcodeproj
  SwiftTorApp/      SwiftUI app entry point
  Extensions/       FinderSync, QuickLookPreview, ShareExtension, SwiftTorWidgets
Tests/              Swift Testing suites (BencodeTests, TorrentCoreTests, TorrentEngineTests)
scripts/            Packaging, signing, notarization, and DMG scripts
docs/               Signing and extension setup guide
```

## Notes

- API keys, bearer tokens, TLS passphrases, and SOCKS5 passwords are stored in the macOS Keychain rather than plaintext settings JSON.
- Always configure a strong Bearer Token before enabling LAN access (`0.0.0.0`) on the REST API, and prefer TLS (`.p12`) or a private mesh (e.g., Tailscale) outside localhost.
- Prowlarr/Jackett, TorBox/Real-Debrid, `.7z`/`.rar` extraction, and Tor/I2P routing require your own API keys, Homebrew `7zz`/`unrar`, or local Tor/I2P daemon.

## Contributors & Credits

- **Primary Contributor (AI):** **Antigravity** (Google DeepMind) — architecture, pure Swift BitTorrent engine, SwiftUI & pure AppKit frontends, Themes & Contrast, Liquid Glass customization, security hardening, test suites, QA audits, and documentation.
- **Creator & Maintainer:** **Aayushman Singh** ([@AayushmanS2307](https://github.com/AayushmanS2307)) — product direction, feature design, live testing, bug reports, and repository maintenance.

## License

MIT License — see [LICENSE](LICENSE).
