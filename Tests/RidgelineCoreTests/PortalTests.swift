import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

private final class ScriptedHTTP: HTTPClient, @unchecked Sendable {
    var status = 200
    var body = Data("{}".utf8)
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        return (body, status)
    }
}

final class PortalSnapshotTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func world() -> (AppData, Site, StormEvent) {
        var d = AppData()
        d.companyName = "Ridge Plow"
        let c = Customer(name: "Pat Miller", phone: "612-555-0100", email: "pat@example.com", emailConsent: true)
        let s = Site(customerID: c.id, address: "14 Elm Ave", priority: 3, triggerInches: 2)
        d.customers = [c]; d.sites = [s]
        d.ensurePortalLinks(now: t0)
        return (d, s, StormEvent(name: "Nov 18", start: t0, forecastInches: 4))
    }

    private func build(_ d: AppData, _ storm: StormEvent, served: Set<UUID>) -> PortalSnapshot {
        PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 4, servedSiteIDs: served, visitStormName: "Nov 18", timeZone: TimeZone(identifier: "UTC")!)
    }

    func testPlannedThenDoneThenSkipped() {
        var (d, site, storm) = world()
        XCTAssertEqual(build(d, storm, served: [site.id]).sites[0].status, .planned)
        XCTAssertEqual(build(d, storm, served: []).sites[0].status, .notExpected)
        XCTAssertTrue(build(d, storm, served: []).sites[0].detail.contains("under your 2 inch trigger"))
        d.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Sam", stormID: "Nov 18", arrival: t0, departure: t0 + 1800))
        let done = build(d, storm, served: [site.id]).sites[0]
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.detail, "Done at 8:30 AM.")                         // 1_800_000_000 is 08:00 UTC, plus 30 minutes
        XCTAssertFalse(done.canRequest)
        d.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Sam", stormID: "Nov 25", arrival: t0 + 86_400, status: .skipped(reason: "Car in the way")))
        XCTAssertEqual(build(d, storm, served: [site.id]).sites[0].status, .done)    // a different storm's visit does not count
        let skippedStorm = StormEvent(name: "Nov 25", start: t0, forecastInches: 4)
        let sk = PortalSnapshotBuilder.build(data: d, storm: skippedStorm, forecastInches: 4, servedSiteIDs: [site.id], visitStormName: "Nov 25", timeZone: TimeZone(identifier: "UTC")!).sites[0]
        XCTAssertEqual(sk.status, .skipped)
        XCTAssertTrue(sk.detail.contains("Car in the way"))
        XCTAssertTrue(sk.canRequest)
    }

    func testSnapshotHoldsNoPersonalContactDetails() throws {
        let (d, site, storm) = world()
        let json = String(data: try JSONEncoder().encode(build(d, storm, served: [site.id])), encoding: .utf8)!
        for secret in ["pat@example.com", "612-555-0100", "Pat Miller"] { XCTAssertFalse(json.contains(secret), secret) }
        XCTAssertTrue(json.contains("14 Elm Ave"))
    }

    func testOptedOutClientsAndSitesWithoutALinkGetNoPage() {
        var (d, site, storm) = world()
        try! d.optOut(customerID: d.customers[0].id, now: t0)
        XCTAssertTrue(build(d, storm, served: [site.id]).sites.isEmpty)
        (d, _, storm) = world()
        d.portalLinks = []
        XCTAssertTrue(build(d, storm, served: []).sites.isEmpty)
    }

    func testStormInfoUsesRangeWording() {
        let (d, site, storm) = world()
        let snap = build(d, storm, served: [site.id])
        XCTAssertEqual(snap.company, "Ridge Plow")
        XCTAssertEqual(snap.storm.id, storm.id.uuidString)
        XCTAssertEqual(snap.storm.expected, "around 3 to 5 inches")
    }
}

final class PortalClientTests: XCTestCase {
    private let base = URL(string: "https://portal.example.com")!

