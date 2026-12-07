import XCTest
@testable import RidgelineCore

// An open Drive mode run lined up with the office after each sync (DriveOfficeSync.swift): the office's new order for
// the stops after the current one, "Taken by" marks, released stops, and the notice the screen shows.

final class DriveOfficeSyncTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private lazy var dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0)
    private lazy var sam = TeamMember(name: "Sam Ortiz", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0)
    private var me: StormClaimant { StormClaimant(memberID: dana.id, name: "Dana Reyes") }

    /// Four properties on one saved route ("North", driven by Dana), the storm started from it and sent.
    private func storm() throws -> AppData {
        var d = AppData()
        d.team = [dana, sam]
        for i in 0..<4 {
            let c = Customer(name: "Client \(i)")
            d.customers.append(c)
            d.sites.append(Site(customerID: c.id, address: "\(i + 1) Main St", latitude: 45 + Double(i) * 0.01, longitude: -93))
        }
        d.savedRoutes = [SavedRoute(name: "North", siteIDs: d.sites.map(\.id), crewMemberIDs: [dana.id], createdAt: t0)]
        try d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 4, routes: d.savedRoutes.map(StormRouteDraft.init),
                                   extraSiteIDs: [], forecast: nil, dispatch: true, dispatcherName: "Owner", now: t0)
        return d
    }

    private func newRun(_ d: AppData) throws -> RouteRun {
        let stormRun = try XCTUnwrap(d.activeStormRun)
        return StormRouteOrder.newRun(for: d.activeStormRoutes[0], run: stormRun, data: d, me: me, now: t0)
    }

    func testTheOfficesNewOrderMovesOnlyTheStopsAfterTheOneTheCrewIsAt() throws {
        var d = try storm()
        let s = d.sites.map(\.id)
        var r = try newRun(d)
        r.complete(s[0], at: t0 + 300)
        r.arrive(s[1], at: t0 + 400)
        // The office wants 3, 2, 1: stop 1 is in hand, so it stays current and only 2 and 3 swap.
        try d.reorderStormRoute(d.activeStormRoutes[0].id, remainingOrder: [s[3], s[2], s[1]], now: t0 + 500)
        let u = try XCTUnwrap(d.driveOfficeUpdate(for: r, me: me, now: t0 + 510))
        XCTAssertEqual(u.run.stops.map(\.id), [s[0], s[1], s[3], s[2]])
        XCTAssertEqual(u.run.current?.id, s[1])
        XCTAssertEqual(u.run.stop(s[0])?.state, .done)
        XCTAssertTrue(u.reordered)
        XCTAssertEqual(u.notice, "Office changed the order.")
        // The next sync changes nothing more.
        let again = try XCTUnwrap(d.driveOfficeUpdate(for: u.run, me: me, now: t0 + 520))
        XCTAssertFalse(again.changed)
        XCTAssertNil(again.notice)
        XCTAssertEqual(again.run, u.run)
    }

    func testTheStopBeingDrivenToStaysCurrentEvenIfTheOfficeMovesItBack() throws {
        var d = try storm()
        let s = d.sites.map(\.id)
        let r = try newRun(d)
        XCTAssertEqual(r.current?.id, s[0])
        try d.reorderStormRoute(d.activeStormRoutes[0].id, remainingOrder: [s[2], s[3], s[0], s[1]], now: t0 + 100)
        let u = try XCTUnwrap(d.driveOfficeUpdate(for: r, me: me, now: t0 + 110))
        XCTAssertEqual(u.run.current?.id, s[0])
        XCTAssertEqual(u.run.stops.map(\.id), [s[0], s[2], s[3], s[1]])
        XCTAssertTrue(u.reordered)
    }

    func testAStopAnotherDriverTookIsMarkedAndTheNoticeSaysWho() throws {
        var d = try storm()
        let s = d.sites.map(\.id)
        let stormRun = try XCTUnwrap(d.activeStormRun)
        let routeID = d.activeStormRoutes[0].id
        let r = try newRun(d)
        d.claimStormStop(runID: stormRun.id, routeID: routeID, siteID: s[0], memberID: sam.id, name: "Sam Ortiz", status: .claimed, now: t0 + 60)
        let u = try XCTUnwrap(d.driveOfficeUpdate(for: r, me: me, now: t0 + 70))
        XCTAssertEqual(u.run.stop(s[0])?.skipReason, "Taken by Sam Ortiz")
        XCTAssertEqual(u.run.current?.id, s[1])
        XCTAssertEqual(u.taken.map(\.stopID), [s[0]])
        XCTAssertFalse(u.reordered)
        XCTAssertEqual(u.notice, "Client 0: taken by Sam Ortiz.")
        // Released by the office: back on the route.
        d.releaseStormStop(runID: stormRun.id, siteID: s[0], now: t0 + 100)
        let back = try XCTUnwrap(d.driveOfficeUpdate(for: u.run, me: me, now: t0 + 110))
        XCTAssertEqual(back.run.stop(s[0])?.state, .pending)
        XCTAssertEqual(back.reopened, 1)
        XCTAssertEqual(back.notice, "1 stop back on your route.")
    }

    func testAnotherRouteOrAnEndedRunIsLeftAlone() throws {
        let d = try storm()
        var other = try newRun(d)
        other.savedRouteID = UUID()
        XCTAssertNil(d.driveOfficeUpdate(for: other, me: me, now: t0 + 10))
        let stormRun = try XCTUnwrap(d.activeStormRun)
        var ended = try newRun(d)
        ended.end(at: t0 + 20, skipRemaining: false)
        let u = DriveOfficeSync.merge(plan: d.activeStormRoutes[0], stormRun: stormRun, data: d, me: me, into: ended, now: t0 + 30)
        XCTAssertFalse(u.changed)
        XCTAssertEqual(u.run, ended)
        // Not a storm route at all (a plain saved route run).
        var plain = RouteRun(date: t0, stops: ended.stops, now: t0)
        plain.savedRouteID = nil
        XCTAssertNil(d.driveOfficeUpdate(for: plain, me: me, now: t0 + 40))
    }
}
