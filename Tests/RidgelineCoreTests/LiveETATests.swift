import XCTest
@testable import RidgelineCore

/// One minute of driving per degree, so expected times are easy to read.
private struct MinutePerDegree: DriveTimeProvider {
    func seconds(from a: Coordinate, to b: Coordinate) -> Double {
        (abs(a.longitude - b.longitude) + abs(a.latitude - b.latitude)) * 60
    }
}

/// Live arrival times from the crew's phone: each property's average time on site, the ETA engine, when to send, and
/// what is sent (LiveETA.swift).
final class LiveETATests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
    private var now: Date { day.addingTimeInterval(1800) }          // 8:30
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private let provider = MinutePerDegree()

    private func at(_ lon: Double, ageSeconds: Double = 10, accuracy: Double = 10) -> LocationFix {
        LocationFix(coordinate: Coordinate(latitude: 0, longitude: lon), accuracyMeters: accuracy, timestamp: now.addingTimeInterval(-ageSeconds))
    }

    private func secs(_ e: SiteETA?) -> Double { e.map { $0.arrival.timeIntervalSince(now) } ?? -1 }

    /// Three client sites one degree apart (one minute's drive), 20-minute jobs, driven in order, each with a page link.
    private func world(assignees: [[UUID]] = [[], [], []], team: [TeamMember] = []) throws -> (data: AppData, sites: [Site], jobs: [Job]) {
        var d = AppData()
        d.depot = Coordinate(latitude: 0, longitude: 0)
        d.team = team
        var sites: [Site] = [], jobs: [Job] = []
        for i in 0..<3 {
            let c = Customer(name: "Client \(i)")
            let s = Site(customerID: c.id, address: "\(i + 1) Elm Ave", latitude: 0, longitude: Double(i + 1), priority: 3, triggerInches: 2)
            d.customers.append(c); d.sites.append(s); sites.append(s)
            jobs.append(try d.addJob(title: "Plow", kind: .snowPlowing, customerID: c.id, siteID: s.id, start: day, durationMinutes: 20,
                                     assigneeIDs: assignees[i], now: day))
        }
        d.setRouteOrder(jobs.map(\.id), on: day, optimized: true, calendar: cal)
        d.ensurePortalLinks(now: day)
        return (d, sites, jobs)
    }

    private func visit(_ site: UUID, daysAgo: Double, minutes: Double, status: VisitStatus = .completed, departs: Bool = true) -> VisitRecord {
        let start = day.addingTimeInterval(-daysAgo * 86_400)
        return VisitRecord(siteID: site, crewMemberName: "Sam", stormID: "s\(daysAgo)", arrival: start,
                           departure: departs ? start.addingTimeInterval(minutes * 60) : nil, status: status)
    }

    // MARK: average time on site

    func testRobustAverageUsesTheLastTenRealVisitsAndDropsOutliers() {
        XCTAssertNil(ServiceTimeAverage.robustMinutes([]))
        XCTAssertNil(ServiceTimeAverage.robustMinutes([0.5, 1, 900]))            // a drive-by and a phone left overnight
        // 1 minute is a drive-by; 200 is more than four times the median (21), a forgotten check-out.
        XCTAssertEqual(ServiceTimeAverage.robustMinutes([20, 22, 1, 200, 18]), 20)
        // Only the newest ten count.
        XCTAssertEqual(ServiceTimeAverage.robustMinutes(Array(repeating: 30, count: 10) + [10, 10]), 30)
    }

    func testSiteAverageComesFromCheckInsAndVisitLogWithoutCountingAVisitTwice() throws {
        var (d, sites, jobs) = try world()
        let s = sites[0].id
        let earlier = day.addingTimeInterval(-7 * 86_400)
        // Automatic check-ins on three earlier days: 25, 35 and 30 minutes.
        d.jobs[0].checkIns = [
            "2027-01-08": JobCheckIn(arrivedAt: earlier, departedAt: earlier.addingTimeInterval(25 * 60)),
            "2027-01-09": JobCheckIn(arrivedAt: earlier.addingTimeInterval(86_400), departedAt: earlier.addingTimeInterval(86_400 + 35 * 60)),
            "2027-01-10": JobCheckIn(arrivedAt: earlier.addingTimeInterval(2 * 86_400), departedAt: earlier.addingTimeInterval(2 * 86_400 + 30 * 60)),
            "2027-01-11": JobCheckIn(arrivedAt: earlier.addingTimeInterval(3 * 86_400)),           // never left: not a visit
        ]
        // The visit logged for the first check-in (arrival two minutes later) is the same visit, not a fourth one.
        d.visitLog.append(VisitRecord(siteID: s, crewMemberName: "Sam", stormID: "a", arrival: earlier.addingTimeInterval(120),
                                      departure: earlier.addingTimeInterval(60 * 60)))
        d.visitLog.append(visit(s, daysAgo: 2, minutes: 40))                         // logged by hand: counts
        d.visitLog.append(visit(s, daysAgo: 1, minutes: 90, status: .skipped(reason: "Gate locked")))
        d.visitLog.append(visit(s, daysAgo: 1.5, minutes: 0, departs: false))         // no departure
        XCTAssertEqual(d.onSiteVisits(forSite: s).count, 4)
        XCTAssertEqual(d.onSiteVisits(forSite: s).first?.minutes, 40)                 // newest first
        XCTAssertEqual(try XCTUnwrap(d.averageServiceMinutes(forSite: s)), 32.5, accuracy: 0.001)
        // Fallbacks: the site's average, then the job's planned length, then the route's default time on site.
        XCTAssertEqual(d.serviceMinutes(forSite: s, plannedMinutes: jobs[0].durationMinutes), 32.5, accuracy: 0.001)
        XCTAssertEqual(d.serviceMinutes(forSite: sites[1].id, plannedMinutes: 45), 45)
        d.routeSettings.defaultServiceMinutes = 15
        XCTAssertEqual(d.serviceMinutes(forSite: nil, plannedMinutes: nil), 15)
        XCTAssertEqual(d.serviceMinutes(forSite: nil, plannedMinutes: 600), 240)       // kept within the planner's range
    }

    func testThePlannedEstimateAlsoUsesEachPropertysAverage() throws {
        var (d, sites, _) = try world()
        let before = try XCTUnwrap(d.portalRouteDay(on: day, now: day, provider: provider, calendar: cal))
        XCTAssertEqual(before.stops.map(\.arrivalOffsetSeconds), [60, 1320, 2580])    // 20-minute jobs, no history yet
        for i in 1...3 { d.visitLog.append(visit(sites[0].id, daysAgo: Double(i), minutes: 40)) }
        let after = try XCTUnwrap(d.portalRouteDay(on: day, now: day, provider: provider, calendar: cal))
        XCTAssertEqual(after.stops.map(\.arrivalOffsetSeconds), [60, 2520, 3780])     // the first property takes 40 there
    }

    // MARK: the crew's route

    func testTheLiveRouteHoldsOnlyThisCrewsOpenStopsAndWhatItFinished() throws {
        let a = TeamMember(name: "Ana", role: .crewMember, status: .active, createdAt: day)
        let b = TeamMember(name: "Ben", role: .crewMember, status: .active, createdAt: day)
        var (d, sites, _) = try world(assignees: [[a.id], [b.id], [a.id]], team: [a, b])
        // The owner drives nothing here: every job is given to a crew member, whose phone times it.
        XCTAssertEqual(d.liveCrewRoute(on: day, calendar: cal).stops, [])
        d.session = AppSession(role: .employee, memberID: a.id, startedAt: day)
        let ana = d.liveCrewRoute(on: day, calendar: cal)
        XCTAssertEqual(ana.day, "2027-01-15")
        XCTAssertEqual(ana.stops.map(\.siteID), [sites[0].id, sites[2].id])
        d.session = AppSession(role: .employee, memberID: b.id, startedAt: day)
        XCTAssertEqual(d.liveCrewRoute(on: day, calendar: cal).stops.map(\.siteID), [sites[1].id])
        // Each phone counts only its own stops ahead: Ana's second stop has one stop before it, not two.
        d.session = AppSession(role: .employee, memberID: a.id, startedAt: day)
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: d.liveCrewRoute(on: day, calendar: cal), position: at(0.5), now: now, provider: provider))
        XCTAssertEqual(etas.map(\.siteID), [sites[0].id, sites[2].id])
        XCTAssertEqual(etas.map(\.stopsAhead), [0, 1])
        // Ana's drive goes straight from the first site to the third: 20 minutes there, then 2 minutes' drive.
        XCTAssertEqual(secs(etas[1]), 30 + 1200 + 120, accuracy: 0.01)
    }

    func testTheOwnerTimesJobsGivenToNobody() throws {
        let a = TeamMember(name: "Ana", role: .crewMember, status: .active, createdAt: day)
        let (d, sites, _) = try world(assignees: [[a.id], [], [a.id]], team: [a])
        XCTAssertEqual(d.liveCrewRoute(on: day, calendar: cal).stops.map(\.siteID), [sites[1].id])
    }

    // MARK: the ETA engine

    func testOnTheWayArrivalsAddDriveAndAverageTimeOnSite() throws {
        let (d, sites, _) = try world()
        let route = d.liveCrewRoute(on: day, calendar: cal)
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(0.5), now: now, provider: provider))
        XCTAssertEqual(etas.map(\.siteID), sites.map(\.id))
        XCTAssertEqual(etas.map(\.stopsAhead), [0, 1, 2])
        XCTAssertFalse(etas.contains { $0.onSite })
        // Half a minute to the first site, 20 minutes there, a minute to the next, and so on.
        XCTAssertEqual(secs(etas[0]), 30, accuracy: 0.01)
        XCTAssertEqual(secs(etas[1]), 30 + 1200 + 60, accuracy: 0.01)
        XCTAssertEqual(secs(etas[2]), 30 + 2 * 1260, accuracy: 0.01)
        // The window narrows as the stop gets closer: at least 5 minutes each way, 15% of the time until arrival.
        XCTAssertEqual(etas[0].windowEnd.timeIntervalSince(etas[0].arrival), 300, accuracy: 0.01)
        XCTAssertEqual(etas[2].windowEnd.timeIntervalSince(etas[2].arrival), 0.15 * 2550, accuracy: 0.01)
        XCTAssertEqual(etas[2].arrival.timeIntervalSince(etas[2].windowStart), 0.15 * 2550, accuracy: 0.01)

        // A measured drive time for the first leg (Apple Maps) replaces the estimate for that leg only.
        let measured = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(0.5), now: now, provider: provider, liveLegSeconds: 600))
        XCTAssertEqual(secs(measured[0]), 600, accuracy: 0.01)
        XCTAssertEqual(secs(measured[1]), 600 + 1260, accuracy: 0.01)
    }

    func testStaleOrInaccuratePositionsFallBackToThePlan() throws {
        let route = try world().data.liveCrewRoute(on: day, calendar: cal)
        XCTAssertNil(LiveETAEngine.compute(route: route, position: nil, now: now, provider: provider))
        XCTAssertNil(LiveETAEngine.compute(route: route, position: at(0.5, ageSeconds: 301), now: now, provider: provider))
        XCTAssertNil(LiveETAEngine.compute(route: route, position: at(0.5, accuracy: 500), now: now, provider: provider))
        XCTAssertNil(LiveETAEngine.compute(route: route, position: at(0.5, accuracy: -1), now: now, provider: provider))
        // A position a few minutes old still counts, with a wider window.
        let old = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(0.5, ageSeconds: 240), now: now, provider: provider))
        XCTAssertEqual(old[0].windowEnd.timeIntervalSince(old[0].arrival), 300 + 180, accuracy: 0.01)
    }

    func testCheckedInAtTheFirstStopCountsTimeAlreadySpent() throws {
        var (d, sites, jobs) = try world()
        try d.recordArrival(jobID: jobs[0].id, at: now.addingTimeInterval(-5 * 60), calendar: cal)
        let route = d.liveCrewRoute(on: day, calendar: cal)
        XCTAssertEqual(route.stops.first?.arrivedAt, now.addingTimeInterval(-5 * 60))
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(1), now: now, provider: provider))
        XCTAssertTrue(etas[0].onSite)
        XCTAssertEqual(etas[0].arrival, now.addingTimeInterval(-5 * 60))
        XCTAssertEqual(etas[0].windowStart, etas[0].windowEnd)
        XCTAssertEqual(etas[1].siteID, sites[1].id)
        XCTAssertEqual(etas[1].stopsAhead, 1)                                         // the one being worked counts
        XCTAssertEqual(secs(etas[1]), 15 * 60 + 60, accuracy: 0.01)                    // 15 of 20 minutes left, then a minute's drive

        // Over the average already: at least two more minutes are assumed.
        d.jobs[0].checkIns?["2027-01-15"] = JobCheckIn(arrivedAt: now.addingTimeInterval(-30 * 60))
        let late = try XCTUnwrap(LiveETAEngine.compute(route: d.liveCrewRoute(on: day, calendar: cal), position: at(1), now: now, provider: provider))
        XCTAssertEqual(secs(late[1]), 120 + 60, accuracy: 0.01)
    }

    func testInsideAStopsCircleWithoutACheckInIsOnSiteThereEvenOutOfOrder() throws {
        let (d, sites, _) = try world()
        let route = d.liveCrewRoute(on: day, calendar: cal)
        // About 20 metres from the second site: the crew went there first.
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(1.9998), now: now, provider: provider))
        XCTAssertEqual(etas.map(\.siteID), [sites[1].id, sites[0].id, sites[2].id])
        XCTAssertEqual(etas.map(\.onSite), [true, false, false])
        XCTAssertEqual(etas.map(\.stopsAhead), [0, 1, 2])
        XCTAssertEqual(secs(etas[0]), 0, accuracy: 0.01)
        XCTAssertEqual(secs(etas[1]), 1200 + 60, accuracy: 0.01)                       // all 20 minutes still to do there
        XCTAssertEqual(secs(etas[2]), 1200 + 60 + 1200 + 120, accuracy: 0.01)
    }

    func testAFinishedStopLeavesTheRouteAndEveryoneMovesUp() throws {
        var (d, sites, jobs) = try world()
        try d.recordArrival(jobID: jobs[0].id, at: now.addingTimeInterval(-25 * 60), calendar: cal)
        try d.recordDeparture(jobID: jobs[0].id, at: now.addingTimeInterval(-3 * 60), markDone: false, calendar: cal)
        // Left but not marked done yet (the owner asks first): still finished for the client pages.
        var route = d.liveCrewRoute(on: day, calendar: cal)
        XCTAssertEqual(route.stops.map(\.siteID), [sites[1].id, sites[2].id])
        XCTAssertEqual(route.doneSites, [sites[0].id: now.addingTimeInterval(-3 * 60)])
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: route, position: at(1.2), now: now, provider: provider))
        XCTAssertEqual(etas.map(\.stopsAhead), [0, 1])
        XCTAssertEqual(secs(etas[0]), 48, accuracy: 0.01)
        // Marked done by hand with no check-in: the time comes from the visit logged there today.
        try d.setJobStatus(.done, id: jobs[1].id)
        d.visitLog.append(VisitRecord(siteID: sites[1].id, crewMemberName: "Sam", stormID: "x", arrival: now.addingTimeInterval(-60),
                                      departure: now))
        route = d.liveCrewRoute(on: day, calendar: cal)
        XCTAssertEqual(route.stops.map(\.siteID), [sites[2].id])
        XCTAssertEqual(route.doneSites[sites[1].id], now)
        XCTAssertEqual(LiveETAEngine.compute(route: route, position: at(2), now: now, provider: provider)?.map(\.stopsAhead), [0])
    }

    func testAOneOffStopCostsTimeButIsNotAStopBeforeYourHouse() throws {
        var (d, sites, jobs) = try world()
        let dump = try d.addAdHocStop(address: "Salt yard", coordinate: Coordinate(latitude: 0, longitude: 1.5), on: day,
                                      serviceMinutes: 10, now: day, calendar: cal)
        d.setRouteOrder([jobs[0].id, dump.id, jobs[1].id, jobs[2].id], on: day, optimized: false, calendar: cal)
        let etas = try XCTUnwrap(LiveETAEngine.compute(route: d.liveCrewRoute(on: day, calendar: cal), position: at(0.5), now: now, provider: provider))
        XCTAssertEqual(etas.map(\.siteID), sites.map(\.id))
        XCTAssertEqual(etas.map(\.stopsAhead), [0, 1, 2])
        XCTAssertEqual(secs(etas[1]), 30 + 1200 + 30 + 600 + 30, accuracy: 0.01)
    }

    func testWindowAndScaledLeg() {
        let w = LiveETAEngine.window(arrival: now.addingTimeInterval(3600), now: now)
        XCTAssertEqual(w.end.timeIntervalSince(now), 3600 + 540, accuracy: 0.01)       // 15% of an hour: 9 minutes
        XCTAssertEqual(LiveETAEngine.window(arrival: now.addingTimeInterval(600), now: now).start.timeIntervalSince(now), 300, accuracy: 0.01)
        // Apple Maps said 10 minutes from 2 km out; half way there, about 5 minutes are left.
        let target = Coordinate(latitude: 0, longitude: 0.02)
        let leg = LiveETAEngine.scaledLeg(measuredSeconds: 600, measuredFrom: Coordinate(latitude: 0, longitude: 0), now: Coordinate(latitude: 0, longitude: 0.01), to: target)
        XCTAssertEqual(leg, 300, accuracy: 1)
    }

    // MARK: when to send

    func testSendsAtMostOnceAMinuteAndOnlyWhenSomethingMoved() {
        let site = UUID(), other = UUID()
        func eta(_ arrival: Double, ahead: Int = 1, onSite: Bool = false) -> SiteETA {
            SiteETA(siteID: site, arrival: now.addingTimeInterval(arrival), windowStart: now, windowEnd: now, stopsAhead: ahead, onSite: onSite)
        }
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: nil, etas: [], done: [], now: now))
        let last = LiveETAPublishState(sentAt: now, etas: [eta(1200)], done: [])
        let later = now.addingTimeInterval(90)
        XCTAssertFalse(LiveETAThrottle.shouldPublish(last: last, etas: [eta(600)], done: [other], now: now.addingTimeInterval(59)))   // never twice a minute
        XCTAssertFalse(LiveETAThrottle.shouldPublish(last: last, etas: [eta(1290)], done: [], now: later))       // moved 90 s: not worth it
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: last, etas: [eta(1320)], done: [], now: later))        // moved 2 minutes
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: last, etas: [eta(1200, ahead: 0)], done: [], now: later))   // a stop was finished
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: last, etas: [eta(1200, onSite: true)], done: [], now: later))   // arrived
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: last, etas: [], done: [site], now: later))            // done
        XCTAssertTrue(LiveETAThrottle.shouldPublish(last: last, etas: [eta(1200)], done: [], now: now.addingTimeInterval(300)))   // 5 minutes passed
    }

    // MARK: what is sent

    func testTheUpdateHoldsPageTokensAndTimesOnly() throws {
        var (d, sites, _) = try world()
        d.customers[2].optedOutAt = day                                              // said stop: no page, nothing sent
        let token = { (i: Int) in d.portalLinks.first { $0.siteID == sites[i].id }!.token }
        let arrive = Date(timeIntervalSince1970: 1_800_001_500)
        let etas = [SiteETA(siteID: sites[1].id, arrival: arrive, windowStart: arrive.addingTimeInterval(-300), windowEnd: arrive.addingTimeInterval(300), stopsAhead: 1, onSite: false),
                    SiteETA(siteID: sites[2].id, arrival: arrive, windowStart: arrive, windowEnd: arrive, stopsAhead: 2, onSite: false),
                    SiteETA(siteID: UUID(), arrival: arrive, windowStart: arrive, windowEnd: arrive, stopsAhead: 3, onSite: false)]
        let update = PortalETABuilder.build(data: d, etas: etas, doneSites: [sites[0].id: Date(timeIntervalSince1970: 1_800_000_900)],
                                            source: "  Truck 2  ", timeZone: TimeZone(identifier: "America/Chicago")!)
        XCTAssertEqual(update.source, "Truck 2")
        XCTAssertEqual(update.timeZone, "America/Chicago")
        XCTAssertTrue(update.clear)
        XCTAssertEqual(Set(update.sites.keys), [token(0), token(1)])
        XCTAssertEqual(update.sites[token(1)], PortalSiteETA(arrival: 1_800_001_500_000, windowStart: 1_800_001_200_000, windowEnd: 1_800_001_800_000,
                                                              stopsAhead: 1, onSite: false, doneAt: nil))
        XCTAssertEqual(update.sites[token(0)]?.doneAt, 1_800_000_900_000)
        XCTAssertEqual(PortalETABuilder.build(data: d, etas: [], doneSites: [:], source: " ").source, "Truck")
        let json = String(data: try JSONEncoder().encode(update), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"arrival\":1800001500000"))
        // The same times by site ref, for pages another device of the team published: the app's random site ids, in
        // lowercase, never a name or an address. A client who said stop is still left out.
        XCTAssertEqual(Set(update.refs.map { Array($0.keys) } ?? []), [sites[0].id.uuidString.lowercased(), sites[1].id.uuidString.lowercased()])
        XCTAssertEqual(update.refs?[sites[1].id.uuidString.lowercased()], update.sites[token(1)])
        XCTAssertEqual(update.refs?[sites[0].id.uuidString.lowercased()]?.doneAt, 1_800_000_900_000)
        XCTAssertNil(PortalETABuilder.build(data: d, etas: [], doneSites: [:], source: "x").refs)
        for secret in ["Elm Ave", "Client", sites[0].id.uuidString, sites[2].id.uuidString.lowercased()] { XCTAssertFalse(json.contains(secret), secret) }
    }

    func testACrewPhoneWithoutPageLinksSendsTimesByRefOnly() throws {
        var (d, sites, _) = try world()
        d.portalLinks = []                                                          // the pages were published by the owner's phone
        let arrive = Date(timeIntervalSince1970: 1_800_001_500)
        let update = PortalETABuilder.build(data: d, etas: [SiteETA(siteID: sites[1].id, arrival: arrive, windowStart: arrive, windowEnd: arrive,
                                                                    stopsAhead: 1, onSite: false)], doneSites: [:], source: "Truck 3")
        XCTAssertTrue(update.sites.isEmpty)
        XCTAssertEqual(update.refs?.keys.sorted(), [PortalPage.ref(for: sites[1].id)])
        let json = String(data: try JSONEncoder().encode(update), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"refs\""))
    }
}
