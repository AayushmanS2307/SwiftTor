import AppKit
import AVFoundation
import AVKit
import UniformTypeIdentifiers
import TorrentCore
import TorrentEngine

@MainActor
protocol AppKitSheetController: AnyObject {
    func applyTheme()
    func refreshFromManager()
    func sheetWillDismiss()
    func cancelSheetFromWindow()
}

extension AppKitSheetController {
    func refreshFromManager() {}
    func sheetWillDismiss() {}
}

@MainActor
private func installSheetBackdrop(in root: NSView) -> AppKitGlassBackdropView {
    root.wantsLayer = true
    let bg = AppKitGlassBackdropView(target: .sheetsAndPanels)
    bg.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(bg)
    NSLayoutConstraint.activate([
        bg.topAnchor.constraint(equalTo: root.topAnchor),
        bg.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        bg.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        bg.bottomAnchor.constraint(equalTo: root.bottomAnchor)
    ])
    return bg
}

@MainActor
private func styleSheetTable(_ table: NSTableView, scroll: NSScrollView) {
    table.backgroundColor = .clear
    table.usesAlternatingRowBackgroundColors = false
    scroll.drawsBackground = false
    scroll.contentView.drawsBackground = false
}

@MainActor
private func styleSheetTextView(_ tv: NSTextView) {
    let p = AppKitTheme.effectivePalette
    tv.drawsBackground = true
    tv.backgroundColor = AppKitTheme.color(p.surfaceBackground)
    tv.textColor = AppKitTheme.color(p.primaryText)
    tv.insertionPointColor = AppKitTheme.color(p.primaryText)
}

@MainActor
private func cancelBtn(_ title: String, target: AnyObject, action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.keyEquivalent = "\u{1b}"
    return b
}

@MainActor
private func closeSheet(_ vc: NSViewController, onDismiss: (() -> Void)? = nil) {
    if let win = vc.view.window, let parent = win.sheetParent {
        parent.endSheet(win)
    } else {
        vc.view.window?.close()
    }
    onDismiss?()
}

// MARK: - 1. AddTorrentSheetVC

@MainActor
final class AddTorrentSheetVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, AppKitSheetController {
    private let item: PendingTorrentImport
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let docIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let privatePill = AppKitBadgePill(text: "Private")
    private let card = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 10, padding: 10)
    private let saveLabel = NSTextField(labelWithString: "Save to:")
    private let filesLabel = NSTextField(labelWithString: "Files")
    private var destination: URL
    private var priorities: [FilePriority]
    private let pathLabel = NSTextField(labelWithString: "")
    private let spaceLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let categoryPopup = NSPopUpButton()
    private let strategySeg = NSSegmentedControl(labels: ["Rarest First", "Sequential"], trackingMode: .selectOne, target: nil, action: nil)
    private let pausedCheck = NSButton(checkboxWithTitle: "Add paused", target: nil, action: nil)
    private let table = NSTableView()
    private var lastFreeBelowSel = false

    init(item: PendingTorrentImport, manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.item = item; self.manager = manager; self.onDismiss = onDismiss
        self.destination = manager.settings.defaultDownloadDirectory
        self.priorities = Array(repeating: .normal, count: item.metadata.files.count)
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 540))
        backdrop = installSheetBackdrop(in: root)
        let v = NSStackView(); v.orientation = .vertical; v.alignment = .leading; v.spacing = 10
        v.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18); v.translatesAutoresizingMaskIntoConstraints = false

        docIcon.image = NSImage(systemSymbolName: "doc.zipper", accessibilityDescription: nil)
        docIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        titleLabel.stringValue = item.metadata.name; titleLabel.font = .systemFont(ofSize: 15, weight: .semibold); titleLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.font = .systemFont(ofSize: 11)
        let tStack = NSStackView(views: [titleLabel, summaryLabel]); tStack.orientation = .vertical; tStack.alignment = .leading; tStack.spacing = 2
        privatePill.isHidden = !item.metadata.isPrivate
        let hdr = NSStackView(views: [docIcon, tStack, NSView(), privatePill]); hdr.spacing = 10

        pathLabel.stringValue = destination.path; pathLabel.lineBreakMode = .byTruncatingMiddle; pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        spaceLabel.font = .systemFont(ofSize: 10.5)
        let pathRow = NSStackView(views: [saveLabel, pathLabel, NSView(), NSButton(title: "Choose…", target: self, action: #selector(pickDest))])
        categoryPopup.addItems(withTitles: manager.categories); strategySeg.selectedSegment = 0
        let optRow = NSStackView(views: [categoryPopup, strategySeg, pausedCheck, NSView()]); optRow.spacing = 10
        let cStack = NSStackView(views: [pathRow, spaceLabel, optRow]); cStack.orientation = .vertical; cStack.alignment = .leading; cStack.spacing = 6; cStack.translatesAutoresizingMaskIntoConstraints = false
        pathRow.widthAnchor.constraint(equalTo: cStack.widthAnchor).isActive = true
        card.contentView.addSubview(cStack)
        NSLayoutConstraint.activate([cStack.topAnchor.constraint(equalTo: card.contentView.topAnchor), cStack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor), cStack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor), cStack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)])

        let selRow = NSStackView(views: [filesLabel, NSView(), NSButton(title: "Select All", target: self, action: #selector(selAll)), NSButton(title: "Select None", target: self, action: #selector(selNone))])
        let c0 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("On")); c0.width = 28
        let c1 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Path")); c1.title = "Path"; c1.width = 400
        let c2 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Size")); c2.title = "Size"; c2.width = 90
        table.addTableColumn(c0); table.addTableColumn(c1); table.addTableColumn(c2)
        table.dataSource = self; table.delegate = self; table.rowHeight = 22
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true; sc.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true
        styleSheetTable(table, scroll: sc)

        let btnRow = NSStackView(views: [NSView(), cancelBtn("Cancel", target: self, action: #selector(cancel)), { let b = NSButton(title: "Add Torrent", target: self, action: #selector(confirm)); b.keyEquivalent = "\r"; return b }()])
        for sub in [hdr, card, selRow, sc, btnRow] { v.addArrangedSubview(sub); sub.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        updateSummary()
        applyTheme()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let sug = await SmartIntelligence.suggestCategory(for: self.item.metadata)
            if self.manager.categories.contains(sug) { self.categoryPopup.selectItem(withTitle: sug) }
        }
    }

    func applyTheme() {
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let warn = AppKitTheme.color(p.warning)
        backdrop?.applyTheme(manager.settings.theme)
        card.applyTheme(manager.settings.theme)
        docIcon.contentTintColor = AppKitTheme.color(p.accent)
        titleLabel.textColor = primary
        summaryLabel.textColor = secondary
        saveLabel.textColor = secondary
        pathLabel.textColor = primary
        filesLabel.textColor = primary
        spaceLabel.textColor = lastFreeBelowSel ? warn : secondary
        privatePill.configure(text: item.metadata.isPrivate ? "Private" : "", color: warn, textColor: warn)
        table.reloadData()
    }

    func cancelSheetFromWindow() {
        manager.pendingImport = nil
    }

    private func updateSummary() {
        let p = AppKitTheme.effectivePalette
        let selBytes = zip(item.metadata.files, priorities).reduce(Int64(0)) { $0 + ($1.1 > .skip ? $1.0.length : 0) }
        summaryLabel.stringValue = "Selected \(AppKitFormat.bytes(selBytes)) of \(AppKitFormat.bytes(item.metadata.totalLength)) • \(item.metadata.files.count) file(s)"
        if let free = PieceStore.availableDiskSpace(at: destination) {
            lastFreeBelowSel = free < selBytes
            spaceLabel.stringValue = lastFreeBelowSel
                ? "Warning: \(AppKitFormat.bytes(free)) available (selective / sparse download allowed)"
                : "Available space: \(AppKitFormat.bytes(free))"
            spaceLabel.textColor = lastFreeBelowSel ? AppKitTheme.color(p.warning) : AppKitTheme.color(p.secondaryText)
        } else {
            lastFreeBelowSel = false
            spaceLabel.stringValue = ""
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { item.metadata.files.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let file = item.metadata.files[row]
        let p = AppKitTheme.effectivePalette
        if tableColumn?.identifier.rawValue == "On" {
            let id = NSUserInterfaceItemIdentifier("ImpOn")
            let chk = tableView.makeView(withIdentifier: id, owner: self) as? NSButton ?? {
                let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRow(_:)))
                b.identifier = id
                return b
            }()
            chk.tag = row; chk.state = priorities[row] > .skip ? .on : .off
            return chk
        }
        let colID = tableColumn?.identifier.rawValue ?? "Path"
        let id = NSUserInterfaceItemIdentifier("Imp-\(colID)")
        let tf = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? {
            let l = NSTextField(labelWithString: "")
            l.identifier = id; l.lineBreakMode = .byTruncatingMiddle; l.usesSingleLineMode = true
            l.font = .systemFont(ofSize: 11)
            return l
        }()
        tf.stringValue = colID == "Size" ? AppKitFormat.bytes(file.length) : file.relativePath
        tf.textColor = colID == "Size" ? AppKitTheme.color(p.secondaryText) : AppKitTheme.color(p.primaryText)
        return tf
    }
    @objc private func toggleRow(_ s: NSButton) { priorities[s.tag] = (s.state == .on) ? .normal : .skip; updateSummary() }
    @objc private func selAll() { priorities = Array(repeating: .normal, count: priorities.count); table.reloadData(); updateSummary() }
    @objc private func selNone() { priorities = Array(repeating: .skip, count: priorities.count); table.reloadData(); updateSummary() }
    @objc private func pickDest() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.directoryURL = destination
        if p.runModal() == .OK, let u = p.url { destination = u; pathLabel.stringValue = u.path; updateSummary() }
    }
    @objc private func cancel() { manager.pendingImport = nil; closeSheet(self, onDismiss: onDismiss) }
    @objc private func confirm() {
        manager.confirmImport(item, destination: destination, category: categoryPopup.titleOfSelectedItem ?? "General", startPaused: pausedCheck.state == .on, strategy: strategySeg.selectedSegment == 0 ? .rarestFirst : .sequential, priorities: priorities)
        closeSheet(self, onDismiss: onDismiss)
    }
}

// MARK: - 2. AddMagnetSheetVC

@MainActor
final class AddMagnetSheetVC: NSViewController, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let titleLabel = NSTextField(labelWithString: "Add Magnet Link")
    private let field = NSTextField()
    private let catPopup = NSPopUpButton()
    private let pausedCheck = NSButton(checkboxWithTitle: "Add paused", target: nil, action: nil)

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 220))
        backdrop = installSheetBackdrop(in: root)
        field.placeholderString = "magnet:?xt=urn:btih:…"; field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        field.usesSingleLineMode = false; field.cell?.wraps = true
        if let clip = NSPasteboard.general.string(forType: .string), clip.lowercased().contains("magnet:?") { field.stringValue = clip }
        catPopup.addItems(withTitles: manager.categories)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let btnRow = NSStackView(views: [NSButton(title: "Paste Clipboard", target: self, action: #selector(pasteClip)), NSView(), cancelBtn("Cancel", target: self, action: #selector(cancel)), { let b = NSButton(title: "Add Magnet", target: self, action: #selector(add)); b.keyEquivalent = "\r"; return b }()])
        let v = NSStackView(views: [titleLabel, field, catPopup, pausedCheck, btnRow])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 12; v.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18); v.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 56).isActive = true; field.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true; btnRow.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
    }
    func applyTheme() {
        let p = AppKitTheme.effectivePalette
        backdrop?.applyTheme(manager.settings.theme)
        titleLabel.textColor = AppKitTheme.color(p.primaryText)
    }
    func cancelSheetFromWindow() { manager.showMagnetSheet = false }
    @objc private func pasteClip() { if let s = NSPasteboard.general.string(forType: .string) { field.stringValue = s } }
    @objc private func cancel() { manager.showMagnetSheet = false; closeSheet(self, onDismiss: onDismiss) }
    @objc private func add() {
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        manager.addMagnet(urlString: trimmed, category: catPopup.titleOfSelectedItem ?? "General", startPaused: pausedCheck.state == .on)
        manager.showMagnetSheet = false
        closeSheet(self, onDismiss: onDismiss)
    }
}

