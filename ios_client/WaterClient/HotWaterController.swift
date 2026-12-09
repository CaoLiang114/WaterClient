import Foundation
import Combine

@MainActor final class HotWaterController: ObservableObject {
    @Published private(set) var devices: [WaterDevice] = []
    @Published private(set) var selected: WaterDevice?
    @Published private(set) var pending: PendingTransaction?
    @Published private(set) var busy = false
    @Published private(set) var status = "请选择水表"
    @Published private(set) var errorMessage: String?
    @Published private(set) var bill: JSON?
    private let api: WaterAPI
    private let ble: WaterBLE
    private let storage: TransactionStorage
    private let log: DiagnosticLog
    private var storageFailed = false
    private var launchRecoveryID: UUID?
    private var disconnectedDuringOperation = false
    private var automaticRecoveryUsed = false
    private var billOwner = ""
    private var freshSessionAttempts = 0
    private var settlementRequested = false
    private var settlementScheduled = false
    private struct FreshSessionLimit: LocalizedError {
        var errorDescription: String? { "fresh-session 恢复已达到 3 次上限，已停止自动请求；请手动检查水表与蓝牙状态后重试" }
    }

    init(api: WaterAPI, ble: WaterBLE, storage: TransactionStorage = FileTransactionStore(), log: DiagnosticLog) {
        self.api = api; self.ble = ble; self.storage = storage; self.log = log
        do {
            pending = try storage.load()
            selected = pending?.context.device
            if pending != nil { status = "发现未闭环交易，等待登录后恢复" }
        } catch {
            storageFailed = true
            errorMessage = "交易记录读取失败，已阻止下单：\(error.localizedDescription)"
        }
        ble.onDisconnected = { [weak self] in
            guard let self, self.pending != nil else { return }
            if self.busy { self.disconnectedDuringOperation = true }
            else { self.scheduleRecovery() }
        }
        ble.onUnsolicitedFrame = { [weak self] frame in self?.receivedSettlement(frame) }
        ble.onCommandResponse = { [weak self] sent, frame in
            guard let self else { return }
            try self.receivedCommandResponse(sent: sent, frame: frame)
        }
    }

