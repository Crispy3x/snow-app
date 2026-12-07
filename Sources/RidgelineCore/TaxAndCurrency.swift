import Foundation

// MARK: - Tax settings

/// Where the business's tax rate came from. A `.manual` rate is never changed by a suggestion.
public enum TaxSource: String, Codable, Sendable {
    case suggested, manual
}

/// The business's sales tax / GST / VAT setup (Settings, Tax & currency).
///
/// The rate is stored in **thousandths of a percent** (`rateMillipercent`): 8.875% is 8875 and Quebec's 14.975% is 14975.
/// Whole basis points (hundredths of a percent) are not fine enough for those real rates.
public struct TaxSettings: Equatable, Codable, Sendable {
    public var enabled: Bool
    /// What the tax is called on invoices: "Sales tax", "GST", "HST", "VAT".
    public var label: String
    /// Thousandths of a percent: 8875 = 8.875%. Never negative, at most 100%.
    public var rateMillipercent: Int
    /// True when prices already include the tax (usual for VAT and GST countries); the tax is then worked out of the total.
    public var pricesIncludeTax: Bool
    /// The owner's tax number (for example a GST/HST or VAT number), printed on invoices when set.
    public var taxID: String
    public var source: TaxSource
    /// The place the suggestion was for, for example "US-NY" or "CA-ON". Nil for a rate typed by hand.
    public var suggestedFor: String?
    /// `TaxSuggestion.tableVersion` of the table the suggestion came from.
    public var tableVersion: String?

    public init(enabled: Bool = false, label: String = "Sales tax", rateMillipercent: Int = 0, pricesIncludeTax: Bool = false,
                taxID: String = "", source: TaxSource = .manual, suggestedFor: String? = nil, tableVersion: String? = nil) {
        self.enabled = enabled
        self.label = label
        self.rateMillipercent = TaxSettings.clampRate(rateMillipercent)
        self.pricesIncludeTax = pricesIncludeTax
        self.taxID = taxID
        self.source = source
        self.suggestedFor = suggestedFor
        self.tableVersion = tableVersion
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, label, rateMillipercent, pricesIncludeTax, taxID, source, suggestedFor, tableVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Sales tax"
        rateMillipercent = TaxSettings.clampRate(try c.decodeIfPresent(Int.self, forKey: .rateMillipercent) ?? 0)
        pricesIncludeTax = try c.decodeIfPresent(Bool.self, forKey: .pricesIncludeTax) ?? false
        taxID = try c.decodeIfPresent(String.self, forKey: .taxID) ?? ""
        source = (try? c.decodeIfPresent(TaxSource.self, forKey: .source)) ?? .manual
        suggestedFor = try c.decodeIfPresent(String.self, forKey: .suggestedFor)
        tableVersion = try c.decodeIfPresent(String.self, forKey: .tableVersion)
    }

    public static func clampRate(_ r: Int) -> Int { min(max(r, 0), 100_000) }

    /// The rate as a percent for display, for example 8.875.
    public var ratePercent: Double { Double(rateMillipercent) / 1000 }

    /// "8.875%", "13%", "14.975%". No trailing zeros.
    public static func percentText(_ millipercent: Int) -> String {
        let whole = millipercent / 1000
        var frac = String(format: "%03d", millipercent % 1000)
        while frac.hasSuffix("0") { frac.removeLast() }
        return frac.isEmpty ? "\(whole)%" : "\(whole).\(frac)%"
    }

