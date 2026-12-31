import Foundation
import CommonCrypto
import Darwin

public enum TCastError: Error, CustomStringConvertible {
    case cryptoFailed
    case invalidFrame(String)
    case socketFailed(String)
    case notConnected
    case badURL

    public var description: String {
        switch self {
        case .cryptoFailed: return "AES encryption/decryption failed"
        case .invalidFrame(let m): return "Invalid frame: \(m)"
        case .socketFailed(let m): return "Socket error: \(m)"
        case .notConnected: return "Not connected to TV"
        case .badURL: return "Invalid install URL"
        }
    }
}

extension TCastError: LocalizedError {
    public var errorDescription: String? { return description }
}

public struct DiscoveredDevice: Identifiable, Hashable {
    public let id = UUID()
    public var ip: String
    public var name: String
    public var mac: String
    public var functionCode: String
    public var kind: Int
}

public struct InstallStatus: Equatable {
    public var kind: String // "INSTALL" or "PROGRESS"
    public var code: String // e.g. "1:45", "3", "5"
}

public enum TCastProtocol {
    public static let maxFrame = 16 * 1024 * 1024
    public static let defaultPort = 6553
    private static let aesKey: [UInt8] = Array("tnscreentnscreen".utf8)
    private static let aesIV: [UInt8] = [
        0x12, 0x34, 0x56, 0x78, 0x90, 0xab, 0xcd, 0xef,
        0x12, 0x34, 0x56, 0x78, 0x90, 0xab, 0xcd, 0xef
    ]

    public static let keyCodes: [String: Int] = [
        "up": 11, "down": 12, "left": 13, "right": 14,
        "ok": 15, "center": 15, "back": 16, "menu": 18,
        "home": 19, "power": 20, "volup": 21, "voldown": 22,
        "mute": 23, "chup": 27, "chdown": 28, "enter": 68
    ]

    // MARK: - Crypto & framing (pure static, testable)

    public static func aesEncrypt(_ data: Data) throws -> Data { try aesCrypt(data, encrypt: true) }
    public static func aesDecrypt(_ data: Data) throws -> Data { try aesCrypt(data, encrypt: false) }

    private static func aesCrypt(_ data: Data, encrypt: Bool) throws -> Data {
        var keyBytes = aesKey
        var ivBytes = aesIV
        var outBytes = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128 + 16)
        var outLen = 0
        let dataCount = data.count
        let outCapacity = outBytes.count

