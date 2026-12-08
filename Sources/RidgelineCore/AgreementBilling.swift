import Foundation

// Contract-aware billing for multi-line agreements (Agreements.swift): per push, per event, per inch tiers, hourly,
// materials, the property's service prices and per-storm extras, with the second-pass rule, the trigger depth and the
// seasonal dollar cap. Seasonal lines are never billed per storm: the payment schedule bills them (Installments.swift).
// It also works out the review flags the office sees before sending (below trigger, second pass, cap reached, missing
// proof). Pure logic, tested on Linux.

/// Something the office should check on a draft before sending it.
public enum BillingFlagKind: String, Codable, CaseIterable, Sendable {
    /// The deepest snow recorded is under the contract's trigger, so storm charges were left off.
    case belowTrigger
    /// The crew went back more than once in the storm.
    case secondPass
    /// The seasonal dollar cap is reached: storm charges were reduced or left off.
    case capReached
    /// The visit is missing an after photo, a check-out time or a GPS point.
    case missingProof
    /// No snow depth was recorded, so the trigger and depth tiers could not be checked.
    case noDepth
    /// The recorded depth and the National Weather Service grid estimate are far apart (phase 5). Billing still uses
    /// the recorded depth; the flag asks the office to look.
    case weatherDisagrees

    public var title: String {
        switch self {
        case .belowTrigger: return "Below trigger"
        case .secondPass: return "Second pass"
        case .capReached: return "Cap reached"
        case .missingProof: return "Missing proof"
        case .noDepth: return "No depth"
        case .weatherDisagrees: return "Weather differs"
        }
    }

    public var symbol: String {
        switch self {
        case .belowTrigger: return "arrow.down.to.line"
        case .secondPass: return "arrow.triangle.2.circlepath"
        case .capReached: return "gauge.with.dots.needle.100percent"
        case .missingProof: return "camera.badge.ellipsis"
        case .noDepth: return "ruler"
        case .weatherDisagrees: return "cloud.snow"
        }
    }
}

public struct BillingFlag: Equatable, Hashable, Sendable {
    public let kind: BillingFlagKind
    public let stormID: String?
    public let detail: String

    public init(kind: BillingFlagKind, stormID: String?, detail: String) {
        self.kind = kind
        self.stormID = stormID
        self.detail = detail
    }
}

/// What the billing needs to know besides the visits.
public struct AgreementBillingContext: Equatable, Sendable {
    /// Pushes billed on earlier invoices this season (for lines with included pushes).
    public var alreadyUsedPushes: Int
    /// Storm charges already billed this season that count toward the seasonal cap.
    public var billedTowardCap: Money
    /// Service name (lowercased, trimmed) to price, for property-service lines.
    public var servicePrices: [String: Money]

    public init(alreadyUsedPushes: Int = 0, billedTowardCap: Money = .zero, servicePrices: [String: Money] = [:]) {
        self.alreadyUsedPushes = max(alreadyUsedPushes, 0)
        self.billedTowardCap = billedTowardCap
        self.servicePrices = servicePrices
    }
}

public enum BillingFlags {
    /// Flags for each storm of these visits: trigger, second pass, missing proof and missing depth. `checksDepth` is
    /// true when the contract bills by storm (per push, event or inch), so the depth matters.
    public static func review(visits: [Visit], triggerInches: Double?, checksDepth: Bool, secondPassText: String? = nil) -> [BillingFlag] {
        var out: [BillingFlag] = []
        for storm in AgreementBilling.groupByStorm(visits.filter { $0.status == .completed }.sorted { $0.date < $1.date }) {
            let depth = storm.visits.map(\.snowDepthInches).max() ?? 0
            if checksDepth {
                if depth <= 0 {
                    out.append(BillingFlag(kind: .noDepth, stormID: storm.id, detail: "No snow depth was recorded for storm \(storm.id)."))
                } else if let t = triggerInches, t > 0, depth < t {
                    out.append(BillingFlag(kind: .belowTrigger, stormID: storm.id,
                                           detail: "\(AgreementBilling.trim(depth)) in recorded, trigger is \(AgreementBilling.trim(t)) in."))
                }
            }
            if storm.visits.count > 1 {
                let rule = secondPassText.map { " \($0)" } ?? ""
                out.append(BillingFlag(kind: .secondPass, stormID: storm.id, detail: "\(storm.visits.count) trips in storm \(storm.id).\(rule)"))
            }
            let gaps = Array(Set(storm.visits.flatMap(\.proofGaps))).sorted()
            if !gaps.isEmpty {
                out.append(BillingFlag(kind: .missingProof, stormID: storm.id, detail: gaps.joined(separator: ", ")))
            }
        }
        return out
    }
}

