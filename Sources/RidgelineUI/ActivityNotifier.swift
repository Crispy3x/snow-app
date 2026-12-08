#if canImport(SwiftUI)
import SwiftUI
import Observation
import RidgelineCore
#if canImport(UserNotifications)
import UserNotifications
#endif
#if os(iOS)
import BackgroundTasks
#endif

// Client activity and weather notifications without a push service (RidgelineCore/PhoneNotifications.swift decides what to
// say). The app looks (a) when it comes to the front, (b) every 5 minutes while it is open, and (c) in the background with
// iOS background app refresh, about every 30 minutes at best and only when iOS allows it. Each look fetches the client
// tracker's events after the saved cursor and loads the forecast for the yard; every new item goes into the in-app
// Notifications list and, if its switch is on, becomes a notification made on this phone (held until quiet hours end).
//
// Push later: with an APNs key on the server and the Push Notifications capability in the app, the server would send a push
// when it records an event (server/README.md, "How the phone hears about it"), and this polling would stay as the catch-up.

/// Where a tapped notification leads.
enum NotificationTarget: Equatable {
    case client(UUID)
    case weather
}

@MainActor @Observable
final class ActivityCenter {
    static let shared = ActivityCenter()
    /// Identifiers of notifications made from feed items. The reminder scheduler only replaces its own ("ridgeline.reminder.").
    static let identifierPrefix = "ridgeline.activity."
    /// How often to look while the app is open.
    static let openInterval: Duration = .seconds(300)
    /// A saved forecast older than this (the weather service could not be reached) is not used for alerts.
    static let reportUsableFor: TimeInterval = 3 * 3600

    /// The app's one model, shared by the screens, background refresh and notification taps.
    @ObservationIgnored var model: AppModel?
    /// A notification that was tapped, waiting for the main screen to open it.
    var pendingOpen: NotificationTarget?
    @ObservationIgnored private var checking = false

    /// One look: client events and the weather, then a notification for each new item that is switched on. Owners only,
    /// with notifications on; never in screenshot mode.
    func check(_ model: AppModel, forceWeather: Bool = false) async {
        guard !checking, ScreenshotMode.shot == nil else { return }
        let d = model.data
        guard d.session != nil, d.isOwnerSession, d.profile.remindersOn else { return }
        checking = true
        defer { checking = false }
        var fresh: [ActivityItem] = []
        let before = model.data.activity

        // Client activity from the tracker. Only with a key this business already has: looking never registers one.
        if d.notificationSettings.wantsClients, let client = model.portalClient() {
            var cursor = model.data.activity.clientEventCursor
            for _ in 0..<3 {
                guard !Task.isCancelled, let page = try? await client.fetchClientEvents(after: cursor) else { break }
                fresh += ClientActivity.ingest(page, into: &model.data, now: Date())
                cursor = page.cursor
                if page.more != true { break }
            }
        }

        // Weather for the yard: the Weather screen's report (kept for 15 minutes, saved next to the data), which also sets
        // the forecast the Storm screen, Home and the morning outlook use.
        if d.notificationSettings.wantsWeather, d.depot != nil, !Task.isCancelled {
            if forceWeather { await model.refreshWeatherReport(wordWithAI: false) } else { await model.loadWeatherIfNeeded(wordWithAI: false) }
            let now = Date()
            if let report = model.weatherReport, now.timeIntervalSince(report.fetchedAt) < Self.reportUsableFor {
                let items = WeatherNotifyRules.items(alerts: report.alerts.map { WeatherAlertInfo($0) }, forecast: report.summary(now: now, hours: 24),
                                                     iceInches: report.iceInches(from: now, to: now.addingTimeInterval(24 * 3600)),
                                                     data: model.data, now: now)
                fresh += ActivityFeed.add(items, to: &model.data, now: now)
            }
            LocalReminderScheduler.shared.noteForecast(model.forecast)
        }

        if model.data.activity != before { model.save() }
        await announce(fresh, settings: model.data.notificationSettings)
    }

    /// Makes a notification on this phone for each item. The identifier comes from the item's stable id, so the same item
    /// never shows twice.
    func announce(_ items: [ActivityItem], settings: NotificationSettings) async {
        #if canImport(UserNotifications)
        guard !items.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        let wait = NotificationQuietHours.deliveryDate(settings: settings, now: Date()).timeIntervalSinceNow
        for item in items.suffix(10) {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.threadIdentifier = item.isClient ? "clients" : "weather"
            var info: [String: String] = ["open": item.isClient ? "client" : "weather"]
            if let id = item.customerID { info["customerID"] = id.uuidString }
            content.userInfo = info
            let trigger: UNNotificationTrigger? = wait > 1 ? UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false) : nil
            try? await center.add(UNNotificationRequest(identifier: Self.identifierPrefix + item.id, content: content, trigger: trigger))
        }
        #endif
    }
}