    private func persist(_ value: PendingTransaction) throws {
        var value = value; value.updatedAt = Date()
        do { try storage.save(value) }
        catch { storageFailed = true; throw ClientError.storage("交易落盘失败，操作已停止：\(error.localizedDescription)") }
        pending = value
        log.add("交易 \(value.id) → \(value.stage.rawValue) order=\(value.orderNumber)")
    }
    private func requireAccount() throws -> Account {
        guard !storageFailed else { throw ClientError.storage("交易存储异常，请修复存储后重启；禁止继续下单") }
        guard let account = api.account else { throw ClientError.invalid("请先登录") }
        if billOwner != account.userID { bill = nil; billOwner = account.userID }
        if let pending, pending.userID != account.userID {
            throw ClientError.invalid("本地有其他账号的未闭环订单，请登录原账号恢复")
        }
        return account
    }
    private func perform(_ action: () async throws -> Void) async {
        guard !busy else { return }
        busy = true; errorMessage = nil; disconnectedDuringOperation = false
        do { _ = try requireAccount(); try await action() }
        catch {
            if error is FreshSessionLimit {
                automaticRecoveryUsed = true; disconnectedDuringOperation = false; settlementRequested = false
            }
            errorMessage = error.localizedDescription; status = "操作未完成，已保留交易记录"; log.add("流程 × \(error.localizedDescription)")
        }
        busy = false
        if settlementRequested {
            scheduleSettlement()
        } else if disconnectedDuringOperation, pending != nil {
            disconnectedDuringOperation = false
            scheduleRecovery()
        }
    }
    private func scheduleRecovery() {
        guard !automaticRecoveryUsed else { return }
        automaticRecoveryUsed = true
        Task { await self.recover(automatic: true) }
    }
    private func scheduleSettlement() {
        guard let transaction = pending, !transaction.cloudSettled,
              ProtocolCodec.acceptsSettlement(transaction.balanceFrame, vendor: transaction.context.vendor) else {
            settlementRequested = false; return
        }
        let id = transaction.id
        guard settlementRequested, !busy, !settlementScheduled else { return }
        settlementScheduled = true
        Task {
            self.settlementScheduled = false
            guard self.pending?.id == id, !self.busy else { self.scheduleSettlement(); return }
            self.settlementRequested = false
            await self.recover(automatic: true)
        }
    }
    func restoreIfNeeded() async {
        guard let transaction = pending, api.account?.userID == transaction.userID,
              launchRecoveryID != transaction.id else { return }
        launchRecoveryID = transaction.id
        await recover(automatic: true)
    }
    func loadDevices() async {
        await perform {
            let response = try await api.water("findDeviceCommonlyByUserId", fields: [], allowed: [0])
            devices = try response.data.objects("listDeviceCommonly").map(WaterDevice.init(json:))
            status = devices.isEmpty ? "暂无常用设备，可输入设备 ID" : "请选择水表"
        }
    }
    func select(_ device: WaterDevice) {
        guard !busy, pending == nil || pending?.context.device.id == device.id else {
            errorMessage = "请先结清当前水表订单"; return
        }
        selected = device
    }
    private func initialize(_ device: WaterDevice, onlyClose: Bool) async throws -> DeviceContext {
        status = "读取水表配置…"
        let response = try await api.water("useDeviceInitInfo", fields: [
            ("type", "5"), ("deviceInfId", device.id), ("fromMinAppOrderPlace", "1")], allowed: [0])
        if !onlyClose && response.data.valueText("balanceFlag") == "-1" {
            throw ClientError.invalid("余额不足，服务器禁止开水；仍可结束结算")
        }
        if response.data.valueText("balanceFlag") == "0" { log.add("余额提示：\(response.message)") }
        return try DeviceContext(device: device, json: response.data)
    }
    private func handshake(_ context: DeviceContext) async throws -> String {
        try await ble.connect(to: context)
        status = "水表握手…"
        let delays: [UInt64] = [0, 800_000_000, 2_000_000_000, 4_000_000_000]
        for delay in delays {
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
            var frame = try await ble.send(context.handshake)
            if context.vendor == .hnh { frame = ProtocolCodec.recoverHNHHead(frame) }
            if context.vendor == .xinna || frame.hasPrefix("A801") { return frame }
            log.add("握手回包前缀不符：\(frame)")
        }
        throw ClientError.bluetooth("HNH 握手失败，未收到 A801")
    }
    private func query(_ context: DeviceContext, back: String) async throws -> JSON {
        status = "查询未结订单…"
        let result = try await api.water("uesDeviceQueryNoSettlement", fields: [
            ("type", "1"), ("deviceInfId", context.device.id), ("linkOrder", back),
            ("fromMinAppOrderPlace", "1"), ("theConnectionMethod", "1")], allowed: [0, 2001])
        if result.code == 2001 {
            log.add("占用详情 \(result.payload.pretty)")
            throw APIError(response: result)
        }
        return result.payload
    }
    private func commands(_ payload: JSON) -> [String: String] {
        var result: [String: String] = [:]
        for key in Set(payload.keys).union(payload.object("data").keys) where key.hasPrefix("linkOrder_") {
            let value = payload.valueText(key)
            if !value.isEmpty { result[key] = value }
        }
        return result
    }
    private func settlementRows(_ payload: JSON) -> [JSON] {
        let rows = payload.objects("listBillingDetailSettlement")
        return rows.isEmpty ? payload.object("data").objects("listBillingDetailSettlement") : rows
    }
    private func update(_ transaction: inout PendingTransaction, payload: JSON, takeOrder: Bool) {
        transaction.commands = commands(payload)
        guard takeOrder else { return }
        let row = settlementRows(payload).first ?? [:]
        for key in ["tableName", "orderNum", "queryId"] {
            let value = row.valueText(key).isEmpty ? payload.valueText(key) : row.valueText(key)
            if !value.isEmpty {
                switch key {
                case "tableName": transaction.tableName = value
                case "orderNum": transaction.orderNumber = value
                default: transaction.queryID = value
                }
            }
        }
    }
    private func command(_ key: String, in transaction: PendingTransaction) throws -> String {
        guard let value = transaction.commands[key], !value.isEmpty else {
            throw ClientError.invalid("服务器未提供 \(key)，不能构造或重放旧指令")
        }
        _ = try ProtocolCodec.decodeHex(value)
        return value
    }
    private func newTransaction(_ context: DeviceContext, back: String) throws -> PendingTransaction {
        PendingTransaction(userID: try requireAccount().userID, context: context, stage: .orderingIntent,
                           handshakeBack: back, firstHandshakeBack: back)
    }

