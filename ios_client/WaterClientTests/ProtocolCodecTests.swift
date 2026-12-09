import XCTest
import CryptoKit
@testable import WaterClient

final class ProtocolCodecTests: XCTestCase {
    struct Vectors: Decodable {
        struct Form: Decodable { let fields: [[String]]; let now: Int64; let token: String?; let userID: String?; let sign: String; let body: String }
        struct Canonical: Decodable { let strings: [String]; let hex: String }
        struct Repair: Decodable { let input: String; let output: String }
        struct Request: Decodable {
            let token: String; let keyID: String; let path: String; let body: String
            let timestamp: String; let nonce: String; let requestID: String; let hex: String
        }
        let forms: [Form]; let canonical: [Canonical]; let request: Request; let repairs: [Repair]
    }
    private func fixture() throws -> Vectors {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "protocol_vectors", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }
    func testPythonGoldenVectors() throws {
        let vectors = try fixture()
        for vector in vectors.forms {
            let account = vector.token.map { Account(token: $0, userID: vector.userID!) }
            let signed = try ProtocolCodec.signedFields(vector.fields.map { ($0[0], $0[1]) }, now: vector.now, account: account)
            XCTAssertEqual(signed.first { $0.0 == "sign" }?.1, vector.sign)
            XCTAssertEqual(String(data: ProtocolCodec.formBody(signed), encoding: .utf8), vector.body)
        }
        XCTAssertEqual(vectors.forms[0].sign, "13694e4b28e82c213b9bf83b055b50eac8899881133f50255e240c2889e56589")
        for vector in vectors.canonical {
            XCTAssertEqual(ProtocolCodec.hex(try ProtocolCodec.canonical(vector.strings)), vector.hex)
        }
        let v = vectors.request
        XCTAssertEqual(ProtocolCodec.hex(try ProtocolCodec.requestMessage(token: v.token, keyID: v.keyID,
            path: v.path, body: Data(v.body.utf8), timestamp: v.timestamp, nonce: v.nonce, requestID: v.requestID)), v.hex)
        for vector in vectors.repairs { XCTAssertEqual(ProtocolCodec.recoverHNHHead(vector.input), vector.output) }
    }
    func testTrustBoundariesAndBleRules() throws {
        XCTAssertEqual(try ProtocolCodec.decodeHex(" A8 01 A9 "), Data([0xA8, 1, 0xA9]))
        for invalid in ["", "A", "GG", "A8\n01"] { XCTAssertThrowsError(try ProtocolCodec.decodeHex(invalid)) }
        for invalid in ["/evil", "/ue/app/../x", "/ue/app/%2f", "/ue/app/a;b", "/ue/app/a?x=y", "/ue/app//x"] {
            XCTAssertThrowsError(try ProtocolCodec.validatePath(invalid))
        }
        XCTAssertThrowsError(try ProtocolCodec.signedFields([("a", "1"), ("a", "2")], now: 0, account: nil))
        XCTAssertTrue(ProtocolCodec.matchesName("901261", mac: "B8:7C:6F:90:12:61", number: ""))
        XCTAssertTrue(ProtocolCodec.matchesName("abcdef", mac: "00:11:22:AB:CD:EF", number: ""))
        XCTAssertFalse(ProtocolCodec.matchesName("B87C6F901261", mac: "B8:7C:6F:90:12:61", number: ""))
        XCTAssertTrue(ProtocolCodec.matchesName("meter-1", mac: "", number: "METER-1"))
        for byte: UInt8 in [2, 4, 5, 6, 7] {
            let policy = ProtocolCodec.retryPolicy(Data([0xA8, byte]))
            XCTAssertEqual(policy.attempts, 4); XCTAssertEqual(policy.seconds, 1)
        }
        XCTAssertEqual(ProtocolCodec.retryPolicy(Data([0xA8, 1])).seconds, 6)
        XCTAssertEqual(ProtocolCodec.retryPolicy(Data([0x10, 0x0A, 4])).attempts, 1)
        XCTAssertTrue(ProtocolCodec.acceptsSettlement("A8041000", vendor: .hnh))
        XCTAssertFalse(ProtocolCodec.acceptsSettlement("A8080800", vendor: .hnh))
        for prefix in ["100A04", "100A06", "100A41", "100A42"] {
            XCTAssertTrue(ProtocolCodec.acceptsSettlement(prefix + "00", vendor: .xinna))
        }
        XCTAssertFalse(ProtocolCodec.acceptsSettlement("100A4300", vendor: .xinna))
        XCTAssertThrowsError(try WaterVendor(number: "unknown"))
    }
}
