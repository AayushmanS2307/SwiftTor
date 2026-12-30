import AppKit
import UniformTypeIdentifiers
import TorrentCore
import TorrentEngine

// MARK: - Drag-and-drop NSStatusItem Drop View

@MainActor
private final class StatusItemDropOverlay: NSView {
    var onDropURL: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .URL, .string])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        var ok = false
        if let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for u in urls { ok = true; onDropURL?(u) }
        }
        if let strs = sender.draggingPasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            for s in strs {
                if let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) { ok = true; onDropURL?(u) }
            }
        }
        return ok
    }
}

// MARK: - Menu Bar Popover Controller (Pure AppKit)

@MainActor
private final class AppKitMenuBarPopoverVC: NSViewController {
    private let manager: TorrentManager
    private let onOpenMain: () -> Void
    private let onOpenHelp: () -> Void
    private let backdrop = AppKitGlassBackdropView(target: .menuBar, cornerRadius: 0, fadeBackingFromZero: true)
    private let titleLabel = NSTextField(labelWithString: "SwiftTor")
    private let speedLabel = NSTextField(labelWithString: "")
    private let sparkline = SpeedSparklineView()
    private let listStack = NSStackView()
    private let emptyRow = NSTextField(labelWithString: "No active torrents")
    private struct PopoverRow {
        let container: NSStackView
        let name: NSTextField
        let pct: NSTextField
        let bar: AppKitProgressBar
    }
    private var rows: [PopoverRow] = []
    private let turtleBtn = NSButton()
    private var actionButtons: [NSButton] = []
    private var lastThemeSig = 0

    init(manager: TorrentManager, onOpenMain: @escaping () -> Void, onOpenHelp: @escaping () -> Void) {
        self.manager = manager; self.onOpenMain = onOpenMain; self.onOpenHelp = onOpenHelp
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 350, height: 300))
        root.wantsLayer = true
        root.widthAnchor.constraint(equalToConstant: 350).isActive = true
        backdrop.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(backdrop)
        titleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        speedLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let hdr = NSStackView(views: [titleLabel, NSView(), speedLabel])
        sparkline.heightAnchor.constraint(equalToConstant: 46).isActive = true
        listStack.orientation = .vertical; listStack.alignment = .leading; listStack.spacing = 6
        emptyRow.font = .systemFont(ofSize: 11)
        listStack.addArrangedSubview(emptyRow)
        for _ in 0..<4 {
            let nameLbl = NSTextField(labelWithString: "")
            nameLbl.font = .systemFont(ofSize: 11, weight: .medium)
            nameLbl.lineBreakMode = .byTruncatingMiddle
            nameLbl.usesSingleLineMode = true
            nameLbl.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
            let pctLbl = NSTextField(labelWithString: "")
            pctLbl.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            let hdrRow = NSStackView(views: [nameLbl, NSView(), pctLbl])
            let bar = AppKitProgressBar(height: 4)
            let s = NSStackView(views: [hdrRow, bar]); s.orientation = .vertical; s.spacing = 3
            s.isHidden = true
            listStack.addArrangedSubview(s)
            s.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            hdrRow.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
            bar.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
            rows.append(PopoverRow(container: s, name: nameLbl, pct: pctLbl, bar: bar))
        }
        turtleBtn.bezelStyle = .rounded; turtleBtn.controlSize = .small; turtleBtn.target = self; turtleBtn.action = #selector(toggleTurtle)
        let pauseBtn = mini("Pause All", #selector(pauseAll))
        let resumeBtn = mini("Resume All", #selector(resumeAll))
        let addBtn = mini("Add Magnet", #selector(addMagnet))
        let openBtn = mini("Open SwiftTor", #selector(openMain))
        let helpBtn = mini("Help", #selector(openHelp))
        let quitBtn = mini("Quit", #selector(quit))
        actionButtons = [pauseBtn, resumeBtn, addBtn, openBtn, helpBtn, quitBtn]
        let row1 = NSStackView(views: [turtleBtn, NSView(), pauseBtn, resumeBtn])
        let row2 = NSStackView(views: [addBtn, NSView(), openBtn, helpBtn, quitBtn])
        let v = NSStackView(views: [hdr, sparkline, listStack, row1, row2])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 10; v.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -24).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: root.topAnchor), backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor), backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        self.view = root
        sync()
    }

    func sync() {
        backdrop.applyTheme(manager.settings.theme)
        let sig = AppKitTheme.renderSignature
        let themeChanged = (sig != lastThemeSig)
        lastThemeSig = sig
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let dl = AppKitTheme.color(p.download)
        let ul = AppKitTheme.color(p.upload)
        let warn = AppKitTheme.color(p.warning)
        let err = AppKitTheme.color(p.error)

        if themeChanged {
            titleLabel.textColor = primary
            speedLabel.textColor = secondary
            emptyRow.textColor = secondary
            for b in actionButtons {
                b.attributedTitle = NSAttributedString(
                    string: b.title,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: primary]
                )
            }
        }
        speedLabel.stringValue = "↓\(AppKitFormat.compactSpeed(manager.globalDownloadRate))   ↑\(AppKitFormat.compactSpeed(manager.globalUploadRate))"
        sparkline.update(samples: manager.globalSpeedHistory)
        let turtleOn = manager.settings.turtleModeEnabled
        let turtleTitle = turtleOn ? "Alt Speed On" : "Turtle Mode"
        if turtleBtn.title != turtleTitle || themeChanged {
            turtleBtn.title = turtleTitle
            turtleBtn.attributedTitle = NSAttributedString(
                string: turtleTitle,
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: turtleOn ? .semibold : .regular), .foregroundColor: turtleOn ? warn : primary]
            )
        }
        let top = Array(manager.torrents.prefix(4))
        emptyRow.isHidden = !top.isEmpty
        for idx in 0..<rows.count {
            let row = rows[idx]
            guard idx < top.count else { row.container.isHidden = true; continue }
            let t = top[idx]
            row.container.isHidden = false
            row.name.stringValue = t.name
            row.name.textColor = primary
            row.pct.stringValue = AppKitFormat.percent(t.progress)
            row.pct.textColor = secondary
            row.bar.progress = t.progress
            row.bar.tintColor = switch t.state {
            case .seeding, .completed: ul
            case .error: err
            case .paused: secondary
            case .checking, .fetchingMetadata: warn
            case .downloading: dl
            }
            if themeChanged { row.bar.refreshTheme() }
        }
    }
    private func mini(_ title: String, _ sel: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: sel); b.bezelStyle = .rounded; b.controlSize = .small; return b }
    @objc private func toggleTurtle() { manager.toggleTurtleMode() }
    @objc private func pauseAll() { manager.pauseAll() }
    @objc private func resumeAll() { manager.resumeAll() }
    @objc private func addMagnet() { manager.addMagnetFromClipboard(); onOpenMain() }
    @objc private func openMain() { onOpenMain() }
    @objc private func openHelp() { onOpenHelp() }
    @objc private func quit() { NSApp.terminate(nil) }
}

