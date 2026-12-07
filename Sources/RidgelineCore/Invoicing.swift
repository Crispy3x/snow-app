import Foundation

public enum InvoiceStatus: String, Codable, Sendable {
    case draft, sent, partiallyPaid, paid, overdue, void
}

public enum PaymentMethod: String, Codable, CaseIterable, Sendable {
    case cash, check, card, bankTransfer, other
}

public enum InvoiceError: Error, Equatable {
    case notEditable
    case lineNotFound
    case invalidAmount
    case exceedsBalance
    case alreadyVoid
    case lateFeeAlreadyApplied
    case noLateFeeDue
}

/// What an invoice line is for, when it matters (agreement billing, review flags, card fees). Nil on ordinary lines.
public enum InvoiceLineKind: String, Codable, Sendable {
    case storm, secondPass, materials, hourly, services, extra, deposit, installment, cardFee

    // A kind added by a newer version reads as a storm line instead of failing the invoice.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = InvoiceLineKind(rawValue: raw) ?? .storm
    }
}

public struct InvoiceLineItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var description: String
    public var amount: Money
    public var stormID: String?
    public var isLateFee: Bool
    /// Whether tax applies to this line (when the invoice has tax). Late fees are not taxed.
    public var taxable: Bool
    /// What the line is for (agreement billing and card fees). Nil, and left out of the file, on ordinary lines.
    public var kind: InvoiceLineKind?

    public init(id: UUID = UUID(), description: String, amount: Money, stormID: String? = nil, isLateFee: Bool = false, taxable: Bool? = nil,
                kind: InvoiceLineKind? = nil) {
        self.id = id
        self.description = description
        self.amount = amount
        self.stormID = stormID
        self.isLateFee = isLateFee
        self.taxable = taxable ?? !isLateFee
        self.kind = kind
    }

    public var isCardFee: Bool { kind == .cardFee }

    private enum CodingKeys: String, CodingKey { case id, description, amount, stormID, isLateFee, taxable, kind }

    // Older files have no `taxable`: lines are taxable except late fees (their invoices have no tax anyway).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        description = try c.decode(String.self, forKey: .description)
        amount = try c.decode(Money.self, forKey: .amount)
        stormID = try c.decodeIfPresent(String.self, forKey: .stormID)
        isLateFee = try c.decodeIfPresent(Bool.self, forKey: .isLateFee) ?? false
        taxable = try c.decodeIfPresent(Bool.self, forKey: .taxable) ?? !isLateFee
        kind = try? c.decodeIfPresent(InvoiceLineKind.self, forKey: .kind)
    }
}

/// A payment the owner records by hand (cash, check, or money received through their own account).
public struct ManualPayment: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var amount: Money
    public var date: Date
    public var method: PaymentMethod
    public var note: String
    /// The payment processor's id for a payment received online (Stripe payment intent), so it is recorded once.
    public var externalID: String?

    public init(id: UUID = UUID(), amount: Money, date: Date, method: PaymentMethod, note: String = "", externalID: String? = nil) {
        self.id = id
        self.amount = amount
        self.date = date
        self.method = method
        self.note = note
        self.externalID = externalID
    }
}

/// Which agreement an invoice came from, and which payment of its schedule (Agreements.swift).
public struct InvoiceAgreementRef: Equatable, Codable, Sendable {
    public var contractID: UUID
    /// The deposit or installment this invoice collects. Nil for storm billing.
    public var installmentID: UUID?

    public init(contractID: UUID, installmentID: UUID? = nil) {
        self.contractID = contractID
        self.installmentID = installmentID
    }
}

/// Late fees are never added automatically. The owner chooses to apply one, once, after the grace period.
/// Rule: a flat fee once the invoice is past due plus grace days, plus `monthlyPercent` of the balance for each
/// full 30 days after that, capped at `maxTotalFee` when set.
public struct LateFeePolicy: Equatable, Codable, Sendable {
    public var graceDays: Int
    public var flatFee: Money
    public var monthlyPercent: Int
    public var maxTotalFee: Money?

    public init(graceDays: Int = 14, flatFee: Money = .zero, monthlyPercent: Int = 0, maxTotalFee: Money? = nil) {
        self.graceDays = max(graceDays, 0)
        self.flatFee = flatFee
        self.monthlyPercent = max(monthlyPercent, 0)
        self.maxTotalFee = maxTotalFee
    }

