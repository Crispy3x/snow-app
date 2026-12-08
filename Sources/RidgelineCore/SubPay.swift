import Foundation

// What each subcontractor is owed (Ridgeline Ops Pro, phase 7).
//
// The owner sets how a sub is paid (`SubPayTerms`: one or more `PayRule`s that add up, for example $45 per push plus
// salt at $0.12 a pound). The statement counts the sub's completed visits (the visits their login logged, `byMemberID`,
// or older visits under their name), groups them by storm and works out what each storm earned. Payments the owner
// records ("Mark as paid") are kept as `SubPayment`s; a payment for a storm goes to that storm, a payment without one
// pays the oldest storms first. The sub sees their own statement (amounts owed to them), never what the customer is
// billed: the statement holds no invoice, quote or contract amounts.

public enum PayRule: Equatable, Codable, Sendable {
    /// Percent of the job price (for example 60). Kept for older data; storm statements do not use it (it would need
    /// the customer's price).
    case percentOfJob(Int)
    /// Per hour on site (check-in to check-out of each visit).
    case hourly(Money)
    /// Per push: every completed visit, return trips included.
    case perPush(Money)
    /// Older name for a flat amount per property; counted like `perVisit`.
    case perLot(Money)
    /// Per property per storm: a second push at the same property in the same storm is not paid again.
    case perVisit(Money)
    /// A flat amount for each storm the sub worked.
    case perStorm(Money)
    /// Per push by the depth recorded at the visit (tiers sorted by depth; the last tier has no upper limit).
    case perInch([SubPayInchTier])
    /// Materials reimbursed per unit spread (rock salt per pound, liquid per gallon...).
    case materials([SubMaterialRate])

    /// "$45.00 per push", "Salt and ice melt reimbursed".
    public var summary: String {
        switch self {
        case .percentOfJob(let p): return "\(p)% of the job (not used on storm statements)"
        case .hourly(let m): return "\(m.formatted) an hour on site"
        case .perPush(let m): return "\(m.formatted) per push"
        case .perLot(let m), .perVisit(let m): return "\(m.formatted) per property per storm"
        case .perStorm(let m): return "\(m.formatted) per storm worked"
        case .perInch(let tiers):
            let parts = SubPayInchTier.sorted(tiers).map { $0.summary }
            return "By depth: " + (parts.isEmpty ? "no tiers set" : parts.joined(separator: ", "))
        case .materials(let rates):
            let parts = rates.filter { $0.rate.cents > 0 }.map { "\($0.type.title) \($0.rate.formatted)/\($0.unit.singular)" }
            return "Materials: " + (parts.isEmpty ? "none set" : parts.joined(separator: ", "))
        }
    }
}

/// One depth tier: up to `upToInches` (nil: anything deeper) pays `amount` per push.
public struct SubPayInchTier: Equatable, Codable, Sendable {
    public var upToInches: Double?
    public var amount: Money
    public init(upToInches: Double?, amount: Money) {
        self.upToInches = upToInches
        self.amount = amount
    }

    /// "up to 4 in $45.00", "over 8 in $85.00".
    public var summary: String {
        if let up = upToInches { return "up to \(String(format: "%g", up)) in \(amount.formatted)" }
        return "deeper \(amount.formatted)"
    }

    /// Shallowest first; the open-ended tier last.
    public static func sorted(_ tiers: [SubPayInchTier]) -> [SubPayInchTier] {
        tiers.sorted { ($0.upToInches ?? .infinity) < ($1.upToInches ?? .infinity) }
    }

    /// The tier for a depth: the first whose limit covers it, else the deepest.
    public static func tier(for depth: Double, in tiers: [SubPayInchTier]) -> SubPayInchTier? {
        let s = sorted(tiers)
        return s.first { depth <= ($0.upToInches ?? .infinity) } ?? s.last
    }
}

/// What a sub is reimbursed for one unit of a material.
public struct SubMaterialRate: Equatable, Codable, Sendable {
    public var type: MaterialType
    public var unit: MaterialUnit
    public var rate: Money
    public init(type: MaterialType, unit: MaterialUnit? = nil, rate: Money) {
        self.type = type
        self.unit = unit ?? type.unit
        self.rate = rate
    }
}

