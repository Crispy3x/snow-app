import Foundation

// The record of one route run (Ridgeline Ops Pro, phase 1): which route, who drove it, when it started and ended,
// each stop with its arrive / finish times, and a compact breadcrumb trail. It is built from the live `RouteRun`
// (DriveGuidance.swift) by a pure function, saved in AppData and synced as kind `routeRun` (TeamSync.swift).
// Phase 2 wires it into the drive screens; nothing on screen uses it yet.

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

    public init(id: UUID, routeID: UUID? = nil, routeName: String = "", day: String, driverIDs: [UUID] = [], driverNames: [String] = [],
                startedAt: Date, endedAt: Date? = nil, updatedAt: Date, stops: [RouteRunStopRecord] = [], trail: [RouteBreadcrumb] = [],
                meters: Double = 0) {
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
    }

    public var isOngoing: Bool { endedAt == nil }
    public var doneCount: Int { stops.filter { $0.state == .done }.count }
    public var skippedCount: Int { stops.filter { $0.state == .skipped }.count }

    private enum CodingKeys: String, CodingKey {
        case id, routeID, routeName, day, driverIDs, driverNames, startedAt, endedAt, updatedAt, stops, trail, meters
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
                              meters: max(run.meters, previous?.meters ?? 0))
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
