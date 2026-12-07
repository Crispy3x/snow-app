import Foundation

// The Transactions screen: one read-only list of every money movement the app already records. Nothing here is
// stored. Each entry is worked out from the record it comes from, so editing a payment or an expense changes the list.
//
// Included:
//   - Payments recorded on invoices (full or part), with the method (cash, check, card, bank transfer, other). Payments
//     on void invoices are left out, the same as the profit screen and the accountant export.
//   - Expenses (receipts, bills, mileage), with category and vendor.
//   - Crew pay: each finished time clock shift times that person's hourly pay, because the profit screen already counts
//     it as money out. Shifts still running and people with no hourly pay are left out, so nothing is guessed. It is
//     what the crew earned for the shift, dated the day the shift started, not a record of a paycheck.
// Not modelled yet, so not listed: tip amounts (the client page only records that Tip was tapped, never the amount),
// refunds, credits and write-offs, quote deposits, and tax per payment.
//
// Named LedgerEntry, not Transaction, because SwiftUI and StoreKit both have a type called Transaction.

public enum LedgerKind: String, CaseIterable, Codable, Sendable {
    case payment, expense, crewPay

    public var title: String {
        switch self {
        case .payment: return "Payment"
        case .expense: return "Expense"
        case .crewPay: return "Crew pay"
        }
    }

    /// Plural, for the filter pills.
    public var pluralTitle: String {
        switch self {
        case .payment: return "Payments"
        case .expense: return "Expenses"
        case .crewPay: return "Crew pay"
        }
    }

    public var direction: LedgerDirection {
        switch self {
        case .payment: return .moneyIn
        case .expense, .crewPay: return .moneyOut
        }
    }
}

public enum LedgerDirection: String, Codable, Sendable {
    case moneyIn, moneyOut

    public var title: String { self == .moneyIn ? "Money in" : "Money out" }
}

/// The record an entry comes from, so tapping it can open that record.
public enum LedgerLink: Hashable, Sendable {
    case invoice(id: UUID, number: String)
    case expense(UUID)
    case timeEntry(UUID)
}

public struct LedgerEntry: Identifiable, Equatable, Sendable {
    /// Stable across launches: made from the kind and the id of the record it comes from.
    public let id: String
    public let date: Date
    public let kind: LedgerKind
    /// Always above zero. `direction` says which way it went; `signedAmount` is negative for money out.
    public let amount: Money
    /// The client who paid, the vendor paid, or the crew member.
    public let name: String
    public let link: LedgerLink
    public let customerID: UUID?
    public let invoiceNumber: String?
    public let paymentMethod: PaymentMethod?
    /// Expense category, for example "Fuel".
    public let category: String?
    public let note: String

    public var direction: LedgerDirection { kind.direction }
    public var signedAmount: Money { direction == .moneyIn ? amount : Money(cents: -amount.cents) }
    public var methodTitle: String? { paymentMethod.map(AccountingExport.methodTitle) }

    public init(id: String, date: Date, kind: LedgerKind, amount: Money, name: String, link: LedgerLink, customerID: UUID? = nil,
                invoiceNumber: String? = nil, paymentMethod: PaymentMethod? = nil, category: String? = nil, note: String = "") {
        self.id = id
        self.date = date
        self.kind = kind
        self.amount = amount
        self.name = name
        self.link = link
        self.customerID = customerID
        self.invoiceNumber = invoiceNumber
        self.paymentMethod = paymentMethod
        self.category = category
        self.note = note
    }

    /// "Payment · Check · INV-0004", the line under the name.
    public var detail: String {
        var parts: [String] = [kind.title]
        if let category { parts.append(category) }
        if let methodTitle { parts.append(methodTitle) }
        if let invoiceNumber { parts.append(invoiceNumber) }
        if kind == .crewPay, !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " \u{B7} ")
    }
}

/// Which entries the pills show.
public enum LedgerFilter: Hashable, Sendable {
    case all, moneyIn, moneyOut
    case kind(LedgerKind)

    public func matches(_ e: LedgerEntry) -> Bool {
        switch self {
        case .all: return true
        case .moneyIn: return e.direction == .moneyIn
        case .moneyOut: return e.direction == .moneyOut
        case .kind(let k): return e.kind == k
        }
    }
}

public enum LedgerSort: String, CaseIterable, Sendable {
    case newest, oldest, largest, smallest

