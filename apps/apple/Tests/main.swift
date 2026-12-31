import Foundation
import Darwin

var passed = 0
var failed = 0

func check(_ cond: Bool, _ name: String, _ detail: String = "") {
    if cond {
        passed += 1
        print("PASS  \(name)")
    } else {
        failed += 1
        print("FAIL  \(name)  \(detail)")
    }
}

func hexToData(_ hex: String) -> Data {
    var out = Data()
    var idx = hex.startIndex
    while idx < hex.endIndex {
        let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
        if let b = UInt8(hex[idx..<next], radix: 16) { out.append(b) }
        idx = next
    }
    return out
}

func dataToHex(_ d: Data) -> String {
    return d.map { String(format: "%02x", $0) }.joined()
}

// 1. AES-128-CBC PKCS7 vectors (encrypt + decrypt roundtrip)
for (i, row) in GoldenVectors.AesCases.enumerated() {
    let plain = hexToData(row[0])
    do {
        let enc = try TCastProtocol.aesEncrypt(plain)
        check(dataToHex(enc) == row[1], "AES[\(i)] encrypt", "\(dataToHex(enc)) != \(row[1])")
        let dec = try TCastProtocol.aesDecrypt(hexToData(row[1]))
        check(dec == plain, "AES[\(i)] decrypt", "decrypt mismatch")
    } catch {
        check(false, "AES[\(i)] exception", "\(error)")
    }
}

// 2. Install status parser
for (i, row) in GoldenVectors.StatusCases.enumerated() {
    let st = TCastProtocol.parseInstallStatus(row[0], pkg: row[1])
    let got = st.map { "\($0.kind)|\($0.code)" } ?? "NULL"
    check(got == row[2], "Status[\(i)]", "\(got) != \(row[2])")
}

// 3. Discovery parser
for (i, row) in GoldenVectors.DiscCases.enumerated() {
    let d = TCastProtocol.parseDiscoveryReply(row[0])
    if row[1] == "NULL" {
        check(d == nil, "Disc[\(i)] nil expected")
    } else if let d = d {
        let got = [d.name, d.mac, d.functionCode, String(d.kind)]
        check(got == [row[1], row[2], row[3], row[4]], "Disc[\(i)]", "\(got) != \(Array(row[1...4]))")
    } else {
        check(false, "Disc[\(i)] unexpected nil")
    }
}

// 4. Key code resolution (incl. functionCode[15] home branch)
for (i, row) in GoldenVectors.KeyCases.enumerated() {
    do {
        let code = try TCastProtocol.resolveKeyCode(row[0], functionCode: row[1])
        check(String(code) == row[2], "Key[\(i)] \(row[0]) fc=\(row[1])", "\(code) != \(row[2])")
    } catch {
        check(false, "Key[\(i)] exception", "\(error)")
    }
}

// 5. URL MD5 (INSTALL last field is MD5 of URL UTF-8, NOT APK binary MD5)
for (i, row) in GoldenVectors.UrlMd5Cases.enumerated() {
    check(TCastProtocol.md5Hex(row[0]) == row[1], "UrlMD5[\(i)]")
}

// 6. Framing + partial stream buffering
do {
    let p1 = Data("150>>".utf8)
    let p2 = Data("159>>1>>0".utf8)
    let p3 = Data(repeating: 0x41, count: 200)
    var stream = Array(TCastProtocol.frame(p1)) + Array(TCastProtocol.frame(p2)) + Array(TCastProtocol.frame(p3))
    let cut = 4 + p1.count + 4 + 7 // split in the middle of frame 2
    var firstPart = Array(stream.prefix(cut))
    stream.removeFirst(cut)
    let f1 = try TCastProtocol.extractRawFrames(&firstPart)
    check(f1.count == 1 && f1[0] == p1 && firstPart.count == 7, "Frame partial first read", "got \(f1.count) frames, rem \(firstPart.count)")
    firstPart.append(contentsOf: stream)
    let f2 = try TCastProtocol.extractRawFrames(&firstPart)
    check(f2.count == 2 && f2[0] == p2 && f2[1] == p3 && firstPart.isEmpty, "Frame reassembly second read")

    var bad = [UInt8]([0x00, 0x00, 0x00, 0x00])
    var threw = false
    do { _ = try TCastProtocol.extractRawFrames(&bad) } catch { threw = true }
    check(threw, "Frame zero-length rejected")
} catch {
    check(false, "Frame exception", "\(error)")
}

