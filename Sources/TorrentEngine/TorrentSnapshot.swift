import Foundation
import TorrentCore

public enum TorrentState: String, Sendable, Codable, CaseIterable {
    case fetchingMetadata
    case checking
    case downloading
    case seeding
    case completed
    case paused
    case error

    public var displayName: String {
        switch self {
        case .fetchingMetadata: "Fetching Metadata"
        case .checking: "Checking"
        case .downloading: "Downloading"
        case .seeding: "Seeding"
        case .completed: "Completed"
        case .paused: "Paused"
        case .error: "Error"
        }
    }

    public var isActive: Bool {
        self == .downloading || self == .seeding || self == .fetchingMetadata || self == .checking
    }
}

public enum PieceCellState: UInt8, Sendable, Equatable {
    case skipped = 0
    case missing = 1
    case inProgress = 2
    case complete = 3
}

public struct SpeedSample: Sendable, Equatable, Identifiable {
    public let id: Int
    public let timestamp: Date
    public let downloadRate: Int64
    public let uploadRate: Int64

    public init(id: Int, timestamp: Date, downloadRate: Int64, uploadRate: Int64) {
        self.id = id
        self.timestamp = timestamp
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
    }
}

public struct FileSnapshot: Sendable, Equatable, Identifiable {
    public let id: Int
    public let pathComponents: [String]
    public let relativePath: String
    public let displayName: String
    public let length: Int64
    public let bytesCompleted: Int64
    public let priority: FilePriority

    public var progress: Double {
        guard length > 0 else { return 1.0 }
        return min(1.0, Double(bytesCompleted) / Double(length))
    }

    public init(
        id: Int,
        pathComponents: [String],
        relativePath: String,
        displayName: String,
        length: Int64,
        bytesCompleted: Int64,
        priority: FilePriority
    ) {
        self.id = id
        self.pathComponents = pathComponents
        self.relativePath = relativePath
        self.displayName = displayName
        self.length = length
        self.bytesCompleted = bytesCompleted
        self.priority = priority
    }
}

public struct PeerSnapshot: Sendable, Equatable, Identifiable {
    public let id: String
    public let endpoint: PeerEndpoint
    public let clientName: String
    public let progress: Double
    public let downloadRate: Int64
    public let uploadRate: Int64
    public let flags: String
    public let source: String
    public let rttMilliseconds: Int?
    public let countryCode: String?
    public let overheadBytesPerSec: Int64

    public init(
        id: String,
        endpoint: PeerEndpoint,
        clientName: String,
        progress: Double,
        downloadRate: Int64,
        uploadRate: Int64,
        flags: String,
        source: String,
        rttMilliseconds: Int? = nil,
        countryCode: String? = nil,
        overheadBytesPerSec: Int64 = 0
    ) {
        self.id = id
        self.endpoint = endpoint
        self.clientName = clientName
        self.progress = progress
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
        self.flags = flags
        self.source = source
        self.rttMilliseconds = rttMilliseconds
        self.countryCode = countryCode
        self.overheadBytesPerSec = overheadBytesPerSec
    }
}

public struct TrackerSnapshot: Sendable, Equatable, Identifiable {
    public var id: String { url.absoluteString }
    public let url: URL
    public let tier: Int
    public let status: String
    public let seeders: Int
    public let leechers: Int
    public let lastAnnounce: Date?
    public let nextAnnounce: Date?

    public var hasError: Bool {
        let lower = status.lowercased()
        return lower.contains("error") || lower.contains("fail") || lower.contains("timed out") || lower.contains("timeout") || lower.contains("refused") || lower.contains("http 4") || lower.contains("http 5")
    }

    public func reannounceInSeconds(from now: Date = Date()) -> Int? {
        guard let nextAnnounce else { return nil }
        return max(0, Int(nextAnnounce.timeIntervalSince(now)))
    }

    public init(
        url: URL,
        tier: Int,
        status: String,
        seeders: Int,
        leechers: Int,
        lastAnnounce: Date?,
        nextAnnounce: Date?
    ) {
        self.url = url
        self.tier = tier
        self.status = status
        self.seeders = seeders
        self.leechers = leechers
        self.lastAnnounce = lastAnnounce
        self.nextAnnounce = nextAnnounce
    }
}

public struct TorrentSnapshot: Sendable, Equatable, Identifiable {
    public let id: InfoHash
    public let name: String
    public let state: TorrentState
    public let errorMessage: String?
    public let destinationURL: URL
    public let category: String
    public let isPrivate: Bool
    public let isMultiFile: Bool
    public let strategy: PieceSelectionStrategy

    public let totalLength: Int64
    public let wantedLength: Int64
    public let verifiedBytes: Int64
    public let sessionDownloaded: Int64
    public let sessionUploaded: Int64
    public let totalUploaded: Int64
    public let totalDownloaded: Int64

    public let downloadRate: Int64
    public let uploadRate: Int64
    public let etaSeconds: TimeInterval?

    public let pieceCount: Int
    public let pieceLength: Int
    public let completedPieces: Int
    public let pieceStates: [PieceCellState]

    public let connectedPeers: Int
    public let connectedSeeds: Int
    public let totalKnownPeers: Int
    public let availability: Double

    public let addedAt: Date
    public let completedAt: Date?
    public let comment: String?
    public var magnetURI: String
    public var override: TorrentOverride

    public let files: [FileSnapshot]
    public let peers: [PeerSnapshot]
    public let trackers: [TrackerSnapshot]
    public let speedHistory: [SpeedSample]

    public var progress: Double {
        if state == .fetchingMetadata { return 0 }
        guard wantedLength > 0 else { return totalLength == 0 ? 0 : 1 }
        return min(1.0, Double(verifiedBytes) / Double(wantedLength))
    }

    public var shareRatio: Double {
        let denom = max(totalDownloaded, verifiedBytes)
        guard denom > 0 else { return 0 }
        return Double(totalUploaded) / Double(denom)
    }

    public var rootItemURL: URL {
        destinationURL.appendingPathComponent(name, isDirectory: isMultiFile)
    }

    public var hasTrackerError: Bool {
        trackers.contains { $0.hasError }
    }
}

