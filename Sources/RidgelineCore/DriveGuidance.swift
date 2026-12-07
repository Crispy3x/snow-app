import Foundation

// In-app turn-by-turn for Drive mode (RidgelineUI/DriveModeView.swift). Apple Maps gives the route and its steps;
// where the driver is on that route, which turn comes next, what to say and when, when to ask for a new route and
// which stop comes next are decided here, so they are tested on Linux with no MapKit.

// MARK: - Maneuvers

/// The arrow shown for a step, guessed from Apple Maps' written instruction ("Turn right onto Main St").
public enum ManeuverKind: String, Equatable, Sendable, CaseIterable {
    case depart, straight, slightLeft, left, sharpLeft, slightRight, right, sharpRight, uTurn, keepLeft, keepRight, merge,
         exitLeft, exitRight, roundabout, arrive

    /// An SF Symbol name for the banner.
    public var symbol: String {
        switch self {
        case .depart: return "location.north.fill"
        case .straight: return "arrow.up"
        case .slightLeft, .keepLeft, .exitLeft: return "arrow.up.left"
        case .left, .sharpLeft: return "arrow.turn.up.left"
        case .slightRight, .keepRight, .exitRight: return "arrow.up.right"
        case .right, .sharpRight: return "arrow.turn.up.right"
        case .uTurn: return "arrow.uturn.left"
        case .merge: return "arrow.triangle.merge"
        case .roundabout: return "arrow.clockwise"
        case .arrive: return "flag.checkered"
        }
    }
}

public enum DriveManeuver {
    /// Reads the instruction's words. An empty instruction is the start of the route.
    public static func kind(for instruction: String) -> ManeuverKind {
        let text = instruction.lowercased()
        let words = text.split { !$0.isLetter && $0 != "-" }.map(String.init)
        func has(_ w: String) -> Bool { words.contains(w) }
        func pair(_ a: String, _ b: String) -> Bool {
            guard words.count > 1 else { return false }
            for i in 0..<(words.count - 1) where words[i] == a && words[i + 1] == b { return true }
            return false
        }
        if words.isEmpty { return .depart }
        if has("arrive") || has("arrived") || has("destination") { return .arrive }
        if has("u-turn") || pair("u", "turn") || has("uturn") { return .uTurn }
        if has("roundabout") || has("rotary") || pair("traffic", "circle") { return .roundabout }
        if has("merge") { return .merge }
        if has("exit") || has("ramp") { return has("left") ? .exitLeft : .exitRight }
        if pair("keep", "left") || (has("fork") && has("left")) { return .keepLeft }
        if pair("keep", "right") || (has("fork") && has("right")) { return .keepRight }
        if pair("sharp", "left") { return .sharpLeft }
        if pair("sharp", "right") { return .sharpRight }
        if pair("slight", "left") || pair("bear", "left") { return .slightLeft }
        if pair("slight", "right") || pair("bear", "right") { return .slightRight }
        if has("left") { return .left }
        if has("right") { return .right }
        if has("head") || pair("proceed", "to") { return .depart }
        return .straight
    }
}

// MARK: - Geometry

public enum DriveGeometry {
    /// Where a point falls on a line: how far it is from the line, and how far along the line its closest point is.
    public struct Projection: Equatable, Sendable {
        public let distanceMeters: Double
        public let alongMeters: Double
        public let segmentIndex: Int
    }

    /// Total length of a line, in metres.
    public static func length(_ line: [Coordinate]) -> Double {
        guard line.count > 1 else { return 0 }
        var total = 0.0
        for i in 1..<line.count { total += Geo.distanceMeters(line[i - 1], line[i]) }
        return total
    }

