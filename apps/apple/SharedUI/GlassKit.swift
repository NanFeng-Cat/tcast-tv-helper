import SwiftUI

// PlatformClipboard is implemented per platform target (iOS/ and macOS/) so SharedUI stays platform-symbol free.

public enum TCastPalette {
    public static let accent = Color(red: 0.04, green: 0.52, blue: 1.0)
    public static let accentDeep = Color(red: 0.0, green: 0.36, blue: 0.85)
    public static let green = Color(red: 0.19, green: 0.82, blue: 0.35)
    public static let red = Color(red: 1.0, green: 0.27, blue: 0.23)
    public static let orange = Color(red: 1.0, green: 0.62, blue: 0.04)

    public static func primaryText(_ dark: Bool) -> Color {
        dark ? Color.white.opacity(0.94) : Color(red: 0.08, green: 0.09, blue: 0.12)
    }
    public static func secondaryText(_ dark: Bool) -> Color {
        dark ? Color.white.opacity(0.64) : Color(red: 0.32, green: 0.35, blue: 0.40)
    }
    public static func tertiaryText(_ dark: Bool) -> Color {
        dark ? Color.white.opacity(0.44) : Color(red: 0.46, green: 0.49, blue: 0.54)
    }
}

public enum TCastMetrics {
    /// Xcode HIG minimum touch target on iOS is 44x44 pt; macOS pointer targets can stay denser.
    public static func controlHeight(_ base: CGFloat) -> CGFloat {
        #if os(iOS)
        return max(44, base)
        #else
        return base
        #endif
    }

    public static func pressScale(_ pressed: Bool) -> CGFloat {
        #if compiler(>=6.2) && (os(macOS) || os(iOS))
        if #available(macOS 26.0, iOS 26.0, *) {
            // Native Liquid Glass .interactive() already drives press bounce/lensing; do not double-animate scale.
            return 1.0
        }
        #endif
        return pressed ? 0.95 : 1.0
    }
}

// MARK: - Aurora ambient backdrop

public struct AuroraBackground: View {
    @Binding public var dark: Bool
    @State private var drift = false

    public init(dark: Binding<Bool>) {
        self._dark = dark
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(
                    colors: dark
                        ? [Color(red: 0.035, green: 0.055, blue: 0.12), Color(red: 0.06, green: 0.095, blue: 0.19), Color(red: 0.04, green: 0.07, blue: 0.14)]
                        : [Color(red: 0.91, green: 0.95, blue: 1.0), Color(red: 0.97, green: 0.985, blue: 1.0), Color(red: 0.89, green: 0.95, blue: 0.99)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )

                Circle()
                    .fill(RadialGradient(colors: [TCastPalette.accent.opacity(dark ? 0.60 : 0.30), .clear], center: .center, startRadius: 10, endRadius: 280))
                    .frame(width: 560, height: 560)
                    .blur(radius: 60)
                    .position(x: geo.size.width * (drift ? 0.22 : 0.14), y: geo.size.height * (drift ? 0.18 : 0.28))

                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.72, green: 0.36, blue: 0.98).opacity(dark ? 0.44 : 0.22), .clear], center: .center, startRadius: 10, endRadius: 260))
                    .frame(width: 520, height: 520)
                    .blur(radius: 70)
                    .position(x: geo.size.width * (drift ? 0.84 : 0.92), y: geo.size.height * (drift ? 0.16 : 0.30))

                Circle()
                    .fill(RadialGradient(colors: [Color(red: 0.18, green: 0.84, blue: 0.84).opacity(dark ? 0.36 : 0.20), .clear], center: .center, startRadius: 10, endRadius: 280))
                    .frame(width: 600, height: 600)
                    .blur(radius: 80)
                    .position(x: geo.size.width * (drift ? 0.62 : 0.50), y: geo.size.height * (drift ? 0.92 : 0.82))
            }
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) {
                drift = true
            }
        }
    }
}

// MARK: - Glass surface (Xcode 26 Liquid Glass via conditional compiler check + ultraThinMaterial fallback)

public struct GlassSurfaceModifier: ViewModifier {
    public var cornerRadius: CGFloat
    public var tint: Color?
    public var dark: Bool
    public var interactive: Bool

