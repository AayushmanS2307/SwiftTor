import AppKit
import TorrentCore
import TorrentEngine

/// Refined pure AppKit `.sourceList` `NSOutlineView` sidebar + polished bottom-left Speed Pill
/// and expandable Download Speeds popup panel (smooth sparkline, accented preset pills, caps, timer, Turtle).
@MainActor
final class AppKitSidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    private let manager: TorrentManager
    private let backdrop = AppKitGlassBackdropView(target: .sidebar)
    private let outlineView = NSOutlineView()
    private let scrollView = NSScrollView()

    private let footerStack = NSStackView()
    private let popupCard = AppKitCardView(target: .speedPill, cornerRadius: 12, padding: 10)
    private let popupTitleLabel = NSTextField(labelWithString: "Download Speeds")
    private let popupCloseBtn = NSButton()
    private let popupSparkline = SpeedSparklineView(showPeakAxis: false)
    private let liveDownLabel = NSTextField(labelWithString: "↓ 0 B/s")
    private let liveUpLabel = NSTextField(labelWithString: "↑ 0 B/s")
    private let peersLabel = NSTextField(labelWithString: "")
    private let extIPLabel = NSTextField(labelWithString: "")
    private let thermalLabel = NSTextField(labelWithString: "")
    private let thermalRow = NSStackView()
    private let timerButton = NSPopUpButton()
    private let limitsHeaderLabel = NSTextField(labelWithString: "Speed Limits (KB/s)")
    private let dlIconView = NSImageView()
    private let ulIconView = NSImageView()
    private let dlLimitField = NSTextField()
    private let ulLimitField = NSTextField()
    private let dlUnitLabel = NSTextField(labelWithString: "∞")
    private let ulUnitLabel = NSTextField(labelWithString: "∞")
    private var secondaryLabels: [NSTextField] = []
    private var presetButtons: [NSButton] = []
    private let turtleToggleButton = NSButton()
    private var popupVisible = false
    private var lastThemeSig = 0
    private var lastPopupVisible: Bool?
    private var lastTurtleState: Bool?
    private var lastPresetDLKB: Int?
    private var lastPresetThemeSig = 0

    private let pillButton = NSView()
    private let pillGlass = AppKitGlassBackdropView(target: .speedPill, cornerRadius: 14, fadeBackingFromZero: true)
    private let pillDownLabel = NSTextField(labelWithString: "↓ 0 B/s")
    private let pillUpLabel = NSTextField(labelWithString: "↑ 0 B/s")
    private let pillDot = NSView()
    private let pillBrandLabel = NSTextField(labelWithString: "SwiftTor • \(AppKitPlatform.buildChannelLabel)")
    private let pillTurtleIcon = NSImageView()
    private let pillChevron = NSImageView()
    private var lastDotColor: NSColor?
    private var lastTimerLabel = "Off"

    private enum SidebarItem: Equatable {
        case filter(SidebarFilter, Int)
        case category(String, Bool)
        case smartFilter(UUID, String, String, Bool)
        case tag(String, Bool)
    }

    private struct SectionModel {
        let title: String
        let items: [SidebarItem]
    }

    private final class SidebarBox: NSObject {
        let value: SidebarItem
        init(_ value: SidebarItem) { self.value = value }
    }

    private var sections: [SectionModel] = []
    private var sectionBoxes: [String: [SidebarBox]] = [:]
    private var lastSignature = 0
    private var isUpdatingSelection = false

    init(manager: TorrentManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(backdrop)

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarCol"))
        col.resizingMask = .autoresizingMask
        outlineView.addTableColumn(col)
        outlineView.outlineTableColumn = col
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.floatsGroupRows = false
        outlineView.rowHeight = 24
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.backgroundColor = .clear

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        buildFooter()

        root.addSubview(scrollView)
        root.addSubview(footerStack)

        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: root.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: root.topAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -4),

            footerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            footerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            footerStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])

        self.view = root
        sync()
    }

    private func buildFooter() {
        footerStack.orientation = .vertical
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        let popV = NSStackView()
        popV.orientation = .vertical
        popV.alignment = .leading
        popV.spacing = 6
        popV.translatesAutoresizingMaskIntoConstraints = false

        popupTitleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        popupCloseBtn.image = AppKitPlatform.safeImage("xmark.circle.fill", description: "Close")
        popupCloseBtn.target = self
        popupCloseBtn.action = #selector(togglePopup)
        popupCloseBtn.isBordered = false
        let header = NSStackView(views: [popupTitleLabel, NSView(), popupCloseBtn])
        header.orientation = .horizontal
        popV.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        popupSparkline.translatesAutoresizingMaskIntoConstraints = false
        popupSparkline.heightAnchor.constraint(equalToConstant: 56).isActive = true
        popV.addArrangedSubview(popupSparkline)
        popupSparkline.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        // Live row with separate themed readouts
        let liveKey = NSTextField(labelWithString: "Live"); liveKey.font = .systemFont(ofSize: 10); secondaryLabels.append(liveKey)
        liveDownLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        liveUpLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let liveRow = NSStackView(views: [liveKey, NSView(), liveDownLabel, liveUpLabel])
        liveRow.spacing = 6
        popV.addArrangedSubview(liveRow); liveRow.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        func kvRow(_ k: String, _ v: NSTextField) -> NSStackView {
            let l = NSTextField(labelWithString: k); l.font = .systemFont(ofSize: 10); secondaryLabels.append(l)
            v.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); secondaryLabels.append(v)
            return NSStackView(views: [l, NSView(), v])
        }
        let r2 = kvRow("Active / Peers", peersLabel); popV.addArrangedSubview(r2); r2.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true
        let r3 = kvRow("External IP", extIPLabel); popV.addArrangedSubview(r3); r3.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        let tLbl = NSTextField(labelWithString: "Thermal"); tLbl.font = .systemFont(ofSize: 10); secondaryLabels.append(tLbl)
        thermalLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        thermalRow.orientation = .horizontal; thermalRow.addArrangedSubview(tLbl); thermalRow.addArrangedSubview(NSView()); thermalRow.addArrangedSubview(thermalLabel)
        thermalRow.isHidden = true
        popV.addArrangedSubview(thermalRow); thermalRow.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        let sLbl = NSTextField(labelWithString: "Shutdown Timer"); sLbl.font = .systemFont(ofSize: 10); secondaryLabels.append(sLbl)
        timerButton.controlSize = .mini; timerButton.pullsDown = true; timerButton.target = self; timerButton.action = #selector(timerMenuPicked(_:))
        timerButton.addItems(withTitles: ["Off", "Stop & Quit in 30 min", "Stop & Quit in 1 hr", "Stop & Quit in 2 hrs", "Pause All in 2 hrs", "Cancel Timer"])
        let tRow = NSStackView(views: [sLbl, NSView(), timerButton])
        popV.addArrangedSubview(tRow); tRow.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        let sep1 = NSBox(); sep1.boxType = .separator; popV.addArrangedSubview(sep1); sep1.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        limitsHeaderLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        popV.addArrangedSubview(limitsHeaderLabel)

        dlIconView.image = AppKitPlatform.safeImage("arrow.down", description: "Download limit")
        ulIconView.image = AppKitPlatform.safeImage("arrow.up", description: "Upload limit")
        for (isDL, icon, field, unit) in [(true, dlIconView, dlLimitField, dlUnitLabel), (false, ulIconView, ulLimitField, ulUnitLabel)] {
            icon.widthAnchor.constraint(equalToConstant: 12).isActive = true
            field.controlSize = .small; field.alignment = .right; field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            field.placeholderString = "0"; field.delegate = self
            unit.font = .systemFont(ofSize: 10); secondaryLabels.append(unit); unit.alignment = .right; unit.widthAnchor.constraint(equalToConstant: 30).isActive = true
            let row = NSStackView(views: [icon, field, unit]); row.spacing = 6
            popV.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

            if isDL {
                let pRow = NSStackView(); pRow.orientation = .horizontal; pRow.distribution = .fillEqually; pRow.spacing = 4
                for (lbl, kb) in [("∞", 0), ("512K", 512), ("1M", 1024), ("5M", 5120), ("10M", 10240)] {
                    let b = NSButton(title: lbl, target: self, action: #selector(presetClicked(_:)))
                    b.tag = kb; b.controlSize = .mini; b.isBordered = false; b.wantsLayer = true
                    b.layer?.cornerRadius = 4; b.layer?.cornerCurve = .continuous
                    b.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
                    b.heightAnchor.constraint(equalToConstant: 18).isActive = true
                    presetButtons.append(b)
                    pRow.addArrangedSubview(b)
                }
                popV.addArrangedSubview(pRow); pRow.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true
            }
        }

        let sep2 = NSBox(); sep2.boxType = .separator; popV.addArrangedSubview(sep2); sep2.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        turtleToggleButton.title = "Enable Turtle Mode"
        turtleToggleButton.image = AppKitPlatform.safeImage("tortoise", description: "Turtle Mode")
        turtleToggleButton.imagePosition = .imageLeading
        turtleToggleButton.bezelStyle = .rounded; turtleToggleButton.controlSize = .small
        turtleToggleButton.target = self; turtleToggleButton.action = #selector(toggleTurtle)
        popV.addArrangedSubview(turtleToggleButton)
        turtleToggleButton.widthAnchor.constraint(equalTo: popV.widthAnchor).isActive = true

        popupCard.contentView.addSubview(popV)
        NSLayoutConstraint.activate([
            popV.topAnchor.constraint(equalTo: popupCard.contentView.topAnchor),
            popV.leadingAnchor.constraint(equalTo: popupCard.contentView.leadingAnchor),
            popV.trailingAnchor.constraint(equalTo: popupCard.contentView.trailingAnchor),
            popV.bottomAnchor.constraint(equalTo: popupCard.contentView.bottomAnchor)
        ])
        popupCard.isHidden = true

        // Bottom clickable pill
        pillButton.wantsLayer = true
        pillButton.layer?.cornerCurve = .continuous
        pillButton.layer?.cornerRadius = 14
        pillButton.layer?.masksToBounds = true
        pillButton.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.78).cgColor
        pillButton.layer?.borderWidth = 0.75
        pillButton.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.38).cgColor
        pillGlass.translatesAutoresizingMaskIntoConstraints = false
        pillButton.addSubview(pillGlass)
        pillButton.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(togglePopup)))

        pillDownLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        pillUpLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        pillDot.wantsLayer = true; pillDot.layer?.cornerRadius = 3.5; pillDot.translatesAutoresizingMaskIntoConstraints = false
        pillDot.widthAnchor.constraint(equalToConstant: 7).isActive = true; pillDot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        pillBrandLabel.font = .systemFont(ofSize: 10); secondaryLabels.append(pillBrandLabel)
        pillTurtleIcon.image = AppKitPlatform.safeImage("tortoise.fill", description: "Turtle"); pillTurtleIcon.isHidden = true
        pillChevron.image = AppKitPlatform.safeImage("chevron.up", description: "Expand")

        let rowTop = NSStackView(views: [pillDownLabel, NSView(), pillUpLabel])
        let rowBot = NSStackView(views: [pillDot, pillBrandLabel, NSView(), pillTurtleIcon, pillChevron]); rowBot.spacing = 5
        let pillStack = NSStackView(views: [rowTop, rowBot]); pillStack.orientation = .vertical; pillStack.spacing = 4; pillStack.translatesAutoresizingMaskIntoConstraints = false
        pillButton.addSubview(pillStack)
        NSLayoutConstraint.activate([
            pillGlass.topAnchor.constraint(equalTo: pillButton.topAnchor), pillGlass.leadingAnchor.constraint(equalTo: pillButton.leadingAnchor),
            pillGlass.trailingAnchor.constraint(equalTo: pillButton.trailingAnchor), pillGlass.bottomAnchor.constraint(equalTo: pillButton.bottomAnchor),
            pillStack.topAnchor.constraint(equalTo: pillButton.topAnchor, constant: 8), pillStack.leadingAnchor.constraint(equalTo: pillButton.leadingAnchor, constant: 12),
            pillStack.trailingAnchor.constraint(equalTo: pillButton.trailingAnchor, constant: -12), pillStack.bottomAnchor.constraint(equalTo: pillButton.bottomAnchor, constant: -8),
            rowTop.widthAnchor.constraint(equalTo: pillStack.widthAnchor), rowBot.widthAnchor.constraint(equalTo: pillStack.widthAnchor)
        ])

        footerStack.addArrangedSubview(popupCard)
        footerStack.addArrangedSubview(pillButton)
        popupCard.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        pillButton.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
    }

    func sync() {
        let p = AppKitTheme.effectivePalette
        let themeSig = AppKitTheme.renderSignature
        let themeChanged = (themeSig != lastThemeSig)
        lastThemeSig = themeSig

        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let dlColor = AppKitTheme.color(p.download)
        let ulColor = AppKitTheme.color(p.upload)
        let warnColor = AppKitTheme.color(p.warning)
        let errColor = AppKitTheme.color(p.error)
        let accentColor = AppKitTheme.color(p.accent)

        if themeChanged {
            backdrop.applyTheme(manager.settings.theme)
            pillGlass.applyTheme(manager.settings.theme)
            popupCard.applyTheme(manager.settings.theme)
            pillButton.layer?.backgroundColor = AppKitTheme.color(p.elevatedBackground).cgColor
            pillButton.layer?.borderWidth = CGFloat(p.borderWidth)
            pillButton.layer?.borderColor = AppKitTheme.color(p.border).cgColor
            popupTitleLabel.textColor = primary
            popupCloseBtn.contentTintColor = secondary
            for lbl in secondaryLabels { lbl.textColor = secondary }
            dlIconView.contentTintColor = dlColor
            ulIconView.contentTintColor = ulColor
            pillDownLabel.textColor = dlColor
            pillUpLabel.textColor = ulColor
            liveDownLabel.textColor = dlColor
            liveUpLabel.textColor = ulColor
            pillTurtleIcon.contentTintColor = warnColor
            pillChevron.contentTintColor = secondary
        }

        var nextSections: [SectionModel] = [
            SectionModel(title: "Library", items: SidebarFilter.allCases.map { .filter($0, manager.count(for: $0)) }),
            SectionModel(title: "Categories", items: manager.categories.map { .category($0, manager.selectedCategory == $0) })
        ]
        if !manager.settings.savedSmartFilters.isEmpty {
            nextSections.append(SectionModel(
                title: "Smart Filters",
                items: manager.settings.savedSmartFilters.map { .smartFilter($0.id, $0.name, $0.query, manager.selectedSmartFilterID == $0.id) }
            ))
        }
        if !manager.allTags.isEmpty {
            nextSections.append(SectionModel(
                title: "Tags",
                items: manager.allTags.map { .tag($0, manager.selectedTag == $0) }
            ))
        }

        var hasher = Hasher()
        hasher.combine(themeSig)
        for sec in nextSections {
            hasher.combine(sec.title)
            for item in sec.items {
                switch item {
                case .filter(let f, let c): hasher.combine(0); hasher.combine(f); hasher.combine(c)
                case .category(let n, let s): hasher.combine(1); hasher.combine(n); hasher.combine(s)
                case .smartFilter(let id, let n, _, let s): hasher.combine(2); hasher.combine(id); hasher.combine(n); hasher.combine(s)
                case .tag(let t, let s): hasher.combine(3); hasher.combine(t); hasher.combine(s)
                }
            }
        }
        let sig = hasher.finalize()
        if sig != lastSignature {
            lastSignature = sig
            sections = nextSections
            sectionBoxes.removeAll(keepingCapacity: true)
            for sec in sections { sectionBoxes[sec.title] = sec.items.map(SidebarBox.init) }
            isUpdatingSelection = true
            outlineView.reloadData()
            for sec in sections { outlineView.expandItem(sec.title) }
            restoreSelection()
            isUpdatingSelection = false
        }

        pillDownLabel.stringValue = "↓ \(AppKitFormat.compactSpeed(manager.globalDownloadRate))"
        pillUpLabel.stringValue = "↑ \(AppKitFormat.compactSpeed(manager.globalUploadRate))"
        let dotColor: NSColor
        let dotTip: String
        if let bound = manager.settings.bindInterfaceName, !bound.isEmpty {
            dotColor = manager.isBoundInterfaceActive ? ulColor : errColor
            dotTip = manager.isBoundInterfaceActive ? "VPN interface \(bound) active" : "Kill switch active: \(bound) offline!"
        } else {
            dotColor = manager.isPortMapped ? ulColor : warnColor
            dotTip = manager.portMappingSummary
        }
        if lastDotColor != dotColor {
            lastDotColor = dotColor
            pillDot.layer?.backgroundColor = dotColor.cgColor
        }
        if pillDot.toolTip != dotTip { pillDot.toolTip = dotTip }
        pillTurtleIcon.isHidden = !manager.settings.turtleModeEnabled
        if lastPopupVisible != popupVisible {
            lastPopupVisible = popupVisible
            pillChevron.image = AppKitPlatform.safeImage(popupVisible ? "chevron.down" : "chevron.up")
        }

        popupCard.isHidden = !popupVisible
        if popupVisible {
            popupSparkline.update(samples: manager.globalSpeedHistory)
            liveDownLabel.stringValue = "↓ \(AppKitFormat.compactSpeed(manager.globalDownloadRate))"
            liveUpLabel.stringValue = "↑ \(AppKitFormat.compactSpeed(manager.globalUploadRate))"
            let totalPeers = manager.torrents.reduce(0) { $0 + $1.connectedPeers }
            peersLabel.stringValue = "\(manager.activeDownloadCount) dl • \(totalPeers) peers"
            extIPLabel.stringValue = manager.externalIPv4 ?? "Checking…"
            thermalRow.isHidden = manager.thermalLevel == .nominal
            thermalLabel.stringValue = manager.thermalLevel.rawValue
            thermalLabel.textColor = manager.thermalLevel.shouldThrottle ? errColor : warnColor

            let isTurtle = manager.settings.turtleModeEnabled
            limitsHeaderLabel.stringValue = isTurtle ? "Alt Speed Limits (KB/s)" : "Speed Limits (KB/s)"
            limitsHeaderLabel.textColor = isTurtle ? warnColor : secondary
            let dlKB = Int((isTurtle ? manager.settings.turtleDownloadLimitBytesPerSec : manager.settings.globalDownloadLimitBytesPerSec) / 1024)
            let ulKB = Int((isTurtle ? manager.settings.turtleUploadLimitBytesPerSec : manager.settings.globalUploadLimitBytesPerSec) / 1024)
            if dlLimitField.currentEditor() == nil { dlLimitField.stringValue = "\(dlKB)" }
            if ulLimitField.currentEditor() == nil { ulLimitField.stringValue = "\(ulKB)" }
            dlUnitLabel.stringValue = dlKB == 0 ? "∞" : "KB/s"
            ulUnitLabel.stringValue = ulKB == 0 ? "∞" : "KB/s"
            if lastPresetDLKB != dlKB || lastPresetThemeSig != themeSig {
                lastPresetDLKB = dlKB
                lastPresetThemeSig = themeSig
                for b in presetButtons {
                    let active = (b.tag == dlKB)
                    b.layer?.backgroundColor = (active ? accentColor.withAlphaComponent(0.22) : secondary.withAlphaComponent(0.14)).cgColor
                    b.contentTintColor = active ? accentColor : secondary
                    b.attributedTitle = NSAttributedString(
                        string: b.title,
                        attributes: [
                            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: active ? .semibold : .regular),
                            .foregroundColor: active ? accentColor : secondary
                        ]
                    )
                }
            }
            if lastTurtleState != isTurtle || themeChanged {
                lastTurtleState = isTurtle
                let tTitle = isTurtle ? "Disable Turtle Mode" : "Enable Turtle Mode"
                turtleToggleButton.image = AppKitPlatform.safeImage(isTurtle ? "tortoise.fill" : "tortoise")
                turtleToggleButton.contentTintColor = isTurtle ? warnColor : accentColor
                AppKitPlatform.styleButton(turtleToggleButton, title: tTitle, color: isTurtle ? warnColor : primary)
            }
            let nextTimerLabel = manager.sessionShutdownDeadline.map { "In \(max(1, Int(ceil($0.timeIntervalSinceNow / 60))))m" } ?? "Off"
            if lastTimerLabel != nextTimerLabel {
                lastTimerLabel = nextTimerLabel
                timerButton.item(at: 0)?.title = nextTimerLabel
            }
        }
    }

    private func restoreSelection() {
        for row in 0..<outlineView.numberOfRows {
            guard let box = outlineView.item(atRow: row) as? SidebarBox else { continue }
            let matched: Bool = switch box.value {
            case .category(let n, _): manager.selectedCategory == n
            case .smartFilter(let id, _, _, _): manager.selectedSmartFilterID == id
            case .tag(let t, _): manager.selectedTag == t
            case .filter(let f, _):
                manager.selectedCategory == nil && manager.selectedTag == nil && manager.selectedSmartFilterID == nil && f == manager.selectedFilter
            }
            if matched {
                outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                return
            }
        }
    }

    @objc private func togglePopup() { popupVisible.toggle(); sync() }
    @objc private func toggleTurtle() { manager.toggleTurtleMode() }
    @objc private func presetClicked(_ sender: NSButton) { applyLimit(kb: sender.tag, isDownload: true) }

    @objc private func timerMenuPicked(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 1: manager.startSessionTimer(minutes: 30)
        case 2: manager.startSessionTimer(minutes: 60)
        case 3: manager.startSessionTimer(minutes: 120)
        case 4: manager.startSessionTimer(minutes: 120, quitWhenDone: false)
        case 5: manager.cancelSessionTimer()
        default: break
        }
        sync()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField else { return }
        if let bytes = AppKitPlatform.parseKBpsToBytes(tf.stringValue) {
            applyLimitBytes(bytes, isDownload: tf === dlLimitField)
        } else {
            sync()
        }
    }

    private func applyLimit(kb: Int, isDownload: Bool) {
        let (bytes, overflow) = Int64(max(0, kb)).multipliedReportingOverflow(by: 1024)
        applyLimitBytes(overflow ? Int64.max : bytes, isDownload: isDownload)
    }

    private func applyLimitBytes(_ bytes: Int64, isDownload: Bool) {
        var s = manager.settings
        let currentBytes: Int64 = s.turtleModeEnabled
            ? (isDownload ? s.turtleDownloadLimitBytesPerSec : s.turtleUploadLimitBytesPerSec)
            : (isDownload ? s.globalDownloadLimitBytesPerSec : s.globalUploadLimitBytesPerSec)
        guard bytes != currentBytes else { return }
        if s.turtleModeEnabled {
            if isDownload { s.turtleDownloadLimitBytesPerSec = bytes } else { s.turtleUploadLimitBytesPerSec = bytes }
        } else {
            if isDownload { s.globalDownloadLimitBytesPerSec = bytes } else { s.globalUploadLimitBytesPerSec = bytes }
        }
        manager.applySettings(s)
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return sections.count }
        if let title = item as? String { return sectionBoxes[title]?.count ?? 0 }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return sections[index].title }
        if let title = item as? String, let kids = sectionBoxes[title] { return kids[index] }
        return ""
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { item is String }
    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is String }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { item is SidebarBox }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let title = item as? String {
            let id = NSUserInterfaceItemIdentifier("Hdr")
            let c = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
                let v = NSTableCellView(); v.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.font = .systemFont(ofSize: 10.5, weight: .semibold)
                tf.translatesAutoresizingMaskIntoConstraints = false
                v.addSubview(tf); v.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
                    tf.centerYAnchor.constraint(equalTo: v.centerYAnchor)
                ])
                return v
            }()
            c.textField?.stringValue = title.uppercased()
            c.textField?.textColor = AppKitTheme.color(AppKitTheme.effectivePalette.secondaryText)
            return c
        }
        guard let box = item as? SidebarBox else { return nil }
        let id = NSUserInterfaceItemIdentifier("Row")
        let c = outlineView.makeView(withIdentifier: id, owner: self) as? AppKitSidebarRowView ?? {
            let v = AppKitSidebarRowView(); v.identifier = id; return v
        }()
        switch box.value {
        case .filter(let f, let count): c.configure(title: f.rawValue, symbol: f.systemImage, trailing: count > 0 ? "\(count)" : nil, checked: false, tip: nil)
        case .category(let n, let sel): c.configure(title: n, symbol: "tag", trailing: nil, checked: sel, tip: nil)
        case .smartFilter(_, let n, let q, let sel): c.configure(title: n, symbol: "line.3.horizontal.decrease.circle", trailing: nil, checked: sel, tip: q)
        case .tag(let t, let sel): c.configure(title: t, symbol: "number", trailing: nil, checked: sel, tip: nil)
        }
        return c
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdatingSelection else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let box = outlineView.item(atRow: row) as? SidebarBox else { return }
        switch box.value {
        case .filter(let f, _):
            manager.selectedFilter = f; manager.selectedCategory = nil; manager.selectedTag = nil; manager.selectedSmartFilterID = nil
        case .category(let n, _):
            manager.selectedFilter = .all; manager.selectedTag = nil; manager.selectedSmartFilterID = nil
            manager.selectedCategory = (manager.selectedCategory == n ? nil : n)
        case .smartFilter(let id, _, _, _):
            manager.selectedFilter = .all; manager.selectedCategory = nil; manager.selectedTag = nil
            manager.selectedSmartFilterID = (manager.selectedSmartFilterID == id ? nil : id)
        case .tag(let t, _):
            manager.selectedFilter = .all; manager.selectedCategory = nil; manager.selectedSmartFilterID = nil
            manager.selectedTag = (manager.selectedTag == t ? nil : t)
        }
        sync()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = outlineView.clickedRow
        guard row >= 0, let box = outlineView.item(atRow: row) as? SidebarBox, case .category(let cat, _) = box.value else { return }
        let p = menu.addItem(withTitle: "Pause Category", action: #selector(pauseCat(_:)), keyEquivalent: ""); p.target = self; p.representedObject = cat
        let r = menu.addItem(withTitle: "Resume Category", action: #selector(resumeCat(_:)), keyEquivalent: ""); r.target = self; r.representedObject = cat
    }
    @objc private func pauseCat(_ s: NSMenuItem) { if let c = s.representedObject as? String { manager.pauseCategory(c) } }
    @objc private func resumeCat(_ s: NSMenuItem) { if let c = s.representedObject as? String { manager.resumeCategory(c) } }
}

