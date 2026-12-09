import SwiftUI
import UIKit

@MainActor struct LoginView: View {
    @ObservedObject var api: NetworkClient
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var message = ""
    var body: some View {
        Form {
            Section("短信验证码登录") {
                TextField("手机号", text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                HStack {
                    TextField("验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
                    Button("获取验证码") { run { try await api.sendCode(phone: phone) } }
                }
                Button("登录") { run { try await api.signIn(phone: phone, code: code) } }
                    .disabled(phone.isEmpty || code.isEmpty)
            }.disabled(busy)
            Section("服务响应") {
                Text(api.lastStatus).font(.footnote.monospaced()).textSelection(.enabled)
                if !message.isEmpty { Text(message).foregroundStyle(.red).textSelection(.enabled) }
                if let error = api.startupError { Text(error).foregroundStyle(.red) }
                if busy { ProgressView() }
            }
        }.navigationTitle("热水")
    }
    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; message = ""
        Task {
            do { try await action() } catch { message = error.localizedDescription }
            busy = false
        }
    }
}

@MainActor struct SchoolView: View {
    @ObservedObject var api: NetworkClient
    @State private var path: [SchoolOption] = []
    @State private var options: [SchoolOption] = []
    @State private var busy = false
    @State private var message = ""
    @State private var search = ""
    var body: some View {
        List {
            Section("已选择") {
                Text(path.isEmpty ? "请选择学校与宿舍地址" : path.map(\.name).joined(separator: " / "))
                if !path.isEmpty {
                    Button("返回上一级") {
                        path.removeLast(); Task { await load() }
                    }
                    Button("绑定当前地址") {
                        busy = true
                        Task {
                            do { try await api.bindSchool(path: path) } catch { message = error.localizedDescription }
                            busy = false
                        }
                    }
                }
            }
            Section("下级地址") {
                ForEach(options.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { item in
                    Button(item.name) { path.append(item); search = ""; Task { await load() } }
                }
                if options.isEmpty { Text("没有下级选项，可绑定当前地址").foregroundStyle(.secondary) }
            }
            Section("服务响应") {
                Text(api.lastStatus).font(.footnote.monospaced()).textSelection(.enabled)
                if !message.isEmpty { Text(message).foregroundStyle(.red).textSelection(.enabled) }
                if busy { ProgressView() }
            }
        }
        .disabled(busy).searchable(text: $search, prompt: "搜索学校/地址")
        .navigationTitle("学校绑定").task { await load() }
    }
    private func load() async {
        busy = true; message = ""
        do { options = try await api.schoolOptions(parent: path.last?.id) }
        catch { message = error.localizedDescription; options = [] }
        busy = false
    }
}

@MainActor struct DeviceListView: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog
    @State private var showPanel = false
    @State private var school = false
    @State private var manualID = ""
    @State private var manualWayID = ""
    @State private var message = ""
    var body: some View {
        List {
            if let pending = water.pending {
                Section("未闭环交易") {
                    Text("\(pending.context.device.name) · \(pending.stage.rawValue)")
                    Button("进入当前订单 / 恢复结算") { showPanel = true }
                }
            }
            Section("常用设备") {
                ForEach(water.devices) { device in
                    Button {
                        water.select(device)
                        if water.selected?.id == device.id { showPanel = true }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(device.name.isEmpty ? device.id : device.name)
                            Text(device.number).font(.caption).foregroundStyle(.secondary)
                        }
                    }.disabled(water.busy)
                }
                Button("刷新常用设备") { Task { await water.loadDevices() } }.disabled(water.busy)
            }
            Section("手动选择服务端设备") {
                TextField("deviceInfId", text: $manualID).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("deviceWayId（billType）", text: $manualWayID).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("选择并打开面板") {
                    let device = WaterDevice(id: manualID.trimmingCharacters(in: .whitespacesAndNewlines),
                                             wayID: manualWayID.trimmingCharacters(in: .whitespacesAndNewlines), name: "手动水表")
                    water.select(device)
                    if water.selected?.id == device.id { showPanel = true }
                }.disabled(manualID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualWayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || water.busy)
            }
            Section { NearbyView(ble: ble, deviceID: water.selected?.id) }
            Section("状态") {
                Text(water.status)
                if let error = water.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                if !message.isEmpty { Text(message).foregroundStyle(.red) }
                Text(api.lastStatus).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .navigationTitle("水表")
        .navigationDestination(isPresented: $showPanel) { ControlPanel(api: api, ble: ble, water: water, log: log) }
        .sheet(isPresented: $school) { NavigationStack { SchoolView(api: api).toolbar { Button("完成") { school = false } } } }
        .toolbar {
            Menu {
                Button("学校绑定") { school = true }
                Button("退出登录", role: .destructive) {
                    Task {
                        do { ble.disconnect(); try await api.signOut() } catch { message = error.localizedDescription }
                    }
                }.disabled(water.busy || water.pending != nil)
            } label: { Image(systemName: "person.crop.circle") }
        }
    }
}

@MainActor struct NearbyView: View {
    @ObservedObject var ble: WaterBleManager
    var deviceID: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("附近水表").font(.headline)
                Spacer()
                Button(ble.isScanning ? "停止扫描" : "扫描") {
                    if ble.isScanning { ble.stopScanning() } else { ble.startScanning() }
                }
            }
            Text(ble.status).font(.caption).foregroundStyle(.secondary)
            if let deviceID { Text("绑定目标：\(deviceID)").font(.caption).textSelection(.enabled) }
            else { Text("先选择服务端设备，再点击附近水表绑定").font(.caption) }
            ForEach(ble.nearby) { row in
                Button {
                    if let deviceID { ble.bind(row.id, to: deviceID) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(row.name.isEmpty ? "未命名" : row.name)
                            Text(row.id.uuidString).font(.caption2.monospaced()).lineLimit(1)
                        }
                        Spacer()
                        Text("\(row.rssi) dBm").font(.caption)
                        if let deviceID, ble.binding(for: deviceID) == row.id { Image(systemName: "checkmark.circle.fill") }
                    }
                }.disabled(deviceID == nil)
                .accessibilityLabel("绑定水表 \(row.name)，信号 \(row.rssi)")
            }
        }
    }
}