// MARK: - 3. CreateTorrentSheetVC

@MainActor
final class CreateTorrentSheetVC: NSViewController, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let titleLabel = NSTextField(labelWithString: "Create .torrent File")
    private var sectionLabels: [NSTextField] = []
    private var sourceURL: URL?
    private var isCancelled = false
    private let pathLabel = NSTextField(labelWithString: "No source selected")
    private let trackersView = NSTextView()
    private let webSeedsView = NSTextView()
    private let commentField = NSTextField()
    private let privateCheck = NSButton(checkboxWithTitle: "Private torrent (disables DHT, PEX, LSD — BEP 27)", target: nil, action: nil)
    private let statusLabel = NSTextField(labelWithString: "")

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 420))
        backdrop = installSheetBackdrop(in: root)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let srcRow = NSStackView(views: [pathLabel, NSView(), NSButton(title: "Choose…", target: self, action: #selector(pickSource))]); pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        trackersView.string = "udp://tracker.opentrackr.org:1337/announce"; trackersView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let trScroll = NSScrollView(); trScroll.documentView = trackersView; trScroll.hasVerticalScroller = true; trScroll.heightAnchor.constraint(equalToConstant: 80).isActive = true
        webSeedsView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let wsScroll = NSScrollView(); wsScroll.documentView = webSeedsView; wsScroll.hasVerticalScroller = true; wsScroll.heightAnchor.constraint(equalToConstant: 54).isActive = true
        commentField.placeholderString = "Optional comment"
        statusLabel.font = .systemFont(ofSize: 11)
        let l1 = NSTextField(labelWithString: "Trackers (one URL per line):")
        let l2 = NSTextField(labelWithString: "WebSeeds (optional, one URL per line):")
        sectionLabels = [l1, l2]
        let btnRow = NSStackView(views: [NSView(), cancelBtn("Cancel", target: self, action: #selector(cancel)), { let b = NSButton(title: "Create & Save…", target: self, action: #selector(create)); b.keyEquivalent = "\r"; return b }()])
        let v = NSStackView(views: [titleLabel, srcRow, l1, trScroll, l2, wsScroll, commentField, privateCheck, statusLabel, btnRow])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 8; v.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18); v.translatesAutoresizingMaskIntoConstraints = false
        for s in [srcRow, trScroll, wsScroll, commentField, btnRow] { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
    }
    func applyTheme() {
        let p = AppKitTheme.effectivePalette
        backdrop?.applyTheme(manager.settings.theme)
        titleLabel.textColor = AppKitTheme.color(p.primaryText)
        pathLabel.textColor = AppKitTheme.color(p.primaryText)
        for l in sectionLabels { l.textColor = AppKitTheme.color(p.secondaryText) }
        statusLabel.textColor = statusLabel.stringValue.hasPrefix("Error:") ? AppKitTheme.color(p.error) : AppKitTheme.color(p.secondaryText)
        styleSheetTextView(trackersView)
        styleSheetTextView(webSeedsView)
    }
    func cancelSheetFromWindow() { isCancelled = true; manager.showCreateTorrentSheet = false }
    @objc private func pickSource() { let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = true; if p.runModal() == .OK, let u = p.url { sourceURL = u; pathLabel.stringValue = u.path } }
    @objc private func cancel() { isCancelled = true; manager.showCreateTorrentSheet = false; closeSheet(self, onDismiss: onDismiss) }
    @objc private func create() {
        guard let src = sourceURL else { statusLabel.stringValue = "Choose a file or folder first."; return }
        let sp = NSSavePanel(); sp.nameFieldStringValue = "\(src.lastPathComponent).torrent"; sp.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        guard sp.runModal() == .OK, let outURL = sp.url else { return }
        let trackers = trackersView.string.split(whereSeparator: \.isNewline).compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let seeds = webSeedsView.string.split(whereSeparator: \.isNewline).compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let opts = TorrentCreateOptions(trackers: trackers, webSeeds: seeds, comment: commentField.stringValue.isEmpty ? nil : commentField.stringValue, isPrivate: privateCheck.state == .on)
        statusLabel.stringValue = "Computing piece SHA-1 hashes…"
        statusLabel.textColor = AppKitTheme.color(AppKitTheme.effectivePalette.secondaryText)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let meta = try TorrentCreator.create(from: src, options: opts)
                try meta.encodeTorrentFile().write(to: outURL, options: .atomic)
                await MainActor.run {
                    guard let self, !self.isCancelled else { return }
                    self.manager.showCreateTorrentSheet = false
                    closeSheet(self, onDismiss: self.onDismiss)
                }
            } catch {
                await MainActor.run {
                    guard let self, !self.isCancelled else { return }
                    self.statusLabel.stringValue = "Error: \(error.localizedDescription)"
                    self.statusLabel.textColor = AppKitTheme.color(AppKitTheme.effectivePalette.error)
                }
            }
        }
    }
}

// MARK: - 4. CommandPaletteVC

@MainActor
final class CommandPaletteVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let hintLabel = NSTextField(labelWithString: "Double-click or press Return to run")
    private let search = NSSearchField()
    private let table = NSTableView()
    private var filtered: [(String, String, String, () -> Void)] = []

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 380))
        backdrop = installSheetBackdrop(in: root)
        search.placeholderString = "Jump to torrent or run action…"; search.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Cmd")); col.resizingMask = .autoresizingMask
        table.addTableColumn(col); table.headerView = nil; table.rowHeight = 38
        table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(runSelected)
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true
        styleSheetTable(table, scroll: sc)
        hintLabel.font = .systemFont(ofSize: 11)
        let runBtn = NSButton(title: "Run", target: self, action: #selector(runSelected)); runBtn.keyEquivalent = "\r"
        let btnRow = NSStackView(views: [hintLabel, NSView(), runBtn, cancelBtn("Esc", target: self, action: #selector(close))])
        let v = NSStackView(views: [search, sc, btnRow])
        v.orientation = .vertical; v.spacing = 8; v.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); v.translatesAutoresizingMaskIntoConstraints = false
        for s in [search, sc, btnRow] { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -24).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        rebuild()
        applyTheme()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(search)
    }

    func applyTheme() {
        backdrop?.applyTheme(manager.settings.theme)
        hintLabel.textColor = AppKitTheme.color(AppKitTheme.effectivePalette.secondaryText)
        table.reloadData()
    }

    func cancelSheetFromWindow() { manager.showCommandPalette = false }

    private func rebuild() {
        var all: [(String, String, String, () -> Void)] = [
            ("tortoise", "Toggle Turtle Mode", "Action", { [weak manager] in manager?.toggleTurtleMode() }),
            ("link.badge.plus", "Add Magnet Link…", "Action", { [weak manager] in manager?.showMagnetSheet = true }),
            ("doc.badge.plus", "Create .torrent File…", "Action", { [weak manager] in manager?.showCreateTorrentSheet = true }),
            ("pause.fill", "Pause All Torrents", "Action", { [weak manager] in manager?.pauseAll() }),
            ("play.fill", "Resume All Torrents", "Action", { [weak manager] in manager?.resumeAll() }),
            ("stethoscope", "Open Diagnostics & Activity Log", "View", { [weak manager] in manager?.showDiagnosticsSheet = true }),
            ("dot.radiowaves.up.forward", "Open RSS Auto-Downloader", "View", { [weak manager] in manager?.showRSSSheet = true }),
            ("puzzlepiece.extension", "Search, Cloud & Ecosystem Tools", "View", { [weak manager] in manager?.showEcosystemSheet = true }),
            ("timer", "Stop & Quit in 1 Hour", "Timer", { [weak manager] in manager?.startSessionTimer(minutes: 60) }),
            ("antenna.radiowaves.left.and.right", "Fetch Public Tracker List", "Action", { [weak manager] in manager?.fetchPublicTrackers() }),
            ("sidebar.right", "Toggle Inspector Pane", "View", { [weak manager] in manager?.inspectorVisible.toggle() })
        ]
        for t in manager.torrents {
            let id = t.id
            all.append(("arrow.down.doc", t.name, "\(t.state.displayName) • \(AppKitFormat.percent(t.progress))", { [weak manager] in manager?.selectedTorrentID = id; manager?.inspectorVisible = true }))
        }
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        filtered = q.isEmpty ? all : all.filter { $0.1.lowercased().contains(q) || $0.2.lowercased().contains(q) }
        table.reloadData()
        if !filtered.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func controlTextDidChange(_ obj: Notification) { rebuild() }
    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = filtered[row]
        let id = NSUserInterfaceItemIdentifier("AKCmdRow")
        let rowV = tableView.makeView(withIdentifier: id, owner: self) as? AKCmdRowView ?? {
            let r = AKCmdRowView(); r.identifier = id; return r
        }()
        rowV.configure(symbol: item.0, title: item.1, subtitle: item.2)
        return rowV
    }
    @objc private func runSelected() {
        let r = table.selectedRow >= 0 ? table.selectedRow : 0
        guard r >= 0 && r < filtered.count else { return }
        filtered[r].3(); manager.showCommandPalette = false; closeSheet(self, onDismiss: onDismiss)
    }
    @objc private func close() { manager.showCommandPalette = false; closeSheet(self, onDismiss: onDismiss) }
}

@MainActor
private final class AKCmdRowView: NSTableCellView {
    private let iv = NSImageView()
    private let t = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iv.widthAnchor.constraint(equalToConstant: 18).isActive = true
        t.font = .systemFont(ofSize: 12.5, weight: .medium); t.lineBreakMode = .byTruncatingTail; t.usesSingleLineMode = true
        sub.font = .systemFont(ofSize: 10); sub.usesSingleLineMode = true
        let st = NSStackView(views: [t, sub]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 1
        let row = NSStackView(views: [iv, st, NSView()]); row.spacing = 10; row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), row.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }

    private func updateColors() {
        let p = AppKitTheme.effectivePalette
        let emphasized = (backgroundStyle == .emphasized)
        t.textColor = emphasized ? .alternateSelectedControlTextColor : AppKitTheme.color(p.primaryText)
        sub.textColor = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : AppKitTheme.color(p.secondaryText)
        iv.contentTintColor = emphasized ? .alternateSelectedControlTextColor : AppKitTheme.color(p.accent)
    }

    func configure(symbol: String, title: String, subtitle: String) {
        iv.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        t.stringValue = title
        sub.stringValue = subtitle
        updateColors()
    }
}

