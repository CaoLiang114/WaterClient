import XCTest
import CryptoKit
import Security
@testable import WaterClient

private final class OfflineURLProtocol: URLProtocol {
    @MainActor static var handler: ((URLRequest) throws -> JSON)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        DispatchQueue.main.async { [self] in
            do {
                guard let handler = Self.handler else { throw ClientError.invalid("No offline handler") }
                let payload = try handler(request)
                let data = try JSONSerialization.data(withJSONObject: payload)
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }
    override func stopLoading() {}
}

@MainActor final class NetworkClientTests: XCTestCase {
    nonisolated private func fields(_ request: URLRequest) throws -> (FormFields, Data) {
        let body: Data
        if let value = request.httpBody { body = value }
        else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096), data = Data()
            while stream.hasBytesAvailable {
                let read = stream.read(&bytes, maxLength: bytes.count)
                if read < 0 { throw stream.streamError ?? ClientError.invalid("body stream failed") }
                if read == 0 { break }; data.append(contentsOf: bytes.prefix(read))
            }
            body = data
        } else { throw ClientError.invalid("missing HTTP body") }
        let text = String(data: body, encoding: .utf8)!
        let pairs: FormFields = text.split(separator: "&", omittingEmptySubsequences: false).map {
            let values = $0.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(values[0]).removingPercentEncoding!, String(values[1]).removingPercentEncoding!)
        }
        return (pairs, body)
    }
    nonisolated private func decodeURL(_ value: String) throws -> Data {
        var text = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return try XCTUnwrap(Data(base64Encoded: text))
    }
    func testOfflineEnrollmentRequestSigningClockAnd4602Rebinding() async throws {
        let service = "water-network-tests-" + UUID().uuidString
        defer {
            OfflineURLProtocol.handler = nil
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            SecItemDelete(query as CFDictionary)
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineURLProtocol.self]
        let api = NetworkClient(log: DiagnosticLog(), secrets: KeychainStore(service: service), configuration: config)
        var paths: [String] = [], registrations = 0, deviceRequests = 0, orderRequests = 0
        var enrollmentFingerprint = "", publicKey: P256.Signing.PublicKey?
        OfflineURLProtocol.handler = { request in
            let path = request.url!.path
            paths.append(path)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.host, "uyschool.uyxy.xin")
            let (pairs, body) = try self.fields(request)
            let form = Dictionary(uniqueKeysWithValues: pairs)
            XCTAssertEqual(form["platform"], "Android"); XCTAssertEqual(form["nversion"], "3.2.0")
            let session = form["token"].map { Account(token: $0, userID: form["userId"]!) }
            let rebuilt = try ProtocolCodec.signedFields(pairs, now: Int64(form["dateTime"]!)!, account: session)
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: rebuilt)["sign"], form["sign"])
            let security = path.contains("/security/enhanced/")
            if security || path.hasSuffix("/register") || path.hasSuffix("/sendRegisterMsg") {
                XCTAssertNil(request.value(forHTTPHeaderField: "X-UE-Signature"))
            }
            func success(_ data: JSON) -> JSON { ["code": 0, "msg": "synthetic", "data": data] }
            switch path {
            case "/ue/app/user/sendRegisterMsg": return success(["flag": "register_true"])
            case "/ue/app/user/register":
                XCTAssertEqual(form["type"], "5")
                enrollmentFingerprint = form["enrollmentKeyFingerprint"]!
                return success(["token": "synthetic-token", "userId": "42", "selectSch": false])
            case "/ue/app/security/enhanced/policy":
                return success(["enabled": true, "keyId": registrations == 0 ? "" : "key-42", "serverTime": ProtocolCodec.now + 120_000])
            case "/ue/app/security/enhanced/challenge":
                return success(["challenge": "test-challenge", "serverTime": ProtocolCodec.now + 120_000])
            case "/ue/app/security/enhanced/register":
                registrations += 1
                publicKey = try P256.Signing.PublicKey(derRepresentation: Data(base64Encoded: form["publicKey"]!)!)
                let message = try ProtocolCodec.canonical(["UE-REGISTER-1", "42", ProtocolCodec.hash("synthetic-token"),
                    form["publicKey"]!, "test-challenge", form["timestamp"]!, form["nonce"]!])
                let proof = try P256.Signing.ECDSASignature(derRepresentation: self.decodeURL(form["proof"]!))
                XCTAssertTrue(publicKey!.isValidSignature(proof, for: message))
                let enrollment = try P256.Signing.PublicKey(derRepresentation: Data(base64Encoded: form["enrollmentPublicKey"]!)!)
                XCTAssertEqual(enrollmentFingerprint, ProtocolCodec.hash(form["enrollmentPublicKey"]!))
                let challenge = ProtocolCodec.hash("UE-ENROLL-1|42|test-challenge|" + ProtocolCodec.hash(form["publicKey"]!))
                let enrolledMessage = try ProtocolCodec.canonical(["UE-REGISTER-1", "ue-app-enrollment-v1",
                    ProtocolCodec.hash("synthetic-token"), form["enrollmentPublicKey"]!, challenge,
                    form["enrollmentTimestamp"]!, form["enrollmentNonce"]!])
                let enrolledProof = try P256.Signing.ECDSASignature(derRepresentation: self.decodeURL(form["enrollmentProof"]!))
                XCTAssertTrue(enrollment.isValidSignature(enrolledProof, for: enrolledMessage))
                return success(["keyId": "key-42", "serverTime": ProtocolCodec.now + 120_000])
            case "/ue/app/device/findDeviceCommonlyByUserId":
                deviceRequests += 1
                let time = request.value(forHTTPHeaderField: "X-UE-Timestamp")!
                XCTAssertEqual(Double(Int64(time)! - ProtocolCodec.now), 120_000, accuracy: 2000)
                let message = try ProtocolCodec.requestMessage(token: "synthetic-token", keyID: "key-42", path: path, body: body,
                    timestamp: time, nonce: request.value(forHTTPHeaderField: "X-UE-Nonce")!,
                    requestID: request.value(forHTTPHeaderField: "X-UE-Request-Id")!)
                let proof = try P256.Signing.ECDSASignature(derRepresentation: self.decodeURL(request.value(forHTTPHeaderField: "X-UE-Signature")!))
                XCTAssertTrue(publicKey!.isValidSignature(proof, for: message))
                return deviceRequests == 1 ? ["code": 4602, "msg": "rebind", "data": [:]] : success(["listDeviceCommonly": []])
            case "/ue/app/device/useEquipment":
                orderRequests += 1
                return ["code": 4601, "msg": "rebind financial request", "data": [:]]
            default: throw ClientError.invalid("unexpected path \(path)")
            }
        }
        try await api.sendCode(phone: "13800138000")
        try await api.signIn(phone: "13800138000", code: "123456")
        _ = try await api.water("findDeviceCommonlyByUserId")
        XCTAssertEqual(registrations, 2); XCTAssertEqual(deviceRequests, 2)
        XCTAssertEqual(paths.filter { $0.hasSuffix("/policy") }.count, 2)
        do {
            _ = try await api.water("useEquipment")
            XCTFail("Financial request must not be replayed")
        } catch let error as APIError { XCTAssertEqual(error.code, 4601) }
        XCTAssertEqual(orderRequests, 1)
        XCTAssertEqual(registrations, 3)
    }
    func testRedirectDelegateRejectsNewRequest() {
        let url = URL(string: "https://uyschool.uyxy.xin/ue/app/test")!
        let request = URLRequest(url: url)
        let task = URLSession.shared.dataTask(with: request)
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "https://example.com/"])!
        var invoked = false
        NoRedirectDelegate().urlSession(.shared, task: task, willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: URL(string: "https://example.com/")!)) { redirected in
                invoked = true; XCTAssertNil(redirected)
            }
        XCTAssertTrue(invoked)
        task.cancel()
    }
}
