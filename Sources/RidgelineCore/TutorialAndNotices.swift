import Foundation

public struct TutorialStep: Equatable, Identifiable, Sendable {
    public let id: String
    /// An SF Symbol name.
    public let icon: String
    public let title: String
    public let body: String
}

/// The short walkthrough after sign-in. Owners and employees see different ones.
public enum Tutorials {
    public static func steps(for role: SessionRole) -> [TutorialStep] {
        switch role {
        case .owner:
            return [
                TutorialStep(id: "route", icon: "map.fill", title: "Your route, planned for you",
                             body: "Today's jobs appear on the map on Home. Tap Plan route and they are put in the fastest order by drive time, using Apple Maps."),
                TutorialStep(id: "clients", icon: "person.crop.circle.badge.plus", title: "Add clients and jobs",
                             body: "Use New Client and New Job on Home. Clients can also ask for service from their own private page, and it lands in Requests."),
                TutorialStep(id: "team", icon: "person.2.fill", title: "Build your team",
                             body: "Open the menu, choose Business, then Team. Add people, give each a username and password and a role, and choose what they can see. Solo includes \(TeamRules.employeeLimit(for: .solo)) employee, Pro up to \(TeamRules.employeeLimit(for: .pro)) and Max up to \(TeamRules.employeeLimit(for: .max))."),
                TutorialStep(id: "trial", icon: "gift.fill", title: "\(Pricing.trialDays) days free",
                             body: "Everything is unlocked for \(Pricing.trialDays) days. Pick Solo, Pro or Max before the trial ends. You pay for the plan. Your employees never pay."),
            ]
        case .employee:
            return [
                TutorialStep(id: "today", icon: "map.fill", title: "Your jobs for today",
                             body: "Home shows the jobs your boss gave you, on a map and in the order to drive them."),
                TutorialStep(id: "work", icon: "checkmark.circle.fill", title: "Log your work",
                             body: "Clock in, mark a job done and add photos. Your boss sees it right away."),
                TutorialStep(id: "free", icon: "heart.fill", title: "Free for you",
                             body: "Your boss pays for the plan. You never pay. What you can see and do was set by your boss."),
            ]
        }
    }
}

public struct AppNotification: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case request, invoice, job, trial, team, client, weather }
    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    /// For client activity: the client to open.
    public var customerID: UUID?
    /// For client activity and weather: when it happened. Newer than the last look counts on the badge.
    public var at: Date?

    public init(id: String, kind: Kind, title: String, detail: String, customerID: UUID? = nil, at: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.customerID = customerID
        self.at = at
    }
}

public enum Notifications {
    /// How many days client activity and weather stay in the list.
    public static let activityDays = 7
    public static let maxActivity = 8

