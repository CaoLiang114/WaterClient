import SwiftUI
import UIKit

// MARK: - Design System & Helpers

private enum PureTheme {
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let systemBlue = Color(uiColor: .systemBlue)
    static let warmRed = Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0)
    static let warmOrange = Color(red: 249.0 / 255.0, green: 115.0 / 255.0, blue: 22.0 / 255.0)
    static let coolCyan = Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0)
    static let lastDeviceKey = "pureue.lastSelectedDeviceID"
    static let hiddenDevicesKey = "pureue.hiddenDeviceIDs"
    static let customDevicesKey = "pureue.customDevices"
}

@MainActor
final class MeterLibraryStore: ObservableObject {
    @Published var selectedDeviceID: String?
    @Published private(set) var hiddenDeviceIDs: Set<String>
    @Published private(set) var customDevices: [WaterDevice]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.selectedDeviceID = defaults.string(forKey: PureTheme.lastDeviceKey)
        self.hiddenDeviceIDs = Set(defaults.stringArray(forKey: PureTheme.hiddenDevicesKey) ?? [])
        if let data = defaults.data(forKey: PureTheme.customDevicesKey),
           let decoded = try? JSONDecoder().decode([WaterDevice].self, from: data) {
            self.customDevices = decoded
        } else {
            self.customDevices = []
        }
    }

    func visibleDevices(from serverDevices: [WaterDevice]) -> [WaterDevice] {
        let filtered = (serverDevices + customDevices).filter { !hiddenDeviceIDs.contains($0.id) }
        return deduplicated(filtered)
    }

    func allPickableDevices(from serverDevices: [WaterDevice]) -> [WaterDevice] {
        deduplicated(serverDevices + customDevices)
    }

    func activeDevice(from serverDevices: [WaterDevice], pending: PendingTransaction?) -> WaterDevice? {
        if let pending { return pending.context.device }
        let list = visibleDevices(from: serverDevices)
        if let selectedDeviceID, let matched = list.first(where: { $0.id == selectedDeviceID }) {
            return matched
        }
        return list.first
    }

    func addOrSelect(_ device: WaterDevice, serverDevices: [WaterDevice]) {
        hiddenDeviceIDs.remove(device.id)
        if !serverDevices.contains(where: { $0.id == device.id }) {
            customDevices = deduplicated([device] + customDevices.filter { $0.id != device.id })
        }
        selectedDeviceID = device.id
        persist()
    }

    @discardableResult
    func delete(_ device: WaterDevice, serverDevices: [WaterDevice]) -> WaterDevice? {
        hiddenDeviceIDs.insert(device.id)
        customDevices.removeAll { $0.id == device.id || (!device.number.isEmpty && $0.number == device.number) }
        let remaining = visibleDevices(from: serverDevices)
        if selectedDeviceID == device.id || !remaining.contains(where: { $0.id == selectedDeviceID }) {
            selectedDeviceID = remaining.first?.id
        }
        persist()
        return remaining.first(where: { $0.id == selectedDeviceID }) ?? remaining.first
    }

    private func deduplicated(_ list: [WaterDevice]) -> [WaterDevice] {
        var seenIDs = Set<String>()
        var seenNumbers = Set<String>()
        var result: [WaterDevice] = []
        for item in list {
            let idKey = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let numKey = item.number.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !idKey.isEmpty, seenIDs.insert(idKey).inserted else { continue }
            if !numKey.isEmpty && !seenNumbers.insert(numKey).inserted { continue }
            result.append(item)
        }
        return result
    }

    private func persist() {
        defaults.set(selectedDeviceID, forKey: PureTheme.lastDeviceKey)
        defaults.set(Array(hiddenDeviceIDs), forKey: PureTheme.hiddenDevicesKey)
        if let encoded = try? JSONEncoder().encode(customDevices) {
            defaults.set(encoded, forKey: PureTheme.customDevicesKey)
        }
    }
}

private enum Haptics {
    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
}

private func parseMeterName(_ raw: String) -> (area: String?, room: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return (nil, "选择水表") }

    for separator in [" ", "/", "·"] {
        let parts = trimmed.components(separatedBy: separator).filter { !$0.isEmpty }
        if parts.count >= 2 {
            return (parts[0], parts.dropFirst().joined(separator: " "))
        }
    }

    if let range = trimmed.range(of: "区") {
        let prefix = String(trimmed[..<range.upperBound])
        let suffix = String(trimmed[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "-_ "))
        if !prefix.isEmpty, !suffix.isEmpty {
            return (prefix, suffix)
        }
    }

    let dashes = trimmed.components(separatedBy: "-").filter { !$0.isEmpty }
    if dashes.count >= 3 {
        return (dashes[0], dashes.dropFirst().joined(separator: "-"))
    }

    return (nil, trimmed)
}

