import XCTest
@testable import RidgelineCore

/// An in-memory `saved_routes` table with the migration's rules: rows go through JSON, an older updated_at never
/// overwrites a newer one, writes need the owner or editJobs, and reads are filtered like the row security.
private final class FakeRouteServer: SavedRouteRemote, @unchecked Sendable {
    var rows: [UUID: SavedRouteRow] = [:]
    var hasTable = true
    var pushes: [[SavedRouteRow]] = []
    /// Who is calling: nil = owner or editJobs (reads all, writes); a member id = crew (reads rows with them in crew).
    var crewCaller: UUID?
    var viewsAll = false

    func pullSavedRoutes(businessID: UUID) async throws -> [SavedRouteRow]? {
        guard hasTable else { return nil }
        let visible = rows.values.filter { $0.businessID == businessID }
            .filter { r in crewCaller == nil || viewsAll || r.crew.contains(crewCaller!) }
        let wire = try JSONEncoder().encode(visible.sorted { $0.key < $1.key })
        return try JSONDecoder().decode([SavedRouteRow].self, from: wire)
    }

    func pushSavedRoutes(_ rows: [SavedRouteRow]) async throws -> Bool {
        guard hasTable else { return false }
        guard crewCaller == nil else { throw TeamCloudError.notAllowed(nil) }
        pushes.append(rows)
        let wire = try JSONDecoder().decode([SavedRouteRow].self, from: JSONEncoder().encode(rows))
        for row in wire {
            if let old = self.rows[row.id], row.updatedAt < old.updatedAt { continue }
            self.rows[row.id] = row
        }
        return true
    }
}

final class RouteSyncTests: XCTestCase {
    private let biz = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let dana = UUID()
    private let sam = UUID()
    private let siteA = UUID()
    private let siteB = UUID()

    private func linked(role: String = "owner", member: UUID? = nil, permissions: Set<Permission> = []) -> AppData {
        var d = AppData()
        var s = TeamSyncState(businessID: biz, role: role, memberID: member)
        s.permissions = permissions.map(\.rawValue).sorted()
        d.teamSync = s
        return d
    }

    private func crewPhone(_ member: UUID) -> AppData {
        linked(role: "crewMember", member: member, permissions: [.logVisits, .useTimeClock])
    }

    private func route(_ name: String, crew: [UUID] = [], at: Date? = nil) -> SavedRoute {
        SavedRoute(name: name, siteIDs: [siteA, siteB], serviceFilter: .snow, crewMemberIDs: crew, notes: "Salt the walks",
                   createdAt: t0, updatedAt: at ?? t0)
    }

    // MARK: encoding

    func testRowEncodesTheColumnsTheTableHas() throws {
        let r = route("Crew 1", crew: [dana], at: t0.addingTimeInterval(0.75))
        let row = SavedRouteRow(businessID: biz, route: r)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as! [String: Any]
        XCTAssertEqual(Set(json.keys), ["business_id", "id", "data", "deleted", "crew", "updated_at"])
        XCTAssertEqual(json["business_id"] as? String, biz.uuidString.lowercased())
        XCTAssertEqual(json["id"] as? String, r.id.uuidString.lowercased())
        XCTAssertEqual(json["crew"] as? [String], [dana.uuidString.lowercased()])
        XCTAssertEqual(json["updated_at"] as? String, "2027-01-15T08:00:00Z")       // whole seconds, UTC
        XCTAssertEqual(json["deleted"] as? Bool, false)
        let data = try XCTUnwrap(json["data"] as? [String: Any])
        XCTAssertEqual(data["name"] as? String, "Crew 1")
        XCTAssertEqual((data["siteIDs"] as? [String])?.count, 2)
        XCTAssertEqual(row.route?.name, "Crew 1")
        XCTAssertEqual(row.route?.crewMemberIDs, [dana])
        XCTAssertEqual(row.route?.notes, "Salt the walks")
    }

    func testRowReadsWhatPostgRESTSendsBack() throws {
        let id = UUID()
        for stamp in ["2027-01-15T08:00:00+00:00", "2027-01-15T08:00:00.123456+00:00", "2027-01-15T03:00:00-05:00",
                      "2027-01-15 08:00:00+00", "2027-01-15T08:00:00Z"] {
            let text = """
            [{"business_id":"\(biz.uuidString.lowercased())","id":"\(id.uuidString.lowercased())",
              "data":{"id":"\(id.uuidString)","name":"Commercial Snow Route","createdAt":"2027-01-15T08:00:00Z"},
              "deleted":false,"crew":[],"updated_at":"\(stamp)"}]
            """
            let rows = try JSONDecoder().decode([SavedRouteRow].self, from: Data(text.utf8))
            XCTAssertEqual(rows.first?.updatedAt, t0, stamp)
            XCTAssertEqual(rows.first?.route?.name, "Commercial Snow Route")
            XCTAssertEqual(rows.first?.route?.id, id)
        }
    }

