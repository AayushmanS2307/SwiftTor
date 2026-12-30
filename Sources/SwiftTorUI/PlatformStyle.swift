import SwiftUI
import AppKit
import Foundation
import TorrentEngine

/// Adaptive styling layer providing customizable macOS 26 Liquid Glass enhancements
/// (Frosted/Clear style, intensity, whole-app or per-region toggles) while respecting
/// `Reduce Transparency`, `Increase Contrast`, and macOS 15 material fallbacks.
public enum PlatformStyle {
    public static var buildChannelLabel: String {
        if let minOS = Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String {
            if minOS.hasPrefix("26") { return "macOS 26" }
            if minOS.hasPrefix("15") { return "macOS 15" }
            return "macOS \(minOS)"
        }
        #if SWIFTTOR_MACOS26
        return "macOS 26"
        #elseif SWIFTTOR_MACOS15
        return "macOS 15"
        #else
        if #available(macOS 26.0, *) { return "macOS 26+" }
        return "macOS 15+"
        #endif
    }

    /// True when the host app bundle specifically targets macOS 26+ (Tahoe build).
    public static var isMacOS26Build: Bool {
        if let minOS = Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String {
            if let major = Int(minOS.split(separator: ".").first ?? "0") {
                return major >= 26
            }
        }
        #if SWIFTTOR_MACOS26
        return true
        #else
        return false
        #endif
    }

    public static var isMacOS26OrNewer: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    /// Only activate customizable Liquid Glass controls/styles on the macOS 26 build running on macOS 26+.
    public static var supportsLiquidGlassCustomization: Bool {
        isMacOS26Build && isMacOS26OrNewer
    }
}

public enum LiquidGlassTarget: Sendable {
    case wholeApp
    case sidebar
    case toolbar
    case torrentList
    case inspector
    case speedPill
    case menuBar
    case sheetsAndPanels
}

private struct LiquidGlassConfigKey: EnvironmentKey {
    static let defaultValue = LiquidGlassConfig()
}

private struct ThemeConfigKey: EnvironmentKey {
    static let defaultValue = ThemeConfig()
}

public extension EnvironmentValues {
    var liquidGlassConfig: LiquidGlassConfig {
        get { self[LiquidGlassConfigKey.self] }
        set { self[LiquidGlassConfigKey.self] = newValue }
    }

    var themeConfig: ThemeConfig {
        get { self[ThemeConfigKey.self] }
        set { self[ThemeConfigKey.self] = newValue }
    }
}

public extension ThemeRGB {
    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

public extension ThemeConfig {
    var preferredColorScheme: ColorScheme? {
        guard let isDark = theme.isDark else { return nil }
        return isDark ? .dark : .light
    }

