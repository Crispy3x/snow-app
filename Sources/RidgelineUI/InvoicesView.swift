#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The colors of an invoice's status, the same on the list and in the invoice itself.
extension InvoiceStatus {
    var tint: Color {
        switch self {
        case .draft: return .gray
        case .sent: return .blue
        case .partiallyPaid: return .orange
        case .paid: return .green
        case .overdue: return .red
        case .void: return .gray
        }
    }

    var title: String { AccountingExport.statusTitle(self) }
}

/// Every invoice in one place: what is owed, what is late and what came in this month at the top, then the list with
/// filters, search and sort. Run billing makes drafts from the visit log and finished jobs; nothing is sent until the
/// owner sends it, and late fees are never added automatically. Contracts are on their own tab.
struct InvoicesView: View {
    @Environment(AppModel.self) private var model

    private enum Tab: Hashable { case invoices, contracts }
    /// A swipe or menu action that waits for the owner to confirm.
    private enum Ask: Identifiable {
        case send(String, to: String), remind(String), delete(String)
        var id: String {
            switch self {
            case .send(let n, _): return "send-\(n)"
            case .remind(let n): return "remind-\(n)"
            case .delete(let n): return "delete-\(n)"
            }
        }
    }

    @State private var tab: Tab = .invoices
    @State private var filter: InvoiceFilter = .all
    @State private var sort: InvoiceSort = .newest
    @State private var search = ""
    @State private var message: String?
    @State private var sendingReminders = false
    @State private var working: String?
    @State private var openedInvoice: String?
    @State private var showingNew = false
    @State private var ask: Ask?

    var body: some View {
        ScreenStack {
            // Crew can reach this screen from the visit log's "Needs your attention" rows, so it checks for itself.
            if model.data.can(.viewRevenue) {
                page
            } else {
                AppPage(title: "Invoices", icon: "doc.text.fill") {
                    EmptyCard(icon: "lock.fill", title: "Not available", message: "Ask the owner to let you see revenue and invoices.")
                }
            }
        }
    }

    // MARK: page