    func testPublishSendsTheSnapshotWithTheOwnerToken() async throws {
        let http = ScriptedHTTP()
        let client = PortalClient(baseURL: base, token: "owner-secret", client: http)
        let snap = PortalSnapshot(company: "Ridge", storm: PortalStormInfo(id: "s1", name: "Nov 18", expected: "around 3 to 5 inches"),
                                  sites: [PortalSiteSnapshot(token: "AbCdEfGhIjKlMnOpQrStUv01", label: "14 Elm Ave", status: .planned, detail: "d", canRequest: true)])
        try await client.publish(snap)
        let r = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertEqual(r.url?.path, "/v1/portal/snapshot")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer owner-secret")
        let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any]
        XCTAssertEqual((sent?["storm"] as? [String: Any])?["name"] as? String, "Nov 18")
        XCTAssertEqual(((sent?["sites"] as? [[String: Any]])?.first)?["status"] as? String, "planned")
    }

    func testFetchRequestsParsesAndUsesSince() async throws {
        let http = ScriptedHTTP()
        http.body = Data(#"{"requests":[{"id":"r1","token":"AbCdEfGhIjKlMnOpQrStUv01","kind":"urgent","reason":"medical","note":"hi","createdAt":"2026-11-18T05:10:00.123Z","stormId":"s1"},{"id":"r2","token":"T","kind":"skip","reason":null,"note":"","createdAt":"2026-11-18T05:11:00.000Z","stormId":"s1"}]}"#.utf8)
        let client = PortalClient(baseURL: base, token: "t", client: http)
        let list = try await client.fetchRequests(since: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(list.map(\.id), ["r1", "r2"])
        XCTAssertEqual(list[0].reason, "medical")
        XCTAssertNil(list[1].reason)
        XCTAssertTrue(http.requests[0].url?.absoluteString.contains("since=2027-01-15") ?? false)
        _ = try await client.fetchRequests()
        XCTAssertFalse(http.requests[1].url?.absoluteString.contains("since") ?? true)
    }

    func testDecisionBody() async throws {
        let http = ScriptedHTTP()
        try await PortalClient(baseURL: base, token: "t", client: http).decide(remoteRequestID: "r1", accept: false, message: "Too far")
        let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests[0].httpBody)) as? [String: String]
        XCTAssertEqual(sent, ["id": "r1", "status": "declined", "message": "Too far"])
    }

    func testEmailResultsComeBackInOrderAndOnlySuccessesCount() async throws {
        let http = ScriptedHTTP()
        http.body = Data(#"{"results":[{"index":0,"ok":true},{"index":1,"ok":false,"error":"provider_rejected"},{"index":2,"ok":true}]}"#.utf8)
        func m(_ to: String) -> PlannedMessage { PlannedMessage(siteID: UUID(), customerID: UUID(), channel: .email, to: to, subject: "s", body: "b", sendAfter: Date()) }
        let ok = try await PortalClient(baseURL: base, token: "t", client: http).sendEmails([m("a@x.com"), m("b@x.com"), m("c@x.com")])
        XCTAssertEqual(ok, [true, false, true])
        let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests[0].httpBody)) as? [String: Any]
        XCTAssertEqual((sent?["messages"] as? [[String: Any]])?.count, 3)
        let none = try await PortalClient(baseURL: base, token: "t", client: http).sendEmails([])
        XCTAssertEqual(none, [])
    }

    func testErrorsAreReported() async {
        let http = ScriptedHTTP()
        let client = PortalClient(baseURL: base, token: "t", client: http)
        http.status = 401
        do { _ = try await client.fetchRequests(); XCTFail() } catch { XCTAssertEqual(error as? PortalError, .server(401)) }
        http.status = 200; http.body = Data("garbage".utf8)
        do { _ = try await client.fetchRequests(); XCTFail() } catch { XCTAssertEqual(error as? PortalError, .unreadable) }
        do { _ = try await client.sendEmails([PlannedMessage(siteID: UUID(), customerID: UUID(), channel: .email, to: "a@b.co", subject: "s", body: "b", sendAfter: Date())]); XCTFail() }
        catch { XCTAssertEqual(error as? PortalError, .unreadable) }
    }
}