    /// Reads a typed percent ("8.875", "8,875", "13 %") into thousandths of a percent. Nil when it is not a number from 0 to 100.
    public static func parsePercent(_ text: String) -> Int? {
        let t = text.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let d = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")), d >= 0, d <= 100 else { return nil }
        var scaled = d * 1000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    /// The snapshot stamped on a new invoice. Nil when tax is off (or the rate is 0%).
    public func snapshot(exempt: Bool = false) -> InvoiceTax? {
        guard enabled, rateMillipercent > 0 else { return nil }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return InvoiceTax(label: name.isEmpty ? "Tax" : name, rateMillipercent: rateMillipercent, pricesIncludeTax: pricesIncludeTax,
                          taxID: taxID.trimmingCharacters(in: .whitespacesAndNewlines), exempt: exempt)
    }

    /// Applies a suggestion unless the owner set their rate by hand. Returns true when something changed.
    /// The owner's tax number and on/off choice are kept.
    @discardableResult
    public mutating func adopt(_ s: TaxSuggestion.Result, force: Bool = false) -> Bool {
        guard force || source != .manual else { return false }
        let before = self
        label = s.label
        rateMillipercent = s.rateMillipercent
        pricesIncludeTax = s.pricesIncludeTax
        source = .suggested
        suggestedFor = s.place
        tableVersion = TaxSuggestion.tableVersion
        return before != self
    }
}

/// The tax used on one invoice or quote, copied from the settings when it was made so a later settings change never
/// rewrites an old bill.
public struct InvoiceTax: Equatable, Codable, Sendable {
    public var label: String
    public var rateMillipercent: Int
    public var pricesIncludeTax: Bool
    public var taxID: String
    /// The client is tax exempt: no tax is charged, and the invoice says so.
    public var exempt: Bool

    public init(label: String, rateMillipercent: Int, pricesIncludeTax: Bool = false, taxID: String = "", exempt: Bool = false) {
        self.label = label
        self.rateMillipercent = TaxSettings.clampRate(rateMillipercent)
        self.pricesIncludeTax = pricesIncludeTax
        self.taxID = taxID
        self.exempt = exempt
    }

    private enum CodingKeys: String, CodingKey { case label, rateMillipercent, pricesIncludeTax, taxID, exempt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Tax"
        rateMillipercent = TaxSettings.clampRate(try c.decodeIfPresent(Int.self, forKey: .rateMillipercent) ?? 0)
        pricesIncludeTax = try c.decodeIfPresent(Bool.self, forKey: .pricesIncludeTax) ?? false
        taxID = try c.decodeIfPresent(String.self, forKey: .taxID) ?? ""
        exempt = try c.decodeIfPresent(Bool.self, forKey: .exempt) ?? false
    }

    /// "Sales tax (8.875%)", "GST (5%, included)".
    public var lineLabel: String {
        if exempt { return "\(label) (exempt)" }
        return "\(label) (\(TaxSettings.percentText(rateMillipercent))\(pricesIncludeTax ? ", included" : ""))"
    }
}

/// A discount on a whole invoice or quote, taken before tax.
public enum InvoiceDiscount: Equatable, Codable, Sendable {
    /// A fixed amount off.
    case amount(Money)
    /// A percent off, in thousandths of a percent like tax rates (10% = 10000).
    case percent(Int)

    private enum CodingKeys: String, CodingKey { case kind, cents, millipercent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decodeIfPresent(String.self, forKey: .kind) ?? "amount" {
        case "percent": self = .percent(TaxSettings.clampRate(try c.decodeIfPresent(Int.self, forKey: .millipercent) ?? 0))
        default: self = .amount(Money(cents: max(try c.decodeIfPresent(Int.self, forKey: .cents) ?? 0, 0)))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .amount(let m): try c.encode("amount", forKey: .kind); try c.encode(m.cents, forKey: .cents)
        case .percent(let p): try c.encode("percent", forKey: .kind); try c.encode(p, forKey: .millipercent)
        }
    }

    /// "Discount (10%)" or "Discount".
    public var lineLabel: String {
        if case .percent(let p) = self { return "Discount (\(TaxSettings.percentText(p)))" }
        return "Discount"
    }

    /// True when it takes nothing off.
    public var isZero: Bool {
        switch self {
        case .amount(let m): return m.cents <= 0
        case .percent(let p): return p <= 0
        }
    }
}

// MARK: - Totals

/// Subtotal, discount, tax and total for an invoice or quote.
///
/// Rules (in this order):
/// 1. **Subtotal** is the sum of the lines.
/// 2. **Discount** comes off before tax. It is worked out on the lines that are not late fees (a percent is rounded to the
///    cent), and can never be more than those lines.
/// 3. The discount is shared between taxable and non-taxable lines in proportion to their amounts, so only the taxable
///    share lowers the taxed amount.
/// 4. **Tax** is worked out once for the whole invoice (not line by line) and rounded **half up** (half a cent or more
///    goes up, away from zero for credits) to the smallest unit of the currency. Exclusive: `base x rate`. Inclusive (prices
///    include tax): `base x rate / (100% + rate)`, the tax already inside the price.
/// 5. **Total** is `subtotal - discount + tax` for exclusive prices, and `subtotal - discount` when prices include tax.
public struct InvoiceTotals: Equatable, Sendable {
    public let subtotal: Money
    public let discount: Money
    /// The amount the tax was worked out on (after its share of the discount). For inclusive prices it still includes the tax.
    public let taxableAmount: Money
    public let tax: Money
    public let total: Money
    public let taxInfo: InvoiceTax?

