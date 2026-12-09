import SwiftUI
import UIKit

// MARK: - Design System & Helpers

private enum PureTheme {
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let hairlineBorder = Color.primary.opacity(0.08)
    static let warmRed = Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0)
    static let cardRadius: CGFloat = 20
    static let innerRadius: CGFloat = 16
    static let heroRadius: CGFloat = 22
}

private enum Haptics {
    @MainActor
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
}

private struct PureCardModifier: ViewModifier {
    var radius: CGFloat = PureTheme.cardRadius
    var padding: CGFloat = 16
    var useMaterial: Bool = false

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                if useMaterial {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.regularMaterial)
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(PureTheme.cardBackground)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
            }
    }
}

private extension View {
    func pureCard(radius: CGFloat = PureTheme.cardRadius, padding: CGFloat = 16, material: Bool = false) -> some View {
        modifier(PureCardModifier(radius: radius, padding: padding, useMaterial: material))
    }
}

private extension PendingTransaction.Stage {
    var displayTitle: String {
        switch self {
        case .orderingIntent: return "下单准备中"
        case .ordered: return "已下单待开阀"
        case .opening: return "正在打开水阀"
        case .inUse: return "通水使用中"
        case .closing: return "正在关阀结账"
        case .settling: return "云端结算退费中"
        case .cleanupPending: return "待清理水表状态"
        case .settled: return "已结算完成"
        }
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
                    .frame(width: 3.5, height: CGFloat(6 + index * 3))
            }
        }
        .accessibilityLabel(rssi.map { "信号强度 \($0) dBm" } ?? "暂无信号")
    }
}

private struct StatusPill: View {
    let text: String
    let color: Color
    var pulsing: Bool = false

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if pulsing {
                    Circle()
                        .fill(color.opacity(0.32))
                        .frame(width: 12, height: 12)
                        .scaleEffect(pulse ? 1.45 : 0.85)
                        .opacity(pulse ? 0.15 : 0.7)
                }
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            Capsule(style: .continuous)
                .fill(color.opacity(0.12))
        }
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

private struct InlineAPIStatusBar: View {
    let status: String
    var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage, !errorMessage.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(PureTheme.warmRed)
                        .font(.footnote)
                        .padding(.top, 2)
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(PureTheme.warmRed)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background {
                    RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                        .fill(PureTheme.warmRed.opacity(0.1))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                        .strokeBorder(PureTheme.warmRed.opacity(0.22), lineWidth: 1)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "network")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(status)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
            }
            .overlay {
                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
            }
        }
    }
}

private struct PendingOrderBanner: View {
    let transaction: PendingTransaction
    let busy: Bool
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.title2)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("存在未闭环订单")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(transaction.context.device.name.isEmpty ? transaction.context.device.id : transaction.context.device.name) · \(transaction.stage.displayTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                Haptics.impact(.medium)
                action()
            } label: {
                Text(buttonTitle)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background {
                        Capsule(style: .continuous)
                            .fill(Color.orange)
                    }
                    .foregroundStyle(.white)
            }
            .disabled(busy)
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: PureTheme.cardRadius, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: PureTheme.cardRadius, style: .continuous)
                        .fill(Color.orange.opacity(0.08))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: PureTheme.cardRadius, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
        }
    }
}

// MARK: - 1. Login & School Binding

@MainActor struct LoginView: View {
    private enum Field: Hashable { case phone, code }

    @ObservedObject var api: NetworkClient
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var message = ""
    @State private var countdown = 0
    @State private var countdownTask: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private var trimmedPhone: String { phone.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // Brand Header
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color(red: 61.0 / 255.0, green: 61.0 / 255.0, blue: 61.0 / 255.0))
                            .frame(width: 68, height: 68)
                            .overlay {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                            }
                        Image(systemName: "drop.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .shadow(color: Color.black.opacity(0.08), radius: 10, y: 4)

                    Text("PureUE")
                        .font(.title.bold())
                        .foregroundStyle(.primary)

                    Text("简约原生校园热水控制")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 24)

