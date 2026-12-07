import XCTest
@testable import RidgelineCore

/// One minute of driving per unit of longitude (or latitude), so the numbers are exact.
private struct NavTestMinutes: DriveTimeProvider {
    func seconds(from a: Coordinate, to b: Coordinate) -> Double {
        (abs(a.longitude - b.longitude) + abs(a.latitude - b.latitude)) * 60
    }
}

final class NavigationHandoffTests: XCTestCase {
    private let stop = Coordinate(latitude: 45.1, longitude: -93.2)

    private func items(_ url: URL?) -> [String: String] {
        guard let url, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [:] }
        return Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }

    func testGoogleMapsAppAndWebLinks() throws {
        let app = try XCTUnwrap(NavigationLinks.googleMapsApp(to: .coordinate(stop)))
        XCTAssertEqual(app.scheme, "comgooglemaps")
        XCTAssertEqual(items(app)["daddr"], "45.1,-93.2")
        XCTAssertEqual(items(app)["directionsmode"], "driving")
        XCTAssertEqual(app.absoluteString, "comgooglemaps://?daddr=45.1,-93.2&directionsmode=driving")

        let web = try XCTUnwrap(NavigationLinks.googleMapsWeb(to: .coordinate(stop)))
        XCTAssertEqual(web.host, "www.google.com")
        XCTAssertEqual(web.path, "/maps/dir")
        XCTAssertEqual(items(web)["api"], "1")
        XCTAssertEqual(items(web)["destination"], "45.1,-93.2")
        XCTAssertEqual(items(web)["travelmode"], "driving")
    }

    func testWazeAppAndWebLinks() throws {
        let app = try XCTUnwrap(NavigationLinks.wazeApp(to: .coordinate(stop)))
        XCTAssertEqual(app.absoluteString, "waze://?ll=45.1,-93.2&navigate=yes")
        let web = try XCTUnwrap(NavigationLinks.wazeWeb(to: .coordinate(stop)))
        XCTAssertEqual(web.host, "waze.com")
        XCTAssertEqual(web.path, "/ul")
        XCTAssertEqual(items(web)["ll"], "45.1,-93.2")
        XCTAssertEqual(items(web)["navigate"], "yes")
    }

    func testAddressesAreEscapedAndUsedWhenThereIsNoPosition() throws {
        let target = try XCTUnwrap(NavigationTarget.make(coordinate: nil, address: "  12 Main St & 3rd, Burlington VT "))
        XCTAssertEqual(target, .address("12 Main St & 3rd, Burlington VT"))
        XCTAssertNil(NavigationTarget.make(coordinate: nil, address: "   "))
        XCTAssertEqual(NavigationTarget.make(coordinate: stop, address: "anything"), .coordinate(stop))

        let apple = try XCTUnwrap(NavigationLinks.appleMaps(to: target))
        XCTAssertEqual(apple.host, "maps.apple.com")
        XCTAssertEqual(items(apple)["daddr"], "12 Main St & 3rd, Burlington VT")
        XCTAssertFalse(apple.absoluteString.contains(" "))
        XCTAssertEqual(items(NavigationLinks.googleMapsApp(to: target))["daddr"], "12 Main St & 3rd, Burlington VT")
        XCTAssertEqual(items(NavigationLinks.googleMapsWeb(to: target))["destination"], "12 Main St & 3rd, Burlington VT")
        XCTAssertEqual(items(NavigationLinks.wazeApp(to: target))["q"], "12 Main St & 3rd, Burlington VT")
        XCTAssertEqual(items(NavigationLinks.wazeWeb(to: target))["q"], "12 Main St & 3rd, Burlington VT")
    }

    func testHandoffPicksTheAppThenFallsBackToTheWeb() {
        let target = NavigationTarget.coordinate(stop)
        let origin = Coordinate(latitude: 45, longitude: -93)
        XCTAssertEqual(NavigationLinks.handoff(.googleMaps, to: target).map { $0.scheme ?? "" }, ["comgooglemaps", "https"])
        XCTAssertEqual(NavigationLinks.handoff(.waze, to: target).map { $0.scheme ?? "" }, ["waze", "https"])
        // Apple Maps, and the in-app choice on screens with no map of their own, use the Apple Maps link with the start.
        for app in [NavigationApp.appleMaps, .inApp] {
            let links = NavigationLinks.handoff(app, to: target, from: origin)
            XCTAssertEqual(links.count, 1)
            XCTAssertEqual(items(links.first)["dirflg"], "d")
            XCTAssertEqual(items(links.first)["saddr"], "45.0,-93.0")
        }
        XCTAssertEqual(NavigationLinks.handoffURL(.googleMaps, to: target, appInstalled: true)?.scheme, "comgooglemaps")
        XCTAssertEqual(NavigationLinks.handoffURL(.googleMaps, to: target, appInstalled: false)?.host, "www.google.com")
        XCTAssertEqual(NavigationLinks.handoffURL(.waze, to: target, appInstalled: false)?.host, "waze.com")
        XCTAssertEqual(NavigationLinks.handoffURL(.appleMaps, to: target, appInstalled: false)?.host, "maps.apple.com")
    }

    func testNavigationAppChoice() {
        XCTAssertEqual(NavigationApp(stored: nil), .inApp)
        XCTAssertEqual(NavigationApp(stored: "nonsense"), .inApp)
        XCTAssertEqual(NavigationApp(stored: "waze"), .waze)
        XCTAssertFalse(NavigationApp.inApp.isExternal)
        XCTAssertTrue(NavigationApp.googleMaps.isExternal)
        XCTAssertEqual(NavigationApp.googleMaps.appScheme, "comgooglemaps")
        XCTAssertEqual(NavigationApp.waze.appScheme, "waze")
        XCTAssertNil(NavigationApp.appleMaps.appScheme)
        XCTAssertEqual(NavigationApp.allCases.map(\.title), ["In-app (Apple Maps)", "Apple Maps app", "Google Maps", "Waze"])
    }
}

