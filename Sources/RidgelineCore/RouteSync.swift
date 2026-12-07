import Foundation

// Saved routes through team sync (table `saved_routes`, supabase/migrations/0003_saved_routes.sql), so the crew a route
// is assigned to gets it on their own phone. Pure and testable; the network part is `SavedRouteRemote` (TeamCloud).
//
// Rules:
// - Last writer wins by the route's own `updatedAt`, compared to the whole second (the cloud keeps whole seconds).
// - A round pulls every row it may read first, then pushes: the routes edited here since they were last synced, the
//   routes the cloud does not have yet, and deletes as tombstones (rows with deleted = true; nothing is ever removed).
// - Only the owner and people with editJobs push (the same people who can edit routes in the app, and the only ones
//   the row security lets write). Everyone else only takes what the cloud has; a route that stops coming back for them
//   (unassigned, or access changed) is removed from their phone.
// - When the server has no `saved_routes` table yet, the round is skipped quietly and routes stay on each phone.

/// One row of the `saved_routes` table.
public struct SavedRouteRow: Equatable, Codable, Sendable {
    public var businessID: UUID
    public var id: UUID
    /// The SavedRoute as the app saves it; `{}` for a deleted route.
    public var data: JSONValue
    public var deleted: Bool
    /// The route's crew (TeamMember ids): row security lets them read it.
    public var crew: [UUID]
    /// The route's `updatedAt` (or when it was deleted), to the whole second.
    public var updatedAt: Date

    public init(businessID: UUID, id: UUID, data: JSONValue, deleted: Bool = false, crew: [UUID] = [], updatedAt: Date) {
        self.businessID = businessID
        self.id = id
        self.data = data
        self.deleted = deleted
        self.crew = crew
        self.updatedAt = RouteSync.wholeSecond(updatedAt)
    }

    public init(businessID: UUID, route: SavedRoute) {
        let value = (try? TeamSync.makeEncoder().encode(route)).flatMap { try? TeamSync.makeDecoder().decode(JSONValue.self, from: $0) }
        self.init(businessID: businessID, id: route.id, data: value ?? .object([:]), crew: route.crewMemberIDs, updatedAt: route.updatedAt)
    }

    public static func tombstone(businessID: UUID, id: UUID, at date: Date) -> SavedRouteRow {
        SavedRouteRow(businessID: businessID, id: id, data: .object([:]), deleted: true, updatedAt: date)
    }

    /// The route this row holds, or nil for a deleted row or one this version cannot read.
    public var route: SavedRoute? {
        guard !deleted, var r = TeamSync.decode(SavedRoute.self, from: data) else { return nil }
        r.id = id
        return r
    }

    public var key: String { RouteSync.key(id) }

    enum CodingKeys: String, CodingKey {
        case businessID = "business_id", id, data, deleted, crew, updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        id = try c.decode(UUID.self, forKey: .id)
        data = try c.decodeIfPresent(JSONValue.self, forKey: .data) ?? .object([:])
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        crew = (try? c.decodeIfPresent([UUID].self, forKey: .crew)) ?? []
        let text = try c.decode(String.self, forKey: .updatedAt)
        guard let date = RouteSync.parseTimestamp(text) else {
            throw DecodingError.dataCorruptedError(forKey: .updatedAt, in: c, debugDescription: "Not a timestamp: \(text)")
        }
        updatedAt = date
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(businessID.uuidString.lowercased(), forKey: .businessID)
        try c.encode(id.uuidString.lowercased(), forKey: .id)
        try c.encode(data, forKey: .data)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(crew.map { $0.uuidString.lowercased() }, forKey: .crew)
        try c.encode(RouteSync.timestamp(updatedAt), forKey: .updatedAt)
    }
}

/// The network side of route sync. TeamCloud conforms.
public protocol SavedRouteRemote: Sendable {
    /// Every row this login may read for the business, or nil when the server has no `saved_routes` table yet.
    func pullSavedRoutes(businessID: UUID) async throws -> [SavedRouteRow]?
    /// Upserts the rows. False when the server has no `saved_routes` table yet.
    func pushSavedRoutes(_ rows: [SavedRouteRow]) async throws -> Bool
}

