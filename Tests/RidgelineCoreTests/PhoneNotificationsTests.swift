import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

private final class EventsHTTP: HTTPClient, @unchecked Sendable {
    private(set) var requests: [URLRequest] = []
    var body = #"{"events":[{"id":"e1","seq":7,"token":"tok","kind":"tip","at":"2027-01-15T08:00:00.000Z","text":null,"request":null}],"cursor":7,"more":false}"#
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) { requests.append(request); return (Data(body.utf8), 200) }
}

final class PhoneNotificationsTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func at(_ h: Int, _ m: Int = 0, day: Int = 15) -> Date {
        utc.date(from: DateComponents(year: 2027, month: 1, day: day, hour: h, minute: m))!
    }

    func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// An owner with notifications on, Pat Miller at 14 Elm Ave (2 in trigger) and Lakeside Clinic (1 in), both with page links.
    func world() -> (AppData, pat: String, clinic: String, patID: UUID) {
        var d = AppData()
        d.profile.remindersEnabled = true
        d.session = AppSession(role: .owner, startedAt: now)
        d.subscription = Subscription(trialStart: nil, plan: .crew)
        let pat = Customer(name: "Pat Miller")
        let clinic = Customer(name: "Lakeside Clinic")
        let lead = Customer(name: "Maybe Later", isLead: true)
        d.customers = [pat, clinic, lead]
        d.sites = [Site(customerID: pat.id, address: "14 Elm Ave", triggerInches: 2),
                   Site(customerID: clinic.id, address: "100 Lake St", triggerInches: 1),
                   Site(customerID: lead.id, address: "9 Birch Ct", triggerInches: 0.5)]
        d.portalLinks = [PortalLink(siteID: d.sites[0].id, token: "patToken", createdAt: now),
                         PortalLink(siteID: d.sites[1].id, token: "clinicToken", createdAt: now)]
        return (d, "patToken", "clinicToken", pat.id)
    }

    // MARK: settings

    func testSettingsDefaultsAndOldFilesLoad() throws {
        let s = NotificationSettings()
        XCTAssertTrue(s.weatherAlerts && s.snowOverTriggers && s.freezeWarning)
        XCTAssertFalse(s.morningOutlook, "the morning outlook is off until turned on")
        XCTAssertEqual(s.morningOutlookMinutes, 300, "5:00 AM")
        XCTAssertTrue(s.clientNotes && s.clientTips && s.clientReviews && s.clientRequests)
        XCTAssertTrue(s.tomorrowsJobs && s.overdueInvoices)
        XCTAssertFalse(s.quietHoursOn)

        let old = try JSONDecoder().decode(AppData.self, from: Data(#"{"companyName":"Ridge Plow"}"#.utf8))
        XCTAssertEqual(old.notificationSettings, NotificationSettings())
        XCTAssertEqual(old.activity, ActivityState())

        let partial = try JSONDecoder().decode(NotificationSettings.self, from: Data(#"{"clientTips":false,"morningOutlookMinutes":99999}"#.utf8))
        XCTAssertFalse(partial.clientTips)
        XCTAssertTrue(partial.clientNotes)
        XCTAssertEqual(partial.morningOutlookMinutes, 300, "a time that is not a time of day falls back")

        var d = AppData()
        d.notificationSettings.morningOutlook = true
        d.notificationSettings.quietHoursOn = true
        d.activity.feed = [ActivityItem(id: "client.1", kind: .tip, at: now, title: "Pat Miller · 14 Elm Ave", body: "Tapped Tip the driver on your tracker.")]
        d.activity.clientEventCursor = 12
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(AppData.self, from: try e.encode(d))
        XCTAssertEqual(back.notificationSettings, d.notificationSettings)
        XCTAssertEqual(back.activity, d.activity)
    }

    func testAnUnknownKindFromANewerAppDoesNotBreakTheFile() throws {
        let json = #"{"id":"x","kind":"hailstorm","at":0,"title":"t","body":"b"}"#
        let item = try JSONDecoder().decode(ActivityItem.self, from: Data(json.utf8))
        XCTAssertEqual(item.kind, .note)
    }

    func testEachKindFollowsItsSwitch() {
        var s = NotificationSettings()
        s.clientTips = false
        XCTAssertFalse(s.allows(.tip)); XCTAssertFalse(s.allows(.coffee))
        XCTAssertTrue(s.allows(.note)); XCTAssertTrue(s.allows(.review)); XCTAssertTrue(s.allows(.request))
        s.weatherAlerts = false; s.freezeWarning = false
        XCTAssertFalse(s.allows(.weatherAlert)); XCTAssertFalse(s.allows(.freeze)); XCTAssertTrue(s.allows(.snow))
        XCTAssertTrue(s.wantsWeather)
        s.snowOverTriggers = false
        XCTAssertFalse(s.wantsWeather)
        s.morningOutlook = true
        XCTAssertTrue(s.wantsWeather)
    }

    // MARK: quiet hours

    func testQuietHoursCrossMidnightAndHoldAlertsUntilTheyEnd() {
        XCTAssertTrue(NotificationQuietHours.contains(minute: 23 * 60, start: 22 * 60, end: 6 * 60))
        XCTAssertTrue(NotificationQuietHours.contains(minute: 5 * 60 + 59, start: 22 * 60, end: 6 * 60))
        XCTAssertFalse(NotificationQuietHours.contains(minute: 6 * 60, start: 22 * 60, end: 6 * 60))
        XCTAssertFalse(NotificationQuietHours.contains(minute: 12 * 60, start: 22 * 60, end: 6 * 60))
        XCTAssertTrue(NotificationQuietHours.contains(minute: 13 * 60, start: 12 * 60, end: 14 * 60))
        XCTAssertFalse(NotificationQuietHours.contains(minute: 13 * 60, start: 9 * 60, end: 9 * 60), "same start and end: none")

        var s = NotificationSettings()
        XCTAssertEqual(NotificationQuietHours.deliveryDate(settings: s, now: at(23), calendar: utc), at(23), "off: right away")
        s.quietHoursOn = true
        XCTAssertEqual(NotificationQuietHours.deliveryDate(settings: s, now: at(23), calendar: utc), at(6, day: 16), "late evening: tomorrow at 6")
        XCTAssertEqual(NotificationQuietHours.deliveryDate(settings: s, now: at(3), calendar: utc), at(6), "small hours: this morning at 6")
        XCTAssertEqual(NotificationQuietHours.deliveryDate(settings: s, now: at(9), calendar: utc), at(9), "daytime: right away")
        XCTAssertEqual(NotificationQuietHours.clockText(22 * 60), "10:00 PM")
        XCTAssertEqual(NotificationQuietHours.clockText(5 * 60), "5:00 AM")
        XCTAssertEqual(NotificationQuietHours.clockText(12 * 60 + 30), "12:30 PM")
        XCTAssertEqual(NotificationQuietHours.clockText(0), "12:00 AM")
    }

    // MARK: client activity

    func testEventsBecomeHonestSentencesWithTheAppsOwnNames() {
        let (d, pat, clinic, patID) = world()
        func item(_ kind: String, _ token: String, text: String? = nil, request: String? = nil) -> ActivityItem? {
            ClientActivity.item(for: TrackerEvent(id: "e-\(kind)", seq: 1, token: token, kind: kind, at: iso(now), text: text, request: request), data: d)
        }
        let tip = item("tip", pat)
        XCTAssertEqual(tip?.sentence, "Pat Miller · 14 Elm Ave tapped Tip the driver on your tracker.")
        XCTAssertEqual(tip?.title, "Pat Miller · 14 Elm Ave")
        XCTAssertEqual(tip?.body, "Tapped Tip the driver on your tracker.")
        XCTAssertEqual(tip?.customerID, patID)
        XCTAssertEqual(tip?.id, "client.e-tip")
        XCTAssertEqual(tip?.at, now)
        XCTAssertEqual(item("coffee", pat)?.sentence, "Pat Miller · 14 Elm Ave tapped Send a coffee on your tracker.")
        XCTAssertEqual(item("review", pat)?.sentence, "Pat Miller · 14 Elm Ave tapped Leave a review on your tracker.")
        XCTAssertEqual(item("note", clinic, text: "Thanks for the early push!")?.sentence,
                       "Lakeside Clinic · 100 Lake St left your crew a note: \u{201C}Thanks for the early push!\u{201D}")
        XCTAssertEqual(item("note", clinic)?.body, "Left your crew a note.")
        XCTAssertEqual(item("request", pat)?.sentence, "Pat Miller · 14 Elm Ave asked for service.")
        XCTAssertEqual(item("request", pat, text: "Drive drifted", request: "service")?.body, "Asked for service: \u{201C}Drive drifted\u{201D}")
        XCTAssertEqual(item("request", pat, request: "urgent")?.body, "Asked for service: needs to get out soon.")
        XCTAssertEqual(item("request", pat, request: "skip")?.body, "Asked you to skip this storm.")
        // Never claims money changed hands.
        for k in ["tip", "coffee"] { XCTAssertFalse(item(k, pat)!.body.contains("$")); XCTAssertFalse(item(k, pat)!.body.lowercased().contains("tipped")) }
        // A page the app no longer knows, and kinds this version does not know.
        XCTAssertEqual(item("tip", "goneToken")?.title, "A client")
        XCTAssertNil(item("tip", "goneToken")?.customerID)
        XCTAssertNil(item("hailstorm", pat))
        XCTAssertNil(ClientActivity.item(for: TrackerEvent(id: "x", seq: 1, token: pat, kind: "tip", at: "yesterday"), data: d))
        // Long notes are cut.
        XCTAssertLessThanOrEqual(item("note", pat, text: String(repeating: "a", count: 500))!.body.count, 170)
    }

    func testIngestAnnouncesEachEventOnceAndMovesTheCursor() {
        var (d, pat, clinic, _) = world()
        d.activity.clientEventCursor = 3
        let page = TrackerEventPage(events: [
            TrackerEvent(id: "a", seq: 4, token: pat, kind: "tip", at: iso(now.addingTimeInterval(-60))),
            TrackerEvent(id: "b", seq: 5, token: clinic, kind: "note", at: iso(now), text: "Thanks for the early push!"),
        ], cursor: 5)
        let fresh = ClientActivity.ingest(page, into: &d, now: now)
        XCTAssertEqual(fresh.map(\.id), ["client.a", "client.b"])
        XCTAssertEqual(d.activity.clientEventCursor, 5)
        XCTAssertEqual(d.activity.feed.map(\.id), ["client.b", "client.a"], "newest first")
        // The same page again (a retry after a timeout): nothing new.
        XCTAssertTrue(ClientActivity.ingest(page, into: &d, now: now).isEmpty)
        XCTAssertEqual(d.activity.feed.count, 2)
    }

    func testOnlyWhatIsSwitchedOnFreshAndAllowedBuzzes() {
        var (d, pat, _, _) = world()
        d.activity.clientEventCursor = 0
        d.notificationSettings.clientTips = false
        let page = TrackerEventPage(events: [
            TrackerEvent(id: "tip", seq: 1, token: pat, kind: "tip", at: iso(now)),
            TrackerEvent(id: "old", seq: 2, token: pat, kind: "review", at: iso(now.addingTimeInterval(-7 * 3600))),
            TrackerEvent(id: "new", seq: 3, token: pat, kind: "review", at: iso(now)),
        ], cursor: 3)
        XCTAssertEqual(ClientActivity.ingest(page, into: &d, now: now).map(\.id), ["client.new"],
                       "tips are switched off; a 7-hour-old tap goes in the list without buzzing")
        XCTAssertEqual(d.activity.feed.count, 3, "everything still shows in the list")

        var off = world().0
        off.profile.remindersEnabled = false
        off.activity.clientEventCursor = 0
        XCTAssertTrue(ClientActivity.ingest(page, into: &off, now: now).isEmpty, "master switch off")

        var first = world().0
        XCTAssertNil(first.activity.clientEventCursor)
        let firstPage = TrackerEventPage(events: [
            TrackerEvent(id: "x", seq: 1, token: pat, kind: "note", at: iso(now.addingTimeInterval(-2 * 3600))),
            TrackerEvent(id: "y", seq: 2, token: pat, kind: "note", at: iso(now.addingTimeInterval(-600))),
        ], cursor: 2)
        XCTAssertEqual(ClientActivity.ingest(firstPage, into: &first, now: now).map(\.id), ["client.y"], "first look: only the last hour buzzes")
    }

    func testEmployeesWithoutRequestsDoNotHearAboutClients() {
        var (d, pat, _, _) = world()
        let member = TeamMember(name: "Dana", role: .crewMember, permissions: [.logVisits], status: .active, createdAt: now)
        d.team = [member]
        d.session = AppSession(role: .employee, memberID: member.id, startedAt: now)
        XCTAssertFalse(d.can(.answerRequests))
        let item = ClientActivity.item(for: TrackerEvent(id: "a", seq: 1, token: pat, kind: "tip", at: iso(now)), data: d)!
        XCTAssertFalse(ActivityFeed.wantsNotification(item, data: d, now: now))
        d.activity.feed = [item]
        XCTAssertTrue(Notifications.items(for: d, now: now, calendar: utc).filter { $0.kind == .client }.isEmpty)
    }

    func testTheFeedKeeps30DaysAndAtMost100() {
        var (d, _, _, _) = world()
        let old = ActivityItem(id: "old", kind: .tip, at: now.addingTimeInterval(-31 * 86_400), title: "t", body: "b")
        let many = (0..<120).map { ActivityItem(id: "n\($0)", kind: .note, at: now.addingTimeInterval(Double(-$0) * 60), title: "t", body: "b") }
        ActivityFeed.add([old] + many, to: &d, now: now)
        XCTAssertEqual(d.activity.feed.count, ActivityFeed.maxItems)
        XCTAssertFalse(d.activity.feed.contains { $0.id == "old" })
        XCTAssertEqual(d.activity.feed.first?.id, "n0")
    }

    // MARK: the in-app list and badge

    func testNotificationsListShowsActivityNewestFirstAndTheBadgeCountsOnlyUnseen() {
        var (d, pat, clinic, patID) = world()
        d.activity.clientEventCursor = 0
        ClientActivity.ingest(TrackerEventPage(events: [
            TrackerEvent(id: "a", seq: 1, token: pat, kind: "tip", at: iso(at(7, 12))),
            TrackerEvent(id: "b", seq: 2, token: clinic, kind: "note", at: iso(at(7, 40)), text: "Thanks for the early push!"),
        ], cursor: 2), into: &d, now: now)
        ActivityFeed.add(WeatherNotifyRules.items(alerts: [WeatherAlertInfo(id: "w1", event: "Winter Storm Warning", severity: "Severe",
                                                                            headline: "Winter Storm Warning until 6 PM")],
                                                  forecast: nil, data: d, now: now, calendar: utc), to: &d, now: now)
        let items = Notifications.items(for: d, now: now, calendar: utc)
        XCTAssertEqual(Array(items.prefix(3).map(\.kind)), [.weather, .client, .client])
        let tip = items.first { $0.id == "client.a" }
        XCTAssertEqual(tip?.title, "Pat Miller · 14 Elm Ave")
        XCTAssertEqual(tip?.detail, "Tapped Tip the driver on your tracker. 7:12 AM")
        XCTAssertEqual(tip?.customerID, patID)
        XCTAssertEqual(Notifications.badgeCount(for: d, now: now, calendar: utc), 3)
        d.activity.seenAt = now
        XCTAssertEqual(Notifications.badgeCount(for: d, now: now, calendar: utc), 0, "opened the list: activity no longer counts")
        XCTAssertEqual(Notifications.items(for: d, now: now.addingTimeInterval(8 * 86_400), calendar: utc).filter { $0.at != nil }.count, 0,
                       "after a week it leaves the list")
        XCTAssertEqual(Notifications.when(at(7, 12, day: 14), now: now, calendar: utc), "Yesterday 7:12 AM")
    }

    // MARK: weather

    func testWhichAlertsAreWorthANotification() {
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Winter Storm Warning"), .winter)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Blizzard Warning"), .winter)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Lake Effect Snow Advisory"), .winter)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Wind Chill Warning"), .winter)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Ice Storm Warning"), .ice)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Freezing Rain Advisory"), .ice)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "High Wind Warning"), .wind)
        XCTAssertEqual(WeatherNotifyRules.group(forEvent: "Wind Advisory"), .wind)
        XCTAssertNil(WeatherNotifyRules.group(forEvent: "Flood Watch"))
        XCTAssertNil(WeatherNotifyRules.group(forEvent: "Heat Advisory"))
    }

    func testAlertsSnowOverTriggersAndFreezeHaveStableIds() {
        let (d, _, _, _) = world()
        let alerts = [WeatherAlertInfo(id: "urn:1", event: "Winter Storm Warning", severity: "Severe", headline: "Winter Storm Warning until 6 PM CST"),
                      WeatherAlertInfo(id: "urn:2", event: "Flood Watch", severity: "Moderate", headline: "Flood Watch"),
                      WeatherAlertInfo(id: "urn:3", event: "Wind Advisory", severity: "Minor", headline: "Wind Advisory", ends: now.addingTimeInterval(-60))]
        let forecast = WeatherWindowSummary(snowfallInches: 3.8, peakSnowRateInPerHour: 1, temperatureF: 26, minTemperatureF: 21)
        let items = WeatherNotifyRules.items(alerts: alerts, forecast: forecast, data: d, now: now, calendar: utc)
        XCTAssertEqual(items.map(\.id), ["weather.alert.urn:1", "weather.snow.2027-01-15", "weather.freeze.2027-01-15"],
                       "floods are not for a plow business, and an ended alert is not news")
        XCTAssertEqual(items[0].title, "Winter Storm Warning")
        XCTAssertEqual(items[0].body, "Winter Storm Warning until 6 PM CST")
        XCTAssertEqual(items[1].title, "Snow expected over your triggers")
        XCTAssertEqual(items[1].body, "About 4 in. in the next 24 hours: 2 of 2 sites are over their trigger.", "leads do not count")
        XCTAssertEqual(items[2].body, "Low of 21\u{00B0}F with snow in the next 24 hours, so wet pavement can freeze. Plan salt for walks and lots.")

        let light = WeatherWindowSummary(snowfallInches: 1.2, peakSnowRateInPerHour: 0.3, minTemperatureF: 35)
        let lightItems = WeatherNotifyRules.items(alerts: [], forecast: light, data: d, now: now, calendar: utc)
        XCTAssertEqual(lightItems.map(\.kind), [.snow], "above freezing: no salt warning")
        XCTAssertEqual(lightItems[0].body, "About 1 in. in the next 24 hours: 1 of 2 sites are over their trigger.")

        let dry = WeatherWindowSummary(snowfallInches: 0, peakSnowRateInPerHour: 0, minTemperatureF: 10)
        XCTAssertTrue(WeatherNotifyRules.items(alerts: [], forecast: dry, data: d, now: now, calendar: utc).isEmpty, "cold and dry: nothing to salt")
        XCTAssertEqual(WeatherNotifyRules.items(alerts: [], forecast: dry, iceInches: 0.1, data: d, now: now, calendar: utc).map(\.kind), [.freeze])

        // Loading the same forecast again later the same day adds nothing new.
        var data = d
        XCTAssertEqual(ActivityFeed.add(items, to: &data, now: now).count, 3)
        let again = WeatherNotifyRules.items(alerts: alerts, forecast: forecast, data: data, now: now.addingTimeInterval(3600), calendar: utc)
        XCTAssertTrue(ActivityFeed.add(again, to: &data, now: now.addingTimeInterval(3600)).isEmpty)
    }

    func testAWinterAlertWithoutAnIdGetsOneFromItsEventAndStart() {
        let a = WinterAlert(event: "Winter Storm Warning", severity: "Severe", headline: "h", onset: now, ends: nil)
        XCTAssertEqual(WeatherAlertInfo(a).id, "Winter Storm Warning|1800000000")
        let full = WeatherAlert(id: "urn:oid:2.49.0.1.840.0.abc", event: "High Wind Warning", severity: "Severe", headline: "High Wind Warning until 9 PM")
        XCTAssertEqual(WeatherAlertInfo(full).id, "urn:oid:2.49.0.1.840.0.abc", "the Weather screen's alerts keep the weather service's own id")
        XCTAssertEqual(WeatherNotifyRules.items(alerts: [WeatherAlertInfo(full)], forecast: nil, data: AppData(), now: now, calendar: utc).first?.title,
                       "High Wind Warning")
        XCTAssertEqual(WeatherNotifyRules.inchesText(3.8), "4")
        XCTAssertEqual(WeatherNotifyRules.inchesText(3.3), "3.5")
        XCTAssertEqual(WeatherNotifyRules.inchesText(0.2), "0.5")
    }

    // MARK: reminders with the new switches

    func testWorkSwitchesAndTheMorningOutlook() {
        var (d, _, _, _) = world()
        let site = d.sites[0]
        d.jobs = [Job(title: "Plow", siteID: site.id, start: at(6, day: 16), createdAt: now)]
        var inv = Invoice(number: "1001", customerID: site.customerID, siteID: site.id, issueDate: now, dueDate: at(8, day: 18),
                          lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 50))])
        try? inv.markSent(at: now)
        d.invoices = [inv]
        func plan(_ d: AppData, forecast: SnowOutlook? = nil, now: Date? = nil) -> [LocalReminder] {
            LocalReminderPlanner.plan(data: d, now: now ?? self.now, forecast: forecast, calendar: utc)
        }
        XCTAssertEqual(Set(plan(d).map(\.kind)), [.jobs, .invoices])
        d.notificationSettings.tomorrowsJobs = false
        XCTAssertEqual(plan(d).map(\.kind), [.invoices])
        d.notificationSettings.overdueInvoices = false
        XCTAssertTrue(plan(d).isEmpty)

        let outlook = SnowOutlook(snowInches: 3.8, loadedAt: at(4), lowF: 18.4, gustMph: 31)
        XCTAssertTrue(plan(d, forecast: outlook).filter { $0.kind == .outlook }.isEmpty, "off until turned on")
        d.notificationSettings.morningOutlook = true
        let r = plan(d, forecast: outlook, now: at(4, 30)).filter { $0.kind == .outlook }
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.fireDate, at(5))
        XCTAssertEqual(r.first?.title, "Morning outlook")
        XCTAssertEqual(r.first?.body, "About 4 in of snow expected, low 18\u{00B0}F, gusts to 31 mph. 2 of 2 sites over their trigger. Forecast for the 24 hours from 4:00 AM.")
        // Past 5 AM: tomorrow's, but only while the forecast still covers it.
        let later = plan(d, forecast: SnowOutlook(snowInches: 0, loadedAt: at(9), lowF: 30), now: at(9)).filter { $0.kind == .outlook }
        XCTAssertEqual(later.first?.fireDate, at(5, day: 16))
        XCTAssertEqual(later.first?.body, "No snow to plow expected, low 30\u{00B0}F. Forecast for the 24 hours from 9:00 AM.")
        XCTAssertTrue(plan(d, forecast: SnowOutlook(snowInches: 0, loadedAt: at(4)), now: at(6)).filter { $0.kind == .outlook }.isEmpty,
                      "tomorrow 5 AM is past the end of a forecast loaded at 4 AM today")
        d.notificationSettings.morningOutlookMinutes = 6 * 60 + 30
        XCTAssertEqual(plan(d, forecast: outlook, now: at(4, 30)).first { $0.kind == .outlook }?.fireDate, at(6, 30))
    }

    func testTheEveningSnowHeadsUpIsSkippedOnceTheTriggerAlertWentOut() {
        var (d, _, _, _) = world()
        let forecast = SnowOutlook(snowInches: 3, loadedAt: now)
        func storm(_ d: AppData) -> [LocalReminder] {
            LocalReminderPlanner.plan(data: d, now: now, forecast: forecast, calendar: utc).filter { $0.kind == .storm }
        }
        XCTAssertEqual(storm(d).count, 1)
        d.notificationSettings.snowOverTriggers = false
        XCTAssertTrue(storm(d).isEmpty, "switched off")
        d.notificationSettings.snowOverTriggers = true
        ActivityFeed.add(WeatherNotifyRules.items(alerts: [], forecast: WeatherWindowSummary(snowfallInches: 3, peakSnowRateInPerHour: 1),
                                                  data: d, now: now, calendar: utc), to: &d, now: now)
        XCTAssertTrue(storm(d).isEmpty, "\"Snow expected over your triggers\" already said it today")
    }

    // MARK: the server call

    func testFetchClientEventsSendsTheCursorAndReadsThePage() async throws {
        let http = EventsHTTP()
        let client = PortalClient(baseURL: URL(string: "https://ridgelineops.app")!, token: "key", client: http)
        let page = try await client.fetchClientEvents(after: 6)
        XCTAssertEqual(page.cursor, 7)
        XCTAssertEqual(page.events.first?.kind, "tip")
        XCTAssertNil(page.events.first?.text)
        XCTAssertEqual(http.requests.first?.url?.absoluteString, "https://ridgelineops.app/v1/portal/events?after=6")
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer key")
        _ = try await client.fetchClientEvents(after: nil)
        XCTAssertEqual(http.requests.last?.url?.absoluteString, "https://ridgelineops.app/v1/portal/events")
        http.body = "nope"
        do { _ = try await client.fetchClientEvents(after: 1); XCTFail("unreadable") } catch { XCTAssertEqual(error as? PortalError, .unreadable) }
    }
}
