import Foundation

// Subcontractor access (Ridgeline Ops Pro, phase 7).
//
// A subcontractor is an outside company or operator with a login of their own (TeamRole.subcontractor). They must see
// only the stops sent to them, and never prices, invoices, quotes, contracts, revenue, other customers or client contact
// details beyond what the stop needs. Plain records cannot do that: a job row carries its price lines, a client row its
// email and notes. So a sub never receives those rows at all (the server refuses them, 0007_subcontractors.sql, and the
// app refuses them again, SyncWriter.mayRead). Instead the office's phone writes one `SubRouteCard` per subcontractor and
// route (sync kind `subRoute`): the route's name and order, and per stop only the address, map point, gate code and
// instructions, services in order (no prices), site notes, site maps, and the client's phone when the owner allows it.
// The sub's phone builds its own stand-in properties and storm route from the cards (`applySubRoutes`), so Drive mode,
// stop claims and proof of service work as they do for the crew. What the sub logs (visits, route runs, stop claims)
// syncs back as usual.

/// The same UUID on every phone for the same text: the first 16 bytes of SHA-256, shaped as a version 5 style UUID.
public enum RidgelineStableID {
    public static func make(_ text: String) -> UUID {
        var b = Array(SHA256.hash(Array(text.utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static func lower(_ id: UUID) -> String { id.uuidString.lowercased() }
}

/// One stop as a subcontractor sees it: what is needed at the property, nothing else.
public struct SubStopCard: Equatable, Codable, Sendable {
    public var siteID: UUID
    public var address: String
    public var latitude: Double?
    public var longitude: Double?
    public var priority: Int
    public var triggerInches: Double
    /// Gate codes and standing instructions.
    public var instructions: String
    /// The property's services in order, without prices.
    public var services: [PropertyServiceItem]
    public var siteNotes: PropertySiteNotes
    public var saltAreaSqFt: Double?
    /// Site maps and preseason photos only (never the contract or the insurance certificate).
    public var documents: [PropertyDocument]
    /// The client's phone, only when the owner lets this subcontractor see it.
    public var clientPhone: String?

    public init(site: Site, clientPhone: String?) {
        siteID = site.id
        address = site.address
        latitude = site.latitude
        longitude = site.longitude
        priority = site.priority
        triggerInches = site.triggerInches
        instructions = site.instructions
        services = site.services.map { PropertyServiceItem(id: $0.id, name: $0.name, price: nil, notes: $0.notes) }
        siteNotes = site.siteNotes
        saltAreaSqFt = site.saltAreaSqFt
        documents = site.documents.filter { $0.kind == .siteMap || $0.kind == .preseasonPhoto }
        let phone = clientPhone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.clientPhone = phone.isEmpty ? nil : phone
    }

    /// The stand-in property on the sub's phone. Its client is a placeholder with no name (and the phone, if allowed).
    public func asSite() -> Site {
        var s = Site(id: siteID, customerID: SubStopCard.placeholderClientID(siteID), address: address, latitude: latitude,
                     longitude: longitude, priority: priority, triggerInches: triggerInches, instructions: instructions)
        s.services = services
        s.siteNotes = siteNotes
        s.saltAreaSqFt = saltAreaSqFt
        s.documents = documents
        return s
    }

    public static func placeholderClientID(_ siteID: UUID) -> UUID { RidgelineStableID.make("subClient|\(RidgelineStableID.lower(siteID))") }
}

/// A route sent to one subcontractor: a storm route or a saved route.
public struct SubRouteCard: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case storm, savedRoute }

    public var id: UUID
    public var memberID: UUID
    public var kind: Kind
    /// The storm route plan's id, or the saved route's id.
    public var routeID: UUID
    public var name: String
    public var stormRunID: UUID?
    public var stormID: UUID?
    public var stormName: String?
    public var stormStartedAt: Date?
    public var stormFinishedAt: Date?
    public var expectedInches: Double?
    public var dispatchedAt: Date?
    public var dispatchedBy: String?
    public var orderRevision: Int
    public var orderChangedAt: Date?
    /// The properties in driving order. The server reads this list to decide which stops the sub may log and see.
    public var siteIDs: [UUID]
    public var stops: [SubStopCard]

    public static func cardID(kind: Kind, sourceID: UUID, routeID: UUID, memberID: UUID) -> UUID {
        RidgelineStableID.make("subRoute|\(kind.rawValue)|\(RidgelineStableID.lower(sourceID))|\(RidgelineStableID.lower(routeID))|\(RidgelineStableID.lower(memberID))")
    }

    /// The storm route plan this card stands for on the sub's phone.
    public var plan: StormRoutePlan {
        StormRoutePlan(id: routeID, name: name, siteIDs: siteIDs, crewMemberIDs: [memberID], dispatchedAt: dispatchedAt,
                       dispatchedBy: dispatchedBy, orderRevision: orderRevision, orderChangedAt: orderChangedAt)
    }
}

/// What a sub's phone made from its cards, so it can take away what is no longer sent.
public struct SubMaterializedIDs: Equatable, Codable, Sendable {
    public var siteIDs: [UUID] = []
    public var customerIDs: [UUID] = []
    public var stormRunIDs: [UUID] = []
    public init() {}
}

extension AppData {
    /// Finished storms whose routes stay on a sub's phone (so they can look back at what they did).
    public static let subFinishedStormsKept = 3

    /// The cards the office's phone sends: one per subcontractor and dispatched storm route (storms in progress and the
    /// last few finished ones), and one per subcontractor and saved route they are on. Built the same way on every
    /// phone from the same records, so two office phones agree.
    public func derivedSubRouteCards() -> [SubRouteCard] {
        let subs = Dictionary(team.filter { $0.role == .subcontractor && $0.status != .disabled }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard !subs.isEmpty else { return [] }
        let siteByID = Dictionary(sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let phoneByClient = Dictionary(customers.map { ($0.id, $0.phone) }, uniquingKeysWith: { a, _ in a })
        func stops(_ ids: [UUID], for sub: TeamMember) -> (ids: [UUID], stops: [SubStopCard]) {
            var seen = Set<UUID>(), outIDs: [UUID] = [], out: [SubStopCard] = []
            for id in ids where seen.insert(id).inserted {
                guard let site = siteByID[id] else { continue }
                outIDs.append(id)
                out.append(SubStopCard(site: site, clientPhone: sub.subShowsClientPhone == true ? phoneByClient[site.customerID] : nil))
            }
            return (outIDs, out)
        }
        var cards: [SubRouteCard] = []
        let finished = stormRuns.filter { $0.finishedAt != nil }
            .sorted { ($0.finishedAt ?? .distantPast, $0.id.uuidString) > ($1.finishedAt ?? .distantPast, $1.id.uuidString) }
            .prefix(Self.subFinishedStormsKept)
        let runs = stormRuns.filter { $0.finishedAt == nil } + finished
        for run in runs {
            for plan in run.routes ?? [] where plan.isDispatched {
                for memberID in plan.crewMemberIDs {
                    guard let sub = subs[memberID] else { continue }
                    let s = stops(plan.siteIDs, for: sub)
                    cards.append(SubRouteCard(id: SubRouteCard.cardID(kind: .storm, sourceID: run.id, routeID: plan.id, memberID: memberID),
                                              memberID: memberID, kind: .storm, routeID: plan.id, name: plan.name, stormRunID: run.id,
                                              stormID: run.stormID, stormName: run.stormName, stormStartedAt: run.startedAt,
                                              stormFinishedAt: run.finishedAt, expectedInches: run.expectedInches, dispatchedAt: plan.dispatchedAt,
                                              dispatchedBy: plan.dispatchedBy, orderRevision: plan.orderRevision, orderChangedAt: plan.orderChangedAt,
                                              siteIDs: s.ids, stops: s.stops))
                }
            }
        }
        for route in savedRoutes {
            for memberID in route.crewMemberIDs {
                guard let sub = subs[memberID] else { continue }
                let s = stops(route.siteIDs, for: sub)
                cards.append(SubRouteCard(id: SubRouteCard.cardID(kind: .savedRoute, sourceID: route.id, routeID: route.id, memberID: memberID),
                                          memberID: memberID, kind: .savedRoute, routeID: route.id, name: route.name, orderRevision: 0,
                                          siteIDs: s.ids, stops: s.stops))
            }
        }
        return cards.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    /// On a sub's phone: makes the stand-in properties, client phones and storm routes from the cards received, and takes
    /// away the ones no longer sent. Nothing made here is ever sent back (a sub's phone only sends visits, route runs,
    /// stop claims and their own time).
    public mutating func applySubRoutes() {
        var siteOrder: [UUID] = [], wantSites: [UUID: Site] = [:], wantClients: [UUID: Customer] = [:]
        let cards = subRoutes.sorted { ($0.stormStartedAt ?? .distantPast, $0.id.uuidString) < ($1.stormStartedAt ?? .distantPast, $1.id.uuidString) }
        for card in cards {
            for stop in card.stops {
                if wantSites[stop.siteID] == nil { siteOrder.append(stop.siteID) }
                wantSites[stop.siteID] = stop.asSite()
                let clientID = SubStopCard.placeholderClientID(stop.siteID)
                if let phone = stop.clientPhone { wantClients[clientID] = Customer(id: clientID, name: "", phone: phone) }
            }
        }
        var runOrder: [UUID] = [], wantRuns: [UUID: StormRun] = [:]
        for card in cards where card.kind == .storm {
            guard let runID = card.stormRunID else { continue }
            if var run = wantRuns[runID] {
                run.routes = (run.routes ?? []) + [card.plan]
                for id in card.siteIDs where !run.siteIDs.contains(id) { run.siteIDs.append(id) }
                wantRuns[runID] = run
            } else {
                runOrder.append(runID)
                wantRuns[runID] = StormRun(id: runID, stormID: card.stormID ?? runID, stormName: card.stormName ?? card.name,
                                           startedAt: card.stormStartedAt ?? card.dispatchedAt ?? Date(timeIntervalSince1970: 0),
                                           expectedInches: card.expectedInches ?? 0, siteIDs: card.siteIDs, jobIDs: [],
                                           finishedAt: card.stormFinishedAt, routes: [card.plan])
            }
        }
        // Take away what was made before and is no longer sent, then put in what is.
        let oldSites = Set(subMaterialized.siteIDs), oldClients = Set(subMaterialized.customerIDs), oldRuns = Set(subMaterialized.stormRunIDs)
        sites.removeAll { oldSites.contains($0.id) && wantSites[$0.id] == nil }
        customers.removeAll { oldClients.contains($0.id) && wantClients[$0.id] == nil }
        stormRuns.removeAll { oldRuns.contains($0.id) && wantRuns[$0.id] == nil }
        func put<T: Identifiable>(_ value: T, _ list: inout [T]) where T.ID == UUID {
            if let i = list.firstIndex(where: { $0.id == value.id }) { list[i] = value } else { list.append(value) }
        }
        for id in siteOrder { if let s = wantSites[id] { put(s, &sites) } }
        for (_, c) in wantClients.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { put(c, &customers) }
        for id in runOrder { if let r = wantRuns[id] { put(r, &stormRuns) } }
        subMaterialized.siteIDs = siteOrder
        subMaterialized.customerIDs = wantClients.keys.sorted { $0.uuidString < $1.uuidString }
        subMaterialized.stormRunIDs = runOrder
    }

    /// On a sub's phone: the routes sent to them, storms in progress first.
    public var mySubRoutes: [SubRouteCard] {
        guard let me = currentMember?.id else { return subRoutes }
        return subRoutes.filter { $0.memberID == me }.sorted {
            let a = ($0.kind == .storm && $0.stormFinishedAt == nil) ? 0 : ($0.kind == .savedRoute ? 1 : 2)
            let b = ($1.kind == .storm && $1.stormFinishedAt == nil) ? 0 : ($1.kind == .savedRoute ? 1 : 2)
            if a != b { return a < b }
            return ($0.stormStartedAt ?? .distantPast) > ($1.stormStartedAt ?? .distantPast)
        }
    }
}