/// How one subcontractor is paid. The rules add up.
public struct SubPayTerms: Equatable, Codable, Sendable {
    public var rules: [PayRule]
    /// Visits without both a before and an after photo are held (not counted as owed) until the photos are there.
    public var requirePhotos: Bool
    public var note: String

    public init(rules: [PayRule] = [], requirePhotos: Bool = false, note: String = "") {
        self.rules = rules
        self.requirePhotos = requirePhotos
        self.note = note
    }

    public var summaryLines: [String] {
        var out = rules.map(\.summary)
        if requirePhotos { out.append("Before and after photos required for pay") }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { out.append(n) }
        return out
    }
}

public struct SubJob: Equatable, Sendable {
    public var jobAmount: Money
    public var hours: Double
    public var pushes: Int
    public var hasBeforePhoto: Bool
    public var hasAfterPhoto: Bool

    public init(jobAmount: Money, hours: Double = 0, pushes: Int = 1, hasBeforePhoto: Bool = false, hasAfterPhoto: Bool = false) {
        self.jobAmount = jobAmount
        self.hours = hours
        self.pushes = pushes
        self.hasBeforePhoto = hasBeforePhoto
        self.hasAfterPhoto = hasAfterPhoto
    }
}

public struct PayResult: Equatable, Sendable {
    public var amount: Money
    /// Non-nil when pay is withheld, with the reason shown to the sub.
    public var heldReason: String?
}

public enum SubPay {
    public static let photosHeldReason = "Held until before and after photos are uploaded."

    /// One job under one rule (the original single-job calculation; storm statements use `SubStatements`).
    public static func pay(rule: PayRule, job: SubJob, requirePhotos: Bool) -> PayResult {
        if requirePhotos && !(job.hasBeforePhoto && job.hasAfterPhoto) {
            return PayResult(amount: .zero, heldReason: "Pay is held until before and after photos are uploaded.")
        }
        let amount: Money
        switch rule {
        case .percentOfJob(let pct): amount = job.jobAmount.percent(pct)
        case .hourly(let rate): amount = times(rate, job.hours)
        case .perPush(let rate): amount = rate * job.pushes
        case .perLot(let rate), .perVisit(let rate), .perStorm(let rate): amount = rate
        case .perInch, .materials: amount = .zero
        }
        return PayResult(amount: amount, heldReason: nil)
    }

    /// `rate` times a quantity, to the nearest cent.
    public static func times(_ rate: Money, _ quantity: Double) -> Money {
        guard quantity.isFinite, quantity > 0 else { return .zero }
        return Money(cents: Int((Double(rate.cents) * quantity).rounded()))
    }
}

// MARK: - Payments

/// Money paid to a subcontractor ("Mark as paid"). Synced to the people who manage pay (kind `subPayment`).
public struct SubPayment: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var memberID: UUID
    public var amount: Money
    public var paidAt: Date
    /// "Check 1042", "Zelle", "Cash".
    public var method: String
    public var note: String
    /// The storm this pays for. Nil: pays the oldest storms first.
    public var stormName: String?
    public var recordedBy: String
    public var recordedAt: Date

    public init(id: UUID = UUID(), memberID: UUID, amount: Money, paidAt: Date, method: String = "", note: String = "",
                stormName: String? = nil, recordedBy: String, recordedAt: Date) {
        self.id = id
        self.memberID = memberID
        self.amount = amount
        self.paidAt = paidAt
        self.method = method
        self.note = note
        self.stormName = stormName
        self.recordedBy = recordedBy
        self.recordedAt = recordedAt
    }
}

public enum SubPayError: Error, Equatable {
    case notFound
    case notSubcontractor
    case amountMustBePositive
    case notAllowed

    public var message: String {
        switch self {
        case .notFound: return "That person is no longer on the team."
        case .notSubcontractor: return "Pay statements are for subcontractors."
        case .amountMustBePositive: return "Enter an amount above zero."
        case .notAllowed: return "Your login cannot record payments."
        }
    }
}

// MARK: - Statements

