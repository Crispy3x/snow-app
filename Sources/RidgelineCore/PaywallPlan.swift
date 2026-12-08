import Foundation

// The plan screen's arithmetic and words, kept out of the view so they can be tested: which plan it opens on, the four
// benefits per plan (read from PlanConfig, so they always match what the plan unlocks), "Save 16%", "about $32.50 a month",
// the "How billing works" timeline and the one status line under the headline. Prices are whatever the App Store returns;
// the view passes them in as decimals and formatted text.

/// One row on the plan screen.
public enum PaywallOption: String, CaseIterable, Sendable {
    case yearly, monthly, winter

    public var billing: PlanBilling {
        switch self {
        case .yearly: return .annual
        case .monthly: return .monthly
        case .winter: return .season
        }
    }

    /// The rows offered for a plan, in the order shown. The Winter pass is only for its own plan (Crew).
    public static func options(for tier: PlanTier) -> [PaywallOption] {
        tier == PlanConfig.seasonPass.tier ? [.yearly, .monthly, .winter] : [.yearly, .monthly]
    }
}

/// The hero and the benefits for one plan.
public struct PaywallContent: Equatable, Sendable {
    public let tier: PlanTier
    /// "Ridgeline Crew".
    public let label: String
    public let headline: String
    public let benefits: [String]

    /// How many benefits the screen lists: four, so the selected yearly row still shows above the price bar on a 6.1"
    /// iPhone at the default text size.
    public static let benefitCount = 4

    /// What each plan leads with, among the features it adds over the plan below. A feature listed here that the plan
    /// stops adding (PlanConfig changed) simply drops out.
    static let leadFeatures: [PlanTier: [Feature]] = [
        .solo: [.cardPayments, .clientPages, .claimPacket, .quickBooks],
        .crew: [.stormDispatch, .subcontractors, .automaticEmails, .timesheetApproval],
    ]

    public static func content(for tier: PlanTier) -> PaywallContent {
        let plan = PlanConfig.definition(tier)
        let below = PlanTier.allCases.sorted().last { $0 < tier }
        let belowFeatures: Set<Feature> = below.map { PlanConfig.definition($0).features } ?? []
        let added = (leadFeatures[tier] ?? []).filter { plan.features.contains($0) && !belowFeatures.contains($0) }
        var lines: [String] = []
        switch tier {
        case .crew:
            lines.append("\(TeamRules.seatText(for: tier)) or subs")
            lines += added.prefix(3).map(\.title)
            if let below, below != .free { lines.append("Everything in \(below.displayName)") }   // shown only if a feature drops out
        case .solo:
            if plan.limits.clients == nil && plan.limits.properties == nil && plan.limits.savedRoutes == nil {
                lines.append("No caps on clients, properties or routes")
            }
            lines += added.prefix(3).map(\.title)
            lines.append("You and \(TeamRules.seatText(for: tier).lowercased())")   // shown only if a feature drops out
        case .free:
            lines = plan.features.sorted { $0.rawValue < $1.rawValue }.prefix(benefitCount).map(\.title)
        }
        return PaywallContent(tier: tier, label: "Ridgeline \(plan.name)", headline: headline(tier), benefits: Array(lines.prefix(benefitCount)))
    }

    static func headline(_ tier: PlanTier) -> String {
        switch tier {
        case .crew: return "Run every storm from one phone"
        case .solo: return "Plow it, prove it, get paid"
        case .free: return "Keep your route on track"
        }
    }
}

public enum PaywallMath {
    /// "Save 16%": how much less a year costs than twelve months, rounded down so it never promises more than it saves.
    /// Nil when the yearly price saves nothing (or a price is missing).
    public static func savingsPercent(monthly: Decimal, yearly: Decimal) -> Int? {
        guard monthly > 0, yearly > 0 else { return nil }
        let twelve = monthly * 12
        guard yearly < twelve else { return nil }
        let ratio = NSDecimalNumber(decimal: (twelve - yearly) / twelve).doubleValue
        let percent = Int((ratio * 100 + 1e-9).rounded(.down))
        return percent > 0 ? percent : nil
    }