                // Grouped Login Form Card
                VStack(alignment: .leading, spacing: 16) {
                    Text("短信验证码登录")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    // Phone Field
                    VStack(alignment: .leading, spacing: 6) {
                        Text("手机号")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            Image(systemName: "phone")
                                .foregroundStyle(focusedField == .phone ? Color.blue : Color.secondary)
                                .frame(width: 20)
                            TextField("请输入 11 位手机号", text: $phone)
                                .keyboardType(.phonePad)
                                .textContentType(.telephoneNumber)
                                .focused($focusedField, equals: .phone)
                                .font(.body.monospacedDigit())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .fill(PureTheme.groupedBackground)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .strokeBorder(
                                    focusedField == .phone ? Color.blue : PureTheme.hairlineBorder,
                                    lineWidth: focusedField == .phone ? 1.5 : 1
                                )
                        }
                        .animation(.easeInOut(duration: 0.18), value: focusedField)
                    }

                    // Verification Code Field + Countdown Button
                    VStack(alignment: .leading, spacing: 6) {
                        Text("验证码")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                Image(systemName: "number")
                                    .foregroundStyle(focusedField == .code ? Color.blue : Color.secondary)
                                    .frame(width: 20)
                                TextField("短信验证码", text: $code)
                                    .keyboardType(.numberPad)
                                    .textContentType(.oneTimeCode)
                                    .focused($focusedField, equals: .code)
                                    .font(.body.monospacedDigit())
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .strokeBorder(
                                        focusedField == .code ? Color.blue : PureTheme.hairlineBorder,
                                        lineWidth: focusedField == .code ? 1.5 : 1
                                    )
                            }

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
                                    .frame(minWidth: 94)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 13)
                                    .background {
                                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                            .fill(countdown > 0 || trimmedPhone.isEmpty ? Color.primary.opacity(0.06) : Color.blue.opacity(0.12))
                                    }
                                    .foregroundStyle(countdown > 0 || trimmedPhone.isEmpty ? Color.secondary : Color.blue)
                            }
                            .disabled(busy || countdown > 0 || trimmedPhone.isEmpty)
                            .animation(.easeInOut(duration: 0.2), value: countdown)
                        }
                        .animation(.easeInOut(duration: 0.18), value: focusedField)
                    }

                    // Primary Login Button
                    Button {
                        focusedField = nil
                        Haptics.impact(.medium)
                        run { try await api.signIn(phone: trimmedPhone, code: trimmedCode) }
                    } label: {
                        HStack(spacing: 8) {
                            if busy {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(busy ? "正在登录…" : "登录 PureUE")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .fill(trimmedPhone.isEmpty || trimmedCode.isEmpty ? Color.blue.opacity(0.45) : Color.blue)
                        }
                        .foregroundStyle(.white)
                    }
                    .disabled(busy || trimmedPhone.isEmpty || trimmedCode.isEmpty)
                    .padding(.top, 4)
                }
                .pureCard(radius: PureTheme.cardRadius, padding: 18)
                .disabled(busy)

                // Raw API Status & Errors
                InlineAPIStatusBar(
                    status: api.lastStatus,
                    errorMessage: [message, api.startupError ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                )
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 28)
        }
        .background(PureTheme.groupedBackground.ignoresSafeArea())
        .navigationTitle("PureUE")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { countdownTask?.cancel() }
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

    private func run(_ action: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            do { try await action() }
            catch { message = error.localizedDescription }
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

    private var filteredOptions: [SchoolOption] {
        options.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Current Path Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("已选择地址", systemImage: "building.2.crop.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                    }

                    Text(path.isEmpty ? "请从下方列表选择学校与宿舍楼栋" : path.map(\.name).joined(separator: " / "))
                        .font(.body.weight(path.isEmpty ? .regular : .medium))
                        .foregroundStyle(path.isEmpty ? Color.secondary : Color.primary)

                    if !path.isEmpty {
                        HStack(spacing: 10) {
                            Button {
                                Haptics.impact(.light)
                                path.removeLast()
                                Task { await load() }
                            } label: {
                                Label("上一级", systemImage: "chevron.left")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background {
                                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                            .fill(PureTheme.groupedBackground)
                                    }
                                    .overlay {
                                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                            .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                                    }
                            }
                            .foregroundStyle(.primary)

                            Button {
                                Haptics.impact(.medium)
                                busy = true
                                message = ""
                                Task {
                                    do { try await api.bindSchool(path: path) }
                                    catch { message = error.localizedDescription }
                                    busy = false
                                }
                            } label: {
                                Text("绑定当前地址")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background {
                                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                            .fill(Color.blue)
                                    }
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
                .pureCard()

                // Sub-options Card
                VStack(alignment: .leading, spacing: 10) {
                    Text("可选下级地址")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    if filteredOptions.isEmpty {
                        Text(options.isEmpty ? "没有更多下级选项，可直接点击上方“绑定当前地址”" : "未找到匹配的地址")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(filteredOptions.enumerated()), id: \.element.id) { index, item in
                                Button {
                                    Haptics.impact(.light)
                                    path.append(item)
                                    search = ""
                                    Task { await load() }
                                } label: {
                                    HStack {
                                        Text(item.name)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                            .multilineTextAlignment(.leading)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                if index < filteredOptions.count - 1 {
                                    Divider()
                                }
                            }
                        }
                    }
                }
                .pureCard()

                InlineAPIStatusBar(status: api.lastStatus, errorMessage: message)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(PureTheme.groupedBackground.ignoresSafeArea())
        .disabled(busy)
        .searchable(text: $search, prompt: "搜索学校或宿舍楼栋")
        .navigationTitle("学校与宿舍绑定")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        busy = true
        message = ""
        do { options = try await api.schoolOptions(parent: path.last?.id) }
        catch { message = error.localizedDescription; options = [] }
        busy = false
    }
}

// MARK: - 2. Devices & Dormitory Meter Management

@MainActor struct DeviceListView: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog

    @State private var showPanel = false
    @State private var showSchool = false
    @State private var showNearbySheet = false
    @State private var showManualEntry = false
    @State private var manualID = ""
    @State private var manualWayID = ""
    @State private var message = ""

    private var featuredDevice: WaterDevice? {
        water.selected ?? water.devices.first
    }

    private func nearbyMatch(for device: WaterDevice) -> NearbyWater? {
        if let boundUUID = ble.binding(for: device.id),
           let exact = ble.nearby.first(where: { $0.id == boundUUID }) {
            return exact
        }
        if !device.number.isEmpty {
            return ble.nearby.first {
                !$0.name.isEmpty && ($0.name.localizedCaseInsensitiveContains(device.number) || device.number.localizedCaseInsensitiveContains($0.name))
            }
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Pending Order Recovery Banner
                if let pending = water.pending {
                    PendingOrderBanner(
                        transaction: pending,
                        busy: water.busy,
                        buttonTitle: "恢复未结订单"
                    ) {
                        showPanel = true
                    }
                }

                // Featured Bound Dormitory Water Meter Card
                if let device = featuredDevice {
                    featuredMeterCard(for: device)
                } else {
                    emptyMeterCard
                }

                // Common Devices Quick Switch Section
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("常用设备")
                            .font(.headline)
                        Spacer()
                        Button {
                            Haptics.impact(.light)
                            Task { await water.loadDevices() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                Text("刷新")
                            }
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.blue)
                        }
                        .disabled(water.busy)
                    }

                    if water.devices.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "tray")
                                .foregroundStyle(.secondary)
                            Text("暂无常用设备，可点击上方刷新或手动输入设备 ID")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(water.devices.enumerated()), id: \.element.id) { index, device in
                                let isSelected = featuredDevice?.id == device.id
                                let isConnected = ble.isReady && ble.connectedDeviceID == device.id
                                let isBound = ble.binding(for: device.id) != nil

                                Button {
                                    Haptics.impact(.light)
                                    water.select(device)
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(isSelected ? Color.blue.opacity(0.14) : Color.primary.opacity(0.05))
                                                .frame(width: 40, height: 40)
                                            Image(systemName: "spigot.fill")
                                                .foregroundStyle(isSelected ? Color.blue : Color.secondary)
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(device.name.isEmpty ? device.id : device.name)
                                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)
                                                if isConnected {
                                                    Circle().fill(Color.green).frame(width: 7, height: 7)
                                                }
                                            }
                                            HStack(spacing: 8) {
                                                if !device.number.isEmpty {
                                                    Text(device.number)
                                                        .font(.caption.monospacedDigit())
                                                        .foregroundStyle(.secondary)
                                                }
                                                if isBound {
                                                    Text("已绑定蓝牙")
                                                        .font(.caption2.weight(.medium))
                                                        .foregroundStyle(.blue)
                                                }
                                            }
                                        }

                                        Spacer()

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.blue)
                                                .font(.title3)
                                        } else {
                                            Text("切换")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background {
                                                    Capsule(style: .continuous)
                                                        .fill(Color.primary.opacity(0.06))
                                                }
                                        }
                                    }
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .disabled(water.busy)

                                if index < water.devices.count - 1 {
                                    Divider().padding(.leading, 52)
                                }
                            }
                        }
                    }
                }
                .pureCard()

                // Collapsible Manual Server Device Entry
                DisclosureGroup(isExpanded: $showManualEntry) {
                    VStack(spacing: 12) {
                        TextField("deviceInfId", text: $manualID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                            }

                        TextField("deviceWayId（billType）", text: $manualWayID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                            }

                        Button {
                            Haptics.impact(.medium)
                            let device = WaterDevice(
                                id: manualID.trimmingCharacters(in: .whitespacesAndNewlines),
                                wayID: manualWayID.trimmingCharacters(in: .whitespacesAndNewlines),
                                name: "手动水表"
                            )
                            water.select(device)
                            if water.selected?.id == device.id { showPanel = true }
                        } label: {
                            Text("选择并进入控水面板")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background {
                                    RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                        .fill(Color.blue)
                                }
                                .foregroundStyle(.white)
                        }
                        .disabled(
                            manualID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            manualWayID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            water.busy
                        )
                    }
                    .padding(.top, 12)
                } label: {
                    Label("手动选择服务端设备", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .pureCard()

                // Status & API Bar
                InlineAPIStatusBar(
                    status: "\(water.status) · \(api.lastStatus)",
                    errorMessage: [water.errorMessage ?? "", message].filter { !$0.isEmpty }.joined(separator: "\n")
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(PureTheme.groupedBackground.ignoresSafeArea())
        .navigationTitle("PureUE")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(isPresented: $showPanel) {
            ControlPanel(api: api, ble: ble, water: water, log: log)
        }
        .sheet(isPresented: $showSchool) {
            NavigationStack {
                SchoolView(api: api)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showSchool = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showNearbySheet) {
            NearbySheetView(ble: ble, device: featuredDevice)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        showNearbySheet = true
                    } label: {
                        Label("扫描附近水表", systemImage: "dot.radiowaves.left.and.right")
                    }
                    Button {
                        showSchool = true
                    } label: {
                        Label("学校与宿舍绑定", systemImage: "building.2")
                    }
                    Divider()
                    Button(role: .destructive) {
                        Task {
                            do {
                                ble.disconnect()
                                try await api.signOut()
                            } catch {
                                message = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .disabled(water.busy || water.pending != nil)
                } label: {
                    Image(systemName: "person.crop.circle")
                        .font(.title3)
                }
            }
        }
        .onChange(of: water.devices) { newDevices in
            if water.selected == nil, let first = newDevices.first {
                water.select(first)
            }
        }
    }

    @ViewBuilder
    private func featuredMeterCard(for device: WaterDevice) -> some View {
        let match = nearbyMatch(for: device)
        let isConnected = ble.isReady && ble.connectedDeviceID == device.id
        let isBound = ble.binding(for: device.id) != nil
        let broadcastName = match?.name.isEmpty == false ? match!.name : (device.number.isEmpty ? "等待扫描广播" : device.number)

        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(isConnected ? Color.green.opacity(0.14) : Color.blue.opacity(0.12))
                        .frame(width: 50, height: 50)
                    Image(systemName: "drop.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(isConnected ? Color.green : Color.blue)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("当前绑定水表")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(device.name.isEmpty ? device.id : device.name)
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                StatusPill(
                    text: isConnected ? "已连接" : (isBound ? "已绑定" : "未绑定"),
                    color: isConnected ? .green : (isBound ? .blue : .secondary),
                    pulsing: isConnected
                )
            }

            // Broadcast Name & RSSI Row
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "wave.3.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("广播名称")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(broadcastName)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                }

                Spacer()

                HStack(spacing: 6) {
                    SignalBarsView(rssi: match?.rssi)
                    if let rssi = match?.rssi {
                        Text("\(rssi) dBm")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未在附近")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                    .fill(PureTheme.groupedBackground)
            }

            // Action Buttons
            HStack(spacing: 10) {
                Button {
                    Haptics.impact(.medium)
                    water.select(device)
                    if water.selected?.id == device.id { showPanel = true }
                } label: {
                    Label("进入控水面板", systemImage: "power")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .fill(Color.blue)
                        }
                        .foregroundStyle(.white)
                }
                .disabled(water.busy)

                Button {
                    Haptics.impact(.light)
                    water.select(device)
                    showNearbySheet = true
                } label: {
                    Label("扫描绑定", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .fill(PureTheme.groupedBackground)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                        }
                        .foregroundStyle(.primary)
                }
            }
        }
        .pureCard(radius: PureTheme.heroRadius, padding: 18)
    }

    private var emptyMeterCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "drop.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("尚未选定宿舍水表")
                .font(.headline)
            Text("刷新常用设备列表，或通过附近蓝牙扫描绑定水表。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Haptics.impact(.light)
                Task { await water.loadDevices() }
            } label: {
                Text("刷新设备列表")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background {
                        Capsule(style: .continuous).fill(Color.blue)
                    }
                    .foregroundStyle(.white)
            }
            .disabled(water.busy)
        }
        .frame(maxWidth: .infinity)
        .pureCard(radius: PureTheme.heroRadius, padding: 24)
    }
}

