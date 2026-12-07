import Foundation

// Field flow (Ridgeline Ops Pro, phase 2): what the crew records at a stop in Drive mode, and how it becomes a visit in
// the append-only log (VisitLog.swift). Check-in and check-out with how each was recorded, time on site, the property's
// services done, the materials spread with their spread rate, the crew on the truck and the phone's GPS point.
// Pure logic, tested on Linux; the screens are RidgelineUI/DriveModeView.swift and FieldFlowViews.swift.

/// How an arrival or departure was recorded.
public enum VisitCheckMethod: String, Codable, Sendable {
    /// The phone's GPS put the truck at (or away from) the stop.
    case gps
    /// Someone tapped Check in, Done or Failed.
    case manual

    /// Words for the proof packet: "by GPS", "tapped by the crew".
    public var proofText: String { self == .gps ? "by GPS" : "tapped by the crew" }
    public var shortText: String { self == .gps ? "GPS" : "tapped" }
}

/// Where the phone was, saved on a visit by the device. Rounded to 5 decimals (about 1 m) and whole seconds.
public struct VisitGPSPoint: Equatable, Codable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// The phone's horizontal accuracy for this fix, in meters.
    public var accuracyMeters: Double
    public var at: Date

    public init(latitude: Double, longitude: Double, accuracyMeters: Double, at: Date) {
        self.latitude = (latitude * 100_000).rounded() / 100_000
        self.longitude = (longitude * 100_000).rounded() / 100_000
        self.accuracyMeters = max(accuracyMeters, 0).rounded()
        self.at = Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded())
    }

    /// A point from a GPS fix, or nil when the fix has no usable accuracy or position.
    public init?(fix: LocationFix) {
        let c = fix.coordinate
        guard fix.accuracyMeters >= 0, fix.accuracyMeters.isFinite, c.latitude.isFinite, c.longitude.isFinite,
              (-90...90).contains(c.latitude), (-180...180).contains(c.longitude), !(c.latitude == 0 && c.longitude == 0) else { return nil }
        self.init(latitude: c.latitude, longitude: c.longitude, accuracyMeters: fix.accuracyMeters, at: fix.timestamp)
    }

    public var coordinate: Coordinate { Coordinate(latitude: latitude, longitude: longitude) }

    /// "44.97760 N, 93.26500 W (within 8 m)".
    public var text: String { "\(PhotoStamp.format(coordinate)) (within \(Int(accuracyMeters)) m)" }
}

/// One material spread at a stop: what, how much, in which unit, and over how big an area.
public struct VisitMaterialEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var type: MaterialType
    public var quantity: Double
    public var unit: MaterialUnit
    /// The area treated, in square feet, when known. Gives the spread rate.
    public var areaSqFt: Double?
    /// The weight of one bag, for amounts in bags. 50 lb when not set.
    public var bagPounds: Double?

    public static let defaultBagPounds = 50.0

    public init(id: UUID = UUID(), type: MaterialType, quantity: Double, unit: MaterialUnit? = nil, areaSqFt: Double? = nil,
                bagPounds: Double? = nil) {
        self.id = id
        self.type = type
        self.quantity = max(quantity.isFinite ? quantity : 0, 0)
        let u = unit ?? type.entryUnit
        self.unit = type.units.contains(u) ? u : type.entryUnit
        self.areaSqFt = areaSqFt.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.bagPounds = bagPounds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// The amount in the material's own unit (pounds, or gallons for liquids). Nil for a unit that does not fit it.
    public var baseAmount: Double? {
        switch unit {
        case .pounds: return type.isLiquid ? nil : quantity
        case .tons: return type.isLiquid ? nil : quantity * 2000
        case .bags: return type.isLiquid ? nil : quantity * (bagPounds ?? Self.defaultBagPounds)
        case .gallons: return type.isLiquid ? quantity : nil
        }
    }

    /// Pounds (or gallons for liquids) per 1,000 sq ft, when the area is known.
    public var spreadRate: Double? { VisitSpread.ratePer1000(amount: baseAmount, areaSqFt: areaSqFt) }

    /// "Rock salt, 200 lb (10 lb per 1,000 sq ft)", "Ice melt, 2 bags (100 lb)".
    public var summary: String {
        var text = "\(type.title), \(MaterialFormat.amount(quantity, unit: unit))"
        var extra: [String] = []
        if unit != type.unit, let base = baseAmount { extra.append(MaterialFormat.amount(base, unit: type.unit)) }
        if let rate = spreadRate { extra.append(VisitSpread.rateText(rate, unit: type.unit)) }
        if !extra.isEmpty { text += " (\(extra.joined(separator: ", ")))" }
        return text
    }
}

