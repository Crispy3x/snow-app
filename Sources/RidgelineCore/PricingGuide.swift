import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Pricing guide: market price ranges for snow and landscaping work in the US, short lessons on how to price, and the
// math for the "Price a job" calculator. The numbers ship with the app (PricingGuideData.swift) and the server can hand
// out a newer copy (GET /v1/pricing-guide, server/pricing-guide.json); a copy is only used when it is valid and newer.
// Every price is a market range (low, typical, high) with its sources, never a promise of what a client will pay.

/// Which part of the guide an item is in.
public enum PGSection: String, Codable, CaseIterable, Sendable {
    case snow, landscaping

    public var title: String {
        switch self {
        case .snow: return "Snow and ice"
        case .landscaping: return "Lawn and landscaping"
        }
    }
}

/// How a price is charged.
public enum PGUnit: String, Codable, CaseIterable, Sendable {
    case push, inch, season, visit, hour, application, ton, cubicYard, gallon, linearFoot, shrub, manHour

    /// "per push", "per cubic yard".
    public var title: String {
        switch self {
        case .push: return "per push"
        case .inch: return "per inch"
        case .season: return "per season"
        case .visit: return "per visit"
        case .hour: return "per hour"
        case .application: return "per application"
        case .ton: return "per ton"
        case .cubicYard: return "per cubic yard"
        case .gallon: return "per gallon"
        case .linearFoot: return "per linear foot"
        case .shrub: return "per shrub"
        case .manHour: return "per person-hour"
        }
    }

    /// The closest way the app's price list charges (PriceList.swift), used when a guide price fills a service.
    public var priceUnit: PriceUnit {
        switch self {
        case .season: return .season
        case .hour, .manHour: return .hour
        case .push, .visit, .application: return .visit
        case .inch, .ton, .cubicYard, .gallon, .linearFoot, .shrub: return .job
        }
    }

    /// Minutes a typical job of this unit takes, as the calculator's starting guess. Per-hour prices start at 60.
    public var defaultMinutes: Double {
        switch self {
        case .hour, .manHour: return 60
        case .season: return 30
        default: return 30
        }
    }
}

/// How well the numbers are backed.
public enum PGConfidence: String, Codable, CaseIterable, Sendable {
    /// Two or more credible sources agree.
    case sourced
    /// Sources disagree; the range spans them.
    case mixed
    /// One source, vendor content or our own arithmetic.
    case estimate

    public var title: String {
        switch self {
        case .sourced: return "Well sourced"
        case .mixed: return "Sources differ"
        case .estimate: return "Estimate"
        }
    }
}

/// Low, typical and high market prices, in cents.
public struct PGRange: Codable, Equatable, Sendable {
    public var low: Int
    public var typical: Int
    public var high: Int

    public init(low: Int, typical: Int, high: Int) {
        self.low = low
        self.typical = typical
        self.high = high
    }

    /// Whole dollars, for writing the data by hand.
    public static func dollars(_ low: Double, _ typical: Double, _ high: Double) -> PGRange {
        PGRange(low: Int((low * 100).rounded()), typical: Int((typical * 100).rounded()), high: Int((high * 100).rounded()))
    }

    /// Low at or under typical at or under high, nothing negative.
    public var isValid: Bool { low >= 0 && low <= typical && typical <= high && high > 0 }

    /// Every price times the regional multiplier, rounded to an amount a person would quote.
    public func scaled(by multiplier: Double) -> PGRange {
        func s(_ c: Int) -> Int { PGRound.friendly(Int((Double(c) * multiplier).rounded())) }
        return PGRange(low: s(low), typical: s(typical), high: s(high))
    }

    public var lowMoney: Money { Money(cents: low) }
    public var typicalMoney: Money { Money(cents: typical) }
    public var highMoney: Money { Money(cents: high) }

    /// Where a price sits against this range.
    public func verdict(for price: Int) -> PGVerdict {
        if price < low { return .belowMarket }
        if price > high { return .aboveMarket }
        return .withinMarket
    }
}

