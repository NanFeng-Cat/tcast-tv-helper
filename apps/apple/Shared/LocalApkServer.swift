import Foundation
import Darwin

/// Minimal local HTTP server (raw BSD sockets) to let TV pull an APK over LAN. Supports Range/206.
public final class LocalApkServer {
    private var listenFd: Int32 = -1
    private var acceptThread: Thread?
    private var running = false
    private let fileURL: URL
    private let downloadName: String
    public private(set) var port: UInt16 = 0
    private let lock = NSLock()

    public init(fileURL: URL, downloadName: String) {
        self.fileURL = fileURL
        self.downloadName = downloadName
    }

    public func start(preferredPeer: String? = nil) throws -> String {
        stop()
        let s = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { throw TCastError.socketFailed("HTTP socket failed") }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: htonl(INADDR_ANY))

        let rc = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else { Darwin.close(s); throw TCastError.socketFailed("HTTP bind failed") }
        guard Darwin.listen(s, 8) == 0 else { Darwin.close(s); throw TCastError.socketFailed("HTTP listen failed") }

        var bound = sockaddr_in()
        var blen = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                _ = getsockname(s, sa, &blen)
            }
        }
        port = UInt16(bigEndian: bound.sin_port)
        listenFd = s
        running = true

        let t = Thread { [weak self] in
            self?.acceptLoop()
        }
        t.name = "LocalApkHTTPServer"
        t.start()
        acceptThread = t

        let ip = Self.localIPv4(preferredPeer: preferredPeer) ?? "127.0.0.1"
        let safeName = downloadName.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "app.apk"
        return "http://\(ip):\(port)/\(safeName)"
    }

    public func stop() {
        lock.lock()
        running = false
        if listenFd >= 0 {
            Darwin.close(listenFd)
            listenFd = -1
        }
        lock.unlock()
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let lf = listenFd
            let isRunning = running
            lock.unlock()
            if !isRunning || lf < 0 { break }

            var caddr = sockaddr_in()
            var clen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &caddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(lf, sa, &clen)
                }
            }
            if client < 0 {
                lock.lock(); let stillRunning = running; lock.unlock()
                if !stillRunning { break }
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            let t = Thread { [weak self] in self?.handle(client) }
            t.start()
        }
    }

    private func handle(_ client: Int32) {
        defer { Darwin.close(client) }
        var tv = timeval(tv_sec: 15, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var reqData = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while reqData.count < 16384 {
            let n = Darwin.recv(client, &buf, buf.count, 0)
            if n <= 0 { return }
            reqData.append(contentsOf: buf.prefix(n))
            if let _ = reqData.range(of: Data("\r\n\r\n".utf8)) { break }
        }
        guard let req = String(data: reqData, encoding: .utf8) else { return }
        let lines = req.components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { return }
        let parts = firstLine.components(separatedBy: " ")
        if parts.count < 2 || parts[0].uppercased() != "GET" {
            sendResponse(client, status: "405 Method Not Allowed", headers: [:], body: nil)
            return
        }

        guard let fh = try? FileHandle(forReadingFrom: fileURL) else {
            sendResponse(client, status: "404 Not Found", headers: [:], body: nil)
            return
        }
        defer { try? fh.close() }
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let total = (attrs?[.size] as? NSNumber)?.uint64Value ?? UInt64(fh.seekToEnd())

        var start: UInt64 = 0
        var end: UInt64 = total > 0 ? total - 1 : 0
        var partial = false

        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            let val = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if val.hasPrefix("bytes=") {
                let spec = String(val.dropFirst(6))
                let pieces = spec.components(separatedBy: "-")
                if pieces.count == 2 {
                    if let sVal = UInt64(pieces[0].trimmingCharacters(in: .whitespaces)), !pieces[0].trimmingCharacters(in: .whitespaces).isEmpty {
                        start = sVal
                        if let eVal = UInt64(pieces[1].trimmingCharacters(in: .whitespaces)), !pieces[1].trimmingCharacters(in: .whitespaces).isEmpty {
                            end = min(eVal, total - 1)
                        }
                    } else if let suffix = UInt64(pieces[1].trimmingCharacters(in: .whitespaces)) {
                        start = suffix >= total ? 0 : total - suffix
                    }
                    if start < total {
                        partial = true
                    }
                }
            }
        }

        guard start <= end && total > 0 else {
            sendResponse(client, status: "416 Range Not Satisfiable", headers: [:], body: nil)
            return
        }

        let count = end - start + 1
        var hdrs: [String: String] = [
            "Content-Type": "application/vnd.android.package-archive",
            "Content-Length": "\(count)",
            "Accept-Ranges": "bytes",
            "Connection": "close"
        ]
        if partial { hdrs["Content-Range"] = "bytes \(start)-\(end)/\(total)" }

        let status = partial ? "206 Partial Content" : "200 OK"
        var hStr = "HTTP/1.1 \(status)\r\n"
        for (k, v) in hdrs { hStr += "\(k): \(v)\r\n" }
        hStr += "\r\n"
        guard writeAll(client, Array(hStr.utf8)) else { return }

        fh.seek(toFileOffset: start)
        var remaining = count
        while remaining > 0 {
            let chunk = Int(min(UInt64(65536), remaining))
            let d = fh.readData(ofLength: chunk)
            if d.isEmpty { break }
            if !writeAll(client, Array(d)) { break }
            remaining -= UInt64(d.count)
        }
    }

    private func sendResponse(_ fd: Int32, status: String, headers: [String: String], body: [UInt8]?) {
        var h = "HTTP/1.1 \(status)\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n\r\n"
        for (k, v) in headers { h += "\(k): \(v)\r\n" }
        _ = writeAll(fd, Array(h.utf8))
        if let b = body { _ = writeAll(fd, b) }
    }

    private func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        return bytes.withUnsafeBytes { ptr -> Bool in
            guard let base = ptr.baseAddress else { return true }
            var sent = 0
            while sent < ptr.count {
                let n = Darwin.send(fd, base.advanced(by: sent), ptr.count - sent, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }

    public static func localIPv4(preferredPeer: String? = nil) -> String? {
        var fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        if fd < 0 { return nil }
        defer { Darwin.close(fd) }
        // connect a UDP socket (no packets sent) to find preferred source address on the peer's subnet
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(6553).bigEndian)
        let target = (preferredPeer != nil && !preferredPeer!.isEmpty) ? preferredPeer! : "192.168.1.1"
        addr.sin_addr = in_addr(s_addr: inet_addr(target))
        _ = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var local = sockaddr_in()
        var llen = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &local) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                _ = getsockname(fd, sa, &llen)
            }
        }
        var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var ia = local.sin_addr
        if inet_ntop(AF_INET, &ia, &ipBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
            let s = String(cString: ipBuf)
            if s != "0.0.0.0" { return s }
        }
        return nil
    }
}