final class PortalBillsAndEtaTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    private var utcCal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let utc = TimeZone(identifier: "UTC")!

    func testArrivalWindowIsARangeOnQuarterHours() {
        // Crews start at 08:00, this stop is 50 minutes in: arrival 08:50, window 08:05 to 09:35 widened to 08:00 and 09:45.
        XCTAssertEqual(ArrivalWindow.describe(routeStart: t0, offsetSeconds: 50 * 60, calendar: utcCal), "Expected between 8:00 AM and 9:45 AM.")
        XCTAssertEqual(ArrivalWindow.describe(routeStart: t0, offsetSeconds: 0, spreadMinutes: 30, calendar: utcCal), "Expected between 7:30 AM and 8:30 AM.")
        XCTAssertEqual(ArrivalWindow.describe(routeStart: t0, offsetSeconds: -500, spreadMinutes: 30, calendar: utcCal), "Expected between 7:30 AM and 8:30 AM.")
        let late = utcCal.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 23, minute: 30))!
        XCTAssertEqual(ArrivalWindow.describe(routeStart: late, offsetSeconds: 3600, spreadMinutes: 30, calendar: utcCal), "Expected between 12:00 AM and 1:00 AM.")
    }

    private func world() -> (AppData, Site, StormEvent) {
        var d = AppData()
        d.companyName = "Ridge Plow"
        let c = Customer(name: "Pat", email: "pat@example.com", emailConsent: true)
        let s = Site(customerID: c.id, address: "14 Elm Ave", triggerInches: 2)
        d.customers = [c]; d.sites = [s]
        d.contracts = [SnowContract(siteID: s.id, season: "x", terms: .perPush(rate: Money(dollars: 60)))]
        d.ensurePortalLinks(now: t0)
        return (d, s, StormEvent(name: "Nov 18", start: t0, forecastInches: 4))
    }

    private func snapshot(_ d: AppData, _ s: Site, _ storm: StormEvent, offsets: [UUID: Double] = [:]) -> PortalSiteSnapshot {
        PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 4, servedSiteIDs: [s.id], visitStormName: "Nov 18", routeStart: t0,
                                    arrivalOffsets: offsets, now: t0 + 86_400, timeZone: utc).sites[0]
    }

    func testPlannedSiteGetsAnArrivalWindowOnlyWhenItHasAnOffset() {
        let (d, s, storm) = world()
        XCTAssertTrue(snapshot(d, s, storm).eta.isEmpty)
        XCTAssertTrue(snapshot(d, s, storm, offsets: [s.id: 3000]).eta.hasPrefix("Expected between"))
    }

    func testBillsShowSentInvoicesOnlyWithStatusAndAmounts() throws {
        var (d, s, storm) = world()
        func inv(_ n: String, _ dollars: Int, due: Double) -> Invoice {
            Invoice(number: n, customerID: s.customerID, siteID: s.id, issueDate: t0, dueDate: t0 + due * 86_400,
                    lines: [InvoiceLineItem(description: "Storm \(n)", amount: Money(dollars: dollars))])
        }
        var paid = inv("INV-0001", 60, due: 14); try paid.markSent(at: t0); try paid.record(ManualPayment(amount: Money(dollars: 60), date: t0, method: .check))
        var due = inv("INV-0002", 60, due: 400); try due.markSent(at: t0)
        var overdue = inv("INV-0003", 90, due: -30); try overdue.markSent(at: t0 - 90 * 86_400)
        let draft = inv("INV-0004", 70, due: 14)
        var voided = inv("INV-0005", 80, due: 14); try voided.markSent(at: t0); voided.void()
        d.invoices = [paid, due, overdue, draft, voided]
        let bills = snapshot(d, s, storm).bills
        XCTAssertEqual(Set(bills.map(\.number)), ["INV-0001", "INV-0002", "INV-0003"])          // no draft, no voided
        XCTAssertEqual(bills.first { $0.number == "INV-0001" }?.status, "Paid")
        XCTAssertEqual(bills.first { $0.number == "INV-0003" }?.status, "Overdue")
        XCTAssertEqual(bills.first { $0.number == "INV-0002" }?.total, "$60.00")
        XCTAssertEqual(bills.first { $0.number == "INV-0001" }?.due, "")                        // nothing "due" on a paid bill
        d.profile.portalShowsAmounts = false
        XCTAssertTrue(snapshot(d, s, storm).bills.allSatisfy { $0.total.isEmpty })              // status only, no amounts
        _ = storm
    }

    func testWinterSummaryCountsStormsAndExplainsTheCap() {
        var (d, s, storm) = world()
        XCTAssertEqual(snapshot(d, s, storm).summary, "")
        for (i, name) in ["S1", "S2", "S2"].enumerated() {
            d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: "Sam", stormID: name, arrival: t0 - Double(i + 1) * 86_400))
        }
        XCTAssertEqual(snapshot(d, s, storm).summary, "2 storms serviced so far this winter.")      // two visits in one storm count once
        d.contracts = [SnowContract(siteID: s.id, season: "x", terms: .hybrid(seasonalBase: Money(dollars: 500), includedPushes: 1, overagePerPush: Money(dollars: 40)))]
        XCTAssertEqual(snapshot(d, s, storm).summary, "Seasonal contract: 1 of 1 included pushes used, 1 beyond that.")
        d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: "Sam", stormID: "Old", arrival: t0 - 300 * 86_400))   // last winter is not counted
        XCTAssertEqual(snapshot(d, s, storm).summary, "Seasonal contract: 1 of 1 included pushes used, 1 beyond that.")
        _ = storm
    }
}