    public func fee(balance: Money, dueDate: Date, now: Date) -> Money {
        guard balance.cents > 0 else { return .zero }
        let graceEnds = dueDate.addingTimeInterval(Double(graceDays) * 86_400)
        guard now > graceEnds else { return .zero }
        let monthsPast = Int(now.timeIntervalSince(graceEnds) / (30 * 86_400))
        var fee = flatFee + balance.percent(monthlyPercent) * monthsPast
        if let cap = maxTotalFee, fee > cap { fee = cap }
        return fee
    }
}

public struct Invoice: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var number: String
    public var customerID: UUID
    public var siteID: UUID
    public var issueDate: Date
    public var dueDate: Date
    public private(set) var lines: [InvoiceLineItem]
    public private(set) var payments: [ManualPayment]
    public private(set) var sentAt: Date?
    public private(set) var isVoid: Bool
    public private(set) var lateFeeApplied: Bool
    public var notes: String
    /// The tax on this invoice, copied from Settings when it was made (see `AppData.stampTaxOnNewInvoices`). Nil: no tax.
    public private(set) var tax: InvoiceTax?
    /// A discount on the whole invoice, taken before tax. Nil: none.
    public private(set) var discount: InvoiceDiscount?
    /// False only for an invoice made since the last save that has not had the business's tax applied yet.
    /// Invoices from older files decode as stamped, with no tax.
    public private(set) var taxStamped: Bool
    /// The agreement and payment of its schedule this invoice bills. Nil for older and hand-made invoices.
    public var agreementRef: InvoiceAgreementRef?
    /// The random code in this invoice's online payment link (StripePayments.swift). Nil until card payments are used.
    public var payToken: String?

    public init(id: UUID = UUID(), number: String, customerID: UUID, siteID: UUID, issueDate: Date, dueDate: Date,
                lines: [InvoiceLineItem] = [], notes: String = "") {
        self.id = id
        self.number = number
        self.customerID = customerID
        self.siteID = siteID
        self.issueDate = issueDate
        self.dueDate = dueDate
        self.lines = lines
        self.payments = []
        self.sentAt = nil
        self.isVoid = false
        self.lateFeeApplied = false
        self.notes = notes
        self.tax = nil
        self.discount = nil
        self.taxStamped = false
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, customerID, siteID, issueDate, dueDate, lines, payments, sentAt, isVoid, lateFeeApplied, notes, tax, discount, taxStamped
        case agreementRef, payToken
    }

    // Older files have no tax or discount: they load as stamped with no tax and no discount, so their totals never change.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        number = try c.decode(String.self, forKey: .number)
        customerID = try c.decode(UUID.self, forKey: .customerID)
        siteID = try c.decode(UUID.self, forKey: .siteID)
        issueDate = try c.decode(Date.self, forKey: .issueDate)
        dueDate = try c.decode(Date.self, forKey: .dueDate)
        lines = try c.decodeIfPresent([InvoiceLineItem].self, forKey: .lines) ?? []
        payments = try c.decodeIfPresent([ManualPayment].self, forKey: .payments) ?? []
        sentAt = try c.decodeIfPresent(Date.self, forKey: .sentAt)
        isVoid = try c.decodeIfPresent(Bool.self, forKey: .isVoid) ?? false
        lateFeeApplied = try c.decodeIfPresent(Bool.self, forKey: .lateFeeApplied) ?? false
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        tax = try c.decodeIfPresent(InvoiceTax.self, forKey: .tax)
        discount = try c.decodeIfPresent(InvoiceDiscount.self, forKey: .discount)
        taxStamped = try c.decodeIfPresent(Bool.self, forKey: .taxStamped) ?? true
        agreementRef = try? c.decodeIfPresent(InvoiceAgreementRef.self, forKey: .agreementRef)
        payToken = try c.decodeIfPresent(String.self, forKey: .payToken)
    }

    /// Builds a draft from the billing engine's result (zero-amount lines are dropped).
    public static func fromBilling(_ result: BillingResult, number: String, customerID: UUID, siteID: UUID,
                                   issueDate: Date, netDays: Int = 14) -> Invoice {
        let lines = result.lines.filter { $0.amount.cents != 0 }
            .map { InvoiceLineItem(description: $0.description, amount: $0.amount, stormID: $0.stormID, taxable: $0.taxable, kind: $0.kind) }
        return Invoice(number: number, customerID: customerID, siteID: siteID, issueDate: issueDate,
                       dueDate: issueDate.addingTimeInterval(Double(max(netDays, 0)) * 86_400), lines: lines)
    }

    /// What the client owes in all: subtotal - discount + tax (see `totals`). Without tax or discount it is the sum of the lines.
    public var total: Money { (tax == nil && discount == nil) ? lines.reduce(Money.zero, { $0 + $1.amount }) : totals.total }
    public var paid: Money { payments.reduce(.zero) { $0 + $1.amount } }
    public var balance: Money { total - paid }

    /// Lines can be edited until the first payment is recorded or the invoice is voided.
    public var isEditable: Bool { !isVoid && payments.isEmpty }

    /// True once the due day is over. An invoice that says "due Nov 15" can be paid all of Nov 15, so it is late
    /// from the start of Nov 16, not from the hour of day it was created.
    public func isPastDue(now: Date, calendar: Calendar = .current) -> Bool {
        let dueDay = calendar.startOfDay(for: dueDate)
        let dayAfter = calendar.date(byAdding: .day, value: 1, to: dueDay) ?? dueDay.addingTimeInterval(86_400)
        return now >= dayAfter
    }

    public func status(now: Date, calendar: Calendar = .current) -> InvoiceStatus {
        if isVoid { return .void }
        if balance.cents <= 0 && !lines.isEmpty { return .paid }
        let late = isPastDue(now: now, calendar: calendar)
        if !payments.isEmpty { return late && balance.cents > 0 ? .overdue : .partiallyPaid }
        if sentAt == nil { return .draft }
        return late ? .overdue : .sent
    }

    // MARK: edits

    public mutating func addLine(_ line: InvoiceLineItem) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        lines.append(line)
    }

    public mutating func removeLine(id: UUID) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        guard let i = lines.firstIndex(where: { $0.id == id }) else { throw InvoiceError.lineNotFound }
        lines.remove(at: i)
    }

    public mutating func updateLine(id: UUID, description: String? = nil, amount: Money? = nil) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        guard let i = lines.firstIndex(where: { $0.id == id }) else { throw InvoiceError.lineNotFound }
        if let description { lines[i].description = description }
        if let amount { lines[i].amount = amount }
    }

    /// Turns tax on or off for one line.
    public mutating func setLineTaxable(id: UUID, _ taxable: Bool) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        guard let i = lines.firstIndex(where: { $0.id == id }) else { throw InvoiceError.lineNotFound }
        lines[i].taxable = taxable
    }

    /// Sets or clears the discount (nil or zero removes it). Not allowed once paid or void.
    public mutating func setDiscount(_ discount: InvoiceDiscount?) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        if case .amount(let m)? = discount, m.cents < 0 { throw InvoiceError.invalidAmount }
        self.discount = (discount?.isZero ?? true) ? nil : discount
    }

    /// Replaces the tax on this invoice, for example the owner applies the current settings to a draft, or marks the
    /// client exempt. Not allowed once paid or void.
    public mutating func setTax(_ tax: InvoiceTax?) throws {
        guard isEditable else { throw InvoiceError.notEditable }
        self.tax = tax
        taxStamped = true
    }

    /// Called once for a new invoice (see `AppData.stampTaxOnNewInvoices`).
    mutating func stampTax(_ tax: InvoiceTax?) {
        guard !taxStamped else { return }
        if isEditable { self.tax = tax }
        taxStamped = true
    }

    public mutating func markSent(at date: Date) throws {
        guard !isVoid else { throw InvoiceError.alreadyVoid }
        if sentAt == nil { sentAt = date }
    }

    /// Records a payment. Payments over the balance are rejected so a typo cannot overpay an invoice.
    public mutating func record(_ payment: ManualPayment) throws {
        guard !isVoid else { throw InvoiceError.alreadyVoid }
        guard payment.amount.cents > 0 else { throw InvoiceError.invalidAmount }
        guard payment.amount <= balance else { throw InvoiceError.exceedsBalance }
        payments.append(payment)
        // A client who paid has the bill, so it is no longer a draft waiting to be sent (it would count as one forever).
        if sentAt == nil { sentAt = payment.date }
    }

    public mutating func void() { isVoid = true }

    /// Whether a payment with this processor id is already recorded.
    public func hasPayment(externalID: String) -> Bool { payments.contains { $0.externalID == externalID } }

    /// A card payment received online. The card fee the customer paid (if any) goes on as its own line first, so the
    /// invoice shows it separately and its balance stays right; it is the only line added after a payment. Recording
    /// the same processor payment twice does nothing. An amount over the balance is recorded up to the balance.
    @discardableResult
    public mutating func recordOnlinePayment(amount: Money, fee: Money, feeLabel: String, externalID: String, date: Date) throws -> Bool {
        guard !isVoid else { throw InvoiceError.alreadyVoid }
        guard !hasPayment(externalID: externalID) else { return false }
        guard amount.cents > 0 else { throw InvoiceError.invalidAmount }
        if fee.cents > 0 {
            lines.append(InvoiceLineItem(description: feeLabel, amount: fee, taxable: false, kind: .cardFee))
        }
        let paidAmount = Money(cents: min(amount.cents + max(fee.cents, 0), max(balance.cents, 0)))
        guard paidAmount.cents > 0 else { return false }
        payments.append(ManualPayment(amount: paidAmount, date: date, method: .card, note: "Paid online by card", externalID: externalID))
        if sentAt == nil { sentAt = date }
        return true
    }

    /// The owner decides to charge the late fee. Adds one clearly labelled line, once.
    public mutating func applyLateFee(policy: LateFeePolicy, now: Date) throws {
        guard !isVoid else { throw InvoiceError.alreadyVoid }
        guard !lateFeeApplied else { throw InvoiceError.lateFeeAlreadyApplied }
        let fee = policy.fee(balance: balance, dueDate: dueDate, now: now)
        guard fee.cents > 0 else { throw InvoiceError.noLateFeeDue }
        lines.append(InvoiceLineItem(description: "Late fee", amount: fee, isLateFee: true))
        lateFeeApplied = true
    }
}

