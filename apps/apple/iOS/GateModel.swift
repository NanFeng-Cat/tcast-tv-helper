import Foundation
import Darwin
import Combine

public enum GateState: Equatable {
    case checking
    case allowed(String) // detail label
    case hingeNeedsOpen(stage: Int) // 1 closed, 2 partial/unknown — both show unfold prompt
    case spoofBlocked(String) // reason
    case unsupported(String) // slab phone — fixed localized "该机型不支持" title
}

public final class GateModel: ObservableObject {
    public static var unsupportedText: String { I18nManager.shared.t("slab_title") }

    @Published public private(set) var state: GateState = .checking
    @Published public private(set) var modelCode: String = ""
    @Published public private(set) var hwModelCode: String = ""
    @Published public private(set) var formCode: String = "unknown" // slab, fold, trifold, tablet, unknown
    @Published public private(set) var formSource: String = "sys" // phys, web, sys, local
    @Published public private(set) var isTriFold: Bool = false

    private var everSawHinge = false
    private var lastHingeStage: Int = 0
    private var lookupDone = false
    private var lookupStarted = false
    private var lookupGeneration = 0

    public init() {
        let m = Self.readUtsMachine()
        let hw = Self.readSysctlMachine("hw.machine")
        self.modelCode = m
        self.hwModelCode = hw
    }

    public var formLabel: String {
        let lang = I18nManager.shared
        switch formCode {
        case "fold": return lang.t("form_fold")
        case "trifold": return lang.t("form_trifold")
        case "tablet": return lang.t("form_tablet")
        case "slab": return lang.t("form_slab")
        case "pc": return lang.t("form_pc")
        default: return lang.t("form_unknown")
        }
    }

    public var sourceLabel: String {
        let lang = I18nManager.shared
        switch formSource {
        case "phys": return lang.t("src_phys")
        case "web": return lang.t("src_web")
        case "local": return lang.t("src_local")
        default: return lang.t("src_sys")
        }
    }

    public var allowedTitle: String {
        "\(formLabel) · \(modelCode)"
    }

    // MARK: - Hardware model reading (utsname.machine + hw.machine cross-check)

    public static func readUtsMachine() -> String {
        var sys = utsname()
        uname(&sys)
        return withUnsafePointer(to: &sys.machine) { ptr in
            String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
        }
    }

