import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PortalStatus: String, Codable, Sendable {
    case planned, done, skipped, notExpected
}

public struct PortalStormInfo: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let expected: String
    /// "route" for a day's route with no storm (lawn care, cleanups, a regular round): pages then say "On today's route"
    /// instead of "Planned for this storm". Nil for a storm.
    public let kind: String?

    public init(id: String, name: String, expected: String, kind: String? = nil) {
        self.id = id
        self.name = name
        self.expected = expected
        self.kind = kind
    }
}

public struct PortalBill: Codable, Equatable, Sendable {
    public let number: String
    public let label: String
    /// Empty when the owner chose not to show amounts.
    public let total: String
    /// "Paid", "Due" or "Overdue". Drafts are never shown to clients.
    public let status: String
    public let due: String
    /// The owner's own payment link, only on bills that still need paying.
    public let payURL: String?
    /// The total in the currency's smallest unit, its ISO code and decimals, so the server writes it with `Intl.NumberFormat`.
    /// Nil when amounts are hidden (and from older apps): the server shows `total` as sent.
    public var amountMinor: Int? = nil
    public var currency: String? = nil
    public var minorUnits: Int? = nil
    /// Ridgeline Ops Pro, phase 6 (payment reminders sent by the server, CustomerNotices.swift): the due day as
    /// "yyyy-MM-dd" in the business's time zone, whether a saved card pays it automatically on that day, and when the
    /// app last emailed a reminder for it (milliseconds since 1970). Nil leaves each out of the JSON.
    public var dueDate: String? = nil
    public var autopay: Bool? = nil
    public var lastReminderAt: Int64? = nil
}

public struct PortalSiteSnapshot: Codable, Equatable, Sendable {
    public let token: String
    public let label: String
    public let status: PortalStatus
    public let detail: String
    public let canRequest: Bool
    /// For example "Expected between 7:15 AM and 8:45 AM." Empty when there is no estimate.
    public let eta: String
    public let summary: String
    public let bills: [PortalBill]
    /// The property's place on the map, rounded to about 100 metres. Nil when the site has no map location.
    public let siteLocation: Coordinate?
    /// How many stops come before this one on the route. Nil when there is no route.
    public let stopsAhead: Int?
    /// Website tracker sign-in: SHA-256 of "<salt>|<email>|<house number>", lowercase hex. Never the email itself.
    public let lookup: String?
    /// The app's own id for the site (a random UUID, lowercase), so a crew phone, whose page tokens are its own, can send
    /// live arrival times for this page by site (PortalETAUpdate.refs). Nil leaves it out.
    public let ref: String?

    public init(token: String, label: String, status: PortalStatus, detail: String, canRequest: Bool,
                eta: String = "", summary: String = "", bills: [PortalBill] = [],
                siteLocation: Coordinate? = nil, stopsAhead: Int? = nil, lookup: String? = nil, ref: String? = nil) {
        self.lookup = lookup
        self.ref = ref
        self.siteLocation = siteLocation
        self.stopsAhead = stopsAhead
        self.token = token
        self.label = label
        self.status = status
        self.detail = detail
        self.canRequest = canRequest
        self.eta = eta
        self.summary = summary
        self.bills = bills
    }
}

public enum ArrivalWindow {
    /// An honest window, not a promise: the expected arrival plus or minus `spreadMinutes`, widened to 15 minutes.
    public static func describe(routeStart: Date, offsetSeconds: Double, spreadMinutes: Int = 45, calendar: Calendar = .current) -> String {
        let arrival = routeStart.addingTimeInterval(max(offsetSeconds, 0))
        let spread = Double(max(spreadMinutes, 0)) * 60
        let q = 900.0
        let lo = Date(timeIntervalSinceReferenceDate: ((arrival.timeIntervalSinceReferenceDate - spread) / q).rounded(.down) * q)
        let hi = Date(timeIntervalSinceReferenceDate: ((arrival.timeIntervalSinceReferenceDate + spread) / q).rounded(.up) * q)
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        return "Expected between \(f.string(from: lo)) and \(f.string(from: hi))."
    }
}