/// Named color themes supported identically across SwiftUI and AppKit builds.
public enum AppTheme: String, Sendable, Codable, CaseIterable, Identifiable {
    case system
    case graphite
    case midnight
    case oled
    case nord
    case solarizedDark
    case solarizedLight
    case paper
    case forest

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .system: "System"
        case .graphite: "Graphite"
        case .midnight: "Midnight"
        case .oled: "OLED Black"
        case .nord: "Nord"
        case .solarizedDark: "Solarized Dark"
        case .solarizedLight: "Solarized Light"
        case .paper: "Paper"
        case .forest: "Forest"
        }
    }

    public var subtitle: String {
        switch self {
        case .system: "Follow macOS"
        case .graphite: "Neutral slate"
        case .midnight: "Deep indigo"
        case .oled: "True black"
        case .nord: "Arctic blue"
        case .solarizedDark: "Warm teal"
        case .solarizedLight: "Warm cream"
        case .paper: "Soft daylight"
        case .forest: "Dark pine"
        }
    }

    /// Fixed appearance mode, or `nil` when following macOS Light/Dark appearance.
    public var isDark: Bool? {
        switch self {
        case .system: nil
        case .graphite, .midnight, .oled, .nord, .solarizedDark, .forest: true
        case .solarizedLight, .paper: false
        }
    }

    /// Swatch preview colors (window background, card surface, accent).
    public var previewSwatches: (window: ThemeRGB, surface: ThemeRGB, accent: ThemeRGB) {
        let p = basePalette(systemIsDark: isDark ?? true)
        return (p.windowBackground, p.surfaceBackground, p.accent)
    }

    public func basePalette(systemIsDark: Bool) -> ThemePalette {
        switch self {
        case .system:
            if systemIsDark {
                return ThemePalette(
                    isDark: true,
                    windowBackground: ThemeRGB(hex: "#1E1E1E"),
                    sidebarBackground: ThemeRGB(hex: "#232325"),
                    surfaceBackground: ThemeRGB(hex: "#28282B"),
                    elevatedBackground: ThemeRGB(hex: "#303034"),
                    border: ThemeRGB(hex: "#FFFFFF", a: 0.14),
                    primaryText: ThemeRGB(hex: "#F2F2F7"),
                    secondaryText: ThemeRGB(hex: "#A1A1AA"),
                    accent: ThemeRGB(hex: "#0A84FF"),
                    download: ThemeRGB(hex: "#0A84FF"),
                    upload: ThemeRGB(hex: "#30D158"),
                    warning: ThemeRGB(hex: "#FF9F0A"),
                    error: ThemeRGB(hex: "#FF453A"),
                    progressTrack: ThemeRGB(hex: "#FFFFFF", a: 0.16),
                    borderWidth: 0.75
                )
            }
            return ThemePalette(
                isDark: false,
                windowBackground: ThemeRGB(hex: "#F5F5F7"),
                sidebarBackground: ThemeRGB(hex: "#ECECEF"),
                surfaceBackground: ThemeRGB(hex: "#FFFFFF"),
                elevatedBackground: ThemeRGB(hex: "#FFFFFF"),
                border: ThemeRGB(hex: "#000000", a: 0.12),
                primaryText: ThemeRGB(hex: "#1D1D1F"),
                secondaryText: ThemeRGB(hex: "#5E5E66"),
                accent: ThemeRGB(hex: "#007AFF"),
                download: ThemeRGB(hex: "#007AFF"),
                upload: ThemeRGB(hex: "#248A3D"),
                warning: ThemeRGB(hex: "#B25000"),
                error: ThemeRGB(hex: "#D70015"),
                progressTrack: ThemeRGB(hex: "#000000", a: 0.12),
                borderWidth: 0.75
            )
        case .graphite:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#1B1D21"),
                sidebarBackground: ThemeRGB(hex: "#16181C"),
                surfaceBackground: ThemeRGB(hex: "#24272D"),
                elevatedBackground: ThemeRGB(hex: "#2D3138"),
                border: ThemeRGB(hex: "#8E96A4", a: 0.22),
                primaryText: ThemeRGB(hex: "#EDF0F5"),
                secondaryText: ThemeRGB(hex: "#9DA5B4"),
                accent: ThemeRGB(hex: "#5E9EFF"),
                download: ThemeRGB(hex: "#5E9EFF"),
                upload: ThemeRGB(hex: "#45C982"),
                warning: ThemeRGB(hex: "#F0AE43"),
                error: ThemeRGB(hex: "#F26363"),
                progressTrack: ThemeRGB(hex: "#FFFFFF", a: 0.16),
                borderWidth: 0.75
            )
        case .midnight:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#0F1221"),
                sidebarBackground: ThemeRGB(hex: "#0B0D18"),
                surfaceBackground: ThemeRGB(hex: "#171B30"),
                elevatedBackground: ThemeRGB(hex: "#202542"),
                border: ThemeRGB(hex: "#6B78C4", a: 0.24),
                primaryText: ThemeRGB(hex: "#ECEFFE"),
                secondaryText: ThemeRGB(hex: "#9AA5D4"),
                accent: ThemeRGB(hex: "#7C8BFF"),
                download: ThemeRGB(hex: "#64B5FF"),
                upload: ThemeRGB(hex: "#48E09B"),
                warning: ThemeRGB(hex: "#FFC154"),
                error: ThemeRGB(hex: "#FF6B7D"),
                progressTrack: ThemeRGB(hex: "#9AA5D4", a: 0.20),
                borderWidth: 0.75
            )
        case .oled:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#000000"),
                sidebarBackground: ThemeRGB(hex: "#050505"),
                surfaceBackground: ThemeRGB(hex: "#0F0F12"),
                elevatedBackground: ThemeRGB(hex: "#1A1A1F"),
                border: ThemeRGB(hex: "#FFFFFF", a: 0.18),
                primaryText: ThemeRGB(hex: "#FFFFFF"),
                secondaryText: ThemeRGB(hex: "#A8A8B3"),
                accent: ThemeRGB(hex: "#38A3FF"),
                download: ThemeRGB(hex: "#38A3FF"),
                upload: ThemeRGB(hex: "#32E36E"),
                warning: ThemeRGB(hex: "#FFB340"),
                error: ThemeRGB(hex: "#FF5C5C"),
                progressTrack: ThemeRGB(hex: "#FFFFFF", a: 0.20),
                borderWidth: 0.75
            )
        case .nord:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#2E3440"),
                sidebarBackground: ThemeRGB(hex: "#272C36"),
                surfaceBackground: ThemeRGB(hex: "#3B4252"),
                elevatedBackground: ThemeRGB(hex: "#434C5E"),
                border: ThemeRGB(hex: "#81A1C1", a: 0.24),
                primaryText: ThemeRGB(hex: "#ECEFF4"),
                secondaryText: ThemeRGB(hex: "#B5C0D0"),
                accent: ThemeRGB(hex: "#88C0D0"),
                download: ThemeRGB(hex: "#81A1C1"),
                upload: ThemeRGB(hex: "#A3BE8C"),
                warning: ThemeRGB(hex: "#EBCB8B"),
                error: ThemeRGB(hex: "#BF616A"),
                progressTrack: ThemeRGB(hex: "#D8DEE9", a: 0.18),
                borderWidth: 0.75
            )
        case .solarizedDark:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#002B36"),
                sidebarBackground: ThemeRGB(hex: "#00212B"),
                surfaceBackground: ThemeRGB(hex: "#073642"),
                elevatedBackground: ThemeRGB(hex: "#0D4554"),
                border: ThemeRGB(hex: "#586E75", a: 0.34),
                primaryText: ThemeRGB(hex: "#EEE8D5"),
                secondaryText: ThemeRGB(hex: "#93A1A1"),
                accent: ThemeRGB(hex: "#268BD2"),
                download: ThemeRGB(hex: "#2AA198"),
                upload: ThemeRGB(hex: "#859900"),
                warning: ThemeRGB(hex: "#B58900"),
                error: ThemeRGB(hex: "#DC322F"),
                progressTrack: ThemeRGB(hex: "#93A1A1", a: 0.22),
                borderWidth: 0.75
            )
        case .solarizedLight:
            return ThemePalette(
                isDark: false,
                windowBackground: ThemeRGB(hex: "#FDF6E3"),
                sidebarBackground: ThemeRGB(hex: "#F2E9D2"),
                surfaceBackground: ThemeRGB(hex: "#FFFBF0"),
                elevatedBackground: ThemeRGB(hex: "#FFFFFF"),
                border: ThemeRGB(hex: "#93A1A1", a: 0.34),
                primaryText: ThemeRGB(hex: "#073642"),
                secondaryText: ThemeRGB(hex: "#586E75"),
                accent: ThemeRGB(hex: "#268BD2"),
                download: ThemeRGB(hex: "#1D7D76"),
                upload: ThemeRGB(hex: "#617500"),
                warning: ThemeRGB(hex: "#9C7300"),
                error: ThemeRGB(hex: "#C72A28"),
                progressTrack: ThemeRGB(hex: "#586E75", a: 0.18),
                borderWidth: 0.75
            )
        case .paper:
            return ThemePalette(
                isDark: false,
                windowBackground: ThemeRGB(hex: "#F6F3EE"),
                sidebarBackground: ThemeRGB(hex: "#ECE7DF"),
                surfaceBackground: ThemeRGB(hex: "#FFFFFF"),
                elevatedBackground: ThemeRGB(hex: "#FAF8F4"),
                border: ThemeRGB(hex: "#6C645A", a: 0.22),
                primaryText: ThemeRGB(hex: "#1F1D1A"),
                secondaryText: ThemeRGB(hex: "#5A534A"),
                accent: ThemeRGB(hex: "#C85A32"),
                download: ThemeRGB(hex: "#2563EB"),
                upload: ThemeRGB(hex: "#1F7A4C"),
                warning: ThemeRGB(hex: "#B45309"),
                error: ThemeRGB(hex: "#C81E1E"),
                progressTrack: ThemeRGB(hex: "#1F1D1A", a: 0.14),
                borderWidth: 0.75
            )
        case .forest:
            return ThemePalette(
                isDark: true,
                windowBackground: ThemeRGB(hex: "#111A15"),
                sidebarBackground: ThemeRGB(hex: "#0C1410"),
                surfaceBackground: ThemeRGB(hex: "#19261F"),
                elevatedBackground: ThemeRGB(hex: "#22332A"),
                border: ThemeRGB(hex: "#5B8E70", a: 0.26),
                primaryText: ThemeRGB(hex: "#EAF4EE"),
                secondaryText: ThemeRGB(hex: "#98B4A3"),
                accent: ThemeRGB(hex: "#4ADE80"),
                download: ThemeRGB(hex: "#52B8E8"),
                upload: ThemeRGB(hex: "#4ADE80"),
                warning: ThemeRGB(hex: "#F0B94D"),
                error: ThemeRGB(hex: "#F06E6E"),
                progressTrack: ThemeRGB(hex: "#B5DFC4", a: 0.18),
                borderWidth: 0.75
            )
        }
    }
}