    func resolvedPalette(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> ThemePalette {
        let isDark = theme.isDark ?? (colorScheme == .dark)
        let high = (contrast == .increased)
        return resolvedPalette(systemIsDark: isDark, systemHighContrast: high)
    }

    var resolvedAccentOverride: Color? {
        if let custom = LiquidGlassConfig.parseTintHex(customAccentHex) {
            return custom
        }
        guard theme != .system else { return nil }
        return theme.basePalette(systemIsDark: theme.isDark ?? true).accent.swiftUIColor
    }

    /// Contrast-tuned status/text colors for the active theme; preserves native semantic colors for `.system`.
    internal func statusColors(colorScheme: ColorScheme, contrast: ColorSchemeContrast) -> ResolvedThemeColors {
        guard theme != .system else {
            return ResolvedThemeColors(
                download: .blue,
                upload: .green,
                warning: .orange,
                error: .red,
                secondary: .secondary,
                accent: .accentColor,
                progressTrack: Color.secondary.opacity(0.25),
                skippedTrack: Color.secondary.opacity(0.08)
            )
        }
        let palette = resolvedPalette(colorScheme: colorScheme, contrast: contrast)
        return ResolvedThemeColors(
            download: palette.download.swiftUIColor,
            upload: palette.upload.swiftUIColor,
            warning: palette.warning.swiftUIColor,
            error: palette.error.swiftUIColor,
            secondary: palette.secondaryText.swiftUIColor,
            accent: palette.accent.swiftUIColor,
            progressTrack: palette.progressTrack.swiftUIColor,
            skippedTrack: palette.progressTrack.swiftUIColor.opacity(0.35)
        )
    }
}

/// Resolved semantic colors obeying custom themes (e.g. Paper, Solarized Light, OLED Black)
/// while keeping native macOS system colors when `AppTheme.system` is active.
struct ResolvedThemeColors {
    let download: Color
    let upload: Color
    let warning: Color
    let error: Color
    let secondary: Color
    let accent: Color
    let progressTrack: Color
    let skippedTrack: Color
}

public extension LiquidGlassConfig {
    /// Parses a `#RRGGBB` hex string (normalized via `normalizeHex`) into an sRGB SwiftUI `Color`.
    static func parseTintHex(_ hex: String) -> Color? {
        let normalized = normalizeHex(hex)
        guard normalized.count == 7, normalized.hasPrefix("#"),
              let rgb = UInt32(normalized.dropFirst(), radix: 16) else {
            return nil
        }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    /// Converts a SwiftUI `Color` into uppercase `#RRGGBB` sRGB hex (or `""` if unconvertible).
    static func hexString(from color: Color) -> String {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return "" }
        let r = Int((min(1.0, max(0.0, srgb.redComponent)) * 255.0).rounded())
        let g = Int((min(1.0, max(0.0, srgb.greenComponent)) * 255.0).rounded())
        let b = Int((min(1.0, max(0.0, srgb.blueComponent)) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Resolved tint color: custom parsed `tintHex` when valid, otherwise system `Color.accentColor`.
    var resolvedTintColor: Color {
        Self.parseTintHex(tintHex) ?? Color.accentColor
    }

    func isActive(for target: LiquidGlassTarget) -> Bool {
        guard enabled, intensity > 0.01 else { return false }
        if wholeApp { return true }
        return switch target {
        case .wholeApp: wholeApp
        case .sidebar: sidebar
        case .toolbar: toolbar
        case .torrentList: torrentList
        case .inspector: inspector
        case .speedPill: speedPill
        case .menuBar: menuBar
        case .sheetsAndPanels: sheetsAndPanels
        }
    }
}

/// Groups neighboring glass surfaces on macOS 26+ so Liquid Glass blends and morphs smoothly.
/// Bypasses `GlassEffectContainer` completely when Liquid Glass is disabled (or for an inactive target)
/// so macOS 26/27 never leaves a live glass backdrop or refracted text artifact behind.
public struct AdaptiveGlassContainer<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.liquidGlassConfig) private var config
    private let spacing: CGFloat
    private let target: LiquidGlassTarget?
    private let content: Content

    public init(spacing: CGFloat = 10, target: LiquidGlassTarget? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.target = target
        self.content = content()
    }

    private var glassActive: Bool {
        guard PlatformStyle.supportsLiquidGlassCustomization,
              !reduceTransparency,
              contrast != .increased,
              config.enabled,
              config.intensity > 0.001 else {
            return false
        }
        guard let target else { return true }
        if config.wholeApp { return true }
        return switch target {
        case .wholeApp: config.wholeApp
        case .sidebar: config.sidebar
        case .toolbar: config.toolbar
        case .torrentList: config.torrentList
        case .inspector: config.inspector
        case .speedPill: config.speedPill
        case .menuBar: config.menuBar
        case .sheetsAndPanels: config.sheetsAndPanels
        }
    }

    public var body: some View {
        if #available(macOS 26.0, *), glassActive {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

/// Single equatable animation key collapsing 4 redundant `.animation(...)` modifiers into 1.
private struct GlassAnimKey: Equatable {
    let enabled: Bool
    let style: LiquidGlassStyle
    let tintHex: String
    let wholeApp: Bool

    init(_ config: LiquidGlassConfig) {
        self.enabled = config.enabled
        self.style = config.style
        self.tintHex = config.tintHex
        self.wholeApp = config.wholeApp
    }
}

/// Helper `NSView` that notifies whenever it attaches to or moves between windows
/// so window chrome / vibrancy hooks never miss lazy SwiftUI attachment.
private final class WindowAwareNSView: NSView {
    var onWindowChange: (@MainActor (NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let win = window
        let handler = onWindowChange
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                handler?(win)
            }
        }
    }
}

private struct TransparencyKey: Equatable {
    let translucent: Bool
    let transparentTitlebar: Bool
    let minimumAlpha: CGFloat
    let solidBackground: NSColor?
    let customThemeTitlebar: Bool
}

/// Helper that lets a macOS window become translucent when Liquid Glass is enabled
/// while preserving a non-zero background alpha so AppKit never turns clicks pass-through.
/// Defers switching `isOpaque` back to `true` until fade-out animations finish so OFF/ON
/// transitions never snap abruptly on frame 1. Skips redundant main-queue dispatches when unchanged.
private struct WindowTransparencyAccessor: NSViewRepresentable {
    let translucent: Bool
    let transparentTitlebar: Bool
    let minimumAlpha: CGFloat
    var solidBackground: NSColor? = nil
    var customThemeTitlebar: Bool = false

    @MainActor
    final class Coordinator {
        var settleTask: Task<Void, Never>?
        var lastKey: TransparencyKey?
        weak var lastWindow: NSWindow?
        var latestApply: (@MainActor (NSWindow?) -> Void)?
        deinit { settleTask?.cancel() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    private var key: TransparencyKey {
        TransparencyKey(
            translucent: translucent,
            transparentTitlebar: transparentTitlebar,
            minimumAlpha: minimumAlpha,
            solidBackground: solidBackground,
            customThemeTitlebar: customThemeTitlebar
        )
    }

    func makeNSView(context: Context) -> WindowAwareNSView {
        let view = WindowAwareNSView()
        let coordinator = context.coordinator
        coordinator.lastKey = key
        coordinator.latestApply = { [self] win in
            apply(to: win, coordinator: coordinator, immediate: true)
        }
        view.onWindowChange = { [weak coordinator] win in
            guard let coordinator, let win, coordinator.lastWindow !== win else { return }
            coordinator.lastWindow = win
            coordinator.latestApply?(win)
        }
        DispatchQueue.main.async {
            if let win = view.window {
                coordinator.lastWindow = win
                apply(to: win, coordinator: coordinator, immediate: true)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowAwareNSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.latestApply = { [self] win in
            apply(to: win, coordinator: coordinator, immediate: false)
        }
        let currentKey = key
        let windowChanged = (nsView.window != nil && coordinator.lastWindow !== nsView.window)
        guard coordinator.lastKey != currentKey || windowChanged else { return }
        coordinator.lastKey = currentKey
        if let win = nsView.window {
            coordinator.lastWindow = win
        }
        DispatchQueue.main.async {
            apply(to: nsView.window, coordinator: coordinator, immediate: windowChanged)
        }
    }

    @MainActor
    private func apply(to window: NSWindow?, coordinator: Coordinator, immediate: Bool) {
        guard let window else { return }
        coordinator.settleTask?.cancel()
        coordinator.settleTask = nil

        if translucent {
            let baseColor = solidBackground ?? .windowBackgroundColor
            let targetColor = baseColor.withAlphaComponent(max(0.06, minimumAlpha))
            if window.isOpaque { window.isOpaque = false }
            if window.backgroundColor != targetColor { window.backgroundColor = targetColor }
            if window.titlebarAppearsTransparent != transparentTitlebar {
                window.titlebarAppearsTransparent = transparentTitlebar
            }
            let targetSeparator: NSTitlebarSeparatorStyle = transparentTitlebar ? .none : .automatic
            if window.titlebarSeparatorStyle != targetSeparator {
                window.titlebarSeparatorStyle = targetSeparator
            }
            if !window.hasShadow { window.hasShadow = true }
        } else {
            let targetBg = solidBackground ?? .windowBackgroundColor
            let targetTitlebar = customThemeTitlebar
            let targetSeparator: NSTitlebarSeparatorStyle = customThemeTitlebar ? .none : .automatic
            let commitOpaque: @MainActor () -> Void = {
                if !window.isOpaque { window.isOpaque = true }
                if window.backgroundColor != targetBg {
                    window.backgroundColor = targetBg
                }
                if window.titlebarAppearsTransparent != targetTitlebar {
                    window.titlebarAppearsTransparent = targetTitlebar
                }
                if window.titlebarSeparatorStyle != targetSeparator {
                    window.titlebarSeparatorStyle = targetSeparator
                }
            }
            if immediate {
                commitOpaque()
            } else {
                // Match SwiftUI's ~0.22s ease-out fade so the solid backing completes before turning opaque.
                coordinator.settleTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(240))
                    guard !Task.isCancelled else { return }
                    commitOpaque()
                }
            }
        }
    }
}

/// Tagged subclass so we never hide our own custom backdrop when suppressing AppKit's
/// built-in opaque sidebar `NSVisualEffectView`.
private final class SwiftTorVibrancyView: NSVisualEffectView {}

/// Suppresses AppKit's default sidebar `NSVisualEffectView` (inside `NSSplitView`) when
/// custom Liquid Glass or a custom theme is enabled on the sidebar so Clear/Tint/Theme show cleanly.
private struct SidebarChromeSuppressor: NSViewRepresentable {
    let targetAlpha: CGFloat

    @MainActor
    final class Coordinator {
        var lastAlpha: CGFloat?
        weak var lastWindow: NSWindow?
        var reapply: (@MainActor (NSView, Bool) -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WindowAwareNSView {
        let view = WindowAwareNSView()
        let coordinator = context.coordinator
        coordinator.lastAlpha = targetAlpha
        coordinator.reapply = { [self] anchor, animated in
            apply(from: anchor, animated: animated)
        }
        view.onWindowChange = { [weak coordinator, weak view] win in
            guard let coordinator, let view, win != nil else { return }
            coordinator.lastWindow = win
            coordinator.reapply?(view, false)
        }
        DispatchQueue.main.async {
            if let win = view.window { coordinator.lastWindow = win }
            apply(from: view, animated: false)
        }
        return view
    }

    func updateNSView(_ nsView: WindowAwareNSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.reapply = { [self] anchor, animated in
            apply(from: anchor, animated: animated)
        }
        let windowChanged = (nsView.window != nil && coordinator.lastWindow !== nsView.window)
        if !windowChanged, let prev = coordinator.lastAlpha, abs(prev - targetAlpha) <= 0.005 {
            return
        }
        coordinator.lastAlpha = targetAlpha
        if let win = nsView.window { coordinator.lastWindow = win }
        DispatchQueue.main.async {
            apply(from: nsView, animated: !windowChanged)
        }
    }

    @MainActor
    private func apply(from anchor: NSView, animated: Bool) {
        var targets: [NSVisualEffectView] = []
        var cursor: NSView? = anchor.superview
        while let current = cursor {
            if current is NSSplitView { break }
            for sub in current.subviews {
                if let fx = sub as? NSVisualEffectView, !(fx is SwiftTorVibrancyView) {
                    targets.append(fx)
                }
            }
            if let fx = current as? NSVisualEffectView, !(fx is SwiftTorVibrancyView) {
                targets.append(fx)
            }
            cursor = current.superview
        }
        let clamped = min(1.0, max(0.0, targetAlpha))
        let needsAnim = animated && targets.contains { abs($0.alphaValue - clamped) > 0.08 }
        if needsAnim {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for fx in targets where abs(fx.alphaValue - clamped) > 0.01 {
                    fx.animator().alphaValue = clamped
                }
            }
        } else {
            for fx in targets where abs(fx.alphaValue - clamped) > 0.005 {
                fx.alphaValue = clamped
            }
        }
    }
}

/// Reads the live titlebar/toolbar height and re-measures on window resize or fullscreen transitions
/// so a standalone Toolbar Liquid Glass strip always aligns with the transparent `NSToolbar`.
private struct TitlebarHeightReader: NSViewRepresentable {
    @Binding var height: CGFloat

    @MainActor
    final class Coordinator {
        weak var observedWindow: NSWindow?
        var observers: [NSObjectProtocol] = []
        var isDismantled = false

        func attach(to window: NSWindow, onChange: @escaping @MainActor () -> Void) {
            guard !isDismantled, observedWindow !== window else { return }
            detach()
            observedWindow = window
            let names: [Notification.Name] = [
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
                NSWindow.didResizeNotification
            ]
            for name in names {
                let token = NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                    Task { @MainActor in onChange() }
                }
                observers.append(token)
            }
        }

        func detach() {
            for token in observers { NotificationCenter.default.removeObserver(token) }
            observers.removeAll()
            observedWindow = nil
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let c = context.coordinator
        DispatchQueue.main.async { [weak view, weak c] in
            guard let view, let c, !c.isDismantled, let win = view.window else { return }
            update(from: win)
            c.attach(to: win) { [weak win] in
                guard let win else { return }
                update(from: win)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let c = context.coordinator
        if let win = nsView.window, c.observedWindow !== win {
            DispatchQueue.main.async { [weak nsView, weak win, weak c] in
                guard let nsView, let win, let c, !c.isDismantled, viewWindowMatches(nsView, win) else { return }
                update(from: win)
                c.attach(to: win) { [weak win] in
                    guard let win else { return }
                    update(from: win)
                }
            }
        }
    }

    private func viewWindowMatches(_ view: NSView, _ win: NSWindow) -> Bool {
        view.window === win
    }

    private func update(from window: NSWindow?) {
        guard let window else { return }
        let measured = max(28, window.frame.height - window.contentLayoutRect.height)
        if abs(measured - height) > 1 {
            height = measured
        }
    }
}

/// Native AppKit vibrancy surface placed strictly in `.background` so it never wraps
/// controls, breaks `NavigationSplitView` traffic-light insets, or draws boxes around text.
private struct VisualEffectBackdrop: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let alphaValue: CGFloat

    @MainActor
    final class Coordinator {
        var hideTask: Task<Void, Never>?
        deinit { hideTask?.cancel() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SwiftTorVibrancyView {
        let view = SwiftTorVibrancyView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.material = material
        view.alphaValue = alphaValue
        view.isHidden = (alphaValue <= 0.001)
        return view
    }

    func updateNSView(_ nsView: SwiftTorVibrancyView, context: Context) {
        let coordinator = context.coordinator
        coordinator.hideTask?.cancel()
        coordinator.hideTask = nil

        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != .behindWindow {
            nsView.blendingMode = .behindWindow
        }
        if nsView.state != .active {
            nsView.state = .active
        }
        let targetHidden = (alphaValue <= 0.001)
        let delta = abs(nsView.alphaValue - alphaValue)
        if !targetHidden && nsView.isHidden {
            nsView.isHidden = false
        }
        if delta > 0.08 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                nsView.animator().alphaValue = alphaValue
            }
            if targetHidden {
                coordinator.hideTask = Task { @MainActor [weak nsView] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let nsView, nsView.alphaValue <= 0.001 else { return }
                    nsView.isHidden = true
                }
            }
        } else if delta > 0.004 {
            nsView.alphaValue = alphaValue
            nsView.isHidden = targetHidden
        } else if nsView.isHidden != targetHidden {
            nsView.isHidden = targetHidden
        }
    }
}

private struct RegionGlassBackdrop: View {
    let config: LiquidGlassConfig
    var theme: ThemeConfig = ThemeConfig()
    let target: LiquidGlassTarget
    let colorScheme: ColorScheme
    var contrast: ColorSchemeContrast = .standard
    /// Continuous optical strength `0.0` (completely solid / off) ... `1.0` (full Liquid Glass).
    let strength: Double
    /// When `true` (e.g. Menu Bar popover or non-root sheet), fades backing from `0.0` instead of `1.0`
    /// so the native rounded macOS surface shows cleanly when glass is off with no harsh border.
    var fadeBackingFromZero: Bool = false

    var body: some View {
        let isPanel = (target == .sheetsAndPanels || target == .menuBar)
        let isClear = config.style == .clear
        let isToolbar = (target == .toolbar)
        let t = min(1.0, max(0.0, strength))
        let tint = min(1.0, max(0.0, config.tintStrength))
        let tintColor = config.resolvedTintColor
        let (startPt, endPt) = refractionPoints(degrees: config.refractionAngle)
        let palette = theme.resolvedPalette(colorScheme: colorScheme, contrast: contrast)
        let backingColor: Color = {
            if theme.theme == .system {
                return Color(nsColor: .windowBackgroundColor)
            }
            return target == .sidebar ? palette.sidebarBackground.swiftUIColor : palette.windowBackground.swiftUIColor
        }()

        // Mathematically continuous ramp: for root/pane surfaces t = 0.0 -> backing 1.0, blur 0.0,
        // tint 0.0, sheen 0.0; for native popover/non-root sheets t = 0.0 -> backing 0.0 (native surface).
        let backingFloor: Double = isPanel ? (isClear ? 0.24 : 0.44) : (isClear ? 0.06 : 0.14)
        let backingOpacity = fadeBackingFromZero ? (backingFloor * t) : (1.0 - t * (1.0 - backingFloor))

        let material: NSVisualEffectView.Material = switch target {
        case .sidebar: isClear ? .underWindowBackground : .sidebar
        case .toolbar: isClear ? .underWindowBackground : .titlebar
        case .sheetsAndPanels: isClear ? .underWindowBackground : .hudWindow
        case .menuBar: isClear ? .underWindowBackground : .popover
        default: isClear ? .underWindowBackground : .hudWindow
        }
        let maxBlurAlpha: Double = isClear ? 0.58 : 1.0
        let blurAlpha = CGFloat(t * maxBlurAlpha)

        let specularStrength = (isPanel ? 0.06 : (isToolbar ? 0.10 : 0.09)) * t
        let tintOpacity = tint * (isPanel ? 0.18 : 0.30) * (isClear ? 0.85 : 1.0) * t
        let darkLiftOpacity = (colorScheme == .dark && !isClear) ? (0.05 * t) : 0.0

        ZStack {
            VisualEffectBackdrop(material: material, alphaValue: blurAlpha)
            backingColor
                .opacity(backingOpacity)
            tintColor
                .opacity(tintOpacity)
            LinearGradient(
                colors: [
                    Color.white.opacity(colorScheme == .dark ? specularStrength * 0.85 : specularStrength * 1.15),
                    Color.clear,
                    Color.cyan.opacity(specularStrength * 0.25),
                    Color.white.opacity(specularStrength * 0.45)
                ],
                startPoint: startPt,
                endPoint: endPt
            )
            Color.white
                .opacity(darkLiftOpacity)
        }
        .allowsHitTesting(false)
    }
}

private func refractionPoints(degrees: Double) -> (UnitPoint, UnitPoint) {
    let rad = degrees * .pi / 180.0
    let dx = 0.5 * cos(rad)
    let dy = 0.5 * sin(rad)
    return (
        UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
        UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
    )
}

private struct RefractionRimGradient: View {
    let config: LiquidGlassConfig
    let colorScheme: ColorScheme
    let strength: Double
    let shape: AnyInsettableShape

    var body: some View {
        let (startPt, endPt) = refractionPoints(degrees: config.refractionAngle)
        let t = min(1.0, max(0.0, strength))
        let tint = min(1.0, max(0.0, config.tintStrength))
        let rimBase = (colorScheme == .dark ? 0.42 : 0.60) * t

        shape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(rimBase),
                    config.resolvedTintColor.opacity(tint * 0.45 * t),
                    Color.clear,
                    Color.white.opacity(rimBase * 0.45)
                ],
                startPoint: startPt,
                endPoint: endPt
            ),
            lineWidth: 1
        )
        .allowsHitTesting(false)
    }
}

private struct AnyInsettableShape: InsettableShape {
    private let pathBuilder: @Sendable (CGRect) -> Path
    private let insetAmount: CGFloat

    init<S: InsettableShape & Sendable>(_ shape: S) {
        self.insetAmount = 0
        self.pathBuilder = { rect in shape.path(in: rect) }
    }

    private init(insetAmount: CGFloat, pathBuilder: @escaping @Sendable (CGRect) -> Path) {
        self.insetAmount = insetAmount
        self.pathBuilder = pathBuilder
    }

    func path(in rect: CGRect) -> Path {
        pathBuilder(rect.insetBy(dx: insetAmount, dy: insetAmount))
    }

    func inset(by amount: CGFloat) -> AnyInsettableShape {
        AnyInsettableShape(insetAmount: insetAmount + amount, pathBuilder: pathBuilder)
    }
}

private struct AdaptiveGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassConfig) private var config
    @Environment(\.themeConfig) private var themeConfig
    let interactive: Bool
    let target: LiquidGlassTarget

    private func targetActive(_ config: LiquidGlassConfig) -> Bool {
        guard config.enabled else { return false }
        if config.wholeApp { return true }
        return switch target {
        case .wholeApp: config.wholeApp
        case .sidebar: config.sidebar
        case .toolbar: config.toolbar
        case .torrentList: config.torrentList
        case .inspector: config.inspector
        case .speedPill: config.speedPill
        case .menuBar: config.menuBar
        case .sheetsAndPanels: config.sheetsAndPanels
        }
    }

    func body(content: Content) -> some View {
        let padded = content.padding(.horizontal, 10).padding(.vertical, 5)
        let palette = themeConfig.resolvedPalette(colorScheme: colorScheme, contrast: contrast)
        let isCustomTheme = themeConfig.theme != .system
        let capsuleFill: Color = isCustomTheme ? palette.surfaceBackground.swiftUIColor : Color(nsColor: .controlBackgroundColor)
        let capsuleBorder: Color = isCustomTheme ? palette.border.swiftUIColor : Color.primary.opacity(contrast == .increased ? 0.35 : 0.14)
        let borderW: CGFloat = isCustomTheme ? CGFloat(palette.borderWidth) : 1.0
        let boost = themeConfig.effectiveBoost(systemHighContrast: contrast == .increased)

        if reduceTransparency || contrast == .increased || boost >= 0.75 {
            padded
                .background(capsuleFill, in: Capsule())
                .overlay(Capsule().strokeBorder(capsuleBorder, lineWidth: max(1.0, borderW)))
        } else if #available(macOS 26.0, *) {
            let t: Double = PlatformStyle.isMacOS26Build
                ? (targetActive(config) ? min(1.0, max(0.0, config.intensity)) : 0.0)
                : 1.0
            let useGlass = t > 0.001
            let base: Glass = config.style == .clear ? .clear : .regular
            let shaped = (interactive && useGlass) ? base.interactive() : base
            let glass = PlatformStyle.isMacOS26Build ? tunedGlass(base: shaped, config: config, colorScheme: colorScheme) : shaped
            let (startPt, endPt) = refractionPoints(degrees: config.refractionAngle)
            let isClear = config.style == .clear
            let solidOpacity = useGlass ? (1.0 - t * (isClear ? 0.90 : 0.80)) : 1.0

            padded
                .background {
                    ZStack {
                        Capsule()
                            .fill(capsuleFill.opacity(solidOpacity))
                        if useGlass {
                            Capsule()
                                .fill(Color.clear)
                                .glassEffect(glass, in: .capsule)
                                .opacity(t)
                            if PlatformStyle.isMacOS26Build {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color.white.opacity(0.14 * t),
                                                Color.clear,
                                                Color.white.opacity(0.06 * t)
                                            ],
                                            startPoint: startPt,
                                            endPoint: endPt
                                        )
                                    )
                            }
                        }
                        if PlatformStyle.isMacOS26Build {
                            Capsule()
                                .strokeBorder(capsuleBorder.opacity(useGlass ? max(0.25, 1.0 - t * 0.75) : 1.0), lineWidth: max(0.75, borderW))
                            if useGlass {
                                RefractionRimGradient(config: config, colorScheme: colorScheme, strength: t, shape: AnyInsettableShape(Capsule()))
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
                .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
        } else {
            padded
                .background(isCustomTheme ? AnyShapeStyle(capsuleFill) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                .overlay {
                    if isCustomTheme {
                        Capsule().strokeBorder(capsuleBorder, lineWidth: borderW)
                    }
                }
        }
    }
}

private struct AdaptiveCardSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassConfig) private var config
    @Environment(\.themeConfig) private var themeConfig
    let cornerRadius: CGFloat
    let interactive: Bool
    let target: LiquidGlassTarget

