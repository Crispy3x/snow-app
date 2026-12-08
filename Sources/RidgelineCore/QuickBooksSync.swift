import Foundation

// QuickBooks Online sync (Ridgeline Ops Pro, phase 8). The server talks to QuickBooks (server/qbo.mjs); it is off until
// the Intuit app keys are set there. The app sends what changed: clients that have invoices, invoices that were sent or
// paid, and their payments. Drafts never go to QuickBooks.
//
// Idempotent twice over: the app remembers the fingerprint QuickBooks accepted for each record and sends a record again
// only when it changed; the server keeps the QuickBooks id and fingerprint of every record it created, so a record sent
// twice is never created twice (and creates carry a request id QuickBooks dedupes on).
//
// Conflicts: when a record was changed inside QuickBooks since the last sync, the server does not overwrite it and
// answers "conflict". The owner picks "Use Ridgeline's version" (sent again with force) or "Keep QuickBooks' version"
// (not sent again until it changes in the app).

/// What the server says about QuickBooks for this business.
public struct QBOStatus: Equatable, Codable, Sendable {
    /// The server has the Intuit keys.
    public var configured: Bool
    public var connected: Bool
    public var companyName: String?
    public var realmId: String?
    /// "sandbox" or "production".
    public var environment: String?
    public var connectedAt: String?

    public init(configured: Bool, connected: Bool, companyName: String? = nil, realmId: String? = nil, environment: String? = nil, connectedAt: String? = nil) {
        self.configured = configured
        self.connected = connected
        self.companyName = companyName
        self.realmId = realmId
        self.environment = environment
        self.connectedAt = connectedAt
    }
}

public struct QBOCustomerWire: Equatable, Codable, Sendable {
    public var id: String
    public var name: String
    public var email: String
    public var phone: String
    public var address: String
    public var taxExempt: Bool
    public var notes: String
}

public struct QBOInvoiceLineWire: Equatable, Codable, Sendable {
    public var description: String
    public var amountMinor: Int
    public var taxable: Bool
}

public struct QBOInvoiceWire: Equatable, Codable, Sendable {
    public var id: String
    public var customerId: String
    public var number: String
    public var date: String
    public var dueDate: String
    public var lines: [QBOInvoiceLineWire]
    public var discountMinor: Int
    public var taxMinor: Int
    public var totalMinor: Int
    public var void: Bool
    public var memo: String
}

public struct QBOPaymentWire: Equatable, Codable, Sendable {
    public var id: String
    public var invoiceId: String
    public var customerId: String
    public var date: String
    public var amountMinor: Int
    public var method: String
    public var reference: String
}

/// One push: up to `QBOSync.batchSize` records, clients first, then invoices, then payments.
public struct QBOPushBody: Equatable, Codable, Sendable {
    public var currency: String
    public var minorUnits: Int
    public var customers: [QBOCustomerWire]
    public var invoices: [QBOInvoiceWire]
    public var payments: [QBOPaymentWire]
    /// Keys ("invoice/<id>") the owner chose to send over a QuickBooks change.
    public var force: [String]
    /// The fingerprint of each record sent, by key, for matching the answers.
    public var fingerprints: [String: String]

    public var count: Int { customers.count + invoices.count + payments.count }
    public var isEmpty: Bool { count == 0 }
}

/// The server's answer for one record.
public struct QBOResultWire: Equatable, Codable, Sendable {
    public var key: String
    /// "created", "updated", "unchanged", "linked", "voided", "conflict", "error" or "skipped".
    public var status: String
    public var qboId: String?
    public var message: String?

    public init(key: String, status: String, qboId: String? = nil, message: String? = nil) {
        self.key = key
        self.status = status
        self.qboId = qboId
        self.message = message
    }
}

public struct QBOPushAnswer: Equatable, Codable, Sendable {
    public var results: [QBOResultWire]

    public init(results: [QBOResultWire]) { self.results = results }
}