    /// A yearly price spread over twelve months, rounded to the cent ("about $32.50 a month").
    public static func perMonth(yearly: Decimal) -> Decimal { rounded(yearly / 12) }

    /// What a plan works out to per week, rounded to the cent.
    public static func perWeek(price: Decimal, billing: PlanBilling) -> Decimal {
        switch billing {
        case .annual: return rounded(price / 52)
        case .monthly: return rounded(price * 12 / 52)
        case .season: return rounded(price / 26)
        }
    }

    static func rounded(_ value: Decimal) -> Decimal {
        var input = value
        var out = Decimal()
        NSDecimalRound(&out, &input, 2, .plain)
        return out
    }

    /// When a Winter pass bought now ends: after any pass still running (PlanConfig's stacking rule).
    public static func nextPassEnd(currentPassEnds: Date?, now: Date) -> Date {
        let start = currentPassEnds.map { Swift.max($0, now) } ?? now
        return PlanConfig.seasonPassEnd(startingAt: start)
    }
}

/// How long a free trial or a billing period lasts, as the App Store reports it.
public struct PaywallPeriod: Equatable, Sendable {
    public enum Unit: String, Sendable { case day, week, month, year }
    public let value: Int
    public let unit: Unit

    public init(value: Int, unit: Unit) {
        self.value = value
        self.unit = unit
    }

    public func end(from start: Date, calendar: Calendar = .current) -> Date {
        let component: Calendar.Component
        var amount = value
        switch unit {
        case .day: component = .day
        case .week: component = .day; amount = value * 7
        case .month: component = .month
        case .year: component = .year
        }
        return calendar.date(byAdding: component, value: amount, to: start) ?? start.addingTimeInterval(Double(amount) * 86_400)
    }

    /// "7-day", "1-month": for "Includes a 7-day free trial".
    public var adjective: String { "\(value)-\(unit.rawValue)" }
}

/// One step of "How billing works".
public struct PaywallTimelineStep: Equatable, Sendable {
    public enum Kind: String, Sendable { case unlock, reminder, charge, renew, cancel, passEnd }
    public let kind: Kind
    /// Nil for "Today" (or "Anytime" for `.cancel`).
    public let date: Date?
    /// True when the date is a Winter pass day, which is shown in UTC like the pass end itself.
    public let utc: Bool
    public let title: String
    public let detail: String
}

public enum PaywallTimeline {
    /// Days before a free trial ends that the reminder goes off.
    public static let reminderDaysBefore = 2

    /// When the trial reminder would go off. Nil when that would be today or earlier (too short a trial to remind about).
    public static func reminderDate(trialEnds: Date, now: Date, calendar: Calendar = .current) -> Date? {
        guard let d = calendar.date(byAdding: .day, value: -reminderDaysBefore, to: trialEnds),
              calendar.startOfDay(for: d) > calendar.startOfDay(for: now) else { return nil }
        return d
    }

