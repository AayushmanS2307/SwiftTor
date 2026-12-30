import AppKit
import QuartzCore
import UniformTypeIdentifiers
import TorrentCore
import TorrentNetwork
import TorrentEngine

/// Pure AppKit 7-tab Settings window (`General`, `Bandwidth`, `Network`, `Seeding`,
/// `Automation`, `Appearance`, `Help`) with native solid macOS styling and top-aligned flipped scrolling.
@MainActor
final class AppKitSettingsVC: NSViewController {
    private let manager: TorrentManager
    private let backdrop = AppKitGlassBackdropView(target: .sheetsAndPanels)
    private let tabView = NSTabView()
    private var helpVC: AppKitHelpGuideVC?

    // Dynamic sections
    private var dayButtons: [(Int, NSButton)] = []
    private let bonjourStack = NSStackView()
    private let scanBtn = NSButton()
    private let backupMenuBtn = NSPopUpButton()
    private var sectionHeaders: [NSTextField] = []
    private var secondaryLabels: [NSTextField] = []
    private var primaryLabels: [NSTextField] = []
    private var syncClosures: [@MainActor (EngineSettings) -> Void] = []
    private var lastThemeSig = 0
    private var lastSettings: EngineSettings?
    private var lastBonjourSig = 0
    private var lastBackupsSig = 0

    // Appearance controls
    private var themeCards: [AppTheme: AKThemeSwatchCard] = [:]
    private let contrastSeg = NSSegmentedControl(labels: ContrastMode.allCases.map(\.label), trackingMode: .selectOne, target: nil, action: nil)
    private let contrastSlider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let contrastPctLabel = NSTextField(labelWithString: "0%")
    private let followContrastBtn = NSButton(checkboxWithTitle: "Follow macOS Accessibility \"Increase Contrast\"", target: nil, action: nil)
    private let accentWell = NSColorWell()
    private let previewCard = AppKitCardView(target: .inspector, cornerRadius: 10, padding: 12)
    private let previewTitle = NSTextField(labelWithString: "Ubuntu 24.04.1 LTS (amd64)")
    private let previewSub = NSTextField(labelWithString: "Seeding • 100% • Ratio 2.40")
    private let previewBar = AppKitProgressBar(height: 5)
    private let previewDL = NSTextField(labelWithString: "↓ 12.4 MB/s")
    private let previewUL = NSTextField(labelWithString: "↑ 3.8 MB/s")
    private let previewBadge = AppKitBadgePill(text: "Private")
    private let previewContrastPill = AppKitBadgePill(text: "AAA")

