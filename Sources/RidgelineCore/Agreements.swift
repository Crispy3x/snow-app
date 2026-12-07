import Foundation

// Multi-line quotes and agreements (Ridgeline Ops Pro, phase 4). One quote can combine a seasonal price, per-push,
// per-event, tiered per-inch, hourly, materials, the property's own service prices and extras, some of them optional
// for the customer to tick. It carries the billing rules (second pass, trigger depth, seasonal cap) and the payment
// schedule (deposit and seasonal installments). When the customer accepts, the same terms become the contract.
//
// Old quotes and contracts keep their single `ContractTerms` and bill exactly as before (SnowBilling.swift). A quote
// made here also stores a matching `ContractTerms` (`AgreementTerms.primaryTerms`) so older screens and older app
// versions still read a sensible summary.

/// What one line of an agreement charges for.
public enum AgreementLineKind: String, Codable, CaseIterable, Sendable {
    /// One season price, paid by the payment schedule (deposit and installments). Never billed per storm.
    case seasonal
    /// A price per push. Return trips in the same storm follow the second-pass rule.
    case perPush
    /// A flat price per storm event with completed service, however many trips.
    case perEvent
    /// A price by snow depth: the storm is billed at the highest tier its deepest visit reached.
    case perInch
    /// An hourly rate for time on site.
    case hourly
    /// Salt and other materials: per unit spread, a flat amount per visit with materials, or cost plus a markup.
    case materials
    /// The services done at each visit, at this property's own prices (or the price list).
    case propertyServices
    /// An extra: once (added to the season schedule) or per storm.
    case extra

    public var title: String {
        switch self {
        case .seasonal: return "Seasonal"
        case .perPush: return "Per push"
        case .perEvent: return "Per event"
        case .perInch: return "Per inch (tiers)"
        case .hourly: return "Hourly"
        case .materials: return "Materials"
        case .propertyServices: return "Property services"
        case .extra: return "Extra"
        }
    }

    /// Charged by storm (per push, event, depth). These need the trigger depth and are skipped below it.
    public var isSnowEvent: Bool { self == .perPush || self == .perEvent || self == .perInch }

    // A kind added by a newer version reads as an extra instead of failing the whole quote.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgreementLineKind(rawValue: raw) ?? .extra
    }
}

/// How a materials line is priced.
public enum AgreementMaterialPricing: String, Codable, CaseIterable, Sendable {
    /// `amount` for each unit spread (per pound, bag, ton or gallon).
    case perUnit
    /// `amount` once for each visit where this material was spread.
    case perVisit
    /// What the material cost (salt cost per pound in Settings) plus `markupPercent`.
    case costPlus

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgreementMaterialPricing(rawValue: raw) ?? .perUnit
    }
}