// MARK: - Nearby BLE Scanner Bottom Sheet

@MainActor struct NearbySheetView: View {
    @ObservedObject var ble: WaterBleManager
    let device: WaterDevice?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Target & Scanning Status Card
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(device.map { "绑定目标：\($0.name.isEmpty ? $0.id : $0.name)" } ?? "请先选择服务端水表")
                                .font(.subheadline.weight(.semibold))
                            Text(ble.status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Haptics.impact(.light)
                            if ble.isScanning { ble.stopScanning() } else { ble.startScanning() }
                        } label: {
                            HStack(spacing: 6) {
                                if ble.isScanning {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(ble.isScanning ? "停止" : "扫描")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(ble.isScanning ? Color.primary.opacity(0.08) : Color.blue.opacity(0.14))
                            }
                            .foregroundStyle(ble.isScanning ? Color.primary : Color.blue)
                        }
                    }
                    .pureCard()

                    // Discovered Peripherals List
                    if ble.nearby.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.title)
                                .foregroundStyle(.secondary)
                            Text(ble.isScanning ? "正在搜索附近蓝牙水表…" : "点击右上角“扫描”以发现附近水表")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .pureCard()
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(ble.nearby.enumerated()), id: \.element.id) { index, row in
                                let isBound = device.map { ble.binding(for: $0.id) == row.id } ?? false
                                Button {
                                    guard let deviceID = device?.id else { return }
                                    Haptics.impact(.medium)
                                    ble.bind(row.id, to: deviceID)
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(row.name.isEmpty ? "未命名水表" : row.name)
                                                    .font(.body.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(.primary)
                                                if isBound {
                                                    Text("当前绑定")
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 7)
                                                        .padding(.vertical, 2)
                                                        .background {
                                                            Capsule(style: .continuous).fill(Color.blue.opacity(0.14))
                                                        }
                                                        .foregroundStyle(.blue)
                                                }
                                            }
                                            Text(row.id.uuidString)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        HStack(spacing: 8) {
                                            SignalBarsView(rssi: row.rssi)
                                            Text("\(row.rssi) dBm")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                                .frame(minWidth: 54, alignment: .trailing)
                                            if isBound {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.blue)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .disabled(device == nil)
                                .accessibilityLabel("绑定水表 \(row.name)，信号 \(row.rssi)")

                                if index < ble.nearby.count - 1 {
                                    Divider()
                                }
                            }
                        }
                        .pureCard()
                    }
                }
                .padding(16)
            }
            .background(PureTheme.groupedBackground.ignoresSafeArea())
            .navigationTitle("附近水表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                if !ble.isScanning { ble.startScanning() }
            }
            .onDisappear {
                if ble.isScanning { ble.stopScanning() }
            }
        }
    }
}

