import SwiftUI
import TorrentCore
import TorrentEngine

struct TorrentRowView: View {
    let torrent: TorrentSnapshot
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var colors: ResolvedThemeColors {
        themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
    }

    var body: some View {
        let colors = self.colors
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                stateIcon(colors)
                    .frame(width: 16)

                Text(torrent.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                if torrent.isPrivate {
                    badge("Private", color: colors.warning)
                }
                if torrent.strategy == .sequential {
                    badge("Seq", color: themeConfig.theme == .system ? .purple : colors.accent)
                }
                Text(torrent.category)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(colors.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(colors.secondary.opacity(0.14), in: Capsule())
            }

            ProgressView(value: torrent.progress)
                .progressViewStyle(.linear)
                .tint(progressTint(colors))

            HStack(spacing: 12) {
                Text(statusSummary)
                    .font(.caption)
                    .foregroundStyle(torrent.state == .error ? colors.error : colors.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Label(TorFormat.speed(torrent.downloadRate), systemImage: "arrow.down")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(torrent.downloadRate > 0 ? colors.download : colors.secondary)

                Label(TorFormat.speed(torrent.uploadRate), systemImage: "arrow.up")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(torrent.uploadRate > 0 ? colors.upload : colors.secondary)

                Text("\(torrent.connectedSeeds)/\(torrent.connectedPeers)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(colors.secondary)
                    .help("Connected seeds / total connected peers")

                Text(TorFormat.eta(torrent.etaSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(colors.secondary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
    }

    private var statusSummary: String {
        if torrent.state == .error, let err = torrent.errorMessage {
            return err
        }
        if torrent.state == .fetchingMetadata {
            return "Fetching metadata from peers…"
        }
        if torrent.totalLength == 0 {
            return torrent.state.displayName
        }
        return "\(TorFormat.bytes(torrent.verifiedBytes)) of \(TorFormat.bytes(torrent.wantedLength)) (\(TorFormat.percent(torrent.progress))) • Ratio \(TorFormat.ratio(torrent.shareRatio))"
    }

    private func progressTint(_ colors: ResolvedThemeColors) -> Color {
        switch torrent.state {
        case .downloading: colors.download
        case .seeding, .completed: colors.upload
        case .paused: colors.secondary
        case .checking, .fetchingMetadata: colors.warning
        case .error: colors.error
        }
    }

    @ViewBuilder
    private func stateIcon(_ colors: ResolvedThemeColors) -> some View {
        switch torrent.state {
        case .downloading:
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(colors.download)
        case .seeding:
            Image(systemName: "arrow.up.circle.fill").foregroundStyle(colors.upload)
        case .completed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(colors.upload)
        case .paused:
            Image(systemName: "pause.circle.fill").foregroundStyle(colors.secondary)
        case .checking, .fetchingMetadata:
            ProgressView().controlSize(.mini)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(colors.error)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
    }
}
