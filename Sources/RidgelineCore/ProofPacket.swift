import Foundation

// MARK: - Material spread on a visit

/// The unit a material amount was entered in. Solids convert to pounds (a ton is 2,000 lb, a bag weighs what the
/// entry says, 50 lb unless set), liquids stay in gallons.
public enum MaterialUnit: String, Codable, Sendable, CaseIterable {
    case pounds, gallons, bags, tons

    /// Short label after a number: "lb", "gal", "bags", "tons".
    public var short: String {
        switch self {
        case .pounds: return "lb"
        case .gallons: return "gal"
        case .bags: return "bags"
        case .tons: return "tons"
        }
    }

    /// The label for one: "lb", "gal", "bag", "ton".
    public var singular: String {
        switch self {
        case .bags: return "bag"
        case .tons: return "ton"
        default: return short
        }
    }

    public var title: String {
        switch self {
        case .pounds: return "Pounds"
        case .gallons: return "Gallons"
        case .bags: return "Bags"
        case .tons: return "Tons"
        }
    }
}

/// What the crew spread at a site. New cases go before `none`; the raw values are what is saved, so they never change.
public enum MaterialType: String, Codable, Sendable, CaseIterable {
    case rockSalt, treatedSalt, saltSandMix, sand, iceMelt, calciumChloride, magnesiumChloride, liquidBrine, none

    public var title: String {
        switch self {
        case .rockSalt: return "Rock salt"
        case .treatedSalt: return "Treated salt"
        case .saltSandMix: return "Salt and sand mix"
        case .sand: return "Sand"
        case .iceMelt: return "Ice melt"
        case .calciumChloride: return "Calcium chloride"
        case .magnesiumChloride: return "Magnesium chloride"
        case .liquidBrine: return "Liquid brine"
        case .none: return "None"
        }
    }

    public var isLiquid: Bool { self == .liquidBrine }

    /// The unit totals are kept in: gallons for liquid brine, pounds for everything else.
    public var unit: MaterialUnit { isLiquid ? .gallons : .pounds }

    /// Units the crew may enter this material in.
    public var units: [MaterialUnit] {
        switch self {
        case .liquidBrine: return [.gallons]
        case .none: return []
        case .iceMelt, .calciumChloride, .magnesiumChloride: return [.bags, .pounds]
        default: return [.pounds, .bags, .tons]
        }
    }

    /// The unit a new entry starts in: bags for bagged products, gallons for brine, pounds otherwise.
    public var entryUnit: MaterialUnit { units.first ?? .pounds }

    /// Salt counts toward the salt pounds used for job costing.
    public var isSalt: Bool { self == .rockSalt || self == .treatedSalt }

    /// The materials offered in the field, most used first (everything but None).
    public static var fieldChoices: [MaterialType] { allCases.filter { $0 != .none } }
}

public enum MaterialFormat {
    /// "200 lb", "12.5 gal", "1 bag", "3 bags". Whole numbers drop the decimal.
    public static func amount(_ value: Double, unit: MaterialUnit) -> String {
        let n = unit == .tons ? hundredths(value) : number(value)   // a quarter ton is a usual load
        return "\(n) \(n == "1" ? unit.singular : unit.short)"
    }

    /// One line for the proof packet. Older visits without a material fall back to their salt pounds.
    public static func describe(material: MaterialType?, amount: Double?, legacySaltPounds: Double = 0) -> String {
        guard let material else {
            return legacySaltPounds > 0 ? "Salt, \(Self.amount(legacySaltPounds, unit: .pounds))" : "Not recorded"
        }
        if material == MaterialType.none { return "None" }
        guard let amount, amount > 0 else { return "\(material.title), amount not entered" }
        return "\(material.title), \(Self.amount(amount, unit: material.unit))"
    }

    static func hundredths(_ value: Double) -> String {
        let h = (value * 100).rounded() / 100
        if h == h.rounded() { return String(format: "%.0f", h) }
        let text = String(format: "%.2f", h)
        return text.hasSuffix("0") ? String(text.dropLast()) : text
    }

    static func number(_ value: Double) -> String {
        let tenth = (value * 10).rounded() / 10
        return tenth == tenth.rounded() ? String(format: "%.0f", tenth) : String(format: "%.1f", tenth)
    }

    /// "1,200" for areas.
    public static func grouped(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "en_US")
        return f.string(from: NSNumber(value: value.rounded())) ?? String(Int(value.rounded()))
    }
}

extension VisitRecord {
    /// "Rock salt, 200 lb (10 lb per 1,000 sq ft)", several joined with "; ", "None", or "Not recorded".
    public var materialSummary: String {
        if let materials {
            let used = materials.filter { $0.type != .none && $0.quantity > 0 }
            return used.isEmpty ? "None" : used.map(\.summary).joined(separator: "; ")
        }
        return MaterialFormat.describe(material: material, amount: materialAmount, legacySaltPounds: saltPounds)
    }
}

// MARK: - Stamp burned into each photo

public enum PhotoStamp {
    /// Longest line drawn on a photo; longer text is cut with "...".
    public static let maxLineLength = 70