        let status: CCCryptorStatus = data.withUnsafeBytes { dataPtr in
            keyBytes.withUnsafeMutableBytes { keyPtr in
                ivBytes.withUnsafeMutableBytes { ivPtr in
                    outBytes.withUnsafeMutableBytes { outPtr in
                        CCCrypt(
                            CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                            CCAlgorithm(kCCAlgorithmAES128),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, kCCKeySizeAES128, ivPtr.baseAddress,
                            dataPtr.baseAddress, dataCount,
                            outPtr.baseAddress, outCapacity,
                            &outLen
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw TCastError.cryptoFailed }
        return Data(outBytes.prefix(outLen))
    }

    public static func frame(_ payload: Data) -> Data {
        var out = Data(capacity: 4 + payload.count)
        var n = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &n) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    public static func extractRawFrames(_ buffer: inout [UInt8]) throws -> [Data] {
        var output: [Data] = []
        var offset = 0
        while buffer.count - offset >= 4 {
            let n = (Int(buffer[offset]) << 24) | (Int(buffer[offset + 1]) << 16) | (Int(buffer[offset + 2]) << 8) | Int(buffer[offset + 3])
            if n <= 0 || n > maxFrame {
                throw TCastError.invalidFrame("length=\(n)")
            }
            if buffer.count - offset < 4 + n { break }
            output.append(Data(buffer[(offset + 4)..<(offset + 4 + n)]))
            offset += 4 + n
        }
        if offset > 0 { buffer.removeFirst(offset) }
        return output
    }

    public static func isProtocolText(_ text: String) -> Bool {
        if text.isEmpty { return false }
        for scalar in text.unicodeScalars {
            let v = Int(scalar.value)
            let ok = (v == 9 || v == 10 || v == 13 || (v >= 32 && v != 127))
            if !ok { return false }
        }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        if t.hasPrefix("{") { return true }
        let head = (t.components(separatedBy: ">>").first ?? t).trimmingCharacters(in: .whitespaces)
        if head.isEmpty { return false }
        return Int(head) != nil
    }

    private static func isDigitsRemovingFirstDot(_ s: String) -> Bool {
        if s.isEmpty { return false }
        var dotSeen = false
        var digits = 0
        for ch in s {
            if ch == "." {
                if dotSeen { return false }
                dotSeen = true
            } else if ch.isASCII && ch.isNumber {
                digits += 1
            } else {
                return false
            }
        }
        return digits > 0
    }

    public static func parseInstallStatus(_ msg: String, pkg: String) -> InstallStatus? {
        let parts = msg.components(separatedBy: ">>")
        if parts.count < 3 || parts[0] != "223" { return nil }
        let p3: String? = parts.count > 3 ? parts[3] : nil
        if !(pkg == parts[2] || (p3 != nil && pkg == p3)) { return nil }
        if parts[1] != "INSTALL" && parts[1] != "PROGRESS" { return nil }
        if parts.count > 4 {
            for i in 4..<parts.count {
                let tok = parts[i].trimmingCharacters(in: .whitespacesAndNewlines)
                let low = tok.lowercased()
                if ["1", "2", "3", "4", "5"].contains(tok) || low == "denied" || low == "confirm_pending" || low.contains("confirm") {
                    let nxt = (i + 1 < parts.count) ? parts[i + 1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                    let extra = (tok == "1" && !nxt.isEmpty && isDigitsRemovingFirstDot(nxt)) ? (":" + nxt) : ""
                    return InstallStatus(kind: parts[1], code: tok + extra)
                }
            }
        }
        return InstallStatus(kind: parts[1], code: "")
    }

    public static func parseDiscoveryReply(_ text: String) -> DiscoveredDevice? {
        let parts = text.components(separatedBy: ":")
        if parts.count < 6 || parts[3] != "TV" { return nil }
        guard let kind = Int(parts[4]) else { return nil }
        let extra = parts.dropFirst(5).joined(separator: ":").replacingOccurrences(of: "\u{0}", with: "")
        let ep = extra.components(separatedBy: ":")
        let fc = ep.count > 1 ? ep[1] : ""
        let mac = (ep.count > 3 ? ep[3] : "").replacingOccurrences(of: "&#058", with: ":")
        let name = parts[2].replacingOccurrences(of: "&#058", with: ":")
        return DiscoveredDevice(ip: "", name: name, mac: mac, functionCode: fc, kind: kind)
    }

    public static func parseMac(_ mac: String) -> [UInt8]? {
        let hex = mac.replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard hex.count == 12 else { return nil }
        var out: [UInt8] = []
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        return out
    }

    public static func buildMagicPacket(_ macBytes: [UInt8]) -> Data {
        var pkt = Data(repeating: 0, count: 102)
        for i in 0..<6 { pkt[i] = 0xFF }
        for i in 0..<16 {
            for j in 0..<6 { pkt[6 + i * 6 + j] = macBytes[j] }
        }
        return pkt
    }

    public static func md5Hex(_ s: String) -> String {
        var data = Array(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeMutableBytes { ptr in
            _ = CC_MD5(ptr.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func jsonEsc(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if let scalar = c.unicodeScalars.first, scalar.value < 32 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.append(c)
                }
            }
        }
        return out
    }

    public static func resolveKeyCode(_ key: String, functionCode: String) throws -> Int {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var code: Int
        if let c = keyCodes[k] {
            code = c
        } else if let c = Int(k) {
            code = c
        } else {
            throw TCastError.socketFailed("Unknown key \(key)")
        }
        if code < 0 { throw TCastError.socketFailed("Key code must be >= 0") }
        if k == "home", functionCode.count > 15 {
            let idx = functionCode.index(functionCode.startIndex, offsetBy: 15)
            if functionCode[idx] == "1" { code = 45 }
        }
        return code
    }
}