    public var title: String {
        switch self {
        case .newest: return "Newest first"
        case .oldest: return "Oldest first"
        case .largest: return "Largest first"
        case .smallest: return "Smallest first"
        }
    }
}

public struct LedgerQuery: Equatable, Sendable {
    public var filter: LedgerFilter
    public var search: String
    /// The start counts and the end does not. Nil: all time.
    public var range: DateInterval?
    public var customerID: UUID?
    public var method: PaymentMethod?
    public var sort: LedgerSort

    public init(filter: LedgerFilter = .all, search: String = "", range: DateInterval? = nil, customerID: UUID? = nil,
                method: PaymentMethod? = nil, sort: LedgerSort = .newest) {
        self.filter = filter
        self.search = search
        self.range = range
        self.customerID = customerID
        self.method = method
        self.sort = sort
    }
}

public struct LedgerTotals: Equatable, Sendable {
    public let moneyIn: Money
    public let moneyOut: Money
    public let count: Int
    public var net: Money { moneyIn - moneyOut }

    public init(_ entries: [LedgerEntry]) {
        var inCents = 0, outCents = 0
        for e in entries {
            if e.direction == .moneyIn { inCents += e.amount.cents } else { outCents += e.amount.cents }
        }
        moneyIn = Money(cents: inCents)
        moneyOut = Money(cents: outCents)
        count = entries.count
    }
}

/// Entries that share a day (or a month), with their own totals for the section header.
public struct LedgerGroup: Identifiable, Equatable, Sendable {
    /// Start of the day or month.
    public let start: Date
    public let entries: [LedgerEntry]
    public let totals: LedgerTotals
    public var id: Date { start }
}

/// A client who paid something, for the client filter.
public struct LedgerClient: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
}

public enum LedgerGrouping: Sendable {
    case day, month
}

public enum TransactionLedger {
    /// Every money movement, newest first.
    public static func entries(for data: AppData, now: Date) -> [LedgerEntry] {
        let names = Dictionary(data.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var out: [LedgerEntry] = []

        for inv in data.invoices where !inv.isVoid {
            let client = names[inv.customerID] ?? "Unknown client"
            for p in inv.payments where p.amount.cents > 0 {
                out.append(LedgerEntry(id: "payment-\(p.id.uuidString)", date: p.date, kind: .payment, amount: p.amount, name: client,
                                       link: .invoice(id: inv.id, number: inv.number), customerID: inv.customerID,
                                       invoiceNumber: inv.number, paymentMethod: p.method, note: p.note))
            }
        }

        for e in data.expenses where e.amount.cents > 0 {
            var note = e.note
            if let trip = e.mileage { note = note.isEmpty ? trip.summary : "\(note) (\(trip.summary))" }
            out.append(LedgerEntry(id: "expense-\(e.id.uuidString)", date: e.date, kind: .expense, amount: e.amount,
                                   name: e.vendor.isEmpty ? e.category.title : e.vendor, link: .expense(e.id),
                                   category: e.category.title, note: note))
        }

        // Crew pay uses the same name matching as the timesheets, so a name typed with other capitals still finds its rate.
        func key(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).lowercased() }
        var rates: [String: (name: String, rate: Money)] = [:]
        for m in data.team { if let r = m.hourlyRate, r.cents > 0, rates[key(m.name)] == nil { rates[key(m.name)] = (m.name, r) } }
        let siteOwner = Dictionary(data.sites.map { ($0.id, $0.customerID) }, uniquingKeysWith: { first, _ in first })
        for t in data.timeEntries {
            guard t.end != nil, let r = rates[key(t.memberName)] else { continue }
            let hours = t.hours(now: now)
            let cents = (Double(r.rate.cents) * hours).rounded()
            guard cents.isFinite, cents >= 1 else { continue }
            let customer = t.siteID.flatMap { siteOwner[$0] }
            out.append(LedgerEntry(id: "crew-\(t.id.uuidString)", date: t.start, kind: .crewPay, amount: Money(cents: Int(cents)),
                                   name: r.name, link: .timeEntry(t.id), customerID: customer,
                                   note: "\(hoursText(hours)) at \(r.rate.formatted)/hr"))
        }
        return sort(out, by: .newest)
    }

    /// "6.5 hours", "1 hour"
    static func hoursText(_ h: Double) -> String {
        let rounded = (h * 10).rounded() / 10
        return "\(String(format: "%g", rounded)) hour\(rounded == 1 ? "" : "s")"
    }

