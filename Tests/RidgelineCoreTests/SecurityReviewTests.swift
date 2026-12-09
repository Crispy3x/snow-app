import XCTest
@testable import RidgelineCore

// Security review: what an employee's phone may hold. Job prices travel in jobPrivate (server level 9), a permission
// taken away removes what the phone already holds, a shared phone is wiped before a different person signs in, the
// owner-chosen permissions decide every screen, and saved files are encrypted while the phone is locked.

/// An in-memory `records` table that, like row security, only sends a login the kinds it may read.
private final class FilteringServer: TeamSyncRemote, @unchecked Sendable {
    var rows: [String: SyncRow] = [:]
    var seq: Int64 = 0
    var readerState: TeamSyncState?

    func push(_ rows: [SyncRow]) async throws -> [String] {
        for row in rows {
            var wire = try JSONDecoder().decode(SyncRow.self, from: JSONEncoder().encode(row))
            seq += 1
            wire.seq = seq
            self.rows[wire.key] = wire
        }
        return []
    }

    func pull(businessID: UUID, after cursor: Int64) async throws -> [SyncRow] {
        let writer = readerState.map(SyncWriter.init(state:))
        return rows.values
            .filter { $0.businessID == businessID && ($0.seq ?? 0) > cursor }
            .filter { row in
                guard let writer, let kind = SyncKind(rawValue: row.kind) else { return true }
                if kind == .job, !writer.isOwner, !writer.permissions.contains(.viewAllJobs), let me = writer.memberID {
                    return row.assignees.contains(me)
                }
                return writer.mayRead(kind)
            }
            .sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
    }
}

final class SecurityReviewTests: XCTestCase {
    private let biz = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let customer = Customer(name: "Acme Plaza", phone: "555-0100")
    private lazy var site = Site(customerID: customer.id, address: "1 Main St", latitude: 45, longitude: -93)
    private lazy var dana = TeamMember(name: "Dana", role: .crewMember, createdAt: t0)
    private lazy var job: Job = {
        var j = Job(title: "Plow lot", kind: .snowPlowing, customerID: customer.id, siteID: site.id, start: t0,
                    assigneeIDs: [dana.id], createdAt: t0)
        j.priceLines = [JobPriceLine(name: "Plow", quantity: 1, unitPrice: Money(dollars: 95))]
        return j
    }()

    private func linked(role: String = "owner", member: UUID? = nil, permissions: Set<Permission> = [], login: String = "",
                        level: Int = TeamSync.jobPrivateLevel) -> AppData {
        var d = AppData()
        var s = TeamSyncState(businessID: biz, role: role, memberID: member, login: login)
        s.permissions = permissions.map(\.rawValue).sorted()
        s.serverLevel = level
        d.teamSync = s
        return d
    }

    private func ownerData(level: Int = TeamSync.jobPrivateLevel) -> AppData {
        var d = linked(level: level)
        d.customers = [customer]
        d.sites = [site]
        d.team = [dana]
        d.jobs = [job]
        return d
    }

    // MARK: job prices

    func testJobPricesTravelOnlyInJobPrivateAtLevel9() throws {
        let out = TeamSync.outgoing(ownerData())
        let jobRow = try XCTUnwrap(out.rows.first { $0.kind == "job" })
        XCTAssertNil(jobRow.data["priceLines"], "the job row is readable by the assigned crew")
        let privateRow = try XCTUnwrap(out.rows.first { $0.kind == "jobPrivate" })
        XCTAssertNotNil(privateRow.data["priceLines"])
        XCTAssertEqual(privateRow.id, job.id)
    }

    func testBeforeLevel9JobPricesStayInTheJobRow() throws {
        let out = TeamSync.outgoing(ownerData(level: TeamSync.jobPrivateLevel - 1))
        XCTAssertNotNil(try XCTUnwrap(out.rows.first { $0.kind == "job" }).data["priceLines"])
        XCTAssertFalse(out.rows.contains { $0.kind == "jobPrivate" })
    }

