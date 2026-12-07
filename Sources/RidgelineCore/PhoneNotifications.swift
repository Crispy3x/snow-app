import Foundation

// Notifications the owner's phone shows on its own: client activity from the tracker (a note, a tap on Tip the driver,
// Send a coffee or Leave a review, a service request) and weather (National Weather Service alerts for the yard, snow over
// the clients' triggers, a freeze heads-up for salting). Everything here is pure: the app fetches the events and the
// forecast, these functions decide what to say and whether to say it, and the app makes the notifications on the device.
//
// No push service yet: the app checks when it opens, every few minutes while open, and with iOS background app refresh
// (ActivityNotifier.swift). Push would replace the polling later (server/README.md, "How the phone hears about it").

// MARK: - Settings

/// What the owner wants to hear about, in Settings, Notifications. The master switch is `BusinessProfile.remindersOn`
/// ("Notifications on this phone"); these pick the kinds. Older saved files lack it, so every field has a default.
public struct NotificationSettings: Equatable, Codable, Sendable {
    // Weather
    /// Winter storm, ice and wind alerts from the National Weather Service for the yard location.
    public var weatherAlerts = true
    /// "Snow expected over your triggers": the forecast reaches clients' trigger depths.
    public var snowOverTriggers = true
    /// A morning outlook at `morningOutlookMinutes` (minutes after midnight). Off until turned on.
    public var morningOutlook = false
    public var morningOutlookMinutes = 5 * 60
    /// Below freezing with snow or ice in the forecast: plan salt.
    public var freezeWarning = true
    // Clients
    public var clientNotes = true
    /// Tip the driver and Send a coffee.
    public var clientTips = true
    public var clientReviews = true
    public var clientRequests = true
    // Work (the reminders that were there before)
    public var tomorrowsJobs = true
    public var overdueInvoices = true
    // Quiet hours: client and weather alerts wait until they end. Reminders at a time the owner picked still come.
    public var quietHoursOn = false
    public var quietStartMinutes = 22 * 60
    public var quietEndMinutes = 6 * 60

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotificationSettings()
        func bool(_ k: CodingKeys, _ fallback: Bool) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: k) ?? fallback }
        func minutes(_ k: CodingKeys, _ fallback: Int) throws -> Int {
            let v = try c.decodeIfPresent(Int.self, forKey: k) ?? fallback
            return (0..<1440).contains(v) ? v : fallback
        }
        weatherAlerts = try bool(.weatherAlerts, d.weatherAlerts)
        snowOverTriggers = try bool(.snowOverTriggers, d.snowOverTriggers)
        morningOutlook = try bool(.morningOutlook, d.morningOutlook)
        morningOutlookMinutes = try minutes(.morningOutlookMinutes, d.morningOutlookMinutes)
        freezeWarning = try bool(.freezeWarning, d.freezeWarning)
        clientNotes = try bool(.clientNotes, d.clientNotes)
        clientTips = try bool(.clientTips, d.clientTips)
        clientReviews = try bool(.clientReviews, d.clientReviews)
        clientRequests = try bool(.clientRequests, d.clientRequests)
        tomorrowsJobs = try bool(.tomorrowsJobs, d.tomorrowsJobs)
        overdueInvoices = try bool(.overdueInvoices, d.overdueInvoices)
        quietHoursOn = try bool(.quietHoursOn, d.quietHoursOn)
        quietStartMinutes = try minutes(.quietStartMinutes, d.quietStartMinutes)
        quietEndMinutes = try minutes(.quietEndMinutes, d.quietEndMinutes)
    }

    /// Whether this kind of item may become a notification.
    public func allows(_ kind: ActivityItem.Kind) -> Bool {
        switch kind {
        case .note: return clientNotes
        case .tip, .coffee: return clientTips
        case .review: return clientReviews
        case .request: return clientRequests
        case .weatherAlert: return weatherAlerts
        case .snow: return snowOverTriggers
        case .freeze: return freezeWarning
        }
    }

    /// True when any weather kind is on, so the app needs to look at the forecast in the background.
    public var wantsWeather: Bool { weatherAlerts || snowOverTriggers || morningOutlook || freezeWarning }
    /// True when any client kind is on.
    public var wantsClients: Bool { clientNotes || clientTips || clientReviews || clientRequests }
}

// MARK: - Quiet hours

public enum NotificationQuietHours {
    /// True when `minute` (minutes after midnight) is inside start..<end. The window may cross midnight (22:00 to 6:00).
    /// The same start and end means no quiet hours.
    public static func contains(minute: Int, start: Int, end: Int) -> Bool {
        guard start != end else { return false }
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }

