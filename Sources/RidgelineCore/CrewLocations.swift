import Foundation

// Ridgeline Ops Pro, phase 3: the owner's crew map. While a crew member is clocked in or running a route, and the app is
// open on their phone, the phone writes its latest position (and the trail since the shift or route began) to its own
// row of the `crew_locations` table (supabase/migrations/0006_storms_dispatch.sql) about every 45 seconds. The owner,
// and people who plan jobs or manage the team, read the rows. A row nobody has refreshed for 15 minutes is not shown
// (the server hides it after 30 and removes it after 12 hours), and the phone deletes its row at clock-out.
// No background location: when the app is closed or the phone is locked, nothing is sent.

/// One truck on the crew map: a row of `crew_locations`.
public struct CrewLocationRow: Equatable, Sendable, Codable, Identifiable {
    public var id: String { userID }
    public var businessID: UUID
    /// The cloud login (auth user id). The server sets it to the caller on every write.
    public var userID: String
    /// The app's team member id (nil for the owner).
    public var memberID: UUID?
    public var name: String
    public var latitude: Double
    public var longitude: Double
    public var accuracyMeters: Double?
    public var clockedIn: Bool
    /// The route being driven ("Storm Jan 3 · Crew 1"), when there is one.
    public var routeName: String?
    /// The trail since the shift or route began, at most `CrewLocations.maxTrailPoints` points.
    public var trail: [RouteBreadcrumb]
    /// When the phone took the position.
    public var fixAt: Date
    /// The server's time of the last write (read only).
    public var updatedAt: Date?

    public init(businessID: UUID, userID: String, memberID: UUID?, name: String, latitude: Double, longitude: Double,
                accuracyMeters: Double?, clockedIn: Bool, routeName: String?, trail: [RouteBreadcrumb], fixAt: Date, updatedAt: Date? = nil) {
        self.businessID = businessID
        self.userID = userID
        self.memberID = memberID
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.clockedIn = clockedIn
        self.routeName = routeName
        self.trail = trail
        self.fixAt = fixAt
        self.updatedAt = updatedAt
    }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    enum CodingKeys: String, CodingKey {
        case businessID = "business_id", userID = "user_id", memberID = "member_id", name, latitude, longitude
        case accuracyMeters = "accuracy_m", clockedIn = "clocked_in", routeName = "route_name", trail, fixAt = "fix_at", updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        userID = try c.decode(String.self, forKey: .userID)
        memberID = try? c.decodeIfPresent(UUID.self, forKey: .memberID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        latitude = try c.decode(Double.self, forKey: .latitude)
        longitude = try c.decode(Double.self, forKey: .longitude)
        accuracyMeters = try? c.decodeIfPresent(Double.self, forKey: .accuracyMeters)
        clockedIn = (try? c.decodeIfPresent(Bool.self, forKey: .clockedIn)) ?? false
        routeName = try? c.decodeIfPresent(String.self, forKey: .routeName)
        trail = (try? c.decodeIfPresent([RouteBreadcrumb].self, forKey: .trail)) ?? []
        let fix = (try? c.decodeIfPresent(String.self, forKey: .fixAt)).flatMap { $0.flatMap(TeamSync.parseServerTime) }
        updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)).flatMap { $0.flatMap(TeamSync.parseServerTime) }
        fixAt = fix ?? updatedAt ?? Date(timeIntervalSince1970: 0)
    }

    /// The columns the phone sends. user_id is checked against the login by the server.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(businessID.uuidString.lowercased(), forKey: .businessID)
        try c.encode(userID, forKey: .userID)
        if let memberID { try c.encode(memberID.uuidString.lowercased(), forKey: .memberID) } else { try c.encodeNil(forKey: .memberID) }
        try c.encode(String(name.prefix(80)), forKey: .name)
        try c.encode(latitude, forKey: .latitude)
        try c.encode(longitude, forKey: .longitude)
        try c.encodeIfPresent(accuracyMeters, forKey: .accuracyMeters)
        try c.encode(clockedIn, forKey: .clockedIn)
        if let routeName { try c.encode(String(routeName.prefix(120)), forKey: .routeName) } else { try c.encodeNil(forKey: .routeName) }
        try c.encode(trail, forKey: .trail)
        let f = ISO8601DateFormatter()
        try c.encode(f.string(from: fixAt), forKey: .fixAt)
    }
}

public enum CrewLocations {
    /// How often a phone sends its position while sharing.
    public static let sendEverySeconds: Double = 45
    /// A truck not heard from for this long drops off the map.
    public static let staleAfterSeconds: Double = 15 * 60
    /// Most trail points sent in one row (about 12 KB).
    public static let maxTrailPoints = 300

    /// Whether this phone should be sharing now: team sync is on and the server has the table, the person is not the
    /// owner looking at the map, and they are clocked in or driving a route.
    public static func shouldShare(serverLevel: Int, isEmployee: Bool, clockedIn: Bool, routeRunning: Bool) -> Bool {
        serverLevel >= TeamSync.stormDispatchLevel && isEmployee && (clockedIn || routeRunning)
    }

    /// Who may see the crew map: the owner, and people who plan jobs or manage the team (the same rule as the server).
    public static func canView(_ data: AppData) -> Bool { data.can(.editJobs) || data.can(.manageTeam) }

    /// Adds a position to the trail (rounded, spaced, thinned to `maxTrailPoints`).
    public static func extend(_ trail: [RouteBreadcrumb], with point: RouteBreadcrumb) -> [RouteBreadcrumb] {
        RouteBreadcrumbs.downsample(trail + [point], maxPoints: maxTrailPoints)
    }

    /// Rows to draw: fresh ones only, newest first, one per person.
    public static func visible(_ rows: [CrewLocationRow], now: Date) -> [CrewLocationRow] {
        var seen = Set<String>()
        return rows
            .filter { now.timeIntervalSince($0.updatedAt ?? $0.fixAt) <= staleAfterSeconds && $0.coordinate.latitude.isFinite }
            .sorted { ($0.updatedAt ?? $0.fixAt) > ($1.updatedAt ?? $1.fixAt) }
            .filter { seen.insert($0.userID).inserted }
    }

    /// "1 min ago", "just now".
    public static func agoText(_ at: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(at))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        return "\(Int(s / 3600)) hr ago"
    }
}
