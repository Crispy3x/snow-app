import Foundation

// One shared, append-only edit log for invoices, quotes, clients, properties and storms (Ridgeline Ops Pro, phase 1).
//
// - Every change saved on this device to one of those records adds entries: who, when (device time, and the server's
//   time once the entry has synced), which record and field, a short old -> new summary and an optional reason.
// - Entries are never edited or removed. A correction is a new entry that points at the one it corrects.
// - The app builds entries by comparing the records before and after each save (AppModel.save), so every edit path is
//   covered without each screen having to remember. Changes that arrive through team sync are not logged again here:
//   they come with the entries made on the phone where the change happened.
// - Property prices and contract documents are logged under `sitePrivate`, so the crew never reads a price in the log.

public enum AuditEntityKind: String, Codable, CaseIterable, Sendable {
    case invoice, quote, customer, site, sitePrivate, storm, other
    /// Phase 7: a week's timesheet submitted, approved, sent back or corrected after approval (TimesheetApproval.swift),
    /// and a payment to a subcontractor (SubPay.swift).
    case timesheet, subPayment

    public var title: String {
        switch self {
        case .invoice: return "Invoice"
        case .quote: return "Quote"
        case .customer: return "Client"
        case .site: return "Property"
        case .sitePrivate: return "Property pricing"
        case .storm: return "Storm"
        case .other: return "Record"
        case .timesheet: return "Timesheet"
        case .subPayment: return "Subcontractor payment"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AuditEntityKind(rawValue: raw) ?? .other
    }
}

public enum AuditAction: String, Codable, Sendable {
    case created, changed, deleted, correction

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AuditAction(rawValue: raw) ?? .changed
    }
}

/// One line of the edit log. Never changed after it is made (except `serverAt`, filled once when it syncs).
public struct AuditEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    /// When the change was saved, by this device's clock.
    public var at: Date
    /// When the server stored the entry (team sync), nil until then. Set by the server, never by a person.
    public var serverAt: Date?
    /// The team member who made the change; nil for the owner.
    public var actorMemberID: UUID?
    public var actorName: String
    public var entityKind: AuditEntityKind
    public var entityID: UUID
    /// "Invoice 1042", "Acme Plaza", "14 Elm Ave".
    public var entityLabel: String
    public var action: AuditAction
    /// The field that changed ("dueDate", "address"); "record" for a whole record made or deleted.
    public var field: String
    public var oldValue: String
    public var newValue: String
    public var reason: String
    /// For a correction: the entry it corrects.
    public var corrects: UUID?

    public init(id: UUID = UUID(), at: Date, serverAt: Date? = nil, actorMemberID: UUID? = nil, actorName: String,
                entityKind: AuditEntityKind, entityID: UUID, entityLabel: String, action: AuditAction, field: String,
                oldValue: String = "", newValue: String = "", reason: String = "", corrects: UUID? = nil) {
        self.id = id
        self.at = at
        self.serverAt = serverAt
        self.actorMemberID = actorMemberID
        self.actorName = actorName
        self.entityKind = entityKind
        self.entityID = entityID
        self.entityLabel = entityLabel
        self.action = action
        self.field = field
        self.oldValue = oldValue
        self.newValue = newValue
        self.reason = reason
        self.corrects = corrects
    }

    /// "Due date: Jan 5 -> Jan 20" style line for a history list.
    public var summary: String {
        switch action {
        case .created: return "Added \(entityKind.title.lowercased())" + (newValue.isEmpty ? "" : ": \(newValue)")
        case .deleted: return "Deleted \(entityKind.title.lowercased())" + (oldValue.isEmpty ? "" : ": \(oldValue)")
        case .changed, .correction:
            let prefix = action == .correction ? "Correction, " : ""
            return "\(prefix)\(AuditTrail.fieldTitle(field)): \(oldValue.isEmpty ? "(empty)" : oldValue) -> \(newValue.isEmpty ? "(empty)" : newValue)"
        }
    }
}