    /// The closest point on the line to `point`. Nil for an empty line.
    /// Each segment is measured on a flat map centred on the point, which is accurate to well under a metre at the
    /// distances that matter here (a driver is never more than a few hundred metres off the line before a new route).
    public static func project(_ point: Coordinate, onto line: [Coordinate]) -> Projection? {
        guard let first = line.first else { return nil }
        if line.count == 1 {
            return Projection(distanceMeters: Geo.distanceMeters(point, first), alongMeters: 0, segmentIndex: 0)
        }
        let r = 6_371_000.0
        let cosLat = cos(point.latitude * .pi / 180)
        func xy(_ c: Coordinate) -> (Double, Double) {
            ((c.longitude - point.longitude) * .pi / 180 * r * cosLat, (c.latitude - point.latitude) * .pi / 180 * r)
        }
        var best: Projection?
        var walked = 0.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let segment = Geo.distanceMeters(a, b)
            let (ax, ay) = xy(a), (bx, by) = xy(b)
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? min(max(-(ax * dx + ay * dy) / len2, 0), 1) : 0
            let cx = ax + t * dx, cy = ay + t * dy
            let d = (cx * cx + cy * cy).squareRoot()
            if best == nil || d < best!.distanceMeters {
                best = Projection(distanceMeters: d, alongMeters: walked + t * segment, segmentIndex: i - 1)
            }
            walked += segment
        }
        return best
    }

    /// Metres from the point to the nearest part of the line. Infinity for an empty line.
    public static func distanceToPolyline(_ point: Coordinate, _ line: [Coordinate]) -> Double {
        project(point, onto: line)?.distanceMeters ?? .infinity
    }
}

// MARK: - The route being driven

/// One instruction of a route, with the stretch of road it covers. The maneuver happens at its first point.
public struct GuidanceStep: Equatable, Sendable {
    public var instruction: String
    public var distanceMeters: Double
    public var points: [Coordinate]

    public init(instruction: String, distanceMeters: Double, points: [Coordinate]) {
        self.instruction = instruction
        self.distanceMeters = distanceMeters
        self.points = points
    }

