import XCTest
@testable import RidgelineCore

final class DriveGuidanceTests: XCTestCase {
    let base = Coordinate(latitude: 44.9778, longitude: -93.2650)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func north(_ c: Coordinate, _ meters: Double) -> Coordinate {
        Coordinate(latitude: c.latitude + meters / 111_320, longitude: c.longitude)
    }
    func east(_ c: Coordinate, _ meters: Double) -> Coordinate {
        Coordinate(latitude: c.latitude, longitude: c.longitude + meters / (111_320 * cos(c.latitude * .pi / 180)))
    }

    /// 400 m north, turn right, 300 m east, arrive.
    func lRoute() -> GuidanceRoute {
        let corner = north(base, 400)
        let end = east(corner, 300)
        return GuidanceRoute(steps: [
            GuidanceStep(instruction: "", distanceMeters: 0, points: [base]),
            GuidanceStep(instruction: "Head north on Summit Ave", distanceMeters: 400, points: [base, corner]),
            GuidanceStep(instruction: "Turn right onto Juniper Ln", distanceMeters: 300, points: [corner, end]),
            GuidanceStep(instruction: "Arrive at 18 Juniper Ln", distanceMeters: 0, points: [end]),
        ], expectedSeconds: 140)
    }

    // MARK: maneuvers

    func testManeuverFromInstructionText() {
        let cases: [(String, ManeuverKind)] = [
            ("", .depart),
            ("Turn right onto Main St", .right),
            ("Turn left onto Wright St", .left),
            ("Continue onto Wright St", .straight),
            ("Head north on Summit Ave", .depart),
            ("Make a U-turn", .uTurn),
            ("Make a U turn at Elm St", .uTurn),
            ("At the roundabout, take the second exit", .roundabout),
            ("Take exit 12 toward Downtown", .exitRight),
            ("Take the ramp on the left toward I-94 W", .exitLeft),
            ("Merge onto I-94 W", .merge),
            ("Keep left at the fork", .keepLeft),
            ("Keep right to stay on MN-55", .keepRight),
            ("Slight left onto Lake St", .slightLeft),
            ("Bear right onto Pine St", .slightRight),
            ("Sharp left onto Oak Ave", .sharpLeft),
            ("Sharp right", .sharpRight),
            ("Arrive at 18 Juniper Ln", .arrive),
            ("The destination is on your left", .arrive),
        ]
        for (text, kind) in cases { XCTAssertEqual(DriveManeuver.kind(for: text), kind, text) }
        XCTAssertEqual(ManeuverKind.right.symbol, "arrow.turn.up.right")
        XCTAssertEqual(ManeuverKind.arrive.symbol, "flag.checkered")
        XCTAssertTrue(ManeuverKind.allCases.allSatisfy { !$0.symbol.isEmpty })
    }

    // MARK: geometry

    func testDistanceToPolyline() {
        let line = [base, north(base, 400)]
        XCTAssertEqual(DriveGeometry.distanceToPolyline(east(north(base, 200), 50), line), 50, accuracy: 0.5)
        // Past the end: distance to the end point.
        XCTAssertEqual(DriveGeometry.distanceToPolyline(north(base, 430), line), 30, accuracy: 0.5)
        XCTAssertEqual(DriveGeometry.distanceToPolyline(base, []), .infinity)
        XCTAssertEqual(DriveGeometry.distanceToPolyline(east(base, 20), [base]), 20, accuracy: 0.5)
        let p = DriveGeometry.project(east(north(base, 250), 10), onto: line)
        XCTAssertEqual(p?.alongMeters ?? 0, 250, accuracy: 0.5)
        XCTAssertEqual(DriveGeometry.length(line), 400, accuracy: 0.5)
    }

    func testRouteJoinsStepsIntoOneLine() {
        let r = lRoute()
        XCTAssertEqual(r.line.count, 3)
        XCTAssertEqual(r.lengthMeters, 700, accuracy: 1)
        XCTAssertEqual(r.maneuverAlong[2], 400, accuracy: 1)
        XCTAssertEqual(r.maneuverAlong[3], 700, accuracy: 1)
    }

    // MARK: steps

