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

// MARK: - The route being run

/// One day's route while the crew drives it: the stops in the order they are driven, what happened at each (arrived,
/// done, skipped and why), the photos and note waiting to go on the visit, and when the route started and ended.
/// The app saves it on the phone after every change, so leaving the app or a restart picks the route up again, and
/// a route left from another day can always be resumed or ended. Visits themselves go in the visit log as usual.
public struct RouteRun: Codable, Equatable, Sendable {
    public enum StopState: String, Codable, Sendable {
        case pending, arrived, done, skipped
    }

    public struct Stop: Codable, Equatable, Identifiable, Sendable {
        /// The job id, or the one-off stop's id (the same id the route planner uses).
        public let id: UUID
        public var jobID: UUID?
        public var siteID: UUID?
        public var customerID: UUID?
        /// The client's name, or the street for a one-off stop.
        public var title: String
        public var address: String
        public var coordinate: Coordinate
        public var state: StopState = .pending
        public var arrivedAt: Date?
        public var finishedAt: Date?
        public var skipReason: String?
        /// Photos and the visit note taken at the stop, saved on the visit when it is completed.
        public var beforePhotos: [PhotoRef] = []
        public var afterPhotos: [PhotoRef] = []
        public var visitNote: String = ""
        /// The visit logged when the stop was completed (or skipped with a record).
        public var visitID: UUID?
        // Field flow (FieldVisit.swift). Optional, so a route saved on the phone by an older version still opens.
        /// How the crew checked in: the phone's GPS, or by hand.
        public var checkInMethod: VisitCheckMethod?
        /// Where the phone was at check-in.
        public var arrivalPoint: VisitGPSPoint?
        /// When the GPS saw the truck leave the stop before Done or Failed was tapped (automatic check-out).
        public var leftAt: Date?
        /// Services checked so far; nil means the property's list as it is (all checked).
        public var servicesDone: [String]?
        /// Materials entered so far; nil means none entered.
        public var materials: [VisitMaterialEntry]?
        /// The crew at this stop; nil means the lead and whoever rides with them.
        public var crew: [String]?
        /// Snow depth entered at this stop.
        public var depthInches: Double?

        public init(id: UUID, jobID: UUID? = nil, siteID: UUID? = nil, customerID: UUID? = nil, title: String, address: String,
                    coordinate: Coordinate) {
            self.id = id
            self.jobID = jobID
            self.siteID = siteID
            self.customerID = customerID
            self.title = title
            self.address = address
            self.coordinate = coordinate
        }

        public var isOpen: Bool { state == .pending || state == .arrived }
        public var photoCount: Int { beforePhotos.count + afterPhotos.count }
    }

    public var id: UUID
    /// The route's day, like "2027-01-15" (see `Job.dayKey`), and the start of that day.
    public private(set) var day: String
    public private(set) var date: Date
    public private(set) var stops: [Stop]
    /// A stop the driver picked from the list to go to next.
    public private(set) var focusID: UUID?
    public private(set) var startedAt: Date
    public private(set) var lastActiveAt: Date
    public private(set) var endedAt: Date?
    public private(set) var meters: Double = 0
    /// Property notes (gate codes, standing instructions) saved while driving.
    public private(set) var propertyNotesSaved: Int = 0
    /// Set when the run is a saved route ("Crew 1", SavedRoutes.swift) rather than the day's planned stops: resuming it
    /// keeps its own stops and never adds the day's other jobs.
    public var savedRouteID: UUID?
    public var savedRouteName: String?
    /// Breaks the crew actually took (Start break / End break in Drive mode). Optional for routes saved before.
    public private(set) var breaksTaken: [RouteRunBreak]?
    /// A storm route (StormDispatch.swift): the office's stop order revision this run was last lined up with, so a
    /// new order from the office is picked up once and the driver's own moves after that are kept. Nil otherwise.
    public var stormOrderRevision: Int?

    /// A route hidden this long is offered to resume or end instead of opening by itself.
    public static let staleAfterSeconds: Double = 12 * 3600

    public init(id: UUID = UUID(), date: Date, stops: [Stop], now: Date, calendar: Calendar = .current) {
        var seen = Set<UUID>()
        self.id = id
        self.day = Job.dayKey(date, calendar: calendar)
        self.date = calendar.startOfDay(for: date)
        self.stops = stops.filter { seen.insert($0.id).inserted }
        self.startedAt = now
        self.lastActiveAt = now
    }

    public var count: Int { stops.count }
    public var isEnded: Bool { endedAt != nil }
    /// Every stop done or skipped.
    public var isFinished: Bool { !stops.contains { $0.isOpen } }
    public var openStops: [Stop] { stops.filter(\.isOpen) }

    /// The stop being driven to or worked on: the one picked from the list, else the one the crew is at, else the
    /// first still to do. Nil when the route is finished or ended.
    public var current: Stop? {
        guard !isEnded else { return nil }
        if let f = focusID, let s = stop(f), s.isOpen { return s }
        return stops.first { $0.state == .arrived } ?? stops.first { $0.state == .pending }
    }