    private func targetActive(_ config: LiquidGlassConfig) -> Bool {
        guard config.enabled else { return false }
        if config.wholeApp { return true }
        return switch target {
        case .wholeApp: config.wholeApp
        case .sidebar: config.sidebar
        case .toolbar: config.toolbar
        case .torrentList: config.torrentList
        case .inspector: config.inspector
        case .speedPill: config.speedPill
        case .menuBar: config.menuBar
        case .sheetsAndPanels: config.sheetsAndPanels
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let palette = themeConfig.resolvedPalette(colorScheme: colorScheme, contrast: contrast)
        let cardFill: Color = themeConfig.theme == .system ? Color(nsColor: .controlBackgroundColor) : palette.surfaceBackground.swiftUIColor
        let borderColor: Color = palette.border.swiftUIColor
        let borderW: CGFloat = CGFloat(palette.borderWidth)
        let boost = themeConfig.effectiveBoost(systemHighContrast: contrast == .increased)

        if reduceTransparency || contrast == .increased || boost >= 0.75 {
            content
                .background(cardFill, in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: max(1.0, borderW)))
        } else if #available(macOS 26.0, *) {
            let t: Double = PlatformStyle.isMacOS26Build
                ? (targetActive(config) ? min(1.0, max(0.0, config.intensity)) : 0.0)
                : 1.0
            let useGlass = t > 0.001
            let base: Glass = config.style == .clear ? .clear : .regular
            let shaped = (interactive && useGlass) ? base.interactive() : base
            let glass = PlatformStyle.isMacOS26Build ? tunedGlass(base: shaped, config: config, colorScheme: colorScheme) : shaped
            let (startPt, endPt) = refractionPoints(degrees: config.refractionAngle)
            let isClear = config.style == .clear
            let solidOpacity = useGlass ? (1.0 - t * (isClear ? 0.90 : 0.80)) : 1.0

            content
                .background {
                    ZStack {
                        shape
                            .fill(cardFill.opacity(solidOpacity))
                        if useGlass {
                            shape
                                .fill(Color.clear)
                                .glassEffect(glass, in: shape)
                                .opacity(t)
                            if PlatformStyle.isMacOS26Build {
                                shape
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color.white.opacity(0.14 * t),
                                                Color.clear,
                                                Color.white.opacity(0.06 * t)
                                            ],
                                            startPoint: startPt,
                                            endPoint: endPt
                                        )
                                    )
                            }
                        }
                        if PlatformStyle.isMacOS26Build {
                            shape
                                .strokeBorder(borderColor.opacity(useGlass ? max(0.25, 1.0 - t * 0.75) : 1.0), lineWidth: borderW)
                            if useGlass {
                                RefractionRimGradient(config: config, colorScheme: colorScheme, strength: t, shape: AnyInsettableShape(shape))
                            }
                        }
                    }
                    .allowsHitTesting(false)
                }
                .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
        } else {
            content
                .background(themeConfig.theme == .system ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(cardFill), in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: borderW))
        }
    }
}

