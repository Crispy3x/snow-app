#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The first-run welcome: an intro with optional sign-in, then a few short questions that set the app up for a business owner.
/// Only the business name is required. Every other step can be skipped and changed later in Settings.
struct WelcomeFlowView: View {
    @Environment(AppModel.self) private var model
    @State private var step = ScreenshotMode.onboardingStep   // -1 is the intro, 0 to 9 are the questions (screenshots can start on one)
    @State private var answers = OnboardingAnswers()
    @State private var problem: String?
    @State private var homeNote = ""
    @State private var findingLocation = false
    #if canImport(CoreLocation)
    @State private var locator = LocationFetcher()
    #endif

    private let steps = Onboarding.steps

    var body: some View {
        VStack(spacing: 0) {
            if step >= 0 { stepHeader }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if step < 0 { intro } else { question(steps[step]) }
                    if let problem { ProblemText(message: problem) }
                }
                .padding(.horizontal, 20).padding(.top, step < 0 ? 24 : 8).padding(.bottom, 24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(ScreenshotMode.anchor)
        }
        .pinnedBottomBar { footer }
        .background(PageBackdrop())
    }

    /// Back, the step in a chip, and Skip, over a bar of steps, like the other step-by-step sheets.
    private var stepHeader: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        return VStack(spacing: 12) {
            HStack {
                RoundIconButton(icon: "chevron.left", label: "Back") { step -= 1; problem = nil }
                Spacer()
                StatusChip(text: "Step \(step + 1) of \(steps.count)")
                Spacer()
                if !steps[step].required {
                    CompactPillButton(title: "Skip") { skip() }
                } else {
                    Color.clear.frame(width: Look.roundButton, height: Look.roundButton)
                }
            }
            HStack(spacing: 4) {
                ForEach(0..<steps.count, id: \.self) { i in Capsule().fill(i <= step ? tint : Look.pill).frame(height: 5) }
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 4)
    }

    // MARK: pieces

    private var intro: some View {
        VStack(alignment: .leading, spacing: 20) {
            // The paywall's hero: the brand tile, a label, one headline and a chip.
            HeroHeader(label: "Ridgeline Ops", title: "Let's set up your business", chip: "About 2 minutes · only the name is required",
                       chipIcon: "clock") {
                PaywallBrandTile()   // PlanPaywallViews.swift
            }
            Text("A few quick questions and the app is ready: your services, prices and first clients. You can change everything later.")
                .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            if model.teamSyncAvailable {
                AccountBackupCard(title: "Save to an account")   // AccountSyncViews.swift
            } else {
                Card { SignInSection() }
            }
        }
    }

