#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Ridgeline Ops Pro, phase 6 screens: Settings > Automatic emails, the service report review queue, the per-client switch
// and email log, and the "Show on client page" switch on each visit (RidgelineCore/CustomerNotices.swift has the rules).

/// The row in Settings, with the number of reports waiting for review.
struct CustomerNoticeSettingsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.data.isOwnerSession {
            let s = model.data.customerNotices
            CardGroup(title: "Client pages and emails") {
                NavigationLink { CustomerNoticeSettingsView().circleBack() } label: {
                    CardLinkRow(icon: "envelope.badge.fill", tint: .blue, title: "Automatic emails", detail: Self.summary(s),
                                badge: s.serviceReport && s.reportReview ? s.pendingReports : 0)
                }
                .buttonStyle(.plain)
            }
        }
    }

    static func summary(_ s: CustomerNoticeSettings) -> String {
        let on = [(s.onMyWay, "On my way"), (s.serviceReport, "Service reports"), (s.paymentReminders, "Payment reminders")].filter { $0.0 }.map { $0.1 }
        let photos = s.sharePhotos ? "Photos on client pages" : "No photos on client pages"
        return on.isEmpty ? "Off \u{00B7} \(photos)" : "\(on.joined(separator: ", ")) \u{00B7} \(photos)"
    }
}

