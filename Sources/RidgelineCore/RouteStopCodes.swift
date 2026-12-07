import Foundation

// Short stop IDs ("A2", "C14") shown on every stop in the route list and in Drive mode, so a crew can say "I'm at B4"
// and everyone finds it. They come from where the property already belongs, so the same property keeps the same ID
// day after day: its saved route (route letter and place on that route), else its client (first letter of the name and
// the client's place among clients with that letter). One-off stops are X1, X2 in the order given.

/// What a stop ID is worked out from.
public struct RouteStopKey: Equatable, Sendable {
    /// The stop's id (a job id, or a one-off stop's id).
    public var id: UUID
    public var siteID: UUID?
    public var customerID: UUID?

    public init(id: UUID, siteID: UUID? = nil, customerID: UUID? = nil) {
        self.id = id
        self.siteID = siteID
        self.customerID = customerID
    }
}

public enum RouteStopCodes {
    /// "A", "B" ... "Z", then "AA", "AB" ...
    public static func letters(_ index: Int) -> String {
        var n = max(index, 0)
        var out = ""
        repeat {
            out = String(UnicodeScalar(UInt8(65 + n % 26))) + out
            n = n / 26 - 1
        } while n >= 0
        return out
    }

    /// The first letter of a name, A to Z (accents dropped), or "#" when it starts with something else.
    public static func initial(_ name: String) -> String {
        let folded = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).uppercased()
        guard let c = folded.first, c.isASCII, c.isLetter else { return "#" }
        return String(c)
    }
}

extension AppData {
    /// A short, stable ID for each stop, unique within `keys`. See the top of RouteStopCodes.swift.
    public func routeStopCodes(_ keys: [RouteStopKey]) -> [UUID: String] {
        // Saved routes in the order they were made: the first is A.
        let routes = savedRoutes.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        var bySite: [UUID: String] = [:]
        for (r, route) in routes.enumerated() {
            for (i, site) in route.siteIDs.enumerated() where bySite[site] == nil {
                bySite[site] = "\(RouteStopCodes.letters(r))\(i + 1)"
            }
        }
        // Clients by name within each first letter: Ava Brooks A1, Ava Clark A2.
        var byCustomer: [UUID: String] = [:]
        let grouped = Dictionary(grouping: customers) { RouteStopCodes.initial($0.name) }
        for (letter, group) in grouped {
            let sorted = group.sorted {
                let a = $0.name.lowercased(), b = $1.name.lowercased()
                return a != b ? a < b : $0.id.uuidString < $1.id.uuidString
            }
            for (i, c) in sorted.enumerated() { byCustomer[c.id] = "\(letter)\(i + 1)" }
        }
        let customerOfSite = Dictionary(sites.map { ($0.id, $0.customerID) }, uniquingKeysWith: { a, _ in a })

        var out: [UUID: String] = [:]
        var used = Set<String>()
        var oneOff = 0
        for key in keys where out[key.id] == nil {
            var code: String
            if let site = key.siteID, let c = bySite[site] {
                code = c
            } else if let cust = key.customerID ?? key.siteID.flatMap({ customerOfSite[$0] }), let c = byCustomer[cust] {
                code = c
            } else {
                oneOff += 1
                code = "X\(oneOff)"
            }
            // Two stops never share an ID on one route: the second gets a letter after it (A2b).
            if used.contains(code) {
                var n = 1
                while used.contains(code + RouteStopCodes.letters(n).lowercased()) { n += 1 }
                code += RouteStopCodes.letters(n).lowercased()
            }
            used.insert(code)
            out[key.id] = code
        }
        return out
    }

    /// The stop keys for the planner's stops on `day` (job stops carry their property and client).
    public func routeStopKeys(_ stops: [Stop], on day: Date, calendar: Calendar = .current) -> [RouteStopKey] {
        let jobs = Dictionary(self.jobs(on: day, calendar: calendar).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return stops.map { s in
            let job = jobs[s.id]
            return RouteStopKey(id: s.id, siteID: job?.siteID, customerID: job?.customerID)
        }
    }

    /// Time on site for a stop of a route run: its job's length, the one-off stop's time, else the planner's default.
    public func serviceMinutes(for stop: RouteRun.Stop) -> Int {
        if let jobID = stop.jobID, let job = jobs.first(where: { $0.id == jobID }) { return job.durationMinutes }
        if let a = adHocStops.first(where: { $0.id == stop.id }) { return a.serviceMinutes }
        return routeSettings.defaultServiceMinutes
    }
}

// MARK: - When the route will be done

extension RouteRun {
    /// When the crew should finish: the drive to the current stop (`currentLegSeconds`, from Apple Maps when known,
    /// else estimated from `from`), time on site at every stop still to do, the drives between them, the drive to
    /// `finish` when the day ends somewhere else, and the break if it is still ahead. Nil when nothing is left.
    public func estimatedFinish(now: Date, from position: Coordinate?, currentLegSeconds: Double?,
                                serviceMinutes: (Stop) -> Int, provider: DriveTimeProvider = HaversineDriveTime(),
                                finish: Coordinate? = nil, breakMinutesLeft: Int = 0) -> Date? {
        let open = openStops
        guard let first = current ?? open.first else { return nil }
        let ordered = [first] + open.filter { $0.id != first.id }
        var seconds = 0.0
        if let leg = currentLegSeconds {
            seconds += max(leg, 0)
        } else if let position {
            seconds += provider.seconds(from: position, to: first.coordinate)
        }
        var here = first.coordinate
        for (i, s) in ordered.enumerated() {
            if i > 0 {
                seconds += provider.seconds(from: here, to: s.coordinate)
                here = s.coordinate
            }
            // Already at the stop: count the time on site that is left, not all of it.
            var onSite = Double(max(serviceMinutes(s), 0)) * 60
            if s.state == .arrived, let at = s.arrivedAt { onSite = max(onSite - now.timeIntervalSince(at), 0) }
            seconds += onSite
        }
        if let finish { seconds += provider.seconds(from: here, to: finish) }
        seconds += Double(max(breakMinutesLeft, 0)) * 60
        return now.addingTimeInterval(seconds)
    }
}
