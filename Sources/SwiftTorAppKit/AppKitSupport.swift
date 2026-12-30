import AppKit
import QuartzCore
import Foundation
import TorrentCore
import TorrentEngine

// MARK: - Formatting Helpers (Zero SwiftUI dependency)

@MainActor
enum AppKitFormat {
    private static let fileFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let binaryFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .binary
        return f
    }()

    static func bytes(_ count: Int64) -> String {
        if count <= 0 { return "0 B" }
        return fileFormatter.string(fromByteCount: count)
    }

    static func speed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec <= 0 { return "0 KB/s" }
        return "\(binaryFormatter.string(fromByteCount: bytesPerSec))/s"
    }

    static func compactSpeed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec < 1024 { return "\(max(0, bytesPerSec)) B/s" }
        let kb = Double(bytesPerSec) / 1024.0
        if kb < 1024 { return String(format: "%.0f K/s", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f M/s", mb) }
        return String(format: "%.2f G/s", mb / 1024.0)
    }

    static func eta(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "∞" }
        let total = Int(seconds)
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 { return "\(mins)m \(secs)s" }
        let hours = mins / 60
        let remMins = mins % 60
        if hours < 48 { return "\(hours)h \(remMins)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }

    static func ratio(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", min(100, max(0, value * 100)))
    }
}

enum AppKitPlatform {
    static var buildChannelLabel: String {
        if let minOS = Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String {
            if minOS.hasPrefix("26") { return "macOS 26 • AppKit" }
            if minOS.hasPrefix("15") { return "macOS 15 • AppKit" }
            return "macOS \(minOS) • AppKit"
        }
        return "AppKit"
    }

    static var isMacOS26OrNewer: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    static func hexString(from color: NSColor) -> String {
        guard let srgb = color.usingColorSpace(.sRGB) else { return "" }
        let r = Int((min(1.0, max(0.0, srgb.redComponent)) * 255.0).rounded())
        let g = Int((min(1.0, max(0.0, srgb.greenComponent)) * 255.0).rounded())
        let b = Int((min(1.0, max(0.0, srgb.blueComponent)) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    static func safeImage(_ systemName: String, description: String? = nil) -> NSImage {
        NSImage(systemSymbolName: systemName, accessibilityDescription: description) ?? NSImage()
    }

    /// Safely converts a user-entered KB/s string to non-negative bytes/sec without Int64 overflow.
    static func parseKBpsToBytes(_ text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        guard let kb = Int64(trimmed), kb >= 0 else { return nil }
        let (bytes, overflow) = kb.multipliedReportingOverflow(by: 1024)
        return overflow ? Int64.max : bytes
    }

    /// Parses a positive integer KB/s string (returning `nil` for 0, empty, or invalid).
    static func parseOptionalPositiveKBps(_ text: String) -> Int64? {
        guard let bytes = parseKBpsToBytes(text), bytes > 0 else { return nil }
        return bytes
    }

    /// Styles a native bezel button with theme-matched foreground text for guaranteed contrast across all 9 themes.
    @MainActor
    static func styleButton(_ button: NSButton, title: String? = nil, color: NSColor? = nil, fontSize: CGFloat = 11, weight: NSFont.Weight = .regular) {
        let label = title ?? button.title
        if button.title != label { button.title = label }
        let fg = color ?? AppKitTheme.color(AppKitTheme.effectivePalette.primaryText)
        button.attributedTitle = NSAttributedString(
            string: label,
            attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: fg]
        )
    }

    /// Safely loads an image/symbol tinted with the active palette.
    @MainActor
    static func tintedIcon(_ systemName: String, color: NSColor, description: String? = nil) -> NSImageView {
        let iv = NSImageView(image: safeImage(systemName, description: description))
        iv.contentTintColor = color
        return iv
    }
}

enum AppKitGlassTarget {
    case wholeApp, sidebar, toolbar, torrentList, inspector, speedPill, menuBar, sheetsAndPanels
}

// MARK: - Shared Theme & Contrast Runtime (Zero SwiftUI dependency)

@MainActor
enum AppKitTheme {
    private struct ThemeCacheKey: Equatable {
        let theme: AppTheme
        let contrast: ContrastMode
        let boostStep: Int
        let followSystemContrast: Bool
        let customAccentHex: String
        let systemIsDark: Bool
        let systemHighContrast: Bool
    }

    private(set) static var current = ThemeConfig()
    private static var lastKey: ThemeCacheKey?
    private static var cachedPalette: ThemePalette?

    static var systemIsDark: Bool {
        let eff = NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
        return eff.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static var systemHighContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private static func makeKey(for config: ThemeConfig, sysDark: Bool, sysHC: Bool) -> ThemeCacheKey {
        ThemeCacheKey(
            theme: config.theme,
            contrast: config.contrast,
            boostStep: Int((config.contrastBoost * 100).rounded()),
            followSystemContrast: config.followSystemContrast,
            customAccentHex: config.customAccentHex,
            systemIsDark: sysDark,
            systemHighContrast: sysHC
        )
    }

    static var effectivePalette: ThemePalette {
        let sysDark = current.theme.isDark ?? systemIsDark
        let sysHC = systemHighContrast
        let key = makeKey(for: current, sysDark: sysDark, sysHC: sysHC)
        if key == lastKey, let cachedPalette {
            return cachedPalette
        }
        let resolved = current.resolvedPalette(systemIsDark: sysDark, systemHighContrast: sysHC)
        lastKey = key
        cachedPalette = resolved
        return resolved
    }

    static func color(_ rgb: ThemeRGB) -> NSColor {
        NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: rgb.a)
    }

    /// Returns a fast equality key so views only redraw when theme or system contrast actually changed.
    static var renderSignature: Int {
        var h = Hasher()
        h.combine(current.theme)
        h.combine(current.contrast)
        h.combine(Int((current.contrastBoost * 100).rounded()))
        h.combine(current.followSystemContrast)
        h.combine(current.customAccentHex)
        h.combine(systemIsDark)
        h.combine(systemHighContrast)
        return h.finalize()
    }

    static func apply(config: ThemeConfig, windows: [NSWindow?] = []) {
        current = config
        // Update NSApp.appearance BEFORE reading systemIsDark so switching back to .system
        // from a fixed dark/light theme resolves the real OS appearance immediately.
        if let isDark = config.theme.isDark {
            let target = NSAppearance(named: isDark ? .darkAqua : .aqua)
            if NSApp.appearance?.name != target?.name {
                NSApp.appearance = target
            }
        } else if NSApp.appearance != nil {
            NSApp.appearance = nil
        }

        let sysDark: Bool
        if let fixed = config.theme.isDark {
            sysDark = fixed
        } else {
            sysDark = (NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        let sysHC = systemHighContrast
        let key = makeKey(for: config, sysDark: sysDark, sysHC: sysHC)
        let keyChanged = (key != lastKey)
        if keyChanged {
            lastKey = key
            cachedPalette = config.resolvedPalette(systemIsDark: sysDark, systemHighContrast: sysHC)
        }
        guard keyChanged || !windows.isEmpty else { return }

        let palette = cachedPalette ?? config.resolvedPalette(systemIsDark: sysDark, systemHighContrast: sysHC)
        let bg = color(palette.windowBackground)
        let isCustomTheme = config.theme != .system
        let sep: NSTitlebarSeparatorStyle = isCustomTheme ? .line : .automatic
        let targets = windows.isEmpty ? NSApp.windows : windows.compactMap { $0 }
        for w in targets {
            let cls = w.className
            if cls.contains("StatusBar") || cls.contains("StatusItem") || cls.contains("Popover") || cls.contains("Menu") {
                continue
            }
            guard w.styleMask.contains(.titled), (w.level == .normal || w.level == .floating || w.isSheet) else {
                continue
            }
            if let fixed = config.theme.isDark {
                let targetApp = NSAppearance(named: fixed ? .darkAqua : .aqua)
                if w.appearance?.name != targetApp?.name { w.appearance = targetApp }
            } else if w.appearance != nil {
                w.appearance = nil
            }
            if w.backgroundColor != bg { w.backgroundColor = bg }
            if w.titlebarAppearsTransparent != isCustomTheme { w.titlebarAppearsTransparent = isCustomTheme }
            if w.titlebarSeparatorStyle != sep { w.titlebarSeparatorStyle = sep }
        }
    }
}

// MARK: - Refined Reusable Controls

/// Sleek rounded capsule progress bar matching SwiftUI's linear tinted progress style.
@MainActor
final class AppKitProgressBar: NSView {
    var progress: Double = 0 {
        didSet {
            let clamped = min(1.0, max(0.0, progress))
            if abs(clamped - _clamped) > 0.001 {
                _clamped = clamped
                needsDisplay = true
            }
        }
    }
    var tintColor: NSColor = AppKitTheme.color(AppKitTheme.effectivePalette.download) {
        didSet {
            if tintColor != oldValue { needsDisplay = true }
        }
    }
    private var _clamped: Double = 0
    private let barHeight: CGFloat

    init(height: CGFloat = 5) {
        self.barHeight = height
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func refreshTheme() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let p = AppKitTheme.effectivePalette
        let r = bounds.height / 2
        let trackPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.addPath(trackPath)
        ctx.setFillColor(AppKitTheme.color(p.progressTrack).cgColor)
        ctx.fillPath()

        guard _clamped > 0.002 else { return }
        let fillW = max(bounds.height, bounds.width * CGFloat(_clamped))
        let fillRect = CGRect(x: 0, y: 0, width: min(bounds.width, fillW), height: bounds.height)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.addPath(fillPath)
        ctx.setFillColor(tintColor.cgColor)
        ctx.fillPath()
    }
}

/// Compact rounded capsule pill badge (`Private`, `Seq`, `Category`, log `INFO`/`WARN`/`ERROR`).
@MainActor
final class AppKitBadgePill: NSView {
    private let label = NSTextField(labelWithString: "")
    private var lastText: String?
    private var lastColor: NSColor?
    private var lastTextColor: NSColor?
    private var lastBoost: Double = -1

    init(text: String = "", color: NSColor = AppKitTheme.color(AppKitTheme.effectivePalette.secondaryText), fontSize: CGFloat = 9.5, weight: NSFont.Weight = .semibold) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        label.font = .systemFont(ofSize: fontSize, weight: weight)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        configure(text: text, color: color)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    func configure(text: String, color: NSColor, textColor: NSColor? = nil) {
        let resolvedTextColor = textColor ?? color
        let boost = AppKitTheme.current.effectiveBoost(systemHighContrast: AppKitTheme.systemHighContrast)
        if lastText == text && lastColor == color && lastTextColor == resolvedTextColor && abs(lastBoost - boost) < 0.001 {
            return
        }
        lastText = text
        lastColor = color
        lastTextColor = resolvedTextColor
        lastBoost = boost
        label.stringValue = text
        label.textColor = resolvedTextColor
        layer?.backgroundColor = color.withAlphaComponent(0.15 + 0.14 * boost).cgColor
        layer?.borderWidth = boost > 0.25 ? CGFloat(0.75 + 0.5 * boost) : 0
        layer?.borderColor = color.withAlphaComponent(0.35 + 0.45 * boost).cgColor
        isHidden = text.isEmpty
    }
}

/// Small colored rounded-square swatch for piece-heatmap legends.
@MainActor
final class AppKitColorSwatch: NSView {
    init(color: NSColor, size: CGFloat = 10) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 2.5
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = color.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func setColor(_ color: NSColor) {
        layer?.backgroundColor = color.cgColor
    }
}

/// Flipped `NSClipView` so scroll-view documents always anchor cleanly at the TOP instead of the bottom.
@MainActor
final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}

/// Non-interactive solid themed AppKit background (Liquid Glass intentionally removed from AppKit build).
@MainActor
final class AppKitGlassBackdropView: NSView {
    private let target: AppKitGlassTarget
    private var lastThemeSig = 0

    init(target: AppKitGlassTarget, cornerRadius: CGFloat = 0, fadeBackingFromZero: Bool = false) {
        self.target = target
        _ = fadeBackingFromZero
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = cornerRadius > 0
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastThemeSig = 0
        updateColors()
    }

    private func updateColors() {
        let sig = AppKitTheme.renderSignature
        if sig == lastThemeSig { return }
        lastThemeSig = sig
        let p = AppKitTheme.effectivePalette
        let isCustom = AppKitTheme.current.theme != .system
        switch target {
        case .sidebar:
            layer?.backgroundColor = isCustom ? AppKitTheme.color(p.sidebarBackground).cgColor : NSColor.clear.cgColor
        case .speedPill:
            layer?.backgroundColor = AppKitTheme.color(p.elevatedBackground).cgColor
        default:
            layer?.backgroundColor = AppKitTheme.color(p.windowBackground).cgColor
        }
        if let r = layer?.cornerRadius, r > 0 {
            layer?.borderWidth = CGFloat(p.borderWidth)
            layer?.borderColor = AppKitTheme.color(p.border).cgColor
        }
    }

    func applyTheme(_ config: ThemeConfig) {
        _ = config
        updateColors()
    }
}

/// Rounded solid native card container with theme- and contrast-aware border.
@MainActor
final class AppKitCardView: NSView {
    let contentView = NSView()
    private var lastThemeSig = 0

    init(target: AppKitGlassTarget = .inspector, cornerRadius: CGFloat = 10, padding: CGFloat = 12) {
        _ = target
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: topAnchor, constant: padding),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding)
        ])
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastThemeSig = 0
        updateColors()
    }

    private func updateColors() {
        let sig = AppKitTheme.renderSignature
        if sig == lastThemeSig { return }
        lastThemeSig = sig
        let p = AppKitTheme.effectivePalette
        layer?.backgroundColor = AppKitTheme.color(p.surfaceBackground).cgColor
        layer?.borderWidth = CGFloat(p.borderWidth)
        layer?.borderColor = AppKitTheme.color(p.border).cgColor
    }

    func applyTheme(_ config: ThemeConfig) {
        _ = config
        updateColors()
    }
}

