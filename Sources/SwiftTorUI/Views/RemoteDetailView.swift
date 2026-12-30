import SwiftUI
import TorrentEngine

/// Inspector pane displayed when `SwiftTor.app` runs in Remote Thin-Client Mode.
public struct RemoteTorrentDetailView: View {
    let detail: RemoteDaemonClient.RemoteTorrentDetail
    let manager: TorrentManager
    public init(detail: RemoteDaemonClient.RemoteTorrentDetail, manager: TorrentManager) {
        self.detail = detail
        self.manager = manager
    }

    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var categoryDraft = ""
    @State private var tagsDraft = ""
    @State private var dlLimitKBpsDraft = 0
    @State private var ulLimitKBpsDraft = 0
    @State private var confirmDeleteFiles = false

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerCard(colors)
                controlsCard
                overridesCard
                if !detail.files.isEmpty { filesCard }
                if !detail.peers.isEmpty { peersCard }
                if !detail.trackers.isEmpty { trackersCard(colors) }
            }
            .padding(14)
        }
        .onAppear { syncDrafts() }
        .onChange(of: detail.id) { _, _ in syncDrafts() }
        .confirmationDialog("Delete \"\(detail.name)\" and all downloaded files on the remote Mac?", isPresented: $confirmDeleteFiles) {
            Button("Delete Files on Remote Mac", role: .destructive) {
                manager.sendRemoteRemove(id: detail.id, deleteFiles: true)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func syncDrafts() {
        categoryDraft = detail.category
        tagsDraft = detail.tags.joined(separator: ", ")
        dlLimitKBpsDraft = Int(detail.downloadLimitBytesPerSec / 1024)
        ulLimitKBpsDraft = Int(detail.uploadLimitBytesPerSec / 1024)
    }

    private func headerCard(_ colors: ResolvedThemeColors) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(detail.name)
                    .font(.headline)
                    .textSelection(.enabled)
                Spacer()
                if detail.isPrivate {
                    Text("Private")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(colors.warning.opacity(0.18), in: Capsule())
                        .foregroundStyle(colors.warning)
                }
            }
            ProgressView(value: detail.progress)
            HStack(spacing: 12) {
                Text("\(detail.state.capitalized) • \(TorFormat.percent(detail.progress))")
                Text("↓ \(TorFormat.compactSpeed(detail.downloadRate))")
                    .foregroundStyle(colors.download)
                Text("↑ \(TorFormat.compactSpeed(detail.uploadRate))")
                    .foregroundStyle(colors.upload)
                Spacer()
                Text("\(detail.peersCount)p (\(detail.seedsCount)s)")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(colors.secondary)

            if let err = detail.errorMessage, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(colors.error)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("Size").foregroundStyle(.secondary)
                    Text("\(TorFormat.bytes(detail.verifiedBytes)) / \(TorFormat.bytes(detail.totalLength))").monospacedDigit()
                }
                GridRow {
                    Text("Ratio").foregroundStyle(.secondary)
                    Text(String(format: "%.2f", detail.shareRatio)).monospacedDigit()
                }
                if let eta = detail.etaSeconds, eta.isFinite, eta > 0 {
                    GridRow {
                        Text("ETA").foregroundStyle(.secondary)
                        Text(TorFormat.eta(eta)).monospacedDigit()
                    }
                }
                GridRow {
                    Text("Path").foregroundStyle(.secondary)
                    Text(detail.destinationPath).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
            .font(.caption)
        }
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }

    private var controlsCard: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primaryRemoteControls
                Spacer(minLength: 4)
                destructiveRemoteControls
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { primaryRemoteControls }
                HStack(spacing: 8) { destructiveRemoteControls }
            }
        }
        .controlSize(.small)
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }

    @ViewBuilder
    private var primaryRemoteControls: some View {
        if detail.state == "paused" || detail.state == "error" {
            Button {
                manager.sendRemoteAction(path: "/api/v1/torrents/\(detail.id)/resume")
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .fixedSize()
        } else {
            Button {
                manager.sendRemoteAction(path: "/api/v1/torrents/\(detail.id)/pause")
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .fixedSize()
        }

        Button {
            manager.sendRemoteAction(path: "/api/v1/torrents/\(detail.id)/recheck")
        } label: {
            Label("Recheck", systemImage: "arrow.clockwise")
        }
        .fixedSize()
    }

    @ViewBuilder
    private var destructiveRemoteControls: some View {
        Button("Remove") {
            manager.sendRemoteRemove(id: detail.id, deleteFiles: false)
        }
        .fixedSize()
        Button("Delete Files…", role: .destructive) {
            confirmDeleteFiles = true
        }
        .fixedSize()
    }

    private var overridesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Category, Tags & Limits")
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 10) {
                LabeledContent("Category") {
                    TextField("General", text: $categoryDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                }
                LabeledContent("Tags") {
                    TextField("linux, media", text: $tagsDraft)
                        .textFieldStyle(.roundedBorder)
                }
            }
            .font(.caption)
            HStack(spacing: 10) {
                LabeledContent("↓ KB/s") {
                    TextField("0", value: $dlLimitKBpsDraft, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                }
                LabeledContent("↑ KB/s") {
                    TextField("0", value: $ulLimitKBpsDraft, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 72)
                }
                Spacer()
                Button("Apply") {
                    let tags = tagsDraft.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    let maxKB = Int64.max / 1024
                    let obj: [String: Any] = [
                        "category": categoryDraft.trimmingCharacters(in: .whitespaces),
                        "tags": tags,
                        "downloadLimitBytesPerSec": min(maxKB, Int64(max(0, dlLimitKBpsDraft))) * 1024,
                        "uploadLimitBytesPerSec": min(maxKB, Int64(max(0, ulLimitKBpsDraft))) * 1024
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: obj) {
                        manager.sendRemoteJSON(path: "/api/v1/torrents/\(detail.id)/override", bodyData: data)
                    }
                }
                .controlSize(.small)
            }
            .font(.caption)
        }
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Files (\(detail.files.count))")
                .font(.subheadline.weight(.semibold))
            ForEach(detail.files) { file in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.relativePath.isEmpty ? file.name : file.relativePath)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        ProgressView(value: file.progress)
                    }
                    Text(TorFormat.bytes(file.length))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 66, alignment: .trailing)
                    Picker("", selection: Binding(
                        get: { file.priority },
                        set: { newPriority in
                            let obj: [String: Any] = ["fileIndex": file.index, "priority": newPriority]
                            if let data = try? JSONSerialization.data(withJSONObject: obj) {
                                manager.sendRemoteJSON(path: "/api/v1/torrents/\(detail.id)/file-priority", bodyData: data)
                            }
                        }
                    )) {
                        Text("Skip").tag("skip")
                        Text("Low").tag("low")
                        Text("Normal").tag("normal")
                        Text("High").tag("high")
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 78)
                }
            }
        }
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }

    private var peersCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Peers (\(detail.peers.count))")
                .font(.subheadline.weight(.semibold))
            ForEach(detail.peers.prefix(30)) { peer in
                HStack(spacing: 8) {
                    Text("\(peer.country ?? "??") \(peer.ip):\(peer.port)")
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                    Text(peer.clientName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if let rtt = peer.rtt {
                        Text("\(Int(rtt.rounded()))ms")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text("↓\(TorFormat.compactSpeed(peer.downloadRate)) ↑\(TorFormat.compactSpeed(peer.uploadRate))")
                        .font(.caption2.monospacedDigit())
                }
            }
            if detail.peers.count > 30 {
                Text("Showing first 30 of \(detail.peers.count) peers")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }

    private func trackersCard(_ colors: ResolvedThemeColors) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Trackers (\(detail.trackers.count))")
                .font(.subheadline.weight(.semibold))
            ForEach(detail.trackers) { tr in
                HStack(spacing: 8) {
                    Circle()
                        .fill(tr.hasError ? colors.error : colors.upload)
                        .frame(width: 6, height: 6)
                    Text(tr.url)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(tr.seeders)s/\(tr.leechers)l")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .adaptiveCardSurface(cornerRadius: 10)
    }
}