/// Where the typical price's label goes under a range bar: centred under its dot, but kept clear of the low and high
/// labels at the ends. All values are points along the bar's width.
public enum PGRangeLabelPlacement {
    /// The leading edge of the typical label. `center` is the dot's position, `lowEnd` where the low label ends and
    /// `highStart` where the high label starts; `gap` is the room kept on each side. When there is not room for the label
    /// between the two, it sits in the middle of what room there is.
    public static func typicalLeading(center: Double, width: Double, lowEnd: Double, highStart: Double, gap: Double) -> Double {
        let minX = lowEnd + gap
        let maxX = highStart - gap - width
        guard minX <= maxX else { return (lowEnd + highStart - width) / 2 }
        return Swift.min(Swift.max(center - width / 2, minX), maxX)
    }
}

public enum PGVerdict: String, Equatable, Sendable {
    case belowMarket, withinMarket, aboveMarket

    public var title: String {
        switch self {
        case .belowMarket: return "Below the market range"
        case .withinMarket: return "Inside the market range"
        case .aboveMarket: return "Above the market range"
        }
    }

    /// One plain sentence on what it means.
    public var advice: String {
        switch self {
        case .belowMarket:
            return "Your costs are low or your margin is thin. If your price is under what others charge, you may be leaving money on the table."
        case .withinMarket:
            return "Your price covers your costs and margin and is in line with what others in your area charge."
        case .aboveMarket:
            return "Your costs need a price above most of the market. Look for time or cost to cut, or sell what makes you worth more."
        }
    }
}

/// Rounds money the way people quote it.
public enum PGRound {
    /// $100 and up to the nearest $5, $10 and up to the nearest $1, under $10 to the nearest 25 cents.
    public static func friendly(_ cents: Int) -> Int {
        guard cents > 0 else { return 0 }
        let step: Int
        if cents >= 10_000 { step = 500 } else if cents >= 1_000 { step = 100 } else { step = 25 }
        return Int((Double(cents) / Double(step)).rounded()) * step
    }
}

/// Where a number came from.
public struct PGSource: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// Publisher and page, in our words: "SIMA 2025 snow economics survey".
    public var name: String
    public var url: String
    /// The page's own date as shown on it ("Updated Oct 2026"), or empty when it shows none.
    public var published: String
    /// When we read it, "2026-12-08".
    public var accessed: String

    public init(id: String, name: String, url: String, published: String, accessed: String) {
        self.id = id
        self.name = name
        self.url = url
        self.published = published
        self.accessed = accessed
    }
}

/// One price in the guide, for example "Driveway, 2 cars, per push: $50 / $75 / $125".
public struct PGItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var section: PGSection
    /// The heading it sits under: "Driveways", "Commercial lots", "Mowing".
    public var group: String
    public var name: String
    public var unit: PGUnit
    public var range: PGRange
    public var confidence: PGConfidence
    public var sourceIDs: [String]
    /// A short note in our words: what is included, where sources disagree.
    public var note: String
    /// Extra words for search and for matching a service name ("plow", "driveway").
    public var keywords: [String]

    public init(id: String, section: PGSection, group: String, name: String, unit: PGUnit, range: PGRange,
                confidence: PGConfidence, sourceIDs: [String], note: String = "", keywords: [String] = []) {
        self.id = id
        self.section = section
        self.group = group
        self.name = name
        self.unit = unit
        self.range = range
        self.confidence = confidence
        self.sourceIDs = sourceIDs
        self.note = note
        self.keywords = keywords
    }
}

/// How much snow a state usually gets, for seasonal contracts.
public enum PGSnowTier: String, Codable, CaseIterable, Sendable {
    case none, light, moderate, heavy

    public var title: String {
        switch self {
        case .none: return "Little or no snow"
        case .light: return "Light snow"
        case .moderate: return "Moderate snow"
        case .heavy: return "Heavy snow"
        }
    }

    /// Plowable events (about 2 in. or more) a season, as a starting guess. An estimate: replace it with 10 to 15 years
    /// of your own local history.
    public var defaultEvents: Int {
        switch self {
        case .none: return 0
        case .light: return 3
        case .moderate: return 8
        case .heavy: return 14
        }
    }
}

/// A broad part of the country, for labels.
public enum PGArea: String, Codable, CaseIterable, Sendable {
    case northeast, midwest, south, mountainWest, pacific

    public var title: String {
        switch self {
        case .northeast: return "Northeast"
        case .midwest: return "Midwest"
        case .south: return "South"
        case .mountainWest: return "Mountain West"
        case .pacific: return "Pacific"
        }
    }
}