    public func stop(_ id: UUID) -> Stop? { stops.first { $0.id == id } }
    /// "Stop 3 of 12": the stop's place in the drive order.
    public func number(of id: UUID) -> Int? { stops.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// Older than `staleAfterSeconds` without a change, or from another day.
    public func isStale(now: Date, calendar: Calendar = .current) -> Bool {
        !isEnded && (day != Job.dayKey(now, calendar: calendar) || now.timeIntervalSince(lastActiveAt) > Self.staleAfterSeconds)
    }

    private mutating func change(_ id: UUID, at now: Date, _ edit: (inout Stop) -> Void) {
        guard !isEnded, let i = stops.firstIndex(where: { $0.id == id }) else { return }
        edit(&stops[i])
        lastActiveAt = max(lastActiveAt, now)
    }

    /// Checks in at the stop. `method` says how (GPS or by hand) and `point` is where the phone was.
    public mutating func arrive(_ id: UUID, at now: Date, method: VisitCheckMethod? = nil, point: VisitGPSPoint? = nil) {
        guard stop(id)?.state == .pending else { return }
        change(id, at: now) { s in
            s.state = .arrived
            s.arrivedAt = now
            s.checkInMethod = method
            s.arrivalPoint = point
            s.leftAt = nil
        }
        if !isEnded { focusID = id }
    }

    /// The GPS saw the truck leave a stop it checked in at, before Done or Failed: that is when the crew left.
    public mutating func markLeft(_ id: UUID, at time: Date) {
        guard let s = stop(id), s.state == .arrived, s.leftAt == nil else { return }
        change(id, at: time) { s in s.leftAt = max(time, s.arrivedAt ?? time) }
    }

    /// Saves what the crew entered at the stop so far (services, materials, crew, snow depth). Nil leaves a field as it is.
    public mutating func setFieldDrafts(_ id: UUID, services: [String]? = nil, materials: [VisitMaterialEntry]? = nil,
                                        crew: [String]? = nil, depthInches: Double? = nil, at now: Date) {
        change(id, at: now) { s in
            if let services { s.servicesDone = services }
            if let materials { s.materials = materials }
            if let crew { s.crew = crew }
            if let depthInches { s.depthInches = max(depthInches.isFinite ? depthInches : 0, 0) }
        }
    }

    /// The snow depth entered at the most recent stop that has one: the next stop starts from it.
    public var lastDepthInches: Double? {
        stops.filter { $0.depthInches != nil }
            .max { ($0.finishedAt ?? $0.arrivedAt ?? .distantPast) < ($1.finishedAt ?? $1.arrivedAt ?? .distantPast) }?.depthInches
    }

    // MARK: breaks

    /// When the break in progress started, or nil.
    public var onBreakSince: Date? { breaksTaken?.last.flatMap { $0.end == nil ? $0.start : nil } }

    /// Starts a break. False when the route ended or a break is already going.
    @discardableResult
    public mutating func startBreak(at now: Date) -> Bool {
        guard !isEnded, onBreakSince == nil else { return false }
        breaksTaken = (breaksTaken ?? []) + [RouteRunBreak(start: now)]
        lastActiveAt = max(lastActiveAt, now)
        return true
    }

    /// Ends the break in progress. False when there is none.
    @discardableResult
    public mutating func endBreak(at now: Date) -> Bool {
        guard var all = breaksTaken, let last = all.last, last.end == nil else { return false }
        all[all.count - 1].end = max(now, last.start)
        breaksTaken = all
        lastActiveAt = max(lastActiveAt, now)
        return true
    }

    /// Time spent on breaks so far, counting the one going on now.
    public func breakSecondsTaken(now: Date) -> Double {
        (breaksTaken ?? []).reduce(0) { $0 + max(($1.end ?? now).timeIntervalSince($1.start), 0) }
    }

    /// Break minutes still ahead, for the finish time. On a break now: what is left of the planned length. After a
    /// break was taken: none. Before any: the planned break while its window has not passed (or before the hours it
    /// comes after), as the planner counts it.
    public func breakMinutesLeft(rule: RouteBreak?, now: Date, calendar: Calendar = .current) -> Int {
        guard let rule, rule.minutes > 0, !isEnded else { return 0 }
        if let since = onBreakSince {
            let left = Double(rule.minutes) * 60 - now.timeIntervalSince(since)
            return max(Int((left / 60).rounded(.up)), 0)
        }
        if !(breaksTaken ?? []).isEmpty { return 0 }
        if let w = rule.window {
            let p = calendar.dateComponents([.hour, .minute], from: now)
            return (p.hour ?? 0) * 60 + (p.minute ?? 0) < w.upperBound ? rule.minutes : 0
        }
        return now.timeIntervalSince(startedAt) < rule.afterHours * 3600 ? rule.minutes : 0
    }

    public mutating func complete(_ id: UUID, at now: Date, visitID: UUID? = nil) {
        guard let s = stop(id), s.state != .done else { return }
        change(id, at: now) { s in
            s.state = .done
            if s.arrivedAt == nil { s.arrivedAt = now }
            s.finishedAt = now
            s.skipReason = nil
            if let visitID { s.visitID = visitID }
        }
        if focusID == id { focusID = nil }
    }

    public mutating func skip(_ id: UUID, reason: String, at now: Date, visitID: UUID? = nil) {
        guard let s = stop(id), s.isOpen else { return }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        change(id, at: now) { s in
            s.state = .skipped
            s.skipReason = why.isEmpty ? "Skipped" : String(why.prefix(200))
            s.finishedAt = now
            if let visitID { s.visitID = visitID }
        }
        if focusID == id { focusID = nil }
    }

    /// Go to this stop next. A skipped stop comes back on the route; a done stop stays done.
    public mutating func jump(to id: UUID, at now: Date) {
        guard !isEnded, let s = stop(id), s.state != .done else { return }
        if s.state == .skipped {
            change(id, at: now) { s in
                s.state = .pending
                s.skipReason = nil
                s.finishedAt = nil
            }
        }
        focusID = id
        lastActiveAt = max(lastActiveAt, now)
    }

    /// Puts a skipped stop back on the route as still to do, without making it the next stop (the office released it).
    public mutating func reopen(_ id: UUID, at now: Date) {
        guard let s = stop(id), s.state == .skipped else { return }
        change(id, at: now) { s in
            s.state = .pending
            s.skipReason = nil
            s.finishedAt = nil
        }
    }

    /// Moves a stop to another place in the drive order.
    public mutating func move(_ id: UUID, to index: Int, at now: Date) {
        guard !isEnded, let from = stops.firstIndex(where: { $0.id == id }) else { return }
        let s = stops.remove(at: from)
        stops.insert(s, at: min(max(index, 0), stops.count))
        lastActiveAt = max(lastActiveAt, now)
    }

    /// Puts every skipped stop back on the route, in the drive order.
    public mutating func revisitSkipped(at now: Date) {
        for s in stops where s.state == .skipped { jump(to: s.id, at: now) }
        focusID = nil
    }

    /// Saves the photos and note waiting to go on the stop's visit.
    public mutating func setDrafts(_ id: UUID, before: [PhotoRef], after: [PhotoRef], note: String, at now: Date) {
        change(id, at: now) { s in
            s.beforePhotos = before
            s.afterPhotos = after
            s.visitNote = note
        }
    }

    public mutating func notePropertyNoteSaved(at now: Date) {
        guard !isEnded else { return }
        propertyNotesSaved += 1
        lastActiveAt = max(lastActiveAt, now)
    }

    /// Distance driven, from the phone's positions.
    public mutating func addDistance(_ meters: Double) {
        guard !isEnded, meters.isFinite, meters > 0 else { return }
        self.meters += meters
    }

    /// Stops added to the day after the route started go on the end, still to do.
    public mutating func addNewStops(_ more: [Stop], at now: Date) {
        guard !isEnded else { return }
        let have = Set(stops.map(\.id))
        let fresh = more.filter { !have.contains($0.id) }
        guard !fresh.isEmpty else { return }
        stops += fresh
        lastActiveAt = max(lastActiveAt, now)
    }

    /// Ends the route. Stops still to do are marked skipped ("Not reached") when `skipRemaining` is true, otherwise
    /// they are left unvisited (their jobs stay open either way).
    public mutating func end(at now: Date, skipRemaining: Bool) {
        guard !isEnded else { return }
        if skipRemaining {
            for i in stops.indices where stops[i].isOpen {
                stops[i].state = .skipped
                stops[i].skipReason = "Not reached"
                stops[i].finishedAt = now
            }
        }
        if onBreakSince != nil { endBreak(at: now) }
        focusID = nil
        endedAt = now
        lastActiveAt = max(lastActiveAt, now)
    }

    public func summary(now: Date) -> RouteRunSummary {
        RouteRunSummary(done: stops.filter { $0.state == .done }.count,
                        skipped: stops.filter { $0.state == .skipped }.count,
                        unvisited: stops.filter(\.isOpen).count,
                        elapsedSeconds: max((endedAt ?? now).timeIntervalSince(startedAt), 0),
                        meters: meters,
                        photos: stops.filter { $0.state != .pending }.reduce(0) { $0 + $1.photoCount },
                        notes: stops.filter { $0.state == .done && !$0.visitNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                            + propertyNotesSaved)
    }
}

/// A break taken during a route run.
public struct RouteRunBreak: Equatable, Codable, Sendable {
    public var start: Date
    public var end: Date?
    public init(start: Date, end: Date? = nil) {
        self.start = start
        self.end = end
    }
    public func seconds(now: Date) -> Double { max((end ?? now).timeIntervalSince(start), 0) }
}

/// What the end-of-route card shows.
public struct RouteRunSummary: Equatable, Sendable {
    public let done: Int
    public let skipped: Int
    public let unvisited: Int
    public let elapsedSeconds: Double
    public let meters: Double
    public let photos: Int
    public let notes: Int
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