// MARK: - 5. MediaPreviewSheetVC

@MainActor
final class MediaPreviewSheetVC: NSViewController, AppKitSheetController {
    private let url: URL
    private let mediaTitle: String
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let ic = NSImageView()
    private let titleLbl = NSTextField(labelWithString: "")
    private let subLbl = NSTextField(labelWithString: "")
    private var player: AVPlayer?

    init(url: URL, title: String, manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.url = url; self.mediaTitle = title; self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 520))
        backdrop = installSheetBackdrop(in: root)
        ic.image = NSImage(systemSymbolName: "play.rectangle.fill", accessibilityDescription: nil)
        titleLbl.stringValue = mediaTitle; titleLbl.font = .systemFont(ofSize: 13, weight: .semibold); titleLbl.lineBreakMode = .byTruncatingMiddle
        subLbl.stringValue = url.isFileURL ? "Local File Preview" : "Live HTTP Range Stream"; subLbl.font = .systemFont(ofSize: 10)
        let ts = NSStackView(views: [titleLbl, subLbl]); ts.orientation = .vertical; ts.alignment = .leading; ts.spacing = 1
        let airPlay = AVRoutePickerView(); airPlay.isRoutePickerButtonBordered = false; airPlay.widthAnchor.constraint(equalToConstant: 28).isActive = true
        let bar = NSStackView(views: [ic, ts, NSView(), airPlay, NSButton(title: "Open Externally", target: self, action: #selector(openExt)), cancelBtn("Close", target: self, action: #selector(close))])
        bar.spacing = 8; bar.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12); bar.translatesAutoresizingMaskIntoConstraints = false
        let pv = AVPlayerView(); pv.controlsStyle = .floating; pv.translatesAutoresizingMaskIntoConstraints = false
        let av = AVPlayer(url: url); self.player = av; pv.player = av
        root.addSubview(bar); root.addSubview(pv)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            pv.topAnchor.constraint(equalTo: bar.bottomAnchor), pv.leadingAnchor.constraint(equalTo: root.leadingAnchor), pv.trailingAnchor.constraint(equalTo: root.trailingAnchor), pv.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        self.view = root
        applyTheme()
        av.play()
    }
    override func viewWillDisappear() {
        super.viewWillDisappear()
        cleanupPlayer()
    }
    func applyTheme() {
        let p = AppKitTheme.effectivePalette
        backdrop?.applyTheme(manager.settings.theme)
        ic.contentTintColor = AppKitTheme.color(p.accent)
        titleLbl.textColor = AppKitTheme.color(p.primaryText)
        subLbl.textColor = AppKitTheme.color(p.secondaryText)
    }
    func sheetWillDismiss() { cleanupPlayer() }
    func cancelSheetFromWindow() { cleanupPlayer(); manager.previewMediaURL = nil }
    private func cleanupPlayer() {
        player?.pause()
        player = nil
    }
    @objc private func openExt() { NSWorkspace.shared.open(url) }
    @objc private func close() { cleanupPlayer(); manager.previewMediaURL = nil; closeSheet(self, onDismiss: onDismiss) }
}