    init(manager: TorrentManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 640))
        backdrop.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(backdrop)

        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.addTabViewItem(makeTab("General", buildGeneral()))
        tabView.addTabViewItem(makeTab("Bandwidth", buildBandwidth()))
        tabView.addTabViewItem(makeTab("Network", buildNetwork()))
        tabView.addTabViewItem(makeTab("Seeding", buildSeeding()))
        tabView.addTabViewItem(makeTab("Automation", buildAutomation()))
        tabView.addTabViewItem(makeTab("Appearance", buildAppearance()))
        let hv = AppKitHelpGuideVC(embedded: true); self.helpVC = hv; addChild(hv)
        tabView.addTabViewItem(makeTab("Help", hv.view))

        root.addSubview(tabView)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: root.topAnchor), backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor), backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tabView.topAnchor.constraint(equalTo: root.topAnchor, constant: 10), tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12), tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        self.view = root
        manager.refreshSettingsBackups()
        sync()
    }

    func sync() {
        let s = manager.settings
        let th = s.theme
        AppKitTheme.apply(config: th)
        let themeSig = AppKitTheme.renderSignature
        let themeChanged = (themeSig != lastThemeSig)
        let settingsChanged = (s != lastSettings)
        lastThemeSig = themeSig
        lastSettings = s

        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let accent = AppKitTheme.color(p.accent)

        if themeChanged {
            backdrop.applyTheme(th)
            for h in sectionHeaders { h.textColor = secondary }
            for l in secondaryLabels { l.textColor = secondary }
            for l in primaryLabels { l.textColor = primary }
            AppKitPlatform.styleButton(scanBtn, color: primary)
            helpVC?.applyTheme()
        }

        if themeChanged || settingsChanged {
            for (d, btn) in dayButtons {
                let on = s.turtleScheduleDays.contains(d)
                btn.layer?.backgroundColor = (on ? accent.withAlphaComponent(0.24) : secondary.withAlphaComponent(0.14)).cgColor
                btn.attributedTitle = NSAttributedString(
                    string: btn.title,
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11, weight: on ? .semibold : .regular),
                        .foregroundColor: on ? accent : secondary
                    ]
                )
            }
            if settingsChanged {
                for fn in syncClosures { fn(s) }
            }
            syncAppearanceUI(themeChanged: themeChanged)
        }

        let nextScanTitle = manager.isScanningDaemons ? "Stop Scan" : "Scan LAN"
        if scanBtn.title != nextScanTitle || themeChanged {
            AppKitPlatform.styleButton(scanBtn, title: nextScanTitle, color: primary)
        }
        refreshBonjourList(themeSig: themeSig)
        refreshBackupsMenu()
    }

    private func makeTab(_ label: String, _ view: NSView) -> NSTabViewItem {
        let i = NSTabViewItem(identifier: label); i.label = label; i.view = view; return i
    }

    private func scrollableStack(_ build: @MainActor (NSStackView) -> Void) -> NSView {
        let sc = NSScrollView()
        sc.hasVerticalScroller = true
        sc.autohidesScrollers = true
        sc.drawsBackground = false
        let doc = NSStackView()
        doc.orientation = .vertical
        doc.alignment = .leading
        doc.spacing = 10
        doc.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 20, right: 18)
        doc.translatesAutoresizingMaskIntoConstraints = false
        build(doc)
        // Add extra vertical breathing room above every section header after the first item
        for idx in 1..<doc.arrangedSubviews.count {
            if doc.arrangedSubviews[idx].identifier?.rawValue == "SectionHeader" {
                doc.setCustomSpacing(18, after: doc.arrangedSubviews[idx - 1])
            }
        }
        let clip = FlippedClipView()
        clip.drawsBackground = false
        clip.documentView = doc
        sc.contentView = clip
        doc.topAnchor.constraint(equalTo: clip.topAnchor).isActive = true
        doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor).isActive = true
        doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor).isActive = true
        return sc
    }

    private func sectionHeader(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.identifier = NSUserInterfaceItemIdentifier("SectionHeader")
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        sectionHeaders.append(l)
        return l
    }
    private func toggleRow(_ title: String, _ keyPath: WritableKeyPath<EngineSettings, Bool>) -> NSButton {
        let btn = AKToggleBtn(title: title, initial: manager.settings[keyPath: keyPath]) { [weak self] on in
            self?.mutate { $0[keyPath: keyPath] = on }
        }
        syncClosures.append { [weak btn] s in btn?.state = s[keyPath: keyPath] ? .on : .off }
        return btn
    }
    private func fieldRow(_ label: String, _ value: String, placeholder: String = "", secure: Bool = false, width: CGFloat = 220, syncRead: (@MainActor (EngineSettings) -> String)? = nil, _ onChange: @escaping (String) -> Void) -> NSStackView {
        let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 205).isActive = true
        primaryLabels.append(l)
        let f: NSTextField = secure ? AKSecureField(value: value, placeholder: placeholder, width: width, handler: onChange) : AKTextField(value: value, placeholder: placeholder, width: width, handler: onChange)
        if let syncRead {
            syncClosures.append { [weak f] s in
                guard let f, f.currentEditor() == nil else { return }
                let next = syncRead(s)
                if f.stringValue != next {
                    f.stringValue = next
                    (f as? AKTextField)?.syncCommitted(next)
                    (f as? AKSecureField)?.syncCommitted(next)
                }
            }
        }
        let r = NSStackView(views: [l, f]); r.spacing = 8; return r
    }
    private func stepperRow(_ label: String, value: Double, min: Double, max: Double, step: Double, unit: String = "", syncRead: (@MainActor (EngineSettings) -> Double)? = nil, _ onChange: @escaping (Double) -> Void) -> NSStackView {
        let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 205).isActive = true
        primaryLabels.append(l)
        let valLbl = NSTextField(labelWithString: "\(Int(value))\(unit)"); valLbl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); valLbl.widthAnchor.constraint(equalToConstant: 64).isActive = true
        primaryLabels.append(valLbl)
        let st = AKStepper(value: value, min: min, max: max, step: step) { v in valLbl.stringValue = "\(Int(v))\(unit)"; onChange(v) }
        if let syncRead {
            syncClosures.append { [weak st, weak valLbl] s in
                let v = syncRead(s)
                st?.doubleValue = v
                valLbl?.stringValue = "\(Int(v))\(unit)"
            }
        }
        return NSStackView(views: [l, valLbl, st])
    }
    private func pathRow(_ label: String, _ path: String, syncRead: (@MainActor (EngineSettings) -> String)? = nil, onClear: (() -> Void)? = nil, _ onPick: @escaping (URL) -> Void) -> NSStackView {
        let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 175).isActive = true
        primaryLabels.append(l)
        let p = NSTextField(labelWithString: path); p.lineBreakMode = .byTruncatingMiddle; p.font = .systemFont(ofSize: 11)
        p.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        secondaryLabels.append(p)
        if let syncRead {
            syncClosures.append { [weak p] s in p?.stringValue = syncRead(s) }
        }
        let pick = AKActionBtn(title: "Choose…") {
            let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
            if panel.runModal() == .OK, let u = panel.url { onPick(u); p.stringValue = u.path }
        }
        var views: [NSView] = [l, p, NSView(), pick]
        if let onClear { views.append(AKActionBtn(title: "Clear") { onClear(); p.stringValue = "None" }) }
        return NSStackView(views: views)
    }

    private func buildGeneral() -> NSView {
        scrollableStack { v in
            let s = manager.settings
            v.addArrangedSubview(sectionHeader("Storage"))
            v.addArrangedSubview(pathRow("Download Folder", s.defaultDownloadDirectory.path, syncRead: { $0.defaultDownloadDirectory.path }) { [weak self] u in self?.mutate { $0.defaultDownloadDirectory = u } })
            v.addArrangedSubview(toggleRow("Move completed downloads to separate folder", \.moveCompletedEnabled))
            v.addArrangedSubview(toggleRow("Append category subfolder", \.appendCategorySubfolder))
            v.addArrangedSubview(toggleRow("Move deleted files to macOS Trash", \.deleteToTrash))
            v.addArrangedSubview(toggleRow("Prefer APFS copy-on-write clone when moving", \.preferAPFSClone))
            v.addArrangedSubview(fieldRow("Unwanted files folder", s.keepUnwantedFilesFolder, placeholder: "Empty = disabled", syncRead: { $0.keepUnwantedFilesFolder }) { [weak self] txt in self?.mutate { $0.keepUnwantedFilesFolder = txt } })
            v.addArrangedSubview(sectionHeader("Behavior"))
            v.addArrangedSubview(toggleRow("First & last piece priority in Sequential mode", \.firstAndLastPiecePriority))
            v.addArrangedSubview(toggleRow("Prevent Mac sleep while downloading", \.preventSleepWhileActive))
            v.addArrangedSubview(toggleRow("Throttle to Turtle Mode on Low Power Mode", \.throttleOnLowPowerMode))
            v.addArrangedSubview(toggleRow("Thermal throttling (Apple Silicon)", \.thermalThrottleEnabled))
            v.addArrangedSubview(toggleRow("Pause all downloads when on battery", \.pauseOnBattery))
            v.addArrangedSubview(toggleRow("Tag finished files with macOS Quarantine", \.applyQuarantine))
            v.addArrangedSubview(toggleRow("Notify when downloads finish", \.notifyOnCompletion))
            v.addArrangedSubview(toggleRow("Interactive notification actions", \.enableInteractiveNotifications))
            v.addArrangedSubview(toggleRow("Index torrents & files in Spotlight", \.enableSpotlightIndexing))
            v.addArrangedSubview(toggleRow("Require Touch ID to reveal tokens", \.requireTouchIDForSecrets))
            v.addArrangedSubview(toggleRow("Show Menu Bar speed monitor", \.showMenuBarExtra))
            v.addArrangedSubview(sectionHeader("About & Updates"))
            let lbl = NSTextField(labelWithString: "Target Build: SwiftTor (\(AppKitPlatform.buildChannelLabel))")
            secondaryLabels.append(lbl)
            v.addArrangedSubview(lbl)
            backupMenuBtn.pullsDown = true; backupMenuBtn.controlSize = .small; backupMenuBtn.target = self; backupMenuBtn.action = #selector(restoreBackupPicked(_:))
            v.addArrangedSubview(NSStackView(views: [
                AKActionBtn(title: "Check for Updates…") { [weak self] in self?.manager.checkForUpdates() },
                AKActionBtn(title: "Export Support Bundle…") { [weak self] in
                    let p = NSSavePanel(); p.nameFieldStringValue = "SwiftTor-SupportBundle.json"; p.allowedContentTypes = [.json]
                    if p.runModal() == .OK, let u = p.url { self?.manager.exportSupportBundle(to: u) }
                },
                backupMenuBtn
            ]))
        }
    }

    private func buildBandwidth() -> NSView {
        scrollableStack { v in
            let s = manager.settings
            v.addArrangedSubview(sectionHeader("Normal Limits (0 = unlimited)"))
            v.addArrangedSubview(fieldRow("Download (KB/s)", "\(s.globalDownloadLimitBytesPerSec / 1024)", width: 110, syncRead: { "\($0.globalDownloadLimitBytesPerSec / 1024)" }) { [weak self] txt in if let b = AppKitPlatform.parseKBpsToBytes(txt) { self?.mutate { $0.globalDownloadLimitBytesPerSec = b } } })
            v.addArrangedSubview(fieldRow("Upload (KB/s)", "\(s.globalUploadLimitBytesPerSec / 1024)", width: 110, syncRead: { "\($0.globalUploadLimitBytesPerSec / 1024)" }) { [weak self] txt in if let b = AppKitPlatform.parseKBpsToBytes(txt) { self?.mutate { $0.globalUploadLimitBytesPerSec = b } } })
            v.addArrangedSubview(stepperRow("Max peers per torrent", value: Double(s.maxPeersPerTorrent), min: 10, max: 200, step: 5, syncRead: { Double($0.maxPeersPerTorrent) }) { [weak self] val in self?.mutate { $0.maxPeersPerTorrent = Int(val) } })
            v.addArrangedSubview(sectionHeader("Disk Cache & I/O"))
            v.addArrangedSubview(stepperRow("RAM write-coalescing cache", value: Double(s.diskCacheLimitMB), min: 0, max: 1024, step: 32, unit: " MB", syncRead: { Double($0.diskCacheLimitMB) }) { [weak self] val in self?.mutate { $0.diskCacheLimitMB = Int(val) } })
            v.addArrangedSubview(toggleRow("Use mmap read-only seeding path", \.useMemoryMappedReads))
            v.addArrangedSubview(sectionHeader("Alternative Speed Limits (Turtle Mode)"))
            v.addArrangedSubview(toggleRow("Enable Turtle Mode now", \.turtleModeEnabled))
            v.addArrangedSubview(fieldRow("Alt Download (KB/s)", "\(s.turtleDownloadLimitBytesPerSec / 1024)", width: 110, syncRead: { "\($0.turtleDownloadLimitBytesPerSec / 1024)" }) { [weak self] txt in if let b = AppKitPlatform.parseKBpsToBytes(txt) { self?.mutate { $0.turtleDownloadLimitBytesPerSec = b } } })
            v.addArrangedSubview(fieldRow("Alt Upload (KB/s)", "\(s.turtleUploadLimitBytesPerSec / 1024)", width: 110, syncRead: { "\($0.turtleUploadLimitBytesPerSec / 1024)" }) { [weak self] txt in if let b = AppKitPlatform.parseKBpsToBytes(txt) { self?.mutate { $0.turtleUploadLimitBytesPerSec = b } } })
            v.addArrangedSubview(toggleRow("Schedule Turtle Mode", \.turtleScheduleEnabled))
            v.addArrangedSubview(stepperRow("Start Hour", value: Double(s.turtleScheduleStartHour), min: 0, max: 23, step: 1, unit: ":00", syncRead: { Double($0.turtleScheduleStartHour) }) { [weak self] val in self?.mutate { $0.turtleScheduleStartHour = Int(val) } })
            v.addArrangedSubview(stepperRow("End Hour", value: Double(s.turtleScheduleEndHour), min: 0, max: 23, step: 1, unit: ":00", syncRead: { Double($0.turtleScheduleEndHour) }) { [weak self] val in self?.mutate { $0.turtleScheduleEndHour = Int(val) } })
            let dRow = NSStackView(); dRow.spacing = 6
            for (day, name) in [(1, "Sun"), (2, "Mon"), (3, "Tue"), (4, "Wed"), (5, "Thu"), (6, "Fri"), (7, "Sat")] {
                let b = NSButton(title: name, target: self, action: #selector(dayClicked(_:)))
                b.tag = day; b.controlSize = .small; b.isBordered = false; b.wantsLayer = true; b.layer?.cornerRadius = 5
                b.widthAnchor.constraint(equalToConstant: 42).isActive = true; b.heightAnchor.constraint(equalToConstant: 22).isActive = true
                dayButtons.append((day, b)); dRow.addArrangedSubview(b)
            }
            v.addArrangedSubview(dRow)
            v.addArrangedSubview(sectionHeader("Monthly Data Quota (0 = disabled)"))
            v.addArrangedSubview(fieldRow("Monthly Cap (GB)", "\(s.monthlyQuotaGB)", width: 110, syncRead: { "\($0.monthlyQuotaGB)" }) { [weak self] txt in self?.mutate { $0.monthlyQuotaGB = max(0, Int(txt) ?? 0) } })
        }
    }

    private func buildNetwork() -> NSView {
        let interfaces = NetworkInterfaceHelper.availableInterfaces()
        return scrollableStack { v in
            let s = manager.settings
            v.addArrangedSubview(sectionHeader("Connection"))
            v.addArrangedSubview(fieldRow("Listen Port", "\(s.listenPort)", width: 110, syncRead: { "\($0.listenPort)" }) { [weak self] txt in self?.mutate { $0.listenPort = UInt16(clamping: max(0, min(65535, Int(txt) ?? 51413))) } })
            v.addArrangedSubview(toggleRow("Auto port mapping (UPnP / NAT-PMP)", \.enablePortMapping))
            v.addArrangedSubview(toggleRow("Active BEP 55 holepunch initiation", \.enableActiveHolepunchInit))
            v.addArrangedSubview(toggleRow("Enable uTP / LEDBAT UDP transport", \.enableUTP))

            let ifacePopup = AKPopup(titles: ["Any Interface"] + interfaces.map(\.displayLabel), selectedIndex: (s.bindInterfaceName.flatMap { name in interfaces.firstIndex { $0.name == name }.map { $0 + 1 } }) ?? 0) { [weak self] idx in
                self?.mutate { $0.bindInterfaceName = idx == 0 ? nil : interfaces[idx - 1].name }
            }
            syncClosures.append { [weak ifacePopup] cfg in
                let idx = (cfg.bindInterfaceName.flatMap { name in interfaces.firstIndex { $0.name == name }.map { $0 + 1 } }) ?? 0
                ifacePopup?.selectItem(at: idx)
            }
            let encPopup = AKPopup(titles: ProtocolEncryptionMode.allCases.map(\.label), selectedIndex: ProtocolEncryptionMode.allCases.firstIndex(of: s.protocolEncryption) ?? 0) { [weak self] idx in
                self?.mutate { $0.protocolEncryption = ProtocolEncryptionMode.allCases[idx] }
            }
            syncClosures.append { [weak encPopup] cfg in
                if let idx = ProtocolEncryptionMode.allCases.firstIndex(of: cfg.protocolEncryption) { encPopup?.selectItem(at: idx) }
            }
            v.addArrangedSubview(labeled("Bind Interface (Kill Switch)", ifacePopup))
            v.addArrangedSubview(labeled("Protocol Encryption (MSE/PE)", encPopup))
            v.addArrangedSubview(AKActionBtn(title: "Run Port & Kill-Switch Check") { [weak self] in self?.manager.runNetworkSelfCheck() })

            v.addArrangedSubview(sectionHeader("Discovery & Privacy"))
            v.addArrangedSubview(toggleRow("Enable DHT", \.enableDHT))
            v.addArrangedSubview(toggleRow("Enforce BEP 42 DHT Security", \.enforceBEP42))
            v.addArrangedSubview(toggleRow("Enable PEX (Peer Exchange)", \.enablePEX))
            v.addArrangedSubview(toggleRow("Enable LSD (Local Service Discovery)", \.enableLSD))
            v.addArrangedSubview(toggleRow("Anti-leech bad-client filter", \.antiLeechEnabled))
            v.addArrangedSubview(fieldRow("Offline GeoIP CSV Path", s.geoIPDatabasePath, placeholder: "Optional local CSV", syncRead: { $0.geoIPDatabasePath }) { [weak self] txt in self?.mutate { $0.geoIPDatabasePath = txt } })
            v.addArrangedSubview(sectionHeader("SOCKS5 Proxy & Tor/I2P"))
            v.addArrangedSubview(fieldRow("SOCKS5 Host", s.socks5Host ?? "", placeholder: "Disabled", syncRead: { $0.socks5Host ?? "" }) { [weak self] txt in self?.mutate { $0.socks5Host = txt.isEmpty ? nil : txt } })
            v.addArrangedSubview(fieldRow("SOCKS5 Port", "\(s.socks5Port)", width: 110, syncRead: { "\($0.socks5Port)" }) { [weak self] txt in self?.mutate { $0.socks5Port = UInt16(clamping: max(1, min(65535, Int(txt) ?? 1080))) } })
            v.addArrangedSubview(fieldRow("Tor SOCKS5 Port (.onion)", "\(s.torSOCKS5Port)", width: 110, syncRead: { "\($0.torSOCKS5Port)" }) { [weak self] txt in self?.mutate { $0.torSOCKS5Port = UInt16(clamping: max(1, min(65535, Int(txt) ?? 9050))) } })
            v.addArrangedSubview(fieldRow("I2P HTTP Proxy Port (.i2p)", "\(s.i2pHTTPProxyPort)", width: 110, syncRead: { "\($0.i2pHTTPProxyPort)" }) { [weak self] txt in self?.mutate { $0.i2pHTTPProxyPort = UInt16(clamping: max(1, min(65535, Int(txt) ?? 4444))) } })
        }
    }

    private func buildSeeding() -> NSView {
        scrollableStack { v in
            let s = manager.settings
            v.addArrangedSubview(sectionHeader("Queue"))
            v.addArrangedSubview(stepperRow("Max active downloads", value: Double(s.maxActiveDownloads), min: 1, max: 50, step: 1, syncRead: { Double($0.maxActiveDownloads) }) { [weak self] val in self?.mutate { $0.maxActiveDownloads = Int(val) } })
            v.addArrangedSubview(stepperRow("Max active uploads", value: Double(s.maxActiveUploads), min: 1, max: 50, step: 1, syncRead: { Double($0.maxActiveUploads) }) { [weak self] val in self?.mutate { $0.maxActiveUploads = Int(val) } })
            v.addArrangedSubview(toggleRow("Super-Seeding mode (BEP 16)", \.enableSuperSeeding))
            v.addArrangedSubview(sectionHeader("Stop Rules"))
            let ratioToggle = AKToggleBtn(title: "Stop seeding when ratio reaches target", initial: s.stopSeedingAtRatio != nil) { [weak self] on in
                self?.mutate { $0.stopSeedingAtRatio = on ? 2.0 : nil }
            }
            syncClosures.append { [weak ratioToggle] cfg in ratioToggle?.state = cfg.stopSeedingAtRatio != nil ? .on : .off }
            v.addArrangedSubview(ratioToggle)
            v.addArrangedSubview(fieldRow("Target Ratio", String(format: "%.1f", s.stopSeedingAtRatio ?? 2.0), width: 110, syncRead: { String(format: "%.1f", $0.stopSeedingAtRatio ?? 2.0) }) { [weak self] txt in if let d = Double(txt), d > 0 { self?.mutate { $0.stopSeedingAtRatio = d } } })
            v.addArrangedSubview(fieldRow("Stop after minutes (0=off)", "\(s.stopSeedingAfterMinutes ?? 0)", width: 110, syncRead: { "\($0.stopSeedingAfterMinutes ?? 0)" }) { [weak self] txt in let m = Int(txt) ?? 0; self?.mutate { $0.stopSeedingAfterMinutes = m > 0 ? m : nil } })
            let goalPopup = AKPopup(titles: SeedingGoalAction.allCases.map(\.label), selectedIndex: SeedingGoalAction.allCases.firstIndex(of: s.seedingGoalAction) ?? 0) { [weak self] idx in
                self?.mutate { $0.seedingGoalAction = SeedingGoalAction.allCases[idx] }
            }
            syncClosures.append { [weak goalPopup] cfg in
                if let idx = SeedingGoalAction.allCases.firstIndex(of: cfg.seedingGoalAction) { goalPopup?.selectItem(at: idx) }
            }
            v.addArrangedSubview(labeled("When Seeding Goal Reached", goalPopup))
            v.addArrangedSubview(pathRow("Archive Folder", s.archiveDirectoryPath.isEmpty ? "Not selected" : s.archiveDirectoryPath, syncRead: { $0.archiveDirectoryPath.isEmpty ? "Not selected" : $0.archiveDirectoryPath }) { [weak self] u in self?.mutate { $0.archiveDirectoryPath = u.path } })
            v.addArrangedSubview(sectionHeader("Per-Category Templates"))
            v.addArrangedSubview(NSStackView(views: [
                AKActionBtn(title: "Add \"Media\" Folder…") { [weak self] in
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    if p.runModal() == .OK, let u = p.url { self?.mutate { $0.categoryTemplates.removeAll { $0.category == "Media" }; $0.categoryTemplates.append(CategoryTemplate(category: "Media", saveDirectoryPath: u.path, stopSeedingAtRatio: 2.0)) } }
                },
                AKActionBtn(title: "Add \"Software\" Folder…") { [weak self] in
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    if p.runModal() == .OK, let u = p.url { self?.mutate { $0.categoryTemplates.removeAll { $0.category == "Software" }; $0.categoryTemplates.append(CategoryTemplate(category: "Software", saveDirectoryPath: u.path, stopSeedingAtRatio: 2.0)) } }
                }
            ]))
        }
    }

    private func buildAutomation() -> NSView {
        scrollableStack { v in
            let s = manager.settings
            v.addArrangedSubview(sectionHeader("Watch Folder & Cleanup"))
            v.addArrangedSubview(pathRow("Watch Folder", s.watchFolderURL?.path ?? "Disabled", syncRead: { $0.watchFolderURL?.path ?? "Disabled" }, onClear: { [weak self] in self?.mutate { $0.watchFolderURL = nil } }) { [weak self] u in self?.mutate { $0.watchFolderURL = u } })
            v.addArrangedSubview(toggleRow("Auto-delete imported .torrent files", \.autoDeleteTorrentFiles))
            v.addArrangedSubview(toggleRow("Auto-extract completed archives", \.autoExtractArchives))
            v.addArrangedSubview(toggleRow("Sleep Mac when all downloads complete", \.sleepWhenAllComplete))
            v.addArrangedSubview(sectionHeader("Indexers & Cloud Debrid"))
            v.addArrangedSubview(fieldRow("Prowlarr / Jackett URL", s.prowlarrURL, placeholder: "http://127.0.0.1:9696", syncRead: { $0.prowlarrURL }) { [weak self] txt in self?.mutate { $0.prowlarrURL = txt } })
            v.addArrangedSubview(fieldRow("Indexer API Key", s.prowlarrAPIKey, secure: true, syncRead: { $0.prowlarrAPIKey }) { [weak self] txt in self?.mutate { $0.prowlarrAPIKey = txt } })
            let dp = AKPopup(titles: CloudDebridProvider.allCases.map(\.label), selectedIndex: CloudDebridProvider.allCases.firstIndex(of: s.debridProvider) ?? 0) { [weak self] idx in
                self?.mutate { $0.debridProvider = CloudDebridProvider.allCases[idx] }
            }
            syncClosures.append { [weak dp] cfg in
                if let idx = CloudDebridProvider.allCases.firstIndex(of: cfg.debridProvider) { dp?.selectItem(at: idx) }
            }
            v.addArrangedSubview(labeled("Cloud Debrid Provider", dp))
            v.addArrangedSubview(fieldRow("Debrid API Key", s.debridAPIKey, secure: true, syncRead: { $0.debridAPIKey }) { [weak self] txt in self?.mutate { $0.debridAPIKey = txt } })
            v.addArrangedSubview(sectionHeader("Local REST API & Web UI"))
            v.addArrangedSubview(toggleRow("Enable localhost REST API & Web UI", \.enableRestAPI))
            v.addArrangedSubview(fieldRow("Port", "\(s.restAPIPort)", width: 110, syncRead: { "\($0.restAPIPort)" }) { [weak self] txt in self?.mutate { $0.restAPIPort = UInt16(clamping: max(1024, min(65535, Int(txt) ?? 8089))) } })
            v.addArrangedSubview(fieldRow("Bearer Token", s.restAPIToken, secure: true, syncRead: { $0.restAPIToken }) { [weak self] txt in self?.mutate { $0.restAPIToken = txt } })
            v.addArrangedSubview(toggleRow("Enable HTTPS / TLS (.p12)", \.restUseTLS))
            v.addArrangedSubview(fieldRow("TLS Cert (.p12) Path", s.restTLSCertPath, syncRead: { $0.restTLSCertPath }) { [weak self] txt in self?.mutate { $0.restTLSCertPath = txt } })
            v.addArrangedSubview(fieldRow("TLS Passphrase", s.restTLSPassphrase, secure: true, syncRead: { $0.restTLSPassphrase }) { [weak self] txt in self?.mutate { $0.restTLSPassphrase = txt } })
            v.addArrangedSubview(toggleRow("Allow LAN Access (0.0.0.0)", \.allowRESTLANAccess))
            v.addArrangedSubview(AKActionBtn(title: "Reveal Stored Tokens (Touch ID)…") { [weak self] in self?.revealSecrets() })
            v.addArrangedSubview(AKActionBtn(title: "Open Web UI in Browser") { [weak self] in
                guard let self else { return }
                let scheme = self.manager.settings.restUseTLS ? "https" : "http"
                if let u = URL(string: "\(scheme)://127.0.0.1:\(self.manager.settings.restAPIPort)/") { NSWorkspace.shared.open(u) }
            })
            v.addArrangedSubview(sectionHeader("Remote Thin-Client Mode (Bonjour _swifttor._tcp)"))
            scanBtn.title = "Scan LAN"; scanBtn.bezelStyle = .rounded; scanBtn.controlSize = .small; scanBtn.target = self; scanBtn.action = #selector(toggleBonjour)
            bonjourStack.orientation = .vertical; bonjourStack.alignment = .leading; bonjourStack.spacing = 4
            v.addArrangedSubview(scanBtn); v.addArrangedSubview(bonjourStack)
            v.addArrangedSubview(fieldRow("Daemon URL", s.remoteDaemonURL, placeholder: "http://mac-mini.local:8089", syncRead: { $0.remoteDaemonURL }) { [weak self] txt in self?.mutate { $0.remoteDaemonURL = txt } })
            v.addArrangedSubview(fieldRow("Daemon Token", s.remoteDaemonToken, secure: true, syncRead: { $0.remoteDaemonToken }) { [weak self] txt in self?.mutate { $0.remoteDaemonToken = txt } })
            v.addArrangedSubview(AKActionBtn(title: "Toggle Remote Mode") { [weak self] in guard let self else { return }; self.manager.toggleRemoteThinClient(!self.manager.remoteModeEnabled) })
        }
    }

    private func buildAppearance() -> NSView {
        scrollableStack { v in
            v.addArrangedSubview(sectionHeader("Live Preview"))

            previewTitle.font = .systemFont(ofSize: 13, weight: .semibold)
            previewSub.font = .systemFont(ofSize: 11)
            previewDL.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            previewUL.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            previewBar.progress = 0.68
            let topRow = NSStackView(views: [previewTitle, NSView(), previewBadge, previewContrastPill]); topRow.spacing = 6
            let botRow = NSStackView(views: [previewSub, NSView(), previewDL, previewUL]); botRow.spacing = 8
            let pStack = NSStackView(views: [topRow, previewBar, botRow])
            pStack.orientation = .vertical; pStack.spacing = 7; pStack.translatesAutoresizingMaskIntoConstraints = false
            previewCard.contentView.addSubview(pStack)
            NSLayoutConstraint.activate([
                pStack.topAnchor.constraint(equalTo: previewCard.contentView.topAnchor),
                pStack.leadingAnchor.constraint(equalTo: previewCard.contentView.leadingAnchor),
                pStack.trailingAnchor.constraint(equalTo: previewCard.contentView.trailingAnchor),
                pStack.bottomAnchor.constraint(equalTo: previewCard.contentView.bottomAnchor),
                topRow.widthAnchor.constraint(equalTo: pStack.widthAnchor),
                previewBar.widthAnchor.constraint(equalTo: pStack.widthAnchor),
                botRow.widthAnchor.constraint(equalTo: pStack.widthAnchor)
            ])
            v.addArrangedSubview(previewCard)
            previewCard.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true

            v.addArrangedSubview(sectionHeader("Theme"))
            let grid = NSStackView(); grid.orientation = .vertical; grid.spacing = 8
            let themes = AppTheme.allCases
            for start in stride(from: 0, to: themes.count, by: 3) {
                let row = NSStackView(); row.orientation = .horizontal; row.distribution = .fillEqually; row.spacing = 8
                for theme in themes[start..<min(start + 3, themes.count)] {
                    let card = AKThemeSwatchCard(theme: theme) { [weak self] picked in
                        self?.mutate { $0.theme.theme = picked }
                    }
                    themeCards[theme] = card
                    row.addArrangedSubview(card)
                }
                grid.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            }
            v.addArrangedSubview(grid)
            grid.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true

            v.addArrangedSubview(sectionHeader("Contrast"))
            contrastSeg.target = self; contrastSeg.action = #selector(contrastModeChanged)
            contrastSeg.controlSize = .small
            v.addArrangedSubview(labeled("Contrast Preset", contrastSeg))

            contrastSlider.isContinuous = true
            contrastSlider.target = self; contrastSlider.action = #selector(contrastSliderChanged)
            contrastSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
            contrastPctLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            contrastPctLabel.widthAnchor.constraint(equalToConstant: 42).isActive = true
            let sliderLbl = NSTextField(labelWithString: "Border & Text Contrast")
            sliderLbl.widthAnchor.constraint(equalToConstant: 205).isActive = true
            primaryLabels.append(sliderLbl)
            primaryLabels.append(contrastPctLabel)
            v.addArrangedSubview(NSStackView(views: [sliderLbl, contrastSlider, contrastPctLabel]))

            followContrastBtn.target = self; followContrastBtn.action = #selector(followContrastToggled)
            v.addArrangedSubview(followContrastBtn)

            v.addArrangedSubview(sectionHeader("Accent Color"))
            accentWell.widthAnchor.constraint(equalToConstant: 44).isActive = true
            accentWell.heightAnchor.constraint(equalToConstant: 24).isActive = true
            accentWell.target = self; accentWell.action = #selector(accentPicked)
            let accLbl = NSTextField(labelWithString: "Custom Accent")
            accLbl.widthAnchor.constraint(equalToConstant: 205).isActive = true
            primaryLabels.append(accLbl)
            v.addArrangedSubview(NSStackView(views: [
                accLbl,
                accentWell,
                AKActionBtn(title: "Use Theme Accent") { [weak self] in self?.mutate { $0.theme.customAccentHex = "" } },
                AKActionBtn(title: "Reset Appearance") { [weak self] in self?.mutate { $0.theme = ThemeConfig() } }
            ]))
        }
    }

    private func syncAppearanceUI(themeChanged: Bool) {
        let th = manager.settings.theme
        let p = AppKitTheme.effectivePalette
        for (theme, card) in themeCards {
            card.refreshSystemAppearanceIfNeeded()
            card.setSelected(theme == th.theme, accent: AppKitTheme.color(p.accent), border: AppKitTheme.color(p.border), borderWidth: CGFloat(p.borderWidth))
        }
        if let idx = ContrastMode.allCases.firstIndex(of: th.contrast), contrastSeg.selectedSegment != idx {
            contrastSeg.selectedSegment = idx
        }
        let effBoost = th.effectiveBoost(systemHighContrast: AppKitTheme.systemHighContrast)
        let targetSlider = (th.contrastBoost * 100.0).rounded()
        if abs(contrastSlider.doubleValue - targetSlider) > 0.5 {
            contrastSlider.doubleValue = targetSlider
        }
        contrastPctLabel.stringValue = "\(Int((effBoost * 100.0).rounded()))%"
        followContrastBtn.state = th.followSystemContrast ? .on : .off
        let targetAccent = AppKitTheme.color(p.accent)
        if AppKitPlatform.hexString(from: accentWell.color) != AppKitPlatform.hexString(from: targetAccent) {
            accentWell.color = targetAccent
        }

        previewCard.applyTheme(th)
        previewTitle.textColor = AppKitTheme.color(p.primaryText)
        previewSub.textColor = AppKitTheme.color(p.secondaryText)
        previewBar.tintColor = targetAccent
        if themeChanged { previewBar.refreshTheme() }
        previewDL.textColor = AppKitTheme.color(p.download)
        previewUL.textColor = AppKitTheme.color(p.upload)
        previewBadge.configure(text: "Private", color: AppKitTheme.color(p.warning))
        let ratioStr = String(format: "%.1f:1 • %@", p.textContrastRatio, p.wcagGrade)
        previewContrastPill.configure(text: ratioStr, color: p.textContrastRatio >= 7.0 ? AppKitTheme.color(p.upload) : AppKitTheme.color(p.warning))
    }

    @objc private func contrastModeChanged() {
        let idx = contrastSeg.selectedSegment
        guard idx >= 0, idx < ContrastMode.allCases.count else { return }
        let mode = ContrastMode.allCases[idx]
        mutate {
            $0.theme.contrast = mode
            $0.theme.contrastBoost = mode.defaultBoost
        }
    }

    @objc private func contrastSliderChanged() {
        let val = min(1.0, max(0.0, contrastSlider.doubleValue / 100.0))
        let mode: ContrastMode = val >= 0.8 ? .high : (val >= 0.3 ? .increased : .standard)
        mutate {
            $0.theme.contrastBoost = val
            $0.theme.contrast = mode
        }
    }

    @objc private func followContrastToggled() {
        let on = (followContrastBtn.state == .on)
        mutate { $0.theme.followSystemContrast = on }
    }

    @objc private func accentPicked() {
        let hex = AppKitPlatform.hexString(from: accentWell.color)
        mutate { $0.theme.customAccentHex = hex }
    }

    private func refreshBonjourList(themeSig: Int) {
        var h = Hasher(); h.combine(themeSig); h.combine(manager.discoveredDaemons.count)
        for d in manager.discoveredDaemons { h.combine(d.name); h.combine(d.urlString) }
        let sig = h.finalize()
        guard sig != lastBonjourSig else { return }
        lastBonjourSig = sig
        let primary = AppKitTheme.color(AppKitTheme.effectivePalette.primaryText)
        for vw in bonjourStack.arrangedSubviews { bonjourStack.removeArrangedSubview(vw); vw.removeFromSuperview() }
        for d in manager.discoveredDaemons {
            let l = NSTextField(labelWithString: "\(d.name) — \(d.urlString)"); l.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular); l.textColor = primary
            let use = AKActionBtn(title: "Use") { [weak self] in self?.mutate { $0.remoteDaemonURL = d.urlString } }
            bonjourStack.addArrangedSubview(NSStackView(views: [l, NSView(), use]))
        }
    }

    private func refreshBackupsMenu() {
        var h = Hasher(); h.combine(manager.settingsBackups.count)
        for u in manager.settingsBackups { h.combine(u.path) }
        let sig = h.finalize()
        guard sig != lastBackupsSig else { return }
        lastBackupsSig = sig
        backupMenuBtn.removeAllItems()
        backupMenuBtn.addItem(withTitle: "Restore Backup")
        if manager.settingsBackups.isEmpty {
            backupMenuBtn.addItem(withTitle: "No backups yet")
            backupMenuBtn.item(at: 1)?.isEnabled = false
        } else {
            for u in manager.settingsBackups {
                backupMenuBtn.addItem(withTitle: u.lastPathComponent)
                backupMenuBtn.lastItem?.representedObject = u
            }
        }
    }

    private func labeled(_ label: String, _ control: NSView) -> NSStackView {
        let l = NSTextField(labelWithString: label); l.widthAnchor.constraint(equalToConstant: 205).isActive = true
        primaryLabels.append(l)
        let s = NSStackView(views: [l, control]); s.spacing = 10
        control.widthAnchor.constraint(greaterThanOrEqualToConstant: 190).isActive = true
        return s
    }

    private func mutate(_ body: (inout EngineSettings) -> Void) {
        var s = manager.settings
        body(&s)
        guard s != manager.settings else { return }
        manager.applySettings(s)
        sync()
    }
    @objc private func toggleBonjour() { if manager.isScanningDaemons { manager.stopBonjourDiscovery() } else { manager.startBonjourDiscovery() }; sync() }
    @objc private func restoreBackupPicked(_ s: NSPopUpButton) { if let u = s.selectedItem?.representedObject as? URL { manager.restoreSettingsBackup(url: u) } }
    private func revealSecrets() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.manager.authenticateForSensitiveAction(reason: "Reveal stored API keys and tokens")
            guard ok, let win = self.view.window else { return }
            let s = self.manager.settings
            let a = NSAlert()
            a.messageText = "Stored Tokens & Keys"
            a.informativeText = [
                "REST Bearer Token: \(s.restAPIToken.isEmpty ? "(empty)" : s.restAPIToken)",
                "Daemon Token: \(s.remoteDaemonToken.isEmpty ? "(empty)" : s.remoteDaemonToken)",
                "Prowlarr API Key: \(s.prowlarrAPIKey.isEmpty ? "(empty)" : s.prowlarrAPIKey)",
                "Debrid API Key: \(s.debridAPIKey.isEmpty ? "(empty)" : s.debridAPIKey)",
                "TLS Passphrase: \(s.restTLSPassphrase.isEmpty ? "(empty)" : s.restTLSPassphrase)"
            ].joined(separator: "\n")
            a.addButton(withTitle: "Done")
            a.beginSheetModal(for: win) { _ in }
        }
    }
    @objc private func dayClicked(_ s: NSButton) {
        mutate { cfg in
            if cfg.turtleScheduleDays.contains(s.tag) {
                if cfg.turtleScheduleDays.count > 1 { cfg.turtleScheduleDays.removeAll { $0 == s.tag } }
            } else {
                cfg.turtleScheduleDays.append(s.tag); cfg.turtleScheduleDays.sort()
            }
        }
    }
}

