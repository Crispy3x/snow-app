import Foundation

// Property details (Ridgeline Ops Pro, phase 1): tags, the ordered list of services done at a property, site notes
// (pile locations, drains, walkways) and stored documents. They live on `Site` (Models.swift).
//
// Pricing never reaches the crew: a service's price and contract documents are split out of the `site` sync row into
// the `sitePrivate` row (TeamSync.swift), which only people who see revenue or quotes can read.

/// One service done at a property, in the order the crew does it. The price is this property's own price; nil uses
/// the price list.
public struct PropertyServiceItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var price: Money?
    public var notes: String

    public init(id: UUID = UUID(), name: String, price: Money? = nil, notes: String = "") {
        self.id = id
        self.name = name
        self.price = price
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case id, name, price, notes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        price = try? c.decodeIfPresent(Money.self, forKey: .price)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(price, forKey: .price)
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
    }
}

/// What a pinned site note marks.
public enum PropertySiteNoteKind: String, Codable, CaseIterable, Sendable {
    case pileArea, drain, walkway, hydrant, hazard, other

    public var title: String {
        switch self {
        case .pileArea: return "Snow pile area"
        case .drain: return "Drain"
        case .walkway: return "Walkway"
        case .hydrant: return "Hydrant"
        case .hazard: return "Hazard"
        case .other: return "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .pileArea: return "mountain.2.fill"
        case .drain: return "drop.fill"
        case .walkway: return "figure.walk"
        case .hydrant: return "flame.fill"
        case .hazard: return "exclamationmark.triangle.fill"
        case .other: return "mappin"
        }
    }

    // A kind added by a newer version of the app reads as "other" instead of failing the whole site.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PropertySiteNoteKind(rawValue: raw) ?? .other
    }
}

/// One pinned site note: "Pile snow here", "Storm drain, keep clear". The position is optional.
public struct PropertySiteNoteItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var kind: PropertySiteNoteKind
    public var label: String
    public var latitude: Double?
    public var longitude: Double?

    public init(id: UUID = UUID(), kind: PropertySiteNoteKind, label: String, latitude: Double? = nil, longitude: Double? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.latitude = latitude
        self.longitude = longitude
    }

    /// "Drain: by the north entrance".
    public var text: String {
        let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return l.isEmpty ? kind.title : "\(kind.title): \(l)"
    }
}

/// The site map notes for a property: free text plus optional pinned items.
public struct PropertySiteNotes: Equatable, Codable, Sendable {
    public var text: String = ""
    public var items: [PropertySiteNoteItem] = []

    public init(text: String = "", items: [PropertySiteNoteItem] = []) {
        self.text = text
        self.items = items
    }

    public var isEmpty: Bool { text.isEmpty && items.isEmpty }

    private enum CodingKeys: String, CodingKey { case text, items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        items = (try? c.decodeIfPresent([PropertySiteNoteItem].self, forKey: .items)) ?? []
    }
}

/// The kind of a stored property document.
public enum PropertyDocumentKind: String, Codable, CaseIterable, Sendable {
    case contract, insuranceCertificate, preseasonPhoto, siteMap

    public var title: String {
        switch self {
        case .contract: return "Contract"
        case .insuranceCertificate: return "Insurance certificate"
        case .preseasonPhoto: return "Preseason photo"
        case .siteMap: return "Site map"
        }
    }

    public var symbol: String {
        switch self {
        case .contract: return "doc.text.fill"
        case .insuranceCertificate: return "checkmark.shield.fill"
        case .preseasonPhoto: return "camera.fill"
        case .siteMap: return "map.fill"
        }
    }

    /// Contracts carry prices, so they travel only in the owner/office row and never reach the crew.
    public var isPrivate: Bool { self == .contract }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PropertyDocumentKind(rawValue: raw) ?? .siteMap
    }
}

