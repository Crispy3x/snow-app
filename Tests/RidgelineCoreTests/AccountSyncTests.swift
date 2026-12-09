import XCTest
@testable import RidgelineCore

/// An in-memory `records` table like TeamSyncTests' one, that can also be offline and can hand out rows a login should
/// not get (to check the phone's own read filter).
private final class AccountFakeServer: TeamSyncRemote, @unchecked Sendable {
    let businessID: UUID
    var rows: [String: SyncRow] = [:]
    var seq: Int64 = 0
    var pushes: [[SyncRow]] = []
    var offline = false

    init(_ businessID: UUID) { self.businessID = businessID }

    func push(_ rows: [SyncRow]) async throws -> [String] {
        if offline { throw TeamCloudError.offline }
        pushes.append(rows)
        for row in rows {
            var wire = try JSONDecoder().decode(SyncRow.self, from: JSONEncoder().encode(row))
            // Append-only kinds keep the first copy, as the server trigger does.
            if SyncKind(rawValue: row.kind)?.isAppendOnly == true, self.rows[wire.key] != nil { continue }
            seq += 1
            wire.seq = seq
            self.rows[wire.key] = wire
        }
        return []
    }

    func pull(businessID: UUID, after cursor: Int64) async throws -> [SyncRow] {
        if offline { throw TeamCloudError.offline }
        return rows.values.filter { $0.businessID == businessID && ($0.seq ?? 0) > cursor }.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
    }

    func row(_ kind: SyncKind, _ id: UUID) -> SyncRow? { rows[TeamSync.key(kind, id)] }
    var kinds: Set<String> { Set(rows.values.map(\.kind)) }
}

final class AccountSyncTests: XCTestCase {
    private let biz = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let customer = Customer(name: "Acme Plaza", phone: "555-0100")
    private lazy var site = Site(customerID: customer.id, address: "1 Main St", latitude: 45, longitude: -93)
    private lazy var dana = TeamMember(name: "Dana", role: .crewMember, createdAt: t0)

    private func linked(role: String = "owner", member: UUID? = nil, permissions: Set<Permission> = [], level: Int = AccountSync.level) -> AppData {
        var d = AppData()
        var s = TeamSyncState(businessID: biz, role: role, memberID: member)
        s.permissions = permissions.map(\.rawValue).sorted()
        s.serverLevel = level
        d.teamSync = s
        return d
    }

    private func weather(_ at: Date) -> VerifiedWeather {
        VerifiedWeather(retrievedAt: at, forTime: at, notAvailableReason: "Test stamp")
    }

    /// The owner's phone with a bit of everything that used to stay on the phone.
    private func ownerPhone() -> AppData {
        var d = linked()
        d.companyName = "Ridge Plow"
        d.depot = Coordinate(latitude: 45, longitude: -93)
        d.customers = [customer]
        d.sites = [site]
        d.team = [dana]
        d.contracts = [SnowContract(siteID: site.id, season: "2026-27", terms: .perPush(rate: Money(dollars: 55)))]
        d.expenses = [Expense(date: t0, category: .fuel, amount: Money(dollars: 80), vendor: "Holiday", receiptPhoto: "ABC-123.jpg")]
        d.laborCostPerHour = Money(dollars: 28)
        d.saltCostPerPound = Money(cents: 12)
        d.profile.services = [.snowPlowing, .salting, .mowing, .shoveling]
        d.profile.paymentInstructions = "Check to Ridge Plow"
        d.profile.appearance = "light"
        d.profile.onboardingCompletedAt = t0
        d.lateFeePolicy.flatFee = Money(dollars: 15)
        d.portalLinks = [PortalLink(siteID: site.id, token: "abcdefghijklmnopqrstuvwxyz", createdAt: t0)]
        d.portalLookupSalt = "salt-from-the-first-phone"
        d.serviceRequests = [ServiceRequest(siteID: site.id, kind: .service, note: "Please come", createdAt: t0)]
        d.customerNotices.serviceReport = true
        d.customerNotices.uploadedPhotoIDs = ["only-on-this-phone"]
        d.onlinePayments.businessState = "MN"
        d.quickBooks.companyName = "Ridge Plow LLC"
        d.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Owner", stormID: "S1", arrival: t0, departure: t0 + 1800))
        d.stampVisitWeather(visitID: d.visitLog.entries[0].record.id, weather: weather(t0))
        return d
    }

