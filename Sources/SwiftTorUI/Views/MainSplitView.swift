import SwiftUI
import Charts
import UniformTypeIdentifiers
import TorrentCore
import TorrentNetwork
import TorrentEngine

public struct MainSplitView: View {
    @Bindable var manager: TorrentManager
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var showFileImporter = false
    @State private var dropTargeted = false
    @State private var pendingDeleteTorrent: TorrentSnapshot?
    @State private var showSpeedPopup = false
    @State private var showRemoteLimitsPopover = false
    @State private var showRemoteMagnetPopover = false
    @State private var remoteMagnetDraft = ""
    @State private var remoteDownLimitKBps = 0
    @State private var remoteUpLimitKBps = 0
    @State private var showBulkTrackerPopover = false
    @State private var bulkTrackerFind = ""
    @State private var bulkTrackerReplace = ""
    @State private var bulkTrackerAdd = ""

    public init(manager: TorrentManager) {
        self.manager = manager
    }

    private var themeColors: ResolvedThemeColors {
        themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 205, ideal: 230, max: 300)
                .adaptiveRegionGlass(.sidebar)
        } content: {
            torrentListPane
                .navigationSplitViewColumnWidth(min: 340, ideal: 480)
                .adaptiveRegionGlass(.torrentList)
        } detail: {
            if manager.remoteModeEnabled {
                if let detail = manager.remoteSelectedDetail {
                    RemoteTorrentDetailView(detail: detail, manager: manager)
                        .navigationSplitViewColumnWidth(min: 320, ideal: 440)
                        .adaptiveRegionGlass(.inspector)
                } else if manager.remoteSelectedID != nil {
                    ProgressView("Loading remote torrent details…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .adaptiveRegionGlass(.inspector)
                } else {
                    ContentUnavailableView(
                        "Select a Remote Torrent",
                        systemImage: "server.rack",
                        description: Text("Choose a transfer to inspect files, peers, trackers, and overrides on \(manager.settings.remoteDaemonURL).")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .adaptiveRegionGlass(.inspector)
                }
            } else if manager.inspectorVisible, let selected = manager.selectedTorrent {
                TorrentInspectorView(torrent: selected, manager: manager)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 420)
                    .adaptiveRegionGlass(.inspector)
            } else {
                ContentUnavailableView(
                    "Select a Torrent",
                    systemImage: "arrow.down.circle",
                    description: Text("Drop a .torrent file or paste a magnet link to begin.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .adaptiveRegionGlass(.inspector)
            }
        }
        .searchable(text: $manager.searchQuery, prompt: "Filter torrents…")
        .adaptiveToolbarGlass(target: .toolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showFileImporter = true
                } label: {
                    Label("Add Torrent File", systemImage: "plus")
                }
                .help("Open a .torrent file (⌘O)")

                Button {
                    manager.showMagnetSheet = true
                } label: {
                    Label("Add Magnet", systemImage: "link.badge.plus")
                }
                .help("Add a magnet link (⌘M)")

                Button {
                    manager.showCreateTorrentSheet = true
                } label: {
                    Label("Create Torrent", systemImage: "doc.badge.plus")
                }
                .help("Create a .torrent file")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    manager.showRSSSheet = true
                } label: {
                    Label("RSS", systemImage: "dot.radiowaves.up.forward")
                }
                .help("RSS / Atom auto-downloader")

                Button {
                    manager.showEcosystemSheet = true
                } label: {
                    Label("Tools & Search", systemImage: "puzzlepiece.extension")
                }
                .help("Indexer Search, Direct/Metalink, Cloud Debrid, Cross-Seed & Config")

                Button {
                    manager.showDiagnosticsSheet = true
                } label: {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
                .help("Diagnostics & Activity Log")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    manager.toggleTurtleMode()
                } label: {
                    Label(
                        "Turtle Mode",
                        systemImage: manager.settings.turtleModeEnabled ? "tortoise.fill" : "tortoise"
                    )
                }
                .tint(manager.settings.turtleModeEnabled ? themeColors.warning : .primary)
                .help("Toggle alternative speed limits")

                Button {
                    manager.resumeAll()
                } label: {
                    Label("Resume All", systemImage: "play.fill")
                }
                .help("Resume all torrents")

                Button {
                    manager.pauseAll()
                } label: {
                    Label("Pause All", systemImage: "pause.fill")
                }
                .help("Pause all torrents")
            }

            ToolbarItemGroup(placement: .automatic) {
                Button {
                    var s = manager.settings
                    s.useTableViewMode.toggle()
                    manager.applySettings(s)
                } label: {
                    Label(
                        manager.settings.useTableViewMode ? "Card View" : "Table View",
                        systemImage: manager.settings.useTableViewMode ? "list.bullet" : "tablecells"
                    )
                }
                .help("Toggle Card-Row List vs. Customizable Table View")

                Button {
                    withAnimation(.snappy(duration: 0.25)) {
                        manager.inspectorVisible.toggle()
                    }
                } label: {
                    Label("Toggle Inspector", systemImage: "sidebar.right")
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls {
                    if manager.remoteModeEnabled {
                        manager.sendRemoteTorrentUpload(url: url)
                    } else {
                        manager.presentImportSheet(for: url)
                    }
                }
            }
        }
        .sheet(item: $manager.pendingImport) { item in
            AddTorrentSheet(item: item, manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showMagnetSheet) {
            AddMagnetSheet(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showCreateTorrentSheet) {
            CreateTorrentSheet(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showDiagnosticsSheet) {
            DiagnosticsView(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showRSSSheet) {
            RSSManagerView(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showCommandPalette) {
            CommandPaletteView(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: $manager.showEcosystemSheet) {
            EcosystemToolsSheet(manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .sheet(isPresented: Binding(
            get: { manager.previewMediaURL != nil },
            set: { if !$0 { manager.previewMediaURL = nil } }
        )) {
            if let url = manager.previewMediaURL {
                MediaPreviewSheet(url: url, title: manager.previewMediaTitle)
                    .adaptiveRegionGlass(.sheetsAndPanels)
                    .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                    .adaptiveTheme(manager.settings.theme, syncAppearance: false)
            }
        }
        .sheet(item: $manager.editingOverrideTorrent) { item in
            TorrentOverridesSheet(torrent: item, manager: manager)
                .adaptiveRegionGlass(.sheetsAndPanels)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme, syncAppearance: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .swiftTorOpenTorrentRequested)) { _ in
            showFileImporter = true
        }
        .alert("SwiftTor", isPresented: Binding(
            get: { manager.lastError != nil },
            set: { if !$0 { manager.lastError = nil } }
        )) {
            Button("OK", role: .cancel) { manager.lastError = nil }
        } message: {
            Text(manager.lastError ?? "")
        }
        .confirmationDialog(
            "Remove \"\(pendingDeleteTorrent?.name ?? "")\"?",
            isPresented: Binding(
                get: { pendingDeleteTorrent != nil },
                set: { if !$0 { pendingDeleteTorrent = nil } }
            ),
            presenting: pendingDeleteTorrent
        ) { item in
            Button("Remove from List") {
                manager.remove(item.id, deleteFiles: false)
            }
            Button(manager.settings.deleteToTrash ? "Remove & Move to Trash" : "Remove & Delete Files", role: .destructive) {
                manager.remove(item.id, deleteFiles: true)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: Binding(
            get: { manager.selectedFilter },
            set: { newVal in
                if let newVal {
                    manager.selectedFilter = newVal
                    manager.selectedCategory = nil
                    manager.selectedSmartFilterID = nil
                    manager.selectedTag = nil
                }
            }
        )) {
            Section("Library") {
                ForEach(SidebarFilter.allCases) { filter in
                    HStack {
                        Label(filter.rawValue, systemImage: filter.systemImage)
                        Spacer()
                        let c = manager.count(for: filter)
                        if c > 0 {
                            Text("\(c)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tag(filter)
                }
            }

            Section("Categories") {
                ForEach(manager.categories, id: \.self) { category in
                    Button {
                        manager.selectedFilter = .all
                        manager.selectedSmartFilterID = nil
                        manager.selectedTag = nil
                        manager.selectedCategory = (manager.selectedCategory == category ? nil : category)
                    } label: {
                        HStack {
                            Label(category, systemImage: "tag")
                            Spacer()
                            if manager.selectedCategory == category {
                                Image(systemName: "checkmark")
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Pause Category") { manager.pauseCategory(category) }
                        Button("Resume Category") { manager.resumeCategory(category) }
                    }
                }
            }

            if !manager.settings.savedSmartFilters.isEmpty {
                Section("Smart Filters") {
                    ForEach(manager.settings.savedSmartFilters) { rule in
                        Button {
                            manager.selectedFilter = .all
                            manager.selectedCategory = nil
                            manager.selectedTag = nil
                            manager.selectedSmartFilterID = (manager.selectedSmartFilterID == rule.id ? nil : rule.id)
                        } label: {
                            HStack {
                                Label(rule.name, systemImage: "line.3.horizontal.decrease.circle")
                                    .lineLimit(1)
                                Spacer()
                                if manager.selectedSmartFilterID == rule.id {
                                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .help(rule.query)
                    }
                }
            }

            if !manager.allTags.isEmpty {
                Section("Tags") {
                    ForEach(manager.allTags, id: \.self) { tag in
                        Button {
                            manager.selectedFilter = .all
                            manager.selectedCategory = nil
                            manager.selectedSmartFilterID = nil
                            manager.selectedTag = (manager.selectedTag == tag ? nil : tag)
                        } label: {
                            HStack {
                                Label(tag, systemImage: "number")
                                Spacer()
                                if manager.selectedTag == tag {
                                    Image(systemName: "checkmark").font(.caption).foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if showSpeedPopup {
                    sidebarSpeedPopupPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                speedPillContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveGlassCapsule(interactive: true, target: .speedPill)
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.24)) {
                            showSpeedPopup.toggle()
                        }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(showSpeedPopup ? "Hide download speeds panel" : "Show download speeds panel")
                    .help(showSpeedPopup ? "Hide download speeds panel" : "Show download speeds panel")
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .zIndex(10)
        }
    }

    private var speedPillContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Label(TorFormat.compactSpeed(manager.globalDownloadRate), systemImage: "arrow.down")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(themeColors.download)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Label(TorFormat.compactSpeed(manager.globalUploadRate), systemImage: "arrow.up")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(themeColors.upload)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Circle()
                    .fill(connectabilityColor)
                    .frame(width: 7, height: 7)
                    .help(connectabilityTooltip)
                Text("SwiftTor • \(PlatformStyle.buildChannelLabel)")
                    .font(.caption2)
                    .foregroundStyle(themeColors.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if manager.settings.turtleModeEnabled {
                    Image(systemName: "tortoise.fill")
                        .font(.caption2)
                        .foregroundStyle(themeColors.warning)
                }
                Image(systemName: showSpeedPopup ? "chevron.down" : "chevron.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(themeColors.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    // Strictly constrained inside the sidebar column above the bottom-left pill
    // so it can never overlap the torrent list pane.
    private var sidebarSpeedPopupPanel: some View {
        let totalPeers = manager.torrents.reduce(0) { $0 + $1.connectedPeers }
        let isTurtle = manager.settings.turtleModeEnabled
        let presets: [(label: String, kbPerSec: Int64)] = [
            ("∞", 0),
            ("512K", 512),
            ("1M", 1024),
            ("5M", 5120),
            ("10M", 10240)
        ]

        let downLimitBinding = Binding<Int>(
            get: {
                let bytes = isTurtle ? manager.settings.turtleDownloadLimitBytesPerSec : manager.settings.globalDownloadLimitBytesPerSec
                return Int(bytes / 1024)
            },
            set: { kb in
                var updated = manager.settings
                let maxKB = Int64.max / 1024
                let bytes = min(maxKB, Int64(max(0, kb))) * 1024
                if isTurtle {
                    updated.turtleDownloadLimitBytesPerSec = bytes
                } else {
                    updated.globalDownloadLimitBytesPerSec = bytes
                }
                manager.applySettings(updated)
            }
        )

        let upLimitBinding = Binding<Int>(
            get: {
                let bytes = isTurtle ? manager.settings.turtleUploadLimitBytesPerSec : manager.settings.globalUploadLimitBytesPerSec
                return Int(bytes / 1024)
            },
            set: { kb in
                var updated = manager.settings
                let maxKB = Int64.max / 1024
                let bytes = min(maxKB, Int64(max(0, kb))) * 1024
                if isTurtle {
                    updated.turtleUploadLimitBytesPerSec = bytes
                } else {
                    updated.globalUploadLimitBytesPerSec = bytes
                }
                manager.applySettings(updated)
            }
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Download Speeds")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        showSpeedPopup = false
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Chart {
                ForEach(manager.globalSpeedHistory) { sample in
                    AreaMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Down", Double(sample.downloadRate) / 1024.0)
                    )
                    .foregroundStyle(themeColors.download.opacity(0.20))
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Down", Double(sample.downloadRate) / 1024.0),
                        series: .value("Series", "Down")
                    )
                    .foregroundStyle(themeColors.download)
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Up", Double(sample.uploadRate) / 1024.0),
                        series: .value("Series", "Up")
                    )
                    .foregroundStyle(themeColors.upload)
                    .interpolationMethod(.catmullRom)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 56)
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Live")
                        .font(.caption2)
                        .foregroundStyle(themeColors.secondary)
                    Spacer()
                    Text("↓ \(TorFormat.compactSpeed(manager.globalDownloadRate))")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(themeColors.download)
                    Text("↑ \(TorFormat.compactSpeed(manager.globalUploadRate))")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(themeColors.upload)
                }
                HStack {
                    Text("Active / Peers")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(manager.activeDownloadCount) dl • \(totalPeers) peers")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("External IP")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(manager.externalIPv4 ?? "Checking…")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if manager.thermalLevel != .nominal {
                    HStack {
                        Text("Thermal")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(manager.thermalLevel.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(manager.thermalLevel.shouldThrottle ? themeColors.error : themeColors.warning)
                    }
                }
                HStack {
                    Text("Shutdown Timer")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        Button("Stop & Quit in 30 min") { manager.startSessionTimer(minutes: 30) }
                        Button("Stop & Quit in 1 hr") { manager.startSessionTimer(minutes: 60) }
                        Button("Stop & Quit in 2 hrs") { manager.startSessionTimer(minutes: 120) }
                        Button("Pause All in 2 hrs") { manager.startSessionTimer(minutes: 120, quitWhenDone: false) }
                        if manager.sessionShutdownDeadline != nil {
                            Divider()
                            Button("Cancel Timer", role: .destructive) { manager.cancelSessionTimer() }
                        }
                    } label: {
                        if let dl = manager.sessionShutdownDeadline {
                            Text(dl, style: .relative)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(themeColors.warning)
                        } else {
                            Text("Off")
                                .font(.caption2)
                                .foregroundStyle(themeColors.secondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            Divider()

            // Inline speed cap adjustments (applies to Alt caps when Turtle Mode is active)
            VStack(alignment: .leading, spacing: 6) {
                Text(isTurtle ? "Alt Speed Limits (KB/s)" : "Speed Limits (KB/s)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isTurtle ? themeColors.warning : themeColors.secondary)

                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                        .font(.caption2)
                        .foregroundStyle(themeColors.download)
                        .frame(width: 12)
                    TextField("", value: downLimitBinding, format: .number, prompt: Text("0"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .controlSize(.small)
                    Text(downLimitBinding.wrappedValue == 0 ? "∞" : "KB/s")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }

                // Quick download cap presets
                HStack(spacing: 4) {
                    ForEach(presets, id: \.kbPerSec) { preset in
                        let selected = downLimitBinding.wrappedValue == Int(preset.kbPerSec)
                        Button {
                            downLimitBinding.wrappedValue = Int(preset.kbPerSec)
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 10, weight: selected ? .semibold : .regular).monospacedDigit())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 2)
                                .background(
                                    selected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "arrow.up")
                        .font(.caption2)
                        .foregroundStyle(themeColors.upload)
                        .frame(width: 12)
                    TextField("", value: upLimitBinding, format: .number, prompt: Text("0"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .controlSize(.small)
                    Text(upLimitBinding.wrappedValue == 0 ? "∞" : "KB/s")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            }

            Divider()

            Button {
                manager.toggleTurtleMode()
            } label: {
                Label(
                    isTurtle ? "Disable Turtle Mode" : "Enable Turtle Mode",
                    systemImage: isTurtle ? "tortoise.fill" : "tortoise"
                )
                .font(.caption)
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .tint(isTurtle ? .orange : .accentColor)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCardSurface(cornerRadius: 12, target: .speedPill)
    }

    // MARK: - Content Pane

    private var torrentListPane: some View {
        VStack(spacing: 0) {
            if manager.remoteModeEnabled {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        remoteStatusSummary
                        Spacer(minLength: 4)
                        remoteActionButtons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        remoteStatusSummary
                        ScrollView(.horizontal, showsIndicators: false) {
                            remoteActionButtons
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(themeColors.download.opacity(0.10))
                if let err = manager.remoteLastError {
                    HStack(spacing: 6) {
                        Image(systemName: "wifi.exclamationmark").foregroundStyle(themeColors.warning)
                        Text(err).font(.caption).foregroundStyle(themeColors.warning).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(themeColors.warning.opacity(0.10))
                }
            }

            if manager.selectedTorrentIDs.count >= 2 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text("\(manager.selectedTorrentIDs.count) selected")
                            .font(.caption.weight(.semibold))
                            .fixedSize()
                        Spacer(minLength: 4)
                        bulkActionButtons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(manager.selectedTorrentIDs.count) selected")
                            .font(.caption.weight(.semibold))
                        ScrollView(.horizontal, showsIndicators: false) {
                            bulkActionButtons
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.10))
                Divider()
            }

            ZStack {
                if manager.remoteModeEnabled {
                    if manager.remoteEntries.isEmpty {
                        ContentUnavailableView("No Remote Torrents", systemImage: "server.rack", description: Text(manager.remoteLastError ?? "Connecting to \(manager.settings.remoteDaemonURL)…"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(manager.remoteEntries, selection: Binding(
                            get: { manager.remoteSelectedID },
                            set: { manager.selectRemoteTorrent($0) }
                        )) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.name).font(.callout.weight(.medium)).lineLimit(1)
                                    Spacer()
                                    Text(TorFormat.percent(entry.progress)).font(.caption.monospacedDigit())
                                }
                                ProgressView(value: entry.progress)
                                HStack(spacing: 8) {
                                    Text("\(entry.state.capitalized) • \(entry.peers)p")
                                    Spacer()
                                    Text("↓\(TorFormat.compactSpeed(entry.downloadRate)) ↑\(TorFormat.compactSpeed(entry.uploadRate))")
                                        .monospacedDigit()
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                            .tag(entry.id)
                        }
                        .listStyle(.inset)
                    }
                } else if manager.filteredTorrents.isEmpty {
                    ContentUnavailableView {
                        Label("No Torrents", systemImage: "tray")
                    } description: {
                        Text("Drag a .torrent file here, click + to browse, or press ⌘M to add a magnet link.")
                    } actions: {
                        HStack {
                            Button("Open .torrent File…") { showFileImporter = true }
                            Button("Add Magnet…") { manager.showMagnetSheet = true }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if manager.settings.useTableViewMode {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Text("Columns:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Toggle("Peers", isOn: Binding(
                                get: { manager.settings.showPeersColumn },
                                set: { var s = manager.settings; s.showPeersColumn = $0; manager.applySettings(s) }
                            ))
                            Toggle("Ratio", isOn: Binding(
                                get: { manager.settings.showRatioColumn },
                                set: { var s = manager.settings; s.showRatioColumn = $0; manager.applySettings(s) }
                            ))
                            Toggle("ETA", isOn: Binding(
                                get: { manager.settings.showETAColumn },
                                set: { var s = manager.settings; s.showETAColumn = $0; manager.applySettings(s) }
                            ))
                            Spacer()
                        }
                        .font(.caption2)
                        .toggleStyle(.checkbox)
                        .controlSize(.mini)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        Divider()
                        Table(manager.filteredTorrents, selection: $manager.selectedTorrentIDs) {
                            TableColumn("Name") { t in
                                Text(t.name).lineLimit(1).truncationMode(.middle)
                            }
                            TableColumn("State") { t in
                                Text(t.state.displayName).font(.caption)
                            }
                            .width(96)
                            TableColumn("Progress") { t in
                                Text(TorFormat.percent(t.progress)).monospacedDigit()
                            }
                            .width(66)
                            TableColumn("↓ Speed") { t in
                                Text(TorFormat.compactSpeed(t.downloadRate)).monospacedDigit().foregroundStyle(themeColors.download)
                            }
                            .width(74)
                            TableColumn("↑ Speed") { t in
                                Text(TorFormat.compactSpeed(t.uploadRate)).monospacedDigit().foregroundStyle(themeColors.upload)
                            }
                            .width(74)
                            TableColumn("Peers") { t in
                                Text(manager.settings.showPeersColumn ? "\(t.connectedSeeds)/\(t.connectedPeers)" : "—").monospacedDigit()
                            }
                            .width(56)
                            TableColumn("Ratio") { t in
                                Text(manager.settings.showRatioColumn ? TorFormat.ratio(t.shareRatio) : "—").monospacedDigit()
                            }
                            .width(50)
                            TableColumn("ETA") { t in
                                Text(manager.settings.showETAColumn ? TorFormat.eta(t.etaSeconds) : "—").monospacedDigit()
                            }
                            .width(58)
                        }
                        .onChange(of: manager.selectedTorrentIDs) { _, newSet in
                            syncSelectedTorrent(from: newSet)
                        }
                        .contextMenu(forSelectionType: InfoHash.self) { ids in
                            if let id = ids.first, let torrent = manager.torrents.first(where: { $0.id == id }) {
                                if ids.count == 1 {
                                    torrentContextMenu(torrent)
                                } else {
                                    Button("Pause Selected (\(ids.count))") { manager.bulkPause(ids: ids) }
                                    Button("Resume Selected (\(ids.count))") { manager.bulkResume(ids: ids) }
                                    Divider()
                                    Button("Remove Selected (\(ids.count))", role: .destructive) {
                                        manager.bulkRemove(ids: ids, deleteFiles: false)
                                        manager.selectedTorrentIDs.removeAll()
                                    }
                                }
                            }
                        }
                    }
                } else {
                    List(selection: $manager.selectedTorrentIDs) {
                        ForEach(manager.filteredTorrents) { torrent in
                            TorrentRowView(torrent: torrent)
                                .tag(torrent.id)
                                .contextMenu {
                                    torrentContextMenu(torrent)
                                }
                        }
                        .onMove { from, to in
                            manager.moveQueueIndices(from: from, to: to)
                        }
                    }
                    .listStyle(.inset)
                    .onChange(of: manager.selectedTorrentIDs) { _, newSet in
                        syncSelectedTorrent(from: newSet)
                    }
                }

                if dropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.doc.fill").font(.largeTitle)
                                Text("Drop .torrent file or magnet link").font(.headline)
                            }
                            .foregroundStyle(Color.accentColor)
                        }
                        .padding(12)
                }
            }
        }
        .onDrop(of: [.fileURL, .url, .plainText], isTargeted: $dropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    @ViewBuilder
    private func torrentContextMenu(_ torrent: TorrentSnapshot) -> some View {
        if torrent.state == .paused || torrent.state == .error {
            Button("Resume") { manager.resume(torrent.id) }
        } else {
            Button("Pause") { manager.pause(torrent.id) }
        }
        Divider()
        Button("Options & Trackers…") { manager.editingOverrideTorrent = torrent }
        Menu("Queue Position") {
            Button("Move Up") { manager.moveQueue(id: torrent.id, offset: -1) }
            Button("Move Down") { manager.moveQueue(id: torrent.id, offset: 1) }
            Button("Move to Top") { manager.moveQueue(id: torrent.id, offset: -manager.torrents.count) }
            Button("Move to Bottom") { manager.moveQueue(id: torrent.id, offset: manager.torrents.count) }
        }
        Divider()
        Button("Force Recheck") { manager.recheck(torrent.id) }
        Button("Re-announce Trackers") { manager.reannounce(torrent.id) }
        Button("Extract Archives") { manager.extractArchivesNow(for: torrent) }
        Button("Check Cloud Debrid Cache") {
            manager.checkCloudDebrid(infoHashHex: torrent.id.hexString)
            manager.showEcosystemSheet = true
        }
        Divider()
        Button("Reveal in Finder") { manager.revealInFinder(torrent) }
        Button("Copy Magnet Link") { manager.copyMagnet(torrent) }
        Divider()
        Button("Remove…", role: .destructive) {
            pendingDeleteTorrent = torrent
        }
    }

    private var connectabilityColor: Color {
        if let bound = manager.settings.bindInterfaceName, !bound.isEmpty {
            return manager.isBoundInterfaceActive ? themeColors.upload : themeColors.error
        }
        return manager.isPortMapped ? themeColors.upload : themeColors.warning
    }

    private var connectabilityTooltip: String {
        if let bound = manager.settings.bindInterfaceName, !bound.isEmpty {
            return manager.isBoundInterfaceActive
                ? "VPN interface \(bound) active • \(manager.portMappingSummary)"
                : "Kill switch active: bound interface \(bound) is offline!"
        }
        return manager.portMappingSummary
    }

    private func syncSelectedTorrent(from newSet: Set<InfoHash>) {
        if let current = manager.selectedTorrentID, newSet.contains(current) {
            return
        }
        manager.selectedTorrentID = newSet.first
    }

    private var remoteStatusSummary: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(manager.remoteConnectionMode == "Live SSE" ? themeColors.upload : (manager.remoteConnectionMode.hasPrefix("Polling") ? themeColors.download : themeColors.warning))
                .frame(width: 8, height: 8)
            Text("\(manager.remoteConnectionMode) • ↓\(TorFormat.compactSpeed(manager.remoteDownRate)) ↑\(TorFormat.compactSpeed(manager.remoteUpRate))")
                .font(.caption.monospacedDigit())
                .lineLimit(1)
        }
    }

    private var remoteActionButtons: some View {
        HStack(spacing: 6) {
            Button("Magnet…") {
                remoteMagnetDraft = ""
                showRemoteMagnetPopover = true
            }
            .controlSize(.mini)
            .fixedSize()
            .popover(isPresented: $showRemoteMagnetPopover) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Send Magnet to Daemon").font(.headline)
                    TextField("magnet:?xt=urn:btih:…", text: $remoteMagnetDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 300)
                    HStack {
                        Spacer()
                        Button("Cancel") { showRemoteMagnetPopover = false }
                        Button("Send") {
                            let uri = remoteMagnetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !uri.isEmpty {
                                manager.sendRemoteAction(path: "/api/v1/magnets", body: ["uri": uri])
                            }
                            showRemoteMagnetPopover = false
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(remoteMagnetDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(12)
            }
            Button("Upload…") { showFileImporter = true }
                .controlSize(.mini)
                .fixedSize()
            Button("Limits…") {
                remoteDownLimitKBps = Int(manager.remoteGlobalDownLimit / 1024)
                remoteUpLimitKBps = Int(manager.remoteGlobalUpLimit / 1024)
                showRemoteLimitsPopover = true
            }
            .controlSize(.mini)
            .fixedSize()
            .popover(isPresented: $showRemoteLimitsPopover) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Daemon Global Speed Limits (KB/s)").font(.headline)
                    HStack {
                        Text("Download:").frame(width: 72, alignment: .leading)
                        TextField("0", value: $remoteDownLimitKBps, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                        Text("0 = unlimited").font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Upload:").frame(width: 72, alignment: .leading)
                        TextField("0", value: $remoteUpLimitKBps, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { showRemoteLimitsPopover = false }
                        Button("Apply") {
                            let maxKB = Int64.max / 1024
                            manager.setRemoteGlobalLimits(
                                downKBps: min(maxKB, Int64(max(0, remoteDownLimitKBps))),
                                upKBps: min(maxKB, Int64(max(0, remoteUpLimitKBps)))
                            )
                            showRemoteLimitsPopover = false
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
            }
            Button {
                manager.sendRemoteAction(path: "/api/v1/toggle-turtle")
            } label: {
                Image(systemName: manager.remoteTurtleMode ? "tortoise.fill" : "tortoise")
            }
            .tint(manager.remoteTurtleMode ? themeColors.warning : .primary)
            .controlSize(.mini)
            .fixedSize()
            .help("Toggle daemon Turtle Mode")
            Button("Pause") { manager.sendRemoteAction(path: "/api/v1/pause-all") }
                .controlSize(.mini)
                .fixedSize()
            Button("Resume") { manager.sendRemoteAction(path: "/api/v1/resume-all") }
                .controlSize(.mini)
                .fixedSize()
            Button("Exit") { manager.toggleRemoteThinClient(false) }
                .controlSize(.mini)
                .fixedSize()
        }
    }

    private var bulkActionButtons: some View {
        HStack(spacing: 6) {
            Button("Pause") { manager.bulkPause(ids: manager.selectedTorrentIDs) }
                .controlSize(.small)
                .fixedSize()
            Button("Resume") { manager.bulkResume(ids: manager.selectedTorrentIDs) }
                .controlSize(.small)
                .fixedSize()
            Menu("Tag") {
                ForEach(["linux", "media", "archive", "priority"], id: \.self) { t in
                    Button(t) { manager.bulkAssignTag(t, ids: manager.selectedTorrentIDs) }
                }
            }
            .controlSize(.small)
            .fixedSize()
            Button("Trackers…") {
                showBulkTrackerPopover = true
            }
            .controlSize(.small)
            .fixedSize()
            .popover(isPresented: $showBulkTrackerPopover) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Bulk Tracker Edit (\(manager.selectedTorrentIDs.count))").font(.headline)
                    TextField("Find substring (e.g. old.tracker)", text: $bulkTrackerFind)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                    TextField("Replace with (e.g. new.tracker)", text: $bulkTrackerReplace)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                    HStack {
                        Button("Replace") {
                            manager.bulkReplaceTrackers(ids: manager.selectedTorrentIDs, find: bulkTrackerFind, replaceWith: bulkTrackerReplace)
                            showBulkTrackerPopover = false
                        }
                        .disabled(bulkTrackerFind.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Divider()
                    TextField("Add tracker URL (udp://… or https://…)", text: $bulkTrackerAdd)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 280)
                    HStack {
                        Button("Add") {
                            manager.bulkAddTracker(ids: manager.selectedTorrentIDs, urlString: bulkTrackerAdd)
                            bulkTrackerAdd = ""
                            showBulkTrackerPopover = false
                        }
                        .disabled(bulkTrackerAdd.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Remove") {
                            manager.bulkRemoveTracker(ids: manager.selectedTorrentIDs, urlString: bulkTrackerAdd)
                            bulkTrackerAdd = ""
                            showBulkTrackerPopover = false
                        }
                        .disabled(bulkTrackerAdd.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer()
                        Button("Close") { showBulkTrackerPopover = false }
                    }
                }
                .padding(12)
            }
            Button("Remove", role: .destructive) {
                manager.bulkRemove(ids: manager.selectedTorrentIDs, deleteFiles: false)
                manager.selectedTorrentIDs.removeAll()
            }
            .controlSize(.small)
            .fixedSize()
            Button("Clear") { manager.selectedTorrentIDs.removeAll() }
                .controlSize(.small)
                .fixedSize()
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = if let u = item as? URL {
                        u
                    } else if let data = item as? Data {
                        URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        nil
                    }
                    guard let url else { return }
                    Task { @MainActor in
                        if manager.remoteModeEnabled && url.pathExtension.lowercased() == "torrent" {
                            manager.sendRemoteTorrentUpload(url: url)
                        } else {
                            manager.handleIncomingURL(url)
                        }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    let url: URL? = if let u = item as? URL {
                        u
                    } else if let data = item as? Data {
                        URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        nil
                    }
                    guard let url else { return }
                    Task { @MainActor in
                        manager.handleIncomingURL(url)
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    let text: String?
                    if let s = item as? String {
                        text = s
                    } else if let d = item as? Data {
                        text = String(data: d, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let text, text.lowercased().contains("magnet:?") else { return }
                    Task { @MainActor in
                        manager.addMagnet(urlString: text)
                    }
                }
            }
        }
        return handled
    }
}
