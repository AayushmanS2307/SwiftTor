import WidgetKit
import SwiftUI
import AppIntents

struct SwiftTorWidgetSnapshot: Codable {
    var downloadRate: Int64
    var uploadRate: Int64
    var activeCount: Int
    var turtleEnabled: Bool
    var topTorrentName: String
}

struct SwiftTorWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: SwiftTorWidgetSnapshot
}

private enum SwiftTorWidgetShared {
    static let appGroupID = "group.com.swifttor.shared"
    static let maxStatusFileBytes: Int64 = 1 * 1024 * 1024

    static func statusFileCandidates() -> [URL] {
        let groupURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("widget-status.json")
        let appSupportURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SwiftTor/widget-status.json")
        return [groupURL, appSupportURL].compactMap { $0 }
    }

    static func makeRESTRequest(path: String) -> URLRequest? {
        let defaults = UserDefaults(suiteName: appGroupID)
        let rawPort = defaults?.integer(forKey: "restPort") ?? 0
        let port = (1...65535).contains(rawPort) ? rawPort : 8089
        let useTLS = defaults?.bool(forKey: "restUseTLS") ?? false
        // NOTE: Signed builds enabling authenticated widget actions should migrate `restToken`
        // to a shared Keychain access group rather than plaintext App Group UserDefaults.
        let token = (defaults?.string(forKey: "restToken") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = useTLS ? "https" : "http"
        guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)\(path)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 3)
        req.httpMethod = "POST"
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }
}

struct SwiftTorWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> SwiftTorWidgetEntry {
        SwiftTorWidgetEntry(
            date: Date(),
            snapshot: SwiftTorWidgetSnapshot(downloadRate: 0, uploadRate: 0, activeCount: 0, turtleEnabled: false, topTorrentName: "Idle")
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (SwiftTorWidgetEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SwiftTorWidgetEntry>) -> Void) {
        let entry = loadEntry()
        let next = Calendar.current.date(byAdding: .second, value: 30, to: Date()) ?? Date().addingTimeInterval(30)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private func loadEntry() -> SwiftTorWidgetEntry {
        let fm = FileManager.default
        for url in SwiftTorWidgetShared.statusFileCandidates() {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size >= 0 && size <= SwiftTorWidgetShared.maxStatusFileBytes,
                  let data = try? Data(contentsOf: url),
                  Int64(data.count) <= SwiftTorWidgetShared.maxStatusFileBytes,
                  var decoded = try? JSONDecoder().decode(SwiftTorWidgetSnapshot.self, from: data) else {
                continue
            }
            decoded.downloadRate = max(0, decoded.downloadRate)
            decoded.uploadRate = max(0, decoded.uploadRate)
            decoded.activeCount = max(0, decoded.activeCount)
            return SwiftTorWidgetEntry(date: Date(), snapshot: decoded)
        }
        return SwiftTorWidgetEntry(
            date: Date(),
            snapshot: SwiftTorWidgetSnapshot(downloadRate: 0, uploadRate: 0, activeCount: 0, turtleEnabled: false, topTorrentName: "Open SwiftTor")
        )
    }
}

struct SwiftTorDesktopWidgetView: View {
    let entry: SwiftTorWidgetEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("SwiftTor", systemImage: entry.snapshot.turtleEnabled ? "tortoise.fill" : "arrow.down.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(entry.snapshot.turtleEnabled ? .orange : .blue)
                Spacer()
                Text("\(entry.snapshot.activeCount) active")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text("↓ \(Self.speed(entry.snapshot.downloadRate))")
                .font(.title3.monospacedDigit().weight(.bold))
                .foregroundStyle(.blue)
            Text("↑ \(Self.speed(entry.snapshot.uploadRate))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.green)
            Spacer()
            Text(entry.snapshot.topTorrentName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private static func speed(_ bytes: Int64) -> String {
        let safe = max(0, bytes)
        if safe < 1024 { return "\(safe) B/s" }
        let kb = Double(safe) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB/s", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB/s", mb) }
        return String(format: "%.2f GB/s", mb / 1024.0)
    }
}

struct SwiftTorDesktopWidget: Widget {
    let kind = "SwiftTorDesktopWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SwiftTorWidgetProvider()) { entry in
            SwiftTorDesktopWidgetView(entry: entry)
        }
        .configurationDisplayName("SwiftTor Speeds")
        .description("Live download/upload speeds and active transfer summary.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct WidgetToggleTurtleIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle SwiftTor Turtle Mode"

    func perform() async throws -> some IntentResult {
        if let req = SwiftTorWidgetShared.makeRESTRequest(path: "/api/v1/toggle-turtle") {
            _ = try? await URLSession.shared.data(for: req)
        }
        return .result()
    }
}

struct WidgetPauseAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause All SwiftTor Torrents"

    func perform() async throws -> some IntentResult {
        if let req = SwiftTorWidgetShared.makeRESTRequest(path: "/api/v1/pause-all") {
            _ = try? await URLSession.shared.data(for: req)
        }
        return .result()
    }
}

@available(macOS 26.0, *)
struct SwiftTorTurtleControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.swifttor.control.turtle") {
            ControlWidgetButton(action: WidgetToggleTurtleIntent()) {
                Label("Turtle Mode", systemImage: "tortoise.fill")
            }
        }
        .displayName("SwiftTor Turtle Mode")
        .description("Toggle alternative speed limits.")
    }
}

@available(macOS 26.0, *)
struct SwiftTorPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.swifttor.control.pauseall") {
            ControlWidgetButton(action: WidgetPauseAllIntent()) {
                Label("Pause All", systemImage: "pause.circle.fill")
            }
        }
        .displayName("SwiftTor Pause All")
        .description("Pause all active downloads and uploads.")
    }
}

@main
struct SwiftTorWidgetBundle: WidgetBundle {
    var body: some Widget {
        SwiftTorDesktopWidget()
        if #available(macOS 26.0, *) {
            SwiftTorTurtleControl()
            SwiftTorPauseControl()
        }
    }
}