/// Spread rate: amount per 1,000 sq ft, the way salt rates are written on the bag and in snow contracts.
public enum VisitSpread {
    public static func ratePer1000(amount: Double?, areaSqFt: Double?) -> Double? {
        guard let amount, let area = areaSqFt, amount.isFinite, area.isFinite, amount >= 0, area > 0 else { return nil }
        return amount / area * 1000
    }

    /// The amount that spreads `rate` per 1,000 sq ft over `areaSqFt`.
    public static func amount(forRate rate: Double, areaSqFt: Double) -> Double {
        guard rate.isFinite, areaSqFt.isFinite, rate > 0, areaSqFt > 0 else { return 0 }
        return rate * areaSqFt / 1000
    }

    /// "12.5 lb per 1,000 sq ft".
    public static func rateText(_ rate: Double, unit: MaterialUnit) -> String {
        "\(MaterialFormat.number(rate)) \(unit.short) per 1,000 sq ft"
    }

    /// One-tap amounts for the big stepper.
    public static func presets(for unit: MaterialUnit) -> [Double] {
        switch unit {
        case .pounds: return [25, 50, 100, 200, 400]
        case .gallons: return [10, 25, 50, 100]
        case .bags: return [1, 2, 3, 5, 10]
        case .tons: return [0.25, 0.5, 1, 2]
        }
    }

    /// What one tap of plus or minus adds.
    public static func step(for unit: MaterialUnit) -> Double {
        switch unit {
        case .pounds: return 10
        case .gallons: return 5
        case .bags: return 1
        case .tons: return 0.25
        }
    }

    /// Area presets, in square feet: a walk, a driveway, a small lot, a big lot.
    public static let areaPresets: [Double] = [500, 1_000, 2_500, 5_000, 10_000, 20_000]
}

/// Everything the crew recorded at a stop, ready to become a visit.
public struct FieldVisitInput: Equatable, Sendable {
    public var siteID: UUID
    public var stormID: String
    /// The crew at the stop; the first name is the person who logged it.
    public var crewNames: [String]
    public var arrival: Date
    public var departure: Date
    public var checkInMethod: VisitCheckMethod
    public var checkOutMethod: VisitCheckMethod
    public var gpsPoint: VisitGPSPoint?
    public var status: VisitStatus
    public var snowDepthInches: Double
    public var services: [String]
    public var materials: [VisitMaterialEntry]
    public var photos: [PhotoRef]
    public var note: String
    public var routeRunID: UUID?

    public init(siteID: UUID, stormID: String, crewNames: [String], arrival: Date, departure: Date,
                checkInMethod: VisitCheckMethod, checkOutMethod: VisitCheckMethod, gpsPoint: VisitGPSPoint? = nil,
                status: VisitStatus = .completed, snowDepthInches: Double = 0, services: [String] = [],
                materials: [VisitMaterialEntry] = [], photos: [PhotoRef] = [], note: String = "", routeRunID: UUID? = nil) {
        self.siteID = siteID
        self.stormID = stormID
        self.crewNames = crewNames
        self.arrival = arrival
        self.departure = departure
        self.checkInMethod = checkInMethod
        self.checkOutMethod = checkOutMethod
        self.gpsPoint = gpsPoint
        self.status = status
        self.snowDepthInches = snowDepthInches
        self.services = services
        self.materials = materials
        self.photos = photos
        self.note = note
        self.routeRunID = routeRunID
    }
}

public enum FieldVisit {
    /// Most names kept on one visit, and the longest name.
    public static let maxCrew = 12
    public static let maxNameLength = 80

