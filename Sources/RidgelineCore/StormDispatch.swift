import Foundation

// Ridgeline Ops Pro, phase 3: storms made from saved routes, one-tap dispatch to crews, stop claims on shared routes,
// the live storm board and the office reordering a route that is being driven.
//
// - A storm made from routes keeps each route's stop order and crew (`StormRoutePlan`, on the synced `StormRun`).
// - Dispatching a route assigns that route's storm jobs to its crew, so team sync brings the jobs, properties and the
//   storm to the crew's phones, where the route is ready to start in Drive mode.
// - A driver claims a stop when they check in (`StormStopClaim`, synced as kind `stopClaim`). The claim's id comes from
//   the storm and the property, so two drivers' claims on one stop are the same row; the earlier claim wins, on every
//   phone and on the server (supabase/migrations/0006_storms_dispatch.sql), and the other driver sees "Taken by X".
// - The office reorders a route's remaining stops; the crew's phone lines its route run up with the new order once
//   (`StormRouteOrder.apply`), keyed by `orderRevision`.
// - The forecast in effect at dispatch is kept on the storm (`StormDispatchForecast`), never edited.

// MARK: - Forecast at dispatch

/// One forecast period as it read at dispatch ("Tonight: Heavy Snow, 18°F").
public struct StormForecastPeriodNote: Equatable, Codable, Sendable {
    public var name: String
    public var shortForecast: String
    public var temperatureF: Double

    public init(name: String, shortForecast: String, temperatureF: Double) {
        self.name = name
        self.shortForecast = shortForecast
        self.temperatureF = temperatureF
    }
}

/// The National Weather Service forecast for the yard when the storm was started. Copied from the forecast the app had
/// loaded (WeatherReport), with where it came from and when it was retrieved. Nobody types any of it.
public struct StormDispatchForecast: Equatable, Codable, Sendable {
    public static let nwsSource = "National Weather Service (api.weather.gov)"

    public var source: String
    /// The nearest town the forecast is for ("Minneapolis, MN"), when known.
    public var place: String?
    /// When the forecast was retrieved from the weather service (not when the storm started).
    public var retrievedAt: Date
    /// When it was saved on the storm.
    public var savedAt: Date
    public var snowNext24Inches: Double
    public var snowNext48Inches: Double
    public var iceNext24Inches: Double
    public var lowF: Double?
    public var highF: Double?
    public var periods: [StormForecastPeriodNote]
    /// Alerts in effect: "Winter Storm Warning: ...".
    public var alerts: [String]

    public init(source: String = StormDispatchForecast.nwsSource, place: String? = nil, retrievedAt: Date, savedAt: Date,
                snowNext24Inches: Double, snowNext48Inches: Double, iceNext24Inches: Double = 0, lowF: Double? = nil,
                highF: Double? = nil, periods: [StormForecastPeriodNote] = [], alerts: [String] = []) {
        self.source = source
        self.place = place
        self.retrievedAt = retrievedAt
        self.savedAt = savedAt
        self.snowNext24Inches = snowNext24Inches
        self.snowNext48Inches = snowNext48Inches
        self.iceNext24Inches = iceNext24Inches
        self.lowF = lowF
        self.highF = highF
        self.periods = periods
        self.alerts = alerts
    }

    /// A report older than this is not saved on a storm: it would not be the forecast "in effect".
    public static let maxAge: TimeInterval = 6 * 3600

    /// The forecast to save, or nil when there is no report or it is too old.
    public static func make(report: WeatherReport?, now: Date) -> StormDispatchForecast? {
        guard let report, now.timeIntervalSince(report.fetchedAt) <= maxAge, report.fetchedAt.timeIntervalSince(now) < 3600 else { return nil }
        let day = now.addingTimeInterval(24 * 3600)
        func clean(_ v: Double) -> Double { v.isFinite ? max(0, (v * 10).rounded() / 10) : 0 }
        let highLow = report.highLow(now: now, hours: 24)
        let periods = report.periods.filter { $0.end > now }.prefix(3).map {
            StormForecastPeriodNote(name: String($0.name.prefix(40)), shortForecast: String($0.shortForecast.prefix(80)), temperatureF: $0.temperatureF)
        }
        let alerts = report.alerts.prefix(4).map { a -> String in
            let headline = a.headline.trimmingCharacters(in: .whitespacesAndNewlines)
            return String((headline.isEmpty ? a.event : "\(a.event): \(headline)").prefix(240))
        }
        return StormDispatchForecast(place: report.place, retrievedAt: report.fetchedAt, savedAt: now,
                                     snowNext24Inches: clean(report.snowInches(from: now, to: day)),
                                     snowNext48Inches: clean(report.snowInches(from: now, to: now.addingTimeInterval(48 * 3600))),
                                     iceNext24Inches: clean(report.iceInches(from: now, to: day)),
                                     lowF: highLow?.low, highF: highLow?.high, periods: Array(periods), alerts: Array(alerts))
    }

