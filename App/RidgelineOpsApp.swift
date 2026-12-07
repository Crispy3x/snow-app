import SwiftUI
import RidgelineUI

@main
struct RidgelineOpsApp: App {
    init() {
        // Background app refresh for client activity and weather, and opening tapped notifications. Before launch ends.
        RidgelineBackground.register()
        // Crash and freeze reports from Apple's MetricKit, sent to the developer unless turned off in Settings.
        RidgelineCrashReporting.start()
    }

    var body: some Scene {
        WindowGroup {
            RidgelineRootView()
        }
    }
}
