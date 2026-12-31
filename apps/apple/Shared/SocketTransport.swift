import Foundation
import Darwin

/// POSIX BSD-socket TCP client + UDP discovery + WOL (used by both macOS and iOS).
public final class SocketTransport {
    private var fd: Int32 = -1
    private var buffer: [UInt8] = []
    private let lock = NSLock()

    public var host = ""
    public var port = TCastProtocol.defaultPort
    public var mode = "auto" // auto | plaintext | encrypted
    public var encrypted = false
    public var functionCode = ""
    public var tvType = ""
    public var softwareVersion = ""
    public private(set) var macAddress = ""
    public private(set) var safeInfo: [String: String] = [:]

    public private(set) var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return fd >= 0
    }

    public init() {}

    deinit { closeTransport() }

    public func closeTransport() {
        lock.lock()
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        buffer.removeAll(keepingCapacity: false)
        encrypted = false
        lock.unlock()
    }

    private func openSocket() throws {
        closeTransport()
        let s = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        if s < 0 { throw TCastError.socketFailed("socket() failed: \(errno)") }

        var yes: Int32 = 1
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var ipAddr = in_addr()
        guard host.withCString({ inet_pton(AF_INET, $0, &ipAddr) }) == 1 else {
            Darwin.close(s)
            throw TCastError.socketFailed("Invalid IPv4 address: \(host)")
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port).bigEndian)
        addr.sin_addr = ipAddr

        let r = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard r == 0 else {
            let e = errno
            Darwin.close(s)
            throw TCastError.socketFailed("connect(\(host):\(port)) failed: \(String(cString: strerror(e)))")
        }

        var rtv = timeval(tv_sec: 0, tv_usec: 400000)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
        fd = s
        buffer.removeAll()
    }

    public func sendText(_ text: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard fd >= 0 else { throw TCastError.notConnected }
        let raw = Data(text.utf8)
        // Protocol rule: 159 identity frames are ALWAYS plaintext even when AES is active.
        let body = (encrypted && !text.hasPrefix("159")) ? (try TCastProtocol.aesEncrypt(raw)) : raw
        let framed = TCastProtocol.frame(body)
        try framed.withUnsafeBytes { ptr in
            var sent = 0
            let total = ptr.count
            guard let base = ptr.baseAddress else { return }
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    throw TCastError.socketFailed("send failed: \(String(cString: strerror(errno)))")
                }
                sent += n
            }
        }
    }

    private func applyIdentityState(_ msgs: [String], allowSwitch: Bool) {
        for m in msgs {
            let parts = m.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ">>")
            guard let first = parts.first, first == "159" else { continue }
            if parts.count > 8 { tvType = parts[8]; safeInfo["tv_type"] = parts[8] }
            if parts.count > 3 { softwareVersion = parts[3]; safeInfo["software_version"] = parts[3] }
            if parts.count > 10 { functionCode = parts[10]; safeInfo["function_code"] = parts[10] }
            if parts.count > 5 && !parts[5].isEmpty { macAddress = parts[5]; safeInfo["mac"] = parts[5] }
            if allowSwitch && parts.count > 6 {
                let tok = parts[6].trimmingCharacters(in: .whitespaces)
                if tok.isEmpty { encrypted = false }
                else if let v = Int(tok) { encrypted = (v == 1) }
            }
        }
    }

    private func decodeFrame(_ rf: Data) -> String? {
        if let s = String(data: rf, encoding: .utf8), TCastProtocol.isProtocolText(s) {
            applyIdentityState([s], allowSwitch: mode == "auto")
            return s
        }
        if rf.count > 0 && rf.count % 16 == 0, let plain = try? TCastProtocol.aesDecrypt(rf), let s = String(data: plain, encoding: .utf8), TCastProtocol.isProtocolText(s) {
            encrypted = true
            applyIdentityState([s], allowSwitch: mode == "auto")
            return s
        }
        if !encrypted { return String(decoding: rf, as: UTF8.self) }
        return nil
    }

    public func readAvailable(_ waitSec: Double, stopWhen: (([String]) -> Bool)? = nil) -> [String] {
        var collected: [String] = []
        let deadline = Date().addingTimeInterval(waitSec)
        var lastBeat = Date()

        while Date() < deadline {
            lock.lock()
            guard fd >= 0 else { lock.unlock(); break }
            let currentFd = fd
            var tv = timeval(tv_sec: 0, tv_usec: 120000)
            setsockopt(currentFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var tmp = [UInt8](repeating: 0, count: 32768)
            let n = Darwin.recv(currentFd, &tmp, tmp.count, 0)
            lock.unlock()

            if n > 0 {
                lock.lock()
                buffer.append(contentsOf: tmp.prefix(n))
                if let frames = try? TCastProtocol.extractRawFrames(&buffer) {
                    for f in frames {
                        if let s = decodeFrame(f) { collected.append(s) }
                    }
                } else {
                    // Only clear buffer on genuine invalid length error (extractRawFrames leaves partial frames intact otherwise)
                    if buffer.count >= 4 {
                        let nHead = (Int(buffer[0]) << 24) | (Int(buffer[1]) << 16) | (Int(buffer[2]) << 8) | Int(buffer[3])
                        if nHead <= 0 || nHead > TCastProtocol.maxFrame { buffer.removeAll() }
                    }
                }
                lock.unlock()
            }

            if let stopWhen = stopWhen, stopWhen(collected) { break }
            if waitSec > 3.0 && encrypted && Date().timeIntervalSince(lastBeat) > 2.0 {
                try? sendText("150>>")
                lastBeat = Date()
            }
        }
        return collected
    }

    public func connectToTV(host: String, port: Int, mode: String, clientId: String) throws {
        self.host = host
        self.port = port
        self.mode = mode
        self.encrypted = false
        self.safeInfo.removeAll()
        self.functionCode = ""
        self.macAddress = ""

        try openSocket()
        let clientName = "T-Cast-Apple"

        if mode == "plaintext" {
            try sendText("159>>1>>0")
            _ = readAvailable(0.8) { ms in ms.contains { $0.hasPrefix("159") } }
            return
        }

        let secureHello = "159>>\(clientName)>>1>>\(clientId)>>1>>1"
        if mode == "encrypted" {
            try sendText(secureHello)
            let msgs = readAvailable(1.0) { ms in ms.contains { $0.hasPrefix("159") } }
            if msgs.isEmpty {
                try? sendText("159>>1>>0")
                _ = readAvailable(0.6)
            }
            applyIdentityState(msgs, allowSwitch: false)
            encrypted = true
            return
        }

        // auto: legacy plaintext first, fallback to official 6-field identity hello on fresh socket
        try sendText("159>>1>>0")
        var msgs = readAvailable(0.9) { ms in ms.contains { $0.hasPrefix("159") } }
        applyIdentityState(msgs, allowSwitch: true)
        if encrypted || !msgs.isEmpty { return }

        try openSocket()
        try sendText(secureHello)
        msgs = readAvailable(1.0) { ms in ms.contains { $0.hasPrefix("159") } }
        applyIdentityState(msgs, allowSwitch: true)
        if !msgs.isEmpty || encrypted { return }

        // Final fallback for silent legacy firmware
        try sendText("159>>1>>0")
        _ = readAvailable(0.4)
    }

    public func ping() throws -> String {
        _ = readAvailable(0.2)
        try sendText("150>>")
        let ms = readAvailable(2.0) { ms in ms.contains { TCastProtocol.isProtocolText($0) } }
        if let y = ms.first(where: { $0.contains("YES") }) { return y }
        if let first = ms.first { return first }
        try sendText("234>>")
        let ms2 = readAvailable(1.5) { ms in ms.contains { TCastProtocol.isProtocolText($0) } }
        if let first = ms2.first { return first }
        throw TCastError.socketFailed("No heartbeat reply")
    }

    public func sendKeyFast(_ key: String) throws {
        let code = try TCastProtocol.resolveKeyCode(key, functionCode: functionCode)
        try sendText("149>>\(code)")
    }

    public func listAppsRaw() throws -> [String] {
        _ = readAvailable(0.2)
        try sendText("223>>GET")
        return readAvailable(4.0) { ms in ms.joined().count > 40 }
    }

    public static func extractPackages(_ rawMsgs: [String]) -> [String] {
        let raw = rawMsgs.joined(separator: "\n")
        guard let regex = try? NSRegularExpression(pattern: #"[a-zA-Z][a-zA-Z0-9_]*(?:\.[a-zA-Z][a-zA-Z0-9_]*)+"#) else { return [] }
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        var pkgs: [String] = []
        for m in regex.matches(in: raw, options: [], range: nsRange) {
            if let r = Range(m.range, in: raw) {
                let p = String(raw[r])
                if p.hasPrefix("android.intent") || p.hasPrefix("android.category") || p.contains("MagiConnect") { continue }
                if !pkgs.contains(p) { pkgs.append(p) }
            }
        }
        return pkgs.sorted()
    }

    public func launch(_ pkg: String) throws {
        let json = "{\"action\":\"android.intent.action.MAIN\",\"component\":{\"pkg\":\"\(TCastProtocol.jsonEsc(pkg))\"},\"category\":\"android.intent.category.LEANBACK_LAUNCHER\"}"
        _ = readAvailable(0.2)
        try sendText("263>>1>>\(json)")
        _ = readAvailable(2.0) { ms in ms.contains { $0.hasPrefix("263>>") } }
    }

    public func sendInstallRequest(url: String, pkg: String, label: String, versionCode: String, sizeMb: String) throws {
        guard url.hasPrefix("http://") || url.hasPrefix("https://") else { throw TCastError.badURL }
        let md5 = TCastProtocol.md5Hex(url)
        let fields = ["223", "INSTALL", pkg, label, url, "2", versionCode, sizeMb, "", "", "", md5]
        _ = readAvailable(0.2)
        try sendText(fields.joined(separator: ">>"))
    }

    // MARK: - UDP discovery & WOL

    public static func discover(timeoutSec: Double, clientName: String, onFound: (DiscoveredDevice) -> Void) -> [DiscoveredDevice] {
        let safe = clientName.replacingOccurrences(of: ":", with: " ").replacingOccurrences(of: "&#058", with: " ")
        let cid = String(format: "%lx", Int(Date().timeIntervalSince1970 * 1000))

        var sock: Int32 = -1
        for p in 6537...6557 {
            let s = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
            if s < 0 { continue }
            var yes: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(s, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(p).bigEndian)
            addr.sin_addr = in_addr(s_addr: INADDR_ANY)
            let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 {
                sock = s
                break
            }
            Darwin.close(s)
        }

        if sock < 0 {
            sock = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
            if sock < 0 { return [] }
            var yes: Int32 = 1
            setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        }

        defer { Darwin.close(sock) }

        let base = "1:\(Int(Date().timeIntervalSince1970 * 1000)):\(safe):PHONE:1:\(safe):\(cid):0:0\u{0}"
        let pkt = Array(base.utf8)
        var bcastAddrs: [in_addr_t] = [htonl(INADDR_BROADCAST)]
        var ifap: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifap) == 0, let firstIf = ifap {
            defer { freeifaddrs(firstIf) }
            var cur: UnsafeMutablePointer<ifaddrs>? = firstIf
            while let c = cur {
                let flags = Int32(c.pointee.ifa_flags)
                if (flags & IFF_UP) != 0, (flags & IFF_BROADCAST) != 0, (flags & IFF_LOOPBACK) == 0,
                   let ba = c.pointee.ifa_broadaddr, Int32(ba.pointee.sa_family) == AF_INET {
                    let sin = ba.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    if !bcastAddrs.contains(sin.sin_addr.s_addr) { bcastAddrs.append(sin.sin_addr.s_addr) }
                }
                cur = c.pointee.ifa_next
            }
        }

        for baddr in bcastAddrs {
            var bAddr = sockaddr_in()
            bAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            bAddr.sin_family = sa_family_t(AF_INET)
            bAddr.sin_port = in_port_t(UInt16(6537).bigEndian)
            bAddr.sin_addr = in_addr(s_addr: baddr)

            _ = withUnsafePointer(to: &bAddr) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    pkt.withUnsafeBytes { dataPtr in
                        Darwin.sendto(sock, dataPtr.baseAddress, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var found: [String: DiscoveredDevice] = [:]
        let deadline = Date().addingTimeInterval(timeoutSec)
        while Date() < deadline {
            var tv = timeval(tv_sec: 0, tv_usec: 250000)
            setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var buf = [UInt8](repeating: 0, count: 8192)
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(sock, &buf, buf.count, 0, sa, &fromLen)
                }
            }
            if n <= 0 { continue }
            guard let txt = String(bytes: buf.prefix(n), encoding: .utf8), var d = TCastProtocol.parseDiscoveryReply(txt) else { continue }
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var inAddr = from.sin_addr
            if inet_ntop(AF_INET, &inAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                let ipStr = String(cString: ipBuf)
                d.ip = ipStr
                if d.kind == 1 {
                    let ack = "1:\(Int(Date().timeIntervalSince1970 * 1000)):\(safe):PHONE:3:\(safe):\(cid):0:0\u{0}"
                    let ab = Array(ack.utf8)
                    _ = withUnsafePointer(to: &from) { ptr -> Int in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            ab.withUnsafeBytes { dataPtr in
                                Darwin.sendto(sock, dataPtr.baseAddress, ab.count, 0, sa, fromLen)
                            }
                        }
                    }
                }
                if (d.kind == 1 || d.kind == 3 || d.kind == 4) && found[ipStr] == nil {
                    found[ipStr] = d
                    onFound(d)
                }
            }
        }
        return found.values.sorted { $0.ip < $1.ip }
    }

    public static func sendWol(mac: String) throws {
        guard let m = TCastProtocol.parseMac(mac) else { throw TCastError.socketFailed("MAC 格式不正确") }
        let pkt = TCastProtocol.buildMagicPacket(m)
        let sock = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else { throw TCastError.socketFailed("WOL socket 创建失败") }
        defer { Darwin.close(sock) }
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_addr = in_addr(s_addr: htonl(INADDR_BROADCAST))

        for i in 0..<5 {
            to.sin_port = in_port_t(UInt16(7778).bigEndian)
            _ = withUnsafePointer(to: &to) { ptr -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    pkt.withUnsafeBytes { dp in
                        Darwin.sendto(sock, dp.baseAddress, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if i == 0 {
                to.sin_port = in_port_t(UInt16(9).bigEndian)
                _ = withUnsafePointer(to: &to) { ptr -> Int in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        pkt.withUnsafeBytes { dp in
                            Darwin.sendto(sock, dp.baseAddress, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
            Thread.sleep(forTimeInterval: 1.0)
        }
    }
}