    /// The lines burned into the dark band at the bottom of a photo: date and time, address, GPS when known,
    /// and the weather note when there is one.
    public static func lines(capturedAt: Date, address: String, coordinate: Coordinate?, weatherNote: String,
                             timeZone: TimeZone = .current) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "MMM d, yyyy h:mm a"
        var when = f.string(from: capturedAt)
        if let zone = timeZone.abbreviation(for: capturedAt) { when += " \(zone)" }

        var out = [when]
        let place = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !place.isEmpty { out.append(place) }
        if let coordinate { out.append("GPS \(format(coordinate))") }
        let weather = weatherNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !weather.isEmpty { out.append("Weather: \(weather)") }
        return out.map(truncate)
    }

    /// "44.97760 N, 93.26500 W"
    public static func format(_ c: Coordinate) -> String {
        let lat = String(format: "%.5f", abs(c.latitude))
        let lon = String(format: "%.5f", abs(c.longitude))
        return "\(lat) \(c.latitude >= 0 ? "N" : "S"), \(lon) \(c.longitude >= 0 ? "E" : "W")"
    }

    static func truncate(_ line: String) -> String {
        let oneLine = line.replacingOccurrences(of: "\n", with: " ")
        guard oneLine.count > maxLineLength else { return oneLine }
        return String(oneLine.prefix(maxLineLength - 3)) + "..."
    }
}

// MARK: - Proof packet per visit

/// Result of checking one stored photo against the fingerprint saved when it was taken.
public enum PhotoCheck: String, Equatable, Sendable {
    case intact, missing, changed, notChecked
}

extension PhotoStorage {
    public func check(_ ref: PhotoRef) -> PhotoCheck {
        do {
            _ = try data(for: ref)
            return .intact
        } catch PhotoStorageError.hashMismatch {
            return .changed
        } catch {
            return .missing
        }
    }
}

/// Chain of custody for one visit: is the record unchanged, is the log intact, do the photos match.
public enum CustodyStatus: Equatable, Sendable {
    case verified
    case photosNotChecked
    case photoProblem(missing: Int, changed: Int)
    case logAltered
    case recordAltered

    public var isGood: Bool { self == .verified || self == .photosNotChecked }

    public var text: String {
        switch self {
        case .verified: return "Verified: record and photos unchanged since saved"
        case .photosNotChecked: return "Record unchanged. Photos not checked on this device"
        case .photoProblem(let missing, let changed):
            var parts: [String] = []
            if missing > 0 { parts.append("\(missing) missing") }
            if changed > 0 { parts.append("\(changed) changed since taken") }
            return "Photo problem: " + parts.joined(separator: ", ")
        case .logAltered: return "Log altered: an earlier entry was changed"
        case .recordAltered: return "This record was changed after it was saved"
        }
    }
}

public struct ProofFact: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case normal, good, warning, bad }
    public let label: String
    public let value: String
    public let tone: Tone

    public init(_ label: String, _ value: String, tone: Tone = .normal) {
        self.label = label
        self.value = value
        self.tone = tone
    }
}

/// The proof summary for one visit, shown as a card and shared as text.
public struct VisitProof: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let heading: String
    public let facts: [ProofFact]
    public let custody: CustodyStatus
    /// The visit's hash in the log.
    public let fingerprint: String
    /// The verified weather (VerifiedWeather.swift), set by the app from the National Weather Service. Empty until the
    /// app has looked it up.
    public var weather: [ProofFact] = []
    /// The weather stamp's hash, when there is one.
    public var weatherFingerprint: String? = nil
}

public enum ProofPacket {
    /// Proof for every visit at the site, oldest first.
    public static func visits(site: Site, log: VisitLog, timeZone: TimeZone = .current,
                              photoCheck: (PhotoRef) -> PhotoCheck = { _ in .notChecked }) -> [VisitProof] {
        let verified = log.verify()
        return log.entries
            .filter { $0.record.siteID == site.id }
            .sorted { $0.record.arrival < $1.record.arrival }
            .map { proof(for: $0, logVerified: verified, timeZone: timeZone, photoCheck: photoCheck, weather: log.weatherStamp(for: $0.record.id),
                         weatherIntact: log.weatherStamp(for: $0.record.id).map(log.stampIntact) ?? true) }
    }