    private func question(_ s: OnboardingStep) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HeroHeader(label: s.title, title: s.question, compact: true)
            Text(s.why).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Card {
                VStack(alignment: .leading, spacing: 14) { controls(for: s.id) }
            }
        }
    }

    @ViewBuilder
    private func controls(for id: OnboardingStepID) -> some View {
        switch id {
        case .business:
            PillField(label: "Business name", required: true, placeholder: "Ridge Plow & Lawn", text: $answers.businessName)
        case .services:
            ForEach(ServiceKind.allCases, id: \.self) { kind in
                let on = membership(kind, in: \.services)
                SelectableCard(selected: on.wrappedValue, title: kind.title) { on.wrappedValue.toggle() }
            }
        case .clients:
            ForEach(ClientType.allCases, id: \.self) { kind in
                let on = membership(kind, in: \.clientTypes)
                SelectableCard(selected: on.wrappedValue, title: kind.title) { on.wrappedValue.toggle() }
            }
        case .snowBilling:
            PillChoice(options: [SnowBillingChoice.perPush, .seasonal].map { (value: $0, title: $0.title, icon: String?.none) },
                       selection: $answers.snowBilling)
            Text("Depth-based and mixed contracts are set up from a quote.").font(.footnote).foregroundStyle(.secondary)
            PillStepper(label: "Start plowing at", value: $answers.triggerInches, range: 0.5...12, step: 0.5,
                        format: { String(format: "%.1f in", $0) })
        case .homeBase:
            #if canImport(CoreLocation)
            SecondaryActionButton(title: findingLocation ? "Finding..." : "Use my current location", icon: "location.fill") {
                findingLocation = true
                Task {
                    if let here = await locator.currentLocation() {
                        answers.homeBase = here
                        homeNote = ""
                    } else {
                        homeNote = "Could not get your location. You can set it later in Settings."
                    }
                    findingLocation = false
                }
            }
            .disabled(findingLocation)
            #endif
            if answers.homeBase != nil { Label("Location saved", systemImage: "checkmark.circle.fill").foregroundStyle(Look.good) }
            if !homeNote.isEmpty { Text(homeNote).font(.footnote).foregroundStyle(.secondary) }
        case .team:
            Stepper("\(answers.crewCount) crew\(answers.crewCount == 1 ? "" : "s") or truck\(answers.crewCount == 1 ? "" : "s")", value: $answers.crewCount, in: 1...50)
            Text("This sets up your trucks for routes and storms. Employees never pay.").font(.footnote).foregroundStyle(.secondary)
        case .plan:
            PlanChoiceCards(selection: $answers.plan, crews: answers.crewCount)
        case .importClients:
            Label("Add clients one at a time, or import a spreadsheet saved as CSV, from the Clients tab.", systemImage: "person.badge.plus")
            Text("Nobody is imported as having agreed to messages.").font(.footnote).foregroundStyle(.secondary)
        case .payment:
            Stepper("Clients have \(answers.netDays) days to pay", value: $answers.netDays, in: 0...60)
            PillNotes(label: "How clients pay you", placeholder: "How should clients pay you? This goes on invoices.", text: $answers.paymentInstructions)
            PayLinkField(link: $answers.payLink)
            OnboardingTaxCard(answers: $answers, depot: answers.homeBase)   // suggested tax and currency (TaxCurrencySettingsView.swift)
        case .messages:
            Toggle("Show the message-clients option on the Storm screen", isOn: $answers.stormMessagesOn)
            Text("Nothing is sent by itself. You review every message before it goes.").font(.footnote).foregroundStyle(.secondary)
            Text("When a stop is done, an invoice should be:").font(.subheadline)
            PillChoice(options: InvoiceAutomation.allCases.map { (value: $0, title: $0.title, icon: String?.none) },
                       selection: $answers.invoiceAutomation)
            Text(answers.invoiceAutomation.explanation).font(.footnote).foregroundStyle(.secondary)
            Text("Messages only go to clients who agreed to them, and need a one-time setup under Advanced in Settings. Until then nothing is sent.").font(.footnote).foregroundStyle(.secondary)
        case .branding:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52))], spacing: 14) {
                ForEach(AppData.accentColors, id: \.self) { name in
                    Button { answers.accentColor = name } label: {
                        Circle().fill(Theme.accent(name)).frame(width: 44, height: 44)
                            .overlay { if answers.accentColor == name { Image(systemName: "checkmark").foregroundStyle(.white).font(.headline) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name.capitalized)
                }
            }
        }
    }

    /// The main action pinned at the bottom, like the paywall's Continue. Back and Skip are at the top.
    @ViewBuilder private var footer: some View {
        PrimaryActionButton(title: step < 0 ? "Get started" : (step == steps.count - 1 ? "Finish" : "Next"),
                            icon: step == steps.count - 1 ? "checkmark" : "arrow.right") { next() }
        if step < 0 {
            // Tapped "I own the business" by mistake: back to the first screen without answering the questions.
            Button("Not the owner?") { model.signOutOfApp() }
                .font(.headline).foregroundStyle(Theme.accentText(model.data.profile.accentColor))
                .frame(minHeight: Look.roundButton)
                .buttonStyle(.plain)
        }
    }

    // MARK: actions

    private func membership<T: Hashable>(_ item: T, in keyPath: WritableKeyPath<OnboardingAnswers, Set<T>>) -> Binding<Bool> {
        Binding(
            get: { answers[keyPath: keyPath].contains(item) },
            set: { on in
                if on { _ = answers[keyPath: keyPath].insert(item) } else { _ = answers[keyPath: keyPath].remove(item) }
            })
    }

    private func next() {
        problem = nil
        if step < 0 { step = 0; return }
        if steps[step].id == .business && !answers.problems.isEmpty {
            problem = "Enter your business name to continue."
            return
        }
        // A link that fails the check is thrown away when the answers are saved, so say so here and not never.
        if steps[step].id == .payment && PayLink.problem(for: answers.payLink) != nil {
            problem = "Fix the payment link, or clear it, to continue."
            return
        }
        let answered = steps[step].id
        answers.skippedSteps.removeAll { $0 == answered }           // answered after all (came back to it)
        if step == steps.count - 1 { finish() } else { step += 1 }
    }

    private func skip() {
        problem = nil
        if steps[step].id == .payment && PayLink.problem(for: answers.payLink) != nil { answers.payLink = "" }
        if !answers.skippedSteps.contains(steps[step].id) { answers.skippedSteps.append(steps[step].id) }
        if step == steps.count - 1 { finish() } else { step += 1 }
    }

    private func finish() {
        problem = model.edit { try $0.finishOnboarding(answers, now: Date()) }
    }
}

/// Free, Solo and Crew one above the other, from PlanConfig. The trial unlocks Crew whatever is picked; the choice only
/// opens the plan screen on it later. Nothing is bought here.
struct PlanChoiceCards: View {
    @Binding var selection: PlanTier
    let crews: Int

    var body: some View {
        VStack(spacing: 12) {
            ForEach(PlanConfig.plans, id: \.tier) { plan in
                card(plan.tier, name: plan.name, blurb: plan.tagline, points: points(plan))
            }
            Text("Everything in Crew is free for \(Pricing.trialDays) days. Then pick Solo, Crew or a Winter pass in the app, or stay on Free with every record kept. Your employees never pay.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func points(_ plan: PlanDefinition) -> [String] {
        var p = [TeamRules.seatText(for: plan.tier)]
        if let c = plan.limits.clients { p.append("Up to \(c) clients") } else { p.append("No caps on clients or routes") }
        switch plan.tier {
        case .free: p.append("Proof of service, invoices and verified weather")
        case .solo: p.append("Client pages, card payments and QuickBooks")
        case .crew: p.append("Storm dispatch, subcontractors and automatic emails")
        }
        return p
    }

    private func card(_ tier: PlanTier, name: String, blurb: String, points: [String]) -> some View {
        let chosen = selection == tier
        return Button { selection = tier } label: {
            HStack(alignment: .top, spacing: 14) {
                SelectionMark(selected: chosen)
                VStack(alignment: .leading, spacing: 8) {
                    Text(name).font(.title3.bold())
                    Text(blurb).font(.footnote).foregroundStyle(.secondary)
                    ForEach(points, id: \.self) { CheckRow(text: $0, font: .footnote) }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .selectableCard(selected: chosen)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
    }
}
#endif
