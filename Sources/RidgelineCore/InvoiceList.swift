import Foundation

/// The Invoices page: which invoices a filter shows, the totals at the top, search and sort. Pure, so it is tested on Linux.

/// The pills above the invoice list.
public enum InvoiceFilter: String, CaseIterable, Sendable {
    case all, unpaid, overdue, paid, draft

    public var title: String {
        switch self {
        case .all: return "All"
        case .unpaid: return "Unpaid"
        case .overdue: return "Overdue"
        case .paid: return "Paid"
        case .draft: return "Draft"
        }
    }

    /// Whether an invoice with this status belongs under the filter. Void invoices show only under All.
    public func includes(_ status: InvoiceStatus) -> Bool {
        switch self {
        case .all: return true
        case .unpaid: return status == .sent || status == .partiallyPaid || status == .overdue
        case .overdue: return status == .overdue
        case .paid: return status == .paid
        case .draft: return status == .draft
        }
    }
}

public enum InvoiceSort: String, CaseIterable, Sendable {
    case newest, dueDate, amount

    public var title: String {
        switch self {
        case .newest: return "Newest"
        case .dueDate: return "Due date"
        case .amount: return "Amount"
        }
    }
}

/// The three cards at the top of the Invoices page.
public struct InvoiceSummary: Equatable, Sendable {
    /// What clients still owe on invoices that went out (drafts are not owed until they are sent).
    public var outstanding: Money = .zero
    public var outstandingCount = 0
    /// The part of `outstanding` that is past its due day.
    public var overdue: Money = .zero
    public var overdueCount = 0
    /// Money received this calendar month, by payment date, whichever month the invoice is from.
    public var paidThisMonth: Money = .zero
    /// How many invoices received a payment this month.
    public var paidThisMonthCount = 0

    public init() {}
}

/// One row of the list: the invoice with what the row shows about it.
public struct InvoiceListRow: Identifiable, Equatable, Sendable {
    public let invoice: Invoice
    public let status: InvoiceStatus
    public let clientName: String
    public let address: String
    public var id: UUID { invoice.id }
}

public enum InvoiceList {
    public static func summary(_ invoices: [Invoice], now: Date, calendar: Calendar = .current) -> InvoiceSummary {
        var s = InvoiceSummary()
        for inv in invoices where !inv.isVoid {
            let status = inv.status(now: now, calendar: calendar)
            if InvoiceFilter.unpaid.includes(status) && inv.balance.cents > 0 {
                s.outstanding = s.outstanding + inv.balance
                s.outstandingCount += 1
                if status == .overdue {
                    s.overdue = s.overdue + inv.balance
                    s.overdueCount += 1
                }
            }
            let thisMonth = inv.payments.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
            if !thisMonth.isEmpty {
                s.paidThisMonth = s.paidThisMonth + thisMonth.reduce(Money.zero) { $0 + $1.amount }
                s.paidThisMonthCount += 1
            }
        }
        return s
    }

