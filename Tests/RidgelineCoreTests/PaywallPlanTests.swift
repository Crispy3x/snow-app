import XCTest
@testable import RidgelineCore

/// The plan screen's arithmetic and words: savings, per-month and per-week prices, the billing timeline, the Winter pass
/// end, which plan it opens on and the status line.
final class PaywallPlanTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    private lazy var now = date(2026, 12, 8)

    func testSavingsRoundDownAndNeverPromiseTooMuch() {
        // Crew placeholder: $39/mo against $390/yr is 16.67% off, shown as 16%.
        XCTAssertEqual(PaywallMath.savingsPercent(monthly: Decimal(string: "39")!, yearly: Decimal(string: "390")!), 16)
        XCTAssertEqual(PaywallMath.savingsPercent(monthly: Decimal(string: "14.99")!, yearly: Decimal(string: "149.99")!), 16)
        // Lumen-like prices: $7.99/mo against $44.99/yr.
        XCTAssertEqual(PaywallMath.savingsPercent(monthly: Decimal(string: "7.99")!, yearly: Decimal(string: "44.99")!), 53)
        // Exactly half off is 50, not 49.
        XCTAssertEqual(PaywallMath.savingsPercent(monthly: 10, yearly: 60), 50)
        // No saving, or prices missing: no pill.
        XCTAssertNil(PaywallMath.savingsPercent(monthly: 10, yearly: 120))
        XCTAssertNil(PaywallMath.savingsPercent(monthly: 10, yearly: 130))
        XCTAssertNil(PaywallMath.savingsPercent(monthly: 0, yearly: 100))
        XCTAssertNil(PaywallMath.savingsPercent(monthly: 10, yearly: 119.5))   // under 1%
    }

    func testPerMonthAndPerWeek() {
        XCTAssertEqual(PaywallMath.perMonth(yearly: 390), Decimal(string: "32.5"))
        XCTAssertEqual(PaywallMath.perMonth(yearly: Decimal(string: "149.99")!), Decimal(string: "12.5"))
        XCTAssertEqual(PaywallMath.perWeek(price: Decimal(string: "44.99")!, billing: .annual), Decimal(string: "0.87"))
        XCTAssertEqual(PaywallMath.perWeek(price: Decimal(string: "7.99")!, billing: .monthly), Decimal(string: "1.84"))
    }

    func testOptionsPerTier() {
        XCTAssertEqual(PaywallOption.options(for: .crew), [.yearly, .monthly, .winter])
        XCTAssertEqual(PaywallOption.options(for: .solo), [.yearly, .monthly])
        XCTAssertEqual(PaywallOption.winter.billing, .season)
        XCTAssertEqual(PaywallOption.yearly.billing, .annual)
        // Every row offered has a product on sale.
        for tier in [PlanTier.solo, .crew] {
            for o in PaywallOption.options(for: tier) { XCTAssertNotNil(PlanConfig.productOnSale(tier, billing: o.billing), "\(tier) \(o)") }
        }
    }

    func testBenefitsComeFromThePlan() {
        let crew = PaywallContent.content(for: .crew)
        XCTAssertEqual(crew.label, "Ridgeline Crew")
        XCTAssertEqual(crew.headline, "Run every storm from one phone")
        XCTAssertEqual(crew.benefits, ["No limit on team members or subs", "Storm dispatch, live board and crew map",
                                       "Subcontractors and their pay", "Automatic client emails"])
        let solo = PaywallContent.content(for: .solo)
        XCTAssertEqual(solo.label, "Ridgeline Solo")
        XCTAssertEqual(solo.benefits, ["No caps on clients, properties or routes", "Card payments on invoices",
                                       "Client pages and website tracker", "Claim packet PDF"])
        // Every feature named is one the plan really adds over the plan below.
        for tier in [PlanTier.solo, .crew] {
            let below = PlanConfig.definition(tier == .crew ? .solo : .free).features
            for f in PaywallContent.leadFeatures[tier] ?? [] {
                XCTAssertTrue(PlanConfig.definition(tier).features.contains(f) && !below.contains(f), "\(tier) \(f)")
            }
            XCTAssertLessThanOrEqual(PaywallContent.content(for: tier).benefits.count, PaywallContent.benefitCount)
            XCTAssertEqual(PaywallContent.benefitCount, 4)
        }
    }

    func testOpensOnThePlanAsked() {
        XCTAssertEqual(PaywallSelection.initialTier(highlight: .solo, state: .free, chosenPlan: nil), .solo)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: .crew, state: .active(.solo), chosenPlan: nil), .crew)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: .free, state: .free, chosenPlan: nil), .crew)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: nil, state: .free, chosenPlan: nil), .crew)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: nil, state: .trial(daysLeft: 9), chosenPlan: .solo), .solo)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: nil, state: .trial(daysLeft: 9), chosenPlan: .free), .crew)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: nil, state: .active(.solo), chosenPlan: nil), .crew)
        XCTAssertEqual(PaywallSelection.initialTier(highlight: nil, state: .active(.crew), chosenPlan: nil), .crew)
        XCTAssertEqual(PaywallSelection.initialOption(for: .crew), .yearly)
    }

    func testRenewingTimelineWithoutTrial() {
        let steps = PaywallTimeline.steps(option: .yearly, tierName: "Crew", price: "$390.00", now: now, freeTrial: nil,
                                          remind: true, calendar: utc)
        XCTAssertEqual(steps.map(\.kind), [.unlock, .renew, .cancel])
        XCTAssertNil(steps[0].date)
        XCTAssertEqual(steps[0].title, "Everything in Crew unlocks")
        XCTAssertEqual(steps[0].detail, "You're charged $390.00 today.")
        XCTAssertEqual(steps[1].date, date(2027, 12, 8))
        XCTAssertEqual(steps[1].title, "Renews yearly")
        // No trial: never a reminder, never "not charged today".
        XCTAssertFalse(steps.contains { $0.detail.contains("Nothing is charged") })
        let monthly = PaywallTimeline.steps(option: .monthly, tierName: "Solo", price: "$14.99", now: now, freeTrial: nil,
                                            remind: false, calendar: utc)
        XCTAssertEqual(monthly[1].date, date(2027, 1, 8))
        XCTAssertEqual(monthly[1].title, "Renews monthly")
    }

    func testTrialTimelineOnlyRemindsWhenScheduled() {
        let week = PaywallPeriod(value: 1, unit: .week)
        let reminded = PaywallTimeline.steps(option: .yearly, tierName: "Crew", price: "$390.00", now: now, freeTrial: week,
                                             remind: true, calendar: utc)
        XCTAssertEqual(reminded.map(\.kind), [.unlock, .reminder, .charge])
        XCTAssertEqual(reminded[0].detail, "Your 1-week free trial starts. Nothing is charged today.")
        XCTAssertEqual(reminded[1].date, date(2026, 12, 13))
        XCTAssertEqual(reminded[2].date, date(2026, 12, 15))
        XCTAssertTrue(reminded[2].detail.hasPrefix("$390.00 per year, unless you cancel before then."))
        // Notifications not allowed: no reminder step is promised.
        let quiet = PaywallTimeline.steps(option: .yearly, tierName: "Crew", price: "$390.00", now: now, freeTrial: week,
                                          remind: false, calendar: utc)
        XCTAssertEqual(quiet.map(\.kind), [.unlock, .charge])
        // A trial too short to remind about.
        let short = PaywallTimeline.steps(option: .monthly, tierName: "Crew", price: "$39.00", now: now,
                                          freeTrial: PaywallPeriod(value: 2, unit: .day), remind: true, calendar: utc)
        XCTAssertEqual(short.map(\.kind), [.unlock, .charge])
        XCTAssertEqual(PaywallPeriod(value: 1, unit: .month).end(from: now, calendar: utc), date(2027, 1, 8))
        XCTAssertEqual(PaywallPeriod(value: 14, unit: .day).adjective, "14-day")
    }

    func testWinterPassTimelineEndsApril30AndNeverRenews() {
        let steps = PaywallTimeline.steps(option: .winter, tierName: "Crew", price: "$129.99", now: now, freeTrial: nil,
                                          remind: true, calendar: utc)
        XCTAssertEqual(steps.map(\.kind), [.unlock, .passEnd])
        XCTAssertEqual(steps[0].detail, "One payment of $129.99, charged today.")
        XCTAssertTrue(steps[1].utc)
        XCTAssertEqual(utc.dateComponents([.year, .month, .day], from: steps[1].date!), DateComponents(year: 2027, month: 4, day: 30))
        XCTAssertTrue(steps[1].detail.hasPrefix("Nothing renews and nothing is charged."))
        // A second pass bought while one runs covers the next winter.
        let stacked = PaywallTimeline.steps(option: .winter, tierName: "Crew", price: "$129.99", now: now, freeTrial: nil,
                                            remind: false, currentPassEnds: date(2027, 5, 1, 0), calendar: utc)
        XCTAssertEqual(utc.dateComponents([.year, .month, .day], from: stacked[1].date!), DateComponents(year: 2028, month: 4, day: 30))
        // Bought in March: at least 60 days, so the next April 30.
        XCTAssertEqual(PaywallMath.nextPassEnd(currentPassEnds: nil, now: date(2027, 3, 15)), date(2028, 5, 1, 0))
    }

    func testStatusLine() {
        var d = AppData()
        try? d.startOwnerSessionWithoutLogin(now: now)
        d.subscription = Subscription(trialStart: now.addingTimeInterval(-5 * 86_400))
        XCTAssertEqual(d.paywallStatusLine(now: now), "Free trial: 9 days left")
        d.subscription = Subscription(trialStart: now.addingTimeInterval(-40 * 86_400), plan: .solo)
        XCTAssertEqual(d.paywallStatusLine(now: now), "You're on Solo")
        d.subscription = Subscription(trialStart: now.addingTimeInterval(-40 * 86_400), seasonPassEnds: date(2027, 5, 1, 0))
        XCTAssertEqual(d.paywallStatusLine(now: now), "Winter pass: Crew until April 30")
        d.subscription = Subscription(trialStart: now.addingTimeInterval(-40 * 86_400))
        XCTAssertEqual(d.paywallStatusLine(now: now), "You're on Free")
        for i in 0..<12 {
            let c = Customer(name: "Client \(i)", phone: "")
            d.customers.append(c)
            d.sites.append(Site(customerID: c.id, address: "\(i) Birch Ln"))
        }
        XCTAssertEqual(d.paywallStatusLine(now: now), "12 of 15 clients used on Free")
    }
}