    /// When an alert that came in at `now` may show: right away, or when quiet hours end.
    public static func deliveryDate(settings: NotificationSettings, now: Date, calendar: Calendar = .current) -> Date {
        guard settings.quietHoursOn else { return now }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        guard contains(minute: minute, start: settings.quietStartMinutes, end: settings.quietEndMinutes) else { return now }
        let end = settings.quietEndMinutes
        guard let today = calendar.date(bySettingHour: end / 60, minute: end % 60, second: 0, of: now) else { return now }
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? now
    }

    /// "10:00 PM" for minutes after midnight.
    public static func clockText(_ minutes: Int) -> String {
        let h = (minutes / 60) % 24, m = minutes % 60
        let hour12 = h % 12 == 0 ? 12 : h % 12
        return "\(hour12):\(m < 10 ? "0" : "")\(m) \(h < 12 ? "AM" : "PM")"
    }
}

// MARK: - The feed

/// One thing that happened, kept on the device for the in-app Notifications list and so nothing is announced twice.
public struct ActivityItem: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case note, tip, coffee, review, request, weatherAlert, snow, freeze
    }
    /// Stable: "client.<server event id>", "weather.alert.<alert id>", "weather.snow.<day>", "weather.freeze.<day>".
    public var id: String
    public var kind: Kind
    public var at: Date
    /// For clients "Pat Miller · 14 Elm Ave"; for weather the headline.
    public var title: String
    public var body: String
    /// The client to open when it is tapped. Nil for weather and for a page the app no longer knows.
    public var customerID: UUID?

    public init(id: String, kind: Kind, at: Date, title: String, body: String, customerID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.at = at
        self.title = title
        self.body = body
        self.customerID = customerID
    }

    private enum CodingKeys: String, CodingKey { case id, kind, at, title, body, customerID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        // A kind from a newer version of the app reads as a note rather than making the whole file unreadable.
        kind = Kind(rawValue: (try? c.decode(String.self, forKey: .kind)) ?? "") ?? .note
        at = try c.decode(Date.self, forKey: .at)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        customerID = try c.decodeIfPresent(UUID.self, forKey: .customerID)
    }

    public var isClient: Bool {
        switch kind {
        case .note, .tip, .coffee, .review, .request: return true
        case .weatherAlert, .snow, .freeze: return false
        }
    }

    /// The whole thing as one sentence: "Pat Miller · 14 Elm Ave tapped Tip the driver on your tracker."
    public var sentence: String {
        guard isClient, let first = body.first else { return title.isEmpty ? body : "\(title): \(body)" }
        return "\(title) \(first.lowercased())\(body.dropFirst())"
    }
}

/// The feed and where the server's event list was read up to. Saved with the data.
public struct ActivityState: Equatable, Codable, Sendable {
    public var feed: [ActivityItem] = []
    /// The server's cursor after the last fetch. Nil until the first one.
    public var clientEventCursor: Int?
    /// When the owner last opened the Notifications list: newer items count on the badge.
    public var seenAt: Date?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        feed = (try? c.decodeIfPresent([ActivityItem].self, forKey: .feed)) ?? []
        clientEventCursor = try? c.decodeIfPresent(Int.self, forKey: .clientEventCursor)
        seenAt = try? c.decodeIfPresent(Date.self, forKey: .seenAt)
    }
}

public enum ActivityFeed {
    /// Kept as long as the server keeps events.
    public static let keepDays = 30
    public static let maxItems = 100
    /// Something older than this when the app first hears of it (the phone was off, or this is the first look) goes in the
    /// list but does not buzz the phone.
    public static let freshFor: TimeInterval = 6 * 3600

    /// Adds what is new to the feed (an id already there is skipped, so nothing is announced twice) and returns the new items
    /// that should become notifications: the master switch and that kind's switch are on, the item is fresh, and for client
    /// activity the person may see client requests.
    @discardableResult
    public static func add(_ items: [ActivityItem], to data: inout AppData, now: Date, freshFor: TimeInterval = ActivityFeed.freshFor) -> [ActivityItem] {
        var known = Set(data.activity.feed.map(\.id))
        var fresh: [ActivityItem] = []
        for item in items where !known.contains(item.id) {
            known.insert(item.id)
            data.activity.feed.append(item)
            if wantsNotification(item, data: data, now: now, freshFor: freshFor) { fresh.append(item) }
        }
        prune(&data, now: now)
        return fresh
    }

    public static func wantsNotification(_ item: ActivityItem, data: AppData, now: Date, freshFor: TimeInterval = ActivityFeed.freshFor) -> Bool {
        guard data.profile.remindersOn, data.session != nil, data.notificationSettings.allows(item.kind) else { return false }
        if item.isClient && !data.can(.answerRequests) { return false }
        return now.timeIntervalSince(item.at) <= freshFor
    }