    /// The steps for what is selected. `freeTrial` only when the App Store says this Apple ID gets one for this product;
    /// `remind` only when the app will really schedule the reminder (notifications already allowed).
    public static func steps(option: PaywallOption, tierName: String, price: String, now: Date, freeTrial: PaywallPeriod?,
                             remind: Bool, currentPassEnds: Date? = nil, calendar: Calendar = .current) -> [PaywallTimelineStep] {
        switch option {
        case .winter:
            let end = PaywallMath.nextPassEnd(currentPassEnds: currentPassEnds, now: now)
            return [
                PaywallTimelineStep(kind: .unlock, date: nil, utc: false, title: "Everything in \(tierName) unlocks",
                                    detail: "One payment of \(price), charged today."),
                PaywallTimelineStep(kind: .passEnd, date: PlanConfig.seasonPassLastDay(end), utc: true, title: "Pass ends",
                                    detail: "Nothing renews and nothing is charged. You go back to Free with every record kept."),
            ]
        case .monthly, .yearly:
            let period = option == .yearly ? PaywallPeriod(value: 1, unit: .year) : PaywallPeriod(value: 1, unit: .month)
            let per = option == .yearly ? "per year" : "per month"
            let every = option == .yearly ? "yearly" : "monthly"
            if let trial = freeTrial {
                let billing = trial.end(from: now, calendar: calendar)
                var steps = [PaywallTimelineStep(kind: .unlock, date: nil, utc: false, title: "Everything in \(tierName) unlocks",
                                                 detail: "Your \(trial.adjective) free trial starts. Nothing is charged today.")]
                if remind, let r = reminderDate(trialEnds: billing, now: now, calendar: calendar) {
                    steps.append(PaywallTimelineStep(kind: .reminder, date: r, utc: false, title: "We remind you",
                                                     detail: "A notification: your trial ends in \(reminderDaysBefore) days."))
                }
                steps.append(PaywallTimelineStep(kind: .charge, date: billing, utc: false, title: "Billing starts",
                                                 detail: "\(price) \(per), unless you cancel before then. Cancel anytime in your Apple ID settings."))
                return steps
            }
            let renews = period.end(from: now, calendar: calendar)
            return [
                PaywallTimelineStep(kind: .unlock, date: nil, utc: false, title: "Everything in \(tierName) unlocks",
                                    detail: "You're charged \(price) today."),
                PaywallTimelineStep(kind: .renew, date: renews, utc: false, title: "Renews \(every)",
                                    detail: "\(price) again, unless you cancel at least 24 hours before."),
                PaywallTimelineStep(kind: .cancel, date: nil, utc: false, title: "Cancel anytime in your Apple ID settings",
                                    detail: "\(tierName) stays on until the period you paid for ends."),
            ]
        }
    }
}

/// The plan screen's opening choice.
public enum PaywallSelection {
    /// Which plan the screen opens on: the plan a locked feature asked for; else Solo for a Solo trial pick; else Crew.
    /// Free is never opened on (there is nothing to buy).
    public static func initialTier(highlight: PlanTier?, state: SubscriptionState, chosenPlan: PlanTier?) -> PlanTier {
        if let highlight, highlight != .free { return highlight }
        switch state {
        case .active: return .crew                      // on Crew it is their plan; on Solo it is the step up
        case .trial: return chosenPlan == .solo ? .solo : .crew
        case .free: return .crew
        }
    }

    /// The row selected when a plan is shown: yearly, the best value.
    public static func initialOption(for tier: PlanTier) -> PaywallOption { .yearly }
}

extension AppData {
    /// The one line under the headline: the trial's days left, the plan in force, or how close Free is to its limit.
    /// Nil when there is nothing worth saying.
    public func paywallStatusLine(now: Date) -> String? {
        switch subscription.state(now: now) {
        case .trial(let days):
            return "Free trial: \(days) day\(days == 1 ? "" : "s") left"
        case .active(let t):
            if let end = subscription.seasonPassEnds, end > now, (subscription.plan ?? .free) < t {
                let f = DateFormatter()
                f.dateFormat = "MMMM d"
                f.timeZone = TimeZone(identifier: "UTC")
                f.locale = Locale(identifier: "en_US_POSIX")
                return "Winter pass: \(t.displayName) until \(f.string(from: PlanConfig.seasonPassLastDay(end)))"
            }
            return "You're on \(t.displayName)"
        case .free:
            // The limit nearest to full, as "12 of 15 clients used on Free".
            let near = PlanLimitKind.allCases.compactMap { kind -> (PlanLimitKind, Int, Int)? in
                guard let limit = planLimit(kind, now: now), limit > 0 else { return nil }
                return (kind, planUsage(kind), limit)
            }
            .max { Double($0.1) / Double($0.2) < Double($1.1) / Double($1.2) }
            guard let near, near.1 > 0 else { return "You're on Free" }
            return "\(near.1) of \(near.2) \(near.0.noun(near.2)) used on Free"
        }
    }
}
