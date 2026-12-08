import XCTest
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 7: what a subcontractor's phone is sent (route cards with no prices), what it makes from
// them, and what it may send and keep. The server side of the same rules is tested in supabase/tests/rls_test.sql.

final class SubcontractorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let biz = UUID()
    private lazy var dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0)
    private lazy var north: TeamMember = {
        var m = TeamMember(name: "Mike Kowalski", role: .subcontractor, status: .active, createdAt: t0, joinedAt: t0)
        m.company = "Northside Plowing"
        return m
    }()

    /// Three priced properties. "North" (0, 1) is driven by the sub, "South" (2) by Dana.
    private func business(subSeesPhone: Bool = false) -> AppData {
        var d = AppData()
        var sub = north
        sub.subShowsClientPhone = subSeesPhone ? true : nil
        d.team = [dana, sub]
        for i in 0..<3 {
            let c = Customer(name: "Client \(i)", phone: "555-010\(i)", email: "c\(i)@example.com")
            d.customers.append(c)
            var s = Site(customerID: c.id, address: "\(i + 1) Main St", latitude: 45, longitude: -93, instructions: "Gate code 44\(i)")
            s.services = [PropertyServiceItem(name: "Plow lot", price: Money(dollars: 85), notes: "Push to the east side")]
            s.documents = [PropertyDocument(kind: .contract, filename: "c.pdf", title: "Contract", addedAt: t0, sha256: "a", byteSize: 1),
                           PropertyDocument(kind: .insuranceCertificate, filename: "i.pdf", title: "COI", addedAt: t0, sha256: "b", byteSize: 1),
                           PropertyDocument(kind: .siteMap, filename: "m.jpg", title: "Map", addedAt: t0, sha256: "c", byteSize: 1)]
            d.sites.append(s)
        }
        let s = d.sites.map(\.id)
        d.savedRoutes = [SavedRoute(name: "North", siteIDs: [s[0], s[1]], crewMemberIDs: [north.id], createdAt: t0),
                         SavedRoute(name: "South", siteIDs: [s[2]], crewMemberIDs: [dana.id], createdAt: t0)]
        return d
    }

    private func stormStarted(subSeesPhone: Bool = false) throws -> AppData {
        var d = business(subSeesPhone: subSeesPhone)
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 4, routes: d.savedRoutes.map(StormRouteDraft.init),
                                   extraSiteIDs: [], forecast: nil, dispatch: true, dispatcherName: "Owner", now: t0)
        return d
    }

    private func subPhone(level: Int = 7) -> AppData {
        var d = AppData()
        var s = TeamSyncState(businessID: biz, role: "subcontractor", memberID: north.id, login: "northside")
        s.permissions = ["logVisits", "useTimeClock", "viewRevenue", "viewClients"]
        s.serverLevel = level
        d.teamSync = s
        d.team = [north]
        d.session = AppSession(role: .employee, memberID: north.id, startedAt: t0)
        return d
    }

    private func rows(_ d: AppData, _ kind: SyncKind) -> [SyncRow] {
        TeamSync.localItems(d, only: [kind]).enumerated().map { i, item in
            let value = try! TeamSync.makeDecoder().decode(JSONValue.self, from: item.json)
            return SyncRow(businessID: biz, kind: kind.rawValue, id: item.id, data: value, assignees: item.assignees, seq: Int64(i + 1))
        }
    }

    // MARK: cards

    func testCardsGoOnlyToSubsAndCarryNoPricesContractsOrClientDetails() throws {
        let d = try stormStarted()
        let cards = d.derivedSubRouteCards()
        XCTAssertEqual(Set(cards.map(\.kind)), [.storm, .savedRoute])
        XCTAssertTrue(cards.allSatisfy { $0.memberID == north.id }, "Dana is crew, not a sub: no card for her")
        let storm = try XCTUnwrap(cards.first { $0.kind == .storm })
        XCTAssertEqual(storm.siteIDs, [d.sites[0].id, d.sites[1].id])
        XCTAssertEqual(storm.stormName, d.activeStormRun?.stormName)
        let stop = try XCTUnwrap(storm.stops.first)
        XCTAssertEqual(stop.instructions, "Gate code 440")
        XCTAssertEqual(stop.services.map(\.name), ["Plow lot"])
        XCTAssertNil(stop.services[0].price)
        XCTAssertEqual(stop.services[0].notes, "Push to the east side")
        XCTAssertEqual(stop.documents.map(\.kind), [.siteMap])
        XCTAssertNil(stop.clientPhone)
        let json = String(decoding: try JSONEncoder().encode(cards), as: UTF8.self)
        for leak in ["Client 0", "c0@example.com", "555-0100", "8500", "Contract", "COI", "priceLines"] {
            XCTAssertFalse(json.contains(leak), "card leaks \(leak)")
        }
    }

    func testClientPhoneOnlyWhenTheOwnerAllowsIt() throws {
        let d = try stormStarted(subSeesPhone: true)
        let stop = try XCTUnwrap(d.derivedSubRouteCards().first { $0.kind == .storm }?.stops.first)
        XCTAssertEqual(stop.clientPhone, "555-0100")
        let json = String(decoding: try JSONEncoder().encode(stop), as: UTF8.self)
        XCTAssertFalse(json.contains("Client 0"))
        XCTAssertFalse(json.contains("example.com"))
    }

    func testCardsAreTheSameOnTwoPhonesAndSwitchedOffSubsGetNone() throws {
        let d = try stormStarted()
        XCTAssertEqual(d.derivedSubRouteCards(), d.derivedSubRouteCards())
        XCTAssertEqual(try TeamSync.makeEncoder().encode(d.derivedSubRouteCards()), try TeamSync.makeEncoder().encode(d.derivedSubRouteCards()))
        var off = d
        off.team[1].status = .disabled
        XCTAssertTrue(off.derivedSubRouteCards().isEmpty)
    }

    func testUndispatchedStormRoutesAreNotSent() throws {
        var d = business()
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 4, routes: d.savedRoutes.map(StormRouteDraft.init),
                                   extraSiteIDs: [], forecast: nil, dispatch: false, dispatcherName: "Owner", now: t0)
        XCTAssertEqual(d.derivedSubRouteCards().map(\.kind), [.savedRoute])
    }

    // MARK: the sub's phone

    func testSubPhoneBuildsStandInPropertiesAndStormRoutesAndRemovesThemWhenNoLongerSent() throws {
        let office = try stormStarted(subSeesPhone: true)
        var phone = subPhone()
        TeamSync.apply(rows(office, .subRoute), to: &phone)
        XCTAssertEqual(phone.subRoutes.count, 2)
        XCTAssertEqual(Set(phone.sites.map(\.id)), [office.sites[0].id, office.sites[1].id])
        XCTAssertTrue(phone.sites.allSatisfy { $0.services.allSatisfy { $0.price == nil } })
        XCTAssertTrue(phone.sites.allSatisfy { $0.documents.allSatisfy { $0.kind == .siteMap } })
        // Placeholder clients: no name or email, only the phone the owner allowed.
        XCTAssertEqual(phone.customers.count, 2)
        XCTAssertTrue(phone.customers.allSatisfy { $0.name.isEmpty && $0.email.isEmpty && !$0.phone.isEmpty })
        let run = try XCTUnwrap(phone.activeStormRun)
        XCTAssertEqual(run.routes?.map(\.crewMemberIDs), [[north.id]])
        XCTAssertEqual(run.siteIDs, [office.sites[0].id, office.sites[1].id])
        XCTAssertEqual(phone.mySubRoutes.first?.kind, .storm, "the storm in progress comes first")
        // The office takes the sub off: the server deletes the cards; the phone forgets what it made.
        let gone = rows(office, .subRoute).map { r -> SyncRow in
            var r = r
            r.deleted = true
            r.seq = (r.seq ?? 0) + 10
            return r
        }
        TeamSync.apply(gone, to: &phone)
        XCTAssertTrue(phone.subRoutes.isEmpty)
        XCTAssertTrue(phone.sites.isEmpty)
        XCTAssertTrue(phone.customers.isEmpty)
        XCTAssertTrue(phone.stormRuns.isEmpty)
    }

    func testSubPhoneRefusesPricedRowsEvenIfTheServerSentThem() throws {
        let office = try stormStarted()
        var phone = subPhone()
        var bad = rows(office, .customer) + rows(office, .job) + rows(office, .sitePrivate) + rows(office, .invoice)
        bad += rows(office, .stormRun)
        let result = TeamSync.apply(bad, to: &phone)
        XCTAssertEqual(result.applied, 0)
        XCTAssertTrue(phone.customers.isEmpty)
        XCTAssertTrue(phone.jobs.isEmpty)
        XCTAssertTrue(phone.stormRuns.isEmpty)
    }

    func testSubPhoneSendsOnlyVisitsTimeRouteRunsClaimsAndWeeks() throws {
        let office = try stormStarted()
        var phone = subPhone()
        TeamSync.apply(rows(office, .subRoute), to: &phone)
        let site = office.sites[0].id
        phone.visitLog.append(VisitRecord(siteID: site, crewMemberName: "Mike Kowalski", stormID: "Jan 3", arrival: t0, departure: t0 + 900,
                                          byMemberID: north.id))
        phone.timeEntries.append(TimeEntry(memberName: "Mike Kowalski", start: t0, end: t0 + 3600, memberID: north.id))
        let kinds = Set(TeamSync.outgoing(phone).rows.map(\.kind))
        XCTAssertEqual(kinds, ["visit", "timeEntry"])
        XCTAssertTrue(kinds.isSubset(of: Set(SyncKind.subcontractorWritable.map(\.rawValue))))
        // Sites, placeholder clients and storm runs made on the phone are never pushed (and never deleted on the server).
        XCTAssertFalse(TeamSync.outgoing(phone).rows.contains { $0.deleted })
    }

    func testSubWriterIsCappedWhateverPermissionsTheRowLists() {
        let w = SyncWriter(state: subPhone().teamSync!)
        XCTAssertTrue(w.isSubcontractor)
        XCTAssertEqual(w.permissions, [.logVisits, .useTimeClock])
        for kind in [SyncKind.customer, .site, .job, .invoice, .quote, .sitePrivate, .storm, .stormRun, .member, .memberPay,
                     .subRoute, .subStatement, .subPayment, .auditEntry] {
            XCTAssertFalse(w.mayWrite(kind, assignees: [north.id]), "\(kind)")
        }
        for kind in [SyncKind.customer, .site, .job, .invoice, .quote, .sitePrivate, .storm, .stormRun, .memberPay, .subPayment, .auditEntry] {
            XCTAssertFalse(w.mayRead(kind), "\(kind)")
        }
        XCTAssertTrue(w.mayRead(.subRoute))
        XCTAssertTrue(w.mayRead(.subStatement))
        XCTAssertTrue(w.mayWrite(.visit))
        XCTAssertTrue(w.mayWrite(.routeRun, assignees: [north.id]))
        XCTAssertFalse(w.mayDerive(.subRoute))
    }

    func testOnlyOfficePhonesThatSeeEverythingDeriveCards() {
        let dispatcher = SyncWriter(isOwner: false, memberID: UUID(), permissions: TeamRole.dispatcher.defaultPermissions, disabled: false)
        XCTAssertTrue(dispatcher.mayDerive(.subRoute))
        XCTAssertFalse(dispatcher.mayDerive(.subStatement), "a dispatcher does not see pay")
        let crew = SyncWriter(isOwner: false, memberID: UUID(), permissions: TeamRole.crewMember.defaultPermissions, disabled: false)
        XCTAssertFalse(crew.mayDerive(.subRoute))
        XCTAssertTrue(SyncWriter.owner.mayDerive(.subStatement))
        XCTAssertFalse(SyncWriter.owner.mayDerive(.visit))
    }

    func testOfficePhoneDoesNotResendACardTheServerAlreadyHas() throws {
        var office = try stormStarted()
        var s = TeamSyncState(businessID: biz)
        s.serverLevel = 7
        office.teamSync = s
        let cards = TeamSync.outgoing(office).rows.filter { $0.kind == "subRoute" }
        XCTAssertEqual(cards.count, 2)
        // A second office phone pushed the same cards; this phone pulls them and remembers their fingerprint.
        TeamSync.apply(rows(office, .subRoute), to: &office)
        XCTAssertTrue(office.subRoutes.isEmpty, "the office does not keep cards")
        XCTAssertTrue(TeamSync.outgoing(office).rows.filter { $0.kind == "subRoute" }.isEmpty)
    }

    func testCardsWaitForServerLevelSeven() throws {
        var office = try stormStarted()
        var s = TeamSyncState(businessID: biz)
        s.serverLevel = 6
        office.teamSync = s
        XCTAssertFalse(TeamSync.outgoing(office).rows.contains { $0.kind == "subRoute" })
    }

    func testSubPermissionsAreCappedInTheApp() throws {
        var d = business()
        d.session = AppSession(role: .employee, memberID: north.id, startedAt: t0)
        d.team[1].permissions = Set(Permission.allCases)
        XCTAssertTrue(d.can(.logVisits))
        XCTAssertFalse(d.can(.viewRevenue))
        XCTAssertFalse(d.can(.viewClients))
        XCTAssertFalse(d.can(.editJobs))
        XCTAssertTrue(d.isSubcontractorSession)
        // The owner's editor ignores permissions the role cannot have.
        var owner = business()
        try owner.setPermission(.viewRevenue, allowed: true, forMember: north.id)
        XCTAssertFalse(owner.team[1].permissions.contains(.viewRevenue))
        try owner.setPermission(.useTimeClock, allowed: true, forMember: north.id)
        XCTAssertTrue(owner.team[1].permissions.contains(.useTimeClock))
    }

    func testCompanyAndPhoneSettingAndPayTermsStayOffTheMemberRow() throws {
        var d = business()
        try d.setSubcontractorDetails(company: "Northside Plowing LLC", showsClientPhone: true, forMember: north.id)
        try d.setSubPayTerms(SubPayTerms(rules: [.perPush(Money(dollars: 45))]), forMember: north.id)
        XCTAssertEqual(d.team[1].company, "Northside Plowing LLC")
        XCTAssertEqual(d.team[1].subShowsClientPhone, true)
        var s = TeamSyncState(businessID: biz)
        s.serverLevel = 7
        d.teamSync = s
        let member = try XCTUnwrap(rows(d, .member).first { $0.id == north.id })
        let text = String(decoding: try JSONEncoder().encode(member.data), as: UTF8.self)
        XCTAssertTrue(text.contains("Northside Plowing LLC"))
        XCTAssertFalse(text.contains("4500"), "pay travels in memberPay only")
        let pay = try XCTUnwrap(rows(d, .memberPay).first { $0.id == north.id })
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(pay.data), as: UTF8.self).contains("4500"))
        XCTAssertThrowsError(try d.setSubPayTerms(SubPayTerms(), forMember: dana.id))
    }

    func testOlderTeamMembersDecodeAndKeepTheirBytes() throws {
        let m = TeamMember(name: "Dana", role: .crewMember, createdAt: t0)
        let json = String(decoding: try JSONEncoder().encode(m), as: UTF8.self)
        XCTAssertFalse(json.contains("company"))
        XCTAssertFalse(json.contains("subPayTerms"))
        let v = VisitRecord(siteID: UUID(), crewMemberName: "Dana", stormID: "", arrival: t0)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(v), as: UTF8.self).contains("byMemberID"))
        // A saved file from before phase 7 loads with empty phase 7 lists.
        let old = try JSONEncoder().encode(AppData())
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: old) as? [String: Any])
        for k in ["subPayments", "subRoutes", "subMaterialized", "subOwnStatement", "timesheetWeeks", "timesheetSettings"] { obj[k] = nil }
        let back = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertTrue(back.subPayments.isEmpty)
        XCTAssertTrue(back.timesheetWeeks.isEmpty)
        XCTAssertEqual(back.timesheetSettings, TimesheetSettings())
    }
}