/// One priced line of a quote or agreement.
public struct AgreementLine: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var kind: AgreementLineKind
    /// What the customer reads, for example "Driveway plowing" or "Roof rake after big storms".
    public var title: String
    /// The price: season total, rate per push or event, hourly rate, price per unit or per visit, or an extra's price.
    public var amount: Money
    /// Per inch: the depth tiers.
    public var tiers: [DepthTier]
    /// Per push: pushes covered by the seasonal price before each push is charged (the old "seasonal plus overage").
    public var includedPushes: Int
    /// Materials: which material this line prices. Nil: any material.
    public var materialType: MaterialType?
    /// Materials priced per unit: the unit the price is for.
    public var materialUnit: MaterialUnit?
    public var materialPricing: AgreementMaterialPricing
    /// Materials at cost plus: the markup, for example 15 for +15%.
    public var markupPercent: Int
    /// Extras: how many (an extra once is amount x quantity).
    public var quantity: Double
    /// Extras: charged for every storm with completed service instead of once.
    public var perStorm: Bool
    /// The customer chooses whether to take it.
    public var isOptional: Bool
    /// For an optional line: ticked. Before signing it is the suggested choice; after signing, the customer's choice.
    public var isSelected: Bool
    public var taxable: Bool
    public var notes: String

    public init(id: UUID = UUID(), kind: AgreementLineKind, title: String = "", amount: Money = .zero, tiers: [DepthTier] = [],
                includedPushes: Int = 0, materialType: MaterialType? = nil, materialUnit: MaterialUnit? = nil,
                materialPricing: AgreementMaterialPricing = .perUnit, markupPercent: Int = 0, quantity: Double = 1,
                perStorm: Bool = false, isOptional: Bool = false, isSelected: Bool = true, taxable: Bool = true, notes: String = "") {
        self.id = id
        self.kind = kind
        self.title = title
        self.amount = Money(cents: max(amount.cents, 0))
        self.tiers = tiers
        self.includedPushes = max(includedPushes, 0)
        self.materialType = materialType
        self.materialUnit = materialUnit
        self.materialPricing = materialPricing
        self.markupPercent = min(max(markupPercent, 0), 500)
        self.quantity = quantity.isFinite ? min(max(quantity, 0), 10_000) : 1
        self.perStorm = perStorm
        self.isOptional = isOptional
        self.isSelected = isSelected
        self.taxable = taxable
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, amount, tiers, includedPushes, materialType, materialUnit, materialPricing, markupPercent
        case quantity, perStorm, isOptional, isSelected, taxable, notes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decodeIfPresent(AgreementLineKind.self, forKey: .kind) ?? .extra
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        amount = try c.decodeIfPresent(Money.self, forKey: .amount) ?? .zero
        tiers = (try? c.decodeIfPresent([DepthTier].self, forKey: .tiers)) ?? []
        includedPushes = try c.decodeIfPresent(Int.self, forKey: .includedPushes) ?? 0
        materialType = try? c.decodeIfPresent(MaterialType.self, forKey: .materialType)
        materialUnit = try? c.decodeIfPresent(MaterialUnit.self, forKey: .materialUnit)
        materialPricing = try c.decodeIfPresent(AgreementMaterialPricing.self, forKey: .materialPricing) ?? .perUnit
        markupPercent = try c.decodeIfPresent(Int.self, forKey: .markupPercent) ?? 0
        quantity = try c.decodeIfPresent(Double.self, forKey: .quantity) ?? 1
        perStorm = try c.decodeIfPresent(Bool.self, forKey: .perStorm) ?? false
        isOptional = try c.decodeIfPresent(Bool.self, forKey: .isOptional) ?? false
        isSelected = try c.decodeIfPresent(Bool.self, forKey: .isSelected) ?? true
        taxable = try c.decodeIfPresent(Bool.self, forKey: .taxable) ?? true
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    /// Part of the agreement: a required line, or an optional one that is ticked.
    public var isActive: Bool { !isOptional || isSelected }

    /// The line's name, or its kind when no name was typed.
    public var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        if kind == .materials, let m = materialType { return m.title }
        return kind.title
    }

    /// Money the line adds to the season schedule: a seasonal price, or an extra charged once. Zero for storm lines.
    public var committedAmount: Money {
        switch kind {
        case .seasonal: return amount
        case .extra where !perStorm: return Money(cents: Int((Double(amount.cents) * quantity).rounded()))
        default: return .zero
        }
    }

    /// One plain sentence with the price, for the quote page, the PDF and the editor.
    public var priceText: String {
        switch kind {
        case .seasonal:
            return "\(amount.formatted) for the season"
        case .perPush:
            return includedPushes > 0 ? "\(amount.formatted) per push after the first \(includedPushes) pushes" : "\(amount.formatted) per push"
        case .perEvent:
            return "\(amount.formatted) per storm"
        case .perInch:
            let parts = tiers.sorted { $0.minInches < $1.minInches }.map { "\($0.rate.formatted) from \(String(format: "%g", $0.minInches)) in" }
            return parts.isEmpty ? "By depth (no tiers set)" : parts.joined(separator: ", ")
        case .hourly:
            return "\(amount.formatted) per hour on site"
        case .materials:
            switch materialPricing {
            case .perUnit: return "\(amount.formatted) per \((materialUnit ?? materialType?.unit ?? .pounds).singular)"
            case .perVisit: return "\(amount.formatted) per visit when spread"
            case .costPlus: return markupPercent > 0 ? "At cost plus \(markupPercent)%" : "At cost"
            }
        case .propertyServices:
            return "Each service done, at this property's prices"
        case .extra:
            let qty = quantity == 1 ? "" : " x \(MaterialFormat.number(quantity))"
            return perStorm ? "\(amount.formatted)\(qty) per storm" : "\(amount.formatted)\(qty) once"
        }
    }
}

/// What happens when the crew goes back to a property in the same storm.
public enum AgreementSecondPass: Equatable, Codable, Sendable {
    /// Every trip is billed as another push (or another depth charge).
    case extraPush
    /// One charge per storm, return trips included.
    case included
    /// Each return trip is billed at this percent of the storm's charge, for example 50.
    case percent(Int)