/// Named contrast presets adjusting border definition, surface separation, and text legibility.
public enum ContrastMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case standard
    case increased
    case high

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .standard: "Standard"
        case .increased: "Increased"
        case .high: "High"
        }
    }

    public var defaultBoost: Double {
        switch self {
        case .standard: 0.0
        case .increased: 0.5
        case .high: 1.0
        }
    }
}

/// Pure Foundation sRGB color value shared between `SwiftTorUI` and `SwiftTorAppKit`.
public struct ThemeRGB: Sendable, Codable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = min(1.0, max(0.0, r))
        self.g = min(1.0, max(0.0, g))
        self.b = min(1.0, max(0.0, b))
        self.a = min(1.0, max(0.0, a))
    }

    public init(hex: String, a: Double = 1.0) {
        let norm = LiquidGlassConfig.normalizeHex(hex)
        if norm.count == 7, norm.hasPrefix("#"), let rgb = UInt32(norm.dropFirst(), radix: 16) {
            self.init(
                r: Double((rgb >> 16) & 0xFF) / 255.0,
                g: Double((rgb >> 8) & 0xFF) / 255.0,
                b: Double(rgb & 0xFF) / 255.0,
                a: a
            )
        } else {
            self.init(r: 0.5, g: 0.5, b: 0.5, a: a)
        }
    }

    public func withAlpha(_ alpha: Double) -> ThemeRGB {
        ThemeRGB(r: r, g: g, b: b, a: alpha)
    }

    public func blended(toward other: ThemeRGB, amount: Double) -> ThemeRGB {
        let t = min(1.0, max(0.0, amount))
        return ThemeRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t,
            a: a + (other.a - a) * t
        )
    }

    public var relativeLuminance: Double {
        func lin(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG 2.1 contrast ratio (`1.0` ... `21.0`).
    public static func contrastRatio(_ c1: ThemeRGB, _ c2: ThemeRGB) -> Double {
        let l1 = c1.relativeLuminance
        let l2 = c2.relativeLuminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

/// Contrast-adjusted resolved color palette for a theme.
public struct ThemePalette: Sendable, Equatable {
    public let isDark: Bool
    public let windowBackground: ThemeRGB
    public let sidebarBackground: ThemeRGB
    public let surfaceBackground: ThemeRGB
    public let elevatedBackground: ThemeRGB
    public let border: ThemeRGB
    public let primaryText: ThemeRGB
    public let secondaryText: ThemeRGB
    public let accent: ThemeRGB
    public let download: ThemeRGB
    public let upload: ThemeRGB
    public let warning: ThemeRGB
    public let error: ThemeRGB
    public let progressTrack: ThemeRGB
    public let borderWidth: Double

    public var textContrastRatio: Double {
        ThemeRGB.contrastRatio(primaryText, surfaceBackground)
    }

    public var secondaryContrastRatio: Double {
        ThemeRGB.contrastRatio(secondaryText, surfaceBackground)
    }

    public var wcagGrade: String {
        let r = textContrastRatio
        if r >= 7.0 { return "AAA" }
        if r >= 4.5 { return "AA" }
        if r >= 3.0 { return "AA Large" }
        return "Low"
    }
}

/// Persistent theme and contrast preferences shared across SwiftUI and AppKit targets.
public struct ThemeConfig: Sendable, Codable, Equatable {
    public var theme: AppTheme
    public var contrast: ContrastMode
    /// Fine-grained contrast enhancement (`0.0` standard ... `1.0` high).
    public var contrastBoost: Double
    /// Automatically raises effective contrast when macOS Accessibility "Increase Contrast" is enabled.
    public var followSystemContrast: Bool
    /// Optional custom accent override as `"#RRGGBB"`, or `""` for the active theme's accent.
    public var customAccentHex: String

    public init(
        theme: AppTheme = .system,
        contrast: ContrastMode = .standard,
        contrastBoost: Double = 0.0,
        followSystemContrast: Bool = true,
        customAccentHex: String = ""
    ) {
        self.theme = theme
        self.contrast = contrast
        self.contrastBoost = contrastBoost.isFinite ? min(1.0, max(0.0, contrastBoost)) : 0.0
        self.followSystemContrast = followSystemContrast
        self.customAccentHex = LiquidGlassConfig.normalizeHex(customAccentHex)
    }

    private enum CodingKeys: String, CodingKey {
        case theme, contrast, contrastBoost, followSystemContrast, customAccentHex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let contrast = try c.decodeIfPresent(ContrastMode.self, forKey: .contrast) ?? .standard
        self.init(
            theme: try c.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system,
            contrast: contrast,
            contrastBoost: try c.decodeIfPresent(Double.self, forKey: .contrastBoost) ?? contrast.defaultBoost,
            followSystemContrast: try c.decodeIfPresent(Bool.self, forKey: .followSystemContrast) ?? true,
            customAccentHex: try c.decodeIfPresent(String.self, forKey: .customAccentHex) ?? ""
        )
    }

    public func effectiveBoost(systemHighContrast: Bool) -> Double {
        let sysFloor = (followSystemContrast && systemHighContrast) ? 0.5 : 0.0
        return min(1.0, max(contrastBoost, sysFloor))
    }

    public func resolvedPalette(systemIsDark: Bool, systemHighContrast: Bool) -> ThemePalette {
        let base = theme.basePalette(systemIsDark: systemIsDark)
        let boost = effectiveBoost(systemHighContrast: systemHighContrast)
        let targetSurfacePole = base.isDark ? ThemeRGB(hex: "#FFFFFF") : ThemeRGB(hex: "#000000")
        let surface = boost > 0.001
            ? base.surfaceBackground.blended(toward: targetSurfacePole, amount: 0.08 * boost)
            : base.surfaceBackground
        let elevated = boost > 0.001
            ? base.elevatedBackground.blended(toward: targetSurfacePole, amount: 0.08 * boost)
            : base.elevatedBackground
        let primaryText = boost > 0.001
            ? base.primaryText.blended(toward: targetSurfacePole, amount: 0.35 * boost)
            : base.primaryText
        let secondaryText = boost > 0.001
            ? base.secondaryText.blended(toward: primaryText, amount: 0.65 * boost)
            : base.secondaryText
        let borderAlpha = min(0.90, base.border.a + 0.58 * boost)
        let border = base.border.blended(toward: primaryText, amount: 0.55 * boost).withAlpha(borderAlpha)
        let track = base.progressTrack.withAlpha(min(0.55, base.progressTrack.a + 0.24 * boost))
        let accent = customAccentHex.isEmpty ? base.accent : ThemeRGB(hex: customAccentHex)

        return ThemePalette(
            isDark: base.isDark,
            windowBackground: base.windowBackground,
            sidebarBackground: base.sidebarBackground,
            surfaceBackground: surface,
            elevatedBackground: elevated,
            border: border,
            primaryText: primaryText,
            secondaryText: secondaryText,
            accent: accent,
            download: base.download,
            upload: base.upload,
            warning: base.warning,
            error: base.error,
            progressTrack: track,
            borderWidth: base.borderWidth + 0.75 * boost
        )
    }
}

public enum LiquidGlassStyle: String, Sendable, Codable, CaseIterable, Identifiable {
    case frosted
    case clear

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .frosted: "Frosted"
        case .clear: "Clear"
        }
    }
}

/// Named one-tap presets for customizable Liquid Glass appearance.
public enum LiquidGlassPreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case off
    case subtle
    case frosted
    case crystalClear
    case midnight

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .off: "Off"
        case .subtle: "Subtle"
        case .frosted: "Frosted"
        case .crystalClear: "Crystal Clear"
        case .midnight: "Midnight"
        }
    }

    public var config: LiquidGlassConfig {
        switch self {
        case .off:
            LiquidGlassConfig(
                enabled: false,
                style: .frosted,
                intensity: 0.0,
                refractionAngle: 45.0,
                tintStrength: 0.0,
                tintHex: "",
                wholeApp: false,
                sidebar: true,
                toolbar: true,
                torrentList: false,
                inspector: true,
                speedPill: true,
                menuBar: true,
                sheetsAndPanels: true
            )
        case .subtle:
            LiquidGlassConfig(
                enabled: true,
                style: .frosted,
                intensity: 0.35,
                refractionAngle: 35.0,
                tintStrength: 0.12,
                tintHex: "",
                wholeApp: false,
                sidebar: true,
                toolbar: true,
                torrentList: false,
                inspector: true,
                speedPill: true,
                menuBar: true,
                sheetsAndPanels: true
            )
        case .frosted:
            LiquidGlassConfig(
                enabled: true,
                style: .frosted,
                intensity: 0.75,
                refractionAngle: 45.0,
                tintStrength: 0.20,
                tintHex: "",
                wholeApp: false,
                sidebar: true,
                toolbar: true,
                torrentList: false,
                inspector: true,
                speedPill: true,
                menuBar: true,
                sheetsAndPanels: true
            )
        case .crystalClear:
            LiquidGlassConfig(
                enabled: true,
                style: .clear,
                intensity: 0.90,
                refractionAngle: 60.0,
                tintStrength: 0.15,
                tintHex: "",
                wholeApp: true,
                sidebar: true,
                toolbar: true,
                torrentList: true,
                inspector: true,
                speedPill: true,
                menuBar: true,
                sheetsAndPanels: true
            )
        case .midnight:
            LiquidGlassConfig(
                enabled: true,
                style: .clear,
                intensity: 0.85,
                refractionAngle: 225.0,
                tintStrength: 0.40,
                tintHex: "#3B4CCA",
                wholeApp: true,
                sidebar: true,
                toolbar: true,
                torrentList: true,
                inspector: true,
                speedPill: true,
                menuBar: true,
                sheetsAndPanels: true
            )
        }
    }
}