@MainActor struct ControlPanel: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label(ble.status, systemImage: ble.isReady ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(ble.isReady ? Color.green : Color.secondary)
                Text(water.status).font(.title3)
                if water.busy { ProgressView("正在通信，请保留 App 在前台") }
                Button { Task { await water.start() } } label: {
                    Text("开始用水").font(.largeTitle.bold()).frame(maxWidth: .infinity).padding(.vertical, 20)
                }.buttonStyle(.borderedProminent).disabled(water.busy || water.pending != nil)
                Button { Task { await water.stop() } } label: {
                    Text("结束结算").font(.largeTitle.bold()).frame(maxWidth: .infinity).padding(.vertical, 20)
                }.buttonStyle(.borderedProminent).tint(.orange).disabled(water.busy)
                Button("异常补单 / 强制结算") { Task { await water.recover() } }
                    .buttonStyle(.bordered).disabled(water.busy)
                if let transaction = water.pending {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("交易：\(transaction.stage.rawValue)")
                        Text("订单：\(transaction.orderNumber.isEmpty ? "等待查询确认" : transaction.orderNumber)")
                        Text(transaction.cloudSettled ? "云端已结算，等待水表清理" : "交易记录已保留，结算尚未闭环")
                    }.font(.caption.monospaced()).textSelection(.enabled)
                }
                if let error = water.errorMessage { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                Text(api.lastStatus).font(.caption.monospaced()).textSelection(.enabled)
                Divider()
                NearbyView(ble: ble, deviceID: water.selected?.id)
                Divider()
                BillCard(bill: water.bill) { Task { await water.refreshLastBill() } }
                Divider()
                LogDrawer(log: log)
            }.padding()
        }
        .navigationTitle(water.selected?.name ?? "控水")
        .navigationBarTitleDisplayMode(.inline)
        .task { await water.refreshLastBill() }
    }
}

@MainActor struct BillCard: View {
    let bill: JSON?
    let refresh: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("最近账单").font(.headline); Spacer(); Button("刷新", action: refresh) }
            if let bill {
                Text(bill.text("expAmountStr")).font(.title2.bold())
                Text(bill.text("billInfoDate")).font(.caption)
                ForEach(Array(bill.objects("listData").enumerated()), id: \.offset) { _, row in
                    HStack { Text(row.text("name")); Spacer(); Text(row.text("text")) }
                }
                Text(bill.text("prompt")).font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("原始账单与关联信息") {
                    Text(bill.pretty).font(.caption.monospaced()).textSelection(.enabled)
                }
            } else { Text("暂无账单；收到 queryId 后自动刷新").foregroundStyle(.secondary) }
        }.textSelection(.enabled)
    }
}

@MainActor struct LogDrawer: View {
    @ObservedObject var log: DiagnosticLog
    @State private var expanded = false
    @State private var copied = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Button(copied ? "已复制" : "一键复制全部日志") {
                UIPasteboard.general.string = log.exportText; copied = true
            }.buttonStyle(.bordered)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(log.entries) { entry in
                        Text("\(entry.date.formatted(date: .omitted, time: .standard)) \(entry.text)")
                            .font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
            }.frame(height: 300)
        } label: { Text("实时收发日志（\(log.entries.count)）").font(.headline) }
        .onChange(of: log.entries.count) { _ in copied = false }
    }
}