public enum AgreementBilling {
    struct StormGroup { let id: String; let visits: [Visit] }

    static func groupByStorm(_ visits: [Visit]) -> [StormGroup] {
        var order: [String] = []
        var map: [String: [Visit]] = [:]
        for v in visits {
            if map[v.stormID] == nil { order.append(v.stormID) }
            map[v.stormID, default: []].append(v)
        }
        return order.map { StormGroup(id: $0, visits: map[$0] ?? []) }
    }

    static func trim(_ d: Double) -> String { MaterialFormat.number(d) }

    /// An entry's amount in another unit: bags to pounds with the bag weight, tons to pounds, and back. Nil when the
    /// units do not fit (gallons and pounds).
    public static func quantity(_ e: VisitMaterialEntry, in unit: MaterialUnit) -> Double? {
        if e.unit == unit { return e.quantity }
        if unit == .gallons || e.unit == .gallons { return nil }
        guard let pounds = e.baseAmount else { return nil }
        switch unit {
        case .pounds: return pounds
        case .tons: return pounds / 2000
        case .bags: return pounds / (e.bagPounds ?? VisitMaterialEntry.defaultBagPounds)
        case .gallons: return nil
        }
    }

    static func matches(_ e: VisitMaterialEntry, _ line: AgreementLine) -> Bool {
        guard e.type != MaterialType.none, e.quantity > 0 else { return false }
        return line.materialType == nil || line.materialType == e.type
    }

    static func cents(_ price: Money, times qty: Double) -> Money {
        guard qty.isFinite, qty > 0 else { return .zero }
        return Money(cents: Int((Double(price.cents) * qty).rounded()))
    }

