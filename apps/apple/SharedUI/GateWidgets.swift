import SwiftUI

// MARK: - Official-website style language selector (same as yufenglab.work .lang-trig / .lang-menu)

public struct LanguageTriggerButton: View {
    public var dark: Bool
    public var isOpen: Bool
    public var action: () -> Void
    @ObservedObject private var lang = I18nManager.shared

    public init(dark: Bool, isOpen: Bool, action: @escaping () -> Void) {
        self.dark = dark
        self.isOpen = isOpen
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(lang.curBadge)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(TCastPalette.primaryText(dark))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(TCastPalette.secondaryText(dark))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .animation(.easeOut(duration: 0.18), value: isOpen)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                Capsule().fill(isOpen ? TCastPalette.accent.opacity(0.18) : Color.clear)
            )
            .tcastGlass(cornerRadius: 999, dark: dark, interactive: true)
            // Keep 32pt visual capsule, expand invisible touch target to >=44pt (iOS HIG).
            .contentShape(Capsule().inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(lang.t("lang_label"))
    }
}

public struct LanguageOverlay: View {
    @Binding public var isPresented: Bool
    public var dark: Bool
    public var topOffset: CGFloat
    public var trailingOffset: CGFloat
    @ObservedObject private var lang = I18nManager.shared

    public init(isPresented: Binding<Bool>, dark: Bool, topOffset: CGFloat = 54, trailingOffset: CGFloat = 18) {
        self._isPresented = isPresented
        self.dark = dark
        self.topOffset = topOffset
        self.trailingOffset = trailingOffset
    }

    private var menuBg: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(dark ? Color(red: 28/255, green: 28/255, blue: 34/255).opacity(0.95)
                       : Color.white.opacity(0.93))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: dark ? Color.black.opacity(0.85) : Color.black.opacity(0.20), radius: 22, x: 0, y: 18)
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(dark ? 0.18 : 0.06)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { isPresented = false }

            VStack(spacing: 2) {
                rowView(label: lang.t("lang_auto"), tag: nil, selected: lang.mode == 0) {
                    lang.mode = 0
                    isPresented = false
                }

                Divider().opacity(dark ? 0.16 : 0.10)
                    .padding(.horizontal, 4)

                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(I18nManager.siteLangs) { it in
                            rowView(label: it.nativeName, tag: it.tag, selected: lang.mode == it.mode) {
                                lang.mode = it.mode
                                isPresented = false
                            }
                        }
                    }
                }
                .frame(maxHeight: 372)
            }
            .padding(6)
            .frame(width: 256)
            .background(menuBg)
            .padding(.top, topOffset)
            .padding(.trailing, trailingOffset)
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
        }
        .animation(.easeOut(duration: 0.18), value: isPresented)
        .zIndex(999)
    }

    private func rowView(label: String, tag: String?, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundColor(dark ? Color(red: 245/255, green: 245/255, blue: 247/255) : Color(red: 29/255, green: 29/255, blue: 31/255))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let tag = tag {
                    Text(tag)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(TCastPalette.secondaryText(dark))
                }
                if selected {
                    Text("✓")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(TCastPalette.secondaryText(dark))
                }
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 44, maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? (dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 3D unfold indicator (dual-fold 2 panels, tri-fold 3 panels)

public struct UnfoldIndicatorView: View {
    public var isTriFold: Bool
    public var dark: Bool
    @State private var unfolded = false

    public init(isTriFold: Bool, dark: Bool) {
        self.isTriFold = isTriFold
        self.dark = dark
    }

    private var angle: Double { unfolded ? 0 : 72 }

    public var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [TCastPalette.accent.opacity(dark ? 0.26 : 0.18), .clear], center: .center, startRadius: 8, endRadius: 110))
                .frame(width: 220, height: 220)

            if isTriFold {
                HStack(spacing: 3) {
                    panel
                        .rotation3DEffect(.degrees(-angle), axis: (x: 0, y: 1, z: 0), anchor: .trailing, perspective: 0.55)
                    panel
                    panel
                        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.55)
                }
            } else {
                HStack(spacing: 3) {
                    panel
                        .rotation3DEffect(.degrees(-angle), axis: (x: 0, y: 1, z: 0), anchor: .trailing, perspective: 0.55)
                    panel
                        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, perspective: 0.55)
                }
            }
        }
        .frame(height: 150)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true)) {
                unfolded = true
            }
        }
    }

    private var panel: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.22, green: 0.65, blue: 1.0), Color(red: 0.40, green: 0.24, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.2)
                )
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(Color.white.opacity(0.42)).frame(height: 3)
                Capsule().fill(Color.white.opacity(0.24)).frame(width: 34, height: 3)
            }
            .padding(.leading, 10)
            .padding(.bottom, 14)
        }
        .frame(width: isTriFold ? 60 : 80, height: isTriFold ? 104 : 110)
        .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 6)
    }
}