// MARK: - 6. TorrentOverridesSheetVC

@MainActor
final class TorrentOverridesSheetVC: NSViewController, AppKitSheetController {
    private let torrent: TorrentSnapshot
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let titleLabel = NSTextField(labelWithString: "Torrent Options & Trackers")
    private var rowLabels: [NSTextField] = []
    private let nameField = NSTextField()
    private let tagsField = NSTextField()
    private let dlField = NSTextField()
    private let ulField = NSTextField()
    private let maxPeersField = NSTextField()
    private let ratioCheck = NSButton(checkboxWithTitle: "Custom stop-at-ratio", target: nil, action: nil)
    private let ratioField = NSTextField()
    private let trackersView = NSTextView()
    private var moveURL: URL
    private let pathLabel = NSTextField(labelWithString: "")

    init(torrent: TorrentSnapshot, manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.torrent = torrent; self.manager = manager; self.onDismiss = onDismiss; self.moveURL = torrent.destinationURL; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 500))
        backdrop = installSheetBackdrop(in: root)
        nameField.stringValue = torrent.override.displayNameOverride ?? torrent.name
        tagsField.stringValue = torrent.override.tags.joined(separator: ", ")
        dlField.stringValue = "\(Int((torrent.override.downloadLimitBytesPerSec ?? 0) / 1024))"
        ulField.stringValue = "\(Int((torrent.override.uploadLimitBytesPerSec ?? 0) / 1024))"
        maxPeersField.stringValue = "\(torrent.override.maxPeers ?? manager.settings.maxPeersPerTorrent)"
        ratioCheck.state = torrent.override.stopSeedingAtRatio != nil ? .on : .off
        ratioField.stringValue = String(format: "%.1f", torrent.override.stopSeedingAtRatio ?? 2.0)
        ratioField.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        pathLabel.stringValue = moveURL.path; pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        trackersView.string = torrent.trackers.map { $0.url.absoluteString }.joined(separator: "\n")
        trackersView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let trScroll = NSScrollView(); trScroll.documentView = trackersView; trScroll.hasVerticalScroller = true; trScroll.heightAnchor.constraint(equalToConstant: 110).isActive = true

        func row(_ lbl: String, _ view: NSView) -> NSStackView {
            let l = NSTextField(labelWithString: lbl); l.widthAnchor.constraint(equalToConstant: 156).isActive = true
            rowLabels.append(l)
            let s = NSStackView(views: [l, view]); s.spacing = 8; return s
        }
        let trLbl = NSTextField(labelWithString: "Trackers (one URL per line):")
        rowLabels.append(trLbl)
        let moveRow = NSStackView(views: [pathLabel, NSView(), NSButton(title: "Choose…", target: self, action: #selector(pickDest)), NSButton(title: "Move Now", target: self, action: #selector(moveNow))])
        let btnRow = NSStackView(views: [NSView(), cancelBtn("Cancel", target: self, action: #selector(cancel)), { let b = NSButton(title: "Save Changes", target: self, action: #selector(save)); b.keyEquivalent = "\r"; return b }()])
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let v = NSStackView(views: [titleLabel, row("Display Name", nameField), row("Tags (comma)", tagsField), moveRow, row("Download Cap (KB/s)", dlField), row("Upload Cap (KB/s)", ulField), row("Max Peers", maxPeersField), NSStackView(views: [ratioCheck, ratioField]), trLbl, trScroll, btnRow])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 10; v.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18); v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
    }
    func applyTheme() {
        let p = AppKitTheme.effectivePalette
        backdrop?.applyTheme(manager.settings.theme)
        titleLabel.textColor = AppKitTheme.color(p.primaryText)
        pathLabel.textColor = AppKitTheme.color(p.primaryText)
        for l in rowLabels { l.textColor = AppKitTheme.color(p.secondaryText) }
        styleSheetTextView(trackersView)
    }
    func cancelSheetFromWindow() { manager.editingOverrideTorrent = nil }
    @objc private func pickDest() { let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; if p.runModal() == .OK, let u = p.url { moveURL = u; pathLabel.stringValue = u.path } }
    @objc private func moveNow() { manager.moveStorage(id: torrent.id, to: moveURL) }
    @objc private func cancel() { manager.editingOverrideTorrent = nil; closeSheet(self, onDismiss: onDismiss) }
    @objc private func save() {
        var ov = torrent.override
        let trimmedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        ov.displayNameOverride = trimmedName.isEmpty ? nil : trimmedName
        ov.tags = tagsField.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        ov.downloadLimitBytesPerSec = AppKitPlatform.parseOptionalPositiveKBps(dlField.stringValue)
        ov.uploadLimitBytesPerSec = AppKitPlatform.parseOptionalPositiveKBps(ulField.stringValue)
        ov.maxPeers = max(5, min(250, Int(maxPeersField.stringValue) ?? manager.settings.maxPeersPerTorrent))
        ov.stopSeedingAtRatio = ratioCheck.state == .on ? max(0.5, Double(ratioField.stringValue) ?? 2.0) : nil
        manager.updateOverride(id: torrent.id, override: ov)
        let urls = trackersView.string.split(whereSeparator: \.isNewline).compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        manager.replaceTrackers(id: torrent.id, urls: urls)
        manager.editingOverrideTorrent = nil; closeSheet(self, onDismiss: onDismiss)
    }
}

// MARK: - 7. DiagnosticsVC (Stat Card Grid + Rounded Bar Chart + 4-Column Log Table)

@MainActor
final class DiagnosticsVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Diagnostics & Activity Log")
    private var statCards: [AppKitCardView] = []
    private var statKeyLabels: [NSTextField] = []
    private var statIcons: [NSImageView] = []
    private var statLabels: [String: NSTextField] = [:]
    private let chartCard = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 10, padding: 10)
    private let chartTitleLabel = NSTextField(labelWithString: "Daily Bandwidth History (MB)")
    private let chart = BandwidthBarChartView()
    private let crashBanner = NSView()
    private let crashText = NSTextField(labelWithString: "⚠︎ SwiftTor recovered from an unclean previous shutdown. Verify active torrents if needed.")
    private let search = NSSearchField()
    private let levelPopup = NSPopUpButton()
    private let catPopup = NSPopUpButton()
    private let table = NSTableView()
    private var entries: [ActivityLogEntry] = []
    private var lastRefreshSig = 0
    private static let timeFmt: DateFormatter = { let f = DateFormatter(); f.timeStyle = .medium; return f }()

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 780, height: 580))
        backdrop = installSheetBackdrop(in: root)
        iconView.image = NSImage(systemSymbolName: "stethoscope", accessibilityDescription: nil)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let hdr = NSStackView(views: [iconView, titleLabel, NSView(), NSButton(title: "Export Support Bundle…", target: self, action: #selector(exportBundle)), NSButton(title: "Refresh", target: self, action: #selector(refresh)), NSButton(title: "Clear Log", target: self, action: #selector(clear)), cancelBtn("Done", target: self, action: #selector(close))])
        hdr.spacing = 8

        crashBanner.wantsLayer = true; crashBanner.layer?.cornerRadius = 8
        crashText.font = .systemFont(ofSize: 11); crashText.translatesAutoresizingMaskIntoConstraints = false; crashBanner.addSubview(crashText)
        NSLayoutConstraint.activate([crashText.leadingAnchor.constraint(equalTo: crashBanner.leadingAnchor, constant: 10), crashText.trailingAnchor.constraint(lessThanOrEqualTo: crashBanner.trailingAnchor, constant: -10), crashText.topAnchor.constraint(equalTo: crashBanner.topAnchor, constant: 6), crashText.bottomAnchor.constraint(equalTo: crashBanner.bottomAnchor, constant: -6)])
        crashBanner.isHidden = !manager.crashRecovered

        func makeStatRow(_ defs: [(String, String)]) -> NSStackView {
            let row = NSStackView(); row.orientation = .horizontal; row.distribution = .fillEqually; row.spacing = 10
            for (k, sym) in defs {
                let card = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 8, padding: 8)
                statCards.append(card)
                let ic = NSImageView(image: NSImage(systemSymbolName: sym, accessibilityDescription: nil) ?? NSImage())
                ic.widthAnchor.constraint(equalToConstant: 12).isActive = true
                statIcons.append(ic)
                let kl = NSTextField(labelWithString: k); kl.font = .systemFont(ofSize: 10)
                statKeyLabels.append(kl)
                let top = NSStackView(views: [ic, kl]); top.spacing = 4
                let vl = NSTextField(labelWithString: "—"); vl.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); vl.lineBreakMode = .byTruncatingTail
                statLabels[k] = vl
                let st = NSStackView(views: [top, vl]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 3; st.translatesAutoresizingMaskIntoConstraints = false
                card.contentView.addSubview(st)
                NSLayoutConstraint.activate([st.topAnchor.constraint(equalTo: card.contentView.topAnchor), st.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor), st.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor), st.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor)])
                row.addArrangedSubview(card)
            }
            return row
        }
        let r1 = makeStatRow([("DHT Nodes", "network"), ("Port Mapping", "checkmark.shield.fill"), ("Banned IPs", "hand.raised.fill"), ("Peak ↓ / ↑", "speedometer")])
        let r2 = makeStatRow([("Today", "calendar"), ("Week", "calendar.badge.clock"), ("Month", "chart.bar.fill"), ("Lifetime", "infinity")])

        chartTitleLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        chart.heightAnchor.constraint(equalToConstant: 105).isActive = true
        let chSt = NSStackView(views: [chartTitleLabel, chart]); chSt.orientation = .vertical; chSt.alignment = .leading; chSt.spacing = 4; chSt.translatesAutoresizingMaskIntoConstraints = false
        chart.widthAnchor.constraint(equalTo: chSt.widthAnchor).isActive = true
        chartCard.contentView.addSubview(chSt)
        NSLayoutConstraint.activate([chSt.topAnchor.constraint(equalTo: chartCard.contentView.topAnchor), chSt.leadingAnchor.constraint(equalTo: chartCard.contentView.leadingAnchor), chSt.trailingAnchor.constraint(equalTo: chartCard.contentView.trailingAnchor), chSt.bottomAnchor.constraint(equalTo: chartCard.contentView.bottomAnchor)])

        search.placeholderString = "Filter log…"; search.delegate = self
        levelPopup.addItems(withTitles: ["All Levels"] + LogLevel.allCases.map(\.label)); levelPopup.target = self; levelPopup.action = #selector(refilter); levelPopup.widthAnchor.constraint(equalToConstant: 115).isActive = true
        catPopup.addItems(withTitles: ["All Categories"] + LogCategory.allCases.map(\.rawValue)); catPopup.target = self; catPopup.action = #selector(refilter); catPopup.widthAnchor.constraint(equalToConstant: 135).isActive = true
        let filterRow = NSStackView(views: [search, levelPopup, catPopup]); filterRow.spacing = 8

        for (id, title, w) in [("Time", "Time", 76.0), ("Level", "Level", 64.0), ("Cat", "Category", 84.0), ("Msg", "Message", 490.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = title; c.width = w
            c.resizingMask = id == "Msg" ? .autoresizingMask : .userResizingMask; table.addTableColumn(c)
        }
        table.dataSource = self; table.delegate = self; table.rowHeight = 22
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true
        styleSheetTable(table, scroll: sc)

        let v = NSStackView(views: [hdr, crashBanner, r1, r2, chartCard, filterRow, sc])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 10; v.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16); v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -32).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
        refresh()
    }

    func applyTheme() {
        let th = manager.settings.theme
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        backdrop?.applyTheme(th)
        iconView.contentTintColor = AppKitTheme.color(p.accent)
        titleLabel.textColor = primary
        for c in statCards { c.applyTheme(th) }
        chartCard.applyTheme(th)
        for ic in statIcons { ic.contentTintColor = secondary }
        for k in statKeyLabels { k.textColor = secondary }
        for v in statLabels.values { v.textColor = primary }
        chartTitleLabel.textColor = secondary
        crashBanner.layer?.backgroundColor = AppKitTheme.color(p.warning).withAlphaComponent(0.16).cgColor
        crashText.textColor = primary
        chart.update(points: manager.bandwidthStats.dailyHistory)
        table.reloadData()
    }

    func refreshFromManager() {
        var h = Hasher()
        h.combine(manager.dhtNodes); h.combine(manager.bannedIPCount); h.combine(manager.crashRecovered)
        h.combine(manager.bandwidthStats.dailyDownloaded); h.combine(manager.bandwidthStats.dailyUploaded)
        h.combine(manager.bandwidthStats.peakDownloadRate); h.combine(manager.bandwidthStats.peakUploadRate)
        h.combine(manager.bandwidthStats.dailyHistory.count); h.combine(manager.diagnosticsEntries.count)
        if let last = manager.diagnosticsEntries.last { h.combine(last.timestamp); h.combine(last.message) }
        let sig = h.finalize()
        guard sig != lastRefreshSig else { return }
        lastRefreshSig = sig
        syncData()
    }

    func cancelSheetFromWindow() { manager.showDiagnosticsSheet = false }

    @objc private func refresh() { Task { @MainActor [weak self] in guard let self else { return }; await self.manager.refreshDiagnostics(); self.syncData() } }
    private func syncData() {
        let s = manager.bandwidthStats
        statLabels["DHT Nodes"]?.stringValue = "\(manager.dhtNodes)"
        statLabels["Port Mapping"]?.stringValue = manager.portMappingSummary
        statLabels["Banned IPs"]?.stringValue = "\(manager.bannedIPCount)"
        statLabels["Peak ↓ / ↑"]?.stringValue = "\(AppKitFormat.compactSpeed(s.peakDownloadRate)) / \(AppKitFormat.compactSpeed(s.peakUploadRate))"
        statLabels["Today"]?.stringValue = "↓ \(AppKitFormat.bytes(s.dailyDownloaded))  ↑ \(AppKitFormat.bytes(s.dailyUploaded))"
        statLabels["Week"]?.stringValue = "↓ \(AppKitFormat.bytes(s.weeklyDownloaded))  ↑ \(AppKitFormat.bytes(s.weeklyUploaded))"
        statLabels["Month"]?.stringValue = "↓ \(AppKitFormat.bytes(s.monthlyDownloaded))  ↑ \(AppKitFormat.bytes(s.monthlyUploaded))"
        statLabels["Lifetime"]?.stringValue = "↓ \(AppKitFormat.bytes(s.lifetimeDownloaded))  ↑ \(AppKitFormat.bytes(s.lifetimeUploaded))"
        crashBanner.isHidden = !manager.crashRecovered
        chart.update(points: s.dailyHistory)
        chartCard.isHidden = s.dailyHistory.isEmpty
        refilter()
    }
    @objc private func refilter() {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let lIdx = levelPopup.indexOfSelectedItem; let cIdx = catPopup.indexOfSelectedItem
        entries = manager.diagnosticsEntries.filter { e in
            if lIdx > 0 && e.level != LogLevel.allCases[lIdx - 1] { return false }
            if cIdx > 0 && e.category != LogCategory.allCases[cIdx - 1] { return false }
            return q.isEmpty || e.message.lowercased().contains(q) || e.category.rawValue.lowercased().contains(q)
        }
        table.reloadData()
    }
    func controlTextDidChange(_ obj: Notification) { refilter() }
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = entries[row]
        let p = AppKitTheme.effectivePalette
        switch tableColumn?.identifier.rawValue {
        case "Time":
            let id = NSUserInterfaceItemIdentifier("DiagTime")
            let l = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? {
                let tf = NSTextField(labelWithString: ""); tf.identifier = id; tf.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); return tf
            }()
            l.stringValue = Self.timeFmt.string(from: e.timestamp)
            l.textColor = AppKitTheme.color(p.secondaryText)
            return l
        case "Level":
            let id = NSUserInterfaceItemIdentifier("DiagLvl")
            let pill = tableView.makeView(withIdentifier: id, owner: self) as? AppKitBadgePill ?? {
                let v = AppKitBadgePill(fontSize: 9.5); v.identifier = id; return v
            }()
            let col: NSColor = e.level == .error ? AppKitTheme.color(p.error) : (e.level == .warning ? AppKitTheme.color(p.warning) : AppKitTheme.color(p.secondaryText))
            pill.configure(text: e.level.label, color: col, textColor: col)
            return pill
        case "Cat":
            let id = NSUserInterfaceItemIdentifier("DiagCat")
            let pill = tableView.makeView(withIdentifier: id, owner: self) as? AppKitBadgePill ?? {
                let v = AppKitBadgePill(fontSize: 9.5); v.identifier = id; return v
            }()
            let col = AppKitTheme.color(p.secondaryText)
            pill.configure(text: e.category.rawValue, color: col, textColor: col)
            return pill
        default:
            let id = NSUserInterfaceItemIdentifier("DiagMsg")
            let l = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? {
                let tf = NSTextField(labelWithString: ""); tf.identifier = id; tf.font = .systemFont(ofSize: 11); tf.isSelectable = true; tf.lineBreakMode = .byTruncatingTail; tf.usesSingleLineMode = true; return tf
            }()
            l.stringValue = e.message
            l.textColor = AppKitTheme.color(p.primaryText)
            return l
        }
    }
    @objc private func exportBundle() { let sp = NSSavePanel(); sp.nameFieldStringValue = "SwiftTor-SupportBundle.json"; sp.allowedContentTypes = [.json]; if sp.runModal() == .OK, let u = sp.url { manager.exportSupportBundle(to: u) } }
    @objc private func clear() { manager.clearDiagnostics(); refilter() }
    @objc private func close() { manager.showDiagnosticsSheet = false; closeSheet(self, onDismiss: onDismiss) }
}