    /// Trimmed, non-empty, each name once (ignoring case), in the order given.
    public static func cleanCrew(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for n in names {
            let name = String(n.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
            guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { continue }
            out.append(name)
            if out.count == maxCrew { break }
        }
        return out
    }

    /// The property's services, in its order: what is checked before the crew changes anything.
    public static func defaultServices(for site: Site?) -> [String] {
        cleanCrew(site?.services.map(\.name) ?? [])
    }

    /// The chosen services in the property's order, then any others in the order chosen.
    public static func ordered(_ chosen: [String], site: Site?) -> [String] {
        let picked = cleanCrew(chosen)
        let keys = Set(picked.map { $0.lowercased() })
        let inOrder = defaultServices(for: site).filter { keys.contains($0.lowercased()) }
        let known = Set(inOrder.map { $0.lowercased() })
        return inOrder + picked.filter { !known.contains($0.lowercased()) }
    }

    /// GPS check-in means the phone was at the stop. Otherwise the saved point is compared with the site.
    public static func geofence(point: VisitGPSPoint?, site: Site?, checkInMethod: VisitCheckMethod) -> GeofenceStatus {
        if checkInMethod == .gps { return .inside }
        guard let point, let site else { return .unknown }
        return ArrivalCheck.status(device: point.coordinate, site: site)
    }

    /// The visit for the log. The older single-material fields are filled too, so totals, job costing and older app
    /// versions reading a synced visit still see the salt: `saltPounds` is every salt entry in pounds, and `material`
    /// is the first material with all of it in that material's unit.
    public static func record(_ input: FieldVisitInput, site: Site?, id: UUID = UUID()) -> VisitRecord {
        let crew = cleanCrew(input.crewNames)
        let lead = crew.first ?? "Name not entered"
        let skipped: Bool = { if case .skipped = input.status { return true } else { return false } }()
        let used = skipped ? [] : input.materials.filter { $0.type != .none && $0.quantity > 0 && $0.baseAmount != nil }
        let salt = used.filter { $0.type.isSalt }.compactMap(\.baseAmount).reduce(0, +)
        let first = used.first?.type
        let firstAmount = first.map { t in used.filter { $0.type == t }.compactMap(\.baseAmount).reduce(0, +) }
        let departure = max(input.departure, input.arrival)
        return VisitRecord(id: id, siteID: input.siteID, crewMemberName: lead, stormID: input.stormID, arrival: input.arrival,
                           departure: departure,
                           geofence: geofence(point: input.gpsPoint, site: site, checkInMethod: input.checkInMethod),
                           status: input.status,
                           snowDepthInches: skipped ? 0 : max(input.snowDepthInches.isFinite ? input.snowDepthInches : 0, 0),
                           saltPounds: salt,
                           photos: input.photos,
                           note: input.note.trimmingCharacters(in: .whitespacesAndNewlines),
                           material: skipped ? nil : (first ?? MaterialType.none),
                           materialAmount: firstAmount,
                           checkInMethod: input.checkInMethod, checkOutMethod: input.checkOutMethod,
                           crewNames: crew.isEmpty ? nil : crew,
                           servicesDone: skipped ? nil : ordered(input.services, site: site),
                           gpsPoint: input.gpsPoint,
                           materials: skipped ? nil : used,
                           routeRunID: input.routeRunID)
    }
}

extension AppData {
    /// Visits at a site as billing sees them, with the salt they used priced at `saltCostPerPound`
    /// (time-and-materials contracts bill it with their markup; the billing rules themselves are in SnowBilling.swift).
    public func billingVisits(forSite siteID: UUID) -> [Visit] {
        visitLog.records(forSite: siteID).map { $0.asBillingVisit(materials: $0.materialsCost(saltCostPerPound: saltCostPerPound)) }
    }

    /// The materials spread at a site on its most recent visit that had any, for a one-tap "same as last time".
    public func lastMaterials(atSite siteID: UUID) -> [VisitMaterialEntry] {
        let records = visitLog.records(forSite: siteID).filter { $0.status == .completed }.sorted { $0.arrival > $1.arrival }
        for r in records {
            if let m = r.materials, !m.isEmpty { return m.map { VisitMaterialEntry(type: $0.type, quantity: $0.quantity, unit: $0.unit, areaSqFt: $0.areaSqFt, bagPounds: $0.bagPounds) } }
            if r.materials == nil, let t = r.material, t != MaterialType.none, let a = r.materialAmount, a > 0 {
                return [VisitMaterialEntry(type: t, quantity: a, unit: t.unit)]
            }
        }
        return []
    }

    /// The name visits and shifts are saved under on this phone: the signed-in team member, else the owner's account
    /// name, else the name typed on this phone (`storedName`).
    public func fieldWorkerName(storedName: String = "") -> String {
        if let m = currentMember { return m.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        let owner = account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return owner.isEmpty ? storedName.trimmingCharacters(in: .whitespacesAndNewlines) : owner
    }
}
