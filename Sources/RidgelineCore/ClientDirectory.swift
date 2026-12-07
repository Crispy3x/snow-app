import Foundation

/// Which clients the Clients page shows. `noConsent` is everyone who cannot get email blasts: they asked to stop, or
/// never agreed to email.
public enum ClientSegment: String, CaseIterable, Codable, Sendable {
    case all, activeContract, noContract, hasBalance, noConsent

    public var title: String {
        switch self {
        case .all: return "All"
        case .activeContract: return "Active contract"
        case .noContract: return "No contract"
        case .hasBalance: return "Has balance"
        case .noConsent: return "Opted out / no consent"
        }
    }
}

public enum ClientSort: String, CaseIterable, Codable, Sendable {
    case name, lastService, balance

    public var title: String {
        switch self {
        case .name: return "Name"
        case .lastService: return "Last service"
        case .balance: return "Balance"
        }
    }
}

/// One client on the Clients page, worked out once per redraw from the saved data.
public struct ClientRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let phone: String
    public let email: String
    /// The first property's address, empty when there is none.
    public let address: String
    public let addresses: [String]
    public let siteCount: Int
    /// A short name for the latest contract ("Per push", "Seasonal"), nil when there is none.
    public let contractLabel: String?
    /// The kind of work done most for this client, nil with no jobs.
    public let serviceKind: JobKind?
    /// Unpaid sent invoices. Zero for someone who may not see revenue.
    public let balance: Money
    public let isOverdue: Bool
    public let lastService: Date?
    public let optedOut: Bool
    public let emailConsent: Bool
    public let smsConsent: Bool
    /// Agreed to email, has not asked to stop and has an address that could work: a blast can reach them.
    public let canEmail: Bool

    public var hasContract: Bool { contractLabel != nil }
    public var hasBalance: Bool { balance.cents > 0 }
    public var hasDialablePhone: Bool { phone.filter(\.isNumber).count >= 7 }
    public var hasValidEmail: Bool { ContactValidation.isValidEmail(email) }
}

public struct ClientDirectoryStats: Equatable, Sendable {
    public let total: Int
    public let activeContracts: Int
    public let owingCount: Int
    public let owed: Money
}

extension ContractTerms {
    /// A badge-sized name for the contract.
    public var shortLabel: String {
        switch self {
        case .perPush: return "Per push"
        case .seasonal: return "Seasonal"
        case .perInch: return "By depth"
        case .hybrid: return "Seasonal plus"
        case .timeAndMaterials: return "Time & materials"
        }
    }
}