    public var maneuver: ManeuverKind { DriveManeuver.kind(for: instruction) }
    /// True for a step with nothing to say (Apple Maps' first step, at the start).
    public var isSilent: Bool { instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Where the driver is on the route right now.
public struct GuidanceProgress: Equatable, Sendable {
    /// The step whose maneuver comes next.
    public let stepIndex: Int
    public let distanceToManeuverMeters: Double
    public let remainingMeters: Double
    public let offRouteMeters: Double
    public let alongMeters: Double
}

/// A route from Apple Maps (or a stand-in), joined into one line.
public struct GuidanceRoute: Equatable, Sendable {
    public let steps: [GuidanceStep]
    /// Every step's points end to end.
    public let line: [Coordinate]
    /// How far along `line` each step's maneuver is.
    public let maneuverAlong: [Double]
    public let lengthMeters: Double
    /// Apple Maps' drive time for the whole route.
    public let expectedSeconds: Double

    public init(steps: [GuidanceStep], expectedSeconds: Double) {
        var line: [Coordinate] = []
        var along: [Double] = []
        var total = 0.0
        func add(_ p: Coordinate) {
            if let last = line.last {
                if last == p { return }
                total += Geo.distanceMeters(last, p)
            }
            line.append(p)
        }
        for step in steps {
            if let first = step.points.first { add(first) }
            along.append(total)
            for p in step.points.dropFirst() { add(p) }
        }
        self.steps = steps
        self.line = line
        self.maneuverAlong = along
        self.lengthMeters = total
        self.expectedSeconds = max(expectedSeconds, 0)
    }

    /// A straight line, for when Apple Maps gives no route.
    public static func straight(from origin: Coordinate, to destination: Coordinate, name: String,
                                provider: DriveTimeProvider = HaversineDriveTime()) -> GuidanceRoute {
        let meters = Geo.distanceMeters(origin, destination)
        return GuidanceRoute(steps: [GuidanceStep(instruction: "", distanceMeters: 0, points: [origin]),
                                     GuidanceStep(instruction: "Drive to \(name)", distanceMeters: meters, points: [origin, destination]),
                                     GuidanceStep(instruction: "Arrive at \(name)", distanceMeters: 0, points: [destination])],
                             expectedSeconds: provider.seconds(from: origin, to: destination))
    }

    /// Where `position` is on the route. Steps never go backwards: a maneuver counts as passed once the driver is
    /// `passedMeters` beyond it, and steps with nothing to say are skipped. Past the last maneuver, the last step.
    public func progress(at position: Coordinate, currentStep: Int = 0, passedMeters: Double = 15) -> GuidanceProgress? {
        guard !steps.isEmpty, let p = DriveGeometry.project(position, onto: line) else { return nil }
        let along = p.alongMeters
        var index = steps.count - 1
        var k = min(max(currentStep, 0), steps.count - 1)
        while k < steps.count {
            if !steps[k].isSilent && maneuverAlong[k] > along - passedMeters {
                index = k
                break
            }
            k += 1
        }
        let remaining = max(lengthMeters - along, 0)
        let toManeuver = index == steps.count - 1 && maneuverAlong[index] <= along - passedMeters
            ? remaining : max(maneuverAlong[index] - along, 0)
        return GuidanceProgress(stepIndex: index, distanceToManeuverMeters: toManeuver, remainingMeters: remaining,
                                offRouteMeters: p.distanceMeters, alongMeters: along)
    }

    /// Drive time left, scaled from Apple Maps' time by the distance left.
    public func remainingSeconds(_ progress: GuidanceProgress) -> Double {
        guard lengthMeters > 0 else { return 0 }
        return expectedSeconds * min(max(progress.remainingMeters / lengthMeters, 0), 1)
    }
}

// MARK: - Spoken guidance

/// When an instruction is read out: about 500 m before the turn, about 150 m before, and at the turn.
public enum AnnouncementStage: Int, Comparable, Sendable, CaseIterable {
    case early = 0, prepare, now

    public var thresholdMeters: Double {
        switch self {
        case .early: return 500
        case .prepare: return 150
        case .now: return 40
        }
    }

    public static func < (a: AnnouncementStage, b: AnnouncementStage) -> Bool { a.rawValue < b.rawValue }
}

/// Remembers what was said for each step, so each stage is said once and never after a closer one.
public struct AnnouncementTracker: Equatable, Sendable {
    private var spoken: [Int: AnnouncementStage] = [:]

    public init() {}

    /// The stage to say now for this step at this distance, or nil when there is nothing new to say.
    public mutating func due(stepIndex: Int, distanceMeters: Double) -> AnnouncementStage? {
        guard distanceMeters.isFinite, distanceMeters >= 0 else { return nil }
        guard let stage = AnnouncementStage.allCases.reversed().first(where: { distanceMeters <= $0.thresholdMeters }) else { return nil }
        if let last = spoken[stepIndex], last >= stage { return nil }
        spoken[stepIndex] = stage
        return stage
    }

    /// A new route: its steps are new.
    public mutating func reset() { spoken = [:] }
}

// MARK: - Leaving the route

/// Asks for a new route when the driver has been more than `thresholdMeters` off the line for `sustainSeconds`,
/// and never more often than every `minIntervalSeconds`. Fixes worse than `maxAccuracyMeters` say nothing either way.
public struct OffRouteMonitor: Equatable, Sendable {
    public var thresholdMeters: Double
    public var sustainSeconds: Double
    public var minIntervalSeconds: Double
    public var maxAccuracyMeters: Double
    public private(set) var offSince: Date?
    public private(set) var lastRouteAt: Date?

    public init(thresholdMeters: Double = 60, sustainSeconds: Double = 10, minIntervalSeconds: Double = 15, maxAccuracyMeters: Double = 50) {
        self.thresholdMeters = thresholdMeters
        self.sustainSeconds = sustainSeconds
        self.minIntervalSeconds = minIntervalSeconds
        self.maxAccuracyMeters = maxAccuracyMeters
    }

    /// True when a new route should be asked for now. Saying true counts as asking.
    public mutating func shouldReroute(offRouteMeters: Double, accuracyMeters: Double, at now: Date) -> Bool {
        guard accuracyMeters >= 0, accuracyMeters <= maxAccuracyMeters else { return false }
        guard offRouteMeters > thresholdMeters else {
            offSince = nil
            return false
        }
        let since = offSince ?? now
        offSince = since
        guard now.timeIntervalSince(since) >= sustainSeconds else { return false }
        if let last = lastRouteAt, now.timeIntervalSince(last) < minIntervalSeconds { return false }
        lastRouteAt = now
        offSince = nil
        return true
    }

    /// A route was asked for for another reason (the start, the next stop).
    public mutating func routeRequested(at now: Date) {
        lastRouteAt = now
        offSince = nil
    }
}

// MARK: - Stops

/// The order the stops are driven in, and what happened to each: done, skipped for now, or still to do.
public struct DriveStopQueue: Equatable, Sendable {
    public private(set) var order: [UUID]
    /// In the order they were finished.
    public private(set) var done: [UUID] = []
    /// In the order they were skipped. They stay open and can be driven to at the end.
    public private(set) var skipped: [UUID] = []

    public init(order: [UUID], done: [UUID] = []) {
        var seen = Set<UUID>()
        self.order = order.filter { seen.insert($0).inserted }
        self.done = done.filter { seen.contains($0) }
    }

    public var count: Int { order.count }
    /// The stop being driven to (or worked on): the first in order not done and not skipped.
    public var current: UUID? { order.first { !done.contains($0) && !skipped.contains($0) } }
    /// The current stop and the ones after it, still to do.
    public var upcoming: [UUID] { order.filter { !done.contains($0) && !skipped.contains($0) } }
    public var isFinished: Bool { current == nil }

    /// "Stop 3 of 14": the stop's place in the day's order.
    public func number(of id: UUID) -> Int? { order.firstIndex(of: id).map { $0 + 1 } }

    public mutating func markDone(_ id: UUID) {
        guard order.contains(id), !done.contains(id) else { return }
        done.append(id)
        skipped.removeAll { $0 == id }
    }

    public mutating func skip(_ id: UUID) {
        guard order.contains(id), !done.contains(id), !skipped.contains(id) else { return }
        skipped.append(id)
    }

    /// Puts the skipped stops back on the route, in the day's order.
    public mutating func revisitSkipped() { skipped = [] }
}

// MARK: - Arrival and text

public enum DriveGuidance {
    /// The same circle as automatic check-in.
    public static var arrivalRadiusMeters: Double { CheckInRules().arriveRadiusMeters }

    /// At the stop: within the check-in circle on a fix good enough to trust.
    public static func hasArrived(at position: Coordinate, accuracyMeters: Double, stop: Coordinate,
                                  radiusMeters: Double = DriveGuidance.arrivalRadiusMeters) -> Bool {
        guard accuracyMeters >= 0, accuracyMeters < CheckInRules().maxAccuracyMeters else { return false }
        return Geo.distanceMeters(position, stop) <= radiusMeters
    }
}

public enum DriveText {
    /// "500 ft", "0.3 mi", "12 mi"; or "150 m", "1.2 km".
    public static func distance(_ meters: Double, metric: Bool) -> String {
        let m = max(meters, 0)
        if metric {
            if m < 100 { return "\(Int((m / 10).rounded()) * 10) m" }
            if m < 1000 { return "\(Int((m / 50).rounded()) * 50) m" }
            let km = m / 1000
            return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
        }
        let miles = m / 1609.344
        if miles < 0.1 {
            let feet = m * 3.28084
            return "\(max(Int((feet / 50).rounded()) * 50, 50)) ft"
        }
        return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
    }

    /// The same distance in words for the voice: "500 feet", "0.3 miles".
    public static func spokenDistance(_ meters: Double, metric: Bool) -> String {
        let short = distance(meters, metric: metric)
        let parts = short.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return short }
        let unit: String
        switch parts[1] {
        case "ft": unit = "feet"
        case "mi": unit = parts[0] == "1.0" || parts[0] == "1" ? "mile" : "miles"
        case "m": unit = "metres"
        case "km": unit = parts[0] == "1.0" || parts[0] == "1" ? "kilometre" : "kilometres"
        default: unit = parts[1]
        }
        return "\(parts[0]) \(unit)"
    }

    /// What the voice says: "In 500 feet, turn right onto Main St", or at the turn just "Turn right onto Main St".
    public static func announcement(instruction: String, distanceMeters: Double, stage: AnnouncementStage, metric: Bool) -> String {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if stage == .now { return text }
        let lowered = text.prefix(1).lowercased() + text.dropFirst()
        return "In \(spokenDistance(distanceMeters, metric: metric)), \(lowered)"
    }

    /// "12 min", "1 h 5 min". Never "0 min".
    public static func duration(_ seconds: Double) -> String {
        let minutes = max(1, Int((max(seconds, 0) / 60).rounded()))
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// The end-of-route line: "12 stops done, 1 skipped, 3 h 5 min".
    public static func summary(done: Int, skipped: Int, elapsedSeconds: Double) -> String {
        var parts = ["\(done) \(done == 1 ? "stop" : "stops") done"]
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if elapsedSeconds >= 60 { parts.append(duration(elapsedSeconds)) }
        return parts.joined(separator: ", ")
    }
}
