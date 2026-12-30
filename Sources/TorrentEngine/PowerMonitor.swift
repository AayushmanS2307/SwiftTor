import Foundation
import IOKit.ps
import TorrentCore

/// Monitors macOS Low Power Mode & battery power source state.
public actor PowerMonitor {
    public private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    public private(set) var isOnBattery: Bool = false
    private var observer: NSObjectProtocol?
    private var onChange: (@Sendable (Bool, Bool) -> Void)?

    public init() {}

    public func start(onChange: @escaping @Sendable (Bool, Bool) -> Void) {
        stop()
        self.onChange = onChange
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    public func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    public func refresh() {
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        isOnBattery = Self.detectBatteryPower()
        onChange?(isLowPowerMode, isOnBattery)
    }

    private static func detectBatteryPower() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeRetainedValue() as String? else {
            return false
        }
        return type == kIOPSBatteryPowerValue
    }
}

/// Periodic RSS/Atom feed poller with regex filtering and duplicate GUID suppression.
public actor RSSManager {
    private var rules: [RSSRule] = []
    private var seenGUIDs: Set<String> = []
    private var seenOrder: [String] = []
    private let maxSeenGUIDs = 2_000
    private var pollTask: Task<Void, Never>?
    private var onMatch: (@Sendable (RSSFeedItem, RSSRule) -> Void)?

    public init() {}

    public func configure(rules: [RSSRule], onMatch: @escaping @Sendable (RSSFeedItem, RSSRule) -> Void) {
        self.rules = rules
        self.onMatch = onMatch
        pollTask?.cancel()
        guard !rules.isEmpty else { return }

        pollTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                await self?.pollAll()
                try? await Task.sleep(for: .seconds(900))
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func pollAll() async {
        for rule in rules where rule.isEnabled {
            guard let (data, resp) = try? await URLSession.shared.data(from: rule.feedURL) else { continue }
            if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) { continue }
            let items = RSSFeedParser().parse(data: data)
            for item in items where !seenGUIDs.contains(item.id) && rule.matches(title: item.title) {
                if seenOrder.count >= maxSeenGUIDs {
                    let evicted = seenOrder.removeFirst()
                    seenGUIDs.remove(evicted)
                }
                seenGUIDs.insert(item.id)
                seenOrder.append(item.id)
                onMatch?(item, rule)
            }
        }
    }
}
