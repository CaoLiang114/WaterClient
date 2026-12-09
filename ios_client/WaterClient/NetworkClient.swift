import Foundation
import Combine
import CryptoKit
import Security
import UIKit

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class NetworkClient: ObservableObject, WaterAPI {
    @Published private(set) var account: Account?
    @Published private(set) var lastStatus = "尚未请求"
    @Published private(set) var startupError: String?
    private let secrets: KeychainStore
    private let log: DiagnosticLog
    private let transport: URLSession
    private let redirectDelegate: NoRedirectDelegate
    private let signer: EnhancedSigner
    private var generation = 0
    private var bindingTask: Task<Binding, Error>?
    private var cached: Binding?
    private var bindingTaskID = UUID()
    private var forceRegistration = false
    private var registeredPhone: String?

    private struct Binding {
        let scope: String
        let keyID: String
        let offset: Int64
        let expiry: Date
    }
    private struct StoredBinding: Codable {
        let scope: String
        let publicKey: String
        let keyID: String
    }

    init(log: DiagnosticLog, secrets: KeychainStore = KeychainStore(),
         configuration: URLSessionConfiguration = .ephemeral) {
        self.log = log; self.secrets = secrets
        signer = EnhancedSigner(secrets: secrets)
        let delegate = NoRedirectDelegate()
        redirectDelegate = delegate
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        transport = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        do {
            if let data = try secrets.read("session") { account = try JSONDecoder().decode(Account.self, from: data) }
        } catch { startupError = error.localizedDescription }
    }

    private func checkedOffset(_ data: JSON) throws -> Int64 {
        guard !data.text("serverTime").isEmpty else { return 0 }
        guard let server = Int64(data.text("serverTime")) else { throw ClientError.invalid("serverTime 格式错误") }
        let (offset, overflow) = server.subtractingReportingOverflow(ProtocolCodec.now)
        guard !overflow, (-86_400_000...86_400_000).contains(offset) else {
            throw ClientError.invalid("服务器时钟偏差超过一天，请校准系统时间")
        }
        return offset
    }
    private func checkAccount(_ snapshot: Account, epoch: Int) throws {
        guard generation == epoch, account?.userID == snapshot.userID, account?.token == snapshot.token else {
            throw CancellationError()
        }
    }
    private func invalidateBinding(force: Bool = false) {
        cached = nil; bindingTask?.cancel(); bindingTask = nil
        bindingTaskID = UUID(); forceRegistration = force
    }

    func sendCode(phone: String) async throws {
        guard phone.count == 11, phone.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw ClientError.invalid("请输入 11 位手机号")
        }
        let result = try await wire("/ue/app/user/sendRegisterMsg", fields: [("tel", phone)], session: nil)
        try require(result, allowed: [0, 119])
        registeredPhone = result.data.text("flag") == "register_true" ? phone : nil
    }
    func signIn(phone: String, code: String) async throws {
        guard !phone.isEmpty, !code.isEmpty else { throw ClientError.invalid("请输入手机号和验证码") }
        let enrollment = try signer.key(owner: "ue-app-enrollment-v1")
        var deviceID = UserDefaults.standard.string(forKey: "loginDeviceID") ?? ""
        if deviceID.isEmpty {
            deviceID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            UserDefaults.standard.set(deviceID, forKey: "loginDeviceID")
        }
        let fields: FormFields = [("tel", phone), ("code", code),
            ("type", registeredPhone == phone ? "5" : "4"), ("deviceName", deviceID),
            ("deviceModel", UIDevice.current.model),
            ("enrollmentKeyFingerprint", ProtocolCodec.hash(enrollment.publicKey.derRepresentation.base64EncodedString()))]
        let response = try await wire("/ue/app/user/register", fields: fields, session: nil)
        try require(response, allowed: [0, 111, 119])
        let data = response.data
        guard !data.text("token").isEmpty, !data.text("userId").isEmpty else {
            throw ClientError.invalid("登录响应缺少 token/userId；\(lastStatus)")
        }
        let value = Account(token: data.text("token"), userID: data.text("userId"),
                            needsSchool: response.code == 111 || data.flag("selectSch"))
        try secrets.write(JSONEncoder().encode(value), key: "session")
        generation += 1; invalidateBinding(); account = value
        do { _ = try await ensureBinding() }
        catch { log.add("公钥登记待重试：\(error.localizedDescription)"); throw error }
    }
    func schoolOptions(parent: String?) async throws -> [SchoolOption] {
        let fields: FormFields = parent.map { [("deptId", $0)] } ?? [("pingyinsort", "1")]
        let response = try await authenticated("/ue/app/school/querySchoolAddress", fields: fields)
        let data = response.data
        let rows: [JSON]
        if !data.objects("listDept").isEmpty { rows = data.objects("listDept") }
        else {
            rows = data.keys.sorted().flatMap { key -> [JSON] in
                if let array = data[key] as? [JSON] { return array }
                return data.object(key).keys.sorted().flatMap { data.object(key).objects($0) }
            }
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            let id = row.text("deptId"), name = row.text("name")
            guard !id.isEmpty, !name.isEmpty, seen.insert(id).inserted else { return nil }
            return SchoolOption(id: id, name: name, level: Int(row.text("level")) ?? 0)
        }
    }
    func bindSchool(path: [SchoolOption]) async throws {
        guard !path.isEmpty, var value = account else { throw ClientError.invalid("请选择学校/地址") }
        _ = try await authenticated("/ue/app/user/perfectInformation", fields: [("deptId", path.map(\.id).joined(separator: ","))])
        value.needsSchool = false
        try secrets.write(JSONEncoder().encode(value), key: "session")
        account = value
    }
    func signOut() async throws {
        if let current = account {
            let result = try await wire("/ue/app/user/logOut", fields: [], session: current)
            try require(result, allowed: [0, 107])
        }
        try secrets.delete("session")
        generation += 1; invalidateBinding(); account = nil
    }
    func water(_ action: String, fields: FormFields = [], allowed: Set<Int> = [0]) async throws -> APIResponse {
        try await authenticated("/ue/app/device/" + action, fields: fields, allowed: allowed)
    }
    func bill(_ queryID: String) async throws -> APIResponse {
        guard !queryID.isEmpty else { throw ClientError.invalid("响应尚未提供账单 queryId，不能以 orderNum 代替") }
        return try await authenticated("/ue/app/bill/myBillListInfo", fields: [("queryId", queryID)])
    }
    private func require(_ response: APIResponse, allowed: Set<Int>) throws {
        guard allowed.contains(response.code) else { throw APIError(response: response) }
    }
    private func authenticated(_ path: String, fields: FormFields, allowed: Set<Int> = [0]) async throws -> APIResponse {
        guard let snapshot = account else { throw ClientError.invalid("请先登录") }
        let epoch = generation
        let bootstrap = path == "/ue/app/user/logOut" || path.hasPrefix("/ue/app/security/enhanced/")
        let binding: Binding?
        if bootstrap { binding = nil } else { binding = try await ensureBinding() }
        try checkAccount(snapshot, epoch: epoch)
        let response = try await wire(path, fields: fields, session: snapshot, binding: binding)
        try checkAccount(snapshot, epoch: epoch)
        if (4601...4606).contains(response.code) {
            invalidateBinding(force: true)
            _ = try await ensureBinding()
            // A financial mutation is never replayed automatically after a failed request.
            if path.hasSuffix("/useEquipment") || path.hasSuffix("/endEquipment") {
                throw APIError(response: response)
            }
            let fresh = try await ensureBinding()
            let retried = try await wire(path, fields: fields, session: snapshot, binding: fresh)
            try checkAccount(snapshot, epoch: epoch)
            if (4601...4606).contains(retried.code) { invalidateBinding(force: true) }
            if retried.code == 107 { try expireAccount() }
            try require(retried, allowed: allowed)
            return retried
        }
        if response.code == 107 {
            try expireAccount()
        }
        try require(response, allowed: allowed)
        return response
    }
    private func expireAccount() throws {
        try secrets.delete("session")
        generation += 1; invalidateBinding(); account = nil
    }

    private func ensureBinding() async throws -> Binding {
        guard let snapshot = account else { throw ClientError.invalid("请先登录") }
        let epoch = generation
        let scope = ProtocolCodec.hash(ProtocolCodec.origin + "|" + snapshot.userID + "|" + snapshot.token)
        if let cached, cached.scope == scope, cached.expiry > Date() { return cached }
        if let task = bindingTask { return try await task.value }
        let taskID = UUID(); bindingTaskID = taskID
        let task = Task { try await self.registerBinding(account: snapshot, scope: scope, epoch: epoch) }
        bindingTask = task
        do {
            let value = try await task.value
            try checkAccount(snapshot, epoch: epoch)
            guard bindingTaskID == taskID else { throw CancellationError() }
            cached = value; bindingTask = nil; forceRegistration = false
            return value
        } catch { if bindingTaskID == taskID { bindingTask = nil }; throw error }
    }
    private func registerBinding(account snapshot: Account, scope: String, epoch: Int) async throws -> Binding {
        func security(_ action: String, _ fields: FormFields = []) async throws -> JSON {
            try Task.checkCancellation()
            try checkAccount(snapshot, epoch: epoch)
            let result = try await wire("/ue/app/security/enhanced/" + action, fields: fields, session: snapshot)
            try Task.checkCancellation()
            try checkAccount(snapshot, epoch: epoch)
            if result.code == 107 { try expireAccount() }
            try require(result, allowed: [0])
            return result.data
        }
        let policy = try await security("policy")
        var offset = try checkedOffset(policy)
        let expiry = Date().addingTimeInterval(30)
        guard policy.flag("enabled") else { return Binding(scope: scope, keyID: "", offset: offset, expiry: expiry) }
        if policy.text("keyId").isEmpty && policy.flag("deferBinding") && policy.flag("legacyAllowed") {
            return Binding(scope: scope, keyID: "", offset: offset, expiry: expiry)
        }
        let signingKey = try signer.key(owner: snapshot.userID, reset: policy.flag("keyRevoked"))
        let publicKey = signingKey.publicKey.derRepresentation.base64EncodedString()
        let storedKey = "binding." + ProtocolCodec.hash(snapshot.userID)
        if !forceRegistration, !policy.flag("keyRevoked"), !policy.text("keyId").isEmpty,
           let data = try secrets.read(storedKey),
           let record = try? JSONDecoder().decode(StoredBinding.self, from: data),
           record.scope == scope, record.publicKey == publicKey, record.keyID == policy.text("keyId") {
            return Binding(scope: scope, keyID: record.keyID, offset: offset, expiry: expiry)
        }
        let challenge = try await security("challenge")
        guard !challenge.text("challenge").isEmpty else { throw ClientError.invalid("服务器未返回登记 challenge") }
        if !challenge.text("serverTime").isEmpty { offset = try checkedOffset(challenge) }
        var fields = try signer.registrationProof(owner: snapshot.userID, account: snapshot,
            challenge: challenge.text("challenge"), offset: offset, signingKey: signingKey)
        let enrollmentChallenge = ProtocolCodec.hash("UE-ENROLL-1|" + snapshot.userID + "|"
            + challenge.text("challenge") + "|" + ProtocolCodec.hash(publicKey))
        let enrollment = try signer.registrationProof(owner: "ue-app-enrollment-v1", account: snapshot,
            challenge: enrollmentChallenge, offset: offset, signingKey: signer.key(owner: "ue-app-enrollment-v1"))
        let values = Dictionary(uniqueKeysWithValues: enrollment)
        fields += [("enrollmentPublicKey", values["publicKey"]!), ("enrollmentTimestamp", values["timestamp"]!),
                   ("enrollmentNonce", values["nonce"]!), ("enrollmentProof", values["proof"]!)]
        let result = try await security("register", fields)
        let keyID = result.text("keyId")
        guard !keyID.isEmpty else { throw ClientError.invalid("公钥登记响应缺少 keyId") }
        if !result.text("serverTime").isEmpty { offset = try checkedOffset(result) }
        try secrets.write(JSONEncoder().encode(StoredBinding(scope: scope, publicKey: publicKey, keyID: keyID)), key: storedKey)
        return Binding(scope: scope, keyID: keyID, offset: offset, expiry: expiry)
    }

    private func wire(_ path: String, fields: FormFields, session: Account?, binding: Binding? = nil) async throws -> APIResponse {
        try ProtocolCodec.validatePath(path)
        guard let url = URL(string: ProtocolCodec.origin + path) else { throw ClientError.invalid("URL 无效") }
        let body = try ProtocolCodec.formBody(ProtocolCodec.signedFields(fields, now: ProtocolCodec.now, account: session))
        let slow = Set(["useDeviceInitInfo", "uesDeviceQueryNoSettlement", "useEquipment", "endEquipment", "blefHandleReq", "hnhClearOrder"])
        var request = URLRequest(url: url, timeoutInterval: slow.contains(String(path.split(separator: "/").last ?? "")) ? 30 : 15)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        if let binding, !binding.keyID.isEmpty, let session {
            let headers = try signer.headers(account: session, keyID: binding.keyID, offset: binding.offset, path: path, body: body)
            headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        }
        log.add("HTTP → POST \(path) [\(body.count) bytes]")
        do {
            let (data, reply) = try await transport.data(for: request)
            guard let http = reply as? HTTPURLResponse else { throw ClientError.invalid("非 HTTP 响应") }
            log.add("HTTP STATUS \(path) \(http.statusCode) [\(data.count) bytes]")
            guard (200..<300).contains(http.statusCode) else {
                log.add("HTTP ← \(path) status=\(http.statusCode)")
                throw ClientError.invalid("HTTP \(http.statusCode)，未跟随重定向")
            }
            guard let raw = try JSONSerialization.jsonObject(with: data) as? JSON else { throw ClientError.invalid("响应不是 JSON 对象") }
            let response = try APIResponse(raw: raw)
            lastStatus = "code=\(response.code) msg=\(response.message)"
            log.add("HTTP ← \(path) status=\(http.statusCode) \(lastStatus)")
            return response
        } catch {
            log.add("HTTP × \(path) \(error.localizedDescription)")
            throw error
        }
    }
}

struct SchoolOption: Identifiable, Equatable {
    let id: String
    let name: String
    let level: Int
}