@MainActor private final class AKToggleBtn: NSButton {
    private let handler: (Bool) -> Void
    init(title: String, initial: Bool, handler: @escaping (Bool) -> Void) { self.handler = handler; super.init(frame: .zero); setButtonType(.switch); self.title = title; self.state = initial ? .on : .off; target = self; action = #selector(go) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { handler(state == .on) }
}
@MainActor private final class AKActionBtn: NSButton {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) { self.handler = handler; super.init(frame: .zero); self.title = title; bezelStyle = .rounded; controlSize = .small; target = self; action = #selector(go) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { handler() }
}
@MainActor private final class AKStepper: NSStepper {
    private let handler: (Double) -> Void
    init(value: Double, min: Double, max: Double, step: Double, handler: @escaping (Double) -> Void) { self.handler = handler; super.init(frame: .zero); minValue = min; maxValue = max; increment = step; doubleValue = value; controlSize = .small; target = self; action = #selector(go) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { handler(doubleValue) }
}
@MainActor private final class AKPopup: NSPopUpButton {
    private let handler: (Int) -> Void
    init(titles: [String], selectedIndex: Int, handler: @escaping (Int) -> Void) { self.handler = handler; super.init(frame: .zero, pullsDown: false); addItems(withTitles: titles); if selectedIndex >= 0 && selectedIndex < titles.count { selectItem(at: selectedIndex) }; controlSize = .small; target = self; action = #selector(go) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func go() { handler(indexOfSelectedItem) }
}
@MainActor private final class AKTextField: NSTextField, NSTextFieldDelegate {
    private let handler: (String) -> Void
    private var lastCommitted: String
    init(value: String, placeholder: String, width: CGFloat, handler: @escaping (String) -> Void) { self.handler = handler; self.lastCommitted = value; super.init(frame: .zero); stringValue = value; placeholderString = placeholder; controlSize = .small; delegate = self; widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func syncCommitted(_ value: String) { lastCommitted = value }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard stringValue != lastCommitted else { return }
        lastCommitted = stringValue
        handler(stringValue)
    }
}
@MainActor private final class AKSecureField: NSSecureTextField, NSTextFieldDelegate {
    private let handler: (String) -> Void
    private var lastCommitted: String
    init(value: String, placeholder: String, width: CGFloat, handler: @escaping (String) -> Void) { self.handler = handler; self.lastCommitted = value; super.init(frame: .zero); stringValue = value; placeholderString = placeholder; controlSize = .small; delegate = self; widthAnchor.constraint(greaterThanOrEqualToConstant: width).isActive = true }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    func syncCommitted(_ value: String) { lastCommitted = value }
    func controlTextDidEndEditing(_ obj: Notification) {
        guard stringValue != lastCommitted else { return }
        lastCommitted = stringValue
        handler(stringValue)
    }
}

@MainActor
private final class AKThemeSwatchCard: NSView {
    private let theme: AppTheme
    private let onPick: (AppTheme) -> Void
    private let dot1 = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.surfaceBackground), size: 11)
    private let dot2 = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.accent), size: 11)
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private var lastSysDark: Bool?

    init(theme: AppTheme, onPick: @escaping (AppTheme) -> Void) {
        self.theme = theme
        self.onPick = onPick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        let dots = NSStackView(views: [dot1, dot2]); dots.spacing = 4

        titleLbl.stringValue = theme.label
        titleLbl.font = .systemFont(ofSize: 11.5, weight: .semibold)
        subLbl.stringValue = theme.subtitle
        subLbl.font = .systemFont(ofSize: 9.5)

        let stack = NSStackView(views: [dots, titleLbl, subLbl])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ])
        refreshSystemAppearanceIfNeeded()
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func refreshSystemAppearanceIfNeeded() {
        let sysDark = theme.isDark ?? AppKitTheme.systemIsDark
        guard sysDark != lastSysDark else { return }
        lastSysDark = sysDark
        let p = theme.basePalette(systemIsDark: sysDark)
        layer?.backgroundColor = AppKitTheme.color(p.windowBackground).cgColor
        dot1.setColor(AppKitTheme.color(p.surfaceBackground))
        dot1.layer?.borderWidth = 0.75
        dot1.layer?.borderColor = AppKitTheme.color(p.isDark ? ThemeRGB(hex: "#FFFFFF", a: 0.30) : ThemeRGB(hex: "#000000", a: 0.25)).cgColor
        dot2.setColor(AppKitTheme.color(p.accent))
        titleLbl.textColor = AppKitTheme.color(p.primaryText)
        subLbl.textColor = AppKitTheme.color(p.secondaryText)
    }

    func setSelected(_ selected: Bool, accent: NSColor, border: NSColor, borderWidth: CGFloat) {
        layer?.borderWidth = selected ? 2.0 : max(0.75, borderWidth)
        layer?.borderColor = (selected ? accent : border).cgColor
    }

    @objc private func clicked() { onPick(theme) }
}