/// One US state (or DC) with its cost-of-living index and snowfall tier.
public struct PGRegion: Codable, Equatable, Identifiable, Sendable {
    /// Two-letter code, "MN".
    public var code: String
    public var name: String
    public var area: PGArea
    /// BEA Regional Price Parity, all items (US = 100).
    public var rpp: Double
    public var snow: PGSnowTier

    public var id: String { code }

    public init(code: String, name: String, area: PGArea, rpp: Double, snow: PGSnowTier) {
        self.code = code
        self.name = name
        self.area = area
        self.rpp = rpp
        self.snow = snow
    }

    /// Prices here compared with the US average: RPP / 100, kept between 0.85 and 1.15 so one index never swings a
    /// labor price too far.
    public var multiplier: Double { PGRegional.multiplier(rpp: rpp) }
}

/// A short lesson in "How to price".
public struct PGLesson: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// One line under the title in the list.
    public var summary: String
    /// Paragraphs in order. A paragraph that starts with "- " is shown as a bullet.
    public var paragraphs: [String]
    public var sourceIDs: [String]

    public init(id: String, title: String, summary: String, paragraphs: [String], sourceIDs: [String]) {
        self.id = id
        self.title = title
        self.summary = summary
        self.paragraphs = paragraphs
        self.sourceIDs = sourceIDs
    }
}

/// The whole guide: one versioned file.
public struct PricingGuide: Codable, Equatable, Sendable {
    /// The file layout. A copy with a newer layout than this app understands is ignored.
    public static let supportedSchema = 1

    public var schema: Int
    /// Goes up by one every time the numbers or the words change.
    public var version: Int
    /// "2026-12": shown as "Last reviewed December 2026".
    public var lastReviewed: String
    public var disclaimer: String
    /// How the regional adjustment works, in plain words.
    public var regionNote: String
    public var sources: [PGSource]
    public var items: [PGItem]
    public var regions: [PGRegion]
    public var lessons: [PGLesson]

    public init(schema: Int, version: Int, lastReviewed: String, disclaimer: String, regionNote: String,
                sources: [PGSource], items: [PGItem], regions: [PGRegion], lessons: [PGLesson]) {
        self.schema = schema
        self.version = version
        self.lastReviewed = lastReviewed
        self.disclaimer = disclaimer
        self.regionNote = regionNote
        self.sources = sources
        self.items = items
        self.regions = regions
        self.lessons = lessons
    }

    // MARK: lookups

    public func source(_ id: String) -> PGSource? { sources.first { $0.id == id } }
    public func sources(for ids: [String]) -> [PGSource] { ids.compactMap(source) }
    public func item(_ id: String) -> PGItem? { items.first { $0.id == id } }
    public func lesson(_ id: String) -> PGLesson? { lessons.first { $0.id == id } }

    /// A state by two-letter code or full name ("MN", "us-mn", "Minnesota"). Nil for anything else.
    public func region(_ codeOrName: String?) -> PGRegion? {
        guard var t = codeOrName?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !t.isEmpty else { return nil }
        if t.hasPrefix("US-") { t = String(t.dropFirst(3)) }
        return regions.first { $0.code == t } ?? regions.first { $0.name.uppercased() == t }
    }

    /// Items of a section grouped under their headings, in the order the data lists them.
    public func groups(in section: PGSection) -> [(group: String, items: [PGItem])] {
        var out: [(group: String, items: [PGItem])] = []
        for item in items where item.section == section {
            if let i = out.firstIndex(where: { $0.group == item.group }) { out[i].items.append(item) } else { out.append((item.group, [item])) }
        }
        return out
    }

    /// Items whose name, heading, unit or keywords hold every word of the search. Empty search: every item.
    public func search(_ text: String, section: PGSection? = nil) -> [PGItem] {
        let words = PGMatch.words(text)
        return items.filter { item in
            if let section, item.section != section { return false }
            guard !words.isEmpty else { return true }
            let hay = PGMatch.haystack(item)
            return words.allSatisfy { w in hay.contains { $0.hasPrefix(w) } }
        }
    }