    /// The total without tax (what the business earned).
    public var totalBeforeTax: Money { total - tax }

    public static func compute(lines: [(amount: Money, taxable: Bool, discountable: Bool)], discount: InvoiceDiscount?, tax: InvoiceTax?) -> InvoiceTotals {
        let subtotal = lines.reduce(Money.zero) { $0 + $1.amount }
        let discountBase = lines.filter { $0.discountable }.reduce(0) { $0 + $1.amount.cents }
        var off = 0
        if let discount, discountBase > 0 {
            switch discount {
            case .amount(let m): off = min(max(m.cents, 0), discountBase)
            case .percent(let p): off = min(roundHalfUp(Decimal(discountBase) * Decimal(TaxSettings.clampRate(p)) / 100_000), discountBase)
            }
        }
        let taxableLines = lines.filter { $0.taxable }.reduce(0) { $0 + $1.amount.cents }
        let taxableDiscountable = lines.filter { $0.taxable && $0.discountable }.reduce(0) { $0 + $1.amount.cents }
        // Exact share of the discount on taxable lines; only the final tax is rounded.
        let taxableBase: Decimal = discountBase > 0
            ? Decimal(taxableLines) - Decimal(off) * Decimal(taxableDiscountable) / Decimal(discountBase)
            : Decimal(taxableLines)
        var taxCents = 0
        if let tax, !tax.exempt, tax.rateMillipercent > 0 {
            let r = Decimal(tax.rateMillipercent)
            taxCents = tax.pricesIncludeTax
                ? roundHalfUp(taxableBase * r / (100_000 + r))
                : roundHalfUp(taxableBase * r / 100_000)
        }
        let afterDiscount = subtotal.cents - off
        let total = (tax?.pricesIncludeTax ?? false) ? afterDiscount : afterDiscount + taxCents
        return InvoiceTotals(subtotal: subtotal, discount: Money(cents: off), taxableAmount: Money(cents: roundHalfUp(taxableBase)),
                             tax: Money(cents: taxCents), total: Money(cents: total), taxInfo: tax)
    }

    /// Rounds to a whole number, halves away from zero (2.5 -> 3, -2.5 -> -3).
    public static func roundHalfUp(_ value: Decimal) -> Int {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, 0, .plain)
        return NSDecimalNumber(decimal: out).intValue
    }

    /// The rows to print under the lines, for example [("Subtotal", "$100.00"), ("Discount (10%)", "-$10.00"),
    /// ("Sales tax (8.875%)", "$7.99")]. Empty when there is no discount and no tax, so old invoices look as before.
    public func summaryRows(currency: Currency = .current) -> [(label: String, amount: String)] {
        guard discount.cents > 0 || taxInfo != nil else { return [] }
        var rows: [(label: String, amount: String)] = [("Subtotal", subtotal.formatted(in: currency))]
        if discount.cents > 0 { rows.append(("Discount", "-" + discount.formatted(in: currency))) }
        if let t = taxInfo { rows.append((t.lineLabel, tax.formatted(in: currency))) }
        return rows
    }
}

extension Invoice {
    /// Subtotal, discount, tax and total. See `InvoiceTotals` for the rules.
    public var totals: InvoiceTotals {
        InvoiceTotals.compute(lines: lines.map { ($0.amount, $0.taxable, !$0.isLateFee && !$0.isCardFee) }, discount: discount, tax: tax)
    }
}

extension Quote {
    /// Subtotal, discount, tax and total for a quoted amount (a quote's price comes from its terms, not from lines).
    public func totals(for subtotal: Money) -> InvoiceTotals {
        InvoiceTotals.compute(lines: [(subtotal, true, true)], discount: discount, tax: tax)
    }
}

// MARK: - Stamping new invoices