/// Who is making changes on this device.
public struct AuditActor: Equatable, Sendable {
    public var memberID: UUID?
    public var name: String

    public init(memberID: UUID?, name: String) {
        self.memberID = memberID
        self.name = name
    }

    /// The signed-in person: an employee by their team name, otherwise the owner.
    public static func current(_ data: AppData) -> AuditActor {
        if let s = data.session, s.role == .employee, let id = s.memberID {
            return AuditActor(memberID: id, name: data.team.first { $0.id == id }?.name ?? "Team member")
        }
        let login = data.teamSync?.isOwner == true ? data.teamSync?.login ?? "" : ""
        return AuditActor(memberID: nil, name: login.isEmpty ? "Owner" : "Owner (\(login))")
    }
}

/// The audited records at one moment, to compare before and after a save.
public struct AuditSnapshot: Equatable, Sendable {
    public var invoices: [Invoice]
    public var quotes: [Quote]
    public var customers: [Customer]
    public var sites: [Site]
    public var storms: [StormEvent]

    public init(_ data: AppData) {
        invoices = data.invoices
        quotes = data.quotes
        customers = data.customers
        sites = data.sites
        storms = data.storms
    }
}

public enum AuditTrail {
    /// Longest old/new summary kept.
    public static let maxValueLength = 200
    /// More records than this made in one save (an import) are logged as one summary line per kind.
    public static let bulkCreateThreshold = 25

