import Foundation
import SwiftUI
import Combine

private enum InstallMsgError: Error {
    case key(String)
}

/// Shared connection / remote / app / install view model for macOS and iOS.
/// All socket I/O runs on a single serial worker queue; @Published properties are updated on main thread.
public final class TCastViewModel: ObservableObject {
    @Published public var ip: String = ""
    @Published public var portText: String = "6553"
    @Published public var macText: String = ""
    @Published public var modeIndex: Int = 0 // 0 auto, 1 plaintext, 2 encrypted

    @Published public var isConnected: Bool = false
    @Published public var isBusy: Bool = false
    @Published public var isDiscovering: Bool = false
    @Published public var statusKey: String = "status_disconnected"
    @Published public var tvInfoText: String = ""

    @Published public var apps: [String] = []
    @Published public var searchText: String = ""
    @Published public var pkgInput: String = ""
    @Published public var urlInput: String = ""

    @Published public var installStatusKey: String = "install_status_default"
    @Published public var installStatusArg: String? = nil
    @Published public var installProgress: Double = 0
    @Published public var installIndeterminate: Bool = false
    @Published public var installActive: Bool = false

    @Published public var logText: String = ""
    @Published public var foundDevices: [DiscoveredDevice] = []
    @Published public var darkMode: Bool = true
    @Published public var wolNoteKey: String = "wol_note_default"
    @Published public var wolNoteArg: String? = nil

    public var statusText: String {
        I18nManager.shared.t(statusKey)
    }

    public var installStatus: String {
        let lang = I18nManager.shared
        if let a = installStatusArg { return lang.tf(installStatusKey, a) }
        return lang.t(installStatusKey)
    }

    public var wolNote: String {
        let lang = I18nManager.shared
        if let a = wolNoteArg { return lang.tf(wolNoteKey, a) }
        return lang.t(wolNoteKey)
    }

    private let transport = SocketTransport()
    private let worker = DispatchQueue(label: "tcast.socket.worker", qos: .userInitiated)
    private var keepaliveTimer: Timer?
    private var keepaliveBusy = false
    private var localServer: LocalApkServer?
    private let clientId: String