extension AppData {
    /// The business's tax setup (off until the owner turns it on or accepts a suggestion).
    public var taxSettings: TaxSettings { profile.taxSettings ?? TaxSettings() }

    /// The tax a new invoice for this client gets now: nil when tax is off.
    public func taxSnapshot(forCustomer id: UUID?) -> InvoiceTax? {
        let exempt = id.flatMap { cid in customers.first { $0.id == cid }?.taxExempt } ?? false
        return taxSettings.snapshot(exempt: exempt)
    }

    /// Gives every invoice made since the last save the business's current tax (or none, when tax is off or the client is
    /// exempt). Each invoice is stamped once; invoices loaded from older files count as already stamped (no tax), so
    /// changing the settings never rewrites an old bill. Returns how many were stamped.
    @discardableResult
    public mutating func stampTaxOnNewInvoices() -> Int {
        var count = 0
        for i in invoices.indices where !invoices[i].taxStamped {
            invoices[i].stampTax(taxSnapshot(forCustomer: invoices[i].customerID))
            count += 1
        }
        return count
    }
}

// MARK: - Currency

/// How a currency is written: its narrow symbol ("$", "£", "€", "¥", "kr") and how many minor units it has
/// (2 for cents, 0 for yen). `Money.cents` always means the currency's smallest unit.
public struct Currency: Equatable, Hashable, Sendable {
    public let code: String
    public let name: String
    public let symbol: String
    public let minorUnits: Int

    public init(code: String, name: String, symbol: String, minorUnits: Int) {
        self.code = code; self.name = name; self.symbol = symbol; self.minorUnits = minorUnits
    }

    public static let usd = Currency(code: "USD", name: "US dollar", symbol: "$", minorUnits: 2)

    /// Common currencies for the picker. Dollar currencies use "$" (clients are local, as on Apple's local formatting).
    public static let all: [Currency] = [
        usd,
        Currency(code: "CAD", name: "Canadian dollar", symbol: "$", minorUnits: 2),
        Currency(code: "GBP", name: "British pound", symbol: "£", minorUnits: 2),
        Currency(code: "EUR", name: "Euro", symbol: "€", minorUnits: 2),
        Currency(code: "AUD", name: "Australian dollar", symbol: "$", minorUnits: 2),
        Currency(code: "NZD", name: "New Zealand dollar", symbol: "$", minorUnits: 2),
        Currency(code: "CHF", name: "Swiss franc", symbol: "CHF", minorUnits: 2),
        Currency(code: "SEK", name: "Swedish krona", symbol: "kr", minorUnits: 2),
        Currency(code: "NOK", name: "Norwegian krone", symbol: "kr", minorUnits: 2),
        Currency(code: "DKK", name: "Danish krone", symbol: "kr", minorUnits: 2),
        Currency(code: "ISK", name: "Icelandic króna", symbol: "kr", minorUnits: 0),
        Currency(code: "PLN", name: "Polish złoty", symbol: "zł", minorUnits: 2),
        Currency(code: "CZK", name: "Czech koruna", symbol: "Kč", minorUnits: 2),
        Currency(code: "HUF", name: "Hungarian forint", symbol: "Ft", minorUnits: 2),
        Currency(code: "RON", name: "Romanian leu", symbol: "lei", minorUnits: 2),
        Currency(code: "JPY", name: "Japanese yen", symbol: "¥", minorUnits: 0),
        Currency(code: "KRW", name: "South Korean won", symbol: "₩", minorUnits: 0),
        Currency(code: "CNY", name: "Chinese yuan", symbol: "¥", minorUnits: 2),
        Currency(code: "HKD", name: "Hong Kong dollar", symbol: "$", minorUnits: 2),
        Currency(code: "SGD", name: "Singapore dollar", symbol: "$", minorUnits: 2),
        Currency(code: "TWD", name: "New Taiwan dollar", symbol: "$", minorUnits: 2),
        Currency(code: "INR", name: "Indian rupee", symbol: "₹", minorUnits: 2),
        Currency(code: "MXN", name: "Mexican peso", symbol: "$", minorUnits: 2),
        Currency(code: "BRL", name: "Brazilian real", symbol: "R$", minorUnits: 2),
        Currency(code: "CLP", name: "Chilean peso", symbol: "$", minorUnits: 0),
        Currency(code: "ZAR", name: "South African rand", symbol: "R", minorUnits: 2),
        Currency(code: "AED", name: "UAE dirham", symbol: "AED", minorUnits: 2),
        Currency(code: "SAR", name: "Saudi riyal", symbol: "SAR", minorUnits: 2),
        Currency(code: "ILS", name: "Israeli new shekel", symbol: "₪", minorUnits: 2),
        Currency(code: "TRY", name: "Turkish lira", symbol: "₺", minorUnits: 2),
    ]

