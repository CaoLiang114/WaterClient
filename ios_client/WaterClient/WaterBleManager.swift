import Foundation
import Combine
@preconcurrency import CoreBluetooth

struct NearbyWater: Identifiable {
    let id: UUID
    let name: String
    let peripheralName: String
    let rssi: Int
}

@MainActor final class WaterBleManager: NSObject, ObservableObject, WaterBLE, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var nearby: [NearbyWater] = []
    @Published private(set) var status = "蓝牙初始化中"
    @Published private(set) var isReady = false
    @Published private(set) var isScanning = false
    private(set) var connectedDeviceID: String?
    var onDisconnected: (() -> Void)?
    var onUnsolicitedFrame: ((String) -> Void)?
    var onCommandResponse: ((String, String) throws -> Void)?
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var known: [UUID: CBPeripheral] = [:]
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withoutResponse
    private var target: DeviceContext?
    private let log: DiagnosticLog
    private let defaults: UserDefaults
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var connectTimeout: Task<Void, Never>?
    private var cachedTimeout: Task<Void, Never>?
    private var settlingDelay: Task<Void, Never>?
    private var connectionID = UUID()
    private var scanWhenPowered = false

    private final class Command {
        let id: UUID
        let data: Data
        let continuation: CheckedContinuation<String, Error>
        var attempts = 0
        var writeRetries = 0
        var waitingForCapacity = false
        var waitingForWriteAck = false
        var timer: Task<Void, Never>?
        var retry: Task<Void, Never>?
        init(id: UUID, data: Data, continuation: CheckedContinuation<String, Error>) {
            self.id = id; self.data = data; self.continuation = continuation
        }
    }
    private var queue: [Command] = []
    private var pending: Command?

    init(log: DiagnosticLog, defaults: UserDefaults = .standard) {
        self.log = log; self.defaults = defaults
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }
    func binding(for deviceID: String) -> UUID? {
        guard let value = (defaults.dictionary(forKey: "waterBindings") as? [String: String])?[deviceID] else { return nil }
        return UUID(uuidString: value)
    }
    func bind(_ identifier: UUID, to deviceID: String) {
        guard !deviceID.isEmpty, known[identifier] != nil else { return }
        var bindings = defaults.dictionary(forKey: "waterBindings") as? [String: String] ?? [:]
        bindings[deviceID] = identifier.uuidString
        defaults.set(bindings, forKey: "waterBindings")
        log.add("BLE 绑定 deviceInfId=\(deviceID) peripheral=\(identifier.uuidString)")
        if target?.device.id == deviceID, connectContinuation != nil, let value = known[identifier] {
            beginConnection(value)
        }
    }
    func startScanning() {
        scanWhenPowered = true
        guard central.state == .poweredOn else { status = powerDescription; return }
        if !central.isScanning {
            central.scanForPeripherals(withServices: [CBUUID(string: "FEE9"), CBUUID(string: "FF12")],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        }
        isScanning = true
        status = "扫描附近水表；可按名称自动匹配或手动绑定"
    }
    func stopScanning() {
        scanWhenPowered = false
        central.stopScan(); isScanning = false
    }
    private var powerDescription: String {
        switch central.state {
        case .poweredOff: return "请打开系统蓝牙"
        case .unauthorized: return "请在系统设置中允许蓝牙访问"
        case .unsupported: return "此设备不支持 BLE"
        case .resetting: return "蓝牙正在重置"
        case .unknown: return "正在等待蓝牙状态"
        case .poweredOn: return "蓝牙已开启"
        @unknown default: return "未知蓝牙状态"
        }
    }
    func connect(to context: DeviceContext) async throws {
        if isReady, connectedDeviceID == context.device.id { return }
        guard connectContinuation == nil, pending == nil, queue.isEmpty else {
            throw ClientError.bluetooth("另一个蓝牙操作尚未结束")
        }
        disconnect()
        let requestID = UUID()
        connectionID = requestID; target = context
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connectContinuation = continuation
                connectTimeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 35_000_000_000) } catch { return }
                    guard let self, self.connectionID == requestID else { return }
                    self.failConnection(ClientError.bluetooth("连接超时；请选择附近水表手动绑定后重试"))
                }
                if central.state == .poweredOn { locateTarget() }
                else if [.poweredOff, .unauthorized, .unsupported].contains(central.state) {
                    failConnection(ClientError.bluetooth(powerDescription))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard self?.connectionID == requestID else { return }
                self?.failConnection(CancellationError())
            }
        }
    }
    private func locateTarget() {
        guard let target else { return }
        if let id = binding(for: target.device.id), let saved = central.retrievePeripherals(withIdentifiers: [id]).first {
            known[id] = saved
            beginConnection(saved)
            let requestID = connectionID
            cachedTimeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
                guard let self, self.connectionID == requestID, !self.isReady else { return }
                self.log.add("BLE 已绑定外设直连未就绪，转扫描")
                if let old = self.peripheral { self.central.cancelPeripheralConnection(old) }
                self.peripheral = nil
                self.startScanning()
            }
        } else { startScanning() }
    }
    private func beginConnection(_ value: CBPeripheral) {
        cachedTimeout?.cancel(); cachedTimeout = nil
        settlingDelay?.cancel(); settlingDelay = nil
        if let old = peripheral, old.identifier != value.identifier { central.cancelPeripheralConnection(old) }
        peripheral = value; value.delegate = self
        writeCharacteristic = nil; notifyCharacteristic = nil; isReady = false
        status = "连接 \(value.name ?? value.identifier.uuidString)…"
        log.add("BLE CONNECT \(value.identifier.uuidString)")
        if value.state == .connected { discover(value) }
        else { central.connect(value, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true]) }
    }
    private func discover(_ value: CBPeripheral) {
        guard let target else { return }
        status = "发现水表服务…"
        value.discoverServices([CBUUID(string: target.vendor.service)])
    }
    private func failConnection(_ error: Error) {
        connectTimeout?.cancel(); connectTimeout = nil
        cachedTimeout?.cancel(); cachedTimeout = nil
        settlingDelay?.cancel(); settlingDelay = nil
        let continuation = connectContinuation; connectContinuation = nil
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil; isReady = false; connectedDeviceID = nil
        writeCharacteristic = nil; notifyCharacteristic = nil
        stopScanning(); status = error.localizedDescription
        log.add("BLE CONNECT × \(status)")
        continuation?.resume(throwing: error)
    }
    func disconnect() {
        connectTimeout?.cancel(); cachedTimeout?.cancel(); settlingDelay?.cancel()
        connectTimeout = nil; cachedTimeout = nil; settlingDelay = nil
        let continuation = connectContinuation; connectContinuation = nil
        continuation?.resume(throwing: CancellationError())
        failCommands(ClientError.bluetooth("连接已结束"))
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil; isReady = false; connectedDeviceID = nil; target = nil
        writeCharacteristic = nil; notifyCharacteristic = nil
        stopScanning(); status = "未连接"
    }

    func send(_ hex: String) async throws -> String {
        let data = try ProtocolCodec.decodeHex(hex)
        guard isReady else { throw ClientError.bluetooth("水表尚未连接/订阅通知") }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                queue.append(Command(id: id, data: data, continuation: continuation))
                runQueue()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelCommand(id) }
        }
    }
    private func cancelCommand(_ id: UUID) {
        if pending?.id == id {
            disconnect()
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            let item = queue.remove(at: index)
            item.continuation.resume(throwing: CancellationError())
        }
    }
    private func runQueue() {
        guard pending == nil, !queue.isEmpty else { return }
        pending = queue.removeFirst()
        transmit()
    }
    private func transmit(writeRetry: Bool = false) {
        guard let command = pending, let peripheral, let writeCharacteristic, isReady else {
            failCommands(ClientError.bluetooth("发送前连接失效")); return
        }
        guard command.data.count <= peripheral.maximumWriteValueLength(for: writeType) else {
            finishCommand(.failure(ClientError.bluetooth("帧超过本机单次写入上限；协议未定义分片，已停止发送")))
            return
        }
        command.timer?.cancel()
        if writeType == .withoutResponse && !peripheral.canSendWriteWithoutResponse {
            command.waitingForCapacity = true
            command.timer = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 6_000_000_000) } catch { return }
                guard self?.pending?.id == command.id else { return }
                self?.abortTransport("蓝牙发送缓冲区等待超时")
            }
            return
        }
        command.waitingForCapacity = false
        command.waitingForWriteAck = writeType == .withResponse
        if !writeRetry { command.attempts += 1 }
        log.add("BLE WRITE \(ProtocolCodec.hex(command.data)) [\(writeType == .withoutResponse ? "withoutResponse" : "withResponse"), \(command.attempts)]")
        peripheral.writeValue(command.data, for: writeCharacteristic, type: writeType)
        let policy = ProtocolCodec.retryPolicy(command.data)
        command.timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(policy.seconds * 1_000_000_000)) } catch { return }
            guard let self, self.pending?.id == command.id else { return }
            if command.attempts < policy.attempts {
                command.writeRetries = 0
                self.transmit()
            } else { self.abortTransport("水表回包超时（\(policy.seconds)秒 × \(policy.attempts)次）") }
        }
    }
    private func finishCommand(_ result: Result<String, Error>) {
        guard let item = pending else { return }
        pending = nil; item.timer?.cancel(); item.retry?.cancel()
        item.continuation.resume(with: result)
        runQueue()
    }
    private func failCommands(_ error: Error) {
        let commands = (pending.map { [$0] } ?? []) + queue
        pending = nil; queue.removeAll()
        for item in commands {
            item.timer?.cancel(); item.retry?.cancel(); item.continuation.resume(throwing: error)
        }
    }
    private func abortTransport(_ message: String) {
        log.add("BLE × \(message)")
        failCommands(ClientError.bluetooth(message))
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        isReady = false; status = message
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        status = powerDescription
        if central.state == .poweredOn {
            if connectContinuation != nil { locateTarget() }
            else if scanWhenPowered { startScanning() }
        } else {
            isReady = false; isScanning = false
            failCommands(ClientError.bluetooth(powerDescription))
            if connectContinuation != nil, central.state != .unknown && central.state != .resetting {
                failConnection(ClientError.bluetooth(powerDescription))
            }
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        known[peripheral.identifier] = peripheral
        let local = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let name = peripheral.name ?? ""
        let row = NearbyWater(id: peripheral.identifier, name: local.isEmpty ? name : local,
                              peripheralName: name, rssi: RSSI.intValue)
        if let index = nearby.firstIndex(where: { $0.id == row.id }) { nearby[index] = row }
        else { nearby.append(row) }
        nearby.sort { $0.rssi > $1.rssi }
        guard connectContinuation != nil, self.peripheral == nil, let target else { return }
        if [local, name].contains(where: { !$0.isEmpty && ProtocolCodec.matchesName($0, mac: target.mac, number: target.number) }) {
            log.add("BLE 名称匹配 \(row.name), RSSI=\(row.rssi)")
            beginConnection(peripheral)
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        discover(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        self.peripheral = nil
        log.add("BLE 直连失败，继续扫描：\(error?.localizedDescription ?? "未知原因")")
        startScanning()
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        self.peripheral = nil; isReady = false; connectedDeviceID = nil
        writeCharacteristic = nil; notifyCharacteristic = nil
        status = "蓝牙已断开"
        log.add("BLE DISCONNECT \(error?.localizedDescription ?? "连接结束")")
        failCommands(ClientError.bluetooth("蓝牙断连，保留订单等待恢复"))
        if connectContinuation != nil { startScanning() }
        else { onDisconnected?() }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, let target else { return }
        if let error { failConnection(error); return }
        guard let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: target.vendor.service) }) else {
            failConnection(ClientError.bluetooth("外设没有预期的水表 Service")); return
        }
        peripheral.discoverCharacteristics([CBUUID(string: target.vendor.write), CBUUID(string: target.vendor.notify)], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, let target else { return }
        if let error { failConnection(error); return }
        guard let write = service.characteristics?.first(where: { $0.uuid == CBUUID(string: target.vendor.write) }),
              let notify = service.characteristics?.first(where: { $0.uuid == CBUUID(string: target.vendor.notify) }),
              notify.properties.contains(.notify) || notify.properties.contains(.indicate) else {
            failConnection(ClientError.bluetooth("外设缺少预期读写/通知特征")); return
        }
        let preferred: CBCharacteristicWriteType = target.vendor == .hnh ? .withoutResponse : .withResponse
        if preferred == .withoutResponse && write.properties.contains(.writeWithoutResponse) { writeType = .withoutResponse }
        else if preferred == .withResponse && write.properties.contains(.write) { writeType = .withResponse }
        else if write.properties.contains(.writeWithoutResponse) { writeType = .withoutResponse }
        else if write.properties.contains(.write) { writeType = .withResponse }
        else { failConnection(ClientError.bluetooth("特征不支持写入")); return }
        writeCharacteristic = write; notifyCharacteristic = notify
        status = "订阅水表通知…"
        peripheral.setNotifyValue(true, for: notify)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, characteristic === notifyCharacteristic else { return }
        if let error { failConnection(error); return }
        guard characteristic.isNotifying else { failConnection(ClientError.bluetooth("通知订阅未生效")); return }
        let requestID = connectionID
        settlingDelay = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 900_000_000) } catch { return }
            guard let self, self.connectionID == requestID, self.peripheral?.state == .connected else { return }
            self.isReady = true; self.connectedDeviceID = self.target?.device.id
            self.status = "已连接并订阅通知"; self.stopScanning()
            self.connectTimeout?.cancel(); self.cachedTimeout?.cancel()
            let continuation = self.connectContinuation; self.connectContinuation = nil
            self.log.add("BLE READY service=\(self.target?.vendor.service ?? "")")
            continuation?.resume()
        }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, characteristic === notifyCharacteristic else { return }
        if let error { abortTransport(error.localizedDescription); return }
        guard let value = characteristic.value, !value.isEmpty else { return }
        var frame = ProtocolCodec.hex(value)
        log.add("BLE NOTIFY \(frame)")
        if target?.vendor == .hnh, let pending, pending.data.count > 1, pending.data[pending.data.startIndex + 1] == 1 {
            let recovered = ProtocolCodec.recoverHNHHead(frame)
            if recovered != frame { log.add("BLE 握手补头 \(recovered)"); frame = recovered }
        }
        // shortcut: Notify correlation IDs are unproven; extend dispatch after verified hardware captures.
        if let pending {
            do { try onCommandResponse?(ProtocolCodec.hex(pending.data), frame) }
            catch { abortTransport(error.localizedDescription); return }
            finishCommand(.success(frame))
        }
        else { onUnsolicitedFrame?(frame) }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier, characteristic === writeCharacteristic,
              let pending, pending.waitingForWriteAck else { return }
        pending.waitingForWriteAck = false
        if let error {
            log.add("BLE WRITE ACK × \(error.localizedDescription)")
            if pending.writeRetries < 3 {
                pending.writeRetries += 1; pending.timer?.cancel()
                pending.retry = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 600_000_000) } catch { return }
                    guard self?.pending?.id == pending.id else { return }
                    self?.transmit(writeRetry: true)
                }
            } else { abortTransport("带响应写入失败：\(error.localizedDescription)") }
        } else { log.add("BLE WRITE ACK 成功（仍等待业务 Notify）") }
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard self.peripheral?.identifier == peripheral.identifier, pending?.waitingForCapacity == true else { return }
        transmit()
    }
}