    func testStepAdvancesAsTheDriverPassesTurns() {
        let r = lRoute()
        // At the start the silent first step is skipped; the "head north" step is passed after 15 m.
        let p0 = r.progress(at: north(base, 50))!
        XCTAssertEqual(p0.stepIndex, 2)
        XCTAssertEqual(p0.distanceToManeuverMeters, 350, accuracy: 1)
        XCTAssertEqual(p0.remainingMeters, 650, accuracy: 1)
        XCTAssertEqual(p0.offRouteMeters, 0, accuracy: 0.5)
        // Just before the turn it is still the turn.
        XCTAssertEqual(r.progress(at: north(base, 395), currentStep: p0.stepIndex)!.stepIndex, 2)
        // Past the turn: arrive.
        let p1 = r.progress(at: east(north(base, 400), 40), currentStep: 2)!
        XCTAssertEqual(p1.stepIndex, 3)
        XCTAssertEqual(p1.distanceToManeuverMeters, 260, accuracy: 1)
        XCTAssertEqual(r.remainingSeconds(p1), 140 * 260 / 700, accuracy: 1)
        // Steps never go back, even if the position jumps back.
        XCTAssertEqual(r.progress(at: north(base, 100), currentStep: 3)!.stepIndex, 3)
    }

    func testStraightLineFallback() {
        let end = north(base, 1000)
        let r = GuidanceRoute.straight(from: base, to: end, name: "Shop")
        XCTAssertEqual(r.lengthMeters, 1000, accuracy: 5)
        XCTAssertGreaterThan(r.expectedSeconds, 0)
        XCTAssertEqual(r.progress(at: north(base, 100))!.stepIndex, 2)
        XCTAssertEqual(r.steps[2].maneuver, .arrive)
    }

    // MARK: announcements

    func testAnnouncementsAtFiveHundredOneFiftyAndTheTurn() {
        var t = AnnouncementTracker()
        XCTAssertNil(t.due(stepIndex: 1, distanceMeters: 900))
        XCTAssertEqual(t.due(stepIndex: 1, distanceMeters: 480), .early)
        XCTAssertNil(t.due(stepIndex: 1, distanceMeters: 400))
        XCTAssertEqual(t.due(stepIndex: 1, distanceMeters: 140), .prepare)
        XCTAssertNil(t.due(stepIndex: 1, distanceMeters: 120))
        XCTAssertEqual(t.due(stepIndex: 1, distanceMeters: 30), .now)
        XCTAssertNil(t.due(stepIndex: 1, distanceMeters: 5))
        // A short step goes straight to the closer stage, and never back to a farther one.
        XCTAssertEqual(t.due(stepIndex: 2, distanceMeters: 100), .prepare)
        XCTAssertNil(t.due(stepIndex: 2, distanceMeters: 300))
        XCTAssertNil(t.due(stepIndex: 3, distanceMeters: -1))
        t.reset()
        XCTAssertEqual(t.due(stepIndex: 1, distanceMeters: 30), .now)
    }

    func testSpokenText() {
        XCTAssertEqual(DriveText.announcement(instruction: "Turn right onto Main St", distanceMeters: 152, stage: .early, metric: false),
                       "In 500 feet, turn right onto Main St")
        XCTAssertEqual(DriveText.announcement(instruction: "Turn right onto Main St", distanceMeters: 20, stage: .now, metric: false),
                       "Turn right onto Main St")
        XCTAssertEqual(DriveText.announcement(instruction: "Turn left", distanceMeters: 500, stage: .early, metric: true), "In 500 metres, turn left")
        XCTAssertEqual(DriveText.announcement(instruction: "  ", distanceMeters: 500, stage: .early, metric: true), "")
        XCTAssertEqual(DriveText.spokenDistance(1609.344, metric: false), "1.0 mile")
    }

    func testDistanceAndDurationText() {
        XCTAssertEqual(DriveText.distance(152, metric: false), "500 ft")
        XCTAssertEqual(DriveText.distance(5, metric: false), "50 ft")
        XCTAssertEqual(DriveText.distance(483, metric: false), "0.3 mi")
        XCTAssertEqual(DriveText.distance(32_000, metric: false), "20 mi")
        XCTAssertEqual(DriveText.distance(47, metric: true), "50 m")
        XCTAssertEqual(DriveText.distance(430, metric: true), "450 m")
        XCTAssertEqual(DriveText.distance(1_240, metric: true), "1.2 km")
        XCTAssertEqual(DriveText.duration(10), "1 min")
        XCTAssertEqual(DriveText.duration(12 * 60), "12 min")
        XCTAssertEqual(DriveText.duration(65 * 60), "1 h 5 min")
        XCTAssertEqual(DriveText.duration(120 * 60), "2 h")
        XCTAssertEqual(DriveText.summary(done: 12, skipped: 1, elapsedSeconds: 185 * 60), "12 stops done, 1 skipped, 3 h 5 min")
        XCTAssertEqual(DriveText.summary(done: 1, skipped: 0, elapsedSeconds: 10), "1 stop done")
    }