    /// "4.5 in in the next 24 hours, 6 in in 48 · 18 to 27°F"
    public var summary: String {
        func inches(_ v: Double) -> String { v < 0.05 ? "no snow" : "\(String(format: "%g", v)) in" }
        var text = "\(inches(snowNext24Inches)) in the next 24 hours"
        if snowNext48Inches > snowNext24Inches + 0.04 { text += ", \(inches(snowNext48Inches)) in 48" }
        if let lo = lowF, let hi = highF { text += " · \(Int(lo.rounded())) to \(Int(hi.rounded()))°F" }
        if iceNext24Inches >= 0.05 { text += " · ice \(String(format: "%g", iceNext24Inches)) in" }
        return text
    }
}

// MARK: - Routes of a storm

/// One route of a storm: its stops in driving order, its crew and when it was sent to them.
public struct StormRoutePlan: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    /// The saved route ("Crew 1") it was made from. Nil for the extra stops.
    public var savedRouteID: UUID?
    /// Properties in driving order. The office can reorder the ones still to do.
    public var siteIDs: [UUID]
    public var crewMemberIDs: [UUID]
    public var dispatchedAt: Date?
    public var dispatchedBy: String?
    /// Raised each time the office changes the order, so crew phones line up with it once.
    public var orderRevision: Int
    public var orderChangedAt: Date?

    public init(id: UUID = UUID(), name: String, savedRouteID: UUID? = nil, siteIDs: [UUID], crewMemberIDs: [UUID] = [],
                dispatchedAt: Date? = nil, dispatchedBy: String? = nil, orderRevision: Int = 0, orderChangedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.savedRouteID = savedRouteID
        self.siteIDs = siteIDs
        self.crewMemberIDs = crewMemberIDs
        self.dispatchedAt = dispatchedAt
        self.dispatchedBy = dispatchedBy
        self.orderRevision = orderRevision
        self.orderChangedAt = orderChangedAt
    }

    public var isDispatched: Bool { dispatchedAt != nil }

    private enum CodingKeys: String, CodingKey {
        case id, name, savedRouteID, siteIDs, crewMemberIDs, dispatchedAt, dispatchedBy, orderRevision, orderChangedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Route"
        savedRouteID = try? c.decodeIfPresent(UUID.self, forKey: .savedRouteID)
        siteIDs = (try? c.decodeIfPresent([UUID].self, forKey: .siteIDs)) ?? []
        crewMemberIDs = (try? c.decodeIfPresent([UUID].self, forKey: .crewMemberIDs)) ?? []
        dispatchedAt = try? c.decodeIfPresent(Date.self, forKey: .dispatchedAt)
        dispatchedBy = try? c.decodeIfPresent(String.self, forKey: .dispatchedBy)
        orderRevision = (try? c.decodeIfPresent(Int.self, forKey: .orderRevision)) ?? 0
        orderChangedAt = try? c.decodeIfPresent(Date.self, forKey: .orderChangedAt)
    }
}

/// A route picked for a new storm, before it starts: the saved route's stops and crew, which the office can change.
public struct StormRouteDraft: Equatable, Sendable {
    public var name: String
    public var savedRouteID: UUID?
    public var siteIDs: [UUID]
    public var crewMemberIDs: [UUID]

    public init(name: String, savedRouteID: UUID? = nil, siteIDs: [UUID], crewMemberIDs: [UUID] = []) {
        self.name = name
        self.savedRouteID = savedRouteID
        self.siteIDs = siteIDs
        self.crewMemberIDs = crewMemberIDs
    }

    public init(_ route: SavedRoute) {
        self.init(name: route.name, savedRouteID: route.id, siteIDs: route.siteIDs, crewMemberIDs: route.crewMemberIDs)
    }
}

public enum StormDispatchError: Error, Equatable {
    case noActiveStorm
    case routeNotFound
    case noCrew
    case notAllowed

    public var message: String {
        switch self {
        case .noActiveStorm: return "No storm is in progress."
        case .routeNotFound: return "That route is no longer on the storm."
        case .noCrew: return "Pick who drives this route first."
        case .notAllowed: return "Your login cannot change storm routes."
        }
    }
}

// MARK: - Stop claims