/// The Clients page list: rows, search, filters, sorting and the header numbers. Leads are not clients and are left out.
public enum ClientDirectory {
    public static func rows(data: AppData, now: Date, calendar: Calendar = .current) -> [ClientRow] {
        let clients = data.customers.filter { !$0.isLead }
        var sitesByCustomer: [UUID: [Site]] = [:]
        var ownerOfSite: [UUID: UUID] = [:]
        for s in data.sites { sitesByCustomer[s.customerID, default: []].append(s); ownerOfSite[s.id] = s.customerID }
        var contractBySite: [UUID: SnowContract] = [:]
        for c in data.contracts { contractBySite[c.siteID] = c }       // the last one wins, as storm messages use it

        var balance: [UUID: Money] = [:]
        var overdue: Set<UUID> = []
        if data.can(.viewRevenue) {
            for inv in data.invoices {
                let status = inv.status(now: now)
                guard status == .sent || status == .partiallyPaid || status == .overdue else { continue }
                let who = inv.customerID
                balance[who] = (balance[who] ?? .zero) + inv.balance
                if status == .overdue { overdue.insert(who) }
            }
        }

        var last: [UUID: Date] = [:]
        var kinds: [UUID: [JobKind: Int]] = [:]
        for job in data.visibleJobs where !job.isTask {
            guard let who = job.customerID ?? job.siteID.flatMap({ ownerOfSite[$0] }) else { continue }
            kinds[who, default: [:]][job.kind, default: 0] += 1
            var done: Date?
            if job.repeats {
                for (key, status) in job.occurrenceStatuses ?? [:] where status == .done {
                    if let day = Job.day(fromKey: key, calendar: calendar) { done = max(done ?? .distantPast, job.occurrenceStart(on: day, calendar: calendar) ?? day) }
                }
            } else if job.status == .done {
                done = job.start
            }
            if let d = done.map({ min($0, now) }), d > (last[who] ?? .distantPast) { last[who] = d }
        }
        for v in data.visitLog.entries.map(\.record) {
            guard let who = ownerOfSite[v.siteID] else { continue }
            let d = min(v.arrival, now)
            if d > (last[who] ?? .distantPast) { last[who] = d }
        }

        return clients.map { c in
            let sites = sitesByCustomer[c.id] ?? []
            let contract = sites.compactMap { contractBySite[$0.id] }.last
            let kind = kinds[c.id]?.max { a, b in a.value == b.value ? a.key.rawValue > b.key.rawValue : a.value < b.value }?.key
            return ClientRow(id: c.id, name: c.name, phone: c.phone, email: c.email, address: sites.first?.address ?? "",
                             addresses: sites.map(\.address), siteCount: sites.count,
                             contractLabel: contract?.terms.shortLabel, serviceKind: kind,
                             balance: balance[c.id] ?? .zero, isOverdue: overdue.contains(c.id), lastService: last[c.id],
                             optedOut: c.optedOutAt != nil, emailConsent: c.emailConsent, smsConsent: c.smsConsent,
                             canEmail: c.optedOutAt == nil && c.emailConsent && ContactValidation.isValidEmail(c.email))
        }
    }

    /// Rows in a segment whose name, address, phone or email contains the search text (any case).
    public static func filter(_ rows: [ClientRow], segment: ClientSegment, query: String = "") -> [ClientRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let qDigits = q.filter(\.isNumber)
        return rows.filter { r in
            switch segment {
            case .all: break
            case .activeContract: guard r.hasContract else { return false }
            case .noContract: guard !r.hasContract else { return false }
            case .hasBalance: guard r.hasBalance else { return false }
            case .noConsent: guard r.optedOut || !r.emailConsent else { return false }
            }
            guard !q.isEmpty else { return true }
            if ([r.name, r.email, r.phone] + r.addresses).contains(where: { $0.lowercased().contains(q) }) { return true }
            // "5550100" finds "555-0100".
            return qDigits.count >= 3 && qDigits.count == q.filter({ !$0.isWhitespace && !"()-.+".contains($0) }).count
                && r.phone.filter(\.isNumber).contains(qDigits)
        }
    }

    /// Name A to Z; last service newest first (never served last); balance biggest first. Ties go by name.
    public static func sort(_ rows: [ClientRow], by sort: ClientSort) -> [ClientRow] {
        func byName(_ a: ClientRow, _ b: ClientRow) -> Bool {
            let o = a.name.localizedCaseInsensitiveCompare(b.name)
            return o == .orderedSame ? a.id.uuidString < b.id.uuidString : o == .orderedAscending
        }
        switch sort {
        case .name: return rows.sorted(by: byName)
        case .lastService:
            return rows.sorted { a, b in
                switch (a.lastService, b.lastService) {
                case let (x?, y?) where x != y: return x > y
                case (.some, .none): return true
                case (.none, .some): return false
                default: return byName(a, b)
                }
            }
        case .balance: return rows.sorted { a, b in a.balance == b.balance ? byName(a, b) : a.balance > b.balance }
        }
    }

    public static func stats(_ rows: [ClientRow]) -> ClientDirectoryStats {
        let owing = rows.filter(\.hasBalance)
        return ClientDirectoryStats(total: rows.count, activeContracts: rows.filter(\.hasContract).count,
                                    owingCount: owing.count, owed: owing.reduce(Money.zero) { $0 + $1.balance })
    }
}
