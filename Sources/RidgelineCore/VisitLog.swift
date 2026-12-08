import Foundation

public enum GeofenceStatus: String, Codable, Sendable {
    case inside, outside, unknown
}

public enum ArrivalCheck {
    /// Compares the device location with the site. Without a site location or a device location the answer is
    /// `.unknown`, never a guess.
    public static func status(device: Coordinate?, site: Site, radiusMeters: Double = 75) -> GeofenceStatus {
        guard let device, let lat = site.latitude, let lon = site.longitude else { return .unknown }
        return Geo.distanceMeters(device, Coordinate(latitude: lat, longitude: lon)) <= radiusMeters ? .inside : .outside
    }
}

public enum PhotoKind: String, Codable, Sendable {
    case before, after, damage, gate, other
}

public struct PhotoRef: Equatable, Codable, Sendable {
    public var kind: PhotoKind
    public var filename: String
    public var capturedAt: Date
    /// SHA-256 of the image bytes, so a swapped photo is detectable.
    public var sha256: String

    /// Builds the reference for real image bytes: a unique file name and the SHA-256 of the bytes.
    public static func make(imageData: Data, kind: PhotoKind, capturedAt: Date, fileExtension: String = "jpg") -> PhotoRef {
        PhotoRef(kind: kind, filename: "\(UUID().uuidString).\(fileExtension)", capturedAt: capturedAt,
                 sha256: SHA256.hash(Array(imageData)).map { String(format: "%02x", $0) }.joined())
    }

    public init(kind: PhotoKind, filename: String, capturedAt: Date, sha256: String) {
        self.kind = kind
        self.filename = filename
        self.capturedAt = capturedAt
        self.sha256 = sha256
    }
}

