import Foundation

// Saved routes: a named, ordered list of client properties ("Crew 1", "Commercial Snow Route") that can be driven on any
// day. The route planner saves, edits and starts them, and the assistant can build one from a plain request ("build a
// snow route named Crew 1 for all my clients"), which waits for the person's tap before it is saved.
// Saved routes stay on this device: routes and day orders are not part of team sync yet (TeamSync.swift).

/// Which kind of work a saved route is for.
public enum RouteServiceFilter: String, Codable, CaseIterable, Sendable {
    case any, snow, landscaping

    public var title: String {
        switch self {
        case .any: return "Any service"
        case .snow: return "Snow"
        case .landscaping: return "Landscaping"
        }
    }
}

public enum SavedRouteError: Error, Equatable {
    case emptyName
    case duplicateName(String)
    case notFound
    case tooManyStops

    public var message: String {
        switch self {
        case .emptyName: return "Give the route a name, like Crew 1."
        case .duplicateName(let name): return "There is already a route called \(name). Pick another name."
        case .notFound: return "That route no longer exists."
        case .tooManyStops: return "A route can have up to \(SavedRoute.maxStops) stops."
        }
    }
}

/// A named route the business keeps and drives again: the properties in driving order, who drives it, and notes.
public struct SavedRoute: Identifiable, Equatable, Codable, Sendable {
    public static let maxNameLength = 60
    public static let maxStops = 200

    public var id: UUID
    public var name: String
    /// Client properties in driving order.
    public var siteIDs: [UUID]
    public var serviceFilter: RouteServiceFilter
    /// Team members who drive it. Empty means not assigned.
    public var crewMemberIDs: [UUID]
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date
    public var lastRunAt: Date?

    public init(id: UUID = UUID(), name: String, siteIDs: [UUID] = [], serviceFilter: RouteServiceFilter = .any, crewMemberIDs: [UUID] = [],
                notes: String = "", createdAt: Date, updatedAt: Date? = nil, lastRunAt: Date? = nil) {
        self.id = id
        self.name = name
        self.siteIDs = siteIDs
        self.serviceFilter = serviceFilter
        self.crewMemberIDs = crewMemberIDs
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.lastRunAt = lastRunAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, siteIDs, serviceFilter, crewMemberIDs, notes, createdAt, updatedAt, lastRunAt
    }