// MARK: - CoreGraphics Charts & Heatmap (Smooth Catmull-Rom + Gridlines)

@MainActor
final class SpeedSparklineView: NSView {
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private var samples: [SpeedSample] = []
    private let showPeakAxis: Bool
    private var lastThemeSig = 0

    init(showPeakAxis: Bool = false) {
        self.showPeakAxis = showPeakAxis
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastThemeSig = 0
        needsDisplay = true
    }

    func update(samples: [SpeedSample]) {
        let sig = AppKitTheme.renderSignature
        let themeChanged = (sig != lastThemeSig)
        guard themeChanged || samples != self.samples else { return }
        lastThemeSig = sig
        self.samples = samples
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let p = AppKitTheme.effectivePalette
        let dlColor = AppKitTheme.color(p.download)
        let ulColor = AppKitTheme.color(p.upload)
        let gridColor = AppKitTheme.color(p.border)
        let axisColor = AppKitTheme.color(p.secondaryText)
        ctx.clear(bounds)
        let padX: CGFloat = 2
        let padY: CGFloat = 4
        let padTop: CGFloat = showPeakAxis ? 14 : 4
        let w = max(1, bounds.width - padX * 2)
        let h = max(1, bounds.height - padY - padTop)

        // Subtle horizontal guide lines
        ctx.saveGState()
        ctx.setStrokeColor(gridColor.cgColor)
        ctx.setLineWidth(0.75)
        ctx.setLineDash(phase: 0, lengths: [3, 3])
        for frac in [0.0, 0.5, 1.0] {
            let y = padY + h * CGFloat(frac)
            ctx.move(to: CGPoint(x: padX, y: y))
            ctx.addLine(to: CGPoint(x: bounds.width - padX, y: y))
        }
        ctx.strokePath()
        ctx.restoreGState()

        guard samples.count >= 2 else { return }
        let maxVal = max(1024.0, samples.reduce(0.0) { max($0, Double(max($1.downloadRate, $1.uploadRate))) })
        if showPeakAxis {
            let peakKB = Int((maxVal / 1024.0).rounded())
            let text = NSAttributedString(
                string: peakKB >= 1024 ? String(format: "%.1f MiB/s", Double(peakKB) / 1024.0) : "\(peakKB) KiB/s",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                    .foregroundColor: axisColor
                ]
            )
            text.draw(at: CGPoint(x: padX, y: bounds.height - 12))
        }

