import XCTest
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 3: storms made from saved routes, dispatch, stop claims, the office reordering a route that
// is being driven, the live board, the forecast at dispatch and the crew map rows.

final class StormDispatchTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let biz = UUID()
    private lazy var dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0)
    private lazy var sam = TeamMember(name: "Sam Ortiz", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0)
    private lazy var lee = TeamMember(name: "Lee Park", role: .crewLead, status: .active, createdAt: t0, joinedAt: t0)

    /// Six properties on the map, two saved routes ("North": 0, 1, 2 driven by Dana; "South": 3, 4 and also 2, driven by
    /// Sam and Lee) and one property on no route.
    private func business() -> AppData {
        var d = AppData()
        d.team = [dana, sam, lee]
        for i in 0..<6 {
            let c = Customer(name: "Client \(i)")
            d.customers.append(c)
            d.sites.append(Site(customerID: c.id, address: "\(i + 1) Main St", latitude: 45 + Double(i) * 0.01, longitude: -93))
        }
        let s = d.sites.map(\.id)
        d.savedRoutes = [SavedRoute(name: "North", siteIDs: [s[0], s[1], s[2]], crewMemberIDs: [dana.id], createdAt: t0),
                         SavedRoute(name: "South", siteIDs: [s[4], s[3], s[2]], crewMemberIDs: [sam.id, lee.id], createdAt: t0)]
        return d
    }

    private func started(dispatch: Bool = false, extras: [Int] = []) throws -> AppData {
        var d = business()
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 4, routes: d.savedRoutes.map(StormRouteDraft.init),
                                   extraSiteIDs: extras.map { d.sites[$0].id }, forecast: nil, dispatch: dispatch,
                                   dispatcherName: "Owner", now: t0)
        return d
    }

    private func asEmployee(_ d: AppData, _ m: TeamMember) -> AppData {
        var copy = d
        copy.session = AppSession(role: .employee, memberID: m.id, startedAt: t0)
        return copy
    }

    private func visit(_ site: UUID, at: Date, status: VisitStatus = .completed, crew: String = "Dana Reyes") -> VisitRecord {
        VisitRecord(siteID: site, crewMemberName: crew, stormID: "Jan 3", arrival: at.addingTimeInterval(-600), departure: at, status: status)
    }

    // MARK: making a storm from routes

    func testStormFromRoutesKeepsEachRoutesOrderAndCrewAndDoesNotRepeatAProperty() throws {
        let d = try started(extras: [5, 0])
        let run = try XCTUnwrap(d.activeStormRun)
        let routes = try XCTUnwrap(run.routes)
        let s = d.sites.map(\.id)
        XCTAssertEqual(routes.map(\.name), ["North", "South", "Extra stops"])
        XCTAssertEqual(routes[0].siteIDs, [s[0], s[1], s[2]])
        XCTAssertEqual(routes[0].crewMemberIDs, [dana.id])
        XCTAssertEqual(routes[1].siteIDs, [s[4], s[3]])            // 2 is already on North
        XCTAssertEqual(routes[1].crewMemberIDs, [sam.id, lee.id])
        XCTAssertEqual(routes[2].siteIDs, [s[5]])                  // 0 is already on a route
        XCTAssertEqual(routes[1].savedRouteID, d.savedRoutes[1].id)
        XCTAssertEqual(run.siteIDs, [s[0], s[1], s[2], s[4], s[3], s[5]])
        XCTAssertEqual(run.jobIDs.count, 6)
        // Not dispatched: nobody is assigned yet, so no crew phone gets the route.
        XCTAssertTrue(routes.allSatisfy { !$0.isDispatched })
        XCTAssertTrue(d.jobs.filter { run.jobIDs.contains($0.id) }.allSatisfy { $0.assigneeIDs.isEmpty })
        XCTAssertEqual(d.storms.map(\.name), ["Jan 3"])
    }

    func testStartAndDispatchSendsEveryRouteThatHasACrewAndAssignsItsJobs() throws {
        let d = try started(dispatch: true, extras: [5])
        let routes = try XCTUnwrap(d.activeStormRun?.routes)
        XCTAssertEqual(routes.map(\.isDispatched), [true, true, false])   // Extra stops has no crew
        XCTAssertEqual(routes[0].dispatchedBy, "Owner")
        let north = d.jobs.filter { $0.siteID.map(routes[0].siteIDs.contains) ?? false }
        XCTAssertEqual(north.count, 3)
        XCTAssertTrue(north.allSatisfy { $0.assigneeIDs == [dana.id] })
        let south = d.jobs.filter { $0.siteID.map(routes[1].siteIDs.contains) ?? false }
        XCTAssertTrue(south.allSatisfy { $0.assigneeIDs == [sam.id, lee.id] })
        XCTAssertEqual(asEmployee(d, dana).stormRoutesDispatchedToMe.map(\.name), ["North"])
        XCTAssertEqual(asEmployee(d, lee).stormRoutesDispatchedToMe.map(\.name), ["South"])
    }

    func testAStormFromRoutesNeedsStopsAndNoStormInProgress() throws {
        var d = business()
        XCTAssertThrowsError(try d.startStormFromRoutes(baseName: "x", expectedInches: 2, routes: [], forecast: nil, dispatch: true,
                                                        dispatcherName: "Owner", now: t0)) { XCTAssertEqual($0 as? StormModeError, .noSitesChosen) }
        var e = try started()
        XCTAssertThrowsError(try e.startStormFromRoutes(baseName: "y", expectedInches: 2, routes: e.savedRoutes.map(StormRouteDraft.init),
                                                        forecast: nil, dispatch: false, dispatcherName: "Owner", now: t0)) {
            XCTAssertEqual($0 as? StormModeError, .stormAlreadyActive)
        }
    }

    func testRemovedCrewAndDeletedPropertiesDropOut() throws {
        var d = business()
        var draft = StormRouteDraft(d.savedRoutes[0])
        draft.siteIDs.append(UUID())
        draft.crewMemberIDs = [UUID(), dana.id, dana.id]
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 3, routes: [draft], forecast: nil, dispatch: true,
                                   dispatcherName: "Owner", now: t0)
        let route = try XCTUnwrap(d.activeStormRoutes.first)
        XCTAssertEqual(route.siteIDs.count, 3)
        XCTAssertEqual(route.crewMemberIDs, [dana.id])
    }

    // MARK: dispatch

    func testDispatchingOneRouteAssignsItsJobsAndNeedsACrew() throws {
        var d = try started(extras: [5])
        let routes = d.activeStormRoutes
        try d.dispatchStormRoute(routes[0].id, by: "Owner", now: t0 + 60)
        XCTAssertEqual(d.activeStormRoute(routes[0].id)?.dispatchedAt, t0 + 60)
        XCTAssertThrowsError(try d.dispatchStormRoute(routes[2].id, by: "Owner", now: t0)) { XCTAssertEqual($0 as? StormDispatchError, .noCrew) }
        try d.dispatchStormRoute(routes[2].id, crew: [sam.id], by: "Owner", now: t0 + 120)
        let extraJob = try XCTUnwrap(d.jobs.first { $0.siteID == d.sites[5].id })
        XCTAssertEqual(extraJob.assigneeIDs, [sam.id])
        XCTAssertThrowsError(try d.dispatchStormRoute(UUID(), by: "Owner", now: t0)) { XCTAssertEqual($0 as? StormDispatchError, .routeNotFound) }
        XCTAssertEqual(d.dispatchAllStormRoutes(by: "Owner", now: t0 + 180), 1)   // only South was left
        XCTAssertEqual(d.dispatchAllStormRoutes(by: "Owner", now: t0 + 240), 0)
    }

    func testChangingTheCrewOfASentRouteSendsItToTheNewCrew() throws {
        var d = try started(dispatch: true)
        let north = d.activeStormRoutes[0]
        try d.setStormRouteCrew(north.id, crew: [lee.id], by: "Owner", now: t0 + 300)
        XCTAssertEqual(d.activeStormRoute(north.id)?.crewMemberIDs, [lee.id])
        XCTAssertEqual(d.activeStormRoute(north.id)?.dispatchedAt, t0 + 300)
        XCTAssertTrue(d.jobs.filter { $0.siteID.map(north.siteIDs.contains) ?? false }.allSatisfy { $0.assigneeIDs == [lee.id] })
        // Taking everyone off takes it back.
        try d.setStormRouteCrew(north.id, crew: [], by: "Owner", now: t0 + 400)
        XCTAssertFalse(d.activeStormRoute(north.id)?.isDispatched ?? true)
        XCTAssertTrue(d.jobs.filter { $0.siteID.map(north.siteIDs.contains) ?? false }.allSatisfy { $0.assigneeIDs.isEmpty })
    }

    func testANewDispatchIsAnnouncedOnceToItsCrewOnly() throws {
        let before = try started()
        var after = before
        let north = after.activeStormRoutes[0]
        try after.dispatchStormRoute(north.id, by: "Owner", now: t0 + 60)
        XCTAssertEqual(StormDispatch.newDispatches(before: before, after: after, memberID: dana.id).map(\.id), [north.id])
        XCTAssertTrue(StormDispatch.newDispatches(before: before, after: after, memberID: sam.id).isEmpty)
        XCTAssertTrue(StormDispatch.newDispatches(before: after, after: after, memberID: dana.id).isEmpty)
        XCTAssertTrue(StormDispatch.newDispatches(before: before, after: after, memberID: nil).isEmpty)
        // Sent again (new crew or the office pressed Send again): announced again.
        var again = after
        try again.dispatchStormRoute(north.id, by: "Owner", now: t0 + 600)
        XCTAssertEqual(StormDispatch.newDispatches(before: after, after: again, memberID: dana.id).count, 1)
        let text = StormDispatch.readyText(north, stormName: "Jan 3")
        XCTAssertEqual(text.title, "Storm Jan 3: North is ready")
        XCTAssertTrue(text.body.hasPrefix("3 stops."))
    }

    // MARK: stop claims

    func testClaimIDIsTheSameOnEveryPhoneForOneStop() {
        let run = UUID(), site = UUID()
        XCTAssertEqual(StormStopClaim.claimID(stormRunID: run, siteID: site), StormStopClaim.claimID(stormRunID: run, siteID: site))
        XCTAssertNotEqual(StormStopClaim.claimID(stormRunID: run, siteID: site), StormStopClaim.claimID(stormRunID: run, siteID: UUID()))
        XCTAssertNotEqual(StormStopClaim.claimID(stormRunID: UUID(), siteID: site), StormStopClaim.claimID(stormRunID: run, siteID: site))
    }

    func testASecondDriverSeesTakenByAndCannotClaimTheSameStop() throws {
        var d = try started(dispatch: true)
        let run = try XCTUnwrap(d.activeStormRun)
        let site = d.sites[3].id
        let south = d.activeStormRoutes[1].id
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: south, siteID: site, memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0), .claimed)
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: south, siteID: site, memberID: lee.id, name: "Lee Park", status: .claimed, now: t0 + 5),
                       .takenBy("Sam Ortiz"))
        XCTAssertEqual(d.stormStopClaim(runID: run.id, siteID: site)?.memberID, sam.id)
        // Sam finishes; a late "checked in" from Sam does not undo it.
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: south, siteID: site, memberID: sam.id, name: "Sam Ortiz", status: .done, now: t0 + 600), .updated)
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: south, siteID: site, memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0 + 700), .unchanged)
        XCTAssertEqual(d.stormStopClaim(runID: run.id, siteID: site)?.status, .done)
        // A skipped stop is free for the other driver.
        let other = d.sites[4].id
        d.claimStormStop(runID: run.id, routeID: south, siteID: other, memberID: sam.id, name: "Sam Ortiz", status: .skipped, now: t0)
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: south, siteID: other, memberID: lee.id, name: "Lee Park", status: .claimed, now: t0 + 9), .claimed)
        XCTAssertEqual(d.stormStopClaim(runID: run.id, siteID: other)?.memberID, lee.id)
    }

    func testTheOfficeCanReleaseACheckedInStop() throws {
        var d = try started(dispatch: true)
        let run = try XCTUnwrap(d.activeStormRun)
        let site = d.sites[3].id
        d.claimStormStop(runID: run.id, routeID: nil, siteID: site, memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0)
        XCTAssertTrue(d.releaseStormStop(runID: run.id, siteID: site, now: t0 + 60))
        XCTAssertFalse(d.releaseStormStop(runID: run.id, siteID: site, now: t0 + 61))
        XCTAssertEqual(d.claimStormStop(runID: run.id, routeID: nil, siteID: site, memberID: lee.id, name: "Lee Park", status: .claimed, now: t0 + 90), .claimed)
    }

    func testClaimConflictRuleMatchesTheServer() {
        let run = UUID(), site = UUID()
        func claim(_ m: TeamMember, _ status: StormStopClaim.Status, _ at: Double, updated: Double? = nil) -> StormStopClaim {
            StormStopClaim(stormRunID: run, routeID: nil, siteID: site, memberID: m.id, name: m.name, status: status,
                           claimedAt: t0 + at, updatedAt: t0 + (updated ?? at))
        }
        let samEarly = claim(sam, .claimed, 10), leeLate = claim(lee, .claimed, 20)
        XCTAssertEqual(StormStopClaims.winner(samEarly, leeLate), samEarly)
        XCTAssertEqual(StormStopClaims.winner(leeLate, samEarly), samEarly)
        // Done beats checked in, even a later check-in.
        let leeDone = claim(lee, .done, 20, updated: 900)
        XCTAssertEqual(StormStopClaims.winner(samEarly, leeDone), leeDone)
        // Holding beats skipped.
        let samSkipped = claim(sam, .skipped, 5)
        XCTAssertEqual(StormStopClaims.winner(samSkipped, leeLate), leeLate)
        // The same driver: the newer update.
        let samDone = claim(sam, .done, 10, updated: 800)
        XCTAssertEqual(StormStopClaims.winner(samEarly, samDone), samDone)
        XCTAssertEqual(StormStopClaims.winner(samDone, samEarly), samDone)
        // A tie on the same second: the lower driver key, whichever way round.
        let a = claim(sam, .claimed, 30), b = claim(lee, .claimed, 30.4)
        XCTAssertEqual(StormStopClaims.winner(a, b), StormStopClaims.winner(b, a))
    }

    func testCrewMayOnlyWriteTheirOwnClaimsAndEveryoneReadsThem() {
        let crew = SyncWriter(isOwner: false, memberID: dana.id, permissions: [.logVisits, .useTimeClock], disabled: false)
        XCTAssertTrue(crew.mayWrite(.stopClaim, assignees: [dana.id], existing: false))
        XCTAssertFalse(crew.mayWrite(.stopClaim, assignees: [sam.id], existing: true))
        XCTAssertFalse(crew.mayWrite(.stopClaim, assignees: [], existing: true))
        XCTAssertFalse(crew.mayWrite(.stormRun))
        XCTAssertTrue(crew.mayRead(.stopClaim))
        let dispatcher = SyncWriter(isOwner: false, memberID: lee.id, permissions: TeamRole.dispatcher.defaultPermissions, disabled: false)
        XCTAssertTrue(dispatcher.mayWrite(.stopClaim, assignees: [sam.id]))
        XCTAssertEqual(SyncKind.stopClaim.requiredServerLevel, 6)
        XCTAssertEqual(SyncKind.stormRun.requiredServerLevel, 4)
    }

    func testClaimsWaitForServerLevelSixAndCarryTheDriverAsAssignee() throws {
        var d = try started(dispatch: true)
        var state = TeamSyncState(businessID: biz)
        state.serverLevel = 5
        d.teamSync = state
        let run = try XCTUnwrap(d.activeStormRun)
        d.claimStormStop(runID: run.id, routeID: nil, siteID: d.sites[0].id, memberID: dana.id, name: "Dana Reyes", status: .claimed, now: t0)
        XCTAssertFalse(TeamSync.outgoing(d).rows.contains { $0.kind == "stopClaim" })
        d.teamSync?.serverLevel = 6
        let row = try XCTUnwrap(TeamSync.outgoing(d).rows.first { $0.kind == "stopClaim" })
        XCTAssertEqual(row.assignees, [dana.id])
        XCTAssertEqual(row.siteID, d.sites[0].id)
    }

    /// Two phones claimed one stop offline. Each keeps or gives up its own claim by the same rule, so both end up with
    /// the earlier claim, whichever order the rows arrive in.
    func testTwoOfflineClaimsSettleOnTheEarlierOneOnBothPhones() throws {
        var base = try started(dispatch: true)
        var state = TeamSyncState(businessID: biz, role: "crewMember", memberID: sam.id)
        state.permissions = [Permission.logVisits.rawValue]
        state.serverLevel = 6
        base.teamSync = state
        let run = try XCTUnwrap(base.activeStormRun)
        let site = base.sites[3].id
        var samPhone = base
        samPhone.claimStormStop(runID: run.id, routeID: nil, siteID: site, memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0 + 10)
        var leePhone = base
        leePhone.teamSync?.memberID = lee.id
        leePhone.claimStormStop(runID: run.id, routeID: nil, siteID: site, memberID: lee.id, name: "Lee Park", status: .claimed, now: t0 + 20)
        func row(of d: AppData, seq: Int64) throws -> SyncRow {
            var r = try XCTUnwrap(TeamSync.outgoing(d).rows.first { $0.kind == "stopClaim" })
            r.seq = seq
            return r
        }
        let samRow = try row(of: samPhone, seq: 100), leeRow = try row(of: leePhone, seq: 101)
        // Lee's phone gets Sam's earlier claim before pushing its own: Sam's wins, Lee's local claim gives way.
        TeamSync.apply([samRow], to: &leePhone)
        XCTAssertEqual(leePhone.stormStopClaim(runID: run.id, siteID: site)?.memberID, sam.id)
        // Sam's phone gets Lee's later claim: Sam keeps his own (and will push it).
        let result = TeamSync.apply([leeRow], to: &samPhone)
        XCTAssertEqual(result.keptLocal, 1)
        XCTAssertEqual(samPhone.stormStopClaim(runID: run.id, siteID: site)?.memberID, sam.id)
    }

    func testDriveModeCheckInsBecomeClaimsAndReportStopsSomeoneElseHas() throws {
        var d = try started(dispatch: true)
        let stormRun = try XCTUnwrap(d.activeStormRun)
        let south = d.activeStormRoutes[1]
        d.claimStormStop(runID: stormRun.id, routeID: south.id, siteID: d.sites[3].id, memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0)
        var r = StormRouteOrder.newRun(for: south, run: stormRun, data: d, me: StormClaimant(memberID: lee.id, name: "Lee Park"), now: t0 + 30)
        XCTAssertEqual(r.stop(d.sites[3].id)?.state, .skipped)
        XCTAssertEqual(r.stop(d.sites[3].id)?.skipReason, "Taken by Sam Ortiz")
        r.arrive(d.sites[4].id, at: t0 + 60)
        let taken = d.syncStormClaims(from: r, runID: stormRun.id, routeID: south.id, memberID: lee.id, name: "Lee Park", now: t0 + 61)
        XCTAssertTrue(taken.isEmpty)                                      // the "Taken by" mark is not claimed
        XCTAssertEqual(d.stormStopClaim(runID: stormRun.id, siteID: d.sites[4].id)?.status, .claimed)
        XCTAssertEqual(d.stormStopClaim(runID: stormRun.id, siteID: d.sites[4].id)?.memberID, lee.id)
        r.complete(d.sites[4].id, at: t0 + 600)
        _ = d.syncStormClaims(from: r, runID: stormRun.id, routeID: south.id, memberID: lee.id, name: "Lee Park", now: t0 + 601)
        XCTAssertEqual(d.stormStopClaim(runID: stormRun.id, siteID: d.sites[4].id)?.status, .done)
        // Lee's phone had not heard about a claim and checked in at a stop Sam holds: it is reported.
        var before = d
        before.stormStopClaims = []
        var stale = StormRouteOrder.newRun(for: south, run: stormRun, data: before, me: StormClaimant(memberID: lee.id, name: "Lee Park"), now: t0)
        stale.arrive(d.sites[3].id, at: t0 + 700)
        let conflicts = d.syncStormClaims(from: stale, runID: stormRun.id, routeID: south.id, memberID: lee.id, name: "Lee Park", now: t0 + 701)
        XCTAssertEqual(conflicts.map(\.siteID), [d.sites[3].id])
        XCTAssertEqual(conflicts.first?.takenBy, "Sam Ortiz")
    }

    // MARK: reorder while driving

    func testOfficeReorderKeepsFinishedStopsInFrontAndRaisesTheRevision() throws {
        var d = try started(dispatch: true)
        let north = d.activeStormRoutes[0]
        let s = d.sites.map(\.id)
        d.visitLog.append(visit(s[0], at: t0 + 600))
        try d.reorderStormRoute(north.id, remainingOrder: [s[2], s[1]], now: t0 + 700)
        let after = try XCTUnwrap(d.activeStormRoute(north.id))
        XCTAssertEqual(after.siteIDs, [s[0], s[2], s[1]])
        XCTAssertEqual(after.orderRevision, 1)
        XCTAssertEqual(after.orderChangedAt, t0 + 700)
        // The same order again changes nothing; a finished stop cannot be moved back into the remaining list.
        try d.reorderStormRoute(north.id, remainingOrder: [s[2], s[1]], now: t0 + 800)
        try d.reorderStormRoute(north.id, remainingOrder: [s[0], s[2]], now: t0 + 900)
        XCTAssertEqual(d.activeStormRoute(north.id)?.orderRevision, 1)
        // Stops left out keep their order after the ones given.
        try d.reorderStormRoute(north.id, remainingOrder: [s[1]], now: t0 + 1000)
        XCTAssertEqual(d.activeStormRoute(north.id)?.siteIDs, [s[0], s[1], s[2]])
        XCTAssertEqual(d.activeStormRoute(north.id)?.orderRevision, 2)
    }

    func testTheCrewRunPicksUpANewOrderOnceAndKeepsTheDriversOwnMovesAfter() throws {
        var d = try started(dispatch: true)
        let stormRun = try XCTUnwrap(d.activeStormRun)
        let north = d.activeStormRoutes[0]
        let s = d.sites.map(\.id)
        let me = StormClaimant(memberID: dana.id, name: "Dana Reyes")
        var r = StormRouteOrder.newRun(for: north, run: stormRun, data: d, me: me, now: t0)
        XCTAssertEqual(r.stops.map(\.id), [s[0], s[1], s[2]])
        XCTAssertEqual(r.savedRouteID, north.id)
        XCTAssertEqual(r.savedRouteName, "Storm Jan 3 · North")
        XCTAssertEqual(r.stormOrderRevision, 0)
        XCTAssertEqual(r.stops.first?.jobID, d.jobs.first { $0.siteID == s[0] }?.id)
        r.complete(s[0], at: t0 + 300)
        // The office puts 2 before 1.
        try d.reorderStormRoute(north.id, remainingOrder: [s[2], s[1]], now: t0 + 400)
        let plan = try XCTUnwrap(d.activeStormRoute(north.id))
        r = StormRouteOrder.apply(plan: plan, run: stormRun, data: d, me: me, to: r, now: t0 + 410)
        XCTAssertEqual(r.stops.map(\.id), [s[0], s[2], s[1]])
        XCTAssertEqual(r.current?.id, s[2])
        XCTAssertEqual(r.stormOrderRevision, 1)
        // The driver moves 1 back to the front of what is left; the next sync does not undo it.
        r.move(s[1], to: 1, at: t0 + 500)
        let again = StormRouteOrder.apply(plan: plan, run: stormRun, data: d, me: me, to: r, now: t0 + 510)
        XCTAssertEqual(again.stops.map(\.id), [s[0], s[1], s[2]])
        XCTAssertEqual(again, StormRouteOrder.apply(plan: plan, run: stormRun, data: d, me: me, to: again, now: t0 + 520))
    }

    func testTheCrewRunMarksStopsOthersTookAndBringsBackOnesTheOfficeReleased() throws {
        var d = try started(dispatch: true)
        let stormRun = try XCTUnwrap(d.activeStormRun)
        let south = d.activeStormRoutes[1]
        let s = d.sites.map(\.id)
        let me = StormClaimant(memberID: lee.id, name: "Lee Park")
        var r = StormRouteOrder.newRun(for: south, run: stormRun, data: d, me: me, now: t0)
        d.claimStormStop(runID: stormRun.id, routeID: south.id, siteID: s[4], memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0 + 60)
        r = StormRouteOrder.apply(plan: south, run: stormRun, data: d, me: me, to: r, now: t0 + 70)
        XCTAssertEqual(r.stop(s[4])?.skipReason, "Taken by Sam Ortiz")
        XCTAssertEqual(r.current?.id, s[3])
        d.releaseStormStop(runID: stormRun.id, siteID: s[4], now: t0 + 100)
        r = StormRouteOrder.apply(plan: south, run: stormRun, data: d, me: me, to: r, now: t0 + 110)
        XCTAssertEqual(r.stop(s[4])?.state, .pending)
        // Done by someone else (a visit from another phone): marked, not driven.
        d.visitLog.append(visit(s[3], at: t0 + 200, crew: "Sam Ortiz"))
        r = StormRouteOrder.apply(plan: south, run: stormRun, data: d, me: me, to: r, now: t0 + 210)
        XCTAssertEqual(r.stop(s[3])?.state, .skipped)
        XCTAssertTrue(StormRouteOrder.isOtherDriverMark(r.stop(s[3])?.skipReason))
        // An ended run is left alone.
        var ended = r
        ended.end(at: t0 + 300, skipRemaining: false)
        XCTAssertEqual(StormRouteOrder.apply(plan: south, run: stormRun, data: d, me: me, to: ended, now: t0 + 310), ended)
    }

    func testOldRouteRunsWithoutTheRevisionStillLoad() throws {
        var r = RouteRun(date: t0, stops: [], now: t0)
        r.savedRouteName = "Crew 1"
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String: Any])
        XCTAssertNil(json["stormOrderRevision"])
        json["stormOrderRevision"] = nil
        let back = try JSONDecoder().decode(RouteRun.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.stormOrderRevision)
        XCTAssertEqual(back.savedRouteName, "Crew 1")
    }

    // MARK: the live board

    func testBoardCountsDoneSkippedAndRemainingPerRoute() throws {
        var d = try started(dispatch: true, extras: [5])
        let stormRun = try XCTUnwrap(d.activeStormRun)
        let s = d.sites.map(\.id)
        d.visitLog.append(visit(s[0], at: t0 + 900))
        d.visitLog.append(visit(s[1], at: t0 + 1800))
        d.visitLog.append(visit(s[4], at: t0 + 1200, status: .skipped(reason: "Car in the drive"), crew: "Sam Ortiz"))
        d.claimStormStop(runID: stormRun.id, routeID: nil, siteID: s[3], memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0 + 1500)
        let rows = StormBoard.rows(run: stormRun, data: d, now: t0 + 2000)
        XCTAssertEqual(rows.map(\.route.name), ["North", "South", "Extra stops"])
        let north = rows[0], south = rows[1], extra = rows[2]
        XCTAssertEqual([north.done, north.skipped, north.remaining, north.total], [2, 0, 1, 3])
        XCTAssertEqual(north.progressText, "2 of 3 done")
        XCTAssertEqual(north.current?.siteID, s[2])                         // the next one to do
        XCTAssertEqual(north.lastUpdate, t0 + 1800)
        XCTAssertEqual(north.crewNames, ["Dana Reyes"])
        XCTAssertEqual(north.secondsPerStop, 900)                            // 15 min between the two finished stops
        XCTAssertEqual(north.finishETA, t0 + 2000 + 900)
        XCTAssertEqual([south.done, south.skipped, south.remaining], [0, 1, 1])
        if case .working(let by, _)? = south.current?.state { XCTAssertEqual(by, "Sam Ortiz") } else { XCTFail("Sam is at a stop") }
        XCTAssertEqual(south.lastUpdate, t0 + 1500)
        XCTAssertNil(extra.finishETA)                                       // not sent, nothing started
        let totals = StormBoard.totals(rows)
        XCTAssertEqual([totals.total, totals.done, totals.skipped, totals.remaining], [6, 2, 1, 3])
        // A finished route has no ETA.
        d.visitLog.append(visit(s[2], at: t0 + 2400))
        let finished = StormBoard.rows(run: stormRun, data: d, now: t0 + 2500)[0]
        XCTAssertTrue(finished.isFinished)
        XCTAssertNil(finished.finishETA)
        XCTAssertNil(finished.current)
    }

    func testBoardPaceIsKeptSensible() {
        XCTAssertEqual(StormBoard.pace(doneTimes: [], startedAt: nil), StormBoard.defaultSecondsPerStop)
        XCTAssertEqual(StormBoard.pace(doneTimes: [t0 + 1200], startedAt: t0), 1200)
        XCTAssertEqual(StormBoard.pace(doneTimes: [t0, t0 + 10], startedAt: nil), 180)             // at least 3 minutes
        XCTAssertEqual(StormBoard.pace(doneTimes: [t0, t0 + 20_000], startedAt: nil), 90 * 60)     // at most 90
        XCTAssertEqual(StormBoard.updatedText(nil, now: t0), "No update yet")
        XCTAssertEqual(StormBoard.updatedText(t0 - 30, now: t0), "Updated just now")
        XCTAssertEqual(StormBoard.updatedText(t0 - 300, now: t0), "Updated 5 min ago")
    }

    func testAStormFromTickedSitesShowsAsOneRoute() throws {
        var d = business()
        try d.startStorm(baseName: "Jan 3", expectedInches: 4, siteIDs: d.sites.map(\.id), now: t0)
        let run = try XCTUnwrap(d.activeStormRun)
        XCTAssertNil(run.routes)
        let rows = StormBoard.rows(run: run, data: d, now: t0)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].total, 6)
        // Its JSON has no routes or forecast keys, so rows synced before this version keep their fingerprint.
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: TeamSync.makeEncoder().encode(run)) as? [String: Any])
        XCTAssertNil(json["routes"])
        XCTAssertNil(json["dispatchForecast"])
    }

    func testStormRunWithRoutesRoundTripsThroughSync() throws {
        let d = try started(dispatch: true)
        let run = try XCTUnwrap(d.activeStormRun)
        let back = try TeamSync.makeDecoder().decode(StormRun.self, from: TeamSync.makeEncoder().encode(run))
        XCTAssertEqual(back, run)
    }

    // MARK: forecast at dispatch

    func testForecastAtDispatchComesFromTheNWSReportWithItsRetrievalTime() throws {
        let now = Date()
        var report = WeatherReport.sampleWinterStorm(now: now)
        report.fetchedAt = now.addingTimeInterval(-600)
        let f = try XCTUnwrap(StormDispatchForecast.make(report: report, now: now))
        XCTAssertEqual(f.source, "National Weather Service (api.weather.gov)")
        XCTAssertEqual(f.retrievedAt, report.fetchedAt)
        XCTAssertEqual(f.savedAt, now)
        XCTAssertGreaterThan(f.snowNext24Inches, 0)
        XCTAssertGreaterThanOrEqual(f.snowNext48Inches, f.snowNext24Inches)
        XCTAssertLessThanOrEqual(f.periods.count, 3)
        XCTAssertTrue(f.summary.contains("in the next 24 hours"))
        // Too old to be the forecast in effect, or none at all: nothing is saved.
        report.fetchedAt = now.addingTimeInterval(-7 * 3600)
        XCTAssertNil(StormDispatchForecast.make(report: report, now: now))
        XCTAssertNil(StormDispatchForecast.make(report: nil, now: now))
    }

    func testTheForecastIsSavedOnTheStorm() throws {
        var d = business()
        let f = StormDispatchForecast(place: "Minneapolis, MN", retrievedAt: t0 - 900, savedAt: t0, snowNext24Inches: 5.5, snowNext48Inches: 7,
                                      lowF: 18, highF: 27, alerts: ["Winter Storm Warning: 5 to 8 inches"])
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 5.5, routes: d.savedRoutes.map(StormRouteDraft.init), forecast: f,
                                   dispatch: false, dispatcherName: "Owner", now: t0)
        XCTAssertEqual(d.activeStormRun?.dispatchForecast, f)
        XCTAssertEqual(f.summary, "5.5 in in the next 24 hours, 7 in in 48 · 18 to 27°F")
    }

    // MARK: crew map

    func testCrewLocationRowsRoundTripAndStaleOnesDropOff() throws {
        let row = CrewLocationRow(businessID: biz, userID: "u1", memberID: dana.id, name: "Dana Reyes", latitude: 45.1, longitude: -93.2,
                                  accuracyMeters: 8, clockedIn: true, routeName: "Storm Jan 3 · North",
                                  trail: [RouteBreadcrumb(at: t0, latitude: 45, longitude: -93)], fixAt: t0)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        XCTAssertEqual(json["business_id"] as? String, biz.uuidString.lowercased())
        XCTAssertEqual(json["member_id"] as? String, dana.id.uuidString.lowercased())
        XCTAssertNil(json["updated_at"])                                   // the server's
        var wire = json
        wire["updated_at"] = "2027-01-15T10:00:30.123456+00:00"
        let back = try JSONDecoder().decode(CrewLocationRow.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertEqual(back.name, "Dana Reyes")
        XCTAssertEqual(back.trail.count, 1)
        XCTAssertEqual(back.fixAt, t0)
        let now = try XCTUnwrap(back.updatedAt)
        var old = back
        old.userID = "u2"
        old.updatedAt = now.addingTimeInterval(-16 * 60)
        XCTAssertEqual(CrewLocations.visible([old, back], now: now).map(\.userID), ["u1"])
    }

    func testOnlyClockedInOrDrivingEmployeesShareOnceTheServerHasTheTable() {
        XCTAssertTrue(CrewLocations.shouldShare(serverLevel: 6, isEmployee: true, clockedIn: true, routeRunning: false))
        XCTAssertTrue(CrewLocations.shouldShare(serverLevel: 6, isEmployee: true, clockedIn: false, routeRunning: true))
        XCTAssertFalse(CrewLocations.shouldShare(serverLevel: 6, isEmployee: true, clockedIn: false, routeRunning: false))
        XCTAssertFalse(CrewLocations.shouldShare(serverLevel: 5, isEmployee: true, clockedIn: true, routeRunning: true))
        XCTAssertFalse(CrewLocations.shouldShare(serverLevel: 6, isEmployee: false, clockedIn: true, routeRunning: true))
        var trail: [RouteBreadcrumb] = []
        for i in 0..<1000 { trail = CrewLocations.extend(trail, with: RouteBreadcrumb(at: t0 + Double(i) * 45, latitude: 45 + Double(i) * 0.001, longitude: -93)) }
        XCTAssertLessThanOrEqual(trail.count, CrewLocations.maxTrailPoints)
        XCTAssertEqual(trail.last?.at, t0 + 999 * 45)
    }

    func testOldDataFilesLoadWithNoClaims() throws {
        let d = AppData()
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: FileStore.encoder.encode(d)) as? [String: Any])
        json["stormStopClaims"] = nil
        let back = try FileStore.decoder.decode(AppData.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(back.stormStopClaims.isEmpty)
    }
}
