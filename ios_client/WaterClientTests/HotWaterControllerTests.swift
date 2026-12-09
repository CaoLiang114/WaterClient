import XCTest
@testable import WaterClient

private final class MemoryJournal: TransactionStorage {
    var value: PendingTransaction?
    var saved: [PendingTransaction] = []
    var rejectStage: PendingTransaction.Stage?
    func load() throws -> PendingTransaction? { value }
    func save(_ transaction: PendingTransaction) throws {
        if transaction.stage == rejectStage { throw ClientError.storage("simulated disk failure") }
        value = transaction; saved.append(transaction)
    }
    func clear() throws { value = nil }
}

@MainActor private final class FakeAPI: WaterAPI {
    struct Step {
        let action: String
        var payload: JSON = [:]
        var code = 0
        var error: Error?
        var inspect: ((FormFields) -> Void)?
    }
    var account: Account? = Account(token: "synthetic-token", userID: "42")
    var steps: [Step] = []
    var calls: [String] = []
    var onBill: (() -> Void)?
    func water(_ action: String, fields: FormFields, allowed: Set<Int>) async throws -> APIResponse {
        calls.append(action)
        guard !steps.isEmpty else { XCTFail("Unexpected API \(action)"); throw ClientError.invalid("unexpected API") }
        let step = steps.removeFirst()
        XCTAssertEqual(action, step.action)
        step.inspect?(fields)
        if let error = step.error { throw error }
        let response = try APIResponse(raw: ["code": step.code, "msg": "synthetic", "data": step.payload])
        guard allowed.contains(step.code) else { throw APIError(response: response) }
        return response
    }
    func bill(_ queryID: String) async throws -> APIResponse {
        calls.append("bill:" + queryID)
        onBill?()
        return try APIResponse(raw: ["code": 0, "msg": "ok", "data": ["expAmountStr": "合成测试账单"]])
    }
}

@MainActor private final class FakeBLE: WaterBLE {
    struct Step {
        let sent: String
        let reply: String
        var error: Error?
        var inspect: (() -> Void)?
    }
    var isReady = true
    var connectedDeviceID: String? = "device-1"
    var onDisconnected: (() -> Void)?
    var onUnsolicitedFrame: ((String) -> Void)?
    var onCommandResponse: ((String, String) throws -> Void)?
    var steps: [Step] = []
    var sent: [String] = []
    var connections = 0
    var disconnections = 0
    func connect(to context: DeviceContext) async throws {
        connections += 1; isReady = true; connectedDeviceID = context.device.id
    }
    func send(_ hex: String) async throws -> String {
        sent.append(hex)
        guard !steps.isEmpty else { XCTFail("Unexpected BLE \(hex)"); throw ClientError.invalid("unexpected BLE") }
        let step = steps.removeFirst()
        XCTAssertEqual(hex, step.sent)
        if let error = step.error { throw error }
        try onCommandResponse?(hex, step.reply)
        step.inspect?()
        return step.reply
    }
    func disconnect() { disconnections += 1; isReady = false; connectedDeviceID = nil }
}

