import Foundation

// Live arrival times for the client pages, worked out on the crew's phone while it shows its truck to clients.
// Each property's time on site is the crew's own average there (from auto check-in and the visit log), and the drive
// times are the ones measured at the last Optimize, or the offline estimate. Pure logic, tested here; the app feeds it
// the phone's position and sends the result to the server (PUT /v1/portal/eta).

// MARK: - Time on site per property

/// One visit with a known arrival and departure.
public struct OnSiteVisit: Equatable, Sendable {
    public let arrivedAt: Date
    public let leftAt: Date

    public init(arrivedAt: Date, leftAt: Date) {
        self.arrivedAt = arrivedAt
        self.leftAt = leftAt
    }

    public var minutes: Double { leftAt.timeIntervalSince(arrivedAt) / 60 }
}

public enum ServiceTimeAverage {
    /// Only the most recent visits count, so a property that got quicker (a new blower, a smaller crew) shows it soon.
    public static let recentVisits = 10
    /// Shorter than this is a drive-by or a check-in mistake, not a visit.
    public static let minimumMinutes = 2.0
    /// Longer than this many times the median is a forgotten check-out.
    public static let outlierFactor = 4.0
    /// Nothing longer than this is a visit (a phone left at a site overnight).
    public static let maximumMinutes = 12.0 * 60

    /// A robust average of visit lengths in minutes, newest first: the last `recentVisits` real visits, without the
    /// ones over `outlierFactor` times their median. Nil when there are none.
    public static func robustMinutes(_ newestFirst: [Double]) -> Double? {
        let recent = Array(newestFirst.filter { $0.isFinite && $0 >= minimumMinutes && $0 <= maximumMinutes }.prefix(recentVisits))
        guard !recent.isEmpty else { return nil }
        let sorted = recent.sorted()
        let mid = sorted.count / 2
        let median = sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        let kept = recent.filter { $0 <= median * outlierFactor }
        guard !kept.isEmpty else { return nil }
        return kept.reduce(0, +) / Double(kept.count)
    }
}

extension AppData {
    /// Visits at `siteID` with both an arrival and a departure, newest first: automatic check-ins saved on the jobs, then
    /// visit-log records with a departure that are not the same visit (an arrival within 5 minutes of a check-in's).
    /// Skipped visits are left out.
    public func onSiteVisits(forSite siteID: UUID) -> [OnSiteVisit] {
        var out: [OnSiteVisit] = []
        for job in jobs where job.siteID == siteID && !job.isTask {
            for c in (job.checkIns ?? [:]).values {
                if let left = c.departedAt { out.append(OnSiteVisit(arrivedAt: c.arrivedAt, leftAt: left)) }
            }
        }
        let checkInArrivals = out.map(\.arrivedAt)
        for r in visitLog.records(forSite: siteID) {
            guard case .completed = r.status, let left = r.departure, left > r.arrival else { continue }
            if checkInArrivals.contains(where: { abs($0.timeIntervalSince(r.arrival)) < 300 }) { continue }
            out.append(OnSiteVisit(arrivedAt: r.arrival, leftAt: left))
        }
        return out.sorted { $0.arrivedAt > $1.arrivedAt }
    }

    /// The crew's own average time on site at `siteID` (see `ServiceTimeAverage`), or nil with no usable history.
    public func averageServiceMinutes(forSite siteID: UUID) -> Double? {
        ServiceTimeAverage.robustMinutes(onSiteVisits(forSite: siteID).map(\.minutes))
    }

    /// Minutes on site for a stop: the site's own average, else the job's planned length, else the route's default
    /// time on site. Kept between 1 and 240 minutes, like the planner.
    public func serviceMinutes(forSite siteID: UUID?, plannedMinutes: Int?) -> Double {
        let raw = siteID.flatMap { averageServiceMinutes(forSite: $0) }
            ?? plannedMinutes.map { Double($0) }
            ?? Double(routeSettings.defaultServiceMinutes)
        return min(max(raw, 1), 240)
    }
}

// MARK: - The crew's route for the rest of the day

/// One stop still to do on this crew's route.
public struct LiveStop: Equatable, Sendable {
    /// The job id, or the one-off stop's id.
    public let id: UUID
    /// Nil for a one-off stop (the dump, the salt yard): it costs time but has no client page.
    public let siteID: UUID?
    public let coordinate: Coordinate
    public let serviceMinutes: Double
    /// When automatic check-in saw the crew arrive here today, while they have not left yet.
    public let arrivedAt: Date?

    public init(id: UUID, siteID: UUID?, coordinate: Coordinate, serviceMinutes: Double, arrivedAt: Date? = nil) {
        self.id = id
        self.siteID = siteID
        self.coordinate = coordinate
        self.serviceMinutes = serviceMinutes
        self.arrivedAt = arrivedAt
    }
}