    // Every field but the id falls back to a default, so files from older or newer versions still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Route"
        siteIDs = (try? c.decodeIfPresent([UUID].self, forKey: .siteIDs)) ?? []
        serviceFilter = (try? c.decodeIfPresent(RouteServiceFilter.self, forKey: .serviceFilter)) ?? .any
        crewMemberIDs = (try? c.decodeIfPresent([UUID].self, forKey: .crewMemberIDs)) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date(timeIntervalSince1970: 0)
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? createdAt
        lastRunAt = try? c.decodeIfPresent(Date.self, forKey: .lastRunAt)
    }

    /// "Crew  1 " becomes "Crew 1": trimmed, inner spaces collapsed, at most 60 characters.
    public static func cleanName(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return String(words.joined(separator: " ").prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Names match ignoring case, accents and extra spaces: "crew 1" and "Crew 1" are the same route.
    public static func sameName(_ a: String, _ b: String) -> Bool {
        cleanName(a).compare(cleanName(b), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

/// A route the assistant (or the planner) put together that is not saved yet. Saving it takes the person's tap.
public struct SavedRouteDraft: Equatable, Sendable {
    public var name: String
    public var siteIDs: [UUID]
    public var serviceFilter: RouteServiceFilter
    public var crewMemberIDs: [UUID]
    public var notes: String
    /// The saved route of the same name this replaces (asked for with replace_existing). Nil makes a new route.
    public var replacesID: UUID?
    /// Driving time from the start through every stop with a map location (and on to the finish). Nil when unknown.
    public var estimatedDriveSeconds: Double?
    /// The first few stops, as "Client · street", for the preview card.
    public var previewStops: [String]
    /// Properties on the route that have no map location yet (kept, but Optimize and Start skip them until found).
    public var unlocatedCount: Int
    public var optimized: Bool

    public init(name: String, siteIDs: [UUID], serviceFilter: RouteServiceFilter = .any, crewMemberIDs: [UUID] = [], notes: String = "",
                replacesID: UUID? = nil, estimatedDriveSeconds: Double? = nil, previewStops: [String] = [], unlocatedCount: Int = 0,
                optimized: Bool = false) {
        self.name = name
        self.siteIDs = siteIDs
        self.serviceFilter = serviceFilter
        self.crewMemberIDs = crewMemberIDs
        self.notes = notes
        self.replacesID = replacesID
        self.estimatedDriveSeconds = estimatedDriveSeconds
        self.previewStops = previewStops
        self.unlocatedCount = unlocatedCount
        self.optimized = optimized
    }

    public var stopCount: Int { siteIDs.count }
}

// MARK: - Which properties are which

public enum SiteTraits {
    /// Words in a client's name that mean a business, not a home: "Lakeside Clinic", "Northgate Mall", "Sam's Auto".
    static let businessWords: Set<String> = [
        "llc", "inc", "corp", "corporation", "company", "co", "ltd", "plaza", "mall", "center", "centre", "clinic", "hospital",
        "medical", "dental", "church", "chapel", "temple", "mosque", "synagogue", "school", "academy", "college", "university",
        "library", "apartments", "apartment", "apts", "condos", "condominiums", "condominium", "hoa", "association", "storage",
        "auto", "automotive", "office", "offices", "bank", "hotel", "motel", "inn", "restaurant", "cafe", "diner", "market",
        "store", "shop", "shops", "salon", "garage", "warehouse", "industrial", "properties", "property", "management", "group",
        "services", "pharmacy", "gym", "fitness", "foods", "bakery", "brewery", "dealership", "lot", "lots", "commons", "tower",
        "towers", "business", "commercial", "retail", "supply", "hardware", "station", "depot", "realty", "partners",
    ]

    /// A business (commercial or HOA) client: the notes say "commercial" or "business", or the name reads like one.
    /// Notes that say "residential" or "home" win, so the owner can correct a guess.
    public static func isCommercial(_ customer: Customer) -> Bool {
        let notes = customer.notes.lowercased()
        if notes.contains("residential") { return false }
        if notes.contains("commercial") || notes.contains("business") { return true }
        let words = customer.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.contains { businessWords.contains($0) }
    }

    static let snowJobs: Set<JobKind> = [.snowPlowing, .salting]
    static let lawnJobs: Set<JobKind> = [.lawnCare, .cleanup]
}

extension AppData {
    /// The kinds of work on record at a property: a snow contract or snow jobs mean snow, lawn or cleanup jobs mean
    /// landscaping. Empty when nothing is on record yet.
    public func recordedServices(forSite id: UUID) -> Set<RouteServiceFilter> {
        var out = Set<RouteServiceFilter>()
        if contracts.contains(where: { $0.siteID == id }) { out.insert(.snow) }
        for job in jobs where job.siteID == id && !job.isTask {
            if SiteTraits.snowJobs.contains(job.kind) { out.insert(.snow) }
            if SiteTraits.lawnJobs.contains(job.kind) { out.insert(.landscaping) }
        }
        return out
    }

    /// Whether a property belongs on a route for `filter`. A property with nothing on record yet matches the services the
    /// business offers (both, when it offers both or neither), so a new client is never left out of "all my clients".
    public func site(_ id: UUID, matches filter: RouteServiceFilter) -> Bool {
        guard filter != .any else { return true }
        let recorded = recordedServices(forSite: id)
        if !recorded.isEmpty { return recorded.contains(filter) }
        let offersSnow = !profile.services.isDisjoint(with: [.snowPlowing, .salting, .shoveling])
        let offersLawn = !profile.services.isDisjoint(with: [.mowing, .landscaping])
        switch filter {
        case .snow: return offersSnow || !offersLawn
        case .landscaping: return offersLawn || !offersSnow
        case .any: return true
        }
    }
}

// MARK: - Saved routes on the data

extension AppData {
    /// The properties of a route that still exist, in its order. A deleted client or property simply drops out.
    public func sites(of route: SavedRoute) -> [Site] {
        let byID = Dictionary(sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<UUID>()
        return route.siteIDs.compactMap { id in seen.insert(id).inserted ? byID[id] : nil }
    }

    /// "Pat Miller · 14 Elm Ave", or the address alone when the client is gone.
    public func routeStopLabel(_ site: Site) -> String {
        let street = RouteText.addressLines(site.address).street
        guard let name = customers.first(where: { $0.id == site.customerID })?.name, !name.isEmpty else { return street }
        return street.isEmpty ? name : "\(name) \u{00B7} \(street)"
    }

    /// Who drives it, as names: "Dana Reyes, Sam Ortiz". Empty when nobody is assigned.
    public func crewNames(of route: SavedRoute) -> String {
        team.filter { route.crewMemberIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
    }

    /// Owners and anyone who sees all jobs see every saved route. Everyone else sees the routes assigned to them.
    public var visibleSavedRoutes: [SavedRoute] {
        let mine = savedRoutes.filter { r in can(.viewAllJobs) || (currentMember.map { r.crewMemberIDs.contains($0.id) } ?? false) }
        return mine.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The routes assigned to the person signed in (for an employee's Home screen). Empty for the owner.
    public var savedRoutesAssignedToMe: [SavedRoute] {
        guard let me = currentMember?.id else { return [] }
        return visibleSavedRoutes.filter { $0.crewMemberIDs.contains(me) }
    }

    /// Making, changing and deleting saved routes is planning work: the same permission as changing jobs.
    public var canEditSavedRoutes: Bool { can(.editJobs) }

    /// Anyone who plans routes can drive any of them; a crew member can drive the routes assigned to them.
    public func canStart(_ route: SavedRoute) -> Bool {
        if can(.editJobs) { return true }
        guard can(.logVisits) else { return false }
        if can(.viewAllJobs) { return true }
        return currentMember.map { route.crewMemberIDs.contains($0.id) } ?? false
    }

    public func savedRoute(named name: String) -> SavedRoute? {
        savedRoutes.first { SavedRoute.sameName($0.name, name) }
    }

    /// A clean, unused name, or the error to show.
    func checkedRouteName(_ text: String, excluding id: UUID? = nil) throws -> String {
        let name = SavedRoute.cleanName(text)
        guard !name.isEmpty else { throw SavedRouteError.emptyName }
        if let other = savedRoutes.first(where: { $0.id != id && SavedRoute.sameName($0.name, name) }) {
            throw SavedRouteError.duplicateName(other.name)
        }
        return name
    }

    /// Property ids in order, once each, only those that exist.
    func cleanedSiteIDs(_ ids: [UUID]) throws -> [UUID] {
        let known = Set(sites.map(\.id))
        var seen = Set<UUID>()
        let out = ids.filter { known.contains($0) && seen.insert($0).inserted }
        guard out.count <= SavedRoute.maxStops else { throw SavedRouteError.tooManyStops }
        return out
    }

    @discardableResult
    public mutating func addSavedRoute(name: String, siteIDs: [UUID], serviceFilter: RouteServiceFilter = .any, crewMemberIDs: [UUID] = [],
                                       notes: String = "", now: Date) throws -> SavedRoute {
        let clean = try checkedRouteName(name)
        if let blocked = planBlocksAdding(.savedRoute, now: now) { throw blocked }   // PlanAccess.swift
        let team = Set(self.team.map(\.id))
        let route = SavedRoute(name: clean, siteIDs: try cleanedSiteIDs(siteIDs), serviceFilter: serviceFilter,
                               crewMemberIDs: crewMemberIDs.filter(team.contains), notes: String(notes.prefix(1000)), createdAt: now)
        savedRoutes.append(route)
        return route
    }

    /// Saves what the assistant or the planner put together: a new route, or new stops for the route it replaces.
    @discardableResult
    public mutating func saveRouteDraft(_ draft: SavedRouteDraft, now: Date) throws -> SavedRoute {
        if let id = draft.replacesID, let i = savedRoutes.firstIndex(where: { $0.id == id }) {
            savedRoutes[i].name = try checkedRouteName(draft.name, excluding: id)
            savedRoutes[i].siteIDs = try cleanedSiteIDs(draft.siteIDs)
            savedRoutes[i].serviceFilter = draft.serviceFilter
            if !draft.crewMemberIDs.isEmpty { savedRoutes[i].crewMemberIDs = draft.crewMemberIDs.filter { id in team.contains { $0.id == id } } }
            if !draft.notes.isEmpty { savedRoutes[i].notes = String(draft.notes.prefix(1000)) }
            savedRoutes[i].updatedAt = now
            return savedRoutes[i]
        }
        return try addSavedRoute(name: draft.name, siteIDs: draft.siteIDs, serviceFilter: draft.serviceFilter,
                                 crewMemberIDs: draft.crewMemberIDs, notes: draft.notes, now: now)
    }

    private mutating func changeSavedRoute(_ id: UUID, now: Date, _ edit: (inout SavedRoute) throws -> Void) throws {
        guard let i = savedRoutes.firstIndex(where: { $0.id == id }) else { throw SavedRouteError.notFound }
        var route = savedRoutes[i]
        try edit(&route)
        route.updatedAt = now
        savedRoutes[i] = route
    }

    public mutating func renameSavedRoute(id: UUID, to name: String, now: Date) throws {
        let clean = try checkedRouteName(name, excluding: id)
        try changeSavedRoute(id, now: now) { $0.name = clean }
    }

    /// Stops in a new order, added or removed. Unknown and repeated properties are left out.
    public mutating func setSavedRouteStops(id: UUID, siteIDs: [UUID], now: Date) throws {
        let clean = try cleanedSiteIDs(siteIDs)
        try changeSavedRoute(id, now: now) { $0.siteIDs = clean }
    }

    public mutating func setSavedRouteCrew(id: UUID, memberIDs: [UUID], now: Date) throws {
        let known = Set(team.map(\.id))
        var seen = Set<UUID>()
        let clean = memberIDs.filter { known.contains($0) && seen.insert($0).inserted }
        try changeSavedRoute(id, now: now) { $0.crewMemberIDs = clean }
    }

    public mutating func setSavedRouteDetails(id: UUID, serviceFilter: RouteServiceFilter, notes: String, now: Date) throws {
        try changeSavedRoute(id, now: now) {
            $0.serviceFilter = serviceFilter
            $0.notes = String(notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        }
    }

    public mutating func deleteSavedRoute(id: UUID) throws {
        guard savedRoutes.contains(where: { $0.id == id }) else { throw SavedRouteError.notFound }
        savedRoutes.removeAll { $0.id == id }
    }

    /// A copy named "Crew 1 copy" (then "Crew 1 copy 2", ...), with the same stops, crew and notes. Never run.
    @discardableResult
    public mutating func duplicateSavedRoute(id: UUID, now: Date) throws -> SavedRoute {
        guard let source = savedRoutes.first(where: { $0.id == id }) else { throw SavedRouteError.notFound }
        let base = String(SavedRoute.cleanName(source.name).prefix(SavedRoute.maxNameLength - 8))
        var name = "\(base) copy"
        var n = 2
        while savedRoute(named: name) != nil { name = "\(base) copy \(n)"; n += 1 }
        return try addSavedRoute(name: name, siteIDs: source.siteIDs, serviceFilter: source.serviceFilter,
                                 crewMemberIDs: source.crewMemberIDs, notes: source.notes, now: now)
    }

    /// Puts the stops in the quickest driving order (drive time only, from the start and back to the finish, the same
    /// rules as the planner's Optimize). Properties with no map location keep their order at the end.
    public mutating func optimizeSavedRoute(id: UUID, provider: DriveTimeProvider, now: Date) throws {
        guard let route = savedRoutes.first(where: { $0.id == id }) else { throw SavedRouteError.notFound }
        let ordered = optimizedSiteOrder(sites(of: route).map(\.id), provider: provider)
        try changeSavedRoute(id, now: now) { $0.siteIDs = ordered }
    }

    /// Marks the route as driven, for "Last run" in the list.
    public mutating func markSavedRouteRun(id: UUID, at now: Date) {
        guard let i = savedRoutes.firstIndex(where: { $0.id == id }) else { return }
        savedRoutes[i].lastRunAt = now
    }

    /// Takes deleted properties out of every saved route.
    public mutating func pruneSavedRoutes() {
        let known = Set(sites.map(\.id))
        for i in savedRoutes.indices where savedRoutes[i].siteIDs.contains(where: { !known.contains($0) }) {
            savedRoutes[i].siteIDs.removeAll { !known.contains($0) }
        }
    }

    // MARK: ordering and timing

    /// A stop for each property with a map location, at its time on site (the planner's default).
    public func routeStops(forSites ids: [UUID]) -> [Stop] {
        let byID = Dictionary(sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let minutes = Double(min(max(routeSettings.defaultServiceMinutes, 1), 240))
        return ids.compactMap { id in
            guard let s = byID[id], let lat = s.latitude, let lon = s.longitude else { return nil }
            return Stop(id: s.id, name: s.address, coordinate: Coordinate(latitude: lat, longitude: lon), priority: 3, serviceMinutes: minutes)
        }
    }

    /// The quickest order for these properties. Those with no map location go last, in the order given.
    public func optimizedSiteOrder(_ ids: [UUID], provider: DriveTimeProvider) -> [UUID] {
        let stops = routeStops(forSites: ids)
        guard let start = routeStartCoordinate ?? stops.first?.coordinate else { return ids }
        let ordered = RouteOptimizer.optimize(stops: stops, start: start, provider: provider, end: routeFinishCoordinate(start: start)).stops.map(\.id)
        let located = Set(ordered)
        return ordered + ids.filter { !located.contains($0) }
    }

    /// Driving time through the properties in this order, from the start and on to the finish. Nil with no stops on the map.
    public func estimatedDriveSeconds(_ ids: [UUID], provider: DriveTimeProvider) -> Double? {
        let stops = routeStops(forSites: ids)
        guard !stops.isEmpty, let start = routeStartCoordinate ?? stops.first?.coordinate else { return nil }
        return RouteOptimizer.pathCost(start: start, stops: stops, provider: provider, end: routeFinishCoordinate(start: start))
    }

    // MARK: driving it

    /// The route's stops for Drive mode on `day`. Each stop is linked to that day's open job at the property, when there
    /// is one, so completing the stop also finishes the job. Properties with no map location are left out.
    public func routeRunStops(for route: SavedRoute, on day: Date, calendar: Calendar = .current) -> [RouteRun.Stop] {
        let open = jobs(on: day, calendar: calendar).filter { !$0.isTask && $0.status.isOpen }
        return sites(of: route).compactMap { site in
            guard let lat = site.latitude, let lon = site.longitude else { return nil }
            let job = open.first { $0.siteID == site.id }
            let who = customers.first { $0.id == site.customerID }?.name ?? ""
            return RouteRun.Stop(id: site.id, jobID: job?.id, siteID: site.id, customerID: site.customerID,
                                 title: who.isEmpty ? RouteText.addressLines(site.address).street : who,
                                 address: site.address, coordinate: Coordinate(latitude: lat, longitude: lon))
        }
    }
}

// MARK: - Building a route from a request

/// What to put on a route: the assistant's build_route arguments, or the planner's choices.
public struct RouteBuildRequest: Equatable, Sendable {
    public enum PropertyType: String, Sendable { case any, commercial, residential }

    public var name: String
    public var service: RouteServiceFilter = .any
    public var propertyType: PropertyType = .any
    /// Only properties at this priority or more important (1 is the most important). Nil means all.
    public var maxPriority: Int?
    /// Part of the address: a town, street or ZIP code.
    public var area: String = ""
    /// A word in the client's notes or the property's instructions, like "salt" or "#north".
    public var tag: String = ""
    /// Only these clients (names, matched like everywhere else in the assistant).
    public var clientNames: [String] = []
    public var crewNames: [String] = []
    public var optimize: Bool = true
    /// Split into this many routes, named "<name> A", "<name> B" and so on. 1 means one route.
    public var split: Int = 1
    public var replaceExisting: Bool = false
    public var notes: String = ""

    public init(name: String) { self.name = name }

    /// From the assistant's tool input. Lists may come as an array or as one comma-separated string.
    public init(json input: JSONValue) {
        func list(_ key: String) -> [String] {
            if let a = input[key]?.array { return a.compactMap(\.string).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            return (input[key]?.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        name = input["name"]?.string ?? ""
        switch (input["service_type"]?.string ?? "").lowercased() {
        case "snow", "plowing", "snow removal", "salting": service = .snow
        case "landscaping", "lawn", "mowing", "lawn care": service = .landscaping
        default: service = .any
        }
        propertyType = PropertyType(rawValue: (input["property_type"]?.string ?? "").lowercased()) ?? .any
        maxPriority = input["max_priority"]?.int
        area = (input["area"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        tag = (input["tag"]?.string ?? "").trimmingCharacters(in: .whitespaces)
        clientNames = list("client_names")
        crewNames = list("crew")
        optimize = input["optimize"]?.bool ?? true
        split = min(max(input["split"]?.int ?? 1, 1), 4)
        replaceExisting = input["replace_existing"]?.bool ?? false
        notes = String((input["notes"]?.string ?? "").prefix(1000))
    }
}

public enum RouteBuilder {
    public enum Outcome: Equatable, Sendable {
        case drafts([SavedRouteDraft], skipped: [String])
        case problem(String)
    }

    /// Picks the properties, orders them and names the route(s). Nothing is saved.
    public static func build(_ req: RouteBuildRequest, data: AppData, provider: DriveTimeProvider = HaversineDriveTime()) -> Outcome {
        let name = SavedRoute.cleanName(req.name)
        guard !name.isEmpty else { return .problem("What should the route be called? For example Crew 1 or Commercial Snow Route.") }
        let parts = max(min(req.split, 4), 1)
        let names = parts == 1 ? [name] : (0..<parts).map { "\(name) \(["A", "B", "C", "D"][$0])" }

        // Names: a route of the same name is replaced only when asked.
        var replaces: [String: UUID] = [:]
        for n in names {
            guard let existing = data.savedRoute(named: n) else { continue }
            guard req.replaceExisting else {
                return .problem("There is already a route called \(existing.name). Ask whether to replace it (replace_existing) or use another name.")
            }
            replaces[n] = existing.id
        }

        // Crew.
        var crew: [UUID] = []
        for who in req.crewNames {
            let q = who.lowercased()
            let active = data.team.filter { $0.status != .disabled }
            let matches = active.filter { $0.name.lowercased() == q }.isEmpty ? active.filter { $0.name.lowercased().contains(q) } : active.filter { $0.name.lowercased() == q }
            guard let m = matches.onlyElement else {
                return .problem(matches.isEmpty ? "No team member is called \(who)." : "More than one team member matches \(who): \(matches.prefix(5).map(\.name).joined(separator: ", ")). Ask which one.")
            }
            if !crew.contains(m.id) { crew.append(m.id) }
        }

        // Which properties.
        let customers = Dictionary(data.customers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var picked: [Site]
        var skipped: [String] = []
        if !req.clientNames.isEmpty {
            picked = []
            for n in req.clientNames {
                let (c, problem) = AssistantTools.client(named: n, in: data)
                guard let c else { return .problem(problem ?? "No client is called \(n).") }
                let theirs = data.sites.filter { $0.customerID == c.id }
                if theirs.isEmpty { skipped.append("\(c.name) has no address yet") }
                picked += theirs
            }
        } else {
            picked = data.sites.filter { customers[$0.customerID].map { !$0.isLead } ?? false }
        }
        let area = req.area.lowercased(), tag = req.tag.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        picked = picked.filter { s in
            guard let c = customers[s.customerID] else { return false }
            if !data.site(s.id, matches: req.service) { return false }
            switch req.propertyType {
            case .any: break
            case .commercial: if !SiteTraits.isCommercial(c) { return false }
            case .residential: if SiteTraits.isCommercial(c) { return false }
            }
            if let p = req.maxPriority, s.priority > p { return false }
            if !area.isEmpty, !s.address.lowercased().contains(area) { return false }
            if !tag.isEmpty, !(c.notes.lowercased().contains(tag) || s.instructions.lowercased().contains(tag)) { return false }
            return true
        }
        var seen = Set<UUID>()
        picked = picked.filter { seen.insert($0.id).inserted }
        guard !picked.isEmpty else {
            return .problem("No clients match that. Nothing was built. Try fewer conditions, or list the clients by name.")
        }
        if picked.count > SavedRoute.maxStops * parts { return .problem("That is \(picked.count) properties, more than \(SavedRoute.maxStops) per route. Split it into more routes.") }

        // Starting order: most important first, then by client name, so the result is the same every time.
        picked.sort { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            let an = customers[a.customerID]?.name ?? "", bn = customers[b.customerID]?.name ?? ""
            if an != bn { return an.localizedStandardCompare(bn) == .orderedAscending }
            return a.address < b.address
        }

        // Split by area around the start (the same sweep the dispatcher uses), properties with no map location shared out.
        var groups: [[UUID]]
        if parts == 1 {
            groups = [picked.map(\.id)]
        } else {
            let stops = data.routeStops(forSites: picked.map(\.id))
            let depot = data.routeStartCoordinate ?? stops.first?.coordinate ?? Coordinate(latitude: 0, longitude: 0)
            groups = RouteOptimizer.assignToCrews(stops: stops, depot: depot, crewCount: parts).map { $0.map(\.id) }
            let located = Set(stops.map(\.id))
            for (i, s) in picked.filter({ !located.contains($0.id) }).enumerated() { groups[i % parts].append(s.id) }
        }

        let byID = Dictionary(data.sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var drafts: [SavedRouteDraft] = []
        for (i, ids) in groups.enumerated() where !ids.isEmpty {
            let order = req.optimize ? data.optimizedSiteOrder(ids, provider: provider) : ids
            let unlocated = order.filter { byID[$0]?.latitude == nil || byID[$0]?.longitude == nil }.count
            drafts.append(SavedRouteDraft(name: names[i], siteIDs: order, serviceFilter: req.service, crewMemberIDs: crew, notes: req.notes,
                                          replacesID: replaces[names[i]], estimatedDriveSeconds: data.estimatedDriveSeconds(order, provider: provider),
                                          previewStops: order.prefix(4).compactMap { byID[$0].map(data.routeStopLabel) },
                                          unlocatedCount: unlocated, optimized: req.optimize))
        }
        return .drafts(drafts, skipped: skipped)
    }

    /// The preview text for one route: "Crew 1: 14 stops, about 1h 20m of driving. First: Pat Miller · 14 Elm Ave, ..."
    public static func describe(_ d: SavedRouteDraft) -> String {
        var s = "\(d.name): \(d.stopCount) stop\(d.stopCount == 1 ? "" : "s")"
        if let t = d.estimatedDriveSeconds { s += ", about \(RouteText.duration(t)) of driving (estimate)" }
        s += "."
        if !d.previewStops.isEmpty { s += " First: \(d.previewStops.joined(separator: "; "))" + (d.stopCount > d.previewStops.count ? "; ..." : "") + "." }
        if d.unlocatedCount > 0 { s += " \(d.unlocatedCount) ha\(d.unlocatedCount == 1 ? "s" : "ve") no map location yet." }
        return s
    }
}