    public init(cornerRadius: CGFloat = 24, tint: Color? = nil, dark: Bool = true, interactive: Bool = false) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.dark = dark
        self.interactive = interactive
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        #if compiler(>=6.2) && (os(macOS) || os(iOS))
        if #available(macOS 26.0, iOS 26.0, *) {
            // HIG: pure native Liquid Glass, no manual overlay stroke on top of system glass.
            if interactive {
                if let t = tint {
                    content.glassEffect(Glass.regular.tint(t.opacity(0.32)).interactive(), in: shape)
                } else {
                    content.glassEffect(Glass.regular.interactive(), in: shape)
                }
            } else {
                if let t = tint {
                    content.glassEffect(Glass.regular.tint(t.opacity(0.30)), in: shape)
                } else {
                    content.glassEffect(Glass.regular, in: shape)
                }
            }
        } else {
            fallbackBody(content)
        }
        #else
        fallbackBody(content)
        #endif
    }

    @ViewBuilder
    private func fallbackBody(_ content: Content) -> some View {
        if let t = tint {
            content
                .background(
                    LinearGradient(colors: [t.opacity(0.96), t.opacity(0.80)], startPoint: .top, endPoint: .bottom),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.14)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                )
                .shadow(color: t.opacity(0.32), radius: 12, x: 0, y: 6)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .background(
                    LinearGradient(
                        colors: dark ? [Color.white.opacity(0.06), Color.white.opacity(0.015)] : [Color.white.opacity(0.45), Color.white.opacity(0.12)],
                        startPoint: .top, endPoint: .bottom
                    ),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(dark ? 0.32 : 0.85), Color.white.opacity(dark ? 0.07 : 0.35)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.black.opacity(dark ? 0.28 : 0.08), radius: 20, x: 0, y: 10)
        }
    }
}

/// Sibling Liquid Glass elements belong inside one GlassEffectContainer so they blend/lens together (HIG).
public struct GlassGroup<Content: View>: View {
    public var spacing: CGFloat
    private let content: () -> Content

    public init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        #if compiler(>=6.2) && (os(macOS) || os(iOS))
        if #available(macOS 26.0, iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

public extension View {
    func tcastGlass(cornerRadius: CGFloat = 24, tint: Color? = nil, dark: Bool = true, interactive: Bool = false) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint, dark: dark, interactive: interactive))
    }

    /// Native .buttonStyle(.glass) / .glassProminent on OS 26+ when compiled by Xcode 26+, .bordered otherwise.
    func tcastGlassButtonStyle(prominent: Bool = false) -> some View {
        modifier(TCastNativeButtonStyle(prominent: prominent))
    }
}

public struct TCastNativeButtonStyle: ViewModifier {
    public var prominent: Bool
    public init(prominent: Bool = false) { self.prominent = prominent }

    @ViewBuilder
    public func body(content: Content) -> some View {
        #if compiler(>=6.2) && (os(macOS) || os(iOS))
        if #available(macOS 26.0, iOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            content.buttonStyle(.bordered)
        }
        #else
        content.buttonStyle(.bordered)
        #endif
    }
}

// MARK: - Press & hold glass button

public struct HoldGlassButton: View {
    public var icon: String?
    public var text: String
    public var width: CGFloat
    public var height: CGFloat
    public var cornerRadius: CGFloat
    public var prominent: Bool
    public var destructive: Bool
    public var repeatEnabled: Bool
    public var compact: Bool
    public var stacked: Bool
    public var dark: Bool
    public var action: () -> Void

    @State private var pressed = false
    @State private var repeatingTimer: Timer?
    @State private var initialTimer: Timer?

    public init(
        icon: String? = nil,
        text: String = "",
        width: CGFloat? = nil,
        height: CGFloat = 44,
        cornerRadius: CGFloat = 16,
        prominent: Bool = false,
        destructive: Bool = false,
        repeatEnabled: Bool = false,
        compact: Bool = false,
        stacked: Bool = false,
        dark: Bool = true,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.text = text
        self.width = width ?? 0
        self.height = height
        self.cornerRadius = cornerRadius
        self.prominent = prominent
        self.destructive = destructive
        self.repeatEnabled = repeatEnabled
        self.compact = compact
        self.stacked = stacked
        self.dark = dark
        self.action = action
    }