    public var text: String {
        switch self {
        case .extraPush: return "Each return trip in the same storm is billed as another push."
        case .included: return "Return trips in the same storm are included."
        case .percent(let p): return "Each return trip in the same storm is billed at \(p)% of the storm price."
        }
    }

    private enum CodingKeys: String, CodingKey { case rule, percent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decodeIfPresent(String.self, forKey: .rule) ?? "extraPush" {
        case "included": self = .included
        case "percent": self = .percent(min(max(try c.decodeIfPresent(Int.self, forKey: .percent) ?? 50, 0), 200))
        default: self = .extraPush
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .extraPush: try c.encode("extraPush", forKey: .rule)
        case .included: try c.encode("included", forKey: .rule)
        case .percent(let p): try c.encode("percent", forKey: .rule); try c.encode(p, forKey: .percent)
        }
    }
}

/// A deposit due when the customer accepts.
public enum AgreementDeposit: Equatable, Codable, Sendable {
    case fixed(Money)
    /// Percent of the season total (seasonal lines and extras charged once), for example 25.
    case percent(Int)

    /// The deposit on a season total: never below zero and never above the total.
    public func amount(of committed: Money) -> Money {
        switch self {
        case .fixed(let m): return Money(cents: min(max(m.cents, 0), max(committed.cents, 0)))
        case .percent(let p): return committed.percent(min(max(p, 0), 100))
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, cents, percent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decodeIfPresent(String.self, forKey: .kind) ?? "fixed" {
        case "percent": self = .percent(min(max(try c.decodeIfPresent(Int.self, forKey: .percent) ?? 0, 0), 100))
        default: self = .fixed(Money(cents: max(try c.decodeIfPresent(Int.self, forKey: .cents) ?? 0, 0)))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .fixed(let m): try c.encode("fixed", forKey: .kind); try c.encode(m.cents, forKey: .cents)
        case .percent(let p): try c.encode("percent", forKey: .kind); try c.encode(p, forKey: .percent)
        }
    }
}

/// One payment of the season schedule: the deposit, or a seasonal installment with its date.
public struct AgreementInstallment: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var dueDate: Date
    public var amount: Money
    public var isDeposit: Bool
    /// "Deposit", "Installment 2 of 4".
    public var label: String

    public init(id: UUID = UUID(), dueDate: Date, amount: Money, isDeposit: Bool = false, label: String) {
        self.id = id
        self.dueDate = dueDate
        self.amount = amount
        self.isDeposit = isDeposit
        self.label = label
    }
}

/// Everything a multi-line quote or agreement says: lines, billing rules and the payment schedule.
public struct AgreementTerms: Equatable, Codable, Sendable {
    public var lines: [AgreementLine]
    public var secondPass: AgreementSecondPass
    /// Storm lines are billed only when the deepest recorded snow reaches this. Nil: no trigger check.
    public var triggerInches: Double?
    /// The most the storm charges may add up to in the season. Nil: no cap.
    public var seasonalCap: Money?
    /// Whether materials count toward the cap (they are usually billed on top).
    public var capIncludesMaterials: Bool
    public var deposit: AgreementDeposit?
    /// How many installments the season total (after the deposit) is split into, and when the first is due.
    public var installmentCount: Int
    public var firstInstallmentDue: Date?
    /// The deposit and the installments with their dates and amounts. Rebuilt by `rebuildSchedule`.
    public var schedule: [AgreementInstallment]

    public init(lines: [AgreementLine] = [], secondPass: AgreementSecondPass = .extraPush, triggerInches: Double? = nil,
                seasonalCap: Money? = nil, capIncludesMaterials: Bool = false, deposit: AgreementDeposit? = nil,
                installmentCount: Int = 1, firstInstallmentDue: Date? = nil, schedule: [AgreementInstallment] = []) {
        self.lines = lines
        self.secondPass = secondPass
        self.triggerInches = triggerInches
        self.seasonalCap = seasonalCap
        self.capIncludesMaterials = capIncludesMaterials
        self.deposit = deposit
        self.installmentCount = min(max(installmentCount, 1), 12)
        self.firstInstallmentDue = firstInstallmentDue
        self.schedule = schedule
    }

