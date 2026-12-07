import Foundation

/// Money stored as whole cents so totals never drift with floating point.
public struct Money: Equatable, Hashable, Comparable, Codable, Sendable {
    public var cents: Int

    public init(cents: Int) { self.cents = cents }
    public init(dollars: Int) { self.cents = dollars * 100 }

    public static let zero = Money(cents: 0)

    public static func + (l: Money, r: Money) -> Money { Money(cents: l.cents + r.cents) }
    public static func - (l: Money, r: Money) -> Money { Money(cents: l.cents - r.cents) }
    public static func * (l: Money, r: Int) -> Money { Money(cents: l.cents * r) }
    public static func < (l: Money, r: Money) -> Bool { l.cents < r.cents }

    /// Multiplies by a percentage (e.g. 80 for 80%) rounding to the nearest cent.
    public func percent(_ pct: Int) -> Money {
        let scaled = Double(cents) * Double(pct) / 100.0
        return Money(cents: Int(scaled.rounded()))
    }

    /// The amount in the business currency (`Currency.current`, US dollars unless the owner chose another).
    /// Example: "$1,234.50", "£12.00", "¥1,500". `cents` always means the currency's smallest unit.
    public var formatted: String { formatted(in: Currency.current) }

    /// The amount in a given currency: narrow symbol first (a letter symbol such as "kr" or "CHF" gets a space),
    /// comma grouping, and the currency's own number of decimals.
    public func formatted(in currency: Currency) -> String {
        let sign = cents < 0 ? "-" : ""
        let absCents = abs(cents)
        let per = currency.minorPerMajor
        let grouped = Self.group(absCents / per)
        let decimals = currency.minorUnits > 0 ? "." + String(format: "%0\(currency.minorUnits)ld", absCents % per) : ""
        let space = currency.symbol.last?.isLetter == true ? " " : ""
        return "\(sign)\(currency.symbol)\(space)\(grouped)\(decimals)"
    }

    /// The amount in the currency with this ISO code (US dollars if the code is not valid).
    public func formatted(currencyCode: String) -> String { formatted(in: Currency.forCode(currencyCode) ?? .usd) }

    private static func group(_ n: Int) -> String {
        let s = String(n)
        var out = ""
        for (i, ch) in s.reversed().enumerated() {
            if i > 0 && i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return String(out.reversed())
    }
}