/// A record QuickBooks changed since the last sync, waiting for the owner's choice.
public struct QBOConflict: Identifiable, Equatable, Codable, Sendable {
    public var id: String { key }
    public var key: String
    /// "Invoice 1042", "Client Pat Miller".
    public var label: String
    public var reason: String
    public var fingerprint: String
    public var at: Date

    public init(key: String, label: String, reason: String, fingerprint: String, at: Date) {
        self.key = key
        self.label = label
        self.reason = reason
        self.fingerprint = fingerprint
        self.at = at
    }
}

/// The sync's memory on the owner's phone.
public struct QBOSyncState: Equatable, Codable, Sendable {
    /// What the server said last time.
    public var connected: Bool = false
    public var companyName: String = ""
    /// The QuickBooks company id, to notice a different company being connected.
    public var realmId: String = ""
    /// Invoices dated before this are not sent (set at the first sync: the start of the snow season).
    public var syncFrom: Date? = nil
    /// Sync on its own every few hours while the owner's app is open.
    public var autoSync: Bool = true
    public var lastSyncAt: Date? = nil
    public var lastResult: String = ""
    /// key -> the fingerprint QuickBooks accepted (or the owner chose to keep QuickBooks' version of).
    public var sent: [String: String] = [:]
    /// key -> QuickBooks id.
    public var qboIDs: [String: String] = [:]
    public var conflicts: [QBOConflict] = []
    /// Keys to send with force at the next sync.
    public var forceKeys: [String] = []
    /// Records QuickBooks refused, with its reason (shown until they go through).
    public var errors: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case connected, companyName, realmId, syncFrom, autoSync, lastSyncAt, lastResult, sent, qboIDs, conflicts, forceKeys, errors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connected = (try? c.decodeIfPresent(Bool.self, forKey: .connected)) ?? false
        companyName = (try? c.decodeIfPresent(String.self, forKey: .companyName)) ?? ""
        realmId = (try? c.decodeIfPresent(String.self, forKey: .realmId)) ?? ""
        syncFrom = try? c.decodeIfPresent(Date.self, forKey: .syncFrom)
        autoSync = (try? c.decodeIfPresent(Bool.self, forKey: .autoSync)) ?? true
        lastSyncAt = try? c.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        lastResult = (try? c.decodeIfPresent(String.self, forKey: .lastResult)) ?? ""
        sent = (try? c.decodeIfPresent([String: String].self, forKey: .sent)) ?? [:]
        qboIDs = (try? c.decodeIfPresent([String: String].self, forKey: .qboIDs)) ?? [:]
        conflicts = (try? c.decodeIfPresent([QBOConflict].self, forKey: .conflicts)) ?? []
        forceKeys = (try? c.decodeIfPresent([String].self, forKey: .forceKeys)) ?? []
        errors = (try? c.decodeIfPresent([String: String].self, forKey: .errors)) ?? [:]
    }
}

public enum QBOSync {
    public static let batchSize = 100
    /// How often the owner's open app syncs on its own.
    public static let autoInterval: TimeInterval = 6 * 3600

    /// July 1 at the start of the snow season `date` falls in.
    public static func seasonStart(_ date: Date, calendar: Calendar = .current) -> Date {
        let y = calendar.component(.year, from: date), m = calendar.component(.month, from: date)
        return calendar.date(from: DateComponents(year: m >= 7 ? y : y - 1, month: 7, day: 1)) ?? date
    }

    public static func key(_ kind: String, _ id: UUID) -> String { "\(kind)/\(id.uuidString.lowercased())" }