/// Per-region macOS 26 Liquid Glass appearance preferences.
public struct LiquidGlassConfig: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var style: LiquidGlassStyle
    /// 0.0 (subtle / nearly solid backing) -> 1.0 (full expressive Liquid Glass).
    public var intensity: Double
    /// Directional optical refraction/specular light angle in degrees (0...360).
    public var refractionAngle: Double
    /// Optical tint intensity blended across glass surfaces (0.0 neutral -> 1.0 strongly tinted).
    public var tintStrength: Double
    /// Optional custom tint color as normalized `"#RRGGBB"`, or `""` to use the system accent color.
    public var tintHex: String
    /// Applies Liquid Glass continuously across the entire app window and every region.
    public var wholeApp: Bool
    public var sidebar: Bool
    public var toolbar: Bool
    public var torrentList: Bool
    public var inspector: Bool
    public var speedPill: Bool
    public var menuBar: Bool
    public var sheetsAndPanels: Bool

    /// Sanitizes user-provided hex strings to `""` (system accent) or uppercase `"#RRGGBB"`.
    /// Expands 3-digit `"#RGB"` shorthand and rejects invalid strings back to `""`.
    public static func normalizeHex(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3, s.allSatisfy(\.isHexDigit) {
            let expanded = s.map { "\($0)\($0)" }.joined()
            return "#" + expanded.uppercased()
        }
        guard s.count == 6, s.allSatisfy(\.isHexDigit) else {
            return ""
        }
        return "#" + s.uppercased()
    }

    public init(
        enabled: Bool = true,
        style: LiquidGlassStyle = .frosted,
        intensity: Double = 0.75,
        refractionAngle: Double = 45.0,
        tintStrength: Double = 0.20,
        tintHex: String = "",
        wholeApp: Bool = false,
        sidebar: Bool = true,
        toolbar: Bool = true,
        torrentList: Bool = false,
        inspector: Bool = true,
        speedPill: Bool = true,
        menuBar: Bool = true,
        sheetsAndPanels: Bool = true
    ) {
        self.enabled = enabled
        self.style = style
        self.intensity = intensity.isFinite ? min(1.0, max(0.0, intensity)) : 0.75
        self.refractionAngle = refractionAngle.isFinite ? min(360.0, max(0.0, refractionAngle)) : 45.0
        self.tintStrength = tintStrength.isFinite ? min(1.0, max(0.0, tintStrength)) : 0.20
        self.tintHex = Self.normalizeHex(tintHex)
        self.wholeApp = wholeApp
        self.sidebar = sidebar
        self.toolbar = toolbar
        self.torrentList = torrentList
        self.inspector = inspector
        self.speedPill = speedPill
        self.menuBar = menuBar
        self.sheetsAndPanels = sheetsAndPanels
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, style, intensity, refractionAngle, tintStrength, tintHex
        case wholeApp, sidebar, toolbar, torrentList, inspector, speedPill, menuBar, sheetsAndPanels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true,
            style: try c.decodeIfPresent(LiquidGlassStyle.self, forKey: .style) ?? .frosted,
            intensity: try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 0.75,
            refractionAngle: try c.decodeIfPresent(Double.self, forKey: .refractionAngle) ?? 45.0,
            tintStrength: try c.decodeIfPresent(Double.self, forKey: .tintStrength) ?? 0.20,
            tintHex: try c.decodeIfPresent(String.self, forKey: .tintHex) ?? "",
            wholeApp: try c.decodeIfPresent(Bool.self, forKey: .wholeApp) ?? false,
            sidebar: try c.decodeIfPresent(Bool.self, forKey: .sidebar) ?? true,
            toolbar: try c.decodeIfPresent(Bool.self, forKey: .toolbar) ?? true,
            torrentList: try c.decodeIfPresent(Bool.self, forKey: .torrentList) ?? false,
            inspector: try c.decodeIfPresent(Bool.self, forKey: .inspector) ?? true,
            speedPill: try c.decodeIfPresent(Bool.self, forKey: .speedPill) ?? true,
            menuBar: try c.decodeIfPresent(Bool.self, forKey: .menuBar) ?? true,
            sheetsAndPanels: try c.decodeIfPresent(Bool.self, forKey: .sheetsAndPanels) ?? true
        )
    }
}

public enum SeedingGoalAction: String, Sendable, Codable, CaseIterable, Identifiable {
    case pause
    case removeKeepFiles
    case tagCompleted
    case moveToArchive

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .pause: "Pause Torrent"
        case .removeKeepFiles: "Remove (Keep Files)"
        case .tagCompleted: "Tag \"seeded\""
        case .moveToArchive: "Move to Archive Folder"
        }
    }
}