/// What the crew recorded at a site during a storm.
public struct VisitRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var siteID: UUID
    public var crewMemberName: String
    public var stormID: String
    public var arrival: Date
    public var departure: Date?
    /// Whether the device was at the site when the visit was logged. `.unknown` when no location check was made.
    public var geofence: GeofenceStatus
    public var status: VisitStatus
    public var snowDepthInches: Double
    public var weatherNote: String
    public var saltPounds: Double
    public var photos: [PhotoRef]
    public var note: String
    /// What was spread (see ProofPacket.swift). Optional so visits saved before this field still load and hash the same.
    public var material: MaterialType?
    /// Amount of `material`, in its unit (pounds, or gallons for liquid brine).
    public var materialAmount: Double?

    // Field flow (Ridgeline Ops Pro phase 2, FieldVisit.swift). Every one is optional and left out of the saved JSON when
    // nil, so a visit saved before these existed encodes to the same bytes and keeps its hash in the log.
    /// How the arrival was recorded: the phone's GPS, or tapped by hand.
    public var checkInMethod: VisitCheckMethod?
    /// How the departure was recorded.
    public var checkOutMethod: VisitCheckMethod?
    /// Everyone on the crew at this stop, the person who logged it first. Nil on older visits (`crewMemberName` only).
    public var crewNames: [String]?
    /// The property's services the crew did, in the property's order. Nil on older visits.
    public var servicesDone: [String]?
    /// Where the phone was when the crew checked in, set by the device. Never typed or edited.
    public var gpsPoint: VisitGPSPoint?
    /// Each material spread, with its unit, the area and the spread rate. Nil on older visits (see `material`).
    public var materials: [VisitMaterialEntry]?
    /// The route run the visit was logged from, when it came from Drive mode.
    public var routeRunID: UUID?
    /// Ridgeline Ops Pro, phase 5: why a skipped visit was not serviced, when it was the customer's choice
    /// (`.customerDeclined`). The status stays `.skipped(reason:)`, so older app versions read it as a skip and it is
    /// never billed. Nil on every other visit (left out of the JSON, so older visits keep their hash).
    public var outcome: VisitOutcome?
    /// Ridgeline Ops Pro, phase 7: the team member whose login logged the visit (a subcontractor's pay statement counts
    /// their visits by it). Set by the device; nil on older visits and on the owner's (left out of the JSON, so older
    /// visits keep their hash).
    public var byMemberID: UUID?

    public init(id: UUID = UUID(), siteID: UUID, crewMemberName: String, stormID: String, arrival: Date,
                departure: Date? = nil, geofence: GeofenceStatus = .unknown, status: VisitStatus = .completed,
                snowDepthInches: Double = 0, weatherNote: String = "", saltPounds: Double = 0,
                photos: [PhotoRef] = [], note: String = "", material: MaterialType? = nil, materialAmount: Double? = nil,
                checkInMethod: VisitCheckMethod? = nil, checkOutMethod: VisitCheckMethod? = nil, crewNames: [String]? = nil,
                servicesDone: [String]? = nil, gpsPoint: VisitGPSPoint? = nil, materials: [VisitMaterialEntry]? = nil,
                routeRunID: UUID? = nil, outcome: VisitOutcome? = nil, byMemberID: UUID? = nil) {
        self.byMemberID = byMemberID
        self.id = id
        self.siteID = siteID
        self.crewMemberName = crewMemberName
        self.stormID = stormID
        self.arrival = arrival
        self.departure = departure
        self.geofence = geofence
        self.status = status
        self.snowDepthInches = snowDepthInches
        self.weatherNote = weatherNote
        self.saltPounds = saltPounds
        self.photos = photos
        self.note = note
        self.material = material
        self.materialAmount = materialAmount
        self.checkInMethod = checkInMethod
        self.checkOutMethod = checkOutMethod
        self.crewNames = crewNames
        self.servicesDone = servicesDone
        self.gpsPoint = gpsPoint
        self.materials = materials
        self.routeRunID = routeRunID
        self.outcome = outcome
    }

    /// The customer turned the service down at the door (or asked the crew to leave). Always a skipped visit.
    public var isCustomerDeclined: Bool {
        if case .skipped = status { return outcome == .customerDeclined }
        return false
    }

    /// "Done", "Could not service: Gate locked", "Customer declined service: Not needed today".
    public var outcomeText: String {
        switch status {
        case .completed: return "Done"
        case .skipped(let reason):
            let head = isCustomerDeclined ? "Customer declined service" : "Could not service"
            return reason.isEmpty ? head : "\(head): \(reason)"
        }
    }

    public var hasBeforePhoto: Bool { photos.contains { $0.kind == .before } }
    public var hasAfterPhoto: Bool { photos.contains { $0.kind == .after } }

    public var durationHours: Double {
        guard let departure else { return 0 }
        return max(departure.timeIntervalSince(arrival), 0) / 3600
    }

    /// Time on site from check-in to check-out, nil without a check-out.
    public var secondsOnSite: Double? {
        guard let departure else { return nil }
        return max(departure.timeIntervalSince(arrival), 0)
    }

    /// Everyone on the crew: the names saved with the visit, or the one name older visits have.
    public var allCrewNames: [String] {
        if let crewNames, !crewNames.isEmpty { return crewNames }
        return [crewMemberName]
    }

    /// What salt cost at `saltCostPerPound`, for billing time-and-materials contracts. `saltPounds` holds the salt of
    /// every entry, so older and newer visits are priced the same way.
    public func materialsCost(saltCostPerPound: Money) -> Money {
        guard saltPounds > 0, saltCostPerPound.cents > 0 else { return .zero }
        return Money(cents: Int((Double(saltCostPerPound.cents) * saltPounds).rounded()))
    }

    /// Billing view of this record.
    public func asBillingVisit(materials: Money = .zero) -> Visit {
        Visit(id: id, stormID: stormID, date: arrival, status: status,
              snowDepthInches: snowDepthInches, hours: durationHours, materials: materials,
              materialEntries: billingMaterialEntries, servicesDone: servicesDone ?? [], proofGaps: proofGaps)
    }

    /// What was spread, for billing: the structured entries, or the one material older visits have, or their salt pounds.
    public var billingMaterialEntries: [VisitMaterialEntry] {
        if let materials { return materials.filter { $0.type != MaterialType.none && $0.quantity > 0 } }
        if let t = material, t != MaterialType.none, let a = materialAmount, a > 0 {
            return [VisitMaterialEntry(id: id, type: t, quantity: a, unit: t.unit)]
        }
        if saltPounds > 0 { return [VisitMaterialEntry(id: id, type: .rockSalt, quantity: saltPounds, unit: .pounds)] }
        return []
    }

    /// What the proof of a completed visit is missing, for the office's review before invoices go out.
    public var proofGaps: [String] {
        guard status == .completed else { return [] }
        var out: [String] = []
        if !hasAfterPhoto { out.append("No after photo") }
        if departure == nil { out.append("No check-out time") }
        if gpsPoint == nil && geofence != .inside { out.append("No GPS point") }
        return out
    }
}