/// One paid item of a storm: "Pushes 7 x $45.00".
public struct SubPayItem: Equatable, Codable, Sendable {
    public var label: String
    public var quantity: Double
    /// "push", "lb", "hr"...
    public var unit: String
    public var rate: Money?
    public var amount: Money

    public init(label: String, quantity: Double, unit: String, rate: Money?, amount: Money) {
        self.label = label
        self.quantity = quantity
        self.unit = unit
        self.rate = rate
        self.amount = amount
    }

    /// "7 push x $45.00" style detail ("3.5 hr x $60.00").
    public var detail: String {
        let q = quantity == quantity.rounded() ? String(Int(quantity)) : String(format: "%.2f", quantity)
        guard let rate else { return q == "1" ? "" : "\(q) \(unit)" }
        return "\(q) \(unit) x \(rate.formatted)"
    }
}

/// One visit on a statement.
public struct SubPayVisit: Equatable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var siteID: UUID
    public var address: String
    public var arrival: Date
    public var departure: Date?
    public var depthInches: Double
    public var crewNames: [String]
    public var materials: String
    public var amount: Money
    /// Why this visit's pay is held (missing photos). Its amount is not counted as owed while held.
    public var heldReason: String?

    public init(id: UUID, siteID: UUID, address: String, arrival: Date, departure: Date?, depthInches: Double, crewNames: [String],
                materials: String, amount: Money, heldReason: String?) {
        self.id = id
        self.siteID = siteID
        self.address = address
        self.arrival = arrival
        self.departure = departure
        self.depthInches = depthInches
        self.crewNames = crewNames
        self.materials = materials
        self.amount = amount
        self.heldReason = heldReason
    }
}

/// What one storm earned the sub, and what was paid against it.
public struct SubStormPay: Equatable, Codable, Sendable, Identifiable {
    public var id: String { key }
    /// The storm name, or "day:2027-01-03" for visits outside a storm.
    public var key: String
    public var title: String
    public var start: Date
    public var end: Date
    public var visits: [SubPayVisit]
    public var items: [SubPayItem]
    public var owed: Money
    public var held: Money
    public var paid: Money
    public var balance: Money { owed - paid }
    public var isStorm: Bool { !key.hasPrefix("day:") }

    public init(key: String, title: String, start: Date, end: Date, visits: [SubPayVisit], items: [SubPayItem], owed: Money,
                held: Money, paid: Money) {
        self.key = key
        self.title = title
        self.start = start
        self.end = end
        self.visits = visits
        self.items = items
        self.owed = owed
        self.held = held
        self.paid = paid
    }
}

/// A subcontractor's statement for a period (or everything).
public struct SubStatement: Equatable, Codable, Sendable {
    public var memberID: UUID
    public var memberName: String
    public var company: String?
    public var terms: [String]
    public var from: Date?
    public var to: Date?
    public var storms: [SubStormPay]
    /// Payments dated in the period.
    public var payments: [SubPayment]
    public var owed: Money { storms.reduce(.zero) { $0 + $1.owed } }
    public var held: Money { storms.reduce(.zero) { $0 + $1.held } }
    public var paid: Money { storms.reduce(.zero) { $0 + $1.paid } }
    public var balance: Money { owed - paid }
    /// Owed across every storm minus every payment, whatever the period.
    public var balanceAllTime: Money
    /// Paid beyond what is owed (a credit for the next storm).
    public var unappliedCredit: Money

    public init(memberID: UUID, memberName: String, company: String?, terms: [String], from: Date?, to: Date?, storms: [SubStormPay],
                payments: [SubPayment], balanceAllTime: Money, unappliedCredit: Money) {
        self.memberID = memberID
        self.memberName = memberName
        self.company = company
        self.terms = terms
        self.from = from
        self.to = to
        self.storms = storms
        self.payments = payments
        self.balanceAllTime = balanceAllTime
        self.unappliedCredit = unappliedCredit
    }

    /// "Northside Plowing (Mike Dunn)" or the name.
    public var displayName: String {
        guard let company, !company.isEmpty, company.lowercased() != memberName.lowercased() else { return memberName }
        return "\(company) (\(memberName))"
    }
}