    /// Bills the storms of these visits (one site, any order) under the agreement. Skipped visits are never billed.
    public static func bill(_ terms: AgreementTerms, visits: [Visit], context: AgreementBillingContext = AgreementBillingContext()) -> BillingResult {
        let sorted = visits.sorted { $0.date < $1.date }
        let completed = sorted.filter { $0.status == .completed }
        let skipped = sorted.count - completed.count
        let active = terms.activeLines
        let hasSnowLines = active.contains { $0.kind.isSnowEvent }
        let trigger = terms.triggerInches.flatMap { $0 > 0 ? $0 : nil }

        var lines: [InvoiceLine] = []
        var flags: [BillingFlag] = BillingFlags.review(visits: completed, triggerInches: trigger, checksDepth: hasSnowLines,
                                                       secondPassText: hasSnowLines ? terms.secondPass.text : nil)
        var pushesUsed = context.alreadyUsedPushes
        var capLeft: Int? = terms.seasonalCap.map { max($0.cents - max(context.billedTowardCap.cents, 0), 0) }
        var capReached = false

        func isCapped(_ kind: InvoiceLineKind) -> Bool {
            switch kind {
            case .materials: return terms.capIncludesMaterials
            case .storm, .secondPass, .hourly, .services, .extra: return true
            case .deposit, .installment, .cardFee: return false
            }
        }

        for storm in groupByStorm(completed) {
            let n = storm.visits.count
            let extra = max(n - 1, 0)
            let depth = storm.visits.map(\.snowDepthInches).max() ?? 0
            let belowTrigger = trigger.map { depth > 0 && depth < $0 } ?? false
            let stormPushes = (hasSnowLines && !belowTrigger) ? (terms.secondPass == .extraPush ? n : 1) : 0
            var stormFlaggedCap = false

            func add(_ line: InvoiceLine) {
                guard line.amount.cents > 0 else { return }
                guard let kind = line.kind, isCapped(kind), let left = capLeft else { lines.append(line); return }
                if left <= 0 || line.amount.cents > left {
                    capReached = true
                    if !stormFlaggedCap {
                        stormFlaggedCap = true
                        flags.append(BillingFlag(kind: .capReached, stormID: storm.id,
                                                 detail: "The seasonal cap of \(terms.seasonalCap?.formatted ?? "") is reached."))
                    }
                    if left > 0 {
                        lines.append(InvoiceLine(description: line.description + " (seasonal cap reached)", stormID: line.stormID,
                                                 amount: Money(cents: left), taxable: line.taxable, kind: line.kind))
                        capLeft = 0
                    }
                    return
                }
                capLeft = left - line.amount.cents
                lines.append(line)
            }

            /// Return trips at the storm price: as more pushes, included, or a percent of it.
            func secondPasses(title: String, price: Money, taxable: Bool) {
                guard extra > 0 else { return }
                switch terms.secondPass {
                case .extraPush:
                    add(InvoiceLine(description: "\(title), storm \(storm.id): \(extra) return trip\(extra == 1 ? "" : "s") x \(price.formatted)",
                                    stormID: storm.id, amount: price * extra, taxable: taxable, kind: .secondPass))
                case .included:
                    break
                case .percent(let p):
                    let each = price.percent(p)
                    add(InvoiceLine(description: "\(title), storm \(storm.id): \(extra) return trip\(extra == 1 ? "" : "s") x \(each.formatted) (\(p)%)",
                                    stormID: storm.id, amount: each * extra, taxable: taxable, kind: .secondPass))
                }
            }

            for line in active {
                let title = line.displayTitle
                switch line.kind {
                case .seasonal:
                    continue
                case .perPush:
                    guard !belowTrigger else { continue }
                    // The first push of the storm. With "extra push" the return trips are pushes too, counted the same way.
                    let firstPushes = 1
                    let before = pushesUsed
                    let billableFirst = max(0, before + firstPushes - max(line.includedPushes, before))
                    if billableFirst > 0 {
                        add(InvoiceLine(description: "\(title), storm \(storm.id): 1 push x \(line.amount.formatted)",
                                        stormID: storm.id, amount: line.amount, taxable: line.taxable, kind: .storm))
                    }
                    if terms.secondPass == .extraPush, extra > 0 {
                        let start = before + firstPushes
                        let billableExtra = max(0, start + extra - max(line.includedPushes, start))
                        if billableExtra > 0 {
                            add(InvoiceLine(description: "\(title), storm \(storm.id): \(billableExtra) return trip\(billableExtra == 1 ? "" : "s") x \(line.amount.formatted)",
                                            stormID: storm.id, amount: line.amount * billableExtra, taxable: line.taxable, kind: .secondPass))
                        }
                    } else if billableFirst > 0 {
                        secondPasses(title: title, price: line.amount, taxable: line.taxable)
                    }
                case .perEvent:
                    guard !belowTrigger else { continue }
                    add(InvoiceLine(description: "\(title), storm \(storm.id)", stormID: storm.id, amount: line.amount, taxable: line.taxable, kind: .storm))
                case .perInch:
                    guard !belowTrigger else { continue }
                    let ordered = line.tiers.sorted { $0.minInches < $1.minInches }
                    guard depth > 0, let tier = ordered.last(where: { depth >= $0.minInches }) else {
                        if depth > 0, !flags.contains(where: { $0.kind == .belowTrigger && $0.stormID == storm.id }) {
                            flags.append(BillingFlag(kind: .belowTrigger, stormID: storm.id,
                                                     detail: "\(trim(depth)) in recorded is under the first depth tier."))
                        }
                        continue
                    }
                    add(InvoiceLine(description: "\(title), storm \(storm.id): \(trim(depth)) in", stormID: storm.id, amount: tier.rate,
                                    taxable: line.taxable, kind: .storm))
                    secondPasses(title: title, price: tier.rate, taxable: line.taxable)
                case .hourly:
                    let hours = storm.visits.reduce(0) { $0 + $1.hours }
                    add(InvoiceLine(description: "\(title), storm \(storm.id): \(trim((hours * 100).rounded() / 100)) h x \(line.amount.formatted)",
                                    stormID: storm.id, amount: cents(line.amount, times: hours), taxable: line.taxable, kind: .hourly))
                case .materials:
                    switch line.materialPricing {
                    case .perUnit:
                        let unit = line.materialUnit ?? line.materialType?.unit ?? .pounds
                        let qty = storm.visits.flatMap(\.materialEntries).filter { matches($0, line) }.compactMap { quantity($0, in: unit) }.reduce(0, +)
                        let rounded = (qty * 100).rounded() / 100
                        add(InvoiceLine(description: "\(title), storm \(storm.id): \(MaterialFormat.amount(rounded, unit: unit)) x \(line.amount.formatted)",
                                        stormID: storm.id, amount: cents(line.amount, times: rounded), taxable: line.taxable, kind: .materials))
                    case .perVisit:
                        let count = storm.visits.filter { v in v.materialEntries.contains { matches($0, line) } }.count
                        add(InvoiceLine(description: "\(title), storm \(storm.id): \(count) visit\(count == 1 ? "" : "s") x \(line.amount.formatted)",
                                        stormID: storm.id, amount: line.amount * count, taxable: line.taxable, kind: .materials))
                    case .costPlus:
                        let cost = storm.visits.reduce(Money.zero) { $0 + $1.materials }
                        add(InvoiceLine(description: "\(title), storm \(storm.id)\(line.markupPercent > 0 ? " (cost plus \(line.markupPercent)%)" : "")",
                                        stormID: storm.id, amount: cost.percent(100 + line.markupPercent), taxable: line.taxable, kind: .materials))
                    }
                case .propertyServices:
                    var order: [String] = []
                    var counts: [String: (name: String, count: Int)] = [:]
                    for name in storm.visits.flatMap(\.servicesDone) {
                        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard !key.isEmpty, context.servicePrices[key] != nil else { continue }
                        if counts[key] == nil { order.append(key); counts[key] = (name.trimmingCharacters(in: .whitespacesAndNewlines), 0) }
                        counts[key]!.count += 1
                    }
                    for key in order {
                        guard let c = counts[key], let price = context.servicePrices[key] else { continue }
                        let qty = c.count == 1 ? "" : " x \(c.count)"
                        add(InvoiceLine(description: "\(c.name)\(qty), storm \(storm.id)", stormID: storm.id, amount: price * c.count,
                                        taxable: line.taxable, kind: .services))
                    }
                case .extra:
                    guard line.perStorm else { continue }
                    add(InvoiceLine(description: "\(title), storm \(storm.id)", stormID: storm.id, amount: cents(line.amount, times: line.quantity),
                                    taxable: line.taxable, kind: .extra))
                }
            }
            pushesUsed += stormPushes
        }
        if let left = capLeft, left == 0, terms.seasonalCap != nil, !completed.isEmpty { capReached = true }
        return BillingResult(lines: lines, pushesUsed: pushesUsed, capReached: capReached, skippedVisitCount: skipped, flags: flags)
    }
}