private func friendlyErrorMessage(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }

    if text.contains("code=107") || text.contains("登录过期") || text.contains("重新登录") {
        return "登录状态已过期，请重新验证"
    }
    if text.contains("连接超时") {
        return "未找到水表或连接超时，请靠近后重试"
    }
    if text.contains("请打开系统蓝牙") {
        return "请先在系统设置中打开蓝牙"
    }
    if text.contains("允许蓝牙访问") {
        return "请在系统设置中允许 PureUE 使用蓝牙"
    }
    if text.contains("余额不足") {
        return "账户余额不足，请充值后再开水"
    }
    if text.contains("code=2001") || text.contains("占用") {
        return "当前水表正被占用，请稍后再试"
    }
    if text.contains("请输入 11 位手机号") {
        return "请输入 11 位手机号"
    }
    if text.contains("请输入手机号和验证码") {
        return "请输入手机号和验证码"
    }
    if text.contains("蓝牙断连") {
        return "蓝牙连接已断开，订单已本地保护"
    }

    if let msgRange = text.range(of: "msg=") {
        let after = String(text[msgRange.upperBound...])
            .components(separatedBy: "\n").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !after.isEmpty { return after }
    }
    return text
}

private func extractBalanceText(from bill: JSON?) -> String? {
    guard let bill else { return nil }
    for row in bill.objects("listData") {
        let name = row.text("name")
        let value = row.text("text").trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, (name.contains("余额") || name.contains("钱包")) {
            return value.hasPrefix("¥") || value.hasPrefix("￥") ? value : "¥\(value)"
        }
    }
    return nil
}

private extension PendingTransaction.Stage {
    var displayTitle: String {
        switch self {
        case .orderingIntent: return "准备下单"
        case .ordered: return "已下单待开阀"
        case .opening: return "正在开阀"
        case .inUse: return "正在出水"
        case .closing: return "正在关阀"
        case .settling: return "正在结算"
        case .cleanupPending: return "待清理状态"
        case .settled: return "已结算"
        }
    }
}

private struct FloatingToast: View {
    let message: String
    var isWarning: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isWarning ? "exclamationmark.circle.fill" : "info.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isWarning ? Color.orange : PureTheme.systemBlue)
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background {
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .shadow(color: Color.black.opacity(0.10), radius: 12, y: 4)
        }
        .padding(.horizontal, 20)
    }
}

private struct SignalBarsView: View {
    let rssi: Int?

    private var activeBars: Int {
        guard let rssi else { return 0 }
        if rssi >= -60 { return 4 }
        if rssi >= -72 { return 3 }
        if rssi >= -84 { return 2 }
        return 1
    }

    private var barColor: Color {
        switch activeBars {
        case 3, 4: return .green
        case 2: return .orange
        case 1: return PureTheme.warmRed
        default: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(index < activeBars ? barColor : Color.primary.opacity(0.14))
                    .frame(width: 3, height: CGFloat(5 + index * 3))
            }
        }
    }
}

// MARK: - 1. Minimalist Remote Control Home (On-Demand Single-Screen Entry)

@MainActor struct RemoteHomeView: View {
    private enum RemoteState {
        case noDevice
        case ready
        case searching
        case connecting
        case active
        case settling
    }

    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog

    @StateObject private var library = MeterLibraryStore()
    @State private var showDeviceSheet = false
    @State private var showProfileSheet = false
    @State private var flowStartedAt: Date?
    @State private var breathing = false
    @State private var inlineHint: String?
    @State private var inlineHintIsError = false
    @State private var toastMessage: String?
    @State private var toastIsWarning = true
    @State private var toastTask: Task<Void, Never>?

    private var currentDevice: WaterDevice? {
        library.activeDevice(from: water.devices, pending: water.pending)
    }

    private var parsedName: (area: String?, room: String) {
        guard let device = currentDevice else { return (nil, "选择水表") }
        let display = device.name.isEmpty ? device.id : device.name
        return parseMeterName(display)
    }

    private var isCurrentConnected: Bool {
        guard let device = currentDevice else { return false }
        return ble.isReady && ble.connectedDeviceID == device.id
    }

    private var remoteState: RemoteState {
        guard currentDevice != nil else { return .noDevice }
        if let pending = water.pending {
            switch pending.stage {
            case .inUse:
                return .active
            case .closing, .settling, .cleanupPending:
                return .settling
            case .orderingIntent, .ordered, .opening:
                return .connecting
            case .settled:
                break
            }
        }
        if water.busy {
            return ble.isScanning ? .searching : .connecting
        }
        return .ready
    }