    private var fg: Color {
        if prominent || destructive { return Color.white }
        return TCastPalette.primaryText(dark)
    }

    public var body: some View {
        GeometryReader { geo in
            buttonSurface(in: geo.size)
        }
        .frame(width: width > 0 ? width : nil, height: TCastMetrics.controlHeight(height))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func buttonSurface(in size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if stacked, icon != nil && !text.isEmpty {
                VStack(spacing: 2) {
                    Image(systemName: icon!)
                        .font(.system(size: compact ? 15 : 19, weight: .semibold))
                    Text(text)
                        .font(.system(size: compact ? 10 : 11, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            } else if let ic = icon, text.isEmpty {
                Image(systemName: ic)
                    .font(.system(size: min(size.width, size.height) * 0.34, weight: .semibold))
            } else {
                HStack(spacing: 6) {
                    if let ic = icon {
                        Image(systemName: ic)
                            .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    }
                    if !text.isEmpty {
                        Text(text)
                            .font(.system(size: compact ? 12 : 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundColor(fg)
        .tcastGlass(cornerRadius: cornerRadius, tint: prominent ? TCastPalette.accent : (destructive ? TCastPalette.red : nil), dark: dark, interactive: true)
        .scaleEffect(TCastMetrics.pressScale(pressed))
        .animation(.spring(response: 0.22, dampingFraction: 0.72), value: pressed)
        .contentShape(shape)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    let inside = v.location.x >= -10 && v.location.x <= size.width + 10 && v.location.y >= -10 && v.location.y <= size.height + 10
                    if !pressed && inside {
                        pressed = true
                        action()
                        if repeatEnabled { startTimers() }
                    } else if pressed && !inside {
                        pressed = false
                        stopTimers()
                    }
                }
                .onEnded { _ in
                    pressed = false
                    stopTimers()
                }
        )
        .onDisappear { stopTimers() }
    }

    private func startTimers() {
        stopTimers()
        initialTimer = Timer.scheduledTimer(withTimeInterval: 0.38, repeats: false) { _ in
            self.repeatingTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { _ in
                if self.pressed { self.action() } else { self.stopTimers() }
            }
        }
    }

    private func stopTimers() {
        initialTimer?.invalidate()
        initialTimer = nil
        repeatingTimer?.invalidate()
        repeatingTimer = nil
    }
}

// MARK: - Small UI building blocks

public struct TCastStatusPill: View {
    public var text: String
    public var color: Color
    public var dark: Bool

    public init(text: String, color: Color, dark: Bool) {
        self.text = text
        self.color = color
        self.dark = dark
    }

    public var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(TCastPalette.primaryText(dark))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .tcastGlass(cornerRadius: 999, dark: dark)
    }
}

public struct TCastGlassField: View {
    public var placeholder: String
    @Binding public var text: String
    public var icon: String?
    public var dark: Bool
    public var mono: Bool
    public var onSubmit: (() -> Void)?

    public init(_ placeholder: String, text: Binding<String>, icon: String? = nil, dark: Bool, mono: Bool = false, onSubmit: (() -> Void)? = nil) {
        self.placeholder = placeholder
        self._text = text
        self.icon = icon
        self.dark = dark
        self.mono = mono
        self.onSubmit = onSubmit
    }

    public var body: some View {
        HStack(spacing: 8) {
            if let ic = icon {
                Image(systemName: ic)
                    .font(.system(size: 13))
                    .foregroundColor(TCastPalette.tertiaryText(dark))
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(mono ? .system(size: 13, design: .monospaced) : .system(size: 13))
                .foregroundColor(TCastPalette.primaryText(dark))
                .onSubmit { onSubmit?() }
        }
        .padding(.horizontal, 12)
        .frame(height: TCastMetrics.controlHeight(36))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(dark ? Color.white.opacity(0.07) : Color.white.opacity(0.60))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10), lineWidth: 1)
        )
    }
}