private struct AdaptiveRegionGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassConfig) private var config
    @Environment(\.themeConfig) private var themeConfig
    let target: LiquidGlassTarget
    let isWindowRoot: Bool

    private func regionEnabled(_ target: LiquidGlassTarget) -> Bool {
        if config.wholeApp { return true }
        return switch target {
        case .wholeApp: config.wholeApp
        case .sidebar: config.sidebar
        case .toolbar: config.toolbar
        case .torrentList: config.torrentList
        case .inspector: config.inspector
        case .speedPill: config.speedPill
        case .menuBar: config.menuBar
        case .sheetsAndPanels: config.sheetsAndPanels
        }
    }

    func body(content: Content) -> some View {
        let supported = PlatformStyle.supportsLiquidGlassCustomization
            && !reduceTransparency
            && contrast != .increased
        let strength: Double = (supported && config.enabled && regionEnabled(target))
            ? min(1.0, max(0.0, config.intensity))
            : 0.0
        let hasAnyGlass = supported && config.enabled && config.intensity > 0.001
        let isCustomTheme = themeConfig.theme != .system
        let palette = themeConfig.resolvedPalette(colorScheme: colorScheme, contrast: contrast)
        let themeSolidColor = target == .sidebar ? palette.sidebarBackground.swiftUIColor : palette.windowBackground.swiftUIColor
        let solidNSColor: NSColor? = isCustomTheme ? palette.windowBackground.nsColor : nil

        let needsWindowTranslucency = hasAnyGlass && (
            target == .wholeApp
                ? (config.wholeApp || config.sidebar || config.toolbar || config.torrentList || config.inspector)
                : regionEnabled(target)
        )
        let transparentTitlebar = hasAnyGlass && (
            target == .wholeApp ? regionEnabled(.toolbar) : regionEnabled(target)
        )

        if target == .wholeApp {
            content
                .background {
                    ZStack {
                        WindowTransparencyAccessor(
                            translucent: needsWindowTranslucency,
                            transparentTitlebar: transparentTitlebar,
                            minimumAlpha: 0.08,
                            solidBackground: solidNSColor,
                            customThemeTitlebar: isCustomTheme
                        )
                        if supported && config.wholeApp {
                            RegionGlassBackdrop(config: config, theme: themeConfig, target: .wholeApp, colorScheme: colorScheme, contrast: contrast, strength: strength)
                        } else if isCustomTheme {
                            themeSolidColor
                        }
                    }
                    .ignoresSafeArea()
                }
                .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
        } else if supported && config.wholeApp && (target == .sidebar || target == .torrentList || target == .inspector) {
            // Whole App already provides a single full-window backdrop; only hide scroll backgrounds
            // (and smoothly fade AppKit's opaque sidebar vibrancy) so panes never stack overlapping glass
            // or snap when toggling enabled OFF ↔ ON. Keep custom-theme sidebar tint distinct at strength 0.
            content
                .scrollContentBackground(.hidden)
                .background {
                    if target == .sidebar {
                        SidebarChromeSuppressor(targetAlpha: isCustomTheme ? 0.0 : CGFloat(1.0 - strength))
                        palette.sidebarBackground.swiftUIColor
                            .opacity(isCustomTheme ? (1.0 - strength) : 0.0)
                    } else {
                        Color.clear
                    }
                }
                .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
        } else if supported {
            let minAlpha: CGFloat = (target == .sheetsAndPanels) ? 0.14 : 0.08
            let isMainPane = (target == .sidebar || target == .torrentList || target == .inspector)
            let isPanel = (target == .menuBar || target == .sheetsAndPanels)
            let fadeFromZero = !isCustomTheme && ((target == .menuBar) || (target == .sheetsAndPanels && !isWindowRoot))
            content
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        if isWindowRoot {
                            WindowTransparencyAccessor(
                                translucent: needsWindowTranslucency,
                                transparentTitlebar: (target == .sheetsAndPanels) && needsWindowTranslucency,
                                minimumAlpha: minAlpha,
                                solidBackground: solidNSColor,
                                customThemeTitlebar: isCustomTheme && target == .sheetsAndPanels
                            )
                        }
                        if target == .sidebar {
                            SidebarChromeSuppressor(targetAlpha: isCustomTheme ? 0.0 : CGFloat(1.0 - strength))
                        }
                        if strength > 0.001 || isWindowRoot || isPanel || (isMainPane && hasAnyGlass) || isCustomTheme {
                            RegionGlassBackdrop(
                                config: config,
                                theme: themeConfig,
                                target: target,
                                colorScheme: colorScheme,
                                contrast: contrast,
                                strength: strength,
                                fadeBackingFromZero: fadeFromZero
                            )
                        }
                    }
                    .ignoresSafeArea()
                }
                .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
        } else {
            content
                .scrollContentBackground(isCustomTheme ? .hidden : .automatic)
                .background {
                    ZStack {
                        if isWindowRoot {
                            WindowTransparencyAccessor(
                                translucent: false,
                                transparentTitlebar: false,
                                minimumAlpha: 1.0,
                                solidBackground: solidNSColor,
                                customThemeTitlebar: isCustomTheme
                            )
                        } else if target == .sidebar {
                            SidebarChromeSuppressor(targetAlpha: isCustomTheme ? 0.0 : 1.0)
                        }
                        if isCustomTheme {
                            themeSolidColor
                        }
                    }
                    .ignoresSafeArea()
                }
        }
    }
}