// MARK: - 8. RSSManagerVC (Structured Split Tables with Delete Buttons)

@MainActor
final class RSSManagerVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "RSS / Atom Auto-Downloader")
    private let formCard = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 10, padding: 10)
    private let nameF = NSTextField()
    private let urlF = NSTextField()
    private let incF = NSTextField()
    private let excF = NSTextField()
    private let catPopup = NSPopUpButton()
    private let pollSwitch = NSButton(checkboxWithTitle: "Auto-poll (15 min)", target: nil, action: nil)
    private let split = NSSplitView()
    private var didSetSplit = false
    private let rulesTable = NSTableView()
    private let historyTable = NSTableView()
    private var lastHistSig = 0
    private var lastRulesSig = 0

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 740, height: 500))
        backdrop = installSheetBackdrop(in: root)
        iconView.image = NSImage(systemSymbolName: "dot.radiowaves.up.forward", accessibilityDescription: nil)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        pollSwitch.state = manager.settings.rssPollingEnabled ? .on : .off; pollSwitch.target = self; pollSwitch.action = #selector(togglePoll)
        let hdr = NSStackView(views: [iconView, titleLabel, NSView(), pollSwitch, NSButton(title: "Poll Now", target: self, action: #selector(poll)), cancelBtn("Done", target: self, action: #selector(close))]); hdr.spacing = 8

        nameF.placeholderString = "Rule Name"; nameF.widthAnchor.constraint(equalToConstant: 150).isActive = true
        urlF.placeholderString = "https://example.com/feed.xml"
        incF.stringValue = ".*"; incF.placeholderString = "Include Regex"; excF.placeholderString = "Exclude Regex"
        catPopup.addItems(withTitles: manager.categories); catPopup.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let r1 = NSStackView(views: [nameF, urlF]); r1.spacing = 8
        let r2 = NSStackView(views: [incF, excF, catPopup, NSButton(title: "Add Rule", target: self, action: #selector(addRule))]); r2.spacing = 8
        let fv = NSStackView(views: [r1, r2]); fv.orientation = .vertical; fv.spacing = 6; fv.translatesAutoresizingMaskIntoConstraints = false
        r1.widthAnchor.constraint(equalTo: fv.widthAnchor).isActive = true; r2.widthAnchor.constraint(equalTo: fv.widthAnchor).isActive = true
        formCard.contentView.addSubview(fv)
        NSLayoutConstraint.activate([fv.topAnchor.constraint(equalTo: formCard.contentView.topAnchor), fv.leadingAnchor.constraint(equalTo: formCard.contentView.leadingAnchor), fv.trailingAnchor.constraint(equalTo: formCard.contentView.trailingAnchor), fv.bottomAnchor.constraint(equalTo: formCard.contentView.bottomAnchor)])

        let rc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Rule")); rc.resizingMask = .autoresizingMask
        rulesTable.addTableColumn(rc); rulesTable.headerView = nil; rulesTable.rowHeight = 52; rulesTable.dataSource = self; rulesTable.delegate = self
        let rSc = NSScrollView(); rSc.documentView = rulesTable; rSc.hasVerticalScroller = true
        styleSheetTable(rulesTable, scroll: rSc)
        let hc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Hist")); hc.resizingMask = .autoresizingMask
        historyTable.addTableColumn(hc); historyTable.headerView = nil; historyTable.rowHeight = 38; historyTable.dataSource = self; historyTable.delegate = self
        let hSc = NSScrollView(); hSc.documentView = historyTable; hSc.hasVerticalScroller = true
        styleSheetTable(historyTable, scroll: hSc)
        split.isVertical = true; split.dividerStyle = .thin
        split.addArrangedSubview(rSc); split.addArrangedSubview(hSc)

        let v = NSStackView(views: [hdr, formCard, split])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 10; v.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16); v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -32).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if !didSetSplit {
            didSetSplit = true
            split.setPosition(354, ofDividerAt: 0)
        }
    }

    func applyTheme() {
        let th = manager.settings.theme
        let p = AppKitTheme.effectivePalette
        backdrop?.applyTheme(th)
        formCard.applyTheme(th)
        iconView.contentTintColor = AppKitTheme.color(p.accent)
        titleLabel.textColor = AppKitTheme.color(p.primaryText)
        rulesTable.reloadData()
        historyTable.reloadData()
    }

    func refreshFromManager() {
        var rh = Hasher(); rh.combine(manager.settings.rssRules.count)
        for r in manager.settings.rssRules { rh.combine(r.id) }
        let rs = rh.finalize()
        if rs != lastRulesSig {
            lastRulesSig = rs
            rulesTable.reloadData()
        }
        var hh = Hasher(); hh.combine(manager.rssHistory.count)
        for it in manager.rssHistory { hh.combine(it.link) }
        let hs = hh.finalize()
        if hs != lastHistSig {
            lastHistSig = hs
            historyTable.reloadData()
        }
    }

    func cancelSheetFromWindow() { manager.showRSSSheet = false }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === rulesTable ? manager.settings.rssRules.count : manager.rssHistory.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let err = AppKitTheme.color(p.error)
        if tableView === rulesTable {
            let r = manager.settings.rssRules[row]
            let n = NSTextField(labelWithString: r.name); n.font = .systemFont(ofSize: 12, weight: .medium); n.textColor = primary
            let u = NSTextField(labelWithString: r.feedURL.absoluteString); u.font = .systemFont(ofSize: 10); u.textColor = secondary; u.lineBreakMode = .byTruncatingMiddle
            let rx = NSTextField(labelWithString: "Include: \(r.includeRegex)" + (r.excludeRegex.isEmpty ? "" : " • Exclude: \(r.excludeRegex)"))
            rx.font = .monospacedSystemFont(ofSize: 9.5, weight: .regular); rx.textColor = secondary
            let del = NSButton(image: NSImage(systemSymbolName: "trash", accessibilityDescription: "Delete") ?? NSImage(), target: self, action: #selector(deleteRule(_:)))
            del.isBordered = false; del.tag = row; del.contentTintColor = err
            let st = NSStackView(views: [n, u, rx]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 1
            return NSStackView(views: [st, NSView(), del])
        } else {
            let it = manager.rssHistory[row]
            let t = NSTextField(labelWithString: it.title); t.font = .systemFont(ofSize: 11, weight: .medium); t.textColor = primary; t.lineBreakMode = .byTruncatingTail
            let l = NSTextField(labelWithString: it.link); l.font = .systemFont(ofSize: 10); l.textColor = secondary; l.lineBreakMode = .byTruncatingMiddle
            let st = NSStackView(views: [t, l]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 1; return st
        }
    }
    @objc private func deleteRule(_ s: NSButton) {
        var cfg = manager.settings; guard s.tag >= 0 && s.tag < cfg.rssRules.count else { return }
        cfg.rssRules.remove(at: s.tag); manager.applySettings(cfg); rulesTable.reloadData()
    }
    @objc private func togglePoll() { var s = manager.settings; s.rssPollingEnabled = (pollSwitch.state == .on); manager.applySettings(s) }
    @objc private func poll() { manager.pollRSSNow(); historyTable.reloadData() }
    @objc private func addRule() {
        guard let u = URL(string: urlF.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
        var s = manager.settings
        s.rssRules.append(RSSRule(name: nameF.stringValue.isEmpty ? (u.host ?? "RSS Rule") : nameF.stringValue, feedURL: u, includeRegex: incF.stringValue, excludeRegex: excF.stringValue, category: catPopup.titleOfSelectedItem ?? "General"))
        manager.applySettings(s); nameF.stringValue = ""; urlF.stringValue = ""; rulesTable.reloadData()
    }
    @objc private func close() { manager.showRSSSheet = false; closeSheet(self, onDismiss: onDismiss) }
}

// MARK: - 9. EcosystemToolsVC (Structured Tables + Cards)

@MainActor
final class EcosystemToolsVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate, AppKitSheetController {
    private let manager: TorrentManager
    private let onDismiss: () -> Void
    private var backdrop: AppKitGlassBackdropView?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Search, Cloud & Ecosystem Tools")
    private let seg = NSSegmentedControl(labels: ["Indexer Search", "Direct & Metalink", "Cloud Debrid", "Cross-Seed & Config"], trackingMode: .selectOne, target: nil, action: nil)
    private let bannerLabel = NSTextField(labelWithString: "")
    private let idxPane = NSView(); private let idxSearch = NSSearchField(); private let idxTable = NSTableView()
    private let dlPane = NSView(); private let dlField = NSTextField(); private let dlTable = NSTableView()
    private let debridPane = NSView(); private let debridHeader = NSTextField(labelWithString: ""); private let debridField = NSTextField(); private let debridStatus = NSTextField(wrappingLabelWithString: "")
    private let cfgPane = NSView(); private let yamlView = NSTextView()
    private var toolCards: [AppKitCardView] = []
    private var cardTitleLabels: [NSTextField] = []
    private var cardDescLabels: [NSTextField] = []
    private var lastRefreshSig = 0

    init(manager: TorrentManager, onDismiss: @escaping () -> Void) {
        self.manager = manager; self.onDismiss = onDismiss; super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 740, height: 520))
        backdrop = installSheetBackdrop(in: root)
        iconView.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        let hdr = NSStackView(views: [iconView, titleLabel, NSView(), cancelBtn("Done", target: self, action: #selector(close))]); hdr.spacing = 8
        bannerLabel.font = .systemFont(ofSize: 11); bannerLabel.isHidden = true
        seg.selectedSegment = 0; seg.target = self; seg.action = #selector(tabChanged)

        // Indexer
        idxSearch.placeholderString = "Search Prowlarr / Jackett indexers…"
        let iBar = NSStackView(views: [idxSearch, NSButton(title: "Search", target: self, action: #selector(doSearch))]); iBar.spacing = 8
        let ic0 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Idx")); ic0.resizingMask = .autoresizingMask
        idxTable.addTableColumn(ic0); idxTable.headerView = nil; idxTable.rowHeight = 40; idxTable.dataSource = self; idxTable.delegate = self
        let iSc = NSScrollView(); iSc.documentView = idxTable; iSc.hasVerticalScroller = true
        styleSheetTable(idxTable, scroll: iSc)
        stackIn(idxPane, [iBar, iSc])

        // Direct downloads
        dlField.placeholderString = "https://example.com/file.iso (4 parallel Range segments)"
        let dBar = NSStackView(views: [dlField, NSButton(title: "Download", target: self, action: #selector(doDirect))]); dBar.spacing = 8
        let dc0 = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DL")); dc0.resizingMask = .autoresizingMask
        dlTable.addTableColumn(dc0); dlTable.headerView = nil; dlTable.rowHeight = 44; dlTable.dataSource = self; dlTable.delegate = self
        let dSc = NSScrollView(); dSc.documentView = dlTable; dSc.hasVerticalScroller = true
        styleSheetTable(dlTable, scroll: dSc)
        stackIn(dlPane, [dBar, dSc])

        // Debrid
        debridHeader.stringValue = "Provider: \(manager.settings.debridProvider.label) (configure API key in Settings → Automation)"
        debridField.placeholderString = "40-char SHA-1 info-hash hex…"; debridField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let dbBar = NSStackView(views: [debridField, NSButton(title: "Check Cache", target: self, action: #selector(doDebrid))]); dbBar.spacing = 8
        debridStatus.font = .systemFont(ofSize: 11.5)
        stackIn(debridPane, [debridHeader, dbBar, NSButton(title: "Use Selected Torrent Hash", target: self, action: #selector(useSelHash)), debridStatus, NSView()])

        // Cross-seed & config
        let crossCard = toolCard("Zero-Space Cross-Seed (APFS clonefile)", "Match a .torrent against completed library files and clone via copy-on-write.", [NSButton(title: "Choose .torrent to Cross-Seed…", target: self, action: #selector(crossSeed))])
        let trCard = toolCard("Auto-Fetch Public Tracker List", manager.settings.trackerListURL, [NSButton(title: "Fetch & Merge Best Trackers Now", target: self, action: #selector(fetchTrackers))])
        yamlView.isEditable = false; yamlView.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        let ySc = NSScrollView(); ySc.documentView = yamlView; ySc.hasVerticalScroller = true; ySc.heightAnchor.constraint(equalToConstant: 120).isActive = true
        let cfgCard = toolCard("Declarative Config & iCloud Sync", "Export/import JSON, preview YAML, or sync via iCloud.", [
            NSButton(title: "Export JSON…", target: self, action: #selector(exportJSON)),
            NSButton(title: "Preview YAML", target: self, action: #selector(previewYAML)),
            NSButton(title: "Import JSON…", target: self, action: #selector(importJSON)),
            NSButton(title: "Push iCloud", target: self, action: #selector(pushIC)),
            NSButton(title: "Pull iCloud", target: self, action: #selector(pullIC))
        ])
        stackIn(cfgPane, [crossCard, trCard, cfgCard, ySc])

        let container = NSView(); container.translatesAutoresizingMaskIntoConstraints = false
        for p in [idxPane, dlPane, debridPane, cfgPane] {
            p.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(p)
            NSLayoutConstraint.activate([p.topAnchor.constraint(equalTo: container.topAnchor), p.leadingAnchor.constraint(equalTo: container.leadingAnchor), p.trailingAnchor.constraint(equalTo: container.trailingAnchor), p.bottomAnchor.constraint(equalTo: container.bottomAnchor)])
        }

        let v = NSStackView(views: [hdr, bannerLabel, seg, container])
        v.orientation = .vertical; v.alignment = .leading; v.spacing = 10; v.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16); v.translatesAutoresizingMaskIntoConstraints = false
        for s in v.arrangedSubviews { s.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -32).isActive = true }
        root.addSubview(v)
        NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: root.topAnchor), v.leadingAnchor.constraint(equalTo: root.leadingAnchor), v.trailingAnchor.constraint(equalTo: root.trailingAnchor), v.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        self.view = root
        applyTheme()
        tabChanged()
    }

    func applyTheme() {
        let th = manager.settings.theme
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let accent = AppKitTheme.color(p.accent)
        backdrop?.applyTheme(th)
        iconView.contentTintColor = accent
        titleLabel.textColor = primary
        bannerLabel.textColor = accent
        debridHeader.textColor = primary
        debridStatus.textColor = secondary
        for c in toolCards { c.applyTheme(th) }
        for l in cardTitleLabels { l.textColor = primary }
        for l in cardDescLabels { l.textColor = secondary }
        styleSheetTextView(yamlView)
        idxTable.reloadData()
        dlTable.reloadData()
    }

    func refreshFromManager() {
        var h = Hasher()
        h.combine(manager.indexerResults.count); h.combine(manager.directDownloads.count)
        h.combine(manager.lastStatusBanner); h.combine(manager.lastDebridStatus?.message)
        for d in manager.directDownloads { h.combine(d.fileName); h.combine(d.status); h.combine(Int((d.progress * 100).rounded())) }
        let sig = h.finalize()
        guard sig != lastRefreshSig else { return }
        lastRefreshSig = sig
        bannerLabel.isHidden = (manager.lastStatusBanner == nil)
        bannerLabel.stringValue = manager.lastStatusBanner ?? ""
        if let st = manager.lastDebridStatus { debridStatus.stringValue = "\(st.provider.label): \(st.message)" }
        idxTable.reloadData()
        dlTable.reloadData()
    }

    func cancelSheetFromWindow() { manager.showEcosystemSheet = false }

    private func stackIn(_ pane: NSView, _ views: [NSView]) {
        let s = NSStackView(views: views); s.orientation = .vertical; s.alignment = .leading; s.spacing = 10; s.translatesAutoresizingMaskIntoConstraints = false
        for vw in views { if !(vw is NSButton) { vw.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true } }
        pane.addSubview(s)
        NSLayoutConstraint.activate([s.topAnchor.constraint(equalTo: pane.topAnchor), s.leadingAnchor.constraint(equalTo: pane.leadingAnchor), s.trailingAnchor.constraint(equalTo: pane.trailingAnchor), s.bottomAnchor.constraint(equalTo: pane.bottomAnchor)])
    }
    private func toolCard(_ title: String, _ desc: String, _ btns: [NSButton]) -> AppKitCardView {
        let c = AppKitCardView(target: .sheetsAndPanels, cornerRadius: 10, padding: 10)
        toolCards.append(c)
        let t = NSTextField(labelWithString: title); t.font = .systemFont(ofSize: 12, weight: .semibold); cardTitleLabels.append(t)
        let d = NSTextField(wrappingLabelWithString: desc); d.font = .systemFont(ofSize: 10.5); cardDescLabels.append(d)
        let row = NSStackView(views: btns); row.spacing = 6
        let st = NSStackView(views: [t, d, row]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 5; st.translatesAutoresizingMaskIntoConstraints = false
        c.contentView.addSubview(st)
        NSLayoutConstraint.activate([st.topAnchor.constraint(equalTo: c.contentView.topAnchor), st.leadingAnchor.constraint(equalTo: c.contentView.leadingAnchor), st.trailingAnchor.constraint(equalTo: c.contentView.trailingAnchor), st.bottomAnchor.constraint(equalTo: c.contentView.bottomAnchor)])
        return c
    }

    @objc private func tabChanged() {
        let i = seg.selectedSegment
        idxPane.isHidden = (i != 0); dlPane.isHidden = (i != 1); debridPane.isHidden = (i != 2); cfgPane.isHidden = (i != 3)
        bannerLabel.isHidden = (manager.lastStatusBanner == nil); bannerLabel.stringValue = manager.lastStatusBanner ?? ""
        idxTable.reloadData(); dlTable.reloadData()
        if let st = manager.lastDebridStatus { debridStatus.stringValue = "\(st.provider.label): \(st.message)" }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === idxTable ? manager.indexerResults.count : manager.directDownloads.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        if tableView === idxTable {
            guard row >= 0 && row < manager.indexerResults.count else { return nil }
            let r = manager.indexerResults[row]
            let t = NSTextField(labelWithString: r.title); t.font = .systemFont(ofSize: 11.5, weight: .medium); t.textColor = primary; t.lineBreakMode = .byTruncatingTail
            let m = NSTextField(labelWithString: "\(r.indexer) • \(AppKitFormat.bytes(r.sizeBytes)) • S:\(r.seeders) L:\(r.leechers)"); m.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); m.textColor = secondary
            let add = NSButton(title: "Add", target: self, action: #selector(addIndexerItem(_:))); add.tag = row; add.controlSize = .small
            let st = NSStackView(views: [t, m]); st.orientation = .vertical; st.alignment = .leading; st.spacing = 1
            return NSStackView(views: [st, NSView(), add])
        } else {
            guard row >= 0 && row < manager.directDownloads.count else { return nil }
            let d = manager.directDownloads[row]
            let t = NSTextField(labelWithString: d.fileName); t.font = .systemFont(ofSize: 11.5, weight: .medium); t.textColor = primary; t.lineBreakMode = .byTruncatingMiddle
            let s = NSTextField(labelWithString: d.status); s.font = .systemFont(ofSize: 10); s.textColor = secondary
            let bar = AppKitProgressBar(height: 4); bar.progress = d.progress; bar.tintColor = d.progress >= 1.0 ? AppKitTheme.color(p.upload) : AppKitTheme.color(p.download)
            let top = NSStackView(views: [t, NSView(), s])
            let st = NSStackView(views: [top, bar]); st.orientation = .vertical; st.spacing = 4
            top.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true; bar.widthAnchor.constraint(equalTo: st.widthAnchor).isActive = true
            return st
        }
    }
    @objc private func addIndexerItem(_ s: NSButton) {
        guard s.tag >= 0 && s.tag < manager.indexerResults.count else { return }
        let url = manager.indexerResults[s.tag].downloadURL
        if url.lowercased().hasPrefix("magnet:?") { manager.addMagnet(urlString: url) } else { manager.enqueueDirectDownload(urlString: url) }
    }
    @objc private func doSearch() { manager.searchIndexers(query: idxSearch.stringValue); tabChanged() }
    @objc private func doDirect() { manager.enqueueDirectDownload(urlString: dlField.stringValue); dlField.stringValue = ""; tabChanged() }
    @objc private func doDebrid() { manager.checkCloudDebrid(infoHashHex: debridField.stringValue); tabChanged() }
    @objc private func useSelHash() { if let s = manager.selectedTorrent { debridField.stringValue = s.id.hexString } }
    @objc private func crossSeed() { let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]; if p.runModal() == .OK, let u = p.url { manager.crossSeedFromTorrentFile(at: u); tabChanged() } }
    @objc private func fetchTrackers() { manager.fetchPublicTrackers(); tabChanged() }
    @objc private func previewYAML() { yamlView.string = manager.exportConfigYAML() ?? "" }
    @objc private func pushIC() { manager.syncSettingsToICloud(); tabChanged() }
    @objc private func pullIC() { manager.pullSettingsFromICloud(); tabChanged() }
    @objc private func exportJSON() { guard let d = manager.exportConfigJSON() else { return }; let sp = NSSavePanel(); sp.nameFieldStringValue = "swifttor-config.json"; sp.allowedContentTypes = [.json]; if sp.runModal() == .OK, let u = sp.url { try? d.write(to: u, options: .atomic); manager.lastStatusBanner = "Exported config."; tabChanged() } }
    @objc private func importJSON() { let p = NSOpenPanel(); p.allowedContentTypes = [.json]; if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) { manager.importConfigJSON(d); tabChanged() } }
    @objc private func close() { manager.showEcosystemSheet = false; closeSheet(self, onDismiss: onDismiss) }
}
