import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct TCastMacApp: App {
    @StateObject private var vm = TCastViewModel()

    var body: some Scene {
        WindowGroup("T-Cast") {
            MacRootView(vm: vm)
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

struct MacRootView: View {
    @ObservedObject var vm: TCastViewModel
    @ObservedObject private var lang = I18nManager.shared

    var body: some View {
        MainDashboardView(
            vm: vm,
            platformLabel: lang.t("form_pc") + " · macOS",
            onPickApk: pickApk
        )
        .frame(minWidth: 1000, idealWidth: 1240, maxWidth: .infinity, minHeight: 680, idealHeight: 800, maxHeight: .infinity)
        .onAppear {
            let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            vm.darkMode = isDark
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            vm.disconnect()
        }
    }

    private func pickApk() {
        let panel = NSOpenPanel()
        panel.title = lang.t("pick_apk")
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            vm.pushLocalApk(fileURL: url)
        }
    }
}