    // Only the foreground start action may reach useEquipment.
    func start() async {
        await perform {
            guard pending == nil else { throw ClientError.invalid("存在未闭环订单，请先结束结算/异常补单") }
            freshSessionAttempts = 0
            guard let selected else { throw ClientError.invalid("请选择水表") }
            let context = try await initialize(selected, onlyClose: false)
            var back = try await handshake(context)
            let firstBack = back
            for attempt in 1...5 {
                back = try await closeHistory(context, back: back, firstBack: firstBack)
                var transaction = try newTransaction(context, back: back)
                transaction.firstHandshakeBack = firstBack
                try persist(transaction)
                status = "预扣下单…"
                let response = try await api.water("useEquipment", fields: [
                    ("deviceInfId", selected.id), ("billType", selected.wayID), ("lackBalance", "lackBalance"),
                    ("linkOrder", context.vendor == .xinna ? firstBack : back),
                    ("fromMinAppOrderPlace", "1"), ("theConnectionMethod", "1")], allowed: [0])
                update(&transaction, payload: response.payload, takeOrder: true)
                transaction.stage = .ordered
                try persist(transaction)
                guard transaction.hasOrder else { throw ClientError.invalid("下单响应缺少订单标识，已保存意图，须先查询恢复") }
                if transaction.commands[context.vendor.openCommand] == nil {
                    log.add("缺少开阀帧，第 \(attempt)/5 轮：先结清本次订单再决定重新下单")
                    try await recoverTransaction(readStatus: true)
                    guard pending == nil, attempt < 5 else { throw ClientError.invalid("开阀指令缺失，达到恢复上限") }
                    back = try await handshake(context)
                    continue
                }
                transaction.stage = .opening; try persist(transaction)
                status = "配置并打开水阀…"
                if context.vendor == .hnh {
                    _ = try await ble.send(command("linkOrder_5", in: transaction))
                    if let config = transaction.commands["linkOrder_6"] { _ = try await ble.send(config) }
                }
                let opened = try await ble.send(command(context.vendor.openCommand, in: transaction))
                _ = try await api.water("blefHandleReq", fields: [
                    ("deviceInfId", selected.id), ("fromMinAppOrderPlace", "1"), ("resultOrder", opened),
                    ("linkOrder", context.vendor == .xinna ? firstBack : back)], allowed: [0])
                transaction.stage = .inUse; try persist(transaction)
                automaticRecoveryUsed = false
                status = "使用中"; return
            }
        }
    }

    private func closeHistory(_ context: DeviceContext, back initialBack: String, firstBack: String, onlyClose: Bool = false) async throws -> String {
        var back = initialBack
        for round in 0...5 {
            let payload = try await query(context, back: back)
            let outstanding = !settlementRows(payload).isEmpty
            if outstanding && round >= (context.vendor == .hnh ? 3 : 5) {
                throw ClientError.invalid("历史账单仍未闭环，达到自检上限，请核对账单")
            }
            if context.vendor == .xinna && !outstanding {
                if onlyClose, let finish = commands(payload)["linkOrder_5"] { _ = try await ble.send(finish) }
                return back
            }
            var transaction = try newTransaction(context, back: back)
            transaction.firstHandshakeBack = firstBack
            update(&transaction, payload: payload, takeOrder: true)
            if outstanding && !transaction.hasOrder { throw ClientError.invalid("历史账单缺少 tableName/orderNum") }
            transaction.stage = .closing; try persist(transaction)
            let frame = try await ble.send(command(context.vendor == .hnh ? "linkOrder_8" : "linkOrder_2", in: transaction))
            try recordFrame(frame, transaction: &transaction, hasOutstanding: outstanding)
            if outstanding { try await settle(&transaction) }
            else { transaction.cloudSettled = true; transaction.stage = .cleanupPending; try persist(transaction) }
            try await finish(&transaction, history: true)
            if context.vendor == .hnh { back = try await handshake(context) }
            if !outstanding { return back }
        }
        throw ClientError.invalid("历史账单处理超过五轮，请核对账单")
    }