@MainActor final class HotWaterControllerTests: XCTestCase {
    private let device = WaterDevice(id: "device-1", wayID: "5", name: "测试水表")
    private func config(_ vendor: WaterVendor = .hnh) -> JSON {
        ["vendorNum": vendor == .hnh ? "72d79a04-b44a-483c-bbf9-2f87c14318a8" : "43d79a04-b44a-483c-bbf9-2f87c14318a8",
         "diMac": "B8:7C:6F:90:12:61", "diNum": "901261", "linkOrder": vendor == .hnh ? "A80100" : "100A0100", "balanceFlag": "1"]
    }
    private func transaction(_ vendor: WaterVendor = .hnh) throws -> PendingTransaction {
        var value = PendingTransaction(userID: "42", context: try DeviceContext(device: device, json: config(vendor)),
            stage: .inUse, handshakeBack: vendor == .hnh ? "A80111" : "100A0111", firstHandshakeBack: "100A0111")
        value.tableName = "table"; value.orderNumber = "order"; value.queryID = "query"
        value.commands = ["linkOrder_4": "A80400", "linkOrder_5": "100A0500"]
        return value
    }
    private func controller(_ api: FakeAPI, _ ble: FakeBLE, _ store: MemoryJournal) -> HotWaterController {
        let value = HotWaterController(api: api, ble: ble, storage: store, log: DiagnosticLog())
        value.select(device)
        return value
    }
    func testHNHStartPersistsBeforeChargingAndOpening() async {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        api.steps = [
            .init(action: "useDeviceInitInfo", payload: config()),
            .init(action: "uesDeviceQueryNoSettlement", payload: ["linkOrder_8": "A80800"]),
            .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80701"]),
            .init(action: "useEquipment", payload: ["tableName": "table", "orderNum": "order", "queryId": "query",
                "linkOrder_2": "A80200", "linkOrder_4": "A80400", "linkOrder_5": "A80500", "linkOrder_6": "A80600"],
                inspect: { _ in XCTAssertEqual(store.value?.stage, .orderingIntent) }),
            .init(action: "blefHandleReq", inspect: { fields in
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: fields)["linkOrder"], "A80122")
            })
        ]
        ble.steps = [
            .init(sent: "A80100", reply: "01A9"),
            .init(sent: "A80800", reply: "A8080800"),
            .init(sent: "A80701", reply: "A80700"),
            .init(sent: "A80100", reply: "A80122"),
            .init(sent: "A80500", reply: "A80500", inspect: {
                XCTAssertEqual(store.value?.orderNumber, "order"); XCTAssertEqual(store.value?.stage, .opening)
            }),
            .init(sent: "A80600", reply: "A80600"),
            .init(sent: "A80200", reply: "A80200")
        ]
        let water = controller(api, ble, store)
        await water.start()
        XCTAssertNil(water.errorMessage)
        XCTAssertEqual(store.value?.stage, .inUse)
        XCTAssertTrue(api.steps.isEmpty); XCTAssertTrue(ble.steps.isEmpty)
    }
    func testStopSavesRawFrameBeforeCloudAndKeepsCleanupFailure() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        api.steps = [
            .init(action: "endEquipment", inspect: { fields in
                XCTAssertEqual(store.value?.balanceFrame, "A80410CAFE")
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: fields)["preBalanceByte"], "A80410CAFE")
            }),
            .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"], inspect: { _ in
                XCTAssertEqual(store.value?.cloudSettled, true)
                XCTAssertEqual(store.value?.stage, .cleanupPending)
            })
        ]
        ble.steps = [.init(sent: "A80400", reply: "A80410CAFE", inspect: {
            XCTAssertEqual(store.value?.balanceFrame, "A80410CAFE", "Notify must persist before send() returns")
        }), .init(sent: "A80799", reply: "BAD0")]
        let water = controller(api, ble, store)
        await water.stop()
        XCTAssertNotNil(water.errorMessage)
        XCTAssertEqual(store.value?.stage, .cleanupPending)
        XCTAssertEqual(store.value?.balanceFrame, "A80410CAFE")
        XCTAssertEqual(api.calls, ["endEquipment", "hnhClearOrder"])
    }
    func testRestartAfterCloudSuccessOnlyClearsNeverChargesOrResettles() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        ble.isReady = false; ble.connectedDeviceID = nil
        var value = try transaction()
        value.stage = .cleanupPending; value.cloudSettled = true
        value.balanceFrame = "A80410CAFE"; value.settlementHandshake = "A80111"
        store.value = value
        api.steps = [
            .init(action: "useDeviceInitInfo", payload: config()),
            .init(action: "uesDeviceQueryNoSettlement"),
            .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"], inspect: { fields in
                let fields = Dictionary(uniqueKeysWithValues: fields)
                XCTAssertEqual(fields["preBalanceByte"], "A80410CAFE")
                XCTAssertEqual(fields["linkOrder"], "A80122")
            })
        ]
        ble.steps = [.init(sent: "A80100", reply: "A80122"), .init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        await water.restoreIfNeeded()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertFalse(api.calls.contains("useEquipment")); XCTAssertFalse(api.calls.contains("endEquipment"))
        XCTAssertTrue(api.calls.contains("bill:query"))
    }
    func testUncertainOrderAndEmptyQueryStayBlocked() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        ble.isReady = false; ble.connectedDeviceID = nil
        var value = try transaction(); value.stage = .orderingIntent
        value.tableName = ""; value.orderNumber = ""; value.queryID = ""
        store.value = value
        api.steps = [.init(action: "useDeviceInitInfo", payload: config()), .init(action: "uesDeviceQueryNoSettlement")]
        ble.steps = [.init(sent: "A80100", reply: "A80122")]
        let water = controller(api, ble, store)
        await water.recover()
        XCTAssertNotNil(water.errorMessage); XCTAssertNotNil(store.value)
        await water.start()
        XCTAssertFalse(api.calls.contains("useEquipment")); XCTAssertFalse(api.calls.contains("endEquipment"))
    }
    func testCleanupUsesCloudContextWithoutResettling() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        var value = try transaction()
        value.cloudSettled = true; value.stage = .cleanupPending; value.balanceFrame = "A80410CAFE"
        store.value = value
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: ["listBillingDetailSettlement": [["tableName": "updated", "orderNum": 123]]]),
                     .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"], inspect: { fields in
                         let form = Dictionary(uniqueKeysWithValues: fields)
                         XCTAssertEqual(form["tableName"], "updated"); XCTAssertEqual(form["orderNum"], "123")
                     })]
        ble.steps = [.init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        await water.recover()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertFalse(api.calls.contains("endEquipment")); XCTAssertEqual(ble.connections, 0)
    }
    func testSettlementTransportFailureRetainsFrameForConfirmedRecovery() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        api.steps = [.init(action: "endEquipment", error: URLError(.timedOut))]
        ble.steps = [.init(sent: "A80400", reply: "A80410CAFE")]
        let water = controller(api, ble, store)
        await water.stop()
        XCTAssertEqual(store.value?.stage, .settling)
        XCTAssertEqual(store.value?.settlementHandshake, "A80111")
        XCTAssertEqual(api.calls, ["endEquipment"])
        let order: JSON = ["tableName": "table", "orderNum": "order", "queryId": "query"]
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: ["listBillingDetailSettlement": [order]]),
                     .init(action: "endEquipment", inspect: { fields in
                         XCTAssertEqual(Dictionary(uniqueKeysWithValues: fields)["linkOrder"], "A80111")
                     }), .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"])]
        ble.steps = [.init(sent: "A80799", reply: "A80700")]
        await water.recover()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertFalse(ble.sent.filter { $0 == "A80400" }.count > 1)
    }
    func testXinnaStartStopAndFinishUsesFirstHandshake() async {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        api.steps = [.init(action: "useDeviceInitInfo", payload: config(.xinna)), .init(action: "uesDeviceQueryNoSettlement"),
            .init(action: "useEquipment", payload: ["tableName": "table", "orderNum": "order", "queryId": "query",
                "linkOrder_3": "100A0300", "linkOrder_4": "100A0400", "linkOrder_5": "100A0500"], inspect: { fields in
                    XCTAssertEqual(Dictionary(uniqueKeysWithValues: fields)["linkOrder"], "100A0111")
                }), .init(action: "blefHandleReq"), .init(action: "endEquipment")]
        ble.steps = [.init(sent: "100A0100", reply: "100A0111"), .init(sent: "100A0300", reply: "100A0301"),
                     .init(sent: "100A0400", reply: "100A4200"), .init(sent: "100A0500", reply: "100A0501")]
        let water = controller(api, ble, store)
        await water.start(); XCTAssertEqual(store.value?.stage, .inUse)
        await water.stop()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertTrue(api.steps.isEmpty); XCTAssertTrue(ble.steps.isEmpty)
    }
    func testDiskFailureBlocksFinancialMutation() async {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.rejectStage = .orderingIntent
        api.steps = [.init(action: "useDeviceInitInfo", payload: config(.xinna)), .init(action: "uesDeviceQueryNoSettlement")]
        ble.steps = [.init(sent: "100A0100", reply: "100A0111")]
        let water = controller(api, ble, store)
        await water.start()
        XCTAssertNotNil(water.errorMessage)
        XCTAssertFalse(api.calls.contains("useEquipment"))
    }
    func testOccupiedStopsBeforeAnyValveWrite() async {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        api.steps = [.init(action: "useDeviceInitInfo", payload: config()), .init(action: "uesDeviceQueryNoSettlement", code: 2001)]
        ble.steps = [.init(sent: "A80100", reply: "A80122")]
        let water = controller(api, ble, store)
        await water.start()
        XCTAssertTrue(water.errorMessage?.contains("2001") == true)
        XCTAssertEqual(ble.sent, ["A80100"]); XCTAssertNil(store.value)
    }
    func testPassiveHNHSettlementReusesLiveHandshakeAndFirstCloudOrder() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        let frame = "A80410F7A4D49D8EDB1048045AEEF51C3F3558A0"
        let completed = expectation(description: "passive HNH settlement completed")
        completed.assertForOverFulfill = true
        api.onBill = { completed.fulfill() }
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: [
            "tableName": "outer", "orderNum": "outer", "data": ["listBillingDetailSettlement": [
                ["data": ["tableName": 201, "orderNum": 202, "queryId": 203]],
                ["tableName": "table", "orderNum": "order"]
            ]]], inspect: { fields in
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: fields)["linkOrder"], "A80111")
                XCTAssertEqual(store.value?.balanceFrame, frame)
            }), .init(action: "endEquipment", inspect: { fields in
                let form = Dictionary(uniqueKeysWithValues: fields)
                XCTAssertEqual(form["tableName"], "201"); XCTAssertEqual(form["orderNum"], "202")
                XCTAssertEqual(form["preBalanceByte"], frame); XCTAssertEqual(form["linkOrder"], "A80111")
                XCTAssertEqual(store.value?.orderNumber, "202")
            }), .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"])]
        ble.steps = [.init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        ble.onUnsolicitedFrame?(frame)
        ble.onUnsolicitedFrame?(frame)
        XCTAssertEqual(store.value?.balanceFrame, frame, "Notify must be saved synchronously")
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertEqual(api.calls, ["uesDeviceQueryNoSettlement", "endEquipment", "hnhClearOrder", "bill:203"])
        XCTAssertEqual(ble.sent, ["A80799"])
        XCTAssertEqual(ble.connections, 0); XCTAssertEqual(ble.disconnections, 0)
    }
    func testPassiveXinnaSettlementReusesConnectionAndFallsBackForEmptyCloudFields() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction(.xinna)
        let completed = expectation(description: "passive Xinna settlement completed")
        api.onBill = { completed.fulfill() }
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: [
            "linkOrder_5": "100A0500", "listBillingDetailSettlement": [["tableName": "", "orderNum": 812]]]),
            .init(action: "endEquipment", inspect: { fields in
                let form = Dictionary(uniqueKeysWithValues: fields)
                XCTAssertEqual(form["tableName"], "table"); XCTAssertEqual(form["orderNum"], "812")
                XCTAssertEqual(form["linkOrder"], "100A0111"); XCTAssertEqual(form["preBalanceByte"], "100A4200")
            })]
        ble.steps = [.init(sent: "100A0500", reply: "100A0501")]
        let water = controller(api, ble, store)
        ble.onUnsolicitedFrame?("100A4200")
        await fulfillment(of: [completed], timeout: 3)
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertEqual(api.calls, ["uesDeviceQueryNoSettlement", "endEquipment", "bill:query"])
        XCTAssertEqual(ble.sent, ["100A0500"])
        XCTAssertEqual(ble.connections, 0); XCTAssertEqual(ble.disconnections, 0)
    }
    func testStoredSettlementFramePreventsAnotherCloseEvenWhenCloudListIsEmpty() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        var value = try transaction(); value.balanceFrame = "A80410CAFE"
        store.value = value
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: ["data": ["tableName": "", "orderNum": ""]]),
                     .init(action: "endEquipment", inspect: { fields in
                         let form = Dictionary(uniqueKeysWithValues: fields)
                         XCTAssertEqual(form["tableName"], "table"); XCTAssertEqual(form["orderNum"], "order")
                         XCTAssertEqual(form["preBalanceByte"], "A80410CAFE"); XCTAssertEqual(form["linkOrder"], "A80111")
                     }), .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"])]
        ble.steps = [.init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        await water.stop()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertEqual(ble.sent, ["A80799"])
        XCTAssertEqual(ble.connections, 0); XCTAssertEqual(ble.disconnections, 0)
    }
    func testFreshSessionRefusalStopsAfterThreeAttemptsAndDisablesAutomaticLoop() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        ble.steps = [.init(sent: "A80400", reply: "A80402AE")]
        for _ in 0..<3 {
            api.steps += [.init(action: "useDeviceInitInfo", payload: config()),
                          .init(action: "uesDeviceQueryNoSettlement", payload: ["linkOrder_4": "A80400",
                            "listBillingDetailSettlement": [["tableName": "table", "orderNum": "order"]]])]
            ble.steps += [.init(sent: "A80100", reply: "A80122"), .init(sent: "A80400", reply: "A80402AE")]
        }
        let water = controller(api, ble, store)
        await water.stop()
        XCTAssertTrue(water.errorMessage?.contains("3 次上限") == true)
        XCTAssertEqual(ble.connections, 3); XCTAssertEqual(ble.disconnections, 3)
        XCTAssertEqual(api.calls.filter { $0 == "useDeviceInitInfo" }.count, 3)
        XCTAssertFalse(api.calls.contains("endEquipment")); XCTAssertNotNil(store.value)
        XCTAssertTrue(api.steps.isEmpty); XCTAssertTrue(ble.steps.isEmpty)
        let calls = api.calls
        ble.onDisconnected?()
        await Task.yield()
        XCTAssertEqual(api.calls, calls, "Exhausted recovery must not automatically restart its budget")
    }
    func testFreshSessionCanSettleBeforeRetryLimit() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        ble.steps = [.init(sent: "A80400", reply: "A80402AE")]
        for reply in ["A80402AE", "A80410CAFE"] {
            api.steps += [.init(action: "useDeviceInitInfo", payload: config()),
                          .init(action: "uesDeviceQueryNoSettlement", payload: ["linkOrder_4": "A80400",
                            "listBillingDetailSettlement": [["tableName": "updated", "orderNum": 999]]])]
            ble.steps += [.init(sent: "A80100", reply: "A80122"), .init(sent: "A80400", reply: reply)]
        }
        api.steps += [.init(action: "endEquipment", inspect: { fields in
            let form = Dictionary(uniqueKeysWithValues: fields)
            XCTAssertEqual(form["tableName"], "updated"); XCTAssertEqual(form["orderNum"], "999")
            XCTAssertEqual(form["linkOrder"], "A80122"); XCTAssertEqual(form["preBalanceByte"], "A80410CAFE")
        }), .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"])]
        ble.steps += [.init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        await water.stop()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertEqual(ble.connections, 2); XCTAssertEqual(ble.disconnections, 2)
        XCTAssertTrue(api.steps.isEmpty); XCTAssertTrue(ble.steps.isEmpty)
    }
    func testPassiveFrameDuringQueryIsUsedInsteadOfAnotherClose() async throws {
        let api = FakeAPI(), ble = FakeBLE(), store = MemoryJournal()
        store.value = try transaction()
        api.steps = [.init(action: "uesDeviceQueryNoSettlement", payload: ["linkOrder_4": "A80400",
            "listBillingDetailSettlement": [["tableName": "updated", "orderNum": 456]]], inspect: { _ in
                ble.onUnsolicitedFrame?("A80410CAFE")
            }), .init(action: "endEquipment"), .init(action: "hnhClearOrder", payload: ["linkOrder_7": "A80799"])]
        ble.steps = [.init(sent: "A80799", reply: "A80700")]
        let water = controller(api, ble, store)
        await water.recover()
        XCTAssertNil(water.errorMessage); XCTAssertNil(store.value)
        XCTAssertEqual(api.calls, ["uesDeviceQueryNoSettlement", "endEquipment", "hnhClearOrder", "bill:query"])
        XCTAssertEqual(ble.sent, ["A80799"]); XCTAssertEqual(ble.connections, 0)
    }
    func testJournalRoundTripAndCorruptionIsNotTreatedAsEmpty() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = FileTransactionStore(url: directory.appendingPathComponent("transaction.json"))
        let value = try transaction()
        try store.save(value)
        XCTAssertEqual(try store.load(), value)
        try Data("broken".utf8).write(to: store.url)
        XCTAssertThrowsError(try store.load())
        try store.clear(); XCTAssertNil(try store.load())
    }
}