@MainActor
private final class AppKitSidebarRowView: NSTableCellView {
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countPill = AppKitBadgePill(fontSize: 10, weight: .medium)
    private let check = NSImageView()
    private var trailingText = ""
    private var isChecked = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for v in [icon, titleLabel, countPill, check] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.font = .systemFont(ofSize: 13)
        titleLabel.usesSingleLineMode = true
        check.image = AppKitPlatform.safeImage("checkmark")
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: countPill.leadingAnchor, constant: -6),
            countPill.trailingAnchor.constraint(equalTo: check.leadingAnchor, constant: -4),
            countPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 12),
            check.heightAnchor.constraint(equalToConstant: 12)
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        let p = AppKitTheme.effectivePalette
        let emphasized = (backgroundStyle == .emphasized)
        let primary = emphasized ? NSColor.alternateSelectedControlTextColor : AppKitTheme.color(p.primaryText)
        let secondary = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : AppKitTheme.color(p.secondaryText)
        let accent = emphasized ? NSColor.alternateSelectedControlTextColor : AppKitTheme.color(p.accent)
        titleLabel.textColor = primary
        icon.contentTintColor = (isChecked || emphasized) ? accent : secondary
        check.contentTintColor = accent
        countPill.configure(text: trailingText, color: secondary, textColor: secondary)
    }

    func configure(title: String, symbol: String, trailing: String?, checked: Bool, tip: String?) {
        icon.image = AppKitPlatform.safeImage(symbol, description: title)
        titleLabel.stringValue = title
        trailingText = trailing ?? ""
        isChecked = checked
        check.isHidden = !checked
        toolTip = tip
        updateColors()
    }
}
