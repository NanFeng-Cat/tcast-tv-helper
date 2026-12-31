import SwiftUI

public struct MainDashboardView: View {
    @ObservedObject public var vm: TCastViewModel
    @ObservedObject public var lang: I18nManager
    public var platformLabel: String
    public var onPickApk: () -> Void

    @State private var showLangMenu = false
    @State private var narrowTab = 0

    public init(vm: TCastViewModel, platformLabel: String, onPickApk: @escaping () -> Void) {
        self.vm = vm
        self.platformLabel = platformLabel
        self.onPickApk = onPickApk
        self._lang = ObservedObject(wrappedValue: I18nManager.shared)
    }

    private enum Field: Hashable {
        case ip, port, mac, pkg, url, search
    }
    @FocusState private var focused: Field?

    public var body: some View {
        ZStack {
            ZStack {
                AuroraBackground(dark: $vm.darkMode)

                VStack(spacing: 14) {
                    topBar

                    GeometryReader { geo in
                        dashboardContent(width: geo.size.width, height: geo.size.height)
                    }
                }
                .padding(20)
                .background { keyboardShortcuts }
            }
            .preferredColorScheme(vm.darkMode ? .dark : .light)

            if showLangMenu {
                LanguageOverlay(isPresented: $showLangMenu, dark: vm.darkMode, topOffset: 66, trailingOffset: 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: showLangMenu)
    }

    @ViewBuilder
    private func dashboardContent(width: CGFloat, height: CGFloat) -> some View {
        let spacing: CGFloat = 14
        if width >= 1000 {
            let colsW = max(600, width - spacing * 2)
            let remoteW = max(260, min(330, colsW * 0.26))
            let connW = max(280, min(370, colsW * 0.28))
            let midW = max(260, colsW - remoteW - connW)
            HStack(alignment: .top, spacing: spacing) {
                remoteCard
                    .frame(width: remoteW, height: max(300, height))
                appsCard(listHeight: nil)
                    .frame(width: midW, height: max(300, height))
                connCard(logHeight: nil)
                    .frame(width: connW, height: max(300, height))
            }
        } else if width >= 680 {
            let leftW = max(280, min(330, width * 0.42))
            HStack(alignment: .top, spacing: spacing) {
                ScrollView {
                    remoteCard
                        .frame(maxWidth: .infinity)
                }
                .frame(width: leftW)
                ScrollView {
                    VStack(spacing: spacing) {
                        appsCard(listHeight: 230)
                        connCard(logHeight: 150)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                narrowTabBar
                ScrollView {
                    Group {
                        switch narrowTab {
                        case 0: remoteCard
                        case 1: appsCard(listHeight: 230)
                        default: connCard(logHeight: 150)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private var narrowTabBar: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                tabButton(index: 0, title: lang.t("tab_remote"))
                tabButton(index: 1, title: lang.t("tab_apps"))
                tabButton(index: 2, title: lang.t("tab_conn"))
            }
        }
    }

    private func tabButton(index: Int, title: String) -> some View {
        let selected = narrowTab == index
        return Button {
            withAnimation(.easeOut(duration: 0.2)) { narrowTab = index }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .bold : .medium))
                .foregroundColor(selected ? Color.white : TCastPalette.primaryText(vm.darkMode))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: TCastMetrics.controlHeight(38))
                .tcastGlass(
                    cornerRadius: 999,
                    tint: selected ? TCastPalette.accent : nil,
                    dark: vm.darkMode,
                    interactive: true
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Keyboard shortcuts (active only when not typing in a field)

    private var keyboardShortcuts: some View {
        ZStack {
            Button(action: { vm.sendKey("up") }) { Text("") }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button(action: { vm.sendKey("down") }) { Text("") }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button(action: { vm.sendKey("left") }) { Text("") }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(action: { vm.sendKey("right") }) { Text("") }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button(action: { vm.sendKey("ok") }) { Text("") }
                .keyboardShortcut(.return, modifiers: [])
            Button(action: { vm.sendKey("back") }) { Text("") }
                .keyboardShortcut(.escape, modifiers: [])
            Button(action: { vm.sendKey("back") }) { Text("") }
                .keyboardShortcut(.delete, modifiers: [])
        }
        .disabled(focused != nil || !vm.isConnected)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [TCastPalette.accent, TCastPalette.accentDeep], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "tv.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundColor(.white)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text("T-Cast")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                    Text("v1.2.0")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(TCastPalette.accent.opacity(vm.darkMode ? 0.22 : 0.14)))
                }
                Text("\(lang.t("top_sub")) · \(platformLabel)")
                    .font(.system(size: 11))
                    .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Spacer(minLength: 8)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    TCastStatusPill(text: vm.statusText, color: statusColor, dark: vm.darkMode)
                    themeButton(withText: true)
                    LanguageTriggerButton(dark: vm.darkMode, isOpen: showLangMenu) {
                        withAnimation(.easeOut(duration: 0.18)) { showLangMenu.toggle() }
                    }
                }
                HStack(spacing: 8) {
                    themeButton(withText: false)
                    LanguageTriggerButton(dark: vm.darkMode, isOpen: showLangMenu) {
                        withAnimation(.easeOut(duration: 0.18)) { showLangMenu.toggle() }
                    }
                }
            }
        }
    }

    private func themeButton(withText: Bool) -> some View {
        HoldGlassButton(
            icon: vm.darkMode ? "sun.max.fill" : "moon.fill",
            text: withText ? (vm.darkMode ? lang.t("theme_light") : lang.t("theme_dark")) : "",
            width: withText ? 86 : 44,
            height: 36,
            cornerRadius: 18,
            compact: true,
            dark: vm.darkMode
        ) {
            vm.darkMode.toggle()
        }
    }

    private var statusColor: Color {
        switch vm.statusKey {
        case "status_connected": return TCastPalette.green
        case "status_connecting": return TCastPalette.accent
        case "status_failed", "status_dropped": return TCastPalette.orange
        default: return TCastPalette.tertiaryText(vm.darkMode)
        }
    }

    // MARK: - Left: Remote card

    private var remoteCard: some View {
        VStack(spacing: 12) {
            cardHeader(title: lang.t("remote"), icon: "gamecontroller.fill") {
                HoldGlassButton(icon: "house.fill", text: "", width: 44, height: 36, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                    vm.sendKey("home")
                }
            }

            Text(vm.isConnected ? (vm.tvInfoText.isEmpty ? lang.t("status_connected") : vm.tvInfoText) : lang.t("remote_sub"))
                .font(.system(size: 11))
                .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            GlassGroup(spacing: 8) {
                dpad
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }

            GlassGroup(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    HoldGlassButton(icon: "arrow.uturn.left", text: lang.t("key_back"), height: 56, cornerRadius: 16, stacked: true, dark: vm.darkMode) { vm.sendKey("back") }
                    HoldGlassButton(icon: "house.fill", text: lang.t("key_home"), height: 56, cornerRadius: 16, stacked: true, dark: vm.darkMode) { vm.sendKey("home") }
                    HoldGlassButton(icon: "line.3.horizontal", text: lang.t("key_menu"), height: 56, cornerRadius: 16, stacked: true, dark: vm.darkMode) { vm.sendKey("menu") }

                    HoldGlassButton(icon: "speaker.wave.3.fill", text: lang.t("key_volup"), height: 56, cornerRadius: 16, repeatEnabled: true, stacked: true, dark: vm.darkMode) { vm.sendKey("volup") }
                    HoldGlassButton(icon: "power", text: lang.t("key_power"), height: 56, cornerRadius: 16, destructive: true, stacked: true, dark: vm.darkMode) { vm.sendKey("power") }
                    HoldGlassButton(icon: "speaker.wave.1.fill", text: lang.t("key_voldown"), height: 56, cornerRadius: 16, repeatEnabled: true, stacked: true, dark: vm.darkMode) { vm.sendKey("voldown") }

                    HoldGlassButton(icon: "chevron.up", text: lang.t("key_chup"), height: 56, cornerRadius: 16, repeatEnabled: true, stacked: true, dark: vm.darkMode) { vm.sendKey("chup") }
                    HoldGlassButton(icon: "speaker.slash.fill", text: lang.t("key_mute"), height: 56, cornerRadius: 16, stacked: true, dark: vm.darkMode) { vm.sendKey("mute") }
                    HoldGlassButton(icon: "chevron.down", text: lang.t("key_chdown"), height: 56, cornerRadius: 16, repeatEnabled: true, stacked: true, dark: vm.darkMode) { vm.sendKey("chdown") }
                }
            }

            Spacer(minLength: 0)

            Text(lang.t("remote_hint"))
                .font(.system(size: 10))
                .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .tcastGlass(cornerRadius: 24, dark: vm.darkMode)
    }

    private var dpad: some View {
        let s: CGFloat = 54
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Color.clear.frame(width: s, height: s)
                HoldGlassButton(icon: "arrow.up", text: "", width: s, height: s, cornerRadius: 27, dark: vm.darkMode) { vm.sendKey("up") }
                Color.clear.frame(width: s, height: s)
            }
            HStack(spacing: 8) {
                HoldGlassButton(icon: "arrow.left", text: "", width: s, height: s, cornerRadius: 27, dark: vm.darkMode) { vm.sendKey("left") }
                HoldGlassButton(text: "OK", width: s, height: s, cornerRadius: 27, prominent: true, dark: vm.darkMode) { vm.sendKey("ok") }
                HoldGlassButton(icon: "arrow.right", text: "", width: s, height: s, cornerRadius: 27, dark: vm.darkMode) { vm.sendKey("right") }
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: s, height: s)
                HoldGlassButton(icon: "arrow.down", text: "", width: s, height: s, cornerRadius: 27, dark: vm.darkMode) { vm.sendKey("down") }
                Color.clear.frame(width: s, height: s)
            }
        }
    }