// MARK: - Slab blocked illustration

public struct SlabIndicatorArt: View {
    public var dark: Bool
    public init(dark: Bool) { self.dark = dark }

    public var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [TCastPalette.red.opacity(0.20), .clear], center: .center, startRadius: 8, endRadius: 72))
                .frame(width: 150, height: 150)
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(TCastPalette.secondaryText(dark), lineWidth: 2.2)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(TCastPalette.primaryText(dark).opacity(0.06)))
                .frame(width: 54, height: 100)
            Capsule()
                .fill(TCastPalette.red)
                .frame(width: 4.5, height: 86)
                .rotationEffect(.degrees(38))
                .shadow(color: TCastPalette.red.opacity(0.35), radius: 6, x: 0, y: 0)
        }
        .frame(height: 120)
    }
}

// MARK: - Startup splash animation

public struct SplashOverlayView: View {
    public var dark: Bool
    public var onFinish: () -> Void
    @ObservedObject private var lang = I18nManager.shared

    @State private var iconScale: CGFloat = 0.55
    @State private var textOp: Double = 0
    @State private var ringScale: CGFloat = 0.8
    @State private var ringOp: Double = 0.85
    @State private var barScale: CGFloat = 0.05
    @State private var rootOp: Double = 1

    public init(dark: Bool, onFinish: @escaping () -> Void) {
        self.dark = dark
        self.onFinish = onFinish
    }

    public var body: some View {
        ZStack {
            (dark
                ? LinearGradient(colors: [Color(red: 0.027, green: 0.05, blue: 0.11), Color(red: 0.05, green: 0.11, blue: 0.22), Color(red: 0.03, green: 0.06, blue: 0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
                : LinearGradient(colors: [Color(red: 0.92, green: 0.95, blue: 1.0), Color.white, Color(red: 0.90, green: 0.96, blue: 0.99)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .stroke(TCastPalette.accent, lineWidth: 2)
                        .frame(width: 150, height: 150)
                        .scaleEffect(ringScale)
                        .opacity(ringOp)
                    Text("T")
                        .font(.system(size: 46, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .frame(width: 92, height: 92)
                        .background(
                            LinearGradient(colors: [Color(red: 0.23, green: 0.75, blue: 1.0), Color(red: 0.42, green: 0.23, blue: 1.0)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                        )
                        .shadow(color: TCastPalette.accent.opacity(0.48), radius: 20, x: 0, y: 10)
                        .scaleEffect(iconScale)
                }
                .frame(width: 170, height: 170)

                Text("T-Cast")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundColor(TCastPalette.primaryText(dark))
                    .opacity(textOp)
                    .padding(.top, 16)

                Text(lang.t("splash_sub"))
                    .font(.system(size: 14))
                    .foregroundColor(TCastPalette.secondaryText(dark))
                    .opacity(textOp)
                    .padding(.top, 8)

                ZStack(alignment: .leading) {
                    Capsule().fill(TCastPalette.accent.opacity(0.16)).frame(width: 180, height: 4)
                    Capsule()
                        .fill(LinearGradient(colors: [Color(red: 0.23, green: 0.75, blue: 1.0), Color(red: 0.42, green: 0.23, blue: 1.0)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 180, height: 4)
                        .scaleEffect(x: barScale, y: 1, anchor: .leading)
                }
                .padding(.top, 32)
            }
        }
        .opacity(rootOp)
        .allowsHitTesting(true)
        .onAppear {
            withAnimation(.easeOut(duration: 0.85)) {
                iconScale = 1.0
                ringScale = 1.6
                ringOp = 0
            }
            withAnimation(.easeOut(duration: 0.95).delay(0.12)) {
                textOp = 1
                barScale = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.55) {
                withAnimation(.easeInOut(duration: 0.26)) { rootOp = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { onFinish() }
            }
        }
    }
}