// MARK: - Split View Controller with Persistent Non-Snapping Dividers

@MainActor
private final class AppKitSplitViewController: NSSplitViewController {
    private static let sidebarKey = "SwiftTorAppKit.sidebarWidth"
    private static let inspectorKey = "SwiftTorAppKit.inspectorWidth"
    private var isRestoring = false
    private var didRestore = false

    func applySavedPositionsIfNeeded() {
        guard !didRestore else { return }
        let totalW = splitView.bounds.width
        guard totalW >= 660 else { return }
        didRestore = true
        let d = UserDefaults.standard
        let savedSidebar = d.object(forKey: Self.sidebarKey) as? Double ?? 225.0
        let savedInspector = d.object(forKey: Self.inspectorKey) as? Double ?? 360.0
        let sidebarW = CGFloat(min(320.0, max(185.0, savedSidebar)))
        let maxInspector = max(240.0, totalW - sidebarW - 290.0 - 2.0)
        let inspectorW = CGFloat(min(Double(maxInspector), max(240.0, savedInspector)))
        let divider1Pos = totalW - inspectorW - 1.0

        isRestoring = true
        splitView.setPosition(sidebarW, ofDividerAt: 0)
        splitView.setPosition(divider1Pos, ofDividerAt: 1)
        isRestoring = false
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard didRestore, !isRestoring, view.window?.isVisible == true else { return }
        let subs = splitView.arrangedSubviews
        guard subs.count == 3 else { return }
        let d = UserDefaults.standard
        if !splitViewItems[0].isCollapsed, subs[0].frame.width >= 185 {
            d.set(Double(subs[0].frame.width.rounded()), forKey: Self.sidebarKey)
        }
        if !splitViewItems[2].isCollapsed, subs[2].frame.width >= 240 {
            d.set(Double(subs[2].frame.width.rounded()), forKey: Self.inspectorKey)
        }
    }
}