    public static func readSysctlMachine(_ key: String) -> String {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buf, &size, nil, 0) == 0 else { return "" }
        return String(cString: buf)
    }

    private func simulatorReason() -> String? {
        #if targetEnvironment(simulator)
        return "Running in iOS Simulator (targetEnvironment simulator)"
        #else
        let env = ProcessInfo.processInfo.environment
        if env["SIMULATOR_DEVICE_NAME"] != nil || env["SIMULATOR_ROOT"] != nil {
            return "Simulator environment variables detected"
        }
        return nil
        #endif
    }

    private func spoofReason() -> String? {
        if let r = simulatorReason() { return r }

        let m = modelCode
        let hw = hwModelCode
        if m.isEmpty || hw.isEmpty {
            return "utsname.machine / hw.machine unavailable"
        }
        if m != hw {
            return "Model mismatch: utsname=\(m), hw.machine=\(hw)"
        }
        if m.range(of: #"^i(Phone|Pad)[0-9]+,[0-9]+$"#, options: .regularExpression) == nil {
            return "Unexpected hardware identifier: \(m)"
        }
        if let envInject = ProcessInfo.processInfo.environment["DYLD_INSERT_LIBRARIES"], !envInject.isEmpty {
            return "DYLD_INSERT_LIBRARIES injection detected"
        }
        return nil
    }

    // MARK: - Gate evaluation

    public func initialCheck() {
        if let reason = spoofReason() {
            state = .spoofBlocked(reason)
            return
        }

        let m = modelCode
        if m.hasPrefix("iPad") {
            formCode = "tablet"
            isTriFold = false
            formSource = "sys"
            state = .allowed(allowedTitle)
            return
        }

        // Restore previously verified online classification first so offline / outer-display launches never misclassify a fold.
        if let cached = UserDefaults.standard.string(forKey: cacheKey(for: m)), !cached.isEmpty {
            applyCachedForm(cached)
            lookupDone = true
            applyFormGate()
            startOnlineLookupIfNeeded(forceRefreshInBackground: true)
            return
        }

        state = .checking
        if !everSawHinge && formCode != "fold" && formCode != "trifold" {
            formCode = "unknown"
            formSource = "sys"
        }
        startOnlineLookupIfNeeded(forceRefreshInBackground: false)

        let gen = lookupGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { [weak self] in
            guard let self = self, self.lookupGeneration == gen, self.state == .checking else { return }
            self.lookupDone = true
            if !self.everSawHinge && self.formCode == "unknown" {
                self.formCode = "slab"
                self.formSource = "sys"
            }
            self.applyFormGate()
        }
    }

    private func cacheKey(for id: String) -> String {
        "tcast_model_form_v2_" + id
    }

    private func applyCachedForm(_ raw: String) {
        if raw == "trifold" {
            formCode = "trifold"
            isTriFold = true
        } else if raw == "fold" {
            formCode = "fold"
        } else if raw == "tablet" {
            formCode = "tablet"
        } else {
            formCode = "slab"
        }
        formSource = "local"
    }

    private func applyFormGate() {
        if let reason = spoofReason() {
            state = .spoofBlocked(reason)
            return
        }

        if formCode == "tablet" || modelCode.hasPrefix("iPad") {
            formCode = "tablet"
            state = .allowed(allowedTitle)
            return
        }

        if formCode == "fold" || formCode == "trifold" {
            if everSawHinge {
                state = stateForStage(lastHingeStage)
            } else {
                // Known foldable whose hinge callback is not currently exposed (outer screen / older OS):
                // always stay on "please unfold" prompt, NEVER demote to slab-unsupported.
                state = .hingeNeedsOpen(stage: 2)
            }
            return
        }

        if formCode == "slab" || (lookupDone && formCode == "unknown" && !everSawHinge) {
            if formCode == "unknown" { formCode = "slab" }
            state = .unsupported(modelCode)
            return
        }

        if everSawHinge {
            if formCode != "fold" && formCode != "trifold" { formCode = isTriFold ? "trifold" : "fold" }
            formSource = "phys"
            state = stateForStage(lastHingeStage)
            return
        }

        state = .checking
    }

    private func stateForStage(_ stage: Int) -> GateState {
        if stage == 3 {
            return .allowed(allowedTitle)
        }
        return .hingeNeedsOpen(stage: stage == 1 ? 1 : 2)
    }

    /// Called from HingeBridge whenever system hinge context changes (any thread).
    public func handleHingeCallback(hasHinge: Bool, stage: Int) {
        DispatchQueue.main.async {
            // iPad is a tablet: physical hinge context from a shared app layout must never block it.
            if self.formCode == "tablet" || self.modelCode.hasPrefix("iPad") {
                if self.state != .allowed(self.allowedTitle) {
                    self.state = .allowed(self.allowedTitle)
                }
                return
            }

            // Spoof must always pass first
            if let reason = self.spoofReason() {
                self.state = .spoofBlocked(reason)
                return
            }

            if hasHinge {
                self.everSawHinge = true
                self.lastHingeStage = stage
                if self.formCode != "trifold" { self.formCode = "fold" }
                self.formSource = "phys"
                self.applyFormGate()
                return
            }

            // context.hinge == nil: either outer screen / folded state on a foldable, or a non-fold device.
            self.lastHingeStage = 1
            if self.everSawHinge || self.formCode == "fold" || self.formCode == "trifold" {
                self.applyFormGate()
                return
            }

            // Never saw a hinge and not a known foldable: do not guess by ratio, wait for model lookup to finish.
            if self.lookupDone || self.state != .checking {
                self.formCode = "slab"
                if self.formSource != "web" { self.formSource = "sys" }
                self.state = .unsupported(self.modelCode)
            } else {
                self.state = .checking
            }
        }
    }

    // MARK: - Online model lookup (ipsw.me identifier -> marketing name, Wikipedia fallback)

    private func classifyName(_ name: String) -> String {
        let s = name.lowercased()
        if s.contains("tri-fold") || s.contains("trifold") || s.contains("triple-fold") { return "trifold" }
        if s.contains("fold") || s.contains("flip") || s.range(of: #"\bduo\b"#, options: .regularExpression) != nil { return "fold" }
        if s.contains("ipad") { return "tablet" }
        return "slab"
    }

    private func startOnlineLookupIfNeeded(forceRefreshInBackground: Bool) {
        if lookupStarted && !forceRefreshInBackground { return }
        lookupStarted = true
        lookupGeneration += 1
        let gen = lookupGeneration
        let code = modelCode

        fetchIPSWName(modelCode: code) { [weak self] name in
            if let name = name {
                let form = self?.classifyName(name) ?? "slab"
                self?.storeOnlineResult(form: form, code: code, gen: gen)
                return
            }
            self?.fetchWikiForm(modelCode: code) { form in
                if let form = form {
                    self?.storeOnlineResult(form: form, code: code, gen: gen)
                } else {
                    DispatchQueue.main.async {
                        guard let self = self, self.lookupGeneration == gen else { return }
                        self.lookupDone = true
                        if !self.everSawHinge && self.formCode == "unknown" {
                            self.formCode = "slab"
                            self.formSource = "sys"
                        }
                        self.applyFormGate()
                    }
                }
            }
        }
    }

    private func storeOnlineResult(form: String, code: String, gen: Int) {
        UserDefaults.standard.set(form, forKey: cacheKey(for: code))
        DispatchQueue.main.async {
            guard self.lookupGeneration == gen else { return }
            self.lookupDone = true
            // Physical hinge evidence outranks a generic marketing-name guess for fold/trifold distinction.
            if !(self.everSawHinge && form == "slab") {
                if form == "trifold" {
                    self.formCode = "trifold"
                    self.isTriFold = true
                    self.formSource = "web"
                } else if form == "fold" {
                    if self.formCode != "trifold" { self.formCode = "fold" }
                    self.formSource = self.everSawHinge ? "phys" : "web"
                } else {
                    if self.everSawHinge || self.formCode == "fold" || self.formCode == "trifold" {
                        // Never let a web slab label override real fold evidence.
                    } else {
                        self.formCode = form
                        self.formSource = "web"
                    }
                }
            }
            self.applyFormGate()
        }
    }

    private func fetchIPSWName(modelCode: String, completion: @escaping (String?) -> Void) {
        guard var comps = URLComponents(string: "https://api.ipsw.me/v4/device/\(modelCode)") else {
            completion(nil); return
        }
        comps.queryItems = [URLQueryItem(name: "type", value: "ipsw")]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.5
        req.setValue("TCastModelCheck/1.2", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = obj["name"] as? String, !name.isEmpty else {
                completion(nil)
                return
            }
            completion(name)
        }.resume()
    }

    private func fetchWikiForm(modelCode: String, completion: @escaping (String?) -> Void) {
        guard var comps = URLComponents(string: "https://en.wikipedia.org/w/api.php") else {
            completion(nil); return
        }
        comps.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srlimit", value: "3"),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "srsearch", value: "\"\(modelCode)\""),
        ]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.5
        req.setValue("TCastModelCheck/1.2", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let query = root["query"] as? [String: Any],
                  let search = query["search"] as? [[String: Any]] else {
                completion(nil)
                return
            }
            for item in search {
                let raw = (item["snippet"] as? String) ?? ""
                let clean = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                let pat = "(?<![A-Za-z0-9])" + NSRegularExpression.escapedPattern(for: modelCode) + "(?![A-Za-z0-9])"
                guard clean.range(of: pat, options: .regularExpression) != nil else { continue }
                let low = clean.lowercased()
                if low.contains("tri-fold") || low.contains("trifold") {
                    completion("trifold"); return
                }
                if low.contains("foldable") || low.contains("fold") {
                    completion("fold"); return
                }
            }
            completion(nil)
        }.resume()
    }
}