    func testTombstoneRowHoldsNoRoute() throws {
        let row = SavedRouteRow.tombstone(businessID: biz, id: UUID(), at: t0)
        XCTAssertTrue(row.deleted)
        XCTAssertNil(row.route)
        XCTAssertEqual(row.crew, [])
        let back = try JSONDecoder().decode(SavedRouteRow.self, from: JSONEncoder().encode(row))
        XCTAssertEqual(back, row)
    }

    func testSyncStateKeepsRouteBookkeepingAndOlderFilesStillLoad() throws {
        var s = TeamSyncState(businessID: biz)
        s.routesSynced = ["a": t0]
        s.routeTombstones = ["b": t0]
        let back = try TeamSync.makeDecoder().decode(TeamSyncState.self, from: TeamSync.makeEncoder().encode(s))
        XCTAssertEqual(back, s)
        let old = try TeamSync.makeDecoder().decode(TeamSyncState.self, from: Data(#"{"businessID":"\#(biz.uuidString)"}"#.utf8))
        XCTAssertEqual(old.routesSynced, [:])
        XCTAssertEqual(old.routeTombstones, [:])
        XCTAssertEqual(s.resetForRestore().routesSynced, [:])
        XCTAssertEqual(s.resetForRestore().routeTombstones, [:])
    }

    func testMissingTableIsRecognized() {
        let missing = Data(#"{"code":"PGRST205","message":"Could not find the table 'public.saved_routes' in the schema cache"}"#.utf8)
        XCTAssertTrue(TeamCloud.isMissingTable(status: 404, data: missing))
        XCTAssertTrue(TeamCloud.isMissingTable(status: 404, data: Data(#"{"code":"42P01","message":"relation does not exist"}"#.utf8)))
        XCTAssertTrue(TeamCloud.isMissingTable(status: 404, data: Data()))
        XCTAssertFalse(TeamCloud.isMissingTable(status: 403, data: Data(#"{"code":"42501","message":"denied"}"#.utf8)))
        XCTAssertFalse(TeamCloud.isMissingTable(status: 200, data: Data("[]".utf8)))
    }

    // MARK: rounds

    func testOwnerUploadsAndTheAssignedCrewGetsTheRoute() async throws {
        let server = FakeRouteServer()
        var owner = linked()
        owner.savedRoutes = [route("Crew 1", crew: [dana]), route("Commercial Snow Route")]
        let uploaded = try await RouteSync.syncOnce(&owner, remote: server, now: t0)
        XCTAssertTrue(uploaded)
        XCTAssertEqual(server.rows.count, 2)
        XCTAssertEqual(owner.teamSync?.routesSynced.count, 2)

        // A second round with nothing changed sends nothing.
        let again = try await RouteSync.syncOnce(&owner, remote: server, now: t0)
        XCTAssertTrue(again)
        XCTAssertEqual(server.pushes.count, 1)

        var danaPhone = crewPhone(dana)
        server.crewCaller = dana
        let crewRound = try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0)
        XCTAssertTrue(crewRound)
        XCTAssertEqual(danaPhone.savedRoutes.map(\.name), ["Crew 1"])
        XCTAssertEqual(danaPhone.savedRoutes.first?.siteIDs, [siteA, siteB])

        var samPhone = crewPhone(sam)
        server.crewCaller = sam
        try await RouteSync.syncOnce(&samPhone, remote: server, now: t0)
        XCTAssertEqual(samPhone.savedRoutes, [])
    }

    func testNewerEditWinsEitherWay() async throws {
        let server = FakeRouteServer()
        var phone = linked()
        var r = route("Crew 1")
        phone.savedRoutes = [r]
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        var ipad = linked()
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0)
        XCTAssertEqual(ipad.savedRoutes.map(\.name), ["Crew 1"])

        // The iPad renames it later: the phone takes the rename.
        ipad.savedRoutes[0].name = "Crew One"
        ipad.savedRoutes[0].updatedAt = t0 + 60
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0 + 60)
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 61)
        XCTAssertEqual(phone.savedRoutes.map(\.name), ["Crew One"])

        // An older offline edit on the phone loses to the newer copy in the cloud.
        r = phone.savedRoutes[0]
        ipad.savedRoutes[0].notes = "Gate code 1234"
        ipad.savedRoutes[0].updatedAt = t0 + 300
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0 + 300)
        phone.savedRoutes[0].name = "Stale"
        phone.savedRoutes[0].updatedAt = t0 + 200
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 301)
        XCTAssertEqual(phone.savedRoutes[0].name, "Crew One")
        XCTAssertEqual(phone.savedRoutes[0].notes, "Gate code 1234")
        XCTAssertEqual(server.rows[r.id]?.route?.notes, "Gate code 1234")
    }

    func testDeleteTravelsAsATombstone() async throws {
        let server = FakeRouteServer()
        var phone = linked()
        let r = route("Crew 1", crew: [dana])
        phone.savedRoutes = [r]
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        var ipad = linked()
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0)
        var danaPhone = crewPhone(dana)
        server.crewCaller = dana
        try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0)
        server.crewCaller = nil
        XCTAssertEqual(danaPhone.savedRoutes.count, 1)

        try phone.deleteSavedRoute(id: r.id)
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 120)
        XCTAssertEqual(server.rows[r.id]?.deleted, true, "kept as a tombstone, never removed")
        XCTAssertEqual(phone.teamSync?.routeTombstones, [:], "the tombstone is dropped once pushed")
        XCTAssertNil(phone.teamSync?.routesSynced[RouteSync.key(r.id)])

        try await RouteSync.syncOnce(&ipad, remote: server, now: t0 + 130)
        XCTAssertEqual(ipad.savedRoutes, [])
        server.crewCaller = dana
        try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0 + 130)
        XCTAssertEqual(danaPhone.savedRoutes, [], "the crew's phone drops it too")