private struct AdaptiveToolbarGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassConfig) private var config
    @Environment(\.themeConfig) private var themeConfig
    @State private var titlebarHeight: CGFloat = 52
    let target: LiquidGlassTarget

    private func regionEnabled(_ config: LiquidGlassConfig) -> Bool {
        if config.wholeApp { return true }
        return switch target {
        case .toolbar: config.toolbar
        case .sheetsAndPanels: config.sheetsAndPanels
        default: config.toolbar
        }
    }

    func body(content: Content) -> some View {
        let supported = PlatformStyle.supportsLiquidGlassCustomization
            && !reduceTransparency
            && contrast != .increased
        let strength: Double = (supported && config.enabled && regionEnabled(config))
            ? min(1.0, max(0.0, config.intensity))
            : 0.0
        let active = strength > 0.001
        let isCustomTheme = themeConfig.theme != .system
        let drawStandaloneStrip = target == .toolbar && (
            (supported && !config.wholeApp && (config.enabled || active))
            || (isCustomTheme && !(supported && config.wholeApp))
        )

        content
            .toolbarBackgroundVisibility((active || isCustomTheme) ? .hidden : .automatic, for: .windowToolbar)
            .background(alignment: .top) {
                if drawStandaloneStrip {
                    ZStack(alignment: .top) {
                        TitlebarHeightReader(height: $titlebarHeight)
                        RegionGlassBackdrop(config: config, theme: themeConfig, target: .toolbar, colorScheme: colorScheme, contrast: contrast, strength: strength)
                            .frame(height: titlebarHeight)
                    }
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.22), value: GlassAnimKey(config))
    }
}

