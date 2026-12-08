#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(StoreKit)
import StoreKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - The plan screen

/// One calm screen to pick a plan: Solo or Crew at the top, the plan's headline and four benefits, two or three big plan
/// rows (yearly, monthly, and the Winter pass for Crew), how billing works for what is selected, then the legal text.
/// The price and the Continue button stay at the bottom. Plans are bought only with the Apple ID, in the app: there is no
/// link to buy anywhere else (App Review guideline 3.1.1). Prices are Apple's (StoreKit); PlanConfig's placeholders show only
/// until the App Store answers. The words and arithmetic live in RidgelineCore (PaywallPlan.swift) and are tested there.
struct SubscriptionView: View {
    /// The plan to open on (a locked feature passes the plan that has it).
    var highlight: PlanTier?
    /// Shown in a sheet: a round close button at the top left, and "Keep using Free".
    var showsClose = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var tier: PlanTier = .crew
    @State private var option: PaywallOption = .yearly
    @State private var loaded = false
    @State private var showCompare = false
    /// Free trials the App Store says this Apple ID gets, by product id. Never assumed.
    @State private var trialOffers: [String: PaywallPeriod] = [:]
    /// Notifications already allowed, so the trial reminder can really be scheduled (the screen never asks).
    @State private var notificationsAllowed = false
    /// The content has scrolled under the top bar (close and plan switch), which then gets its material background.
    @State private var contentTop: CGFloat = 0
    @State private var barBottom: CGFloat = 0
    private var scrolledUnderBar: Bool { contentTop < barBottom - 1 }

    private var tint: Color { Theme.accent(model.data.profile.accentColor) }
    private var content: PaywallContent { PaywallContent.content(for: tier) }
    private var options: [PaywallOption] { PaywallOption.options(for: tier) }

    var body: some View {
        ScrollView {
            // Tight enough that the selected yearly row shows in full above the price bar on a 6.1" iPhone.
            VStack(spacing: 0) {
                hero
                benefits.padding(.top, 18)
                VStack(spacing: 14) {
                    ForEach(options, id: \.self) { planRow($0) }
                    compareLink
                }
                .padding(.top, 18)
                timeline.padding(.top, 24)
                footer.padding(.top, 24)
            }
            .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { contentTop = $0 }
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)   // nil in normal use
        .scrollIndicators(.hidden)
        .background(backdrop)
        // Close and the plan switch stay at the top; the plans scroll under them, behind a material bar.
        .safeAreaInset(edge: .top, spacing: 0) { topBar }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .sheet(isPresented: $showCompare) { PlanCompareSheet(selected: tier) }
        .onAppear(perform: start)
        .onChange(of: tier) { _, newTier in
            if !PaywallOption.options(for: newTier).contains(option) { option = .yearly }
        }
        .task(id: offerKey) { await loadOffers() }
        .animation(.snappy(duration: 0.25), value: tier)
        .animation(.snappy(duration: 0.2), value: option)
    }

    private func start() {
        guard !loaded else { return }
        loaded = true
        tier = PaywallSelection.initialTier(highlight: highlight, state: model.subscriptionState, chosenPlan: model.data.profile.chosenPlan)
        option = PaywallSelection.initialOption(for: tier)
        if let t = ScreenshotMode.paywallTier { tier = t }
        if let o = ScreenshotMode.paywallOption, PaywallOption.options(for: tier).contains(o) { option = o }
    }

    // MARK: background and close