    /// The rows for a filter, search text and sort. Search looks at the client's name, the address and the invoice
    /// number, ignoring case and accents; every word typed must match somewhere.
    public static func rows(_ data: AppData, filter: InvoiceFilter = .all, search: String = "", sort: InvoiceSort = .newest,
                            now: Date, calendar: Calendar = .current) -> [InvoiceListRow] {
        let names = Dictionary(data.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let addresses = Dictionary(data.sites.map { ($0.id, $0.address) }, uniquingKeysWith: { first, _ in first })
        let words = search.split(whereSeparator: { $0.isWhitespace }).map { fold(String($0)) }
        var rows: [InvoiceListRow] = []
        for inv in data.invoices {
            let status = inv.status(now: now, calendar: calendar)
            guard filter.includes(status) else { continue }
            let row = InvoiceListRow(invoice: inv, status: status, clientName: names[inv.customerID] ?? "Client",
                                     address: addresses[inv.siteID] ?? "")
            if !words.isEmpty {
                let haystack = fold("\(row.clientName) \(row.address) \(inv.number)")
                guard words.allSatisfy({ haystack.contains($0) }) else { continue }
            }
            rows.append(row)
        }
        return sorted(rows, by: sort)
    }

    /// How many invoices each filter would show, for the counts on the pills.
    public static func counts(_ invoices: [Invoice], now: Date, calendar: Calendar = .current) -> [InvoiceFilter: Int] {
        let statuses = invoices.map { $0.status(now: now, calendar: calendar) }
        var out: [InvoiceFilter: Int] = [:]
        for f in InvoiceFilter.allCases { out[f] = statuses.filter(f.includes).count }
        return out
    }

    static func sorted(_ rows: [InvoiceListRow], by sort: InvoiceSort) -> [InvoiceListRow] {
        rows.sorted { a, b in
            let x = a.invoice, y = b.invoice
            switch sort {
            case .newest:
                if x.issueDate != y.issueDate { return x.issueDate > y.issueDate }
                return x.number.compare(y.number, options: .numeric) == .orderedDescending
            case .dueDate:
                if x.dueDate != y.dueDate { return x.dueDate < y.dueDate }
                return x.number.compare(y.number, options: .numeric) == .orderedAscending
            case .amount:
                if x.total != y.total { return x.total > y.total }
                return x.number.compare(y.number, options: .numeric) == .orderedDescending
            }
        }
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// What one tap on Run billing made.
public struct BillingRunResult: Equatable, Sendable {
    /// Drafts for storms not yet billed on each address's current snow contract.
    public var contractInvoices: [Invoice] = []
    /// Drafts for finished, priced jobs (one per client), with any problems and warnings.
    public var jobs = JobBillingResult()
    /// Visits logged after their storm was invoiced. They are never billed automatically.
    public var heldBackVisits = 0

    public init() {}

    public var invoices: [Invoice] { contractInvoices + jobs.invoices }
    public var total: Money { invoices.reduce(Money.zero) { $0 + $1.total } }

    /// "4 draft invoices created for $520.00. Nothing was sent." or "Nothing new to bill."
    public var summary: String {
        var parts: [String] = []
        let all = invoices
        if all.isEmpty {
            if jobs.problems.isEmpty { parts.append("Nothing new to bill.") }
        } else {
            parts.append("\(all.count) draft invoice\(all.count == 1 ? "" : "s") created for \(total.formatted). Nothing was sent.")
        }
        if heldBackVisits > 0 {
            parts.append("\(heldBackVisits) visit\(heldBackVisits == 1 ? " was" : "s were") added after their storm was invoiced and \(heldBackVisits == 1 ? "is" : "are") not billed automatically.")
        }
        return (parts + jobs.problems + jobs.warnings).joined(separator: " ")
    }
}

public enum InvoiceDeleteError: Error, Equatable {
    case notFound
    /// Only a draft that was never sent and has no payment can be deleted. Anything else is voided instead.
    case notADraft
}

extension AppData {
    /// The newest contract for each address: the one every invoice is built from. An older contract for the same
    /// address (last season's, or a quote accepted twice) must not bill the storms again at its old price.
    public var currentContracts: [SnowContract] {
        contracts.filter { contract in contracts.last(where: { $0.siteID == contract.siteID })?.id == contract.id }
    }

    /// Run billing: a draft for every address's unbilled storms under its current contract, and one draft per client
    /// for finished priced jobs. Nothing is sent and no late fee is ever added.
    public mutating func runBilling(now: Date, calendar: Calendar = .current) -> BillingRunResult {
        var result = BillingRunResult()
        for contract in currentContracts {
            guard let site = sites.first(where: { $0.id == contract.siteID }) else { continue }
            let visits = visitLog.records(forSite: site.id).map { $0.asBillingVisit() }
            let next = InvoicePlanner.nextBilling(terms: contract.terms, visits: visits, existing: invoices.filter { $0.siteID == site.id })
            result.heldBackVisits += next.heldBack.count
            let number = InvoiceNumbering.next(existing: invoices.map(\.number))
            let invoice = Invoice.fromBilling(next.result, number: number, customerID: site.customerID, siteID: site.id,
                                              issueDate: now, netDays: profile.netDays)
            guard !invoice.lines.isEmpty, invoice.total.cents > 0 else { continue }
            invoices.append(invoice)
            result.contractInvoices.append(invoice)
        }
        result.jobs = createInvoices(now: now, calendar: calendar)
        return result
    }

    /// Deletes a draft made by mistake. Only a draft (never sent, nothing paid, not void) can go: anything a client may
    /// have seen is voided instead, so it stays on record. The jobs and storms on it can be invoiced again.
    public mutating func deleteDraftInvoice(number: String, now: Date, calendar: Calendar = .current) throws {
        guard let i = invoices.firstIndex(where: { $0.number == number }) else { throw InvoiceDeleteError.notFound }
        guard invoices[i].status(now: now, calendar: calendar) == .draft else { throw InvoiceDeleteError.notADraft }
        let id = invoices[i].id
        invoices.remove(at: i)
        for j in jobs.indices {
            guard let map = jobs[j].invoicedVisits, map.values.contains(id) else { continue }
            let kept = map.filter { $0.value != id }
            jobs[j].invoicedVisits = kept.isEmpty ? nil : kept
        }
    }

    /// Whether the overdue reminder for this invoice may go out now: the client agreed to emails, has a valid address,
    /// did not ask to stop, and the invoice has not had its limit of reminders or one in the last week.
    public func canRemind(invoiceNumber: String, now: Date, calendar: Calendar = .current) -> Bool {
        ReminderPlanner.plan(data: self, now: now, calendar: calendar).invoiceNumbers.contains(invoiceNumber)
    }
}
