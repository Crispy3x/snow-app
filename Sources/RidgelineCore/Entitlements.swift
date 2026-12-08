import Foundation

/// What a plan can unlock. Which plan has which is data in `PlanConfig.plans` (PlanConfig.swift); this list must match
/// what the app really has, because App Review compares the paywall with the app. Put a feature here only together with
/// the code that checks it.
///
/// Where each locked feature is checked (owner's phone; team phones are never locked by the plan, employees never pay):
/// - clientPages: Tools > Winter page links and Website and tracker, the Clients page links button, Settings tracker card
/// - cardPayments: Settings > Card payments
/// - claimPacket: Proof and the client page's property actions
/// - opsReports: Reports > Storm reports and Property reports, client page > Property report
/// - importClients: Tools > Import clients, Clients > Import
/// - quickBooks: Settings > QuickBooks Online
/// - stormDispatch: Storm planner > Start from routes and Live board (crew map is on the board)
/// - automaticEmails: Settings > Automatic emails (and the report queue inside it)
/// - clientBroadcasts: Clients > Email clients, Tools > Email clients
/// - subcontractors: adding a Subcontractor, Team > Subcontractor pay (read-only when there are subs already)
/// - timesheetApproval: Team > Approve timesheets (read-only after a downgrade)
/// - rolesAndReports: custom permissions on a member's page, Tools > Custom permissions
public enum Feature: String, CaseIterable, Codable, Sendable {
    // Every plan, Free included
    case clientsAndJobs, routePlanner, proofOfService, verifiedWeather, invoicesAndQuotes, stormPlanner, timeClock
    // Solo and Crew
    case clientPages, cardPayments, claimPacket, opsReports, importClients, quickBooks
    // Crew
    case stormDispatch, automaticEmails, clientBroadcasts, subcontractors, timesheetApproval, rolesAndReports
}

extension Feature: Identifiable {
    public var id: String { rawValue }
}

public enum Entitlements {
    /// The smallest plan with the feature (PlanConfig is the source).
    public static func requiredTier(for feature: Feature) -> PlanTier { PlanConfig.lowestTier(for: feature) }

    public static func features(of tier: PlanTier) -> Set<Feature> { PlanConfig.definition(tier).features }
}

public enum SubscriptionState: Equatable, Sendable {
    /// The free trial: everything in `PlanConfig.trialTier` is unlocked.
    case trial(daysLeft: Int)
    /// A paid plan (a subscription or a Winter pass that has not ended).
    case active(PlanTier)
    /// No trial left and nothing paid: the Free plan. Nothing is deleted or hidden.
    case free
}

/// The business's plan on this device: the free trial, the best plan Apple says is paid for, and when a Winter pass ends.
/// `plan` and `seasonPassEnds` are set from StoreKit (PurchaseStore) on every launch, purchase and restore.
public struct Subscription: Equatable, Codable, Sendable {
    public var trialStart: Date?
    /// The best auto-renewing plan Apple says is active. Nil when there is none (never `.free`).
    public var plan: PlanTier?
    /// When the Winter pass (or stacked passes) ends. Nil when none was bought. Past dates are kept and simply no longer count.
    public var seasonPassEnds: Date?

    public init(trialStart: Date? = nil, plan: PlanTier? = nil, seasonPassEnds: Date? = nil) {
        self.trialStart = trialStart
        self.plan = plan
        self.seasonPassEnds = seasonPassEnds
    }

    public static func startTrial(at date: Date) -> Subscription { Subscription(trialStart: date, plan: nil) }

    /// The day the free trial ends. Nil if there never was a trial.
    public var trialEnd: Date? { trialStart.map { $0.addingTimeInterval(Double(PlanConfig.trialDays) * 86_400) } }

    /// The paid plan in force now: the better of the subscription and a Winter pass that has not ended.
    public func paidTier(now: Date) -> PlanTier? {
        var best = plan.flatMap { $0 > .free ? $0 : nil }
        if let end = seasonPassEnds, end > now, best.map({ PlanConfig.seasonPass.tier > $0 }) ?? true { best = PlanConfig.seasonPass.tier }
        return best
    }

    /// Whether a Winter pass is running now.
    public func seasonPassActive(now: Date) -> Bool { seasonPassEnds.map { $0 > now } ?? false }

    public func state(now: Date) -> SubscriptionState {
        if let paid = paidTier(now: now) { return .active(paid) }
        // Never started: the app starts the trial on first launch (AppModel), so this is only a brand-new data file
        // before that, which is treated as the start of a trial rather than locked.
        guard let start = trialStart else { return .trial(daysLeft: PlanConfig.trialDays) }
        let elapsedDays = now.timeIntervalSince(start) / 86_400
        let left = Int((Double(PlanConfig.trialDays) - elapsedDays).rounded(.up))
        return left > 0 ? .trial(daysLeft: left) : .free
    }

    /// The plan whose features and limits apply now.
    public func tier(now: Date) -> PlanTier {
        switch state(now: now) {
        case .trial: return PlanConfig.trialTier
        case .active(let t): return t
        case .free: return .free
        }
    }

    public func canUse(_ feature: Feature, now: Date) -> Bool {
        PlanConfig.definition(tier(now: now)).features.contains(feature)
    }

    public func limits(now: Date) -> PlanLimits { PlanConfig.definition(tier(now: now)).limits }
}
