import Foundation

// The record of one route run (Ridgeline Ops Pro, phase 1): which route, who drove it, when it started and ended,
// each stop with its arrive / finish times, and a compact breadcrumb trail. It is built from the live `RouteRun`
// (DriveGuidance.swift) by a pure function, saved in AppData and synced as kind `routeRun` (TeamSync.swift).
// Drive mode feeds it through `RouteRunRecorder` (below): GPS points while the route runs, a save every two minutes and
// at every stop, and a last one when the route ends.

/// One point of the trail: when, and where. Stored as `[seconds since 1970, latitude, longitude]` to keep rows small.
public struct RouteBreadcrumb: Equatable, Sendable, Codable {
    public var at: Date
    public var latitude: Double
    public var longitude: Double

    public init(at: Date, latitude: Double, longitude: Double) {
        self.at = at
        self.latitude = latitude
        self.longitude = longitude
    }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && !(latitude == 0 && longitude == 0) && at.timeIntervalSince1970.isFinite
    }

    /// Whole seconds and 5 decimals (about 1 m): plenty for a plow trail.
    public var rounded: RouteBreadcrumb {
        RouteBreadcrumb(at: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded()),
                        latitude: (latitude * 100_000).rounded() / 100_000,
                        longitude: (longitude * 100_000).rounded() / 100_000)
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        let t = try c.decode(Double.self)
        at = Date(timeIntervalSince1970: t)
        latitude = try c.decode(Double.self)
        longitude = try c.decode(Double.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(at.timeIntervalSince1970)
        try c.encode(latitude)
        try c.encode(longitude)
    }
}

public enum RouteBreadcrumbs {
    /// A new point is kept once the truck has moved this far from the last kept point...
    public static let minSpacingMeters = 25.0
    /// ...or this long has passed (so a long stop still shows when it ended).
    public static let maxGapSeconds = 120.0
    /// Most points kept for one run. Longer trails are thinned evenly, keeping the first and last point.
    public static let maxPoints = 1500
    /// Fixes worse than this are dropped before they reach the trail.
    public static let maxAccuracyMeters = 50.0

    /// Should a fresh GPS fix go on the trail at all? (Accuracy is the phone's horizontal accuracy, in meters.)
    public static func accepts(accuracyMeters: Double) -> Bool {
        accuracyMeters.isFinite && accuracyMeters >= 0 && accuracyMeters <= maxAccuracyMeters
    }

    /// Valid, rounded, time-ordered, spaced points, at most `maxPoints`. Pure: the same input always gives the same trail.
    public static func downsample(_ points: [RouteBreadcrumb], minSpacing: Double = minSpacingMeters,
                                  maxGap: Double = maxGapSeconds, maxPoints: Int = maxPoints) -> [RouteBreadcrumb] {
        let sorted = points.filter(\.isValid).map(\.rounded).sorted { $0.at < $1.at }
        guard let first = sorted.first else { return [] }
        var kept = [first]
        for p in sorted.dropFirst() {
            guard let last = kept.last, p.at > last.at else { continue }   // one point per second at most
            if Geo.distanceMeters(last.coordinate, p.coordinate) >= minSpacing || p.at.timeIntervalSince(last.at) >= maxGap {
                kept.append(p)
            }
        }
        if let tail = sorted.last, let last = kept.last, tail.at > last.at { kept.append(tail) }
        return thin(kept, to: maxPoints)
    }

    /// Evenly spaced picks, always keeping the first and the last point.
    static func thin(_ points: [RouteBreadcrumb], to limit: Int) -> [RouteBreadcrumb] {
        guard points.count > limit else { return points }
        guard limit >= 2 else { return Array(points.prefix(max(limit, 0))) }
        let n = points.count
        var out: [RouteBreadcrumb] = []
        var lastIndex = -1
        for i in 0..<limit {
            let index = Int((Double(i) * Double(n - 1) / Double(limit - 1)).rounded())
            if index != lastIndex { out.append(points[index]); lastIndex = index }
        }
        return out
    }
}