@available(macOS 26.0, *)
private func tunedGlass(base: Glass, config: LiquidGlassConfig, colorScheme: ColorScheme) -> Glass {
    let tint = min(1.0, max(0.0, config.tintStrength))
    if tint > 0.01 {
        // Blend user-adjustable optical tint using the resolved custom or system accent color.
        let opacity = tint * (config.style == .clear ? 0.42 : 0.50)
        return base.tint(config.resolvedTintColor.opacity(opacity))
    }
    // Theme-aware subtle neutral tint when Tint is 0% so Dark Mode never turns milky white.
    if colorScheme == .dark {
        let darkOpacity = config.style == .clear ? (0.14 + config.intensity * 0.12) : (0.06 + config.intensity * 0.10)
        return base.tint(Color.black.opacity(darkOpacity))
    } else {
        let lightOpacity = config.style == .clear ? (0.03 + config.intensity * 0.06) : (0.06 + config.intensity * 0.10)
        return base.tint(Color.white.opacity(lightOpacity))
    }
}

public extension View {
    func adaptiveGlassCapsule(interactive: Bool = false, target: LiquidGlassTarget = .speedPill) -> some View {
        modifier(AdaptiveGlassCapsuleModifier(interactive: interactive, target: target))
    }

    @ViewBuilder
    func adaptiveGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    func adaptiveCardSurface(cornerRadius: CGFloat = 10, interactive: Bool = false, target: LiquidGlassTarget = .inspector) -> some View {
        modifier(AdaptiveCardSurfaceModifier(cornerRadius: cornerRadius, interactive: interactive, target: target))
    }