public struct RemoteDaemonProfile: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var urlString: String
    /// Token is kept in Keychain or entered per session; redacted before writing to disk.
    public var hasToken: Bool

    public init(id: UUID = UUID(), name: String, urlString: String, hasToken: Bool = false) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.hasToken = hasToken
    }
}

public enum ProtocolEncryptionMode: String, Sendable, Codable, CaseIterable {
    case disabled
    case preferred
    case required

    public var label: String {
        switch self {
        case .disabled: "Disabled"
        case .preferred: "Preferred"
        case .required: "Required"
        }
    }
}

public struct EngineSettings: Sendable, Codable, Equatable {
    public var defaultDownloadDirectory: URL
    public var listenPort: UInt16
    public var enableDHT: Bool
    public var enablePEX: Bool
    public var enableLSD: Bool
    public var maxPeersPerTorrent: Int
    public var globalDownloadLimitBytesPerSec: Int64
    public var globalUploadLimitBytesPerSec: Int64
    public var preventSleepWhileActive: Bool
    public var notifyOnCompletion: Bool
    public var stopSeedingAtRatio: Double?
    public var stopSeedingAfterMinutes: Int?
    public var showMenuBarExtra: Bool

    // Tier 1: Turtle Mode & Schedule
    public var turtleModeEnabled: Bool
    public var turtleDownloadLimitBytesPerSec: Int64
    public var turtleUploadLimitBytesPerSec: Int64
    public var turtleScheduleEnabled: Bool
    public var turtleScheduleStartHour: Int
    public var turtleScheduleEndHour: Int
    /// Calendar weekday integers (`1` = Sun ... `7` = Sat).
    public var turtleScheduleDays: [Int]
    /// Rolling monthly cap in GiB (`0` = disabled); auto-pauses active downloads when exceeded.
    public var monthlyQuotaGB: Int
    public var seedingGoalAction: SeedingGoalAction
    public var archiveDirectoryPath: String

    // Tier 1: Queue, Port Mapping, VPN Kill Switch, Automation, Privacy
    public var maxActiveDownloads: Int
    public var maxActiveUploads: Int
    public var enablePortMapping: Bool
    public var bindInterfaceName: String?
    public var firstAndLastPiecePriority: Bool
    public var watchFolderURL: URL?
    public var moveCompletedEnabled: Bool
    public var completedDirectory: URL?
    public var appendCategorySubfolder: Bool
    public var protocolEncryption: ProtocolEncryptionMode
    public var blocklistURL: URL?

    // Tier 2: Proxy, Power, Super-Seed, REST API
    public var socks5Host: String?
    public var socks5Port: UInt16
    public var socks5Username: String?
    public var socks5Password: String?
    public var throttleOnLowPowerMode: Bool
    public var pauseOnBattery: Bool
    public var enableSuperSeeding: Bool
    public var enableRestAPI: Bool
    public var restAPIPort: UInt16
    public var restAPIToken: String
    public var restUseTLS: Bool
    public var restTLSCertPath: String
    public var restTLSPassphrase: String

    // Next-wave usability & automation
    public var defaultTrackers: [String]
    public var postCompletionScriptPath: String?
    public var autoDeleteTorrentFiles: Bool
    public var sleepWhenAllComplete: Bool
    public var savedSmartFilters: [SmartFilterRule]
    public var rssRules: [RSSRule]
    public var rssPollingEnabled: Bool
    public var enableUTP: Bool

    // Roadmap A–G additions
    public var deleteToTrash: Bool
    public var keepUnwantedFilesFolder: String
    public var diskCacheLimitMB: Int
    public var useMemoryMappedReads: Bool
    public var antiLeechEnabled: Bool
    public var trackerListURL: String
    public var autoExtractArchives: Bool
    public var preferAPFSClone: Bool
    public var applyQuarantine: Bool
    public var enforceBEP42: Bool
    public var enableCompatibilityRPC: Bool
    public var prowlarrURL: String
    public var prowlarrAPIKey: String
    public var debridProvider: CloudDebridProvider
    public var debridAPIKey: String
    public var thermalThrottleEnabled: Bool
    public var iCloudSyncEnabled: Bool
    public var tagRules: [TagRule]
    public var customCategories: [String]
    public var showCompactColumns: Bool
    public var torSOCKS5Port: UInt16
    public var i2pHTTPProxyPort: UInt16

    // Security, Pairing, Native macOS & Telemetry Polish
    public var allowRESTLANAccess: Bool
    public var requireTouchIDForSecrets: Bool
    public var categoryTemplates: [CategoryTemplate]
    public var geoIPDatabasePath: String
    public var useTableViewMode: Bool
    public var showPeersColumn: Bool
    public var showRatioColumn: Bool
    public var showETAColumn: Bool
    public var enableActiveHolepunchInit: Bool
    public var enableSpotlightIndexing: Bool
    public var enableInteractiveNotifications: Bool
    public var remoteDaemonURL: String
    public var remoteDaemonToken: String
    public var remoteDaemonProfiles: [RemoteDaemonProfile]
    public var liquidGlass: LiquidGlassConfig
    public var theme: ThemeConfig