/// What one crew phone still has to do on `day`, and what it finished.
public struct LiveCrewRoute: Equatable, Sendable {
    public let day: String
    /// Not done, in the order the crew drives.
    public let stops: [LiveStop]
    /// Client sites finished today on this route, with when the crew left (or the visit was logged as done).
    public let doneSites: [UUID: Date]

    public init(day: String, stops: [LiveStop], doneSites: [UUID: Date] = [:]) {
        self.day = day
        self.stops = stops
        self.doneSites = doneSites
    }
}

extension AppData {
    /// True when `job` is on the route this phone drives: an employee's own jobs and jobs given to nobody; for the
    /// owner, jobs given to nobody (jobs given to a crew member are timed from that crew member's phone).
    public func isOnMyLiveRoute(_ job: Job) -> Bool {
        guard !job.isTask, can(.logVisits) else { return false }
        if job.assigneeIDs.isEmpty { return true }
        guard !isOwnerSession, let me = currentMember?.id else { return false }
        return job.assigneeIDs.contains(me)
    }

    /// This phone's route for the rest of `day`: the planner's stops in the saved order, only this crew's, each with
    /// its time on site (`serviceMinutes(forSite:plannedMinutes:)`). A stop the crew already arrived at and left counts
    /// as done even when the job is not marked done yet.
    public func liveCrewRoute(on day: Date, calendar: Calendar = .current) -> LiveCrewRoute {
        let dayJobs = jobs(on: day, calendar: calendar).filter { isOnMyLiveRoute($0) }
        let byID = Dictionary(dayJobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let me = isOwnerSession ? nil : currentMember?.id
        let myAdHoc = Dictionary(adHocStops(on: day, calendar: calendar).filter { $0.createdBy == me }.map { ($0.id, $0) },
                                 uniquingKeysWith: { a, _ in a })
        var done: [UUID: Date] = [:]
        var stops: [LiveStop] = []
        for stop in orderedPlannerStops(on: day, calendar: calendar) {
            if let job = byID[stop.id] {
                let check = job.checkIn(on: day, calendar: calendar)
                if let site = job.siteID, let left = check?.departedAt {
                    done[site] = max(done[site] ?? left, left)
                    continue
                }
                stops.append(LiveStop(id: job.id, siteID: job.siteID, coordinate: stop.coordinate,
                                      serviceMinutes: serviceMinutes(forSite: job.siteID, plannedMinutes: job.durationMinutes),
                                      arrivedAt: check?.arrivedAt))
            } else if let ad = myAdHoc[stop.id] {
                stops.append(LiveStop(id: ad.id, siteID: nil, coordinate: ad.coordinate, serviceMinutes: Double(min(max(ad.serviceMinutes, 1), 240))))
            }
        }
        // Finished jobs: when the crew left, or else the last visit logged there that day.
        for job in dayJobs where job.status == .done {
            guard let site = job.siteID else { continue }
            let left = job.checkIn(on: day, calendar: calendar)?.departedAt
                ?? visitLog.records(forSite: site).filter { calendar.isDate($0.arrival, inSameDayAs: day) }
                    .map { $0.departure ?? $0.arrival }.max()
            if let left { done[site] = max(done[site] ?? left, left) }
        }
        // A second, still open job at the same site keeps it on the route.
        for s in stops { if let site = s.siteID { done[site] = nil } }
        return LiveCrewRoute(day: Job.dayKey(day, calendar: calendar), stops: stops, doneSites: done)
    }
}

// MARK: - Arrival times from the phone's position

/// One client site's live arrival time.
public struct SiteETA: Equatable, Sendable {
    public let siteID: UUID
    /// When the crew gets there; for the site they are at now, when they arrived.
    public let arrival: Date
    public let windowStart: Date
    public let windowEnd: Date
    /// Client stops still to do before this one (the one being worked on counts).
    public let stopsAhead: Int
    /// The crew is at this property now.
    public let onSite: Bool

    public init(siteID: UUID, arrival: Date, windowStart: Date, windowEnd: Date, stopsAhead: Int, onSite: Bool) {
        self.siteID = siteID
        self.arrival = arrival
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.stopsAhead = stopsAhead
        self.onSite = onSite
    }
}

public enum LiveETAEngine {
    /// A position older than this is not live any more: the client pages go back to the planned window.
    public static let staleAfterSeconds: Double = 300
    /// Inside this distance of a stop counts as being there (the same circle as automatic check-in).
    public static let onSiteRadiusMeters: Double = 60
    /// However long the crew has been on site, at least this much work is assumed to be left.
    public static let minimumRemainingServiceSeconds: Double = 120
    /// Positions this inaccurate or worse are not used.
    public static let maxAccuracyMeters: Double = 200

