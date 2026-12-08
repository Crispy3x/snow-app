#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(StoreKit)
import StoreKit
#endif

// MARK: - The plan screen (phase 9)

/// The plans, the free trial, the Winter pass and what each plan includes. Plans are bought only with the Apple ID, in the
/// app: there is no link to buy anywhere else (App Review guideline 3.1.1). Prices are Apple's (StoreKit `displayPrice`);
/// PlanConfig's placeholder prices show only until the App Store answers, marked as estimates. Everything on this screen
/// comes from PlanConfig, so it always matches what the app unlocks.
struct SubscriptionView: View {
    /// The plan to open on (an upsell card passes the plan that has the feature).
    var highlight: PlanTier?
    @Environment(AppModel.self) private var model
    @State private var tier: PlanTier = .crew
    @State private var billing: PlanBilling = .monthly
    @State private var loaded = false

    private var state: SubscriptionState { model.subscriptionState }
    private var tint: Color { Theme.accent(model.data.profile.accentColor) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                statusCard
                SectionLabel(text: "Choose a plan").padding(.top, 4)
                ForEach(PlanConfig.plans, id: \.tier) { planCard($0) }
                if tier != .free {
                    Card { VStack(spacing: 16) { billingPicker; purchaseArea } }
                }
                comparison
                Text("When a plan or a Winter pass ends, the business goes back to Free. Nothing is deleted: records past Free's limits stay, and you can still look at them. Your employees never pay.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                legalLinks
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 110)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)   // nil in normal use
        .onAppear {
            guard !loaded else { return }
            loaded = true
            tier = highlight ?? suggestedTier
            if tier == .free { tier = .solo }
        }
        .background(Look.page)
    }

    /// What the screen opens on: the plan in force, the one picked at sign-up during the trial, else Solo.
    private var suggestedTier: PlanTier {
        switch state {
        case .active(let t): return t
        case .trial: return model.data.profile.chosenPlan.flatMap { $0 == .free ? nil : $0 } ?? .crew
        case .free: return .solo
        }
    }

    // MARK: header and status

    private var header: some View {
        HStack {
            Label(model.data.companyName.isEmpty ? "Ridgeline Ops" : model.data.companyName, systemImage: "creditcard")
                .font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            Text(badge).font(.title3.weight(.medium)).foregroundStyle(tint).padding(.horizontal, 18).padding(.vertical, 12)
                .background(tint.opacity(0.15), in: Capsule()).overlay(Capsule().stroke(tint.opacity(0.5), lineWidth: 1))
        }
    }

    private var badge: String {
        switch state {
        case .trial: return "Free trial"
        case .active(let t): return t.displayName
        case .free: return "Free"
        }
    }

    private var statusText: String {
        switch state {
        case .trial(let days): return "Free trial, \(days) day\(days == 1 ? "" : "s") left"
        case .active(let t): return model.data.subscription.seasonPassActive(now: Date()) && (model.data.subscription.plan ?? .free) < t
            ? "\(t.displayName) (Winter pass)" : "\(t.displayName) plan"
        case .free: return "Free plan"
        }
    }

    private var statusCard: some View {
        let sub = model.data.subscription
        let limited = PlanLimitKind.allCases.filter { model.data.planLimit($0, now: Date()) != nil }
        return Card {
            VStack(spacing: 14) {
                HStack { CapsLabel(text: "Status"); Spacer(); Text(statusText).font(.title3.weight(.semibold)) }
                if case .trial = state, let end = sub.trialEnd {
                    RowDivider()
                    HStack { CapsLabel(text: "Trial ends"); Spacer(); Text(end.formatted(date: .long, time: .omitted)).font(.title3.weight(.semibold)) }
                    Text("Everything in Crew is unlocked during the trial. If you don't pick a plan, you stay on Free with all your records.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let end = sub.seasonPassEnds {
                    RowDivider()
                    HStack {
                        CapsLabel(text: "Winter pass")
                        Spacer()
                        Text("\(end > Date() ? "Until" : "Ended") \(Self.passDay(end))").font(.title3.weight(.semibold))
                    }
                }
                ForEach(limited, id: \.self) { kind in
                    RowDivider()
                    HStack {
                        CapsLabel(text: Self.limitLabel(kind))
                        Spacer()
                        Text(model.data.planUsageText(kind, now: Date())).font(.title3.weight(.semibold))
                            .foregroundStyle(model.data.planRoom(kind, now: Date()) == 0 && model.data.planUsage(kind) > 0 ? Color.orange : Color.primary)
                    }
                }
            }
        }
    }

    // MARK: plan cards

    private func planCard(_ plan: PlanDefinition) -> some View {
        let chosen = tier == plan.tier
        let current = isCurrent(plan.tier)
        return Button {
            guard plan.tier != .free else { return }
            tier = plan.tier
            if billing == .season && plan.tier != PlanConfig.seasonPass.tier { billing = .monthly }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(plan.name).font(.title2.bold())
                    if current { StatusPill(text: "Your plan", color: .green) }
                    Spacer()
                    if plan.tier != .free {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title2)
                            .foregroundStyle(chosen ? tint : Color.secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(monthlyPrice(plan)).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text(plan.tier == .free ? "nothing to buy" : "per month").font(.callout).foregroundStyle(.secondary)
                }
                Text(plan.tagline).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(highlights(plan), id: \.self) { line in
                    Label { Text(line).font(.callout).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "checkmark").font(.footnote.weight(.bold)).foregroundStyle(.green)
                    }
                }
                if plan.tier == PlanConfig.seasonPass.tier {
                    Label { Text("Or one \(PlanConfig.seasonPass.name) for the winter").font(.callout.weight(.semibold)) } icon: {
                        Image(systemName: "snowflake").foregroundStyle(tint)
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous)
                .stroke(chosen && plan.tier != .free ? tint : Look.stroke, lineWidth: chosen && plan.tier != .free ? 2.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityHint(plan.tier == .free ? "Included, nothing to buy" : "Choose \(plan.name)")
    }

    private func isCurrent(_ t: PlanTier) -> Bool {
        switch state {
        case .active(let active): return active == t
        case .free: return t == .free
        case .trial: return false
        }
    }

    /// The limits, then what the plan adds over the one below it (from PlanConfig).
    private func highlights(_ plan: PlanDefinition) -> [String] {
        var lines = [TeamRules.seatText(for: plan.tier)]
        if let c = plan.limits.clients, let p = plan.limits.properties {
            lines.append("Up to \(c) clients and \(p) properties, \(plan.limits.savedRoutes.map { "\($0) saved route\($0 == 1 ? "" : "s")" } ?? "any routes")")
        } else {
            lines.append("No caps on clients, properties or routes")
        }
        let below = PlanTier.allCases.sorted().last { $0 < plan.tier }
        let belowFeatures: Set<Feature> = below.map { PlanConfig.definition($0).features } ?? []
        let added = Feature.allCases.filter { plan.features.contains($0) && !belowFeatures.contains($0) }
        let shown = added.prefix(plan.tier == .free ? 3 : 4).map(\.title)
        if let below, !shown.isEmpty { lines.append("Everything in \(below.displayName), plus:") }
        return lines + shown
    }

    private func monthlyPrice(_ plan: PlanDefinition) -> String {
        guard plan.tier != .free else { return "Free" }
        #if canImport(StoreKit)
        if let p = model.purchases.product(plan.tier, billing: .monthly) { return p.displayPrice }
        #endif
        return plan.fallbackMonthly ?? ""
    }

    // MARK: billing and buying

    private var billingOptions: [(value: PlanBilling, title: String, icon: String?)] {
        var o: [(value: PlanBilling, title: String, icon: String?)] = [(.monthly, "Monthly", nil), (.annual, "Yearly", nil)]
        if tier == PlanConfig.seasonPass.tier { o.append((.season, "Winter", "snowflake")) }
        return o
    }

    private var billingPicker: some View {
        PillChoice(options: billingOptions, selection: $billing)
    }

    private var productTitle: String {
        switch billing {
        case .monthly: return "Ridgeline Ops \(tier.displayName), 1 month"
        case .annual: return "Ridgeline Ops \(tier.displayName), 1 year"
        case .season: return "\(PlanConfig.seasonPass.name): \(tier.displayName) until \(Self.passDay(nextPassEnd))"
        }
    }

    private var perText: String {
        switch billing {
        case .monthly: return "per month"
        case .annual: return "per year"
        case .season: return "once for the winter, does not renew"
        }
    }

    /// When a pass bought now would end: after any pass still running.
    private var nextPassEnd: Date {
        let now = Date()
        let start = model.data.subscription.seasonPassEnds.map { Swift.max($0, now) } ?? now
        return PlanConfig.seasonPassEnd(startingAt: start)
    }

    @ViewBuilder private var purchaseArea: some View {
        let fallback = Pricing.fallbackText(tier, billing: billing) ?? ""
        #if canImport(StoreKit)
        let store = model.purchases
        let product = store.product(tier, billing: billing)
        VStack(spacing: 8) {
            // The name, length and full price, as Apple asks for next to the button.
            Text(productTitle).font(.headline).multilineTextAlignment(.center)
            Text(product?.displayPrice ?? fallback).font(.system(size: 48, weight: .bold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Text(perText).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let product, billing == .annual, let monthly = store.product(tier, billing: .monthly) {
                let ratio = NSDecimalNumber(decimal: product.price / (monthly.price * 12)).doubleValue
                let save = Int((1 - ratio) * 100 + 0.5)
                if save > 0 { Text("Save about \(save)% compared with monthly").font(.callout).foregroundStyle(.green) }
            }
            if billing == .season {
                Text("For crews that only plow in winter: \(tier.displayName) through \(Self.passDay(nextPassEnd)), then back to Free with every record kept.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if case .trial = state {
                Text("Your \(PlanConfig.trialDays)-day free trial is running. Billing starts only when you buy.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let product {
                Button { Task { await store.purchase(product) } } label: {
                    Text(store.purchasing ? "Working..." : (billing == .season ? "Buy the Winter pass" : "Subscribe"))
                        .font(.title3.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(minHeight: 60)
                        .background(tint, in: Capsule())
                }
                .buttonStyle(.plain).disabled(store.purchasing)
                Text(disclosure(price: product.displayPrice))
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if store.loading {
                HStack { ProgressView(); Text("Getting prices from the App Store...") }.frame(maxWidth: .infinity).padding(.vertical, 8)
            } else {
                Text(store.loadFailed ? "Could not reach the App Store. The price above is an estimate; the App Store's price shows here when it loads."
                                      : "This plan is not on sale in the App Store yet. The price above is an estimate.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                SecondaryActionButton(title: "Try again", icon: "arrow.clockwise") { Task { await store.load() } }
            }
            if let message = store.message { Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity)
        #else
        VStack(spacing: 8) {
            Text(productTitle).font(.headline)
            Text(fallback).font(.system(size: 48, weight: .bold, design: .rounded))
            Text("Plans are bought on iPhone and iPad.").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        #endif
    }

    private func disclosure(price: String) -> String {
        switch billing {
        case .season:
            return "\(PlanConfig.seasonPass.name): \(price) once, charged to your Apple ID when you confirm. It gives \(tier.displayName) until \(Self.passDay(nextPassEnd)) and does not renew, so there is nothing to cancel."
        case .monthly, .annual:
            return "Ridgeline Ops \(tier.displayName): \(price) \(perText), charged to your Apple ID when you confirm. It renews on its own at the same price unless you cancel at least 24 hours before the period ends, in Settings on your iPhone (your name, Subscriptions)."
        }
    }

    // MARK: comparison

    private var comparison: some View {
        let tiers = PlanConfig.plans.map(\.tier)
        return Card {
            VStack(spacing: 0) {
                HStack {
                    Text("Compare plans").font(.title3.bold())
                    Spacer()
                }
                .padding(.bottom, 10)
                HStack(spacing: 4) {
                    Spacer(minLength: 0)
                    ForEach(tiers, id: \.self) { t in
                        Text(t.displayName).font(.callout.weight(.bold)).foregroundStyle(t == tier ? tint : .primary)
                            .frame(width: Self.column)
                    }
                }
                .padding(.vertical, 8)
                ForEach(PlanLimitKind.allCases, id: \.self) { kind in
                    RowDivider()
                    compareRow(Self.limitLabel(kind)) { t in
                        Text(Self.limitCell(PlanConfig.definition(t).limits.limit(kind), kind: kind))
                            .font(.footnote.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    }
                }
                ForEach(Feature.allCases) { f in
                    RowDivider()
                    compareRow(f.title) { t in
                        if PlanConfig.definition(t).features.contains(f) {
                            Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).accessibilityLabel("Included in \(t.displayName)")
                        } else {
                            Image(systemName: "minus").font(.callout).foregroundStyle(.secondary).accessibilityLabel("Not in \(t.displayName)")
                        }
                    }
                }
            }
        }
    }

    private static let column: CGFloat = 62

    private func compareRow<Cell: View>(_ title: String, @ViewBuilder cell: @escaping (PlanTier) -> Cell) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.callout).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            ForEach(PlanConfig.plans.map(\.tier), id: \.self) { t in cell(t).frame(width: Self.column) }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    static func limitLabel(_ kind: PlanLimitKind) -> String {
        switch kind {
        case .seat: return "Team members"
        case .client: return "Clients"
        case .property: return "Properties"
        case .savedRoute: return "Saved routes"
        }
    }

    static func limitCell(_ limit: Int?, kind: PlanLimitKind) -> String {
        guard let limit else { return "No limit" }
        if kind == .seat && limit == 0 { return "Owner only" }
        return "\(limit)"
    }

    /// "April 30, 2027": the last full day a pass covers, in UTC like the end itself.
    static func passDay(_ end: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: PlanConfig.seasonPassLastDay(end))
    }

    // MARK: restore and legal

    private var legalLinks: some View {
        VStack(spacing: 14) {
            #if canImport(StoreKit)
            SecondaryActionButton(title: "Restore purchases", icon: "arrow.clockwise") { Task { await model.purchases.restore() } }
            #endif
            HStack(spacing: 18) {
                if let url = URL(string: StoreProducts.termsURL) { Link("Terms of Use", destination: url) }
                NavigationLink("Privacy Policy") { LegalView(title: "Privacy Policy", text: LegalText.privacy).circleBack() }
                NavigationLink("Support") { LegalView(title: "Support", text: LegalText.support).circleBack() }
            }
            .font(.callout.weight(.semibold))
            .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
