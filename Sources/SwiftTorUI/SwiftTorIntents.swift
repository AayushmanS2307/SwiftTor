import Foundation
import AppIntents
import AppKit
import TorrentEngine

/// Shortcuts / App Intents integration for automating SwiftTor on macOS.
public struct PauseAllTorrentsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Pause All Torrents"
    public static let description = IntentDescription("Pauses all active downloads and uploads in SwiftTor.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .swiftTorPauseAllRequested, object: nil)
        return .result()
    }
}

public struct ResumeAllTorrentsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Resume All Torrents"
    public static let description = IntentDescription("Resumes all paused torrents in SwiftTor.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .swiftTorResumeAllRequested, object: nil)
        return .result()
    }
}

public struct ToggleTurtleModeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Turtle Mode"
    public static let description = IntentDescription("Switches SwiftTor alternative speed limits on or off.")

    public init() {}

    public func perform() async throws -> some IntentResult {
        NotificationCenter.default.post(name: .swiftTorToggleTurtleRequested, object: nil)
        return .result()
    }
}

public struct SwiftTorShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PauseAllTorrentsIntent(),
            phrases: ["Pause all downloads in \(.applicationName)"],
            shortTitle: "Pause All",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: ResumeAllTorrentsIntent(),
            phrases: ["Resume all downloads in \(.applicationName)"],
            shortTitle: "Resume All",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: ToggleTurtleModeIntent(),
            phrases: ["Toggle Turtle Mode in \(.applicationName)"],
            shortTitle: "Turtle Mode",
            systemImageName: "tortoise"
        )
    }
}

public extension Notification.Name {
    static let swiftTorOpenTorrentRequested = Notification.Name("com.swifttor.intent.openTorrent")
    static let swiftTorPauseAllRequested = Notification.Name("com.swifttor.intent.pauseAll")
    static let swiftTorResumeAllRequested = Notification.Name("com.swifttor.intent.resumeAll")
    static let swiftTorToggleTurtleRequested = Notification.Name("com.swifttor.intent.toggleTurtle")
}