extension SnowContract {
    /// Bills these visits under this contract: the agreement when there is one, else the old single terms (unchanged),
    /// with review flags either way. `siteTrigger` is only used for the flags of an older contract.
    public func bill(visits: [Visit], includeSeasonalBase: Bool = false, context: AgreementBillingContext = AgreementBillingContext(),
                     siteTrigger: Double? = nil) -> BillingResult {
        if let agreement { return AgreementBilling.bill(agreement, visits: visits, context: context) }
        var r = SnowBilling.bill(terms: terms, visits: visits, includeSeasonalBase: includeSeasonalBase, alreadyUsedPushes: context.alreadyUsedPushes)
        let checksDepth: Bool
        switch terms {
        case .seasonal, .timeAndMaterials: checksDepth = false
        default: checksDepth = true
        }
        var flags = BillingFlags.review(visits: visits, triggerInches: siteTrigger, checksDepth: checksDepth)
        if r.capReached, case .hybrid(_, let included, _, _) = terms, r.lines.contains(where: { $0.stormID != nil }) {
            flags.append(BillingFlag(kind: .capReached, stormID: nil, detail: "The \(included) included pushes are used up: pushes are billed as overage."))
        }
        r.flags = flags
        return r
    }
}

extension AppData {
    /// Service name (lowercased) to price at a property: the price list, then the property's own prices on top.
    public func servicePriceMap(forSite siteID: UUID?) -> [String: Money] {
        var out: [String: Money] = [:]
        for s in priceList { out[s.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = s.price }
        if let siteID, let site = sites.first(where: { $0.id == siteID }) {
            for s in site.services {
                guard let p = s.price else { continue }
                out[s.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = p
            }
        }
        return out
    }

    /// The price list as it applies at one property: a service the property has its own price for shows that price
    /// (same id, so picks still work), and the property's priced services not on the list come after. Without a site, the price list.
    public func priceList(forSite siteID: UUID?) -> [ServicePrice] {
        guard let siteID, let site = sites.first(where: { $0.id == siteID }) else { return priceList }
        var list = priceList
        var own: [String: PropertyServiceItem] = [:]
        for s in site.services where s.price != nil { own[s.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] = s }
        var used = Set<String>()
        for i in list.indices {
            let key = list[i].name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let s = own[key], let p = s.price { list[i].price = p; used.insert(key) }
        }
        for s in site.services {
            let key = s.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let p = s.price, !key.isEmpty, !used.contains(key) else { continue }
            used.insert(key)
            list.append(ServicePrice(id: s.id, name: s.name, price: p))
        }
        return list
    }

    /// Storm charges this contract already billed that count toward its seasonal cap (void invoices excluded).
    public func billedTowardCap(_ contract: SnowContract, excludingInvoice: UUID? = nil) -> Money {
        guard let a = contract.agreement else { return .zero }
        var total = 0
        for inv in invoices where !inv.isVoid && inv.id != excludingInvoice && inv.agreementRef?.contractID == contract.id {
            for line in inv.lines where line.stormID != nil && !line.isLateFee {
                switch line.kind {
                case .materials?: if a.capIncludesMaterials { total += line.amount.cents }
                case .cardFee?, .deposit?, .installment?: break
                default: total += line.amount.cents
                }
            }
        }
        return Money(cents: total)
    }

    /// The billing context for a contract: pushes before, cap used and the property's prices.
    func billingContext(_ contract: SnowContract, pushesBefore: Int, excludingInvoice: UUID? = nil) -> AgreementBillingContext {
        AgreementBillingContext(alreadyUsedPushes: pushesBefore, billedTowardCap: billedTowardCap(contract, excludingInvoice: excludingInvoice),
                                servicePrices: servicePriceMap(forSite: contract.siteID))
    }

    /// What is still unbilled at a site under its contract, so a storm is never billed twice (InvoicePlanner rules).
    /// Older contracts give exactly what they gave before; agreements add the second pass, trigger, cap and materials.
    public func contractNextBilling(_ contract: SnowContract, includeSeasonalBase: Bool = true) -> InvoicePlanner.NextBilling {
        let visits = billingVisits(forSite: contract.siteID)
        let existing = invoices.filter { $0.siteID == contract.siteID }
        let trigger = sites.first { $0.id == contract.siteID }?.triggerInches
        guard contract.agreement != nil else {
            let next = InvoicePlanner.nextBilling(terms: contract.terms, visits: visits, existing: existing, includeSeasonalBase: includeSeasonalBase)
            var r = next.result
            let fresh = InvoicePlanner.freshVisits(visits, existing: existing)
            r.flags = contract.bill(visits: fresh, siteTrigger: trigger).flags
            if r.capReached, case .hybrid(_, let included, _, _) = contract.terms, r.lines.contains(where: { $0.stormID != nil }) {
                r.flags.append(BillingFlag(kind: .capReached, stormID: nil, detail: "The \(included) included pushes are used up: pushes are billed as overage."))
            }
            return InvoicePlanner.NextBilling(result: r, heldBack: next.heldBack)
        }
        let invoiced = InvoicePlanner.invoicedStorms(existing)
        let earlier = visits.filter { invoiced[$0.stormID] != nil }
        let fresh = visits.filter { invoiced[$0.stormID] == nil }
        let earlierPushes = contract.bill(visits: earlier).pushesUsed
        let result = contract.bill(visits: fresh, context: billingContext(contract, pushesBefore: earlierPushes))
        let held = earlier.filter { v in
            if case .completed = v.status, let issued = invoiced[v.stormID] { return v.date > issued }
            return false
        }
        return InvoicePlanner.NextBilling(result: result, heldBack: held)
    }

    /// One storm at a site under its contract, counting the pushes and cap of the rest of the season.
    /// `excludingInvoice`: a draft being brought up to date does not count toward the cap against itself.
    public func contractStormBilling(_ contract: SnowContract, stormID: String, excludingInvoice: UUID? = nil) -> BillingResult {
        let all = billingVisits(forSite: contract.siteID)
        let trigger = sites.first { $0.id == contract.siteID }?.triggerInches
        let usedBefore = contract.bill(visits: all.filter { $0.stormID != stormID }).pushesUsed
        return contract.bill(visits: all.filter { $0.stormID == stormID },
                             context: billingContext(contract, pushesBefore: usedBefore, excludingInvoice: excludingInvoice), siteTrigger: trigger)
    }

    /// A draft invoice from a contract's billing, linked to the agreement when there is one.
    public func contractInvoice(_ result: BillingResult, contract: SnowContract, customerID: UUID, now: Date) -> Invoice {
        let number = InvoiceNumbering.next(existing: invoices.map(\.number))
        var invoice = Invoice.fromBilling(result, number: number, customerID: customerID, siteID: contract.siteID, issueDate: now, netDays: profile.netDays)
        if contract.agreement != nil { invoice.agreementRef = InvoiceAgreementRef(contractID: contract.id) }
        return invoice
    }
}
