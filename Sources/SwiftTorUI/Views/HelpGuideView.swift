import SwiftUI

/// Comprehensive, searchable reference guide explaining every feature, visual indicator,
/// status dot, flag, setting, automation tool, and shortcut in SwiftTor.
public struct HelpGuideView: View {
    public let embeddedInSettings: Bool

    @State private var searchQuery: String = ""
    @State private var selectedSection: HelpSection? = nil

    public init(embeddedInSettings: Bool = false) {
        self.embeddedInSettings = embeddedInSettings
    }

    private var filteredSections: [HelpSection] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = selectedSection.map { [$0] } ?? HelpSection.allCases
        guard !q.isEmpty else { return base }
        return base.filter { section in
            section.title.lowercased().contains(q)
                || section.summary.lowercased().contains(q)
                || section.entries.contains { entry in
                    entry.title.lowercased().contains(q)
                        || entry.detail.lowercased().contains(q)
                        || (entry.usage?.lowercased().contains(q) ?? false)
                        || (entry.badgeText?.lowercased().contains(q) ?? false)
                        || entry.keywords.contains { $0.lowercased().contains(q) }
                }
        }
    }

    private func filteredEntries(in section: HelpSection) -> [HelpEntry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return section.entries }
        if section.title.lowercased().contains(q) || section.summary.lowercased().contains(q) {
            return section.entries
        }
        return section.entries.filter { entry in
            entry.title.lowercased().contains(q)
                || entry.detail.lowercased().contains(q)
                || (entry.usage?.lowercased().contains(q) ?? false)
                || (entry.badgeText?.lowercased().contains(q) ?? false)
                || entry.keywords.contains { $0.lowercased().contains(q) }
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            sectionFilterStrip
            Divider()

            if filteredSections.isEmpty {
                ContentUnavailableView(
                    "No Matching Topics",
                    systemImage: "magnifyingglass",
                    description: Text("Try searching for \"dot\", \"turtle\", \"VPN\", \"piece\", \"RSS\", or a shortcut.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(filteredSections) { section in
                            sectionCard(section)
                        }
                    }
                    .padding(embeddedInSettings ? 12 : 16)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(
            minWidth: embeddedInSettings ? nil : 520,
            idealWidth: embeddedInSettings ? nil : 740,
            minHeight: embeddedInSettings ? nil : 440,
            idealHeight: embeddedInSettings ? nil : 660
        )
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.circle.fill")
                    .font(embeddedInSettings ? .title3 : .title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SwiftTor Help & Feature Guide")
                        .font(embeddedInSettings ? .subheadline.weight(.semibold) : .headline)
                    Text("Every indicator, color dot, control, setting, and shortcut explained • Build \(PlatformStyle.buildChannelLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Search features, dots, flags, settings, shortcuts…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(.horizontal, embeddedInSettings ? 12 : 16)
        .padding(.vertical, 10)
    }

    private var sectionFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                filterChip(title: "All Topics", icon: "list.bullet", isSelected: selectedSection == nil) {
                    selectedSection = nil
                }
                ForEach(HelpSection.allCases) { section in
                    filterChip(title: section.shortTitle, icon: section.systemImage, isSelected: selectedSection == section) {
                        selectedSection = (selectedSection == section ? nil : section)
                    }
                }
            }
            .padding(.horizontal, embeddedInSettings ? 12 : 16)
            .padding(.vertical, 8)
        }
    }

    private func filterChip(title: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .background(
                    isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func sectionCard(_ section: HelpSection) -> some View {
        let entries = filteredEntries(in: section)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: section.systemImage)
                    .foregroundStyle(.tint)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(section.title)
                        .font(.subheadline.weight(.semibold))
                    Text(section.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    entryRow(entry)
                    if index < entries.count - 1 {
                        Divider().opacity(0.45)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)
    }

    private func entryRow(_ entry: HelpEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            entryGlyph(entry.glyph)
                .frame(width: 28, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let badge = entry.badgeText {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(entry.badgeColor ?? .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background((entry.badgeColor ?? .secondary).opacity(0.14), in: Capsule())
                    }
                }

                Text(entry.detail)
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)

                if let usage = entry.usage {
                    HStack(alignment: .top, spacing: 4) {
                        Text("Usage:")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(usage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func entryGlyph(_ glyph: HelpGlyph) -> some View {
        switch glyph {
        case .symbol(let name, let color):
            Image(systemName: name)
                .font(.callout)
                .foregroundStyle(color)
        case .dot(let color):
            Circle()
                .fill(color)
                .frame(width: 11, height: 11)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                .padding(.top, 3)
        case .square(let color):
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 13, height: 13)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                .padding(.top, 2)
        case .keycap(let text):
            Text(text)
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(.primary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                .fixedSize()
        case .badge(let text, let color):
            Text(text)
                .font(.system(size: 9, weight: .bold).monospaced())
                .foregroundStyle(color)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule())
                .fixedSize()
        }
    }
}

// MARK: - Help Content Catalog

private enum HelpGlyph: Hashable {
    case symbol(String, Color)
    case dot(Color)
    case square(Color)
    case keycap(String)
    case badge(String, Color)
}

private struct HelpEntry: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let usage: String?
    let glyph: HelpGlyph
    let badgeText: String?
    let badgeColor: Color?
    let keywords: [String]

    init(
        _ id: String,
        title: String,
        detail: String,
        usage: String? = nil,
        glyph: HelpGlyph,
        badgeText: String? = nil,
        badgeColor: Color? = nil,
        keywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.usage = usage
        self.glyph = glyph
        self.badgeText = badgeText
        self.badgeColor = badgeColor
        self.keywords = keywords
    }
}

private enum HelpSection: String, CaseIterable, Identifiable {
    case indicators
    case pillAndMenuBar
    case torrentRows
    case mainWindow
    case inspectorTabs
    case peerFlagsAndPieces
    case settingsReference
    case automationAndTools
    case shortcuts
    case troubleshooting

    var id: String { rawValue }

    var title: String {
        switch self {
        case .indicators: "Status Dots & Color Indicators"
        case .pillAndMenuBar: "Download Speed Pill & Menu Bar Extra"
        case .torrentRows: "Torrent Row Icons, Badges & Metrics"
        case .mainWindow: "Main Window, Sidebar & Toolbar"
        case .inspectorTabs: "Inspector Tabs (Right Pane)"
        case .peerFlagsAndPieces: "Peer Flags & Piece Heatmap Legend"
        case .settingsReference: "Settings Reference (All Tabs)"
        case .automationAndTools: "Automation, Diagnostics & Companion Tools"
        case .shortcuts: "Keyboard Shortcuts"
        case .troubleshooting: "Quick Troubleshooting"
        }
    }

    var shortTitle: String {
        switch self {
        case .indicators: "Dots & Colors"
        case .pillAndMenuBar: "Speed Pill & Menu Bar"
        case .torrentRows: "Torrent Rows"
        case .mainWindow: "Toolbar & Sidebar"
        case .inspectorTabs: "Inspector"
        case .peerFlagsAndPieces: "Peers & Pieces"
        case .settingsReference: "Settings"
        case .automationAndTools: "Automation & Tools"
        case .shortcuts: "Shortcuts"
        case .troubleshooting: "Troubleshooting"
        }
    }

    var systemImage: String {
        switch self {
        case .indicators: "circle.fill"
        case .pillAndMenuBar: "speedometer"
        case .torrentRows: "list.bullet.rectangle"
        case .mainWindow: "sidebar.left"
        case .inspectorTabs: "sidebar.right"
        case .peerFlagsAndPieces: "square.grid.3x3"
        case .settingsReference: "gearshape"
        case .automationAndTools: "sparkles"
        case .shortcuts: "keyboard"
        case .troubleshooting: "wrench.and.screwdriver"
        }
    }

    var summary: String {
        switch self {
        case .indicators:
            "Color-coded dots and icons showing port mapping, VPN kill-switch health, Turtle Mode, and download states."
        case .pillAndMenuBar:
            "Live throughput monitor, quick speed-cap editor, and background status controls in the sidebar and macOS menu bar."
        case .torrentRows:
            "How to read every icon, pill badge, speed counter, seed/peer ratio, and ETA inside the main torrent list."
        case .mainWindow:
            "Navigation filters, categories, drag-and-drop import, toolbar actions, and right-click context menus."
        case .inspectorTabs:
            "Detailed per-torrent views for overview stats, hierarchical files, connected peers, trackers, and piece map."
        case .peerFlagsAndPieces:
            "Exact meanings of peer letter flags (D, U, I, i) and piece completion heatmap colors."
        case .settingsReference:
            "Explanation of every option across General, Bandwidth, Network, Seeding, Automation, Appearance, Glass (macOS 26), and Help tabs."
        case .automationAndTools:
            "RSS auto-downloader, Diagnostics Console, Watch Folder, post-completion scripts, REST/Web UI, and streaming."
        case .shortcuts:
            "Fast keyboard navigation for adding magnets, running commands, and opening logs or Help."
        case .troubleshooting:
            "Common causes and fixes for stalled downloads, unmapped ports, slow speeds, or full-disk warnings."
        }
    }

    var entries: [HelpEntry] {
        switch self {
        case .indicators:
            return [
                HelpEntry(
                    "dot-orange",
                    title: "Orange / Amber Dot (Speed Pill)",
                    detail: "No VPN interface is bound, and automatic UPnP / NAT-PMP port mapping is not active (either disabled or your router did not grant a port map). Outbound downloads still work, though external peers may not initiate incoming connections.",
                    usage: "Hover over the dot for the exact status string (e.g., \"Unmapped / Local\" or \"Mapping Off\"). Enable UPnP/NAT-PMP in Settings → Network or forward your Listen Port on your router to turn it green.",
                    glyph: .dot(.orange),
                    badgeText: "Unmapped / Local",
                    badgeColor: .orange,
                    keywords: ["yellow", "amber", "orange", "dot", "port", "upnp", "nat-pmp", "unmapped"]
                ),
                HelpEntry(
                    "dot-green",
                    title: "Green Dot (Speed Pill)",
                    detail: "Either your bound VPN interface (e.g., utun*) is up and healthy, or UPnP / NAT-PMP successfully mapped your listening port for incoming peers.",
                    usage: "Hover over the dot to see the active VPN interface name and/or mapped external port number.",
                    glyph: .dot(.green),
                    badgeText: "Connectable / VPN OK",
                    badgeColor: .green,
                    keywords: ["green", "dot", "connectable", "vpn", "mapped"]
                ),
                HelpEntry(
                    "dot-red",
                    title: "Red Dot (Speed Pill)",
                    detail: "VPN Kill Switch engaged: you bound SwiftTor to a specific network interface (Settings → Network → Bind Interface), and that interface went offline.",
                    usage: "Traffic is blocked so your real IP is not exposed. Reconnect your VPN (or switch Bind Interface back to \"Any Interface\" if intentional).",
                    glyph: .dot(.red),
                    badgeText: "Kill Switch",
                    badgeColor: .red,
                    keywords: ["red", "dot", "kill switch", "offline", "vpn", "utun"]
                ),
                HelpEntry(
                    "turtle-indicator",
                    title: "Orange Tortoise Icon (Turtle Mode)",
                    detail: "Alternative speed limits (Turtle Mode) are active — toggled manually, triggered by your Turtle schedule, or auto-enabled by macOS Low Power Mode.",
                    usage: "Click the Turtle icon in the toolbar, Speed Pill popup, or Menu Bar popover to switch immediately back to normal speed caps.",
                    glyph: .symbol("tortoise.fill", .orange),
                    badgeText: "Alt Speeds",
                    badgeColor: .orange,
                    keywords: ["turtle", "tortoise", "alt", "throttle", "slow", "schedule", "low power"]
                ),
                HelpEntry(
                    "log-levels",
                    title: "Diagnostics Log Levels",
                    detail: "In Diagnostics & Activity Log, INFO (gray) records normal events, WARNING (orange) highlights recoverable issues like unmapped ports or tracker timeouts, and ERROR (red) marks failures such as I/O errors or rejected handshakes.",
                    usage: "Filter by Level or Category in the Diagnostics sheet to quickly spot why a torrent or tracker stopped.",
                    glyph: .symbol("exclamationmark.triangle.fill", .orange),
                    keywords: ["warning", "info", "error", "log", "diagnostics"]
                ),
                HelpEntry(
                    "crash-banner",
                    title: "Unclean Shutdown Notice",
                    detail: "Shown at the top of Diagnostics if SwiftTor closed unexpectedly during the last session.",
                    usage: "Right-click any active torrent and choose \"Force Recheck\" if you want to verify on-disk pieces against SHA-1/SHA-256 hashes.",
                    glyph: .symbol("arrow.clockwise.circle.fill", .orange),
                    keywords: ["crash", "recovery", "shutdown", "recheck"]
                )
            ]

        case .pillAndMenuBar:
            return [
                HelpEntry(
                    "speed-pill",
                    title: "Bottom-Left Download Speed Pill",
                    detail: "Shows live aggregate download (↓ blue) and upload (↑ green) speeds, the connectability/VPN status dot, build target label (macOS 15 or macOS 26), Turtle Mode indicator, and expand chevron.",
                    usage: "Click anywhere on the pill to open or close the Download Speeds popup directly above the pill (constrained inside the sidebar so it never overlaps your torrent list).",
                    glyph: .symbol("capsule.fill", .blue),
                    keywords: ["pill", "bottom left", "click", "speed", "popup", "download", "upload"]
                ),
                HelpEntry(
                    "speed-popup",
                    title: "Download Speeds Popup Panel",
                    detail: "Displays a live rolling Swift Charts throughput graph (blue area/line = download, green line = upload), exact rates, active download count, total connected peers, External IP readout, Thermal state indicator (shown when above Nominal), Shutdown Timer menu, inline KB/s cap inputs, and a Turtle Mode toggle.",
                    usage: "Enter 0 for unlimited speed. When Turtle Mode is enabled, the inline inputs edit your Alternative (Alt) limits; otherwise they edit Normal limits. Use Shutdown Timer to pause & quit automatically after 30 min, 1 hr, or 2 hrs.",
                    glyph: .symbol("chart.xyaxis.line", .blue),
                    keywords: ["popup", "graph", "chart", "cap", "limit", "unlimited", "inline", "external ip", "thermal", "timer", "shutdown"]
                ),
                HelpEntry(
                    "menubar-extra",
                    title: "macOS Menu Bar Speed Monitor",
                    detail: "Shows a native template status icon (arrow, filled arrow while downloading, or tortoise when Turtle Mode is active) plus live compact ↓ download speed (or ↑ upload speed when purely seeding) in the top-right macOS menu bar. The menu bar icon stays unthemed while the popover tray adopts your active theme.",
                    usage: "Click to view the top 4 torrents with progress bars, toggle Turtle Mode, Pause/Resume All, Add Magnet from clipboard, open the main window, open Help, or Quit. Hide/show it in Settings → General.",
                    glyph: .symbol("menubar.arrow.down.rectangle", .primary),
                    keywords: ["menu bar", "extra", "top right", "status bar", "popover"]
                ),
                HelpEntry(
                    "menubar-help",
                    title: "Help Menu & Standalone Help Window",
                    detail: "This guide is available both inside Settings → Help and from the macOS menu bar under Help → SwiftTor Help & Feature Guide (as well as the Help button inside the Menu Bar Extra popover).",
                    usage: "Press ⌘? anytime to open the searchable Help window alongside your main torrent list.",
                    glyph: .symbol("questionmark.circle", .accentColor),
                    keywords: ["help", "guide", "manual", "docs", "question"]
                ),
                HelpEntry(
                    "dock-badge",
                    title: "Dock Icon Badge & Progress Bar",
                    detail: "Displays the count of active downloads on the SwiftTor Dock icon along with a visual aggregate progress bar during transfers.",
                    usage: "Let SwiftTor run in the background and glance at the Dock to track overall completion without reopening the window.",
                    glyph: .symbol("app.badge.fill", .red),
                    keywords: ["dock", "badge", "progress", "icon"]
                )
            ]

        case .torrentRows:
            return [
                HelpEntry(
                    "state-downloading",
                    title: "Downloading State",
                    detail: "Blue filled down-arrow icon and blue progress bar: actively receiving verified pieces from peers or WebSeeds.",
                    usage: "Check the right side of the row for ↓ rate, ↑ rate, connected seeds/peers, and estimated time remaining (ETA).",
                    glyph: .symbol("arrow.down.circle.fill", .blue),
                    keywords: ["downloading", "blue", "arrow", "progress"]
                ),
                HelpEntry(
                    "state-seeding",
                    title: "Seeding / Completed State",
                    detail: "Green up-arrow icon means all wanted pieces are complete and you are uploading to peers. Green checkmark means completed and idle/stopped (e.g., ratio or time stop rule reached).",
                    usage: "Adjust auto-stop rules globally in Settings → Seeding or per torrent via right-click → Options & Trackers….",
                    glyph: .symbol("arrow.up.circle.fill", .green),
                    keywords: ["seeding", "completed", "green", "checkmark", "upload", "ratio"]
                ),
                HelpEntry(
                    "state-paused",
                    title: "Paused State",
                    detail: "Gray pause icon and gray progress bar: peer connections are disconnected and trackers have been sent a stopped event.",
                    usage: "Right-click → Resume (or press Resume All in the toolbar) to continue from fast-resume state without re-downloading.",
                    glyph: .symbol("pause.circle.fill", .secondary),
                    keywords: ["paused", "gray", "stopped"]
                ),
                HelpEntry(
                    "state-checking",
                    title: "Checking / Fetching Metadata",
                    detail: "Spinner icon with orange progress tint: either verifying existing files on disk (Force Recheck) or downloading torrent info metadata via BEP 9 from peers for a magnet link.",
                    usage: "Magnet links require at least one reachable peer (via tracker, DHT, PEX, or LSD) to retrieve file names and piece hashes.",
                    glyph: .symbol("arrow.triangle.2.circlepath", .orange),
                    keywords: ["checking", "fetching metadata", "magnet", "spinner", "recheck"]
                ),
                HelpEntry(
                    "state-error",
                    title: "Error State",
                    detail: "Red warning triangle and red status text explaining what went wrong (for example, disk full / ENOSPC during writes, permission error, or missing folder).",
                    usage: "Resolve the underlying issue (free space, reconnect drive, check permissions), then right-click → Resume.",
                    glyph: .symbol("exclamationmark.triangle.fill", .red),
                    keywords: ["error", "red", "enospc", "disk full", "failed"]
                ),
                HelpEntry(
                    "badge-private",
                    title: "Private Badge",
                    detail: "Marks BEP 27 private torrents (private=1 in metainfo). SwiftTor automatically disables DHT, PEX, and LSD for these torrents so you comply with private tracker rules.",
                    usage: "No action needed — tracker announcements still run normally.",
                    glyph: .badge("Private", .orange),
                    keywords: ["private", "bep 27", "dht", "pex", "lsd", "tracker"]
                ),
                HelpEntry(
                    "badge-seq",
                    title: "Seq (Sequential) Badge",
                    detail: "Pieces are requested in order from start to finish instead of rarest-first (optionally prioritizing the first & last pieces for video headers/indexes).",
                    usage: "Best for previewing or streaming media while downloading. Toggle in Add Torrent or Inspector → Overview → Piece Strategy.",
                    glyph: .badge("Seq", .purple),
                    keywords: ["seq", "sequential", "stream", "video", "rarest"]
                ),
                HelpEntry(
                    "seeds-peers-eta",
                    title: "Category Pill, Seeds/Peers & ETA",
                    detail: "The gray pill shows the assigned category (e.g., General). Numbers like \"3/12\" mean 3 connected seeds out of 12 total connected peers. ETA estimates time remaining at current download speed (shows \"—\" when idle or complete).",
                    usage: "Hover over the seeds/peers counter for a tooltip, or open Inspector → Peers for per-peer breakdowns.",
                    glyph: .symbol("person.2.fill", .secondary),
                    keywords: ["seeds", "peers", "ratio", "eta", "category"]
                )
            ]

        case .mainWindow:
            return [
                HelpEntry(
                    "sidebar-filters",
                    title: "Sidebar Library Filters & Categories",
                    detail: "Smart filters (All Torrents, Downloading, Seeding, Completed, Paused, Tracker Error, Error) show live counts. Categories let you slice your list by assigned group; click an active category again to clear it.",
                    usage: "Use Tracker Error to isolate torrents with failing/timed-out trackers. Use the toolbar Search field to filter by torrent name, or press ⌘K for the Command Palette to jump straight to any torrent.",
                    glyph: .symbol("tray.full", .accentColor),
                    keywords: ["sidebar", "filter", "category", "search", "library", "tracker error"]
                ),
                HelpEntry(
                    "drag-drop",
                    title: "Drag-and-Drop & Deep Links",
                    detail: "Drop .torrent files, URLs, or magnet text straight onto the torrent list window. Clicking magnet: links in browsers or opening .torrent files from Finder also routes directly into SwiftTor.",
                    usage: "Adding a .torrent opens the preview sheet where you can choose destination, category, strategy, and skip unwanted files. Low free space shows a red warning but does not block adding.",
                    glyph: .symbol("arrow.down.doc.fill", .accentColor),
                    keywords: ["drag", "drop", "magnet", "url", "import", "low storage", "warning"]
                ),
                HelpEntry(
                    "toolbar-actions",
                    title: "Top Toolbar Controls",
                    detail: "Quick access to: Add Torrent File (+), Add Magnet, Create .torrent, RSS Auto-Downloader, Tools & Search (puzzle icon: Prowlarr/Jackett, Direct/Metalink, Cloud Debrid, Cross-Seed & Config), Diagnostics & Activity Log, Turtle Mode toggle, Resume All, Pause All, and Toggle Right Inspector.",
                    usage: "Hover over any toolbar icon to see its tooltip and shortcut. On narrow windows, extra buttons tuck cleanly into the overflow menu.",
                    glyph: .symbol("square.grid.2x2", .primary),
                    keywords: ["toolbar", "plus", "create", "rss", "tools", "puzzle", "search", "diagnostics", "pause all", "resume all", "inspector"]
                ),
                HelpEntry(
                    "context-menu",
                    title: "Right-Click Torrent Context Menu",
                    detail: "Provides Resume/Pause, Options & Trackers…, Queue Position (Move Up/Down/Top/Bottom), Force Recheck, Re-announce Trackers, Extract Archives, Check Cloud Debrid Cache, Reveal in Finder, Copy Magnet Link, and Remove… (Move to Trash or Delete Files depending on Settings → General).",
                    usage: "Use Options & Trackers… to rename display title, edit tags, set per-torrent caps/ratio overrides, replace tracker URLs, or move downloaded files to a new folder (APFS copy-on-write when enabled).",
                    glyph: .symbol("cursorarrow.click.2", .secondary),
                    keywords: ["context menu", "right click", "queue", "move storage", "recheck", "extract", "debrid", "trash", "remove", "delete"]
                )
            ]

        case .inspectorTabs:
            return [
                HelpEntry(
                    "tab-overview",
                    title: "Overview Tab",
                    detail: "Live per-torrent speed chart, info-hash, save path, total/downloaded/uploaded bytes, share ratio, piece count/size, connected/known peers, availability, privacy status, comment, Piece Strategy picker, and quick action buttons (Reveal in Finder, Copy Magnet, Options…, Extract).",
                    usage: "Resizes responsively on narrow panes without crushing the summary card or buttons. Switch between Rarest First and Sequential anytime, or click Extract to unpack archives inside the torrent folder.",
                    glyph: .symbol("info.circle", .blue),
                    keywords: ["overview", "availability", "hash", "strategy", "rarest", "sequential", "chart", "extract"]
                ),
                HelpEntry(
                    "tab-files",
                    title: "Files Tab (Hierarchical Tree, Regex & AirPlay)",
                    detail: "Shows single- or multi-file torrents as a collapsible folder tree with plain-text or .* Regular Expression filtering, per-file progress bars, priority checkboxes (Skip, Normal, High), and built-in Play (AVPlayer + AirPlay) / IINA / VLC streaming controls.",
                    usage: "Toggle .* beside the filter box to match paths with regex (e.g., \\.mkv$). Uncheck files you don't want to save disk space. Click Play to preview completed files or live-stream active downloads with AirPlay, or press Spacebar for Quick Look.",
                    glyph: .symbol("folder", .blue),
                    keywords: ["files", "tree", "priority", "skip", "high", "regex", "quick look", "play", "airplay", "stream", "iina", "vlc"]
                ),
                HelpEntry(
                    "tab-peers",
                    title: "Peers Tab",
                    detail: "Lists each connected peer's IP:port, client software name, completion %, ↓/↑ rates, letter flags, and discovery source (Tracker, DHT, PEX, LSD, Incoming, WebSeed, etc.).",
                    usage: "Useful for checking whether peers are choking you, what speeds each peer provides, and which discovery method found them.",
                    glyph: .symbol("person.2", .blue),
                    keywords: ["peers", "ip", "client", "source", "rate"]
                ),
                HelpEntry(
                    "tab-trackers",
                    title: "Trackers Tab",
                    detail: "Displays tracker tier, URL, color-coded status message (red on errors), live Reannounce countdown, seeder count, and leecher count for every HTTP/HTTPS and UDP tracker attached to the torrent.",
                    usage: "Click \"Re-announce All\" to immediately query all trackers again without waiting for the announce countdown. When 2+ torrents are selected, click \"Trackers…\" in the bulk action bar to batch-replace a tracker substring, add a tracker, or remove a tracker across all selected torrents.",
                    glyph: .symbol("antenna.radiowaves.left.and.right", .blue),
                    keywords: ["trackers", "tier", "re-announce", "reannounce", "countdown", "error", "udp", "http", "seeders", "leechers", "bulk", "replace", "batch"]
                ),
                HelpEntry(
                    "tab-pieces",
                    title: "Pieces Tab (Heatmap)",
                    detail: "High-speed Canvas heatmap rendering every piece in the torrent (thousands at 60 fps) with live Complete, In Progress, Missing, and Skipped counts, completion percentage, and VoiceOver progress summaries.",
                    usage: "Verify piece distribution at a glance — ideal in Sequential mode to confirm the front of a video is filling in steadily.",
                    glyph: .symbol("square.grid.3x3", .green),
                    keywords: ["pieces", "heatmap", "canvas", "voiceover"]
                )
            ]

        case .peerFlagsAndPieces:
            return [
                HelpEntry(
                    "flag-D",
                    title: "Peer Flag: D (Downloading)",
                    detail: "The remote peer has unchoked you, so you are allowed to request blocks and download from them.",
                    usage: "If you see no \"D\" flags, peers are currently choking you (common right after joining a swarm or when you have little to upload).",
                    glyph: .badge("D", .blue),
                    keywords: ["flag", "D", "unchoked", "downloading", "choke"]
                ),
                HelpEntry(
                    "flag-U",
                    title: "Peer Flag: U (Uploading)",
                    detail: "You have unchoked this peer and they are interested in pieces you have — actively eligible for uploading.",
                    usage: "Tit-for-tat unchokes your fastest uploaders periodically plus one optimistic unchoke slot.",
                    glyph: .badge("U", .green),
                    keywords: ["flag", "U", "uploading", "unchoke"]
                ),
                HelpEntry(
                    "flag-I",
                    title: "Peer Flag: I (We Are Interested)",
                    detail: "You want at least one piece that this remote peer possesses.",
                    usage: "Once paired with \"D\", block requests flow immediately.",
                    glyph: .badge("I", .purple),
                    keywords: ["flag", "I", "interested"]
                ),
                HelpEntry(
                    "flag-i",
                    title: "Peer Flag: i (Peer Is Interested)",
                    detail: "The remote peer wants at least one piece that you already have.",
                    usage: "Once paired with \"U\", you upload pieces to them.",
                    glyph: .badge("i", .orange),
                    keywords: ["flag", "i", "peer interested"]
                ),
                HelpEntry(
                    "flag-P",
                    title: "Peer Flag: P (BEP 21 Partial / Upload-Only Seed)",
                    detail: "Remote peer signaled upload_only=1 (it completed its wanted files and is seeding only). SwiftTor also advertises upload_only=1 when seeding.",
                    glyph: .badge("P", .teal),
                    keywords: ["flag", "P", "partial", "upload_only", "bep 21"]
                ),
                HelpEntry(
                    "flag-H",
                    title: "Peer Flag: H / h (BEP 55 NAT Holepunching)",
                    detail: "H = connected via active BEP 55 NAT holepunch relay; h = peer supports ut_holepunch rendezvous negotiation for traversing NAT/firewalls.",
                    glyph: .badge("H", .indigo),
                    keywords: ["flag", "H", "h", "holepunch", "bep 55", "nat"]
                ),
                HelpEntry(
                    "piece-complete",
                    title: "Piece Color: Green (Complete)",
                    detail: "All blocks of this piece have been downloaded and passed SHA-1 / SHA-256 integrity verification on disk.",
                    glyph: .square(.green),
                    keywords: ["piece", "green", "complete", "verified"]
                ),
                HelpEntry(
                    "piece-progress",
                    title: "Piece Color: Orange (In Progress)",
                    detail: "At least one 16 KiB block of this piece is currently in flight or buffered awaiting verification.",
                    glyph: .square(.orange),
                    keywords: ["piece", "orange", "in progress", "partial"]
                ),
                HelpEntry(
                    "piece-missing",
                    title: "Piece Color: Medium Gray (Missing)",
                    detail: "Wanted piece that has not started downloading yet.",
                    glyph: .square(Color.secondary.opacity(0.28)),
                    keywords: ["piece", "gray", "missing", "wanted"]
                ),
                HelpEntry(
                    "piece-skipped",
                    title: "Piece Color: Faint Gray (Skipped)",
                    detail: "Belongs strictly to files marked Skip in the Files tab; it will not be downloaded (boundary pieces shared with wanted files are still fetched).",
                    glyph: .square(Color.secondary.opacity(0.10)),
                    keywords: ["piece", "skipped", "faint", "boundary"]
                )
            ]

        case .settingsReference:
            return [
                HelpEntry(
                    "set-general",
                    title: "General Tab",
                    detail: "Default Download Folder, Move Completed Downloads (+ optional category subfolder), safe delete to macOS Trash, APFS copy-on-write clone when moving, optional Unwanted Files subfolder, First & Last Piece Priority for Sequential mode, Prevent Mac Sleep while downloading, Throttle on Low Power Mode, Apple Silicon Thermal throttling, Pause on Battery, macOS Quarantine tagging, Completion Notifications (+ interactive Reveal/Play/Stop Seeding buttons), CoreSpotlight Indexing (⌘Space), Touch ID lock for tokens & secrets, Menu Bar Speed Monitor toggle, Target Build label, Check for Updates… button, Export Support Bundle… (redacted JSON with zero Keychain secrets), and Restore Backup menu (rolling last 5 settings snapshots).",
                    usage: "Move Completed keeps active transfers in your staging folder and moves finished files cleanly once complete (zero extra disk blocks on the same APFS volume with clonefile).",
                    glyph: .symbol("gearshape", .secondary),
                    keywords: ["settings", "general", "storage", "trash", "apfs", "clone", "unwanted", "battery", "sleep", "low power", "thermal", "quarantine", "spotlight", "touchid", "notifications", "updates", "support bundle", "backup", "restore", "first last piece", "build"]
                ),
                HelpEntry(
                    "set-bandwidth",
                    title: "Bandwidth Tab",
                    detail: "Normal Download/Upload caps (KB/s, 0 = unlimited), Max Peers per Torrent (10–200), RAM write-coalescing Disk Cache (0–1024 MB), optional mmap read-only seeding path, Alternative Speed Limits (Turtle Mode) caps, manual Turtle toggle, weekly day-of-week Turtle schedule (Sun–Sat toggles + Start/End hour), and Monthly Data Quota (GB, 0 = disabled) that auto-pauses all active transfers if combined monthly download + upload hits the cap.",
                    usage: "Increasing RAM Disk Cache coalesces verified pieces in memory before writing to SSD. Inline speed controls in the bottom-left Speed Pill popup stay synced with these limits.",
                    glyph: .symbol("speedometer", .blue),
                    keywords: ["settings", "bandwidth", "limit", "cap", "unlimited", "turtle", "schedule", "weekly", "days", "quota", "data cap", "monthly", "peers", "cache", "ram", "mmap", "disk"]
                ),
                HelpEntry(
                    "set-network",
                    title: "Network Tab",
                    detail: "Listen Port (default 51413), Auto Port Mapping (UPnP / NAT-PMP), Active BEP 55 holepunch initiation, uTP / LEDBAT UDP transport (BEP 29), Bind Interface (VPN Kill Switch), Protocol Encryption (MSE/PE mode), Run Port & Kill-Switch Check button, DHT / BEP 42 DHT Security (anti-Sybil) / PEX / LSD toggles, opt-in Anti-Leech bad-client filter, IP Blocklist import (P2P/PGP), Offline GeoIP CSV, SOCKS5 Proxy host/port, and Privacy Tracker Tunneling ports for Tor SOCKS5 (.onion, default 9050) and I2P HTTP proxy (.i2p, default 4444).",
                    usage: "Pick your VPN's utun* interface in Bind Interface to enforce a hard kill switch, then click \"Run Port & Kill-Switch Check\" to inspect external IP, bound-interface status, and local port-mapping health. .onion and .i2p tracker announces strictly tunnel through localhost proxies and never leak to clearnet. Private torrents always force DHT/PEX/LSD off.",
                    glyph: .symbol("network", .green),
                    keywords: ["settings", "network", "listen port", "upnp", "utp", "vpn", "kill switch", "check", "reachability", "mse", "encryption", "dht", "bep 42", "anti-leech", "pex", "lsd", "blocklist", "socks5", "geoip"]
                ),
                HelpEntry(
                    "set-seeding",
                    title: "Seeding Tab",
                    detail: "Queue limits (Max active downloads & uploads), Super-Seeding mode (BEP 16 for initial release seeding), Stop seeding at target Share Ratio (0.5–10.0), Stop seeding after time limit (15 min to 7 days), When Seeding Goal Reached action (Pause Torrent, Remove keeping files, Tag \"seeded\" & pause, or Move to Archive Folder & pause), and per-category Save Path / Ratio templates.",
                    usage: "Per-torrent ratio overrides in Options & Trackers… take precedence over the global stop rule.",
                    glyph: .symbol("arrow.up.circle", .green),
                    keywords: ["settings", "seeding", "queue", "super-seed", "ratio", "time limit", "archive", "goal", "tag", "remove", "template"]
                ),
                HelpEntry(
                    "set-automation",
                    title: "Automation Tab",
                    detail: "Watch Folder auto-import, Auto-delete imported .torrent files, Auto-extract completed archives (.zip/.tar/.7z/.rar), Sleep Mac when all downloads complete, Prowlarr/Jackett URL & API Key, Cloud Debrid provider (TorBox/Real-Debrid) & API Key, Post-Completion Hook script, Default Trackers + Auto-fetch URL, Local REST API & upgraded glass-styled Web UI (real-time SSE /api/v1/events with 2s polling fallback, search/filter, .torrent upload, per-torrent pause/resume/recheck/delete, Turtle Mode, and global limits), richer /api/v1/* endpoints (detail, /api/v1/torrents/upload, remove with keep/delete files, recheck, file-priority, override, limits, and /api/v1/glass sync), qBittorrent v2 (/api/v2/* with per-hash pause/resume and multipart .torrent upload) / Transmission RPC compatibility, optional TLS via PKCS#12 (.p12) identity, Allow LAN Access (0.0.0.0 + Bonjour _swifttor._tcp + Bearer token required), full Remote Thin-Client Mode (multiple saved Daemon Profiles, Bonjour auto-discovery, live SSE with polling fallback, .torrent drag-and-drop/upload, detail inspector, global limits, and Pull/Push Glass sync), and readouts for FoundationModels & active Network Transport.",
                    usage: "API keys, tokens, TLS passphrases, and SOCKS5 passwords are stored securely in macOS Keychain (never plaintext in settings.json or iCloud KV sync). REST enforces constant-time Bearer token matching, loopback Host DNS-rebinding protection, CSP/X-Frame-Options/nosniff headers, and safe local-only SSDP discovery. For headless swifttor-cli daemon runs, pass the token via SWIFTTOR_REST_TOKEN. Always set a strong Bearer Token before enabling LAN Access; enable TLS with a valid .p12 certificate when exposing outside localhost (or use Tailscale).",
                    glyph: .symbol("sparkles", .purple),
                    keywords: ["settings", "automation", "watch folder", "auto-extract", "script", "hook", "prowlarr", "jackett", "debrid", "torbox", "real-debrid", "default trackers", "auto-fetch", "rest api", "sse", "events", "upload", "web ui", "tls", "p12", "https", "lan", "bonjour", "keychain", "thin client", "daemon", "profiles", "bearer", "qbittorrent", "foundationmodels"]
                ),
                HelpEntry(
                    "set-appearance",
                    title: "Appearance Tab (Themes & Contrast)",
                    detail: "Switch between 9 built-in themes (System, Graphite, Midnight, OLED Black, Nord, Solarized Dark, Solarized Light, Paper, Forest), pick a Contrast Preset (Standard, Increased, High), fine-tune Border & Text Contrast from 0–100%, automatically follow macOS Accessibility \"Increase Contrast\", override the accent color, and check the live WCAG text contrast ratio directly in the preview card.",
                    usage: "Works across both the pure AppKit build and the SwiftUI builds (macOS 15 & macOS 26). High contrast strengthens card borders, progress tracks, badge outlines, and secondary label legibility. The menu bar icon stays native/template while the popover tray is themed edge-to-edge.",
                    glyph: .symbol("paintpalette", .pink),
                    keywords: ["theme", "themes", "contrast", "high contrast", "wcag", "oled", "midnight", "graphite", "nord", "solarized", "paper", "forest", "accent", "appearance", "dark", "light", "accessibility"]
                ),
                HelpEntry(
                    "set-glass",
                    title: "Liquid Glass Tab (macOS 26 Build Only)",
                    detail: "Customize Tahoe Liquid Glass live: one-tap Presets (Off, Subtle, Frosted, Crystal Clear, Midnight), Master Enable toggle, Frosted vs. Clear style picker, Intensity slider (0–100%), Refraction Angle slider (0–360° directional specular sheen and rim lighting), Tint slider (0–100% optical tint), Custom Tint Color picker with \"Use System Accent\" reset, JSON preset Export/Import, Whole App full-window translucent glass toggle, and per-region toggles (Sidebar, Top Toolbar & Titlebar, Torrent List/Table, Inspector, Speed Pill & Popup, Menu Bar Extra, Sheets & Panels). Also exposed via GET/POST /api/v1/glass.",
                    usage: "Pick a preset for instant tuned styling or fine-tune sliders and color tint manually. Automatically falls back to accessible solid surfaces when Reduce Transparency or Increase Contrast is enabled in macOS Accessibility settings.",
                    glyph: .symbol("sparkles.rectangle.stack", .cyan),
                    keywords: ["liquid glass", "preset", "export", "import", "json", "subtle", "frosted", "crystal clear", "midnight", "clear", "intensity", "refraction", "angle", "tint", "color", "picker", "hex", "accent", "whole app", "transparency", "macos 26", "tahoe", "region", "sidebar", "toolbar", "titlebar"]
                ),
                HelpEntry(
                    "set-help",
                    title: "Help Tab (You Are Here)",
                    detail: "Searchable in-app documentation covering every feature, indicator, color dot, flag, and setting. Also accessible independently via macOS Menu Bar → Help → SwiftTor Help & Feature Guide (⌘?).",
                    glyph: .symbol("questionmark.circle", .accentColor),
                    keywords: ["settings", "help"]
                )
            ]

        case .automationAndTools:
            return [
                HelpEntry(
                    "tool-rss",
                    title: "RSS / Atom Auto-Downloader",
                    detail: "Monitors RSS/Atom feeds every 15 minutes (or on-demand with \"Poll Now\"), matches titles with Include/Exclude regex rules, deduplicates seen items, assigns a category, and logs matched history.",
                    usage: "Open from the toolbar RSS button, File menu, or Command Palette (⌘K). Test regexes with specific patterns like \"Ubuntu.*ISO\".",
                    glyph: .symbol("dot.radiowaves.up.forward", .orange),
                    keywords: ["rss", "atom", "feed", "regex", "auto", "poll"]
                ),
                HelpEntry(
                    "tool-diagnostics",
                    title: "Diagnostics & Activity Log",
                    detail: "Shows DHT node count, UPnP/NAT-PMP port-mapping status, banned IP count, peak ↓/↑ speeds, Today/Week/Month/Lifetime bandwidth totals, daily bar chart, crash-recovery notice, filterable live activity logs, and one-click Export Support Bundle (redacted JSON with zero Keychain secrets). Settings also auto-keep 5 rolling redacted backups under Application Support/SwiftTor/Backups/.",
                    usage: "Open via toolbar stethoscope icon, File menu, or ⌘⌥L whenever a torrent stalls or a tracker returns an error.",
                    glyph: .symbol("stethoscope", .teal),
                    keywords: ["diagnostics", "log", "dht", "stats", "banned", "lifetime", "daily", "weekly", "monthly", "support bundle", "backup", "restore", "export"]
                ),
                HelpEntry(
                    "tool-creator",
                    title: ".torrent Creator",
                    detail: "Builds v1, v2, or hybrid .torrent metainfo files from any local file or folder with auto piece sizing up to 128 MiB (for multi-TB datasets), trackers, comment, and optional private flag.",
                    usage: "Click the document-plus icon in the toolbar or run \"Create .torrent File…\" from the Command Palette.",
                    glyph: .symbol("doc.badge.plus", .blue),
                    keywords: ["create", "creator", "v1", "v2", "hybrid", "make torrent", "128"]
                ),
                HelpEntry(
                    "tool-webui",
                    title: "Local REST API, SSE, Web UI & Remote Thin-Client Mode",
                    detail: "Upgraded glass-styled web dashboard and API companion (/api/v1/* including real-time SSE /api/v1/events, .torrent upload, detail, recheck, file-priority, override, remove, global limits, and /api/v1/glass; /api/v2/* with per-hash pause/resume and multipart .torrent upload; /transmission/rpc), with optional PKCS#12 (.p12) TLS. Toggle \"Allow LAN Access (0.0.0.0)\" (Bearer token required) to advertise via Bonjour (_swifttor._tcp). In Remote Thin-Client Mode, SwiftTor.app auto-discovers LAN daemons via Bonjour, streams live SSE updates (with 2s polling fallback), uploads .torrent files or magnets, adjusts global speed limits and Turtle Mode, inspects remote files/priorities/peers/trackers/overrides, force-rechecks or deletes remote files, and pulls/pushes Liquid Glass settings.",
                    usage: "Enable REST API in Settings → Automation, set a Bearer Token, optionally attach a .p12 certificate for HTTPS, and click \"Open Web UI in Browser\" — or click \"Scan LAN\" under Remote Thin-Client Mode to connect to a headless swifttor-cli daemon or another Mac.",
                    glyph: .symbol("globe", .blue),
                    keywords: ["web ui", "rest", "api", "sse", "events", "upload", "tls", "https", "p12", "browser", "remote", "tailscale", "lan", "bonjour", "token", "pause", "resume", "remove", "recheck", "limits", "thin client", "daemon", "glass"]
                ),
                HelpEntry(
                    "tool-intents",
                    title: "Shortcuts, Embedded Extensions, Widgets & CLI",
                    detail: "Includes App Intents / Shortcuts, embedded macOS app extensions (FinderSync badges, QuickLookPreview .torrent Spacebar inspector, ShareExtension for web URLs and .torrent files, and WidgetKit desktop speeds + macOS 26 Control Center Turtle/Pause buttons — all wired to shared App Group group.com.swifttor.shared with REST port/TLS/Bearer sync), Manifest V3 Browser Extension (HTTP + optional HTTPS/TLS), Menu Bar drag-and-drop (.torrent / magnet:), scripts/build-dmg.sh installer builder, and swifttor-cli (inspect, magnet, daemon [port] [token]).",
                    usage: "Chrome/Brave/Arc: Load unpacked AppShell/BrowserExtension/ (toggle \"Use HTTPS / TLS\" when TLS is enabled). Run ./scripts/build-dmg.sh --all to create drag-to-Applications .dmg installers. Sign with your Apple team to activate Finder Sync, Quick Look, Share, and WidgetKit extensions system-wide.",
                    glyph: .symbol("wand.and.stars", .purple),
                    keywords: ["shortcuts", "app intents", "focus", "quick look", "share", "finder sync", "widget", "control center", "app group", "browser", "chrome", "extension", "tls", "https", "menu bar drop", "dmg", "cli", "daemon", "headless"]
                ),
                HelpEntry(
                    "tool-low-storage",
                    title: "Non-Blocking Low-Storage Handling",
                    detail: "SwiftTor warns you in red inside Add Torrent when reported free space is smaller than selected bytes, but does not block adding (allowing selective file downloads and APFS sparse/purgeable space).",
                    usage: "If the drive genuinely runs out of space mid-download (ENOSPC), the torrent pauses safely in Error state so you can free space and resume.",
                    glyph: .symbol("internaldrive", .secondary),
                    keywords: ["storage", "disk space", "low space", "enospc", "sparse", "apfs"]
                ),
                HelpEntry(
                    "tool-ecosystem",
                    title: "Search, Cloud, Direct/Metalink & Cross-Seed Tools",
                    detail: "Toolbar puzzle icon opens Prowlarr/Jackett API search, 4-segment HTTP/HTTPS/FTP direct downloader (+ Metalink parser), TorBox/Real-Debrid cache check, zero-space APFS clonefile cross-seed matcher, public tracker list auto-fetch, declarative JSON/YAML config export/import, and iCloud KV sync.",
                    usage: "Configure API keys in Settings → Automation. Use qBittorrent WebAPI v2 (/api/v2/*) or Transmission RPC (/transmission/rpc) on the REST API port to connect Sonarr, Radarr, Prowlarr, Autobrr, or cross-seed.",
                    glyph: .symbol("puzzlepiece.extension", .accentColor),
                    keywords: ["prowlarr", "jackett", "sonarr", "radarr", "autobrr", "debrid", "torbox", "real-debrid", "cross-seed", "metalink", "direct", "yaml", "icloud", "rpc", "qbittorrent"]
                ),
                HelpEntry(
                    "tool-media-airplay",
                    title: "Embedded Media Preview, AirPlay & Archive Auto-Extract",
                    detail: "Click Play in Inspector → Files to preview local files or stream active downloads via AVPlayer with an AirPlay route picker. LocalStreamingServer auto-serves sibling .srt/.vtt subtitles (/subtitle/<hash>/<idx>.vtt, converting SRT → WebVTT on the fly) and exports #EXTM3U playlists (/playlist/<hash>.m3u) for VLC/IINA. Auto-extract validates archive paths against Zip-Slip traversal before unpacking .zip/.tar/.tgz/.tbz2/.txz natively, .7z via Homebrew 7zz (sevenzip), and compatible .rar archives via bsdtar/unrar.",
                    usage: "Also use the Shutdown Timer inside the Speed Pill popup to pause & quit automatically after 30 min, 1 hr, or 2 hrs.",
                    glyph: .symbol("play.rectangle.fill", .blue),
                    keywords: ["player", "avplayer", "airplay", "stream", "srt", "vtt", "subtitles", "m3u", "playlist", "vlc", "iina", "extract", "zip", "tar", "rar", "7z", "7zz", "timer", "shutdown"]
                ),
                HelpEntry(
                    "tool-bep-hygiene",
                    title: "BEP 21/40/42/44/46/47/53/55 & Swarm Hygiene",
                    detail: "Includes DHT Security (BEP 42), Canonical Peer Priority (BEP 40), live Partial Seed signaling (BEP 21 upload_only), DHT arbitrary/mutable items (BEP 44/46), padding/executable attrs (BEP 47), magnet select-only & exact length (BEP 53/xl=), active NAT holepunching (BEP 55 ut_holepunch), .onion/.i2p proxy tunneling (start local tor/i2pd daemons via Homebrew), opt-in anti-leech filtering, safe delete to macOS Trash, Gatekeeper quarantine tagging, RAM disk cache, optional mmap reads, and Apple Silicon thermal throttling.",
                    glyph: .symbol("shield.checkered", .green),
                    keywords: ["bep 42", "bep 40", "bep 21", "bep 44", "bep 46", "bep 47", "bep 53", "bep 55", "holepunch", "onion", "tor", "i2p", "i2pd", "anti-leech", "trash", "quarantine", "cache", "mmap", "thermal", "external ip", "regex"]
                )
            ]

        case .shortcuts:
            return [
                HelpEntry("sc-open", title: "Open .torrent File", detail: "Opens the file picker to import one or more .torrent files.", glyph: .keycap("⌘O"), keywords: ["shortcut", "open", "file"]),
                HelpEntry("sc-magnet", title: "Add Magnet Link…", detail: "Opens the Add Magnet sheet (auto-fills if a magnet link is on your clipboard).", glyph: .keycap("⌘M"), keywords: ["shortcut", "magnet"]),
                HelpEntry("sc-magnet-clip", title: "Add Magnet from Clipboard", detail: "Immediately adds a magnet link from your clipboard without opening the sheet.", glyph: .keycap("⇧⌘M"), keywords: ["shortcut", "clipboard", "magnet"]),
                HelpEntry("sc-palette", title: "Command Palette…", detail: "Fuzzy-search any torrent or run quick actions (Turtle Mode, Pause/Resume All, RSS, Diagnostics, Inspector).", glyph: .keycap("⌘K"), keywords: ["shortcut", "command", "palette", "jump"]),
                HelpEntry("sc-diag", title: "Diagnostics & Activity Log", detail: "Opens the live health stats, bandwidth totals, and filterable activity log.", glyph: .keycap("⌥⌘L"), keywords: ["shortcut", "diagnostics", "log"]),
                HelpEntry("sc-undo", title: "Undo", detail: "Reverts recent removable or priority changes in your torrent queue.", glyph: .keycap("⌘Z"), keywords: ["shortcut", "undo"]),
                HelpEntry("sc-settings", title: "Settings", detail: "Opens SwiftTor Settings (General, Bandwidth, Network, Seeding, Automation, Appearance, Glass on macOS 26, and Help).", glyph: .keycap("⌘,"), keywords: ["shortcut", "settings", "preferences", "appearance", "theme", "glass"]),
                HelpEntry("sc-help", title: "SwiftTor Help & Feature Guide", detail: "Opens this searchable Help guide in a standalone window from the macOS Help menu.", glyph: .keycap("⌘?"), keywords: ["shortcut", "help", "guide"]),
                HelpEntry("sc-ql", title: "Quick Look File Preview", detail: "Press Space on a selected file in Inspector → Files to preview it with Quick Look.", glyph: .keycap("Space"), keywords: ["shortcut", "space", "quick look", "preview"])
            ]

        case .troubleshooting:
            return [
                HelpEntry(
                    "tr-orange-dot",
                    title: "Orange Dot / Slow Incoming Peers",
                    detail: "Check Settings → Network → Auto port mapping (UPnP / NAT-PMP). Some routers/CGNAT ISPs block UPnP — outbound transfers still work, and DHT/PEX/LSD continue finding peers.",
                    usage: "Open Diagnostics to see the exact UPnP/NAT-PMP response message.",
                    glyph: .dot(.orange),
                    keywords: ["troubleshoot", "orange", "cgnat", "router", "port", "slow"]
                ),
                HelpEntry(
                    "tr-stalled-magnet",
                    title: "Magnet Stuck on \"Fetching metadata…\"",
                    detail: "Ensure DHT is enabled (for public magnets), check that your VPN kill switch dot isn't red, and verify trackers aren't failing in the Trackers tab or Diagnostics log.",
                    usage: "Add extra healthy trackers via right-click → Options & Trackers… or Settings → Automation → Default trackers.",
                    glyph: .symbol("hourglass", .orange),
                    keywords: ["troubleshoot", "magnet", "stuck", "metadata", "dht"]
                ),
                HelpEntry(
                    "tr-slow-speed",
                    title: "Unexpectedly Slow Speeds",
                    detail: "Confirm Turtle Mode isn't active (orange tortoise icon), check the bottom-left Speed Pill popup for an accidental KB/s cap, and verify macOS Low Power Mode or Battery pause rules in Settings → General.",
                    glyph: .symbol("tortoise.fill", .orange),
                    keywords: ["troubleshoot", "slow", "turtle", "cap", "battery", "low power"]
                ),
                HelpEntry(
                    "tr-enospc",
                    title: "Disk Full / ENOSPC Error",
                    detail: "Free up space on the target volume or move the torrent to another drive via right-click → Options & Trackers… → Storage Location → Move Now, then Resume.",
                    glyph: .symbol("externaldrive.badge.exclamationmark", .red),
                    keywords: ["troubleshoot", "disk full", "enospc", "move", "storage"]
                ),
                HelpEntry(
                    "tr-build-diff",
                    title: "macOS 15 vs. macOS 26 & Pure AppKit Builds",
                    detail: "The label in the Speed Pill and Settings → General reads LSMinimumSystemVersion from the app bundle (\"macOS 15\", \"macOS 26\", or \"macOS 15 • AppKit\"). Both SwiftUI builds render native Liquid Glass on macOS 26/27, while the Glass customization tab is exclusive to SwiftTor-macOS26.app. There is a single pure AppKit build (SwiftTor-AppKit.app, targeting macOS 15+) with solid themed surfaces, zero Liquid Glass, and zero SwiftUI/Charts linkage.",
                    glyph: .symbol("macwindow", .secondary),
                    keywords: ["macos 15", "macos 26", "appkit", "swiftui", "liquid glass", "target build", "label"]
                )
            ]
        }
    }
}