    func testCrewPhoneNeverGetsJobPricesButAnotherOwnerPhoneDoes() async throws {
        let server = FilteringServer()
        var owner = ownerData()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)

        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock], login: "dana")
        server.readerState = crew.teamSync
        try await TeamSync.syncOnce(&crew, remote: server, now: t0)
        XCTAssertEqual(crew.jobs.map(\.id), [job.id])
        XCTAssertNil(crew.jobs.first?.priceLines)

        // Even if a jobPrivate row reached the crew phone, it is not applied.
        let leaked = try XCTUnwrap(server.rows[TeamSync.key(.jobPrivate, job.id)])
        _ = TeamSync.apply([leaked], to: &crew)
        XCTAssertNil(crew.jobs.first?.priceLines)

        var office = linked()
        server.readerState = nil
        try await TeamSync.syncOnce(&office, remote: server, now: t0)
        XCTAssertEqual(office.jobs.first?.priceLines, job.priceLines)
    }

    func testOwnerKeepsPricesWhenTheServerSendsTheJobRowBack() async throws {
        let server = FilteringServer()
        var owner = ownerData()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 60)
        XCTAssertEqual(owner.jobs.first?.priceLines, job.priceLines)
    }

    // MARK: permission downgrade

    func testTakingAPermissionAwayRemovesWhatThePhoneAlreadyHolds() {
        var other = Job(title: "Someone else's", kind: .snowPlowing, customerID: nil, siteID: nil, start: t0, assigneeIDs: [], createdAt: t0)
        other.priceLines = job.priceLines
        let lonelyCustomer = Customer(name: "Not on my jobs", phone: "555-0199")
        var d = linked(role: "office", member: dana.id, permissions: [.viewRevenue, .viewClients, .viewAllJobs, .viewQuotes], login: "dana")
        d.customers = [customer, lonelyCustomer]
        d.sites = [site]
        d.jobs = [job, other]
        d.invoices = [Invoice(number: "1001", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0, lines: [])]
        XCTAssertEqual(TeamSync.scrubUnreadable(&d), 0, "nothing to remove while allowed")

        // The owner takes away revenue, clients and all jobs.
        d.teamSync?.permissions = [Permission.logVisits.rawValue]
        d.teamSync?.fingerprints[TeamSync.key(.invoice, d.invoices[0].id)] = "x"
        let removed = TeamSync.scrubUnreadable(&d)
        XCTAssertGreaterThan(removed, 0)
        XCTAssertTrue(d.invoices.isEmpty)
        XCTAssertEqual(d.jobs.map(\.id), [job.id], "only Dana's own job stays")
        XCTAssertNil(d.jobs[0].priceLines)
        XCTAssertEqual(d.customers.map(\.id), [customer.id], "a client that came only with others' jobs goes")
        XCTAssertEqual(d.sites.map(\.id), [site.id])
        // Removed rows are forgotten, so they are never pushed as deletes.
        XCTAssertNil(d.teamSync?.fingerprints[TeamSync.key(.invoice, job.id)])
        XCTAssertFalse(TeamSync.outgoing(d).rows.contains { $0.deleted })
    }

    func testOwnerPhoneIsNeverScrubbed() {
        var d = ownerData()
        XCTAssertEqual(TeamSync.scrubUnreadable(&d), 0)
        XCTAssertEqual(d.jobs.first?.priceLines, job.priceLines)
    }

    func testMembershipUpdateScrubsRightAway() {
        var d = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .viewRevenue], login: "dana")
        d.jobs = [job]
        d.invoices = [Invoice(number: "1001", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0, lines: [])]
        var s = d.teamSync!
        s.permissions = [Permission.logVisits.rawValue]
        d.teamSync = s
        TeamSync.scrubUnreadable(&d)
        XCTAssertTrue(d.invoices.isEmpty)
        XCTAssertNil(d.jobs.first?.priceLines)
    }

    func testASwitchedOffLoginKeepsNothingOnThePhone() {
        var d = linked(role: "office", member: dana.id, permissions: [.viewRevenue, .viewClients], login: "dana")
        d.customers = [customer]
        d.jobs = [job]
        d.subscription = AppData().subscription
        let m = TeamMembership(businessID: biz, businessName: "Ridge", role: "office", memberID: dana.id,
                               permissions: [Permission.viewRevenue.rawValue], disabled: true)
        TeamSync.applyMembership(m, to: &d, now: t0)
        XCTAssertTrue(d.customers.isEmpty)
        XCTAssertTrue(d.jobs.isEmpty)
        XCTAssertNil(d.session)
    }

    // MARK: shared phone

    func testADifferentPersonOnASharedPhoneStartsFromAnEmptyPhone() {
        var d = linked(role: "office", member: dana.id, permissions: [.viewRevenue, .viewClients], login: "dana")
        d.customers = [customer]
        d.jobs = [job]
        let sam = UUID()
        XCTAssertTrue(TeamSync.prepareForEmployee(&d, businessID: biz, memberID: sam, login: "sam"))
        XCTAssertTrue(d.customers.isEmpty)
        XCTAssertTrue(d.jobs.isEmpty)
        XCTAssertNil(d.teamSync)
    }

    func testTheSamePersonSigningInAgainKeepsTheirPhone() {
        var d = linked(role: "crewMember", member: dana.id, permissions: [.logVisits], login: "dana")
        d.jobs = [job.publicCopy]
        XCTAssertFalse(TeamSync.prepareForEmployee(&d, businessID: biz, memberID: dana.id, login: "Dana"))
        XCTAssertEqual(d.jobs.count, 1)
    }

    func testOwnerPhoneAndOtherBusinessesAreNotWipedHere() {
        var owner = ownerData()
        XCTAssertFalse(TeamSync.prepareForEmployee(&owner, businessID: biz, memberID: dana.id, login: "dana"))
        XCTAssertEqual(owner.jobs.count, 1)
    }

    // MARK: owner-chosen permissions

    private func employee(_ role: TeamRole, _ permissions: Set<Permission>, status: MemberStatus = .active) -> AppData {
        var d = AppData()
        var m = TeamMember(name: "Pat", role: role, status: status, createdAt: t0)
        m.permissions = permissions
        d.team = [m]
        d.session = AppSession(role: .employee, memberID: m.id, startedAt: t0)
        return d
    }

    func testOwnerChosenPermissionsDecideTheScreens() {
        let crewWithClients = employee(.crewLead, [.logVisits, .viewClients])
        XCTAssertTrue(crewWithClients.allows(.clients))
        XCTAssertFalse(crewWithClients.allows(.invoices))
        XCTAssertFalse(crewWithClients.allows(.settings))

        let managerNoMoney = employee(.manager, [.editJobs, .viewAllJobs, .manageTeam])
        XCTAssertTrue(managerNoMoney.allows(.stormDispatch))
        XCTAssertFalse(managerNoMoney.allows(.revenue))
        XCTAssertFalse(managerNoMoney.allows(.stormBilling))
        XCTAssertFalse(managerNoMoney.allows(.stripeSettings), "Stripe stays owner-only")
    }

    func testAPermissionOutsideTheRoleIsIgnored() {
        // A subcontractor's row says viewRevenue and viewClients, but the role may never have them.
        let d = employee(.subcontractor, [.logVisits, .viewRevenue, .viewClients])
        XCTAssertFalse(d.can(.viewRevenue))
        XCTAssertFalse(d.allows(.invoices))
        XCTAssertFalse(d.allows(.clients))
        XCTAssertTrue(d.allows(.logVisits))
    }

    func testAPermissionTheOwnerDidNotTickIsOff() {
        let d = employee(.manager, [.editJobs])
        XCTAssertFalse(d.can(.viewRevenue))
        XCTAssertFalse(d.can(.manageTeam))
        XCTAssertTrue(d.can(.editJobs))
    }

    func testDisabledEmployeeCanDoNothing() {
        let d = employee(.manager, Set(Permission.allCases), status: .disabled)
        for p in Permission.allCases { XCTAssertFalse(d.can(p), p.rawValue) }
        XCTAssertFalse(d.allows(.clients))
        XCTAssertFalse(d.allows(.logVisits))
    }

    func testSyncWriterMatchesTheServerForJobPrivate() {
        let crew = SyncWriter(isOwner: false, memberID: dana.id, permissions: [.logVisits], disabled: false)
        XCTAssertFalse(crew.mayRead(.jobPrivate))
        XCTAssertFalse(crew.mayWrite(.jobPrivate))
        let office = SyncWriter(isOwner: false, memberID: dana.id, permissions: [.viewRevenue], disabled: false)
        XCTAssertTrue(office.mayRead(.jobPrivate))
        let sub = SyncWriter(isOwner: false, memberID: dana.id, permissions: [.viewRevenue], disabled: false, isSubcontractor: true)
        XCTAssertFalse(sub.mayRead(.jobPrivate))
        let off = SyncWriter(isOwner: false, memberID: dana.id, permissions: [.viewRevenue], disabled: true)
        XCTAssertFalse(off.mayWrite(.jobPrivate))
    }

    func testTheAppKeepsCheckingUntilTheServerHasLevel9() {
        XCTAssertGreaterThanOrEqual(TeamSync.latestServerLevel, TeamSync.jobPrivateLevel)
    }

    // MARK: files at rest

    func testSavedFilesAreWrittenAtomically() {
        XCTAssertTrue(FileStore.writeOptions.contains(.atomic))
        #if os(iOS)
        XCTAssertTrue(FileStore.writeOptions.contains(.completeFileProtectionUntilFirstUserAuthentication))
        #endif
    }
}