    private enum CodingKeys: String, CodingKey {
        case lines, secondPass, triggerInches, seasonalCap, capIncludesMaterials, deposit, installmentCount, firstInstallmentDue, schedule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = (try? c.decodeIfPresent([AgreementLine].self, forKey: .lines)) ?? []
        secondPass = (try? c.decodeIfPresent(AgreementSecondPass.self, forKey: .secondPass)) ?? .extraPush
        triggerInches = try? c.decodeIfPresent(Double.self, forKey: .triggerInches)
        seasonalCap = try? c.decodeIfPresent(Money.self, forKey: .seasonalCap)
        capIncludesMaterials = try c.decodeIfPresent(Bool.self, forKey: .capIncludesMaterials) ?? false
        deposit = try? c.decodeIfPresent(AgreementDeposit.self, forKey: .deposit)
        installmentCount = min(max(try c.decodeIfPresent(Int.self, forKey: .installmentCount) ?? 1, 1), 12)
        firstInstallmentDue = try c.decodeIfPresent(Date.self, forKey: .firstInstallmentDue)
        schedule = (try? c.decodeIfPresent([AgreementInstallment].self, forKey: .schedule)) ?? []
    }

    /// Lines that are part of the agreement (required, or optional and ticked).
    public var activeLines: [AgreementLine] { lines.filter(\.isActive) }
    public var optionalLines: [AgreementLine] { lines.filter(\.isOptional) }

    /// The season total the schedule collects: seasonal lines and extras charged once.
    public var committedTotal: Money { activeLines.reduce(Money.zero) { $0 + $1.committedAmount } }

    /// The deposit due at signing.
    public var depositAmount: Money { deposit?.amount(of: committedTotal) ?? .zero }

    /// The deposit and installments, from the season total. Amounts are exact to the cent: any remainder goes on the
    /// last installment (InstallmentPlan). Without a season total there is no schedule. Ids are kept where a payment
    /// stays at the same place, so an installment already invoiced keeps its link.
    public mutating func rebuildSchedule(start: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        let committed = committedTotal
        guard committed.cents > 0 else { schedule = []; return }
        var out: [AgreementInstallment] = []
        let oldDeposit = schedule.first { $0.isDeposit }
        let oldParts = schedule.filter { !$0.isDeposit }
        let dep = depositAmount
        if dep.cents > 0 {
            out.append(AgreementInstallment(id: oldDeposit?.id ?? UUID(), dueDate: start, amount: dep, isDeposit: true, label: "Deposit"))
        }
        let rest = committed - dep
        if rest.cents > 0 {
            let parts = InstallmentPlan.split(total: rest, count: installmentCount, firstDue: firstInstallmentDue ?? start, calendar: calendar)
            for (i, p) in parts.enumerated() {
                let label = parts.count == 1 ? "Season payment" : "Installment \(i + 1) of \(parts.count)"
                out.append(AgreementInstallment(id: i < oldParts.count ? oldParts[i].id : UUID(), dueDate: p.dueDate, amount: p.amount, label: label))
            }
        }
        schedule = out
    }

    /// The customer's ticks on the optional lines. Unknown ids are ignored; the schedule is rebuilt for the new total.
    public mutating func applySelection(_ selected: Set<UUID>, start: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        for i in lines.indices where lines[i].isOptional { lines[i].isSelected = selected.contains(lines[i].id) }
        rebuildSchedule(start: firstInstallmentDue.map { min($0, start) } ?? start, calendar: calendar)
        // The deposit is due at signing, the installments keep their dates.
        if let d = schedule.firstIndex(where: { $0.isDeposit }) { schedule[d].dueDate = start }
    }

    /// A matching single-term contract for older screens and older app versions: the main storm line, with the
    /// seasonal price folded in as "seasonal plus overage" when there is one.
    public var primaryTerms: ContractTerms {
        let active = activeLines
        let seasonal = active.filter { $0.kind == .seasonal }.reduce(Money.zero) { $0 + $1.amount }
        let counting: PushCounting = secondPass == .included ? .perStorm : .perVisit
        if let push = active.first(where: { $0.kind == .perPush }) {
            if seasonal.cents > 0 { return .hybrid(seasonalBase: seasonal, includedPushes: push.includedPushes, overagePerPush: push.amount, counting: counting) }
            return .perPush(rate: push.amount, counting: counting)
        }
        if let event = active.first(where: { $0.kind == .perEvent }), seasonal.cents == 0 { return .perPush(rate: event.amount, counting: .perStorm) }
        if let inch = active.first(where: { $0.kind == .perInch }), seasonal.cents == 0 { return .perInch(tiers: inch.tiers) }
        if let hourly = active.first(where: { $0.kind == .hourly }), seasonal.cents == 0 {
            let markup = active.first { $0.kind == .materials && $0.materialPricing == .costPlus }?.markupPercent ?? 0
            return .timeAndMaterials(hourly: hourly.amount, materialsMarkupPercent: markup)
        }
        return .seasonal(total: seasonal)
    }

