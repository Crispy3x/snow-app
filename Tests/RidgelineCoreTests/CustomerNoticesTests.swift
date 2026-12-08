import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

private final class NoticeHTTP: HTTPClient, @unchecked Sendable {
    var status = 200
    var body = Data("{}".utf8)
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        return (body, status)
    }
}

/// Ridgeline Ops Pro, phase 6: what goes to the client page (history, photos, invoices, quotes) and who may get automatic
/// emails (CustomerNotices.swift). The server side is tested in server/test/history.test.mjs and notices.test.mjs.
final class CustomerNoticesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    private let utc = TimeZone(identifier: "UTC")!

    private func photo(_ kind: PhotoKind, _ n: Int) -> PhotoRef {
        PhotoRef(kind: kind, filename: "\(n).jpg", capturedAt: t0, sha256: String(repeating: String(n % 10), count: 64))
    }

    /// Pat (agreed to email), Dana (no consent), Lee (switched off), a lead, and Sam who asked to stop.
    private func world() -> (AppData, [Customer], [Site]) {
        var d = AppData()
        d.companyName = "Ridge Plow"
        let pat = Customer(name: "Pat Miller", email: "pat@example.com", emailConsent: true)
        let dana = Customer(name: "Dana Reyes", email: "dana@example.com")
        var lee = Customer(name: "Lee Park", email: "lee@example.com", emailConsent: true); lee.autoEmailsOff = true
        let lead = Customer(name: "New Lead", email: "lead@example.com", emailConsent: true, isLead: true)
        let sam = Customer(name: "Sam Stop", email: "sam@example.com", emailConsent: true, optedOutAt: t0)
        let people = [pat, dana, lee, lead, sam]
        let sites = people.enumerated().map { i, c in Site(customerID: c.id, address: "\(i + 1) Elm Ave", triggerInches: 2) }
        d.customers = people; d.sites = sites
        d.ensurePortalLinks(now: t0)
        return (d, people, sites)
    }

    func testOldDataLoadsWithDefaultsAndClientsKeepTheirJSON() throws {
        let d = try JSONDecoder().decode(AppData.self, from: Data("{}".utf8))
        XCTAssertFalse(d.customerNotices.anyEmailOn)
        XCTAssertTrue(d.customerNotices.reportReview)                 // office review first unless changed
        XCTAssertTrue(d.customerNotices.sharePhotos)                  // photos on client pages: on by default
        let partial = try JSONDecoder().decode(CustomerNoticeSettings.self, from: Data(#"{"onMyWay":true,"hiddenVisitIDs":"bad"}"#.utf8))
        XCTAssertTrue(partial.onMyWay)
        XCTAssertEqual(partial.hiddenVisitIDs, [])
        // A client saved before the per-client switch writes back the same JSON, so team sync sees no change.
        let c = Customer(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Acme", email: "a@example.com")
        let json = String(data: try JSONEncoder().encode(c), encoding: .utf8)!
        XCTAssertFalse(json.contains("autoEmailsOff"))
        var off = c; off.autoEmailsOff = true
        let back = try JSONDecoder().decode(Customer.self, from: try JSONEncoder().encode(off))
        XCTAssertTrue(back.autoEmailsOff)
        XCTAssertEqual(back, off)
        XCTAssertEqual(try JSONDecoder().decode(Customer.self, from: Data(json.utf8)), c)
    }

    func testOnlyClientsWhoMayBeEmailedAreSentWithTheirTokenAndFirstName() {
        var (d, people, _) = world()
        // Nothing is turned on: no addresses leave the phone, and no tokens are made.
        XCTAssertFalse(d.ensureNoticeTokens(now: t0))
        XCTAssertTrue(CustomerNotices.clientData(data: d, now: t0, timeZone: utc).pages.allSatisfy { $0.email == nil && $0.unsub == nil })
        d.customerNotices.serviceReport = true
        XCTAssertTrue(d.ensureNoticeTokens(now: t0))
        XCTAssertEqual(d.clientBlasts.tokens.map(\.customerID), [people[0].id])         // Pat only
        XCTAssertFalse(d.ensureNoticeTokens(now: t0))                                   // once
        let data = CustomerNotices.clientData(data: d, now: t0, timeZone: utc)
        XCTAssertEqual(data.pages.count, 4)                                             // Sam asked to stop: no page at all
        let withEmail = data.pages.filter { $0.email != nil }
        XCTAssertEqual(withEmail.map(\.email), ["pat@example.com"])
        XCTAssertEqual(withEmail.first?.name, "Pat")
        XCTAssertEqual(withEmail.first?.unsub, d.clientBlasts.tokens.first?.token)
        XCTAssertEqual(data.settings, PortalClientDataSettings(onMyWay: false, report: true, reportReview: true, reminders: false, sharePhotos: true))
        XCTAssertTrue(["UTC", "GMT"].contains(data.timeZone))                         // Linux names UTC "GMT"; both are valid IANA names
        XCTAssertNil(CustomerNotices.blocker(people[0], settings: d.customerNotices))
        XCTAssertEqual(CustomerNotices.blocker(people[1], settings: d.customerNotices), "Record the client's email consent to send these.")
        XCTAssertEqual(CustomerNotices.blocker(people[2], settings: d.customerNotices), "Switched off for this client.")
        XCTAssertEqual(CustomerNotices.blocker(people[3], settings: d.customerNotices), "Leads get no automatic emails.")
        XCTAssertEqual(CustomerNotices.blocker(people[4], settings: d.customerNotices), "This client asked to stop emails.")
        // The same data twice has the same fingerprint; a change does not.
        XCTAssertEqual(CustomerNotices.fingerprint(data), CustomerNotices.fingerprint(CustomerNotices.clientData(data: d, now: t0, timeZone: utc)))
        d.customers[0].autoEmailsOff = true
        let after = CustomerNotices.clientData(data: d, now: t0, timeZone: utc)
        XCTAssertNotEqual(CustomerNotices.fingerprint(data), CustomerNotices.fingerprint(after))
        XCTAssertTrue(after.pages.allSatisfy { $0.email == nil })
    }

    func testAnEmailUnsubscribeStopsEmailsButKeepsThePageAndCanBeUndone() throws {
        var (d, people, sites) = world()
        d.customerNotices.serviceReport = true
        _ = d.ensureNoticeTokens(now: t0)
        let token = try XCTUnwrap(d.clientBlasts.tokens.first { $0.customerID == people[0].id }?.token)
        XCTAssertEqual(d.applyBlastOptOuts([(token, t0)]), 1)
        let pat = d.customers[0]
        XCTAssertNil(pat.optedOutAt)
        XCTAssertTrue(pat.emailStopped)
        XCTAssertFalse(CustomerNotices.canEmail(pat))
        XCTAssertEqual(CustomerNotices.blocker(pat, settings: d.customerNotices), "This client unsubscribed from emails. Their page stays open.")
        let data = CustomerNotices.clientData(data: d, now: t0, timeZone: utc)
        XCTAssertEqual(data.pages.count, 4)                                             // Pat's page is still there
        XCTAssertTrue(data.pages.allSatisfy { $0.email == nil })                        // and the server forgets the address
        let snap = PortalSnapshotBuilder.build(data: d, storm: nil, now: t0, timeZone: utc)
        let patPage = try XCTUnwrap(d.portalLinks.first { $0.siteID == sites[0].id }?.token)
        XCTAssertTrue(snap.sites.contains { $0.token == patPage })
        let json = try JSONEncoder().encode(pat)
        XCTAssertEqual(try JSONDecoder().decode(Customer.self, from: json).emailsStoppedAt, t0)
        // A resubscribe older than the unsubscribe is ignored; a newer one starts emails again.
        XCTAssertEqual(d.applyEmailResubscribes([(token, t0.addingTimeInterval(-60))]), 0)
        XCTAssertEqual(d.applyEmailResubscribes([(token, t0.addingTimeInterval(60))]), 1)
        XCTAssertNil(d.customers[0].emailsStoppedAt)
        XCTAssertTrue(CustomerNotices.canEmail(d.customers[0]))
    }

    func testClientsStoppedByAnEarlierEmailUnsubscribeGetTheirPageBack() throws {
        var (d, people, _) = world()
        d.customerNotices.serviceReport = true
        _ = d.ensureNoticeTokens(now: t0)
        let token = try XCTUnwrap(d.clientBlasts.tokens.first?.token)
        // Before this change the link set optedOutAt to the time it was used (the saved file keeps whole seconds).
        let usedAt = t0.addingTimeInterval(0.4)
        d.customers[0].optedOutAt = t0
        XCTAssertEqual(d.applyBlastOptOuts([(token, usedAt)]), 1)
        XCTAssertNil(d.customers[0].optedOutAt)
        XCTAssertEqual(d.customers[0].emailsStoppedAt, usedAt)
        // A client who asked to stop by another way (a different time) keeps optedOutAt and has no page.
        d.ensureBlastTokens(for: [people[4].id], now: t0)
        let samToken = try XCTUnwrap(d.clientBlasts.tokens.first { $0.customerID == people[4].id }?.token)
        XCTAssertEqual(d.applyBlastOptOuts([(samToken, t0.addingTimeInterval(3_600))]), 0)
        XCTAssertNotNil(d.customers[4].optedOutAt)
    }

    func testBillsCarryTheDueDayAutopayAndTheLastManualReminder() throws {
        var (d, people, sites) = world()
        var due = Invoice(number: "INV-0007", customerID: people[0].id, siteID: sites[0].id, issueDate: t0, dueDate: t0 + 10 * 86_400,
                          lines: [InvoiceLineItem(description: "Storm Jan 3", amount: Money(dollars: 125))])
        try due.markSent(at: t0)
        due.payToken = "PayToken0000000000000001"
        d.invoices = [due]
        d.reminderLog = [ReminderRecord(invoiceNumber: "INV-0007", sentAt: t0 + 3600)]
        var bill = try XCTUnwrap(CustomerNotices.clientData(data: d, now: t0, timeZone: utc).pages.first { $0.label == "1 Elm Ave" }?.bills.first)
        XCTAssertEqual(bill.dueDate, "2027-01-25")
        XCTAssertNil(bill.autopay)
        XCTAssertEqual(bill.lastReminderAt, Int64((t0.timeIntervalSince1970 + 3600) * 1000))
        // Card payments on, a saved card for Pat and automatic payments allowed: the bill says so (no reminders before the charge).
        d.onlinePayments.enabled = true; d.onlinePayments.chargesEnabled = true; d.onlinePayments.accountID = "acct_1"
        d.onlinePayments.autopayEnabled = true
        d.onlinePayments.savedCards[people[0].id.uuidString.lowercased()] = "Visa ending 4242"
        bill = try XCTUnwrap(CustomerNotices.clientData(data: d, now: t0, timeZone: utc).pages.first { $0.label == "1 Elm Ave" }?.bills.first)
        XCTAssertEqual(bill.autopay, true)
        XCTAssertEqual(bill.payURL, "/p/PayToken0000000000000001")
        // The JSON leaves the new fields out when there is nothing to say (older servers never see them).
        let paid = PortalBill(number: "X", label: "x", total: "", status: "Paid", due: "", payURL: nil)
        XCTAssertFalse(String(data: try JSONEncoder().encode(paid), encoding: .utf8)!.contains("dueDate"))
    }

    func testQuotesListOpenAndSignedOnesForTheRightProperty() throws {
        var (d, people, sites) = world()
        func quote(_ n: String, address: String) -> Quote {
            var q = Quote(number: n, customerID: people[0].id, address: address, season: "2026-27", terms: .seasonal(total: Money(dollars: 1400)), createdAt: t0)
            q.publicToken = "QuoteToken0000000000000\(n.suffix(1))"
            return q
        }
        var open = quote("Q-1", address: sites[0].address); open.markSent(at: t0)
        let draft = quote("Q-2", address: sites[0].address)
        var signed = quote("Q-3", address: sites[0].address); signed.markSent(at: t0); try signed.accept(at: t0 + 60)
        var declined = quote("Q-4", address: sites[0].address); declined.markSent(at: t0); try declined.decline(at: t0 + 60)
        var unpublished = quote("Q-5", address: sites[0].address); unpublished.markSent(at: t0); unpublished.publicToken = nil
        d.quotes = [open, draft, signed, declined, unpublished]
        let quotes = try XCTUnwrap(CustomerNotices.clientData(data: d, now: t0 + 120, timeZone: utc).pages.first { $0.label == "1 Elm Ave" }?.quotes)
        XCTAssertEqual(Set(quotes.map(\.number)), ["Q-1", "Q-3"])
        XCTAssertEqual(quotes.first { $0.number == "Q-1" }?.status, "open")
        XCTAssertEqual(quotes.first { $0.number == "Q-3" }?.status, "accepted")
        XCTAssertEqual(quotes.first { $0.number == "Q-1" }?.total, "$1,400.00")
        XCTAssertEqual(quotes.first { $0.number == "Q-1" }?.validUntil, "Feb 14, 2027")
        d.profile.portalShowsAmounts = false
        XCTAssertTrue(CustomerNotices.clientData(data: d, now: t0 + 120, timeZone: utc).pages.flatMap(\.quotes).allSatisfy { $0.total.isEmpty })
        // A client with two properties: each quote goes on the page of its own address.
        d.sites.append(Site(customerID: people[0].id, address: "99 Lake Rd", triggerInches: 2))
        d.ensurePortalLinks(now: t0)
        let pages = CustomerNotices.clientData(data: d, now: t0 + 120, timeZone: utc).pages
        XCTAssertEqual(pages.first { $0.label == "99 Lake Rd" }?.quotes.count, 0)
        XCTAssertEqual(pages.first { $0.label == "1 Elm Ave" }?.quotes.count, 2)
    }

    func testHistorySharesBeforeAndAfterPhotosOnlyAndFirstNames() throws {
        var (d, _, sites) = world()
        let v = VisitRecord(siteID: sites[0].id, crewMemberName: "Sam Ortiz", stormID: "Jan 14", arrival: t0 - 3600, departure: t0 - 1800,
                            snowDepthInches: 4.5, photos: [photo(.before, 1), photo(.gate, 2), photo(.after, 3), photo(.damage, 4)],
                            note: "Customer's car blocked the bay", crewNames: ["Sam Ortiz", "Jo Lee"], servicesDone: ["Plow driveway", "Salt walks"],
                            materials: [VisitMaterialEntry(type: .rockSalt, quantity: 150, unit: .pounds)])
        let skipped = VisitRecord(siteID: sites[0].id, crewMemberName: "Sam", stormID: "Jan 14", arrival: t0 - 7200, status: .skipped(reason: "Not needed"),
                                  outcome: .customerDeclined)
        let old = VisitRecord(siteID: sites[0].id, crewMemberName: "Sam", stormID: "2025", arrival: t0 - 400 * 86_400)
        let elsewhere = VisitRecord(siteID: sites[4].id, crewMemberName: "Sam", stormID: "Jan 14", arrival: t0 - 600)     // Sam asked to stop: no page
        for r in [v, skipped, old, elsewhere] { d.visitLog.append(r) }
        XCTAssertTrue(d.stampVisitWeather(visitID: v.id, weather: VerifiedWeather(retrievedAt: t0, forTime: v.arrival, lookup: Coordinate(latitude: 44.48, longitude: -73.21),
            station: VerifiedWeatherStation(id: "KBTV", name: "Burlington", latitude: 44.468, longitude: -73.150, distanceMiles: 3.1),
            observation: VerifiedWeatherObservation(observedAt: v.arrival, temperatureF: 28, presentWeather: "Light Snow"), grid: nil)))
        let visits = CustomerNotices.history(data: d, now: t0)
        XCTAssertEqual(visits.count, 2)
        let done = try XCTUnwrap(visits.first)
        XCTAssertEqual(done.id, v.id.uuidString.lowercased())
        XCTAssertEqual(done.ref, sites[0].id.uuidString.lowercased())
        XCTAssertEqual(done.at, Int64((t0.timeIntervalSince1970 - 3600) * 1000))
        XCTAssertEqual(done.crew, ["Sam", "Jo"])
        XCTAssertEqual(done.services, ["Plow driveway", "Salt walks"])
        XCTAssertEqual(done.depthInches, 4.5)
        XCTAssertTrue(done.materials.contains("150"))
        XCTAssertTrue(done.weather.contains("KBTV"))
        XCTAssertEqual(done.photos.map(\.kind), ["before", "after"])                     // never gate or damage photos
        XCTAssertEqual(done.photos.first?.id, CustomerNotices.photoID(visitID: v.id, photo: photo(.before, 1)))
        XCTAssertEqual(done.photos.first?.id.count, 32)
        XCTAssertFalse(done.photos.contains { $0.id.contains("1.jpg") })
        let encoded = String(data: try JSONEncoder().encode(visits), encoding: .utf8)!
        XCTAssertFalse(encoded.contains("blocked the bay"))                             // crew notes stay private
        XCTAssertFalse(encoded.contains("Ortiz"))
        XCTAssertEqual(visits[1].status, "skipped")
        XCTAssertEqual(visits[1].reason, "Service declined at the property: Not needed")
        XCTAssertNil(visits[1].depthInches)
        // Hidden by the office: the owner's phone says so; a crew phone never decides it.
        d.setVisitHiddenOnPortal(v.id, hidden: true)
        XCTAssertTrue(CustomerNotices.history(data: d, now: t0).first?.hidden == true)
        XCTAssertTrue(CustomerNotices.history(data: d, now: t0, crewPhone: true).first?.hidden == false)
        XCTAssertNil(CustomerNotices.historyUpload(data: d, now: t0, crewPhone: true).sharePhotos)
        XCTAssertEqual(CustomerNotices.historyUpload(data: d, now: t0, timeZone: utc).sharePhotos, true)
        XCTAssertEqual(CustomerNotices.history(data: d, siteIDs: [sites[1].id], now: t0).count, 0)
        d.setVisitHiddenOnPortal(v.id, hidden: false)
        XCTAssertFalse(d.isVisitHiddenOnPortal(v.id))
        // A crew phone has no page links of the business: it still sends its visits by site id (the server keeps the ones with a page).
        d.portalLinks = []
        XCTAssertTrue(CustomerNotices.history(data: d, now: t0).isEmpty)
        XCTAssertEqual(CustomerNotices.history(data: d, now: t0, crewPhone: true).count, 2)            // never Sam's, who asked to stop
        XCTAssertEqual(PortalHistory.recentlyVisitedSites(data: d, now: t0), [sites[0].id, sites[4].id])
    }

    func testPhotosAreUploadedOnceAndOnlyWhenThisPhoneHasThem() {
        var (d, _, sites) = world()
        let v = VisitRecord(siteID: sites[0].id, crewMemberName: "Sam", stormID: "x", arrival: t0, photos: [photo(.before, 1), photo(.after, 2)])
        d.visitLog.append(v)
        let ids = CustomerNotices.history(data: d, now: t0).flatMap(\.photos).map(\.id)
        var uploads = CustomerNotices.photosToUpload(data: d, needed: ids + ["f" + String(repeating: "0", count: 31)], available: { $0.kind == .after })
        XCTAssertEqual(uploads.map(\.kind), ["after"])                                   // the before photo is not on this phone
        XCTAssertEqual(uploads.first?.visitID, v.id.uuidString.lowercased())
        XCTAssertEqual(uploads.first?.ref, sites[0].id.uuidString.lowercased())
        d.markPortalPhotosUploaded(uploads.map(\.id))
        uploads = CustomerNotices.photosToUpload(data: d, needed: ids, available: { _ in true })
        XCTAssertEqual(uploads.map(\.kind), ["before"])
        d.markPortalPhotosUploaded((0..<CustomerNoticeSettings.photoMemory + 5).map { String($0) })
        XCTAssertEqual(d.customerNotices.uploadedPhotoIDs.count, CustomerNoticeSettings.photoMemory)
    }

    func testInvoicePDFsAreUploadedAgainOnlyWhenTheInvoiceChanges() throws {
        var (d, people, sites) = world()
        var inv = Invoice(number: "INV-0009", customerID: people[0].id, siteID: sites[0].id, issueDate: t0, dueDate: t0 + 86_400,
                          lines: [InvoiceLineItem(description: "Storm", amount: Money(dollars: 80))])
        let draft = Invoice(number: "INV-0010", customerID: people[0].id, siteID: sites[0].id, issueDate: t0, dueDate: t0,
                            lines: [InvoiceLineItem(description: "Draft", amount: Money(dollars: 10))])
        try inv.markSent(at: t0)
        d.invoices = [inv, draft]
        var todo = CustomerNotices.pdfsToUpload(data: d)
        XCTAssertEqual(todo.map(\.number), ["INV-0009"])                                  // drafts are never on client pages
        d.markPortalPDFUploaded(todo[0].key)
        XCTAssertTrue(CustomerNotices.pdfsToUpload(data: d).isEmpty)
        try d.invoices[0].record(ManualPayment(amount: Money(dollars: 80), date: t0, method: .check))
        todo = CustomerNotices.pdfsToUpload(data: d)
        XCTAssertEqual(todo.map(\.number), ["INV-0009"])                                  // paid now: the PDF says so
        d.markPortalPDFUploaded(todo[0].key)
        XCTAssertEqual(d.customerNotices.uploadedPDFs.count, 1)
    }

    func testTheServerLogLandsOnTheClientRecordOnce() {
        var (d, people, sites) = world()
        let token = d.portalLinks.first { $0.siteID == sites[0].id }!.token
        let page = PortalNoticeLogPage(entries: [
            PortalNoticeLogWire(seq: 4, at: "2027-01-15T08:05:00.000Z", token: token, kind: "onMyWay", status: "sent", subject: "On the way to 1 Elm Ave"),
            PortalNoticeLogWire(seq: 5, at: "2027-01-15T09:00:00.000Z", token: token, kind: "reminder", status: "sent", invoice: "INV-0007", stage: "overdue7"),
            PortalNoticeLogWire(seq: 6, at: "2027-01-15T09:30:00.000Z", token: token, kind: "report", status: "unsubscribed"),
            PortalNoticeLogWire(seq: 7, at: "2027-01-15T09:31:00.000Z", token: "UnknownToken00000000000000", kind: "report", status: "sent"),
        ], cursor: 7, more: false)
        XCTAssertEqual(d.applyNoticeLog(page), 4)
        XCTAssertEqual(d.applyNoticeLog(page), 0)                                         // each once
        XCTAssertEqual(d.customerNotices.logCursor, 7)
        let mine = d.noticeLog(forCustomer: people[0].id)
        XCTAssertEqual(mine.map(\.id), [6, 5, 4])                                        // newest first
        XCTAssertEqual(mine[0].title, "Service report not sent: they unsubscribed")
        XCTAssertTrue(mine[0].isProblem)
        XCTAssertEqual(mine[1].title, "Payment reminder (7 days late) sent")
        XCTAssertEqual(mine[2].title, "On my way sent")
        XCTAssertEqual(mine[2].at, Date(timeIntervalSince1970: 1_800_000_300))
        XCTAssertEqual(d.customerNotices.log.first { $0.id == 7 }?.customerID, nil)
        let rows = d.reportRows([PortalPendingReport(id: "r1", token: token, visit: "v", label: "1 Elm Ave", readyAt: "", when: "Fri, Jan 15 7:00 AM",
                                                     services: ["Plow"], photos: 2, weather: true)])
        XCTAssertEqual(rows.first?.clientName, "Pat Miller")
        XCTAssertEqual(rows.first?.detail, "Plow \u{00B7} 2 photos \u{00B7} weather in")
    }

    func testServerCallsSendTheRightRequests() async throws {
        let http = NoticeHTTP()
        let client = PortalClient(baseURL: URL(string: "https://ridge.example")!, token: "key", client: http)
        http.body = Data(#"{"stored":1,"ignored":0,"needPhotos":["abc"]}"#.utf8)
        let need = try await client.putHistory(PortalHistoryUpload(timeZone: "UTC", sharePhotos: true, visits: []))
        XCTAssertEqual(need, ["abc"])
        XCTAssertEqual(http.requests.last?.httpMethod, "PUT")
        XCTAssertEqual(http.requests.last?.url?.path, "/v1/portal/history")
        let upload = PortalPhotoUpload(id: String(repeating: "a", count: 32), ref: "ref-1234", visitID: "v-1", kind: "after", photo: photo(.after, 1))
        http.body = Data("{}".utf8)
        try await client.putPhoto(upload, jpeg: Data([0xff, 0xd8, 0xff]))
        let r = try XCTUnwrap(http.requests.last)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer key")
        XCTAssertEqual(r.url?.path, "/v1/portal/photos/\(upload.id)")
        XCTAssertTrue(r.url?.query?.contains("kind=after") == true)
        http.status = 507
        do { try await client.putPhoto(upload, jpeg: Data()); XCTFail("full storage must throw") } catch { XCTAssertEqual(error as? PortalError, .server(507)) }
        http.status = 200
        http.body = Data(#"{"sent":1,"already":0,"results":["sent"]}"#.utf8)
        let site = UUID()
        let sent = try await client.sendOnMyWay(siteIDs: [site], arrival: t0, timeZone: utc)
        XCTAssertEqual(sent, 1)
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(http.requests.last?.httpBody)) as? [String: Any]
        XCTAssertEqual(body?["refs"] as? [String], [site.uuidString.lowercased()])
        XCTAssertEqual((body?["arrival"] as? NSNumber)?.int64Value, Int64(t0.timeIntervalSince1970 * 1000))
        http.body = Data(#"{"sent":2,"results":[],"limited":true}"#.utf8)
        let result = try await client.sendReports(ids: [], all: true)
        XCTAssertEqual(result.sent, 2)
        XCTAssertTrue(result.limited)
        http.body = Data(#"{"emailReady":true,"contacts":3,"pendingReports":2,"sentToday":5,"dailyCap":500,"settings":{}}"#.utf8)
        let status = try await client.noticeStatus()
        XCTAssertEqual(status.pendingReports, 2)
        http.body = Data(#"{"stored":2,"made":0,"ignored":0,"contacts":1,"emailReady":true}"#.utf8)
        let put = try await client.putClientData(CustomerNotices.clientData(data: world().0, now: t0, timeZone: utc))
        XCTAssertEqual(put.contacts, 1)
        XCTAssertTrue(put.emailReady)
    }
}