        let stepX = w / CGFloat(samples.count - 1)
        func pts(_ val: (SpeedSample) -> Int64) -> [CGPoint] {
            samples.enumerated().map { (i, s) in
                CGPoint(x: padX + CGFloat(i) * stepX, y: padY + CGFloat(Double(val(s)) / maxVal) * h)
            }
        }

        func smoothPath(_ p: [CGPoint]) -> CGMutablePath {
            let path = CGMutablePath()
            path.move(to: p[0])
            guard p.count > 1 else { return path }
            for i in 0..<(p.count - 1) {
                let p0 = i > 0 ? p[i - 1] : p[i]
                let p1 = p[i]
                let p2 = p[i + 1]
                let p3 = i + 2 < p.count ? p[i + 2] : p2
                let cp1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: max(padY, min(padY + h, p1.y + (p2.y - p0.y) / 6)))
                let cp2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: max(padY, min(padY + h, p2.y - (p3.y - p1.y) / 6)))
                path.addCurve(to: p2, control1: cp1, control2: cp2)
            }
            return path
        }

        let downPts = pts(\.downloadRate)
        let downPath = smoothPath(downPts)
        if let first = downPts.first, let last = downPts.last, let fill = downPath.mutableCopy() {
            fill.addLine(to: CGPoint(x: last.x, y: padY))
            fill.addLine(to: CGPoint(x: first.x, y: padY))
            fill.closeSubpath()
            ctx.saveGState()
            ctx.addPath(fill)
            ctx.clip()
            if let grad = CGGradient(
                colorsSpace: Self.rgbColorSpace,
                colors: [dlColor.withAlphaComponent(0.28).cgColor, dlColor.withAlphaComponent(0.02).cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: padY + h), end: CGPoint(x: 0, y: padY), options: [])
            }
            ctx.restoreGState()
        }

        ctx.addPath(downPath)
        ctx.setStrokeColor(dlColor.cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.strokePath()

        let upPath = smoothPath(pts(\.uploadRate))
        ctx.addPath(upPath)
        ctx.setStrokeColor(ulColor.cgColor)
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

@MainActor
final class BandwidthBarChartView: NSView {
    private var points: [DailyBandwidthPoint] = []
    private var lastThemeSig = 0

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastThemeSig = 0
        needsDisplay = true
    }

    func update(points: [DailyBandwidthPoint]) {
        let sig = AppKitTheme.renderSignature
        let themeChanged = (sig != lastThemeSig)
        guard themeChanged || points != self.points else { return }
        lastThemeSig = sig
        self.points = points
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let padBottom: CGFloat = 18
        let padTop: CGFloat = 14
        let h = max(1, bounds.height - padBottom - padTop)

        let p = AppKitTheme.effectivePalette
        let dlColor = AppKitTheme.color(p.download)
        let ulColor = AppKitTheme.color(p.upload)
        ctx.setStrokeColor(AppKitTheme.color(p.border).cgColor)
        ctx.setLineWidth(0.75)
        for frac in [0.0, 0.5, 1.0] {
            let y = padBottom + h * CGFloat(frac)
            ctx.move(to: CGPoint(x: 4, y: y))
            ctx.addLine(to: CGPoint(x: bounds.width - 4, y: y))
        }
        ctx.strokePath()

        guard !points.isEmpty else { return }
        let maxBytes = max(1_048_576.0, points.reduce(0.0) { max($0, Double(max($1.downloaded, $1.uploaded))) })
        let peakMB = Int((maxBytes / 1_048_576.0).rounded())
        NSAttributedString(
            string: "\(peakMB) MB",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular), .foregroundColor: AppKitTheme.color(p.secondaryText)]
        ).draw(at: CGPoint(x: 4, y: bounds.height - 12))

        let groupW = (bounds.width - 8) / CGFloat(points.count)
        let barW = max(3, min(14, (groupW - 6) / 2))
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular),
            .foregroundColor: AppKitTheme.color(p.secondaryText)
        ]

        for (i, pt) in points.enumerated() {
            let baseX = 4 + CGFloat(i) * groupW + (groupW - barW * 2 - 2) / 2
            let dlH = max(pt.downloaded > 0 ? 2 : 0, CGFloat(Double(pt.downloaded) / maxBytes) * h)
            let ulH = max(pt.uploaded > 0 ? 2 : 0, CGFloat(Double(pt.uploaded) / maxBytes) * h)

            if dlH > 0 {
                let p = CGPath(roundedRect: CGRect(x: baseX, y: padBottom, width: barW, height: dlH), cornerWidth: 2, cornerHeight: 2, transform: nil)
                ctx.addPath(p); ctx.setFillColor(dlColor.cgColor); ctx.fillPath()
            }
            if ulH > 0 {
                let p = CGPath(roundedRect: CGRect(x: baseX + barW + 2, y: padBottom, width: barW, height: ulH), cornerWidth: 2, cornerHeight: 2, transform: nil)
                ctx.addPath(p); ctx.setFillColor(ulColor.cgColor); ctx.fillPath()
            }
            if points.count <= 14 || i % max(1, points.count / 8) == 0 {
                NSAttributedString(string: String(pt.dayKey.suffix(5)), attributes: labelAttrs).draw(at: CGPoint(x: baseX, y: 2))
            }
        }
    }
}

