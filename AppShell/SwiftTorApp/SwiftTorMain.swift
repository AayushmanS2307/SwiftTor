import SwiftUI
import AppKit
import TorrentEngine
import SwiftTorUI

@MainActor
final class SwiftTorAppDelegate: NSObject, NSApplicationDelegate {
    var onAsyncTerminate: (@MainActor () async -> Void)?
    private var isTerminating = false
    private var replied = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let terminateAction = onAsyncTerminate else {
            return .terminateNow
        }
        isTerminating = true

        // Clean async shutdown without blocking @MainActor (prevents 2s deadlock on quit).
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self, !self.replied else { return }
            self.replied = true
            sender.reply(toApplicationShouldTerminate: true)
        }

        Task { @MainActor in
            await terminateAction()
            finish()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            finish()
        }
        return .terminateLater
    }
}

@main
struct SwiftTorApp: App {
    @NSApplicationDelegateAdaptor(SwiftTorAppDelegate.self) private var appDelegate
    @State private var manager = TorrentManager()

    var body: some Scene {
        WindowGroup("SwiftTor", id: "main") {
            SwiftTorMainWindow(manager: manager)
                .onAppear {
                    let m = manager
                    appDelegate.onAsyncTerminate = { [weak m] in
                        await m?.shutdown()
                    }
                }
        }
        .defaultSize(width: 1120, height: 680)
        .commands {
            SwiftTorCommands(manager: manager)
        }

        Settings {
            SwiftTorSettingsView(manager: manager)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme)
        }
        .defaultSize(width: 620, height: 580)

        Window("SwiftTor Help & Feature Guide", id: "help") {
            HelpGuideView(embeddedInSettings: false)
                .adaptiveToolbarGlass(target: .sheetsAndPanels)
                .adaptiveRegionGlass(.sheetsAndPanels, isWindowRoot: true)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme)
        }
        .defaultSize(width: 740, height: 660)

        MenuBarExtra(isInserted: Binding(
            get: { manager.settings.showMenuBarExtra },
            set: { newVal in
                var updated = manager.settings
                updated.showMenuBarExtra = newVal
                manager.applySettings(updated)
            }
        )) {
            MenuBarContentView(manager: manager)
                .environment(\.liquidGlassConfig, manager.settings.liquidGlass)
                .adaptiveTheme(manager.settings.theme)
                .onDrop(of: [.fileURL, .url, .plainText], isTargeted: nil) { providers in
                    for provider in providers {
                        if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                            provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { raw, _ in
                                let url: URL? = if let u = raw as? URL { u } else if let d = raw as? Data { URL(dataRepresentation: d, relativeTo: nil) } else { nil }
                                if let url {
                                    Task { @MainActor in
                                        if manager.remoteModeEnabled && url.pathExtension.lowercased() == "torrent" {
                                            manager.sendRemoteTorrentUpload(url: url)
                                        } else {
                                            manager.handleIncomingURL(url)
                                        }
                                    }
                                }
                            }
                        } else if provider.hasItemConformingToTypeIdentifier("public.url") {
                            provider.loadItem(forTypeIdentifier: "public.url", options: nil) { raw, _ in
                                let url: URL? = if let u = raw as? URL { u } else if let d = raw as? Data { URL(dataRepresentation: d, relativeTo: nil) } else { nil }
                                if let url {
                                    Task { @MainActor in manager.handleIncomingURL(url) }
                                }
                            }
                        } else if provider.hasItemConformingToTypeIdentifier("public.plain-text") {
                            provider.loadItem(forTypeIdentifier: "public.plain-text", options: nil) { raw, _ in
                                let str: String? = if let s = raw as? String { s } else if let d = raw as? Data { String(data: d, encoding: .utf8) } else { nil }
                                if let str, let url = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                    Task { @MainActor in manager.handleIncomingURL(url) }
                                }
                            }
                        }
                    }
                    return true
                }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: manager.settings.turtleModeEnabled ? "tortoise.fill" : (manager.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle"))
                if manager.globalDownloadRate > 0 {
                    Text("↓\(TorFormat.compactSpeed(manager.globalDownloadRate))")
                        .font(.caption2.monospacedDigit())
                } else if manager.globalUploadRate > 0 {
                    Text("↑\(TorFormat.compactSpeed(manager.globalUploadRate))")
                        .font(.caption2.monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
