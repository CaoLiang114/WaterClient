import SwiftUI

@MainActor final class AppModel: ObservableObject {
    let log: DiagnosticLog
    let api: NetworkClient
    let ble: WaterBleManager
    let water: HotWaterController
    init() {
        let log = DiagnosticLog()
        let api = NetworkClient(log: log)
        let ble = WaterBleManager(log: log)
        self.log = log; self.api = api; self.ble = ble
        water = HotWaterController(api: api, ble: ble, log: log)
    }
}

@main @MainActor struct WaterClientApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup { RootView(api: model.api, ble: model.ble, water: model.water, log: model.log) }
    }
}

@MainActor struct RootView: View {
    @ObservedObject var api: NetworkClient
    @ObservedObject var ble: WaterBleManager
    @ObservedObject var water: HotWaterController
    @ObservedObject var log: DiagnosticLog
    var body: some View {
        NavigationStack {
            if api.account == nil { LoginView(api: api) }
            else if api.account?.needsSchool == true { SchoolView(api: api) }
            else { DeviceListView(api: api, ble: ble, water: water, log: log) }
        }
        .task(id: api.account) {
            guard let account = api.account, !account.needsSchool else { return }
            if water.pending != nil {
                await water.restoreIfNeeded()
                if water.pending != nil { return }
            }
            await water.loadDevices()
        }
    }
}