    /// Applies macOS 26 Liquid Glass to a major app region (Sidebar, Toolbar, Torrent List,
    /// Inspector, Menu Bar popover, Sheets, or the Whole App window).
    func adaptiveRegionGlass(_ target: LiquidGlassTarget, isWindowRoot: Bool = false) -> some View {
        modifier(AdaptiveRegionGlassModifier(target: target, isWindowRoot: isWindowRoot))
    }

    /// Makes the window toolbar/titlebar transparent so Liquid Glass flows seamlessly behind
    /// toolbar groups and Settings tabs.
    func adaptiveToolbarGlass(target: LiquidGlassTarget = .toolbar) -> some View {
        modifier(AdaptiveToolbarGlassModifier(target: target))
    }

    /// Applies the selected `AppTheme`, contrast boost, optional custom accent, and macOS appearance.
    func adaptiveTheme(_ theme: ThemeConfig, syncAppearance: Bool = true) -> some View {
        modifier(AdaptiveThemeModifier(theme: theme, syncAppearance: syncAppearance))
    }
}

private struct AdaptiveThemeModifier: ViewModifier {
    let theme: ThemeConfig
    let syncAppearance: Bool

    func body(content: Content) -> some View {
        let base = content
            .environment(\.themeConfig, theme)
            .preferredColorScheme(theme.preferredColorScheme)
            .tint(theme.resolvedAccentOverride)
        if syncAppearance {
            base
                .onAppear { applyAppearance(theme) }
                .onChange(of: theme.theme) { _, _ in applyAppearance(theme) }
        } else {
            base
        }
    }

    private func applyAppearance(_ config: ThemeConfig) {
        if let isDark = config.theme.isDark {
            let target = NSAppearance(named: isDark ? .darkAqua : .aqua)
            if NSApp.appearance?.name != target?.name {
                NSApp.appearance = target
            }
        } else if NSApp.appearance != nil {
            NSApp.appearance = nil
        }
    }
}