/// Why a visit ended the way it did, beyond done or skipped. Saved as a plain string, so a value added by a later app
/// version still loads (and keeps its hash) on an older one.
public struct VisitOutcome: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// The customer declined the service. Logged as a skipped visit with the customer's reason.
    public static let customerDeclined = VisitOutcome(rawValue: "customerDeclined")
}

/// The verified weather attached to one visit (VerifiedWeather.swift). Stamps form their own chain inside the log, and
/// each one also covers the hash of the visit entry it belongs to, so changing the weather, moving it to another visit
/// or changing the visit afterwards all break `VisitLog.verify()`. A visit gets at most one stamp, never replaced.
public struct VisitWeatherStamp: Equatable, Codable, Sendable {
    public var visitID: UUID
    /// The visit entry's hash when the weather was attached.
    public var visitHash: String
    public var weather: VerifiedWeather
    public var previousHash: String
    public var hash: String
}

public struct VisitLogEntry: Equatable, Codable, Sendable {
    public var record: VisitRecord
    public var previousHash: String
    public var hash: String
    /// True for a visit recorded on another phone and received through team sync. It is not part of this phone's chain:
    /// its hash covers the record alone, so it is checked on its own. Nil for visits logged here (and in older files).
    public var synced: Bool? = nil
}

/// Append-only, hash-chained log. Editing or removing any earlier entry breaks `verify()`.
/// With team sync, visits from other phones are added with `appendSynced`: each carries a hash of its own record
/// (previous hash = genesis) instead of joining this phone's chain, so honest merged logs verify and an edited record
/// is still caught. Visits logged on this phone keep forming one chain, skipping over the synced ones.
/// This makes the log tamper-evident for insurance and claim disputes; it is not a legal guarantee on its own.
public struct VisitLog: Equatable, Codable, Sendable {
    public private(set) var entries: [VisitLogEntry] = []
    /// Verified weather per visit (Ridgeline Ops Pro, phase 5). Nil in logs saved before it, and left out of the saved
    /// JSON until the first stamp, so older files write back unchanged.
    public private(set) var weatherStamps: [VisitWeatherStamp]? = nil
    public static let genesisHash = String(repeating: "0", count: 64)

    public init() {}

    public mutating func append(_ record: VisitRecord) {
        let previous = entries.last(where: { $0.synced != true })?.hash ?? Self.genesisHash
        entries.append(VisitLogEntry(record: record, previousHash: previous, hash: Self.hash(record, previous: previous)))
    }

    /// Adds a visit recorded on another phone (team sync). A visit already in the log is not added again or changed.
    @discardableResult
    public mutating func appendSynced(_ record: VisitRecord) -> Bool {
        guard !entries.contains(where: { $0.record.id == record.id }) else { return false }
        entries.append(VisitLogEntry(record: record, previousHash: Self.genesisHash,
                                     hash: Self.hash(record, previous: Self.genesisHash), synced: true))
        return true
    }

    /// Attaches verified weather to a visit in the log. False when the visit is not here or already has its weather.
    @discardableResult
    public mutating func attachWeather(_ weather: VerifiedWeather, toVisit visitID: UUID) -> Bool {
        guard let entry = entries.first(where: { $0.record.id == visitID }),
              !(weatherStamps ?? []).contains(where: { $0.visitID == visitID }) else { return false }
        let previous = weatherStamps?.last?.hash ?? Self.genesisHash
        let stamp = VisitWeatherStamp(visitID: visitID, visitHash: entry.hash, weather: weather, previousHash: previous,
                                      hash: Self.stampHash(weather, visitID: visitID, visitHash: entry.hash, previous: previous))
        weatherStamps = (weatherStamps ?? []) + [stamp]
        return true
    }

    public func weatherStamp(for visitID: UUID) -> VisitWeatherStamp? {
        weatherStamps?.first { $0.visitID == visitID }
    }