    // MARK: off route

    func testRerouteAfterTenSecondsOffAndAtMostEveryFifteen() {
        var m = OffRouteMonitor()
        m.routeRequested(at: now)
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 30, accuracyMeters: 10, at: now.addingTimeInterval(20)))
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 80, accuracyMeters: 10, at: now.addingTimeInterval(21)))
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 90, accuracyMeters: 10, at: now.addingTimeInterval(26)))
        XCTAssertTrue(m.shouldReroute(offRouteMeters: 90, accuracyMeters: 10, at: now.addingTimeInterval(31)))
        // Still off with the new route: not again for 15 seconds.
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 90, accuracyMeters: 10, at: now.addingTimeInterval(36)))
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 90, accuracyMeters: 10, at: now.addingTimeInterval(42)))
        XCTAssertTrue(m.shouldReroute(offRouteMeters: 90, accuracyMeters: 10, at: now.addingTimeInterval(47)))
    }

    func testBackOnRouteOrPoorFixDoesNotReroute() {
        var m = OffRouteMonitor()
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 80, accuracyMeters: 10, at: now))
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 20, accuracyMeters: 10, at: now.addingTimeInterval(5)))   // back on: clock clears
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 80, accuracyMeters: 10, at: now.addingTimeInterval(8)))
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 80, accuracyMeters: 10, at: now.addingTimeInterval(14)))
        // A poor fix is ignored: it neither reroutes nor clears the clock.
        XCTAssertFalse(m.shouldReroute(offRouteMeters: 300, accuracyMeters: 120, at: now.addingTimeInterval(16)))
        XCTAssertNotNil(m.offSince)
        XCTAssertTrue(m.shouldReroute(offRouteMeters: 80, accuracyMeters: 10, at: now.addingTimeInterval(18)))
    }

    // MARK: stops

    func testStopQueueDoneSkipAndRevisit() {
        let a = UUID(), b = UUID(), c = UUID()
        var q = DriveStopQueue(order: [a, b, a, c])
        XCTAssertEqual(q.count, 3)
        XCTAssertEqual(q.current, a)
        XCTAssertEqual(q.number(of: c), 3)
        q.skip(a)
        XCTAssertEqual(q.current, b)
        XCTAssertEqual(q.upcoming, [b, c])
        q.markDone(b)
        q.markDone(b)
        XCTAssertEqual(q.done, [b])
        XCTAssertEqual(q.current, c)
        q.markDone(c)
        XCTAssertTrue(q.isFinished)
        XCTAssertEqual(q.skipped, [a])
        q.revisitSkipped()
        XCTAssertEqual(q.current, a)
        q.skip(b)   // done stays done
        XCTAssertEqual(q.skipped, [])
        q.markDone(a)
        XCTAssertTrue(q.isFinished)
        XCTAssertEqual(q.done, [b, c, a])
        q.skip(UUID())
        XCTAssertEqual(q.skipped, [])
    }

    func testStopQueueStartsWithStopsAlreadyDone() {
        let a = UUID(), b = UUID()
        let q = DriveStopQueue(order: [a, b], done: [a, UUID()])
        XCTAssertEqual(q.done, [a])
        XCTAssertEqual(q.current, b)
    }

    func testArrivalUsesTheCheckInCircle() {
        let stop = north(base, 300)
        XCTAssertEqual(DriveGuidance.arrivalRadiusMeters, CheckInRules().arriveRadiusMeters)
        XCTAssertTrue(DriveGuidance.hasArrived(at: north(base, 250), accuracyMeters: 10, stop: stop))
        XCTAssertFalse(DriveGuidance.hasArrived(at: north(base, 200), accuracyMeters: 10, stop: stop))
        XCTAssertFalse(DriveGuidance.hasArrived(at: stop, accuracyMeters: 80, stop: stop))
        XCTAssertFalse(DriveGuidance.hasArrived(at: stop, accuracyMeters: -1, stop: stop))
    }
}