/// "I have this stop": made when a driver checks in at a stop of a storm route, so another driver on the same route
/// does not do it too. Done and skipped stops keep their claim, so the board knows who did them.
public struct StormStopClaim: Identifiable, Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Checked in, working on it.
        case claimed
        case done
        /// Could not be done (blocked, client said skip). Another driver may still take it.
        case skipped
        /// The office let go of the claim (the driver left it). Anyone may take it.
        case released

        public init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .released
        }

        /// A claim that keeps the stop for its driver.
        public var holds: Bool { self == .claimed || self == .done }
        var rank: Int {
            switch self {
            case .done: return 2
            case .claimed: return 1
            case .skipped, .released: return 0
            }
        }
    }

    /// From the storm run and the property (`StormStopClaim.claimID`), so every phone's claim on a stop is the same row.
    public var id: UUID
    public var stormRunID: UUID
    public var routeID: UUID?
    public var siteID: UUID
    /// The team member, or nil for the owner.
    public var memberID: UUID?
    public var name: String
    public var status: Status
    public var claimedAt: Date
    public var updatedAt: Date

    public init(stormRunID: UUID, routeID: UUID?, siteID: UUID, memberID: UUID?, name: String, status: Status = .claimed,
                claimedAt: Date, updatedAt: Date? = nil) {
        self.id = StormStopClaim.claimID(stormRunID: stormRunID, siteID: siteID)
        self.stormRunID = stormRunID
        self.routeID = routeID
        self.siteID = siteID
        self.memberID = memberID
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.status = status
        self.claimedAt = claimedAt
        self.updatedAt = updatedAt ?? claimedAt
    }

    /// The same id on every phone for one stop of one storm: the first 16 bytes of SHA-256("stopClaim|run|site"), shaped
    /// as a version 5 style UUID.
    public static func claimID(stormRunID: UUID, siteID: UUID) -> UUID {
        let text = "stopClaim|\(stormRunID.uuidString.lowercased())|\(siteID.uuidString.lowercased())"
        var b = Array(SHA256.hash(Array(text.utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Who holds it, for comparing two claims: the member id, or the name for the owner.
    public var claimantKey: String { memberID.map { $0.uuidString.lowercased() } ?? "name:\(name.lowercased())" }

    public func isSameClaimant(_ other: StormStopClaim) -> Bool { claimantKey == other.claimantKey }

    /// The server compares `claimedAt` as text; whole seconds keep the two comparisons the same.
    var claimedSecond: Double { claimedAt.timeIntervalSince1970.rounded(.down) }
}

public enum StormStopClaims {
    /// Which of two claims on the same stop stands. The same rule runs on the server (0006_storms_dispatch.sql):
    /// - the same driver: the later update;
    /// - a claim that holds the stop beats one that does not (skipped, released);
    /// - done beats checked in;
    /// - otherwise the earlier check-in, and on a tie the lower driver key.
    public static func winner(_ a: StormStopClaim, _ b: StormStopClaim) -> StormStopClaim {
        if a.isSameClaimant(b) { return b.updatedAt > a.updatedAt ? b : a }
        if a.status.holds != b.status.holds { return a.status.holds ? a : b }
        if !a.status.holds { return b.updatedAt > a.updatedAt ? b : a }
        if a.status.rank != b.status.rank { return a.status.rank > b.status.rank ? a : b }
        if a.claimedSecond != b.claimedSecond { return a.claimedSecond < b.claimedSecond ? a : b }
        return a.claimantKey <= b.claimantKey ? a : b
    }
}

/// What happened when a driver tried to claim a stop.
public enum StormClaimOutcome: Equatable, Sendable {
    case claimed
    /// Already theirs: the status was brought up to date.
    case updated
    case unchanged
    /// Someone else has it: nothing was changed.
    case takenBy(String)
}

extension AppData {
    public func stormStopClaim(runID: UUID, siteID: UUID) -> StormStopClaim? {
        let id = StormStopClaim.claimID(stormRunID: runID, siteID: siteID)
        return stormStopClaims.first { $0.id == id }
    }

    public func stormStopClaims(runID: UUID) -> [StormStopClaim] { stormStopClaims.filter { $0.stormRunID == runID } }

    /// Claims (or updates the claim on) one stop for this driver. A stop someone else holds is left alone.
    @discardableResult
    public mutating func claimStormStop(runID: UUID, routeID: UUID?, siteID: UUID, memberID: UUID?, name: String,
                                        status: StormStopClaim.Status, now: Date) -> StormClaimOutcome {
        let mine = StormStopClaim(stormRunID: runID, routeID: routeID, siteID: siteID, memberID: memberID, name: name,
                                  status: status, claimedAt: now, updatedAt: now)
        guard let i = stormStopClaims.firstIndex(where: { $0.id == mine.id }) else {
            stormStopClaims.append(mine)
            return .claimed
        }
        let existing = stormStopClaims[i]
        if existing.isSameClaimant(mine) {
            guard existing.status != status else { return .unchanged }
            // A finished stop stays finished: a late "checked in" from the same driver does not undo Done.
            if existing.status == .done && status == .claimed { return .unchanged }
            stormStopClaims[i].status = status
            stormStopClaims[i].updatedAt = max(now, existing.updatedAt)
            if !existing.status.holds && status.holds { stormStopClaims[i].claimedAt = now }
            if let routeID { stormStopClaims[i].routeID = routeID }
            return .updated
        }
        if existing.status.holds { return .takenBy(existing.name.isEmpty ? "another driver" : existing.name) }
        stormStopClaims[i] = mine   // skipped or released: free to take
        return .claimed
    }

    /// The office lets go of a claim, so the stop is free again. False when there was nothing to release.
    @discardableResult
    public mutating func releaseStormStop(runID: UUID, siteID: UUID, now: Date) -> Bool {
        let id = StormStopClaim.claimID(stormRunID: runID, siteID: siteID)
        guard let i = stormStopClaims.firstIndex(where: { $0.id == id }), stormStopClaims[i].status == .claimed else { return false }
        stormStopClaims[i].status = .released
        stormStopClaims[i].updatedAt = max(now, stormStopClaims[i].updatedAt)
        return true
    }

    /// Brings this driver's claims in line with their route run (called whenever Drive mode saves its record): a stop
    /// checked in, done or skipped is claimed with that status. Returns the stops someone else already holds.
    public mutating func syncStormClaims(from run: RouteRun, runID: UUID, routeID: UUID, memberID: UUID?, name: String,
                                         now: Date) -> [(siteID: UUID, takenBy: String)] {
        var taken: [(UUID, String)] = []
        for stop in run.stops {
            guard let siteID = stop.siteID else { continue }
            let status: StormStopClaim.Status
            switch stop.state {
            case .pending: continue
            case .arrived: status = .claimed
            case .done: status = .done
            case .skipped:
                // "Taken by X" is this app's own mark for a stop someone else holds: nothing to claim.
                if StormRouteOrder.isOtherDriverMark(stop.skipReason) { continue }
                status = .skipped
            }
            if case .takenBy(let who) = claimStormStop(runID: runID, routeID: routeID, siteID: siteID, memberID: memberID,
                                                        name: name, status: status, now: stop.finishedAt ?? stop.arrivedAt ?? now) {
                taken.append((siteID, who))
            }
        }
        return taken
    }
}

// MARK: - Making and dispatching a storm from routes

extension AppData {
    /// The routes of the storm in progress (empty for a storm started from ticked sites).
    public var activeStormRoutes: [StormRoutePlan] { activeStormRun?.routes ?? [] }

    /// The storm route with this id in the storm in progress.
    public func activeStormRoute(_ id: UUID) -> StormRoutePlan? { activeStormRoutes.first { $0.id == id } }

    /// Routes of the storm in progress sent to the person signed in on this phone.
    public var stormRoutesDispatchedToMe: [StormRoutePlan] {
        guard let me = currentMember?.id else { return [] }
        return activeStormRoutes.filter { $0.isDispatched && $0.crewMemberIDs.contains(me) }
    }

    /// Starts a storm from saved routes (and extra properties). Each route keeps its order and crew; a property already
    /// on an earlier route is not repeated; extra properties not on any route become an "Extra stops" route. Makes a
    /// storm job at each property, assigned to its route's crew. With `dispatch`, every route that has a crew is sent
    /// to it at once. `forecast` is saved on the storm as the forecast in effect.
    @discardableResult
    public mutating func startStormFromRoutes(baseName: String, expectedInches: Double, routes: [StormRouteDraft],
                                              extraSiteIDs: [UUID] = [], forecast: StormDispatchForecast?, dispatch: Bool,
                                              dispatcherName: String, now: Date) throws -> StormRun {
        guard activeStormRun == nil else { throw StormModeError.stormAlreadyActive }
        let known = Set(sites.map(\.id))
        let crewKnown = Set(team.filter { $0.status != .disabled }.map(\.id))
        var used = Set<UUID>()
        var plans: [StormRoutePlan] = []
        for draft in routes {
            var stops: [UUID] = []
            for id in draft.siteIDs where known.contains(id) && used.insert(id).inserted { stops.append(id) }
            guard !stops.isEmpty else { continue }
            var crew: [UUID] = []
            for id in draft.crewMemberIDs where crewKnown.contains(id) && !crew.contains(id) { crew.append(id) }
            let name = SavedRoute.cleanName(draft.name)
            plans.append(StormRoutePlan(name: name.isEmpty ? "Route \(plans.count + 1)" : name, savedRouteID: draft.savedRouteID,
                                        siteIDs: stops, crewMemberIDs: crew))
        }
        var extras: [UUID] = []
        for id in extraSiteIDs where known.contains(id) && used.insert(id).inserted { extras.append(id) }
        if !extras.isEmpty { plans.append(StormRoutePlan(name: "Extra stops", siteIDs: extras)) }
        guard !plans.isEmpty else { throw StormModeError.noSitesChosen }

        var next = self
        let inches = max(0, expectedInches)
        let storm = next.stormEventForStart(baseName: baseName, inches: inches, now: now)
        let siteByID = Dictionary(sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var jobIDs: [UUID] = []
        var allSites: [UUID] = []
        for i in plans.indices {
            if dispatch, !plans[i].crewMemberIDs.isEmpty {
                plans[i].dispatchedAt = now
                plans[i].dispatchedBy = dispatcherName
            }
            for siteID in plans[i].siteIDs {
                guard let site = siteByID[siteID] else { continue }
                let customer: UUID? = next.customers.contains(where: { $0.id == site.customerID }) ? site.customerID : nil
                // Assigned only once dispatched: until then a crew phone does not get the route.
                let job = try next.addJob(title: "Plow, storm \(storm.name)", kind: .snowPlowing, customerID: customer, siteID: siteID,
                                          start: now, durationMinutes: 30,
                                          assigneeIDs: plans[i].isDispatched ? plans[i].crewMemberIDs : [],
                                          notes: site.instructions, now: now)
                jobIDs.append(job.id)
                allSites.append(siteID)
            }
        }
        let run = StormRun(stormID: storm.id, stormName: storm.name, startedAt: now, expectedInches: inches, siteIDs: allSites,
                           jobIDs: jobIDs, routes: plans, dispatchForecast: forecast)
        next.stormRuns.append(run)
        self = next
        return run
    }

    private mutating func changeStormRoute(_ routeID: UUID, _ change: (inout StormRoutePlan, StormRun) throws -> Void) throws {
        guard let r = stormRuns.lastIndex(where: { $0.isActive }) else { throw StormDispatchError.noActiveStorm }
        guard let i = stormRuns[r].routes?.firstIndex(where: { $0.id == routeID }), var plan = stormRuns[r].routes?[i] else {
            throw StormDispatchError.routeNotFound
        }
        try change(&plan, stormRuns[r])
        stormRuns[r].routes?[i] = plan
    }

    /// The storm jobs at a route's properties get the route's crew, so their phones receive them.
    private mutating func assignStormJobs(of plan: StormRoutePlan, in run: StormRun) {
        let wanted = Set(plan.siteIDs)
        for i in jobs.indices where run.jobIDs.contains(jobs[i].id) {
            guard let site = jobs[i].siteID, wanted.contains(site) else { continue }
            jobs[i].assigneeIDs = plan.crewMemberIDs
        }
    }

    /// Sends one route to its crew (or the crew given here): assigns its storm jobs to them and stamps the dispatch.
    public mutating func dispatchStormRoute(_ routeID: UUID, crew: [UUID]? = nil, by name: String, now: Date) throws {
        let active = Set(team.filter { $0.status != .disabled }.map(\.id))
        var sent: StormRoutePlan?
        var inRun: StormRun?
        try changeStormRoute(routeID) { plan, run in
            if let crew {
                var clean: [UUID] = []
                for id in crew where active.contains(id) && !clean.contains(id) { clean.append(id) }
                plan.crewMemberIDs = clean
            }
            guard !plan.crewMemberIDs.isEmpty else { throw StormDispatchError.noCrew }
            plan.dispatchedAt = now
            plan.dispatchedBy = name
            sent = plan
            inRun = run
        }
        if let sent, let inRun { assignStormJobs(of: sent, in: inRun) }
    }

    /// Changes who drives a route. A route already sent goes to the new crew at once.
    public mutating func setStormRouteCrew(_ routeID: UUID, crew: [UUID], by name: String, now: Date) throws {
        guard let plan = activeStormRoute(routeID) else { throw StormDispatchError.routeNotFound }
        if plan.isDispatched, !crew.isEmpty {
            try dispatchStormRoute(routeID, crew: crew, by: name, now: now)
            return
        }
        let active = Set(team.filter { $0.status != .disabled }.map(\.id))
        try changeStormRoute(routeID) { plan, _ in
            var clean: [UUID] = []
            for id in crew where active.contains(id) && !clean.contains(id) { clean.append(id) }
            plan.crewMemberIDs = clean
            if clean.isEmpty { plan.dispatchedAt = nil; plan.dispatchedBy = nil }
        }
        if let plan = activeStormRoute(routeID), let run = activeStormRun { assignStormJobs(of: plan, in: run) }
    }

    /// Sends every route that has a crew and was not sent yet. Returns how many went out.
    @discardableResult
    public mutating func dispatchAllStormRoutes(by name: String, now: Date) -> Int {
        var count = 0
        for plan in activeStormRoutes where !plan.isDispatched && !plan.crewMemberIDs.isEmpty {
            if (try? dispatchStormRoute(plan.id, by: name, now: now)) != nil { count += 1 }
        }
        return count
    }

    /// The office puts a route's remaining stops in a new order. Stops already done or skipped stay where they are, at
    /// the front; stops left out of `remainingOrder` keep their old order after the ones given.
    public mutating func reorderStormRoute(_ routeID: UUID, remainingOrder: [UUID], now: Date) throws {
        guard let run = activeStormRun, let plan = activeStormRoute(routeID) else { throw StormDispatchError.routeNotFound }
        let status = StormBoard.siteStatuses(run: run, data: self)
        let closed = plan.siteIDs.filter { status[$0]?.isClosed ?? false }
        let open = plan.siteIDs.filter { !(status[$0]?.isClosed ?? false) }
        let openSet = Set(open)
        var seen = Set<UUID>()
        let given = remainingOrder.filter { openSet.contains($0) && seen.insert($0).inserted }
        let newOrder = closed + given + open.filter { !seen.contains($0) }
        guard newOrder != plan.siteIDs else { return }
        try changeStormRoute(routeID) { p, _ in
            p.siteIDs = newOrder
            p.orderRevision += 1
            p.orderChangedAt = now
        }
    }
}

public enum StormDispatch {
    /// Routes dispatched to `memberID` in `after` that were not dispatched (at that time) in `before`: what a crew phone
    /// announces when team sync brings them.
    public static func newDispatches(before: AppData, after: AppData, memberID: UUID?) -> [StormRoutePlan] {
        guard let me = memberID, let run = after.activeStormRun else { return [] }
        let old = Dictionary((before.stormRuns.first { $0.id == run.id }?.routes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return (run.routes ?? []).filter { plan in
            guard plan.isDispatched, plan.crewMemberIDs.contains(me) else { return false }
            guard let was = old[plan.id] else { return true }
            return !(was.isDispatched && was.crewMemberIDs.contains(me)) || was.dispatchedAt != plan.dispatchedAt
        }
    }

    /// "Storm Jan 3: Crew 1 is ready, 12 stops."
    public static func readyText(_ plan: StormRoutePlan, stormName: String) -> (title: String, body: String) {
        let n = plan.siteIDs.count
        return ("Storm \(stormName): \(plan.name) is ready", "\(n) stop\(n == 1 ? "" : "s"). Open Ridgeline Ops to start it in Drive mode.")
    }
}

// MARK: - The crew's route run

public enum StormRouteOrder {
    /// The skip reasons this app gives a stop another driver holds or already did.
    public static let takenPrefix = "Taken by "
    public static let doneByPrefix = "Done by "

    /// True for a stop this app marked because another driver has it, not one the driver skipped.
    public static func isOtherDriverMark(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return reason.hasPrefix(takenPrefix) || reason.hasPrefix(doneByPrefix)
    }

    /// The stops of a storm route for Drive mode, in the route's order, each linked to its storm job (so Done also
    /// finishes the job). Properties with no map location are left out. Stop ids are property ids, like saved routes.
    public static func stops(for plan: StormRoutePlan, run: StormRun, data: AppData) -> [RouteRun.Stop] {
        let siteByID = Dictionary(data.sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stormJobs = data.jobs.filter { run.jobIDs.contains($0.id) }
        var seen = Set<UUID>()
        return plan.siteIDs.compactMap { id in
            guard seen.insert(id).inserted, let site = siteByID[id], let lat = site.latitude, let lon = site.longitude else { return nil }
            let job = stormJobs.first { $0.siteID == id }
            let who = data.customers.first { $0.id == site.customerID }?.name ?? ""
            return RouteRun.Stop(id: site.id, jobID: job?.id, siteID: site.id, customerID: site.customerID,
                                 title: who.isEmpty ? RouteText.addressLines(site.address).street : who,
                                 address: site.address, coordinate: Coordinate(latitude: lat, longitude: lon))
        }
    }

    /// "Storm Jan 3 · Crew 1": the route run's name in Drive mode and in its record.
    public static func runName(_ plan: StormRoutePlan, stormName: String) -> String { "Storm \(stormName) · \(plan.name)" }

    /// A new route run for a storm route: its stops, with stops already done this storm marked done and stops another
    /// driver holds marked "Taken by X".
    public static func newRun(for plan: StormRoutePlan, run: StormRun, data: AppData, me: StormClaimant, now: Date,
                              calendar: Calendar = .current) -> RouteRun {
        var r = RouteRun(date: now, stops: stops(for: plan, run: run, data: data), now: now, calendar: calendar)
        r.savedRouteID = plan.id
        r.savedRouteName = runName(plan, stormName: run.stormName)
        return apply(plan: plan, run: run, data: data, me: me, to: r, now: now, force: true)
    }

    /// Lines a crew phone's route run up with the office: stops another driver holds are marked "Taken by X", stops
    /// done this storm (by anyone) are marked done, a stop released back to the route comes back, and when the office
    /// changed the order since this run last saw it, the stops still to do follow the new order (done and skipped stops
    /// keep their place). Runs again and again without changing anything more.
    public static func apply(plan: StormRoutePlan, run stormRun: StormRun, data: AppData, me: StormClaimant, to run: RouteRun,
                             now: Date, force: Bool = false) -> RouteRun {
        guard !run.isEnded else { return run }
        var r = run
        let claims = Dictionary(data.stormStopClaims(runID: stormRun.id).map { ($0.siteID, $0) }, uniquingKeysWith: { a, _ in a })
        let doneVisits = Set(data.visitLog.entries.map(\.record).filter { $0.stormID == stormRun.stormName && $0.status == .completed }.map(\.siteID))
        for stop in r.stops {
            guard let site = stop.siteID else { continue }
            let claim = claims[site]
            let othersHold = claim.map { $0.status.holds && !me.matches($0) } ?? false
            let takenMark = stop.state == .skipped && isOtherDriverMark(stop.skipReason)
            if othersHold, let claim, stop.state == .pending || stop.state == .arrived {
                let who = claim.name.isEmpty ? "another driver" : claim.name
                r.skip(stop.id, reason: (claim.status == .done ? doneByPrefix : takenPrefix) + who, at: now)
            } else if takenMark && !othersHold && !doneVisits.contains(site) {
                r.reopen(stop.id, at: now)          // the office released it: back on the route
            } else if stop.state == .pending, doneVisits.contains(site), !(claim.map(me.matches) ?? false) {
                r.skip(stop.id, reason: doneByPrefix + "another driver", at: now)
            }
        }
        if force || plan.orderRevision > (r.stormOrderRevision ?? -1) {
            let index = Dictionary(plan.siteIDs.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
            let closed = r.stops.filter { !$0.isOpen }
            let open = r.stops.enumerated().filter { $0.element.isOpen }.sorted { a, b in
                let ia = a.element.siteID.flatMap { index[$0] } ?? Int.max
                let ib = b.element.siteID.flatMap { index[$0] } ?? Int.max
                return ia != ib ? ia < ib : a.offset < b.offset
            }.map(\.element)
            let target = closed + open
            if target.map(\.id) != r.stops.map(\.id) {
                for (i, stop) in target.enumerated() { r.move(stop.id, to: i, at: now) }
            }
            // Properties the office added to the route after this run started go on the end.
            let have = Set(r.stops.compactMap(\.siteID))
            let added = stops(for: plan, run: stormRun, data: data).filter { !have.contains($0.id) }
            if !added.isEmpty { r.addNewStops(added, at: now) }
            r.stormOrderRevision = plan.orderRevision
        }
        return r
    }
}

/// Who is driving on this phone, to tell their own claims from other drivers'.
public struct StormClaimant: Equatable, Sendable {
    public var memberID: UUID?
    public var name: String

    public init(memberID: UUID?, name: String) {
        self.memberID = memberID
        self.name = name
    }

    public func matches(_ claim: StormStopClaim) -> Bool {
        if let memberID { return claim.memberID == memberID }
        return claim.memberID == nil && claim.name.lowercased() == name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - The live board

/// Where one stop of a storm stands.
public enum StormStopState: Equatable, Sendable {
    case remaining
    /// Checked in: someone is working on it.
    case working(by: String, since: Date)
    case done(by: String?, at: Date?)
    case skipped(reason: String, at: Date?)

    public var isClosed: Bool {
        switch self {
        case .done, .skipped: return true
        case .remaining, .working: return false
        }
    }
}

/// One stop on the board.
public struct StormBoardStop: Identifiable, Equatable, Sendable {
    public var id: UUID { siteID }
    public let siteID: UUID
    public let title: String
    public let address: String
    public let state: StormStopState
}

/// One route's line on the live board.
public struct StormBoardRow: Identifiable, Equatable, Sendable {
    public var id: UUID { route.id }
    public let route: StormRoutePlan
    public let crewNames: [String]
    public let stops: [StormBoardStop]
    public let done: Int
    public let skipped: Int
    public let remaining: Int
    /// The stop being worked on, or the next one to do.
    public let current: StormBoardStop?
    public let lastUpdate: Date?
    /// When the route should be finished at the pace so far. Nil when it is finished or nothing has started.
    public let finishETA: Date?
    public let secondsPerStop: Double

    public var total: Int { stops.count }
    public var isFinished: Bool { total > 0 && remaining == 0 }
    /// "7 of 12 done"
    public var progressText: String { "\(done) of \(total) done" }
}

public enum StormBoard {
    /// Pace used before a route has two finished stops: drive and work time per stop.
    public static let defaultSecondsPerStop: Double = 15 * 60

    /// Every property of the storm and where it stands: done (a completed visit this storm, a done claim or its storm
    /// job marked done), skipped, being worked on (a claim from a check-in), or still to do.
    public static func siteStatuses(run: StormRun, data: AppData) -> [UUID: StormStopState] {
        let records = data.visitLog.entries.map(\.record).filter { $0.stormID == run.stormName }
        let claims = Dictionary(data.stormStopClaims(runID: run.id).map { ($0.siteID, $0) }, uniquingKeysWith: { a, _ in a })
        let jobs = data.jobs.filter { run.jobIDs.contains($0.id) }
        var allSites = run.siteIDs
        for plan in run.routes ?? [] { allSites += plan.siteIDs }
        var out: [UUID: StormStopState] = [:]
        for site in Set(allSites) {
            let visits = records.filter { $0.siteID == site }
            let claim = claims[site]
            if let v = visits.filter({ $0.status == .completed }).max(by: { ($0.departure ?? $0.arrival) < ($1.departure ?? $1.arrival) }) {
                let crew = v.allCrewNames.joined(separator: ", ")
                out[site] = .done(by: crew.isEmpty ? v.crewMemberName : crew, at: v.departure ?? v.arrival)
            } else if let claim, claim.status == .done {
                out[site] = .done(by: claim.name, at: claim.updatedAt)
            } else if jobs.contains(where: { $0.siteID == site && $0.status == .done }) {
                out[site] = .done(by: nil, at: nil)
            } else if let claim, claim.status == .claimed {
                out[site] = .working(by: claim.name, since: claim.claimedAt)
            } else if let v = visits.last(where: { if case .skipped = $0.status { return true } else { return false } }) {
                if case .skipped(let reason) = v.status { out[site] = .skipped(reason: reason, at: v.departure ?? v.arrival) }
            } else if let claim, claim.status == .skipped {
                out[site] = .skipped(reason: "Could not service", at: claim.updatedAt)
            } else if jobs.contains(where: { $0.siteID == site && $0.status == .cancelled }) {
                out[site] = .skipped(reason: "Cancelled", at: nil)
            } else {
                out[site] = .remaining
            }
        }
        return out
    }

    /// The board: one row per route of the storm, in the storm's order. A storm started from ticked sites shows as one
    /// route of all its sites.
    public static func rows(run: StormRun, data: AppData, now: Date) -> [StormBoardRow] {
        let statuses = siteStatuses(run: run, data: data)
        let siteByID = Dictionary(data.sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let plans = run.routes ?? [StormRoutePlan(id: run.id, name: "All stops", siteIDs: run.siteIDs, dispatchedAt: run.startedAt)]
        let claims = data.stormStopClaims(runID: run.id)
        let records = data.visitLog.entries.map(\.record).filter { $0.stormID == run.stormName }
        return plans.map { plan in
            var seen = Set<UUID>()
            let stops: [StormBoardStop] = plan.siteIDs.compactMap { id in
                guard seen.insert(id).inserted else { return nil }
                let site = siteByID[id]
                let who = site.flatMap { s in data.customers.first { $0.id == s.customerID }?.name } ?? ""
                let street = RouteText.addressLines(site?.address ?? "").street
                return StormBoardStop(siteID: id, title: who.isEmpty ? (street.isEmpty ? "Property" : street) : who,
                                      address: site?.address ?? "", state: statuses[id] ?? .remaining)
            }
            let ids = Set(stops.map(\.siteID))
            let done = stops.filter { if case .done = $0.state { return true } else { return false } }.count
            let skipped = stops.filter { if case .skipped = $0.state { return true } else { return false } }.count
            let remaining = stops.count - done - skipped
            let crew = data.team.filter { plan.crewMemberIDs.contains($0.id) }.map(\.name)
            let routeRuns = data.routeRunRecords.filter { $0.routeID == plan.id }
            // Last time anything was heard from the route: a visit, a claim, or its route run record.
            var times: [Date] = []
            times += records.filter { ids.contains($0.siteID) }.map { $0.departure ?? $0.arrival }
            times += claims.filter { ids.contains($0.siteID) }.map(\.updatedAt)
            times += routeRuns.map(\.updatedAt)
            let lastUpdate = times.filter { $0 <= now.addingTimeInterval(300) }.max()
            let current = stops.first { if case .working = $0.state { return true } else { return false } }
                ?? (remaining > 0 ? stops.first { $0.state == .remaining } : nil)
            let doneTimes = stops.compactMap { s -> Date? in if case .done(_, let at) = s.state { return at } else { return nil } }.sorted()
            let pace = Self.pace(doneTimes: doneTimes, startedAt: routeRuns.map(\.startedAt).min() ?? plan.dispatchedAt)
            var eta: Date?
            if remaining > 0, plan.isDispatched || !doneTimes.isEmpty {
                let from = max(now, doneTimes.last ?? now)
                eta = from.addingTimeInterval(Double(remaining) * pace)
            }
            return StormBoardRow(route: plan, crewNames: crew, stops: stops, done: done, skipped: skipped, remaining: remaining,
                                 current: current, lastUpdate: lastUpdate, finishETA: eta, secondsPerStop: pace)
        }
    }

    /// Seconds per stop so far: the time between the first and last finished stop over the stops in between, or from the
    /// start to the only finished stop; the default before that. Kept between 3 and 90 minutes.
    public static func pace(doneTimes: [Date], startedAt: Date?) -> Double {
        let sorted = doneTimes.sorted()
        var seconds: Double?
        if sorted.count >= 2, let first = sorted.first, let last = sorted.last {
            seconds = last.timeIntervalSince(first) / Double(sorted.count - 1)
        } else if let only = sorted.first, let start = startedAt, only > start {
            seconds = only.timeIntervalSince(start)
        }
        guard let s = seconds, s.isFinite, s > 0 else { return defaultSecondsPerStop }
        return min(max(s, 3 * 60), 90 * 60)
    }

    /// Totals over every route: done, skipped, remaining, total.
    public static func totals(_ rows: [StormBoardRow]) -> StormProgress {
        StormProgress(total: rows.reduce(0) { $0 + $1.total }, done: rows.reduce(0) { $0 + $1.done },
                      skipped: rows.reduce(0) { $0 + $1.skipped })
    }

    /// "Updated just now", "Updated 4 min ago", "No update yet".
    public static func updatedText(_ at: Date?, now: Date) -> String {
        guard let at else { return "No update yet" }
        let s = max(0, now.timeIntervalSince(at))
        if s < 60 { return "Updated just now" }
        if s < 3600 { return "Updated \(Int(s / 60)) min ago" }
        return "Updated \(Int(s / 3600)) hr ago"
    }
}
