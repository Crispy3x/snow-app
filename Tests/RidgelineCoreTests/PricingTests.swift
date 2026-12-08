import XCTest
@testable import RidgelineCore

final class PricingTests: XCTestCase {
    func testPlaceholderPricesComeFromPlanConfig() {
        XCTAssertEqual(Pricing.monthly(.free), .zero)
        XCTAssertEqual(Pricing.monthly(.solo), Money(cents: 1_499))
        XCTAssertEqual(Pricing.monthly(.crew), Money(cents: 3_900))
        XCTAssertEqual(Pricing.annualTotal(.solo), Money(cents: 14_999))
        XCTAssertEqual(Pricing.annualTotal(.crew), Money(cents: 39_000))
        XCTAssertEqual(Pricing.seasonPass, Money(cents: 12_999))
        XCTAssertEqual(Pricing.price(.crew, period: .monthly), Money(cents: 3_900))
        XCTAssertEqual(Pricing.fallbackText(.solo, billing: .monthly), "$14.99")
        XCTAssertNil(Pricing.fallbackText(.free, billing: .monthly))
        XCTAssertNil(Pricing.fallbackText(.solo, billing: .season))      // the Winter pass is Crew only
        XCTAssertEqual(Pricing.trialDays, 14)
    }

    func testYearlyIsAboutTwoMonthsFree() {
        for tier in [PlanTier.solo, .crew] {
            XCTAssertLessThan(Pricing.annualTotal(tier), Pricing.monthly(tier) * 12)
            XCTAssertLessThanOrEqual(Pricing.annualTotal(tier) - Pricing.monthly(tier) * 10, Money(dollars: 1))
        }
        // A winter of Crew on the pass costs less than six months of Crew monthly.
        XCTAssertLessThan(Pricing.seasonPass, Pricing.monthly(.crew) * 6)
    }

    func testBiggerPlansCostMoreAndAllowMore() {
        let tiers = PlanTier.allCases.sorted()
        XCTAssertEqual(tiers, [.free, .solo, .crew])
        for (a, b) in zip(tiers, tiers.dropFirst()) {
            XCTAssertLessThan(Pricing.monthly(a), Pricing.monthly(b))
            for kind in PlanLimitKind.allCases {
                let la = PlanConfig.definition(a).limits.limit(kind) ?? Int.max
                let lb = PlanConfig.definition(b).limits.limit(kind) ?? Int.max
                XCTAssertLessThanOrEqual(la, lb, "\(kind) \(a) \(b)")
            }
        }
        XCTAssertEqual(TeamRules.seatLimit(for: .free), 0)
        XCTAssertEqual(TeamRules.seatLimit(for: .solo), 1)
        XCTAssertNil(TeamRules.seatLimit(for: .crew))                      // no per-user fees, no limit
        XCTAssertEqual(TeamRules.seatText(for: .crew), "No limit on team members")
        XCTAssertEqual(TeamRules.seatText(for: .free), "Just the owner")
    }

    func testSoloStoreProducts() {
        XCTAssertEqual(StoreProducts.id(.solo, annual: false), "com.supperwise.app.solo.monthly")
        XCTAssertEqual(StoreProducts.id(.solo, annual: true), "com.supperwise.app.solo.annual")
        XCTAssertEqual(StoreProducts.plan(for: "com.supperwise.app.solo.annual")?.tier, .solo)
    }

    func testMoneyFormatting() {
        XCTAssertEqual(Money(cents: 123450).formatted, "$1,234.50")
        XCTAssertEqual(Money(cents: 5).formatted, "$0.05")
        XCTAssertEqual(Money(cents: -2500).formatted, "-$25.00")
    }
}