public enum SubStatements {
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "day:%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The pay for each visit and the storm's items. Visits must all be the sub's completed visits of one storm.
    static func stormPay(key: String, title: String, visits: [VisitRecord], terms: SubPayTerms, addresses: [UUID: String]) -> SubStormPay {
        let sorted = visits.sorted { $0.arrival != $1.arrival ? $0.arrival < $1.arrival : $0.id.uuidString < $1.id.uuidString }
        var lines: [SubPayVisit] = []
        var items: [String: SubPayItem] = [:]
        var order: [String] = []
        func add(_ key: String, label: String, quantity: Double, unit: String, rate: Money?, amount: Money) {
            if items[key] == nil { order.append(key); items[key] = SubPayItem(label: label, quantity: 0, unit: unit, rate: rate, amount: .zero) }
            items[key]!.quantity += quantity
            items[key]!.amount = items[key]!.amount + amount
        }
        var seenSites = Set<UUID>()
        var owed = Money.zero, held = Money.zero
        for v in sorted {
            let firstAtSite = seenSites.insert(v.siteID).inserted
            let hold = terms.requirePhotos && !(v.hasBeforePhoto && v.hasAfterPhoto) ? SubPay.photosHeldReason : nil
            var amount = Money.zero
            var visitItems: [(String, String, Double, String, Money?, Money)] = []
            for rule in terms.rules {
                switch rule {
                case .perPush(let r):
                    visitItems.append(("push", "Pushes", 1, "push", r, r))
                case .perLot(let r), .perVisit(let r):
                    if firstAtSite { visitItems.append(("property", "Properties", 1, "property", r, r)) }
                case .hourly(let r):
                    let h = v.durationHours
                    if h > 0 { visitItems.append(("hours", "Hours on site", h, "hr", r, SubPay.times(r, h))) }
                case .perInch(let tiers):
                    if let t = SubPayInchTier.tier(for: v.snowDepthInches, in: tiers) {
                        let label = "Depth pay (\(t.upToInches.map { "up to \(String(format: "%g", $0)) in" } ?? "deepest tier"))"
                        visitItems.append(("inch:\(t.upToInches.map { String($0) } ?? "max")", label, 1, "push", t.amount, t.amount))
                    }
                case .materials(let rates):
                    for m in v.billingMaterialEntries {
                        guard let rate = rates.first(where: { $0.type == m.type && $0.unit == m.unit }), rate.rate.cents > 0 else { continue }
                        visitItems.append(("mat:\(m.type.rawValue):\(m.unit.rawValue)", m.type.title, m.quantity, m.unit.short, rate.rate,
                                           SubPay.times(rate.rate, m.quantity)))
                    }
                case .percentOfJob, .perStorm:
                    break
                }
            }
            for it in visitItems { amount = amount + it.5 }
            if hold == nil {
                for it in visitItems { add(it.0, label: it.1, quantity: it.2, unit: it.3, rate: it.4, amount: it.5) }
                owed = owed + amount
            } else {
                held = held + amount
            }
            let mats = v.billingMaterialEntries.map { "\($0.type.title) \(MaterialFormat.amount($0.quantity, unit: $0.unit))" }.joined(separator: ", ")
            lines.append(SubPayVisit(id: v.id, siteID: v.siteID, address: addresses[v.siteID] ?? "Property", arrival: v.arrival, departure: v.departure,
                                     depthInches: v.snowDepthInches, crewNames: v.allCrewNames, materials: mats, amount: amount, heldReason: hold))
        }
        if !key.hasPrefix("day:"), sorted.contains(where: { _ in true }) {
            for rule in terms.rules {
                if case .perStorm(let r) = rule, r.cents > 0 {
                    add("storm", label: "Storm flat rate", quantity: 1, unit: "storm", rate: nil, amount: r)
                    owed = owed + r
                }
            }
        }
        let start = sorted.first?.arrival ?? Date(timeIntervalSince1970: 0)
        let end = sorted.map { $0.departure ?? $0.arrival }.max() ?? start
        return SubStormPay(key: key, title: title, start: start, end: end, visits: lines, items: order.compactMap { items[$0] },
                           owed: owed, held: held, paid: .zero)
    }