// MARK: - Main Window Controller (Pure AppKit)

@MainActor
final class AppKitMainWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private let manager: TorrentManager
    private let splitVC = AppKitSplitViewController()
    private let sidebarVC: AppKitSidebarController
    private let listVC: AppKitTorrentListController
    private let inspectorVC: AppKitInspectorController
    private let detailItem: NSSplitViewItem
    private var turtleBtn: NSButton?
    private var viewModeBtn: NSButton?
    private var toolbarButtons: [NSButton] = []
    private var searchField: NSSearchField?
    private var activeSheetKey: String?
    private var activeSheetWin: NSWindow?
    private var isEndingSheet = false
    private var showingError = false
    private var lastThemeSig = 0
    private var lastTurtleState: Bool?
    private var lastTableMode: Bool?
    private static let cachedSymbolImages: [String: NSImage] = {
        let names = ["plus", "link.badge.plus", "doc.badge.plus", "dot.radiowaves.up.forward", "puzzlepiece.extension", "stethoscope", "tortoise", "tortoise.fill", "play.fill", "pause.fill", "tablecells", "list.bullet", "sidebar.right"]
        var map: [String: NSImage] = [:]
        for n in names { map[n] = AppKitPlatform.safeImage(n) }
        return map
    }()

    init(manager: TorrentManager) {
        self.manager = manager
        self.sidebarVC = AppKitSidebarController(manager: manager)
        self.listVC = AppKitTorrentListController(manager: manager)
        self.inspectorVC = AppKitInspectorController(manager: manager)

        let sItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sItem.minimumThickness = 185
        sItem.maximumThickness = 320
        sItem.canCollapse = true
        sItem.holdingPriority = NSLayoutConstraint.Priority(400)

        let lItem = NSSplitViewItem(viewController: listVC)
        lItem.minimumThickness = 290
        lItem.holdingPriority = NSLayoutConstraint.Priority(350)

        let dItem = NSSplitViewItem(viewController: inspectorVC)
        dItem.minimumThickness = 240
        dItem.maximumThickness = NSSplitViewItem.unspecifiedDimension
        dItem.canCollapse = true
        dItem.holdingPriority = NSLayoutConstraint.Priority(360)
        self.detailItem = dItem
        splitVC.addSplitViewItem(sItem); splitVC.addSplitViewItem(lItem); splitVC.addSplitViewItem(dItem)

        let win = NSWindow(contentViewController: splitVC)
        win.title = "SwiftTor (AppKit)"
        win.setContentSize(NSSize(width: 1120, height: 680))
        win.minSize = NSSize(width: 760, height: 500)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.isOpaque = true
        let initialCustom = manager.settings.theme.theme != .system
        win.backgroundColor = AppKitTheme.color(AppKitTheme.effectivePalette.windowBackground)
        win.titlebarAppearsTransparent = initialCustom
        win.titlebarSeparatorStyle = initialCustom ? .line : .automatic
        win.center()
        super.init(window: win)

        let tb = NSToolbar(identifier: "SwiftTorAppKitToolbar")
        tb.delegate = self; tb.displayMode = .iconOnly; tb.allowsUserCustomization = true
        win.toolbar = tb

        listVC.onRequestDelete = { [weak self] s in self?.confirmDelete(s) }
        listVC.onRequestOpenFile = { [weak self] in self?.openFileImporter() }
        sync()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.layoutIfNeeded()
        splitVC.applySavedPositionsIfNeeded()
    }

    func sync() {
        AppKitTheme.apply(config: manager.settings.theme)
        let themeSig = AppKitTheme.renderSignature
        let themeChanged = (themeSig != lastThemeSig)
        lastThemeSig = themeSig
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let warn = AppKitTheme.color(p.warning)

        if themeChanged, let window {
            if !window.isOpaque { window.isOpaque = true }
            let isCustom = manager.settings.theme.theme != .system
            let bg = AppKitTheme.color(p.windowBackground)
            if window.backgroundColor != bg { window.backgroundColor = bg }
            if window.titlebarAppearsTransparent != isCustom { window.titlebarAppearsTransparent = isCustom }
            let sep: NSTitlebarSeparatorStyle = isCustom ? .line : .automatic
            if window.titlebarSeparatorStyle != sep { window.titlebarSeparatorStyle = sep }
            for b in toolbarButtons where b !== turtleBtn {
                b.contentTintColor = primary
            }
        }
        let shouldCollapseInspector = !manager.remoteModeEnabled && !manager.inspectorVisible
        if detailItem.isCollapsed != shouldCollapseInspector {
            detailItem.isCollapsed = shouldCollapseInspector
        }
        sidebarVC.sync(); listVC.sync(); inspectorVC.sync()
        let turtleOn = manager.settings.turtleModeEnabled
        if lastTurtleState != turtleOn || themeChanged {
            lastTurtleState = turtleOn
            turtleBtn?.contentTintColor = turtleOn ? warn : primary
            turtleBtn?.image = Self.cachedSymbolImages[turtleOn ? "tortoise.fill" : "tortoise"]
        }
        let tableMode = manager.settings.useTableViewMode
        if lastTableMode != tableMode {
            lastTableMode = tableMode
            viewModeBtn?.image = Self.cachedSymbolImages[tableMode ? "list.bullet" : "tablecells"]
        }
        if let sf = searchField, sf.stringValue != manager.searchQuery { sf.stringValue = manager.searchQuery }
        syncSheets(themeChanged: themeChanged)
        syncErrorAlert()
    }

    private static let ids: [NSToolbarItem.Identifier] = [
        .init("Add"), .init("Mag"), .init("Create"), .space,
        .init("RSS"), .init("Tools"), .init("Diag"), .space,
        .init("Turtle"), .init("Resume"), .init("Pause"), .flexibleSpace,
        .init("Search"), .init("View"), .init("Insp")
    ]
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.ids }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id.rawValue == "Search" {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Filter torrents…"; item.searchField.delegate = self; searchField = item.searchField
            return item
        }
        let item = NSToolbarItem(itemIdentifier: id)
        let btn = NSButton(); btn.bezelStyle = .texturedRounded; btn.target = self
        let spec: (String, Selector, String)? = switch id.rawValue {
        case "Add": ("plus", #selector(openFileImporter), "Open .torrent (⌘O)")
        case "Mag": ("link.badge.plus", #selector(actMag), "Add Magnet (⌘M)")
        case "Create": ("doc.badge.plus", #selector(actCreate), "Create .torrent")
        case "RSS": ("dot.radiowaves.up.forward", #selector(actRSS), "RSS")
        case "Tools": ("puzzlepiece.extension", #selector(actTools), "Tools & Search")
        case "Diag": ("stethoscope", #selector(actDiag), "Diagnostics")
        case "Turtle": ("tortoise", #selector(actTurtle), "Turtle Mode")
        case "Resume": ("play.fill", #selector(actResume), "Resume All")
        case "Pause": ("pause.fill", #selector(actPause), "Pause All")
        case "View": ("tablecells", #selector(actView), "Toggle Table View")
        case "Insp": ("sidebar.right", #selector(actInsp), "Toggle Inspector")
        default: nil
        }
        guard let spec else { return nil }
        btn.image = Self.cachedSymbolImages[spec.0] ?? AppKitPlatform.safeImage(spec.0, description: spec.2)
        btn.action = spec.1; item.toolTip = spec.2; item.view = btn
        toolbarButtons.append(btn)
        if id.rawValue == "Turtle" { turtleBtn = btn }
        if id.rawValue == "View" { viewModeBtn = btn }
        return item
    }
    func controlTextDidChange(_ obj: Notification) { if let sf = obj.object as? NSSearchField { manager.searchQuery = sf.stringValue } }

    @objc func openFileImporter() {
        let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]; p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            if manager.remoteModeEnabled { manager.sendRemoteTorrentUpload(url: u) } else { manager.presentImportSheet(for: u) }
        }
    }
    @objc private func actMag() { manager.showMagnetSheet = true }
    @objc private func actCreate() { manager.showCreateTorrentSheet = true }
    @objc private func actRSS() { manager.showRSSSheet = true }
    @objc private func actTools() { manager.showEcosystemSheet = true }
    @objc private func actDiag() { manager.showDiagnosticsSheet = true }
    @objc private func actTurtle() { manager.toggleTurtleMode() }
    @objc private func actResume() { manager.resumeAll() }
    @objc private func actPause() { manager.pauseAll() }
    @objc private func actView() { var s = manager.settings; s.useTableViewMode.toggle(); manager.applySettings(s) }
    @objc private func actInsp() { manager.inspectorVisible.toggle() }

    private func desiredSheetKey() -> String? {
        if let p = manager.pendingImport { return "imp-\(p.id)" }
        if manager.showMagnetSheet { return "mag" }
        if manager.showCreateTorrentSheet { return "crt" }
        if manager.showDiagnosticsSheet { return "diag" }
        if manager.showRSSSheet { return "rss" }
        if manager.showCommandPalette { return "pal" }
        if manager.showEcosystemSheet { return "eco" }
        if let u = manager.previewMediaURL { return "med-\(u.absoluteString)" }
        if let ov = manager.editingOverrideTorrent { return "ov-\(ov.id.hexString)" }
        return nil
    }

    private func makeSheetVC(onDismiss: @escaping () -> Void) -> NSViewController? {
        if let p = manager.pendingImport { return AddTorrentSheetVC(item: p, manager: manager, onDismiss: onDismiss) }
        if manager.showMagnetSheet { return AddMagnetSheetVC(manager: manager, onDismiss: onDismiss) }
        if manager.showCreateTorrentSheet { return CreateTorrentSheetVC(manager: manager, onDismiss: onDismiss) }
        if manager.showDiagnosticsSheet { return DiagnosticsVC(manager: manager, onDismiss: onDismiss) }
        if manager.showRSSSheet { return RSSManagerVC(manager: manager, onDismiss: onDismiss) }
        if manager.showCommandPalette { return CommandPaletteVC(manager: manager, onDismiss: onDismiss) }
        if manager.showEcosystemSheet { return EcosystemToolsVC(manager: manager, onDismiss: onDismiss) }
        if let u = manager.previewMediaURL { return MediaPreviewSheetVC(url: u, title: manager.previewMediaTitle, manager: manager, onDismiss: onDismiss) }
        if let ov = manager.editingOverrideTorrent { return TorrentOverridesSheetVC(torrent: ov, manager: manager, onDismiss: onDismiss) }
        return nil
    }

    private func syncSheets(themeChanged: Bool) {
        let nextKey = desiredSheetKey()
        if !themeChanged, nextKey == activeSheetKey {
            if let sheet = activeSheetWin {
                (sheet.contentViewController as? AppKitSheetController)?.refreshFromManager()
            }
            return
        }
        if nextKey == activeSheetKey {
            if let sheet = activeSheetWin {
                AppKitTheme.apply(config: manager.settings.theme, windows: [sheet])
                (sheet.contentViewController as? AppKitSheetController)?.applyTheme()
                (sheet.contentViewController as? AppKitSheetController)?.refreshFromManager()
            }
            return
        }
        if let old = activeSheetWin, let window {
            isEndingSheet = true
            (old.contentViewController as? AppKitSheetController)?.sheetWillDismiss()
            window.endSheet(old)
            activeSheetWin = nil
            isEndingSheet = false
        }
        activeSheetKey = nextKey
        guard let nextKey, let window else { return }
        weak var createdSheet: NSWindow?
        let clearSheet: () -> Void = { [weak self] in
            guard let self else { return }
            if let createdSheet, self.activeSheetWin === createdSheet {
                self.activeSheetKey = nil
                self.activeSheetWin = nil
            }
        }
        guard let vc = makeSheetVC(onDismiss: clearSheet) else {
            activeSheetKey = nil
            return
        }
        let sheet = NSWindow(contentViewController: vc)
        sheet.styleMask = [.titled, .closable, .resizable]
        sheet.delegate = self
        createdSheet = sheet
        activeSheetWin = sheet
        AppKitTheme.apply(config: manager.settings.theme, windows: [sheet])
        (vc as? AppKitSheetController)?.applyTheme()
        window.beginSheet(sheet) { [weak self] _ in
            guard let self, self.activeSheetWin === sheet else { return }
            (sheet.contentViewController as? AppKitSheetController)?.sheetWillDismiss()
            self.activeSheetKey = nil
            self.activeSheetWin = nil
        }
        _ = nextKey
    }

    func windowWillClose(_ notification: Notification) {
        guard !isEndingSheet, let closing = notification.object as? NSWindow, closing === activeSheetWin else { return }
        (closing.contentViewController as? AppKitSheetController)?.sheetWillDismiss()
        (closing.contentViewController as? AppKitSheetController)?.cancelSheetFromWindow()
        activeSheetKey = nil
        activeSheetWin = nil
    }

    private func confirmDelete(_ snap: TorrentSnapshot) {
        guard let window else { return }
        let a = NSAlert(); a.messageText = "Remove \"\(snap.name)\"?"
        a.addButton(withTitle: "Remove from List")
        a.addButton(withTitle: manager.settings.deleteToTrash ? "Remove & Move to Trash" : "Remove & Delete Files")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.manager.remove(snap.id, deleteFiles: false) }
            else if r == .alertSecondButtonReturn { self?.manager.remove(snap.id, deleteFiles: true) }
        }
    }

    private func syncErrorAlert() {
        guard !showingError, let msg = manager.lastError, let window else { return }
        showingError = true
        let a = NSAlert(); a.messageText = "SwiftTor"; a.informativeText = msg; a.addButton(withTitle: "OK")
        a.beginSheetModal(for: window) { [weak self] _ in self?.showingError = false; self?.manager.lastError = nil }
    }
}

// MARK: - AppDelegate & Entry Point

@MainActor
final class AppKitAppDelegate: NSObject, NSApplicationDelegate {
    let manager = TorrentManager()
    private var mainWC: AppKitMainWindowController?
    private var settingsWin: NSWindow?
    private var settingsVC: AppKitSettingsVC?
    private var helpWin: NSWindow?
    private var helpVC: AppKitHelpGuideVC?
    private var statusItem: NSStatusItem?
    private var statusPopover: NSPopover?
    private var popoverVC: AppKitMenuBarPopoverVC?
    private var lastStatusSymbol: String?
    private var lastStatusTitle: String?
    private var lastPopoverAppearance: NSAppearance.Name?
    private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
    private var refreshQueued = false
    private var isTerminating = false
    private var replied = false

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppKitTheme.apply(config: manager.settings.theme)
        setupMenu()
        let wc = AppKitMainWindowController(manager: manager)
        self.mainWC = wc
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        manager.start()
        setupStatusItem()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.mainWC?.sync()
                if self.settingsWin?.isVisible == true { self.settingsVC?.sync() }
                if self.helpWin?.isVisible == true { self.helpVC?.applyTheme() }
                if self.statusPopover?.isShown == true { self.popoverVC?.sync() }
            }
        }
        track()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if mainWC?.window?.isMiniaturized == true { mainWC?.window?.deminiaturize(nil) }
            mainWC?.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for u in urls {
            if manager.remoteModeEnabled && u.isFileURL && u.pathExtension.lowercased() == "torrent" { manager.sendRemoteTorrentUpload(url: u) }
            else { manager.handleIncomingURL(u) }
        }
        mainWC?.showWindow(nil); NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, !self.replied else { return }
            self.replied = true; sender.reply(toApplicationShouldTerminate: true)
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { finish() }
        }
        Task { @MainActor in
            await self.manager.shutdown()
            timeoutTask.cancel()
            finish()
        }
        return .terminateLater
    }

    private func track() {
        guard !isTerminating else { return }
        withObservationTracking {
            _ = manager.torrents; _ = manager.filteredTorrents; _ = manager.selectedFilter; _ = manager.selectedCategory
            _ = manager.selectedTag; _ = manager.selectedSmartFilterID; _ = manager.selectedTorrentID; _ = manager.selectedTorrentIDs
            _ = manager.searchQuery; _ = manager.inspectorVisible; _ = manager.settings; _ = manager.pendingImport?.id
            _ = manager.showMagnetSheet; _ = manager.showCreateTorrentSheet; _ = manager.showDiagnosticsSheet
            _ = manager.showRSSSheet; _ = manager.showCommandPalette; _ = manager.showEcosystemSheet; _ = manager.previewMediaURL
            _ = manager.editingOverrideTorrent?.id; _ = manager.lastError; _ = manager.remoteModeEnabled; _ = manager.remoteEntries
            _ = manager.remoteSelectedID; _ = manager.remoteSelectedDetail; _ = manager.remoteConnectionMode; _ = manager.remoteLastError
            _ = manager.remoteDownRate; _ = manager.remoteUpRate; _ = manager.remoteTurtleMode; _ = manager.isPortMapped
            _ = manager.isBoundInterfaceActive; _ = manager.globalDownloadRate; _ = manager.globalUploadRate
            _ = manager.activeDownloadCount; _ = manager.categories; _ = manager.allTags; _ = manager.aiSummaryByTorrent
            _ = manager.globalSpeedHistory; _ = manager.thermalLevel; _ = manager.externalIPv4; _ = manager.sessionShutdownDeadline
            _ = manager.bandwidthStats; _ = manager.diagnosticsEntries; _ = manager.dhtNodes; _ = manager.bannedIPCount
            _ = manager.crashRecovered; _ = manager.rssHistory; _ = manager.indexerResults; _ = manager.directDownloads
            _ = manager.lastStatusBanner; _ = manager.lastDebridStatus; _ = manager.discoveredDaemons; _ = manager.isScanningDaemons
            _ = manager.settingsBackups; _ = manager.remoteGlobalDownLimit; _ = manager.remoteGlobalUpLimit
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTerminating else { return }
                if !self.refreshQueued {
                    self.refreshQueued = true
                    Task { @MainActor [weak self] in
                        guard let self, !self.isTerminating else { return }
                        self.refreshQueued = false
                        self.mainWC?.sync()
                        if self.settingsWin?.isVisible == true { self.settingsVC?.sync() }
                        if self.helpWin?.isVisible == true { self.helpVC?.applyTheme() }
                        self.updateStatusItem()
                        if self.statusPopover?.isShown == true { self.popoverVC?.sync() }
                    }
                }
                self.track()
            }
        }
    }

    private func setupStatusItem() {
        guard manager.settings.showMenuBarExtra else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.target = self; btn.action = #selector(togglePopover(_:))
            let drop = StatusItemDropOverlay(frame: btn.bounds); drop.autoresizingMask = [.width, .height]
            drop.onDropURL = { [weak self] u in
                guard let self else { return }
                if self.manager.remoteModeEnabled { self.manager.sendRemoteTorrentUpload(url: u) } else { self.manager.handleIncomingURL(u) }
            }
            btn.addSubview(drop)
        }
        let pop = NSPopover(); pop.behavior = .transient; pop.animates = true
        self.statusPopover = pop; self.statusItem = item
        lastStatusSymbol = nil; lastStatusTitle = nil; lastPopoverAppearance = nil
        updateStatusItem()
    }

    private func updateStatusItem() {
        if manager.settings.showMenuBarExtra && statusItem == nil { setupStatusItem(); return }
        if !manager.settings.showMenuBarExtra, let si = statusItem {
            statusPopover?.performClose(nil); NSStatusBar.system.removeStatusItem(si); statusItem = nil; statusPopover = nil; popoverVC = nil
            lastStatusSymbol = nil; lastStatusTitle = nil; lastPopoverAppearance = nil
            return
        }
        guard let btn = statusItem?.button else { return }
        btn.isBordered = false
        btn.contentTintColor = nil
        if let siw = btn.window {
            if siw.backgroundColor != .clear { siw.backgroundColor = .clear }
            if siw.isOpaque { siw.isOpaque = false }
        }
        let targetAppName: NSAppearance.Name? = manager.settings.theme.theme.isDark.map { $0 ? .darkAqua : .aqua }
        if targetAppName != lastPopoverAppearance {
            lastPopoverAppearance = targetAppName
            statusPopover?.appearance = targetAppName.flatMap { NSAppearance(named: $0) }
        }
        let sym = manager.settings.turtleModeEnabled ? "tortoise.fill" : (manager.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
        if sym != lastStatusSymbol {
            lastStatusSymbol = sym
            let img = NSImage(systemSymbolName: sym, accessibilityDescription: "SwiftTor")
            img?.isTemplate = true
            btn.image = img
        }
        let title: String = {
            if manager.globalDownloadRate > 0 {
                return "↓\(AppKitFormat.compactSpeed(manager.globalDownloadRate))"
            } else if manager.globalUploadRate > 0 {
                return "↑\(AppKitFormat.compactSpeed(manager.globalUploadRate))"
            }
            return ""
        }()
        if title != lastStatusTitle {
            lastStatusTitle = title
            btn.title = title
            btn.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let pop = statusPopover, let btn = statusItem?.button else { return }
        if pop.isShown { pop.performClose(sender); return }
        let vc = popoverVC ?? AppKitMenuBarPopoverVC(manager: manager, onOpenMain: { [weak self] in self?.mainWC?.showWindow(nil); NSApp.activate(ignoringOtherApps: true) }, onOpenHelp: { [weak self] in self?.showHelp(nil) })
        pop.appearance = manager.settings.theme.theme.isDark.map { NSAppearance(named: $0 ? .darkAqua : .aqua) } ?? nil
        vc.sync(); popoverVC = vc; pop.contentViewController = vc
        pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
    }

    @objc func showSettings(_ sender: Any?) {
        if settingsWin == nil {
            let vc = AppKitSettingsVC(manager: manager)
            let w = NSWindow(contentViewController: vc); w.title = "SwiftTor Settings"; w.setContentSize(NSSize(width: 660, height: 620))
            w.minSize = NSSize(width: 580, height: 480)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.isReleasedWhenClosed = false; w.center()
            settingsVC = vc; settingsWin = w
        }
        AppKitTheme.apply(config: manager.settings.theme, windows: [settingsWin])
        settingsVC?.sync(); settingsWin?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showHelp(_ sender: Any?) {
        if helpWin == nil {
            let vc = AppKitHelpGuideVC(embedded: false)
            let w = NSWindow(contentViewController: vc)
            w.title = "SwiftTor Help & Feature Guide"; w.setContentSize(NSSize(width: 740, height: 640))
            w.minSize = NSSize(width: 520, height: 420)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]; w.isReleasedWhenClosed = false; w.center()
            helpVC = vc; helpWin = w
        }
        AppKitTheme.apply(config: manager.settings.theme, windows: [helpWin])
        helpVC?.applyTheme()
        helpWin?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openFile(_ s: Any?) { mainWC?.showWindow(nil); mainWC?.openFileImporter() }
    @objc private func addMag(_ s: Any?) { mainWC?.showWindow(nil); manager.showMagnetSheet = true }
    @objc private func addMagClip(_ s: Any?) { mainWC?.showWindow(nil); manager.addMagnetFromClipboard() }
    @objc private func cmdPalette(_ s: Any?) { mainWC?.showWindow(nil); manager.showCommandPalette = true }
    @objc private func showDiag(_ s: Any?) { mainWC?.showWindow(nil); manager.showDiagnosticsSheet = true }
    @objc private func showRSS(_ s: Any?) { mainWC?.showWindow(nil); manager.showRSSSheet = true }
    @objc private func checkUpd(_ s: Any?) { manager.checkForUpdates() }
    @objc private func undoAct(_ s: Any?) { manager.undoManager.undo() }
    @objc private func redoAct(_ s: Any?) { manager.undoManager.redo() }
    @objc private func resumeAll(_ s: Any?) { manager.resumeAll() }
    @objc private func pauseAll(_ s: Any?) { manager.pauseAll() }

    private func setupMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About SwiftTor AppKit", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(checkUpd(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide SwiftTor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit SwiftTor AppKit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)

        let fileItem = NSMenuItem(); let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open .torrent File…", action: #selector(openFile(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Add Magnet Link…", action: #selector(addMag(_:)), keyEquivalent: "m")
        let cm = fileMenu.addItem(withTitle: "Add Magnet from Clipboard", action: #selector(addMagClip(_:)), keyEquivalent: "M"); cm.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(withTitle: "Command Palette…", action: #selector(cmdPalette(_:)), keyEquivalent: "k")
        fileMenu.addItem(.separator())
        let dm = fileMenu.addItem(withTitle: "Diagnostics & Activity Log", action: #selector(showDiag(_:)), keyEquivalent: "l"); dm.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(withTitle: "RSS Auto-Downloader", action: #selector(showRSS(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Undo", action: #selector(undoAct(_:)), keyEquivalent: "z")
        let redoItem = fileMenu.addItem(withTitle: "Redo", action: #selector(redoAct(_:)), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Resume All", action: #selector(resumeAll(_:)), keyEquivalent: "")
        fileMenu.addItem(withTitle: "Pause All", action: #selector(pauseAll(_:)), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu; menu.addItem(fileItem)

        let editItem = NSMenuItem(); let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu; menu.addItem(editItem)

        let winItem = NSMenuItem(); let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
        winMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = winMenu; menu.addItem(winItem); NSApp.windowsMenu = winMenu

        let helpItem = NSMenuItem(); let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "SwiftTor Help & Feature Guide", action: #selector(showHelp(_:)), keyEquivalent: "?")
        helpItem.submenu = helpMenu; menu.addItem(helpItem); NSApp.helpMenu = helpMenu

        NSApp.mainMenu = menu
    }
}

@main
@MainActor
enum SwiftTorAppKitMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppKitAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