public enum InvoiceNumbering {
    /// Next number after the highest existing one with the same prefix, for example INV-0007 -> INV-0008.
    public static func next(existing: [String], prefix: String = "INV-", width: Int = 4) -> String {
        let highest = existing.compactMap { number -> Int? in
            guard number.hasPrefix(prefix) else { return nil }
            return Int(number.dropFirst(prefix.count))
        }.max() ?? 0
        let n = String(highest + 1)
        return prefix + String(repeating: "0", count: max(width - n.count, 0)) + n
    }
}

/// Splits a seasonal contract price into equal invoices with exact cents (the remainder goes on the last one).
public enum InstallmentPlan {
    public struct Installment: Equatable, Sendable {
        public let dueDate: Date
        public let amount: Money
    }

    public static func split(total: Money, count: Int, firstDue: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> [Installment] {
        guard count > 0, total.cents >= 0 else { return [] }
        let base = total.cents / count
        let remainder = total.cents - base * count
        return (0..<count).map { i in
            let due = calendar.date(byAdding: .month, value: i, to: firstDue) ?? firstDue
            return Installment(dueDate: due, amount: Money(cents: base + (i == count - 1 ? remainder : 0)))
        }
    }
}

public enum InvoiceCSV {
    /// One row per invoice line, for spreadsheets and accounting imports. Cells that start with a formula
    /// character get a leading apostrophe so a hostile customer name cannot run a formula in Excel.
    public static func export(_ invoices: [Invoice], customerName: (UUID) -> String, now: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        var rows = ["Invoice Number,Customer,Invoice Date,Due Date,Description,Amount,Status"]
        for inv in invoices {
            for line in inv.lines {
                let cents = abs(line.amount.cents)
                let amount = "\(line.amount.cents < 0 ? "-" : "")\(cents / 100).\(String(format: "%02d", cents % 100))"
                // Text cells are guarded against spreadsheet formulas. The amount is a number we built, so it is not.
                rows.append([cell(inv.number), cell(customerName(inv.customerID)), cell(f.string(from: inv.issueDate)),
                             cell(f.string(from: inv.dueDate)), cell(line.description), cell(amount, guardFormula: false),
                             cell(inv.status(now: now).rawValue)].joined(separator: ","))
            }
            // Discount and added tax as their own rows, so the rows add up to the invoice total (tax already in the prices is not added).
            let t = inv.totals
            var extra: [(String, Int)] = []
            if t.discount.cents > 0 { extra.append(("Discount", -t.discount.cents)) }
            if let info = t.taxInfo, !info.pricesIncludeTax, t.tax.cents != 0 { extra.append((info.lineLabel, t.tax.cents)) }
            for (label, c) in extra {
                let amount = "\(c < 0 ? "-" : "")\(abs(c) / 100).\(String(format: "%02d", abs(c) % 100))"
                rows.append([cell(inv.number), cell(customerName(inv.customerID)), cell(f.string(from: inv.issueDate)),
                             cell(f.string(from: inv.dueDate)), cell(label), cell(amount, guardFormula: false),
                             cell(inv.status(now: now).rawValue)].joined(separator: ","))
            }
        }
        return rows.joined(separator: "\r\n") + "\r\n"
    }