    /// The stamp's own hash still matches, and it still belongs to the visit entry as it is now.
    public func stampIntact(_ stamp: VisitWeatherStamp) -> Bool {
        guard let entry = entries.first(where: { $0.record.id == stamp.visitID }), entry.hash == stamp.visitHash else { return false }
        return stamp.hash == Self.stampHash(stamp.weather, visitID: stamp.visitID, visitHash: stamp.visitHash, previous: stamp.previousHash)
    }

    static func stampHash(_ weather: VerifiedWeather, visitID: UUID, visitHash: String, previous: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = (try? encoder.encode(weather)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return SHA256.hex(previous + visitID.uuidString + visitHash + json)
    }

    public func verify() -> Bool {
        guard verifyWeather() else { return false }
        var previous = Self.genesisHash
        for e in entries {
            if e.synced == true {
                // From another phone: its own hash must still match its record.
                if e.previousHash != Self.genesisHash || e.hash != Self.hash(e.record, previous: Self.genesisHash) { return false }
                continue
            }
            if e.previousHash != previous { return false }
            if e.hash != Self.hash(e.record, previous: previous) { return false }
            previous = e.hash
        }
        return true
    }

    /// The weather stamps chain, belong to visits in the log as they are now, and each visit has at most one.
    private func verifyWeather() -> Bool {
        guard let stamps = weatherStamps else { return true }
        var previous = Self.genesisHash
        var seen = Set<UUID>()
        for s in stamps {
            guard s.previousHash == previous, seen.insert(s.visitID).inserted, stampIntact(s) else { return false }
            previous = s.hash
        }
        return true
    }

    public func records(forSite siteID: UUID) -> [VisitRecord] {
        entries.map(\.record).filter { $0.siteID == siteID }
    }

    static func hash(_ record: VisitRecord, previous: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = (try? encoder.encode(record)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return SHA256.hex(previous + json)
    }

    // Test hook: lets tests simulate tampering without a public mutator.
    mutating func _tamper(at index: Int, _ change: (inout VisitRecord) -> Void) {
        change(&entries[index].record)
    }

    mutating func _tamperWeather(at index: Int, _ change: (inout VisitWeatherStamp) -> Void) {
        guard weatherStamps != nil else { return }
        change(&weatherStamps![index])
    }
}

/// Plain-text dispute packet an owner can send to an insurer or customer.
public enum DisputePacket {
    public static func render(site: Site, log: VisitLog, from: Date? = nil, to: Date? = nil,
                              timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")

        let records = log.records(forSite: site.id)
            .filter { (from == nil || $0.arrival >= from!) && (to == nil || $0.arrival <= to!) }
            .sorted { $0.arrival < $1.arrival }

        var lines: [String] = []
        lines.append("PROOF OF SERVICE: \(site.address)")
        lines.append("Log integrity check: \(log.verify() ? "PASSED" : "FAILED (log was altered)")")
        lines.append("Visits: \(records.count)")
        lines.append("")
        for r in records {
            let out = r.departure.map { f.string(from: $0) } ?? "n/a"
            var status = "completed"
            if case .skipped(let reason) = r.status {
                status = r.isCustomerDeclined ? "customer declined service (\(reason))" : "skipped (\(reason))"
            }
            lines.append("\(f.string(from: r.arrival)) to \(out) | storm \(r.stormID) | \(status)")
            lines.append("  crew: \(r.allCrewNames.joined(separator: ", ")) | at site (location check): \(r.geofence.rawValue) | depth: \(r.snowDepthInches) in | salt: \(r.saltPounds) lb")
            if r.material != nil || r.materials != nil { lines.append("  material: \(r.materialSummary)") }
            if let services = r.servicesDone, !services.isEmpty { lines.append("  services: \(services.joined(separator: ", "))") }
            if let point = r.gpsPoint { lines.append("  GPS: \(point.text)") }
            if let w = log.weatherStamp(for: r.id)?.weather { lines.append("  verified weather (\(w.source)): \(VerifiedWeatherText.summary(w))") }
            if !r.weatherNote.isEmpty { lines.append("  crew note on weather: \(r.weatherNote)") }
            lines.append("  photos: \(r.photos.count) (before: \(r.hasBeforePhoto ? "yes" : "no"), after: \(r.hasAfterPhoto ? "yes" : "no"))")
            if !r.note.isEmpty { lines.append("  note: \(r.note)") }
        }
        return lines.joined(separator: "\n")
    }
}