extension AppModel {
    /// The app's model: made once, then shared, so background refresh and the screens never hold two copies of the data.
    @MainActor static func launchShared() -> AppModel {
        if let existing = ActivityCenter.shared.model { return existing }
        let model = AppModel.launch()
        ActivityCenter.shared.model = model
        return model
    }
}

// MARK: - Looking while the app is open

/// Looks when the app comes to the front and every 5 minutes while it stays there; asks iOS for the next background look
/// when it goes to the background. Put this once on the root view.
struct ActivityChecksModifier: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: scenePhase) {
                if scenePhase == .background { RidgelineBackground.schedule(); return }
                guard scenePhase == .active else { return }
                ActivityCenter.shared.model = model
                while !Task.isCancelled {
                    await ActivityCenter.shared.check(model)
                    // Signed quotes, card payments and due installments (AppModel+ProBilling.swift); quiet without a server.
                    if ScreenshotMode.shot == nil, model.data.session != nil { await model.syncProBilling() }
                    // Client page history, invoices, quotes and automatic email contacts (AppModel+CustomerNotices.swift).
                    if ScreenshotMode.shot == nil, model.data.session != nil { await model.syncCustomerNotices() }
                    // Verified weather for visits saved with no signal and for finished storms (AppModel+VerifiedWeather.swift).
                    await model.stampVerifiedWeather()
                    try? await Task.sleep(for: ActivityCenter.openInterval)
                }
            }
    }
}

extension View {
    func activityChecks(_ model: AppModel) -> some View { modifier(ActivityChecksModifier(model: model)) }
}

// MARK: - Background app refresh

/// Background app refresh for client activity and weather. iOS only; it needs UIBackgroundModes `fetch` and the identifier
/// in BGTaskSchedulerPermittedIdentifiers (project.yml).
public enum RidgelineBackground {
    public static let refreshIdentifier = "com.ridgelineops.app.refresh"
    nonisolated(unsafe) private static var registered = false

    /// Call once from the app's `init()`, before launch finishes: registers the background task and the handler for
    /// tapped notifications.
    public static func register() {
        guard !registered else { return }
        registered = true
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().delegate = NotificationTapHandler.shared
        #endif
        #if os(iOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshIdentifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            schedule()                                       // the next one, whatever happens to this one
            let work = Task { @MainActor in
                let model = AppModel.launchShared()
                await ActivityCenter.shared.check(model, forceWeather: true)
                await LocalReminderScheduler.shared.refreshNow(model.data)
                refresh.setTaskCompleted(success: !Task.isCancelled)
            }
            refresh.expirationHandler = { work.cancel() }
        }
        #endif
    }

    /// Asks iOS for the next background look, no sooner than 30 minutes from now. iOS decides when (or whether) it runs.
    public static func schedule() {
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}

// MARK: - Tapping a notification

#if canImport(UserNotifications)
/// Shows notifications while the app is open too, and opens the client or the weather when one is tapped.
final class NotificationTapHandler: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationTapHandler()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let open = info["open"] as? String
        let customer = (info["customerID"] as? String).flatMap { UUID(uuidString: $0) }
        Task { @MainActor in
            if let customer { ActivityCenter.shared.pendingOpen = .client(customer) }
            else if open == "weather" { ActivityCenter.shared.pendingOpen = .weather }
        }
        completionHandler()
    }
}
#endif

// MARK: - Opening what was tapped

private struct ClientSheetID: Identifiable {
    let id: UUID
}

/// Opens a tapped notification on the main screen: the client in a sheet, or the weather.
struct ActivityRoutingModifier: ViewModifier {
    let openWeather: () -> Void
    @Environment(AppModel.self) private var model
    @State private var client: ClientSheetID?

    func body(content: Content) -> some View {
        content
            .onAppear { handle() }
            .onChange(of: ActivityCenter.shared.pendingOpen) { handle() }
            .sheet(item: $client) { c in
                NavigationStack { ClientDetailView(customerID: c.id).pageBackground() }
                    .environment(model)
            }
    }

    private func handle() {
        guard let target = ActivityCenter.shared.pendingOpen else { return }
        ActivityCenter.shared.pendingOpen = nil
        switch target {
        case .client(let id):
            guard model.data.customers.contains(where: { $0.id == id }) else { return }
            // A moment for any sheet that is closing (the Notifications list) to go, so this one can open.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                client = ClientSheetID(id: id)
            }
        case .weather:
            openWeather()
        }
    }
}

extension View {
    /// Opens tapped notifications. `openWeather` shows the weather (or the storm planner).
    func activityRouting(openWeather: @escaping () -> Void) -> some View { modifier(ActivityRoutingModifier(openWeather: openWeather)) }
}
#endif
