import Foundation

/// The plans, smallest first. `rank` orders them so a bigger plan unlocks everything a smaller one does.
public enum PlanTier: String, Codable, CaseIterable, Sendable, Comparable {
    case solo, pro, max

    public var displayName: String {
        switch self {
        case .solo: return "Solo"
        case .pro: return "Pro"
        case .max: return "Max"
        }
    }

    public var rank: Int {
        switch self {
        case .solo: return 0
        case .pro: return 1
        case .max: return 2
        }
    }

    public static func < (a: PlanTier, b: PlanTier) -> Bool { a.rank < b.rank }
}

public enum BillingPeriod: String, Codable, Sendable {
    case monthly, annual
}

/// Ridgeline Ops list prices in US dollars. One flat price per plan for the whole business: office seats are free and
/// employees never pay. The App Store charges whatever is set in App Store Connect, so set these same prices there.
/// Change them here only.
///
/// | Plan | Crew phones | Monthly | Yearly (2 months free) |
/// |------|-------------|---------|------------------------|
/// | Solo | 1           | $29.99  | $299.99                |
/// | Pro  | 5           | $64.99  | $649.99                |
/// | Max  | 15          | $149.99 | $1,499.99              |
/// | Fleet| 16+         | quote, billed on the web, never below `fleetMinimumPerExtraPhone` per phone above Max |
public enum Pricing {
    public static let trialDays = 14
    public static func monthly(_ tier: PlanTier) -> Money {
        switch tier {
        case .solo: return Money(cents: 2_999)
        case .pro: return Money(cents: 6_499)
        case .max: return Money(cents: 14_999)
        }
    }

    /// Total charged per year when billed yearly: about ten months' price, so two months free.
    public static func annualTotal(_ tier: PlanTier) -> Money {
        switch tier {
        case .solo: return Money(cents: 29_999)
        case .pro: return Money(cents: 64_999)
        case .max: return Money(cents: 149_999)
        }
    }

    /// The yearly price spread over twelve months, rounded down to the cent.
    public static func annualPerMonth(_ tier: PlanTier) -> Money {
        Money(cents: annualTotal(tier).cents / 12)
    }

    public static func price(_ tier: PlanTier, period: BillingPeriod) -> Money {
        switch period {
        case .monthly: return monthly(tier)
        case .annual: return annualTotal(tier)
        }
    }

    /// Fleet (more than Max's phones) is sold by quote. This is the lowest price per extra phone a quote may use.
    public static let fleetMinimumPerExtraPhone = Money(dollars: 8)
}
