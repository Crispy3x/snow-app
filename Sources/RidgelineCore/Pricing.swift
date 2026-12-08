import Foundation

/// The plans, smallest first. `rank` orders them so a bigger plan unlocks everything a smaller one does.
///
/// Saved data from before phase 9 says "solo", "pro" or "max": Pro and Max were the team plans and now read as Crew
/// (which has everything they had and no employee limit). Anything unknown reads as Free, and the App Store check on the
/// next launch puts the right plan back.
public enum PlanTier: String, CaseIterable, Sendable, Comparable, Codable {
    case free, solo, crew

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PlanTier.fromSaved(raw)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// Reads a plan name saved by any version of the app.
    public static func fromSaved(_ raw: String) -> PlanTier {
        switch raw.lowercased() {
        case "solo": return .solo
        case "crew", "pro", "max": return .crew
        default: return .free
        }
    }

    public var displayName: String { PlanConfig.definition(self).name }

    public var rank: Int {
        switch self {
        case .free: return 0
        case .solo: return 1
        case .crew: return 2
        }
    }

    public static func < (a: PlanTier, b: PlanTier) -> Bool { a.rank < b.rank }
}

public enum BillingPeriod: String, Codable, Sendable {
    case monthly, annual
}

/// Placeholder list prices, read from PlanConfig. The App Store charges whatever is set in App Store Connect and the
/// paywall shows Apple's price; these are only the text shown while the App Store has not answered, and what the website
/// and the assistant allowance assume. Change them in PlanConfig.swift only.
public enum Pricing {
    public static var trialDays: Int { PlanConfig.trialDays }

    /// The placeholder text for a plan and billing ("$14.99"), nil for Free.
    public static func fallbackText(_ tier: PlanTier, billing: PlanBilling) -> String? {
        switch billing {
        case .monthly: return PlanConfig.definition(tier).fallbackMonthly
        case .annual: return PlanConfig.definition(tier).fallbackAnnual
        case .season: return tier == PlanConfig.seasonPass.tier ? PlanConfig.seasonPass.fallbackPrice : nil
        }
    }

    /// The placeholder as money ("$14.99" is 1,499 cents). Zero for Free.
    public static func fallbackMoney(_ tier: PlanTier, billing: PlanBilling) -> Money {
        guard let text = fallbackText(tier, billing: billing) else { return .zero }
        let digits = text.filter { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value.isFinite else { return .zero }
        return Money(cents: Int((value * 100).rounded()))
    }

    public static func monthly(_ tier: PlanTier) -> Money { fallbackMoney(tier, billing: .monthly) }
    public static func annualTotal(_ tier: PlanTier) -> Money { fallbackMoney(tier, billing: .annual) }
    public static var seasonPass: Money { fallbackMoney(PlanConfig.seasonPass.tier, billing: .season) }

    public static func price(_ tier: PlanTier, period: BillingPeriod) -> Money {
        switch period {
        case .monthly: return monthly(tier)
        case .annual: return annualTotal(tier)
        }
    }
}