    /// SHA-256 of the record's JSON with sorted keys: the same record always gives the same fingerprint.
    public static func fingerprint<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? e.encode(value) else { return "" }
        return SHA256.hash([UInt8](data)).map { String(format: "%02x", $0) }.joined()
    }

    static func day(_ tz: TimeZone) -> DateFormatter { AccountingCSV.dayFormatter(tz) }

    /// An invoice goes to QuickBooks once it was sent or paid (drafts stay in the app), from `syncFrom` on.
    static func included(_ inv: Invoice, from: Date?) -> Bool {
        guard inv.sentAt != nil || !inv.payments.isEmpty else { return false }
        if let from, inv.issueDate < from { return false }
        return true
    }

    public static func customerWire(_ c: Customer, data: AppData) -> QBOCustomerWire {
        let address = data.sites.first { $0.customerID == c.id }?.address ?? ""
        return QBOCustomerWire(id: c.id.uuidString.lowercased(), name: String(c.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)),
                               email: ContactValidation.isValidEmail(c.email) ? c.email : "", phone: String(c.phone.prefix(30)),
                               address: String(address.prefix(500)), taxExempt: c.taxExempt, notes: String(c.notes.prefix(1000)))
    }

    public static func invoiceWire(_ inv: Invoice, timeZone: TimeZone) -> QBOInvoiceWire {
        let d = day(timeZone)
        let t = inv.totals
        let lines = inv.lines.map { QBOInvoiceLineWire(description: String($0.description.prefix(400)), amountMinor: $0.amount.cents, taxable: $0.taxable) }
        return QBOInvoiceWire(id: inv.id.uuidString.lowercased(), customerId: inv.customerID.uuidString.lowercased(), number: inv.number,
                              date: d.string(from: inv.issueDate), dueDate: d.string(from: inv.dueDate), lines: lines,
                              discountMinor: t.discount.cents, taxMinor: t.tax.cents, totalMinor: inv.total.cents, void: inv.isVoid,
                              memo: String(inv.notes.prefix(1000)))
    }

    public static func paymentWire(_ p: ManualPayment, invoice: Invoice, timeZone: TimeZone) -> QBOPaymentWire {
        QBOPaymentWire(id: p.id.uuidString.lowercased(), invoiceId: invoice.id.uuidString.lowercased(), customerId: invoice.customerID.uuidString.lowercased(),
                       date: day(timeZone).string(from: p.date), amountMinor: p.amount.cents, method: AccountingExport.methodTitle(p.method),
                       reference: String((p.externalID ?? p.note).prefix(21)))
    }

    /// The next batch to send: records whose fingerprint differs from the one QuickBooks accepted, skipping records waiting
    /// on a conflict choice. A void invoice goes only if it was in QuickBooks. Payments wait for their invoice.
    public static func nextBatch(_ data: AppData, timeZone: TimeZone = .current, limit: Int = batchSize) -> QBOPushBody {
        let s = data.quickBooks
        let waiting = Set(s.conflicts.map(\.key))
        let force = Set(s.forceKeys)
        var fingerprints: [String: String] = [:]
        func due(_ key: String, _ fp: String) -> Bool {
            guard !waiting.contains(key) else { return false }
            return s.sent[key] != fp || force.contains(key)
        }
        let invoices = data.invoices
            .filter { included($0, from: s.syncFrom) && (!$0.isVoid || s.qboIDs[key("invoice", $0.id)] != nil) }
            .sorted { $0.issueDate != $1.issueDate ? $0.issueDate < $1.issueDate : $0.number < $1.number }
        var customers: [QBOCustomerWire] = [], invWires: [QBOInvoiceWire] = [], payWires: [QBOPaymentWire] = []
        var count = 0
        var customerIDs: [UUID] = []
        for inv in invoices where !customerIDs.contains(inv.customerID) { customerIDs.append(inv.customerID) }
        for id in customerIDs {
            guard count < limit, let c = data.customers.first(where: { $0.id == id }) else { continue }
            let w = customerWire(c, data: data)
            let k = key("customer", id), fp = fingerprint(w)
            if due(k, fp) { customers.append(w); fingerprints[k] = fp; count += 1 }
        }
        for inv in invoices {
            guard count < limit else { break }
            let w = invoiceWire(inv, timeZone: timeZone)
            let k = key("invoice", inv.id), fp = fingerprint(w)
            if due(k, fp) { invWires.append(w); fingerprints[k] = fp; count += 1 }
        }
        for inv in invoices where !inv.isVoid {
            for p in inv.payments.sorted(by: { $0.date < $1.date }) {
                guard count < limit else { break }
                let w = paymentWire(p, invoice: inv, timeZone: timeZone)
                let k = key("payment", p.id), fp = fingerprint(w)
                if due(k, fp) { payWires.append(w); fingerprints[k] = fp; count += 1 }
            }
        }
        return QBOPushBody(currency: data.currency.code, minorUnits: data.currency.minorUnits, customers: customers, invoices: invWires,
                           payments: payWires, force: s.forceKeys.filter { fingerprints[$0] != nil }, fingerprints: fingerprints)
    }

    /// "Invoice 1042", "Client Pat Miller", "Payment on 1042".
    public static func label(_ key: String, data: AppData) -> String {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return key }
        switch parts[0] {
        case "customer": return "Client \(data.customers.first { $0.id == id }?.name ?? "")".trimmingCharacters(in: .whitespaces)
        case "invoice": return "Invoice \(data.invoices.first { $0.id == id }?.number ?? "")".trimmingCharacters(in: .whitespaces)
        case "payment":
            let inv = data.invoices.first { $0.payments.contains { $0.id == id } }
            return "Payment on invoice \(inv?.number ?? "")".trimmingCharacters(in: .whitespaces)
        default: return key
        }
    }
}