    /// Things that need a look, for this person, with recent client activity and weather first. Only what they are allowed to see.
    public static func items(for data: AppData, now: Date, calendar: Calendar = .current) -> [AppNotification] {
        var out = activity(for: data, now: now, calendar: calendar)
        let todays = data.jobs(on: now, calendar: calendar).filter { !$0.isTask && $0.status.isOpen }
        if !todays.isEmpty {
            out.append(AppNotification(id: "jobs-today", kind: .job, title: "\(todays.count) job\(todays.count == 1 ? "" : "s") today",
                                       detail: "Open Home to see them on the map."))
        }
        if data.can(.answerRequests) {
            let pending = data.serviceRequests.filter { $0.status == .pending && $0.kind != .thanks }.count
            if pending > 0 {
                out.append(AppNotification(id: "requests", kind: .request, title: "\(pending) client request\(pending == 1 ? "" : "s")",
                                           detail: "Waiting for your answer."))
            }
            let kind = data.serviceRequests.filter { $0.status == .pending && $0.kind == .thanks }.count
            if kind > 0 {
                out.append(AppNotification(id: "thanks", kind: .request, title: "\(kind) kind message\(kind == 1 ? "" : "s") for the driver",
                                           detail: "Clients said thanks. Open Requests to read them."))
            }
        }
        if data.can(.viewRevenue) {
            let overdue = data.invoices.filter { !$0.isVoid && $0.sentAt != nil && $0.status(now: now) == .overdue }.count
            if overdue > 0 {
                out.append(AppNotification(id: "overdue", kind: .invoice, title: "\(overdue) overdue invoice\(overdue == 1 ? "" : "s")",
                                           detail: "Past their due date."))
            }
            let drafts = data.invoices.filter { $0.status(now: now) == .draft }.count
            if drafts > 0 {
                out.append(AppNotification(id: "drafts", kind: .invoice, title: "\(drafts) draft invoice\(drafts == 1 ? "" : "s")",
                                           detail: "Look them over and send."))
            }
        }
        if data.isOwnerSession {
            if case .trial(let days) = data.subscription.state(now: now), days <= 3 {
                out.append(AppNotification(id: "trial", kind: .trial, title: "Free trial ends in \(days) day\(days == 1 ? "" : "s")",
                                           detail: "Pick Pro or Max to keep going."))
            }
            let waiting = data.team.filter { $0.status == .invited }.count
            if waiting > 0 {
                out.append(AppNotification(id: "invited", kind: .team, title: "\(waiting) \(waiting == 1 ? "person has" : "people have") not signed in yet",
                                           detail: "Give each their username and password."))
            }
        }
        return out
    }

    /// Recent client activity (for someone who may answer requests) and weather, newest first:
    /// "Pat Miller · 14 Elm Ave" / "Tapped Tip the driver on your tracker. 9:12 AM".
    static func activity(for data: AppData, now: Date, calendar: Calendar) -> [AppNotification] {
        let cutoff = now.addingTimeInterval(-Double(activityDays) * 86_400)
        let clients = data.can(.answerRequests)
        let recent = data.activity.feed.filter { $0.at >= cutoff && $0.at <= now.addingTimeInterval(3600) && (clients || !$0.isClient) }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        return recent.prefix(maxActivity).map { item in
            AppNotification(id: item.id, kind: item.isClient ? .client : .weather, title: item.title,
                            detail: "\(item.body) \(when(item.at, now: now, calendar: calendar))", customerID: item.customerID, at: item.at)
        }
    }

    /// "9:12 AM" today, "Yesterday 9:12 AM", or "Mon 9:12 AM".
    static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "h:mm a"
        let clock = f.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return clock }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return "Yesterday \(clock)" }
        f.dateFormat = "EEE"
        return "\(f.string(from: date)) \(clock)"
    }

    /// The number on the Notifications button: everything that needs a look, plus activity newer than the last time the
    /// list was opened.
    public static func badgeCount(for data: AppData, now: Date, calendar: Calendar = .current) -> Int {
        items(for: data, now: now, calendar: calendar).filter { n in
            guard let at = n.at else { return true }
            return at > (data.activity.seenAt ?? .distantPast)
        }.count
    }
}

/// Money in and out for the Revenue screen.
public struct RevenueSummary: Equatable, Sendable {
    public let paidThisMonth: Money
    public let invoicedThisMonth: Money
    public let outstanding: Money
    public let overdueCount: Int

    public static func compute(for data: AppData, now: Date, calendar: Calendar = .current) -> RevenueSummary {
        var paid = Money.zero, invoiced = Money.zero, outstanding = Money.zero, overdue = 0
        for inv in data.invoices where !inv.isVoid {
            for p in inv.payments where calendar.isDate(p.date, equalTo: now, toGranularity: .month) { paid = paid + p.amount }
            guard inv.sentAt != nil else { continue }
            if calendar.isDate(inv.issueDate, equalTo: now, toGranularity: .month) { invoiced = invoiced + inv.total }
            outstanding = outstanding + inv.balance
            if inv.status(now: now) == .overdue { overdue += 1 }
        }
        return RevenueSummary(paidThisMonth: paid, invoicedThisMonth: invoiced, outstanding: outstanding, overdueCount: overdue)
    }
}