final class RouteBreakWindowTests: XCTestCase {
    private let provider = NavTestMinutes()
    private let origin = Coordinate(latitude: 0, longitude: 0)
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func stop(_ name: String, _ lon: Double, minutes: Double) -> Stop {
        Stop(id: UUID(), name: name, coordinate: Coordinate(latitude: 0, longitude: lon), serviceMinutes: minutes)
    }
    private func clock(_ date: Date) -> String {
        let c = utc.dateComponents([.hour, .minute], from: date)
        return String(format: "%d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    private var stops: [Stop] { [stop("S1", 10, minutes: 60), stop("S2", 20, minutes: 60), stop("S3", 30, minutes: 60)] }
    private func plan(_ rule: RouteBreak?) -> RouteDayPlan {
        RouteDayPlanner.timeline(order: stops, start: origin, end: nil, startTime: utc.date(bySettingHour: 8, minute: 0, second: 0, of: day)!,
                                 breakRule: rule, provider: provider, calendar: utc)
    }

    func testBreakWindowPutsTheBreakAfterTheFirstStopFinishedInTheWindow() {
        // S1 ends 9:10, S2 ends 10:20. A window from 10:00 puts the break before S3, even though work passed 1 h at S1.
        let p = plan(RouteBreak(minutes: 30, afterHours: 1, windowStartMinutes: 10 * 60, windowEndMinutes: 11 * 60))
        XCTAssertEqual(p.stops.map(\.breakBefore), [false, false, true])
        XCTAssertEqual(p.breakStart.map(clock), "10:20")
        XCTAssertEqual(clock(p.stops[2].arrival), "11:00")
        XCTAssertEqual(p.breakSeconds, 30 * 60)
    }

    func testBreakWindowAlreadyOpenAtTheFirstGap() {
        let p = plan(RouteBreak(minutes: 15, windowStartMinutes: 6 * 60, windowEndMinutes: 7 * 60))
        // The window passed before the first gap: the break is still taken (late), so the times include it.
        XCTAssertEqual(p.stops.map(\.breakBefore), [false, true, false])
        XCTAssertEqual(p.breakStart.map(clock), "9:10")
    }

    func testBreakWindowAfterTheLastStopMeansNoBreak() {
        let p = plan(RouteBreak(minutes: 30, windowStartMinutes: 15 * 60, windowEndMinutes: 16 * 60))
        XCTAssertNil(p.breakStart)
        XCTAssertEqual(p.breakSeconds, 0)
    }

    func testWindowIsCleanedAndOldBreaksStillLoad() throws {
        var s = RouteSettings()
        s.defaultBreak = RouteBreak(minutes: 30, windowStartMinutes: 13 * 60, windowEndMinutes: 12 * 60)
        XCTAssertEqual(s.cleaned().defaultBreak?.window, 780...780)
        s.defaultBreak = RouteBreak(minutes: 30, windowStartMinutes: 12 * 60, windowEndMinutes: nil)
        XCTAssertNil(s.cleaned().defaultBreak?.windowStartMinutes)
        let old = try JSONDecoder().decode(RouteBreak.self, from: Data(#"{"minutes":20,"afterHours":3}"#.utf8))
        XCTAssertEqual(old, RouteBreak(minutes: 20, afterHours: 3))
        XCTAssertNil(old.window)
        let round = try JSONDecoder().decode(RouteBreak.self, from: JSONEncoder().encode(RouteBreak(minutes: 30, windowStartMinutes: 720, windowEndMinutes: 780)))
        XCTAssertEqual(round.window, 720...780)
    }

    func testBreakAndNumberText() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(RouteText.breakDetail(RouteBreak(minutes: 30, afterHours: 4), locale: en), "After 4 h of work")
        let w = RouteText.breakDetail(RouteBreak(minutes: 30, windowStartMinutes: 720, windowEndMinutes: 780), locale: en)
        XCTAssertTrue(w.hasPrefix("12:00"), w)
        XCTAssertTrue(w.contains("1:00"), w)
        XCTAssertEqual(RouteText.stopNumber(1), "01")
        XCTAssertEqual(RouteText.stopNumber(9), "09")
        XCTAssertEqual(RouteText.stopNumber(10), "10")
        XCTAssertEqual(RouteText.stopNumber(123), "123")
    }
}

final class RouteStopCodeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func world() -> (AppData, [Site]) {
        var d = AppData()
        var sites: [Site] = []
        for (i, name) in ["Ava Brooks", "ava clark", "Ben Carter", "Émile Roy", "42 Holdings"].enumerated() {
            let c = Customer(name: name)
            let s = Site(customerID: c.id, address: "\(i + 1) Main St", latitude: 45, longitude: -93 + Double(i) * 0.01)
            d.customers.append(c)
            d.sites.append(s)
            sites.append(s)
        }
        return (d, sites)
    }

    func testLetters() {
        XCTAssertEqual(RouteStopCodes.letters(0), "A")
        XCTAssertEqual(RouteStopCodes.letters(25), "Z")
        XCTAssertEqual(RouteStopCodes.letters(26), "AA")
        XCTAssertEqual(RouteStopCodes.letters(27), "AB")
        XCTAssertEqual(RouteStopCodes.initial("émile"), "E")
        XCTAssertEqual(RouteStopCodes.initial("42 Holdings"), "#")
        XCTAssertEqual(RouteStopCodes.initial(""), "#")
    }

    func testClientCodesComeFromTheNameAndAreStable() {
        let (d, sites) = world()
        let keys = sites.map { RouteStopKey(id: UUID(), siteID: $0.id, customerID: $0.customerID) }
        let codes = d.routeStopCodes(keys)
        XCTAssertEqual(keys.map { codes[$0.id] ?? "" }, ["A1", "A2", "B1", "E1", "#1"])
        // Same answer in another order, and when only the property is known.
        let reversed = d.routeStopCodes(keys.reversed())
        XCTAssertEqual(keys.map { reversed[$0.id] ?? "" }, ["A1", "A2", "B1", "E1", "#1"])
        let bySite = d.routeStopCodes([RouteStopKey(id: keys[2].id, siteID: sites[2].id)])
        XCTAssertEqual(bySite[keys[2].id], "B1")
    }

    func testSavedRoutesGiveTheRouteLetterAndPlace() throws {
        var (d, sites) = world()
        _ = try d.addSavedRoute(name: "Crew 1", siteIDs: [sites[2].id, sites[0].id], now: now)
        _ = try d.addSavedRoute(name: "Crew 2", siteIDs: [sites[3].id], now: now.addingTimeInterval(60))
        let keys = sites.map { RouteStopKey(id: UUID(), siteID: $0.id, customerID: $0.customerID) }
        let codes = d.routeStopCodes(keys)
        // Ben Carter is 1st on Crew 1 (A1), Ava Brooks 2nd (A2), Émile Roy 1st on Crew 2 (B1). Ava Clark keeps her
        // client code A2, which Crew 1 already uses here, so she gets A2b.
        XCTAssertEqual(codes[keys[2].id], "A1")
        XCTAssertEqual(codes[keys[0].id], "A2")
        XCTAssertEqual(codes[keys[3].id], "B1")
        XCTAssertEqual(codes[keys[1].id], "A2b")
        XCTAssertEqual(codes[keys[4].id], "#1")
        XCTAssertEqual(Set(codes.values).count, keys.count)
    }

    func testOneOffStopsAreNumberedInOrder() {
        let (d, _) = world()
        let a = UUID(), b = UUID()
        let codes = d.routeStopCodes([RouteStopKey(id: a), RouteStopKey(id: b), RouteStopKey(id: a)])
        XCTAssertEqual(codes[a], "X1")
        XCTAssertEqual(codes[b], "X2")
        XCTAssertEqual(codes.count, 2)
    }
}

final class RouteRunFinishTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func sampleRun() -> RouteRun {
        let stops = (1...3).map { i in
            RouteRun.Stop(id: UUID(), title: "S\(i)", address: "\(i) Main St", coordinate: Coordinate(latitude: 0, longitude: Double(i * 10)))
        }
        return RouteRun(date: now, stops: stops, now: now)
    }

    func testFinishCountsDrivesTimeOnSiteFinishAndBreak() throws {
        let r = sampleRun()
        // From lon 0: 10 min to S1 (Apple Maps says 12), 10 + 10 between, 3 x 15 min on site, 30 back, 30 min break.
        let at = try XCTUnwrap(r.estimatedFinish(now: now, from: Coordinate(latitude: 0, longitude: 0), currentLegSeconds: 12 * 60,
                                                 serviceMinutes: { _ in 15 }, provider: NavTestMinutes(),
                                                 finish: Coordinate(latitude: 0, longitude: 0), breakMinutesLeft: 30))
        XCTAssertEqual(at.timeIntervalSince(now), Double(12 + 20 + 45 + 30 + 30) * 60, accuracy: 1e-6)
        // Without a leg from Apple Maps, the drive to the first stop is estimated from the position.
        let est = try XCTUnwrap(r.estimatedFinish(now: now, from: Coordinate(latitude: 0, longitude: 0), currentLegSeconds: nil,
                                                  serviceMinutes: { _ in 0 }, provider: NavTestMinutes()))
        XCTAssertEqual(est.timeIntervalSince(now), 30 * 60, accuracy: 1e-6)
    }

    func testFinishSkipsDoneStopsAndCountsTimeAlreadyOnSite() throws {
        var r = sampleRun()
        r.complete(r.stops[0].id, at: now)
        r.arrive(r.stops[1].id, at: now.addingTimeInterval(-5 * 60))
        let at = try XCTUnwrap(r.estimatedFinish(now: now, from: nil, currentLegSeconds: nil, serviceMinutes: { _ in 15 },
                                                 provider: NavTestMinutes()))
        // 10 left at S2, 10 min to S3, 15 at S3.
        XCTAssertEqual(at.timeIntervalSince(now), 35 * 60, accuracy: 1e-6)
        r.complete(r.stops[1].id, at: now)
        r.skip(r.stops[2].id, reason: "Blocked", at: now)
        XCTAssertNil(r.estimatedFinish(now: now, from: nil, currentLegSeconds: nil, serviceMinutes: { _ in 15 }))
    }

    func testServiceMinutesForRunStops() throws {
        var d = AppData()
        d.routeSettings.defaultServiceMinutes = 12
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Elm", latitude: 45, longitude: -93)
        d.customers.append(c)
        d.sites.append(s)
        let job = try d.addJob(title: "Plow", kind: .snowPlowing, customerID: c.id, siteID: s.id, start: now, durationMinutes: 25, now: now)
        let ad = try d.addAdHocStop(address: "Salt yard", coordinate: Coordinate(latitude: 45, longitude: -93.1), on: now, serviceMinutes: 7, now: now)
        XCTAssertEqual(d.serviceMinutes(for: RouteRun.Stop(id: job.id, jobID: job.id, title: "Pat", address: "1 Elm", coordinate: Coordinate(latitude: 45, longitude: -93))), 25)
        XCTAssertEqual(d.serviceMinutes(for: RouteRun.Stop(id: ad.id, title: "Salt yard", address: "Salt yard", coordinate: ad.coordinate)), 7)
        XCTAssertEqual(d.serviceMinutes(for: RouteRun.Stop(id: UUID(), title: "?", address: "?", coordinate: ad.coordinate)), 12)
    }
}
