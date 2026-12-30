import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Charts
import TorrentEngine

public struct DiagnosticsView: View {
    let manager: TorrentManager
    public init(manager: TorrentManager) { self.manager = manager }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var levelFilter: LogLevel? = nil
    @State private var categoryFilter: LogCategory? = nil
    @State private var search: String = ""

    private var filteredLogs: [ActivityLogEntry] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return manager.diagnosticsEntries.filter { entry in
            if let levelFilter, entry.level != levelFilter { return false }
            if let categoryFilter, entry.category != categoryFilter { return false }
            if !q.isEmpty {
                return entry.message.lowercased().contains(q)
                    || entry.category.rawValue.lowercased().contains(q)
            }
            return true
        }
    }

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Diagnostics & Activity Log", systemImage: "stethoscope")
                    .font(.headline)
                Spacer()
                Button("Export Support Bundle…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "SwiftTor-SupportBundle.json"
                    panel.allowedContentTypes = [.json]
                    if panel.runModal() == .OK, let url = panel.url {
                        manager.exportSupportBundle(to: url)
                    }
                }
                Button("Refresh") {
                    Task { await manager.refreshDiagnostics() }
                }
                Button("Clear Log") {
                    manager.clearDiagnostics()
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if manager.crashRecovered {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(colors.warning)
                    Text("SwiftTor recovered from an unclean previous shutdown. Verify active torrents if needed.")
                        .font(.caption)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colors.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            // Live health & bandwidth summary strip
            HStack(spacing: 10) {
                statCard("DHT Nodes", "\(manager.dhtNodes)", icon: "network")
                statCard("Port Mapping", manager.portMappingSummary, icon: manager.isPortMapped ? "checkmark.shield.fill" : "shield")
                statCard("Banned IPs", "\(manager.bannedIPCount)", icon: "hand.raised.fill")
                statCard("Peak ↓ / ↑", "\(TorFormat.compactSpeed(manager.bandwidthStats.peakDownloadRate)) / \(TorFormat.compactSpeed(manager.bandwidthStats.peakUploadRate))", icon: "speedometer")
            }

            // Lifetime / period bandwidth stats
            HStack(spacing: 10) {
                statCard("Today", "↓ \(TorFormat.bytes(manager.bandwidthStats.dailyDownloaded))  ↑ \(TorFormat.bytes(manager.bandwidthStats.dailyUploaded))", icon: "calendar")
                statCard("Week", "↓ \(TorFormat.bytes(manager.bandwidthStats.weeklyDownloaded))  ↑ \(TorFormat.bytes(manager.bandwidthStats.weeklyUploaded))", icon: "calendar.badge.clock")
                statCard("Month", "↓ \(TorFormat.bytes(manager.bandwidthStats.monthlyDownloaded))  ↑ \(TorFormat.bytes(manager.bandwidthStats.monthlyUploaded))", icon: "chart.bar.fill")
                statCard("Lifetime", "↓ \(TorFormat.bytes(manager.bandwidthStats.lifetimeDownloaded))  ↑ \(TorFormat.bytes(manager.bandwidthStats.lifetimeUploaded))", icon: "infinity")
            }

            // Daily bandwidth history bar chart
            if !manager.bandwidthStats.dailyHistory.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Daily Bandwidth History (MB)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Chart(manager.bandwidthStats.dailyHistory) { point in
                        BarMark(
                            x: .value("Day", point.dayKey),
                            y: .value("MB", Double(point.downloaded) / 1_048_576.0)
                        )
                        .foregroundStyle(colors.download)
                        .position(by: .value("Dir", "Down"))
                        BarMark(
                            x: .value("Day", point.dayKey),
                            y: .value("MB", Double(point.uploaded) / 1_048_576.0)
                        )
                        .foregroundStyle(colors.upload)
                        .position(by: .value("Dir", "Up"))
                    }
                    .chartYAxisLabel("MB")
                    .frame(height: 110)
                }
                .padding(10)
                .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)
            }

            // Filters
            HStack(spacing: 8) {
                TextField("Filter log…", text: $search)
                    .textFieldStyle(.roundedBorder)
                Picker("Level", selection: $levelFilter) {
                    Text("All Levels").tag(LogLevel?.none)
                    ForEach(LogLevel.allCases, id: \.self) { lvl in
                        Text(lvl.label).tag(Optional(lvl))
                    }
                }
                .frame(width: 120)
                Picker("Category", selection: $categoryFilter) {
                    Text("All Categories").tag(LogCategory?.none)
                    ForEach(LogCategory.allCases, id: \.self) { cat in
                        Text(cat.rawValue).tag(Optional(cat))
                    }
                }
                .frame(width: 140)
            }

            if filteredLogs.isEmpty {
                ContentUnavailableView("No Log Entries", systemImage: "text.alignleft", description: Text("Activity events (tracker status, UPnP/NAT-PMP, bans, WebSeeds, hooks) appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredLogs) { entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.timestamp, style: .time)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 66, alignment: .leading)
                        Text(entry.level.label)
                            .font(.system(size: 10, weight: .bold).monospaced())
                            .foregroundStyle(color(for: entry.level, colors: colors))
                            .frame(width: 56, alignment: .leading)
                        Text(entry.category.rawValue)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        Text(entry.message)
                            .font(.caption)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .padding(16)
        .frame(minWidth: 680, idealWidth: 780, minHeight: 460, idealHeight: 540)
        .task {
            await manager.refreshDiagnostics()
        }
    }

    private func statCard(_ title: String, _ value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveCardSurface(cornerRadius: 8, target: .sheetsAndPanels)
    }

    private func color(for level: LogLevel, colors: ResolvedThemeColors) -> Color {
        switch level {
        case .info: colors.secondary
        case .warning: colors.warning
        case .error: colors.error
        }
    }
}
