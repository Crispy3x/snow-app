#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif

/// The Notifications card near the top of Settings: the switch for this phone and, for the owner, the way into the
/// Notifications screen.
struct RemindersSettingsCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: PhonePermission = .notAsked
    @State private var openScreen = false

    private var summary: String {
        let s = model.data.notificationSettings
        guard model.data.profile.remindersOn else { return "Off" }
        var on: [String] = []
        if s.weatherAlerts || s.snowOverTriggers || s.freezeWarning || s.morningOutlook { on.append("weather") }
        if s.wantsClients { on.append("clients") }
        if s.tomorrowsJobs || s.overdueInvoices { on.append("work") }
        if on.isEmpty { return "Everything is switched off" }
        let text = on.joined(separator: ", ")
        let quiet = s.quietHoursOn ? " \u{00B7} quiet hours on" : ""
        return text.prefix(1).uppercased() + String(text.dropFirst()) + quiet
    }

    var body: some View {
        CardGroup(title: "Notifications") {
            if model.data.isOwnerSession {
                NotificationMasterToggle(permission: $permission)
                RowDivider()
                NavigationLink { NotificationSettingsView().circleBack() } label: {
                    CardLinkRow(icon: "bell.badge", tint: .red, title: "Choose notifications", detail: summary)
                }
                .buttonStyle(.plain)
            } else {
                FactRow(label: "Reminders", value: model.data.profile.remindersOn ? "On" : "Off")
                Text("Your boss turns these on. You get your first job for tomorrow at 7 PM the night before.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationDestination(isPresented: $openScreen) { NotificationSettingsView().circleBack() }
        .task {
            permission = await LocalReminderScheduler.shared.permission()
            if ScreenshotMode.shot == "notificationSettings" {
                // Open without the push animation, so the screenshot never catches it mid-slide.
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { openScreen = true }
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { permission = await LocalReminderScheduler.shared.permission() } }
        }
    }
}

/// "Notifications on this phone", and what to do when the phone has them turned off for the app.
private struct NotificationMasterToggle: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Binding var permission: PhonePermission

    var body: some View {
        Toggle(isOn: Binding(get: { model.data.profile.remindersOn }, set: { turn($0) })) {
            Text("Notifications on this phone").font(.title3.weight(.semibold))
        }
        if permission == .denied && model.data.profile.remindersOn {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "bell.slash.fill").foregroundStyle(Look.stormText)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.blockedTitle).font(.subheadline.weight(.semibold))
                    Text("Nothing can show until you allow notifications for Ridgeline Ops.").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            SecondaryActionButton(title: "Open Settings", icon: "gearshape") { openPhoneSettings() }
        } else if permission == .notAsked && model.data.profile.remindersOn {
            Text("Your phone asks once whether Ridgeline Ops may send notifications.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    #if os(iOS)
    static let blockedTitle = "Turned off in iPhone Settings"
    #else
    static let blockedTitle = "Turned off in System Settings"
    #endif

    private func openPhoneSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") { openURL(url) }
        #endif
    }

    private func turn(_ on: Bool) {
        model.data.profile.remindersEnabled = on
        model.save()
        guard on else { return }
        Task {
            _ = await LocalReminderScheduler.shared.requestPermission()
            permission = await LocalReminderScheduler.shared.permission()
            LocalReminderScheduler.shared.refresh(model.data, after: .zero)
            if let shared = ActivityCenter.shared.model { await ActivityCenter.shared.check(shared) }
        }
    }
}

/// Settings, Notifications: what this phone tells the owner about, by kind.
struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: PhonePermission = .notAsked

    private var on: Bool { model.data.profile.remindersOn }

    private func setting(_ keyPath: WritableKeyPath<NotificationSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.data.notificationSettings[keyPath: keyPath] },
                set: { model.data.notificationSettings[keyPath: keyPath] = $0; model.save() })
    }

    /// A time of day kept as minutes after midnight, for a time picker.
    private func time(_ keyPath: WritableKeyPath<NotificationSettings, Int>) -> Binding<Date> {
        Binding(get: {
            let m = model.data.notificationSettings[keyPath: keyPath]
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            model.data.notificationSettings[keyPath: keyPath] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            model.save()
        })
    }

    var body: some View {
        AppPage(title: "Notifications", icon: "bell.badge.fill") {
            CardGroup(footer: "Notifications are made on this phone. The app checks when you open it, every few minutes while it is open, and in the background when iOS allows it.") {
                NotificationMasterToggle(permission: $permission)
            }
            weather
            clients
            work
            quietHours
        }
        .task { permission = await LocalReminderScheduler.shared.permission() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { Task { permission = await LocalReminderScheduler.shared.permission() } }
        }
    }

    private var weather: some View {
        CardGroup(title: "Weather", footer: "From the National Weather Service for your yard location.") {
            SettingToggle(title: "Storm, ice and wind alerts", detail: "Winter storm, ice storm, blizzard and wind warnings for the yard.",
                          isOn: setting(\.weatherAlerts))
            RowDivider()
            SettingToggle(title: "Snow expected over your triggers", detail: "For example: about 4 in. in the next 24 hours, 12 of 18 sites over their trigger.",
                          isOn: setting(\.snowOverTriggers))
            RowDivider()
            SettingToggle(title: "Freeze warning for salting", detail: "Below freezing with snow or ice coming, so wet pavement can turn to ice.",
                          isOn: setting(\.freezeWarning))
            RowDivider()
            SettingToggle(title: "Morning outlook", detail: "Snow, low temperature and sites over their trigger, every morning.",
                          isOn: setting(\.morningOutlook))
            if model.data.notificationSettings.morningOutlook {
                DatePicker("Time", selection: time(\.morningOutlookMinutes), displayedComponents: .hourAndMinute)
                    .font(.title3)
            }
            if model.data.depot == nil {
                Text("Set your yard location in Settings first, so the forecast is for the right place.")
                    .font(.footnote).foregroundStyle(Look.stormText)
            }
        }
        .disabled(!on)
        .opacity(on ? 1 : 0.5)
    }

    private var clients: some View {
        CardGroup(title: "Clients", footer: "From your client tracker. Tip, coffee and review buttons open other apps, so you hear that a client tapped one, not whether they paid or posted.") {
            SettingToggle(title: "Notes for the crew", detail: "\u{201C}Pat Miller \u{00B7} 14 Elm Ave left your crew a note\u{201D}",
                          isOn: setting(\.clientNotes))
            RowDivider()
            SettingToggle(title: "Tip the driver and Send a coffee", detail: "When a client taps either button on their tracker.",
                          isOn: setting(\.clientTips))
            RowDivider()
            SettingToggle(title: "Leave a review", detail: "When a client taps the review button.", isOn: setting(\.clientReviews))
            RowDivider()
            SettingToggle(title: "Service requests", detail: "A client asks for service, or to skip a storm.", isOn: setting(\.clientRequests))
            if !model.serverConfigured && ScreenshotMode.shot == nil {
                Text("Client pages are not available yet, so there is nothing to hear about. Check your connection, or your server in Settings.")
                    .font(.footnote).foregroundStyle(Look.stormText)
            }
        }
        .disabled(!on)
        .opacity(on ? 1 : 0.5)
    }

    private var work: some View {
        CardGroup(title: "Work") {
            SettingToggle(title: "Tomorrow's first job", detail: "At 7 PM the night before.", isOn: setting(\.tomorrowsJobs))
            RowDivider()
            SettingToggle(title: "Overdue invoices", detail: "At 9 AM the day after an invoice is due.", isOn: setting(\.overdueInvoices))
        }
        .disabled(!on)
        .opacity(on ? 1 : 0.5)
    }

    private var quietHours: some View {
        CardGroup(title: "Quiet hours", footer: "Client and weather alerts wait until quiet hours end. Reminders at a time you picked still arrive.") {
            SettingToggle(title: "Quiet hours", detail: model.data.notificationSettings.quietHoursOn
                          ? "\(NotificationQuietHours.clockText(model.data.notificationSettings.quietStartMinutes)) to \(NotificationQuietHours.clockText(model.data.notificationSettings.quietEndMinutes))"
                          : "Off", isOn: setting(\.quietHoursOn))
            if model.data.notificationSettings.quietHoursOn {
                DatePicker("From", selection: time(\.quietStartMinutes), displayedComponents: .hourAndMinute).font(.title3)
                DatePicker("To", selection: time(\.quietEndMinutes), displayedComponents: .hourAndMinute).font(.title3)
            }
        }
        .disabled(!on)
        .opacity(on ? 1 : 0.5)
    }
}

/// A switch with a title and one line of explanation under it.
private struct SettingToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