/// A file kept for a property. The bytes stay on the device (PropertyDocumentStorage) and, when team sync is set up,
/// are uploaded to the private documents bucket (MediaUploads.swift). The SHA-256 proves the file was not swapped.
public struct PropertyDocument: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var kind: PropertyDocumentKind
    /// The stored file's name on the device ("<uuid>.pdf").
    public var filename: String
    /// The name the file had when it was added ("Insurance 2026.pdf").
    public var title: String
    public var addedAt: Date
    public var sha256: String
    public var byteSize: Int

    public init(id: UUID = UUID(), kind: PropertyDocumentKind, filename: String, title: String, addedAt: Date, sha256: String, byteSize: Int) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.title = title
        self.addedAt = addedAt
        self.sha256 = sha256
        self.byteSize = byteSize
    }

    /// The file extension, lowercased ("pdf", "jpg"), or "bin".
    public var fileExtension: String {
        let ext = (filename as NSString).pathExtension.lowercased()
        return ext.isEmpty ? "bin" : ext
    }
}

/// A property's own price for one of its services, kept out of the crew-readable site row.
public struct PropertyServicePrice: Equatable, Codable, Sendable {
    public var serviceID: UUID
    public var price: Money
    public init(serviceID: UUID, price: Money) {
        self.serviceID = serviceID
        self.price = price
    }
}

/// What the `sitePrivate` sync row holds for one property: its service prices and its contract documents.
public struct SitePrivateDetails: Equatable, Codable, Sendable {
    public var siteID: UUID
    public var prices: [PropertyServicePrice]
    public var documents: [PropertyDocument]

    public init(siteID: UUID, prices: [PropertyServicePrice] = [], documents: [PropertyDocument] = []) {
        self.siteID = siteID
        self.prices = prices
        self.documents = documents
    }

    public var isEmpty: Bool { prices.isEmpty && documents.isEmpty }
}

extension Site {
    /// The site as every team member may see it: no service prices and no contract documents.
    public var publicCopy: Site {
        var copy = self
        for i in copy.services.indices { copy.services[i].price = nil }
        copy.documents.removeAll { $0.kind.isPrivate }
        return copy
    }

    /// The prices and private documents split out of the site.
    public var privateDetails: SitePrivateDetails {
        SitePrivateDetails(siteID: id,
                           prices: services.compactMap { s in s.price.map { PropertyServicePrice(serviceID: s.id, price: $0) } },
                           documents: documents.filter { $0.kind.isPrivate })
    }

    /// Puts the private part back: prices by service id (services not listed get no price) and the contract documents.
    public mutating func applyPrivate(_ details: SitePrivateDetails) {
        let prices = Dictionary(details.prices.map { ($0.serviceID, $0.price) }, uniquingKeysWith: { a, _ in a })
        for i in services.indices { services[i].price = prices[services[i].id].flatMap { $0.cents >= 0 ? $0 : nil } }
        // Oldest first, so a phone that put the two parts back together lists them in the same order as the phone that added them.
        documents = (documents.filter { !$0.kind.isPrivate } + details.documents.filter { $0.kind.isPrivate })
            .sorted { ($0.addedAt, $0.id.uuidString) < ($1.addedAt, $1.id.uuidString) }
    }

    /// Keeps this site's private part (prices, contract documents) on a public copy that came from team sync.
    public func mergingPrivate(into incoming: Site) -> Site {
        var merged = incoming
        merged.applyPrivate(privateDetails)
        return merged
    }
}

public enum PropertyTags {
    public static let maxTags = 12
    public static let maxLength = 24

    /// Trimmed, single spaces, at most 24 characters each, no repeats (ignoring case), at most 12.
    public static func normalize(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            let words = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let tag = String(words.prefix(maxLength))
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            out.append(tag)
            if out.count == maxTags { break }
        }
        return out
    }

    /// "Commercial, priority,  salt only" -> ["Commercial", "priority", "salt only"].
    public static func parse(_ text: String) -> [String] {
        normalize(text.split(separator: ",").map(String.init))
    }

    /// For a text field: "Commercial, Priority".
    public static func text(_ tags: [String]) -> String { tags.joined(separator: ", ") }
}

public enum PropertyDetailsLimits {
    public static let maxServices = 30
    public static let maxNoteItems = 40
    public static let maxNotesLength = 2000
    public static let maxDocuments = 50
    /// Largest document kept: 25 MB (the documents bucket allows the same).
    public static let maxDocumentBytes = 25 * 1024 * 1024
}

extension AppData {
    /// Every tag used on any property, sorted, for suggestions and filters.
    public var allSiteTags: [String] {
        var seen = Set<String>()
        return sites.flatMap(\.tags).filter { seen.insert($0.lowercased()).inserted }.sorted { $0.lowercased() < $1.lowercased() }
    }