    /// Plus or minus max(5 minutes, 15% of the time until arrival), so the window narrows as the truck gets close, and
    /// a little wider for a position that is a few minutes old.
    public static func window(arrival: Date, now: Date, positionAgeSeconds: Double = 0) -> (start: Date, end: Date) {
        let until = max(arrival.timeIntervalSince(now), 0)
        let spread = max(300, until * 0.15) + max(positionAgeSeconds - 60, 0)
        return (arrival.addingTimeInterval(-spread), arrival.addingTimeInterval(spread))
    }

    /// A drive time Apple Maps measured from an earlier position, brought up to date for where the truck is now, in
    /// proportion to the straight-line distance still to go. Saves asking Apple again on every position.
    public static func scaledLeg(measuredSeconds: Double, measuredFrom: Coordinate, now here: Coordinate, to target: Coordinate) -> Double {
        let then = Geo.distanceMeters(measuredFrom, target)
        guard then > 1 else { return 0 }
        return max(measuredSeconds * min(Geo.distanceMeters(here, target) / then, 1.5), 0)
    }

    /// Live arrival times for the client sites on `route`, from the phone's position at `position`, or nil when there
    /// is no usable position or it is more than 5 minutes old (then the planned window stays on the pages).
    /// - Parameters:
    ///   - provider: drive times between stops (the last Optimize's when there is one) and from the truck to the next
    ///     stop when `liveLegSeconds` is nil.
    ///   - liveLegSeconds: a measured drive time from the truck to the first stop not yet arrived at (Apple Maps).
    public static func compute(route: LiveCrewRoute, position: LocationFix?, now: Date, provider: DriveTimeProvider,
                               liveLegSeconds: Double? = nil) -> [SiteETA]? {
        guard let position, position.accuracyMeters >= 0, position.accuracyMeters < maxAccuracyMeters else { return nil }
        let age = now.timeIntervalSince(position.timestamp)
        guard age <= staleAfterSeconds, age >= -60 else { return nil }
        let here = position.coordinate

        // The stop the crew is at: the one checked in to and not left, or else the nearest one inside the circle.
        var stops = route.stops
        let distances = stops.map { Geo.distanceMeters(here, $0.coordinate) }
        let checkedIn = stops.firstIndex(where: { $0.arrivedAt != nil })
        let inside = distances.indices.filter { distances[$0] <= onSiteRadiusMeters }.min(by: { distances[$0] < distances[$1] })
        let atIndex = checkedIn ?? inside
        if let i = atIndex, i > 0 { stops.insert(stops.remove(at: i), at: 0) }

        var clock = now
        var from = here
        var ahead = 0
        var seen = Set<UUID>()
        var out: [SiteETA] = []
        for (i, stop) in stops.enumerated() {
            let onSite = i == 0 && atIndex != nil
            let arrival: Date
            if onSite {
                let since = min(stop.arrivedAt ?? now, now)
                arrival = since
                let left = max(stop.serviceMinutes * 60 - now.timeIntervalSince(since), minimumRemainingServiceSeconds)
                clock = now.addingTimeInterval(left)
            } else {
                let drive = (i == 0 ? liveLegSeconds : nil) ?? provider.seconds(from: from, to: stop.coordinate)
                arrival = clock.addingTimeInterval(max(drive, 0))
                clock = arrival.addingTimeInterval(stop.serviceMinutes * 60)
            }
            from = stop.coordinate
            guard let site = stop.siteID else { continue }
            guard seen.insert(site).inserted else { continue }
            let w: (start: Date, end: Date) = onSite ? (start: arrival, end: arrival)
                : window(arrival: arrival, now: now, positionAgeSeconds: max(age, 0))
            out.append(SiteETA(siteID: site, arrival: arrival, windowStart: w.start, windowEnd: w.end, stopsAhead: ahead, onSite: onSite))
            ahead += 1
        }
        return out
    }
}

// MARK: - When to send

/// What was last sent to the server, to decide whether a new send is worth it.
public struct LiveETAPublishState: Equatable, Sendable {
    public let sentAt: Date
    public let etas: [UUID: SiteETA]
    public let done: Set<UUID>

    public init(sentAt: Date, etas: [SiteETA], done: Set<UUID>) {
        self.sentAt = sentAt
        self.etas = Dictionary(etas.map { ($0.siteID, $0) }, uniquingKeysWith: { a, _ in a })
        self.done = done
    }
}

public enum LiveETAThrottle {
    /// Never more often than this.
    public static let minimumIntervalSeconds: Double = 60
    /// Always at least this often while sharing, so the server knows the times are still live.
    public static let refreshIntervalSeconds: Double = 300
    /// A move smaller than this is not worth a send.
    public static let significantChangeSeconds: Double = 120