    public init(
        defaultDownloadDirectory: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads"),
        listenPort: UInt16 = 51413,
        enableDHT: Bool = true,
        enablePEX: Bool = true,
        enableLSD: Bool = true,
        maxPeersPerTorrent: Int = 50,
        globalDownloadLimitBytesPerSec: Int64 = 0,
        globalUploadLimitBytesPerSec: Int64 = 0,
        preventSleepWhileActive: Bool = true,
        notifyOnCompletion: Bool = true,
        stopSeedingAtRatio: Double? = nil,
        stopSeedingAfterMinutes: Int? = nil,
        showMenuBarExtra: Bool = true,
        turtleModeEnabled: Bool = false,
        turtleDownloadLimitBytesPerSec: Int64 = 512 * 1024,
        turtleUploadLimitBytesPerSec: Int64 = 128 * 1024,
        turtleScheduleEnabled: Bool = false,
        turtleScheduleStartHour: Int = 9,
        turtleScheduleEndHour: Int = 18,
        turtleScheduleDays: [Int] = [1, 2, 3, 4, 5, 6, 7],
        monthlyQuotaGB: Int = 0,
        seedingGoalAction: SeedingGoalAction = .pause,
        archiveDirectoryPath: String = "",
        maxActiveDownloads: Int = 5,
        maxActiveUploads: Int = 5,
        enablePortMapping: Bool = true,
        bindInterfaceName: String? = nil,
        firstAndLastPiecePriority: Bool = true,
        watchFolderURL: URL? = nil,
        moveCompletedEnabled: Bool = false,
        completedDirectory: URL? = nil,
        appendCategorySubfolder: Bool = false,
        protocolEncryption: ProtocolEncryptionMode = .preferred,
        blocklistURL: URL? = nil,
        socks5Host: String? = nil,
        socks5Port: UInt16 = 1080,
        socks5Username: String? = nil,
        socks5Password: String? = nil,
        throttleOnLowPowerMode: Bool = true,
        pauseOnBattery: Bool = false,
        enableSuperSeeding: Bool = false,
        enableRestAPI: Bool = false,
        restAPIPort: UInt16 = 8089,
        restAPIToken: String = "",
        restUseTLS: Bool = false,
        restTLSCertPath: String = "",
        restTLSPassphrase: String = "",
        defaultTrackers: [String] = [],
        postCompletionScriptPath: String? = nil,
        autoDeleteTorrentFiles: Bool = false,
        sleepWhenAllComplete: Bool = false,
        savedSmartFilters: [SmartFilterRule] = SmartFilterRule.defaultRules,
        rssRules: [RSSRule] = [],
        rssPollingEnabled: Bool = false,
        enableUTP: Bool = false,
        deleteToTrash: Bool = true,
        keepUnwantedFilesFolder: String = "",
        diskCacheLimitMB: Int = 64,
        useMemoryMappedReads: Bool = false,
        antiLeechEnabled: Bool = false,
        trackerListURL: String = "https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt",
        autoExtractArchives: Bool = false,
        preferAPFSClone: Bool = true,
        applyQuarantine: Bool = true,
        enforceBEP42: Bool = false,
        enableCompatibilityRPC: Bool = true,
        prowlarrURL: String = "",
        prowlarrAPIKey: String = "",
        debridProvider: CloudDebridProvider = .disabled,
        debridAPIKey: String = "",
        thermalThrottleEnabled: Bool = true,
        iCloudSyncEnabled: Bool = false,
        tagRules: [TagRule] = [],
        customCategories: [String] = [],
        showCompactColumns: Bool = false,
        torSOCKS5Port: UInt16 = 9050,
        i2pHTTPProxyPort: UInt16 = 4444,
        allowRESTLANAccess: Bool = false,
        requireTouchIDForSecrets: Bool = false,
        categoryTemplates: [CategoryTemplate] = [],
        geoIPDatabasePath: String = "",
        useTableViewMode: Bool = false,
        showPeersColumn: Bool = true,
        showRatioColumn: Bool = true,
        showETAColumn: Bool = true,
        enableActiveHolepunchInit: Bool = true,
        enableSpotlightIndexing: Bool = true,
        enableInteractiveNotifications: Bool = true,
        remoteDaemonURL: String = "",
        remoteDaemonToken: String = "",
        remoteDaemonProfiles: [RemoteDaemonProfile] = [],
        liquidGlass: LiquidGlassConfig = LiquidGlassConfig(),
        theme: ThemeConfig = ThemeConfig()
    ) {
        self.defaultDownloadDirectory = defaultDownloadDirectory
        self.listenPort = listenPort
        self.enableDHT = enableDHT
        self.enablePEX = enablePEX
        self.enableLSD = enableLSD
        self.maxPeersPerTorrent = max(0, maxPeersPerTorrent)
        self.globalDownloadLimitBytesPerSec = max(0, globalDownloadLimitBytesPerSec)
        self.globalUploadLimitBytesPerSec = max(0, globalUploadLimitBytesPerSec)
        self.preventSleepWhileActive = preventSleepWhileActive
        self.notifyOnCompletion = notifyOnCompletion
        self.stopSeedingAtRatio = stopSeedingAtRatio
        self.stopSeedingAfterMinutes = stopSeedingAfterMinutes
        self.showMenuBarExtra = showMenuBarExtra
        self.turtleModeEnabled = turtleModeEnabled
        self.turtleDownloadLimitBytesPerSec = max(0, turtleDownloadLimitBytesPerSec)
        self.turtleUploadLimitBytesPerSec = max(0, turtleUploadLimitBytesPerSec)
        self.turtleScheduleEnabled = turtleScheduleEnabled
        self.turtleScheduleStartHour = min(23, max(0, turtleScheduleStartHour))
        self.turtleScheduleEndHour = min(23, max(0, turtleScheduleEndHour))
        self.turtleScheduleDays = turtleScheduleDays.isEmpty ? [1, 2, 3, 4, 5, 6, 7] : Array(Set(turtleScheduleDays.filter { (1...7).contains($0) })).sorted()
        self.monthlyQuotaGB = max(0, monthlyQuotaGB)
        self.seedingGoalAction = seedingGoalAction
        self.archiveDirectoryPath = archiveDirectoryPath
        self.maxActiveDownloads = max(0, maxActiveDownloads)
        self.maxActiveUploads = max(0, maxActiveUploads)
        self.enablePortMapping = enablePortMapping
        self.bindInterfaceName = bindInterfaceName
        self.firstAndLastPiecePriority = firstAndLastPiecePriority
        self.watchFolderURL = watchFolderURL
        self.moveCompletedEnabled = moveCompletedEnabled
        self.completedDirectory = completedDirectory
        self.appendCategorySubfolder = appendCategorySubfolder
        self.protocolEncryption = protocolEncryption
        self.blocklistURL = blocklistURL
        self.socks5Host = socks5Host
        self.socks5Port = socks5Port
        self.socks5Username = socks5Username
        self.socks5Password = socks5Password
        self.throttleOnLowPowerMode = throttleOnLowPowerMode
        self.pauseOnBattery = pauseOnBattery
        self.enableSuperSeeding = enableSuperSeeding
        self.enableRestAPI = enableRestAPI
        self.restAPIPort = restAPIPort
        self.restAPIToken = restAPIToken
        self.restUseTLS = restUseTLS
        self.restTLSCertPath = restTLSCertPath
        self.restTLSPassphrase = restTLSPassphrase
        self.defaultTrackers = defaultTrackers
        self.postCompletionScriptPath = postCompletionScriptPath
        self.autoDeleteTorrentFiles = autoDeleteTorrentFiles
        self.sleepWhenAllComplete = sleepWhenAllComplete
        self.savedSmartFilters = savedSmartFilters
        self.rssRules = rssRules
        self.rssPollingEnabled = rssPollingEnabled
        self.enableUTP = enableUTP
        self.deleteToTrash = deleteToTrash
        self.keepUnwantedFilesFolder = keepUnwantedFilesFolder
        self.diskCacheLimitMB = max(0, diskCacheLimitMB)
        self.useMemoryMappedReads = useMemoryMappedReads
        self.antiLeechEnabled = antiLeechEnabled
        self.trackerListURL = trackerListURL
        self.autoExtractArchives = autoExtractArchives
        self.preferAPFSClone = preferAPFSClone
        self.applyQuarantine = applyQuarantine
        self.enforceBEP42 = enforceBEP42
        self.enableCompatibilityRPC = enableCompatibilityRPC
        self.prowlarrURL = prowlarrURL
        self.prowlarrAPIKey = prowlarrAPIKey
        self.debridProvider = debridProvider
        self.debridAPIKey = debridAPIKey
        self.thermalThrottleEnabled = thermalThrottleEnabled
        self.iCloudSyncEnabled = iCloudSyncEnabled
        self.tagRules = tagRules
        self.customCategories = customCategories
        self.showCompactColumns = showCompactColumns
        self.torSOCKS5Port = torSOCKS5Port
        self.i2pHTTPProxyPort = i2pHTTPProxyPort
        self.allowRESTLANAccess = allowRESTLANAccess
        self.requireTouchIDForSecrets = requireTouchIDForSecrets
        self.categoryTemplates = categoryTemplates
        self.geoIPDatabasePath = geoIPDatabasePath
        self.useTableViewMode = useTableViewMode
        self.showPeersColumn = showPeersColumn
        self.showRatioColumn = showRatioColumn
        self.showETAColumn = showETAColumn
        self.enableActiveHolepunchInit = enableActiveHolepunchInit
        self.enableSpotlightIndexing = enableSpotlightIndexing
        self.enableInteractiveNotifications = enableInteractiveNotifications
        self.remoteDaemonURL = remoteDaemonURL
        self.remoteDaemonToken = remoteDaemonToken
        self.remoteDaemonProfiles = remoteDaemonProfiles
        self.liquidGlass = liquidGlass
        self.theme = theme
    }

