import Foundation
import CryptoKit
import Security

final class EnhancedSigner {
    private let secrets: KeychainStore
    init(secrets: KeychainStore) { self.secrets = secrets }

    func key(owner: String, reset: Bool = false) throws -> P256.Signing.PrivateKey {
        let name = "ue.request.sign.v1." + ProtocolCodec.hash(ProtocolCodec.origin + ":" + owner)
        if !reset, let raw = try secrets.read(name) { return try P256.Signing.PrivateKey(rawRepresentation: raw) }
        let value = P256.Signing.PrivateKey()
        try secrets.write(value.rawRepresentation, key: name)
        return value
    }
    func randomID() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw ClientError.invalid("安全随机数生成失败：\(status)") }
        return ProtocolCodec.base64URL(Data(bytes))
    }
    func registrationProof(owner: String, account: Account, challenge: String,
                           offset: Int64, signingKey: P256.Signing.PrivateKey) throws -> FormFields {
        let publicKey = signingKey.publicKey.derRepresentation.base64EncodedString()
        let time = String(ProtocolCodec.now + offset), nonce = try randomID()
        let message = try ProtocolCodec.canonical(["UE-REGISTER-1", owner, ProtocolCodec.hash(account.token),
                                                  publicKey, challenge, time, nonce])
        let signature = try signingKey.signature(for: message).derRepresentation
        return [("publicKey", publicKey), ("challenge", challenge), ("timestamp", time),
                ("nonce", nonce), ("proof", ProtocolCodec.base64URL(signature))]
    }
    func headers(account: Account, keyID: String, offset: Int64, path: String, body: Data) throws -> [String: String] {
        let time = String(ProtocolCodec.now + offset), nonce = try randomID(), requestID = try randomID()
        let message = try ProtocolCodec.requestMessage(token: account.token, keyID: keyID,
            path: path, body: body, timestamp: time, nonce: nonce, requestID: requestID)
        let signature = try key(owner: account.userID).signature(for: message)
        return ["X-UE-Sign-Version": "1", "X-UE-Key-Id": keyID,
                "X-UE-Timestamp": time, "X-UE-Nonce": nonce, "X-UE-Request-Id": requestID,
                "X-UE-Signature": ProtocolCodec.base64URL(signature.derRepresentation)]
    }
}