    /// Spreads payments over storms: a payment for a storm goes to it, the rest pays the oldest storms first.
    /// Returns the storms with `paid` filled in and whatever is left over (a credit).
    static func allocate(_ storms: [SubStormPay], payments: [SubPayment]) -> (storms: [SubStormPay], credit: Money) {
        var out = storms.sorted { $0.start != $1.start ? $0.start < $1.start : $0.key < $1.key }
        var loose = Money.zero
        for p in payments.sorted(by: { $0.paidAt != $1.paidAt ? $0.paidAt < $1.paidAt : $0.id.uuidString < $1.id.uuidString }) {
            if let name = p.stormName, let i = out.firstIndex(where: { $0.key == name }) {
                let room = max(out[i].owed.cents - out[i].paid.cents, 0)
                let used = min(room, p.amount.cents)
                out[i].paid = out[i].paid + Money(cents: used)
                loose = loose + Money(cents: p.amount.cents - used)
            } else {
                loose = loose + p.amount
            }
        }
        for i in out.indices where loose.cents > 0 {
            let room = max(out[i].owed.cents - out[i].paid.cents, 0)
            let used = min(room, loose.cents)
            out[i].paid = out[i].paid + Money(cents: used)
            loose = loose - Money(cents: used)
        }
        return (out, loose)
    }
}

extension AppData {
    /// Team members who are subcontractors, people switched off included (their history still counts).
    public var subcontractors: [TeamMember] { team.filter { $0.role == .subcontractor } }

    /// The completed visits a subcontractor's login logged (or, on older visits, logged under their name or company).
    public func subVisits(memberID: UUID) -> [VisitRecord] {
        guard let m = team.first(where: { $0.id == memberID }) else {
            return visitLog.entries.map(\.record).filter { $0.byMemberID == memberID && $0.status == .completed }
        }
        let names = Set([m.name, m.company ?? ""].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        return visitLog.entries.map(\.record).filter { v in
            guard v.status == .completed else { return false }
            if let by = v.byMemberID { return by == memberID }
            return names.contains(v.crewMemberName.trimmingCharacters(in: .whitespaces).lowercased())
        }
    }

    /// Every storm the sub worked, with pay and payments applied (all time).
    public func subStormPays(memberID: UUID, calendar: Calendar = .current) -> (storms: [SubStormPay], credit: Money) {
        let terms = team.first { $0.id == memberID }?.subPayTerms ?? SubPayTerms()
        let addresses = Dictionary(sites.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
        var groups: [String: [VisitRecord]] = [:]
        for v in subVisits(memberID: memberID) {
            let name = v.stormID.trimmingCharacters(in: .whitespacesAndNewlines)
            groups[name.isEmpty ? SubStatements.dayKey(v.arrival, calendar: calendar) : name, default: []].append(v)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "MMM d, yyyy"
        let storms = groups.map { key, visits -> SubStormPay in
            let title: String
            if key.hasPrefix("day:") {
                title = "Visits on \(f.string(from: visits.map(\.arrival).min() ?? Date()))"
            } else {
                title = "Storm \(key)"
            }
            return SubStatements.stormPay(key: key, title: title, visits: visits, terms: terms, addresses: addresses)
        }
        return SubStatements.allocate(storms, payments: subPayments.filter { $0.memberID == memberID })
    }

    /// The statement for storms that started in `interval` (nil: every storm), newest first.
    public func subStatement(memberID: UUID, interval: DateInterval? = nil, calendar: Calendar = .current) -> SubStatement? {
        guard let m = team.first(where: { $0.id == memberID }) else { return nil }
        let all = subStormPays(memberID: memberID, calendar: calendar)
        let inPeriod = all.storms.filter { s in interval.map { s.start >= $0.start && s.start < $0.end } ?? true }
        let payments = subPayments.filter { p in p.memberID == memberID && (interval.map { p.paidAt >= $0.start && p.paidAt < $0.end } ?? true) }
        let owedAll = all.storms.reduce(Money.zero) { $0 + $1.owed }
        let paidAll = subPayments.filter { $0.memberID == memberID }.reduce(Money.zero) { $0 + $1.amount }
        return SubStatement(memberID: m.id, memberName: m.name, company: m.company, terms: (m.subPayTerms ?? SubPayTerms()).summaryLines,
                            from: interval?.start, to: interval?.end, storms: inPeriod.sorted { $0.start > $1.start },
                            payments: payments.sorted { $0.paidAt > $1.paidAt }, balanceAllTime: owedAll - paidAll, unappliedCredit: all.credit)
    }

    /// Who may set sub pay, see statements and mark them paid: the owner, and people who see revenue or manage the team.
    public var canManageSubPay: Bool { isOwnerSession || ((can(.viewRevenue) || can(.manageTeam)) && !isSubcontractorSession) }

    public mutating func setSubPayTerms(_ terms: SubPayTerms?, forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw SubPayError.notFound }
        guard team[i].role == .subcontractor else { throw SubPayError.notSubcontractor }
        team[i].subPayTerms = terms
    }

    /// Records a payment to a sub. With a storm, it goes to that storm first.
    @discardableResult
    public mutating func recordSubPayment(memberID: UUID, amount: Money, paidAt: Date, method: String = "", note: String = "",
                                          stormName: String? = nil, by: String, now: Date) throws -> SubPayment {
        guard team.contains(where: { $0.id == memberID && $0.role == .subcontractor }) else { throw SubPayError.notSubcontractor }
        guard amount.cents > 0 else { throw SubPayError.amountMustBePositive }
        let p = SubPayment(memberID: memberID, amount: amount, paidAt: paidAt, method: String(method.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                           note: String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)), stormName: stormName,
                           recordedBy: by, recordedAt: now)
        subPayments.append(p)
        let who = team.first { $0.id == memberID }?.name ?? "Subcontractor"
        let actor = AuditActor.current(self)
        appendAudit([AuditEntry(at: now, actorMemberID: actor.memberID, actorName: actor.name, entityKind: .subPayment, entityID: p.id,
                                entityLabel: "Pay to \(who)", action: .created, field: "amount", newValue: amount.formatted,
                                reason: stormName.map { "Paid for storm \($0)" } ?? "Payment")])
        return p
    }
}

// MARK: - Export

public enum SubStatementExport {
    private static func esc(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\"", with: "\"\"")
        return t.contains(",") || t.contains("\"") || t.contains("\n") ? "\"\(t)\"" : t
    }
    private static func money(_ m: Money) -> String {
        let sign = m.cents < 0 ? "-" : ""
        return "\(sign)\(abs(m.cents) / 100).\(String(format: "%02d", abs(m.cents) % 100))"
    }