/// What one sync did, for the screen.
public struct QBOSyncOutcome: Equatable, Sendable {
    public var sent: Int = 0
    public var created: Int = 0
    public var updated: Int = 0
    public var unchanged: Int = 0
    public var conflicts: Int = 0
    public var errors: Int = 0

    public init() {}

    public var message: String {
        if sent == 0 { return "Everything is already in QuickBooks." }
        var parts: [String] = []
        if created > 0 { parts.append("\(created) added") }
        if updated > 0 { parts.append("\(updated) updated") }
        if unchanged > 0 { parts.append("\(unchanged) already there") }
        if conflicts > 0 { parts.append("\(conflicts) changed in QuickBooks: choose which to keep") }
        if errors > 0 { parts.append("\(errors) refused by QuickBooks") }
        return parts.isEmpty ? "Sent \(sent)." : parts.joined(separator: ", ") + "."
    }
}

extension AppData {
    /// Records the server's answers to a push. Accepted records keep their fingerprint so they are not sent again.
    @discardableResult
    public mutating func applyQBOAnswer(_ answer: QBOPushAnswer, for body: QBOPushBody, now: Date) -> QBOSyncOutcome {
        var out = QBOSyncOutcome()
        out.sent = body.count
        for r in answer.results {
            guard let fp = body.fingerprints[r.key] else { continue }       // an answer for something not sent: ignore
            switch r.status {
            case "created", "updated", "unchanged", "linked", "voided", "skipped":
                quickBooks.sent[r.key] = fp
                if let id = r.qboId, !id.isEmpty { quickBooks.qboIDs[r.key] = String(id.prefix(40)) }
                quickBooks.conflicts.removeAll { $0.key == r.key }
                quickBooks.forceKeys.removeAll { $0 == r.key }
                quickBooks.errors[r.key] = nil
                if r.status == "created" || r.status == "linked" { out.created += 1 } else if r.status == "unchanged" || r.status == "skipped" { out.unchanged += 1 } else { out.updated += 1 }
            case "conflict":
                quickBooks.conflicts.removeAll { $0.key == r.key }
                quickBooks.conflicts.append(QBOConflict(key: r.key, label: QBOSync.label(r.key, data: self),
                                                        reason: String((r.message ?? "Changed in QuickBooks since the last sync").prefix(200)), fingerprint: fp, at: now))
                quickBooks.forceKeys.removeAll { $0 == r.key }
                if let id = r.qboId, !id.isEmpty { quickBooks.qboIDs[r.key] = String(id.prefix(40)) }
                out.conflicts += 1
            default:
                quickBooks.errors[r.key] = String((r.message ?? "QuickBooks refused it").prefix(200))
                out.errors += 1
            }
        }
        quickBooks.lastSyncAt = now
        quickBooks.lastResult = out.message
        return out
    }