// MARK: - Refined Searchable Help Guide with Topic Chips & Section Cards

@MainActor
final class AppKitHelpGuideVC: NSViewController, NSSearchFieldDelegate {
    private let embedded: Bool
    private var backdrop: AppKitGlassBackdropView?
    private let search = NSSearchField()
    private let docStack = NSStackView()
    private var selectedTopic: String? = nil
    private var lastThemeSig = 0
    private var lastQuery = ""
    private var lastTopic: String? = nil

    private static let sections: [(String, [(String, String)])] = [
        ("Status & Indicators", [
            ("Orange / Green / Red Dot", "Green = port-mapped or VPN interface active. Orange = unmapped / local only. Red = kill switch active (bound VPN interface offline)."),
            ("Orange Tortoise Icon", "Turtle Mode (alternative speed limits) is active manually, by schedule, or via Low Power Mode."),
            ("Diagnostics & Unclean Shutdown", "INFO / WARNING / ERROR logs appear in Diagnostics (⌥⌘L). Unclean shutdown notices prompt rechecking active torrents.")
        ]),
        ("Speed & Menu Bar", [
            ("Bottom-Left Download Speed Pill", "Click anywhere on the pill to open Download Speeds popup above the pill without overlapping the torrent list."),
            ("Download Speeds Popup Panel", "Smooth sparkline, live ↓/↑ speeds, peers, external IP, thermal state, shutdown timer, DL/UL caps, presets (∞/512K/1M/5M/10M), and Turtle Mode."),
            ("Menu Bar Speed Monitor", "Native template NSStatusItem icon with live ↓ download (or ↑ upload when seeding) speed; icon stays unthemed while the popover tray follows your active theme. Includes sparkline, top 4 torrents, Turtle Mode, Pause/Resume All, Add Magnet, Help, Quit, and .torrent/magnet drop target.")
        ]),
        ("Torrent List & Badges", [
            ("States & Capsule Badges", "Downloading (blue), Seeding/Completed (green), Paused (gray), Checking/Fetching Metadata (spinner), Error (red). Private disables DHT/PEX/LSD (BEP 27); Seq enables sequential mode."),
            ("Table Mode & Bulk Actions", "Toggle Card-Row vs. Multi-Column Table mode with Peers/Ratio/ETA toggles. Select 2+ rows for Bulk Pause, Resume, Tag, Trackers, and Remove (asks confirmation before deleting files or moving to Trash).")
        ]),
        ("Inspector & Flags", [
            ("5 Inspector Tabs", "Overview (smooth sparkline, metadata, AI summary, strategy), Files (tree, regex, Play/IINA/VLC/Quick Look, per-file priority), Peers, Trackers, and interactive Pieces heatmap."),
            ("Peer Flags", "D = Downloading • U = Uploading • I = We are interested • i = Peer is interested • P = BEP 21 partial seed • H/h = BEP 55 holepunch."),
            ("Piece Colors", "Green = Complete • Orange = In Progress • Medium Gray = Missing • Faint Gray = Skipped.")
        ]),
        ("Settings", [
            ("Core Tabs", "General (storage, APFS clone, Touch ID, backups), Bandwidth (limits, cache, Turtle schedule, monthly quota), Network (port, kill switch, BEP 42/55, SOCKS5, Tor/I2P), Seeding (stop rules, archive, templates), Automation (Watch folder, Prowlarr, Debrid, Reveal Stored Tokens via Touch ID, REST/TLS/LAN, Bonjour, Remote), Appearance (9 themes, contrast, custom accent), Help."),
            ("Themes & Contrast", "Choose from 9 built-in themes (System, Graphite, Midnight, OLED Black, Nord, Solarized Dark, Solarized Light, Paper, Forest), switch Contrast between Standard, Increased, and High (or fine-tune Border & Text Contrast from 0–100%), follow macOS Accessibility Increase Contrast automatically, pick a custom accent color, and verify the live WCAG contrast ratio inside Settings → Appearance. The menu bar icon stays unthemed while the popover tray follows your theme."),
            ("Security & Headless CLI", "Secrets live in macOS Keychain (never plaintext in settings.json or iCloud KV sync). REST uses constant-time Bearer auth, loopback Host DNS-rebinding protection, and CSP/XFO/nosniff headers; archives are checked for Zip-Slip before extraction; SSDP rejects non-LAN control URLs. Pass tokens to swifttor-cli daemon via SWIFTTOR_REST_TOKEN."),
            ("Pure AppKit Target", "Single SwiftTor-AppKit.app binary targeting macOS 15+ (runs identically on macOS 15 and macOS 26+) with solid themed surfaces, zero Liquid Glass, and zero SwiftUI/Charts linkage.")
        ]),
        ("Shortcuts", [
            ("Keyboard Shortcuts", "⌘O Open .torrent • ⌘M Add Magnet • ⇧⌘M Clipboard Magnet • ⌘K Command Palette • ⌥⌘L Diagnostics • ⌘Z Undo • ⇧⌘Z Redo • Space Quick Look • ⌘, Settings • ⌘? Help • ⌘Q Quit")
        ])
    ]