    public static func proof(for entry: VisitLogEntry, logVerified: Bool, timeZone: TimeZone = .current,
                             photoCheck: (PhotoRef) -> PhotoCheck = { _ in .notChecked },
                             weather: VisitWeatherStamp? = nil, weatherIntact: Bool = true) -> VisitProof {
        let r = entry.record
        let full = dateFormatter("MMM d, yyyy h:mm a", timeZone)
        let day = dateFormatter("MMM d, yyyy", timeZone)

        var facts: [ProofFact] = []
        func how(_ m: VisitCheckMethod?) -> String { m.map { ", \($0.proofText)" } ?? "" }
        facts.append(ProofFact("Arrived", full.string(from: r.arrival) + how(r.checkInMethod)))
        facts.append(ProofFact("Left", r.departure.map { full.string(from: $0) + how(r.checkOutMethod) } ?? "Not recorded",
                               tone: r.departure == nil ? .warning : .normal))
        facts.append(ProofFact("Time on site", r.departure == nil ? "Not recorded" : duration(r.durationHours * 3600)))
        switch r.status {
        case .completed: facts.append(ProofFact("Status", "Done", tone: .good))
        case .skipped(let reason):
            if r.isCustomerDeclined {
                facts.append(ProofFact("Status", reason.isEmpty ? "Customer declined service" : "Customer declined service: \(reason)", tone: .warning))
            } else {
                facts.append(ProofFact("Status", reason.isEmpty ? "Skipped" : "Skipped: \(reason)", tone: .warning))
            }
        }
        facts.append(ProofFact("Crew", r.allCrewNames.joined(separator: ", ")))
        if r.status == .completed {
            if let services = r.servicesDone {
                facts.append(ProofFact("Services", services.isEmpty ? "None checked" : services.joined(separator: ", "),
                                       tone: services.isEmpty ? .warning : .normal))
            }
            facts.append(ProofFact("Snow depth", r.snowDepthInches > 0 ? "\(MaterialFormat.number(r.snowDepthInches)) in" : "Not entered"))
            facts.append(ProofFact("Material", r.materialSummary))
        }
        if !r.weatherNote.isEmpty { facts.append(ProofFact("Crew note (weather)", r.weatherNote)) }
        switch r.geofence {
        case .inside: facts.append(ProofFact("At the site", "Yes, phone was at the site", tone: .good))
        case .outside: facts.append(ProofFact("At the site", "No, phone was away from the site", tone: .bad))
        case .unknown: facts.append(ProofFact("At the site", "Not checked", tone: .warning))
        }
        if let point = r.gpsPoint { facts.append(ProofFact("GPS", point.text)) }
        facts.append(ProofFact("Photos", photoText(r.photos), tone: r.photos.isEmpty ? .warning : .normal))

        let intact = entry.hash == VisitLog.hash(r, previous: entry.previousHash) && weatherIntact
        let status = custody(entryIntact: intact, logVerified: logVerified, checks: r.photos.map(photoCheck))
        let storm = r.stormID.trimmingCharacters(in: .whitespacesAndNewlines)
        let heading = (storm.isEmpty ? "Visit" : "Storm \(storm)") + ", " + day.string(from: r.arrival)
        var proof = VisitProof(id: r.id, heading: heading, facts: facts, custody: status, fingerprint: entry.hash)
        if let weather {
            proof.weather = VerifiedWeatherText.facts(weather.weather, timeZone: timeZone)
            proof.weatherFingerprint = weather.hash
        }
        return proof
    }

    /// Worst problem wins: a changed record, then a broken log, then photo trouble.
    public static func custody(entryIntact: Bool, logVerified: Bool, checks: [PhotoCheck]) -> CustodyStatus {
        if !entryIntact { return .recordAltered }
        if !logVerified { return .logAltered }
        let missing = checks.filter { $0 == .missing }.count
        let changed = checks.filter { $0 == .changed }.count
        if missing + changed > 0 { return .photoProblem(missing: missing, changed: changed) }
        if checks.contains(.notChecked) { return .photosNotChecked }
        return .verified
    }

    /// "25 min", "1 hr", "2 hr 5 min".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(seconds, 0) / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) hr" : "\(h) hr \(m) min"
    }

    /// "None" or "3 (2 before, 1 after)".
    public static func photoText(_ photos: [PhotoRef]) -> String {
        guard !photos.isEmpty else { return "None" }
        let order: [PhotoKind] = [.before, .after, .damage, .gate, .other]
        let parts = order.compactMap { kind -> String? in
            let n = photos.filter { $0.kind == kind }.count
            return n > 0 ? "\(n) \(kind.rawValue)" : nil
        }
        return "\(photos.count) (\(parts.joined(separator: ", ")))"
    }

    /// Plain-text packet for sharing with an insurer or customer.
    public static func render(site: Site, log: VisitLog, timeZone: TimeZone = .current,
                              photoCheck: (PhotoRef) -> PhotoCheck = { _ in .notChecked }) -> String {
        let proofs = visits(site: site, log: log, timeZone: timeZone, photoCheck: photoCheck)
        var lines: [String] = []
        lines.append("PROOF PACKET: \(site.address)")
        lines.append("Log check: \(log.verify() ? "PASSED (no changes since recording)" : "FAILED (log was altered)")")
        lines.append("Visits: \(proofs.count)")
        for p in proofs {
            lines.append("")
            lines.append(p.heading)
            for fact in p.facts { lines.append("  \(fact.label): \(fact.value)") }
            if p.weather.isEmpty {
                lines.append("  Verified weather: not looked up yet")
            } else {
                lines.append("  Verified weather (set by the app, not editable):")
                for fact in p.weather { lines.append("    \(fact.label): \(fact.value)") }
            }
            lines.append("  Chain of custody: \(p.custody.text)")
            lines.append("  Record fingerprint: \(p.fingerprint)")
        }
        return lines.joined(separator: "\n")
    }

    private static func dateFormatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }
}
