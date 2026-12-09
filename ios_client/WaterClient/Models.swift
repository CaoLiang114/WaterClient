import Foundation

struct Account: Codable, Equatable {
    var token: String
    var userID: String
    var needsSchool: Bool = false
}

enum WaterVendor: String, Codable {
    case hnh, xinna
    init(number: String) throws {
        switch number.lowercased() {
        case "72d79a04-b44a-483c-bbf9-2f87c14318a8", "9d7b8706-035b-468c-a92e-a13748cd6939": self = .hnh
        case "43d79a04-b44a-483c-bbf9-2f87c14318a8": self = .xinna
        default: throw ClientError.invalid("不支持的热水厂商：\(number)")
        }
    }
    var service: String { self == .hnh ? "FEE9" : "FF12" }
    var write: String { self == .hnh ? "D44BC439-ABFD-45A2-B575-925416129600" : "FF01" }
    var notify: String { self == .hnh ? "D44BC439-ABFD-45A2-B575-925416129601" : "FF02" }
    var openCommand: String { self == .hnh ? "linkOrder_2" : "linkOrder_3" }
}

struct WaterDevice: Identifiable, Codable, Equatable {
    var id: String
    var wayID: String
    var name: String
    var number: String
    init(json: JSON) throws {
        id = json.text("deviceInfId"); wayID = json.text("deviceWayId")
        name = json.text("deviceName"); number = json.text("deviceNum")
        guard !id.isEmpty, id != "0", !wayID.isEmpty else { throw ClientError.invalid("设备响应缺少 ID 或类型") }
    }
    init(id: String, wayID: String, name: String, number: String = "") {
        self.id = id; self.wayID = wayID; self.name = name; self.number = number
    }
}

struct DeviceContext: Codable, Equatable {
    var device: WaterDevice
    var vendor: WaterVendor
    var mac: String
    var number: String
    var handshake: String
    init(device: WaterDevice, json: JSON) throws {
        guard json.valueText("theConnectionMethod") != "2" else { throw ClientError.invalid("此设备为联网模式，本客户端只支持 BLE 热水") }
        self.device = device
        vendor = try WaterVendor(number: json.valueText("vendorNum"))
        mac = json.valueText("diMac"); number = json.valueText("diNum")
        handshake = json.valueText("linkOrder")
        _ = try ProtocolCodec.decodeHex(handshake)
    }
}

struct APIResponse {
    let code: Int
    let message: String
    let raw: JSON
    var data: JSON {
        if let object = raw["data"] as? JSON { return object }
        if let value = raw["data"], !(value is NSNull) { return ["data": value] }
        return [:]
    }
    var payload: JSON { [2001, 123, 1234].contains(code) ? raw : data }
    init(raw: JSON) throws {
        guard let number = Int(raw.text("code").trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ClientError.invalid("响应缺少合法业务 code")
        }
        code = number; message = raw.text("msg"); self.raw = raw
    }
}

struct APIError: LocalizedError {
    let response: APIResponse
    var code: Int { response.code }
    var errorDescription: String? {
        let detail = [response.payload.valueText("errMsg"), response.payload.valueText("errImrUrl")]
            .filter { !$0.isEmpty && $0 != response.message }.joined(separator: "\n")
        return "code=\(code) msg=\(response.message)" + (detail.isEmpty ? "" : "\n" + detail)
    }
}

struct PendingTransaction: Codable, Equatable {
    enum Stage: String, Codable { case orderingIntent, ordered, opening, inUse, closing, settling, cleanupPending, settled }
    var id = UUID()
    var userID: String
    var context: DeviceContext
    var stage: Stage
    var handshakeBack: String
    var firstHandshakeBack: String
    var commands: [String: String] = [:]
    var tableName = ""
    var orderNumber = ""
    var queryID = ""
    var balanceFrame = ""
    var settlementHandshake = ""
    var cloudSettled = false
    var updatedAt = Date()
    var hasOrder: Bool { !tableName.isEmpty && !orderNumber.isEmpty }
}

@MainActor protocol WaterAPI: AnyObject {
    var account: Account? { get }
    func water(_ action: String, fields: FormFields, allowed: Set<Int>) async throws -> APIResponse
    func bill(_ queryID: String) async throws -> APIResponse
}

@MainActor protocol WaterBLE: AnyObject {
    var isReady: Bool { get }
    var connectedDeviceID: String? { get }
    var onDisconnected: (() -> Void)? { get set }
    var onUnsolicitedFrame: ((String) -> Void)? { get set }
    var onCommandResponse: ((String, String) throws -> Void)? { get set }
    func connect(to context: DeviceContext) async throws
    func send(_ hex: String) async throws -> String
    func disconnect()
}

protocol TransactionStorage {
    func load() throws -> PendingTransaction?
    func save(_ transaction: PendingTransaction) throws
    func clear() throws
}