    /// Send when nothing was sent yet, or (at most once a minute) when a stop was finished or arrived at, the stops
    /// changed, an arrival moved by 2 minutes or more, or 5 minutes passed.
    public static func shouldPublish(last: LiveETAPublishState?, etas: [SiteETA], done: Set<UUID>, now: Date) -> Bool {
        guard let last else { return true }
        let since = now.timeIntervalSince(last.sentAt)
        if since < minimumIntervalSeconds { return false }
        if since >= refreshIntervalSeconds || done != last.done || Set(etas.map(\.siteID)) != Set(last.etas.keys) { return true }
        return etas.contains { e in
            guard let old = last.etas[e.siteID] else { return true }
            return old.onSite != e.onSite || old.stopsAhead != e.stopsAhead
                || abs(old.arrival.timeIntervalSince(e.arrival)) >= significantChangeSeconds
        }
    }
}

// MARK: - What is sent

/// One page's live arrival, times in milliseconds since 1970.
public struct PortalSiteETA: Codable, Equatable, Sendable {
    public let arrival: Int64?
    public let windowStart: Int64?
    public let windowEnd: Int64?
    public let stopsAhead: Int?
    public let onSite: Bool
    public let doneAt: Int64?

    public init(arrival: Int64?, windowStart: Int64?, windowEnd: Int64?, stopsAhead: Int?, onSite: Bool, doneAt: Int64?) {
        self.arrival = arrival
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.stopsAhead = stopsAhead
        self.onSite = onSite
        self.doneAt = doneAt
    }
}

/// The body of PUT /v1/portal/eta: page tokens and times only, no addresses or names.
public struct PortalETAUpdate: Codable, Equatable, Sendable {
    /// The truck's label on the map, so each phone's times are kept apart.
    public let source: String
    /// The business's time zone, so the page says "around 8:10 AM" in local time.
    public let timeZone: String
    /// Drop what this phone sent before (its route changed, or it stopped sharing).
    public let clear: Bool
    public let sites: [String: PortalSiteETA]
    /// The same times keyed by site ref (`PortalPage.ref(for:)`), for pages published by another device of the team, whose
    /// page tokens this phone does not have. The server uses a page's token entry first. Nil leaves it out.
    public let refs: [String: PortalSiteETA]?

    public init(source: String, timeZone: String, clear: Bool, sites: [String: PortalSiteETA], refs: [String: PortalSiteETA]? = nil) {
        self.source = source
        self.timeZone = timeZone
        self.clear = clear
        self.sites = sites
        self.refs = refs
    }
}

public enum PortalETABuilder {
    static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    /// Maps sites to their page tokens, and to their site refs for pages another device of the team published (a crew
    /// phone has page tokens of its own). Clients who said stop are left out (they have no page, as in
    /// `PortalSnapshotBuilder`). Always `clear`, so a site that left this phone's route loses its old time.
    public static func build(data: AppData, etas: [SiteETA], doneSites: [UUID: Date], source: String,
                             timeZone: TimeZone = .current) -> PortalETAUpdate {
        func hasPage(_ site: UUID) -> Bool {
            guard let s = data.sites.first(where: { $0.id == site }),
                  let customer = data.customers.first(where: { $0.id == s.customerID }) else { return false }
            return customer.optedOutAt == nil
        }
        func token(_ site: UUID) -> String? {
            guard hasPage(site) else { return nil }
            return data.portalLinks.first { $0.siteID == site }?.token
        }
        var sites: [String: PortalSiteETA] = [:]
        var refs: [String: PortalSiteETA] = [:]
        for e in etas where hasPage(e.siteID) {
            let entry = PortalSiteETA(arrival: ms(e.arrival), windowStart: ms(e.windowStart), windowEnd: ms(e.windowEnd),
                                      stopsAhead: e.stopsAhead, onSite: e.onSite, doneAt: nil)
            refs[PortalPage.ref(for: e.siteID)] = entry
            if let t = token(e.siteID) { sites[t] = entry }
        }
        for (site, at) in doneSites where hasPage(site) {
            let entry = PortalSiteETA(arrival: nil, windowStart: nil, windowEnd: nil, stopsAhead: nil, onSite: false, doneAt: ms(at))
            let ref = PortalPage.ref(for: site)
            if refs[ref] == nil { refs[ref] = entry }
            if let t = token(site), sites[t] == nil { sites[t] = entry }
        }
        let label = source.trimmingCharacters(in: .whitespacesAndNewlines)
        return PortalETAUpdate(source: label.isEmpty ? "Truck" : String(label.prefix(24)), timeZone: timeZone.identifier, clear: true,
                               sites: sites, refs: refs.isEmpty ? nil : refs)
    }
}