    /// The entries for everything that changed between two snapshots, in a stable order.
    public static func changes(from old: AuditSnapshot, to new: AuditSnapshot, actor: AuditActor, at now: Date,
                               reason: String = "") -> [AuditEntry] {
        guard old != new else { return [] }
        var out: [AuditEntry] = []
        let why = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        func make(_ kind: AuditEntityKind, _ id: UUID, _ label: String, _ action: AuditAction, _ field: String,
                  _ old: String = "", _ new: String = "") -> AuditEntry {
            AuditEntry(at: now, actorMemberID: actor.memberID, actorName: actor.name, entityKind: kind, entityID: id,
                       entityLabel: clip(label), action: action, field: field, oldValue: clip(old), newValue: clip(new), reason: why)
        }
        func compare<T: Identifiable & Equatable & Encodable>(_ kind: AuditEntityKind, _ before: [T], _ after: [T],
                                                               label: (T) -> String, extra: (T, T) -> [(String, String, String)] = { _, _ in [] },
                                                               fields: (T, T) -> [(String, String, String)] = { a, b in fieldChanges(a, b) })
            where T.ID == UUID {
            guard before != after else { return }
            let was = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let now = Set(after.map(\.id))
            var created: [T] = []
            for item in after {
                guard let prior = was[item.id] else { created.append(item); continue }
                guard prior != item else { continue }
                for (field, o, n) in fields(prior, item) + extra(prior, item) {
                    out.append(make(kind, item.id, label(item), .changed, field, o, n))
                }
            }
            if created.count > bulkCreateThreshold {
                out.append(make(kind, UUID(), "\(created.count) records", .created, "bulk", "", "\(created.count) \(kind.title.lowercased()) records added at once"))
            } else {
                for item in created { out.append(make(kind, item.id, label(item), .created, "record", "", label(item))) }
            }
            for item in before where !now.contains(item.id) {
                out.append(make(kind, item.id, label(item), .deleted, "record", label(item), ""))
            }
        }
        compare(.invoice, old.invoices, new.invoices, label: { "Invoice \($0.number)" }, extra: { a, b in
            a.total != b.total ? [("total", a.total.formatted, b.total.formatted)] : []
        })
        compare(.quote, old.quotes, new.quotes, label: { "Quote \($0.number)" }, extra: { a, b in
            var more: [(String, String, String)] = []
            if a.sentAt != b.sentAt { more.append(("sentAt", stamp(a.sentAt), stamp(b.sentAt))) }
            if a.acceptedAt != b.acceptedAt { more.append(("acceptedAt", stamp(a.acceptedAt), stamp(b.acceptedAt))) }
            if a.declinedAt != b.declinedAt { more.append(("declinedAt", stamp(a.declinedAt), stamp(b.declinedAt))) }
            return more
        })
        compare(.customer, old.customers, new.customers, label: { $0.name })
        compare(.site, old.sites.map(\.publicCopy), new.sites.map(\.publicCopy), label: { $0.address }, fields: siteFieldChanges)
        // Prices and contract documents: logged apart, so the crew-readable log never shows them.
        let oldSites = Dictionary(old.sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for site in new.sites {
            let before = oldSites[site.id]
            let was = before?.privateDetails ?? SitePrivateDetails(siteID: site.id)
            let now = site.privateDetails
            guard was != now, before != nil || !now.isEmpty else { continue }
            let oldPrices = before.map(priceText) ?? "", newPrices = priceText(site)
            if oldPrices != newPrices { out.append(make(.sitePrivate, site.id, site.address, .changed, "prices", oldPrices, newPrices)) }
            let oldDocs = was.documents.map(\.title).joined(separator: ", "), newDocs = now.documents.map(\.title).joined(separator: ", ")
            if oldDocs != newDocs || was.documents != now.documents {
                out.append(make(.sitePrivate, site.id, site.address, .changed, "documents", oldDocs, newDocs))
            }
        }
        compare(.storm, old.storms, new.storms, label: { $0.name })
        return out
    }

    /// Site fields, with services, tags and documents named instead of counted.
    static func siteFieldChanges(_ a: Site, _ b: Site) -> [(String, String, String)] {
        fieldChanges(a, b).map { change in
            switch change.0 {
            case "services": return ("services", a.services.map(\.name).joined(separator: ", "), b.services.map(\.name).joined(separator: ", "))
            case "tags": return ("tags", a.tags.joined(separator: ", "), b.tags.joined(separator: ", "))
            case "documents": return ("documents", a.documents.map(\.title).joined(separator: ", "), b.documents.map(\.title).joined(separator: ", "))
            case "siteNotes": return ("siteNotes", notesText(a.siteNotes), notesText(b.siteNotes))
            default: return change
            }
        }
    }

    static func notesText(_ n: PropertySiteNotes) -> String {
        ([n.text] + n.items.map(\.text)).filter { !$0.isEmpty }.joined(separator: "; ")
    }

    /// "Plowing: $50.00; Salt: $30.00" for the services that have a property price.
    static func priceText(_ site: Site) -> String {
        site.services.compactMap { s in s.price.map { "\(s.name): \($0.formatted)" } }.joined(separator: "; ")
    }

    /// Fields whose JSON differs between two versions of a record: (field, old, new), sorted by field name.
    public static func fieldChanges<T: Encodable>(_ old: T, _ new: T) -> [(String, String, String)] {
        let a = jsonObject(old), b = jsonObject(new)
        var out: [(String, String, String)] = []
        for key in Set(a.keys).union(b.keys).sorted() {
            let o = a[key].map(render) ?? "", n = b[key].map(render) ?? ""
            let oRaw = a[key].map(canonical) ?? "", nRaw = b[key].map(canonical) ?? ""
            guard oRaw != nRaw else { continue }
            // Two different lists with the same count would read "3 items -> 3 items": say what changed instead.
            if o == n { out.append((key, o, "\(n) (changed)")) } else { out.append((key, o, n)) }
        }
        return out
    }

    /// A correction of an earlier entry: a new entry pointing at it. The earlier entry stays as it was.
    public static func correction(of entry: AuditEntry, newValue: String, reason: String, actor: AuditActor, at now: Date) -> AuditEntry {
        AuditEntry(at: now, actorMemberID: actor.memberID, actorName: actor.name, entityKind: entry.entityKind, entityID: entry.entityID,
                   entityLabel: entry.entityLabel, action: .correction, field: entry.field, oldValue: entry.newValue,
                   newValue: clip(newValue), reason: String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)), corrects: entry.id)
    }

    /// Plain words for the field names a history list shows.
    public static func fieldTitle(_ field: String) -> String {
        let known: [String: String] = [
            "record": "Record", "bulk": "Import", "dueDate": "Due date", "issueDate": "Issue date", "lines": "Lines",
            "payments": "Payments", "isVoid": "Void", "sentAt": "Sent", "acceptedAt": "Accepted", "declinedAt": "Declined",
            "notes": "Notes", "tax": "Tax", "discount": "Discount", "total": "Total", "number": "Number", "terms": "Pricing",
            "validUntil": "Valid until", "address": "Address", "instructions": "Gate code and instructions", "tags": "Tags",
            "services": "Services", "siteNotes": "Site notes", "documents": "Documents", "prices": "Service prices",
            "triggerInches": "Trigger depth", "priority": "Priority", "name": "Name", "phone": "Phone", "email": "Email",
            "forecastInches": "Forecast", "actualInches": "Actual snowfall", "start": "Start", "lateFeeApplied": "Late fee",
            "emailConsent": "Email consent", "smsConsent": "Text consent", "optedOutAt": "Opted out", "emailsStoppedAt": "Unsubscribed from emails", "isLead": "Lead",
            "taxExempt": "Tax exempt", "latitude": "Latitude", "longitude": "Longitude", "lawnAreaSqFt": "Measured area"
        ]
        if let k = known[field] { return k }
        // camelCase -> "Camel case"
        var words = ""
        for ch in field {
            if ch.isUppercase, !words.isEmpty { words += " " + ch.lowercased() } else { words.append(ch) }
        }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    // MARK: helpers

    static func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > maxValueLength ? String(flat.prefix(maxValueLength - 1)) + "…" : flat
    }

    static func stamp(_ date: Date?) -> String {
        guard let date else { return "" }
        let f = ISO8601DateFormatter()
        return f.string(from: date)
    }

    private static func jsonObject<T: Encodable>(_ value: T) -> [String: Any] {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        guard let data = try? e.encode(value), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private static func canonical(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// A short, readable form: text as is, numbers and true/false, money as money, lists as "N items".
    private static func render(_ value: Any) -> String {
        if let s = value as? String { return s }
        if value is NSNull { return "" }
        if let list = value as? [Any] { return list.count == 1 ? "1 item" : "\(list.count) items" }
        if let dict = value as? [String: Any] {
            if dict.count == 1, let cents = dict["cents"] as? NSNumber { return Money(cents: cents.intValue).formatted }
            return clip(String(canonical(dict).dropFirst().dropLast()))
        }
        return String(canonical(value).dropFirst().dropLast())
    }
}

extension AppData {
    /// Adds entries to the edit log. Entries already in the log (same id) are never replaced.
    public mutating func appendAudit(_ entries: [AuditEntry]) {
        guard !entries.isEmpty else { return }
        let have = Set(auditLog.map(\.id))
        auditLog += entries.filter { !have.contains($0.id) }
    }

    /// The history of one record, oldest first.
    public func auditHistory(_ kind: AuditEntityKind, id: UUID) -> [AuditEntry] {
        let kinds: Set<AuditEntityKind> = kind == .site ? [.site, .sitePrivate] : [kind]
        return auditLog.filter { kinds.contains($0.entityKind) && $0.entityID == id }.sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }
    }

    /// Records a correction of an earlier entry. The earlier entry is left exactly as it was.
    @discardableResult
    public mutating func correctAuditEntry(_ entryID: UUID, newValue: String, reason: String, actor: AuditActor, at now: Date) throws -> AuditEntry {
        guard let original = auditLog.first(where: { $0.id == entryID }) else { throw OperationError.notFound }
        let fix = AuditTrail.correction(of: original, newValue: newValue, reason: reason, actor: actor, at: now)
        auditLog.append(fix)
        return fix
    }
}
