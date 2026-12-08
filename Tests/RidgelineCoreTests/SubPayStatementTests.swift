import XCTest
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 7: what a subcontractor is owed per storm, payments and exports.

final class SubPayStatementTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var sub: TeamMember = {
        var m = TeamMember(name: "Mike Kowalski", role: .subcontractor, status: .active, createdAt: t0, joinedAt: t0)
        m.company = "Northside Plowing"
        return m
    }()
    private let siteA = UUID(), siteB = UUID()
    private let photos = [PhotoRef(kind: .before, filename: "b.jpg", capturedAt: Date(timeIntervalSince1970: 0), sha256: "b"),
                          PhotoRef(kind: .after, filename: "a.jpg", capturedAt: Date(timeIntervalSince1970: 0), sha256: "a")]

    private func data(_ rules: [PayRule], requirePhotos: Bool = false) -> AppData {
        var d = AppData()
        var m = sub
        m.subPayTerms = SubPayTerms(rules: rules, requirePhotos: requirePhotos)
        d.team = [m]
        let c = Customer(name: "Acme")
        d.customers = [c]
        d.sites = [Site(id: siteA, customerID: c.id, address: "1 Main St"), Site(id: siteB, customerID: c.id, address: "2 Oak Ave")]
        return d
    }

    private func visit(_ site: UUID, storm: String, at offset: TimeInterval, minutes: Double = 30, depth: Double = 3,
                       photos: [PhotoRef]? = nil, materials: [VisitMaterialEntry]? = nil, status: VisitStatus = .completed) -> VisitRecord {
        VisitRecord(siteID: site, crewMemberName: "Mike Kowalski", stormID: storm, arrival: t0 + offset, departure: t0 + offset + minutes * 60,
                    status: status, snowDepthInches: depth, photos: photos ?? self.photos, materials: materials, byMemberID: sub.id)
    }

    private func storm(_ d: AppData, _ key: String) throws -> SubStormPay {
        try XCTUnwrap(d.subStormPays(memberID: sub.id).storms.first { $0.key == key })
    }

    func testPerPushPaysEveryPushPerVisitPaysEachPropertyOncePerStorm() throws {
        var d = data([.perPush(Money(dollars: 45))])
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0))
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 7200))   // return trip
        d.visitLog.append(visit(siteB, storm: "Jan 3", at: 3600))
        d.visitLog.append(visit(siteB, storm: "Jan 3", at: 9000, status: .skipped(reason: "Gate locked")))
        XCTAssertEqual(try storm(d, "Jan 3").owed, Money(dollars: 135))
        d.team[0].subPayTerms = SubPayTerms(rules: [.perVisit(Money(dollars: 60))])
        XCTAssertEqual(try storm(d, "Jan 3").owed, Money(dollars: 120))
    }

    func testHourlyPerStormAndDepthTiers() throws {
        var d = data([.hourly(Money(dollars: 40)), .perStorm(Money(dollars: 100)),
                      .perInch([SubPayInchTier(upToInches: nil, amount: Money(dollars: 90)), SubPayInchTier(upToInches: 4, amount: Money(dollars: 50))])])
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0, minutes: 45, depth: 3))
        d.visitLog.append(visit(siteB, storm: "Jan 3", at: 3600, minutes: 90, depth: 7))
        let s = try storm(d, "Jan 3")
        // 2.25 h x $40 = $90, flat $100, $50 + $90 depth
        XCTAssertEqual(s.owed, Money(dollars: 330))
        XCTAssertEqual(s.items.first { $0.label == "Storm flat rate" }?.amount, Money(dollars: 100))
        XCTAssertEqual(SubPayInchTier.tier(for: 4, in: [SubPayInchTier(upToInches: 4, amount: Money(dollars: 1))])?.amount, Money(dollars: 1))
    }

    func testVisitsWithNoStormArePaidByDayWithNoStormFlatRate() throws {
        var d = data([.perStorm(Money(dollars: 100)), .perPush(Money(dollars: 30))])
        d.visitLog.append(visit(siteA, storm: "", at: 0))
        let s = try XCTUnwrap(d.subStormPays(memberID: sub.id).storms.first)
        XCTAssertTrue(s.key.hasPrefix("day:"))
        XCTAssertEqual(s.owed, Money(dollars: 30))
    }

    func testMaterialsAreReimbursedByTypeAndUnit() throws {
        var d = data([.materials([SubMaterialRate(type: .rockSalt, unit: .pounds, rate: Money(cents: 12))])])
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0, materials: [VisitMaterialEntry(type: .rockSalt, quantity: 500, unit: .pounds),
                                                                          VisitMaterialEntry(type: .liquidBrine, quantity: 20, unit: .gallons)]))
        let s = try storm(d, "Jan 3")
        XCTAssertEqual(s.owed, Money(dollars: 60))
        XCTAssertEqual(s.items.count, 1)
    }

    func testMissingPhotosHoldThatVisitsPay() throws {
        var d = data([.perPush(Money(dollars: 45))], requirePhotos: true)
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0))
        d.visitLog.append(visit(siteB, storm: "Jan 3", at: 600, photos: []))
        let s = try storm(d, "Jan 3")
        XCTAssertEqual(s.owed, Money(dollars: 45))
        XCTAssertEqual(s.held, Money(dollars: 45))
        XCTAssertEqual(s.visits.filter { $0.heldReason != nil }.count, 1)
    }

    func testOlderVisitsCountByNameOrCompanyAndOthersVisitsDoNot() throws {
        var d = data([.perPush(Money(dollars: 10))])
        d.visitLog.append(VisitRecord(siteID: siteA, crewMemberName: "northside plowing", stormID: "S", arrival: t0, departure: t0 + 60))
        d.visitLog.append(VisitRecord(siteID: siteA, crewMemberName: "Dana", stormID: "S", arrival: t0, departure: t0 + 60))
        d.visitLog.append(VisitRecord(siteID: siteA, crewMemberName: "Mike Kowalski", stormID: "S", arrival: t0, departure: t0 + 60, byMemberID: UUID()))
        XCTAssertEqual(d.subVisits(memberID: sub.id).count, 1)
    }

    func testPaymentsForAStormThenOldestFirstAndCredit() throws {
        var d = data([.perPush(Money(dollars: 100))])
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0))
        d.visitLog.append(visit(siteA, storm: "Jan 9", at: 6 * 86_400))
        d.visitLog.append(visit(siteB, storm: "Jan 9", at: 6 * 86_400 + 600))
        try d.recordSubPayment(memberID: sub.id, amount: Money(dollars: 150), paidAt: t0 + 7 * 86_400, stormName: "Jan 9", by: "Owner", now: t0)
        try d.recordSubPayment(memberID: sub.id, amount: Money(dollars: 200), paidAt: t0 + 8 * 86_400, method: "Check 1042", by: "Owner", now: t0)
        let all = d.subStormPays(memberID: sub.id)
        let jan3 = try XCTUnwrap(all.storms.first { $0.key == "Jan 3" }), jan9 = try XCTUnwrap(all.storms.first { $0.key == "Jan 9" })
        XCTAssertEqual(jan9.paid, Money(dollars: 200))   // 150 for it, then 50 of the loose payment after Jan 3
        XCTAssertEqual(jan3.paid, Money(dollars: 100))
        XCTAssertEqual(all.credit, Money(dollars: 50))
        let st = try XCTUnwrap(d.subStatement(memberID: sub.id))
        XCTAssertEqual(st.owed, Money(dollars: 300))
        XCTAssertEqual(st.balance, Money.zero)
        XCTAssertEqual(st.balanceAllTime, Money(dollars: -50))
        XCTAssertEqual(d.auditLog.filter { $0.entityKind == .subPayment }.count, 2)
        XCTAssertThrowsError(try d.recordSubPayment(memberID: sub.id, amount: .zero, paidAt: t0, by: "Owner", now: t0))
    }

    func testPeriodStatementShowsOnlyStormsThatStartedInIt() throws {
        var d = data([.perPush(Money(dollars: 100))])
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0))
        d.visitLog.append(visit(siteA, storm: "Jan 9", at: 6 * 86_400))
        let st = try XCTUnwrap(d.subStatement(memberID: sub.id, interval: DateInterval(start: t0 + 86_400, duration: 30 * 86_400)))
        XCTAssertEqual(st.storms.map(\.key), ["Jan 9"])
        XCTAssertEqual(st.balanceAllTime, Money(dollars: 200))
    }

    func testStatementAndExportsHoldNoCustomerPrices() throws {
        var d = data([.perPush(Money(dollars: 45))])
        d.sites[0].services = [PropertyServiceItem(name: "Plow", price: Money(dollars: 333))]
        d.visitLog.append(visit(siteA, storm: "Jan 3", at: 0))
        let st = try XCTUnwrap(d.subStatement(memberID: sub.id))
        let csv = SubStatementExport.csv(st)
        XCTAssertTrue(csv.contains("45.00"))
        XCTAssertTrue(csv.contains("1 Main St"))
        XCTAssertFalse(csv.contains("333"))
        XCTAssertFalse(csv.contains("Acme"))
        let pdf = SubStatementExport.pdf(st, company: "Ridge", now: t0)
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(st), as: UTF8.self).contains("333"))
    }

    func testOnlyOwnersAndPayManagersManageSubPay() {
        var d = data([])
        XCTAssertTrue(d.canManageSubPay)
        let crew = TeamMember(name: "Dana", role: .crewMember, status: .active, createdAt: t0)
        d.team.append(crew)
        d.session = AppSession(role: .employee, memberID: crew.id, startedAt: t0)
        XCTAssertFalse(d.canManageSubPay)
        d.session = AppSession(role: .employee, memberID: sub.id, startedAt: t0)
        d.team[0].permissions = Set(Permission.allCases)
        XCTAssertFalse(d.canManageSubPay)
    }

    func testOldPayRuleStillWorks() {
        XCTAssertEqual(SubPay.pay(rule: .perPush(Money(dollars: 40)), job: SubJob(jobAmount: Money(dollars: 100), pushes: 2), requirePhotos: false).amount,
                       Money(dollars: 80))
    }
}

final class SubPayTextTests: XCTestCase {
    func testTypedAmounts() {
        XCTAssertEqual(SubPayText.money("45"), Money(dollars: 45))
        XCTAssertEqual(SubPayText.money("$0.12"), Money(cents: 12))
        XCTAssertEqual(SubPayText.money("1,200.5"), Money(cents: 120_050))
        XCTAssertNil(SubPayText.money(""))
        XCTAssertNil(SubPayText.money("-3"))
        XCTAssertNil(SubPayText.money("inf"))
        XCTAssertNil(SubPayText.money("1e9"))
        XCTAssertEqual(SubPayText.typed(Money(cents: 4550)), "45.50")
        XCTAssertEqual(SubPayText.typed(Money(dollars: 45)), "45")
        XCTAssertEqual(SubPayText.typed(nil), "")
        XCTAssertEqual(SubPayText.inches("6.5"), 6.5)
        XCTAssertNil(SubPayText.inches("0"))
    }
}
