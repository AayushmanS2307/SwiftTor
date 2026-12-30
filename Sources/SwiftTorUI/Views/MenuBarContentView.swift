import SwiftUI
import Charts
import TorrentEngine

public struct MenuBarContentView: View {
    let manager: TorrentManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(manager: TorrentManager) {
        self.manager = manager
    }

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveGlassContainer(spacing: 8, target: .menuBar) {
                HStack {
                    Text("SwiftTor")
                        .font(.headline)
                    Spacer()
                    Label(TorFormat.compactSpeed(manager.globalDownloadRate), systemImage: "arrow.down")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(colors.download)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .adaptiveGlassCapsule(target: .menuBar)
                    Label(TorFormat.compactSpeed(manager.globalUploadRate), systemImage: "arrow.up")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(colors.upload)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .adaptiveGlassCapsule(target: .menuBar)
                }
            }

            if !manager.globalSpeedHistory.isEmpty {
                Chart(manager.globalSpeedHistory) { sample in
                    AreaMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Down", Double(sample.downloadRate) / 1024.0)
                    )
                    .foregroundStyle(colors.download.opacity(0.20))
                    .interpolationMethod(.catmullRom)
                    LineMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Down", Double(sample.downloadRate) / 1024.0),
                        series: .value("Series", "Down")
                    )
                    .foregroundStyle(colors.download)
                    .interpolationMethod(.catmullRom)
                    LineMark(
                        x: .value("Time", sample.timestamp),
                        y: .value("Up", Double(sample.uploadRate) / 1024.0),
                        series: .value("Series", "Up")
                    )
                    .foregroundStyle(colors.upload)
                    .interpolationMethod(.catmullRom)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 46)
            }

            Divider()

            let topItems = Array(manager.torrents.prefix(4))
            if topItems.isEmpty {
                Text("No active torrents")
                    .font(.caption)
                    .foregroundStyle(colors.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                ForEach(topItems) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.name)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(TorFormat.percent(item.progress))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(colors.secondary)
                        }
                        ProgressView(value: item.progress)
                            .progressViewStyle(.linear)
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    manager.toggleTurtleMode()
                } label: {
                    Label(
                        manager.settings.turtleModeEnabled ? "Alt Speed On" : "Turtle Mode",
                        systemImage: manager.settings.turtleModeEnabled ? "tortoise.fill" : "tortoise"
                    )
                }
                .tint(manager.settings.turtleModeEnabled ? colors.warning : .primary)

                Spacer()
                Button("Pause All") { manager.pauseAll() }
                Button("Resume All") { manager.resumeAll() }
            }
            .controlSize(.small)

            HStack {
                Button("Add Magnet") {
                    manager.addMagnetFromClipboard()
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Open SwiftTor") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button {
                    openWindow(id: "help")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Label("Help", systemImage: "questionmark.circle")
                }
                .help("Open SwiftTor Help & Feature Guide (⌘?)")
                Button("Quit") {
                    NSApp.terminate(nil)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 350)
        .adaptiveRegionGlass(.menuBar)
    }
}