    public mutating func setSiteTags(siteID: UUID, tags: [String]) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
        sites[i].tags = PropertyTags.normalize(tags)
    }

    /// Saves the property's services in this order. Empty names are dropped; negative prices are cleared.
    public mutating func setSiteServices(siteID: UUID, services: [PropertyServiceItem]) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
        var seen = Set<UUID>()
        sites[i].services = services.compactMap { s -> PropertyServiceItem? in
            let name = String(s.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !name.isEmpty, seen.insert(s.id).inserted else { return nil }
            var clean = s
            clean.name = name
            clean.notes = String(s.notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            if let p = s.price, p.cents < 0 { clean.price = nil }
            return clean
        }.prefix(PropertyDetailsLimits.maxServices).map { $0 }
    }

    /// Moves one service to another place in the property's order.
    public mutating func moveSiteService(siteID: UUID, serviceID: UUID, to index: Int) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }),
              let from = sites[i].services.firstIndex(where: { $0.id == serviceID }) else { throw OperationError.notFound }
        let item = sites[i].services.remove(at: from)
        sites[i].services.insert(item, at: min(max(index, 0), sites[i].services.count))
    }

    public mutating func setSiteNotes(siteID: UUID, notes: PropertySiteNotes) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
        var clean = notes
        clean.text = String(notes.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(PropertyDetailsLimits.maxNotesLength))
        clean.items = notes.items.map { item in
            var c = item
            c.label = String(item.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
            if let lat = c.latitude, let lon = c.longitude, (-90...90).contains(lat), (-180...180).contains(lon) {} else {
                c.latitude = nil
                c.longitude = nil
            }
            return c
        }.prefix(PropertyDetailsLimits.maxNoteItems).map { $0 }
        sites[i].siteNotes = clean
    }

    public mutating func addSiteDocument(siteID: UUID, document: PropertyDocument) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
        guard !sites[i].documents.contains(where: { $0.id == document.id }) else { return }
        guard sites[i].documents.count < PropertyDetailsLimits.maxDocuments else { throw PropertyDocumentError.tooMany(max: PropertyDetailsLimits.maxDocuments) }
        sites[i].documents.append(document)
    }

    public mutating func removeSiteDocument(siteID: UUID, documentID: UUID) throws {
        guard let i = sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
        sites[i].documents.removeAll { $0.id == documentID }
    }
}

public enum PropertyDocumentError: Error, Equatable {
    case empty
    case tooLarge(maxBytes: Int)
    case missing
    case hashMismatch
    case tooMany(max: Int)
}

/// Keeps property documents in a folder on the device, each under its own name, with its SHA-256 recorded.
public struct PropertyDocumentStorage: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func save(_ data: Data, title: String, kind: PropertyDocumentKind, addedAt: Date) throws -> PropertyDocument {
        guard !data.isEmpty else { throw PropertyDocumentError.empty }
        guard data.count <= PropertyDetailsLimits.maxDocumentBytes else { throw PropertyDocumentError.tooLarge(maxBytes: PropertyDetailsLimits.maxDocumentBytes) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let rawExt = (title as NSString).pathExtension.lowercased()
        let ext = rawExt.isEmpty || rawExt.count > 5 || !rawExt.allSatisfy({ $0.isLetter || $0.isNumber }) ? "bin" : rawExt
        let id = UUID()
        let filename = "\(id.uuidString).\(ext)"
        try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        return PropertyDocument(id: id, kind: kind, filename: filename, title: cleanTitle.isEmpty ? kind.title : cleanTitle,
                                addedAt: addedAt, sha256: TeamSync.hexDigest(data), byteSize: data.count)
    }

    public func url(for document: PropertyDocument) -> URL { directory.appendingPathComponent(document.filename) }

    /// The file's bytes, checked against the hash recorded when it was added.
    public func data(for document: PropertyDocument) throws -> Data {
        let url = url(for: document)
        guard FileManager.default.fileExists(atPath: url.path) else { throw PropertyDocumentError.missing }
        let data = try Data(contentsOf: url)
        guard TeamSync.hexDigest(data) == document.sha256 else { throw PropertyDocumentError.hashMismatch }
        return data
    }

    public func delete(_ document: PropertyDocument) {
        try? FileManager.default.removeItem(at: url(for: document))
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }
}
