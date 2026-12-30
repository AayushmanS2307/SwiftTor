import AppKit
import UniformTypeIdentifiers
import TorrentCore
import TorrentEngine

/// Refined pure AppKit `NSTableView` torrent list/table pane with capsule badges, tinted progress bars,
/// separate colored ↓/↑ speed labels, Remote Thin-Client banner/popovers, Bulk Action Bar,
/// drag-to-reorder queue, and `.torrent`/magnet drag-and-drop.
@MainActor
final class AppKitTorrentListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let manager: TorrentManager
    private let backdrop = AppKitGlassBackdropView(target: .torrentList)
    private let remoteBanner = NSStackView()
    private let remoteDot = NSView()
    private let remoteSummary = NSTextField(labelWithString: "")
    private let remoteTurtleBtn = NSButton()
    private let remoteErrorBar = NSTextField(labelWithString: "")
    private let remoteDivider = NSBox()

    private let bulkBar = NSStackView()
    private let bulkCountLabel = NSTextField(labelWithString: "")
    private let tagMenuBtn = NSPopUpButton()
    private let bulkDivider = NSBox()

    private let colsBar = NSStackView()
    private let colsDivider = NSBox()
    private let colsLabel = NSTextField(labelWithString: "Columns:")
    private let peersCheck = NSButton(checkboxWithTitle: "Peers", target: nil, action: nil)
    private let ratioCheck = NSButton(checkboxWithTitle: "Ratio", target: nil, action: nil)
    private let etaCheck = NSButton(checkboxWithTitle: "ETA", target: nil, action: nil)

    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyStack = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No Torrents")
    private let emptyDesc = NSTextField(wrappingLabelWithString: "Drag a .torrent file here, click + to browse, or press ⌘M to add a magnet link.")

    var onRequestDelete: ((TorrentSnapshot) -> Void)?
    var onRequestOpenFile: (() -> Void)?

    private var currentTorrents: [TorrentSnapshot] = []
    private var currentRemote: [RemoteDaemonClient.RemoteEntry] = []
    private var currentRemoteMode: Bool? = nil
    private var currentTableMode: Bool? = nil
    private var lastThemeSig = 0
    private var lastSelectedIDs: Set<InfoHash> = []
    private var suppressSelection = false
    private static let dragType = NSPasteboard.PasteboardType("com.swifttor.appkit.row")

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

        // Remote banner
        remoteBanner.orientation = .horizontal; remoteBanner.spacing = 6
        remoteBanner.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        remoteBanner.wantsLayer = true
        remoteDot.wantsLayer = true; remoteDot.layer?.cornerRadius = 4; remoteDot.translatesAutoresizingMaskIntoConstraints = false
        remoteDot.widthAnchor.constraint(equalToConstant: 8).isActive = true; remoteDot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        remoteSummary.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium); remoteSummary.lineBreakMode = .byTruncatingTail
        remoteTurtleBtn.bezelStyle = .rounded; remoteTurtleBtn.controlSize = .mini; remoteTurtleBtn.target = self; remoteTurtleBtn.action = #selector(remoteToggleTurtle)
        remoteBanner.addArrangedSubview(remoteDot); remoteBanner.addArrangedSubview(remoteSummary); remoteBanner.addArrangedSubview(NSView())
        remoteBanner.addArrangedSubview(miniBtn("Magnet…", #selector(remoteMagnet)))
        remoteBanner.addArrangedSubview(miniBtn("Upload…", #selector(remoteUpload)))
        remoteBanner.addArrangedSubview(miniBtn("Limits…", #selector(remoteLimits)))
        remoteBanner.addArrangedSubview(remoteTurtleBtn)
        remoteBanner.addArrangedSubview(miniBtn("Pause", #selector(remotePauseAll)))
        remoteBanner.addArrangedSubview(miniBtn("Resume", #selector(remoteResumeAll)))
        remoteBanner.addArrangedSubview(miniBtn("Exit", #selector(remoteExit)))
        remoteBanner.isHidden = true
        remoteDivider.boxType = .separator; remoteDivider.isHidden = true

        remoteErrorBar.font = .systemFont(ofSize: 11); remoteErrorBar.isHidden = true

        // Bulk bar
        bulkBar.orientation = .horizontal; bulkBar.spacing = 6
        bulkBar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bulkBar.wantsLayer = true
        bulkCountLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        tagMenuBtn.pullsDown = true; tagMenuBtn.controlSize = .small
        tagMenuBtn.addItems(withTitles: ["Tag", "linux", "media", "archive", "priority"])
        tagMenuBtn.target = self; tagMenuBtn.action = #selector(bulkTagPicked(_:))
        bulkBar.addArrangedSubview(bulkCountLabel); bulkBar.addArrangedSubview(NSView())
        bulkBar.addArrangedSubview(miniBtn("Pause", #selector(bulkPause)))
        bulkBar.addArrangedSubview(miniBtn("Resume", #selector(bulkResume)))
        bulkBar.addArrangedSubview(tagMenuBtn)
        bulkBar.addArrangedSubview(miniBtn("Trackers…", #selector(bulkTrackers)))
        bulkBar.addArrangedSubview(miniBtn("Remove", #selector(bulkRemove)))
        bulkBar.addArrangedSubview(miniBtn("Clear", #selector(bulkClear)))
        bulkBar.isHidden = true
        bulkDivider.boxType = .separator; bulkDivider.isHidden = true

        // Column toggle bar
        colsBar.orientation = .horizontal; colsBar.spacing = 10
        colsBar.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
        colsLabel.font = .systemFont(ofSize: 11)
        colsBar.addArrangedSubview(colsLabel)
        for chk in [peersCheck, ratioCheck, etaCheck] {
            chk.controlSize = .mini; chk.font = .systemFont(ofSize: 11)
            chk.target = self; chk.action = #selector(toggleCol(_:))
            colsBar.addArrangedSubview(chk)
        }
        colsBar.addArrangedSubview(NSView()); colsBar.isHidden = true
        colsDivider.boxType = .separator; colsDivider.isHidden = true

        // Table
        tableView.usesAutomaticRowHeights = false
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.rowSizeStyle = .custom
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.intercellSpacing = NSSize(width: 4, height: 4)
        tableView.dataSource = self; tableView.delegate = self
        tableView.registerForDraggedTypes([Self.dragType, .fileURL, .URL, .string])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        let m = NSMenu(); m.delegate = self; tableView.menu = m

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true; scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false

        // Empty state
        emptyStack.orientation = .vertical; emptyStack.alignment = .centerX; emptyStack.spacing = 8; emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.image = AppKitPlatform.safeImage("tray")
        emptyIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        emptyLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyLabel.alignment = .center
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyDesc.font = .systemFont(ofSize: 12)
        emptyDesc.alignment = .center
        emptyDesc.lineBreakMode = .byWordWrapping
        emptyDesc.maximumNumberOfLines = 0
        emptyDesc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let openFileBtn = NSButton(title: "Open .torrent File…", target: self, action: #selector(openFile))
        let addMagBtn = NSButton(title: "Add Magnet…", target: self, action: #selector(addMagnet))
        let actions = NSStackView(views: [openFileBtn, addMagBtn]); actions.spacing = 8
        actions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [emptyIcon, emptyLabel, emptyDesc, actions] { emptyStack.addArrangedSubview(v) }

        let remoteWrap = wrapHorizontalBar(remoteBanner)
        let bulkWrap = wrapHorizontalBar(bulkBar)
        let colsWrap = wrapHorizontalBar(colsBar)
        let stack = NSStackView(views: [remoteWrap, remoteDivider, remoteErrorBar, bulkWrap, bulkDivider, colsWrap, colsDivider, scrollView])
        stack.orientation = .vertical; stack.spacing = 0; stack.detachesHiddenViews = true; stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack); root.addSubview(emptyStack)

        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: root.topAnchor), backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor), backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            remoteWrap.widthAnchor.constraint(equalTo: stack.widthAnchor), remoteDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            remoteErrorBar.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bulkWrap.widthAnchor.constraint(equalTo: stack.widthAnchor), bulkDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            colsWrap.widthAnchor.constraint(equalTo: stack.widthAnchor), colsDivider.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scrollView.widthAnchor.constraint(equalTo: stack.widthAnchor),

            emptyStack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            emptyStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            emptyLabel.widthAnchor.constraint(equalTo: emptyStack.widthAnchor),
            emptyDesc.widthAnchor.constraint(equalTo: emptyStack.widthAnchor)
        ])

        self.view = root
        sync()
    }

    private func wrapHorizontalBar(_ bar: NSView) -> NSScrollView {
        let clip = FlippedClipView()
        clip.drawsBackground = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        clip.documentView = bar
        let sc = NSScrollView()
        sc.contentView = clip
        sc.hasHorizontalScroller = false
        sc.hasVerticalScroller = false
        sc.drawsBackground = false
        sc.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: clip.topAnchor),
            bar.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            bar.heightAnchor.constraint(equalTo: sc.heightAnchor),
            bar.widthAnchor.constraint(greaterThanOrEqualTo: clip.widthAnchor),
            sc.heightAnchor.constraint(equalToConstant: 30)
        ])
        sc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sc.isHidden = bar.isHidden
        return sc
    }

    private func miniBtn(_ title: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: sel); b.bezelStyle = .rounded; b.controlSize = .mini; return b
    }

    func sync() {
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let accent = AppKitTheme.color(p.accent)
        let warn = AppKitTheme.color(p.warning)
        let dl = AppKitTheme.color(p.download)
        let ul = AppKitTheme.color(p.upload)

        let themeSig = AppKitTheme.renderSignature
        let themeChanged = themeSig != lastThemeSig
        lastThemeSig = themeSig
        if themeChanged {
            backdrop.applyTheme(manager.settings.theme)
            remoteBanner.layer?.backgroundColor = accent.withAlphaComponent(0.12).cgColor
            bulkBar.layer?.backgroundColor = accent.withAlphaComponent(0.12).cgColor
            remoteSummary.textColor = primary
            remoteErrorBar.textColor = warn
            bulkCountLabel.textColor = primary
            colsLabel.textColor = secondary
            emptyIcon.contentTintColor = secondary
            emptyLabel.textColor = primary
            emptyDesc.textColor = secondary
        }

        let remote = manager.remoteModeEnabled
        let tbl = manager.settings.useTableViewMode
        if currentRemoteMode != remote || currentTableMode != tbl {
            currentRemoteMode = remote; currentTableMode = tbl
            rebuildColumns(remote: remote, table: tbl)
        }

        remoteBanner.isHidden = !remote
        remoteBanner.enclosingScrollView?.isHidden = !remote
        remoteDivider.isHidden = !remote
        if remote {
            remoteDot.layer?.backgroundColor = (manager.remoteConnectionMode == "Live SSE" ? ul : (manager.remoteConnectionMode.hasPrefix("Polling") ? dl : warn)).cgColor
            remoteSummary.stringValue = "\(manager.remoteConnectionMode) • ↓\(AppKitFormat.compactSpeed(manager.remoteDownRate)) ↑\(AppKitFormat.compactSpeed(manager.remoteUpRate))"
            remoteTurtleBtn.image = AppKitPlatform.safeImage(manager.remoteTurtleMode ? "tortoise.fill" : "tortoise", description: "Turtle")
            remoteTurtleBtn.contentTintColor = manager.remoteTurtleMode ? warn : primary
            remoteErrorBar.isHidden = (manager.remoteLastError == nil)
            remoteErrorBar.stringValue = "  ⚠︎ \(manager.remoteLastError ?? "")"
        } else {
            remoteErrorBar.isHidden = true
        }

        colsBar.isHidden = remote || !tbl; colsBar.enclosingScrollView?.isHidden = remote || !tbl; colsDivider.isHidden = remote || !tbl
        peersCheck.state = manager.settings.showPeersColumn ? .on : .off
        ratioCheck.state = manager.settings.showRatioColumn ? .on : .off
        etaCheck.state = manager.settings.showETAColumn ? .on : .off
        if !remote && tbl {
            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("Peers"))?.isHidden = !manager.settings.showPeersColumn
            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("Ratio"))?.isHidden = !manager.settings.showRatioColumn
            tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("ETA"))?.isHidden = !manager.settings.showETAColumn
        }

        let showBulk = !remote && manager.selectedTorrentIDs.count >= 2
        bulkBar.isHidden = !showBulk; bulkBar.enclosingScrollView?.isHidden = !showBulk; bulkDivider.isHidden = !showBulk
        bulkCountLabel.stringValue = "\(manager.selectedTorrentIDs.count) selected"

        if remote {
            let next = manager.remoteEntries
            let changed = next.count != currentRemote.count || !zip(next, currentRemote).allSatisfy { $0.id == $1.id }
            currentRemote = next
            emptyStack.isHidden = !next.isEmpty
            emptyLabel.stringValue = "No Remote Torrents"
            emptyDesc.stringValue = manager.remoteLastError ?? "Connecting to \(manager.settings.remoteDaemonURL)…"
            if changed || themeChanged {
                suppressSelection = true
                tableView.reloadData()
                if let selID = manager.remoteSelectedID, let idx = next.firstIndex(where: { $0.id == selID }) {
                    tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                }
                suppressSelection = false
            } else {
                refreshVisible()
            }
        } else {
            let next = manager.filteredTorrents
            let changed = next.count != currentTorrents.count || !zip(next, currentTorrents).allSatisfy { $0.id == $1.id }
            let selectionChanged = (manager.selectedTorrentIDs != lastSelectedIDs)
            currentTorrents = next
            emptyStack.isHidden = !next.isEmpty
            emptyLabel.stringValue = "No Torrents"
            emptyDesc.stringValue = "Drag a .torrent file here, click + to browse, or press ⌘M to add a magnet link."
            if changed || themeChanged {
                suppressSelection = true
                tableView.reloadData()
                restoreSelection(in: next)
                suppressSelection = false
            } else {
                if selectionChanged {
                    suppressSelection = true
                    restoreSelection(in: next)
                    suppressSelection = false
                }
                refreshVisible()
            }
        }
    }

    private func restoreSelection(in list: [TorrentSnapshot]) {
        var idx = IndexSet()
        for (i, t) in list.enumerated() where manager.selectedTorrentIDs.contains(t.id) { idx.insert(i) }
        if tableView.selectedRowIndexes != idx {
            tableView.selectRowIndexes(idx, byExtendingSelection: false)
        }
        lastSelectedIDs = manager.selectedTorrentIDs
    }

    private func rebuildColumns(remote: Bool, table: Bool) {
        for c in tableView.tableColumns { tableView.removeTableColumn(c) }
        if remote || !table {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Card"))
            c.resizingMask = .autoresizingMask
            tableView.addTableColumn(c)
            tableView.headerView = nil
            tableView.rowHeight = remote ? 54 : 78
        } else {
            for (id, title, w, mw) in [("Name", "Name", 180.0, 110.0), ("State", "State", 92.0, 70.0), ("Progress", "Progress", 68.0, 54.0), ("Down", "↓ Speed", 76.0, 58.0), ("Up", "↑ Speed", 76.0, 58.0), ("Peers", "Peers", 58.0, 44.0), ("Ratio", "Ratio", 52.0, 42.0), ("ETA", "ETA", 58.0, 44.0)] {
                let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
                c.title = title; c.width = w; c.minWidth = mw
                c.resizingMask = id == "Name" ? [.autoresizingMask, .userResizingMask] : .userResizingMask
                tableView.addTableColumn(c)
            }
            tableView.headerView = NSTableHeaderView()
            tableView.rowHeight = 26
        }
        suppressSelection = true
        tableView.reloadData()
        if !remote { restoreSelection(in: currentTorrents) }
        suppressSelection = false
    }

    private func refreshVisible() {
        let rows = tableView.rows(in: scrollView.documentVisibleRect)
        guard rows.length > 0 else { return }
        for r in rows.location..<(rows.location + rows.length) {
            if currentRemoteMode == true {
                guard r < currentRemote.count, let v = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? AKRemoteRow else { continue }
                v.configure(currentRemote[r])
            } else if currentTableMode == true {
                guard r < currentTorrents.count else { continue }
                for col in 0..<tableView.numberOfColumns {
                    if let c = tableView.view(atColumn: col, row: r, makeIfNecessary: false) as? AKTableCellView {
                        configureCell(c, tableView.tableColumns[col].identifier.rawValue, currentTorrents[r])
                    }
                }
            } else {
                guard r < currentTorrents.count, let v = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? AKCardRow else { continue }
                v.configure(currentTorrents[r])
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        currentRemoteMode == true ? currentRemote.count : currentTorrents.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if currentRemoteMode == true {
            guard row < currentRemote.count else { return nil }
            let id = NSUserInterfaceItemIdentifier("AKRem")
            let v = tableView.makeView(withIdentifier: id, owner: self) as? AKRemoteRow ?? { let x = AKRemoteRow(); x.identifier = id; return x }()
            v.configure(currentRemote[row]); return v
        }
        guard row < currentTorrents.count else { return nil }
        let snap = currentTorrents[row]
        if currentTableMode == true {
            let colID = tableColumn?.identifier.rawValue ?? "Name"
            let id = NSUserInterfaceItemIdentifier("AKTbl-\(colID)")
            let c = tableView.makeView(withIdentifier: id, owner: self) as? AKTableCellView ?? {
                let x = AKTableCellView(); x.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.lineBreakMode = .byTruncatingMiddle
                tf.usesSingleLineMode = true
                tf.font = colID == "Name" ? .systemFont(ofSize: 12) : .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                tf.translatesAutoresizingMaskIntoConstraints = false
                x.addSubview(tf); x.textField = tf
                NSLayoutConstraint.activate([
                    tf.leadingAnchor.constraint(equalTo: x.leadingAnchor, constant: 4),
                    tf.trailingAnchor.constraint(equalTo: x.trailingAnchor, constant: -4),
                    tf.centerYAnchor.constraint(equalTo: x.centerYAnchor)
                ])
                return x
            }()
            configureCell(c, colID, snap); return c
        }
        let id = NSUserInterfaceItemIdentifier("AKCard")
        let v = tableView.makeView(withIdentifier: id, owner: self) as? AKCardRow ?? { let x = AKCardRow(); x.identifier = id; return x }()
        v.configure(snap); return v
    }

    private func configureCell(_ cell: AKTableCellView, _ colID: String, _ t: TorrentSnapshot) {
        let p = AppKitTheme.effectivePalette
        let text: String
        let baseColor: NSColor
        switch colID {
        case "Name": text = t.name; baseColor = AppKitTheme.color(p.primaryText)
        case "State": text = t.state.displayName; baseColor = AppKitTheme.color(p.primaryText)
        case "Progress": text = AppKitFormat.percent(t.progress); baseColor = AppKitTheme.color(p.primaryText)
        case "Down": text = AppKitFormat.compactSpeed(t.downloadRate); baseColor = t.downloadRate > 0 ? AppKitTheme.color(p.download) : AppKitTheme.color(p.secondaryText)
        case "Up": text = AppKitFormat.compactSpeed(t.uploadRate); baseColor = t.uploadRate > 0 ? AppKitTheme.color(p.upload) : AppKitTheme.color(p.secondaryText)
        case "Peers": text = "\(t.connectedSeeds)/\(t.connectedPeers)"; baseColor = AppKitTheme.color(p.primaryText)
        case "Ratio": text = AppKitFormat.ratio(t.shareRatio); baseColor = AppKitTheme.color(p.primaryText)
        case "ETA": text = AppKitFormat.eta(t.etaSeconds); baseColor = AppKitTheme.color(p.primaryText)
        default: text = ""; baseColor = AppKitTheme.color(p.primaryText)
        }
        cell.configure(text: text, color: baseColor)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        if currentRemoteMode == true {
            let r = tableView.selectedRow
            if r >= 0 && r < currentRemote.count { manager.selectRemoteTorrent(currentRemote[r].id) }
            return
        }
        var set = Set<InfoHash>()
        var first: InfoHash?
        for r in tableView.selectedRowIndexes where r < currentTorrents.count {
            let id = currentTorrents[r].id
            if first == nil { first = id }
            set.insert(id)
        }
        lastSelectedIDs = set
        manager.selectedTorrentIDs = set
        manager.selectedTorrentID = first
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard currentRemoteMode != true else { return nil }
        let p = NSPasteboardItem(); p.setString("\(row)", forType: Self.dragType); return p
    }
    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        if info.draggingPasteboard.types?.contains(Self.dragType) == true && currentRemoteMode != true {
            tableView.setDropRow(row, dropOperation: .above); return .move
        }
        return info.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSString.self], options: nil) ? .copy : []
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        if let raw = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.dragType), let from = Int(raw), from >= 0, from < currentTorrents.count {
            manager.moveQueueIndices(from: IndexSet(integer: from), to: row); return true
        }
        var handled = false
        if let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            for u in urls {
                handled = true
                if manager.remoteModeEnabled && u.pathExtension.lowercased() == "torrent" { manager.sendRemoteTorrentUpload(url: u) }
                else { manager.handleIncomingURL(u) }
            }
        }
        if let strs = info.draggingPasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            for s in strs where s.lowercased().contains("magnet:?") { handled = true; manager.addMagnet(urlString: s) }
        }
        return handled
    }

    @objc private func openFile() { onRequestOpenFile?() }
    @objc private func addMagnet() { manager.showMagnetSheet = true }
    @objc private func toggleCol(_ s: NSButton) {
        var cfg = manager.settings
        if s === peersCheck { cfg.showPeersColumn = (s.state == .on) }
        else if s === ratioCheck { cfg.showRatioColumn = (s.state == .on) }
        else if s === etaCheck { cfg.showETAColumn = (s.state == .on) }
        manager.applySettings(cfg)
    }

    @objc private func bulkPause() { manager.bulkPause(ids: manager.selectedTorrentIDs) }
    @objc private func bulkResume() { manager.bulkResume(ids: manager.selectedTorrentIDs) }
    @objc private func bulkClear() { manager.selectedTorrentIDs.removeAll() }
    @objc private func bulkRemove() {
        let ids = manager.selectedTorrentIDs
        guard !ids.isEmpty, let win = view.window else { return }
        let a = NSAlert()
        a.messageText = "Remove \(ids.count) selected torrents?"
        a.addButton(withTitle: "Remove from List")
        a.addButton(withTitle: manager.settings.deleteToTrash ? "Remove & Move to Trash" : "Remove & Delete Files")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: win) { [weak self] resp in
            guard let self else { return }
            if resp == .alertFirstButtonReturn {
                self.manager.bulkRemove(ids: ids, deleteFiles: false)
                self.manager.selectedTorrentIDs.removeAll()
            } else if resp == .alertSecondButtonReturn {
                self.manager.bulkRemove(ids: ids, deleteFiles: true)
                self.manager.selectedTorrentIDs.removeAll()
            }
        }
    }
    @objc private func bulkTagPicked(_ s: NSPopUpButton) {
        if let t = s.selectedItem?.title, s.indexOfSelectedItem > 0 {
            manager.bulkAssignTag(t, ids: manager.selectedTorrentIDs)
        }
    }
    @objc private func bulkTrackers() {
        guard let win = view.window else { return }
        let a = NSAlert(); a.messageText = "Bulk Tracker Edit (\(manager.selectedTorrentIDs.count))"
        let stack = NSStackView(); stack.orientation = .vertical; stack.spacing = 6
        let findF = NSTextField(); findF.placeholderString = "Find substring (or leave blank to add/remove)"
        let replF = NSTextField(); replF.placeholderString = "Replace with"
        let addF = NSTextField(); addF.placeholderString = "Add / remove tracker URL"
        for f in [findF, replF, addF] { f.widthAnchor.constraint(equalToConstant: 300).isActive = true; stack.addArrangedSubview(f) }
        a.accessoryView = stack
        a.addButton(withTitle: "Replace"); a.addButton(withTitle: "Add URL"); a.addButton(withTitle: "Remove URL"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: win) { [weak self] resp in
            guard let self else { return }
            let ids = self.manager.selectedTorrentIDs
            switch resp {
            case .alertFirstButtonReturn:
                if !findF.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { self.manager.bulkReplaceTrackers(ids: ids, find: findF.stringValue, replaceWith: replF.stringValue) }
            case .alertSecondButtonReturn:
                if !addF.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { self.manager.bulkAddTracker(ids: ids, urlString: addF.stringValue) }
            case .alertThirdButtonReturn:
                if !addF.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { self.manager.bulkRemoveTracker(ids: ids, urlString: addF.stringValue) }
            default: break
            }
        }
    }

    @objc private func remoteUpload() { onRequestOpenFile?() }
    @objc private func remoteToggleTurtle() { manager.sendRemoteAction(path: "/api/v1/toggle-turtle") }
    @objc private func remotePauseAll() { manager.sendRemoteAction(path: "/api/v1/pause-all") }
    @objc private func remoteResumeAll() { manager.sendRemoteAction(path: "/api/v1/resume-all") }
    @objc private func remoteExit() { manager.toggleRemoteThinClient(false) }
    @objc private func remoteMagnet() {
        guard let win = view.window else { return }
        let a = NSAlert(); a.messageText = "Send Magnet to Daemon"
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 22)); f.placeholderString = "magnet:?xt=urn:btih:…"
        a.accessoryView = f; a.addButton(withTitle: "Send"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: win) { [weak self] r in
            if r == .alertFirstButtonReturn {
                let u = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !u.isEmpty { self?.manager.sendRemoteAction(path: "/api/v1/magnets", body: ["uri": u]) }
            }
        }
    }
    @objc private func remoteLimits() {
        guard let win = view.window else { return }
        let a = NSAlert(); a.messageText = "Daemon Global Speed Limits (KB/s)"
        let dl = NSTextField(string: "\(manager.remoteGlobalDownLimit / 1024)"); dl.placeholderString = "Download (0=∞)"
        let ul = NSTextField(string: "\(manager.remoteGlobalUpLimit / 1024)"); ul.placeholderString = "Upload (0=∞)"
        let st = NSStackView(views: [dl, ul]); st.spacing = 8
        dl.widthAnchor.constraint(equalToConstant: 100).isActive = true; ul.widthAnchor.constraint(equalToConstant: 100).isActive = true
        a.accessoryView = st; a.addButton(withTitle: "Apply"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: win) { [weak self] r in
            if r == .alertFirstButtonReturn {
                let dlKB = max(0, Int64(dl.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
                let ulKB = max(0, Int64(ul.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
                self?.manager.setRemoteGlobalLimits(downKBps: dlKB, upKBps: ulKB)
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard currentRemoteMode != true else { return }
        let r = tableView.clickedRow
        guard r >= 0 && r < currentTorrents.count else { return }
        let t = currentTorrents[r]
        func add(_ title: String, _ sel: Selector) {
            let i = menu.addItem(withTitle: title, action: sel, keyEquivalent: "")
            i.target = self; i.representedObject = t.id.hexString
        }
        add((t.state == .paused || t.state == .error) ? "Resume" : "Pause", (t.state == .paused || t.state == .error) ? #selector(ctxResume(_:)) : #selector(ctxPause(_:)))
        menu.addItem(.separator())
        add("Options & Trackers…", #selector(ctxOpts(_:)))
        let qm = NSMenu()
        for (lbl, sel) in [("Move Up", #selector(ctxUp(_:))), ("Move Down", #selector(ctxDown(_:))), ("Move to Top", #selector(ctxTop(_:))), ("Move to Bottom", #selector(ctxBot(_:)))] {
            let qi = qm.addItem(withTitle: lbl, action: sel, keyEquivalent: ""); qi.target = self; qi.representedObject = t.id.hexString
        }
        let qItem = menu.addItem(withTitle: "Queue Position", action: nil, keyEquivalent: ""); qItem.submenu = qm
        menu.addItem(.separator())
        add("Force Recheck", #selector(ctxRecheck(_:)))
        add("Re-announce Trackers", #selector(ctxReannounce(_:)))
        add("Extract Archives", #selector(ctxExtract(_:)))
        add("Check Cloud Debrid Cache", #selector(ctxDebrid(_:)))
        menu.addItem(.separator())
        add("Reveal in Finder", #selector(ctxReveal(_:)))
        add("Copy Magnet Link", #selector(ctxMagnet(_:)))
        menu.addItem(.separator())
        add("Remove…", #selector(ctxRemove(_:)))
    }

    private func snap(_ s: NSMenuItem) -> TorrentSnapshot? {
        guard let hex = s.representedObject as? String else { return nil }
        return currentTorrents.first { $0.id.hexString == hex }
    }
    @objc private func ctxResume(_ s: NSMenuItem) { if let t = snap(s) { manager.resume(t.id) } }
    @objc private func ctxPause(_ s: NSMenuItem) { if let t = snap(s) { manager.pause(t.id) } }
    @objc private func ctxOpts(_ s: NSMenuItem) { if let t = snap(s) { manager.editingOverrideTorrent = t } }
    @objc private func ctxUp(_ s: NSMenuItem) { if let t = snap(s) { manager.moveQueue(id: t.id, offset: -1) } }
    @objc private func ctxDown(_ s: NSMenuItem) { if let t = snap(s) { manager.moveQueue(id: t.id, offset: 1) } }
    @objc private func ctxTop(_ s: NSMenuItem) { if let t = snap(s) { manager.moveQueue(id: t.id, offset: -manager.torrents.count) } }
    @objc private func ctxBot(_ s: NSMenuItem) { if let t = snap(s) { manager.moveQueue(id: t.id, offset: manager.torrents.count) } }
    @objc private func ctxRecheck(_ s: NSMenuItem) { if let t = snap(s) { manager.recheck(t.id) } }
    @objc private func ctxReannounce(_ s: NSMenuItem) { if let t = snap(s) { manager.reannounce(t.id) } }
    @objc private func ctxExtract(_ s: NSMenuItem) { if let t = snap(s) { manager.extractArchivesNow(for: t) } }
    @objc private func ctxDebrid(_ s: NSMenuItem) { if let t = snap(s) { manager.checkCloudDebrid(infoHashHex: t.id.hexString); manager.showEcosystemSheet = true } }
    @objc private func ctxReveal(_ s: NSMenuItem) { if let t = snap(s) { manager.revealInFinder(t) } }
    @objc private func ctxMagnet(_ s: NSMenuItem) { if let t = snap(s) { manager.copyMagnet(t) } }
    @objc private func ctxRemove(_ s: NSMenuItem) { if let t = snap(s) { onRequestDelete?(t) } }
}

@MainActor
private final class AKTableCellView: NSTableCellView {
    private var normalColor: NSColor = .labelColor

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { textField?.textColor = (backgroundStyle == .emphasized) ? .alternateSelectedControlTextColor : normalColor }
    }

    func configure(text: String, color: NSColor) {
        normalColor = color
        textField?.stringValue = text
        textField?.textColor = (backgroundStyle == .emphasized) ? .alternateSelectedControlTextColor : color
    }
}

@MainActor
private final class AKCardRow: NSTableCellView {
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let name = NSTextField(labelWithString: "")
    private let privatePill = AppKitBadgePill(text: "Private")
    private let seqPill = AppKitBadgePill(text: "Seq")
    private let categoryPill = AppKitBadgePill(text: "", weight: .medium)
    private let bar = AppKitProgressBar(height: 5)
    private let status = NSTextField(labelWithString: "")
    private let downLabel = NSTextField(labelWithString: "")
    private let upLabel = NSTextField(labelWithString: "")
    private let peersLabel = NSTextField(labelWithString: "")
    private let etaLabel = NSTextField(labelWithString: "")
    private var lastSymbolName: String?
    private var lastSnapshot: TorrentSnapshot?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        spinner.style = .spinning; spinner.controlSize = .mini
        name.font = .systemFont(ofSize: 13, weight: .medium); name.lineBreakMode = .byTruncatingMiddle
        name.usesSingleLineMode = true; name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        status.font = .systemFont(ofSize: 11); status.lineBreakMode = .byTruncatingTail
        status.usesSingleLineMode = true; status.maximumNumberOfLines = 1
        status.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        downLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        upLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        peersLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        etaLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular); etaLabel.alignment = .right
        etaLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

        let badgeStack = NSStackView(views: [privatePill, seqPill, categoryPill]); badgeStack.orientation = .horizontal; badgeStack.spacing = 4
        let rightStats = NSStackView(views: [downLabel, upLabel, peersLabel, etaLabel]); rightStats.orientation = .horizontal; rightStats.spacing = 6
        let topSpacer = NSView(); topSpacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let botSpacer = NSView(); botSpacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let topRow = NSStackView(views: [icon, name, topSpacer, badgeStack]); topRow.orientation = .horizontal; topRow.spacing = 6
        let botRow = NSStackView(views: [status, botSpacer, rightStats]); botRow.orientation = .horizontal; botRow.spacing = 6
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true; icon.heightAnchor.constraint(equalToConstant: 16).isActive = true

        let v = NSStackView(views: [topRow, bar, botRow]); v.orientation = .vertical; v.spacing = 6; v.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v); addSubview(spinner)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            v.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
            topRow.widthAnchor.constraint(equalTo: v.widthAnchor),
            bar.widthAnchor.constraint(equalTo: v.widthAnchor),
            botRow.widthAnchor.constraint(equalTo: v.widthAnchor),
            spinner.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: icon.centerYAnchor)
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if let lastSnapshot { applyColors(for: lastSnapshot) }
        }
    }

    func configure(_ t: TorrentSnapshot) {
        lastSnapshot = t
        name.stringValue = t.name
        bar.progress = t.progress

        if t.state == .checking || t.state == .fetchingMetadata {
            icon.alphaValue = 0
            if spinner.isHidden { spinner.isHidden = false; spinner.startAnimation(nil) }
            lastSymbolName = nil
        } else {
            if !spinner.isHidden { spinner.stopAnimation(nil); spinner.isHidden = true }
            icon.alphaValue = 1
            let sym: String = switch t.state {
            case .downloading: "arrow.down.circle.fill"
            case .seeding: "arrow.up.circle.fill"
            case .completed: "checkmark.circle.fill"
            case .paused: "pause.circle.fill"
            case .error: "exclamationmark.triangle.fill"
            case .checking, .fetchingMetadata: "clock"
            }
            if lastSymbolName != sym {
                lastSymbolName = sym
                icon.image = AppKitPlatform.safeImage(sym, description: t.state.displayName)
            }
        }

        if t.state == .error, let err = t.errorMessage {
            status.stringValue = err
        } else if t.state == .fetchingMetadata {
            status.stringValue = "Fetching metadata from peers…"
        } else if t.totalLength == 0 {
            status.stringValue = t.state.displayName
        } else {
            status.stringValue = "\(AppKitFormat.bytes(t.verifiedBytes)) of \(AppKitFormat.bytes(t.wantedLength)) (\(AppKitFormat.percent(t.progress))) • Ratio \(AppKitFormat.ratio(t.shareRatio))"
        }

        downLabel.stringValue = "↓ \(AppKitFormat.compactSpeed(t.downloadRate))"
        upLabel.stringValue = "↑ \(AppKitFormat.compactSpeed(t.uploadRate))"
        peersLabel.stringValue = "\(t.connectedSeeds)/\(t.connectedPeers)"
        peersLabel.toolTip = "Connected seeds / total connected peers"
        etaLabel.stringValue = AppKitFormat.eta(t.etaSeconds)
        applyColors(for: t)
    }

    private func applyColors(for t: TorrentSnapshot) {
        let p = AppKitTheme.effectivePalette
        let emphasized = (backgroundStyle == .emphasized)
        let primary = emphasized ? NSColor.alternateSelectedControlTextColor : AppKitTheme.color(p.primaryText)
        let secondary = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : AppKitTheme.color(p.secondaryText)
        let dlColor = emphasized ? primary : AppKitTheme.color(p.download)
        let ulColor = emphasized ? primary : AppKitTheme.color(p.upload)
        let warnColor = emphasized ? primary : AppKitTheme.color(p.warning)
        let errColor = emphasized ? primary : AppKitTheme.color(p.error)
        let accentColor = emphasized ? primary : AppKitTheme.color(p.accent)

        let tint: NSColor = switch t.state {
        case .downloading: dlColor
        case .seeding, .completed: ulColor
        case .paused: secondary
        case .checking, .fetchingMetadata: warnColor
        case .error: errColor
        }
        name.textColor = primary
        bar.tintColor = tint
        icon.contentTintColor = tint
        privatePill.configure(text: t.isPrivate ? "Private" : "", color: warnColor, textColor: warnColor)
        seqPill.configure(text: t.strategy == .sequential ? "Seq" : "", color: accentColor, textColor: accentColor)
        categoryPill.configure(text: t.category, color: secondary, textColor: secondary)
        status.textColor = (t.state == .error && t.errorMessage != nil) ? errColor : secondary
        downLabel.textColor = t.downloadRate > 0 ? dlColor : secondary
        upLabel.textColor = t.uploadRate > 0 ? ulColor : secondary
        peersLabel.textColor = secondary
        etaLabel.textColor = secondary
    }
}

@MainActor
private final class AKRemoteRow: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let pct = NSTextField(labelWithString: "")
    private let bar = AppKitProgressBar(height: 4)
    private let meta = NSTextField(labelWithString: "")
    private let speeds = NSTextField(labelWithString: "")
    private var lastEntry: RemoteDaemonClient.RemoteEntry?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = .systemFont(ofSize: 12, weight: .medium); title.lineBreakMode = .byTruncatingMiddle
        title.usesSingleLineMode = true; title.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        pct.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        meta.font = .systemFont(ofSize: 10); meta.usesSingleLineMode = true
        speeds.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let top = NSStackView(views: [title, NSView(), pct])
        let bot = NSStackView(views: [meta, NSView(), speeds])
        let v = NSStackView(views: [top, bar, bot]); v.orientation = .vertical; v.spacing = 4; v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor, constant: 6), v.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            v.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            top.widthAnchor.constraint(equalTo: v.widthAnchor), bar.widthAnchor.constraint(equalTo: v.widthAnchor), bot.widthAnchor.constraint(equalTo: v.widthAnchor)
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            if let lastEntry { applyColors(for: lastEntry) }
        }
    }

    func configure(_ e: RemoteDaemonClient.RemoteEntry) {
        lastEntry = e
        title.stringValue = e.name
        pct.stringValue = AppKitFormat.percent(e.progress)
        bar.progress = e.progress
        meta.stringValue = "\(e.state.capitalized) • \(e.peers)p"
        speeds.stringValue = "↓\(AppKitFormat.compactSpeed(e.downloadRate))  ↑\(AppKitFormat.compactSpeed(e.uploadRate))"
        applyColors(for: e)
    }

    private func applyColors(for e: RemoteDaemonClient.RemoteEntry) {
        let p = AppKitTheme.effectivePalette
        let emphasized = (backgroundStyle == .emphasized)
        let primary = emphasized ? NSColor.alternateSelectedControlTextColor : AppKitTheme.color(p.primaryText)
        let secondary = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : AppKitTheme.color(p.secondaryText)
        title.textColor = primary
        pct.textColor = secondary
        meta.textColor = secondary
        speeds.textColor = secondary
        bar.tintColor = emphasized ? primary : (e.state == "error" ? AppKitTheme.color(p.error) : (e.state == "seeding" ? AppKitTheme.color(p.upload) : AppKitTheme.color(p.download)))
    }
}