    /// Newest first, nothing older than `keepDays`, at most `maxItems`.
    public static func prune(_ data: inout AppData, now: Date) {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        let kept = data.activity.feed.filter { $0.at >= cutoff }.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
        data.activity.feed = Array(kept.prefix(maxItems))
    }
}

// MARK: - Client activity from the tracker

/// One event from GET /v1/portal/events. The server knows only the page token, never the client's name.
public struct TrackerEvent: Equatable, Codable, Sendable {
    public var id: String
    public var seq: Int
    public var token: String
    /// note, tip, coffee, review or request.
    public var kind: String
    /// ISO 8601, as the server wrote it.
    public var at: String
    /// The note, or the note sent with a request (at most 140 characters).
    public var text: String?
    /// For a request: service, urgent or skip.
    public var request: String?

    public init(id: String, seq: Int, token: String, kind: String, at: String, text: String? = nil, request: String? = nil) {
        self.id = id
        self.seq = seq
        self.token = token
        self.kind = kind
        self.at = at
        self.text = text
        self.request = request
    }
}

public struct TrackerEventPage: Equatable, Decodable, Sendable {
    public var events: [TrackerEvent]
    public var cursor: Int
    public var more: Bool?

    public init(events: [TrackerEvent], cursor: Int, more: Bool? = nil) {
        self.events = events
        self.cursor = cursor
        self.more = more
    }
}

public enum ClientActivity {
    public static let maxNoteChars = 140

    /// "Pat Miller · 14 Elm Ave" from the app's own records, and the client to open. A page the app no longer knows reads
    /// "A client".
    public static func who(token: String, data: AppData) -> (label: String, customerID: UUID?) {
        guard let link = data.portalLinks.first(where: { $0.token == token }),
              let site = data.sites.first(where: { $0.id == link.siteID }) else { return ("A client", nil) }
        let customer = data.customers.first { $0.id == site.customerID }
        let name = customer?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = site.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [name, address].filter { !$0.isEmpty }
        return (parts.isEmpty ? "A client" : parts.joined(separator: " · "), customer?.id)
    }

    /// What they did, honestly: a tap on a button that links out is only a tap.
    public static func wording(kind: ActivityItem.Kind, text: String?, request: String?) -> String {
        let note = text.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNoteChars)) } ?? ""
        let quoted = note.isEmpty ? "" : ": \u{201C}\(note)\u{201D}"
        switch kind {
        case .tip: return "Tapped Tip the driver on your tracker."
        case .coffee: return "Tapped Send a coffee on your tracker."
        case .review: return "Tapped Leave a review on your tracker."
        case .note: return note.isEmpty ? "Left your crew a note." : "Left your crew a note\(quoted)"
        case .request:
            let base: String
            switch request {
            case "urgent": base = "Asked for service: needs to get out soon"
            case "skip": base = "Asked you to skip this storm"
            default: base = "Asked for service"
            }
            return note.isEmpty ? base + "." : base + quoted
        case .weatherAlert, .snow, .freeze: return note
        }
    }

    /// The feed item for one server event, or nil for a kind this version does not know.
    public static func item(for event: TrackerEvent, data: AppData) -> ActivityItem? {
        let kind: ActivityItem.Kind
        switch event.kind {
        case "note": kind = .note
        case "tip": kind = .tip
        case "coffee": kind = .coffee
        case "review": kind = .review
        case "request": kind = .request
        default: return nil
        }
        guard let at = NWSParsing.parseDate(event.at) else { return nil }
        let person = who(token: event.token, data: data)
        return ActivityItem(id: "client." + event.id, kind: kind, at: at, title: person.label,
                            body: wording(kind: kind, text: event.text, request: event.request), customerID: person.customerID)
    }

    /// Takes a page of events into the feed, moves the cursor on, and returns what to announce. On the very first look
    /// (no cursor yet) only the last hour buzzes; the rest just shows in the list.
    @discardableResult
    public static func ingest(_ page: TrackerEventPage, into data: inout AppData, now: Date) -> [ActivityItem] {
        let first = data.activity.clientEventCursor == nil
        let items = page.events.compactMap { item(for: $0, data: data) }
        let fresh = ActivityFeed.add(items, to: &data, now: now, freshFor: first ? 3600 : ActivityFeed.freshFor)
        data.activity.clientEventCursor = page.cursor
        return fresh
    }
}

// MARK: - Weather

