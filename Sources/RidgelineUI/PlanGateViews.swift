#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Ridgeline Ops Pro, phase 9: what a locked feature or a full plan shows. Never a crash, never a lost record: a friendly
// card that says what the feature does, which plan has it, that everything already entered is kept, and opens the plans.
// The rules are in RidgelineCore/PlanAccess.swift; which plan has what is in RidgelineCore/PlanConfig.swift.

private struct PlanReadOnlyKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True on a screen kept to look at after a downgrade (subcontractor pay, approved timesheets): buttons that change
    /// records are hidden; exports stay.
    var planReadOnly: Bool {
        get { self[PlanReadOnlyKey.self] }
        set { self[PlanReadOnlyKey.self] = newValue }
    }
}

/// The small purple pill with a lock and the plan's name, next to a locked row's title.
struct PlanLockPill: View {
    let tier: PlanTier
    var body: some View {
        Label(tier.displayName, systemImage: "lock.fill").labelStyle(.titleAndIcon)
            .font(.caption.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Color.purple, in: Capsule())
            .accessibilityLabel("Needs the \(tier.displayName) plan")
    }
}

/// The card shown in place of a locked feature.
struct PlanLockedCard: View {
    let feature: Feature
    @Environment(AppModel.self) private var model
    @State private var showPlans = false

    private var tier: PlanTier { Entitlements.requiredTier(for: feature) }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    IconTile(icon: "lock.fill", tint: .purple, size: 52)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(feature.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                        PlanLockPill(tier: tier)
                    }
                    Spacer(minLength: 0)
                }
                Text(feature.pitch).font(.title3).fixedSize(horizontal: false, vertical: true)
                Text(keptLine).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.data.isOwnerSession {
                    PrimaryActionButton(title: "See \(tier.displayName) and the other plans", icon: "sparkles") { showPlans = true }
                } else {
                    Text("Ask the business owner about the \(tier.displayName) plan. You never pay.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $showPlans) { PlanPaywallSheet(highlight: tier) }
    }

    private var keptLine: String {
        "Part of \(tier.displayName)\(tier == .solo ? " and Crew" : ""). Nothing you have entered is deleted or changed while it is locked."
    }
}

/// A sheet with the locked card, for a locked button (Start from routes, Live board, Add a subcontractor).
struct PlanUpsellSheet: View {
    let feature: Feature
    var title: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title ?? feature.title).font(.title3.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) { PlanLockedCard(feature: feature) }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// The card shown when a plan's limit is reached (one more client, property, saved route or team member).
struct PlanLimitCard: View {
    let error: PlanLimitError
    @Environment(AppModel.self) private var model
    @State private var showPlans = false

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    IconTile(icon: icon, tint: .purple, size: 52)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                        Text(model.data.planUsageText(error.kind, now: Date())).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(error.message).font(.title3).fixedSize(horizontal: false, vertical: true)
                if model.data.isOwnerSession {
                    PrimaryActionButton(title: "See \(error.upgradeTier.displayName) and the other plans", icon: "sparkles") { showPlans = true }
                }
            }
        }
        .sheet(isPresented: $showPlans) { PlanPaywallSheet(highlight: error.upgradeTier) }
    }

    private var headline: String {
        switch error.kind {
        case .client: return "Your plan's clients are full"
        case .property: return "Your plan's properties are full"
        case .savedRoute: return "Your plan's saved routes are full"
        case .seat: return error.limit == 0 ? "Free is for the owner alone" : "Your plan's team is full"
        }
    }

    private var icon: String {
        switch error.kind {
        case .client: return "person.crop.circle.badge.plus"
        case .property: return "house.fill"
        case .savedRoute: return "point.topleft.down.to.point.bottomright.curvepath"
        case .seat: return "person.2.fill"
        }
    }
}

/// A sheet with the limit card (shown instead of a form that would add past the limit).
struct PlanLimitSheet: View {
    let error: PlanLimitError
    var title = "Plan limit"
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close", action: onClose)
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) { PlanLimitCard(error: error) }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// One row for a locked feature in a list of cards (Settings): the title, the plan's pill, and the upsell on tap.
struct PlanLockedRow: View {
    let feature: Feature
    @State private var showUpsell = false

    var body: some View {
        Button { showUpsell = true } label: {
            Card(padding: 12) {
                HStack(spacing: 14) {
                    IconTile(icon: "lock.fill", tint: .purple, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(feature.title).font(.title3.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        PlanLockPill(tier: Entitlements.requiredTier(for: feature))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showUpsell) { PlanUpsellSheet(feature: feature) }
    }
}

/// A gate for a card in a list (the Settings cards): the card when the plan has the feature, else one locked row
/// (or the full locked card with `compact: false`). Team phones always get the card (it hides itself if not theirs).
struct PlanGate<Content: View>: View {
    let feature: Feature
    var compact = true
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.canUse(feature) {
            content
        } else if compact {
            PlanLockedRow(feature: feature)
        } else {
            PlanLockedCard(feature: feature)
        }
    }
}

/// A whole page that needs a plan feature: the page when the plan has it; read-only with a banner when the feature was
/// downgraded and has records worth keeping (`allowReadOnly`); otherwise a page with the locked card.
struct PlanGatedPage<Content: View>: View {
    let feature: Feature
    let title: String
    let icon: String
    var allowReadOnly = false
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.canUse(feature) {
            content
        } else if allowReadOnly && model.data.planReadOnly(feature, now: Date()) {
            VStack(spacing: 0) {
                PlanReadOnlyBanner(feature: feature).padding(.horizontal, 16).padding(.top, 8)
                content.environment(\.planReadOnly, true)
            }
            .background(Look.page.ignoresSafeArea())
        } else {
            AppPage(title: title, icon: icon) { PlanLockedCard(feature: feature) }
        }
    }
}

/// The line on top of a read-only page.
struct PlanReadOnlyBanner: View {
    let feature: Feature
    @Environment(AppModel.self) private var model
    @State private var showPlans = false

    var body: some View {
        let tier = Entitlements.requiredTier(for: feature)
        Button { if model.data.isOwnerSession { showPlans = true } } label: {
            HStack(spacing: 12) {
                Image(systemName: "eye.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Read-only on your plan").font(.headline).foregroundStyle(.primary)
                    Text("Everything is kept and can be exported. \(tier.displayName) lets you change it again.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                PlanLockPill(tier: tier)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.purple.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showPlans) { PlanPaywallSheet(highlight: tier) }
    }
}

/// The plans in a sheet, with a close button.
struct PlanPaywallSheet: View {
    var highlight: PlanTier?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Plans").font(.title3.weight(.medium))
                    Spacer()
                    CircleButton(icon: "xmark", label: "Close") { dismiss() }
                }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
                SubscriptionView(highlight: highlight)
            }
            .background(Look.page.ignoresSafeArea())
            .hideNavBar()
        }
    }
}
#endif