    static func cell(_ raw: String, guardFormula: Bool = true) -> String {
        var text = raw
        if guardFormula, let first = text.first, "=+-@\t\r".contains(first) { text = "'" + text }
        if text.contains(",") || text.contains("\"") || text.contains("\n") || text.contains("\r") {
            text = "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return text
    }
}

/// Works out what is still unbilled for a site so creating an invoice twice never bills a storm twice.
public enum InvoicePlanner {
    public struct NextBilling: Equatable, Sendable {
        /// New lines to invoice.
        public let result: BillingResult
        /// Completed visits recorded after their storm was already invoiced (for example a return trip). They are
        /// not billed automatically; the owner can add a line by hand.
        public let heldBack: [Visit]
    }

    /// Storms already on an invoice that is not void, with the earliest issue date.
    public static func invoicedStorms(_ existing: [Invoice]) -> [String: Date] {
        var invoicedStormIssue: [String: Date] = [:]
        for inv in existing where !inv.isVoid {
            for line in inv.lines where !line.isLateFee {
                if let storm = line.stormID {
                    invoicedStormIssue[storm] = min(invoicedStormIssue[storm] ?? inv.issueDate, inv.issueDate)
                }
            }
        }
        return invoicedStormIssue
    }

    /// Visits of storms that are on no invoice yet.
    public static func freshVisits(_ visits: [Visit], existing: [Invoice]) -> [Visit] {
        let invoiced = invoicedStorms(existing)
        return visits.filter { invoiced[$0.stormID] == nil }
    }