    private var page: some View {
        let now = Date()
        let tint = Theme.accent(model.data.profile.accentColor)
        return List {
            ScreenHeader(icon: "doc.text.fill", title: "Invoices", trailing: countText).pageRow()
            if !model.data.contracts.isEmpty {
                PillChoice(options: [(Tab.invoices, "Invoices", nil), (Tab.contracts, "Contracts", nil)], selection: $tab).pageRow()
            }
            if let message { messageCard(message).pageRow() }
            if tab == .invoices {
                invoicesTab(now: now, tint: tint)
            } else {
                contractsTab
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, Look.tabBarClearance, for: .scrollContent)
        .defaultScrollAnchor(ScreenshotMode.anchor)
        .scrollDismissesKeyboard(.interactively)
        .background(PageBackdrop())
        .animation(.default, value: filter)
        .animation(.default, value: sort)
        .sheet(isPresented: Binding(get: { openedInvoice != nil }, set: { if !$0 { openedInvoice = nil } })) {
            if let n = openedInvoice { InvoiceDetailSheet(number: n) }
        }
        .sheet(isPresented: $showingNew) { QuickInvoiceSheet() }
        .alert(askTitle, isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }), presenting: ask) { a in
            switch a {
            case .send(let n, _): Button("Send") { send(n) }
            case .remind(let n): Button("Send reminder") { remind(n) }
            case .delete(let n): Button("Delete", role: .destructive) { message = model.deleteDraftInvoice(number: n) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { a in
            switch a {
            case .send(_, let to): Text("It goes to \(to) as a PDF with your pay links.")
            case .remind: Text("A friendly note that the invoice is past due, with your pay links. Each invoice gets at most three, a week apart.")
            case .delete: Text("The draft was never sent, so it is removed for good. The jobs or storms on it can be invoiced again.")
            }
        }
    }

    private var countText: String {
        let n = model.data.invoices.count
        return n == 0 ? "" : "\(n) total"
    }

    private var askTitle: String {
        switch ask {
        case .send(let n, _): return "Email invoice \(n)?"
        case .remind(let n): return "Send a reminder for \(n)?"
        case .delete(let n): return "Delete draft \(n)?"
        case nil: return ""
        }
    }

    // MARK: invoices tab

    @ViewBuilder private func invoicesTab(now: Date, tint: Color) -> some View {
        let all = model.data.invoices
        HStack(spacing: 12) {
            PrimaryActionButton(title: "New invoice", icon: "plus") { showingNew = true }
            SecondaryActionButton(title: "Run billing", icon: "arrow.triangle.2.circlepath") { message = model.runBilling() }
        }
        .pageRow()
        if all.isEmpty {
            emptyState.pageRow()
        } else {
            summaryCards(InvoiceList.summary(all, now: now), tint: tint).pageRow()
        }
        if !model.data.uninvoicedWork().isEmpty {
            ReadyToBillCard().pageRow()   // finished jobs waiting for an invoice (JobBillingViews.swift)
        }
        let reminders = model.reminderPlan()
        if !reminders.messages.isEmpty {
            CardGroup(title: "Overdue", footer: "Only clients who agreed to messages get one. Each invoice gets at most three, a week apart.") {
                PrimaryActionButton(title: sendingReminders ? "Sending..." : "Send \(reminders.messages.count) friendly reminder\(reminders.messages.count == 1 ? "" : "s")",
                                    icon: "bell.fill") {
                    Task {
                        sendingReminders = true
                        message = await model.sendReminders()
                        sendingReminders = false
                    }
                }
                .disabled(sendingReminders)
            }
            .pageRow()
        }
        if !all.isEmpty {
            searchAndSort.pageRow()
            filterChips(InvoiceList.counts(all, now: now), tint: tint).pageRow(horizontal: 0)
            let rows = InvoiceList.rows(model.data, filter: filter, search: search, sort: sort, now: now)
            if rows.isEmpty {
                noMatches.pageRow()
            }
            ForEach(rows) { row in
                invoiceRow(row, now: now)
                    .pageRow(vertical: 5)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingActions(row) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) { trailingActions(row) }
                    .contextMenu { menuActions(row) }
            }
            exportLink.pageRow()
            Text("Swipe an invoice to mark it paid, send it or remind the client. Open it to email the PDF with your pay links or record a part payment. Drafts are not counted as owed until they are sent. Late fees are never added automatically.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pageRow()
        }
    }

    // MARK: summary

    private func summaryCards(_ s: InvoiceSummary, tint: Color) -> some View {
        HStack(spacing: 10) {
            summaryCard(title: "Outstanding", amount: s.outstanding,
                        detail: s.outstandingCount == 0 ? "Nothing owed" : "\(s.outstandingCount) unpaid",
                        color: tint, target: .unpaid, tint: tint)
            summaryCard(title: "Overdue", amount: s.overdue,
                        detail: s.overdueCount == 0 ? "None late" : "\(s.overdueCount) past due",
                        color: s.overdueCount > 0 ? .red : .secondary, target: .overdue, tint: tint)
            summaryCard(title: "Paid", amount: s.paidThisMonth,
                        detail: "This month",
                        color: s.paidThisMonth.cents > 0 ? .green : .secondary, target: .paid, tint: tint)
        }
    }

    private func summaryCard(title: String, amount: Money, detail: String, color: Color, target: InvoiceFilter, tint: Color) -> some View {
        let on = filter == target
        return Button {
            filter = on ? .all : target
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.4).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Text(amount.formatted).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(color == .secondary ? Color.primary : color)
                    .lineLimit(1).minimumScaleFactor(0.55)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? tint.opacity(0.12) : Look.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? tint : Look.stroke, lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(amount.formatted), \(detail)")
        .accessibilityHint(on ? "Shows all invoices" : "Shows only these invoices")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: search, sort and filters

    private var searchAndSort: some View {
        HStack(spacing: 10) {
            SearchField(prompt: "Client, address or number", text: $search)
            Menu {
                Picker("Sort", selection: $sort) {
                    ForEach(InvoiceSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                    .frame(width: 52, height: 52)
                    .background(Look.card, in: Circle())
                    .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort, \(sort.title)")
        }
    }

    private func filterChips(_ counts: [InvoiceFilter: Int], tint: Color) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(InvoiceFilter.allCases, id: \.self) { f in
                    let on = f == filter
                    let n = counts[f] ?? 0
                    Button { filter = f } label: {
                        HStack(spacing: 6) {
                            Text(f.title).font(.callout.weight(.semibold))
                            if n > 0 {
                                Text("\(n)").font(.caption.weight(.bold)).monospacedDigit()
                                    .foregroundStyle(on ? tint : (f == .overdue ? Look.bad : .secondary))
                            }
                        }
                        .foregroundStyle(on ? tint : Color.primary)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(on ? tint.opacity(0.16) : Look.field, in: Capsule())
                        .overlay(Capsule().stroke(on ? tint : Look.fieldStroke, lineWidth: on ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        // The chips scroll to the screen's edge, so a chip that does not fit shows cut off rather than hidden.
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }

    // MARK: rows

    private func invoiceRow(_ row: InvoiceListRow, now: Date) -> some View {
        let inv = row.invoice
        return Button { openedInvoice = inv.number } label: {
            Card(padding: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(row.clientName).font(.title3.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(inv.total.formatted).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
                            .strikethrough(row.status == .void, color: .secondary)
                    }
                    HStack(alignment: .center, spacing: 10) {
                        Text(row.address.isEmpty ? " " : row.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 8)
                        if working == inv.number {
                            ProgressView().controlSize(.small)
                        }
                        StatusPill(text: row.status.title, color: row.status.tint).fixedSize()
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(inv.number) · Issued \(Self.shortDate(inv.issueDate))").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 8)
                        dueText(row, now: now)
                    }
                    if let breakdown = Self.breakdown(inv) {
                        Text(breakdown).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    if row.status == .partiallyPaid || (row.status == .overdue && inv.paid.cents > 0) {
                        HStack {
                            Text("Paid \(inv.paid.formatted)").font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                            Text("Balance \(inv.balance.formatted)").font(.footnote.weight(.semibold)).foregroundStyle(row.status.tint)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the invoice")
    }

    @ViewBuilder private func dueText(_ row: InvoiceListRow, now: Date) -> some View {
        let inv = row.invoice
        switch row.status {
        case .paid:
            Text("Paid in full").font(.footnote).foregroundStyle(.secondary)
        case .void:
            Text("Void").font(.footnote).foregroundStyle(.secondary)
        case .overdue:
            let days = max(Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: inv.dueDate),
                                                           to: Calendar.current.startOfDay(for: now)).day ?? 0, 1)
            Text("\(days) day\(days == 1 ? "" : "s") late").font(.footnote.weight(.semibold)).foregroundStyle(Look.bad)
        default:
            Text("Due \(Self.shortDate(inv.dueDate))").font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// "Subtotal $200.00 · Discount -$20.00 · Tax $14.40", only when the invoice has a discount or tax.
    private static func breakdown(_ inv: Invoice) -> String? {
        let t = inv.totals
        guard t.discount.cents > 0 || t.tax.cents > 0 else { return nil }
        var parts = ["Subtotal \(t.subtotal.formatted)"]
        if t.discount.cents > 0 { parts.append("Discount -\(t.discount.formatted)") }
        if t.tax.cents > 0 { parts.append("\(t.taxInfo?.label.isEmpty == false ? t.taxInfo!.label : "Tax") \(t.tax.formatted)") }
        return parts.joined(separator: " · ")
    }

    private static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    // MARK: row actions

    private func isOpen(_ row: InvoiceListRow) -> Bool { row.status != .void && row.status != .paid && row.invoice.balance.cents > 0 }

    /// Who the invoice email would go to, or nil when it cannot be emailed (no consent, no valid address, paid, void).
    private func emailTarget(_ row: InvoiceListRow) -> String? {
        guard isOpen(row), case .ready(let m) = model.data.invoiceEmail(number: row.invoice.number) else { return nil }
        return m.to
    }

    @ViewBuilder private func leadingActions(_ row: InvoiceListRow) -> some View {
        if isOpen(row) {
            Button { message = model.markInvoicePaid(number: row.invoice.number) } label: { Label("Mark paid", systemImage: "checkmark.circle.fill") }
                .tint(.green)
        }
    }

    @ViewBuilder private func trailingActions(_ row: InvoiceListRow) -> some View {
        let n = row.invoice.number
        if row.status == .draft {
            Button(role: .destructive) { ask = .delete(n) } label: { Label("Delete", systemImage: "trash") }
        }
        if let to = emailTarget(row) {
            Button { ask = .send(n, to: to) } label: {
                Label(row.status == .draft ? "Send" : "Resend", systemImage: "paperplane.fill")
            }
            .tint(.blue)
        }
        if model.canRemind(invoiceNumber: n) {
            Button { ask = .remind(n) } label: { Label("Remind", systemImage: "bell.fill") }
                .tint(.orange)
        }
    }

    @ViewBuilder private func menuActions(_ row: InvoiceListRow) -> some View {
        let n = row.invoice.number
        Button { openedInvoice = n } label: { Label("Open", systemImage: "doc.text") }
        if isOpen(row) {
            Button { message = model.markInvoicePaid(number: n) } label: { Label("Mark paid", systemImage: "checkmark.circle") }
        }
        if let to = emailTarget(row) {
            Button { ask = .send(n, to: to) } label: { Label(row.status == .draft ? "Send" : "Resend", systemImage: "paperplane") }
        }
        if model.canRemind(invoiceNumber: n) {
            Button { ask = .remind(n) } label: { Label("Remind", systemImage: "bell") }
        }
        if row.status == .draft {
            Button(role: .destructive) { ask = .delete(n) } label: { Label("Delete draft", systemImage: "trash") }
        }
    }

    private func send(_ number: String) {
        working = number
        Task { message = await model.emailInvoice(number: number); working = nil }
    }

    private func remind(_ number: String) {
        working = number
        Task { message = await model.sendReminder(number: number); working = nil }
    }

    // MARK: empty states and messages

    private var emptyState: some View {
        Card {
            VStack(spacing: 12) {
                Image(systemName: "doc.text").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("No invoices yet").font(.title3.bold())
                Text("Make one in a few taps from your price list, or tap Run billing to turn finished jobs and logged storms into drafts. Nothing goes to a client until you send it.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                PrimaryActionButton(title: "Create your first invoice", icon: "plus") { showingNew = true }
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }

    private var noMatches: some View {
        Card {
            VStack(spacing: 10) {
                Image(systemName: search.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass").font(.system(size: 36)).foregroundStyle(.secondary)
                Text(search.isEmpty ? "No \(filter.title.lowercased()) invoices" : "No invoices match \u{201C}\(search)\u{201D}").font(.headline).multilineTextAlignment(.center)
                Button("Show all invoices") { filter = .all; search = "" }.font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
        }
    }

    private func messageCard(_ text: String) -> some View {
        Card(padding: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.accent(model.data.profile.accentColor))
                Text(text).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Button { message = nil } label: { Image(systemName: "xmark").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
        }
    }

    private var exportLink: some View {
        // A real .csv file (ExpensesViews.swift), not the spreadsheet pasted as text into a message.
        ShareLink(item: CSVFile(name: "invoices.csv", text: model.invoicesCSV()), preview: SharePreview("invoices.csv")) {
            Label("Export all as CSV", systemImage: "square.and.arrow.up")
                .font(.title3.weight(.medium)).foregroundStyle(.primary)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Look.pill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: contracts tab

    @ViewBuilder private var contractsTab: some View {
        let contracts = model.data.currentContracts
        if contracts.isEmpty {
            EmptyCard(icon: "doc.plaintext", title: "No contracts yet", message: "Accept a quote to make one. Each storm is then billed under its terms.").pageRow()
        }
        ForEach(contracts) { contract in
            if let site = model.data.sites.first(where: { $0.id == contract.siteID }) {
                contractCard(contract, site: site).pageRow()
            }
        }
        Text("Each address bills under its newest contract. One line per storm; skipped visits are never billed. Run billing on the Invoices tab makes drafts for every address at once.")
            .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageRow()
    }

    @ViewBuilder private func contractCard(_ contract: SnowContract, site: Site) -> some View {
        let visits = model.data.billingVisits(forSite: site.id)
        // The whole season under the contract: an agreement's rules (AgreementBilling.swift), or the older single terms as before.
        let result = contract.bill(visits: visits, includeSeasonalBase: true,
                                   context: AgreementBillingContext(servicePrices: model.data.servicePriceMap(forSite: site.id)), siteTrigger: site.triggerInches)
        CardGroup(title: "\(model.customerName(for: site)), \(site.address)") {
            if contract.agreement != nil { Text(contract.summary).font(.footnote).foregroundStyle(.secondary) }
            AgreementContractStatus(contract: contract)        // AgreementViews.swift: installments and the seasonal cap
            if result.lines.isEmpty { Text("No storms logged yet.").foregroundStyle(.secondary) }
            ForEach(Array(result.lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top) {
                    Text(line.description).font(.footnote)
                    Spacer()
                    Text(line.amount.formatted)
                }
            }
            RowDivider()
            HStack {
                Text("Total").bold()
                Spacer()
                Text(result.total.formatted).bold()
            }
            SecondaryActionButton(title: "Create invoice for unbilled storms", icon: "doc.badge.plus") { message = model.createInvoice(for: contract) }
            if result.capReached {
                Label("Included pushes used up: further pushes bill as overage", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(Look.stormText)
            }
            if result.skippedVisitCount > 0 {
                Text("\(result.skippedVisitCount) skipped visit(s) not billed")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private extension View {
    /// A row of the invoices list drawn like the rest of the app's pages: no separator, the page color behind it,
    /// the page's side margins and the same width limit on iPad and Mac.
    func pageRow(vertical: CGFloat = 8, horizontal: CGFloat = 16) -> some View {
        self.frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
    }
}
#endif
