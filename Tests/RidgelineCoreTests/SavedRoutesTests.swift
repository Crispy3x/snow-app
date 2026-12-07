import XCTest
@testable import RidgelineCore

final class SavedRoutesTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)       // 2027-01-15 08:00 UTC
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// Three homes and three businesses near the yard, one lawn-only client, one lead and one property with no map location.
    private func world() -> AppData {
        var d = AppData()
        d.companyName = "Ridge Plow"
        d.profile.services = [.snowPlowing, .salting, .mowing]
        d.depot = Coordinate(latitude: 44.97, longitude: -93.26)
        func add(_ name: String, _ address: String, _ dLat: Double?, _ dLon: Double = 0, priority: Int = 3, lead: Bool = false,
                 notes: String = "") -> Site {
            var c = Customer(name: name, isLead: lead)
            c.notes = notes
            let s = Site(customerID: c.id, address: address, latitude: dLat.map { 44.97 + $0 }, longitude: dLat.map { _ in -93.26 + dLon },
                         priority: priority)
            d.customers.append(c)
            d.sites.append(s)
            return s
        }
        _ = add("Pat Miller", "14 Elm Ave, Minneapolis, MN 55401", 0.01, 0.01)
        _ = add("Sam Lee", "2 Oak St, Minneapolis, MN 55402", 0.02, -0.01)
        _ = add("Jo Park", "9 Birch Rd, St Paul, MN 55101", -0.01, 0.03, notes: "Salt the steps #north")
        _ = add("Lakeside Clinic", "500 Lake St, Minneapolis, MN 55408", 0.03, 0.02, priority: 1)
        _ = add("Northgate Mall", "2400 Northgate Dr, Minneapolis, MN 55430", 0.05, 0.0, priority: 2)
        let hoa = add("Oak Ridge HOA", "1 Ridge Way, Edina, MN 55424", nil)
        let lawn = add("Green Acres", "7 Meadow Ln, Minneapolis, MN 55403", 0.015, 0.015)
        _ = add("Curious Neighbor", "3 Pine St, Minneapolis, MN 55404", 0.0, 0.02, lead: true)
        _ = try? d.addJob(title: "Mow", kind: .lawnCare, customerID: lawn.customerID, siteID: lawn.id, start: now, now: now)
        d.contracts.append(SnowContract(siteID: hoa.id, season: "2026-27", terms: .perPush(rate: Money(cents: 9_000))))
        return d
    }

    private func run(_ name: String, _ input: [String: JSONValue], _ d: inout AppData) -> ToolOutcome {
        AssistantTools.execute(ToolCall(id: "t", name: name, input: .object(input)), data: &d, now: now, calendar: utc)
    }

    private func drafts(_ outcome: ToolOutcome) -> [SavedRouteDraft] {
        guard case .needsConfirmation(let action, _) = outcome, case .saveRoutes(let drafts) = action.kind else { return [] }
        return drafts
    }

    // MARK: names and CRUD

    func testNamesAreTrimmedAndUniqueIgnoringCase() throws {
        var d = world()
        let r = try d.addSavedRoute(name: "  Crew   1 ", siteIDs: d.sites.map(\.id), now: now)
        XCTAssertEqual(r.name, "Crew 1")
        XCTAssertThrowsError(try d.addSavedRoute(name: "crew 1", siteIDs: [], now: now)) { XCTAssertEqual($0 as? SavedRouteError, .duplicateName("Crew 1")) }
        XCTAssertThrowsError(try d.addSavedRoute(name: "   ", siteIDs: [], now: now)) { XCTAssertEqual($0 as? SavedRouteError, .emptyName) }
        XCTAssertEqual(SavedRoute.cleanName(String(repeating: "a", count: 100)).count, SavedRoute.maxNameLength)
        let other = try d.addSavedRoute(name: "Commercial Snow Route", siteIDs: [], now: now)
        XCTAssertThrowsError(try d.renameSavedRoute(id: other.id, to: "CREW 1", now: now))
        try d.renameSavedRoute(id: other.id, to: "Commercial snow route", now: now)        // its own name in other letters is fine
        XCTAssertEqual(d.savedRoutes.first { $0.id == other.id }?.name, "Commercial snow route")
    }

    func testStopsAreCleanedReorderedAndDuplicated() throws {
        var d = world()
        let ids = d.sites.map(\.id)
        let r = try d.addSavedRoute(name: "Crew 1", siteIDs: [ids[0], ids[0], UUID(), ids[1]], now: now)
        XCTAssertEqual(r.siteIDs, [ids[0], ids[1]])                                       // repeated and unknown properties left out
        try d.setSavedRouteStops(id: r.id, siteIDs: [ids[1], ids[0], ids[2]], now: now.addingTimeInterval(60))
        XCTAssertEqual(d.savedRoutes[0].siteIDs, [ids[1], ids[0], ids[2]])
        XCTAssertEqual(d.savedRoutes[0].updatedAt, now.addingTimeInterval(60))
        let copy = try d.duplicateSavedRoute(id: r.id, now: now)
        let copy2 = try d.duplicateSavedRoute(id: r.id, now: now)
        XCTAssertEqual([copy.name, copy2.name], ["Crew 1 copy", "Crew 1 copy 2"])
        XCTAssertEqual(copy.siteIDs, d.savedRoutes[0].siteIDs)
        XCTAssertNil(copy.lastRunAt)
        try d.deleteSavedRoute(id: copy.id)
        XCTAssertThrowsError(try d.deleteSavedRoute(id: copy.id)) { XCTAssertEqual($0 as? SavedRouteError, .notFound) }
        d.markSavedRouteRun(id: r.id, at: now)
        XCTAssertEqual(d.savedRoutes[0].lastRunAt, now)
    }

    func testDeletedClientsAndPropertiesDropOutOfRoutes() throws {
        var d = world()
        let r = try d.addSavedRoute(name: "Crew 1", siteIDs: d.sites.map(\.id), now: now)
        let pat = d.customers[0]
        try d.deleteCustomer(pat.id)
        XCTAssertFalse(d.savedRoutes[0].siteIDs.contains(r.siteIDs[0]))
        try d.deleteSite(r.siteIDs[1])
        XCTAssertEqual(d.savedRoutes[0].siteIDs.count, r.siteIDs.count - 2)
        // A property removed some other way (a team sync delete) is skipped when the route is read.
        d.sites.removeAll { $0.id == r.siteIDs[2] }
        XCTAssertEqual(d.sites(of: d.savedRoutes[0]).count, r.siteIDs.count - 3)
    }

    func testCrewAssignmentAndWhoSeesWhat() throws {
        var d = world()
        var g = SeededGenerator(state: 5)
        let dana = try d.addTeamMember(name: "Dana Reyes", role: .crewMember, username: "dana", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        let mine = try d.addSavedRoute(name: "Crew 1", siteIDs: [d.sites[0].id], now: now)
        let other = try d.addSavedRoute(name: "Crew 2", siteIDs: [d.sites[1].id], now: now)
        try d.setSavedRouteCrew(id: mine.id, memberIDs: [dana.id, UUID(), dana.id], now: now)
        XCTAssertEqual(d.savedRoutes[0].crewMemberIDs, [dana.id])
        XCTAssertEqual(d.crewNames(of: d.savedRoutes[0]), "Dana Reyes")
        d.session = AppSession(role: .employee, memberID: dana.id, startedAt: now)
        XCTAssertEqual(d.visibleSavedRoutes.map(\.name), ["Crew 1"])
        XCTAssertEqual(d.savedRoutesAssignedToMe.map(\.name), ["Crew 1"])
        XCTAssertTrue(d.canStart(d.savedRoutes[0]))
        XCTAssertFalse(d.canStart(d.savedRoutes.first { $0.id == other.id }!))
        XCTAssertFalse(d.canEditSavedRoutes)
        var copy = d
        guard case .error = run("build_route", ["name": .string("Mine")], &copy) else { return XCTFail("crew cannot build routes") }
    }

    func testOptimizeUsesTheRouteOptimizerAndKeepsUnmappedStopsLast() throws {
        var d = world()
        let hoa = d.sites.first { $0.latitude == nil }!
        let r = try d.addSavedRoute(name: "Crew 1", siteIDs: [hoa.id] + d.sites.filter { $0.latitude != nil }.map(\.id).reversed(), now: now)
        try d.optimizeSavedRoute(id: r.id, provider: HaversineDriveTime(), now: now)
        let ordered = d.savedRoutes[0].siteIDs
        XCTAssertEqual(ordered.last, hoa.id)
        let start = d.routeStartCoordinate!
        let mapped = d.routeStops(forSites: ordered)
        let expected = RouteOptimizer.optimize(stops: mapped, start: start, provider: HaversineDriveTime(), end: start).stops.map(\.id)
        XCTAssertEqual(Array(ordered.dropLast()), expected)
        XCTAssertNotNil(d.estimatedDriveSeconds(ordered, provider: HaversineDriveTime()))
    }

    func testRunStopsLinkTodaysJobsAndSkipUnmappedProperties() throws {
        var d = world()
        let pat = d.sites[0]
        let job = try d.addJob(title: "Plow", kind: .snowPlowing, customerID: pat.customerID, siteID: pat.id, start: now, now: now)
        let r = try d.addSavedRoute(name: "Crew 1", siteIDs: d.sites.map(\.id), now: now)
        let stops = d.routeRunStops(for: r, on: now, calendar: utc)
        XCTAssertEqual(stops.count, d.sites.filter { $0.latitude != nil }.count)
        XCTAssertEqual(stops[0].jobID, job.id)
        XCTAssertEqual(stops[0].title, "Pat Miller")
        XCTAssertNil(stops[1].jobID)
        var run = RouteRun(date: now, stops: stops, now: now, calendar: utc)
        run.savedRouteID = r.id
        let back = try JSONDecoder().decode(RouteRun.self, from: JSONEncoder().encode(run))
        XCTAssertEqual(back.savedRouteID, r.id)
    }

    func testOlderFilesLoadAndRoutesSurviveARoundTrip() throws {
        var d = world()
        try d.addSavedRoute(name: "Crew 1", siteIDs: [d.sites[0].id], now: now)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(AppData.self, from: enc.encode(d)).savedRoutes, d.savedRoutes)
        XCTAssertEqual(try dec.decode(AppData.self, from: Data("{}".utf8)).savedRoutes, [])
        let partial = try dec.decode(SavedRoute.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old"}"#.utf8))
        XCTAssertEqual(partial.serviceFilter, .any)
        XCTAssertEqual(partial.siteIDs, [])
        // An old route run (from before saved routes) still loads.
        let oldRun = try JSONEncoder().encode(RouteRun(date: now, stops: [], now: now))
        var json = try JSONSerialization.jsonObject(with: oldRun) as! [String: Any]
        json.removeValue(forKey: "savedRouteID")
        XCTAssertNil(try JSONDecoder().decode(RouteRun.self, from: JSONSerialization.data(withJSONObject: json)).savedRouteID)
    }

    // MARK: which properties

    func testServiceAndCommercialGuesses() {
        let d = world()
        let lawn = d.sites.first { d.customers.first { $0.id == $0.id && $0.name == "Green Acres" }?.id == $0.customerID }!
        XCTAssertFalse(d.site(lawn.id, matches: .snow))
        XCTAssertTrue(d.site(lawn.id, matches: .landscaping))
        XCTAssertTrue(d.site(d.sites[0].id, matches: .snow))                       // nothing on record: matches what the business offers
        XCTAssertTrue(SiteTraits.isCommercial(Customer(name: "Lakeside Clinic")))
        XCTAssertTrue(SiteTraits.isCommercial(Customer(name: "Sam's Auto")))
        XCTAssertTrue(SiteTraits.isCommercial(Customer(name: "Oak Ridge HOA")))
        XCTAssertFalse(SiteTraits.isCommercial(Customer(name: "Lee Park")))
        var c = Customer(name: "Pat Miller"); c.notes = "Commercial account"
        XCTAssertTrue(SiteTraits.isCommercial(c))
        c = Customer(name: "Joe's Garage"); c.notes = "Residential, the garage is his home"
        XCTAssertFalse(SiteTraits.isCommercial(c))
    }

    // MARK: the assistant

    /// "build a snow route named Crew 1 for all my clients"
    func testBuildASnowRouteNamedCrew1ForAllMyClients() throws {
        var d = world()
        let before = d
        let outcome = run("build_route", ["name": .string("Crew 1"), "service_type": .string("snow"), "optimize": .bool(true)], &d)
        XCTAssertEqual(d, before)                                                         // nothing saved until the tap
        guard case .needsConfirmation(let action, let text) = outcome, case .saveRoutes(let list) = action.kind, let route = list.onlyElement else {
            return XCTFail("\(outcome)")
        }
        XCTAssertTrue(text.contains("NOT been saved"))
        XCTAssertEqual(action.title, "Save the route Crew 1?")
        XCTAssertEqual(route.name, "Crew 1")
        XCTAssertEqual(route.serviceFilter, .snow)
        let names = Set(route.siteIDs.compactMap { id in d.sites.first { $0.id == id } }.compactMap { s in d.customers.first { $0.id == s.customerID }?.name })
        XCTAssertEqual(names, ["Pat Miller", "Sam Lee", "Jo Park", "Lakeside Clinic", "Northgate Mall", "Oak Ridge HOA"])   // no lawn-only client, no lead
        XCTAssertEqual(route.unlocatedCount, 1)
        XCTAssertNotNil(route.estimatedDriveSeconds)
        XCTAssertEqual(route.previewStops.count, 4)
        XCTAssertTrue(route.optimized)
        XCTAssertEqual(route.siteIDs.last, d.sites.first { $0.latitude == nil }?.id)
        // Same request, same route.
        XCTAssertEqual(drafts(run("build_route", ["name": .string("Crew 1"), "service_type": .string("snow")], &d)), list)
        // The tap.
        let saved = try d.saveRouteDraft(route, now: now)
        XCTAssertEqual(d.savedRoutes.map(\.name), ["Crew 1"])
        XCTAssertEqual(saved.siteIDs, route.siteIDs)
        // Asking again with the same name is a question, unless the person agreed to replace it.
        guard case .error(let why) = run("build_route", ["name": .string("crew 1")], &d) else { return XCTFail() }
        XCTAssertTrue(why.contains("already a route called Crew 1"))
        let again = drafts(run("build_route", ["name": .string("crew 1"), "client_names": .string("Pat Miller, Sam Lee"), "replace_existing": .bool(true)], &d))
        XCTAssertEqual(again.first?.replacesID, saved.id)
        try d.saveRouteDraft(again[0], now: now)
        XCTAssertEqual(d.savedRoutes.count, 1)
        XCTAssertEqual(d.savedRoutes[0].siteIDs.count, 2)
    }

    /// "make a Commercial Snow Route with only commercial properties"
    func testMakeACommercialSnowRoute() {
        var d = world()
        let list = drafts(run("build_route", ["name": .string("Commercial Snow Route"), "service_type": .string("snow"),
                                              "property_type": .string("commercial")], &d))
        guard let route = list.onlyElement else { return XCTFail() }
        let names = route.siteIDs.compactMap { id in d.sites.first { $0.id == id } }.compactMap { s in d.customers.first { $0.id == s.customerID }?.name }
        XCTAssertEqual(Set(names), ["Lakeside Clinic", "Northgate Mall", "Oak Ridge HOA"])
        XCTAssertTrue(RouteBuilder.describe(route).hasPrefix("Commercial Snow Route: 3 stops"))
    }

    /// "split my snow clients into 2 routes"
    func testSplitSnowClientsIntoTwoRoutes() {
        var d = world()
        let list = drafts(run("build_route", ["name": .string("Snow"), "service_type": .string("snow"), "split": .number(2)], &d))
        XCTAssertEqual(list.map(\.name), ["Snow A", "Snow B"])
        XCTAssertEqual(list.reduce(0) { $0 + $1.stopCount }, 6)
        XCTAssertTrue(Set(list[0].siteIDs).isDisjoint(with: list[1].siteIDs))
    }

    func testOtherFiltersAndProblems() throws {
        var d = world()
        XCTAssertEqual(drafts(run("build_route", ["name": .string("Saint Paul"), "area": .string("55101")], &d)).first?.stopCount, 1)
        XCTAssertEqual(drafts(run("build_route", ["name": .string("Top"), "max_priority": .number(2)], &d)).first?.stopCount, 2)
        XCTAssertEqual(drafts(run("build_route", ["name": .string("North"), "tag": .string("#north")], &d)).first?.stopCount, 1)
        XCTAssertEqual(drafts(run("build_route", ["name": .string("Two"), "client_names": .array([.string("Pat Miller"), .string("Sam")])], &d)).first?.stopCount, 2)
        guard case .error = run("build_route", ["name": .string("Nobody"), "area": .string("Duluth")], &d) else { return XCTFail() }
        guard case .error = run("build_route", ["name": .string(" ")], &d) else { return XCTFail() }
        guard case .error = run("build_route", ["name": .string("X"), "crew": .string("Nobody")], &d) else { return XCTFail() }
        guard case .error = run("build_route", ["name": .string("X"), "client_names": .string("e")], &d) else { return XCTFail("e is not one client") }
    }

    func testListAndStartRoutes() throws {
        var d = world()
        guard case .text(let empty) = run("list_routes", [:], &d) else { return XCTFail() }
        XCTAssertTrue(empty.contains("no saved routes"))
        let r = try d.addSavedRoute(name: "Crew 1", siteIDs: d.sites.map(\.id), now: now)
        guard case .text(let list) = run("list_routes", [:], &d) else { return XCTFail() }
        XCTAssertTrue(list.contains("Crew 1 | 8 stops"))
        XCTAssertTrue(list.contains("never driven"))
        let before = d
        guard case .needsConfirmation(let action, let text) = run("start_route", ["route": .string("crew 1")], &d) else { return XCTFail() }
        XCTAssertEqual(action.kind, .startRoute(id: r.id, name: "Crew 1"))
        XCTAssertTrue(text.contains("has NOT started"))
        XCTAssertEqual(d, before)
        guard case .error = run("start_route", ["route": .string("Crew 9")], &d) else { return XCTFail() }
    }

    func testTheServerStillTakesEveryTool() {
        XCTAssertLessThanOrEqual(AssistantTools.definitions(for: world()).count, 20)                // the server takes 20 at most
    }
}
