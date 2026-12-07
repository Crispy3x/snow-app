import XCTest
@testable import RidgelineCore

final class PricingTests: XCTestCase {
    func testListPrices() {
        XCTAssertEqual(Pricing.monthly(.solo), Money(cents: 2_999))
        XCTAssertEqual(Pricing.monthly(.pro), Money(cents: 6_499))
        XCTAssertEqual(Pricing.monthly(.max), Money(cents: 14_999))
        XCTAssertEqual(Pricing.annualTotal(.solo), Money(cents: 29_999))
        XCTAssertEqual(Pricing.annualTotal(.pro), Money(cents: 64_999))
        XCTAssertEqual(Pricing.annualTotal(.max), Money(cents: 149_999))
        XCTAssertEqual(Pricing.price(.pro, period: .monthly), Money(cents: 6_499))
        XCTAssertEqual(Pricing.price(.pro, period: .annual), Money(cents: 64_999))
    }

    func testYearlyIsAboutTwoMonthsFree() {
        for tier in PlanTier.allCases {
            let twelve = Pricing.monthly(tier) * 12
            let ten = Pricing.monthly(tier) * 10
            XCTAssertLessThan(Pricing.annualTotal(tier), twelve)
            XCTAssertLessThanOrEqual(Pricing.annualTotal(tier) - ten, Money(dollars: 1))
            XCTAssertEqual(Pricing.annualPerMonth(tier), Money(cents: Pricing.annualTotal(tier).cents / 12))
        }
        XCTAssertEqual(Pricing.annualPerMonth(.max), Money(cents: 12_499))
    }

    func testBiggerPlansCostMoreAndAllowMorePhones() {
        let tiers = PlanTier.allCases.sorted()
        XCTAssertEqual(tiers, [.solo, .pro, .max])
        for (a, b) in zip(tiers, tiers.dropFirst()) {
            XCTAssertLessThan(Pricing.monthly(a), Pricing.monthly(b))
            XCTAssertLessThan(TeamRules.employeeLimit(for: a), TeamRules.employeeLimit(for: b))
        }
        XCTAssertEqual(TeamRules.employeeLimit(for: .solo), 1)
        XCTAssertEqual(TeamRules.employeeLimit(for: .pro), 5)
        XCTAssertEqual(TeamRules.employeeLimit(for: .max), 15)
        XCTAssertEqual(Pricing.fleetMinimumPerExtraPhone, Money(dollars: 8))
    }

    func testSoloUnlocksEverythingButProAndMaxFeatures() {
        let solo = Subscription(trialStart: nil, plan: .solo)
        let pro = Subscription(trialStart: nil, plan: .pro)
        let max = Subscription(trialStart: nil, plan: .max)
        for f in Feature.allCases {
            let tier = Entitlements.requiredTier(for: f)
            XCTAssertEqual(solo.canUse(f, now: Date()), tier == .solo, f.rawValue)
            XCTAssertEqual(pro.canUse(f, now: Date()), tier != .max, f.rawValue)
            XCTAssertTrue(max.canUse(f, now: Date()), f.rawValue)
        }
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
