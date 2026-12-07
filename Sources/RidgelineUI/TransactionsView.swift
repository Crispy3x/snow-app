#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Transactions: every payment, expense and shift of crew pay in one list, newest first, grouped by day.
// Read-only: the entries are worked out from the invoices, expenses and time clock (RidgelineCore/TransactionLedger.swift),
// so a tap opens the record itself to change it. Owner only.

extension LedgerKind {
    var icon: String {
        switch self {
        case .payment: return "arrow.down.left"
        case .expense: return "cart.fill"
        case .crewPay: return "clock.fill"
        }
    }

    var tint: Color {
        switch self {
        case .payment: return .green
        case .expense: return .orange
        case .crewPay: return .purple
        }
    }
}

struct TransactionsView: View {
    @Environment(AppModel.self) private var model

    /// The span the totals and the list cover: the profit screen's periods, plus everything.
    private enum Period: Hashable, CaseIterable {
        case week, month, season, year, all

        var profit: ProfitPeriod? {
            switch self {
            case .week: return .thisWeek
            case .month: return .thisMonth
            case .season: return .season
            case .year: return .thisYear
            case .all: return nil
            }
        }
        var title: String { profit?.title ?? "All" }
        var phrase: String { profit?.phrase ?? "so far" }
    }

    /// The record a tapped row opens.
    private enum Opened: Identifiable {
        case invoice(String)
        case expense(Expense)
        var id: String {
            switch self {
            case .invoice(let n): return "invoice-\(n)"
            case .expense(let e): return "expense-\(e.id.uuidString)"
            }
        }
    }

    @State private var period: Period = .month
    @State private var filter: LedgerFilter = .all
    @State private var sort: LedgerSort = .newest
    @State private var method: PaymentMethod?
    @State private var client: UUID?
    @State private var search = ""
    @State private var opened: Opened?
    /// How many entries the list draws. "Show more" adds to it; the export always has every match.
    @State private var limit = 150

    var body: some View {
        ScreenStack {
            // Money is the owner's: team members never see this list, whatever they can see elsewhere.
            if model.data.isOwnerSession {
                page
            } else {
                AppPage(title: "Transactions", icon: "arrow.left.arrow.right") {
                    EmptyCard(icon: "lock.fill", title: "Not available", message: "Only the owner can see the money coming in and going out.")
                }
            }
        }
    }

    // MARK: page

