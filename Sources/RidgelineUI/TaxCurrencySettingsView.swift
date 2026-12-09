#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(CoreLocation)
import CoreLocation
#endif

// Settings, Tax & currency, and the small tax pieces used on invoices, the client page and the welcome questions.
// The rules and the rate table are in RidgelineCore (TaxAndCurrency.swift, TaxSuggestion.swift). Owner only.

/// Where the business is, for the tax suggestion: the yard location turned into a country and state or province
/// (one look-up with Apple's geocoder), or else the phone's region.
struct TaxPlace: Equatable {
    var country: String
    var region: String?
    /// "your yard location" or "your phone's region".
    var from: String

    @MainActor static func find(depot: Coordinate?) async -> TaxPlace? {
        if ScreenshotMode.shot != nil { return TaxPlace(country: "US", region: "MN", from: "your yard location") }
        #if canImport(CoreLocation)
        if let depot {
            let location = CLLocation(latitude: depot.latitude, longitude: depot.longitude)
            if let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first, let cc = mark.isoCountryCode {
                return TaxPlace(country: cc, region: mark.administrativeArea, from: "your yard location")
            }
        }
        #endif
        if let cc = Locale.current.region?.identifier { return TaxPlace(country: cc, region: nil, from: "your phone's region") }
        return nil
    }
}

