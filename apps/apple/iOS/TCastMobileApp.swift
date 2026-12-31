import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class AppOrientationDelegate: NSObject, UIApplicationDelegate {
    static var orientationMask: UIInterfaceOrientationMask = .portrait

    static func lockToGate(allowed: Bool) {
        let mask: UIInterfaceOrientationMask = allowed ? .allButUpsideDown : .portrait
        orientationMask = mask
        DispatchQueue.main.async {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                for w in scene.windows {
                    w.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
                }
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask), errorHandler: { _ in })
            }
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return Self.orientationMask
    }
}

@main
struct TCastMobileApp: App {
    @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var orientationDelegate
    @StateObject private var vm = TCastViewModel()
    @StateObject private var gate = GateModel()

    var body: some Scene {
        WindowGroup {
            MobileRootView(vm: vm, gate: gate)
                .modifier(HingeBridgeModifier(gate: gate))
                .preferredColorScheme(vm.darkMode ? .dark : .light)
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}

struct MobileRootView: View {
    @ObservedObject var vm: TCastViewModel
    @ObservedObject var gate: GateModel
    @ObservedObject private var lang = I18nManager.shared

    @State private var showImporter = false
    @State private var showLangMenu = false
    @State private var showSplash = true
    @State private var splashFinished = false
    @State private var didPlayEntrySplash = false
    @State private var splashId = UUID()

    private var isAllowed: Bool {
        if case .allowed = gate.state { return true }
        return false
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AuroraBackground(dark: $vm.darkMode)

            switch gate.state {
            case .checking:
                gateScaffold {
                    VStack(spacing: 18) {
                        ProgressView()
                            .scaleEffect(1.3)
                            .tint(TCastPalette.accent)
                        Text(lang.t("gate_checking"))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                        formSourceLine
                        deviceFooter
                    }
                }

            case .allowed(let detail):
                MainDashboardView(
                    vm: vm,
                    platformLabel: gate.allowedTitle.isEmpty ? detail : gate.allowedTitle,
                    onPickApk: { showImporter = true }
                )
                .fileImporter(
                    isPresented: $showImporter,
                    allowedContentTypes: [UTType(filenameExtension: "apk") ?? .data],
                    allowsMultipleSelection: false
                ) { result in
                    switch result {
                    case .success(let urls):
                        if let url = urls.first {
                            vm.pushLocalApk(fileURL: url)
                        }
                    case .failure(let err):
                        let ns = err as NSError
                        if ns.code != NSUserCancelledError {
                            vm.log("APK: " + err.localizedDescription)
                        }
                    }
                }

            case .hingeNeedsOpen:
                gateScaffold {
                    VStack(spacing: 18) {
                        UnfoldIndicatorView(isTriFold: gate.isTriFold, dark: vm.darkMode)

                        Text(lang.t("unfold_badge"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(TCastPalette.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(TCastPalette.accent.opacity(0.14)))

                        Text(lang.t("fold_need_open"))
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .multilineTextAlignment(.center)

                        Text(lang.t("fold_need_open_sub") + "\n" + lang.t("gate_note_hinge"))
                            .font(.system(size: 13))
                            .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                            .lineSpacing(4)

                        recheckButton
                        formSourceLine
                        deviceFooter
                    }
                }

            case .spoofBlocked(let reason):
                gateScaffold {
                    VStack(spacing: 16) {
                        Image(systemName: "shield.slash.fill")
                            .font(.system(size: 50))
                            .foregroundColor(TCastPalette.orange)
                        Text(lang.t("spoof_title"))
                            .font(.system(size: 23, weight: .bold))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                        Text(reason)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                        recheckButton
                        deviceFooter
                    }
                }

            case .unsupported:
                gateScaffold {
                    VStack(spacing: 18) {
                        SlabIndicatorArt(dark: vm.darkMode)
                        Text(lang.t("slab_title"))
                            .font(.system(size: 26, weight: .bold))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                        Text(lang.t("slab_sub"))
                            .font(.system(size: 14))
                            .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                        recheckButton
                        formSourceLine
                        deviceFooter
                    }
                }
            }

            if !isAllowed {
                LanguageTriggerButton(dark: vm.darkMode, isOpen: showLangMenu) {
                    withAnimation(.easeOut(duration: 0.18)) { showLangMenu.toggle() }
                }
                .padding(.top, 14)
                .padding(.trailing, 18)
            }

            if showSplash {
                makeSplash()
                    .zIndex(500)
            }

            if showLangMenu {
                LanguageOverlay(isPresented: $showLangMenu, dark: vm.darkMode, topOffset: 54, trailingOffset: 18)
                    .zIndex(999)
            }
        }
        .onAppear {
            AppOrientationDelegate.lockToGate(allowed: isAllowed)
            gate.initialCheck()
            applyOrientation()
        }
        .onChange(of: gate.state) {
            applyOrientation()
            handleSplashForGate()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            switch gate.state {
            case .unsupported, .spoofBlocked:
                gate.initialCheck()
            default:
                break
            }
        }
    }

    private func makeSplash() -> some View {
        let id = splashId
        return SplashOverlayView(dark: vm.darkMode) {
            if splashId == id {
                showSplash = false
                splashFinished = true
            }
        }
        .id(id)
    }

    private func applyOrientation() {
        AppOrientationDelegate.lockToGate(allowed: isAllowed)
    }

    private func handleSplashForGate() {
        switch gate.state {
        case .allowed:
            if !didPlayEntrySplash {
                didPlayEntrySplash = true
                if splashFinished {
                    splashId = UUID()
                    withAnimation(.easeIn(duration: 0.15)) { showSplash = true }
                }
            }
        default:
            if !didPlayEntrySplash {
                splashId = UUID()
                showSplash = false
                splashFinished = true
            }
        }
    }

    private var recheckButton: some View {
        HoldGlassButton(text: lang.t("recheck"), width: 150, height: 42, cornerRadius: 21, dark: vm.darkMode) {
            showLangMenu = false
            gate.initialCheck()
            applyOrientation()
        }
    }

    private var formSourceLine: some View {
        VStack(spacing: 4) {
            Text(lang.t("form_prefix") + gate.formLabel)
            Text(lang.t("source_prefix") + gate.sourceLabel)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
        .padding(.top, 4)
    }

    private var deviceFooter: some View {
        Text("\(gate.modelCode) · hw.machine: \(gate.hwModelCode)")
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
            .padding(.top, 6)
    }

    private func gateScaffold<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        GeometryReader { geo in
            ScrollView {
                VStack {
                    Spacer(minLength: 0)
                    content()
                        .padding(28)
                        .frame(maxWidth: 520)
                        .tcastGlass(cornerRadius: 30, dark: vm.darkMode)
                        .padding(.horizontal, 20)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: geo.size.height)
            }
        }
    }
}