        // Nothing comes back on later rounds.
        server.crewCaller = nil
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 200)
        XCTAssertEqual(phone.savedRoutes, [])
        XCTAssertEqual(server.pushes.count, 2)
    }

    func testEditAfterTheDeleteBringsTheRouteBack() async throws {
        let server = FakeRouteServer()
        var phone = linked()
        let r = route("Crew 1")
        phone.savedRoutes = [r]
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        var ipad = linked()
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0)

        phone.savedRoutes = []
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 60)          // deleted at t0+60
        ipad.savedRoutes[0].name = "Crew 1 North"
        ipad.savedRoutes[0].updatedAt = t0 + 90                                    // edited offline after that
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0 + 90)
        XCTAssertEqual(server.rows[r.id]?.deleted, false)
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 100)
        XCTAssertEqual(phone.savedRoutes.map(\.name), ["Crew 1 North"])
    }

    func testOlderEditLosesToTheDelete() async throws {
        let server = FakeRouteServer()
        var phone = linked()
        let r = route("Crew 1")
        phone.savedRoutes = [r]
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        var ipad = linked()
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0)
        ipad.savedRoutes[0].name = "Old edit"
        ipad.savedRoutes[0].updatedAt = t0 + 30
        phone.savedRoutes = []
        try await RouteSync.syncOnce(&phone, remote: server, now: t0 + 60)
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0 + 90)
        XCTAssertEqual(ipad.savedRoutes, [])
        XCTAssertEqual(server.rows[r.id]?.deleted, true)
    }

    func testCrewNeverPushesAndLosesARouteWhenUnassigned() async throws {
        let server = FakeRouteServer()
        var owner = linked()
        let r = route("Crew 1", crew: [dana])
        owner.savedRoutes = [r]
        try await RouteSync.syncOnce(&owner, remote: server, now: t0)
        var danaPhone = crewPhone(dana)
        server.crewCaller = dana
        try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0)
        XCTAssertEqual(danaPhone.savedRoutes.count, 1)

        // A crew phone's own change never goes out (and the cloud copy wins back).
        danaPhone.savedRoutes[0].name = "Mine now"
        danaPhone.savedRoutes[0].updatedAt = t0 + 500
        try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0 + 10)
        XCTAssertEqual(danaPhone.savedRoutes.map(\.name), ["Crew 1"])
        XCTAssertEqual(server.pushes.count, 1)

        // The owner moves the route to Sam: Dana's phone drops it.
        server.crewCaller = nil
        try owner.setSavedRouteCrew(id: r.id, memberIDs: [sam], now: t0 + 60)
        try await RouteSync.syncOnce(&owner, remote: server, now: t0 + 60)
        server.crewCaller = dana
        try await RouteSync.syncOnce(&danaPhone, remote: server, now: t0 + 70)
        XCTAssertEqual(danaPhone.savedRoutes, [])
        XCTAssertEqual(danaPhone.teamSync?.routesSynced, [:])
    }

    func testAManagerWithEditJobsWritesAndAViewerDoesNot() {
        var manager = linked(role: "manager", member: dana, permissions: [.editJobs, .viewAllJobs])
        XCTAssertTrue(RouteSync.canWrite(manager))
        manager.teamSync?.disabled = true
        XCTAssertFalse(RouteSync.canWrite(manager))
        XCTAssertFalse(RouteSync.canWrite(linked(role: "office", member: sam, permissions: [.viewAllJobs, .editClients])))
        XCTAssertTrue(RouteSync.canWrite(linked()))
    }

    func testNoTableSkipsQuietlyAndKeepsRoutes() async throws {
        let server = FakeRouteServer()
        server.hasTable = false
        var owner = linked()
        owner.savedRoutes = [route("Crew 1")]
        let before = owner
        let ran = try await RouteSync.syncOnce(&owner, remote: server, now: t0)
        XCTAssertFalse(ran)
        XCTAssertEqual(owner, before)

        // Once the migration runs, the next round uploads them.
        server.hasTable = true
        let afterMigration = try await RouteSync.syncOnce(&owner, remote: server, now: t0 + 60)
        XCTAssertTrue(afterMigration)
        XCTAssertEqual(server.rows.count, 1)
    }

    func testRoutesOnTwoOwnerDevicesMergeAndARestoredBackupDoesNotDeleteAnything() async throws {
        let server = FakeRouteServer()
        var phone = linked()
        phone.savedRoutes = [route("Crew 1")]
        var ipad = linked()
        ipad.savedRoutes = [route("Commercial Snow Route")]
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        try await RouteSync.syncOnce(&ipad, remote: server, now: t0)
        try await RouteSync.syncOnce(&phone, remote: server, now: t0)
        XCTAssertEqual(Set(phone.savedRoutes.map(\.name)), ["Crew 1", "Commercial Snow Route"])
        XCTAssertEqual(Set(ipad.savedRoutes.map(\.name)), ["Crew 1", "Commercial Snow Route"])

        // A backup from before the iPad's route: restoring it keeps the cloud's route instead of deleting it.
        var restored = linked()
        restored.savedRoutes = [phone.savedRoutes.first { $0.name == "Crew 1" }!]
        restored.teamSync = phone.teamSync?.resetForRestore()
        try await RouteSync.syncOnce(&restored, remote: server, now: t0 + 60)
        XCTAssertEqual(Set(restored.savedRoutes.map(\.name)), ["Crew 1", "Commercial Snow Route"])
        XCTAssertFalse(server.rows.values.contains { $0.deleted })
    }

    func testLocalEditMadeDuringTheRoundIsKept() throws {
        var phone = linked()
        let r = route("Crew 1")
        phone.savedRoutes = [r]
        var newer = r
        newer.name = "From the cloud"
        newer.updatedAt = t0 + 60
        let plan = RouteSync.plan(local: phone.savedRoutes, state: try XCTUnwrap(phone.teamSync),
                                  remote: [SavedRouteRow(businessID: biz, route: newer)], canWrite: true)
        XCTAssertEqual(plan.upserts.count, 1)
        phone.savedRoutes[0].name = "Typed just now"                                   // edited while the round ran
        phone.savedRoutes[0].updatedAt = t0 + 61
        RouteSync.apply(plan, to: &phone)
        XCTAssertEqual(phone.savedRoutes[0].name, "Typed just now")
    }

    func testPulledRouteKeepsThisPhonesLastRun() throws {
        var phone = linked()
        var r = route("Crew 1")
        r.lastRunAt = t0 + 30
        phone.savedRoutes = [r]
        var newer = r
        newer.lastRunAt = nil
        newer.name = "Crew 1 North"
        newer.updatedAt = t0 + 60
        let plan = RouteSync.plan(local: phone.savedRoutes, state: try XCTUnwrap(phone.teamSync),
                                  remote: [SavedRouteRow(businessID: biz, route: newer)], canWrite: true)
        RouteSync.apply(plan, to: &phone)
        XCTAssertEqual(phone.savedRoutes[0].name, "Crew 1 North")
        XCTAssertEqual(phone.savedRoutes[0].lastRunAt, t0 + 30)
    }

    func testRowsOfAnotherBusinessAreIgnored() throws {
        let phone = linked()
        let other = SavedRouteRow(businessID: UUID(), route: route("Theirs"))
        let plan = RouteSync.plan(local: [], state: try XCTUnwrap(phone.teamSync), remote: [other], canWrite: true)
        XCTAssertEqual(plan, RouteSync.Plan())
    }
}