/// Settings > Automatic emails: one switch per email, how reports go out, and photos on client pages.
struct CustomerNoticeSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var status: PortalNoticeStatus?
    @State private var changed = false

    private var s: CustomerNoticeSettings { model.data.customerNotices }

    private func binding(_ key: WritableKeyPath<CustomerNoticeSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.data.customerNotices[keyPath: key] },
                set: { model.data.customerNotices[keyPath: key] = $0; model.save(); changed = true })
    }

    var body: some View {
        AppPage(title: "Automatic emails", icon: "envelope.badge.fill", clearTabBar: false) {
            statusCard
            CardGroup(title: "Emails to clients",
                      footer: "Sent by email from the Ridgeline Ops server, also while your phone is closed. Each one goes once, to clients who agreed to email, with a one-click unsubscribe link. Texts from your own phone stay as they are.") {
                NoticeToggleRow(icon: "car.fill", tint: .blue, title: "On my way",
                                detail: "When the stop becomes next in Drive mode, or the truck's live times say so. Once per storm or day, with the live tracker link.",
                                isOn: binding(\.onMyWay))
                RowDivider()
                NoticeToggleRow(icon: "doc.text.image.fill", tint: .green, title: "Service report",
                                detail: "After Done: time, services, snow depth, materials, verified weather, crew first names and photos, with a link to their history.",
                                isOn: binding(\.serviceReport))
                if s.serviceReport {
                    PillChoice(options: [(true, "Review first", "checkmark.circle"), (false, "Send at once", "paperplane")], selection: binding(\.reportReview))
                    Text(s.reportReview ? "Reports wait for you under Reports to review. Send them one by one or all at once."
                                        : "Each report goes about 20 minutes after Done, or as soon as the weather is in.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                RowDivider()
                NoticeToggleRow(icon: "calendar.badge.clock", tint: .orange, title: "Payment reminders",
                                detail: "3 days before the due date, on the day, then 7, 14 and 30 days late, in the daytime. Never for paid invoices, and for saved-card invoices only after the charge was tried.",
                                isOn: binding(\.paymentReminders))
            }
            if s.serviceReport && s.reportReview {
                CardGroup {
                    NavigationLink { ServiceReportQueueView().circleBack() } label: {
                        CardLinkRow(icon: "tray.full.fill", tint: .green, title: "Reports to review",
                                    detail: s.pendingReports == 0 ? "Nothing waiting" : "\(s.pendingReports) waiting to send", badge: s.pendingReports)
                    }
                    .buttonStyle(.plain)
                }
            }
            CardGroup(title: "Client pages",
                      footer: "Each client's private page shows their last 10 visits, open quotes, invoices with a PDF and Pay button, and their requests. Photos are made smaller and lose their location before upload. To hide one visit, turn off Show on client page on the Proof screen.") {
                NoticeToggleRow(icon: "photo.on.rectangle.angled", tint: .purple, title: "Show photos on client pages",
                                detail: "Before and after photos only. Never damage or gate photos.", isOn: binding(\.sharePhotos))
            }
            audienceCard
        }
        .task {
            guard ScreenshotMode.shot == nil else { status = PortalNoticeStatus(emailReady: true, contacts: 4, pendingReports: s.pendingReports, sentToday: 12, dailyCap: 500); return }
            status = await model.customerNoticeStatus()
        }
        .onDisappear {
            guard changed else { return }
            Task { await model.syncCustomerNotices(force: true) }
        }
    }

    @ViewBuilder private var statusCard: some View {
        let ready = status?.emailReady == true
        let any = s.anyEmailOn
        Card {
            HStack(spacing: 12) {
                IconTile(icon: ready ? "checkmark.seal.fill" : "envelope.open", tint: ready ? .green : .secondary, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status == nil ? "Checking the server" : (ready ? (any ? "Sending is on" : "Ready to send") : "Email is not set up on the server"))
                        .font(.title3.weight(.semibold))
                    Text(statusDetail).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var statusDetail: String {
        guard let status else { return model.serverConfigured ? "One moment." : "Client pages need the server (Settings, Driving and server)." }
        guard status.emailReady else { return "Ask whoever runs your server to set the email keys (see the server's README)." }
        return "\(status.sentToday) of \(status.dailyCap) emails used today \u{00B7} \(status.contacts) client\(status.contacts == 1 ? "" : "s") can get them"
    }

    @ViewBuilder private var audienceCard: some View {
        let clients = model.data.customers.filter { !$0.isLead && $0.optedOutAt == nil }
        let unsubscribed = clients.filter { $0.emailsStoppedAt != nil }.count
        let can = clients.filter(CustomerNotices.canEmail).count
        let noConsent = clients.filter { ContactValidation.isValidEmail($0.email) && !$0.emailConsent && !$0.autoEmailsOff && $0.emailsStoppedAt == nil }.count
        let off = clients.filter(\.autoEmailsOff).count
        CardGroup(title: "Who gets them", footer: "Record a client's consent on their page (Contact and messages). Switch one client off on their page too.") {
            FactRow(label: "Can get automatic emails", value: "\(can)", valueColor: can > 0 ? Look.good : .primary)
            RowDivider()
            FactRow(label: "Have an email, no consent yet", value: "\(noConsent)", valueColor: noConsent > 0 ? Look.stormText : .primary)
            RowDivider()
            FactRow(label: "Switched off by you", value: "\(off)")
            if unsubscribed > 0 {
                RowDivider()
                FactRow(label: "Unsubscribed (pages stay open)", value: "\(unsubscribed)")
            }
        }
    }
}

/// A big switch row: icon, title, one line of what it does. Easy to hit with a thumb.
struct NoticeToggleRow: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(icon: icon, tint: tint, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold))
                    Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Service reports waiting for the office: look, then Send or Skip each, or Send all.
struct ServiceReportQueueView: View {
    @Environment(AppModel.self) private var model
    @State private var reports: [PortalPendingReport] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var note: String?
    @State private var offline = false

    var body: some View {
        let rows = model.data.reportRows(reports)
        AppPage(title: "Reports to review", icon: "tray.full.fill", clearTabBar: false) {
            if !loaded {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
            } else if offline {
                EmptyCard(icon: "wifi.slash", title: "Could not load the reports", message: "Check your connection and pull down to try again.")
            } else if rows.isEmpty {
                EmptyCard(icon: "tray", title: "Nothing waiting", message: "After each visit its report shows up here, ready to send to the client.")
            } else {
                Text("\(rows.count) report\(rows.count == 1 ? "" : "s") waiting. Each goes once, to the client's email, with a link to their page.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                PrimaryActionButton(title: busy ? "Sending..." : "Send all \(rows.count)", icon: "paperplane.fill") { send(ids: [], all: true) }
                    .disabled(busy)
                ForEach(rows) { row in reportCard(row) }
            }
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func reportCard(_ row: CustomerNoticeReportRow) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(icon: "house.fill", tint: .green, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.clientName).font(.title3.weight(.semibold)).lineLimit(1)
                        Text(row.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.when).font(.subheadline.weight(.semibold))
                    Text(row.detail).font(.footnote).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    SecondaryActionButton(title: "Skip", icon: "xmark") { skip(row.id) }
                    PrimaryActionButton(title: "Send", icon: "paperplane.fill") { send(ids: [row.id], all: false) }
                }
                .disabled(busy)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func load() async {
        if ScreenshotMode.shot != nil { reports = CustomerNoticeSamples.reports(model.data); loaded = true; return }
        if let list = await model.pendingServiceReports() { reports = list; offline = false } else { offline = true }
        loaded = true
    }

    private func send(ids: [String], all: Bool) {
        busy = true
        Task {
            note = await model.sendServiceReports(ids: ids, all: all)
            await load()
            busy = false
        }
    }

    private func skip(_ id: String) {
        busy = true
        Task {
            note = await model.skipServiceReports(ids: [id])
            await load()
            busy = false
        }
    }
}

/// On a client's page: their automatic emails switch and what went out.
struct ClientAutoEmailsCard: View {
    @Environment(AppModel.self) private var model
    let customerID: UUID

    var body: some View {
        if model.data.isOwnerSession, let i = model.data.customers.firstIndex(where: { $0.id == customerID }) {
            let s = model.data.customerNotices
            let log = model.data.noticeLog(forCustomer: customerID)
            if s.anyEmailOn || !log.isEmpty {
                let c = model.data.customers[i]
                CardGroup(title: "Automatic emails",
                          footer: CustomerNotices.blocker(c, settings: s) ?? "On my way, service reports and payment reminders, as turned on in Settings.") {
                    Toggle("Send automatic emails", isOn: Binding(get: { !model.data.customers[i].autoEmailsOff },
                                                                  set: { model.data.customers[i].autoEmailsOff = !$0; model.save()
                                                                         Task { await model.syncCustomerNotices(force: true) } }))
                        .font(.title3.weight(.semibold))
                    ForEach(log.prefix(8)) { e in
                        RowDivider()
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: e.isProblem ? "exclamationmark.circle.fill" : (e.status == "sent" ? "envelope.fill" : "clock"))
                                .foregroundStyle(e.isProblem ? Look.stormText : (e.status == "sent" ? Look.good : Color.secondary))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.title).font(.callout.weight(.semibold))
                                Text(e.at.formatted(date: .abbreviated, time: .shortened) + (e.invoice.map { " \u{00B7} \($0)" } ?? ""))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

/// On each visit of the Proof screen: whether the client page (and the report) shows it.
struct VisitPortalToggle: View {
    @Environment(AppModel.self) private var model
    let visitID: UUID

    var body: some View {
        if model.data.isOwnerSession {
            Toggle(isOn: Binding(get: { !model.data.isVisitHiddenOnPortal(visitID) },
                                 set: { model.data.setVisitHiddenOnPortal(visitID, hidden: !$0); model.save()
                                        Task { await model.syncCustomerNotices(force: true) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show on client page").font(.callout.weight(.semibold))
                    Text("With its photos, if photos are on. Off also stops its report.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Screenshots

enum CustomerNoticeSamples {
    static let shots: Set<String> = ["noticeSettings", "reportQueue"]

    /// Email consent for most sample clients, the switches on, reports waiting and a few lines in the log.
    static func add(_ d: inout AppData) {
        d.ensurePortalLinks(now: Date())
        for i in d.customers.indices where i % 3 != 2 {
            if d.customers[i].email.isEmpty { d.customers[i].email = "\(d.customers[i].name.lowercased().filter(\.isLetter))@example.com" }
            d.customers[i].emailConsent = true
        }
        if let last = d.customers.indices.last { d.customers[last].autoEmailsOff = true }
        d.customerNotices.onMyWay = true
        d.customerNotices.serviceReport = true
        d.customerNotices.reportReview = true
        d.customerNotices.paymentReminders = true
        d.customerNotices.pendingReports = 3
    }

    static func reports(_ d: AppData) -> [PortalPendingReport] {
        let services = [["Plow driveway", "Shovel walks", "Salt"], ["Plow lot", "Salt walkways"], ["Plow driveway"]]
        let times = ["Tue, Dec 8 6:42 AM", "Tue, Dec 8 7:10 AM", "Tue, Dec 8 7:38 AM"]
        return d.portalLinks.prefix(3).enumerated().map { i, link in
            PortalPendingReport(id: "sample-\(i)", token: link.token, visit: UUID().uuidString.lowercased(),
                                label: d.sites.first { $0.id == link.siteID }?.address ?? "", readyAt: "", when: times[i % 3],
                                services: services[i % 3], photos: i == 2 ? 1 : 2, weather: i != 1)
        }
    }
}
#endif