    /// The guide item that best matches a service name the owner typed ("Driveway push", "Lawn mow"), or nil when no
    /// word matches at all. Used to open the guide on the right price from a service or a property.
    public func bestMatch(forService name: String) -> PGItem? {
        let words = PGMatch.words(name)
        guard !words.isEmpty else { return nil }
        var best: (item: PGItem, score: Int)?
        for item in items {
            let hay = PGMatch.haystack(item)
            let score = words.reduce(0) { n, w in n + (hay.contains { $0.hasPrefix(w) || w.hasPrefix($0) && $0.count >= 4 } ? 1 : 0) }
            if score > 0, score > (best?.score ?? 0) { best = (item, score) }
        }
        return best?.item
    }

    /// "December 2026" from "2026-12"; the raw text when it is not in that form.
    public var lastReviewedText: String { PGDates.monthYear(lastReviewed) }

    // MARK: checks

    /// Problems that make a copy unsafe to show: empty lists, broken ranges, unknown source ids, a region index out of
    /// any believable range. An empty list means the copy is fine.
    public func problems() -> [String] {
        var out: [String] = []
        if schema < 1 { out.append("schema") }
        if items.isEmpty { out.append("no items") }
        if regions.isEmpty { out.append("no regions") }
        if lessons.isEmpty { out.append("no lessons") }
        if disclaimer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append("no disclaimer") }
        let sourceIDs = Set(sources.map(\.id))
        var seen = Set<String>()
        for item in items {
            if !seen.insert(item.id).inserted { out.append("duplicate item \(item.id)") }
            if !item.range.isValid { out.append("range \(item.id)") }
            if item.range.high > 10_000_000 { out.append("too high \(item.id)") }
            if item.sourceIDs.isEmpty { out.append("no source \(item.id)") }
            for s in item.sourceIDs where !sourceIDs.contains(s) { out.append("unknown source \(s) on \(item.id)") }
        }
        for lesson in lessons {
            if lesson.paragraphs.isEmpty { out.append("empty lesson \(lesson.id)") }
            for s in lesson.sourceIDs where !sourceIDs.contains(s) { out.append("unknown source \(s) on \(lesson.id)") }
        }
        for r in regions where !(50...200).contains(r.rpp) || r.code.count != 2 { out.append("region \(r.code)") }
        return out
    }
}

/// Word matching for search and service names.
enum PGMatch {
    static func words(_ text: String) -> [String] {
        text.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
    }

    static func haystack(_ item: PGItem) -> [String] {
        words([item.name, item.group, item.unit.title, item.section.title].joined(separator: " ") + " " + item.keywords.joined(separator: " "))
    }

    static let stopWords: Set<String> = ["per", "and", "the", "or", "of", "to", "up", "for", "with", "in", "on", "a"]
}

enum PGDates {
    static let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    static func monthYear(_ text: String) -> String {
        let parts = text.split(separator: "-")
        guard parts.count >= 2, let y = Int(parts[0]), let m = Int(parts[1]), (1...12).contains(m) else { return text }
        return "\(months[m - 1]) \(y)"
    }
}

// MARK: - Regional adjustment

public enum PGRegional {
    /// The lowest and highest multiplier a state can get.
    public static let floor = 0.85
    public static let ceiling = 1.15

    /// RPP / 100, kept inside floor...ceiling. A missing or nonsense index gives 1 (the US average).
    public static func multiplier(rpp: Double) -> Double {
        guard rpp.isFinite, rpp > 0 else { return 1 }
        return min(max(rpp / 100, floor), ceiling)
    }

    /// The market range for an item where the business is. No region: the national range unchanged.
    public static func range(_ item: PGItem, region: PGRegion?) -> PGRange {
        guard let region else { return item.range }
        return item.range.scaled(by: region.multiplier)
    }

    /// "+8% vs US average", "-12% vs US average", "Same as the US average".
    public static func label(_ multiplier: Double) -> String {
        let pct = Int(((multiplier - 1) * 100).rounded())
        if pct == 0 { return "Same as the US average" }
        return "\(pct > 0 ? "+" : "")\(pct)% vs US average"
    }
}

// MARK: - Price a job

/// What one job (or one unit of the item: a push, a visit, an hour) costs you.
public struct PGJobCost: Equatable, Sendable {
    /// Minutes on site and driving there, for the whole crew together.
    public var minutes: Double
    /// What an hour of your crew costs you, wages plus taxes and insurance on them.
    public var laborPerHour: Money
    /// Truck, plow, mower and fuel, per hour of the job.
    public var equipmentPerHour: Money
    /// Salt, mulch, seed, fertilizer and dump fees for the job.
    public var materials: Money
    /// Insurance, office, phone and the yard, as a percent added to the direct cost.
    public var overheadPercent: Double