/// What happened at one stop of a run.
public struct RouteRunStopRecord: Identifiable, Equatable, Codable, Sendable {
    public enum State: String, Codable, Sendable {
        case pending, arrived, done, skipped

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .pending
        }
    }

    /// The stop id (the job id, or a one-off stop's id).
    public var id: UUID
    public var jobID: UUID?
    public var siteID: UUID?
    public var title: String
    public var state: State
    public var arrivedAt: Date?
    public var finishedAt: Date?
    public var skipReason: String?
    public var visitID: UUID?

    public init(id: UUID, jobID: UUID? = nil, siteID: UUID? = nil, title: String, state: State, arrivedAt: Date? = nil,
                finishedAt: Date? = nil, skipReason: String? = nil, visitID: UUID? = nil) {
        self.id = id
        self.jobID = jobID
        self.siteID = siteID
        self.title = title
        self.state = state
        self.arrivedAt = arrivedAt
        self.finishedAt = finishedAt
        self.skipReason = skipReason
        self.visitID = visitID
    }

    /// Time on site, when both times are known.
    public var secondsOnSite: Double? {
        guard let a = arrivedAt, let f = finishedAt else { return nil }
        return max(f.timeIntervalSince(a), 0)
    }
}

/// A completed or ongoing route run, as kept for history and synced to the team.
public struct RouteRunRecord: Identifiable, Equatable, Codable, Sendable {
    /// Same as the `RouteRun` id.
    public var id: UUID
    /// The saved route ("Crew 1"), when the run came from one.
    public var routeID: UUID?
    public var routeName: String
    /// "2027-01-15" (see `Job.dayKey`).
    public var day: String
    /// Team member ids of the drivers. Empty for the owner driving alone.
    public var driverIDs: [UUID]
    public var driverNames: [String]
    public var startedAt: Date
    public var endedAt: Date?
    /// Last time the record was built, by the device clock.
    public var updatedAt: Date
    public var stops: [RouteRunStopRecord]
    public var trail: [RouteBreadcrumb]
    public var meters: Double
    /// Breaks taken on the run.
    public var breaks: [RouteRunBreak]

    public init(id: UUID, routeID: UUID? = nil, routeName: String = "", day: String, driverIDs: [UUID] = [], driverNames: [String] = [],
                startedAt: Date, endedAt: Date? = nil, updatedAt: Date, stops: [RouteRunStopRecord] = [], trail: [RouteBreadcrumb] = [],
                meters: Double = 0, breaks: [RouteRunBreak] = []) {
        self.id = id
        self.routeID = routeID
        self.routeName = routeName
        self.day = day
        self.driverIDs = driverIDs
        self.driverNames = driverNames
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.updatedAt = updatedAt
        self.stops = stops
        self.trail = trail
        self.meters = meters
        self.breaks = breaks
    }

    public var isOngoing: Bool { endedAt == nil }
    public var doneCount: Int { stops.filter { $0.state == .done }.count }
    public var skippedCount: Int { stops.filter { $0.state == .skipped }.count }

    private enum CodingKeys: String, CodingKey {
        case id, routeID, routeName, day, driverIDs, driverNames, startedAt, endedAt, updatedAt, stops, trail, meters, breaks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        routeID = try c.decodeIfPresent(UUID.self, forKey: .routeID)
        routeName = try c.decodeIfPresent(String.self, forKey: .routeName) ?? ""
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        driverIDs = try c.decodeIfPresent([UUID].self, forKey: .driverIDs) ?? []
        driverNames = try c.decodeIfPresent([String].self, forKey: .driverNames) ?? []
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? startedAt
        stops = (try? c.decodeIfPresent([RouteRunStopRecord].self, forKey: .stops)) ?? []
        trail = (try? c.decodeIfPresent([RouteBreadcrumb].self, forKey: .trail)) ?? []
        meters = try c.decodeIfPresent(Double.self, forKey: .meters) ?? 0
        breaks = (try? c.decodeIfPresent([RouteRunBreak].self, forKey: .breaks)) ?? []
    }

    // Breaks are left out when there are none, so a record without any is written as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(routeID, forKey: .routeID)
        try c.encode(routeName, forKey: .routeName)
        try c.encode(day, forKey: .day)
        try c.encode(driverIDs, forKey: .driverIDs)
        try c.encode(driverNames, forKey: .driverNames)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(endedAt, forKey: .endedAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(stops, forKey: .stops)
        try c.encode(trail, forKey: .trail)
        try c.encode(meters, forKey: .meters)
        if !breaks.isEmpty { try c.encode(breaks, forKey: .breaks) }
    }
}

/// Who drove: a team member id (nil for the owner) and the name to show.
public struct RouteRunDriver: Equatable, Sendable {
    public var memberID: UUID?
    public var name: String
    public init(memberID: UUID?, name: String) {
        self.memberID = memberID
        self.name = name
    }
}