    private let cancelLock = NSLock()
    private var _cancelInstall = false
    private var cancelInstallFlag: Bool {
        get { cancelLock.lock(); defer { cancelLock.unlock() }; return _cancelInstall }
        set { cancelLock.lock(); _cancelInstall = newValue; cancelLock.unlock() }
    }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public init() {
        clientId = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())
    }

    deinit {
        keepaliveTimer?.invalidate()
        transport.closeTransport()
    }

    public var modeString: String {
        switch modeIndex {
        case 1: return "plaintext"
        case 2: return "encrypted"
        default: return "auto"
        }
    }

    public var modeKey: String {
        switch modeIndex {
        case 1: return "mode_plain"
        case 2: return "mode_enc"
        default: return "mode_auto"
        }
    }

    public var modeTitle: String {
        I18nManager.shared.t(modeKey)
    }

    public func cycleMode() {
        modeIndex = (modeIndex + 1) % 3
    }

    public var filteredApps: [String] {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return apps }
        return apps.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    public var canInstall: Bool {
        isConnected && !installActive && !pkgInput.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Logging (thread-safe, hops to main)

    public func log(_ line: String) {
        let formatted = "[\(Self.timeFmt.string(from: Date()))] \(line)"
        DispatchQueue.main.async {
            self.logText += formatted + "\n"
            if self.logText.count > 90000 {
                self.logText = String(self.logText.suffix(60000))
            }
        }
    }

    public func clearLog() {
        logText = ""
    }

    // MARK: - Connection

    public func connect() {
        guard !isBusy else { return }
        let lang = I18nManager.shared
        let host = ip.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            log(lang.t("toast_input_ip"))
            return
        }
        let port = min(65535, max(1, Int(portText.trimmingCharacters(in: .whitespaces)) ?? TCastProtocol.defaultPort))
        let mode = modeString
        let mTitle = modeTitle
        ip = host
        isBusy = true
        statusKey = "status_connecting"
        log("\(host):\(port) · \(mTitle) · \(lang.t("status_connecting"))")

        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                try self.transport.connectToTV(host: host, port: port, mode: mode, clientId: self.clientId)
                let tvType = self.transport.tvType
                let sw = self.transport.softwareVersion
                let enc = self.transport.encrypted
                let tvMac = self.transport.macAddress
                var appsList: [String] = []
                if let raw = try? self.transport.listAppsRaw() {
                    appsList = SocketTransport.extractPackages(raw)
                }
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.isBusy = false
                    self.statusKey = "status_connected"
                    if !tvMac.isEmpty { self.macText = tvMac }
                    let parts = [
                        tvType.isEmpty ? "Android TV" : tvType,
                        sw,
                        enc ? "AES" : I18nManager.shared.t("mode_plain")
                    ].filter { !$0.isEmpty }
                    self.tvInfoText = parts.joined(separator: " · ")
                    self.apps = appsList
                    self.log("\(self.statusText) · \(self.tvInfoText) · \(appsList.count) apps")
                    self.startKeepalive()
                }
            } catch {
                self.transport.closeTransport()
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.isBusy = false
                    self.statusKey = "status_failed"
                    self.log(I18nManager.shared.t("status_failed") + ": " + error.localizedDescription)
                }
            }
        }
    }

    public func disconnect() {
        cancelInstallFlag = true
        stopKeepalive()
        worker.async { [weak self] in
            guard let self = self else { return }
            self.transport.closeTransport()
            self.localServer?.stop()
            self.localServer = nil
        }
        isConnected = false
        isBusy = false
        installActive = false
        statusKey = "status_disconnected"
        tvInfoText = ""
        log(statusText)
    }

    private func handleConnectionDrop(_ reason: String) {
        guard isConnected else { return }
        stopKeepalive()
        worker.async { [weak self] in self?.transport.closeTransport() }
        isConnected = false
        statusKey = "status_dropped"
        installActive = false
        log(reason)
    }

    private func startKeepalive() {
        stopKeepalive()
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if !self.isConnected || self.isBusy || self.installActive || self.keepaliveBusy { return }
            self.keepaliveBusy = true
            self.worker.async {
                do {
                    _ = try self.transport.ping()
                    DispatchQueue.main.async { self.keepaliveBusy = false }
                } catch {
                    DispatchQueue.main.async {
                        self.keepaliveBusy = false
                        self.handleConnectionDrop(I18nManager.shared.t("status_dropped"))
                    }
                }
            }
        }
    }

    private func stopKeepalive() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = nil
    }

    // MARK: - Discovery & WOL

    public func discover() {
        guard !isDiscovering else { return }
        isDiscovering = true
        foundDevices = []
        log(I18nManager.shared.t("searching") + " (UDP 6537)…")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let devs = SocketTransport.discover(timeoutSec: 4.0, clientName: "T-Cast-Apple") { d in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if !self.foundDevices.contains(where: { $0.ip == d.ip }) {
                        self.foundDevices.append(d)
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isDiscovering = false
                self.foundDevices = devs
                if devs.isEmpty {
                    self.log(I18nManager.shared.t("apps_empty_connect"))
                } else {
                    self.log(devs.map { "\($0.name) (\($0.ip))" }.joined(separator: ", "))
                    if self.ip.trimmingCharacters(in: .whitespaces).isEmpty {
                        self.ip = devs[0].ip
                        if !devs[0].mac.isEmpty { self.macText = devs[0].mac }
                    }
                }
            }
        }
    }

    public func sendWol() {
        let lang = I18nManager.shared
        let mac = macText.trimmingCharacters(in: .whitespaces)
        guard TCastProtocol.parseMac(mac) != nil else {
            wolNoteKey = "toast_input_mac"
            wolNoteArg = nil
            log(wolNote)
            return
        }
        wolNoteKey = "wol_sending"
        wolNoteArg = nil
        log("Wake-on-LAN → \(mac)")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try SocketTransport.sendWol(mac: mac)
                DispatchQueue.main.async {
                    self?.wolNoteKey = "wol_sent"
                    self?.wolNoteArg = nil
                    self?.log(lang.t("wol_sent"))
                }
            } catch {
                DispatchQueue.main.async {
                    self?.wolNoteKey = "wol_fail"
                    self?.wolNoteArg = error.localizedDescription
                    self?.log(self?.wolNote ?? "")
                }
            }
        }
    }

    // MARK: - Remote & Apps

    public func sendKey(_ key: String) {
        guard isConnected else {
            log(I18nManager.shared.t("toast_connect_first"))
            return
        }
        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                try self.transport.sendKeyFast(key)
            } catch {
                DispatchQueue.main.async {
                    self.log("\(key): " + error.localizedDescription)
                }
            }
        }
    }

    public func refreshApps() {
        guard isConnected, !isBusy else {
            if !isConnected { log(I18nManager.shared.t("toast_connect_first")) }
            return
        }
        isBusy = true
        log(I18nManager.shared.t("refresh_apps") + "…")
        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                let raw = try self.transport.listAppsRaw()
                let pkgs = SocketTransport.extractPackages(raw)
                DispatchQueue.main.async {
                    self.apps = pkgs
                    self.isBusy = false
                    self.log("\(pkgs.count) apps")
                }
            } catch {
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.log(I18nManager.shared.t("status_failed") + ": " + error.localizedDescription)
                }
            }
        }
    }

    public func launch(_ pkg: String) {
        guard isConnected else { log(I18nManager.shared.t("toast_connect_first")); return }
        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                try self.transport.launch(pkg)
                DispatchQueue.main.async { self.log("Launch → \(pkg)") }
            } catch {
                DispatchQueue.main.async { self.log("\(pkg): " + error.localizedDescription) }
            }
        }
    }

    // MARK: - Install

    private func setInstallStatus(_ key: String, arg: String? = nil) {
        installStatusKey = key
        installStatusArg = arg
    }

    public func cancelInstall() {
        cancelInstallFlag = true
        if installActive {
            setInstallStatus("install_cancelled")
        }
    }

    public func installFromUrl() {
        let lang = I18nManager.shared
        guard isConnected else { log(lang.t("toast_connect_first")); return }
        guard !installActive else { log(lang.t("busy")); return }
        let url = urlInput.trimmingCharacters(in: .whitespaces)
        let pkg = pkgInput.trimmingCharacters(in: .whitespaces)
        guard !pkg.isEmpty else {
            setInstallStatus("toast_fill_pkg")
            log(installStatus)
            return
        }
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else {
            setInstallStatus("install_bad_url")
            log(installStatus)
            return
        }
        installActive = true
        installIndeterminate = true
        installProgress = 0
        setInstallStatus("install_sending_url")
        cancelInstallFlag = false

        worker.async { [weak self] in
            guard let self = self else { return }
            do {
                self.log("INSTALL → \(pkg) · \(url)")
                try self.performInstallSync(url: url, pkg: pkg, label: "App", sizeMb: "10")
                DispatchQueue.main.async {
                    self.installProgress = 1.0
                    self.installIndeterminate = false
                    self.setInstallStatus("install_ok")
                    self.installActive = false
                    self.log(I18nManager.shared.t("toast_install_done"))
                }
            } catch {
                DispatchQueue.main.async {
                    self.installIndeterminate = false
                    self.installActive = false
                    if let e = error as? InstallMsgError, case .key(let k) = e {
                        self.setInstallStatus(k)
                    } else {
                        self.setInstallStatus("install_fail_prefix", arg: error.localizedDescription)
                    }
                    self.log(self.installStatus)
                }
            }
        }
    }

    public func pushLocalApk(fileURL: URL) {
        let lang = I18nManager.shared
        guard isConnected else { log(lang.t("toast_connect_first")); return }
        guard !installActive else { log(lang.t("busy")); return }
        let pkg = pkgInput.trimmingCharacters(in: .whitespaces)
        guard !pkg.isEmpty else {
            setInstallStatus("toast_fill_pkg")
            log(installStatus)
            return
        }

        installActive = true
        installIndeterminate = true
        installProgress = 0
        setInstallStatus("install_prep_local")
        cancelInstallFlag = false
        log("\(fileURL.lastPathComponent) → LAN HTTP")

        worker.async { [weak self] in
            guard let self = self else { return }
            var tempURL: URL? = nil
            var server: LocalApkServer? = nil
            defer {
                server?.stop()
                self.localServer = nil
                if let t = tempURL { try? FileManager.default.removeItem(at: t) }
            }
            do {
                let accessing = fileURL.startAccessingSecurityScopedResource()
                defer { if accessing { fileURL.stopAccessingSecurityScopedResource() } }

                let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                let dst = tmpDir.appendingPathComponent("tcast_push_\(Int(Date().timeIntervalSince1970 * 1000)).apk")
                if FileManager.default.fileExists(atPath: dst.path) {
                    try FileManager.default.removeItem(at: dst)
                }
                try FileManager.default.copyItem(at: fileURL, to: dst)
                tempURL = dst

                let attrs = try FileManager.default.attributesOfItem(atPath: dst.path)
                let bytes = (attrs[.size] as? NSNumber)?.doubleValue ?? 0
                let sizeMb = String(format: "%.2f", bytes / (1024.0 * 1024.0))

                let srv = LocalApkServer(fileURL: dst, downloadName: "app.apk")
                server = srv
                self.localServer = srv
                let url = try srv.start(preferredPeer: self.transport.host)
                self.log("\(url) (\(sizeMb) MB)")

                try self.performInstallSync(url: url, pkg: pkg, label: fileURL.lastPathComponent, sizeMb: sizeMb)
                DispatchQueue.main.async {
                    self.installProgress = 1.0
                    self.installIndeterminate = false
                    self.setInstallStatus("install_ok")
                    self.installActive = false
                    self.log(I18nManager.shared.t("toast_install_done"))
                }
            } catch {
                DispatchQueue.main.async {
                    self.installIndeterminate = false
                    self.installActive = false
                    if let e = error as? InstallMsgError, case .key(let k) = e {
                        self.setInstallStatus(k)
                    } else {
                        self.setInstallStatus("install_fail_prefix", arg: error.localizedDescription)
                    }
                    self.log(self.installStatus)
                }
            }
        }
    }

    /// Must be called on `worker` queue.
    private func performInstallSync(url: String, pkg: String, label: String, sizeMb: String) throws {
        try transport.sendInstallRequest(url: url, pkg: pkg, label: label, versionCode: "1", sizeMb: sizeMb)
        let deadline = Date().addingTimeInterval(300)
        var lastPct = -1
        var notedConfirm = false

        while Date() < deadline {
            if cancelInstallFlag { throw InstallMsgError.key("install_cancelled") }
            let remain = max(0.1, min(1.5, deadline.timeIntervalSinceNow))
            let msgs = transport.readAvailable(remain)
            for m in msgs {
                guard let st = TCastProtocol.parseInstallStatus(m, pkg: pkg) else { continue }
                if st.kind == "INSTALL" && st.code == "denied" {
                    throw InstallMsgError.key("install_denied")
                }
                guard st.kind == "PROGRESS" else { continue }
                let segs = st.code.components(separatedBy: ":")
                let code = segs.first ?? ""

                if code == "1" {
                    var pct = -1
                    if segs.count > 1, let f = Double(segs[1]) { pct = Int(f) }
                    let shown = pct
                    if shown != lastPct && shown >= 0 {
                        lastPct = shown
                        DispatchQueue.main.async {
                            self.installProgress = Double(shown) / 100.0
                            self.installIndeterminate = false
                            self.setInstallStatus("install_dl_pct", arg: "\(shown)")
                        }
                        if shown % 10 == 0 || shown == 100 {
                            log("\(shown)%")
                        }
                    }
                } else if code == "3" {
                    DispatchQueue.main.async {
                        self.installProgress = 1.0
                        self.installIndeterminate = true
                        self.setInstallStatus("install_tv_installing")
                    }
                    if !notedConfirm {
                        log(I18nManager.shared.t("install_wait_confirm"))
                        notedConfirm = true
                    }
                } else if code == "5" {
                    return
                } else if code == "2" {
                    throw InstallMsgError.key("install_fail_dl")
                } else if code == "4" {
                    throw InstallMsgError.key("install_fail_pkg")
                } else {
                    if !notedConfirm && (st.code.lowercased().contains("confirm") || !code.isEmpty) {
                        log("\(I18nManager.shared.t("install_wait_confirm")) [\(st.code)]")
                        notedConfirm = true
                    }
                    DispatchQueue.main.async {
                        if !self.installIndeterminate {
                            self.setInstallStatus("install_wait_confirm")
                        }
                    }
                }
            }
        }
        throw InstallMsgError.key("install_timeout")
    }
}
