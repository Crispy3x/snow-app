import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

private final class BlastHTTP: HTTPClient, @unchecked Sendable {
    var replies: [(String, Int)] = []
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        let r = replies.isEmpty ? ("{}", 500) : replies.removeFirst()
        return (Data(r.0.utf8), r.1)
    }
}

final class ClientBlastTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// Ann: email consent, contract, owes $120. Bob: SMS only, no contract. Cy: opted out. Di: consent, bad email. Lee: a lead.
    func sample() -> (AppData, ann: UUID, bob: UUID, cy: UUID, di: UUID, lee: UUID) {
        var d = AppData()
        d.companyName = "Ridge Plow"
        let ann = Customer(name: "Ann Lee", phone: "612-555-0101", email: "ann@example.com", emailConsent: true)
        let bob = Customer(name: "Bob Ray", phone: "612-555-0102", email: "bob@example.com", smsConsent: true)
        let cy = Customer(name: "Cy Moe", email: "cy@example.com", emailConsent: true, optedOutAt: now.addingTimeInterval(-86_400))
        let di = Customer(name: "Di Fox", email: "not-an-email", emailConsent: true)
        let lee = Customer(name: "Lee Lead", email: "lee@example.com", emailConsent: true, isLead: true)
        d.customers = [bob, ann, cy, di, lee]
        let annSite = Site(customerID: ann.id, address: "1 Oak St")
        let bobSite = Site(customerID: bob.id, address: "2 Elm Ave")
        d.sites = [annSite, bobSite]
        d.contracts = [SnowContract(siteID: annSite.id, season: "2026-27", terms: .perPush(rate: Money(dollars: 45)))]
        var inv = Invoice(number: "INV-1", customerID: ann.id, siteID: annSite.id, issueDate: now.addingTimeInterval(-86_400),
                          dueDate: now.addingTimeInterval(13 * 86_400), lines: [InvoiceLineItem(description: "Push", amount: Money(dollars: 120))])
        try? inv.markSent(at: now.addingTimeInterval(-86_400))
        d.invoices = [inv]
        let job = try! d.addJob(title: "Plow", kind: .snowPlowing, customerID: bob.id, siteID: bobSite.id, start: now.addingTimeInterval(-2 * 86_400), now: now)
        try! d.setJobStatus(.done, id: job.id)
        return (d, ann.id, bob.id, cy.id, di.id, lee.id)
    }

    // MARK: directory

    func testRowsLeaveOutLeadsAndWorkOutMoneyContractAndService() {
        let (d, ann, bob, _, _, lee) = sample()
        let rows = ClientDirectory.rows(data: d, now: now, calendar: utc)
        XCTAssertEqual(rows.count, 4)
        XCTAssertFalse(rows.contains { $0.id == lee })
        let a = rows.first { $0.id == ann }!
        XCTAssertEqual(a.balance, Money(dollars: 120))
        XCTAssertEqual(a.contractLabel, "Per push")
        XCTAssertEqual(a.address, "1 Oak St")
        XCTAssertTrue(a.canEmail)
        let b = rows.first { $0.id == bob }!
        XCTAssertNil(b.contractLabel)
        XCTAssertEqual(b.serviceKind, .snowPlowing)
        XCTAssertEqual(b.lastService, now.addingTimeInterval(-2 * 86_400))
        XCTAssertFalse(b.canEmail)                                    // no email consent
        let stats = ClientDirectory.stats(rows)
        XCTAssertEqual(stats.total, 4); XCTAssertEqual(stats.activeContracts, 1); XCTAssertEqual(stats.owingCount, 1)
        XCTAssertEqual(stats.owed, Money(dollars: 120))
    }

    func testFiltersSearchAndSort() {
        let (d, ann, bob, cy, di, _) = sample()
        let rows = ClientDirectory.rows(data: d, now: now, calendar: utc)
        XCTAssertEqual(ClientDirectory.filter(rows, segment: .activeContract).map(\.id), [ann])
        XCTAssertEqual(Set(ClientDirectory.filter(rows, segment: .noContract).map(\.id)), [bob, cy, di])
        XCTAssertEqual(ClientDirectory.filter(rows, segment: .hasBalance).map(\.id), [ann])
        XCTAssertEqual(Set(ClientDirectory.filter(rows, segment: .noConsent).map(\.id)), [bob, cy])
        XCTAssertEqual(ClientDirectory.filter(rows, segment: .all, query: "elm").map(\.id), [bob])          // address
        XCTAssertEqual(ClientDirectory.filter(rows, segment: .all, query: "ANN@").map(\.id), [ann])        // email, any case
        XCTAssertEqual(ClientDirectory.filter(rows, segment: .all, query: "5550102").map(\.id), [bob])     // phone digits
        XCTAssertEqual(ClientDirectory.sort(rows, by: .name).map(\.name), ["Ann Lee", "Bob Ray", "Cy Moe", "Di Fox"])
        XCTAssertEqual(ClientDirectory.sort(rows, by: .balance).first?.id, ann)
        XCTAssertEqual(ClientDirectory.sort(rows, by: .lastService).first?.id, bob)
    }

    func testBalanceIsHiddenFromSomeoneWhoMayNotSeeRevenue() {
        var (d, ann, _, _, _, _) = sample()
        let member = TeamMember(name: "Sam", role: .crewMember, permissions: [.viewClients], status: .active, createdAt: now)
        d.team = [member]
        d.session = AppSession(role: .employee, memberID: member.id, startedAt: now)
        XCTAssertFalse(d.can(.viewRevenue))
        XCTAssertEqual(ClientDirectory.rows(data: d, now: now).first { $0.id == ann }?.balance, .zero)
    }

    // MARK: audience and plan

    func testAudienceUsesSelectionOrSegment() {
        let (d, ann, bob, cy, di, lee) = sample()
        XCTAssertEqual(ClientBlast.audience(data: d, now: now), [ann, bob, cy, di])
        XCTAssertEqual(ClientBlast.audience(data: d, segment: .hasBalance, now: now), [ann])
        XCTAssertEqual(ClientBlast.audience(data: d, selected: [bob, lee, cy], now: now), [bob, cy])    // never a lead
    }

    func testPlanSendsOnlyToConsentedValidNotOptedOutAndCountsSkips() {
        let (d, ann, bob, cy, di, _) = sample()
        let plan = ClientBlast.plan(data: d, customerIDs: [ann, bob, cy, di, ann], subject: "Hi {first_name}", body: "Hello {name} at {address}. {company}",
                                    urgent: true, now: now, calendar: utc)
        XCTAssertEqual(plan.audienceCount, 4)
        XCTAssertEqual(plan.emails.map(\.customerID), [ann])
        XCTAssertEqual(plan.emails.first?.subject, "Hi Ann")
        XCTAssertEqual(plan.emails.first?.body, "Hello Ann Lee at 1 Oak St. Ridge Plow")
        XCTAssertEqual(plan.skippedCount(.noConsent), 1)       // Bob agreed to texts, not email
        XCTAssertEqual(plan.skippedCount(.optedOut), 1)
        XCTAssertEqual(plan.skippedCount(.noValidEmail), 1)
        XCTAssertEqual(plan.summary, "4 clients \u{00B7} 1 email \u{00B7} 3 skipped (asked to stop, no email consent, no valid email)")
    }

    func testOptOutBeatsConsentAndSharedAddressGetsOneEmail() {
        var (d, ann, _, _, _, _) = sample()
        let twin = Customer(name: "Ann's Office", email: "ann@example.com", emailConsent: true)
        d.customers.append(twin)
        XCTAssertEqual(ClientBlast.plan(data: d, customerIDs: [ann, twin.id], subject: "s", body: "b", urgent: true, now: now).emails.count, 1)
        d.customers[d.customers.firstIndex { $0.id == ann }!].optedOutAt = now
        let plan = ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", urgent: true, now: now)
        XCTAssertTrue(plan.emails.isEmpty)
        XCTAssertEqual(plan.skipped.first?.reason, .optedOut)
    }

    func testQuietHoursHoldUnlessUrgent() {
        var (d, ann, _, _, _, _) = sample()
        d.broadcastSettings.quietHours = QuietHours(startHour: 21, endHour: 6)
        let late = utc.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 23))!
        let held = ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", now: late, calendar: utc)
        XCTAssertEqual(held.heldUntil, utc.date(from: DateComponents(year: 2027, month: 1, day: 11, hour: 6)))
        XCTAssertNil(ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", urgent: true, now: late, calendar: utc).heldUntil)
        let noon = utc.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 12))!
        XCTAssertNil(ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", now: noon, calendar: utc).heldUntil)
    }

    func testMergeFallbacksPreviewAndProblems() {
        let (d, _, _, _, _, _) = sample()
        let nobody = Customer(name: " ")
        XCTAssertEqual(ClientBlast.merge("Hi {first_name}, {address}", customer: nobody, data: d), "Hi there, your property")
        let p = ClientBlast.preview(data: d, customerIDs: [], subject: "News from {company}\n", body: "Hi {first_name}")
        XCTAssertEqual(p.subject, "News from Ridge Plow")
        XCTAssertEqual(p.body, "Hi Jordan")
        let test = ClientBlast.testMessage(to: "owner@example.com", data: d, customerIDs: [], subject: "Hi {first_name}", body: "Body", now: now)
        XCTAssertEqual(test.to, "owner@example.com")
        XCTAssertEqual(test.subject, "[Test] Hi Jordan")
        XCTAssertTrue(test.body.hasPrefix("Body\n\n--\nThis is a test."))
        XCTAssertEqual(ClientBlast.problem(subject: " ", body: "x"), "Add a subject.")
        XCTAssertEqual(ClientBlast.problem(subject: "x", body: ""), "Write the message.")
        XCTAssertNil(ClientBlast.problem(subject: "x", body: "y"))
    }

    // MARK: unsubscribe tokens and history

    func testTokensAreMadeOnceAndOptOutsMarkTheClient() throws {
        var (d, ann, bob, _, _, _) = sample()
        d.ensureBlastTokens(for: [ann, bob], now: now)
        let first = d.clientBlasts.tokens
        d.ensureBlastTokens(for: [ann], now: now)
        XCTAssertEqual(d.clientBlasts.tokens, first)
        let annToken = try XCTUnwrap(first.first { $0.customerID == ann }?.token)
        XCTAssertTrue(PortalToken.isWellFormed(annToken))
        XCTAssertEqual(ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", urgent: true, now: now).emails.first?.unsubscribeToken, annToken)
        XCTAssertEqual(d.applyBlastOptOuts([(annToken, now), ("unknown-token-xxxxxxxxxxxxx", now)]), 1)
        // Emails only: the client keeps their page (optedOutAt stays nil), and gets no more blasts.
        XCTAssertNil(d.customers.first { $0.id == ann }?.optedOutAt)
        XCTAssertEqual(d.customers.first { $0.id == ann }?.emailsStoppedAt, now)
        XCTAssertEqual(ClientBlast.plan(data: d, customerIDs: [ann], subject: "s", body: "b", urgent: true, now: now).skipped.first?.reason, .optedOut)
        XCTAssertEqual(d.applyBlastOptOuts([(annToken, now.addingTimeInterval(60))]), 0)     // already stopped: unchanged
        XCTAssertEqual(d.customers.first { $0.id == ann }?.emailsStoppedAt, now)
    }

    func testHistoryIsNewestFirstAndSavedWithTheData() throws {
        var d = AppData()
        d.recordBlast(BlastRecord(sentAt: now, audienceCount: 3, sentCount: 2, subject: "One", message: "m"))
        d.recordBlast(BlastRecord(sentAt: now.addingTimeInterval(60), audienceCount: 5, sentCount: 5, subject: "Two", message: "m"))
        XCTAssertEqual(d.clientBlasts.history.map(\.subject), ["Two", "One"])
        d.ensureBlastTokens(for: [UUID()], now: now)
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.clientBlasts, d.clientBlasts)
        // A file saved before blasts existed still loads.
        let old = try JSONDecoder().decode(AppData.self, from: Data("{}".utf8))
        XCTAssertEqual(old.clientBlasts, ClientBlastState())
    }

    // MARK: server calls

    func testSendBlastPostsEachEmailWithItsTokenAndReadsPartialResults() async throws {
        let http = BlastHTTP()
        http.replies = [(#"{"results":[{"index":0,"ok":true},{"index":1,"ok":false,"error":"unsubscribed"},{"index":2,"ok":false,"error":"daily_limit"}],"sent":1,"limited":1}"#, 200)]
        let client = PortalClient(baseURL: URL(string: "https://ridgelineops.app")!, token: "biz-key", client: http)
        let emails = (0..<3).map { BlastEmail(customerID: UUID(), to: "c\($0)@example.com", subject: "S", body: "B", unsubscribeToken: "Tok\($0)xxxxxxxxxxxxxxxxxxxxx") }
        let r = try await client.sendBlast(emails, company: "Ridge Plow")
        XCTAssertEqual(r.ok, [true, false, false])
        XCTAssertEqual(r.sent, 1); XCTAssertEqual(r.limited, 1); XCTAssertEqual(r.unsubscribed, 1)
        let req = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(req.url?.path, "/v1/send/blast")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer biz-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(body["company"] as? String, "Ridge Plow")
        let first = try XCTUnwrap((body["messages"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["to"] as? String, "c0@example.com")
        XCTAssertEqual(first["unsubscribe"] as? String, "Tok0xxxxxxxxxxxxxxxxxxxxx")
    }

    func testSendBlastStopsAtTheDailyLimitAndReadsUnsubscribes() async throws {
        let http = BlastHTTP()
        http.replies = [(#"{"error":"Daily email limit reached"}"#, 429)]
        let client = PortalClient(baseURL: URL(string: "https://ridgelineops.app")!, token: "k", client: http)
        let emails = (0..<150).map { BlastEmail(customerID: UUID(), to: "c\($0)@example.com", subject: "S", body: "B", unsubscribeToken: nil) }
        let r = try await client.sendBlast(emails, company: "X")
        XCTAssertEqual(r.sent, 0); XCTAssertEqual(r.limited, 150)
        XCTAssertEqual(http.requests.count, 1)
        http.replies = [(#"{"unsubscribes":[{"token":"abc","at":"2027-01-15T13:45:00.000Z"}]}"#, 200)]
        let list = try await client.fetchUnsubscribes()
        XCTAssertEqual(list.map(\.token), ["abc"])
        XCTAssertEqual(list.first?.at, Date(timeIntervalSince1970: 1_800_020_700))
        // An older server sends no resubscribes; a newer one lists them too.
        http.replies = [(#"{"unsubscribes":[],"resubscribes":[{"token":"abc","at":"2027-01-15T13:45:00Z"}]}"#, 200)]
        let both = try await client.fetchEmailUnsubscribes()
        XCTAssertTrue(both.unsubscribed.isEmpty)
        XCTAssertEqual(both.resubscribed.map(\.token), ["abc"])
        XCTAssertEqual(both.resubscribed.first?.at, Date(timeIntervalSince1970: 1_800_020_700))
    }
}