    /// One row per visit, then the storm's items, then payments, for a spreadsheet or the sub's bookkeeper.
    public static func csv(_ s: SubStatement, calendar: Calendar = .current) -> String {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.calendar = calendar; d.timeZone = calendar.timeZone
        d.dateFormat = "yyyy-MM-dd HH:mm"
        var rows = ["Subcontractor,Storm,Type,Date,Property,Depth (in),Detail,Amount,Held"]
        for storm in s.storms.sorted(by: { $0.start < $1.start }) {
            for v in storm.visits {
                rows.append([s.displayName, storm.title, "Visit", d.string(from: v.arrival), v.address, String(format: "%g", v.depthInches),
                             v.materials, money(v.amount), v.heldReason ?? ""].map(esc).joined(separator: ","))
            }
            for it in storm.items {
                rows.append([s.displayName, storm.title, "Item", "", "", "", "\(it.label) \(it.detail)".trimmingCharacters(in: .whitespaces),
                             money(it.amount), ""].map(esc).joined(separator: ","))
            }
            rows.append([s.displayName, storm.title, "Storm total", "", "", "", "Owed \(money(storm.owed)) / Paid \(money(storm.paid))",
                         money(storm.balance), storm.held.cents > 0 ? "Held \(money(storm.held))" : ""].map(esc).joined(separator: ","))
        }
        for p in s.payments.sorted(by: { $0.paidAt < $1.paidAt }) {
            rows.append([s.displayName, p.stormName ?? "", "Payment", d.string(from: p.paidAt), "", "", [p.method, p.note].filter { !$0.isEmpty }.joined(separator: " - "),
                         money(Money(cents: -p.amount.cents)), ""].map(esc).joined(separator: ","))
        }
        rows.append([s.displayName, "", "Totals", "", "", "", "Owed \(money(s.owed)) / Paid \(money(s.paid))", money(s.balance), ""].map(esc).joined(separator: ","))
        return rows.joined(separator: "\n") + "\n"
    }

