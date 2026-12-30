import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TorrentEngine
import TorrentNetwork

public struct SwiftTorSettingsView: View {
    let manager: TorrentManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var draft: EngineSettings
    @State private var loaded = false
    @State private var interfaces: [NetworkInterfaceInfo] = []
    @State private var glassPresetFeedback: String? = nil
    @State private var glassPresetIsError = false

    public init(manager: TorrentManager) {
        self.manager = manager
        _draft = State(initialValue: manager.settings)
    }

    public var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            bandwidthTab
                .tabItem { Label("Bandwidth", systemImage: "speedometer") }
            networkTab
                .tabItem { Label("Network", systemImage: "network") }
            seedingTab
                .tabItem { Label("Seeding", systemImage: "arrow.up.circle") }
            automationTab
                .tabItem { Label("Automation", systemImage: "sparkles") }
            appearanceTab
                .tabItem { Label("Appearance", systemImage: "paintpalette") }
            if PlatformStyle.isMacOS26Build {
                liquidGlassTab
                    .tabItem { Label("Glass", systemImage: "sparkles.rectangle.stack") }
            }
            helpTab
                .tabItem { Label("Help", systemImage: "questionmark.circle") }
        }
        .frame(
            minWidth: 480,
            idealWidth: 640,
            maxWidth: 900,
            minHeight: 420,
            idealHeight: 600,
            maxHeight: 860
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .environment(\.liquidGlassConfig, draft.liquidGlass)
        .adaptiveTheme(draft.theme)
        .adaptiveToolbarGlass(target: .sheetsAndPanels)
        .adaptiveRegionGlass(.sheetsAndPanels, isWindowRoot: true)
        .onAppear {
            if !loaded || draft != manager.settings {
                draft = manager.settings
                loaded = true
            }
            interfaces = NetworkInterfaceHelper.availableInterfaces()
        }
        .onChange(of: draft) { _, newValue in
            guard loaded, newValue != manager.settings else { return }
            manager.applySettings(newValue)
        }
        .onChange(of: manager.settings) { _, external in
            if external != draft {
                draft = external
            }
        }
    }

    private var generalTab: some View {
        Form {
            Section("Storage") {
                pathRow("Download Folder", path: draft.defaultDownloadDirectory.path) {
                    pickFolder { draft.defaultDownloadDirectory = $0 }
                }
                Toggle("Move completed downloads to separate folder", isOn: $draft.moveCompletedEnabled)
                if draft.moveCompletedEnabled {
                    pathRow("Completed Folder", path: draft.completedDirectory?.path ?? "Not selected") {
                        pickFolder { draft.completedDirectory = $0 }
                    }
                    Toggle("Append category subfolder", isOn: $draft.appendCategorySubfolder)
                }
                Toggle("Move deleted files to macOS Trash (safe delete)", isOn: $draft.deleteToTrash)
                Toggle("Prefer APFS copy-on-write clone when moving", isOn: $draft.preferAPFSClone)
                LabeledContent("Unwanted files folder") {
                    TextField("", text: $draft.keepUnwantedFilesFolder, prompt: Text("Leave empty to disable"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, maxWidth: 200)
                }
            }

            Section("Behavior") {
                Toggle("First & last piece priority in Sequential mode", isOn: $draft.firstAndLastPiecePriority)
                Toggle("Prevent Mac sleep while downloading", isOn: $draft.preventSleepWhileActive)
                Toggle("Throttle to Turtle Mode on Low Power Mode", isOn: $draft.throttleOnLowPowerMode)
                Toggle("Thermal throttling (Apple Silicon passive cooling)", isOn: $draft.thermalThrottleEnabled)
                Toggle("Pause all downloads when on battery", isOn: $draft.pauseOnBattery)
                Toggle("Tag finished files with macOS Quarantine", isOn: $draft.applyQuarantine)
                Toggle("Notify when downloads finish", isOn: $draft.notifyOnCompletion)
                Toggle("Interactive notification actions (Reveal / Play / Stop)", isOn: $draft.enableInteractiveNotifications)
                Toggle("Index torrents & files in Spotlight (⌘Space)", isOn: $draft.enableSpotlightIndexing)
                Toggle("Require Touch ID to reveal tokens & secrets", isOn: $draft.requireTouchIDForSecrets)
                Toggle("Show Menu Bar speed monitor", isOn: $draft.showMenuBarExtra)
            }

            Section("About & Updates") {
                LabeledContent("Target Build") {
                    Text("SwiftTor (\(PlatformStyle.buildChannelLabel))")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Check for Updates…") {
                        manager.checkForUpdates()
                    }
                    if let msg = manager.updateCheckMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if let url = manager.latestReleaseURL {
                        Button("Open Release") { NSWorkspace.shared.open(url) }
                    }
                }
                HStack(spacing: 8) {
                    Button("Export Support Bundle…") {
                        let panel = NSSavePanel()
                        panel.nameFieldStringValue = "SwiftTor-SupportBundle.json"
                        panel.allowedContentTypes = [.json]
                        if panel.runModal() == .OK, let url = panel.url {
                            manager.exportSupportBundle(to: url)
                        }
                    }
                    Menu("Restore Backup") {
                        if manager.settingsBackups.isEmpty {
                            Text("No backups yet")
                        } else {
                            ForEach(manager.settingsBackups, id: \.self) { bURL in
                                Button(bURL.lastPathComponent) {
                                    manager.restoreSettingsBackup(url: bURL)
                                }
                            }
                        }
                    }
                    .onAppear { manager.refreshSettingsBackups() }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var bandwidthTab: some View {
        Form {
            Section("Normal Limits (0 = unlimited)") {
                limitRow("Download (KB/s)", bytesPerSec: $draft.globalDownloadLimitBytesPerSec)
                limitRow("Upload (KB/s)", bytesPerSec: $draft.globalUploadLimitBytesPerSec)
                Stepper("Max peers per torrent: \(draft.maxPeersPerTorrent)", value: $draft.maxPeersPerTorrent, in: 10...200, step: 5)
            }
            Section("Disk Cache & I/O") {
                Stepper("RAM write-coalescing cache: \(draft.diskCacheLimitMB) MB", value: $draft.diskCacheLimitMB, in: 0...1024, step: 32)
                Toggle("Use mmap read-only seeding path", isOn: $draft.useMemoryMappedReads)
            }
            Section("Alternative Speed Limits (Turtle Mode)") {
                Toggle("Enable Turtle Mode now", isOn: $draft.turtleModeEnabled)
                limitRow("Alt Download (KB/s)", bytesPerSec: $draft.turtleDownloadLimitBytesPerSec)
                limitRow("Alt Upload (KB/s)", bytesPerSec: $draft.turtleUploadLimitBytesPerSec)
                Toggle("Schedule Turtle Mode", isOn: $draft.turtleScheduleEnabled)
                if draft.turtleScheduleEnabled {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            Stepper("Start: \(draft.turtleScheduleStartHour):00", value: $draft.turtleScheduleStartHour, in: 0...23)
                            Stepper("End: \(draft.turtleScheduleEndHour):00", value: $draft.turtleScheduleEndHour, in: 0...23)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Stepper("Start: \(draft.turtleScheduleStartHour):00", value: $draft.turtleScheduleStartHour, in: 0...23)
                            Stepper("End: \(draft.turtleScheduleEndHour):00", value: $draft.turtleScheduleEndHour, in: 0...23)
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach([(1, "Sun"), (2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat")], id: \.0) { day, label in
                            let on = draft.turtleScheduleDays.contains(day)
                            Button(label) {
                                if on {
                                    if draft.turtleScheduleDays.count > 1 {
                                        draft.turtleScheduleDays.removeAll { $0 == day }
                                    }
                                } else {
                                    draft.turtleScheduleDays.append(day)
                                    draft.turtleScheduleDays.sort()
                                }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .fixedSize()
                            .tint(on ? .accentColor : .secondary)
                        }
                    }
                }
            }
            Section("Monthly Data Quota (0 = disabled)") {
                LabeledContent("Monthly Cap (GB)") {
                    TextField("0", value: $draft.monthlyQuotaGB, format: .number)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 90)
                }
                Text("Auto-pauses all active transfers if combined monthly download + upload crosses the cap.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var networkTab: some View {
        Form {
            Section("Connection") {
                LabeledContent("Listen Port") {
                    TextField("", value: Binding(
                        get: { Int(draft.listenPort) },
                        set: { draft.listenPort = UInt16(clamping: max(0, min(65535, $0))) }
                    ), format: .number, prompt: Text("51413"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 90)
                }
                Toggle("Auto port mapping (UPnP / NAT-PMP)", isOn: $draft.enablePortMapping)
                Toggle("Active BEP 55 holepunch rendezvous initiation", isOn: $draft.enableActiveHolepunchInit)
                Toggle("Enable uTP / LEDBAT UDP transport (BEP 29)", isOn: $draft.enableUTP)
                Picker("Bind Interface (VPN Kill Switch)", selection: Binding(
                    get: { draft.bindInterfaceName ?? "" },
                    set: { draft.bindInterfaceName = $0.isEmpty ? nil : $0 }
                )) {
                    Text("Any Interface").tag("")
                    ForEach(interfaces) { iface in
                        Text(iface.displayLabel).tag(iface.name)
                    }
                }
                Picker("Protocol Encryption (MSE/PE)", selection: $draft.protocolEncryption) {
                    ForEach(ProtocolEncryptionMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                HStack(spacing: 10) {
                    Button(manager.isRunningNetworkCheck ? "Checking…" : "Run Port & Kill-Switch Check") {
                        manager.runNetworkSelfCheck()
                    }
                    .disabled(manager.isRunningNetworkCheck)
                    if let summary = manager.networkSelfCheckSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }

            Section("Discovery & Privacy") {
                Toggle("Enable DHT (trackerless peer discovery)", isOn: $draft.enableDHT)
                Toggle("Enforce BEP 42 DHT Security (anti-Sybil)", isOn: $draft.enforceBEP42)
                Toggle("Enable PEX (Peer Exchange)", isOn: $draft.enablePEX)
                Toggle("Enable LSD (Local Service Discovery)", isOn: $draft.enableLSD)
                Toggle("Anti-leech bad-client filter (opt-in)", isOn: $draft.antiLeechEnabled)
                pathRow(
                    "IP Blocklist (P2P/PGP)",
                    path: draft.blocklistURL?.lastPathComponent ?? "None",
                    buttonTitle: "Import…",
                    onClear: draft.blocklistURL != nil ? { draft.blocklistURL = nil } : nil
                ) {
                    pickBlocklist()
                }
                pathRow(
                    "Offline GeoIP CSV (local flags)",
                    path: draft.geoIPDatabasePath.isEmpty ? "None" : URL(fileURLWithPath: draft.geoIPDatabasePath).lastPathComponent,
                    buttonTitle: "Choose…",
                    onClear: draft.geoIPDatabasePath.isEmpty ? nil : { draft.geoIPDatabasePath = "" }
                ) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowedContentTypes = [.commaSeparatedText, .plainText, .data]
                    if panel.runModal() == .OK, let url = panel.url {
                        draft.geoIPDatabasePath = url.path
                    }
                }
                Text("DHT, PEX, and LSD are always automatically disabled for private torrents (BEP 27).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("SOCKS5 Proxy") {
                LabeledContent("Host") {
                    TextField("", text: Binding(
                        get: { draft.socks5Host ?? "" },
                        set: { draft.socks5Host = $0.isEmpty ? nil : $0 }
                    ), prompt: Text("Disabled"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 140, maxWidth: 240)
                }
                LabeledContent("Port") {
                    TextField("", value: Binding(
                        get: { Int(draft.socks5Port) },
                        set: { draft.socks5Port = UInt16(clamping: max(1, min(65535, $0))) }
                    ), format: .number, prompt: Text("1080"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 90)
                }
            }

            Section("Privacy Tracker Tunneling (Tor / I2P)") {
                LabeledContent("Tor SOCKS5 Port (.onion)") {
                    TextField("", value: Binding(
                        get: { Int(draft.torSOCKS5Port) },
                        set: { draft.torSOCKS5Port = UInt16(clamping: max(1, min(65535, $0))) }
                    ), format: .number, prompt: Text("9050"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 90)
                }
                LabeledContent("I2P HTTP Proxy Port (.i2p)") {
                    TextField("", value: Binding(
                        get: { Int(draft.i2pHTTPProxyPort) },
                        set: { draft.i2pHTTPProxyPort = UInt16(clamping: max(1, min(65535, $0))) }
                    ), format: .number, prompt: Text("4444"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 90)
                }
                Text(".onion and .i2p tracker announces automatically tunnel via localhost proxies and never fall back to clearnet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var seedingTab: some View {
        Form {
            Section("Queue") {
                Stepper("Max active downloads: \(draft.maxActiveDownloads)", value: $draft.maxActiveDownloads, in: 1...50)
                Stepper("Max active uploads: \(draft.maxActiveUploads)", value: $draft.maxActiveUploads, in: 1...50)
                Toggle("Super-Seeding mode (BEP 16)", isOn: $draft.enableSuperSeeding)
            }

            Section("Stop Rules") {
                Toggle("Stop seeding when ratio reaches target", isOn: Binding(
                    get: { draft.stopSeedingAtRatio != nil },
                    set: { draft.stopSeedingAtRatio = $0 ? 2.0 : nil }
                ))
                if let ratio = draft.stopSeedingAtRatio {
                    LabeledContent("Target Ratio") {
                        HStack(spacing: 8) {
                            Slider(value: Binding(
                                get: { ratio },
                                set: { draft.stopSeedingAtRatio = $0 }
                            ), in: 0.5...10.0, step: 0.5)
                            .frame(minWidth: 100, maxWidth: 220)
                            Text(TorFormat.ratio(ratio))
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                }

                Toggle("Stop seeding after time limit", isOn: Binding(
                    get: { draft.stopSeedingAfterMinutes != nil },
                    set: { draft.stopSeedingAfterMinutes = $0 ? 120 : nil }
                ))
                if let mins = draft.stopSeedingAfterMinutes {
                    Stepper("Stop after \(mins) minutes", value: Binding(
                        get: { mins },
                        set: { draft.stopSeedingAfterMinutes = $0 }
                    ), in: 15...10080, step: 15)
                }
                Picker("When Seeding Goal Reached", selection: $draft.seedingGoalAction) {
                    ForEach(SeedingGoalAction.allCases) { action in
                        Text(action.label).tag(action)
                    }
                }
                if draft.seedingGoalAction == .moveToArchive {
                    pathRow(
                        "Archive Folder",
                        path: draft.archiveDirectoryPath.isEmpty ? "Not selected" : draft.archiveDirectoryPath,
                        onClear: draft.archiveDirectoryPath.isEmpty ? nil : { draft.archiveDirectoryPath = "" }
                    ) {
                        pickFolder { draft.archiveDirectoryPath = $0.path }
                    }
                }
            }

            Section("Per-Category Save Paths & Ratio Templates") {
                ForEach(draft.categoryTemplates.indices, id: \.self) { idx in
                    HStack(spacing: 8) {
                        Text(draft.categoryTemplates[idx].category)
                            .font(.caption.weight(.semibold))
                            .frame(width: 78, alignment: .leading)
                        Text(draft.categoryTemplates[idx].saveDirectoryPath)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if let r = draft.categoryTemplates[idx].stopSeedingAtRatio {
                            Text("R \(TorFormat.ratio(r))")
                                .font(.caption2.monospacedDigit())
                        }
                        Button(role: .destructive) {
                            draft.categoryTemplates.remove(at: idx)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Add Template for \"Media\"…") {
                    pickFolder { url in
                        let tpl = CategoryTemplate(category: "Media", saveDirectoryPath: url.path, stopSeedingAtRatio: 2.0)
                        draft.categoryTemplates.removeAll { $0.category == "Media" }
                        draft.categoryTemplates.append(tpl)
                    }
                }
                Button("Add Template for \"Software\"…") {
                    pickFolder { url in
                        let tpl = CategoryTemplate(category: "Software", saveDirectoryPath: url.path, stopSeedingAtRatio: 2.0)
                        draft.categoryTemplates.removeAll { $0.category == "Software" }
                        draft.categoryTemplates.append(tpl)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var automationTab: some View {
        Form {
            Section("Watch Folder & Cleanup") {
                pathRow(
                    "Auto-import .torrent folder",
                    path: draft.watchFolderURL?.path ?? "Disabled",
                    onClear: draft.watchFolderURL != nil ? { draft.watchFolderURL = nil } : nil
                ) {
                    pickFolder { draft.watchFolderURL = $0 }
                }
                Toggle("Auto-delete imported .torrent files", isOn: $draft.autoDeleteTorrentFiles)
                Toggle("Auto-extract completed archives (.zip/.tar/.7z/.rar)", isOn: $draft.autoExtractArchives)
                Toggle("Sleep Mac when all downloads complete", isOn: $draft.sleepWhenAllComplete)
            }
            Section("Indexers & Cloud Debrid") {
                LabeledContent("Prowlarr / Jackett URL") {
                    TextField("", text: $draft.prowlarrURL, prompt: Text("http://127.0.0.1:9696"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 160, maxWidth: 260)
                }
                LabeledContent("Indexer API Key") {
                    SecureField("", text: $draft.prowlarrAPIKey, prompt: Text("API key"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 140, maxWidth: 240)
                }
                Picker("Cloud Debrid Provider", selection: $draft.debridProvider) {
                    ForEach(CloudDebridProvider.allCases) { p in
                        Text(p.label).tag(p)
                    }
                }
                if draft.debridProvider != .disabled {
                    LabeledContent("Debrid API Key") {
                        SecureField("", text: $draft.debridAPIKey, prompt: Text("Token"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 140, maxWidth: 240)
                    }
                }
            }
            Section("Post-Completion Hook & Default Trackers") {
                pathRow(
                    "Run script on finish",
                    path: draft.postCompletionScriptPath ?? "None",
                    buttonTitle: "Choose…",
                    onClear: draft.postCompletionScriptPath != nil ? { draft.postCompletionScriptPath = nil } : nil
                ) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        draft.postCompletionScriptPath = url.path
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Default trackers for new magnets (one URL per line)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: Binding(
                        get: { draft.defaultTrackers.joined(separator: "\n") },
                        set: { text in
                            draft.defaultTrackers = text
                                .split(whereSeparator: \.isNewline)
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                                .filter { !$0.isEmpty }
                        }
                    ))
                    .font(.caption.monospaced())
                    .frame(height: 60)
                    LabeledContent("Auto-fetch URL") {
                        TextField("", text: $draft.trackerListURL, prompt: Text("https://…/trackers_best.txt"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 160, maxWidth: 260)
                    }
                }
            }
            Section("Local REST API & Web UI") {
                Toggle("Enable localhost REST API & Web UI", isOn: $draft.enableRestAPI)
                if draft.enableRestAPI {
                    LabeledContent("Port") {
                        TextField("", value: Binding(
                            get: { Int(draft.restAPIPort) },
                            set: { draft.restAPIPort = UInt16(clamping: max(1024, min(65535, $0))) }
                        ), format: .number, prompt: Text("8089"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 90)
                    }
                    LabeledContent("Bearer Token") {
                        SecureField("", text: $draft.restAPIToken, prompt: Text("Recommended"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 140, maxWidth: 240)
                    }
                    Toggle("Enable HTTPS (TLS with PKCS#12 .p12 certificate)", isOn: $draft.restUseTLS)
                    if draft.restUseTLS {
                        pathRow(
                            "TLS Certificate (.p12)",
                            path: draft.restTLSCertPath.isEmpty ? "Not selected" : URL(fileURLWithPath: draft.restTLSCertPath).lastPathComponent,
                            buttonTitle: "Choose…",
                            onClear: draft.restTLSCertPath.isEmpty ? nil : { draft.restTLSCertPath = "" }
                        ) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            panel.allowedContentTypes = [.pkcs12, UTType(filenameExtension: "pfx") ?? .data, .data]
                            if panel.runModal() == .OK, let url = panel.url {
                                draft.restTLSCertPath = url.path
                            }
                        }
                        LabeledContent("Certificate Passphrase") {
                            SecureField("", text: $draft.restTLSPassphrase, prompt: Text("Stored in Keychain"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 140, maxWidth: 240)
                        }
                        Text("Requires a valid PKCS#12 identity; the server fails with an error rather than downgrading to HTTP if invalid.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Open Web UI in Browser") {
                        let scheme = draft.restUseTLS ? "https" : "http"
                        if let url = URL(string: "\(scheme)://127.0.0.1:\(draft.restAPIPort)/") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Toggle("Allow LAN Access (0.0.0.0 — requires Bearer Token)", isOn: $draft.allowRESTLANAccess)
                }
            }
            Section("Remote Thin-Client Mode (Control Headless Daemon / Another Mac)") {
                HStack {
                    Text("Discovered via Bonjour (_swifttor._tcp)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(manager.isScanningDaemons ? "Stop Scan" : "Scan LAN") {
                        if manager.isScanningDaemons {
                            manager.stopBonjourDiscovery()
                        } else {
                            manager.startBonjourDiscovery()
                        }
                    }
                    .controlSize(.small)
                }
                if !manager.discoveredDaemons.isEmpty {
                    ForEach(manager.discoveredDaemons) { daemon in
                        HStack {
                            Image(systemName: "desktopcomputer")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(daemon.name).font(.callout)
                                Text(daemon.urlString).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Use") {
                                draft.remoteDaemonURL = daemon.urlString
                            }
                            .controlSize(.small)
                        }
                    }
                }
                LabeledContent("Daemon URL") {
                    TextField("", text: $draft.remoteDaemonURL, prompt: Text("http://mac-mini.local:8089"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 160, maxWidth: 260)
                }
                LabeledContent("Daemon Token") {
                    SecureField("", text: $draft.remoteDaemonToken, prompt: Text("Bearer token"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 140, maxWidth: 240)
                }
                if !draft.remoteDaemonProfiles.isEmpty {
                    ForEach(draft.remoteDaemonProfiles) { profile in
                        HStack(spacing: 8) {
                            Text(profile.name).font(.caption.weight(.semibold))
                            Text(profile.urlString).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("Use") { draft.remoteDaemonURL = profile.urlString }.controlSize(.mini)
                            Button(role: .destructive) {
                                manager.deleteDaemonProfile(id: profile.id)
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("Save Current Daemon as Profile") {
                    let host = URL(string: draft.remoteDaemonURL)?.host ?? draft.remoteDaemonURL
                    manager.saveDaemonProfile(name: host)
                }
                .controlSize(.small)
                .disabled(draft.remoteDaemonURL.trimmingCharacters(in: .whitespaces).isEmpty)
                Toggle("Switch main window to Remote Thin-Client Mode", isOn: Binding(
                    get: { manager.remoteModeEnabled },
                    set: { manager.toggleRemoteThinClient($0) }
                ))
                .disabled(!manager.remoteModeEnabled && draft.remoteDaemonURL.trimmingCharacters(in: .whitespaces).isEmpty)

                if manager.remoteModeEnabled {
                    let colors = draft.theme.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(manager.remoteConnectionMode == "Live SSE" ? colors.upload : (manager.remoteConnectionMode.hasPrefix("Polling") ? colors.download : colors.warning))
                            .frame(width: 7, height: 7)
                        Text(manager.remoteConnectionMode)
                            .font(.caption.weight(.medium))
                        if let err = manager.remoteLastError {
                            Text("— \(err)")
                                .font(.caption)
                                .foregroundStyle(colors.warning)
                                .lineLimit(1)
                        }
                    }
                }

                if PlatformStyle.isMacOS26Build {
                    HStack(spacing: 8) {
                        Button("Pull Glass from Daemon") {
                            manager.pullRemoteGlassConfig()
                        }
                        Button("Push Glass to Daemon") {
                            manager.pushRemoteGlassConfig()
                        }
                    }
                    .controlSize(.small)
                    .disabled(draft.remoteDaemonURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("On-Device Intelligence") {
                LabeledContent("FoundationModels") {
                    Text(SmartIntelligence.isFoundationModelsAvailable ? "Available (Apple Intelligence)" : "Heuristic Fallback")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Network Transport") {
                    Text(ModernNetworkTransport.activeBackendName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var appearanceTab: some View {
        let sysDark = draft.theme.theme.isDark ?? (colorScheme == .dark)
        let sysContrast = (colorSchemeContrast == .increased)
        let palette = draft.theme.resolvedPalette(systemIsDark: sysDark, systemHighContrast: sysContrast)
        let effBoost = draft.theme.effectiveBoost(systemHighContrast: sysContrast)
        let accentBinding = Binding<Color>(
            get: { palette.accent.swiftUIColor },
            set: { newColor in
                let hex = LiquidGlassConfig.hexString(from: newColor)
                if !hex.isEmpty { draft.theme.customAccentHex = hex }
            }
        )

        return Form {
            Section("Live Preview") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Ubuntu 24.04.1 LTS (amd64)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(palette.primaryText.swiftUIColor)
                        Spacer()
                        Text("Private")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.warning.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.warning.swiftUIColor.opacity(0.16 + 0.14 * effBoost), in: Capsule())
                        Text(String(format: "%.1f:1 • %@", palette.textContrastRatio, palette.wcagGrade))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(palette.textContrastRatio >= 7.0 ? palette.upload.swiftUIColor : palette.warning.swiftUIColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((palette.textContrastRatio >= 7.0 ? palette.upload.swiftUIColor : palette.warning.swiftUIColor).opacity(0.16 + 0.14 * effBoost), in: Capsule())
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.progressTrack.swiftUIColor)
                            Capsule().fill(palette.accent.swiftUIColor).frame(width: geo.size.width * 0.68)
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text("Seeding • 100% • Ratio 2.40")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText.swiftUIColor)
                        Spacer()
                        Text("↓ 12.4 MB/s")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(palette.download.swiftUIColor)
                        Text("↑ 3.8 MB/s")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(palette.upload.swiftUIColor)
                    }
                }
                .padding(12)
                .background(palette.surfaceBackground.swiftUIColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border.swiftUIColor, lineWidth: CGFloat(palette.borderWidth))
                )
            }

            Section("Theme") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(AppTheme.allCases) { item in
                        let selected = draft.theme.theme == item
                        let sw = item.previewSwatches
                        let base = item.basePalette(systemIsDark: item.isDark ?? sysDark)
                        Button {
                            draft.theme.theme = item
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 4) {
                                    Circle().fill(sw.surface.swiftUIColor).frame(width: 11, height: 11)
                                        .overlay(Circle().strokeBorder(base.primaryText.swiftUIColor.opacity(0.30), lineWidth: 0.75))
                                    Circle().fill(sw.accent.swiftUIColor).frame(width: 11, height: 11)
                                    Spacer()
                                }
                                Text(item.label)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(base.primaryText.swiftUIColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(base.secondaryText.swiftUIColor)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(sw.window.swiftUIColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? palette.accent.swiftUIColor : palette.border.swiftUIColor, lineWidth: selected ? 2 : 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Contrast") {
                Picker("Contrast Preset", selection: Binding(
                    get: { draft.theme.contrast },
                    set: { mode in
                        draft.theme.contrast = mode
                        draft.theme.contrastBoost = mode.defaultBoost
                    }
                )) {
                    ForEach(ContrastMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                LabeledContent("Border & Text Contrast") {
                    HStack(spacing: 8) {
                        Slider(value: Binding(
                            get: { draft.theme.contrastBoost },
                            set: { val in
                                draft.theme.contrastBoost = val
                                draft.theme.contrast = val >= 0.8 ? .high : (val >= 0.3 ? .increased : .standard)
                            }
                        ), in: 0.0...1.0, step: 0.05)
                        Text("\(Int((effBoost * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                Toggle("Follow macOS Accessibility \"Increase Contrast\"", isOn: $draft.theme.followSystemContrast)
            }

            Section("Accent Color") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        ColorPicker("Custom Accent", selection: accentBinding, supportsOpacity: false)
                        Spacer()
                        Button("Use Theme Accent") {
                            draft.theme.customAccentHex = ""
                        }
                        .disabled(draft.theme.customAccentHex.isEmpty)
                        .fixedSize()
                        Button("Reset Appearance") {
                            draft.theme = ThemeConfig()
                        }
                        .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ColorPicker("Custom Accent", selection: accentBinding, supportsOpacity: false)
                        HStack(spacing: 8) {
                            Button("Use Theme Accent") {
                                draft.theme.customAccentHex = ""
                            }
                            .disabled(draft.theme.customAccentHex.isEmpty)
                            Button("Reset Appearance") {
                                draft.theme = ThemeConfig()
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var liquidGlassTab: some View {
        let activePreset = LiquidGlassPreset.allCases.first { $0.config == draft.liquidGlass }
        let resolvedTint = draft.liquidGlass.resolvedTintColor

        return Form {
            Section("Live Preview") {
                ZStack {
                    LinearGradient(
                        colors: [.blue.opacity(0.65), .purple.opacity(0.55), .cyan.opacity(0.65)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(resolvedTint)
                                    .frame(width: 9, height: 9)
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.75))
                                Text("SwiftTor Liquid Glass")
                                    .font(.callout.weight(.semibold))
                            }
                            Text("\(activePreset?.label ?? "Custom") • \(draft.liquidGlass.enabled ? draft.liquidGlass.style.label : "Off") • \(Int((draft.liquidGlass.intensity * 100).rounded()))% • \(Int(draft.liquidGlass.refractionAngle.rounded()))° • Tint \(Int((draft.liquidGlass.tintStrength * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer()
                        Label("↓ 12.4 MB/s", systemImage: "arrow.down")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .adaptiveGlassCapsule(interactive: true, target: .speedPill)
                    }
                    .padding(12)
                    .adaptiveCardSurface(cornerRadius: 12, target: .inspector)
                    .padding(.horizontal, 14)
                }
            }

            Section("Presets") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(LiquidGlassPreset.allCases) { preset in
                        let isSelected = (activePreset == preset)
                        Button {
                            withAnimation(.easeInOut(duration: 0.28)) {
                                draft.liquidGlass = preset.config
                            }
                        } label: {
                            Text(preset.label)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .background(
                                    isSelected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.10),
                                            lineWidth: 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("Liquid Glass Controls (macOS 26)") {
                Toggle("Enable Liquid Glass", isOn: $draft.liquidGlass.enabled.animation(.easeInOut(duration: 0.28)))

                Picker("Glass Style", selection: $draft.liquidGlass.style.animation(.easeInOut(duration: 0.22))) {
                    ForEach(LiquidGlassStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!draft.liquidGlass.enabled)

                LabeledContent("Intensity") {
                    HStack(spacing: 10) {
                        Slider(value: $draft.liquidGlass.intensity, in: 0.0...1.0, step: 0.01)
                            .frame(minWidth: 140, maxWidth: 240)
                        Text("\(Int((draft.liquidGlass.intensity * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!draft.liquidGlass.enabled)

                LabeledContent("Refraction Angle") {
                    HStack(spacing: 10) {
                        Slider(value: $draft.liquidGlass.refractionAngle, in: 0.0...360.0, step: 5.0)
                            .frame(minWidth: 140, maxWidth: 240)
                        Text("\(Int(draft.liquidGlass.refractionAngle.rounded()))°")
                            .font(.caption.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!draft.liquidGlass.enabled)

                LabeledContent("Tint") {
                    HStack(spacing: 10) {
                        Slider(value: $draft.liquidGlass.tintStrength, in: 0.0...1.0, step: 0.05)
                            .frame(minWidth: 140, maxWidth: 240)
                        Text("\(Int((draft.liquidGlass.tintStrength * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .disabled(!draft.liquidGlass.enabled)

                LabeledContent("Tint Color") {
                    HStack(spacing: 10) {
                        ColorPicker(
                            "Glass Tint Color",
                            selection: Binding(
                                get: { draft.liquidGlass.resolvedTintColor },
                                set: { newColor in
                                    draft.liquidGlass.tintHex = LiquidGlassConfig.normalizeHex(
                                        LiquidGlassConfig.hexString(from: newColor)
                                    )
                                }
                            ),
                            supportsOpacity: false
                        )
                        .labelsHidden()

                        Text(draft.liquidGlass.tintHex.isEmpty ? "System Accent" : draft.liquidGlass.tintHex)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 92, alignment: .leading)

                        if !draft.liquidGlass.tintHex.isEmpty {
                            Button("Use System Accent") {
                                withAnimation(.easeInOut(duration: 0.28)) {
                                    draft.liquidGlass.tintHex = ""
                                }
                            }
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }
                .disabled(!draft.liquidGlass.enabled)

                if draft.liquidGlass.enabled && !draft.liquidGlass.tintHex.isEmpty && draft.liquidGlass.tintStrength < 0.01 {
                    Text("Raise Tint above 0% to display your custom tint color.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        glassPresetButtons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        glassPresetButtons
                    }
                }
                if let glassPresetFeedback {
                    let colors = draft.theme.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
                    Text(glassPresetFeedback)
                        .font(.caption)
                        .foregroundStyle(glassPresetIsError ? colors.error : colors.secondary)
                }
            }

            Section("Apply Liquid Glass To") {
                Toggle("Whole App (full-window translucent Liquid Glass)", isOn: $draft.liquidGlass.wholeApp.animation(.easeInOut(duration: 0.26)))
                    .disabled(!draft.liquidGlass.enabled)

                Group {
                    Toggle("Sidebar", isOn: $draft.liquidGlass.sidebar.animation(.easeInOut(duration: 0.24)))
                    Toggle("Top Toolbar & Titlebar", isOn: $draft.liquidGlass.toolbar.animation(.easeInOut(duration: 0.24)))
                    Toggle("Torrent List / Table", isOn: $draft.liquidGlass.torrentList.animation(.easeInOut(duration: 0.24)))
                    Toggle("Inspector Pane & Cards", isOn: $draft.liquidGlass.inspector.animation(.easeInOut(duration: 0.24)))
                    Toggle("Download Speed Pill & Popup", isOn: $draft.liquidGlass.speedPill.animation(.easeInOut(duration: 0.24)))
                    Toggle("Menu Bar Extra Popover", isOn: $draft.liquidGlass.menuBar.animation(.easeInOut(duration: 0.24)))
                    Toggle("Sheets & Panels (Diagnostics, RSS, Tools, Help)", isOn: $draft.liquidGlass.sheetsAndPanels.animation(.easeInOut(duration: 0.24)))
                }
                .disabled(!draft.liquidGlass.enabled || draft.liquidGlass.wholeApp)

                if draft.liquidGlass.wholeApp && draft.liquidGlass.enabled {
                    Text("Whole App overrides individual selections and makes every pane, card, and window chrome Liquid Glass.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !PlatformStyle.isMacOS26OrNewer {
                    let colors = draft.theme.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
                    Text("Note: This Mac is running below macOS 26, so material fallbacks are shown.")
                        .font(.caption)
                        .foregroundStyle(colors.warning)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.liquidGlassConfig, draft.liquidGlass)
    }

    @ViewBuilder
    private var glassPresetButtons: some View {
        Button("Reset Glass Defaults") {
            withAnimation(.easeInOut(duration: 0.28)) {
                draft.liquidGlass = LiquidGlassConfig()
            }
        }
        .fixedSize()
        Button("Export Preset…") {
            guard let data = manager.exportLiquidGlassJSON() else {
                glassPresetIsError = true
                glassPresetFeedback = "Could not encode Liquid Glass preset."
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "SwiftTor-GlassPreset.json"
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    try data.write(to: url, options: .atomic)
                    glassPresetIsError = false
                    glassPresetFeedback = "Saved preset to \(url.lastPathComponent)."
                } catch {
                    glassPresetIsError = true
                    glassPresetFeedback = "Export failed: \(error.localizedDescription)"
                }
            }
        }
        .fixedSize()
        Button("Import Preset…") {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.json]
            if panel.runModal() == .OK, let url = panel.url {
                do {
                    let data = try Data(contentsOf: url)
                    if manager.importLiquidGlassJSON(data) {
                        draft.liquidGlass = manager.settings.liquidGlass
                        glassPresetIsError = false
                        glassPresetFeedback = "Imported preset from \(url.lastPathComponent)."
                    } else {
                        glassPresetIsError = true
                        glassPresetFeedback = "Invalid Liquid Glass JSON preset."
                    }
                } catch {
                    glassPresetIsError = true
                    glassPresetFeedback = "Could not read file: \(error.localizedDescription)"
                }
            }
        }
        .fixedSize()
    }

    private var helpTab: some View {
        HelpGuideView(embeddedInSettings: true)
    }

    private func pathRow(
        _ label: String,
        path: String,
        buttonTitle: String = "Choose…",
        onClear: (() -> Void)? = nil,
        onChoose: @escaping () -> Void
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(label)
                Spacer(minLength: 8)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(buttonTitle, action: onChoose)
                    .fixedSize()
                if let onClear {
                    Button("Clear", action: onClear)
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Button(buttonTitle, action: onChoose)
                    if let onClear {
                        Button("Clear", action: onClear)
                    }
                }
            }
        }
    }

    private func limitRow(_ label: String, bytesPerSec: Binding<Int64>) -> some View {
        LabeledContent(label) {
            HStack(spacing: 10) {
                TextField("", value: Binding(
                    get: { Int(bytesPerSec.wrappedValue / 1024) },
                    set: {
                        let maxKB = Int64.max / 1024
                        bytesPerSec.wrappedValue = min(maxKB, Int64(max(0, $0))) * 1024
                    }
                ), format: .number, prompt: Text("0"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 84)

                Text(bytesPerSec.wrappedValue == 0 ? "Unlimited" : TorFormat.speed(bytesPerSec.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 72, alignment: .trailing)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func pickFolder(_ handler: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            handler(url)
        }
    }

    private func pickBlocklist() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.plainText, .data]
        if panel.runModal() == .OK, let url = panel.url {
            draft.blocklistURL = url
        }
    }
}
