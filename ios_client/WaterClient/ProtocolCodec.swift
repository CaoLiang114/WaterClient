import Foundation
import CryptoKit

typealias FormFields = [(String, String)]
typealias JSON = [String: Any]

enum ClientError: LocalizedError {
    case invalid(String)
    case bluetooth(String)
    case storage(String)
    var errorDescription: String? {
        switch self {
        case .invalid(let text), .bluetooth(let text), .storage(let text): return text
        }
    }
}

enum ProtocolCodec {
    static let origin = "https://uyschool.uyxy.xin"
    static let version = "3.2.0"
    static let salt = "&df4b6acc-3950-4e5a-95db-b0b5b86db60c&320"

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func hash(_ text: String) -> String { hash(Data(text.utf8)) }
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func signedFields(_ business: FormFields, now: Int64, account: Account?) throws -> FormFields {
        guard Set(business.map { $0.0 }).count == business.count else {
            throw ClientError.invalid("表单含重复键")
        }
        var fields = business
        func put(_ key: String, _ value: String) {
            if let index = fields.firstIndex(where: { $0.0 == key }) { fields[index].1 = value }
            else { fields.append((key, value)) }
        }
        put("dateTime", String(now)); put("platform", "Android"); put("nversion", version)
        if let account {
            guard !account.token.isEmpty, !account.userID.isEmpty else { throw ClientError.invalid("会话不完整") }
            put("token", account.token); put("userId", account.userID)
        }
        let sorted = fields.enumerated().filter { $0.element.0 != "sign" && !$0.element.1.isEmpty }
            .sorted {
                let a = $0.element.0.lowercased(), b = $1.element.0.lowercased()
                return a == b ? $0.offset < $1.offset : a < b
            }
        let plain = sorted.map { "\($0.element.0)=\($0.element.1)&" }.joined()
            + (account?.token ?? String(now)) + salt
        put("sign", hash(plain))
        return fields
    }
    static func formBody(_ fields: FormFields) -> Data {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
        func escape(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: safe)! }
        return Data(fields.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&").utf8)
    }
    static func canonical(_ strings: [String]) throws -> Data {
        var result = Data()
        for string in strings {
            let bytes = Data(string.utf8)
            guard bytes.count <= Int(UInt32.max) else { throw ClientError.invalid("签名字段过长") }
            var length = UInt32(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
            result.append(bytes)
        }
        return result
    }
    static func requestMessage(token: String, keyID: String, path: String, body: Data,
                               timestamp: String, nonce: String, requestID: String) throws -> Data {
        try validatePath(path)
        return try canonical(["UE-REQUEST-1", hash(token), keyID, "POST", path, hash(""),
                              "application/x-www-form-urlencoded", timestamp, nonce, requestID, "", hash(body)])
    }
    static func validatePath(_ path: String) throws {
        guard path.hasPrefix("/ue/app/"), !path.contains("//"),
              !path.contains(where: { "%;?#\\".contains($0) }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw ClientError.invalid("API 路径不合法")
        }
    }
    static func hex(_ data: Data) -> String { data.map { String(format: "%02X", $0) }.joined() }
    static func decodeHex(_ text: String) throws -> Data {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "")
        let bytes = Array(clean.utf8)
        guard !bytes.isEmpty, bytes.count % 2 == 0 else { throw ClientError.invalid("Hex 帧为空或长度为奇数") }
        func nibble(_ byte: UInt8) throws -> UInt8 {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: throw ClientError.invalid("Hex 帧含非法字符")
            }
        }
        var result = Data()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            let hi = try nibble(bytes[index]), lo = try nibble(bytes[index + 1])
            result.append((hi << 4) | lo)
        }
        return result
    }
    static func recoverHNHHead(_ frame: String) -> String {
        guard frame.count >= 4, frame.hasPrefix("01") else { return frame }
        let chars = Array(frame)
        var checksum = 0
        for offset in stride(from: 0, to: chars.count, by: 2) {
            let part = String(chars[offset..<min(offset + 2, chars.count)])
            guard let byte = Int(part, radix: 16) else { return frame }
            checksum ^= byte
        }
        return checksum == 0xA8 ? "A8" + frame : frame
    }
    static func acceptsSettlement(_ frame: String, vendor: WaterVendor) -> Bool {
        vendor == .xinna ? Set(["100A04", "100A06", "100A41", "100A42"]).contains(String(frame.prefix(6)))
            : frame.hasPrefix("A80410")
    }
    static func retryPolicy(_ frame: Data) -> (attempts: Int, seconds: Double) {
        frame.count > 1 && [UInt8(2), 4, 5, 6, 7].contains(frame[frame.startIndex + 1]) ? (4, 1) : (1, 6)
    }
    static func matchesName(_ name: String, mac: String, number: String) -> Bool {
        let normalized = mac.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
        let validMAC = normalized.count == 12 && normalized.allSatisfy { $0.isASCII && $0.isHexDigit }
        return (validMAC && name.caseInsensitiveCompare(String(normalized.suffix(6))) == .orderedSame)
            || (!number.isEmpty && name.caseInsensitiveCompare(number) == .orderedSame)
    }
    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

extension Dictionary where Key == String, Value == Any {
    func text(_ key: String) -> String {
        guard let value = self[key], !(value is NSNull) else { return "" }
        return (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
    }
    func object(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
    func objects(_ key: String) -> [JSON] { self[key] as? [JSON] ?? [] }
    func flag(_ key: String) -> Bool { ["1", "true"].contains(text(key).lowercased()) }
    func valueText(_ key: String) -> String {
        let direct = text(key)
        return direct.isEmpty ? object("data").text(key) : direct
    }
    var pretty: String {
        guard let data = try? JSONSerialization.data(withJSONObject: self, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