    /// The same terms as an older single-term quote or contract, so it can be shown and edited the new way.
    public init(legacy terms: ContractTerms, triggerInches: Double? = nil) {
        switch terms {
        case .perPush(let rate, let counting):
            self.init(lines: [AgreementLine(kind: .perPush, title: "Snow plowing", amount: rate)],
                      secondPass: counting == .perVisit ? .extraPush : .included, triggerInches: triggerInches)
        case .seasonal(let total):
            self.init(lines: [AgreementLine(kind: .seasonal, title: "Seasonal snow contract", amount: total)], triggerInches: triggerInches)
        case .perInch(let tiers):
            self.init(lines: [AgreementLine(kind: .perInch, title: "Snow plowing by depth", tiers: tiers)], secondPass: .included, triggerInches: triggerInches)
        case .hybrid(let base, let included, let overage, let counting):
            self.init(lines: [AgreementLine(kind: .seasonal, title: "Seasonal base", amount: base),
                              AgreementLine(kind: .perPush, title: "Each push after the included ones", amount: overage, includedPushes: included)],
                      secondPass: counting == .perVisit ? .extraPush : .included, triggerInches: triggerInches)
        case .timeAndMaterials(let hourly, let markup):
            self.init(lines: [AgreementLine(kind: .hourly, title: "Time on site", amount: hourly),
                              AgreementLine(kind: .materials, title: "Materials", materialPricing: .costPlus, markupPercent: markup)],
                      secondPass: .extraPush, triggerInches: triggerInches)
        }
    }

    /// One plain sentence for lists.
    public var summary: String {
        let parts = activeLines.prefix(3).map { "\($0.displayTitle): \($0.priceText)" }
        let more = activeLines.count > 3 ? " and \(activeLines.count - 3) more" : ""
        return parts.isEmpty ? "No prices yet" : parts.joined(separator: "; ") + more
    }

    /// Problems that stop the quote from being sent.
    public var problems: [String] {
        var out: [String] = []
        if activeLines.isEmpty { out.append("Add at least one price line.") }
        for l in lines {
            switch l.kind {
            case .perInch where l.tiers.isEmpty: out.append("\(l.displayTitle) needs at least one depth tier.")
            case .seasonal, .perPush, .perEvent, .hourly, .extra:
                if l.amount.cents <= 0 { out.append("\(l.displayTitle) needs a price.") }
            case .materials where l.materialPricing != .costPlus && l.amount.cents <= 0: out.append("\(l.displayTitle) needs a price.")
            default: break
            }
        }
        if let cap = seasonalCap, cap.cents <= 0 { out.append("The seasonal cap must be more than zero, or turned off.") }
        return out
    }
}

/// Plain-language rules printed on the quote page, the PDF and in the app.
public enum AgreementWording {
    public static func rules(_ t: AgreementTerms) -> [String] {
        var out: [String] = []
        let hasStormLines = t.activeLines.contains { $0.kind.isSnowEvent }
        if hasStormLines {
            if let trigger = t.triggerInches, trigger > 0 {
                out.append("Storm service is billed when at least \(String(format: "%g", trigger)) in of snow is recorded at the property.")
            }
            out.append(t.secondPass.text)
        }
        if let cap = t.seasonalCap {
            out.append("Storm charges for the season will not go over \(cap.formatted)\(t.capIncludesMaterials ? ", materials included" : " (materials are billed on top)").")
        }
        if t.activeLines.contains(where: { $0.kind == .materials }) {
            out.append("Materials are billed from the amounts the crew records at each visit.")
        }
        return out
    }

    /// "Deposit $250.00 due at signing", "Installment 1 of 4: $187.50 due Dec 1, 2026".
    public static func schedule(_ t: AgreementTerms, calendar: Calendar = .current) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "MMM d, yyyy"
        return t.schedule.map { p in
            p.isDeposit ? "\(p.label): \(p.amount.formatted) due at signing" : "\(p.label): \(p.amount.formatted) due \(f.string(from: p.dueDate))"
        }
    }
}
