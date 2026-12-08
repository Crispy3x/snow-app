import Foundation

// Ridgeline Ops Pro, phase 9: applying the plan (PlanConfig.swift) to the business's data.
//
// Rules:
// - The plan is the owner's (bought with the owner's Apple ID). Team phones are never locked by it: employees never pay,
//   and a team phone has no App Store purchase to check. Gates and limits apply on the owner's phone only.
// - A limit stops adding more; it never removes, hides or locks what is already there. A business over a limit after a
//   downgrade keeps every client, property, route and team member working.
// - A locked feature's records are kept. Screens whose records matter after a downgrade (subcontractor pay, approved
//   timesheets) open read-only instead of locked.
// - Things that arrive on their own (client requests, team sync, imports already done) are never blocked.

/// Why something could not be added.
public struct PlanLimitError: Error, Equatable, Sendable {
    public let kind: PlanLimitKind
    public let limit: Int
    public let tier: PlanTier

    public init(kind: PlanLimitKind, limit: Int, tier: PlanTier) {
        self.kind = kind
        self.limit = limit
        self.tier = tier
    }

    /// The smallest plan with room for one more.
    public var upgradeTier: PlanTier {
        PlanTier.allCases.sorted().first { t in
            t > tier && (PlanConfig.definition(t).limits.limit(kind).map { $0 > limit } ?? true)
        } ?? .crew
    }

    public var message: String {
        let what = kind == .seat
            ? (limit == 0 ? "The \(tier.displayName) plan is for the owner on their own" : "The \(tier.displayName) plan includes \(limit) \(kind.noun(limit))")
            : "The \(tier.displayName) plan includes up to \(limit) \(kind.noun(limit))"
        return "\(what). Everything you have stays; \(upgradeTier.displayName) lets you add more."
    }
}

extension PlanLimitError: LocalizedError {
    public var errorDescription: String? { message }
}

extension AppData {
    /// The plan whose features and limits apply on this phone now.
    public func planTier(now: Date) -> PlanTier { subscription.tier(now: now) }

    /// Whether the plan applies on this phone: only the owner's. Team phones are never locked by the plan.
    public var planEnforced: Bool { isOwnerSession }

    /// May this phone use the feature under the plan? Permissions (who may) are separate: see `allows(_:)`.
    public func planAllows(_ feature: Feature, now: Date) -> Bool {
        !planEnforced || subscription.canUse(feature, now: now)
    }

    /// The plan's limit, nil for none (and always nil on a team phone).
    public func planLimit(_ kind: PlanLimitKind, now: Date) -> Int? {
        planEnforced ? subscription.limits(now: now).limit(kind) : nil
    }

    /// What counts against each limit.
    public func planUsage(_ kind: PlanLimitKind) -> Int {
        switch kind {
        case .seat: return employeeCount
        case .client: return customers.filter { !$0.isLead }.count
        case .property: return sites.count
        case .savedRoute: return savedRoutes.count
        }
    }

    /// How many more fit, nil for no limit. Zero (never negative) when over the limit after a downgrade.
    public func planRoom(_ kind: PlanLimitKind, now: Date) -> Int? {
        planLimit(kind, now: now).map { Swift.max(0, $0 - planUsage(kind)) }
    }

    /// Nil when `count` more may be added; otherwise why not.
    public func planBlocksAdding(_ kind: PlanLimitKind, count: Int = 1, now: Date) -> PlanLimitError? {
        guard count > 0, let limit = planLimit(kind, now: now), planUsage(kind) + count > limit else { return nil }
        return PlanLimitError(kind: kind, limit: limit, tier: planTier(now: now))
    }

    /// Whether a locked feature still has records that should open read-only rather than locked.
    public func planHasRecords(_ feature: Feature) -> Bool {
        switch feature {
        case .subcontractors: return !subcontractors.isEmpty || !subPayments.isEmpty
        case .timesheetApproval: return !timesheetWeeks.isEmpty
        case .opsReports: return !visitLog.entries.isEmpty
        default: return false
        }
    }

    /// Locked by the plan but kept to look at: show it without the buttons that change things.
    public func planReadOnly(_ feature: Feature, now: Date) -> Bool {
        !planAllows(feature, now: now) && planHasRecords(feature)
    }

    /// One line for Settings and the paywall: "12 of 15 clients", "3 team members (no limit)".
    public func planUsageText(_ kind: PlanLimitKind, now: Date) -> String {
        let used = planUsage(kind)
        guard let limit = planLimit(kind, now: now) else { return "\(used) \(kind.noun(used))" }
        if limit == 0 { return used == 0 ? "Owner only" : "\(used) \(kind.noun(used)), owner only on this plan" }
        return "\(used) of \(limit) \(kind.noun(limit))"
    }
}