    func stop() async {
        await perform {
            freshSessionAttempts = 0
            guard var transaction = pending else { try await closeOnly(); return }
            if transaction.cloudSettled { try await cleanupRecovery(&transaction); return }
            if !transaction.balanceFrame.isEmpty { try await recoverTransaction(); return }
            guard transaction.hasOrder, transaction.stage == .inUse,
                  ble.isReady, ble.connectedDeviceID == transaction.context.device.id else {
                try await recoverTransaction(); return
            }
            transaction.stage = .closing; try persist(transaction)
            let frame = try await ble.send(command("linkOrder_4", in: transaction))
            if transaction.context.vendor == .hnh && !frame.hasPrefix("A80410") && !frame.hasPrefix("A80808") {
                log.add("SETTLE_DEV_REFUSED，转 fresh-session 恢复")
                try await recoverTransaction(forceFreshSession: true); return
            }
            if frame.hasPrefix("A80808"), transaction.context.vendor == .hnh {
                try recordFrame(frame, transaction: &transaction, hasOutstanding: true)
                let payload = try await query(transaction.context, back: transaction.handshakeBack)
                update(&transaction, payload: payload, takeOrder: true)
                try persist(transaction)
                if settlementRows(payload).isEmpty {
                    try recordFrame(frame, transaction: &transaction, hasOutstanding: false)
                    try await clearHNH(&transaction)
                    await refreshBill(transaction.queryID)
                    throw ClientError.invalid("A80808 且未查到当前未结订单，已清理水表；请核对账单，未认定退款成功")
                }
            }
            try recordFrame(frame, transaction: &transaction, hasOutstanding: true)
            try await settle(&transaction)
            try await finish(&transaction)
        }
    }
    func recover(automatic: Bool = false) async {
        await perform {
            if !automatic { freshSessionAttempts = 0 }
            if pending == nil { try await closeOnly() }
            else { try await recoverTransaction() }
        }
    }
    private func closeOnly() async throws {
        guard let selected else { throw ClientError.invalid("请选择需要补单的水表") }
        let context = try await initialize(selected, onlyClose: true)
        let back = try await handshake(context)
        _ = try await closeHistory(context, back: back, firstBack: back, onlyClose: true)
        status = "未结账查询/清理已完成；金额以账单为准"
    }
    private func adoptStoredFrame(_ transaction: inout PendingTransaction) {
        guard let stored = pending, stored.id == transaction.id, !transaction.cloudSettled,
              ProtocolCodec.acceptsSettlement(stored.balanceFrame, vendor: transaction.context.vendor) else { return }
        transaction.balanceFrame = stored.balanceFrame
        transaction.settlementHandshake = stored.settlementHandshake
        transaction.stage = .closing
    }
    private func prepareSession(_ transaction: inout PendingTransaction, forceFresh: Bool = false) async throws {
        adoptStoredFrame(&transaction)
        let live = ble.isReady && ble.connectedDeviceID == transaction.context.device.id && !transaction.handshakeBack.isEmpty
        if live && (!forceFresh || ProtocolCodec.acceptsSettlement(transaction.balanceFrame, vendor: transaction.context.vendor)) { return }
        guard freshSessionAttempts < 3 else { throw FreshSessionLimit() }
        freshSessionAttempts += 1
        log.add("fresh-session \(freshSessionAttempts)/3")
        if forceFresh { ble.disconnect() }
        let context = try await initialize(transaction.context.device, onlyClose: true)
        transaction.context = context
        transaction.handshakeBack = try await handshake(context)
        if context.vendor == .xinna { transaction.firstHandshakeBack = transaction.handshakeBack }
        try persist(transaction)
    }
    private func recoverTransaction(readStatus: Bool = false, forceFreshSession: Bool = false) async throws {
        guard var transaction = pending else { return }
        if transaction.stage == .settled { try complete(transaction); return }
        if transaction.cloudSettled { try await cleanupRecovery(&transaction); return }
        status = "恢复未闭环交易…"
        var fresh = forceFreshSession
        while true {
            try await prepareSession(&transaction, forceFresh: fresh)
            let context = transaction.context
            let payload = try await query(context, back: transaction.handshakeBack)
            adoptStoredFrame(&transaction)
            update(&transaction, payload: payload, takeOrder: true)
            if settlementRows(payload).isEmpty && !(transaction.hasOrder && ProtocolCodec.acceptsSettlement(transaction.balanceFrame, vendor: context.vendor)) {
                try persist(transaction)
                await refreshBill(transaction.queryID)
                throw ClientError.invalid("云端未查到未结账单且没有完整结账上下文，已保留记录；请核对账单后再处理")
            }
            guard transaction.hasOrder else { throw ClientError.invalid("恢复查询未提供订单标识") }
            if !transaction.balanceFrame.isEmpty && transaction.settlementHandshake.isEmpty {
                transaction.settlementHandshake = context.vendor == .xinna ? transaction.firstHandshakeBack : transaction.handshakeBack
            }
            try persist(transaction)
            if transaction.balanceFrame.isEmpty {
                transaction.stage = .closing; try persist(transaction)
                let key = readStatus ? (context.vendor == .hnh ? "linkOrder_8" : "linkOrder_2")
                    : (context.vendor == .xinna && transaction.commands["linkOrder_4"] == nil ? "linkOrder_2" : "linkOrder_4")
                let frame = try await ble.send(command(key, in: transaction))
                adoptStoredFrame(&transaction)
                if transaction.balanceFrame.isEmpty {
                    if context.vendor == .hnh && !frame.hasPrefix("A80410") && !frame.hasPrefix("A80808") {
                        log.add("SETTLE_DEV_REFUSED \(frame)，尝试有限 fresh-session 恢复")
                        fresh = true; continue
                    }
                    try recordFrame(frame, transaction: &transaction, hasOutstanding: true)
                }
            }
            try await settle(&transaction)
            try await finish(&transaction)
            return
        }
    }
    private func recordFrame(_ frame: String, transaction: inout PendingTransaction, hasOutstanding: Bool) throws {
        _ = try ProtocolCodec.decodeHex(frame)
        if transaction.context.vendor == .hnh {
            guard frame.hasPrefix("A80410") || frame.hasPrefix("A80808") else {
                throw ClientError.bluetooth("结账帧前缀无效，未提交结算：\(frame)")
            }
            if frame.hasPrefix("A80808") && !hasOutstanding { log.add("A80808：仅清理，不作为退款成功依据") }
        }
        transaction.balanceFrame = frame
        transaction.settlementHandshake = transaction.context.vendor == .xinna ? transaction.firstHandshakeBack : transaction.handshakeBack
        try persist(transaction)
    }
    private func settle(_ transaction: inout PendingTransaction) async throws {
        guard !transaction.cloudSettled, transaction.hasOrder, !transaction.balanceFrame.isEmpty,
              !transaction.settlementHandshake.isEmpty else { throw ClientError.invalid("结算上下文不完整") }
        transaction.stage = .settling; try persist(transaction)
        status = "云端结算退费…"
        for attempt in 1...3 {
            let began = Date()
            do {
                let response = try await api.water("endEquipment", fields: [
                    ("fromMinAppOrderPlace", "1"), ("preBalanceByte", transaction.balanceFrame),
                    ("linkOrder", transaction.settlementHandshake), ("theConnectionMethod", "1"),
                    ("tableName", transaction.tableName), ("orderNum", transaction.orderNumber)], allowed: [0])
                let queryID = response.payload.valueText("queryId")
                if !queryID.isEmpty { transaction.queryID = queryID }
                transaction.cloudSettled = true; transaction.stage = .cleanupPending
                try persist(transaction); return
            } catch let error as APIError where error.response.message.contains("网络开小差") && Date().timeIntervalSince(began) < 15 && attempt < 3 {
                log.add("服务器明确返回网络开小差，1500ms 后重试结算（\(attempt)/3）")
                try await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }
    private func cleanupRecovery(_ transaction: inout PendingTransaction) async throws {
        try await prepareSession(&transaction)
        let payload = try await query(transaction.context, back: transaction.handshakeBack)
        update(&transaction, payload: payload, takeOrder: true)
        try persist(transaction)
        try await finish(&transaction)
    }
    private func finish(_ transaction: inout PendingTransaction, history: Bool = false) async throws {
        guard transaction.cloudSettled else { throw ClientError.invalid("云结算尚未确认，不能清除交易记录") }
        status = "清理水表状态…"
        if transaction.context.vendor == .hnh {
            try await clearHNH(&transaction)
        } else if !history, let finish = transaction.commands["linkOrder_5"] {
            _ = try await ble.send(finish)
        }
        transaction.stage = .settled; try persist(transaction)
        try complete(transaction)
        await refreshBill(transaction.queryID)
        status = transaction.hasOrder ? "结算与水表清理完成，请核对账单" : "水表清理完成"
    }
    private func clearHNH(_ transaction: inout PendingTransaction) async throws {
        guard transaction.balanceFrame.hasPrefix("A80808") || transaction.balanceFrame.hasPrefix("A80410") else {
            throw ClientError.invalid("HNH 清零缺少完整结账/状态回包")
        }
        var fields: FormFields = [("deviceInfId", transaction.context.device.id), ("linkOrder", transaction.handshakeBack),
                                  ("preBalanceByte", transaction.balanceFrame), ("theConnectionMethod", "1")]
        if transaction.hasOrder { fields += [("tableName", transaction.tableName), ("orderNum", transaction.orderNumber)] }
        let response = try await api.water("hnhClearOrder", fields: fields, allowed: [0])
        let clear = response.payload.valueText("linkOrder_7")
        guard !clear.isEmpty else { throw ClientError.invalid("hnhClearOrder 未返回新 linkOrder_7；保留待清零状态") }
        transaction.commands["linkOrder_7"] = clear; try persist(transaction)
        let reply = try await ble.send(clear)
        guard reply.hasPrefix("A807") else { throw ClientError.bluetooth("CLEAR_ORDER_BAD_RESP：\(reply)") }
    }
    private func complete(_ transaction: PendingTransaction) throws {
        if !transaction.queryID.isEmpty {
            UserDefaults.standard.set(transaction.queryID, forKey: "lastBillQueryID." + ProtocolCodec.hash(transaction.userID))
        }
        try storage.clear(); pending = nil
    }
    func refreshLastBill() async {
        guard let account = try? requireAccount() else { return }
        await refreshBill(pending?.queryID ?? UserDefaults.standard.string(forKey: "lastBillQueryID." + ProtocolCodec.hash(account.userID)) ?? "")
    }
    private func refreshBill(_ queryID: String) async {
        guard !queryID.isEmpty else { return }
        do { bill = try await api.bill(queryID).data }
        catch { log.add("账单刷新失败：\(error.localizedDescription)") }
    }
    private func receivedSettlement(_ frame: String) {
        guard var transaction = pending, !transaction.cloudSettled,
              [.inUse, .closing].contains(transaction.stage),
              ProtocolCodec.acceptsSettlement(frame, vendor: transaction.context.vendor) else { return }
        guard !ProtocolCodec.acceptsSettlement(transaction.balanceFrame, vendor: transaction.context.vendor) else { return }
        do {
            transaction.stage = .closing
            try recordFrame(frame, transaction: &transaction, hasOutstanding: true)
            log.add("主动结账通知已落盘，先查未结再结算")
            settlementRequested = true
            scheduleSettlement()
        } catch { errorMessage = error.localizedDescription }
    }
    private func receivedCommandResponse(sent: String, frame: String) throws {
        guard var transaction = pending, transaction.stage == .closing, !transaction.cloudSettled else { return }
        let keys = transaction.context.vendor == .hnh ? ["linkOrder_4", "linkOrder_8"] : ["linkOrder_4", "linkOrder_2"]
        let closing = keys.compactMap { transaction.commands[$0] }.contains {
            guard let data = try? ProtocolCodec.decodeHex($0) else { return false }
            return ProtocolCodec.hex(data) == sent
        }
        guard closing else { return }
        if transaction.context.vendor == .hnh && !frame.hasPrefix("A80410") && !frame.hasPrefix("A80808") { return }
        // Persist in the Notify callback, before the command continuation can resume.
        let hasOrder = transaction.hasOrder
        try recordFrame(frame, transaction: &transaction, hasOutstanding: hasOrder)
    }
}