    public init(from decoder: Decoder) throws {
        let d = EngineSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            defaultDownloadDirectory: try c.decodeIfPresent(URL.self, forKey: .defaultDownloadDirectory) ?? d.defaultDownloadDirectory,
            listenPort: try c.decodeIfPresent(UInt16.self, forKey: .listenPort) ?? d.listenPort,
            enableDHT: try c.decodeIfPresent(Bool.self, forKey: .enableDHT) ?? d.enableDHT,
            enablePEX: try c.decodeIfPresent(Bool.self, forKey: .enablePEX) ?? d.enablePEX,
            enableLSD: try c.decodeIfPresent(Bool.self, forKey: .enableLSD) ?? d.enableLSD,
            maxPeersPerTorrent: try c.decodeIfPresent(Int.self, forKey: .maxPeersPerTorrent) ?? d.maxPeersPerTorrent,
            globalDownloadLimitBytesPerSec: try c.decodeIfPresent(Int64.self, forKey: .globalDownloadLimitBytesPerSec) ?? d.globalDownloadLimitBytesPerSec,
            globalUploadLimitBytesPerSec: try c.decodeIfPresent(Int64.self, forKey: .globalUploadLimitBytesPerSec) ?? d.globalUploadLimitBytesPerSec,
            preventSleepWhileActive: try c.decodeIfPresent(Bool.self, forKey: .preventSleepWhileActive) ?? d.preventSleepWhileActive,
            notifyOnCompletion: try c.decodeIfPresent(Bool.self, forKey: .notifyOnCompletion) ?? d.notifyOnCompletion,
            stopSeedingAtRatio: try c.decodeIfPresent(Double.self, forKey: .stopSeedingAtRatio),
            stopSeedingAfterMinutes: try c.decodeIfPresent(Int.self, forKey: .stopSeedingAfterMinutes),
            showMenuBarExtra: try c.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? d.showMenuBarExtra,
            turtleModeEnabled: try c.decodeIfPresent(Bool.self, forKey: .turtleModeEnabled) ?? d.turtleModeEnabled,
            turtleDownloadLimitBytesPerSec: try c.decodeIfPresent(Int64.self, forKey: .turtleDownloadLimitBytesPerSec) ?? d.turtleDownloadLimitBytesPerSec,
            turtleUploadLimitBytesPerSec: try c.decodeIfPresent(Int64.self, forKey: .turtleUploadLimitBytesPerSec) ?? d.turtleUploadLimitBytesPerSec,
            turtleScheduleEnabled: try c.decodeIfPresent(Bool.self, forKey: .turtleScheduleEnabled) ?? d.turtleScheduleEnabled,
            turtleScheduleStartHour: try c.decodeIfPresent(Int.self, forKey: .turtleScheduleStartHour) ?? d.turtleScheduleStartHour,
            turtleScheduleEndHour: try c.decodeIfPresent(Int.self, forKey: .turtleScheduleEndHour) ?? d.turtleScheduleEndHour,
            turtleScheduleDays: try c.decodeIfPresent([Int].self, forKey: .turtleScheduleDays) ?? d.turtleScheduleDays,
            monthlyQuotaGB: try c.decodeIfPresent(Int.self, forKey: .monthlyQuotaGB) ?? d.monthlyQuotaGB,
            seedingGoalAction: try c.decodeIfPresent(SeedingGoalAction.self, forKey: .seedingGoalAction) ?? d.seedingGoalAction,
            archiveDirectoryPath: try c.decodeIfPresent(String.self, forKey: .archiveDirectoryPath) ?? d.archiveDirectoryPath,
            maxActiveDownloads: try c.decodeIfPresent(Int.self, forKey: .maxActiveDownloads) ?? d.maxActiveDownloads,
            maxActiveUploads: try c.decodeIfPresent(Int.self, forKey: .maxActiveUploads) ?? d.maxActiveUploads,
            enablePortMapping: try c.decodeIfPresent(Bool.self, forKey: .enablePortMapping) ?? d.enablePortMapping,
            bindInterfaceName: try c.decodeIfPresent(String.self, forKey: .bindInterfaceName),
            firstAndLastPiecePriority: try c.decodeIfPresent(Bool.self, forKey: .firstAndLastPiecePriority) ?? d.firstAndLastPiecePriority,
            watchFolderURL: try c.decodeIfPresent(URL.self, forKey: .watchFolderURL),
            moveCompletedEnabled: try c.decodeIfPresent(Bool.self, forKey: .moveCompletedEnabled) ?? d.moveCompletedEnabled,
            completedDirectory: try c.decodeIfPresent(URL.self, forKey: .completedDirectory),
            appendCategorySubfolder: try c.decodeIfPresent(Bool.self, forKey: .appendCategorySubfolder) ?? d.appendCategorySubfolder,
            protocolEncryption: try c.decodeIfPresent(ProtocolEncryptionMode.self, forKey: .protocolEncryption) ?? d.protocolEncryption,
            blocklistURL: try c.decodeIfPresent(URL.self, forKey: .blocklistURL),
            socks5Host: try c.decodeIfPresent(String.self, forKey: .socks5Host),
            socks5Port: try c.decodeIfPresent(UInt16.self, forKey: .socks5Port) ?? d.socks5Port,
            socks5Username: try c.decodeIfPresent(String.self, forKey: .socks5Username),
            socks5Password: try c.decodeIfPresent(String.self, forKey: .socks5Password),
            throttleOnLowPowerMode: try c.decodeIfPresent(Bool.self, forKey: .throttleOnLowPowerMode) ?? d.throttleOnLowPowerMode,
            pauseOnBattery: try c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery) ?? d.pauseOnBattery,
            enableSuperSeeding: try c.decodeIfPresent(Bool.self, forKey: .enableSuperSeeding) ?? d.enableSuperSeeding,
            enableRestAPI: try c.decodeIfPresent(Bool.self, forKey: .enableRestAPI) ?? d.enableRestAPI,
            restAPIPort: try c.decodeIfPresent(UInt16.self, forKey: .restAPIPort) ?? d.restAPIPort,
            restAPIToken: try c.decodeIfPresent(String.self, forKey: .restAPIToken) ?? d.restAPIToken,
            restUseTLS: try c.decodeIfPresent(Bool.self, forKey: .restUseTLS) ?? d.restUseTLS,
            restTLSCertPath: try c.decodeIfPresent(String.self, forKey: .restTLSCertPath) ?? d.restTLSCertPath,
            restTLSPassphrase: try c.decodeIfPresent(String.self, forKey: .restTLSPassphrase) ?? d.restTLSPassphrase,
            defaultTrackers: try c.decodeIfPresent([String].self, forKey: .defaultTrackers) ?? d.defaultTrackers,
            postCompletionScriptPath: try c.decodeIfPresent(String.self, forKey: .postCompletionScriptPath),
            autoDeleteTorrentFiles: try c.decodeIfPresent(Bool.self, forKey: .autoDeleteTorrentFiles) ?? d.autoDeleteTorrentFiles,
            sleepWhenAllComplete: try c.decodeIfPresent(Bool.self, forKey: .sleepWhenAllComplete) ?? d.sleepWhenAllComplete,
            savedSmartFilters: try c.decodeIfPresent([SmartFilterRule].self, forKey: .savedSmartFilters) ?? d.savedSmartFilters,
            rssRules: try c.decodeIfPresent([RSSRule].self, forKey: .rssRules) ?? d.rssRules,
            rssPollingEnabled: try c.decodeIfPresent(Bool.self, forKey: .rssPollingEnabled) ?? d.rssPollingEnabled,
            enableUTP: try c.decodeIfPresent(Bool.self, forKey: .enableUTP) ?? d.enableUTP,
            deleteToTrash: try c.decodeIfPresent(Bool.self, forKey: .deleteToTrash) ?? d.deleteToTrash,
            keepUnwantedFilesFolder: try c.decodeIfPresent(String.self, forKey: .keepUnwantedFilesFolder) ?? d.keepUnwantedFilesFolder,
            diskCacheLimitMB: try c.decodeIfPresent(Int.self, forKey: .diskCacheLimitMB) ?? d.diskCacheLimitMB,
            useMemoryMappedReads: try c.decodeIfPresent(Bool.self, forKey: .useMemoryMappedReads) ?? d.useMemoryMappedReads,
            antiLeechEnabled: try c.decodeIfPresent(Bool.self, forKey: .antiLeechEnabled) ?? d.antiLeechEnabled,
            trackerListURL: try c.decodeIfPresent(String.self, forKey: .trackerListURL) ?? d.trackerListURL,
            autoExtractArchives: try c.decodeIfPresent(Bool.self, forKey: .autoExtractArchives) ?? d.autoExtractArchives,
            preferAPFSClone: try c.decodeIfPresent(Bool.self, forKey: .preferAPFSClone) ?? d.preferAPFSClone,
            applyQuarantine: try c.decodeIfPresent(Bool.self, forKey: .applyQuarantine) ?? d.applyQuarantine,
            enforceBEP42: try c.decodeIfPresent(Bool.self, forKey: .enforceBEP42) ?? d.enforceBEP42,
            enableCompatibilityRPC: try c.decodeIfPresent(Bool.self, forKey: .enableCompatibilityRPC) ?? d.enableCompatibilityRPC,
            prowlarrURL: try c.decodeIfPresent(String.self, forKey: .prowlarrURL) ?? d.prowlarrURL,
            prowlarrAPIKey: try c.decodeIfPresent(String.self, forKey: .prowlarrAPIKey) ?? d.prowlarrAPIKey,
            debridProvider: try c.decodeIfPresent(CloudDebridProvider.self, forKey: .debridProvider) ?? d.debridProvider,
            debridAPIKey: try c.decodeIfPresent(String.self, forKey: .debridAPIKey) ?? d.debridAPIKey,
            thermalThrottleEnabled: try c.decodeIfPresent(Bool.self, forKey: .thermalThrottleEnabled) ?? d.thermalThrottleEnabled,
            iCloudSyncEnabled: try c.decodeIfPresent(Bool.self, forKey: .iCloudSyncEnabled) ?? d.iCloudSyncEnabled,
            tagRules: try c.decodeIfPresent([TagRule].self, forKey: .tagRules) ?? d.tagRules,
            customCategories: try c.decodeIfPresent([String].self, forKey: .customCategories) ?? d.customCategories,
            showCompactColumns: try c.decodeIfPresent(Bool.self, forKey: .showCompactColumns) ?? d.showCompactColumns,
            torSOCKS5Port: try c.decodeIfPresent(UInt16.self, forKey: .torSOCKS5Port) ?? d.torSOCKS5Port,
            i2pHTTPProxyPort: try c.decodeIfPresent(UInt16.self, forKey: .i2pHTTPProxyPort) ?? d.i2pHTTPProxyPort,
            allowRESTLANAccess: try c.decodeIfPresent(Bool.self, forKey: .allowRESTLANAccess) ?? d.allowRESTLANAccess,
            requireTouchIDForSecrets: try c.decodeIfPresent(Bool.self, forKey: .requireTouchIDForSecrets) ?? d.requireTouchIDForSecrets,
            categoryTemplates: try c.decodeIfPresent([CategoryTemplate].self, forKey: .categoryTemplates) ?? d.categoryTemplates,
            geoIPDatabasePath: try c.decodeIfPresent(String.self, forKey: .geoIPDatabasePath) ?? d.geoIPDatabasePath,
            useTableViewMode: try c.decodeIfPresent(Bool.self, forKey: .useTableViewMode) ?? d.useTableViewMode,
            showPeersColumn: try c.decodeIfPresent(Bool.self, forKey: .showPeersColumn) ?? d.showPeersColumn,
            showRatioColumn: try c.decodeIfPresent(Bool.self, forKey: .showRatioColumn) ?? d.showRatioColumn,
            showETAColumn: try c.decodeIfPresent(Bool.self, forKey: .showETAColumn) ?? d.showETAColumn,
            enableActiveHolepunchInit: try c.decodeIfPresent(Bool.self, forKey: .enableActiveHolepunchInit) ?? d.enableActiveHolepunchInit,
            enableSpotlightIndexing: try c.decodeIfPresent(Bool.self, forKey: .enableSpotlightIndexing) ?? d.enableSpotlightIndexing,
            enableInteractiveNotifications: try c.decodeIfPresent(Bool.self, forKey: .enableInteractiveNotifications) ?? d.enableInteractiveNotifications,
            remoteDaemonURL: try c.decodeIfPresent(String.self, forKey: .remoteDaemonURL) ?? d.remoteDaemonURL,
            remoteDaemonToken: try c.decodeIfPresent(String.self, forKey: .remoteDaemonToken) ?? d.remoteDaemonToken,
            remoteDaemonProfiles: try c.decodeIfPresent([RemoteDaemonProfile].self, forKey: .remoteDaemonProfiles) ?? d.remoteDaemonProfiles,
            liquidGlass: try c.decodeIfPresent(LiquidGlassConfig.self, forKey: .liquidGlass) ?? d.liquidGlass,
            theme: try c.decodeIfPresent(ThemeConfig.self, forKey: .theme) ?? d.theme
        )
    }

    public func isTurtleScheduleActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard turtleScheduleEnabled else { return false }
        let weekday = calendar.component(.weekday, from: date)
        if !turtleScheduleDays.contains(weekday) { return false }
        let hour = calendar.component(.hour, from: date)
        if turtleScheduleStartHour <= turtleScheduleEndHour {
            return hour >= turtleScheduleStartHour && hour < turtleScheduleEndHour
        } else {
            // Overnight window (e.g. 22 -> 07)
            return hour >= turtleScheduleStartHour || hour < turtleScheduleEndHour
        }
    }

    public func effectiveLimits(at date: Date = Date(), lowPowerMode: Bool = false) -> (download: Int64, upload: Int64) {
        let turtleActive = turtleModeEnabled || isTurtleScheduleActive(at: date) || (throttleOnLowPowerMode && lowPowerMode)
        if turtleActive {
            return (turtleDownloadLimitBytesPerSec, turtleUploadLimitBytesPerSec)
        }
        return (globalDownloadLimitBytesPerSec, globalUploadLimitBytesPerSec)
    }

    /// True when only visual/UI layout preferences differ (theme, glass, columns, view mode).
    /// Used to debounce disk writes and avoid churning backups, Keychain, or network listeners.
    public func isVisualOnlyChange(comparedTo other: EngineSettings) -> Bool {
        var a = self
        let b = other
        a.theme = b.theme
        a.liquidGlass = b.liquidGlass
        a.showCompactColumns = b.showCompactColumns
        a.useTableViewMode = b.useTableViewMode
        a.showPeersColumn = b.showPeersColumn
        a.showRatioColumn = b.showRatioColumn
        a.showETAColumn = b.showETAColumn
        return a == b
    }

    /// True when rate limits, Turtle mode, schedule, or low-power throttling settings changed.
    public func requiresRateLimitUpdate(comparedTo other: EngineSettings) -> Bool {
        globalDownloadLimitBytesPerSec != other.globalDownloadLimitBytesPerSec
            || globalUploadLimitBytesPerSec != other.globalUploadLimitBytesPerSec
            || turtleModeEnabled != other.turtleModeEnabled
            || turtleDownloadLimitBytesPerSec != other.turtleDownloadLimitBytesPerSec
            || turtleUploadLimitBytesPerSec != other.turtleUploadLimitBytesPerSec
            || turtleScheduleEnabled != other.turtleScheduleEnabled
            || turtleScheduleStartHour != other.turtleScheduleStartHour
            || turtleScheduleEndHour != other.turtleScheduleEndHour
            || turtleScheduleDays != other.turtleScheduleDays
            || throttleOnLowPowerMode != other.throttleOnLowPowerMode
    }
}

public struct AddTorrentOptions: Sendable {
    public var destinationDirectory: URL
    public var startPaused: Bool
    public var category: String
    public var filePriorities: [FilePriority]?
    public var strategy: PieceSelectionStrategy

    public init(
        destinationDirectory: URL,
        startPaused: Bool = false,
        category: String = "General",
        filePriorities: [FilePriority]? = nil,
        strategy: PieceSelectionStrategy = .rarestFirst
    ) {
        self.destinationDirectory = destinationDirectory
        self.startPaused = startPaused
        self.category = category
        self.filePriorities = filePriorities
        self.strategy = strategy
    }
}