    /// The owner keeps QuickBooks' version: the record is not sent again until it changes in the app.
    public mutating func keepQuickBooksVersion(_ key: String) {
        guard let c = quickBooks.conflicts.first(where: { $0.key == key }) else { return }
        quickBooks.sent[key] = c.fingerprint
        quickBooks.conflicts.removeAll { $0.key == key }
    }

    /// The owner sends the app's version over the QuickBooks change at the next sync.
    public mutating func useAppVersionInQuickBooks(_ key: String) {
        guard quickBooks.conflicts.contains(where: { $0.key == key }) else { return }
        quickBooks.conflicts.removeAll { $0.key == key }
        if !quickBooks.forceKeys.contains(key) { quickBooks.forceKeys.append(key) }
    }

    /// After disconnecting or connecting a different QuickBooks company: forget what was sent, so everything goes again
    /// (the server matches records it already has).
    public mutating func resetQuickBooksSync() {
        let keepFrom = quickBooks.syncFrom
        let auto = quickBooks.autoSync
        quickBooks = QBOSyncState()
        quickBooks.syncFrom = keepFrom
        quickBooks.autoSync = auto
    }

    /// Saves what the server said. A different QuickBooks company than last time starts the sync over (its ids differ);
    /// the first connection sends invoices from the start of this snow season (July 1) unless the owner picks a date.
    public mutating func applyQBOStatus(_ s: QBOStatus, now: Date, calendar: Calendar = .current) {
        let realm = s.realmId ?? ""
        if s.connected, !realm.isEmpty, !quickBooks.realmId.isEmpty, realm != quickBooks.realmId { resetQuickBooksSync() }
        quickBooks.connected = s.connected && s.configured
        if s.connected {
            quickBooks.companyName = String((s.companyName ?? "").prefix(120))
            if !realm.isEmpty { quickBooks.realmId = realm }
            if quickBooks.syncFrom == nil { quickBooks.syncFrom = QBOSync.seasonStart(now, calendar: calendar) }
        }
    }

    /// Records waiting to be sent (not counting conflicts).
    public func quickBooksPendingCount(timeZone: TimeZone = .current) -> Int {
        QBOSync.nextBatch(self, timeZone: timeZone, limit: 10_000).count
    }
}

extension PortalClient {
    public func qboStatus() async throws -> QBOStatus {
        let data = try await call("GET", "v1/qbo/status")
        guard let s = try? JSONDecoder().decode(QBOStatus.self, from: data) else { throw PortalError.unreadable }
        return s
    }

    /// The Intuit sign-in page where the owner picks their QuickBooks company. Opened in Safari.
    public func qboConnectLink() async throws -> URL {
        struct Wire: Decodable { let url: String }
        let data = try await call("POST", "v1/qbo/connect", body: Data("{}".utf8))
        guard let w = try? JSONDecoder().decode(Wire.self, from: data), let url = URL(string: w.url), url.scheme == "https" else { throw PortalError.unreadable }
        return url
    }

    public func qboPush(_ body: QBOPushBody) async throws -> QBOPushAnswer {
        let data = try await call("PUT", "v1/qbo/sync", body: try JSONEncoder().encode(body))
        guard let a = try? JSONDecoder().decode(QBOPushAnswer.self, from: data) else { throw PortalError.unreadable }
        return a
    }

    public func qboDisconnect() async throws {
        _ = try await call("POST", "v1/qbo/disconnect", body: Data("{}".utf8))
    }
}
