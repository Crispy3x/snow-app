#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UserNotifications)
import UserNotifications
#endif

/// Keeps the phone's waiting reminders in step with the data. Whenever the data changes (after a short pause, so a burst
/// of edits plans once), on launch and when the app comes back to the front, it removes this app's waiting reminders and
/// adds the ones `LocalReminderPlanner` says are due. Nothing leaves the device.
@MainActor
final class LocalReminderScheduler {
    static let shared = LocalReminderScheduler()

    private var work: Task<Void, Never>?
    private var lastForecast: WeatherWindowSummary?
    private var forecastLoadedAt: Date?

    /// Remembers when a new forecast showed up, since the forecast itself carries no time.
    func noteForecast(_ forecast: WeatherWindowSummary?) {
        guard forecast != lastForecast else { return }
        lastForecast = forecast
        forecastLoadedAt = forecast == nil ? nil : Date()
    }

    private var outlook: SnowOutlook? {
        guard let f = lastForecast, let at = forecastLoadedAt else { return nil }
        return SnowOutlook(snowInches: f.snowfallInches, loadedAt: at, lowF: f.minTemperatureF, gustMph: f.maxGustMph)
    }

    /// Plans again after `delay`. A newer call cancels a waiting one.
    func refresh(_ data: AppData, after delay: Duration = .seconds(2)) {
        work?.cancel()
        let outlook = self.outlook
        work = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self.apply(data, outlook: outlook)
        }
    }

    /// Plans now and waits until it is done (background app refresh, which must finish before it reports back).
    func refreshNow(_ data: AppData) async {
        work?.cancel()
        await apply(data, outlook: outlook)
    }

    private func apply(_ data: AppData, outlook: SnowOutlook?) async {
        #if canImport(UserNotifications)
        guard ScreenshotMode.shot == nil else { return }       // screenshots never ask for permission or plan anything
        let center = UNUserNotificationCenter.current()
        let planned = LocalReminderPlanner.plan(data: data, now: Date(), forecast: outlook)
        // The forecast lives in memory only. After a relaunch there is none, so keep a snow heads-up and a morning outlook
        // already waiting (the outlook only while it is still switched on).
        let stormID = LocalReminderPlanner.idPrefix + "storm"
        let outlookID = LocalReminderPlanner.idPrefix + "outlook"
        let keepStorm = outlook == nil && data.profile.remindersOn && data.session != nil && data.isOwnerSession
        let keepOutlook = keepStorm && data.notificationSettings.morningOutlook
        let waiting = await center.pendingNotificationRequests()
        let old = waiting.map(\.identifier).filter {
            $0.hasPrefix(LocalReminderPlanner.idPrefix) && !(keepStorm && $0 == stormID && data.notificationSettings.snowOverTriggers)
                && !(keepOutlook && $0 == outlookID)
        }
        if !old.isEmpty { center.removePendingNotificationRequests(withIdentifiers: old) }
        guard !planned.isEmpty, !Task.isCancelled else { return }

        // Reminders are on, so ask the phone once. The phone only ever shows this question one time.
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional, !Task.isCancelled else { return }

        let calendar = Calendar.current
        for r in planned {
            let content = UNMutableNotificationContent()
            content.title = r.title
            content.body = r.body
            content.sound = .default
            content.threadIdentifier = r.kind.rawValue
            let when = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: r.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: when, repeats: false)
            try? await center.add(UNNotificationRequest(identifier: r.id, content: content, trigger: trigger))
        }
        #endif
    }

    /// Asks for permission if it was never asked. Returns false when notifications are blocked for the app.
    func requestPermission() async -> Bool {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        case .authorized, .provisional:
            return true
        default:
            return false
        }
        #else
        return false
        #endif
    }

    /// What the phone allows for this app, for Settings, Notifications.
    func permission() async -> PhonePermission {
        #if canImport(UserNotifications)
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: return .notAsked
        case .denied: return .denied
        default: return .allowed
        }
        #else
        return .notAsked
        #endif
    }

    /// True when the user said no to notifications for this app.
    func isBlocked() async -> Bool {
        #if canImport(UserNotifications)
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        #else
        return false
        #endif
    }
}

enum PhonePermission: Equatable {
    case notAsked, allowed, denied
}

/// Hooks the scheduler to the app: on launch, on every data change, when a forecast loads and when the app comes back.
struct LocalRemindersModifier: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task { LocalReminderScheduler.shared.refresh(model.data, after: .zero) }
            .onChange(of: model.data) { LocalReminderScheduler.shared.refresh(model.data) }
            .onChange(of: model.forecast) {
                LocalReminderScheduler.shared.noteForecast(model.forecast)
                LocalReminderScheduler.shared.refresh(model.data)
            }
            .onChange(of: scenePhase) {
                if scenePhase == .active { LocalReminderScheduler.shared.refresh(model.data, after: .zero) }
            }
    }
}

extension View {
    /// Keeps phone reminders up to date. Put this once on the root view.
    func localReminders(_ model: AppModel) -> some View { modifier(LocalRemindersModifier(model: model)) }
}

// The Notifications card in Settings and the Notifications settings screen are in NotificationSettingsView.swift.
#endif