// 7. WOL magic packet
if let mac = TCastProtocol.parseMac("AA:BB:CC:DD:EE:FF") {
    check(mac.count == 6 && mac[0] == 0xAA && mac[5] == 0xFF, "MAC parse colon")
    let pkt = TCastProtocol.buildMagicPacket(mac)
    var ok = pkt.count == 102 && pkt[0] == 0xFF && pkt[5] == 0xFF
    for i in 0..<16 {
        if Array(pkt[(6 + i * 6)..<(12 + i * 6)]) != mac { ok = false }
    }
    check(ok, "WOL magic packet layout")
}
check(TCastProtocol.parseMac("AA-BB-CC-DD-EE-FF")?.count == 6, "MAC parse dash")
check(TCastProtocol.parseMac("AABBCCDDEEFF")?.count == 6, "MAC parse bare hex")
check(TCastProtocol.parseMac("ZZ:BB:CC:DD:EE:FF") == nil, "MAC reject non-hex")
check(TCastProtocol.parseMac("AA:BB:CC") == nil, "MAC reject short")

// 8. Protocol text heuristic & JSON escape
check(TCastProtocol.isProtocolText("159>>1>>0"), "isProtocolText 159")
check(TCastProtocol.isProtocolText("{\"pkg\":\"x\"}"), "isProtocolText json")
check(!TCastProtocol.isProtocolText("random garbage"), "isProtocolText reject garbage")
check(!TCastProtocol.isProtocolText("\u{0}\u{1}\u{2}"), "isProtocolText reject control bytes")
check(TCastProtocol.jsonEsc("a\"b\\c\nd") == "a\\\"b\\\\c\\nd", "jsonEsc escaping")

// 9. LocalApkServer Range HTTP serving over real loopback socket
do {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tcast_test_payload.bin")
    let payload = Data((0..<200000).map { UInt8($0 % 251) })
    try payload.write(to: tmp)
    let srv = LocalApkServer(fileURL: tmp, downloadName: "test.apk")
    let url = try srv.start(preferredPeer: "127.0.0.1")
    check(url.hasPrefix("http://127.0.0.1:") || url.hasPrefix("http://"), "LAN server start URL", url)

    // Replace host with 127.0.0.1 to force loopback regardless of LAN interface
    let comps = url.components(separatedBy: ":")
    let portStr = comps.count >= 3 ? comps[2].components(separatedBy: "/")[0] : "0"
    let port = Int(portStr) ?? 0

    func httpGet(range: String?) -> (Int, [String: String], Data) {
        var fds = [Int32]()
        let s = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        fds.append(s)
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        _ = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(s, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        var req = "GET /test.apk HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
        if let r = range { req += "Range: \(r)\r\n" }
        req += "\r\n"
        let rb = Array(req.utf8)
        _ = rb.withUnsafeBytes { Darwin.send(s, $0.baseAddress, $0.count, 0) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.recv(s, &buf, buf.count, 0)
            if n <= 0 { break }
            data.append(contentsOf: buf.prefix(n))
        }
        Darwin.close(s)
        let sep = Data("\r\n\r\n".utf8)
        guard let r = data.range(of: sep), let h = String(data: data[..<r.lowerBound], encoding: .utf8) else {
            return (0, [:], Data())
        }
        let lines = h.components(separatedBy: "\r\n")
        let code = lines.first?.components(separatedBy: " ").dropFirst().first.flatMap { Int($0) } ?? 0
        var hdrs: [String: String] = [:]
        for line in lines.dropFirst() {
            let kv = line.components(separatedBy: ":")
            if kv.count >= 2 { hdrs[kv[0].lowercased()] = kv.dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces) }
        }
        return (code, hdrs, data.subdata(in: r.upperBound..<data.endIndex))
    }

    let (c1, _, b1) = httpGet(range: nil)
    check(c1 == 200 && b1 == payload, "LAN HTTP 200 full body", "code=\(c1) len=\(b1.count)")
    let (c2, h2, b2) = httpGet(range: "bytes=100-199")
    check(c2 == 206 && b2 == payload.subdata(in: 100..<200) && h2["content-range"] == "bytes 100-199/200000", "LAN HTTP 206 Range body", "code=\(c2) cr=\(h2["content-range"] ?? "")")
    srv.stop()
    try? FileManager.default.removeItem(at: tmp)
} catch {
    check(false, "LAN server exception", "\(error)")
}

print("SELF_TEST_SUMMARY passed=\(passed) failed=\(failed)")
if failed > 0 {
    exit(1)
}
exit(0)