struct TaxCurrencySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var place: TaxPlace?
    @State private var looking = false
    @State private var labelDraft = ""
    @State private var rateDraft = ""
    @State private var taxIDDraft = ""
    @State private var loaded = false
    @State private var note = ""

    private var tax: TaxSettings { model.data.taxSettings }
    private var suggestion: TaxSuggestion.Result? { place.flatMap { TaxSuggestion.suggest(country: $0.country, region: $0.region) } }

    private func update(_ change: (inout TaxSettings) -> Void) {
        var t = model.data.taxSettings
        change(&t)
        model.data.profile.taxSettings = t
        model.save()
    }

    var body: some View {
        AppPage(title: "Tax & currency", icon: "percent", clearTabBar: false) {
            if model.data.isOwnerSession {
                suggestionCard
                currencyCard
                taxCard
                exampleCard
            } else {
                EmptyCard(icon: "lock", title: "Owner only", message: "Only the owner can change tax and currency.")
            }
        }
        .task {
            if !loaded { load() }
            if place == nil { looking = true; place = await TaxPlace.find(depot: model.data.depot); looking = false }
        }
    }

    private func load() {
        labelDraft = tax.label
        rateDraft = tax.rateMillipercent == 0 ? "" : TaxSettings.percentText(tax.rateMillipercent).replacingOccurrences(of: "%", with: "")
        taxIDDraft = tax.taxID
        loaded = true
    }

    // MARK: suggestion

    @ViewBuilder private var suggestionCard: some View {
        CardGroup(title: "Suggested for your location", footer: TaxSuggestion.disclaimer) {
            if let s = suggestion, let place {
                HStack(alignment: .top, spacing: 14) {
                    IconTile(icon: "location.fill", tint: .teal, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.placeName).font(.title3.weight(.semibold))
                        Text("\(s.label) \(s.rateText)\(s.pricesIncludeTax ? ", included in prices" : "") \u{00B7} \(s.currencyCode)")
                            .font(.callout).foregroundStyle(.secondary)
                        Text("From \(place.from)").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if !s.note.isEmpty { Text(s.note).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if matches(s) {
                    Label("You're using this suggestion.", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(Look.good)
                } else {
                    if tax.source == .manual && model.data.profile.taxSettings != nil {
                        Text("Your rate was set by you. It only changes if you tap below.").font(.footnote).foregroundStyle(.secondary)
                    }
                    PrimaryActionButton(title: "Use suggested for my location", icon: "wand.and.stars") { adopt(s) }
                }
            } else if looking {
                HStack(spacing: 10) { ProgressView(); Text("Finding your location\u{2026}").foregroundStyle(.secondary) }
            } else if let place {
                Text("We don't have a suggested rate for \(Locale.current.localizedString(forRegionCode: place.country) ?? place.country) yet. Set your rate below.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Set your yard location in Settings to get a suggested rate, or set your rate below.").foregroundStyle(.secondary)
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func matches(_ s: TaxSuggestion.Result) -> Bool {
        model.data.profile.taxSettings != nil && tax.enabled == (s.rateMillipercent > 0) && tax.rateMillipercent == s.rateMillipercent
            && tax.label == s.label && tax.pricesIncludeTax == s.pricesIncludeTax && model.data.currency.code == s.currencyCode
    }

    private func adopt(_ s: TaxSuggestion.Result) {
        update { t in
            t.adopt(s, force: true)          // the owner tapped the button: a rate they set themselves may change
            t.enabled = s.rateMillipercent > 0
        }
        if model.data.profile.currencySettings?.code != s.currencyCode {
            model.data.profile.currencySettings = CurrencySettings(code: s.currencyCode, source: .suggested)
            model.save()
        }
        load()
        note = s.rateMillipercent > 0 ? "New invoices will add \(s.label) at \(s.rateText). Invoices you already made don't change."
                                      : "No tax is added to new invoices."
    }

    // MARK: currency

    private var currencyCard: some View {
        CardGroup(title: "Currency", footer: "Amounts on invoices, client pages and reports are shown in this currency. Changing it doesn't convert amounts you already entered. Your subscription price is set by the App Store.") {
            NavigationLink { CurrencyPickerView().circleBack() } label: {
                let c = model.data.currency
                CardLinkRow(icon: "banknote", tint: .green, title: "\(c.name) (\(c.code))", detail: "Example: \(Money(cents: 123_450).formatted(in: c))")
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: tax

    private var taxCard: some View {
        CardGroup(title: "Tax on invoices", footer: sourceText) {
            Toggle(isOn: Binding(get: { tax.enabled }, set: { on in update { $0.enabled = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Charge tax").font(.title3.weight(.semibold))
                    Text("Added to new invoices and quotes. Tax-exempt clients are skipped.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if tax.enabled {
                PillField(label: "Name on invoices", placeholder: "Sales tax, GST, HST or VAT", text: $labelDraft)
                    .onChange(of: labelDraft) { _, new in
                        let clean = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(30))
                        if !clean.isEmpty, clean != tax.label { update { $0.label = clean; $0.source = .manual } }
                    }
                VStack(alignment: .leading, spacing: 6) {
                    PillField(label: "Rate (%)", placeholder: "For example 8.875", text: $rateDraft, kind: .number)
                    if !rateDraft.isEmpty && TaxSettings.parsePercent(rateDraft) == nil {
                        Label("Enter a percent from 0 to 100, for example 8.875.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Look.stormText)
                    }
                }
                .onChange(of: rateDraft) { _, new in
                    if let r = TaxSettings.parsePercent(new), r != tax.rateMillipercent { update { $0.rateMillipercent = r; $0.source = .manual } }
                }
                PillChoice(options: [(value: false, title: "Added to prices", icon: nil), (value: true, title: "Included in prices", icon: nil)],
                           selection: Binding(get: { tax.pricesIncludeTax }, set: { v in update { $0.pricesIncludeTax = v; $0.source = .manual } }))
                Text(tax.pricesIncludeTax ? "Your prices already include tax. Invoices show how much of the total is tax."
                                          : "Tax is added on top of your prices at the bottom of each invoice.")
                    .font(.footnote).foregroundStyle(.secondary)
                PillField(label: "Tax number", optional: true, placeholder: "Printed on invoices", text: $taxIDDraft)
                    .onChange(of: taxIDDraft) { _, new in
                        let clean = String(new.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
                        if clean != tax.taxID { update { $0.taxID = clean } }
                    }
            }
        }
    }

    private var sourceText: String {
        guard model.data.profile.taxSettings != nil else { return "Not set up yet. No tax is added until you turn it on." }
        if tax.source == .suggested, let place = tax.suggestedFor {
            return "Suggested for \(place) (rates checked \(tax.tableVersion ?? TaxSuggestion.tableVersion)). Changing a field makes it your own rate. Invoices you already made keep the tax they had."
        }
        return "Set by you. Invoices you already made keep the tax they had."
    }

    // MARK: example

    private var exampleCard: some View {
        let sample = InvoiceTotals.compute(lines: [(Money(cents: 10_000 * model.data.currency.minorPerMajor / 100), true, true)],
                                           discount: nil, tax: tax.snapshot())
        let c = model.data.currency
        return CardGroup(title: "Example invoice") {
            FactRow(label: "Snow removal", value: sample.subtotal.formatted(in: c))
            if let info = sample.taxInfo { FactRow(label: info.lineLabel, value: sample.tax.formatted(in: c)) }
            RowDivider()
            FactRow(label: "Total", value: sample.total.formatted(in: c))
        }
    }
}

/// A searchable list of currencies.
struct CurrencyPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var shown: [Currency] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Currency.all }
        return Currency.all.filter { $0.code.lowercased().contains(q) || $0.name.lowercased().contains(q) }
    }

    var body: some View {
        AppPage(title: "Currency", icon: "banknote", clearTabBar: false) {
            SearchField(prompt: "Search currencies", text: $query)
            CardGroup {
                if shown.isEmpty { Text("No currency matches \u{201C}\(query)\u{201D}.").foregroundStyle(.secondary) }
                ForEach(Array(shown.enumerated()), id: \.element.code) { i, c in
                    if i > 0 { RowDivider() }
                    Button { pick(c) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                Text("\(c.code) \u{00B7} \(Money(cents: 123_450).formatted(in: c))").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if c.code == model.data.currency.code { Image(systemName: "checkmark").foregroundStyle(Theme.accent(model.data.profile.accentColor)) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func pick(_ c: Currency) {
        model.data.profile.currencySettings = CurrencySettings(code: c.code, source: .manual)
        model.save()
        dismiss()
    }
}

// MARK: - Pieces used on other screens

/// Client page: the owner marks a client tax exempt. New invoices for them get no tax.
struct ClientTaxExemptCard: View {
    @Environment(AppModel.self) private var model
    let customerID: UUID

    var body: some View {
        if model.data.isOwnerSession, let i = model.data.customers.firstIndex(where: { $0.id == customerID }) {
            CardGroup(title: "Tax", footer: model.data.taxSettings.enabled
                      ? "New invoices for this client have no \(model.data.taxSettings.label.lowercased()). Invoices already made don't change."
                      : "Tax is off for your business (Settings, Tax & currency).") {
                Toggle("Tax exempt", isOn: Binding(get: { model.data.customers[i].taxExempt },
                                                   set: { model.data.customers[i].taxExempt = $0; model.save() }))
                    .font(.title3.weight(.semibold))
            }
        }
    }
}

/// Invoice sheet: subtotal, discount and tax, with the discount, the tax and each line's tax switch editable until the
/// invoice is paid or void. Owner only.
struct InvoiceTaxCard: View {
    @Environment(AppModel.self) private var model
    let invoiceID: UUID
    @State private var discountDraft = ""
    @State private var discountIsPercent = true
    @State private var message: String?

    private var invoice: Invoice? { model.data.invoices.first { $0.id == invoiceID } }

    var body: some View {
        if model.data.isOwnerSession, let inv = invoice, inv.isEditable, inv.tax != nil || inv.discount != nil || model.data.taxSettings.enabled {
            CardGroup(title: "Discount and tax") {
                discountRow(inv)
                RowDivider()
                taxRow(inv)
                if inv.tax != nil && !(inv.tax?.exempt ?? false) && inv.lines.count > 1 {
                    RowDivider()
                    ForEach(inv.lines) { l in
                        Toggle(isOn: Binding(get: { l.taxable }, set: { v in message = model.updateInvoice(id: inv.id) { try $0.setLineTaxable(id: l.id, v) } })) {
                            Text("Tax \u{201C}\(l.description)\u{201D}").font(.callout).lineLimit(2)
                        }
                    }
                }
                if let message { ProblemText(message: message, tone: .storm) }
            }
        }
    }

    @ViewBuilder private func discountRow(_ inv: Invoice) -> some View {
        HStack(spacing: 10) {
            TextField(discountIsPercent ? "Discount %" : "Discount amount", text: $discountDraft)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
                .font(.title3).padding(.horizontal, 18).padding(.vertical, 12)
                .background(Look.field, in: Capsule()).overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
            Picker("Kind", selection: $discountIsPercent) {
                Text("%").tag(true)
                Text(model.data.currency.symbol).tag(false)
            }
            .pickerStyle(.segmented).frame(width: 100)
            Button("Apply") { applyDiscount(inv) }.font(.callout.weight(.semibold))
        }
        if let d = inv.discount {
            HStack {
                Text("\(d.lineLabel): -\(inv.totals.discount.formatted)").font(.callout)
                Spacer()
                Button("Remove") { message = model.updateInvoice(id: inv.id) { try $0.setDiscount(nil) }; discountDraft = "" }.font(.callout)
            }
        }
    }

    private func applyDiscount(_ inv: Invoice) {
        let discount: InvoiceDiscount
        if discountIsPercent {
            guard let p = TaxSettings.parsePercent(discountDraft) else { message = "Enter a percent from 0 to 100."; return }
            discount = .percent(p)
        } else {
            guard let minor = model.data.currency.parseAmount(discountDraft) else { message = "Enter an amount."; return }
            discount = .amount(Money(cents: minor))
        }
        message = model.updateInvoice(id: inv.id) { try $0.setDiscount(discount) }
    }

    @ViewBuilder private func taxRow(_ inv: Invoice) -> some View {
        let current = model.data.taxSnapshot(forCustomer: inv.customerID)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(inv.tax?.lineLabel ?? "No tax").font(.body.weight(.semibold))
                Text("Copied from Settings when the invoice was made.").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if inv.tax != nil {
                Button("Remove") { message = model.updateInvoice(id: inv.id) { try $0.setTax(nil) } }.font(.callout)
            }
        }
        if let current, current != inv.tax {
            SecondaryActionButton(title: "Use \(current.lineLabel)", icon: "arrow.triangle.2.circlepath") {
                message = model.updateInvoice(id: inv.id) { try $0.setTax(current) }
            }
        }
    }
}

/// Invoice and quote summary rows (subtotal, discount, tax) above the total. Shows nothing for an invoice with neither.
struct TaxSummaryRows: View {
    let totals: InvoiceTotals
    var body: some View {
        ForEach(Array(totals.summaryRows().enumerated()), id: \.offset) { _, row in
            HStack { Text(row.label).foregroundStyle(.secondary); Spacer(); Text(row.amount).monospacedDigit() }
                .font(.callout)
        }
    }
}

/// Welcome questions, Getting paid: the suggested tax and currency for where the business is, pre-filled for the owner to
/// keep or switch off. Saved with the other answers.
struct OnboardingTaxCard: View {
    @Binding var answers: OnboardingAnswers
    let depot: Coordinate?
    @State private var place: TaxPlace?
    @State private var asked = false

    private var suggestion: TaxSuggestion.Result? { place.flatMap { TaxSuggestion.suggest(country: $0.country, region: $0.region) } }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Tax and currency").font(.headline)
                if let s = suggestion {
                    Toggle(isOn: Binding(get: { answers.taxSettings?.enabled ?? false },
                                         set: { on in answers.taxSettings?.enabled = on })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add \(s.label) \(s.rateText) to invoices").font(.body.weight(.semibold))
                            Text("\(s.placeName) \u{00B7} amounts in \(s.currencyCode)").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(s.rateMillipercent == 0)
                    if !s.note.isEmpty { Text(s.note).font(.footnote).foregroundStyle(.secondary) }
                    Text(TaxSuggestion.disclaimer).font(.footnote).foregroundStyle(.secondary)
                } else if asked {
                    Text("Set your tax rate and currency any time in Settings, Tax & currency.").font(.footnote).foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .task(id: depot) {
            place = await TaxPlace.find(depot: depot)
            asked = true
            guard let s = suggestion else { return }
            var t = answers.taxSettings ?? TaxSettings()
            if answers.taxSettings == nil || t.source == .suggested {
                t.adopt(s, force: true)
                t.enabled = s.rateMillipercent > 0
                answers.taxSettings = t
            }
            if answers.currencySettings == nil || answers.currencySettings?.source == .suggested {
                answers.currencySettings = CurrencySettings(code: s.currencyCode, source: .suggested)
            }
        }
    }
}
#endif
