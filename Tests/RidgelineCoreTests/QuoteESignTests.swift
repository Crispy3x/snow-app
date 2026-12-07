import XCTest
@testable import RidgelineCore

/// Quotes signed from a link: the hashes (same as server/quotes.mjs), applying the customer's answer, the signed PDF,
/// and batch-invoicing a storm.
final class QuoteESignTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)
    private let day: TimeInterval = 86_400
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    /// A 1x1 PNG, the same bytes as in server/test/quotes.test.mjs.
    private let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP4//8/AAX+Av6n1qSzAAAAAElFTkSuQmCC"

    func testHashesMatchTheServer() {
        // Shared fixture: the server test computes the same two values.
        let dh = QuoteESign.sha256Hex(#"{"lines":[],"number":"Q-0001"}"#)
        XCTAssertEqual(dh, "a43e962011c947d1c96668fba4dd70c84ea21bbe085a5f31af6acdbe2b5cad38")
        let rh = QuoteESign.recordHash(documentHash: dh, selected: ["BBBBBBBB-0000-0000-0000-000000000002", "aaaaaaaa-0000-0000-0000-000000000001"],
                                       signerName: "Pat Miller", signedAtISO: "2026-12-07T15:04:05.123Z", signaturePNGBase64: png)
        XCTAssertEqual(rh, "840748b40d630cc3b06627eaa0f4bff61cf72805838451780f8b098d980978ec")
        XCTAssertEqual(QuoteESign.isoFormatter.string(from: QuoteESign.isoFormatter.date(from: "2026-12-07T15:04:05.123Z")!), "2026-12-07T15:04:05.123Z")
    }

    func testCanonicalTextIsStable() {
        var d = business()
        let id = d.quotes[0].id
        let a = try! d.prepareQuoteForPublishing(id: id, now: t0, calendar: utc)
        let b = QuoteESign.canonicalText(d.quoteDocument(d.quotes[0], calendar: utc))
        XCTAssertEqual(a, b)
        XCTAssertFalse(a.contains("\\/"))
        XCTAssertEqual(d.quotes[0].publicToken?.count, 32)
        let token = d.quotes[0].publicToken
        try! d.prepareQuoteForPublishing(id: id, now: t0 + 60, calendar: utc)
        XCTAssertEqual(d.quotes[0].publicToken, token)                     // the link never changes
        let doc = try! JSONDecoder().decode(QuoteDocument.self, from: Data(a.utf8))
        XCTAssertEqual(doc.lines.count, 3)
        XCTAssertEqual(doc.lines.filter(\.optional).count, 1)
        XCTAssertEqual(doc.committedMinor, 120_000)
        XCTAssertEqual(doc.depositMinor, 30_000)
        XCTAssertTrue(doc.consent.contains("electronic"))
    }

    // MARK: applying the customer's answer

    private var roofID: UUID { UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")! }

    private func business() -> AppData {
        var d = AppData()
        d.companyName = "Ridge Plow"
        let c = Customer(name: "Pat Miller", email: "pat@example.com", emailConsent: true)
        d.customers = [c]
        var q = Quote(number: "Q-0007", customerID: c.id, address: "14 Elm Ave, Duluth, MN", season: "2026-27",
                      terms: .seasonal(total: Money(dollars: 1200)), createdAt: t0, validDays: 30)
        var a = AgreementTerms(lines: [AgreementLine(kind: .seasonal, title: "Seasonal plowing", amount: Money(dollars: 1200)),
                                       AgreementLine(kind: .perPush, title: "Pushes after 10", amount: Money(dollars: 60), includedPushes: 10),
                                       AgreementLine(id: roofID, kind: .extra, title: "Roof rake", amount: Money(dollars: 150), isOptional: true, isSelected: false)],
                               triggerInches: 2, deposit: .percent(25), installmentCount: 3, firstInstallmentDue: t0 + 25 * day)
        a.rebuildSchedule(start: t0, calendar: utc)
        q.setAgreement(a)
        q.markSent(at: t0)
        d.quotes = [q]
        return d
    }

    private func signed(_ d: AppData, name: String = "Pat Miller", selected: [String] = ["aaaaaaaa-0000-0000-0000-000000000001"],
                        at: String = "2026-12-08T10:00:00.000Z", tamper: Bool = false) -> QuoteDecisionWire {
        let q = d.quotes[0]
        let dh = QuoteESign.sha256Hex(q.publishedDocument ?? "")
        let rh = QuoteESign.recordHash(documentHash: dh, selected: selected, signerName: name, signedAtISO: at, signaturePNGBase64: png)
        return QuoteDecisionWire(seq: 1, token: q.publicToken ?? "", decision: "accepted", at: at, signerName: tamper ? name + "x" : name,
                                 ip: "203.0.113.9", userAgent: "TestBrowser/1.0", documentHash: dh, recordHash: rh, selected: selected,
                                 signaturePNG: png, strokes: [[[10, 10], [200, 300], [400, 200]]], consentText: "I agree.")
    }

    func testAValidSignatureBecomesAnAgreementWithItsDeposit() throws {
        var d = business()
        try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0, calendar: utc)
        let w = signed(d)
        let signedAt = QuoteESign.isoFormatter.date(from: w.at)!
        let outcome = d.applyQuoteDecision(w, now: signedAt, calendar: utc)
        guard case .accepted(let number, let deposit) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(number, "Q-0007")
        XCTAssertNotNil(deposit)
        XCTAssertEqual(d.quotes[0].status(now: signedAt + day), .accepted)
        XCTAssertEqual(d.quotes[0].signature?.signerName, "Pat Miller")
        XCTAssertEqual(d.quotes[0].signature?.ipAddress, "203.0.113.9")
        // The roof rake was ticked: the season total and the schedule include it.
        let contract = try XCTUnwrap(d.contracts.last)
        XCTAssertEqual(contract.quoteID, d.quotes[0].id)
        XCTAssertEqual(contract.agreement?.committedTotal, Money(dollars: 1350))
        XCTAssertEqual(contract.agreement?.schedule.first?.amount, Money(cents: 33_750))      // 25% of 1350
        XCTAssertEqual(contract.agreement?.schedule.reduce(0) { $0 + $1.amount.cents }, 135_000)
        XCTAssertEqual(d.sites.count, 1)
        let inv = try XCTUnwrap(d.invoices.first { $0.number == deposit })
        XCTAssertEqual(inv.total, Money(cents: 33_750))
        XCTAssertEqual(inv.status(now: signedAt), .draft)                                       // the office sends it
        // Pulling the same answer again changes nothing.
        XCTAssertEqual(d.applyQuoteDecision(w, now: signedAt, calendar: utc), .alreadyDone)
        XCTAssertEqual(d.contracts.count, 1)
        XCTAssertEqual(d.invoices.count, 1)
        // The signed PDF and the email copy.
        let pdf = try XCTUnwrap(d.signedAgreementPDF(quoteID: d.quotes[0].id, calendar: utc))
        XCTAssertTrue(pdf.data.starts(with: Data("%PDF".utf8)))
        let mail = try XCTUnwrap(d.signedAgreementMessage(quoteID: d.quotes[0].id, calendar: utc))
        XCTAssertEqual(mail.to, "pat@example.com")
        XCTAssertNotNil(mail.attachment)
        XCTAssertTrue(mail.body.contains(w.documentHash!))
    }

    func testTamperedOrMismatchedSignaturesAreRejected() throws {
        var d = business()
        try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0, calendar: utc)
        let now = t0 + day
        guard case .rejected = d.applyQuoteDecision(signed(d, tamper: true), now: now, calendar: utc) else { return XCTFail() }
        var other = signed(d)
        other.documentHash = String(repeating: "f", count: 64)
        guard case .rejected = d.applyQuoteDecision(other, now: now, calendar: utc) else { return XCTFail() }
        var stranger = signed(d)
        stranger.token = "SomeOtherToken0000000000000000"
        guard case .rejected = d.applyQuoteDecision(stranger, now: now, calendar: utc) else { return XCTFail() }
        // The quote changed after publishing (republished): the old signature no longer matches.
        let old = signed(d)
        d.quotes[0].notes = "Changed"
        try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0 + 60, calendar: utc)
        guard case .rejected = d.applyQuoteDecision(old, now: now, calendar: utc) else { return XCTFail() }
        XCTAssertNil(d.quotes[0].signature)
        XCTAssertTrue(d.contracts.isEmpty)
        XCTAssertTrue(d.invoices.isEmpty)
        // A second, different signature after a good one is refused.
        _ = d.applyQuoteDecision(signed(d), now: now, calendar: utc)
        guard case .rejected = d.applyQuoteDecision(signed(d, name: "Someone Else"), now: now, calendar: utc) else { return XCTFail() }
    }

    func testDeclineFromTheLink() throws {
        var d = business()
        try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0, calendar: utc)
        let w = QuoteDecisionWire(seq: 2, token: d.quotes[0].publicToken!, decision: "declined", at: "2026-12-08T10:00:00.000Z", reason: "Found someone closer")
        XCTAssertEqual(d.applyQuoteDecision(w, now: t0 + day, calendar: utc), .declined(quoteNumber: "Q-0007"))
        XCTAssertEqual(d.quotes[0].status(now: t0 + day), .declined)
        XCTAssertEqual(d.quotes[0].declinedReason, "Found someone closer")
        XCTAssertEqual(d.applyQuoteDecision(w, now: t0 + day, calendar: utc), .alreadyDone)
        XCTAssertThrowsError(try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0 + day, calendar: utc))
    }

    func testSignedQuoteSurvivesJSON() throws {
        var d = business()
        try d.prepareQuoteForPublishing(id: d.quotes[0].id, now: t0, calendar: utc)
        _ = d.applyQuoteDecision(signed(d), now: t0 + day, calendar: utc)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(Quote.self, from: e.encode(d.quotes[0]))
        XCTAssertEqual(back.signature, d.quotes[0].signature)
        XCTAssertNil(QuoteESign.problem(with: back.signature!, publishedDocument: back.publishedDocument))
    }

    // MARK: storm batch invoicing

    func testStormBatchDraftsEveryPropertyWithFlags() {
        var d = AppData()
        let storm = "Dec 5 storm"
        func add(_ name: String, email: String, agreement: AgreementTerms?) -> Site {
            let c = Customer(name: name, email: email, emailConsent: !email.isEmpty)
            let s = Site(customerID: c.id, address: "\(d.sites.count + 1) Main St", triggerInches: 2)
            d.customers.append(c); d.sites.append(s)
            if let agreement { d.contracts.append(SnowContract(siteID: s.id, season: "2026-27", terms: agreement.primaryTerms, agreement: agreement)) }
            return s
        }
        let push = AgreementTerms(lines: [AgreementLine(kind: .perPush, amount: Money(dollars: 60))], triggerInches: 2)
        let capped = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 100))], seasonalCap: Money(dollars: 80))
        let a = add("Ann", email: "ann@example.com", agreement: push)
        let b = add("Bob", email: "", agreement: push)
        let c = add("Cat", email: "cat@example.com", agreement: capped)
        let e = add("Eve", email: "eve@example.com", agreement: nil)
        func visit(_ s: Site, depth: Double, offset: Double = 0) {
            d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: "Sam", stormID: storm, arrival: t0 + offset, departure: t0 + offset + 1800,
                                          status: .completed, snowDepthInches: depth))
        }
        visit(a, depth: 4); visit(a, depth: 4, offset: 7200)        // second pass
        visit(b, depth: 1)                                           // below the trigger: nothing billed
        visit(c, depth: 5)                                           // cap reached
        visit(e, depth: 5)                                           // no contract
        let (outcome, review) = d.draftStormInvoices(stormName: storm, now: t0 + day)
        XCTAssertEqual(outcome.created.count, 2)
        XCTAssertEqual(review.rows.count, 4)
        let row = { (s: Site) in review.rows.first { $0.siteID == s.id }! }
        XCTAssertEqual(row(a).state, .draft)
        XCTAssertEqual(row(a).total, Money(dollars: 120))
        XCTAssertTrue(row(a).flags.contains { $0.kind == .secondPass })
        XCTAssertEqual(row(b).state, .nothingToBill)
        XCTAssertTrue(row(b).flags.contains { $0.kind == .belowTrigger })
        XCTAssertEqual(row(c).state, .draft)
        XCTAssertEqual(row(c).total, Money(dollars: 80))
        XCTAssertTrue(row(c).flags.contains { $0.kind == .capReached })
        XCTAssertEqual(row(e).state, .noContract)
        XCTAssertEqual(review.drafts.count, 2)
        XCTAssertEqual(review.draftTotal, Money(dollars: 200))
        XCTAssertFalse(row(b).canEmail)
        XCTAssertEqual(Set(review.sendable.map(\.siteID)), [a.id, c.id])
        XCTAssertTrue(review.flagCounts.contains { $0.kind == .capReached && $0.count == 1 })
        // Every flagged row comes before unflagged ones.
        let firstClean = review.rows.firstIndex { $0.flags.isEmpty } ?? review.rows.count
        XCTAssertTrue(review.rows[firstClean...].allSatisfy { $0.flags.isEmpty })
        // Doing it again never makes a second invoice.
        XCTAssertTrue(d.draftStormInvoices(stormName: storm, now: t0 + day).outcome.created.isEmpty)
        XCTAssertEqual(d.stormBatchMessages(stormName: storm, now: t0 + day).count, 2)
    }
}

final class QuoteLinkAndStripeStatusTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func testQuoteLinkEmailAndPublishList() throws {
        var d = AppData()
        d.companyName = "Ridge Plow"
        d.broadcastSettings.portalBaseURL = "https://ridge.example"
        let c = Customer(name: "Pat", email: "pat@example.com", emailConsent: true)
        d.customers = [c]
        var q = Quote(number: "Q-1", customerID: c.id, address: "1 Main St", season: "2026-27", terms: .perPush(rate: Money(dollars: 60)), createdAt: t0)
        q.setAgreement(AgreementTerms(legacy: q.terms))
        d.quotes = [q]
        XCTAssertNil(d.quoteLink(d.quotes[0]))
        XCTAssertTrue(d.publishableQuotes(now: t0).isEmpty)
        try d.prepareQuoteForPublishing(id: q.id, now: t0)
        let link = try XCTUnwrap(d.quoteLink(d.quotes[0]))
        XCTAssertTrue(link.hasPrefix("https://ridge.example/q/"))
        XCTAssertEqual(d.publishableQuotes(now: t0).count, 1)
        XCTAssertTrue(d.publishableQuotes(now: t0 + 40 * 86_400).isEmpty)        // expired
        let m = try XCTUnwrap(d.quoteLinkMessage(quoteID: q.id, now: t0))
        XCTAssertTrue(m.body.contains(link))
        d.customers[0].email = ""
        XCTAssertNil(d.quoteLinkMessage(quoteID: q.id, now: t0))
    }

    func testStripeStatusTurnsPaymentsOffWhenDisconnected() {
        var d = AppData()
        d.applyStripeStatus(StripeConnectStatus(configured: true, connected: true, accountId: "acct_1", chargesEnabled: true, detailsSubmitted: true), now: t0)
        d.onlinePayments.enabled = true
        XCTAssertTrue(d.onlinePayments.isLive)
        d.applyStripeStatus(StripeConnectStatus(configured: true, connected: true, accountId: "acct_1", chargesEnabled: false, detailsSubmitted: true), now: t0)
        XCTAssertFalse(d.onlinePayments.isLive)
        d.applyStripeStatus(StripeConnectStatus(configured: false, connected: false, accountId: nil, chargesEnabled: false, detailsSubmitted: false), now: t0)
        XCTAssertFalse(d.onlinePayments.enabled)
        XCTAssertNil(d.onlinePayments.accountID)
    }
}
