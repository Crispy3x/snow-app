import SwiftUI
import RidgelineUI

@main
struct RidgelineOpsApp: App {
    init() {
        // Background app refresh for client activity and weather, and opening tapped notifications. Before launch ends.
        RidgelineBackground.register()
    }

    var body: some Scene {
        WindowGroup {
            RidgelineRootView()
        }
    }
}