    public static func apply(_ query: LedgerQuery, to entries: [LedgerEntry]) -> [LedgerEntry] {
        let needle = normalized(query.search)
        let kept = entries.filter { e in
            guard query.filter.matches(e) else { return false }
            if let r = query.range, !(e.date >= r.start && e.date < r.end) { return false }
            if let c = query.customerID, e.customerID != c { return false }
            if let m = query.method, e.paymentMethod != m { return false }
            if !needle.isEmpty, !matches(e, needle) { return false }
            return true
        }
        return sort(kept, by: query.sort)
    }

    public static func sort(_ entries: [LedgerEntry], by sort: LedgerSort) -> [LedgerEntry] {
        entries.sorted { a, b in
            switch sort {
            case .newest: if a.date != b.date { return a.date > b.date }
            case .oldest: if a.date != b.date { return a.date < b.date }
            case .largest: if a.amount != b.amount { return a.amount > b.amount }
            case .smallest: if a.amount != b.amount { return a.amount < b.amount }
            }
            if a.date != b.date { return a.date > b.date }
            return a.id < b.id                                   // equal entries never swap places between refreshes
        }
    }

    /// Sections in the order the entries come in (newest day first for a newest-first list).
    public static func group(_ entries: [LedgerEntry], by grouping: LedgerGrouping, calendar: Calendar = .current) -> [LedgerGroup] {
        var order: [Date] = [], buckets: [Date: [LedgerEntry]] = [:]
        for e in entries {
            let start: Date
            switch grouping {
            case .day: start = calendar.startOfDay(for: e.date)
            case .month: start = calendar.dateInterval(of: .month, for: e.date)?.start ?? calendar.startOfDay(for: e.date)
            }
            if buckets[start] == nil { order.append(start) }
            buckets[start, default: []].append(e)
        }
        return order.map { LedgerGroup(start: $0, entries: buckets[$0] ?? [], totals: LedgerTotals(buckets[$0] ?? [])) }
    }

    /// Distinct clients that have entries, by name, for a client filter.
    public static func clients(in entries: [LedgerEntry]) -> [LedgerClient] {
        var seen: [UUID: String] = [:]
        for e in entries where e.kind == .payment { if let c = e.customerID, seen[c] == nil { seen[c] = e.name } }
        return seen.map { LedgerClient(id: $0.key, name: $0.value) }.sorted { a, b in
            let order = a.name.localizedCaseInsensitiveCompare(b.name)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
    }

    // MARK: search

    private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Name, invoice number, note, category, method, kind, or the amount ("45", "45.00", "$1,234.50").
    private static func matches(_ e: LedgerEntry, _ needle: String) -> Bool {
        let words = [e.name, e.invoiceNumber ?? "", e.note, e.category ?? "", e.methodTitle ?? "", e.kind.title]
        if words.contains(where: { $0.lowercased().contains(needle) }) { return true }
        let digits = needle.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "." }), digits.contains(where: \.isNumber) else { return false }
        let plain = AccountingCSV.amount(e.amount)               // "1234.50"
        if plain.hasPrefix(digits) { return true }
        if let value = Double(digits), Int((value * 100).rounded()) == e.amount.cents { return true }
        return false
    }
}

/// The filtered list as a spreadsheet: one row per entry, money out as a negative amount, so the column adds up to the net.
public enum LedgerCSV {
    public static let columns = ["Date", "Type", "Direction", "Name", "Invoice Number", "Method", "Category", "Amount", "Note"]

    public static func export(_ entries: [LedgerEntry], timeZone: TimeZone = .current) -> String {
        let day = AccountingCSV.dayFormatter(timeZone)
        let rows = entries.map { e -> [String] in
            [AccountingCSV.plain(day.string(from: e.date)), AccountingCSV.text(e.kind.title), AccountingCSV.text(e.direction.title),
             AccountingCSV.text(e.name), AccountingCSV.text(e.invoiceNumber ?? ""), AccountingCSV.text(e.methodTitle ?? ""),
             AccountingCSV.text(e.category ?? ""), AccountingCSV.plain(AccountingCSV.amount(e.signedAmount)), AccountingCSV.text(e.note)]
        }
        return AccountingCSV.file(header: columns, rows: rows)
    }
}