extension RouteRunRecord {
    /// Builds the record for a run as it stands now. Pure: no clock, no storage.
    /// - `drivers`: who is driving now; added to the drivers already on `previous` (a shared route keeps everyone).
    /// - `breadcrumbs`: new GPS points since the last build; merged with `previous`'s trail and downsampled.
    public static func build(from run: RouteRun, drivers: [RouteRunDriver], breadcrumbs: [RouteBreadcrumb],
                             previous: RouteRunRecord? = nil, now: Date) -> RouteRunRecord {
        var ids = previous?.driverIDs ?? []
        var names = previous?.driverNames ?? []
        for d in drivers {
            let name = String(d.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            if let id = d.memberID {
                if !ids.contains(id) { ids.append(id) }
            }
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        let stops = run.stops.map { s in
            RouteRunStopRecord(id: s.id, jobID: s.jobID, siteID: s.siteID, title: s.title,
                               state: RouteRunStopRecord.State(rawValue: s.state.rawValue) ?? .pending,
                               arrivedAt: s.arrivedAt, finishedAt: s.finishedAt, skipReason: s.skipReason, visitID: s.visitID)
        }
        let trail = RouteBreadcrumbs.downsample((previous?.trail ?? []) + breadcrumbs)
        return RouteRunRecord(id: run.id, routeID: run.savedRouteID ?? previous?.routeID,
                              routeName: run.savedRouteName ?? previous?.routeName ?? "", day: run.day,
                              driverIDs: ids, driverNames: names, startedAt: run.startedAt, endedAt: run.endedAt,
                              updatedAt: max(now, previous?.updatedAt ?? now), stops: stops, trail: trail,
                              meters: max(run.meters, previous?.meters ?? 0), breaks: run.breaksTaken ?? previous?.breaks ?? [])
    }
}

/// Feeds a running route's record: keeps the GPS points that pass `RouteBreadcrumbs.accepts` since the last save, and
/// saves the record (merged with the one already saved, so a restart or crash loses at most the last couple of
/// minutes) when it is due, at a stop change and at the end.
public struct RouteRunRecorder: Equatable, Sendable {
    /// A save at least this often while the route runs.
    public static let saveEverySeconds: Double = 120
    /// Points held between saves before they are thinned (a phone left running for hours without a save).
    public static let maxPending = 2_000

    public private(set) var pending: [RouteBreadcrumb] = []
    public private(set) var lastSavedAt: Date?

    public init() {}

    /// Takes one GPS fix. Returns true when it was kept for the trail.
    @discardableResult
    public mutating func add(_ fix: LocationFix) -> Bool {
        guard RouteBreadcrumbs.accepts(accuracyMeters: fix.accuracyMeters) else { return false }
        let point = RouteBreadcrumb(at: fix.timestamp, latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
        guard point.isValid else { return false }
        if let last = pending.last, point.at <= last.at { return false }
        pending.append(point)
        if pending.count > Self.maxPending { pending = RouteBreadcrumbs.downsample(pending) }
        return true
    }

    /// True when the last save is older than `saveEverySeconds` (or there was none).
    public func isDue(now: Date) -> Bool {
        guard let lastSavedAt else { return true }
        return now.timeIntervalSince(lastSavedAt) >= Self.saveEverySeconds
    }

    /// Builds the record from the run as it stands, merges it with the saved one, saves it in `data` and clears the
    /// points it used.
    @discardableResult
    public mutating func save(run: RouteRun, drivers: [RouteRunDriver], into data: inout AppData, now: Date) -> RouteRunRecord {
        let previous = data.routeRunRecords.first { $0.id == run.id }
        let record = RouteRunRecord.build(from: run, drivers: drivers, breadcrumbs: pending, previous: previous, now: now)
        data.saveRouteRunRecord(record)
        pending = []
        lastSavedAt = now
        return record
    }
}

extension AppData {
    /// Adds the record, or replaces the one with the same id.
    public mutating func saveRouteRunRecord(_ record: RouteRunRecord) {
        if let i = routeRunRecords.firstIndex(where: { $0.id == record.id }) { routeRunRecords[i] = record } else { routeRunRecords.append(record) }
    }

    /// Records for one saved route, newest first.
    public func routeRunRecords(forRoute id: UUID) -> [RouteRunRecord] {
        routeRunRecords.filter { $0.routeID == id }.sorted { $0.startedAt > $1.startedAt }
    }
}