    // MARK: - Middle: Apps & APK install card

    private func appsCard(listHeight: CGFloat?) -> some View {
        VStack(spacing: 12) {
            cardHeader(title: lang.t("apps_title"), icon: "square.grid.2x2.fill") {
                HStack(spacing: 8) {
                    Text("\(vm.apps.count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(TCastPalette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(TCastPalette.accent.opacity(0.16)))
                    HoldGlassButton(icon: "arrow.clockwise", text: lang.t("refresh"), height: 36, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                        vm.refreshApps()
                    }
                }
            }

            styledField(lang.t("search_pkg_hint"), text: $vm.searchText, field: .search, icon: "magnifyingglass")

            ScrollView {
                if vm.filteredApps.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "app.fill")
                            .font(.system(size: 28))
                            .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
                        Text(vm.apps.isEmpty
                             ? (vm.isConnected ? lang.t("refresh_apps") : lang.t("apps_empty_connect"))
                             : lang.tf("apps_no_match", vm.searchText))
                            .font(.system(size: 12))
                            .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, listHeight == nil ? 44 : 24)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(vm.filteredApps, id: \.self) { pkg in
                            appRow(pkg)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(minHeight: listHeight == nil ? 120 : listHeight, maxHeight: listHeight == nil ? .infinity : listHeight)

            Divider().opacity(vm.darkMode ? 0.18 : 0.12)

            HStack(spacing: 8) {
                Text(lang.t("push_title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                Spacer(minLength: 4)
                Text(lang.t("fill_hint"))
                    .font(.system(size: 10))
                    .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            styledField(lang.t("pkg_hint"), text: $vm.pkgInput, field: .pkg, icon: "shippingbox", mono: true)

            HStack(spacing: 8) {
                HoldGlassButton(icon: "folder.fill", text: lang.t("pick_apk"), height: 38, cornerRadius: 12, prominent: true, compact: true, dark: vm.darkMode) {
                    if vm.canInstall { onPickApk() }
                }
                .opacity(vm.canInstall ? 1.0 : 0.5)

                HoldGlassButton(text: lang.t("cancel"), width: 78, height: 38, cornerRadius: 12, destructive: vm.installActive, compact: true, dark: vm.darkMode) {
                    vm.cancelInstall()
                }
                .opacity(vm.installActive ? 1.0 : 0.5)
            }

            HStack(spacing: 8) {
                styledField(lang.t("url_hint"), text: $vm.urlInput, field: .url, icon: "link", mono: true)
                HoldGlassButton(text: lang.t("url_install"), width: 96, height: 38, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                    if vm.canInstall { vm.installFromUrl() }
                }
                .opacity(vm.canInstall ? 1.0 : 0.5)
            }

            VStack(alignment: .leading, spacing: 5) {
                if vm.installIndeterminate {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(TCastPalette.accent)
                } else {
                    ProgressView(value: vm.installProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(TCastPalette.accent)
                }
                Text(vm.installStatus)
                    .font(.system(size: 11))
                    .foregroundColor(TCastPalette.secondaryText(vm.darkMode))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .tcastGlass(cornerRadius: 24, dark: vm.darkMode)
    }

    private func appRow(_ pkg: String) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(TCastPalette.accent.opacity(vm.darkMode ? 0.22 : 0.14))
                Image(systemName: "app.fill")
                    .font(.system(size: 13))
                    .foregroundColor(TCastPalette.accent)
            }
            .frame(width: 28, height: 28)

            Text(pkg)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    HoldGlassButton(text: lang.t("fill"), width: 56, height: 30, cornerRadius: 10, compact: true, dark: vm.darkMode) {
                        vm.pkgInput = pkg
                    }
                    HoldGlassButton(text: lang.t("launch"), width: 58, height: 30, cornerRadius: 10, prominent: true, compact: true, dark: vm.darkMode) {
                        vm.launch(pkg)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(vm.darkMode ? 0.05 : 0.35))
        )
    }

    // MARK: - Right: Connection, WOL & logs

    private func connCard(logHeight: CGFloat?) -> some View {
        VStack(spacing: 10) {
            cardHeader(title: lang.t("conn_title"), icon: "wifi") {
                Text("UDP 6537 / TCP \(vm.portText)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
            }

            HStack(spacing: 8) {
                styledField(lang.t("tv_ip"), text: $vm.ip, field: .ip, icon: "network", mono: true)
                    .onSubmit { if !vm.isConnected { vm.connect() } }
                styledField(lang.t("port"), text: $vm.portText, field: .port, mono: true)
                    .frame(width: 86)
            }

            if !vm.foundDevices.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(vm.foundDevices) { d in
                                Button(action: {
                                    vm.ip = d.ip
                                    if !d.mac.isEmpty { vm.macText = d.mac }
                                }) {
                                    Text("\(d.name.isEmpty ? "TV" : d.name) · \(d.ip)")
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .frame(height: TCastMetrics.controlHeight(30))
                                        .tcastGlass(cornerRadius: 999, tint: TCastPalette.accent, dark: vm.darkMode, interactive: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                HoldGlassButton(text: lang.t("mode_label") + vm.modeTitle, height: 38, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                    vm.cycleMode()
                }
                HoldGlassButton(icon: "magnifyingglass", text: vm.isDiscovering ? lang.t("searching") : lang.t("search"), width: 104, height: 38, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                    vm.discover()
                }
            }

            HoldGlassButton(
                icon: vm.isConnected ? "xmark.circle.fill" : "link",
                text: vm.isConnected ? lang.t("disconnect") : (vm.isBusy ? lang.t("status_connecting") : lang.t("connect_tv")),
                height: 40,
                cornerRadius: 13,
                prominent: !vm.isConnected,
                destructive: vm.isConnected,
                dark: vm.darkMode
            ) {
                if vm.isConnected {
                    vm.disconnect()
                } else if !vm.isBusy {
                    vm.connect()
                }
            }

            Divider().opacity(vm.darkMode ? 0.18 : 0.12)

            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 12))
                    .foregroundColor(TCastPalette.orange)
                Text(lang.t("wol_title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(TCastPalette.primaryText(vm.darkMode))
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                styledField(lang.t("mac_hint"), text: $vm.macText, field: .mac, icon: nil, mono: true)
                HoldGlassButton(icon: "bolt.fill", text: lang.t("wol"), width: 82, height: 38, cornerRadius: 12, compact: true, dark: vm.darkMode) {
                    vm.sendWol()
                }
            }

            Text(vm.wolNote)
                .font(.system(size: 10))
                .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider().opacity(vm.darkMode ? 0.18 : 0.12)

            HStack(spacing: 8) {
                Text(lang.t("logs_title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                Spacer()
                GlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(action: {
                            PlatformClipboard.copy(vm.logText)
                            vm.log(lang.t("toast_copied"))
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.doc")
                                Text(lang.t("copy"))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .padding(.horizontal, 10)
                            .frame(height: TCastMetrics.controlHeight(28))
                            .tcastGlass(cornerRadius: 10, dark: vm.darkMode, interactive: true)
                        }
                        .buttonStyle(.plain)

                        Button(action: { vm.clearLog() }) {
                            HStack(spacing: 4) {
                                Image(systemName: "trash")
                                Text(lang.t("clear"))
                            }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                            .padding(.horizontal, 10)
                            .frame(height: TCastMetrics.controlHeight(28))
                            .tcastGlass(cornerRadius: 10, dark: vm.darkMode, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            logConsole(height: logHeight)
        }
        .padding(18)
        .tcastGlass(cornerRadius: 24, dark: vm.darkMode)
    }

    private func logConsole(height: CGFloat?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(vm.logText.isEmpty ? lang.t("log_empty") : vm.logText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(vm.darkMode ? Color.white.opacity(0.78) : Color.black.opacity(0.78))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("logBottom")
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(vm.darkMode ? Color.black.opacity(0.30) : Color.black.opacity(0.045))
            )
            .frame(minHeight: height ?? 90, maxHeight: height ?? .infinity)
            .onChange(of: vm.logText) {
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("logBottom", anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Shared small views

    private func cardHeader<Trailing: View>(title: String, icon: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(TCastPalette.accent)
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            trailing()
        }
    }

    private func styledField(_ placeholder: String, text: Binding<String>, field: Field, icon: String? = nil, mono: Bool = false) -> some View {
        HStack(spacing: 8) {
            if let ic = icon {
                Image(systemName: ic)
                    .font(.system(size: 12))
                    .foregroundColor(TCastPalette.tertiaryText(vm.darkMode))
            }
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 12))
                .foregroundColor(TCastPalette.primaryText(vm.darkMode))
                .focused($focused, equals: field)
                .disableAutocorrection(true)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
        }
        .padding(.horizontal, 11)
        .frame(height: TCastMetrics.controlHeight(36))
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(vm.darkMode ? Color.white.opacity(0.075) : Color.black.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    (focused == field ? TCastPalette.accent.opacity(0.75) : (vm.darkMode ? Color.white.opacity(0.14) : Color.black.opacity(0.10))),
                    lineWidth: focused == field ? 1.5 : 1
                )
        )
    }
}