final class AccountTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testSignInKeepsNameAndEmailThatAppleOnlyGivesOnce() throws {
        var d = AppData()
        try d.signIn(appleUserID: "001.abc", displayName: "Pat Miller", email: "pat@privaterelay.appleid.com", now: t0)
        XCTAssertEqual(d.account?.displayName, "Pat Miller")
        try d.signIn(appleUserID: "001.abc", displayName: "", email: "", now: t0 + 100)           // second sign-in has no name or email
        XCTAssertEqual(d.account?.displayName, "Pat Miller")
        XCTAssertEqual(d.account?.email, "pat@privaterelay.appleid.com")
        XCTAssertEqual(d.account?.createdAt, t0)
    }

    func testBadAndDifferentAccountsAreRefused() throws {
        var d = AppData()
        XCTAssertThrowsError(try d.signIn(appleUserID: "  ", displayName: "x", email: "", now: t0)) { XCTAssertEqual($0 as? AccountError, .missingIdentifier) }
        try d.signIn(appleUserID: "001.abc", displayName: "Pat", email: "", now: t0)
        XCTAssertThrowsError(try d.signIn(appleUserID: "002.zzz", displayName: "Sam", email: "", now: t0)) { XCTAssertEqual($0 as? AccountError, .differentAccount) }
        XCTAssertEqual(d.account?.appleUserID, "001.abc")                                          // the first account is untouched
        d.signOut()
        XCTAssertNil(d.account)
    }

    func testDeletingEverythingKeepsOnlyTheDevicesTrialAndPlan() throws {
        var d = AppData()
        d.subscription = .startTrial(at: t0)
        d.companyName = "Ridge"
        d.customers = [Customer(name: "Pat", email: "p@x.com", emailConsent: true)]
        d.portalLinks = [PortalLink(siteID: UUID(), token: PortalToken.generate(), createdAt: t0)]
        try d.signIn(appleUserID: "001.abc", displayName: "Pat", email: "p@x.com", now: t0)
        d.profile.onboardingCompletedAt = t0
        let fresh = d.erasedCopy()
        XCTAssertEqual(fresh.subscription, d.subscription)         // deleting an account must not hand out a new free trial
        XCTAssertTrue(fresh.customers.isEmpty); XCTAssertTrue(fresh.portalLinks.isEmpty)
        XCTAssertNil(fresh.account); XCTAssertEqual(fresh.companyName, "")
        XCTAssertNil(fresh.profile.onboardingCompletedAt)          // so the welcome flow starts again
    }

    func testAccountSurvivesSaveAndOldFilesHaveNone() throws {
        var d = AppData()
        try d.signIn(appleUserID: "001.abc", displayName: "Pat", email: "", now: t0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ridgeline-acct-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileStore(url: dir.appendingPathComponent("data.json"))
        try store.save(d)
        XCTAssertEqual(try store.load().account?.appleUserID, "001.abc")
        XCTAssertNil(try FileStore.decoder.decode(AppData.self, from: Data(#"{"companyName":"Old"}"#.utf8)).account)
    }

    func testPhotoDeleteAllRemovesFilesAndIsSafeWhenEmpty() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ridgeline-ph-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PhotoStorage(directory: dir)
        XCTAssertNoThrow(try store.deleteAll())                    // nothing there yet
        let ref = try store.save(Data("x".utf8), kind: .after, capturedAt: t0)
        try store.deleteAll()
        XCTAssertFalse(store.isIntact(ref))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }
}

/// One minute of driving per unit of longitude (or latitude), so the arrival times below are exact.
private struct PortalMinutesPerUnit: DriveTimeProvider {
    func seconds(from a: Coordinate, to b: Coordinate) -> Double {
        (abs(a.longitude - b.longitude) + abs(a.latitude - b.latitude)) * 60
    }
}

/// Every client site on the day's route goes on the client pages and the website tracker, with its arrival window and
/// stops ahead, storm or not (PortalRouteDay, AppData.portalRouteDay, PortalSnapshotBuilder.build).
final class PortalRouteDayTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    private let salt = "0123456789abcdef0123456789abcdef"
    private let utc = TimeZone(identifier: "UTC")!
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// Three client sites on the route at longitude 1, 2 and 3 (20 minutes each), a one-off dump stop, and a fourth
    /// site with no job that day. No site has a page link yet.
    private func world() throws -> (data: AppData, sites: [Site], jobs: [Job], spare: Site) {
        var d = AppData()
        d.companyName = "Ridge Plow"
        d.portalLookupSalt = salt
        d.depot = Coordinate(latitude: 0, longitude: 0)
        d.routeSettings.startMinutes = 8 * 60
        let emails = ["Pat.Miller@example.com", "lee@example.com", ""]
        var sites: [Site] = []
        var jobs: [Job] = []
        for i in 0..<3 {
            let c = Customer(name: "Client \(i)", email: emails[i])
            let s = Site(customerID: c.id, address: ["14 Elm Ave", "22 Pine Rd", "9 Oak St"][i], latitude: 0, longitude: Double(i + 1),
                         priority: 3, triggerInches: 2)
            d.customers.append(c); d.sites.append(s); sites.append(s)
            jobs.append(try d.addJob(title: "Mow", kind: .lawnCare, customerID: c.id, siteID: s.id, start: day, durationMinutes: 20, now: day))
        }
        let spareCustomer = Customer(name: "Spare", email: "spare@example.com")
        let spare = Site(customerID: spareCustomer.id, address: "5 Birch Ln", latitude: 0, longitude: 9, priority: 3, triggerInches: 2)
        d.customers.append(spareCustomer); d.sites.append(spare)
        let dump = try d.addAdHocStop(address: "Town dump", coordinate: Coordinate(latitude: 0, longitude: 1.5), on: day, now: day, calendar: cal)
        // The crew dragged the stops: 9 Oak St, the dump, 14 Elm Ave, 22 Pine Rd.
        d.setRouteOrder([jobs[2].id, dump.id, jobs[0].id, jobs[1].id], on: day, optimized: false, calendar: cal)
        return (d, sites, jobs, spare)
    }

    private func route(_ d: AppData, now: Date? = nil) -> PortalRouteDay? {
        d.portalRouteDay(on: day, now: now ?? day, provider: PortalMinutesPerUnit(), calendar: cal)
    }

    func testEveryClientStopIsIncludedInDrivingOrderWithItsArrivalAndStopsAhead() throws {
        let w = try world()
        var d = w.data
        let sites = w.sites, spare = w.spare
        let r = try XCTUnwrap(route(d))
        XCTAssertEqual(r.day, "2027-01-15")
        XCTAssertEqual(r.start, day)
        // The dump is driven to but has no client page.
        XCTAssertEqual(r.stops.map(\.siteID), [sites[2].id, sites[0].id, sites[1].id])
        // 3 min to Oak, 20 there, 1.5 to the dump, 20 there, 0.5 to Elm: 45 minutes in; then 20 there and 1 to Pine.
        XCTAssertEqual(r.stops.map(\.arrivalOffsetSeconds), [180, 2700, 3960])

        // Sites on the route get their page link automatically; the site with no job that day is left alone here.
        d.portalLinks = []
        let madeLinks = d.ensurePortalLinks(for: r, now: day)
        let madeAgain = d.ensurePortalLinks(for: r, now: day)
        XCTAssertTrue(madeLinks)
        XCTAssertFalse(madeAgain)
        XCTAssertEqual(Set(d.portalLinks.map(\.siteID)), Set(sites.map(\.id)))
        XCTAssertFalse(d.portalLinks.contains { $0.siteID == spare.id })

        let snap = PortalSnapshotBuilder.build(data: d, storm: nil, routeDay: r, now: day, timeZone: utc)
        XCTAssertEqual(snap.sites.count, 3)
        XCTAssertFalse(snap.sites.contains { $0.label == "Town dump" })
        XCTAssertEqual(snap.storm.id, "route-2027-01-15")
        XCTAssertEqual(snap.storm.kind, "route")
        XCTAssertEqual(snap.storm.name, "Today's route")
        let byLabel = Dictionary(uniqueKeysWithValues: snap.sites.map { ($0.label, $0) })
        XCTAssertTrue(snap.sites.allSatisfy { $0.status == .planned && $0.detail == "Your property is on today's route." })
        XCTAssertEqual(byLabel["9 Oak St"]?.stopsAhead, 0)
        XCTAssertEqual(byLabel["14 Elm Ave"]?.stopsAhead, 1)
        XCTAssertEqual(byLabel["22 Pine Rd"]?.stopsAhead, 2)
        XCTAssertEqual(byLabel["14 Elm Ave"]?.eta, "Expected between 8:00 AM and 9:30 AM.")   // arrives 8:45
        // Signing in on the website: the email hash for clients with an email, none for the client without one.
        XCTAssertEqual(byLabel["14 Elm Ave"]?.lookup, "ab508baedc83fe128f13848a6210cf0da0fc9ee4a8ffa58aad168f5ac2765649")
        XCTAssertNotNil(byLabel["22 Pine Rd"]?.lookup)
        XCTAssertNil(byLabel["9 Oak St"]?.lookup)
        let json = String(data: try JSONEncoder().encode(snap), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"kind\":\"route\""))
        XCTAssertFalse(json.contains("example.com"))
    }

    func testFinishedStopsLeaveTheRouteAndTheRestMoveUp() throws {
        let w = try world()
        var d = w.data
        let sites = w.sites, jobs = w.jobs
        d.ensurePortalLinks(now: day)
        let i = try XCTUnwrap(d.jobs.firstIndex { $0.id == jobs[2].id })
        d.jobs[i].status = .done
        let r = try XCTUnwrap(route(d, now: day.addingTimeInterval(2 * 3600)))
        XCTAssertEqual(r.stops.map(\.siteID), [sites[0].id, sites[1].id])
        XCTAssertEqual(r.doneSiteIDs, [sites[2].id])
        XCTAssertEqual(r.start, day.addingTimeInterval(2 * 3600))                   // later in the day, times start from now
        let snap = PortalSnapshotBuilder.build(data: d, storm: nil, routeDay: r, now: day, timeZone: utc)
        let byLabel = Dictionary(uniqueKeysWithValues: snap.sites.map { ($0.label, $0) })
        XCTAssertEqual(byLabel["9 Oak St"]?.status, .done)
        XCTAssertEqual(byLabel["9 Oak St"]?.detail, "Done today.")
        XCTAssertEqual(byLabel["9 Oak St"]?.canRequest, false)
        XCTAssertEqual(byLabel["14 Elm Ave"]?.stopsAhead, 0)
        XCTAssertEqual(byLabel["22 Pine Rd"]?.stopsAhead, 1)
        // The site with no job today is still on the pages (its season link works), just not on the way.
        XCTAssertEqual(byLabel["5 Birch Ln"]?.status, .notExpected)
        XCTAssertEqual(byLabel["5 Birch Ln"]?.detail, "No visit is planned for today. You can ask for service below.")
        XCTAssertNil(byLabel["5 Birch Ln"]?.stopsAhead)
        XCTAssertTrue(byLabel["5 Birch Ln"]?.eta.isEmpty ?? false)
    }

    func testInAStormRouteStopsAreOnTheWayEvenUnderTheTriggerAndAStormRouteWins() throws {
        let w = try world()
        var d = w.data
        let sites = w.sites, spare = w.spare
        d.ensurePortalLinks(now: day)
        let r = try XCTUnwrap(route(d))
        let storm = StormEvent(name: "Nov 18", start: day, forecastInches: 1)
        // Nothing passes the trigger, but every route stop is still planned, with the route's times.
        let snap = PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 1, servedSiteIDs: [], visitStormName: "Nov 18",
                                               routeDay: r, now: day, timeZone: utc)
        XCTAssertEqual(snap.storm.id, storm.id.uuidString)
        XCTAssertNil(snap.storm.kind)
        let byLabel = Dictionary(uniqueKeysWithValues: snap.sites.map { ($0.label, $0) })
        XCTAssertEqual(byLabel["14 Elm Ave"]?.status, .planned)
        XCTAssertEqual(byLabel["14 Elm Ave"]?.stopsAhead, 1)
        XCTAssertEqual(byLabel["5 Birch Ln"]?.status, .notExpected)
        XCTAssertTrue(byLabel["5 Birch Ln"]?.detail.contains("inch trigger") ?? false)
        // A storm route planned on the storm screen (by site) still decides the times for the sites it covers.
        let storm2 = PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 1, servedSiteIDs: [spare.id], visitStormName: "Nov 18",
                                                 routeStart: day, arrivalOffsets: [spare.id: 600, sites[0].id: 1200], routeDay: r, now: day, timeZone: utc)
        let byLabel2 = Dictionary(uniqueKeysWithValues: storm2.sites.map { ($0.label, $0) })
        XCTAssertEqual(byLabel2["5 Birch Ln"]?.stopsAhead, 0)
        XCTAssertEqual(byLabel2["14 Elm Ave"]?.stopsAhead, 1)
        XCTAssertEqual(byLabel2["9 Oak St"]?.stopsAhead, 0)                        // not in the storm route: the day's route
        // A logged storm visit still marks the site done.
        d.visitLog.append(VisitRecord(siteID: sites[0].id, crewMemberName: "Sam", stormID: "Nov 18", arrival: day, departure: day + 600))
        let after = PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 1, visitStormName: "Nov 18", routeDay: r, now: day, timeZone: utc)
        XCTAssertEqual(after.sites.first { $0.label == "14 Elm Ave" }?.status, .done)
    }

    func testNoRouteWhenTheDayHasNoClientStops() {
        var d = AppData()
        d.depot = Coordinate(latitude: 0, longitude: 0)
        XCTAssertNil(d.portalRouteDay(on: day, now: day, calendar: cal))
        _ = try? d.addAdHocStop(address: "Town dump", coordinate: Coordinate(latitude: 0, longitude: 1), on: day, now: day, calendar: cal)
        XCTAssertNil(d.portalRouteDay(on: day, now: day, calendar: cal))      // a one-off stop alone has no client page
    }
}