    private var page: some View {
        let now = Date()
        let tint = Theme.accent(model.data.profile.accentColor)
        let all = TransactionLedger.entries(for: model.data, now: now)
        let range = period.profit?.intervals(now: now).current
        let query = LedgerQuery(filter: filter, search: search, range: range, customerID: client, method: method, sort: sort)
        let rows = TransactionLedger.apply(query, to: all)
        let inPeriod = range == nil ? all : TransactionLedger.apply(LedgerQuery(range: range), to: all)
        return List {
            ScreenHeader(icon: "arrow.left.arrow.right", title: "Transactions", trailing: "").ledgerRow()
            PillChoice(options: Period.allCases.map { (value: $0, title: $0.title, icon: nil as String?) }, selection: $period).ledgerRow()
            summary(LedgerTotals(rows), tint: tint).ledgerRow()
            if all.isEmpty {
                EmptyCard(icon: "arrow.left.arrow.right", title: "No transactions yet",
                          message: "Payments you record on invoices, expenses you add and crew pay from the time clock all show up here.")
                    .ledgerRow()
            } else {
                searchAndMenu.ledgerRow()
                filterChips(inPeriod, tint: tint).ledgerRow()
                if rows.isEmpty {
                    EmptyCard(icon: "magnifyingglass", title: "Nothing matches",
                              message: inPeriod.isEmpty ? "Nothing came in or went out \(period.phrase)." : "Try another filter or search, or pick a longer period.")
                        .ledgerRow()
                }
                let shown = Array(rows.prefix(limit))
                if sort == .newest || sort == .oldest {
                    ForEach(TransactionLedger.group(shown, by: .day)) { group in
                        dayGroup(group).ledgerRow(vertical: 6)
                    }
                } else {
                    // Sorted by amount: one card, no day headers, since days would repeat.
                    entriesCard(shown).ledgerRow(vertical: 6)
                }
                if rows.count > shown.count {
                    SecondaryActionButton(title: "Show more (\(rows.count - shown.count) left)", icon: "chevron.down") { limit += 150 }
                        .ledgerRow()
                }
                if !rows.isEmpty { exportLink(rows, range: range).ledgerRow() }
                Text(footnote).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ledgerRow()
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Look.tabBarClearance, for: .scrollContent)
        .defaultScrollAnchor(ScreenshotMode.anchor)
        .scrollDismissesKeyboard(.interactively)
        .background(Look.page.ignoresSafeArea())
        .animation(.default, value: filter)
        .animation(.default, value: period)
        .onChange(of: query) { limit = 150 }
        .sheet(item: $opened) { item in
            switch item {
            case .invoice(let number): InvoiceDetailSheet(number: number)
            case .expense(let expense): ExpenseSheet(expense: expense)
            }
        }
    }

    private var footnote: String {
        "Payments on void invoices are left out. Crew pay is each finished shift times that person's hourly pay, set in Team. Tap a payment or an expense to open it."
    }

    // MARK: summary

    private func summary(_ t: LedgerTotals, tint: Color) -> some View {
        HStack(spacing: 10) {
            summaryCard(title: "In", amount: t.moneyIn, color: t.moneyIn.cents > 0 ? .green : .primary, target: .moneyIn, tint: tint)
            summaryCard(title: "Out", amount: t.moneyOut, color: .primary, target: .moneyOut, tint: tint)
            summaryCard(title: "Net", amount: t.net, color: t.net.cents < 0 ? .red : (t.net.cents > 0 ? .green : .primary), target: nil, tint: tint)
        }
    }

    private func summaryCard(title: String, amount: Money, color: Color, target: LedgerFilter?, tint: Color) -> some View {
        let on = target != nil && filter == target
        let tile = VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary).lineLimit(1)
            Text(amount.formatted).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(period.phrase.capitalizedFirst).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(on ? tint.opacity(0.12) : Look.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? tint : Look.stroke, lineWidth: on ? 2 : 1))
        .contentShape(Rectangle())
        // Net is not a filter. It is drawn as a plain tile rather than a disabled button, which iOS would fade out.
        return Group {
            if let target {
                Button { filter = on ? .all : target } label: { tile }.buttonStyle(.plain)
            } else {
                tile
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title == "In" ? "Money in" : title == "Out" ? "Money out" : "Net") \(period.phrase), \(amount.formatted)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: search, sort and filters

    private var searchAndMenu: some View {
        let clients = TransactionLedger.clients(in: TransactionLedger.entries(for: model.data, now: Date()))
        let narrowed = method != nil || client != nil
        return HStack(spacing: 10) {
            SearchField(prompt: "Name, invoice, note or amount", text: $search)
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(LedgerSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Method", selection: $method) {
                    Text("Any method").tag(PaymentMethod?.none)
                    ForEach(PaymentMethod.allCases, id: \.self) { Text(AccountingExport.methodTitle($0)).tag(PaymentMethod?.some($0)) }
                }
                if !clients.isEmpty {
                    Picker("Client", selection: $client) {
                        Text("Every client").tag(UUID?.none)
                        ForEach(clients) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
            } label: {
                Image(systemName: narrowed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(narrowed ? Theme.accent(model.data.profile.accentColor) : .primary)
                    .frame(width: 52, height: 52)
                    .background(Look.card, in: Circle())
                    .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort and filter, \(sort.title)\(method.map { ", \(AccountingExport.methodTitle($0)) only" } ?? "")\(narrowed && client != nil ? ", one client" : "")")
        }
    }

    /// All, Money in, Money out, then one pill per kind that has entries in the period.
    private func filterChips(_ inPeriod: [LedgerEntry], tint: Color) -> some View {
        let kinds = LedgerKind.allCases.filter { k in inPeriod.contains { $0.kind == k } }
        let options: [(LedgerFilter, String)] = [(.all, "All"), (.moneyIn, "Money in"), (.moneyOut, "Money out")]
            + kinds.map { (.kind($0), $0.pluralTitle) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    let on = option.0 == filter
                    let n = inPeriod.filter(option.0.matches).count
                    Button { filter = option.0 } label: {
                        HStack(spacing: 6) {
                            Text(option.1).font(.callout.weight(.semibold))
                            if n > 0 && option.0 != .all {
                                Text("\(n)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(on ? tint : .secondary)
                            }
                        }
                        .foregroundStyle(on ? tint : Color.primary)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(on ? tint.opacity(0.16) : Look.field, in: Capsule())
                        .overlay(Capsule().stroke(on ? tint : Look.fieldStroke, lineWidth: on ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.0 == .all ? option.1 : "\(option.1), \(n)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: the list

    private func dayGroup(_ group: LedgerGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(dayTitle(group.start)).font(.headline).foregroundStyle(.secondary)
                Spacer()
                Text(signed(group.totals.net)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(group.totals.net.cents > 0 ? Color.green : .secondary)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(dayTitle(group.start)), net \(signed(group.totals.net))")
            .accessibilityAddTraits(.isHeader)
            entriesCard(group.entries)
        }
    }

    private func entriesCard(_ entries: [LedgerEntry]) -> some View {
        Card(padding: 4) {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().overlay(Look.stroke).padding(.leading, 70) }
                    row(entry)
                }
            }
        }
    }

    @ViewBuilder private func row(_ e: LedgerEntry) -> some View {
        let target = destination(e)
        Button { opened = target } label: {
            HStack(spacing: 12) {
                KindIcon(kind: e.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(e.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    Text(e.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(signed(e.signedAmount)).font(.headline).monospacedDigit()
                        .foregroundStyle(e.direction == .moneyIn ? Color.green : .primary)
                    if sort == .largest || sort == .smallest {
                        Text(e.date.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(e))
        .accessibilityHint(target == nil ? "" : (e.kind == .payment ? "Opens the invoice" : "Opens the expense"))
    }

    private func destination(_ e: LedgerEntry) -> Opened? {
        switch e.link {
        case .invoice(let id, let number):
            return model.data.invoices.contains { $0.id == id } ? .invoice(number) : nil
        case .expense(let id):
            return model.data.expenses.first { $0.id == id }.map { .expense($0) }
        case .timeEntry:
            return nil
        }
    }

    private func accessibilityText(_ e: LedgerEntry) -> String {
        var parts = [e.name, "\(e.direction.title), \(e.amount.formatted)", e.detail,
                     e.date.formatted(.dateTime.weekday(.wide).month(.wide).day())]
        if !e.note.isEmpty && e.kind != .crewPay { parts.append(e.note) }
        return parts.joined(separator: ". ")
    }

    /// "+$45.00" for money in, "−$60.00" for money out.
    private func signed(_ m: Money) -> String {
        if m.cents == 0 { return Money.zero.formatted }
        return (m.cents > 0 ? "+" : "\u{2212}") + Money(cents: abs(m.cents)).formatted
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: Date(), toGranularity: .year)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
                        : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }

    // MARK: export

    private func exportLink(_ rows: [LedgerEntry], range: DateInterval?) -> some View {
        let file = CSVFile(name: fileName(range), text: LedgerCSV.export(rows))   // CSVFile: ExpensesViews.swift
        return ShareLink(item: file, preview: SharePreview(file.name)) {
            Card(padding: 12) {
                CardLinkRow(icon: "square.and.arrow.up", tint: .blue, title: "Export \(rows.count) transaction\(rows.count == 1 ? "" : "s")",
                            detail: "A spreadsheet of this list for your accountant")
            }
        }
        .buttonStyle(.plain)
    }

    /// "transactions-2027-01-01-to-2027-01-31.csv", or "transactions-2027-01-15.csv" for all time.
    private func fileName(_ range: DateInterval?) -> String {
        let f = DateFormatter.make("yyyy-MM-dd")
        f.locale = Locale(identifier: "en_US_POSIX")
        guard let range else { return "transactions-\(f.string(from: Date())).csv" }
        let lastDay = max(range.start, range.end.addingTimeInterval(-1))
        return "transactions-\(f.string(from: range.start))-to-\(f.string(from: lastDay)).csv"
    }
}

/// The round colored icon for a kind of transaction. It grows with the text size.
private struct KindIcon: View {
    let kind: LedgerKind
    @ScaledMetric(relativeTo: .headline) private var size: CGFloat = 44
    var body: some View {
        Image(systemName: kind.icon)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(kind.tint)
            .frame(width: size, height: size)
            .background(kind.tint.opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

private extension String {
    /// "this month" -> "This month"
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

private extension View {
    /// A row of the list drawn like the app's other pages: no separator, the page color behind it, the page margins.
    func ledgerRow(vertical: CGFloat = 8) -> some View {
        self.frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16))
    }
}
#endif