    public init(minutes: Double, laborPerHour: Money, equipmentPerHour: Money, materials: Money = .zero, overheadPercent: Double = 15) {
        self.minutes = minutes
        self.laborPerHour = laborPerHour
        self.equipmentPerHour = equipmentPerHour
        self.materials = materials
        self.overheadPercent = overheadPercent
    }

    /// Labor, equipment and materials, in cents.
    public var directCents: Int {
        let hours = max(minutes, 0) / 60
        let hourly = Double(max(laborPerHour.cents, 0) + max(equipmentPerHour.cents, 0))
        return Int((hours * hourly).rounded()) + max(materials.cents, 0)
    }

    /// Direct cost with overhead added, in cents.
    public var totalCents: Int {
        let pct = min(max(overheadPercent, 0), 100)
        return Int((Double(directCents) * (1 + pct / 100)).rounded())
    }
}

public struct PGQuote: Equatable, Sendable {
    /// What the job costs you, overhead included.
    public let cost: Money
    /// The price that leaves your target margin, rounded the way people quote.
    public let suggested: Money
    /// The profit at the suggested price.
    public let profit: Money
    /// The market range where you work.
    public let market: PGRange
    public let verdict: PGVerdict
}

public enum PGCalculator {
    /// Highest margin the calculator allows: past this the price explodes.
    public static let maxMargin = 80.0

    /// The price that leaves `marginPercent` of the price as profit: cost / (1 - margin). Margin, not markup: a 25%
    /// margin on a $60 cost is $80, not $75.
    public static func price(costCents: Int, marginPercent: Double) -> Int {
        let m = min(max(marginPercent, 0), maxMargin) / 100
        guard costCents > 0 else { return 0 }
        return Int((Double(costCents) / (1 - m)).rounded())
    }

    /// The margin a price leaves over a cost, in percent of the price. Nil for a zero price.
    public static func margin(priceCents: Int, costCents: Int) -> Double? {
        guard priceCents > 0 else { return nil }
        return Double(priceCents - costCents) / Double(priceCents) * 100
    }

    /// The suggested price for a job and how it compares with the market where you work.
    public static func quote(item: PGItem, region: PGRegion?, cost: PGJobCost, marginPercent: Double) -> PGQuote {
        let total = cost.totalCents
        let suggested = PGRound.friendly(price(costCents: total, marginPercent: marginPercent))
        let market = PGRegional.range(item, region: region)
        return PGQuote(cost: Money(cents: total), suggested: Money(cents: suggested), profit: Money(cents: suggested - total),
                       market: market, verdict: market.verdict(for: suggested))
    }
}

// MARK: - Seasonal contracts

public enum PGSeasonal {
    /// A season price from a per-push price: expected pushes times the price, less a discount for the commitment.
    /// Example: $55 a push, 10 pushes, 10% off = $495.
    public static func contractPrice(perPush: Money, events: Int, discountPercent: Double = 10) -> Money {
        let gross = Double(max(perPush.cents, 0) * max(events, 0))
        let d = min(max(discountPercent, 0), 50) / 100
        return Money(cents: PGRound.friendly(Int((gross * (1 - d)).rounded())))
    }
}

// MARK: - A copy from the server

public enum PGRemote {
    /// Where the app asks for a newer copy. No key is needed: the guide is public.
    public static func request(baseURL: URL) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent("v1/pricing-guide"))
        r.httpMethod = "GET"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.timeoutInterval = 15
        return r
    }

    /// Ask at most once a day.
    public static let refreshInterval: TimeInterval = 86_400

    public static func isDue(lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        return now.timeIntervalSince(lastChecked) >= refreshInterval || now < lastChecked
    }

    /// The copy to show: `candidate` when it decodes, is a layout this app reads, passes every check and is newer
    /// than `current`; otherwise `current`.
    public static func pick(current: PricingGuide, candidate data: Data?) -> PricingGuide {
        guard let data, data.count <= 2_000_000,
              let guide = try? JSONDecoder().decode(PricingGuide.self, from: data),
              guide.schema <= PricingGuide.supportedSchema,
              guide.version > current.version,
              guide.problems().isEmpty else { return current }
        return guide
    }
}
