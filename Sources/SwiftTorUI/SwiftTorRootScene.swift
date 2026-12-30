import SwiftUI
import TorrentEngine

/// Reusable SwiftUI App root content mounted by the thin Xcode `.app` shell.
public struct SwiftTorMainWindow: View {
    let manager: TorrentManager

    public init(manager: TorrentManager) {
        self.manager = manager
    }

    public var body: some View {
        MainSplitView(manager: manager)
            .frame(minWidth: 880, minHeight: 540)
            .adaptiveRegionGlass(.wholeApp, isWindowRoot: true)
            .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
            .adaptiveTheme(manager.settings.theme)
            .onAppear {
                manager.start()
            }
            .onOpenURL { url in
                manager.handleIncomingURL(url)
            }
            .onReceive(NotificationCenter.default.publisher(for: .swiftTorPauseAllRequested)) { _ in
                manager.pauseAll()
            }
            .onReceive(NotificationCenter.default.publisher(for: .swiftTorResumeAllRequested)) { _ in
                manager.resumeAll()
            }
            .onReceive(NotificationCenter.default.publisher(for: .swiftTorToggleTurtleRequested)) { _ in
                manager.toggleTurtleMode()
            }
    }
}

public struct SwiftTorCommands: Commands {
    let manager: TorrentManager
    @Environment(\.openWindow) private var openWindow

    public init(manager: TorrentManager) {
        self.manager = manager
    }

    public var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open .torrent File…") {
                NotificationCenter.default.post(name: .swiftTorOpenTorrentRequested, object: nil)
            }
            .keyboardShortcut("o", modifiers: .command)

            Button("Add Magnet Link…") {
                manager.showMagnetSheet = true
            }
            .keyboardShortcut("m", modifiers: .command)

            Button("Add Magnet from Clipboard") {
                manager.addMagnetFromClipboard()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Button("Command Palette…") {
                manager.showCommandPalette = true
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("Diagnostics & Activity Log") {
                manager.showDiagnosticsSheet = true
            }
            .keyboardShortcut("l", modifiers: [.command, .option])

            Button("RSS Auto-Downloader") {
                manager.showRSSSheet = true
            }

            Button("Check for Updates…") {
                manager.checkForUpdates()
            }

            Divider()

            Button("Undo") {
                manager.undoManager.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!manager.undoManager.canUndo)

            Divider()

            Button("Resume All") {
                manager.resumeAll()
            }
            Button("Pause All") {
                manager.pauseAll()
            }
        }

        CommandGroup(replacing: .help) {
            Button("SwiftTor Help & Feature Guide") {
                openWindow(id: "help")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("?", modifiers: .command)

            Divider()

            Button("Diagnostics & Activity Log…") {
                manager.showDiagnosticsSheet = true
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}