/// What the phone tells the portal server to show clients. It holds an address label, a status and a sentence per
/// page: no phone numbers, no email addresses and no customer names (the tracker sign-in sends salted hashes only).
public struct PortalSnapshot: Codable, Equatable, Sendable {
    public let company: String
    public let storm: PortalStormInfo
    public let sites: [PortalSiteSnapshot]
    /// Conditions shown on every client page.
    public let weather: PortalWeather?
    /// The owner's own tip and coffee links. Money goes straight to them, never through this app or the server.
    public let tips: PortalTips?
    /// The business's random salt for the sign-in hashes (`lookup`). Nil until one is made.
    public let lookupSalt: String?
    /// The owner's review link (checked with ReviewLink), for "Leave us a review" on the website tracker. Nil hides it.
    public let reviewURL: String?

    public init(company: String, storm: PortalStormInfo, sites: [PortalSiteSnapshot], weather: PortalWeather? = nil, tips: PortalTips? = nil,
                lookupSalt: String? = nil, reviewURL: String? = nil) {
        self.lookupSalt = lookupSalt
        self.reviewURL = reviewURL
        self.company = company
        self.storm = storm
        self.sites = sites
        self.weather = weather
        self.tips = tips
    }
}

public struct PortalWeather: Codable, Equatable, Sendable {
    public let summary: String
    public let alerts: [String]

    public init(summary: String, alerts: [String]) {
        self.summary = summary
        self.alerts = alerts
    }

    /// One plain sentence from the forecast, for example "Snow expected: about 4.0 in over the next 24 hours. Low 24 F, wind up to 18 mph."
    public static func make(from forecast: WeatherWindowSummary?, alerts: [WinterAlert], hours: Int = 24) -> PortalWeather? {
        var parts: [String] = []
        if let f = forecast {
            if f.snowfallInches >= 0.1 { parts.append("Snow expected: about \(String(format: "%.1f", f.snowfallInches)) in over the next \(hours) hours.") }
            else { parts.append("No significant snow expected in the next \(hours) hours.") }
            var more: [String] = []
            if let low = f.minTemperatureF { more.append("Low \(Int(low.rounded())) F") }
            if let wind = f.maxWindMph, wind >= 10 { more.append("wind up to \(Int(wind.rounded())) mph") }
            if !more.isEmpty { parts.append(more.joined(separator: ", ") + ".") }
        }
        let headlines = alerts.map(\.headline).filter { !$0.isEmpty }.prefix(3)
        if parts.isEmpty && headlines.isEmpty { return nil }
        return PortalWeather(summary: parts.joined(separator: " "), alerts: Array(headlines))
    }
}

public struct PortalTips: Codable, Equatable, Sendable {
    public let venmoURL: String?
    public let paypalURL: String?
    public let cashappURL: String?

    public init(venmoURL: String?, paypalURL: String?, cashappURL: String?) {
        self.venmoURL = venmoURL
        self.paypalURL = paypalURL
        self.cashappURL = cashappURL
    }

    /// Only links that pass the payment-site check are ever sent.
    public static func make(from profile: BusinessProfile) -> PortalTips? {
        guard profile.tippingIsOn else { return nil }
        let venmo = profile.venmoLink.flatMap(PayLink.clean), paypal = profile.paypalLink.flatMap(PayLink.clean)
        let cash = profile.cashAppLink.flatMap(PayLink.clean)
        return [venmo, paypal, cash].allSatisfy { $0 == nil } ? nil : PortalTips(venmoURL: venmo, paypalURL: paypal, cashappURL: cash)
    }
}

/// One truck's position, for the map on client pages.
public struct PortalTruck: Codable, Equatable, Sendable {
    public let label: String
    public let latitude: Double
    public let longitude: Double