    init(embedded: Bool) { self.embedded = embedded; super.init(nibName: nil, bundle: nil) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: embedded ? 600 : 740, height: embedded ? 500 : 640))
        search.placeholderString = "Search features, flags, indicators, shortcuts…"; search.delegate = self
        let topicPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        topicPopup.controlSize = .small
        topicPopup.addItem(withTitle: "All Topics")
        for (sec, _) in Self.sections { topicPopup.addItem(withTitle: sec) }
        topicPopup.target = self; topicPopup.action = #selector(topicPicked(_:))
        topicPopup.setContentHuggingPriority(.required, for: .horizontal)

        let filterRow = NSStackView(views: [search, topicPopup])
        filterRow.orientation = .horizontal; filterRow.spacing = 8

        docStack.orientation = .vertical; docStack.alignment = .leading; docStack.spacing = 10
        docStack.edgeInsets = NSEdgeInsets(top: 10, left: 2, bottom: 12, right: 2); docStack.translatesAutoresizingMaskIntoConstraints = false
        let clip = FlippedClipView(); clip.documentView = docStack; clip.drawsBackground = false
        let sc = NSScrollView(); sc.contentView = clip; sc.hasVerticalScroller = true; sc.autohidesScrollers = true; sc.drawsBackground = false
        docStack.topAnchor.constraint(equalTo: clip.topAnchor).isActive = true
        docStack.leadingAnchor.constraint(equalTo: clip.leadingAnchor).isActive = true
        docStack.trailingAnchor.constraint(equalTo: clip.trailingAnchor).isActive = true

        if !embedded {
            let bg = AppKitGlassBackdropView(target: .sheetsAndPanels)
            bg.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(bg)
            backdrop = bg
            NSLayoutConstraint.activate([
                bg.topAnchor.constraint(equalTo: root.topAnchor), bg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
                bg.trailingAnchor.constraint(equalTo: root.trailingAnchor), bg.bottomAnchor.constraint(equalTo: root.bottomAnchor)
            ])
        }
        let v = NSStackView(views: [filterRow, sc]); v.orientation = .vertical; v.alignment = .leading; v.spacing = 10
        v.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -24).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        render(force: true)
    }

    func applyTheme() {
        backdrop?.applyTheme(AppKitTheme.current)
        let sig = AppKitTheme.renderSignature
        if sig != lastThemeSig {
            render(force: true)
        }
    }

    @objc private func topicPicked(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        selectedTopic = (idx <= 0) ? nil : Self.sections[idx - 1].0
        render(force: false)
    }

    func controlTextDidChange(_ obj: Notification) { render(force: false) }

    private func render(force: Bool) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let sig = AppKitTheme.renderSignature
        if !force && q == lastQuery && selectedTopic == lastTopic && sig == lastThemeSig {
            return
        }
        lastQuery = q
        lastTopic = selectedTopic
        lastThemeSig = sig

        let p = AppKitTheme.effectivePalette
        let accent = AppKitTheme.color(p.accent)
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)

        for vw in docStack.arrangedSubviews { docStack.removeArrangedSubview(vw); vw.removeFromSuperview() }
        for (sec, items) in Self.sections {
            if let topic = selectedTopic, topic != sec { continue }
            let matched = q.isEmpty ? items : items.filter { $0.0.lowercased().contains(q) || $0.1.lowercased().contains(q) || sec.lowercased().contains(q) }
            guard !matched.isEmpty else { continue }
            let card = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 10, padding: 12)
            let st = NSStackView(); st.orientation = .vertical; st.alignment = .leading; st.spacing = 8; st.translatesAutoresizingMaskIntoConstraints = false
            let hdr = NSTextField(labelWithString: sec.uppercased()); hdr.font = .systemFont(ofSize: 10.5, weight: .bold); hdr.textColor = accent
            st.addArrangedSubview(hdr)
            for (title, desc) in matched {
                let t = NSTextField(labelWithString: title); t.font = .systemFont(ofSize: 12.5, weight: .semibold); t.textColor = primary
                let d = NSTextField(wrappingLabelWithString: desc); d.font = .systemFont(ofSize: 11.5); d.textColor = secondary
                let row = NSStackView(views: [t, d]); row.orientation = .vertical; row.alignment = .leading; row.spacing = 2
                st.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true
            }
            card.contentView.addSubview(st)
            NSLayoutConstraint.activate([st.topAnchor.constraint(equalTo: card.contentView.topAnchor), st.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor), st.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor), st.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)])
            docStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: docStack.widthAnchor, constant: -4).isActive = true
        }
    }
}