    // MARK: round trip

    func testEverythingReachesTheAccountAndAnotherOwnerPhone() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        // The first round only takes the account's settings (none yet); the second sends this phone's.
        XCTAssertNotNil(owner.teamSync?.accountPulledAt)
        XCTAssertNil(server.row(.setting, AccountSection.business.id))
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)
        for kind in ["contract", "expense", "visitWeather", "setting", "moneySetting", "ownerData"] {
            XCTAssertTrue(server.kinds.contains(kind), kind)
        }
        XCTAssertEqual(server.row(.contract, owner.contracts[0].id)?.siteID, site.id)
        XCTAssertEqual(server.row(.contract, owner.contracts[0].id)?.customerID, customer.id)
        // No money in the row every member can read.
        let business = try XCTUnwrap(server.row(.setting, AccountSection.business.id)?.data)
        XCTAssertEqual(business["companyName"], .string("Ridge Plow"))
        XCTAssertNil(business["laborCostPerHour"])
        XCTAssertNil(business["profile"])
        // Per-device choices and the server-side memory are not in the rows.
        let money = try XCTUnwrap(server.row(.moneySetting, AccountSection.money.id)?.data)
        XCTAssertNil(money["profile"]?["appearance"])
        XCTAssertNil(server.row(.ownerData, AccountSection.notices.id)?.data["uploadedPhotoIDs"])

        var tablet = linked()
        tablet.profile.appearance = "dark"
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 2)
        XCTAssertEqual(tablet.companyName, "Ridge Plow")
        XCTAssertEqual(tablet.depot, owner.depot)
        XCTAssertEqual(tablet.contracts, owner.contracts)
        XCTAssertEqual(tablet.expenses, owner.expenses)
        XCTAssertEqual(tablet.laborCostPerHour, Money(dollars: 28))
        XCTAssertEqual(tablet.profile.services, owner.profile.services)
        XCTAssertEqual(tablet.profile.paymentInstructions, "Check to Ridge Plow")
        XCTAssertEqual(tablet.profile.appearance, "dark")                    // its own look stays
        XCTAssertEqual(tablet.portalLinks, owner.portalLinks)
        XCTAssertEqual(tablet.portalLookupSalt, "salt-from-the-first-phone")
        XCTAssertEqual(tablet.serviceRequests, owner.serviceRequests)
        XCTAssertTrue(tablet.customerNotices.serviceReport)
        XCTAssertEqual(tablet.customerNotices.uploadedPhotoIDs, [])
        XCTAssertEqual(tablet.onlinePayments.businessState, "MN")
        XCTAssertEqual(tablet.quickBooks.companyName, "Ridge Plow LLC")
        XCTAssertEqual(tablet.verifiedWeather(forVisit: owner.visitLog.entries[0].record.id)?.notAvailableReason, "Test stamp")
        XCTAssertTrue(tablet.visitLog.verify())

        // Nothing changed: nobody sends anything again (the profile's sets give the same fingerprint every time).
        let before = server.pushes.count
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 3)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 3)
        XCTAssertEqual(server.pushes.count, before)
        XCTAssertEqual(TeamSync.pendingChangeCount(owner), 0)
    }

    func testProfileSetsGiveTheSameFingerprintWhateverTheirOrder() {
        var a = AppData(), b = AppData()
        a.profile.services = [.snowPlowing, .salting, .mowing, .shoveling, .landscaping]
        b.profile.services = [.landscaping, .shoveling, .mowing, .salting, .snowPlowing]
        XCTAssertEqual(AccountSync.payload(.money, a), AccountSync.payload(.money, b))
    }

    // MARK: server without the migration

    func testAServerWithoutMigration0008GetsNoneOfTheNewKinds() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        owner.teamSync?.serverLevel = TeamSync.subcontractorLevel
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)
        XCTAssertTrue(server.kinds.isDisjoint(with: ["contract", "expense", "visitWeather", "setting", "moneySetting", "ownerData"]))
        XCTAssertNil(owner.teamSync?.accountPulledAt)
        XCTAssertTrue(server.kinds.contains("customer"))
    }

    func testTheAppAsksForTheServerLevelUntilItHasTheNewest() {
        var s = TeamSyncState(businessID: biz)
        s.serverLevel = TeamSync.proFoundationLevel
        XCTAssertTrue(TeamSync.needsServerLevelCheck(s, now: t0))          // 4 seen once: it still asks (was a bug: stopped at 4)
        s.serverLevelCheckedAt = t0
        XCTAssertFalse(TeamSync.needsServerLevelCheck(s, now: t0 + 60))
        XCTAssertTrue(TeamSync.needsServerLevelCheck(s, now: t0 + 16 * 60))
        s.serverLevel = TeamSync.latestServerLevel
        XCTAssertFalse(TeamSync.needsServerLevelCheck(s, now: t0 + 99_999))
    }

    // MARK: first upload and restore never lose anything

    func testANewPhoneTakesTheAccountsSettingsAndKeepsItsOwnRecords() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)

        // A second phone set up on its own before signing in: a name typed in the welcome questions, its own client,
        // its own client page link and a cost the account does not have yet.
        var fresh = linked()
        fresh.companyName = "Ridge"
        fresh.profile.onboardingCompletedAt = t0 + 5
        let mine = Customer(name: "Only Here", phone: "555-0199")
        let mySite = Site(customerID: mine.id, address: "9 Elm St")
        fresh.customers = [mine]
        fresh.sites = [mySite]
        fresh.portalLinks = [PortalLink(siteID: mySite.id, token: "zyxwvutsrqponmlkjihgfedcba", createdAt: t0)]
        fresh.portalLookupSalt = "a-second-salt"
        fresh.expenses = [Expense(date: t0, category: .repairs, amount: Money(dollars: 40))]
        try await TeamSync.syncOnce(&fresh, remote: server, now: t0 + 10)
        // Settings: the account's values win, lists are joined.
        XCTAssertEqual(fresh.companyName, "Ridge Plow")
        XCTAssertEqual(fresh.laborCostPerHour, Money(dollars: 28))
        XCTAssertEqual(fresh.portalLookupSalt, "salt-from-the-first-phone")
        XCTAssertEqual(Set(fresh.portalLinks.map(\.siteID)), [site.id, mySite.id])
        // Records: both sides kept.
        XCTAssertEqual(Set(fresh.customers.map(\.id)), [customer.id, mine.id])
        XCTAssertEqual(fresh.expenses.count, 2)
        // The settings never went up blank or over the account's in that first round.
        XCTAssertEqual(server.row(.setting, AccountSection.business.id)?.data["companyName"], .string("Ridge Plow"))

        // Next round: the joined lists and its own records go up; the first phone gets them.
        try await TeamSync.syncOnce(&fresh, remote: server, now: t0 + 11)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 12)
        XCTAssertEqual(Set(owner.customers.map(\.id)), [customer.id, mine.id])
        XCTAssertEqual(Set(owner.portalLinks.map(\.siteID)), [site.id, mySite.id])
        XCTAssertEqual(owner.expenses.count, 2)
        XCTAssertEqual(owner.portalLookupSalt, "salt-from-the-first-phone")
    }

    func testAReinstalledPhoneGetsEverythingBack() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)

        var reinstalled = linked()
        try await TeamSync.syncOnce(&reinstalled, remote: server, now: t0 + 20)
        XCTAssertEqual(reinstalled.companyName, owner.companyName)
        XCTAssertEqual(reinstalled.customers, owner.customers)
        XCTAssertEqual(reinstalled.sites, owner.sites)
        XCTAssertEqual(reinstalled.contracts, owner.contracts)
        XCTAssertEqual(reinstalled.expenses, owner.expenses)
        XCTAssertEqual(reinstalled.profile.onboardingCompletedAt, t0)          // the welcome questions do not come back
        XCTAssertEqual(reinstalled.servicePrices, owner.servicePrices)
        XCTAssertEqual(reinstalled.lateFeePolicy, owner.lateFeePolicy)
        // Nothing of a blank phone went up afterwards.
        let before = server.pushes.count
        try await TeamSync.syncOnce(&reinstalled, remote: server, now: t0 + 21)
        XCTAssertEqual(server.pushes.count, before)
        // The receipt photo and the visit photo are asked for from storage.
        var withPhoto = reinstalled
        let photo = PhotoRef(kind: .before, filename: "P1.jpg", capturedAt: t0, sha256: String(repeating: "a", count: 64))
        withPhoto.visitLog.appendSynced(VisitRecord(siteID: site.id, crewMemberName: "Dana", stormID: "S1", arrival: t0, photos: [photo]))
        let wanted = MediaUploads.downloadsWanted(withPhoto, now: t0, hasFile: { _, _ in false })
        XCTAssertTrue(wanted.contains { $0.kind == .photo && $0.localFilename == "P1.jpg" && $0.remotePath.hasSuffix("/\(String(repeating: "a", count: 64)).jpg") })
        XCTAssertTrue(wanted.contains { $0.kind == .receipt && $0.remotePath == "\(biz.uuidString.lowercased())/\(owner.expenses[0].id.uuidString.lowercased())/receipt/abc-123.jpg" && $0.localFilename == "ABC-123.jpg" })
        XCTAssertTrue(MediaUploads.downloadsWanted(withPhoto, now: t0, hasFile: { _, _ in true }).isEmpty)
    }

    func testAChangeMadeHereWhileAnotherPhoneChangedTheSameSectionKeepsBoth() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)
        var tablet = linked()
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 2)

        // Offline on the phone: a request arrives and the labor cost changes. Meanwhile the tablet adds another request.
        let fromPhone = ServiceRequest(siteID: site.id, kind: .service, note: "From the phone", createdAt: t0 + 3)
        owner.serviceRequests.append(fromPhone)
        owner.laborCostPerHour = Money(dollars: 30)
        let fromTablet = ServiceRequest(siteID: site.id, kind: .service, note: "From the tablet", createdAt: t0 + 4)
        tablet.serviceRequests.append(fromTablet)
        tablet.laborCostPerHour = Money(dollars: 26)
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 5)

        // The phone pushes first (its change wins the cost), then pulls the tablet's: the requests are joined.
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 6)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 7)
        XCTAssertEqual(Set(owner.serviceRequests.map(\.note)), ["Please come", "From the phone"])   // its push won the row
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 8)
        XCTAssertEqual(tablet.laborCostPerHour, Money(dollars: 30))

        // The other order: the tablet changed and pushed; the phone has an unsent change: both requests kept.
        let late = ServiceRequest(siteID: site.id, kind: .service, note: "Late one", createdAt: t0 + 9)
        tablet.serviceRequests.append(late)
        try await TeamSync.syncOnce(&tablet, remote: server, now: t0 + 10)
        var unsent = owner
        unsent.serviceRequests.append(fromTablet)
        // apply only (as if the push had failed): the unsent change stays and the tablet's request is joined in.
        let rows = try await server.pull(businessID: biz, after: unsent.teamSync?.cursor ?? 0)
        TeamSync.apply(rows, to: &unsent)
        XCTAssertTrue(unsent.serviceRequests.contains { $0.note == "Late one" })
        XCTAssertTrue(unsent.serviceRequests.contains { $0.note == "From the tablet" })
        XCTAssertGreaterThan(TeamSync.pendingChangeCount(unsent), 0)      // the joined list goes up next
    }

    // MARK: who gets what

    func testCrewPhonesNeverGetMoneyOrOwnerRowsEvenIfTheServerSentThem() async throws {
        let server = AccountFakeServer(biz)
        var owner = ownerPhone()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 1)

        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock])
        crew.companyName = "From membership"
        crew.laborCostPerHour = .zero
        // The fake server hands out every row (as if a policy were wrong); the phone's own filter must still refuse them.
        try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 2)
        XCTAssertEqual(crew.companyName, "Ridge Plow")                 // business settings: every member
        XCTAssertEqual(crew.laborCostPerHour, .zero)
        XCTAssertTrue(crew.contracts.isEmpty)
        XCTAssertTrue(crew.expenses.isEmpty)
        XCTAssertTrue(crew.portalLinks.isEmpty)
        XCTAssertEqual(crew.portalLookupSalt, "")
        XCTAssertNil(crew.profile.paymentInstructions.isEmpty ? nil : crew.profile.paymentInstructions)
        XCTAssertEqual(crew.onlinePayments.businessState, "")
        // The crew phone changes its local copy of the settings: nothing goes up and no warning is shown.
        crew.routeSettings.defaultServiceMinutes += 5
        let pushesBefore = server.pushes.count
        try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 3)
        XCTAssertEqual(server.pushes.count, pushesBefore)
        XCTAssertNil(crew.teamSync?.lastError)

        let writer = SyncWriter(state: crew.teamSync!)
        for kind: SyncKind in [.contract, .expense, .moneySetting, .ownerData] { XCTAssertFalse(writer.mayRead(kind), kind.rawValue) }
        for kind: SyncKind in [.contract, .expense, .moneySetting, .ownerData, .setting] { XCTAssertFalse(writer.mayWrite(kind), kind.rawValue) }
        XCTAssertTrue(writer.mayWrite(.visitWeather))
        let sub = SyncWriter(isOwner: false, memberID: UUID(), permissions: [.logVisits, .useTimeClock], disabled: false, isSubcontractor: true)
        for kind: SyncKind in [.setting, .visitWeather, .contract, .moneySetting, .ownerData] { XCTAssertFalse(sub.mayRead(kind), kind.rawValue) }
        let office = SyncWriter(isOwner: false, memberID: UUID(), permissions: [.viewRevenue, .manageSettings], disabled: false)
        XCTAssertTrue(office.mayWrite(.moneySetting))
        XCTAssertTrue(office.mayRead(.expense))
        XCTAssertFalse(office.mayRead(.ownerData))
    }

    func testCrewVisitWeatherReachesTheOwnerOnce() async throws {
        let server = AccountFakeServer(biz)
        var owner = linked()
        owner.customers = [customer]
        owner.sites = [site]
        owner.team = [dana]
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock])
        try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 1)
        crew.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Dana", stormID: "S1", arrival: t0))
        let visitID = crew.visitLog.entries.last!.record.id
        crew.stampVisitWeather(visitID: visitID, weather: weather(t0))
        try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 2)
        XCTAssertEqual(server.row(.visitWeather, visitID)?.siteID, site.id)
        // The owner stamped the same visit on its own after pulling it? It keeps the first (crew) stamp.
        try await TeamSync.syncOnce(&owner, remote: server, now: t0 + 3)
        XCTAssertEqual(owner.verifiedWeather(forVisit: visitID)?.notAvailableReason, "Test stamp")
        XCTAssertTrue(owner.visitLog.verify())
        XCTAssertEqual(TeamSync.pendingChangeCount(owner), 0)
    }

    // MARK: offline

    func testOfflineChangesWaitOnThePhoneAndGoOutLater() async throws {
        let server = AccountFakeServer(biz)
        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock])
        try await TeamSync.syncOnce(&crew, remote: server, now: t0)
        crew.timeEntries.append(TimeEntry(memberName: "Dana", start: t0, end: nil, memberID: dana.id))
        crew.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Dana", stormID: "S1", arrival: t0))
        XCTAssertEqual(TeamSync.pendingChangeCount(crew), 2)
        server.offline = true
        do {
            try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 1)
            XCTFail("expected offline")
        } catch let error as TeamCloudError {
            XCTAssertEqual(error, .offline)
        }
        XCTAssertEqual(TeamSync.pendingChangeCount(crew), 2)            // still waiting, nothing marked as sent
        XCTAssertEqual(crew.timeEntries.count, 1)
        server.offline = false
        try await TeamSync.syncOnce(&crew, remote: server, now: t0 + 60)
        XCTAssertEqual(TeamSync.pendingChangeCount(crew), 0)
        XCTAssertEqual(server.kinds, ["timeEntry", "visit"])
    }

    func testStatusWords() {
        func status(_ linked: Bool = true, signedIn: Bool = true, busy: Bool = false, offline: Bool = false, pending: Int = 0,
                    last: Date? = Date(timeIntervalSince1970: 1_800_000_000)) -> AccountSyncStatus {
            AccountSyncStatus.make(linked: linked, signedIn: signedIn, busy: busy, offline: offline, pending: pending, lastSyncAt: last,
                                   lastError: nil, now: Date(timeIntervalSince1970: 1_800_000_120))
        }
        XCTAssertEqual(status(false).title, "Only on this phone")
        XCTAssertEqual(status().title, "Synced")
        XCTAssertEqual(status().detail, "Everything is saved. Last synced 2 min ago")
        XCTAssertEqual(status(pending: 3).title, "Waiting to sync")
        XCTAssertEqual(status(pending: 1).detail, "1 change waiting. Sending in a moment.")
        XCTAssertEqual(status(offline: true, pending: 2).title, "Offline")
        XCTAssertTrue(status(offline: true, pending: 2).detail.hasPrefix("2 changes waiting"))
        XCTAssertEqual(status(signedIn: false, pending: 2).title, "Signed out")
        XCTAssertEqual(status(busy: true).title, "Syncing…")
        XCTAssertEqual(status(last: nil).title, "Not synced yet")
        XCTAssertEqual(status(offline: true).tone, .problem)
        XCTAssertEqual(status().tone, .good)
    }

    // MARK: team page

    func testLastSeenTurnsAnInviteIntoAnActiveMember() {
        var owner = linked()
        var invited = dana
        invited.status = .invited
        owner.team = [invited]
        owner.teamSync?.cloudLogins[dana.id.uuidString] = "dana"
        XCTAssertEqual(TeamSync.memberPhoneText(invited, state: owner.teamSync, now: t0), "Has not signed in on their phone yet")
        TeamSync.applyLastSeen([TeamLastSeen(memberID: dana.id, lastSeenAt: t0 - 180)], to: &owner)
        XCTAssertEqual(owner.team[0].status, .active)
        XCTAssertEqual(owner.team[0].joinedAt, t0 - 180)
        XCTAssertEqual(TeamSync.memberPhoneText(owner.team[0], state: owner.teamSync, now: t0), "Phone synced 3 min ago")
        var noLogin = dana
        noLogin.id = UUID()
        XCTAssertEqual(TeamSync.memberPhoneText(noLogin, state: owner.teamSync, now: t0), "No login for their own phone yet")
        XCTAssertEqual(TeamSync.memberPhoneText(noLogin, state: nil, now: t0), "Signs in on this phone only")
    }

    func testLastSeenRowsDecodeFromTheRPC() throws {
        let json = #"[{"member_id":"\#(dana.id.uuidString.lowercased())","last_seen_at":"2026-12-07T19:30:54.123456+00:00"},{"member_id":"\#(UUID().uuidString)","last_seen_at":null}]"#
        let rows = try JSONDecoder().decode([TeamLastSeen].self, from: Data(json.utf8))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].memberID, dana.id)
        XCTAssertNotNil(rows[0].lastSeenAt)
        XCTAssertNil(rows[1].lastSeenAt)
    }

    // MARK: files

    func testReceiptsUploadOnlyWithRevenueAccessAndAtLevel8() {
        var owner = ownerPhone()
        MediaUploads.enqueueNew(&owner, now: t0)
        XCTAssertTrue(owner.uploadQueue.items.contains { $0.kind == .receipt && $0.bucket == "documents" && $0.remotePath.hasSuffix("/receipt/abc-123.jpg") })
        var older = ownerPhone()
        older.teamSync?.serverLevel = TeamSync.subcontractorLevel
        MediaUploads.enqueueNew(&older, now: t0)
        XCTAssertFalse(older.uploadQueue.items.contains { $0.kind == .receipt })
        var crew = ownerPhone()
        crew.teamSync = linked(role: "crewMember", member: dana.id, permissions: [.logVisits]).teamSync
        MediaUploads.enqueueNew(&crew, now: t0)
        XCTAssertFalse(crew.uploadQueue.items.contains { $0.kind == .receipt })
        // A photo that is not on this phone (it came from another phone) is not queued for upload.
        var noFiles = ownerPhone()
        noFiles.visitLog.appendSynced(VisitRecord(siteID: site.id, crewMemberName: "Dana", stormID: "S1", arrival: t0,
                                                  photos: [PhotoRef(kind: .after, filename: "X.jpg", capturedAt: t0, sha256: String(repeating: "b", count: 64))]))
        MediaUploads.enqueueNew(&noFiles, now: t0, hasFile: { _, _ in false })
        XCTAssertTrue(noFiles.uploadQueue.items.isEmpty)
        XCTAssertTrue(MediaUploads.receiptPath(businessID: biz, expenseID: UUID(), filename: "../../etc")?.hasSuffix("/receipt/etc") ?? false)   // folders dropped
        XCTAssertNil(MediaUploads.receiptPath(businessID: biz, expenseID: UUID(), filename: "a b.jpg"))
    }

    func testDownloadsKeepOnlyMatchingFilesAndBackOff() {
        let bytes = Data("photo bytes".utf8)
        let good = MediaDownloadItem(kind: .photo, remotePath: "b/s/x.jpg", localFilename: "x.jpg", sha256: TeamSync.hexDigest(bytes))
        XCTAssertTrue(MediaUploads.downloadMatches(good, bytes: bytes))
        XCTAssertFalse(MediaUploads.downloadMatches(good, bytes: Data("swapped".utf8)))
        XCTAssertTrue(MediaUploads.downloadMatches(MediaDownloadItem(kind: .receipt, remotePath: "r", localFilename: "r.jpg", sha256: ""), bytes: bytes))
        XCTAssertFalse(MediaUploads.downloadMatches(good, bytes: Data()))

        var state = MediaDownloadState()
        XCTAssertTrue(state.isDue("p", now: t0))
        state.noteFailure("p", error: "Not uploaded yet", now: t0)
        XCTAssertFalse(state.isDue("p", now: t0 + 10))
        XCTAssertTrue(state.isDue("p", now: t0 + 31))
        for i in 0..<MediaDownloadState.maxAttempts { state.noteFailure("p", error: "x", now: t0 + Double(i)) }
        XCTAssertFalse(state.isDue("p", now: t0 + 999_999))
        XCTAssertEqual(state.stuckCount, 1)
        state.retryAll(now: t0)
        XCTAssertTrue(state.isDue("p", now: t0))
        state.noteSuccess("p")
        XCTAssertEqual(state.downloaded, 1)
        XCTAssertTrue(state.misses.isEmpty)

        XCTAssertEqual(TeamCloud.downloadOutcome(status: 200, data: bytes), .downloaded(bytes))
        XCTAssertEqual(TeamCloud.downloadOutcome(status: 400, data: Data(#"{"error":"not_found","message":"Object not found"}"#.utf8)), .missing)
        XCTAssertEqual(TeamCloud.downloadOutcome(status: 403, data: Data()), .notAllowed)
        if case .failed = TeamCloud.downloadOutcome(status: 503, data: Data()) {} else { XCTFail("503 should retry") }
    }

    func testOldSavedDataLoadsWithTheNewFields() throws {
        let old = #"{"schemaVersion":2,"companyName":"Old","teamSync":{"businessID":"\#(biz.uuidString)","role":"owner","serverLevel":7}}"#
        let d = try JSONDecoder().decode(AppData.self, from: Data(old.utf8))
        XCTAssertEqual(d.mediaDownloads, MediaDownloadState())
        XCTAssertNil(d.teamSync?.accountPulledAt)
        XCTAssertEqual(d.teamSync?.memberLastSeen, [:])
        XCTAssertEqual(d.teamSync?.serverLevel, 7)
    }

    func testAppleSignInErrorsAreSaidPlainly() {
        let off = TeamCloud.authError(status: 400, data: Data(#"{"error_code":"provider_disabled","msg":"Unsupported provider: provider is not enabled"}"#.utf8), apple: true)
        XCTAssertEqual(off, .rejected("Sign in with Apple is not set up for accounts yet. Use your email and a password instead."))
        let bad = TeamCloud.authError(status: 400, data: Data(#"{"error_code":"bad_jwt"}"#.utf8), apple: true)
        XCTAssertEqual(bad, .rejected("Apple's sign-in was not accepted. Try again, or use your email and a password."))
    }

    func testSectionIDsAreFixedAndKnown() {
        XCTAssertEqual(AccountSection.business.id.uuidString, "A11CE000-0000-4000-8000-000000000001")
        XCTAssertEqual(Set(AccountSection.allCases.map(\.id)).count, AccountSection.allCases.count)
        for s in AccountSection.allCases { XCTAssertEqual(AccountSection(id: s.id), s) }
        XCTAssertNil(AccountSection(id: UUID()))
        XCTAssertEqual(AccountSection.sections(of: .ownerData), [.office, .notices, .payments, .quickBooks])
    }

    // MARK: quick sync after field work, retry wait

    func testFieldWorkGoesOutAfterOneSecondAndRetriesBackOff() throws {
        var d = AppData()
        let before = TeamSync.fieldPulse(d)
        XCTAssertEqual(TeamSync.sendDelay(before: before, after: TeamSync.fieldPulse(d)), 5)
        XCTAssertEqual(TeamSync.sendDelay(before: nil, after: before), 5)
        try d.clockIn(member: "Dana", siteID: nil, now: t0)
        let clockedIn = TeamSync.fieldPulse(d)
        XCTAssertEqual(TeamSync.sendDelay(before: before, after: clockedIn), 1, "a clock in goes out quickly")
        try d.clockOut(member: "Dana", now: t0.addingTimeInterval(3600))
        XCTAssertEqual(TeamSync.sendDelay(before: clockedIn, after: TeamSync.fieldPulse(d)), 1, "a clock out too")
        d.companyName = "Typing"
        let typed = TeamSync.fieldPulse(d)
        XCTAssertEqual(TeamSync.sendDelay(before: typed, after: TeamSync.fieldPulse(d)), 5)
        XCTAssertEqual(TeamSync.retryDelay(afterFailures: 1), 30)
        XCTAssertEqual(TeamSync.retryDelay(afterFailures: 2), 60)
        XCTAssertEqual(TeamSync.retryDelay(afterFailures: 3), 120)
        XCTAssertEqual(TeamSync.retryDelay(afterFailures: 5), 300)
        XCTAssertEqual(TeamSync.retryDelay(afterFailures: 50), 300)
    }

    func testUsernameSuggestedFromTheName() {
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "Dana Cole", taken: []), "dana")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "Dana Cole", taken: ["dana"]), "dana.c")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "Dana Cole", taken: ["DANA", "dana.c"]), "dana2")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "  José  Núñez ", taken: []), "jose")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "Al Li", taken: []), "alli")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "Bo", taken: []), "bo1")
        XCTAssertEqual(LoginRules.suggestedUsername(forName: "!!!", taken: []), "")
        for name in ["Dana Cole", "José Núñez", "Bo", "Al Li"] {
            XCTAssertTrue(TeamCloud.isValidUsername(LoginRules.suggestedUsername(forName: name, taken: [])), name)
        }
    }
}