    public init(label: String, latitude: Double, longitude: Double) {
        self.label = label
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// One client stop still to come on a day's route, with its arrival time from the route's start.
public struct PortalRouteStop: Equatable, Sendable {
    public let siteID: UUID
    public let arrivalOffsetSeconds: Double

    public init(siteID: UUID, arrivalOffsetSeconds: Double) {
        self.siteID = siteID
        self.arrivalOffsetSeconds = arrivalOffsetSeconds
    }
}

/// A day's route as the client pages and the website tracker show it (see `AppData.portalRouteDay`).
public struct PortalRouteDay: Equatable, Sendable {
    /// Like "2027-01-15" (see `Job.dayKey`).
    public let day: String
    /// When the rest of the route starts: the planned start time, or the moment of publishing once that has passed.
    public let start: Date
    /// Client sites still to visit, in the order the crew drives. Each site once.
    public let stops: [PortalRouteStop]
    /// Client sites whose job that day is done.
    public let doneSiteIDs: Set<UUID>

    public init(day: String, start: Date, stops: [PortalRouteStop], doneSiteIDs: Set<UUID> = []) {
        self.day = day
        self.start = start
        self.stops = stops
        self.doneSiteIDs = doneSiteIDs
    }

    public var siteIDs: Set<UUID> { Set(stops.map(\.siteID)) }
}

extension AppData {
    /// `day`'s route for the client pages: every open client job on the route (the planner's stops in the saved order,
    /// optimized or dragged; jobs added since go at the end), timed with `provider` from the route's start time, or from
    /// `now` once that has passed, with each property's average time on site (`serviceMinutes(forSite:plannedMinutes:)`).
    /// This is the planned estimate; a crew phone sharing its position sends live times on top (LiveETA.swift). One-off stops (the dump, the salt yard) count for the drive time but have no client
    /// page, so they are left out. Nil when the day has no client stops at all, open or done.
    public func portalRouteDay(on day: Date, now: Date, provider: DriveTimeProvider = HaversineDriveTime(),
                               calendar: Calendar = .current) -> PortalRouteDay? {
        let dayJobs = jobs(on: day, calendar: calendar).filter { !$0.isTask }
        let jobSite = Dictionary(dayJobs.compactMap { job in job.siteID.map { (job.id, $0) } }, uniquingKeysWith: { a, _ in a })
        // Each client stop's time on site is the crew's own average there when there is history (LiveETA.swift).
        let jobByID = Dictionary(dayJobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ordered = orderedPlannerStops(on: day, calendar: calendar).map { stop -> Stop in
            guard let job = jobByID[stop.id], let site = job.siteID else { return stop }
            var s = stop
            s.serviceMinutes = serviceMinutes(forSite: site, plannedMinutes: job.durationMinutes)
            return s
        }
        var done = Set(dayJobs.filter { $0.status == .done }.compactMap(\.siteID))
        let planned = routeStartTime(on: day, calendar: calendar)
        let start = max(planned, now)
        var stops: [PortalRouteStop] = []
        if let from = routeStartCoordinate ?? ordered.first?.coordinate {
            let plan = RouteDayPlanner.timeline(order: ordered, start: from, end: nil, startTime: start,
                                                breakRule: routeSettings.defaultBreak, provider: provider)
            var seen = Set<UUID>()
            for t in plan.stops {
                guard let site = jobSite[t.stop.id], seen.insert(site).inserted else { continue }   // ad-hoc stops have no job
                stops.append(PortalRouteStop(siteID: site, arrivalOffsetSeconds: t.arrivalOffsetSeconds))
            }
        }
        done.subtract(stops.map(\.siteID))          // a second, still open job at the same site keeps it on the route
        guard !stops.isEmpty || !done.isEmpty else { return nil }
        return PortalRouteDay(day: Job.dayKey(day, calendar: calendar), start: start, stops: stops, doneSiteIDs: done)
    }

    /// Gives a private page link to every client site on the route that has none yet (new sites normally get one when
    /// they are added, see `ensurePortalLinks`). Returns true when a link was made, so the caller can save.
    @discardableResult
    public mutating func ensurePortalLinks(for route: PortalRouteDay, now: Date) -> Bool {
        var made = false
        for id in route.stops.map(\.siteID) + Array(route.doneSiteIDs)
        where sites.contains(where: { $0.id == id }) && !portalLinks.contains(where: { $0.siteID == id }) {
            portalLinks.append(PortalLink(siteID: id, token: PortalToken.generate(), createdAt: now))
            made = true
        }
        return made
    }
}

public enum PortalSnapshotBuilder {
    /// - Parameters:
    ///   - storm: the storm being worked, or nil on a day with no storm (then `routeDay` drives the pages).
    ///   - servedSiteIDs: the sites the dispatch list will serve this storm (see `DispatchRules`).
    ///   - visitStormName: the storm name the crew logged visits under.
    ///   - routeStart, arrivalOffsets: a storm route planned on the storm screen (by site). They win over `routeDay`.
    ///   - routeDay: the day's route from the planner. Every client site on it is shown as on the way, with its arrival
    ///     window and how many client stops come first, storm or not.
    public static func build(data: AppData, storm: StormEvent?, forecastInches: Double = 0, servedSiteIDs: Set<UUID> = [],
                             visitStormName: String = "", routeStart: Date? = nil, arrivalOffsets: [UUID: Double] = [:],
                             routeDay: PortalRouteDay? = nil,
                             weather: PortalWeather? = nil, now: Date = Date(), timeZone: TimeZone = .current) -> PortalSnapshot {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        let company = data.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        var routeIndex: [UUID: Int] = [:]
        for (i, stop) in (routeDay?.stops ?? []).enumerated() where routeIndex[stop.siteID] == nil { routeIndex[stop.siteID] = i }

        var sites: [PortalSiteSnapshot] = []
        for site in data.sites.sorted(by: { ($0.address, $0.id.uuidString) < ($1.address, $1.id.uuidString) }) {
            guard let link = data.portalLinks.first(where: { $0.siteID == site.id }),
                  let customer = data.customers.first(where: { $0.id == site.customerID }),
                  customer.optedOutAt == nil else { continue }       // people who said stop get no page
            let visit: VisitRecord? = storm == nil ? nil : data.visitLog.records(forSite: site.id).filter { $0.stormID == visitStormName }.last
            let onRoute = routeIndex[site.id]
            let status: PortalStatus
            let detail: String
            if let visit, case .skipped(let reason) = visit.status {
                status = .skipped
                detail = "We could not service your property this visit: \(reason)."
            } else if let visit {
                status = .done
                detail = "Done at \(f.string(from: visit.departure ?? visit.arrival))."
            } else if onRoute != nil || (storm != nil && servedSiteIDs.contains(site.id)) {
                status = .planned
                detail = storm != nil ? "We expect to service your property." : "Your property is on today's route."
            } else if routeDay?.doneSiteIDs.contains(site.id) == true {
                status = .done
                detail = "Done today."
            } else if storm != nil {
                status = .notExpected
                detail = "The forecast is under your \(String(format: "%g", site.triggerInches)) inch trigger. You can ask for service below."
            } else {
                status = .notExpected
                detail = "No visit is planned for today. You can ask for service below."
            }
            var eta = ""
            var ahead: Int?
            if status == .planned {
                if let start = routeStart, let offset = arrivalOffsets[site.id] {
                    eta = ArrivalWindow.describe(routeStart: start, offsetSeconds: offset, calendar: cal)
                    ahead = arrivalOffsets.values.filter { $0 < offset }.count
                } else if let route = routeDay, let i = onRoute {
                    eta = ArrivalWindow.describe(routeStart: route.start, offsetSeconds: route.stops[i].arrivalOffsetSeconds, calendar: cal)
                    ahead = i
                }
            }
            // Where this property is, to about 100 metres.
            var place: Coordinate?
            if let lat = site.latitude, let lon = site.longitude {
                place = Coordinate(latitude: (lat * 1000).rounded() / 1000, longitude: (lon * 1000).rounded() / 1000)
            }
            // Sign-in by email and house number on the owner's website: a hash only, the email stays on the phone.
            // A client with no email simply gets no hash and signs in with their private link instead.
            sites.append(PortalSiteSnapshot(token: link.token, label: site.address, status: status, detail: detail, canRequest: status != .done,
                                            eta: eta, summary: winterSummary(site: site, data: data, now: now),
                                            bills: bills(for: site, data: data, now: now, timeZone: timeZone),
                                            siteLocation: place, stopsAhead: ahead,
                                            lookup: PortalLookup.lookup(salt: data.portalLookupSalt, customer: customer, site: site),
                                            ref: PortalPage.ref(for: site.id)))
        }
        let info: PortalStormInfo
        if let storm {
            info = PortalStormInfo(id: storm.id.uuidString, name: storm.name, expected: SnowEstimateText.describe(forecastInches: forecastInches))
        } else {
            info = PortalStormInfo(id: "route-" + (routeDay?.day ?? Job.dayKey(now, calendar: cal)), name: "Today's route", expected: "", kind: "route")
        }
        return PortalSnapshot(company: company.isEmpty ? "Your snow crew" : company,
                              storm: info, sites: sites, weather: weather, tips: PortalTips.make(from: data.profile),
                              lookupSalt: PortalLookup.isSalt(data.portalLookupSalt) ? data.portalLookupSalt : nil,
                              reviewURL: data.profile.reviewLink.flatMap(ReviewLink.clean))
    }
}

extension PortalSnapshotBuilder {
    /// Invoices the client may see: sent ones, never drafts or voided ones.
    static func bills(for site: Site, data: AppData, now: Date, timeZone: TimeZone) -> [PortalBill] {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = timeZone
        day.locale = Locale(identifier: "en_US_POSIX")
        return data.invoices
            .filter { $0.siteID == site.id && !$0.isVoid && $0.sentAt != nil }
            .sorted { $0.issueDate > $1.issueDate }
            .prefix(30)
            .map { inv in
                let state = inv.status(now: now)
                let status = state == .paid ? "Paid" : (state == .overdue ? "Overdue" : "Due")
                let label = inv.lines.count == 1 ? inv.lines[0].description : "\(inv.lines.count) items"
                var bill = PortalBill(number: inv.number, label: label, total: data.profile.portalShowsAmounts ? inv.total.formatted(in: data.currency) : "",
                                      status: status, due: state == .paid ? "" : "Due \(f.string(from: inv.dueDate))",
                                      payURL: state == .paid ? nil : (data.onlinePayments.isLive && inv.payToken != nil ? "/p/\(inv.payToken!)" : data.profile.payLink.flatMap(PayLink.clean)),
                                      amountMinor: data.profile.portalShowsAmounts ? inv.total.cents : nil,
                                      currency: data.profile.portalShowsAmounts ? data.currency.code : nil,
                                      minorUnits: data.profile.portalShowsAmounts ? data.currency.minorUnits : nil)
                if state != .paid {
                    bill.dueDate = day.string(from: inv.dueDate)
                    let customerRef = inv.customerID.uuidString.lowercased()
                    if data.onlinePayments.isLive, data.onlinePayments.autopayEnabled, inv.payToken != nil, data.onlinePayments.savedCards[customerRef] != nil {
                        bill.autopay = true
                    }
                    if let last = data.reminderLog.filter({ $0.invoiceNumber == inv.number }).map(\.sentAt).max() {
                        bill.lastReminderAt = Int64((last.timeIntervalSince1970 * 1000).rounded())
                    }
                }
                return bill
            }
    }

    /// One plain line about this winter, from the visit log: how many storms were serviced and, for a cap, how many of the included pushes are used.
    static func winterSummary(site: Site, data: AppData, now: Date) -> String {
        let since = now.addingTimeInterval(-200 * 86_400)
        let storms = Set(data.visitLog.records(forSite: site.id)
            .filter { $0.status == .completed && $0.arrival >= since }.map(\.stormID)).count
        guard storms > 0 else { return "" }
        if let c = data.contracts.last(where: { $0.siteID == site.id }), case .hybrid(_, let included, _, _) = c.terms {
            return "Seasonal contract: \(min(storms, included)) of \(included) included pushes used" + (storms > included ? ", \(storms - included) beyond that." : ".")
        }
        return "\(storms) storm\(storms == 1 ? "" : "s") serviced so far this winter."
    }
}

public enum PortalError: Error, Equatable {
    case server(Int)
    case unreadable
}

/// Talks to the Ridgeline server for the owner: publishes pages, collects client requests, answers them, sends email.
/// Keep the token in the Keychain, never in the saved data file.
public struct PortalClient: Sendable {
    public let baseURL: URL
    public let token: String
    public let client: HTTPClient

    public init(baseURL: URL, token: String, client: HTTPClient = URLSessionHTTPClient()) {
        self.baseURL = baseURL
        self.token = token
        self.client = client
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) -> URLRequest {
        var c = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 20
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private func send(_ r: URLRequest) async throws -> Data {
        let (data, status) = try await client.send(r)
        guard status == 200 else { throw PortalError.server(status) }
        return data
    }

    /// Any call to this server with this client's key, for the other parts of the portal API (quotes, card payments).
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        try await send(request(method, path, query: query, body: body))
    }

    public func publish(_ snapshot: PortalSnapshot) async throws {
        _ = try await send(request("PUT", "v1/portal/snapshot", body: try JSONEncoder().encode(snapshot)))
    }

    /// Sends where a truck is right now. Trucks are added or updated by their label, so several can share at once.
    /// `remove` takes trucks off every client page, for example when a crew stops sharing.
    public func publishTrucks(_ trucks: [PortalTruck], remove: [String] = []) async throws {
        struct Body: Encodable { let trucks: [PortalTruck]; let remove: [String]? }
        _ = try await send(request("PUT", "v1/portal/trucks", body: try JSONEncoder().encode(Body(trucks: trucks, remove: remove.isEmpty ? nil : remove))))
    }

    /// Sends live arrival times for the client pages on this phone's route (see `PortalETAUpdate`, LiveETA.swift).
    /// Same token and path rules as `publishTrucks`, so a crew phone that may share its truck may send these too.
    public func publishETAs(_ update: PortalETAUpdate) async throws {
        _ = try await send(request("PUT", "v1/portal/eta", body: try JSONEncoder().encode(update)))
    }

    /// On the Ridgeline Ops server: deletes this business, its key and all its client pages, requests and trucks there
    /// (DELETE /v1/portal/companies/me). Used when the owner erases all data. A server of their own answers 400.
    public func deleteBusiness() async throws {
        _ = try await send(request("DELETE", "v1/portal/companies/me"))
    }

    /// With the business key: a key for one team member's phone that may only send truck positions and live arrival
    /// times (POST /v1/portal/crew-keys). Minting again for the same label replaces the old key.
    public func mintCrewKey(label: String) async throws -> PortalCompanyKey {
        struct Body: Encodable { let label: String }
        struct Wire: Decodable { let companyId: String; let key: String }
        let data = try await send(request("POST", "v1/portal/crew-keys", body: try JSONEncoder().encode(Body(label: label))))
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              let key = PortalCompanyKey(companyID: wire.companyId, key: wire.key) else { throw PortalError.unreadable }
        return key
    }

    /// The labels that have a crew key now.
    public func crewKeyLabels() async throws -> [String] {
        struct Wire: Decodable { let labels: [String] }
        let data = try await send(request("GET", "v1/portal/crew-keys"))
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        return wire.labels
    }

    /// That phone's crew key stops working at once.
    public func revokeCrewKey(label: String) async throws {
        _ = try await send(request("DELETE", "v1/portal/crew-keys/\(label)"))
    }

    /// This business's pages on the server (GET /v1/portal/pages), so another device of the owner uses the same links.
    public func pages() async throws -> [PortalPage] {
        struct Wire: Decodable { let pages: [PortalPage] }
        let data = try await send(request("GET", "v1/portal/pages"))
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        return wire.pages
    }

    /// New client requests since `date` (or all, if nil). Importing the same request twice is harmless.
    public func fetchRequests(since date: Date? = nil) async throws -> [IncomingRequest] {
        var query: [URLQueryItem] = []
        if let date {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            query.append(URLQueryItem(name: "since", value: f.string(from: date)))
        }
        struct Wire: Decodable { let requests: [IncomingRequest] }
        let data = try await send(request("GET", "v1/portal/requests", query: query))
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        return wire.requests
    }

    /// Client activity on this business's pages after `cursor` (GET /v1/portal/events): taps on Tip, Send a coffee and
    /// Leave a review, notes and requests. Page tokens only; the app names the client. Without a cursor, the newest 100.
    public func fetchClientEvents(after cursor: Int?) async throws -> TrackerEventPage {
        let query = cursor.map { [URLQueryItem(name: "after", value: String(max(0, $0)))] } ?? []
        let data = try await send(request("GET", "v1/portal/events", query: query))
        guard let page = try? JSONDecoder().decode(TrackerEventPage.self, from: data) else { throw PortalError.unreadable }
        return page
    }

    public func decide(remoteRequestID: String, accept: Bool, message: String) async throws {
        struct Body: Encodable { let id: String; let status: String; let message: String }
        let body = try JSONEncoder().encode(Body(id: remoteRequestID, status: accept ? "accepted" : "declined", message: message))
        _ = try await send(request("POST", "v1/portal/decisions", body: body))
    }

    /// Sends the email messages through the server. Returns one yes or no per message, in order, so only the ones
    /// that really went out are recorded as sent.
    public func sendEmails(_ messages: [PlannedMessage]) async throws -> [Bool] {
        guard !messages.isEmpty else { return [] }
        struct Attachment: Encodable { let filename: String; let content: String }
        struct Out: Encodable { let to: String; let subject: String; let text: String; let attachments: [Attachment]? }
        struct Body: Encodable { let messages: [Out] }
        struct Result: Decodable { let index: Int; let ok: Bool }
        struct Wire: Decodable { let results: [Result] }
        let body = try JSONEncoder().encode(Body(messages: messages.map { m in
            Out(to: m.to, subject: m.subject, text: m.body, attachments: m.attachment.map { [Attachment(filename: $0.filename, content: $0.data.base64EncodedString())] })
        }))
        let data = try await send(request("POST", "v1/send/email", body: body))
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        var ok = [Bool](repeating: false, count: messages.count)
        for r in wire.results where r.index >= 0 && r.index < ok.count { ok[r.index] = r.ok }
        return ok
    }
}
