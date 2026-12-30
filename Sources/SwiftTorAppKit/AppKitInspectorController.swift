import AppKit
import QuickLookUI
import TorrentCore
import TorrentEngine

/// Refined pure AppKit 5-tab Torrent Inspector (`Overview`, `Files`, `Peers`, `Trackers`, `Pieces`)
/// with real file-tree checkboxes/progress/priority popups, colored piece-heatmap swatches,
/// smooth Catmull-Rom sparkline with peak axis, and full Remote Thin-Client detail parity.
@MainActor
final class AppKitInspectorController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate, @preconcurrency QLPreviewPanelDataSource {
    private let manager: TorrentManager
    private let backdrop = AppKitGlassBackdropView(target: .inspector)
    private let tabSegment = NSSegmentedControl(labels: ["Overview", "Files", "Peers", "Trackers", "Pieces"], trackingMode: .selectOne, target: nil, action: nil)
    private let contentContainer = NSView()
    private let emptyStack = NSStackView()
    private let emptyIcon = NSImageView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "Select a Torrent")
    private let emptyDesc = NSTextField(wrappingLabelWithString: "Drop a .torrent file or paste a magnet link to begin.")

    // Overview
    private let overviewScroll = NSScrollView()
    private let speedCard = AppKitCardView()
    private let speedTitleLabel = NSTextField(labelWithString: "Transfer Speed")
    private let speedDownLabel = NSTextField(labelWithString: "↓ 0 KB/s")
    private let speedUpLabel = NSTextField(labelWithString: "↑ 0 KB/s")
    private let overviewSparkline = SpeedSparklineView(showPeakAxis: true)
    private let metaCard = AppKitCardView()
    private var metaKeyLabels: [NSTextField] = []
    private var metaValueLabels: [String: NSTextField] = [:]
    private let commentLabel = NSTextField(wrappingLabelWithString: "")
    private let summaryCard = AppKitCardView()
    private let sparkIcon = NSImageView()
    private let sumTitleLabel = NSTextField(labelWithString: SmartIntelligence.isFoundationModelsAvailable ? "Apple Intelligence Summary" : "Content Summary")
    private let summaryText = NSTextField(wrappingLabelWithString: "")
    private let actionsCard = AppKitCardView()
    private let strategySegment = NSSegmentedControl(labels: ["Rarest First", "Sequential"], trackingMode: .selectOne, target: nil, action: nil)

    // Files
    private let filesPane = NSView()
    private let fileSearch = NSSearchField()
    private let regexToggle = NSButton(title: ".*", target: nil, action: nil)
    private let fileOutline = NSOutlineView()
    private var fileRoots: [FileTreeNode] = []
    private var fileNodeBoxes: [String: NodeBox] = [:]
    private var selectedFileIdx: Int?
    private var quickLookURL: URL?

    // Peers
    private let peersPane = NSView()
    private let peersTable = NSTableView()
    private var currentPeers: [PeerSnapshot] = []
    private var lastPeersSig = 0

    // Trackers
    private let trackersPane = NSView()
    private let trackersCount = NSTextField(labelWithString: "0 tracker(s)")
    private let trackersTable = NSTableView()
    private var currentTrackers: [TrackerSnapshot] = []
    private var lastTrackersSig = 0

    // Pieces
    private let piecesPane = NSView()
    private let completeSwatch = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.upload))
    private let inProgSwatch = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.warning))
    private let missingSwatch = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.progressTrack))
    private let skippedSwatch = AppKitColorSwatch(color: AppKitTheme.color(AppKitTheme.effectivePalette.progressTrack).withAlphaComponent(0.45))
    private let completeLegend = NSTextField(labelWithString: "Complete (0)")
    private let inProgLegend = NSTextField(labelWithString: "In Progress (0)")
    private let missingLegend = NSTextField(labelWithString: "Missing (0)")
    private let skippedLegend = NSTextField(labelWithString: "Skipped (0)")
    private let piecesPct = NSTextField(labelWithString: "0%")
    private let heatmapCard = AppKitCardView()
    private let heatmap = PieceHeatmapView()
    private var lastPieceStates: [PieceCellState] = []

    // Remote detail
    private let remoteScroll = NSScrollView()
    private let remoteStack = NSStackView()
    private let remoteHeaderCard = AppKitCardView()
    private let remoteTitle = NSTextField(wrappingLabelWithString: "")
    private let remotePrivatePill = AppKitBadgePill(text: "Private")
    private let remoteBar = AppKitProgressBar(height: 5)
    private let remoteMeta = NSTextField(labelWithString: "")
    private let remoteDetailsLabel = NSTextField(wrappingLabelWithString: "")
    private let remoteControlsCard = AppKitCardView()
    private let remotePauseResumeBtn = NSButton()
    private let remoteOvCard = AppKitCardView()
    private let remoteOvTitle = NSTextField(labelWithString: "Category, Tags & Limits")
    private var remoteOvLabels: [NSTextField] = []
    private let remoteCatField = NSTextField()
    private let remoteTagsField = NSTextField()
    private let remoteDLField = NSTextField()
    private let remoteULField = NSTextField()
    private let remoteFilesCard = AppKitCardView()
    private let remoteFilesStack = NSStackView()
    private let remotePeersCard = AppKitCardView()
    private let remotePeersStack = NSStackView()
    private let remoteTrackersCard = AppKitCardView()
    private let remoteTrackersStack = NSStackView()
    private var lastRemoteDetailID: String?
    private var lastRemoteFilesSig = 0
    private var lastRemotePeersSig = 0
    private var lastRemoteTrackersSig = 0

    private var currentTorrent: TorrentSnapshot?
    private var lastThemeSig = 0
    private var lastFileStructSig = 0
    private var lastFileDataSig = 0

    init(manager: TorrentManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(); root.wantsLayer = true
        backdrop.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(backdrop)

        tabSegment.selectedSegment = 0; tabSegment.target = self; tabSegment.action = #selector(tabChanged)
        tabSegment.controlSize = .small
        tabSegment.segmentDistribution = .fillProportionally
        tabSegment.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        tabSegment.translatesAutoresizingMaskIntoConstraints = false
        let div = NSBox(); div.boxType = .separator; div.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.translatesAutoresizingMaskIntoConstraints = false

        emptyStack.orientation = .vertical; emptyStack.alignment = .centerX; emptyStack.spacing = 6; emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyIcon.image = AppKitPlatform.safeImage("arrow.down.circle")
        emptyIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 32, weight: .regular)
        emptyLabel.font = .systemFont(ofSize: 15, weight: .semibold); emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping; emptyLabel.maximumNumberOfLines = 0
        emptyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyDesc.font = .systemFont(ofSize: 12); emptyDesc.alignment = .center
        emptyDesc.lineBreakMode = .byWordWrapping; emptyDesc.maximumNumberOfLines = 0
        emptyDesc.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyStack.addArrangedSubview(emptyIcon); emptyStack.addArrangedSubview(emptyLabel); emptyStack.addArrangedSubview(emptyDesc)

        buildOverview(); buildFiles(); buildPeers(); buildTrackers(); buildPieces(); buildRemoteDetail()

        for v in [overviewScroll, filesPane, peersPane, trackersPane, piecesPane, remoteScroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            contentContainer.addSubview(v)
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: contentContainer.topAnchor), v.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor), v.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor)
            ])
        }

        root.addSubview(tabSegment); root.addSubview(div); root.addSubview(contentContainer); root.addSubview(emptyStack)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: root.topAnchor), backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor), backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            tabSegment.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            tabSegment.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabSegment.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 10),
            tabSegment.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),

            div.topAnchor.constraint(equalTo: tabSegment.bottomAnchor, constant: 8),
            div.leadingAnchor.constraint(equalTo: root.leadingAnchor), div.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            contentContainer.topAnchor.constraint(equalTo: div.bottomAnchor),
            contentContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            emptyStack.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            emptyStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            emptyStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            emptyLabel.widthAnchor.constraint(equalTo: emptyStack.widthAnchor),
            emptyDesc.widthAnchor.constraint(equalTo: emptyStack.widthAnchor)
        ])
        self.view = root
        sync()
    }

    private func buildOverview() {
        let doc = NSStackView(); doc.orientation = .vertical; doc.alignment = .leading; doc.spacing = 12
        doc.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12); doc.translatesAutoresizingMaskIntoConstraints = false

        let sStack = NSStackView(); sStack.orientation = .vertical; sStack.spacing = 8; sStack.translatesAutoresizingMaskIntoConstraints = false
        speedTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        speedTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        speedDownLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        speedUpLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let sHdr = NSStackView(views: [speedTitleLabel, NSView(), speedDownLabel, speedUpLabel]); sHdr.spacing = 10
        sHdr.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        overviewSparkline.translatesAutoresizingMaskIntoConstraints = false; overviewSparkline.heightAnchor.constraint(equalToConstant: 126).isActive = true
        sStack.addArrangedSubview(sHdr); sStack.addArrangedSubview(overviewSparkline)
        sHdr.widthAnchor.constraint(equalTo: sStack.widthAnchor).isActive = true; overviewSparkline.widthAnchor.constraint(equalTo: sStack.widthAnchor).isActive = true
        pin(sStack, inside: speedCard.contentView)

        let mStack = NSStackView(); mStack.orientation = .vertical; mStack.alignment = .leading; mStack.spacing = 5; mStack.translatesAutoresizingMaskIntoConstraints = false
        for key in ["Status", "Info Hash", "Save Path", "Total Size", "Downloaded", "Uploaded", "Share Ratio", "Pieces", "Peers", "Availability", "Privacy"] {
            let k = NSTextField(labelWithString: key); k.font = .systemFont(ofSize: 11); k.alignment = .right
            k.widthAnchor.constraint(equalToConstant: 82).isActive = true
            metaKeyLabels.append(k)
            let v = NSTextField(labelWithString: "—")
            v.font = key == "Info Hash" ? .monospacedSystemFont(ofSize: 10.5, weight: .regular) : .systemFont(ofSize: 11)
            v.isSelectable = true; v.lineBreakMode = .byTruncatingMiddle
            v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            metaValueLabels[key] = v
            let row = NSStackView(views: [k, v]); row.spacing = 12
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            mStack.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: mStack.widthAnchor).isActive = true
        }
        commentLabel.font = .systemFont(ofSize: 11); commentLabel.isSelectable = true
        mStack.addArrangedSubview(commentLabel)
        pin(mStack, inside: metaCard.contentView)

        let sumStack = NSStackView(); sumStack.orientation = .vertical; sumStack.alignment = .leading; sumStack.spacing = 6; sumStack.translatesAutoresizingMaskIntoConstraints = false
        sparkIcon.image = AppKitPlatform.safeImage("sparkles")
        sumTitleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        sumTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sumHdr = NSStackView(views: [sparkIcon, sumTitleLabel, NSView(), smallBtn("Summarize", #selector(summarizeTapped))]); sumHdr.spacing = 6
        sumHdr.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryText.font = .systemFont(ofSize: 11)
        summaryText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sumStack.addArrangedSubview(sumHdr); sumStack.addArrangedSubview(summaryText)
        sumHdr.widthAnchor.constraint(equalTo: sumStack.widthAnchor).isActive = true
        pin(sumStack, inside: summaryCard.contentView)

        let aStack = NSStackView(); aStack.orientation = .vertical; aStack.alignment = .leading; aStack.spacing = 6; aStack.translatesAutoresizingMaskIntoConstraints = false
        strategySegment.target = self; strategySegment.action = #selector(strategyChanged)
        strategySegment.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let btnRow1 = NSStackView(views: [smallBtn("Reveal in Finder", #selector(revealTapped)), smallBtn("Copy Magnet", #selector(copyMagnetTapped))]); btnRow1.spacing = 6
        let btnRow2 = NSStackView(views: [smallBtn("Options…", #selector(optionsTapped)), smallBtn("Extract", #selector(extractTapped))]); btnRow2.spacing = 6
        for r in [btnRow1, btnRow2] { r.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        aStack.addArrangedSubview(strategySegment); aStack.addArrangedSubview(btnRow1); aStack.addArrangedSubview(btnRow2)
        pin(aStack, inside: actionsCard.contentView)

        for card in [speedCard, metaCard, summaryCard, actionsCard] {
            doc.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -24).isActive = true
        }
        let clip = FlippedClipView(); clip.documentView = doc; clip.drawsBackground = false
        overviewScroll.contentView = clip; overviewScroll.hasVerticalScroller = true; overviewScroll.autohidesScrollers = true; overviewScroll.drawsBackground = false
        doc.widthAnchor.constraint(equalTo: clip.widthAnchor).isActive = true
    }

    private func buildFiles() {
        fileSearch.placeholderString = "Filter files…"; fileSearch.controlSize = .small; fileSearch.delegate = self
        fileSearch.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        regexToggle.setButtonType(.toggle); regexToggle.bezelStyle = .rounded; regexToggle.controlSize = .small
        regexToggle.target = self; regexToggle.action = #selector(fileFilterChanged)
        let searchRow = NSStackView(views: [fileSearch, regexToggle]); searchRow.spacing = 6
        let actionRow1 = NSStackView(views: [smallBtn("Play", #selector(playFile)), smallBtn("IINA", #selector(openIINA)), NSView()]); actionRow1.spacing = 6
        let actionRow2 = NSStackView(views: [smallBtn("VLC", #selector(openVLC)), smallBtn("Quick Look", #selector(quickLookFile)), NSView()]); actionRow2.spacing = 6
        let bar = NSStackView(views: [searchRow, actionRow1, actionRow2])
        bar.orientation = .vertical; bar.alignment = .leading; bar.spacing = 5
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10); bar.translatesAutoresizingMaskIntoConstraints = false
        searchRow.widthAnchor.constraint(equalTo: bar.widthAnchor, constant: -20).isActive = true
        actionRow1.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        actionRow2.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("FileTreeCol")); c.resizingMask = .autoresizingMask
        fileOutline.addTableColumn(c); fileOutline.outlineTableColumn = c; fileOutline.headerView = nil; fileOutline.rowHeight = 26
        fileOutline.backgroundColor = .clear
        fileOutline.dataSource = self; fileOutline.delegate = self
        let fm = NSMenu(); fm.delegate = self; fileOutline.menu = fm
        let sc = NSScrollView(); sc.documentView = fileOutline; sc.hasVerticalScroller = true; sc.autohidesScrollers = true
        sc.drawsBackground = false; sc.contentView.drawsBackground = false
        sc.translatesAutoresizingMaskIntoConstraints = false
        let div = NSBox(); div.boxType = .separator; div.translatesAutoresizingMaskIntoConstraints = false
        filesPane.addSubview(bar); filesPane.addSubview(div); filesPane.addSubview(sc)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: filesPane.topAnchor), bar.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor), bar.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor),
            div.topAnchor.constraint(equalTo: bar.bottomAnchor), div.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor), div.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor),
            sc.topAnchor.constraint(equalTo: div.bottomAnchor), sc.leadingAnchor.constraint(equalTo: filesPane.leadingAnchor), sc.trailingAnchor.constraint(equalTo: filesPane.trailingAnchor), sc.bottomAnchor.constraint(equalTo: filesPane.bottomAnchor)
        ])
    }

    private func buildPeers() {
        for (id, title, w) in [("Addr", "Address", 155.0), ("Client", "Client", 110.0), ("Prog", "Progress", 60.0), ("Down", "↓ Rate", 78.0), ("Up", "↑ Rate", 78.0), ("OH", "Overhead", 64.0), ("RTT", "RTT", 48.0), ("Flags", "Flags", 52.0), ("Src", "Source", 68.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = title; c.width = w; peersTable.addTableColumn(c)
        }
        peersTable.dataSource = self; peersTable.delegate = self; peersTable.rowHeight = 22
        peersTable.backgroundColor = .clear
        let sc = NSScrollView(); sc.documentView = peersTable; sc.hasVerticalScroller = true; sc.hasHorizontalScroller = true
        sc.drawsBackground = false; sc.contentView.drawsBackground = false
        sc.translatesAutoresizingMaskIntoConstraints = false; peersPane.addSubview(sc)
        NSLayoutConstraint.activate([sc.topAnchor.constraint(equalTo: peersPane.topAnchor), sc.leadingAnchor.constraint(equalTo: peersPane.leadingAnchor), sc.trailingAnchor.constraint(equalTo: peersPane.trailingAnchor), sc.bottomAnchor.constraint(equalTo: peersPane.bottomAnchor)])
    }

    private func buildTrackers() {
        trackersCount.font = .systemFont(ofSize: 11)
        trackersCount.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [trackersCount, NSView(), smallBtn("Re-announce All", #selector(reannounceAll))])
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10); bar.translatesAutoresizingMaskIntoConstraints = false
        bar.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (id, title, w) in [("Tier", "Tier", 38.0), ("URL", "URL", 200.0), ("Status", "Status", 120.0), ("Next", "Reannounce", 74.0), ("Seeds", "Seeds", 50.0), ("Peers", "Peers", 50.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = title; c.width = w; trackersTable.addTableColumn(c)
        }
        trackersTable.dataSource = self; trackersTable.delegate = self; trackersTable.rowHeight = 22
        trackersTable.backgroundColor = .clear
        let sc = NSScrollView(); sc.documentView = trackersTable; sc.hasVerticalScroller = true; sc.hasHorizontalScroller = true
        sc.drawsBackground = false; sc.contentView.drawsBackground = false
        sc.translatesAutoresizingMaskIntoConstraints = false
        let div = NSBox(); div.boxType = .separator; div.translatesAutoresizingMaskIntoConstraints = false
        trackersPane.addSubview(bar); trackersPane.addSubview(div); trackersPane.addSubview(sc)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: trackersPane.topAnchor), bar.leadingAnchor.constraint(equalTo: trackersPane.leadingAnchor), bar.trailingAnchor.constraint(equalTo: trackersPane.trailingAnchor),
            div.topAnchor.constraint(equalTo: bar.bottomAnchor), div.leadingAnchor.constraint(equalTo: trackersPane.leadingAnchor), div.trailingAnchor.constraint(equalTo: trackersPane.trailingAnchor),
            sc.topAnchor.constraint(equalTo: div.bottomAnchor), sc.leadingAnchor.constraint(equalTo: trackersPane.leadingAnchor), sc.trailingAnchor.constraint(equalTo: trackersPane.trailingAnchor), sc.bottomAnchor.constraint(equalTo: trackersPane.bottomAnchor)
        ])
    }

    private func buildPieces() {
        func swatch(_ sw: AppKitColorSwatch, _ label: NSTextField) -> NSStackView {
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let s = NSStackView(views: [sw, label]); s.spacing = 4
            s.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return s
        }
        piecesPct.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let row1 = NSStackView(views: [swatch(completeSwatch, completeLegend), swatch(inProgSwatch, inProgLegend), NSView(), piecesPct]); row1.spacing = 10
        let row2 = NSStackView(views: [swatch(missingSwatch, missingLegend), swatch(skippedSwatch, skippedLegend), NSView()]); row2.spacing = 10
        let hdr = NSStackView(views: [row1, row2]); hdr.orientation = .vertical; hdr.alignment = .leading; hdr.spacing = 4
        hdr.translatesAutoresizingMaskIntoConstraints = false
        hdr.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row1.widthAnchor.constraint(equalTo: hdr.widthAnchor).isActive = true
        row2.widthAnchor.constraint(equalTo: hdr.widthAnchor).isActive = true
        heatmap.translatesAutoresizingMaskIntoConstraints = false; pin(heatmap, inside: heatmapCard.contentView)
        heatmapCard.translatesAutoresizingMaskIntoConstraints = false
        piecesPane.addSubview(hdr); piecesPane.addSubview(heatmapCard)
        NSLayoutConstraint.activate([
            hdr.topAnchor.constraint(equalTo: piecesPane.topAnchor, constant: 12), hdr.leadingAnchor.constraint(equalTo: piecesPane.leadingAnchor, constant: 12), hdr.trailingAnchor.constraint(equalTo: piecesPane.trailingAnchor, constant: -12),
            heatmapCard.topAnchor.constraint(equalTo: hdr.bottomAnchor, constant: 10), heatmapCard.leadingAnchor.constraint(equalTo: piecesPane.leadingAnchor, constant: 12), heatmapCard.trailingAnchor.constraint(equalTo: piecesPane.trailingAnchor, constant: -12), heatmapCard.bottomAnchor.constraint(equalTo: piecesPane.bottomAnchor, constant: -12)
        ])
    }

    private func buildRemoteDetail() {
        remoteStack.orientation = .vertical; remoteStack.alignment = .leading; remoteStack.spacing = 12
        remoteStack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14); remoteStack.translatesAutoresizingMaskIntoConstraints = false

        let hStack = NSStackView(); hStack.orientation = .vertical; hStack.alignment = .leading; hStack.spacing = 6; hStack.translatesAutoresizingMaskIntoConstraints = false
        remoteTitle.font = .systemFont(ofSize: 14, weight: .semibold); remoteTitle.isSelectable = true
        let titleRow = NSStackView(views: [remoteTitle, NSView(), remotePrivatePill]); titleRow.spacing = 8
        remoteMeta.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        remoteDetailsLabel.font = .systemFont(ofSize: 11); remoteDetailsLabel.isSelectable = true
        hStack.addArrangedSubview(titleRow); hStack.addArrangedSubview(remoteBar); hStack.addArrangedSubview(remoteMeta); hStack.addArrangedSubview(remoteDetailsLabel)
        titleRow.widthAnchor.constraint(equalTo: hStack.widthAnchor).isActive = true; remoteBar.widthAnchor.constraint(equalTo: hStack.widthAnchor).isActive = true
        pin(hStack, inside: remoteHeaderCard.contentView)

        remotePauseResumeBtn.bezelStyle = .rounded; remotePauseResumeBtn.controlSize = .small; remotePauseResumeBtn.target = self; remotePauseResumeBtn.action = #selector(remoteTogglePause)
        let ctrlRow1 = NSStackView(views: [remotePauseResumeBtn, smallBtn("Recheck", #selector(remoteRecheck)), NSView()]); ctrlRow1.spacing = 6
        let ctrlRow2 = NSStackView(views: [smallBtn("Remove", #selector(remoteRemove)), smallBtn("Delete Files…", #selector(remoteDeleteFiles)), NSView()]); ctrlRow2.spacing = 6
        let ctrlV = NSStackView(views: [ctrlRow1, ctrlRow2]); ctrlV.orientation = .vertical; ctrlV.alignment = .leading; ctrlV.spacing = 6; ctrlV.translatesAutoresizingMaskIntoConstraints = false
        ctrlV.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pin(ctrlV, inside: remoteControlsCard.contentView)

        remoteCatField.placeholderString = "General"; remoteTagsField.placeholderString = "linux, media"
        remoteDLField.placeholderString = "0"; remoteULField.placeholderString = "0"
        remoteCatField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remoteTagsField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        remoteDLField.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true; remoteULField.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        let ovTitle = remoteOvTitle; ovTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        func ovLbl(_ txt: String) -> NSTextField { let l = NSTextField(labelWithString: txt); remoteOvLabels.append(l); return l }
        let r1 = NSStackView(views: [ovLbl("Category"), remoteCatField]); r1.spacing = 8
        let r1b = NSStackView(views: [ovLbl("Tags"), remoteTagsField]); r1b.spacing = 8
        let r2 = NSStackView(views: [ovLbl("↓"), remoteDLField, ovLbl("↑"), remoteULField, smallBtn("Apply", #selector(remoteApplyOverrides))]); r2.spacing = 6
        let ovV = NSStackView(views: [ovTitle, r1, r1b, r2]); ovV.orientation = .vertical; ovV.alignment = .leading; ovV.spacing = 6; ovV.translatesAutoresizingMaskIntoConstraints = false
        ovV.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        r1.widthAnchor.constraint(equalTo: ovV.widthAnchor).isActive = true; r1b.widthAnchor.constraint(equalTo: ovV.widthAnchor).isActive = true; r2.widthAnchor.constraint(equalTo: ovV.widthAnchor).isActive = true
        pin(ovV, inside: remoteOvCard.contentView)

        for (st, card) in [(remoteFilesStack, remoteFilesCard), (remotePeersStack, remotePeersCard), (remoteTrackersStack, remoteTrackersCard)] {
            st.orientation = .vertical; st.alignment = .leading; st.spacing = 6; st.translatesAutoresizingMaskIntoConstraints = false
            pin(st, inside: card.contentView)
        }

        for card in [remoteHeaderCard, remoteControlsCard, remoteOvCard, remoteFilesCard, remotePeersCard, remoteTrackersCard] {
            remoteStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: remoteStack.widthAnchor, constant: -28).isActive = true
        }
        let clip = FlippedClipView(); clip.documentView = remoteStack; clip.drawsBackground = false
        remoteScroll.contentView = clip; remoteScroll.hasVerticalScroller = true; remoteScroll.drawsBackground = false
        remoteStack.widthAnchor.constraint(equalTo: clip.widthAnchor).isActive = true
    }

    func sync() {
        let th = manager.settings.theme
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let accent = AppKitTheme.color(p.accent)
        let dlColor = AppKitTheme.color(p.download)
        let ulColor = AppKitTheme.color(p.upload)
        let warnColor = AppKitTheme.color(p.warning)
        let trackColor = AppKitTheme.color(p.progressTrack)

        let themeSig = AppKitTheme.renderSignature
        let themeChanged = (themeSig != lastThemeSig)
        lastThemeSig = themeSig

        if themeChanged {
            backdrop.applyTheme(th)
            for c in [speedCard, metaCard, summaryCard, actionsCard, heatmapCard, remoteHeaderCard, remoteControlsCard, remoteOvCard, remoteFilesCard, remotePeersCard, remoteTrackersCard] { c.applyTheme(th) }
            emptyIcon.contentTintColor = secondary
            emptyLabel.textColor = primary
            emptyDesc.textColor = secondary
            speedTitleLabel.textColor = primary
            speedDownLabel.textColor = dlColor
            speedUpLabel.textColor = ulColor
            for k in metaKeyLabels { k.textColor = secondary }
            for v in metaValueLabels.values { v.textColor = primary }
            commentLabel.textColor = secondary
            sparkIcon.contentTintColor = accent
            sumTitleLabel.textColor = primary
            summaryText.textColor = secondary
            trackersCount.textColor = secondary
            completeSwatch.setColor(ulColor)
            inProgSwatch.setColor(warnColor)
            missingSwatch.setColor(trackColor)
            skippedSwatch.setColor(trackColor.withAlphaComponent(0.45))
            for l in [completeLegend, inProgLegend, missingLegend, skippedLegend, piecesPct] { l.textColor = secondary }
            remoteTitle.textColor = primary
            remoteMeta.textColor = secondary
            remoteDetailsLabel.textColor = secondary
            remoteOvTitle.textColor = primary
            for l in remoteOvLabels { l.textColor = secondary }
        }

        if manager.remoteModeEnabled {
            tabSegment.isHidden = true; overviewScroll.isHidden = true; filesPane.isHidden = true; peersPane.isHidden = true; trackersPane.isHidden = true; piecesPane.isHidden = true
            if let d = manager.remoteSelectedDetail {
                emptyStack.isHidden = true; remoteScroll.isHidden = false; syncRemoteDetail(d, themeChanged: themeChanged, themeSig: themeSig)
            } else {
                remoteScroll.isHidden = true; emptyStack.isHidden = false
                emptyLabel.stringValue = manager.remoteSelectedID != nil ? "Loading Remote Torrent…" : "Select a Remote Torrent"
                emptyDesc.stringValue = "Choose a transfer to inspect files, peers, trackers, and overrides."
            }
            return
        }

        remoteScroll.isHidden = true
        guard let t = manager.selectedTorrent else {
            currentTorrent = nil; selectedFileIdx = nil
            tabSegment.isHidden = true; contentContainer.isHidden = true; emptyStack.isHidden = false
            emptyLabel.stringValue = "Select a Torrent"; emptyDesc.stringValue = "Drop a .torrent file or paste a magnet link to begin."
            return
        }
        if currentTorrent?.id != t.id {
            selectedFileIdx = nil
            lastPieceStates = []
            lastPeersSig = 0
            lastTrackersSig = 0
        }
        currentTorrent = t
        tabSegment.isHidden = false; contentContainer.isHidden = false; emptyStack.isHidden = true
        let sel = tabSegment.selectedSegment
        overviewScroll.isHidden = (sel != 0); filesPane.isHidden = (sel != 1); peersPane.isHidden = (sel != 2); trackersPane.isHidden = (sel != 3); piecesPane.isHidden = (sel != 4)

        switch sel {
        case 0:
            speedDownLabel.stringValue = "↓ \(AppKitFormat.speed(t.downloadRate))"
            speedUpLabel.stringValue = "↑ \(AppKitFormat.speed(t.uploadRate))"
            overviewSparkline.update(samples: t.speedHistory)
            metaValueLabels["Status"]?.stringValue = t.state.displayName
            metaValueLabels["Info Hash"]?.stringValue = t.id.hexString
            metaValueLabels["Save Path"]?.stringValue = t.destinationURL.path
            metaValueLabels["Total Size"]?.stringValue = AppKitFormat.bytes(t.totalLength)
            metaValueLabels["Downloaded"]?.stringValue = AppKitFormat.bytes(t.totalDownloaded)
            metaValueLabels["Uploaded"]?.stringValue = AppKitFormat.bytes(t.totalUploaded)
            metaValueLabels["Share Ratio"]?.stringValue = AppKitFormat.ratio(t.shareRatio)
            metaValueLabels["Pieces"]?.stringValue = "\(t.completedPieces) / \(t.pieceCount) (\(AppKitFormat.bytes(Int64(t.pieceLength))))"
            metaValueLabels["Peers"]?.stringValue = "\(t.connectedPeers) connected (\(t.connectedSeeds) seeds, \(t.totalKnownPeers) known)"
            metaValueLabels["Availability"]?.stringValue = String(format: "%.2f", t.availability)
            metaValueLabels["Privacy"]?.stringValue = t.isPrivate ? "Private (DHT/PEX/LSD disabled)" : "Public"
            commentLabel.stringValue = t.comment ?? ""; commentLabel.isHidden = (t.comment?.isEmpty ?? true)
            summaryText.stringValue = manager.aiSummaryByTorrent[t.id] ?? "Click Summarize for a concise overview of the files inside this torrent."
            strategySegment.selectedSegment = (t.strategy == .rarestFirst ? 0 : 1)
        case 1:
            rebuildFileTreeIfNeeded(t, themeSig: themeSig)
        case 2:
            var ph = Hasher()
            ph.combine(t.id); ph.combine(t.peers.count)
            for pr in t.peers { ph.combine(pr.endpoint.description) }
            let psig = ph.finalize()
            currentPeers = t.peers
            if psig != lastPeersSig || themeChanged {
                lastPeersSig = psig
                peersTable.reloadData()
            } else {
                refreshTableVisible(peersTable)
            }
        case 3:
            var thh = Hasher()
            thh.combine(t.id); thh.combine(t.trackers.count)
            for tr in t.trackers { thh.combine(tr.url.absoluteString) }
            let tsig = thh.finalize()
            currentTrackers = t.trackers
            trackersCount.stringValue = "\(t.trackers.count) tracker(s)"
            if tsig != lastTrackersSig || themeChanged {
                lastTrackersSig = tsig
                trackersTable.reloadData()
            } else {
                refreshTableVisible(trackersTable)
            }
        case 4:
            if themeChanged || t.pieceStates != lastPieceStates {
                lastPieceStates = t.pieceStates
                var inProg = 0, missing = 0, skipped = 0
                for st in t.pieceStates {
                    switch st { case .inProgress: inProg += 1; case .missing: missing += 1; case .skipped: skipped += 1; case .complete: break }
                }
                completeLegend.stringValue = "Complete (\(t.completedPieces))"
                inProgLegend.stringValue = "In Progress (\(inProg))"
                missingLegend.stringValue = "Missing (\(missing))"
                skippedLegend.stringValue = "Skipped (\(skipped))"
            }
            piecesPct.stringValue = "\(AppKitFormat.percent(t.progress)) • \(t.pieceCount) total"
            heatmap.update(states: t.pieceStates)
        default: break
        }
    }

    private func refreshTableVisible(_ table: NSTableView) {
        guard let sc = table.enclosingScrollView else { return }
        let rows = table.rows(in: sc.documentVisibleRect)
        guard rows.length > 0 else { return }
        for r in rows.location..<(rows.location + rows.length) {
            for col in 0..<table.numberOfColumns {
                if let cell = table.view(atColumn: col, row: r, makeIfNecessary: false) as? AKSubTableCellView {
                    configureSubCell(cell, table: table, colID: table.tableColumns[col].identifier.rawValue, row: r)
                }
            }
        }
    }

    private func syncRemoteDetail(_ d: RemoteDaemonClient.RemoteTorrentDetail, themeChanged: Bool, themeSig: Int) {
        let p = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(p.primaryText)
        let secondary = AppKitTheme.color(p.secondaryText)
        let warn = AppKitTheme.color(p.warning)
        let err = AppKitTheme.color(p.error)
        let ul = AppKitTheme.color(p.upload)
        let dl = AppKitTheme.color(p.download)

        remoteTitle.stringValue = d.name
        remotePrivatePill.configure(text: d.isPrivate ? "Private" : "", color: warn, textColor: warn)
        remoteBar.progress = d.progress
        remoteBar.tintColor = d.state == "error" ? err : (d.state == "seeding" ? ul : dl)
        if themeChanged { remoteBar.refreshTheme() }
        remoteMeta.stringValue = "\(d.state.capitalized) • \(AppKitFormat.percent(d.progress))   ↓ \(AppKitFormat.compactSpeed(d.downloadRate))   ↑ \(AppKitFormat.compactSpeed(d.uploadRate))   \(d.peersCount)p (\(d.seedsCount)s)"
        remoteDetailsLabel.stringValue = "Size: \(AppKitFormat.bytes(d.verifiedBytes)) / \(AppKitFormat.bytes(d.totalLength))  •  Ratio: \(String(format: "%.2f", d.shareRatio))  •  Path: \(d.destinationPath)"
        remotePauseResumeBtn.title = (d.state == "paused" || d.state == "error") ? "Resume" : "Pause"
        if lastRemoteDetailID != d.id {
            lastRemoteDetailID = d.id
            remoteCatField.stringValue = d.category; remoteTagsField.stringValue = d.tags.joined(separator: ", ")
            remoteDLField.stringValue = "\(d.downloadLimitBytesPerSec / 1024)"; remoteULField.stringValue = "\(d.uploadLimitBytesPerSec / 1024)"
        }

        var fHasher = Hasher(); fHasher.combine(d.id); fHasher.combine(themeSig); fHasher.combine(d.files.count)
        for f in d.files { fHasher.combine(f.index); fHasher.combine(f.priority); fHasher.combine(f.length); fHasher.combine(Int((f.progress * 200).rounded())) }
        let fSig = fHasher.finalize()
        if fSig != lastRemoteFilesSig {
            lastRemoteFilesSig = fSig
            clearStack(remoteFilesStack); remoteFilesCard.isHidden = d.files.isEmpty
            if !d.files.isEmpty {
                let h = NSTextField(labelWithString: "Files (\(d.files.count))"); h.font = .systemFont(ofSize: 12, weight: .semibold); h.textColor = primary
                remoteFilesStack.addArrangedSubview(h)
                for f in d.files {
                    let name = NSTextField(labelWithString: f.relativePath.isEmpty ? f.name : f.relativePath)
                    name.font = .systemFont(ofSize: 11); name.textColor = primary; name.lineBreakMode = .byTruncatingMiddle
                    name.usesSingleLineMode = true; name.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
                    let bar = AppKitProgressBar(height: 4); bar.progress = f.progress; bar.tintColor = f.progress >= 1.0 ? ul : dl
                    let info = NSStackView(views: [name, bar]); info.orientation = .vertical; info.spacing = 2
                    info.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
                    let sz = NSTextField(labelWithString: AppKitFormat.bytes(f.length)); sz.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); sz.textColor = secondary; sz.widthAnchor.constraint(equalToConstant: 64).isActive = true
                    let pop = RemotePriorityPopup(torrentID: d.id, fileIndex: f.index, current: f.priority, manager: manager)
                    let row = NSStackView(views: [info, sz, pop]); row.spacing = 8
                    bar.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true
                    remoteFilesStack.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: remoteFilesStack.widthAnchor).isActive = true
                }
            }
        }

        var pHasher = Hasher(); pHasher.combine(d.id); pHasher.combine(themeSig); pHasher.combine(d.peers.count)
        for pr in d.peers.prefix(30) { pHasher.combine(pr.ip); pHasher.combine(pr.port); pHasher.combine(pr.downloadRate / 1024); pHasher.combine(pr.uploadRate / 1024); pHasher.combine(pr.rtt.map { Int($0.rounded()) } ?? -1) }
        let pSig = pHasher.finalize()
        if pSig != lastRemotePeersSig {
            lastRemotePeersSig = pSig
            clearStack(remotePeersStack); remotePeersCard.isHidden = d.peers.isEmpty
            if !d.peers.isEmpty {
                let h = NSTextField(labelWithString: "Peers (\(d.peers.count))"); h.font = .systemFont(ofSize: 12, weight: .semibold); h.textColor = primary
                remotePeersStack.addArrangedSubview(h)
                for pr in d.peers.prefix(30) {
                    let l = NSTextField(labelWithString: "\(pr.country ?? "??") \(pr.ip):\(pr.port)  •  \(pr.clientName)"); l.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular); l.textColor = primary; l.lineBreakMode = .byTruncatingMiddle
                    l.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
                    let r = NSTextField(labelWithString: "\(pr.rtt.map { "\(Int($0.rounded()))ms  " } ?? "")↓\(AppKitFormat.compactSpeed(pr.downloadRate)) ↑\(AppKitFormat.compactSpeed(pr.uploadRate))")
                    r.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular); r.textColor = secondary
                    let row = NSStackView(views: [l, NSView(), r]); row.spacing = 8
                    remotePeersStack.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: remotePeersStack.widthAnchor).isActive = true
                }
            }
        }

        var tHasher = Hasher(); tHasher.combine(d.id); tHasher.combine(themeSig); tHasher.combine(d.trackers.count)
        for tr in d.trackers { tHasher.combine(tr.url); tHasher.combine(tr.hasError); tHasher.combine(tr.seeders); tHasher.combine(tr.leechers) }
        let tSig = tHasher.finalize()
        if tSig != lastRemoteTrackersSig {
            lastRemoteTrackersSig = tSig
            clearStack(remoteTrackersStack); remoteTrackersCard.isHidden = d.trackers.isEmpty
            if !d.trackers.isEmpty {
                let h = NSTextField(labelWithString: "Trackers (\(d.trackers.count))"); h.font = .systemFont(ofSize: 12, weight: .semibold); h.textColor = primary
                remoteTrackersStack.addArrangedSubview(h)
                for tr in d.trackers {
                    let dot = AppKitColorSwatch(color: tr.hasError ? err : ul, size: 7)
                    let u = NSTextField(labelWithString: tr.url); u.font = .systemFont(ofSize: 10.5); u.textColor = primary; u.lineBreakMode = .byTruncatingMiddle
                    u.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
                    let cnt = NSTextField(labelWithString: "\(tr.seeders)s/\(tr.leechers)l"); cnt.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); cnt.textColor = secondary
                    let row = NSStackView(views: [dot, u, NSView(), cnt]); row.spacing = 6
                    remoteTrackersStack.addArrangedSubview(row); row.widthAnchor.constraint(equalTo: remoteTrackersStack.widthAnchor).isActive = true
                }
            }
        }
    }

    private func clearStack(_ st: NSStackView) {
        for v in st.arrangedSubviews { st.removeArrangedSubview(v); v.removeFromSuperview() }
    }

    private func rebuildFileTreeIfNeeded(_ t: TorrentSnapshot, themeSig: Int) {
        let q = fileSearch.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let useRegex = (regexToggle.state == .on)

        var sh = Hasher()
        sh.combine(t.id); sh.combine(q); sh.combine(useRegex); sh.combine(themeSig); sh.combine(t.files.count)
        for f in t.files { sh.combine(f.id); sh.combine(f.relativePath) }
        let structSig = sh.finalize()

        var dh = Hasher()
        dh.combine(structSig)
        for f in t.files { dh.combine(f.bytesCompleted); dh.combine(f.priority) }
        let dataSig = dh.finalize()
        guard dataSig != lastFileDataSig else { return }
        lastFileDataSig = dataSig

        let inputs = t.files.map { FileTreeLeafInput(fileIndex: $0.id, pathComponents: $0.pathComponents, length: $0.length, completedBytes: $0.bytesCompleted, priority: $0.priority) }
        if useRegex, !q.isEmpty, let regex = try? NSRegularExpression(pattern: q, options: [.caseInsensitive]) {
            let matched = inputs.filter { inp in
                let path = inp.pathComponents.joined(separator: "/")
                return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
            }
            fileRoots = FileTreeBuilder.build(from: matched, filter: "")
        } else {
            fileRoots = FileTreeBuilder.build(from: inputs, filter: q)
        }

        if structSig != lastFileStructSig {
            lastFileStructSig = structSig
            fileNodeBoxes.removeAll(keepingCapacity: true)
            func registerBoxes(_ nodes: [FileTreeNode]) {
                for n in nodes {
                    fileNodeBoxes[n.id] = NodeBox(n)
                    if n.isFolder { registerBoxes(n.children) }
                }
            }
            registerBoxes(fileRoots)
            fileOutline.reloadData()
            for r in fileRoots {
                if let box = fileNodeBoxes[r.id] {
                    fileOutline.expandItem(box, expandChildren: true)
                }
            }
        } else {
            // In-place update preserves scroll position, collapsed folders, and open priority menus.
            func updateBoxes(_ nodes: [FileTreeNode]) {
                for n in nodes {
                    fileNodeBoxes[n.id]?.node = n
                    if n.isFolder { updateBoxes(n.children) }
                }
            }
            updateBoxes(fileRoots)
            if let sc = fileOutline.enclosingScrollView {
                let rows = fileOutline.rows(in: sc.documentVisibleRect)
                if rows.length > 0 {
                    for r in rows.location..<(rows.location + rows.length) {
                        if let box = fileOutline.item(atRow: r) as? NodeBox,
                           let cell = fileOutline.view(atColumn: 0, row: r, makeIfNecessary: false) as? AKFileRowView {
                            cell.configure(node: box.node, torrentID: t.id, manager: manager)
                        }
                    }
                }
            }
        }
    }

    private final class NodeBox: NSObject {
        var node: FileTreeNode
        init(_ node: FileTreeNode) { self.node = node }
        override var hash: Int { node.id.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? NodeBox)?.node.id == node.id }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? fileRoots.count : ((item as? NodeBox)?.node.children.count ?? 0)
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let target: FileTreeNode
        if let box = item as? NodeBox, index >= 0 && index < box.node.children.count {
            target = box.node.children[index]
        } else if index >= 0 && index < fileRoots.count {
            target = fileRoots[index]
        } else {
            return NSObject()
        }
        if let existing = fileNodeBoxes[target.id] { existing.node = target; return existing }
        let box = NodeBox(target); fileNodeBoxes[target.id] = box; return box
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? NodeBox)?.node.isFolder == true
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let box = item as? NodeBox, let t = currentTorrent else { return nil }
        let id = NSUserInterfaceItemIdentifier("AKFileCell")
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? AKFileRowView ?? {
            let v = AKFileRowView(); v.identifier = id; return v
        }()
        cell.configure(node: box.node, torrentID: t.id, manager: manager)
        return cell
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
        let r = fileOutline.selectedRow
        if r >= 0, let box = fileOutline.item(atRow: r) as? NodeBox, let idx = box.node.fileIndex { selectedFileIdx = idx }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === peersTable ? currentPeers.count : currentTrackers.count
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let colID = tableColumn?.identifier.rawValue ?? ""
        let id = NSUserInterfaceItemIdentifier("AKSub-\(colID)")
        let c = tableView.makeView(withIdentifier: id, owner: self) as? AKSubTableCellView ?? {
            let v = AKSubTableCellView(); v.identifier = id
            let tf = NSTextField(labelWithString: ""); tf.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            tf.lineBreakMode = .byTruncatingMiddle; tf.usesSingleLineMode = true
            tf.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(tf); v.textField = tf
            NSLayoutConstraint.activate([tf.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4), tf.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4), tf.centerYAnchor.constraint(equalTo: v.centerYAnchor)])
            return v
        }()
        configureSubCell(c, table: tableView, colID: colID, row: row)
        return c
    }

    private func configureSubCell(_ c: AKSubTableCellView, table tableView: NSTableView, colID: String, row: Int) {
        let pal = AppKitTheme.effectivePalette
        let primary = AppKitTheme.color(pal.primaryText)
        let err = AppKitTheme.color(pal.error)
        if tableView === peersTable, row < currentPeers.count {
            let p = currentPeers[row]
            let txt = switch colID {
            case "Addr": (p.countryCode.map { OfflineGeoIP.flagEmoji(for: $0) + " " } ?? "") + p.endpoint.description
            case "Client": p.clientName
            case "Prog": AppKitFormat.percent(p.progress)
            case "Down": AppKitFormat.speed(p.downloadRate)
            case "Up": AppKitFormat.speed(p.uploadRate)
            case "OH": p.overheadBytesPerSec > 0 ? AppKitFormat.compactSpeed(p.overheadBytesPerSec) : "—"
            case "RTT": p.rttMilliseconds.map { "\($0)ms" } ?? "—"
            case "Flags": p.flags
            case "Src": p.source
            default: ""
            }
            c.configure(text: txt, color: primary)
        } else if tableView === trackersTable, row < currentTrackers.count {
            let tr = currentTrackers[row]
            let txt = switch colID {
            case "Tier": "\(tr.tier)"
            case "URL": tr.url.absoluteString
            case "Status": tr.status
            case "Next": tr.reannounceInSeconds().map { "\($0 / 60)m \($0 % 60)s" } ?? "—"
            case "Seeds": "\(tr.seeders)"
            case "Peers": "\(tr.leechers)"
            default: ""
            }
            c.configure(text: txt, color: (colID == "Status" && tr.hasError) ? err : primary)
        }
    }

    @objc private func tabChanged() { sync() }
    @objc private func summarizeTapped() { if let t = currentTorrent { manager.generateAISummary(for: t) } }
    @objc private func strategyChanged() { if let t = currentTorrent { manager.setStrategy(id: t.id, strategy: strategySegment.selectedSegment == 0 ? .rarestFirst : .sequential) } }
    @objc private func revealTapped() { if let t = currentTorrent { manager.revealInFinder(t) } }
    @objc private func copyMagnetTapped() { if let t = currentTorrent { manager.copyMagnet(t) } }
    @objc private func optionsTapped() { if let t = currentTorrent { manager.editingOverrideTorrent = t } }
    @objc private func extractTapped() { if let t = currentTorrent { manager.extractArchivesNow(for: t) } }
    @objc private func reannounceAll() { if let t = currentTorrent { manager.reannounce(t.id) } }
    @objc private func fileFilterChanged() { if let t = currentTorrent { rebuildFileTreeIfNeeded(t, themeSig: lastThemeSig) } }
    func controlTextDidChange(_ obj: Notification) { if obj.object as AnyObject === fileSearch { fileFilterChanged() } }

    @objc private func playFile() {
        guard let t = currentTorrent, let idx = selectedFileIdx ?? t.files.first?.id else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let file = t.files.first(where: { $0.id == idx }), file.progress >= 1.0,
               let url = await self.manager.engine.fileURL(id: t.id, fileIndex: idx) {
                self.manager.openMediaPreview(url: url, title: file.displayName)
            } else if let pure = self.manager.engine as? PureSwiftTorrentEngine,
                      let url = await pure.streamURL(for: t.id, fileIndex: idx) {
                self.manager.openMediaPreview(url: url, title: t.files.first(where: { $0.id == idx })?.displayName ?? t.name)
            }
        }
    }
    @objc private func openIINA() { if let t = currentTorrent, let idx = selectedFileIdx ?? t.files.first?.id { manager.streamInApp(id: t.id, fileIndex: idx, bundleID: "com.colliderli.iina") } }
    @objc private func openVLC() { if let t = currentTorrent, let idx = selectedFileIdx ?? t.files.first?.id { manager.streamInApp(id: t.id, fileIndex: idx, bundleID: "org.videolan.vlc") } }
    @objc private func quickLookFile() {
        guard let t = currentTorrent, let idx = selectedFileIdx ?? t.files.first?.id else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let url = await self.manager.fileURLAsync(id: t.id, fileIndex: idx) {
                self.quickLookURL = url
                if let panel = QLPreviewPanel.shared() { panel.dataSource = self; panel.makeKeyAndOrderFront(nil); panel.reloadData() }
            }
        }
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookURL == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { quickLookURL as NSURL? }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = fileOutline.clickedRow
        guard r >= 0, let box = fileOutline.item(atRow: r) as? NodeBox, let idx = box.node.fileIndex else { return }
        for prio in FilePriority.allCases {
            let item = menu.addItem(withTitle: "Priority: \(prio.label)", action: #selector(setFilePrio(_:)), keyEquivalent: "")
            item.target = self; item.tag = idx; item.representedObject = prio.rawValue
        }
        menu.addItem(.separator())
        let openItem = menu.addItem(withTitle: "Open File", action: #selector(openSelectedFile(_:)), keyEquivalent: ""); openItem.target = self; openItem.tag = idx
        let st1 = menu.addItem(withTitle: "Stream in IINA", action: #selector(ctxIINA(_:)), keyEquivalent: ""); st1.target = self; st1.tag = idx
        let st2 = menu.addItem(withTitle: "Stream in VLC", action: #selector(ctxVLC(_:)), keyEquivalent: ""); st2.target = self; st2.tag = idx
    }
    @objc private func setFilePrio(_ s: NSMenuItem) {
        guard let t = currentTorrent, let raw = s.representedObject as? Int, let prio = FilePriority(rawValue: raw) else { return }
        manager.setFilePriority(id: t.id, fileIndex: s.tag, priority: prio)
    }
    @objc private func openSelectedFile(_ s: NSMenuItem) { if let t = currentTorrent { manager.openFile(id: t.id, fileIndex: s.tag) } }
    @objc private func ctxIINA(_ s: NSMenuItem) { if let t = currentTorrent { manager.streamInApp(id: t.id, fileIndex: s.tag, bundleID: "com.colliderli.iina") } }
    @objc private func ctxVLC(_ s: NSMenuItem) { if let t = currentTorrent { manager.streamInApp(id: t.id, fileIndex: s.tag, bundleID: "org.videolan.vlc") } }

    @objc private func remoteTogglePause() {
        guard let d = manager.remoteSelectedDetail else { return }
        manager.sendRemoteAction(path: (d.state == "paused" || d.state == "error") ? "/api/v1/torrents/\(d.id)/resume" : "/api/v1/torrents/\(d.id)/pause")
    }
    @objc private func remoteRecheck() { if let d = manager.remoteSelectedDetail { manager.sendRemoteAction(path: "/api/v1/torrents/\(d.id)/recheck") } }
    @objc private func remoteRemove() { if let d = manager.remoteSelectedDetail { manager.sendRemoteRemove(id: d.id, deleteFiles: false) } }
    @objc private func remoteDeleteFiles() {
        guard let d = manager.remoteSelectedDetail, let win = view.window else { return }
        let a = NSAlert(); a.messageText = "Delete \"\(d.name)\" and files on remote Mac?"; a.addButton(withTitle: "Delete Files"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: win) { [weak self] r in if r == .alertFirstButtonReturn { self?.manager.sendRemoteRemove(id: d.id, deleteFiles: true) } }
    }
    @objc private func remoteApplyOverrides() {
        guard let d = manager.remoteSelectedDetail else { return }
        let tags = remoteTagsField.stringValue.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let dlBytes = AppKitPlatform.parseKBpsToBytes(remoteDLField.stringValue) ?? d.downloadLimitBytesPerSec
        let ulBytes = AppKitPlatform.parseKBpsToBytes(remoteULField.stringValue) ?? d.uploadLimitBytesPerSec
        let obj: [String: Any] = [
            "category": remoteCatField.stringValue.trimmingCharacters(in: .whitespaces), "tags": tags,
            "downloadLimitBytesPerSec": dlBytes,
            "uploadLimitBytesPerSec": ulBytes
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj) { manager.sendRemoteJSON(path: "/api/v1/torrents/\(d.id)/override", bodyData: data) }
    }

    private func smallBtn(_ title: String, _ sel: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: sel); b.bezelStyle = .rounded; b.controlSize = .small; return b
    }
    private func pin(_ sub: NSView, inside parent: NSView) {
        parent.addSubview(sub)
        NSLayoutConstraint.activate([sub.topAnchor.constraint(equalTo: parent.topAnchor), sub.leadingAnchor.constraint(equalTo: parent.leadingAnchor), sub.trailingAnchor.constraint(equalTo: parent.trailingAnchor), sub.bottomAnchor.constraint(equalTo: parent.bottomAnchor)])
    }
}

@MainActor
private final class AKSubTableCellView: NSTableCellView {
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
private final class AKFileRowView: NSTableCellView {
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let size = NSTextField(labelWithString: "")
    private let bar = AppKitProgressBar(height: 4)
    private let pct = NSTextField(labelWithString: "")
    private let prioPopup = NSPopUpButton()
    private var node: FileTreeNode?
    private var torrentID: InfoHash?
    private weak var manager: TorrentManager?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        check.target = self; check.action = #selector(checkToggled)
        name.font = .systemFont(ofSize: 11.5); name.lineBreakMode = .byTruncatingMiddle; name.usesSingleLineMode = true
        name.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .horizontal)
        size.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        size.widthAnchor.constraint(equalToConstant: 64).isActive = true; size.alignment = .right
        bar.widthAnchor.constraint(equalToConstant: 52).isActive = true
        pct.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        pct.widthAnchor.constraint(equalToConstant: 38).isActive = true; pct.alignment = .right
        prioPopup.controlSize = .mini; prioPopup.addItems(withTitles: FilePriority.allCases.map(\.label))
        prioPopup.widthAnchor.constraint(equalToConstant: 76).isActive = true
        prioPopup.target = self; prioPopup.action = #selector(prioChanged)
        icon.widthAnchor.constraint(equalToConstant: 14).isActive = true; icon.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let s = NSStackView(views: [check, icon, name, NSView(), size, bar, pct, prioPopup])
        s.spacing = 6; s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), s.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if let node { applyColors(for: node) } }
    }

    func configure(node: FileTreeNode, torrentID: InfoHash, manager: TorrentManager) {
        self.node = node; self.torrentID = torrentID; self.manager = manager
        name.stringValue = node.name; name.toolTip = node.relativePath
        name.font = .systemFont(ofSize: 11.5, weight: node.isFolder ? .medium : .regular)
        icon.image = AppKitPlatform.safeImage(node.isFolder ? "folder.fill" : "doc")
        check.state = (node.isFolder ? !node.isAllSkipped : node.prioritySummary > .skip) ? .on : .off
        size.stringValue = AppKitFormat.bytes(node.totalLength)
        bar.progress = node.progress
        pct.stringValue = AppKitFormat.percent(node.progress)
        prioPopup.isHidden = node.isFolder
        if !node.isFolder, let idx = FilePriority.allCases.firstIndex(of: node.prioritySummary) {
            prioPopup.selectItem(at: idx)
        }
        applyColors(for: node)
    }

    private func applyColors(for node: FileTreeNode) {
        let p = AppKitTheme.effectivePalette
        let emphasized = (backgroundStyle == .emphasized)
        let primary = emphasized ? NSColor.alternateSelectedControlTextColor : AppKitTheme.color(p.primaryText)
        let secondary = emphasized ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : AppKitTheme.color(p.secondaryText)
        name.textColor = primary
        size.textColor = secondary
        pct.textColor = secondary
        icon.contentTintColor = emphasized ? primary : (node.isFolder ? AppKitTheme.color(p.accent) : secondary)
        bar.tintColor = emphasized ? primary : (node.progress >= 1.0 ? AppKitTheme.color(p.upload) : AppKitTheme.color(p.download))
    }

    @objc private func checkToggled() {
        guard let node, let torrentID, let manager else { return }
        let prio: FilePriority = (check.state == .on) ? .normal : .skip
        if node.isFolder {
            for idx in node.leafIndices { manager.setFilePriority(id: torrentID, fileIndex: idx, priority: prio) }
        } else if let idx = node.fileIndex {
            manager.setFilePriority(id: torrentID, fileIndex: idx, priority: prio)
        }
    }

    @objc private func prioChanged() {
        guard let node, let idx = node.fileIndex, let torrentID, let manager else { return }
        let pIdx = prioPopup.indexOfSelectedItem
        if pIdx >= 0 && pIdx < FilePriority.allCases.count {
            manager.setFilePriority(id: torrentID, fileIndex: idx, priority: FilePriority.allCases[pIdx])
        }
    }
}

@MainActor
private final class RemotePriorityPopup: NSPopUpButton {
    private let torrentID: String
    private let fileIndex: Int
    private weak var manager: TorrentManager?
    private static let values = ["skip", "low", "normal", "high"]

    init(torrentID: String, fileIndex: Int, current: String, manager: TorrentManager) {
        self.torrentID = torrentID; self.fileIndex = fileIndex; self.manager = manager
        super.init(frame: .zero, pullsDown: false)
        controlSize = .mini; addItems(withTitles: ["Skip", "Low", "Normal", "High"])
        widthAnchor.constraint(equalToConstant: 78).isActive = true
        if let idx = Self.values.firstIndex(of: current) { selectItem(at: idx) }
        target = self; action = #selector(changed)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() {
        let prio = Self.values[max(0, min(3, indexOfSelectedItem))]
        let obj: [String: Any] = ["fileIndex": fileIndex, "priority": prio]
        if let data = try? JSONSerialization.data(withJSONObject: obj) {
            manager?.sendRemoteJSON(path: "/api/v1/torrents/\(torrentID)/file-priority", bodyData: data)
        }
    }
}