public enum RouteSync {
    public static func key(_ id: UUID) -> String { id.uuidString.lowercased() }

    public static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }

    static func seconds(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970.rounded(.down)) }

    /// "2026-12-01T10:00:00Z": what the app sends.
    public static func timestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: wholeSecond(date))
    }

    /// Reads what PostgREST sends back ("2026-12-01T10:00:00+00:00", with or without fractional seconds), to the whole second.
    public static func parseTimestamp(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.count > 10, t[t.index(t.startIndex, offsetBy: 10)] == " " {      // "2026-12-01 10:00:00+00"
            t.replaceSubrange(t.index(t.startIndex, offsetBy: 10)...t.index(t.startIndex, offsetBy: 10), with: "T")
        }
        if let r = t.range(of: #"\.\d+"#, options: .regularExpression) { t.removeSubrange(r) }
        if let r = t.range(of: #"[+-]\d\d$"#, options: .regularExpression) { t.replaceSubrange(r, with: t[r] + ":00") }
        return f.date(from: t).map(wholeSecond)
    }

    /// The owner and people who can edit routes push; everyone else only receives.
    public static func canWrite(_ data: AppData) -> Bool {
        let w = TeamSync.writer(for: data)
        return !w.disabled && (w.isOwner || w.permissions.contains(.editJobs))
    }

    /// What a round changes. Local changes are applied only while the route is still as it was when the round started.
    public struct Plan: Equatable, Sendable {
        public struct Upsert: Equatable, Sendable {
            public var route: SavedRoute
            /// The local route's `updatedAt` when the plan was made (nil: it was not on this phone).
            public var replacing: Date?
        }
        public var upserts: [Upsert] = []
        /// Routes to take off this phone -> their `updatedAt` when the plan was made.
        public var removals: [UUID: Date] = [:]
        public var push: [SavedRouteRow] = []
        /// Changes to `TeamSyncState.routesSynced` (nil removes the entry).
        public var synced: [String: Date?] = [:]
        /// Changes to `TeamSyncState.routeTombstones` (nil removes the entry).
        public var tombstones: [String: Date?] = [:]

        public init() {}
    }

    /// A route synced before that is gone from this phone was deleted here: keep a tombstone until it is pushed.
    public static func recordTombstones(_ data: AppData, in state: inout TeamSyncState, now: Date) {
        let here = Set(data.savedRoutes.map { key($0.id) })
        for k in state.routesSynced.keys where !here.contains(k) && state.routeTombstones[k] == nil {
            state.routeTombstones[k] = wholeSecond(now)
        }
    }

    public static func plan(local: [SavedRoute], state: TeamSyncState, remote: [SavedRouteRow], canWrite: Bool) -> Plan {
        var plan = Plan()
        let business = state.businessID
        var localByID: [UUID: SavedRoute] = [:]
        for r in local where localByID[r.id] == nil { localByID[r.id] = r }
        var seen = Set<UUID>()

        for row in remote where row.businessID == business && !seen.contains(row.id) {
            seen.insert(row.id)
            let k = row.key
            let remoteSeconds = seconds(row.updatedAt)
            let here = localByID[row.id]
            if row.deleted {
                if state.routeTombstones[k] != nil { plan.tombstones[k] = .some(nil) }
                if let l = here, canWrite, seconds(l.updatedAt) > remoteSeconds {
                    plan.push.append(SavedRouteRow(businessID: business, route: l))    // changed here after it was deleted
                } else {
                    if let l = here { plan.removals[l.id] = l.updatedAt }
                    if state.routesSynced[k] != nil { plan.synced[k] = .some(nil) }
                }
                continue
            }
            if let deletedAt = state.routeTombstones[k] {
                if canWrite, seconds(deletedAt) >= remoteSeconds {
                    plan.push.append(.tombstone(businessID: business, id: row.id, at: deletedAt))
                    continue
                }
                plan.tombstones[k] = .some(nil)                                           // changed elsewhere after: it comes back
            }
            guard let incoming = row.route else { continue }
            if let l = here {
                let localSeconds = seconds(l.updatedAt)
                if localSeconds > remoteSeconds, canWrite {
                    plan.push.append(SavedRouteRow(businessID: business, route: l))
                } else if localSeconds != remoteSeconds || (!canWrite && !sameContent(l, incoming)) {
                    plan.upserts.append(.init(route: incoming, replacing: l.updatedAt))
                    plan.synced[k] = .some(row.updatedAt)
                } else if state.routesSynced[k].map(seconds) != remoteSeconds {
                    plan.synced[k] = .some(row.updatedAt)
                }
            } else if state.routeTombstones[k] == nil || plan.tombstones[k] != nil {
                plan.upserts.append(.init(route: incoming, replacing: nil))
                plan.synced[k] = .some(row.updatedAt)
            }
        }

        for l in local where !seen.contains(l.id) {
            let k = key(l.id)
            if canWrite {
                plan.push.append(SavedRouteRow(businessID: business, route: l))           // new here, or the cloud lost it
            } else if state.routesSynced[k] != nil {
                plan.removals[l.id] = l.updatedAt                                         // no longer theirs to see
                plan.synced[k] = .some(nil)
            }
        }

        for (k, deletedAt) in state.routeTombstones where plan.tombstones[k] == nil {
            guard let id = UUID(uuidString: k), !seen.contains(id) else { continue }
            if canWrite {
                plan.push.append(.tombstone(businessID: business, id: id, at: deletedAt))
            } else {
                plan.tombstones[k] = .some(nil)
            }
        }
        plan.push.sort { $0.key < $1.key }
        plan.upserts.sort { key($0.route.id) < key($1.route.id) }
        return plan
    }

    /// Everything but `lastRunAt`, which each phone keeps for itself.
    static func sameContent(_ a: SavedRoute, _ b: SavedRoute) -> Bool {
        var a = a, b = b
        a.lastRunAt = nil
        b.lastRunAt = nil
        return a == b
    }

    /// Applies the pulled side of a plan: routes added, replaced or removed, and what is now known to be synced.
    public static func apply(_ plan: Plan, to data: inout AppData) {
        for u in plan.upserts {
            var route = u.route
            if let i = data.savedRoutes.firstIndex(where: { $0.id == route.id }) {
                let current = data.savedRoutes[i]
                guard current.updatedAt == u.replacing else { continue }                  // edited meanwhile: keep that
                if let mine = current.lastRunAt, mine > (route.lastRunAt ?? .distantPast) { route.lastRunAt = mine }
                data.savedRoutes[i] = route
            } else {
                guard u.replacing == nil else { continue }                                // deleted meanwhile: keep that
                data.savedRoutes.append(route)
            }
        }
        for (id, updatedAt) in plan.removals {
            data.savedRoutes.removeAll { $0.id == id && $0.updatedAt == updatedAt }
        }
        guard var state = data.teamSync else { return }
        for (k, v) in plan.synced { state.routesSynced[k] = v }
        for (k, v) in plan.tombstones { state.routeTombstones[k] = v }
        data.teamSync = state
    }

    /// After the push went through: those routes are synced, those tombstones are done.
    public static func markPushed(_ rows: [SavedRouteRow], in state: inout TeamSyncState) {
        for row in rows {
            if row.deleted {
                state.routeTombstones[row.key] = nil
                state.routesSynced[row.key] = nil
            } else {
                state.routesSynced[row.key] = row.updatedAt
            }
        }
    }

    /// One round: pull, merge, push. False when the server has no `saved_routes` table yet (nothing changed).
    /// The app runs the same steps (AppModel+TeamSync).
    @discardableResult
    public static func syncOnce(_ data: inout AppData, remote: SavedRouteRemote, now: Date) async throws -> Bool {
        guard let start = data.teamSync else { return false }
        guard let rows = try await remote.pullSavedRoutes(businessID: start.businessID) else { return false }
        let writes = canWrite(data)
        if writes, var s = data.teamSync { recordTombstones(data, in: &s, now: now); data.teamSync = s }
        guard let state = data.teamSync else { return false }
        let plan = plan(local: data.savedRoutes, state: state, remote: rows, canWrite: writes)
        apply(plan, to: &data)
        guard !plan.push.isEmpty else { return true }
        guard try await remote.pushSavedRoutes(plan.push) else { return false }
        if var s = data.teamSync { markPushed(plan.push, in: &s); data.teamSync = s }
        return true
    }
}