    /// The statement as a PDF (TablePDF.swift).
    public static func pdf(_ s: SubStatement, company: String, now: Date, calendar: Calendar = .current) -> Data {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.calendar = calendar; d.timeZone = calendar.timeZone
        d.dateFormat = "MMM d, h:mm a"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.calendar = calendar; day.timeZone = calendar.timeZone
        day.dateFormat = "MMM d, yyyy"
        var doc = TablePDF.Document(title: "Subcontractor pay statement", subtitle: company.isEmpty ? "" : company)
        var facts = ["Subcontractor: \(s.displayName)"]
        if let from = s.from, let to = s.to { facts.append("Period: \(day.string(from: from)) to \(day.string(from: to.addingTimeInterval(-1)))") }
        facts.append("Owed \(s.owed.formatted) · Paid \(s.paid.formatted) · Balance \(s.balance.formatted)")
        if s.held.cents > 0 { facts.append("Held for missing photos: \(s.held.formatted)") }
        facts.append("Balance across all storms: \(s.balanceAllTime.formatted)")
        facts.append("Made \(day.string(from: now)). Amounts are what is owed to the subcontractor, not what clients are billed.")
        doc.paragraphs(facts)
        if !s.terms.isEmpty { doc.heading("Pay terms"); doc.paragraphs(s.terms) }
        for storm in s.storms.sorted(by: { $0.start < $1.start }) {
            doc.heading("\(storm.title): owed \(storm.owed.formatted), paid \(storm.paid.formatted), balance \(storm.balance.formatted)")
            doc.table(columns: [.init("Arrived", 92), .init("Property", 200), .init("Depth", 44, right: true), .init("Notes", 112), .init("Amount", 56, right: true)],
                      rows: storm.visits.map { v in
                          [d.string(from: v.arrival), v.address, String(format: "%g in", v.depthInches),
                           v.heldReason != nil ? "Held: photos" : v.materials, v.amount.formatted]
                      })
            if !storm.items.isEmpty {
                doc.table(columns: [.init("Item", 300), .init("Detail", 148), .init("Amount", 56, right: true)],
                          rows: storm.items.map { [$0.label, $0.detail, $0.amount.formatted] })
            }
        }
        if !s.payments.isEmpty {
            doc.heading("Payments")
            doc.table(columns: [.init("Paid", 92), .init("For", 150), .init("How", 206), .init("Amount", 56, right: true)],
                      rows: s.payments.map { [day.string(from: $0.paidAt), $0.stormName.map { "Storm \($0)" } ?? "Oldest first", [$0.method, $0.note].filter { !$0.isEmpty }.joined(separator: " - "), $0.amount.formatted] })
        }
        return doc.render()
    }
}

/// Amounts typed on the pay screen: "45", "45.50", "$0.12", "1,200". Nil for empty, negative or silly values.
public enum SubPayText {
    public static func money(_ text: String) -> Money? {
        let t = text.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, let v = Double(t), v.isFinite, v > 0, v <= 100_000 else { return nil }
        return Money(cents: Int((v * 100).rounded()))
    }

    /// The amount as it is typed back into the field: "45", "45.50", "0.12".
    public static func typed(_ m: Money?) -> String {
        guard let m, m.cents > 0 else { return "" }
        return m.cents % 100 == 0 ? String(m.cents / 100) : String(format: "%d.%02d", m.cents / 100, m.cents % 100)
    }

    /// Inches typed for a depth tier: "4", "6.5". Nil for empty or out of range.
    public static func inches(_ text: String) -> Double? {
        guard let v = Double(text.trimmingCharacters(in: .whitespaces)), v.isFinite, v > 0, v <= 120 else { return nil }
        return v
    }
}