    /// The page color with a soft wash of the accent behind the headline, in dark and light.
    private var backdrop: some View {
        ZStack(alignment: .top) {
            Look.page
            LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 460)
        }
        .ignoresSafeArea()
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").font(.system(size: 20, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: 50, height: 50).background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
    }

    // MARK: top: plan switch, hero, benefits

    /// The close button and the plan switch on one row, pinned above the scrolling content. Clear at the top of the page;
    /// once the content scrolls under it, a material background and a hairline keep the plans from colliding with it.
    private var topBar: some View {
        HStack(spacing: 12) {
            if showsClose { closeButton } else { Color.clear.frame(width: 0, height: 1) }
            PillChoice(options: [(value: PlanTier.solo, title: "Solo", icon: nil), (value: PlanTier.crew, title: "Crew", icon: nil)], selection: $tier)
                .frame(maxWidth: 260)
                .frame(maxWidth: .infinity)
            // Keeps the switch centred.
            Color.clear.frame(width: showsClose ? 50 : 0, height: 1)
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background {
            Rectangle().fill(.bar)
                .overlay(alignment: .bottom) { Rectangle().fill(Look.stroke).frame(height: 1) }
                .ignoresSafeArea(edges: .top)
                .opacity(scrolledUnderBar ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: scrolledUnderBar)
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { barBottom = $0 }
    }

    private var hero: some View {
        VStack(spacing: 8) {
            PaywallBrandTile(size: 64)
            Text(content.label).font(.headline).foregroundStyle(tint).padding(.top, 2)
            Text(content.headline)
                .font(.title.bold()).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let status = model.data.paywallStatusLine(now: Date()) {
                Text(status).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Look.pill, in: Capsule())
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(content.benefits, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(tint, tint.opacity(0.2))
                        .font(.title3.weight(.semibold))
                    Text(line).font(.title3).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: plan rows

    private func planRow(_ o: PaywallOption) -> some View {
        let on = option == o
        let save = o == .yearly ? savings : nil
        return Button { option = o } label: {
            HStack(spacing: 14) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(on ? Color.white : Color.secondary, on ? tint : Color.secondary)
                    .font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(rowTitle(o)).font(.title3.weight(.semibold))
                    Text(rowDetail(o)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(priceText(o)).font(.title3.weight(.bold)).monospacedDigit()
                    Text(perText(o)).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background {
                RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).fill(Look.card)
                    .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).fill(on ? tint.opacity(0.10) : Color.clear))
            }
            .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous)
                .stroke(on ? tint : Look.stroke, lineWidth: on ? 2.5 : 1))
            .overlay(alignment: .topTrailing) {
                if let save {
                    Text("Save \(save)%").font(.footnote.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 11).padding(.vertical, 4)
                        .background(tint, in: Capsule())
                        .offset(x: -18, y: -12)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, save == nil ? 0 : 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowAccessibility(o, save: save))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func rowTitle(_ o: PaywallOption) -> String {
        switch o {
        case .yearly: return "Yearly"
        case .monthly: return "Monthly"
        case .winter: return PlanConfig.seasonPass.name
        }
    }

    private func rowDetail(_ o: PaywallOption) -> String {
        let trial = trialPeriod(o).map { "\($0.adjective) free trial, then " } ?? ""
        switch o {
        case .yearly:
            guard let perMonth = perMonthText else { return trial.isEmpty ? "Billed once a year" : "\(trial)billed yearly" }
            return trial.isEmpty ? "About \(perMonth) a month" : "\(trial)about \(perMonth) a month"
        case .monthly:
            return trial.isEmpty ? "Billed every month" : "\(trial)billed monthly"
        case .winter:
            return "One payment, \(PlanConfig.seasonPass.tier.displayName) until \(passDayShort). Doesn't renew."
        }
    }

    private func perText(_ o: PaywallOption) -> String {
        switch o {
        case .yearly: return "per year"
        case .monthly: return "per month"
        case .winter: return "once"
        }
    }

    private func rowAccessibility(_ o: PaywallOption, save: Int?) -> String {
        var parts = ["\(rowTitle(o)), \(priceText(o)) \(perText(o))"]
        if let save { parts.append("save \(save) percent") }
        parts.append(rowDetail(o))
        return parts.joined(separator: ". ")
    }

    private var compareLink: some View {
        Button { showCompare = true } label: {
            HStack(spacing: 6) {
                Text("Compare all plans")
                Image(systemName: "chevron.right").font(.footnote.weight(.bold))
            }
            .font(.callout.weight(.semibold)).foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: how billing works

    private var timelineSteps: [PaywallTimelineStep] {
        PaywallTimeline.steps(option: option, tierName: tier.displayName, price: priceText(option), now: Date(),
                              freeTrial: trialPeriod(option), remind: notificationsAllowed && trialPeriod(option) != nil,
                              currentPassEnds: model.data.subscription.seasonPassEnds)
    }

    private var timeline: some View {
        let steps = timelineSteps
        return VStack(alignment: .leading, spacing: 16) {
            Text("How billing works").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                    timelineRow(step, first: i == 0, last: i == steps.count - 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timelineRow(_ step: PaywallTimelineStep, first: Bool, last: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(dateLabel(step)).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            Text(step.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            Text(step.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 62).padding(.bottom, last ? 0 : 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) {
            VStack(spacing: 6) {
                Image(systemName: icon(step.kind)).font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(first ? Color.white : tint)
                    .frame(width: 44, height: 44)
                    .background(first ? tint : tint.opacity(0.16), in: Circle())
                if !last { Capsule().fill(tint.opacity(0.35)).frame(width: 2) }
            }
            .frame(width: 44)
        }
        .accessibilityElement(children: .combine)
    }

    private func icon(_ kind: PaywallTimelineStep.Kind) -> String {
        switch kind {
        case .unlock: return "lock.open.fill"
        case .reminder: return "bell.fill"
        case .charge: return "creditcard.fill"
        case .renew: return "arrow.triangle.2.circlepath"
        case .cancel: return "gearshape.fill"
        case .passEnd: return "snowflake"
        }
    }

    private func dateLabel(_ step: PaywallTimelineStep) -> String {
        guard let date = step.date else { return step.kind == .cancel ? "Anytime" : "Today" }
        if step.utc { return Self.passDay(date: date) }
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: Date())
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    // MARK: footer

    private var keepFreeShown: Bool {
        guard showsClose else { return false }
        switch model.subscriptionState {
        case .free, .trial: return true
        case .active: return false
        }
    }

    private var footer: some View {
        VStack(spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { restoreLink; dot; termsLink; dot; privacyLink }
                VStack(spacing: 6) { restoreLink; termsLink; privacyLink }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .tint(tint)
            Text(disclosure).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("When a plan or pass ends you go back to Free. Nothing is deleted, and your employees never pay.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if keepFreeShown {
                Button("Keep using Free") { dismiss() }
                    .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    private var dot: some View { Text("·").foregroundStyle(.secondary).accessibilityHidden(true) }

    @ViewBuilder private var restoreLink: some View {
        #if canImport(StoreKit)
        Button("Restore purchases") { Task { await model.purchases.restore() } }
            .buttonStyle(.plain).frame(minHeight: 44)
        #endif
    }

    @ViewBuilder private var termsLink: some View {
        if let url = URL(string: StoreProducts.termsURL) { Link("Terms of Use", destination: url).frame(minHeight: 44) }
    }

    private var privacyLink: some View {
        NavigationLink("Privacy Policy") { LegalView(title: "Privacy Policy", text: LegalText.privacy).circleBack() }
            .buttonStyle(.plain).frame(minHeight: 44)
    }

    /// Apple's auto-renewal disclosure (guideline 3.1.2), or the non-renewing one for the Winter pass.
    private var disclosure: String {
        let price = priceText(option)
        let name = "Ridgeline \(tier.displayName)"
        switch option {
        case .winter:
            return "\(PlanConfig.seasonPass.name): \(price), charged once to your Apple ID account at confirmation of purchase. It gives \(tier.displayName) until \(passDayLong) and does not renew, so there is nothing to cancel."
        case .monthly, .yearly:
            let trial = trialPeriod(option)
            let lead = trial.map { "\(name) is free for \($0.value) \($0.unit.rawValue)\($0.value == 1 ? "" : "s"), then \(price) \(perText(option))." }
                ?? "\(name): \(price) \(perText(option))."
            return lead + " Payment is charged to your Apple ID account at confirmation of purchase\(trial == nil ? "" : " (after the free trial)"). The subscription renews automatically unless canceled at least 24 hours before the end of the current period. Your account is charged for renewal within 24 hours before the end of the current period. Manage or cancel anytime in your Apple ID account settings."
        }
    }

    // MARK: sticky bottom bar

    private var bottomBar: some View {
        VStack(spacing: 8) {
            Text("\(priceText(option)) \(perText(option))")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(summaryLine).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            continueButton
            Text(option == .winter ? "One payment. Doesn't renew." : "Renews automatically. Cancel anytime in your Apple ID settings.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let message = storeMessage {
                Text(message).font(.footnote.weight(.semibold)).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 6)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background {
            Look.page
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Look.page.opacity(0), Look.page], startPoint: .top, endPoint: .bottom)
                        .frame(height: 20).offset(y: -20).allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var summaryLine: String {
        if !pricesReady {
            return storeLoading ? "Getting prices from the App Store..." : "Estimated price. The App Store's price shows here when it loads."
        }
        switch option {
        case .winter:
            return "\(tier.displayName) until \(passDayLong). One payment, nothing to cancel."
        case .monthly, .yearly:
            if let trial = trialPeriod(option) {
                return "Includes a \(trial.adjective) free trial. Billed \(priceText(option)) \(perText(option)) after the trial unless you cancel."
            }
            if option == .yearly, let perMonth = perMonthText { return "Billed yearly, about \(perMonth) a month." }
            return option == .yearly ? "Billed once a year." : "Billed every month until you cancel."
        }
    }

    @ViewBuilder private var continueButton: some View {
        let busy = purchasing || (storeLoading && !pricesReady)
        Button { Task { await continueTapped() } } label: {
            ZStack {
                if busy {
                    ProgressView().tint(.white)
                } else {
                    Text(pricesReady ? "Continue" : "Try again").font(.title3.weight(.semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(tint, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(busy ? "Working" : (pricesReady ? "Continue with \(rowTitle(option)), \(priceText(option)) \(perText(option))" : "Try again"))
    }

    // MARK: prices (StoreKit, with PlanConfig's placeholders until it answers)

    #if canImport(StoreKit)
    private func product(_ o: PaywallOption) -> Product? { model.purchases.product(tier, billing: o.billing) }
    private var storeLoading: Bool { model.purchases.loading }
    private var purchasing: Bool { model.purchases.purchasing }
    private var storeMessage: String? { model.purchases.message }
    private var offerKey: String { "\(tier.rawValue)-\(model.purchases.products.count)" }
    /// Debug screenshots can't reach the App Store: they show the placeholders as if loaded.
    private var pricesReady: Bool { product(option) != nil || ScreenshotMode.shot != nil }
    #else
    private var storeLoading: Bool { false }
    private var purchasing: Bool { false }
    private var storeMessage: String? { nil }
    private var offerKey: String { tier.rawValue }
    private var pricesReady: Bool { ScreenshotMode.shot != nil }
    #endif

    private func priceText(_ o: PaywallOption) -> String {
        #if canImport(StoreKit)
        if let p = product(o) { return p.displayPrice }
        #endif
        return Pricing.fallbackText(tier, billing: o.billing) ?? ""
    }

    private func priceValue(_ o: PaywallOption) -> Decimal? {
        #if canImport(StoreKit)
        if let p = product(o) { return p.price }
        #endif
        let cents = Pricing.fallbackMoney(tier, billing: o.billing).cents
        return cents > 0 ? Decimal(cents) / 100 : nil
    }

    private func formatted(_ value: Decimal) -> String {
        #if canImport(StoreKit)
        if let p = product(.yearly) { return value.formatted(p.priceFormatStyle) }
        #endif
        return value.formatted(.currency(code: "USD"))
    }

    private var savings: Int? {
        guard let m = priceValue(.monthly), let y = priceValue(.yearly) else { return nil }
        return PaywallMath.savingsPercent(monthly: m, yearly: y)
    }

    private var perMonthText: String? { priceValue(.yearly).map { formatted(PaywallMath.perMonth(yearly: $0)) } }

    private func trialPeriod(_ o: PaywallOption) -> PaywallPeriod? {
        #if canImport(StoreKit)
        guard o != .winter, let p = product(o) else { return nil }
        return trialOffers[p.id]
        #else
        return nil
        #endif
    }

    private var nextPassEnd: Date { PaywallMath.nextPassEnd(currentPassEnds: model.data.subscription.seasonPassEnds, now: Date()) }
    private var passDayLong: String { Self.passDay(date: PlanConfig.seasonPassLastDay(nextPassEnd)) }
    /// "April 30", for the Winter pass row.
    private var passDayShort: String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMMd")
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: PlanConfig.seasonPassLastDay(nextPassEnd))
    }

    /// "April 30, 2027": a pass day, in UTC like the pass end itself.
    static func passDay(date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .long
        f.timeStyle = .none
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    // MARK: actions

    private func continueTapped() async {
        #if canImport(StoreKit)
        let store = model.purchases
        guard let product = product(option) else {
            await store.load()
            return
        }
        let trial = trialPeriod(option)
        let price = priceText(option)
        let per = perText(option)
        let planName = tier.displayName
        let ok = await store.purchase(product)
        if ok, let trial, notificationsAllowed {
            await Self.scheduleTrialReminder(trial: trial, planName: planName, price: price, per: per)
        }
        #endif
    }

    /// Looks up free trials (only what the App Store reports for this Apple ID) and whether notifications are allowed.
    private func loadOffers() async {
        #if canImport(UserNotifications)
        if ScreenshotMode.shot == nil {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationsAllowed = status == .authorized || status == .provisional
        }
        #endif
        #if canImport(StoreKit)
        var found: [String: PaywallPeriod] = [:]
        for o in PaywallOption.options(for: tier) where o != .winter {
            guard let p = model.purchases.product(tier, billing: o.billing), let sub = p.subscription,
                  let intro = sub.introductoryOffer, intro.paymentMode == .freeTrial else { continue }
            if await sub.isEligibleForIntroOffer { found[p.id] = PaywallPeriod(intro.period) }
        }
        trialOffers.merge(found) { $1 }
        #endif
    }

    /// The reminder promised in "How billing works": two days before the App Store's free trial ends.
    private static func scheduleTrialReminder(trial: PaywallPeriod, planName: String, price: String, per: String) async {
        #if canImport(UserNotifications)
        let now = Date()
        guard let at = PaywallTimeline.reminderDate(trialEnds: trial.end(from: now), now: now) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your \(planName) trial ends in \(PaywallTimeline.reminderDaysBefore) days"
        content.body = "After that it's \(price) \(per). Cancel anytime in your Apple ID settings."
        content.sound = .default
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        // Not under LocalReminderPlanner.idPrefix, so the job-reminder refresh never removes it.
        let request = UNNotificationRequest(identifier: "ridgeline.paywall.trialEnds", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        try? await UNUserNotificationCenter.current().add(request)
        #endif
    }
}

#if canImport(StoreKit)
extension PaywallPeriod {
    init(_ period: Product.SubscriptionPeriod) {
        let unit: PaywallPeriod.Unit
        switch period.unit {
        case .day: unit = .day
        case .week: unit = .week
        case .month: unit = .month
        case .year: unit = .year
        @unknown default: unit = .day
        }
        self.init(value: period.value, unit: unit)
    }
}
#endif

// MARK: - Brand tile

/// The app icon drawn in SwiftUI (a route line from a start dot to an orange finish on the blue tile), so the package
/// needs no image asset.
struct PaywallBrandTile: View {
    var size: CGFloat = 84
    private static let top = Color(red: 0.19, green: 0.49, blue: 0.89)
    private static let bottom = Color(red: 0.05, green: 0.14, blue: 0.29)
    private static let finish = Color(red: 0.95, green: 0.55, blue: 0.15)
    private static let line = Color(white: 0.96)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Self.top, Self.bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            PaywallRouteShape()
                .stroke(Self.line, style: StrokeStyle(lineWidth: size * 0.066, lineCap: .round, lineJoin: .round))
            Circle().fill(Color.white).frame(width: size * 0.12, height: size * 0.12)
                .position(x: size * 0.225, y: size * 0.76)
            Circle().fill(Self.finish).frame(width: size * 0.15, height: size * 0.15)
                .position(x: size * 0.738, y: size * 0.232)
            Circle().fill(Color.white).frame(width: size * 0.052, height: size * 0.052)
                .position(x: size * 0.738, y: size * 0.232)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.25), radius: 14, y: 6)
        .accessibilityHidden(true)
    }
}

/// The route line of the app icon, in a unit square.
struct PaywallRouteShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height) }
        var path = Path()
        path.move(to: p(0.225, 0.76))
        path.addLine(to: p(0.225, 0.64))
        path.addQuadCurve(to: p(0.33, 0.53), control: p(0.225, 0.53))
        path.addLine(to: p(0.585, 0.53))
        path.addCurve(to: p(0.60, 0.40), control1: p(0.68, 0.53), control2: p(0.70, 0.45))
        path.addLine(to: p(0.43, 0.32))
        path.addCurve(to: p(0.45, 0.232), control1: p(0.34, 0.28), control2: p(0.36, 0.232))
        path.addLine(to: p(0.738, 0.232))
        return path
    }
}

// MARK: - Compare all plans

/// The full table of what each plan includes, opened from "Compare all plans". Everything comes from PlanConfig.
struct PlanCompareSheet: View {
    var selected: PlanTier
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private static let column: CGFloat = 62

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let tiers = PlanConfig.plans.map(\.tier)
        VStack(spacing: 0) {
            HStack {
                Text("Compare plans").font(.title3.weight(.semibold))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            ScrollView {
                Card {
                    VStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Spacer(minLength: 0)
                            ForEach(tiers, id: \.self) { t in
                                Text(t.displayName).font(.callout.weight(.bold)).foregroundStyle(t == selected ? tint : .primary)
                                    .frame(width: Self.column)
                            }
                        }
                        .padding(.vertical, 8)
                        ForEach(PlanLimitKind.allCases, id: \.self) { kind in
                            RowDivider()
                            row(Self.limitLabel(kind)) { t in
                                Text(Self.limitCell(PlanConfig.definition(t).limits.limit(kind), kind: kind))
                                    .font(.footnote.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                            }
                        }
                        ForEach(Feature.allCases) { f in
                            RowDivider()
                            row(f.title) { t in
                                if PlanConfig.definition(t).features.contains(f) {
                                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green)
                                        .accessibilityLabel("Included in \(t.displayName)")
                                } else {
                                    Image(systemName: "minus").font(.callout).foregroundStyle(.secondary)
                                        .accessibilityLabel("Not in \(t.displayName)")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Look.sheet.ignoresSafeArea())
    }

    private func row<Cell: View>(_ title: String, @ViewBuilder cell: @escaping (PlanTier) -> Cell) -> some View {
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
}
#endif