// MARK: - 3. Hot Water Control Panel (Core Experience)

@MainActor struct ControlPanel: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog

    @State private var showLogSheet = false
    @State private var showNearbySheet = false
    @State private var flowStartedAt: Date?
    @State private var breathing = false

    private var isFlowActive: Bool {
        guard let stage = water.pending?.stage else { return false }
        return stage == .inUse || stage == .opening
    }

    private var needsRecoveryBanner: Bool {
        guard let pending = water.pending else { return false }
        if pending.stage == .inUse {
            return !ble.isReady || ble.connectedDeviceID != pending.context.device.id
        }
        return pending.stage != .settled
    }

    private var meterTitle: String {
        let name = water.selected?.name ?? water.pending?.context.device.name ?? ""
        return name.isEmpty ? "宿舍热水表" : name
    }

    private var bleDotColor: Color {
        if ble.isReady { return .green }
        if water.busy || ble.isScanning { return .orange }
        return .secondary
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                // Top Recovery Banner (when unclosed order exists)
                if let pending = water.pending, needsRecoveryBanner {
                    PendingOrderBanner(
                        transaction: pending,
                        busy: water.busy,
                        buttonTitle: "恢复未结订单"
                    ) {
                        Task { await water.recover() }
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Top Status Bar: Left Meter + Live BLE Indicator | Right Discreet Terminal Button
                topStatusBar

                // Central Hero Control Area
                heroControlCard

                // Active Transaction Metadata (when pending exists)
                if let transaction = water.pending {
                    transactionDetailCard(transaction)
                }

                // Error & Raw API Status
                if water.errorMessage != nil || api.lastStatus != "尚未请求" {
                    InlineAPIStatusBar(status: api.lastStatus, errorMessage: water.errorMessage)
                }

                // Bottom Bill & Wallet Card
                BillCard(bill: water.bill) {
                    Haptics.impact(.light)
                    Task { await water.refreshLastBill() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(PureTheme.groupedBackground.ignoresSafeArea())
        .navigationTitle("PureUE")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLogSheet) {
            LogSheetView(log: log)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showNearbySheet) {
            NearbySheetView(ble: ble, device: water.selected)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .task {
            syncTimerState()
            await water.refreshLastBill()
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
    }

    private var topStatusBar: some View {
        HStack(spacing: 12) {
            // Left: Meter Name & Real-time BLE Light
            HStack(spacing: 10) {
                ZStack {
                    if ble.isReady {
                        Circle()
                            .fill(Color.green.opacity(0.25))
                            .frame(width: 18, height: 18)
                    }
                    Circle()
                        .fill(bleDotColor)
                        .frame(width: 9, height: 9)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(meterTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(ble.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            // Right: Quick BLE Bind & Low-key Terminal Log Button
            HStack(spacing: 8) {
                Button {
                    Haptics.impact(.light)
                    showNearbySheet = true
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PureTheme.groupedBackground)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                        }
                }
                .accessibilityLabel("扫描并绑定附近水表")

                Button {
                    Haptics.impact(.light)
                    showLogSheet = true
                } label: {
                    Image(systemName: "terminal")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PureTheme.groupedBackground)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                        }
                }
                .accessibilityLabel("打开实时收发日志")
            }
        }
        .pureCard(radius: PureTheme.cardRadius, padding: 14, material: true)
    }

    private var heroControlCard: some View {
        VStack(spacing: 22) {
            if isFlowActive {
                // Active Watering State: Breathing Ring + Live Timer + Warm Red Stop Button
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .stroke(Color.blue.opacity(0.14), lineWidth: 10)
                            .frame(width: 176, height: 176)
                            .scaleEffect(breathing ? 1.07 : 0.96)
                            .opacity(breathing ? 0.35 : 0.85)

                        Circle()
                            .stroke(Color.blue.opacity(0.28), lineWidth: 3)
                            .frame(width: 154, height: 154)

                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: 144, height: 144)
                            .overlay {
                                Circle().strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                            }

                        VStack(spacing: 6) {
                            Image(systemName: "drop.fill")
                                .font(.title3)
                                .foregroundStyle(.blue)

                            TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                Text(elapsedText(at: context.date))
                                    .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }

                            Text(water.pending?.stage == .opening ? "正在开阀" : "通水中")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.blue)
                        }
                    }
                    .onAppear {
                        breathing = false
                        withAnimation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true)) {
                            breathing = true
                        }
                    }

                    Text(water.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 8)
                .transition(.scale(scale: 0.96).combined(with: .opacity))

                // Prominent Warm Red Stop & Settle Button
                Button {
                    Haptics.impact(.heavy)
                    Task { await water.stop() }
                } label: {
                    HStack(spacing: 10) {
                        if water.busy {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "stop.circle.fill")
                                .font(.title3)
                        }
                        Text(water.busy ? "正在结算…" : "结束用水并结算")
                            .font(.title3.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background {
                        RoundedRectangle(cornerRadius: PureTheme.cardRadius, style: .continuous)
                            .fill(PureTheme.warmRed)
                    }
                    .foregroundStyle(.white)
                }
                .disabled(water.busy)
            } else {
                // Standby State: Clean Water Indicator + Large Start Button
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.blue.opacity(0.1))
                            .frame(width: 84, height: 84)
                        Image(systemName: "drop.fill")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(.blue)
                    }

                    Text(water.status)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)

                    if water.busy {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在通信，请保持 App 在前台")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            Capsule(style: .continuous).fill(PureTheme.groupedBackground)
                        }
                    }
                }
                .padding(.top, 10)
                .transition(.opacity)

                // Large Primary Start Button
                Button {
                    Haptics.impact(.medium)
                    Task { await water.start() }
                } label: {
                    HStack(spacing: 10) {
                        if water.busy {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.headline)
                        }
                        Text(water.busy ? "连接与开阀中…" : "开始用水")
                            .font(.title3.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                    .background {
                        RoundedRectangle(cornerRadius: PureTheme.cardRadius, style: .continuous)
                            .fill((water.busy || water.pending != nil) ? Color.blue.opacity(0.45) : Color.blue)
                    }
                    .foregroundStyle(.white)
                }
                .disabled(water.busy || water.pending != nil)

                // Secondary Emergency Stop / Settlement Recovery Actions
                HStack(spacing: 10) {
                    Button {
                        Haptics.impact(.medium)
                        Task { await water.stop() }
                    } label: {
                        Label("结束结算", systemImage: "stop.fill")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.warmRed.opacity(0.12))
                            }
                            .foregroundStyle(PureTheme.warmRed)
                    }
                    .disabled(water.busy)

                    Button {
                        Haptics.impact(.light)
                        Task { await water.recover() }
                    } label: {
                        Label("异常补单", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                            }
                            .foregroundStyle(.primary)
                    }
                    .disabled(water.busy)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .pureCard(radius: PureTheme.heroRadius, padding: 20)
    }

    private func transactionDetailCard(_ transaction: PendingTransaction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("当前交易状态", systemImage: "doc.text.magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(transaction.stage.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.blue)
            }
            HStack {
                Text("订单号")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(transaction.orderNumber.isEmpty ? "等待查询确认" : transaction.orderNumber)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
            Text(transaction.cloudSettled ? "云端已结算，等待水表清理状态" : "交易记录已本地落盘保护，结算尚未闭环")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .pureCard(radius: PureTheme.cardRadius, padding: 14)
    }

    private func syncTimerState() {
        if let pending = water.pending, pending.stage == .inUse {
            if flowStartedAt == nil {
                flowStartedAt = pending.updatedAt
            }
        } else if water.pending == nil || water.pending?.stage == .settled {
            flowStartedAt = nil
            breathing = false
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
}

// MARK: - Bill & Wallet Summary Card

@MainActor struct BillCard: View {
    let bill: JSON?
    let refresh: () -> Void

    private func highlightedRow(matching keywords: [String], in rows: [JSON]) -> (name: String, text: String)? {
        for row in rows {
            let name = row.text("name")
            let text = row.text("text")
            if !text.isEmpty, keywords.contains(where: { name.contains($0) }) {
                return (name, text)
            }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("最近账单与余额", systemImage: "creditcard")
                    .font(.headline)
                Spacer()
                Button(action: refresh) {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
            }

            if let bill {
                let rows = bill.objects("listData")
                let amount = bill.text("expAmountStr")
                let dateText = bill.text("billInfoDate")
                let refundRow = highlightedRow(matching: ["退", "状态"], in: rows)
                let balanceRow = highlightedRow(matching: ["余额", "钱包"], in: rows)

                // Headline Paid Amount + Key Pills
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("实付金额")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(amount.isEmpty ? "--" : amount)
                            .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    if !dateText.isEmpty {
                        Text(dateText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                // Highlighted Refund Status & Wallet Balance Tiles (if present in bill payload)
                if refundRow != nil || balanceRow != nil {
                    HStack(spacing: 10) {
                        if let refundRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(refundRow.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(refundRow.text)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(11)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                        }

                        if let balanceRow {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(balanceRow.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(balanceRow.text)
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(11)
                            .background {
                                RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                                    .fill(PureTheme.groupedBackground)
                            }
                        }
                    }
                }

                if !rows.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack {
                                Text(row.text("name"))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(row.text("text"))
                                    .font(.footnote.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .padding(.top, 2)
                }

                let prompt = bill.text("prompt")
                if !prompt.isEmpty {
                    Text(prompt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup("原始账单与关联信息") {
                    Text(bill.pretty)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "doc.plaintext")
                        .foregroundStyle(.secondary)
                    Text("暂无账单；结算收到 queryId 后自动刷新实付金额、退费状态与钱包余额")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            }
        }
        .textSelection(.enabled)
        .pureCard()
    }
}

// MARK: - Real-time Diagnostic Log Bottom Sheet

@MainActor struct LogSheetView: View {
    @ObservedObject var log: DiagnosticLog
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Text("共 \(log.entries.count) 条实时收发记录")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Haptics.impact(.light)
                        UIPasteboard.general.string = log.exportText
                        withAnimation { copied = true }
                    } label: {
                        Label(copied ? "已复制全部日志" : "一键复制日志", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background {
                                Capsule(style: .continuous)
                                    .fill(copied ? Color.green.opacity(0.14) : Color.blue.opacity(0.12))
                            }
                            .foregroundStyle(copied ? Color.green : Color.blue)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if log.entries.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "terminal")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("暂无通信日志")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(log.entries) { entry in
                                Text("\(entry.date.formatted(date: .omitted, time: .standard))  \(entry.text)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(14)
                    }
                    .background {
                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                            .fill(PureTheme.cardBackground)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: PureTheme.innerRadius, style: .continuous)
                            .strokeBorder(PureTheme.hairlineBorder, lineWidth: 1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
            .background(PureTheme.groupedBackground.ignoresSafeArea())
            .navigationTitle("实时收发日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onChange(of: log.entries.count) { _ in
                copied = false
            }
        }
    }
}
