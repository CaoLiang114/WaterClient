import XCTest
import CryptoKit
import Security
@testable import WaterClient

final class EnhancedSignerTests: XCTestCase {
    func testPersistentKeysSPKIAndDerProofs() throws {
        let service = "water-tests-" + UUID().uuidString
        defer {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            SecItemDelete(query as CFDictionary)
        }
        let secrets = KeychainStore(service: service)
        let signer = EnhancedSigner(secrets: secrets)
        let owner = "ue-app-enrollment-v1"
        let key = try signer.key(owner: owner)
        let reloaded = try EnhancedSigner(secrets: secrets).key(owner: owner)
        XCTAssertEqual(key.rawRepresentation, reloaded.rawRepresentation)
        let other = try signer.key(owner: "42")
        XCTAssertNotEqual(key.rawRepresentation, other.rawRepresentation)
        let account = Account(token: "synthetic-token", userID: "42")
        let fields = Dictionary(uniqueKeysWithValues: try signer.registrationProof(owner: owner, account: account,
            challenge: "challenge", offset: 0, signingKey: key))
        XCTAssertEqual(fields["nonce"]?.count, 32)
        let spki = try XCTUnwrap(Data(base64Encoded: fields["publicKey"]!))
        XCTAssertEqual(spki.first, 0x30)
        XCTAssertGreaterThan(spki.count, 65)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: spki)
        let message = try ProtocolCodec.canonical(["UE-REGISTER-1", owner, ProtocolCodec.hash(account.token),
            fields["publicKey"]!, "challenge", fields["timestamp"]!, fields["nonce"]!])
        let proof = try P256.Signing.ECDSASignature(derRepresentation: decodeURL(fields["proof"]!))
        XCTAssertTrue(publicKey.isValidSignature(proof, for: message))
        let body = Data("x=%E6%B0%B4".utf8)
        let headers = try signer.headers(account: account, keyID: "key-42", offset: 0,
            path: "/ue/app/device/endEquipment", body: body)
        XCTAssertEqual(headers["X-UE-Nonce"]?.count, 32)
        XCTAssertEqual(headers["X-UE-Request-Id"]?.count, 32)
        let requestMessage = try ProtocolCodec.requestMessage(token: account.token, keyID: "key-42",
            path: "/ue/app/device/endEquipment", body: body, timestamp: headers["X-UE-Timestamp"]!,
            nonce: headers["X-UE-Nonce"]!, requestID: headers["X-UE-Request-Id"]!)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: decodeURL(headers["X-UE-Signature"]!))
        XCTAssertTrue(other.publicKey.isValidSignature(signature, for: requestMessage))
        XCTAssertFalse(other.publicKey.isValidSignature(signature, for: body))
        XCTAssertNotEqual(try signer.key(owner: "42", reset: true).rawRepresentation, other.rawRepresentation)
    }
    private func decodeURL(_ value: String) throws -> Data {
        var padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
        return try XCTUnwrap(Data(base64Encoded: padded))
    }
}