/// Batched 4-CGPath CoreGraphics piece heatmap (single raster fill per state).
@MainActor
final class PieceHeatmapView: NSView {
    private var states: [PieceCellState] = []
    private var lastThemeSig = 0
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lastThemeSig = 0
        needsDisplay = true
    }

    func update(states: [PieceCellState]) {
        let sig = AppKitTheme.renderSignature
        let themeChanged = (sig != lastThemeSig)
        guard themeChanged || states != self.states else { return }
        lastThemeSig = sig
        self.states = states
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 1, bounds.height > 1, let ctx = NSGraphicsContext.current?.cgContext, !states.isEmpty else { return }
        ctx.clear(bounds)
        let total = states.count
        let gap: CGFloat = 1.5
        let targetCell: CGFloat = total > 2000 ? 6 : 10
        let cols = max(1, Int(bounds.width / (targetCell + gap)))
        let rows = (total + cols - 1) / cols
        let cellW = max(1, (bounds.width - CGFloat(cols - 1) * gap) / CGFloat(cols))
        let cellH = max(1, min(14, (bounds.height - CGFloat(max(0, rows - 1)) * gap) / CGFloat(max(1, rows))))

        let completePath = CGMutablePath()
        let inProgPath = CGMutablePath()
        let missingPath = CGMutablePath()
        let skippedPath = CGMutablePath()

        let useFastRect = (cellW < 4 || cellH < 4 || total > 4000)
        for i in 0..<total {
            let rect = CGRect(x: CGFloat(i % cols) * (cellW + gap), y: CGFloat(i / cols) * (cellH + gap), width: cellW, height: cellH)
            let dest: CGMutablePath = switch states[i] {
            case .complete: completePath
            case .inProgress: inProgPath
            case .missing: missingPath
            case .skipped: skippedPath
            }
            if useFastRect {
                dest.addRect(rect)
            } else {
                dest.addRoundedRect(in: rect, cornerWidth: 1.5, cornerHeight: 1.5)
            }
        }

        let pal = AppKitTheme.effectivePalette
        let trackColor = AppKitTheme.color(pal.progressTrack)
        ctx.addPath(skippedPath); ctx.setFillColor(trackColor.withAlphaComponent(0.45).cgColor); ctx.fillPath()
        ctx.addPath(missingPath); ctx.setFillColor(trackColor.cgColor); ctx.fillPath()
        ctx.addPath(inProgPath); ctx.setFillColor(AppKitTheme.color(pal.warning).cgColor); ctx.fillPath()
        ctx.addPath(completePath); ctx.setFillColor(AppKitTheme.color(pal.upload).cgColor); ctx.fillPath()
    }
}
