#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Ridgeline Ops Pro, phase 4 screens: the multi-line quote editor, the storm batch-invoice review, the card payments
// card in Settings and the agreement status on a contract. The rules live in RidgelineCore (Agreements.swift,
// AgreementBilling.swift, StormBatchInvoice.swift, StripePayments.swift).

/// A dollars-and-cents field in a pill. Typing "45" or "45.50"; empty is zero.
struct AgreementMoneyField: View {
    let label: String
    @Binding var amount: Money
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        PillField(label: label, placeholder: "0.00", text: $text, kind: .number)
            .onAppear { if !loaded { text = amount.cents == 0 ? "" : Self.text(amount); loaded = true } }
            .onChange(of: text) { _, new in
                let cleaned = new.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
                if cleaned.isEmpty { amount = .zero; return }
                if let d = Double(cleaned), d.isFinite, d >= 0, d < 10_000_000 { amount = Money(cents: Int((d * 100).rounded())) }
            }
    }

    static func text(_ m: Money) -> String { m.cents % 100 == 0 ? "\(m.cents / 100)" : String(format: "%.2f", Double(m.cents) / 100) }
}

// MARK: - Quote editor

/// New quote, or changes to one not sent yet: price lines of any kind, optional items, the rules for return trips, the
/// trigger and a seasonal cap, and the payment schedule (deposit and installments).
struct AgreementQuoteEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The quote to change, or nil for a new one.
    var quoteID: UUID?

    private enum Rule: String, CaseIterable, Identifiable { case extraPush, included, percent; var id: String { rawValue } }
    private enum DepositKind: String, CaseIterable, Identifiable { case none, fixed, percent; var id: String { rawValue } }

    @State private var loaded = false
    @State private var customerID: UUID?
    @State private var address = ""
    @State private var validDays = 30
    @State private var notes = ""
    @State private var areaText = ""
    @State private var draft = AgreementTerms(lines: [AgreementLine(kind: .seasonal, title: "Seasonal snow plowing", amount: Money(dollars: 900))])
    @State private var rule: Rule = .extraPush
    @State private var rulePercent = 50
    @State private var useTrigger = true
    @State private var trigger = 2.0
    @State private var useCap = false
    @State private var cap = Money(dollars: 2500)
    @State private var depositKind: DepositKind = .none
    @State private var depositFixed = Money(dollars: 200)
    @State private var depositPercent = 25
    @State private var firstDue = Date()

    private var terms: AgreementTerms {
        var t = draft
        switch rule {
        case .extraPush: t.secondPass = .extraPush
        case .included: t.secondPass = .included
        case .percent: t.secondPass = .percent(rulePercent)
        }
        t.triggerInches = useTrigger ? trigger : nil
        t.seasonalCap = useCap ? cap : nil
        switch depositKind {
        case .none: t.deposit = nil
        case .fixed: t.deposit = .fixed(depositFixed)
        case .percent: t.deposit = .percent(depositPercent)
        }
        t.firstInstallmentDue = firstDue
        t.rebuildSchedule(start: Date())
        return t
    }

    private var canSave: Bool {
        customerID != nil && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && terms.problems.isEmpty
    }

    private var customerOptions: [(UUID?, String)] {
        [(nil, "Choose")] + model.data.customers.map { (c: Customer) -> (UUID?, String) in (c.id, c.name) }
    }

    private func intDouble(_ value: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(quoteID == nil ? "New quote" : "Edit quote").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(title: "Customer") {
                    if model.data.customers.isEmpty {
                        Text("Add a customer first.").foregroundStyle(.secondary)
                    } else {
                        PillMenu(label: "Customer", required: true, options: customerOptions, selection: $customerID)
                    }
                    PillField(label: "Service address", required: true, placeholder: "14 Elm Ave, Minneapolis", text: $address)
                }
                if quoteID == nil {
                    QuoteMeasureCard(address: address, areaText: $areaText) { dollars in
                        if let i = draft.lines.firstIndex(where: { $0.kind == .perPush }) { draft.lines[i].amount = Money(dollars: min(max(dollars, 10), 2000)) }
                    }
                }
                linesSection
                rulesSection
                paymentSection
                totalsSection
                CardGroup(title: "Notes") {
                    PillNotes(label: "Note", placeholder: "Optional note for the customer", text: $notes)
                    PillStepper(label: "Valid for", value: intDouble($validDays), range: 1...120, step: 1, format: { "\(Int($0)) days" })
                }
                if !terms.problems.isEmpty {
                    Card { Label(terms.problems.joined(separator: " "), systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
                }
                PrimaryActionButton(title: "Save quote", icon: "checkmark") { save() }
                    .disabled(!canSave).opacity(canSave ? 1 : 0.4)
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .onAppear(perform: load)
        .feedbackCreationFlow(.quote, count: model.data.quotes.count)
    }

    // MARK: lines

    private func binding(_ id: UUID) -> Binding<AgreementLine>? {
        guard draft.lines.contains(where: { $0.id == id }) else { return nil }
        return Binding(get: { draft.lines.first { $0.id == id } ?? AgreementLine(kind: .extra) },
                       set: { new in if let i = draft.lines.firstIndex(where: { $0.id == id }) { draft.lines[i] = new } })
    }

    @ViewBuilder private var linesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Prices").padding(.leading, 4)
            ForEach(draft.lines, id: \.id) { line in
                if let b = binding(line.id) { AgreementLineCard(line: b) { draft.lines.removeAll { $0.id == line.id } } }
            }
            Menu {
                ForEach(AgreementLineKind.allCases, id: \.self) { kind in
                    Button(kind.title) { draft.lines.append(Self.newLine(kind)) }
                }
                Button("Optional extra the customer can tick") {
                    draft.lines.append(AgreementLine(kind: .extra, title: "Roof raking", amount: Money(dollars: 150), isOptional: true, isSelected: false))
                }
            } label: {
                Label("Add a price line", systemImage: "plus.circle.fill").font(.title3.weight(.semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 16).background(Look.pill, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    static func newLine(_ kind: AgreementLineKind) -> AgreementLine {
        switch kind {
        case .seasonal: return AgreementLine(kind: .seasonal, title: "Seasonal snow plowing", amount: Money(dollars: 900))
        case .perPush: return AgreementLine(kind: .perPush, title: "Snow plowing", amount: Money(dollars: 60))
        case .perEvent: return AgreementLine(kind: .perEvent, title: "Storm service", amount: Money(dollars: 75))
        case .perInch: return AgreementLine(kind: .perInch, title: "Snow plowing by depth",
                                            tiers: [DepthTier(minInches: 2, rate: Money(dollars: 60)), DepthTier(minInches: 6, rate: Money(dollars: 90)),
                                                    DepthTier(minInches: 12, rate: Money(dollars: 140))])
        case .hourly: return AgreementLine(kind: .hourly, title: "Time on site", amount: Money(dollars: 95))
        case .materials: return AgreementLine(kind: .materials, title: "Salt", amount: Money(cents: 35), materialType: .rockSalt, materialUnit: .pounds)
        case .propertyServices: return AgreementLine(kind: .propertyServices, title: "Property services at your prices")
        case .extra: return AgreementLine(kind: .extra, title: "Walkway shoveling", amount: Money(dollars: 25), perStorm: true)
        }
    }

    // MARK: rules

    @ViewBuilder private var rulesSection: some View {
        CardGroup(title: "Storm rules", footer: "These print on the quote in plain words, and the office sees a flag on any draft they changed.") {
            PillMenu(label: "Return trips in the same storm", options: [(Rule.extraPush, "Billed as another push"), (Rule.included, "Included"),
                                                                          (Rule.percent, "A percent of the storm price")], selection: $rule)
            if rule == .percent {
                PillStepper(label: "Each return trip", value: intDouble($rulePercent), range: 5...100, step: 5, format: { "\(Int($0))%" })
            }
            Toggle("Only bill storms at or over a depth", isOn: $useTrigger).font(.title3)
            if useTrigger {
                PillStepper(label: "Trigger", value: $trigger, range: 0.5...12, step: 0.5, format: { String(format: "%g in", $0) })
            }
            Toggle("Seasonal cap on storm charges", isOn: $useCap).font(.title3)
            if useCap {
                AgreementMoneyField(label: "Most storm charges can add up to", amount: $cap)
                Toggle("Count materials toward the cap", isOn: Binding(get: { draft.capIncludesMaterials }, set: { draft.capIncludesMaterials = $0 })).font(.callout)
            }
        }
    }

    // MARK: payment schedule

    @ViewBuilder private var paymentSection: some View {
        let t = terms
        CardGroup(title: "Payment schedule",
                  footer: t.committedTotal.cents == 0 ? "Add a seasonal price or a one-time extra to make a schedule. Storm charges are billed after each storm." : "Installments become draft invoices a week before each is due. You review them before sending.") {
            PillMenu(label: "Deposit", options: [(DepositKind.none, "No deposit"), (DepositKind.fixed, "A fixed amount"), (DepositKind.percent, "A percent of the season")],
                     selection: $depositKind)
            if depositKind == .fixed { AgreementMoneyField(label: "Deposit at signing", amount: $depositFixed) }
            if depositKind == .percent {
                PillStepper(label: "Deposit", value: intDouble($depositPercent), range: 5...100, step: 5, format: { "\(Int($0))%" })
            }
            PillStepper(label: "Installments", value: Binding(get: { Double(draft.installmentCount) }, set: { draft.installmentCount = min(max(Int($0.rounded()), 1), 12) }),
                        range: 1...12, step: 1, format: { "\(Int($0))" })
            Card(padding: 14) { DatePicker("First one due", selection: $firstDue, displayedComponents: .date).font(.title3) }
            if !t.schedule.isEmpty {
                RowDivider()
                ForEach(t.schedule) { p in
                    FactRow(label: "\(p.label), \(p.dueDate.formatted(date: .abbreviated, time: .omitted))", value: p.amount.formatted)
                }
            }
        }
    }

    @ViewBuilder private var totalsSection: some View {
        let t = terms
        CardGroup(title: "What the customer sees") {
            if t.committedTotal.cents > 0 { FactRow(label: "Season total", value: t.committedTotal.formatted) }
            if t.depositAmount.cents > 0 { FactRow(label: "Deposit at signing", value: t.depositAmount.formatted) }
            let optional = t.optionalLines
            if !optional.isEmpty {
                Text("\(optional.count) optional item\(optional.count == 1 ? "" : "s") the customer can tick: \(optional.map(\.displayTitle).joined(separator: ", ")).")
                    .font(.callout)
            }
            ForEach(AgreementWording.rules(t), id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    // MARK: load and save

    private func load() {
        guard !loaded else { return }
        loaded = true
        firstDue = Calendar.current.date(byAdding: .month, value: 1, to: Date()) ?? Date()
        guard let id = quoteID, let q = model.data.quotes.first(where: { $0.id == id }) else { return }
        customerID = q.customerID
        address = q.address
        notes = q.notes
        validDays = max(1, Int((q.validUntil.timeIntervalSince(q.createdAt) / 86_400).rounded()))
        let a = q.effectiveAgreement
        draft = a
        switch a.secondPass {
        case .extraPush: rule = .extraPush
        case .included: rule = .included
        case .percent(let p): rule = .percent; rulePercent = p
        }
        useTrigger = a.triggerInches != nil
        trigger = a.triggerInches ?? 2
        useCap = a.seasonalCap != nil
        cap = a.seasonalCap ?? cap
        switch a.deposit {
        case .none: depositKind = .none
        case .fixed(let m)?: depositKind = .fixed; depositFixed = m
        case .percent(let p)?: depositKind = .percent; depositPercent = p
        }
        if let due = a.firstInstallmentDue { firstDue = due }
    }

    private func save() {
        guard let customerID else { return }
        let t = terms
        let addressText = address.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = model.edit { data in
            if let id = quoteID, let i = data.quotes.firstIndex(where: { $0.id == id }) {
                guard data.quotes[i].signature == nil, data.quotes[i].status(now: Date()) == .draft || data.quotes[i].status(now: Date()) == .sent else {
                    throw QuoteError.alreadyDecided
                }
                data.quotes[i].customerID = customerID
                data.quotes[i].address = addressText
                data.quotes[i].notes = notes
                data.quotes[i].validUntil = data.quotes[i].createdAt.addingTimeInterval(Double(validDays) * 86_400)
                data.quotes[i].setAgreement(t)
                data.quotes[i].publishedDocument = nil          // republished (with the new text) when sent again
            } else {
                let number = InvoiceNumbering.next(existing: data.quotes.map(\.number), prefix: "Q-")
                var quote = Quote(number: number, customerID: customerID, address: addressText, season: AppModel.currentSeason(),
                                  terms: t.primaryTerms, createdAt: Date(), validDays: validDays,
                                  notes: PropertyMeasure.notes(notes, addingArea: PropertyMeasure.parseSquareFeet(areaText)))
                quote.setAgreement(t)
                quote.tax = data.taxSnapshot(forCustomer: customerID)
                data.quotes.append(quote)
            }
        }
        dismiss()
    }
}

/// One price line in the editor: what it is, its price, and the details its kind needs.
struct AgreementLineCard: View {
    @Binding var line: AgreementLine
    let remove: () -> Void
    /// Bumped when the pricing guide fills the price, so the price field shows the new amount.
    @State private var filled = 0

    private func intDouble(_ get: @escaping () -> Int, _ set: @escaping (Int) -> Void) -> Binding<Double> {
        Binding(get: { Double(get()) }, set: { set(Int($0.rounded())) })
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    StatusPill(text: line.kind.title)
                    if line.isOptional { StatusPill(text: "Optional", color: .purple) }
                    Spacer()
                    Button(role: .destructive, action: remove) { Image(systemName: "trash").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(.red).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Remove this line")
                }
                PillField(label: "Name on the quote", placeholder: line.kind.title, text: $line.title)
                Group { switch line.kind {
                case .seasonal:
                    AgreementMoneyField(label: "Season price", amount: $line.amount)
                case .perPush:
                    AgreementMoneyField(label: "Price per push", amount: $line.amount)
                    PillStepper(label: "Pushes included first", value: intDouble({ line.includedPushes }, { line.includedPushes = max(0, $0) }), range: 0...60, step: 1,
                                format: { "\(Int($0))" })
                case .perEvent:
                    AgreementMoneyField(label: "Price per storm", amount: $line.amount)
                case .perInch:
                    tiersEditor
                case .hourly:
                    AgreementMoneyField(label: "Price per hour", amount: $line.amount)
                case .materials:
                    materialsEditor
                case .propertyServices:
                    Text("Each service the crew logs at the property is billed at that property's price (or your price list).").font(.callout).foregroundStyle(.secondary)
                case .extra:
                    AgreementMoneyField(label: "Price", amount: $line.amount)
                    Toggle("Charge every storm (not once)", isOn: $line.perStorm).font(.title3)
                } }
                .id(filled)
                if [.seasonal, .perPush, .perEvent, .hourly, .extra].contains(line.kind) {
                    PGRecommendedLink(matchFor: line.title.isEmpty ? line.kind.title : line.title) { money, _ in   // PricingGuideViews.swift
                        line.amount = money
                        filled += 1
                    }
                }
                Toggle("Customer chooses (optional item)", isOn: $line.isOptional).font(.callout)
                if line.isOptional { Toggle("Ticked to start with", isOn: $line.isSelected).font(.callout) }
                Toggle("Taxable", isOn: $line.taxable).font(.callout)
            }
        }
    }

    @ViewBuilder private var tiersEditor: some View {
        let tiers = line.tiers.sorted { $0.minInches < $1.minInches }
        ForEach(Array(tiers.enumerated()), id: \.offset) { i, tier in
            HStack(spacing: 10) {
                PillStepper(label: "From", value: Binding(get: { tier.minInches }, set: { v in setTier(i, DepthTier(minInches: v, rate: tier.rate)) }),
                            range: 0.5...48, step: 0.5, format: { String(format: "%g in", $0) })
                Button { line.tiers = tiers.enumerated().filter { $0.offset != i }.map(\.element) } label: { Image(systemName: "minus.circle").font(.title2) }
                    .buttonStyle(.plain).foregroundStyle(.red).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Remove this tier")
            }
            AgreementMoneyField(label: "Price from \(String(format: "%g", tier.minInches)) in", amount: Binding(get: { tier.rate }, set: { m in setTier(i, DepthTier(minInches: tier.minInches, rate: m)) }))
        }
        SecondaryActionButton(title: "Add a depth tier", icon: "plus") {
            let next = (tiers.last?.minInches ?? 0) + 4
            line.tiers = tiers + [DepthTier(minInches: next, rate: tiers.last?.rate ?? Money(dollars: 60))]
        }
    }

    private static let pricingOptions: [(AgreementMaterialPricing, String)] = [(.perUnit, "Per unit spread"), (.perVisit, "Flat per visit with it"), (.costPlus, "Cost plus a markup")]
    private static let materialOptions: [(MaterialType?, String)] = [(nil, "Any material")]
        + MaterialType.allCases.filter { $0 != .none }.map { (m: MaterialType) -> (MaterialType?, String) in (m, m.title) }

    private func setTier(_ i: Int, _ t: DepthTier) {
        var tiers = line.tiers.sorted { $0.minInches < $1.minInches }
        guard i < tiers.count else { return }
        tiers[i] = t
        line.tiers = tiers
    }

    @ViewBuilder private var materialsEditor: some View {
        PillMenu(label: "Material", options: Self.materialOptions,
                 selection: $line.materialType)
        PillMenu(label: "Priced", options: Self.pricingOptions,
                 selection: $line.materialPricing)
        switch line.materialPricing {
        case .perUnit:
            PillMenu(label: "Unit", options: MaterialUnit.allCases.map { (u: MaterialUnit) -> (MaterialUnit, String) in (u, u.title) },
                     selection: Binding(get: { line.materialUnit ?? line.materialType?.unit ?? .pounds }, set: { line.materialUnit = $0 }))
            AgreementMoneyField(label: "Price per \((line.materialUnit ?? line.materialType?.unit ?? .pounds).singular)", amount: $line.amount)
        case .perVisit:
            AgreementMoneyField(label: "Price per visit", amount: $line.amount)
        case .costPlus:
            PillStepper(label: "Markup", value: intDouble({ line.markupPercent }, { line.markupPercent = min(max($0, 0), 500) }), range: 0...200, step: 5,
                        format: { "\(Int($0))%" })
        }
    }
}

// MARK: - Storm batch invoicing

/// Drafts every property's invoice for one storm, lists them with what to check, and sends them all with one tap.
struct StormBatchReviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let stormName: String
    @State private var review: StormBatchReview?
    @State private var sending = false
    @State private var confirmSend = false
    @State private var note: String?
    @State private var openNumber: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bill storm \(stormName)").font(.title3.weight(.medium))
                    Text("Review, then send all").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                if let r = review {
                    summary(r)
                    ForEach(r.rows) { row in rowCard(row) }
                    if r.rows.isEmpty {
                        EmptyCard(icon: "snowflake", title: "No visits logged", message: "Visits logged for this storm show up here, one line per property.")
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Look.sheet.ignoresSafeArea())
        .onAppear {
            guard review == nil else { return }
            review = model.data.can(.viewRevenue) && model.data.can(.editJobs) ? model.draftStormBatch(stormName: stormName)
                                                                                : model.data.stormBatchReview(stormName: stormName, now: Date())
        }
        .sheet(item: Binding(get: { openNumber.map { StormBatchOpenInvoice(number: $0) } }, set: { openNumber = $0?.number })) {
            InvoiceDetailSheet(number: $0.number)
        }
        .alert("Send \(review?.sendable.count ?? 0) invoices?", isPresented: $confirmSend) {
            Button("Send all") { send() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Each client gets their invoice as a PDF with your pay link. Drafts without an email stay drafts.") }
    }

    @ViewBuilder private func summary(_ r: StormBatchReview) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(r.draftTotal.formatted).font(.largeTitle.bold()).monospacedDigit()
                    Spacer()
                    Text("\(r.drafts.count) draft\(r.drafts.count == 1 ? "" : "s")").font(.title3).foregroundStyle(.secondary)
                }
                if !r.flagCounts.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(r.flagCounts.enumerated()), id: \.offset) { _, f in StatusPill(text: "\(f.count) \(f.kind.title.lowercased())", color: .orange) }
                        }
                    }
                    Text("Flagged properties are at the top. Open one to change it before sending.").font(.footnote).foregroundStyle(.secondary)
                }
                if let note { Text(note).font(.callout.weight(.semibold)) }
                if model.data.can(.viewRevenue) && !r.sendable.isEmpty {
                    PrimaryActionButton(title: sending ? "Sending..." : "Send all \(r.sendable.count)", icon: "paperplane.fill") { confirmSend = true }
                        .disabled(sending)
                }
                let noEmail = r.drafts.count - r.sendable.count
                if noEmail > 0 {
                    Text("\(noEmail) draft\(noEmail == 1 ? " has" : "s have") no client email. Open \(noEmail == 1 ? "it" : "them") to share the PDF another way.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func rowCard(_ row: StormBatchRow) -> some View {
        Button { if let n = row.invoiceNumber { openNumber = n } } label: {
            Card(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.customerName).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                            Text(row.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            if row.total.cents > 0 { Text(row.total.formatted).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.primary) }
                            StatusPill(text: stateText(row.state), color: stateColor(row.state))
                        }
                    }
                    // Recorded depth (billed) next to the weather service's grid estimate (shown only, never billed).
                    if let depths = row.depthComparison {
                        Label(depths, systemImage: "ruler").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(row.flags.enumerated()), id: \.offset) { _, f in
                        Label(f.detail, systemImage: f.kind.symbol).font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(row.invoiceNumber == nil)
    }

    private func stateText(_ s: StormBatchRow.State) -> String {
        switch s {
        case .draft: return "Draft"
        case .sent: return "Sent"
        case .nothingToBill: return "Nothing to bill"
        case .noContract: return "No contract"
        case .skipped: return "Skipped"
        }
    }

    private func stateColor(_ s: StormBatchRow.State) -> Color {
        switch s {
        case .draft: return .blue
        case .sent: return .green
        case .nothingToBill, .skipped: return .secondary
        case .noContract: return .orange
        }
    }

    private func send() {
        sending = true
        Task {
            note = await model.sendStormBatch(stormName: stormName)
            review = model.data.stormBatchReview(stormName: stormName, now: Date())
            sending = false
        }
    }
}

struct StormBatchOpenInvoice: Identifiable { let number: String; var id: String { number } }

// MARK: - Card payments in Settings

/// Settings, "Card payments": connect Stripe (opened in Safari), pass the card fee on where the state allows it, and
/// let customers save a card for automatic payments. The owner's pasted pay links keep working when this is off.
struct StripeSettingsCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var working = false
    @State private var note: String?
    @State private var serverReady: Bool?

    private var s: OnlinePaymentSettings { model.data.onlinePayments }

    private func binding<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> {
        Binding(get: get, set: { set($0); model.save() })
    }

    var body: some View {
        if model.data.allows(.stripeSettings) {
            CardGroup(title: "Card payments",
                      footer: "Payments go straight to your own Stripe account; Stripe's fees apply. Ridgeline Ops never sees card numbers. Your own pay links above keep working.") {
                status
                if s.accountID != nil && s.chargesEnabled {
                    Toggle("Take card payments on invoices", isOn: binding({ s.enabled }, { model.data.onlinePayments.enabled = $0 })).font(.title3)
                }
                if s.isLive {
                    RowDivider()
                    Toggle("Let customers save a card for automatic payments", isOn: binding({ s.autopayEnabled }, { model.data.onlinePayments.autopayEnabled = $0 }))
                    Text("Due invoices and installments are charged on the due day, then again 3 and 7 days later if a charge fails. The customer gets an email with a pay link each time.")
                        .font(.footnote).foregroundStyle(.secondary)
                    RowDivider()
                    feeSection
                }
                if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            }
            .task { if ScreenshotMode.shot == nil, serverReady == nil, let st = await model.refreshStripeStatus() { serverReady = st.configured } }
        }
    }

    @ViewBuilder private var status: some View {
        HStack(spacing: 12) {
            IconTile(icon: "creditcard.fill", tint: s.chargesEnabled ? .green : .accentColor, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.accountID == nil ? "Not connected" : (s.chargesEnabled ? "Stripe connected" : "Finish setting up Stripe")).font(.title3.weight(.semibold))
                Text(s.accountID == nil ? "Customers pay invoices by card from the email and their client page."
                                        : (s.chargesEnabled ? "Ready for card payments." : "Stripe needs a few more details before you can take payments."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if serverReady == false {
            Label("Card payments are not set up on the server yet.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
        } else if !s.chargesEnabled {
            PrimaryActionButton(title: working ? "Opening Stripe..." : (s.accountID == nil ? "Connect Stripe" : "Continue Stripe setup"), icon: "arrow.up.right.square") { connect() }
                .disabled(working)
            if s.accountID != nil {
                SecondaryActionButton(title: "I finished, check again", icon: "arrow.clockwise") {
                    Task { _ = await model.refreshStripeStatus() }
                }
            }
        }
    }

    @ViewBuilder private var feeSection: some View {
        Toggle("Add a card fee for credit cards", isOn: binding({ s.passCardFee }, { model.data.onlinePayments.passCardFee = $0 })).font(.title3)
        if s.passCardFee {
            PillField(label: "Your state (2 letters)", required: true, placeholder: "MN",
                      text: binding({ s.businessState }, { model.data.onlinePayments.businessState = String($0.uppercased().filter(\.isLetter).prefix(2)) }))
            let allowed = CardFeeRules.allowedMillipercent(state: s.businessState.isEmpty ? nil : s.businessState)
            PillStepper(label: "Fee", value: Binding(get: { Double(s.cardFeeMillipercent) / 1000 },
                                                      set: { model.data.onlinePayments.cardFeeMillipercent = min(max(Int(($0 * 1000).rounded()), 0), CardFeeRules.maxMillipercent); model.save() }),
                        range: 0...3, step: 0.1, format: { String(format: "%.1f%%", $0) })
            if s.businessState.count != 2 {
                Label("Enter your state: no fee is added until then.", systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            } else if allowed == 0 {
                Label("Card fees are not allowed in \(s.businessState). No fee is added.", systemImage: "nosign").font(.callout).foregroundStyle(.red)
            } else if allowed < s.cardFeeMillipercent {
                Label("\(s.businessState) allows at most \(String(format: "%.1f", Double(allowed) / 1000))%. That is what customers are charged.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            Text(CardFeeRules.warning(state: s.businessState.count == 2 ? s.businessState : nil)).font(.footnote).foregroundStyle(.secondary)
            Text("Properties in states that ban card fees never get one, whatever you set here.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func connect() {
        working = true
        Task {
            let r = await model.stripeOnboardingURL()
            working = false
            if let url = r.url { openURL(url) } else { note = r.message }
        }
    }
}

// MARK: - Agreement status on a contract

/// A contract's payment schedule (paid, sent, drafted, upcoming) and how much of its seasonal cap is used.
struct AgreementContractStatus: View {
    @Environment(AppModel.self) private var model
    let contract: SnowContract

    static func statusText(_ s: InvoiceStatus?) -> String {
        switch s {
        case nil: return "Upcoming"
        case .draft?: return "Draft"
        case .sent?: return "Sent"
        case .partiallyPaid?: return "Part paid"
        case .paid?: return "Paid"
        case .overdue?: return "Overdue"
        case .void?: return "Void"
        }
    }

    var body: some View {
        let schedule = model.data.installmentStatus(contract, now: Date())
        if !schedule.isEmpty || contract.agreement?.seasonalCap != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let p = model.data.capProgress(contract) {
                    HStack {
                        Text("Seasonal cap").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Text("\(p.used.formatted) of \(p.cap.formatted)").font(.footnote.weight(.semibold)).foregroundStyle(p.reached ? .orange : .primary)
                    }
                    ProgressView(value: Double(min(p.used.cents, p.cap.cents)), total: Double(max(p.cap.cents, 1))).tint(p.reached ? .orange : .green)
                    if p.reached { Label("Cap reached: storm charges stop until next season.", systemImage: "gauge.with.dots.needle.100percent").font(.footnote).foregroundStyle(.orange) }
                }
                ForEach(Array(schedule.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Text("\(item.installment.label), \(item.installment.dueDate.formatted(date: .abbreviated, time: .omitted))").font(.footnote)
                        Spacer()
                        Text(item.installment.amount.formatted).font(.footnote.weight(.semibold)).monospacedDigit()
                        StatusPill(text: Self.statusText(item.status), color: item.status == .paid ? .green : (item.status == nil ? .secondary : .blue))
                    }
                }
            }
        }
    }
}
#endif
