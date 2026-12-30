import SwiftUI
import Charts
import QuickLook
import TorrentCore
import TorrentEngine

enum InspectorTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case files = "Files"
    case peers = "Peers"
    case trackers = "Trackers"
    case pieces = "Pieces"

    var id: String { rawValue }
}

public struct TorrentInspectorView: View {
    let torrent: TorrentSnapshot
    let manager: TorrentManager
    public init(torrent: TorrentSnapshot, manager: TorrentManager) {
        self.torrent = torrent
        self.manager = manager
    }
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var selectedTab: InspectorTab = .overview
    @State private var fileSearch: String = ""
    @State private var useRegexFileFilter: Bool = false
    @State private var quickLookURL: URL? = nil
    @State private var selectedFileIndex: Int? = nil
    @Namespace private var tabGlassNamespace

    private var colors: ResolvedThemeColors {
        themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Horizontally scrollable tab bar so labels never wrap mid-word on narrow panes
            ScrollView(.horizontal, showsIndicators: false) {
                AdaptiveGlassContainer(spacing: 6, target: .inspector) {
                    HStack(spacing: 6) {
                        ForEach(InspectorTab.allCases) { tab in
                            Button {
                                withAnimation(.snappy(duration: 0.22)) {
                                    selectedTab = tab
                                }
                            } label: {
                                Text(tab.rawValue)
                                    .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(selectedTab == tab ? Color.primary : Color.secondary)
                            .background {
                                if selectedTab == tab {
                                    Capsule()
                                        .fill(Color.accentColor.opacity(0.18))
                                        .adaptiveGlassID("activeInspectorTab", in: tabGlassNamespace)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            Group {
                switch selectedTab {
                case .overview:
                    overviewTab
                case .files:
                    filesTab
                case .peers:
                    peersTab
                case .trackers:
                    trackersTab
                case .pieces:
                    piecesTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onChange(of: torrent.id) { _, _ in
            selectedFileIndex = nil
            quickLookURL = nil
        }
    }

    // MARK: - Overview (Responsive Swift Charts + Cards + Controls)

    private var overviewTab: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 430
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // 1. Live throughput chart card
                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                Text("Transfer Speed")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                speedBadges
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Transfer Speed")
                                    .font(.subheadline.weight(.semibold))
                                speedBadges
                            }
                        }

                        Chart {
                            ForEach(torrent.speedHistory) { sample in
                                AreaMark(
                                    x: .value("Time", sample.timestamp),
                                    y: .value("Download", Double(sample.downloadRate) / 1024.0)
                                )
                                .foregroundStyle(colors.download.opacity(0.18))
                                .interpolationMethod(.catmullRom)

                                LineMark(
                                    x: .value("Time", sample.timestamp),
                                    y: .value("Download", Double(sample.downloadRate) / 1024.0),
                                    series: .value("Series", "Download")
                                )
                                .foregroundStyle(colors.download)
                                .interpolationMethod(.catmullRom)

                                LineMark(
                                    x: .value("Time", sample.timestamp),
                                    y: .value("Upload", Double(sample.uploadRate) / 1024.0),
                                    series: .value("Series", "Upload")
                                )
                                .foregroundStyle(colors.upload)
                                .interpolationMethod(.catmullRom)
                            }
                        }
                        .chartYAxisLabel("KiB/s")
                        .chartXAxis(.hidden)
                        .frame(height: isCompact ? 105 : 130)
                        .frame(maxWidth: .infinity)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveCardSurface(cornerRadius: 10)

                    // 2. Key metadata card (full width; stacks labels cleanly when narrow)
                    VStack(alignment: .leading, spacing: 6) {
                        if isCompact {
                            compactInfoRow("Status", torrent.state.displayName)
                            compactInfoRow("Info Hash", torrent.id.hexString, monospaced: true)
                            compactInfoRow("Save Path", torrent.destinationURL.path)
                            compactInfoRow("Total Size", TorFormat.bytes(torrent.totalLength))
                            compactInfoRow("Downloaded", TorFormat.bytes(torrent.totalDownloaded))
                            compactInfoRow("Uploaded", TorFormat.bytes(torrent.totalUploaded))
                            compactInfoRow("Share Ratio", TorFormat.ratio(torrent.shareRatio))
                            compactInfoRow("Pieces", "\(torrent.completedPieces) / \(torrent.pieceCount) (\(TorFormat.bytes(Int64(torrent.pieceLength))))")
                            compactInfoRow("Peers", "\(torrent.connectedPeers) connected (\(torrent.connectedSeeds) seeds, \(torrent.totalKnownPeers) known)")
                            compactInfoRow("Availability", String(format: "%.2f", torrent.availability))
                            compactInfoRow("Privacy", torrent.isPrivate ? "Private (DHT/PEX/LSD disabled)" : "Public")
                            if let comment = torrent.comment, !comment.isEmpty {
                                compactInfoRow("Comment", comment)
                            }
                        } else {
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                                infoRow("Status", torrent.state.displayName)
                                infoRow("Info Hash", torrent.id.hexString, monospaced: true)
                                infoRow("Save Path", torrent.destinationURL.path)
                                infoRow("Total Size", TorFormat.bytes(torrent.totalLength))
                                infoRow("Downloaded", TorFormat.bytes(torrent.totalDownloaded))
                                infoRow("Uploaded", TorFormat.bytes(torrent.totalUploaded))
                                infoRow("Share Ratio", TorFormat.ratio(torrent.shareRatio))
                                infoRow("Pieces", "\(torrent.completedPieces) / \(torrent.pieceCount) (\(TorFormat.bytes(Int64(torrent.pieceLength))))")
                                infoRow("Peers", "\(torrent.connectedPeers) connected (\(torrent.connectedSeeds) seeds, \(torrent.totalKnownPeers) known)")
                                infoRow("Availability", String(format: "%.2f", torrent.availability))
                                infoRow("Privacy", torrent.isPrivate ? "Private (DHT/PEX/LSD disabled)" : "Public")
                                if let comment = torrent.comment, !comment.isEmpty {
                                    infoRow("Comment", comment)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveCardSurface(cornerRadius: 10)

                    // 3. Content Summary / Apple Intelligence card (never crushes header or body)
                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                summaryTitle
                                Spacer(minLength: 8)
                                summarizeButton
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                summaryTitle
                                summarizeButton
                            }
                        }
                        if let summary = manager.aiSummaryByTorrent[torrent.id] {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Click Summarize for a concise overview of the files inside this torrent.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveCardSurface(cornerRadius: 10)

                    // 4. Piece Strategy & Quick Actions (never wraps "Piece Strategy" vertically or truncates buttons)
                    VStack(alignment: .leading, spacing: 8) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                strategyPicker
                                    .frame(minWidth: 190, maxWidth: 240)
                                Spacer(minLength: 6)
                                actionButtons
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                strategyPicker
                                    .frame(maxWidth: .infinity)
                                Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                                    GridRow {
                                        Button("Reveal in Finder") {
                                            manager.revealInFinder(torrent)
                                        }
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)

                                        Button("Copy Magnet") {
                                            manager.copyMagnet(torrent)
                                        }
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                    }
                                    GridRow {
                                        Button("Options…") {
                                            manager.editingOverrideTorrent = torrent
                                        }
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)

                                        Button("Extract") {
                                            manager.extractArchivesNow(for: torrent)
                                        }
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveCardSurface(cornerRadius: 10)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
        }
    }

    private var speedBadges: some View {
        HStack(spacing: 10) {
            Label(TorFormat.speed(torrent.downloadRate), systemImage: "arrow.down")
                .font(.caption.monospacedDigit())
                .foregroundStyle(colors.download)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Label(TorFormat.speed(torrent.uploadRate), systemImage: "arrow.up")
                .font(.caption.monospacedDigit())
                .foregroundStyle(colors.upload)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var summaryTitle: some View {
        Label(
            SmartIntelligence.isFoundationModelsAvailable ? "Apple Intelligence Summary" : "Content Summary",
            systemImage: "sparkles"
        )
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var summarizeButton: some View {
        Button("Summarize") {
            manager.generateAISummary(for: torrent)
        }
        .controlSize(.small)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var strategyPicker: some View {
        Picker("Piece Strategy", selection: Binding(
            get: { torrent.strategy },
            set: { manager.setStrategy(id: torrent.id, strategy: $0) }
        )) {
            Text("Rarest First").tag(PieceSelectionStrategy.rarestFirst)
            Text("Sequential").tag(PieceSelectionStrategy.sequential)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button("Reveal in Finder") {
                manager.revealInFinder(torrent)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            Button("Copy Magnet") {
                manager.copyMagnet(torrent)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            Button("Options…") {
                manager.editingOverrideTorrent = torrent
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)

            Button("Extract") {
                manager.extractArchivesNow(for: torrent)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: - Hierarchical File Tree + Search + Stream in IINA/VLC + Quick Look

    private var filesTab: some View {
        FilesTabContentView(
            torrent: torrent,
            manager: manager,
            fileSearch: $fileSearch,
            useRegexFileFilter: $useRegexFileFilter,
            quickLookURL: $quickLookURL,
            selectedFileIndex: $selectedFileIndex
        )
    }

    // MARK: - Peers

    private var peersTab: some View {
        Group {
            if torrent.peers.isEmpty {
                ContentUnavailableView("No Connected Peers", systemImage: "network.slash", description: Text("Searching trackers, DHT, and local peers…"))
            } else {
                Table(torrent.peers) {
                    TableColumn("Address") { peer in
                        HStack(spacing: 4) {
                            if let cc = peer.countryCode {
                                Text(OfflineGeoIP.flagEmoji(for: cc))
                                    .help(cc)
                            }
                            Text(peer.endpoint.description)
                                .font(.callout.monospacedDigit())
                        }
                    }
                    TableColumn("Client") { peer in
                        Text(peer.clientName)
                            .lineLimit(1)
                    }
                    TableColumn("Progress") { peer in
                        Text(TorFormat.percent(peer.progress))
                            .monospacedDigit()
                    }
                    .width(64)
                    TableColumn("↓ Rate") { peer in
                        Text(TorFormat.speed(peer.downloadRate))
                            .monospacedDigit()
                    }
                    .width(82)
                    TableColumn("↑ Rate") { peer in
                        Text(TorFormat.speed(peer.uploadRate))
                            .monospacedDigit()
                    }
                    .width(82)
                    TableColumn("Overhead") { peer in
                        Text(peer.overheadBytesPerSec > 0 ? TorFormat.compactSpeed(peer.overheadBytesPerSec) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(66)
                    TableColumn("RTT") { peer in
                        Text(peer.rttMilliseconds.map { "\($0)ms" } ?? "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(52)
                    TableColumn("Flags") { peer in
                        Text(peer.flags)
                            .font(.callout.monospaced())
                    }
                    .width(56)
                    TableColumn("Source") { peer in
                        Text(peer.source)
                            .foregroundStyle(.secondary)
                    }
                    .width(74)
                }
            }
        }
    }

    // MARK: - Trackers

    private var trackersTab: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(torrent.trackers.count) tracker(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Re-announce All") {
                    manager.reannounce(torrent.id)
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            if torrent.trackers.isEmpty {
                ContentUnavailableView("Trackerless Torrent", systemImage: "antenna.radiowaves.left.and.right", description: Text("Using DHT, PEX, and LSD for peer discovery."))
            } else {
                Table(torrent.trackers) {
                    TableColumn("Tier") { tr in
                        Text("\(tr.tier)").monospacedDigit()
                    }
                    .width(40)
                    TableColumn("URL") { tr in
                        Text(tr.url.absoluteString)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    TableColumn("Status") { tr in
                        Text(tr.status)
                            .foregroundStyle(tr.hasError ? colors.error : .primary)
                            .lineLimit(1)
                    }
                    .width(130)
                    TableColumn("Reannounce") { tr in
                        if let secs = tr.reannounceInSeconds() {
                            Text("\(secs / 60)m \(secs % 60)s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(78)
                    TableColumn("Seeds") { tr in
                        Text("\(tr.seeders)").monospacedDigit()
                    }
                    .width(56)
                    TableColumn("Peers") { tr in
                        Text("\(tr.leechers)").monospacedDigit()
                    }
                    .width(56)
                }
            }
        }
    }

    // MARK: - High-speed Canvas Piece Heatmap

    private var piecesTab: some View {
        var inProg = 0
        var missing = 0
        var skipped = 0
        for st in torrent.pieceStates {
            switch st {
            case .inProgress: inProg += 1
            case .missing: missing += 1
            case .skipped: skipped += 1
            case .complete: break
            }
        }
        let colors = self.colors
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                legendDot(colors.upload, "Complete (\(torrent.completedPieces))")
                legendDot(colors.warning, "In Progress (\(inProg))")
                legendDot(colors.progressTrack, "Missing (\(missing))")
                legendDot(colors.skippedTrack, "Skipped (\(skipped))")
                Spacer()
                Text("\(TorFormat.percent(torrent.progress)) • \(torrent.pieceCount) total")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(colors.secondary)
            }

            if torrent.pieceStates.isEmpty {
                ContentUnavailableView("No Piece Map Yet", systemImage: "square.grid.3x3")
            } else {
                Canvas { context, size in
                    let total = torrent.pieceStates.count
                    guard total > 0, size.width > 0, size.height > 0 else { return }
                    let gap: CGFloat = total > 4096 ? 1.0 : 1.5
                    let targetCell: CGFloat = total > 2000 ? 6 : 10
                    let cols = max(1, Int(size.width / (targetCell + gap)))
                    let maxFittingRows = max(1, Int(size.height / (3.0 + gap)))
                    let rawRows = (total + cols - 1) / cols
                    let rows = min(rawRows, maxFittingRows)
                    let cellW = max(1, (size.width - CGFloat(cols - 1) * gap) / CGFloat(cols))
                    let cellH = max(1, min(14, (size.height - CGFloat(max(0, rows - 1)) * gap) / CGFloat(max(1, rows))))
                    let useRounded = cellW >= 4 && cellH >= 4

                    // Batch all cells into 4 combined Paths -> 4 GPU fills total instead of thousands of allocations.
                    var completePath = Path()
                    var inProgressPath = Path()
                    var missingPath = Path()
                    var skippedPath = Path()

                    let cellCount = cols * rows
                    if total <= cellCount {
                        for idx in 0..<total {
                            let r = idx / cols
                            let c = idx % cols
                            let rect = CGRect(
                                x: CGFloat(c) * (cellW + gap),
                                y: CGFloat(r) * (cellH + gap),
                                width: cellW,
                                height: cellH
                            )
                            switch torrent.pieceStates[idx] {
                            case .complete:
                                if useRounded { completePath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5)) } else { completePath.addRect(rect) }
                            case .inProgress:
                                if useRounded { inProgressPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5)) } else { inProgressPath.addRect(rect) }
                            case .missing:
                                if useRounded { missingPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5)) } else { missingPath.addRect(rect) }
                            case .skipped:
                                if useRounded { skippedPath.addRoundedRect(in: rect, cornerSize: CGSize(width: 1.5, height: 1.5)) } else { skippedPath.addRect(rect) }
                            }
                        }
                    } else {
                        // Bucket very large piece maps into the visible grid so nothing clips past the bottom.
                        for cell in 0..<cellCount {
                            let start = (cell * total) / cellCount
                            let end = max(start + 1, ((cell + 1) * total) / cellCount)
                            var hasComplete = 0
                            var hasInProgress = false
                            var hasMissing = false
                            for idx in start..<min(end, total) {
                                switch torrent.pieceStates[idx] {
                                case .complete: hasComplete += 1
                                case .inProgress: hasInProgress = true
                                case .missing: hasMissing = true
                                case .skipped: break
                                }
                            }
                            let r = cell / cols
                            let c = cell % cols
                            let rect = CGRect(
                                x: CGFloat(c) * (cellW + gap),
                                y: CGFloat(r) * (cellH + gap),
                                width: cellW,
                                height: cellH
                            )
                            let bucketLen = max(1, min(end, total) - start)
                            if hasComplete == bucketLen {
                                completePath.addRect(rect)
                            } else if hasInProgress || hasComplete > 0 {
                                inProgressPath.addRect(rect)
                            } else if hasMissing {
                                missingPath.addRect(rect)
                            } else {
                                skippedPath.addRect(rect)
                            }
                        }
                    }

                    context.fill(skippedPath, with: .color(colors.skippedTrack))
                    context.fill(missingPath, with: .color(colors.progressTrack))
                    context.fill(inProgressPath, with: .color(colors.warning))
                    context.fill(completePath, with: .color(colors.upload))
                }
                .padding(8)
                .adaptiveCardSurface(cornerRadius: 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Piece completion heatmap")
                .accessibilityValue("\(torrent.completedPieces) of \(torrent.pieceCount) pieces complete (\(TorFormat.percent(torrent.progress)))")
            }
        }
        .padding(12)
    }

    private func legendDot(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func infoRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 80, alignment: .trailing)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .caption)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func compactInfoRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .caption)
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }
}

private struct FilesTabCacheKey: Equatable {
    let torrentID: InfoHash
    let filter: String
    let useRegex: Bool
    let fileCount: Int
    let completedSum: Int64
    let priorityHash: Int
}

private struct FilesTabContentView: View {
    let torrent: TorrentSnapshot
    let manager: TorrentManager
    @Binding var fileSearch: String
    @Binding var useRegexFileFilter: Bool
    @Binding var quickLookURL: URL?
    @Binding var selectedFileIndex: Int?

    @State private var cachedKey: FilesTabCacheKey?
    @State private var cachedNodes: [FileTreeNode] = []
    @State private var cachedRegexPattern: String = ""
    @State private var cachedRegex: NSRegularExpression?

    private var currentKey: FilesTabCacheKey {
        var hasher = Hasher()
        var completed: Int64 = 0
        for f in torrent.files {
            completed &+= f.bytesCompleted
            hasher.combine(f.priority)
        }
        return FilesTabCacheKey(
            torrentID: torrent.id,
            filter: fileSearch,
            useRegex: useRegexFileFilter,
            fileCount: torrent.files.count,
            completedSum: completed,
            priorityHash: hasher.finalize()
        )
    }

    private var activeFileIndex: Int? {
        if let idx = selectedFileIndex, torrent.files.contains(where: { $0.id == idx }) {
            return idx
        }
        return torrent.files.first?.id
    }

    private func rebuildTree(for key: FilesTabCacheKey) {
        let baseInputs = torrent.files.map {
            FileTreeLeafInput(
                fileIndex: $0.id,
                pathComponents: $0.pathComponents,
                length: $0.length,
                completedBytes: $0.bytesCompleted,
                priority: $0.priority
            )
        }
        let trimmed = key.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.useRegex, !trimmed.isEmpty {
            let regex: NSRegularExpression?
            if cachedRegexPattern == trimmed {
                regex = cachedRegex
            } else {
                regex = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])
                cachedRegexPattern = trimmed
                cachedRegex = regex
            }
            if let regex {
                let matched = baseInputs.filter { input in
                    let path = input.pathComponents.joined(separator: "/")
                    return regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
                }
                cachedNodes = FileTreeBuilder.build(from: matched, filter: "")
                cachedKey = key
                return
            }
        }
        cachedNodes = FileTreeBuilder.build(from: baseInputs, filter: key.filter)
        cachedKey = key
    }

    var body: some View {
        let key = currentKey
        let nodes = (cachedKey == key) ? cachedNodes : []
        VStack(spacing: 0) {
            if torrent.files.isEmpty {
                ContentUnavailableView("Waiting for Metadata", systemImage: "doc.badge.clock")
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        searchField
                        actionStrip
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        searchField
                        ScrollView(.horizontal, showsIndicators: false) {
                            actionStrip
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                Divider()

                List {
                    ForEach(nodes) { node in
                        FileTreeNodeRow(
                            node: node,
                            torrentID: torrent.id,
                            manager: manager,
                            selectedFileIndex: $selectedFileIndex,
                            quickLookURL: $quickLookURL
                        )
                    }
                }
                .listStyle(.inset)
                .quickLookPreview($quickLookURL)
                .onKeyPress(.space) {
                    if let idx = activeFileIndex {
                        Task {
                            if let url = await manager.fileURLAsync(id: torrent.id, fileIndex: idx) {
                                quickLookURL = url
                            }
                        }
                        return .handled
                    }
                    return .ignored
                }
            }
        }
        .onAppear {
            rebuildTree(for: key)
        }
        .onChange(of: key) { _, newKey in
            rebuildTree(for: newKey)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            TextField(useRegexFileFilter ? "Regex filter (e.g. \\.mkv$)…" : "Filter files…", text: $fileSearch)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
            Toggle(".*", isOn: $useRegexFileFilter)
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Toggle Regular Expression file filtering")
        }
    }

    @ViewBuilder
    private var actionStrip: some View {
        if let idx = activeFileIndex {
            HStack(spacing: 6) {
                Button {
                    Task {
                        if let file = torrent.files.first(where: { $0.id == idx }),
                           file.progress >= 1.0,
                           let localURL = await manager.engine.fileURL(id: torrent.id, fileIndex: idx) {
                            manager.openMediaPreview(url: localURL, title: file.displayName)
                        } else if let pure = manager.engine as? PureSwiftTorrentEngine,
                                  let streamURL = await pure.streamURL(for: torrent.id, fileIndex: idx) {
                            let name = torrent.files.first(where: { $0.id == idx })?.displayName ?? torrent.name
                            manager.openMediaPreview(url: streamURL, title: name)
                        }
                    }
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .controlSize(.small)
                .fixedSize()
                .help("Preview or stream inside SwiftTor with AirPlay support")

                Button {
                    manager.streamInApp(id: torrent.id, fileIndex: idx, bundleID: "com.colliderli.iina")
                } label: {
                    Label("IINA", systemImage: "play.rectangle.fill")
                }
                .controlSize(.small)
                .fixedSize()
                .help("Stream selected file in IINA")

                Button {
                    manager.streamInApp(id: torrent.id, fileIndex: idx, bundleID: "org.videolan.vlc")
                } label: {
                    Label("VLC", systemImage: "play.circle")
                }
                .controlSize(.small)
                .fixedSize()
                .help("Stream selected file in VLC")

                Button {
                    Task {
                        if let url = await manager.fileURLAsync(id: torrent.id, fileIndex: idx) {
                            quickLookURL = url
                        }
                    }
                } label: {
                    Image(systemName: "eye")
                }
                .controlSize(.small)
                .fixedSize()
                .help("Quick Look preview (Space)")
            }
        }
    }
}

private struct FileTreeNodeRow: View {
    let node: FileTreeNode
    let torrentID: InfoHash
    let manager: TorrentManager
    @Binding var selectedFileIndex: Int?
    @Binding var quickLookURL: URL?

    var body: some View {
        if node.isFolder {
            DisclosureGroup {
                ForEach(node.children) { child in
                    FileTreeNodeRow(
                        node: child,
                        torrentID: torrentID,
                        manager: manager,
                        selectedFileIndex: $selectedFileIndex,
                        quickLookURL: $quickLookURL
                    )
                }
            } label: {
                HStack(spacing: 8) {
                    Toggle("", isOn: Binding(
                        get: { !node.isAllSkipped },
                        set: { on in
                            for idx in node.leafIndices {
                                manager.setFilePriority(id: torrentID, fileIndex: idx, priority: on ? .normal : .skip)
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.tint)
                    Text(node.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Text(TorFormat.bytes(node.totalLength))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    ProgressView(value: node.progress)
                        .frame(width: 52)
                    Text(TorFormat.percent(node.progress))
                        .font(.caption2.monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                }
            }
        } else if let idx = node.fileIndex {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(
                    get: { node.prioritySummary > .skip },
                    set: { on in
                        manager.setFilePriority(id: torrentID, fileIndex: idx, priority: on ? .normal : .skip)
                    }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                Image(systemName: "doc")
                    .foregroundStyle(.secondary)
                Text(node.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(node.relativePath)
                Spacer()
                Text(TorFormat.bytes(node.totalLength))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                ProgressView(value: node.progress)
                    .frame(width: 52)
                Text(TorFormat.percent(node.progress))
                    .font(.caption2.monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
                Picker("", selection: Binding(
                    get: { node.prioritySummary },
                    set: { manager.setFilePriority(id: torrentID, fileIndex: idx, priority: $0) }
                )) {
                    ForEach(FilePriority.allCases, id: \.self) { prio in
                        Text(prio.label).tag(prio)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 82)
            }
            .contentShape(Rectangle())
            .onTapGesture { selectedFileIndex = idx }
            .contextMenu {
                Button("Open File") { manager.openFile(id: torrentID, fileIndex: idx) }
                Button("Quick Look Preview") {
                    Task {
                        if let url = await manager.fileURLAsync(id: torrentID, fileIndex: idx) {
                            quickLookURL = url
                        }
                    }
                }
                Divider()
                Button("Stream in Default Player") { manager.openStreamInDefaultPlayer(id: torrentID, fileIndex: idx) }
                Button("Stream in IINA") { manager.streamInApp(id: torrentID, fileIndex: idx, bundleID: "com.colliderli.iina") }
                Button("Stream in VLC") { manager.streamInApp(id: torrentID, fileIndex: idx, bundleID: "org.videolan.vlc") }
            }
        }
    }
}