    public static func nextBilling(terms: ContractTerms, visits: [Visit], existing: [Invoice], includeSeasonalBase: Bool = true) -> NextBilling {
        let active = existing.filter { !$0.isVoid }
        let invoicedStormIssue = invoicedStorms(existing)
        // Only a seasonal line counts. Other lines with no storm (a Quick invoice, a mowing job at the same address)
        // must not make the season price look billed, or it could never be invoiced.
        let baseAlreadyBilled = active.contains { $0.lines.contains { $0.stormID == nil && !$0.isLateFee && isSeasonalLine($0.description) } }
        let earlier = visits.filter { invoicedStormIssue[$0.stormID] != nil }
        let fresh = visits.filter { invoicedStormIssue[$0.stormID] == nil }
        let earlierPushes = SnowBilling.bill(terms: terms, visits: earlier, includeSeasonalBase: false).pushesUsed
        let result = SnowBilling.bill(terms: terms, visits: fresh, includeSeasonalBase: !baseAlreadyBilled && includeSeasonalBase, alreadyUsedPushes: earlierPushes)
        let held = earlier.filter { v in
            if case .completed = v.status, let issued = invoicedStormIssue[v.stormID] { return v.date > issued }
            return false
        }
        return NextBilling(result: result, heldBack: held)
    }

    /// The season price lines SnowBilling writes ("Seasonal snow contract", "Seasonal base (includes 8 pushes)"), and a
    /// season price billed by hand from the price list ("Seasonal driveway").
    static func isSeasonalLine(_ description: String) -> Bool {
        description.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("seasonal")
    }
}