    /// A currency by ISO code. An unknown but well-formed code (three letters) is written with the code itself and 2 decimals.
    public static func forCode(_ code: String) -> Currency? {
        let c = code.trimmingCharacters(in: .whitespaces).uppercased()
        if let known = all.first(where: { $0.code == c }) { return known }
        guard c.count == 3, c.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        return Currency(code: c, name: c, symbol: c, minorUnits: 2)
    }

    // The currency `Money.formatted` uses. Set once at launch and whenever the owner changes it in Settings; USD until then.
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var value: Currency = .usd
    }
    private static let box = Box()

    /// The business currency used by `Money.formatted`. Thread-safe. Defaults to US dollars.
    public static var current: Currency {
        get { box.lock.lock(); defer { box.lock.unlock() }; return box.value }
        set { box.lock.lock(); box.value = newValue; box.lock.unlock() }
    }

    /// The same currency written so a PDF's standard fonts can show it: the symbol if it is basic Latin or one of £ € ¥,
    /// otherwise the ISO code ("INR 1,200.00").
    public var pdfSafe: Currency {
        let ok = symbol.unicodeScalars.allSatisfy { ($0.value >= 32 && $0.value < 127) || ["\u{A3}", "\u{20AC}", "\u{A5}"].contains($0) }
        return ok ? self : Currency(code: code, name: name, symbol: code, minorUnits: minorUnits)
    }

    /// Minor units in one major unit: 100 for cents, 1 for yen.
    public var minorPerMajor: Int { minorUnits == 0 ? 1 : (minorUnits == 3 ? 1000 : 100) }

    /// Reads a typed amount ("150", "1,234.50", "$12.5") into this currency's smallest unit, rounded half up.
    /// Nil when it is not a number of zero or more.
    public func parseAmount(_ text: String) -> Int? {
        var t = text.replacingOccurrences(of: symbol, with: "").replacingOccurrences(of: code, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // "1,234.50" -> "1234.50"; a lone comma is a decimal comma ("12,50").
        if t.contains(".") { t = t.replacingOccurrences(of: ",", with: "") } else { t = t.replacingOccurrences(of: ",", with: ".") }
        guard !t.isEmpty, let d = Decimal(string: t, locale: Locale(identifier: "en_US_POSIX")), d >= 0 else { return nil }
        return InvoiceTotals.roundHalfUp(d * Decimal(minorPerMajor))
    }

    /// "1,234.50" with this currency's decimals, no symbol (for exports and the amount fields).
    public func plainAmount(_ minor: Int) -> String {
        let a = abs(minor)
        let major = a / minorPerMajor
        var s = "\(minor < 0 ? "-" : "")\(major)"
        if minorUnits > 0 { s += "." + String(format: "%0\(minorUnits)ld", a % minorPerMajor) }
        return s
    }
}

/// The currency the business bills in (Settings, Tax & currency).
public struct CurrencySettings: Equatable, Codable, Sendable {
    /// ISO 4217 code, for example "USD", "CAD", "GBP", "EUR".
    public var code: String
    public var source: TaxSource

    public init(code: String = "USD", source: TaxSource = .manual) {
        self.code = code.uppercased()
        self.source = source
    }

    private enum CodingKeys: String, CodingKey { case code, source }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = (try c.decodeIfPresent(String.self, forKey: .code) ?? "USD").uppercased()
        source = (try? c.decodeIfPresent(TaxSource.self, forKey: .source)) ?? .manual
    }

    public var currency: Currency { Currency.forCode(code) ?? .usd }
}

extension AppData {
    /// The business currency. US dollars until the owner chooses one (older files keep showing dollars).
    public var currency: Currency { profile.currencySettings?.currency ?? .usd }
}