/// A National Weather Service alert, as much as notifications need.
public struct WeatherAlertInfo: Equatable, Sendable {
    public var id: String
    public var event: String
    public var severity: String
    public var headline: String
    public var onset: Date?
    public var ends: Date?

    public init(id: String, event: String, severity: String, headline: String, onset: Date? = nil, ends: Date? = nil) {
        self.id = id
        self.event = event
        self.severity = severity
        self.headline = headline
        self.onset = onset
        self.ends = ends
    }

    public init(_ alert: WeatherAlert) {
        self.init(id: alert.id, event: alert.event, severity: alert.severity, headline: alert.headline, onset: alert.onset, ends: alert.ends)
    }

    /// The parsed winter alert has no id of its own, so one is made from the event and its start.
    public init(_ alert: WinterAlert) {
        let start = alert.onset.map { String(Int($0.timeIntervalSince1970)) } ?? "now"
        self.init(id: "\(alert.event)|\(start)", event: alert.event, severity: alert.severity, headline: alert.headline,
                  onset: alert.onset, ends: alert.ends)
    }
}

public enum WeatherNotifyRules {
    public enum AlertGroup: String, Sendable { case winter, ice, wind }

    /// Which alerts are worth a notification for a snow and landscaping business. Anything else (floods, heat, fire) is not.
    public static func group(forEvent event: String) -> AlertGroup? {
        let e = event.lowercased()
        if e.contains("ice") || e.contains("freez") || e.contains("sleet") { return .ice }
        if e.contains("wind chill") { return .winter }
        if e.contains("wind") { return .wind }
        for w in ["winter", "snow", "blizzard", "squall", "lake effect", "extreme cold", "cold weather"] where e.contains(w) { return .winter }
        return nil
    }

    /// Client sites (leads not counted) whose trigger the forecast reaches, and how many client sites there are.
    public static func sitesOverTrigger(data: AppData, inches: Double) -> (over: Int, total: Int) {
        let clientIDs = Set(data.customers.filter { !$0.isLead }.map(\.id))
        let sites = data.sites.filter { clientIDs.contains($0.customerID) }
        return (TriggerEvaluator.sitesToServe(sites: sites, inches: inches).count, sites.count)
    }

    /// "4", "3.5", "0.5": to the nearest half inch.
    public static func inchesText(_ inches: Double) -> String {
        let half = max(0.5, (inches * 2).rounded() / 2)
        return half == half.rounded() ? String(Int(half)) : String(format: "%.1f", half)
    }

    /// The weather items worth announcing from what the app just loaded: active alerts, snow over the triggers, and a
    /// freeze heads-up. Ids are stable (per alert, per day), so loading the same forecast again adds nothing new.
    /// - Parameters:
    ///   - forecast: the next 24 hours at the yard.
    ///   - iceInches: ice expected in the same window, when the weather screen has it.
    public static func items(alerts: [WeatherAlertInfo], forecast: WeatherWindowSummary?, iceInches: Double? = nil,
                             data: AppData, now: Date, calendar: Calendar = .current) -> [ActivityItem] {
        var out: [ActivityItem] = []
        let day = LocalReminderPlanner.dayKey(now, calendar)
        for a in alerts {
            guard group(forEvent: a.event) != nil else { continue }
            if let ends = a.ends, ends <= now { continue }
            let headline = a.headline.trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(ActivityItem(id: "weather.alert." + a.id, kind: .weatherAlert, at: now, title: a.event,
                                    body: String((headline.isEmpty ? a.event : headline).prefix(220))))
        }
        guard let f = forecast, f.snowfallInches.isFinite else { return out }
        let snow = max(0, f.snowfallInches)
        let counts = sitesOverTrigger(data: data, inches: snow)
        if snow >= 0.5, counts.over > 0 {
            let sites = counts.total == 1 ? "your 1 site is" : "\(counts.over) of \(counts.total) sites are"
            let body = "About \(inchesText(snow)) in. in the next 24 hours: \(sites) over their trigger."
            out.append(ActivityItem(id: "weather.snow." + day, kind: .snow, at: now, title: "Snow expected over your triggers", body: body))
        }
        let ice = max(0, iceInches ?? 0)
        if let low = f.minTemperatureF, low.isFinite, low <= 32, snow >= 0.1 || ice > 0 {
            let what = ice > 0 ? (snow >= 0.1 ? "snow and ice" : "ice") : "snow"
            let body = "Low of \(Int(low.rounded()))\u{00B0}F with \(what) in the next 24 hours, so wet pavement can freeze. Plan salt for walks and lots."
            out.append(ActivityItem(id: "weather.freeze." + day, kind: .freeze, at: now, title: "Freeze warning: plan salt", body: body))
        }
        return out
    }
}