    private var statusIndicator: (color: Color, text: String) {
        switch remoteState {
        case .noDevice:
            return (.secondary, "暂未绑定水表")
        case .ready:
            return isCurrentConnected ? (.green, "已连接") : (PureTheme.systemBlue, "已就绪")
        case .searching:
            return (PureTheme.systemBlue, "正在寻找水表")
        case .connecting:
            return (PureTheme.systemBlue, "正在连接并开水")
        case .active:
            return (PureTheme.warmRed, "正在出水")
        case .settling:
            return (.orange, "正在结算退费")
        }
    }

    private var needsRecoveryPill: Bool {
        guard let pending = water.pending else { return false }
        if pending.stage == .inUse {
            return !isCurrentConnected && !water.busy
        }
        return pending.stage != .settled && !water.busy
    }

    /// Reserved balance slot: displays parsed bill balance when available, otherwise placeholder `¥--.--`
    private var walletBalanceDisplay: String {
        extractBalanceText(from: water.bill) ?? "¥--.--"
    }

    var body: some View {
        ZStack(alignment: .top) {
            PureTheme.groupedBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                // Minimal Top Bar: Left Room Switcher Capsule | Right Profile Icon
                topNavigationBar
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                Spacer(minLength: 16)

                // Pending Unclosed Order Pill (only when recovery is needed)
                if needsRecoveryPill {
                    Button {
                        Haptics.impact(.medium)
                        inlineHint = nil
                        Task { await water.recover() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                            Text("发现未结订单 · 点击恢复")
                                .font(.subheadline.weight(.medium))
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background {
                            Capsule(style: .continuous)
                                .fill(Color.orange.opacity(0.12))
                        }
                    }
                    .padding(.bottom, 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                // Central Hero Control Area
                centerControlSection

                Spacer(minLength: 20)

                // Minimalist Balance Bar at Bottom
                balanceFooterBar
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }

            // Floating Auto-Dismissing Toast
            if let toastMessage {
                FloatingToast(message: toastMessage, isWarning: toastIsWarning)
                    .padding(.top, 64)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showDeviceSheet) {
            DeviceSwitcherSheet(
                ble: ble,
                water: water,
                library: library,
                onSelectDevice: { device in
                    library.addOrSelect(device, serverDevices: water.devices)
                    water.select(device)
                    inlineHint = nil
                },
                onDeleteDevice: { device in
                    let next = library.delete(device, serverDevices: water.devices)
                    if let next {
                        water.select(next)
                    }
                    inlineHint = nil
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showProfileSheet) {
            ProfileSheetView(api: api, ble: ble, water: water, log: log)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            selectDefaultDeviceIfNeeded()
            syncTimerState()
        }
        .onDisappear {
            toastTask?.cancel()
        }
        .task {
            await water.refreshLastBill()
        }
        .onChange(of: water.devices) { _ in
            selectDefaultDeviceIfNeeded()
        }
        .onChange(of: water.pending?.stage) { _ in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                syncTimerState()
            }
        }
        .onChange(of: water.pending?.id) { _ in
            withAnimation(.spring(response: 0.45, dampingFraction: 0.84)) {
                syncTimerState()
            }
        }
        .onChange(of: water.errorMessage) { newError in
            guard let newError, !newError.isEmpty else { return }
            let friendly = friendlyErrorMessage(newError)
            withAnimation(.easeInOut(duration: 0.2)) {
                inlineHint = friendly
                inlineHintIsError = true
            }
        }
    }

    // MARK: Top Bar

    private var topNavigationBar: some View {
        HStack(alignment: .center) {
            Button {
                Haptics.impact(.light)
                showDeviceSheet = true
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        if let area = parsedName.area {
                            Text(area)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 5) {
                            Text(parsedName.room)
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background {
                    Capsule(style: .continuous)
                        .fill(PureTheme.cardBackground)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                Haptics.impact(.light)
                showProfileSheet = true
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background {
                        Circle()
                            .fill(PureTheme.cardBackground)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("个人中心")
        }
    }

    // MARK: Center Hero Control

    @ViewBuilder
    private var centerControlSection: some View {
        if remoteState == .noDevice {
            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(PureTheme.systemBlue.opacity(0.10))
                        .frame(width: 112, height: 112)
                    Image(systemName: "drop.fill")
                        .font(.system(size: 44, weight: .medium))
                        .foregroundStyle(PureTheme.systemBlue)
                }

                VStack(spacing: 6) {
                    Text("尚未绑定宿舍水表")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("选择您的宿舍水表后即可一键控水")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 36)

                Button {
                    Haptics.impact(.medium)
                    showDeviceSheet = true
                } label: {
                    Text("添加水表")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 26)
                        .padding(.vertical, 13)
                        .background {
                            Capsule(style: .continuous)
                                .fill(PureTheme.systemBlue)
                        }
                        .foregroundStyle(.white)
                }
            }
        } else {
            VStack(spacing: 22) {
                // Single Minimal Status Dot
                HStack(spacing: 7) {
                    Circle()
                        .fill(statusIndicator.color)
                        .frame(width: 8, height: 8)
                    Text(statusIndicator.text)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .animation(.easeInOut(duration: 0.25), value: statusIndicator.text)

                // Large Circular Hero Button
                ZStack {
                    if remoteState == .searching || remoteState == .connecting || remoteState == .active || remoteState == .settling {
                        Circle()
                            .fill(haloColor.opacity(breathing ? 0.08 : 0.22))
                            .frame(width: 248, height: 248)
                            .scaleEffect(breathing ? 1.09 : 0.94)
                    }

                    Button {
                        handleHeroButtonTap()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(heroButtonGradient)
                                .frame(width: 212, height: 212)
                                .shadow(color: heroShadowColor, radius: 22, y: 10)

                            heroButtonContent
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(water.busy && remoteState != .active)
                }
                .frame(width: 256, height: 256)
                .onAppear { startBreathingIfNeeded() }
                .onChange(of: remoteState) { _ in startBreathingIfNeeded() }

                // Lightweight Inline Hint below Button
                inlineHintArea
                    .frame(minHeight: 24)
            }
        }
    }

    private var haloColor: Color {
        switch remoteState {
        case .active: return PureTheme.warmRed
        case .settling: return .orange
        default: return PureTheme.systemBlue
        }
    }

    private var heroButtonGradient: LinearGradient {
        switch remoteState {
        case .active:
            return LinearGradient(
                colors: [PureTheme.warmOrange, PureTheme.warmRed],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .ready:
            return LinearGradient(
                colors: [PureTheme.systemBlue.opacity(0.92), PureTheme.systemBlue],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .searching, .connecting:
            return LinearGradient(
                colors: [PureTheme.systemBlue.opacity(0.75), PureTheme.systemBlue.opacity(0.92)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .settling:
            return LinearGradient(
                colors: [Color.orange.opacity(0.88), Color.orange],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .noDevice:
            return LinearGradient(
                colors: [PureTheme.cardBackground, PureTheme.cardBackground],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private var heroShadowColor: Color {
        switch remoteState {
        case .active: return PureTheme.warmRed.opacity(0.32)
        case .ready: return PureTheme.systemBlue.opacity(0.28)
        case .searching, .connecting: return PureTheme.systemBlue.opacity(0.20)
        case .settling: return Color.orange.opacity(0.24)
        case .noDevice: return Color.black.opacity(0.06)
        }
    }

    @ViewBuilder
    private var heroButtonContent: some View {
        switch remoteState {
        case .active:
            VStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    Text(elapsedText(at: context.date))
                        .font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Text(water.busy ? "正在停止…" : "停止用水")
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.92))
            }
        case .ready:
            VStack(spacing: 12) {
                Image(systemName: "drop.fill")
                    .font(.system(size: 38, weight: .medium))
                    .foregroundStyle(.white)
                Text("开始用水")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
        case .searching:
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("正在寻找水表…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.95))
            }
        case .connecting:
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("正在连接并开水…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.95))
            }
        case .settling:
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("正在结算…")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.95))
            }
        case .noDevice:
            EmptyView()
        }
    }

    @ViewBuilder
    private var inlineHintArea: some View {
        if remoteState == .active {
            Text("轻点上方按钮即可关阀并自动退费")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if remoteState == .searching || remoteState == .connecting || remoteState == .settling {
            Text("请保持 App 在前台")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let hint = inlineHint, !hint.isEmpty {
            HStack(spacing: 5) {
                if inlineHintIsError {
                    Image(systemName: "exclamationmark.circle")
                        .font(.footnote)
                }
                Text(hint)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(inlineHintIsError ? Color.orange : Color.secondary)
            .padding(.horizontal, 28)
            .transition(.opacity)
        } else {
            Text("靠近水表后轻点即可一键开水")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Bottom Minimalist Balance Bar

    private var balanceFooterBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("账户余额")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(walletBalanceDisplay)
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }

            Spacer()

            Button {
                Haptics.impact(.light)
                showToast("请前往官方客户端进行充值", isWarning: false)
            } label: {
                Text("充值")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PureTheme.systemBlue)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background {
                        Capsule(style: .continuous)
                            .fill(PureTheme.systemBlue.opacity(0.10))
                    }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(PureTheme.cardBackground)
        }
    }

    // MARK: Actions & Lifecycle

    private func handleHeroButtonTap() {
        switch remoteState {
        case .active:
            Haptics.impact(.heavy)
            inlineHint = nil
            Task { await water.stop() }
        case .ready:
            Haptics.impact(.medium)
            inlineHint = nil
            inlineHintIsError = false
            if let device = currentDevice {
                water.select(device)
                UserDefaults.standard.set(device.id, forKey: PureTheme.lastDeviceKey)
            }
            Task { await water.start() }
        case .settling:
            Haptics.impact(.medium)
            inlineHint = nil
            Task { await water.recover() }
        case .searching, .connecting, .noDevice:
            break
        }
    }

    private func selectDefaultDeviceIfNeeded() {
        if let active = currentDevice, water.selected?.id != active.id {
            water.select(active)
            library.selectedDeviceID = active.id
        }
    }

    private func startBreathingIfNeeded() {
        let shouldAnimate = remoteState == .searching || remoteState == .connecting || remoteState == .active || remoteState == .settling
        if shouldAnimate {
            breathing = false
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
                breathing = true
            }
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                breathing = false
            }
        }
    }

    private func syncTimerState() {
        if let pending = water.pending, pending.stage == .inUse {
            if flowStartedAt == nil {
                flowStartedAt = pending.updatedAt
            }
            inlineHint = nil
        } else if water.pending == nil || water.pending?.stage == .settled {
            flowStartedAt = nil
        }
    }

    private func elapsedText(at now: Date) -> String {
        guard let start = flowStartedAt else { return "00:00" }
        let total = max(0, Int(now.timeIntervalSince(start)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func showToast(_ text: String, isWarning: Bool = true) {
        guard !text.isEmpty else { return }
        toastTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastIsWarning = isWarning
            toastMessage = text
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }
}

private struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - 2. Device Switcher & Unified Meter Picker Sheet

@MainActor struct DeviceSwitcherSheet: View {
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var library: MeterLibraryStore
    let onSelectDevice: (WaterDevice) -> Void
    let onDeleteDevice: (WaterDevice) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showMeterPicker = false

    private var displayedDevices: [WaterDevice] {
        library.visibleDevices(from: water.devices)
    }

    private var selectedDevice: WaterDevice? {
        library.activeDevice(from: water.devices, pending: water.pending)
    }

    private func canDelete(_ device: WaterDevice) -> Bool {
        !water.busy && water.pending?.context.device.id != device.id
    }

    var body: some View {
        NavigationStack {
            List {
                // Common Devices Section (deduplicated + swipe/context delete)
                Section("常用设备") {
                    if displayedDevices.isEmpty {
                        Text("暂无常用设备，请点击下方“添加水表”选择")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(displayedDevices) { device in
                            let isSelected = selectedDevice?.id == device.id
                            let parts = parseMeterName(device.name.isEmpty ? device.id : device.name)

                            Button {
                                Haptics.impact(.light)
                                onSelectDevice(device)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(parts.room)
                                                .font(.body.weight(isSelected ? .semibold : .regular))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            if let area = parts.area {
                                                Text(area)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        if !device.number.isEmpty {
                                            Text(device.number)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(PureTheme.systemBlue)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .disabled(water.busy)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                if canDelete(device) {
                                    Button(role: .destructive) {
                                        Haptics.impact(.medium)
                                        withAnimation {
                                            onDeleteDevice(device)
                                        }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                            .contextMenu {
                                if !device.number.isEmpty {
                                    Button {
                                        UIPasteboard.general.string = device.number
                                    } label: {
                                        Label("复制水表编号", systemImage: "doc.on.doc")
                                    }
                                }
                                Button {
                                    UIPasteboard.general.string = device.id
                                } label: {
                                    Label("复制设备 ID", systemImage: "number")
                                }
                                if canDelete(device) {
                                    Divider()
                                    Button(role: .destructive) {
                                        Haptics.impact(.medium)
                                        withAnimation {
                                            onDeleteDevice(device)
                                        }
                                    } label: {
                                        Label("删除水表", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }

                // Single Unified Entry for Adding / Picking a Meter
                Section {
                    Button {
                        Haptics.impact(.light)
                        showMeterPicker = true
                    } label: {
                        Label("添加水表", systemImage: "plus.circle.fill")
                            .font(.body.weight(.medium))
                            .foregroundStyle(PureTheme.systemBlue)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("切换水表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        Haptics.impact(.light)
                        Task { await water.loadDevices() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(water.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showMeterPicker) {
                MeterPickerView(
                    ble: ble,
                    water: water,
                    library: library,
                    currentDevice: selectedDevice,
                    onPickDevice: { device in
                        onSelectDevice(device)
                        dismiss()
                    },
                    onBindNearby: { row in
                        if let matched = matchServerDevice(for: row) {
                            ble.bind(row.id, to: matched.id)
                            onSelectDevice(matched)
                        } else if let target = selectedDevice {
                            ble.bind(row.id, to: target.id)
                            onSelectDevice(target)
                        }
                        dismiss()
                    }
                )
            }
        }
    }

    private func matchServerDevice(for row: NearbyWater) -> WaterDevice? {
        guard !row.name.isEmpty else { return nil }
        return library.allPickableDevices(from: water.devices).first { device in
            (!device.number.isEmpty && (row.name.localizedCaseInsensitiveContains(device.number) || device.number.localizedCaseInsensitiveContains(row.name))) ||
            (!device.name.isEmpty && row.name.localizedCaseInsensitiveContains(device.name))
        }
    }
}

@MainActor struct MeterPickerView: View {
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var library: MeterLibraryStore
    let currentDevice: WaterDevice?
    let onPickDevice: (WaterDevice) -> Void
    let onBindNearby: (NearbyWater) -> Void

    @State private var search = ""
    @State private var showManualInput = false
    @State private var manualID = ""
    @State private var manualWayID = ""

    private var filteredDevices: [WaterDevice] {
        let all = library.allPickableDevices(from: water.devices)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.number.localizedCaseInsensitiveContains(query) ||
            $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    private var filteredNearby: [NearbyWater] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ble.nearby }
        return ble.nearby.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.peripheralName.localizedCaseInsensitiveContains(query) ||
            $0.id.uuidString.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            // Room / Building Device List (Direct Tap to Bind & Switch)
            if !filteredDevices.isEmpty {
                Section("可选宿舍水表") {
                    ForEach(filteredDevices) { device in
                        let parts = parseMeterName(device.name.isEmpty ? device.id : device.name)
                        let isCurrent = currentDevice?.id == device.id
                        Button {
                            Haptics.impact(.medium)
                            onPickDevice(device)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(parts.room)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let area = parts.area {
                                            Text(area)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    if !device.number.isEmpty {
                                        Text(device.number)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(PureTheme.systemBlue)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .disabled(water.busy)
                    }
                }
            }

            // Nearby Bluetooth Meters (Direct Tap to Bind & Return Home)
            Section {
                if filteredNearby.isEmpty {
                    HStack(spacing: 10) {
                        if ble.isScanning { ProgressView().controlSize(.small) }
                        Text(ble.isScanning ? "正在搜索附近蓝牙水表…" : "附近暂未发现可绑定的蓝牙水表")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    ForEach(filteredNearby) { row in
                        let isBound = currentDevice.map { ble.binding(for: $0.id) == row.id } ?? false
                        Button {
                            Haptics.impact(.medium)
                            onBindNearby(row)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.name.isEmpty ? "未命名水表" : row.name)
                                        .font(.body.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(row.id.uuidString)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                SignalBarsView(rssi: row.rssi)
                                Text("\(row.rssi) dBm")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 48, alignment: .trailing)

                                if isBound {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(PureTheme.systemBlue)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .disabled(currentDevice == nil && water.devices.isEmpty)
                    }
                }
            } header: {
                HStack {
                    Text("附近蓝牙水表")
                    Spacer()
                    Button(ble.isScanning ? "停止" : "重新扫描") {
                        Haptics.impact(.light)
                        if ble.isScanning { ble.stopScanning() } else { ble.startScanning() }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PureTheme.systemBlue)
                }
            }

            // Discreet Fallback for Manual Server ID Input
            Section {
                DisclosureGroup("通过设备 ID 添加", isExpanded: $showManualInput) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("deviceInfId", text: $manualID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())
                        Divider()
                        TextField("deviceWayId（billType）", text: $manualWayID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())

                        Button {
                            Haptics.impact(.medium)
                            let device = WaterDevice(
                                id: manualID.trimmingCharacters(in: .whitespacesAndNewlines),
                                wayID: manualWayID.trimmingCharacters(in: .whitespacesAndNewlines),
                                name: "宿舍水表"
                            )
                            onPickDevice(device)
                        } label: {
                            Text("确认添加并切换")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(PureTheme.systemBlue)
                                }
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(
                            manualID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            manualWayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            water.busy
                        )
                        .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "搜索楼栋、房号或水表编号")
        .navigationTitle("选择水表")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !ble.isScanning { ble.startScanning() }
        }
        .onDisappear {
            if ble.isScanning { ble.stopScanning() }
        }
    }
}

// MARK: - 3. Profile, Bills & Developer Debug Sheet

@MainActor struct ProfileSheetView: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog

    @Environment(\.dismiss) private var dismiss
    @State private var showSchool = false
    @State private var showDebugLogs = false
    @State private var signOutError: String?

    var body: some View {
        NavigationStack {
            List {
                // Account Info Section
                Section("账号信息") {
                    if let account = api.account {
                        HStack {
                            Text("用户 ID")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(account.userID)
                                .font(.body.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }

                    Button {
                        showSchool = true
                    } label: {
                        HStack {
                            Label("学校与宿舍绑定", systemImage: "building.2")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // Latest Bill & Transaction Section
                Section {
                    if let bill = water.bill {
                        let amount = bill.text("expAmountStr")
                        let dateText = bill.text("billInfoDate")
                        let rows = bill.objects("listData")

                        HStack(alignment: .firstTextBaseline) {
                            Text("实付金额")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(amount.isEmpty ? "--" : amount)
                                .font(.title3.bold().monospacedDigit())
                        }

                        if !dateText.isEmpty {
                            HStack {
                                Text("账单时间")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(dateText)
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack {
                                Text(row.text("name"))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(row.text("text"))
                                    .font(.subheadline.monospacedDigit())
                            }
                        }

                        let prompt = bill.text("prompt")
                        if !prompt.isEmpty {
                            Text(prompt)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("暂无最近账单，用水结算后自动同步")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        Haptics.impact(.light)
                        Task { await water.refreshLastBill() }
                    } label: {
                        Label("刷新最近账单", systemImage: "arrow.clockwise")
                            .foregroundStyle(PureTheme.systemBlue)
                    }

                    Button {
                        Haptics.impact(.medium)
                        Task { await water.recover() }
                    } label: {
                        Label("异常补单 / 强制结算", systemImage: "wrench.and.screwdriver")
                            .foregroundStyle(.orange)
                    }
                    .disabled(water.busy)
                } header: {
                    Text("账单与交易")
                }

                // Developer Diagnostics Section
                Section("开发者选项") {
                    Button {
                        showDebugLogs = true
                    } label: {
                        HStack {
                            Label("开发者调试日志", systemImage: "terminal")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(log.entries.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                // Sign Out Section
                Section {
                    if let signOutError {
                        Text(signOutError)
                            .font(.footnote)
                            .foregroundStyle(PureTheme.warmRed)
                    }
                    Button(role: .destructive) {
                        Task {
                            do {
                                ble.disconnect()
                                try await api.signOut()
                                dismiss()
                            } catch {
                                signOutError = friendlyErrorMessage(error.localizedDescription)
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text("退出登录")
                                .font(.body.weight(.medium))
                            Spacer()
                        }
                    }
                    .disabled(water.busy || water.pending != nil)
                } footer: {
                    if water.pending != nil {
                        Text("存在未闭环订单时暂不可退出登录，请先完成结算恢复。")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("个人中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showSchool) {
                SchoolView(api: api)
            }
            .navigationDestination(isPresented: $showDebugLogs) {
                DebugLogView(api: api, water: water, log: log)
            }
            .task {
                await water.refreshLastBill()
            }
        }
    }
}

@MainActor struct DebugLogView: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog
    @State private var copied = false

    var body: some View {
        List {
            Section("最近接口状态") {
                Text(api.lastStatus)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                if let error = water.errorMessage {
                    Text(error)
                        .font(.caption.monospaced())
                        .foregroundStyle(PureTheme.warmRed)
                        .textSelection(.enabled)
                }
            }

            if let bill = water.bill {
                Section("原始账单 JSON") {
                    Text(bill.pretty)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                }
            }

            Section {
                if log.entries.isEmpty {
                    Text("暂无通信日志")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(log.entries.reversed()) { entry in
                        Text("\(entry.date.formatted(date: .omitted, time: .standard))  \(entry.text)")
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                HStack {
                    Text("实时收发日志（\(log.entries.count)）")
                    Spacer()
                    Button(copied ? "已复制" : "一键复制") {
                        Haptics.impact(.light)
                        UIPasteboard.general.string = log.exportText
                        copied = true
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(copied ? Color.green : PureTheme.systemBlue)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("调试日志")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: log.entries.count) { _ in
            copied = false
        }
    }
}

// MARK: - 4. Flattened Minimalist Login & School Binding

@MainActor struct LoginView: View {
    private enum Field: Hashable { case phone, code }

    @ObservedObject var api: NetworkClient
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var countdown = 0
    @State private var countdownTask: Task<Void, Never>?
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private var trimmedPhone: String { phone.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSubmit: Bool { !busy && !trimmedPhone.isEmpty && !trimmedCode.isEmpty }
    private var canSendCode: Bool { !busy && countdown == 0 && !trimmedPhone.isEmpty }

    var body: some View {
        ZStack(alignment: .top) {
            PureTheme.groupedBackground.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 32) {
                    VStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [PureTheme.coolCyan, PureTheme.systemBlue],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 76, height: 76)
                                .shadow(color: PureTheme.systemBlue.opacity(0.24), radius: 14, y: 6)

                            Image(systemName: "drop.fill")
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(.white)
                        }

                        Text("PureUE")
                            .font(.largeTitle.bold())
                            .foregroundStyle(.primary)
                    }
                    .padding(.top, 56)

                    VStack(spacing: 14) {
                        VStack(spacing: 0) {
                            HStack(spacing: 12) {
                                Image(systemName: "phone")
                                    .foregroundStyle(focusedField == .phone ? PureTheme.systemBlue : Color.secondary)
                                    .frame(width: 20)
                                TextField("手机号", text: $phone)
                                    .keyboardType(.phonePad)
                                    .textContentType(.telephoneNumber)
                                    .focused($focusedField, equals: .phone)
                                    .font(.body.monospacedDigit())
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)

                            Divider().padding(.leading, 48)

                            HStack(spacing: 12) {
                                Image(systemName: "number")
                                    .foregroundStyle(focusedField == .code ? PureTheme.systemBlue : Color.secondary)
                                    .frame(width: 20)
                                TextField("短信验证码", text: $code)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .focused($focusedField, equals: .code)
                                    .font(.body.monospacedDigit())

                                Button {
                                    focusedField = .code
                                    Haptics.impact(.light)
                                    run {
                                        try await api.sendCode(phone: trimmedPhone)
                                        startCountdown()
                                    }
                                } label: {
                                    Text(countdown > 0 ? "\(countdown)s" : "获取验证码")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(canSendCode ? PureTheme.systemBlue : Color.secondary)
                                }
                                .disabled(!canSendCode)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 16)
                        }
                        .background {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(PureTheme.cardBackground)
                        }
                        .disabled(busy)

                        Button {
                            focusedField = nil
                            Haptics.impact(.medium)
                            run { try await api.signIn(phone: trimmedPhone, code: trimmedCode) }
                        } label: {
                            HStack(spacing: 8) {
                                if busy { ProgressView().tint(.white) }
                                Text(busy ? "正在登录…" : "登录 PureUE")
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(canSubmit ? PureTheme.systemBlue : PureTheme.systemBlue.opacity(0.45))
                            }
                            .foregroundStyle(.white)
                        }
                        .disabled(!canSubmit)
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 32)
            }

            if let toastMessage {
                FloatingToast(message: toastMessage)
                    .padding(.top, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            checkInitialStatusNotice()
        }
        .onChange(of: api.startupError) { newError in
            if let newError, !newError.isEmpty {
                showToast(friendlyErrorMessage(newError))
            }
        }
        .onDisappear {
            countdownTask?.cancel()
            toastTask?.cancel()
        }
    }

    private func checkInitialStatusNotice() {
        if let err = api.startupError, !err.isEmpty {
            showToast(friendlyErrorMessage(err))
        } else if api.lastStatus.contains("code=107") {
            showToast("登录状态已过期，请重新验证")
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        withAnimation { countdown = 60 }
        countdownTask = Task {
            while countdown > 0 && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                withAnimation(.easeInOut(duration: 0.15)) {
                    countdown = max(0, countdown - 1)
                }
            }
        }
    }

    private func showToast(_ text: String) {
        guard !text.isEmpty else { return }
        toastTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastMessage = text
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await action()
            } catch {
                showToast(friendlyErrorMessage(error.localizedDescription))
            }
            busy = false
        }
    }
}

@MainActor struct SchoolView: View {
    @ObservedObject var api: NetworkClient
    @State private var path: [SchoolOption] = []
    @State private var options: [SchoolOption] = []
    @State private var busy = false
    @State private var errorNotice: String?
    @State private var search = ""

    private var filteredOptions: [SchoolOption] {
        options.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            Section("已选择地址") {
                Text(path.isEmpty ? "请从下方选择学校与宿舍楼栋" : path.map(\.name).joined(separator: " / "))
                    .foregroundStyle(path.isEmpty ? Color.secondary : Color.primary)

                if !path.isEmpty {
                    Button("返回上一级") {
                        Haptics.impact(.light)
                        path.removeLast()
                        Task { await load() }
                    }

                    Button {
                        Haptics.impact(.medium)
                        busy = true
                        errorNotice = nil
                        Task {
                            do { try await api.bindSchool(path: path) }
                            catch { errorNotice = friendlyErrorMessage(error.localizedDescription) }
                            busy = false
                        }
                    } label: {
                        Text("绑定当前地址")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(PureTheme.systemBlue)
                    }
                }
            }

            if let errorNotice {
                Section {
                    Text(errorNotice)
                        .font(.subheadline)
                        .foregroundStyle(PureTheme.warmRed)
                }
            }

            Section("可选下级地址") {
                if busy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在加载…").foregroundStyle(.secondary)
                    }
                } else if filteredOptions.isEmpty {
                    Text(options.isEmpty ? "没有更多下级选项，可直接点击上方绑定" : "未找到匹配的地址")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredOptions) { item in
                        Button {
                            Haptics.impact(.light)
                            path.append(item)
                            search = ""
                            Task { await load() }
                        } label: {
                            HStack {
                                Text(item.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .disabled(busy)
        .searchable(text: $search, prompt: "搜索学校或宿舍楼栋")
        .navigationTitle("学校与宿舍")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        busy = true
        errorNotice = nil
        do { options = try await api.schoolOptions(parent: path.last?.id) }
        catch { errorNotice = friendlyErrorMessage(error.localizedDescription); options = [] }
        busy = false
    }
}
