#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
import RidgelineCore
#if canImport(Charts)
import Charts
#endif

/// Everything about the business on one page, for a week, month, quarter, year, snow season or chosen days, next to the
/// period before: money in and owed, tax, tips, discounts, spending, profit, the work done and the clients.
/// Owners only: an employee who reaches it sees a short note instead of the numbers.
struct ReportsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var period = ReportPeriod(kind: .month, anchor: Date())
    @State private var showSample = false
    @State private var sampleData: AppData?
    @State private var pickingCustom = false
    @State private var customStart = Date()
    @State private var customEnd = Date()

    private var calendar: Calendar { .current }
    private var tint: Color { Theme.accent(model.data.profile.accentColor) }

    /// A business with fewer than three sent invoices gets the Sample data switch, so the page is not just empty charts.
    private var hasLittleData: Bool { model.data.invoices.filter { !$0.isVoid && $0.sentAt != nil }.count < 3 }
    private var usingSample: Bool { showSample && hasLittleData }

    var body: some View {
        ScreenStack {
            if model.data.isOwnerSession {
                page
            } else {
                AppPage(title: "Reports", icon: "chart.bar.xaxis") {
                    EmptyCard(icon: "lock.fill", title: "Reports are for the owner",
                              message: "Ask the owner of the business for the numbers you need.")
                }
            }
        }
    }

    // MARK: page

    @ViewBuilder private var page: some View {
        let now = Date()
        let source = usingSample ? (sampleData ?? ReportsSample.data(now: now, calendar: calendar)) : model.data
        let s = ReportsSnapshot.compute(for: source, period: period, now: now, calendar: calendar)
        let title = period.title(calendar: calendar)
        ScrollView {
            LazyVStack(spacing: 16, pinnedViews: [.sectionHeaders]) {
                titleRow(s, title: title)
                Section {
                    if hasLittleData { sampleCard }
                    if usingSample { sampleBadge }
                    heroCard(s)
                    paidCard(s)
                    statGrid(s)
                    operationsCard(s)
                    expensesCard(s)
                    if model.data.isOwnerSession && !usingSample { transactionsLink }   // TransactionsView.swift
                    if !usingSample { opsReportLinks }                                   // OpsReportsViews.swift
                    clientsCard(s)
                    revenueByClientCard(s)
                    revenueByServiceCard(s)
                    notesCard(s)
                } header: {
                    periodBar(s, title: title, now: now)
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, Look.tabBarClearance)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)
        .clipped()                                   // cards stop at the sticky period bar instead of showing under the status bar
        .background(Look.page.ignoresSafeArea())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: period)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showSample)
        .onChange(of: showSample) { _, on in
            if on && sampleData == nil { sampleData = ReportsSample.data(now: Date(), calendar: calendar) }
        }
        .sheet(isPresented: $pickingCustom) { customSheet }
    }

    private func titleRow(_ s: ReportsSnapshot, title: String) -> some View {
        HStack(spacing: 14) {
            IconTile(icon: "chart.bar.xaxis", size: 54)
            Text("Reports").font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            shareMenu(s, title: title)
        }
    }

    // MARK: period

    private func periodBar(_ s: ReportsSnapshot, title: String, now: Date) -> some View {
        let atLatest = period.isCurrentOrLater(now: now, calendar: calendar)
        return HStack(spacing: 8) {
            Button { period = period.shifted(by: -1, calendar: calendar) } label: {
                Image(systemName: "chevron.left").font(.body.weight(.semibold)).foregroundStyle(.primary)
                    .frame(width: 40, height: 40).background(Look.pill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Previous \(period.kind.title.lowercased())")
            Text(title).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Button { period = period.shifted(by: 1, calendar: calendar) } label: {
                Image(systemName: "chevron.right").font(.body.weight(.semibold)).foregroundStyle(.primary)
                    .frame(width: 40, height: 40).background(Look.pill, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(atLatest).opacity(atLatest ? 0.35 : 1)
            .accessibilityLabel("Next \(period.kind.title.lowercased())")
            Spacer(minLength: 4)
            Menu {
                ForEach(ReportPeriodKind.allCases, id: \.self) { kind in
                    Button { choose(kind, current: s) } label: {
                        if kind == period.kind { Label(kind.title, systemImage: "checkmark") } else { Text(kind.title) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(period.kind.title).font(.callout.weight(.medium)).lineLimit(1).fixedSize()
                    Image(systemName: "chevron.down").font(.footnote)
                }
                .foregroundStyle(.primary).padding(.horizontal, 14).padding(.vertical, 10)
                .background(Look.card, in: Capsule()).overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Period: \(period.kind.title)")
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Look.page)
    }

    private func choose(_ kind: ReportPeriodKind, current s: ReportsSnapshot) {
        if kind == .custom {
            customStart = s.interval.start
            customEnd = s.interval.end.addingTimeInterval(-1)
            pickingCustom = true
        } else {
            period = ReportPeriod(kind: kind, anchor: Date())
        }
    }

    private var customSheet: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $customStart, displayedComponents: .date)
                DatePicker("To", selection: $customEnd, in: customStart..., displayedComponents: .date)
            }
            .navigationTitle("Choose days")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pickingCustom = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show") {
                        period = ReportPeriod(kind: .custom, anchor: customStart, customStart: customStart, customEnd: max(customEnd, customStart))
                        pickingCustom = false
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: sample

    private var sampleCard: some View {
        Card {
            Toggle(isOn: $showSample) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sample data").font(.headline)
                    Text("Shows made-up numbers so you can see what this page does. Your own numbers fill in as you send invoices.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .tint(tint)
        }
    }

    private var sampleBadge: some View {
        Label("Sample numbers, not your business", systemImage: "eye.fill")
            .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Color.orange.opacity(0.15), in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: total invoiced

    private func heroCard(_ s: ReportsSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                CapsLabel(text: "Total invoiced")
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(s.current.invoiced.formatted).font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .lineLimit(1).minimumScaleFactor(0.5)
                    ChangeChip(change: s.change(\.invoiced), against: period.kind.previousPhrase)
                }
                Text("\(s.current.invoiceCount) invoice\(s.current.invoiceCount == 1 ? "" : "s") \u{B7} \(s.previous.invoiced.formatted) \(period.kind.previousPhrase)")
                    .font(.footnote).foregroundStyle(.secondary)
                cumulativeChart(s)
                HStack(spacing: 16) {
                    LegendDot(color: tint, text: "This \(period.kind == .custom ? "period" : period.kind.title.lowercased())")
                    LegendDot(color: .gray, text: "Previous", dashed: true)
                }
            }
        }
    }

    @ViewBuilder private func cumulativeChart(_ s: ReportsSnapshot) -> some View {
        if s.current.invoiceCount == 0 && s.previous.invoiceCount == 0 {
            PlaceholderChart(style: .line, message: "No invoices for this period")
        } else {
            #if canImport(Charts)
            let current = Self.points(s.cumulativeInvoiced)
            let previous = Self.points(s.previousCumulativeInvoiced)
            Chart {
                ForEach(previous) { p in
                    LineMark(x: .value("Step", p.id), y: .value("Amount", p.value), series: .value("Period", "Previous"))
                        .foregroundStyle(Color.gray.opacity(0.75))
                        .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
                        .interpolationMethod(.monotone)
                }
                ForEach(current) { p in
                    AreaMark(x: .value("Step", p.id), yStart: .value("Base", 0.0), yEnd: .value("Amount", p.value))
                        .foregroundStyle(LinearGradient(colors: [tint.opacity(0.35), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Step", p.id), y: .value("Amount", p.value), series: .value("Period", "This"))
                        .foregroundStyle(tint)
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: 0...max(s.buckets.count - 1, 1))
            .chartXAxis {
                AxisMarks(values: Self.ticks(s.buckets.count)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let i = value.as(Int.self) { Text(stepLabel(s, i)) } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let d = value.as(Double.self) { Text(Self.shortMoney(d)) } }
                }
            }
            .frame(height: 200)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Running total invoiced")
            .accessibilityValue("\(s.current.invoiced.formatted) so far this period, compared with \(s.previous.invoiced.formatted) \(period.kind.previousPhrase)")
            #endif
        }
    }

    // MARK: paid and unpaid

    private var transactionsLink: some View {
        NavigationLink {
            TransactionsView().environment(\.embeddedInStack, true).circleBack().pageBackground()
        } label: {
            Card(padding: 12) {
                CardLinkRow(icon: "arrow.left.arrow.right", tint: .green, title: "See all transactions",
                            detail: "Every payment, expense and crew pay, day by day")
            }
        }
        .buttonStyle(.plain)
    }

    /// Storm by storm and property by property, with CSV and PDF.
    private var opsReportLinks: some View {
        Card(padding: 12) {
            VStack(spacing: 12) {
                NavigationLink {
                    PlanGatedPage(feature: .opsReports, title: "Storm reports", icon: "cloud.snow.fill") { OpsStormReportsView() }
                        .environment(\.embeddedInStack, true).circleBack().pageBackground()
                } label: {
                    CardLinkRow(icon: "cloud.snow.fill", tint: .blue, title: "Storm reports", detail: "Visits, hours, salt, revenue, sub cost and margin per storm")
                }
                RowDivider()
                NavigationLink {
                    PlanGatedPage(feature: .opsReports, title: "Property reports", icon: "house.fill") { OpsPropertyReportsList() }
                        .environment(\.embeddedInStack, true).circleBack().pageBackground()
                } label: {
                    CardLinkRow(icon: "house.fill", tint: .indigo, title: "Property reports", detail: "Season history, salt, billed and collected")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func paidCard(_ s: ReportsSnapshot) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        LegendDot(color: .green, text: "Paid")
                        Text(s.current.paid.formatted).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        LegendDot(color: .orange, text: "Unpaid")
                        Text(s.current.unpaid.formatted).font(.title2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                .accessibilityElement(children: .combine)
                if s.current.invoiceCount == 0 {
                    PlaceholderChart(style: .bars, message: "No invoices for this period")
                } else {
                    #if canImport(Charts)
                    Chart {
                        ForEach(s.buckets) { b in
                            BarMark(x: .value("Date", b.start, unit: chartUnit(s)), y: .value("Amount", Self.dollars(b.paid)))
                                .foregroundStyle(by: .value("Status", "Paid"))
                            BarMark(x: .value("Date", b.start, unit: chartUnit(s)), y: .value("Amount", Self.dollars(b.unpaid)))
                                .foregroundStyle(by: .value("Status", "Unpaid"))
                        }
                    }
                    .chartForegroundStyleScale(["Paid": Color.green, "Unpaid": Color.orange])
                    .chartLegend(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                            AxisGridLine()
                            AxisValueLabel { if let d = value.as(Double.self) { Text(Self.shortMoney(d)) } }
                        }
                    }
                    .frame(height: 150)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Paid and unpaid by \(s.unit.rawValue)")
                    .accessibilityValue("\(s.current.paid.formatted) paid and \(s.current.unpaid.formatted) still owed on invoices from this period")
                    #endif
                }
                if s.current.overdue.cents > 0 {
                    Label("\(s.current.overdue.formatted) of it is past due", systemImage: "exclamationmark.circle.fill")
                        .font(.footnote.weight(.medium)).foregroundStyle(.red)
                }
            }
        }
    }

    // MARK: small numbers

    private func statGrid(_ s: ReportsSnapshot) -> some View {
        let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
        let shown = max(s.cumulativeInvoiced.count, 1)        // steps up to today, so the lines do not drop to zero in the future
        func series(_ f: (ReportBucket) -> Double) -> [Double] { s.buckets.prefix(shown).map(f) }
        let taxNote = ReportInvoiceAmounts.tracksTaxAndDiscounts ? nil : "Not on invoices yet"
        return LazyVGrid(columns: columns, spacing: 12) {
            ReportStatTile(title: "Tax", value: s.current.tax.formatted, change: s.change(\.tax), note: taxNote,
                     series: series { Self.dollars($0.tax) }, color: .indigo)
            ReportStatTile(title: "Tips", value: "\(s.current.tipTaps) tap\(s.current.tipTaps == 1 ? "" : "s")", change: s.change(\.tipTaps),
                     note: "Paid straight to your crew", series: series { Double($0.tipTaps) }, color: .pink)
            ReportStatTile(title: "Discounts", value: s.current.discounts.formatted, change: s.change(\.discounts), note: taxNote,
                     series: series { Self.dollars($0.discounts) }, color: .purple, goodWhenUp: false)
            ReportStatTile(title: "Expenses", value: s.current.expenses.formatted, change: s.change(\.expenses), note: nil,
                     series: series { Self.dollars($0.expenses) }, color: .orange, goodWhenUp: false)
            ReportStatTile(title: "Net profit", value: s.current.netProfit.formatted, change: s.change(\.netProfit), note: nil,
                     series: series { Self.dollars($0.received - $0.expenses) }, color: .green,
                     valueColor: s.current.netProfit.cents < 0 ? .red : .primary)
            ReportStatTile(title: "Outstanding", value: s.current.unpaid.formatted, change: s.change(\.unpaid), note: nil,
                     series: series { Self.dollars($0.unpaid) }, color: .red, goodWhenUp: false)
        }
    }

    // MARK: operations

    private func operationsCard(_ s: ReportsSnapshot) -> some View {
        let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
        return CardGroup(title: "Operations") {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                OpTile(icon: "checkmark.circle.fill", tint: .green, title: "Jobs completed", value: "\(s.current.jobsCompleted)", change: s.change(\.jobsCompleted))
                OpTile(icon: "cloud.snow.fill", tint: .blue, title: "Storms worked", value: "\(s.current.stormsWorked)", change: s.change(\.stormsWorked))
                OpTile(icon: "mappin.and.ellipse", tint: .teal, title: "Visits logged", value: "\(s.current.visits)", change: s.change(\.visits))
                OpTile(icon: "clock.fill", tint: .purple, title: "Crew hours", value: String(format: "%.1f", s.current.crewHours),
                       change: ReportChange.percent(s.current.crewHours, s.previous.crewHours))
            }
        }
    }

    // MARK: expenses

    private func expensesCard(_ s: ReportsSnapshot) -> some View {
        let slices = s.expensesByCategory.map { DonutSlice(id: $0.id, name: $0.category.title, amount: $0.total, color: Self.color(for: $0.category)) }
        return CardGroup(title: "Expenses") {
            CapsLabel(text: "By category")
            if slices.isEmpty {
                PlaceholderChart(style: .donut, message: "No expenses for this period")
            } else {
                DonutChart(slices: slices, centerTitle: "Spent", centerValue: s.current.expenses.formatted, what: "Expenses by category")
                DonutLegend(slices: slices)
            }
            if s.current.laborCost.cents > 0 {
                RowDivider()
                FactRow(label: "Crew pay (not in the chart)", value: s.current.laborCost.formatted)
            }
        }
    }

    // MARK: clients

    private func clientsCard(_ s: ReportsSnapshot) -> some View {
        CardGroup(title: "Clients", footer: "New clients are the ones whose first invoice is in this period.") {
            ClientStatRow(label: "Total clients", value: "\(s.totalClients)", change: nil, against: "")
            RowDivider()
            ClientStatRow(label: "New clients", value: "\(s.current.newClients)", change: s.change(\.newClients), against: period.kind.previousPhrase)
            RowDivider()
            ClientStatRow(label: "Clients invoiced", value: "\(s.current.clientsInvoiced)", change: s.change(\.clientsInvoiced), against: period.kind.previousPhrase)
            RowDivider()
            ClientStatRow(label: "Average invoice", value: s.current.averageInvoice.formatted, change: s.change(\.averageInvoice), against: period.kind.previousPhrase)
        }
    }

    private func revenueByClientCard(_ s: ReportsSnapshot) -> some View {
        let palette: [Color] = [tint, .teal, .orange, .purple, .pink, .yellow, .mint]
        let slices = s.revenueByClient.enumerated().map { i, c in
            DonutSlice(id: c.id, name: c.name, amount: c.amount, color: c.isOther ? .gray : palette[i % palette.count])
        }
        return CardGroup(title: "Revenue by client") {
            if slices.isEmpty {
                PlaceholderChart(style: .donut, message: "No invoices for this period")
            } else {
                DonutChart(slices: slices, centerTitle: "Invoiced", centerValue: s.current.invoiced.formatted, what: "Revenue by client")
                DonutLegend(slices: slices)
            }
        }
    }

    @ViewBuilder private func revenueByServiceCard(_ s: ReportsSnapshot) -> some View {
        CardGroup(title: "Revenue by service") {
            if s.revenueByService.isEmpty {
                PlaceholderChart(style: .bars, message: "No invoices for this period")
            } else {
                #if canImport(Charts)
                Chart(s.revenueByService) { slice in
                    BarMark(x: .value("Amount", Self.dollars(slice.amount)), y: .value("Service", slice.name))
                        .foregroundStyle(tint.gradient)
                        .cornerRadius(5)
                        .annotation(position: .trailing) {
                            Text(Self.shortMoney(Self.dollars(slice.amount))).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                }
                .chartXAxis(.hidden)
                // Service names in readable type, without the grid lines and ticks the default axis draws.
                .chartYAxis { AxisMarks { _ in AxisValueLabel().font(.subheadline).foregroundStyle(Color.primary) } }
                .chartXScale(domain: 0...max(Self.dollars(s.revenueByService.map(\.amount).max() ?? .zero) * 1.3, 1))
                .frame(height: CGFloat(s.revenueByService.count) * 42 + 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Revenue by service")
                .accessibilityValue(s.revenueByService.map { "\($0.name) \($0.amount.formatted)" }.joined(separator: ", "))
                #endif
            }
        }
    }

    // MARK: notes, job costs and sharing

    private func notesCard(_ s: ReportsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Card(padding: 4) {
                NavigationLink { JobCostsView().environment(\.embeddedInStack, true).circleBack() } label: {
                    CardLinkRow(icon: "chart.bar.fill", tint: .teal, title: "Job costs", detail: "Which sites make money").padding(12)
                }
                .buttonStyle(.plain)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Total invoiced counts sent invoices dated in the period; drafts and void invoices are left out. Net profit is payments received minus expenses and crew pay, the same as Profit and expenses.")
                if !ReportInvoiceAmounts.tracksTaxAndDiscounts {
                    Text("Tax and discounts show here once invoices carry them.")
                }
                Text("Tips are taps on Tip the crew and Send a coffee on client pages. The money goes straight to your crew, so amounts are not known.")
                if !s.missingRates.isEmpty {
                    Text("\(s.missingRates.joined(separator: ", ")) clocked hours with no hourly rate, so their pay is not in net profit.")
                        .foregroundStyle(.orange)
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            .padding(.horizontal, 6)
        }
    }

    private func shareMenu(_ s: ReportsSnapshot, title: String) -> some View {
        let heading = "\(model.data.companyName.isEmpty ? "Report" : model.data.companyName): \(title)\(usingSample ? " (sample numbers)" : "")"
        let csv = CSVFile(name: ReportsCSV.filename(title: title), text: ReportsCSV.export(s, title: heading))
        let pdf = ReportPDFFile(name: ReportsCSV.filename(title: title).replacingOccurrences(of: ".csv", with: ".pdf"),
                                heading: heading, rows: Self.printRows(s))
        return Menu {
            ShareLink(item: csv, preview: SharePreview(csv.name)) { Label("Spreadsheet (CSV)", systemImage: "tablecells") }
            ShareLink(item: pdf, preview: SharePreview(pdf.name)) { Label("PDF", systemImage: "doc.richtext") }
        } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 19, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: 50, height: 50).background(Look.pill, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share report")
    }

    static func printRows(_ s: ReportsSnapshot) -> [ReportPDFFile.Row] {
        func change(_ c: Double?) -> String { c == nil ? "new" : ReportChange.text(c) }
        var rows: [ReportPDFFile.Row] = [
            .init(label: "Total invoiced", value: "\(s.current.invoiced.formatted)  (\(change(s.change(\.invoiced))))"),
            .init(label: "Paid", value: s.current.paid.formatted),
            .init(label: "Unpaid", value: s.current.unpaid.formatted),
            .init(label: "Past due", value: s.current.overdue.formatted),
            .init(label: "Payments received", value: s.current.received.formatted),
            .init(label: "Tax", value: s.current.tax.formatted),
            .init(label: "Discounts", value: s.current.discounts.formatted),
            .init(label: "Expenses", value: s.current.expenses.formatted),
            .init(label: "Crew pay", value: s.current.laborCost.formatted),
            .init(label: "Net profit", value: "\(s.current.netProfit.formatted)  (\(change(s.change(\.netProfit))))"),
            .init(label: "Jobs completed", value: "\(s.current.jobsCompleted)"),
            .init(label: "Storms worked", value: "\(s.current.stormsWorked)"),
            .init(label: "Visits logged", value: "\(s.current.visits)"),
            .init(label: "Crew hours", value: String(format: "%.1f", s.current.crewHours)),
            .init(label: "Tip taps", value: "\(s.current.tipTaps)"),
            .init(label: "Total clients", value: "\(s.totalClients)"),
            .init(label: "New clients", value: "\(s.current.newClients)"),
            .init(label: "Clients invoiced", value: "\(s.current.clientsInvoiced)"),
            .init(label: "Average invoice", value: s.current.averageInvoice.formatted),
        ]
        for c in s.expensesByCategory { rows.append(.init(label: "Expenses: \(c.category.title)", value: c.total.formatted)) }
        for c in s.revenueByClient { rows.append(.init(label: "Client: \(c.name)", value: c.amount.formatted)) }
        for c in s.revenueByService { rows.append(.init(label: "Service: \(c.name)", value: c.amount.formatted)) }
        return rows
    }

    // MARK: helpers

    struct Point: Identifiable {
        let id: Int
        let value: Double
    }

    static func points(_ list: [Money]) -> [Point] { list.enumerated().map { Point(id: $0.offset, value: dollars($0.element)) } }
    static func dollars(_ m: Money) -> Double { Double(m.cents) / 100 }

    /// Axis labels: the app's own money format, without the cents.
    static func shortMoney(_ dollars: Double) -> String {
        let text = Money(cents: Int((dollars * 100).rounded())).formatted
        for tail in [".00", ",00"] where text.hasSuffix(tail) { return String(text.dropLast(tail.count)) }
        return text
    }

    static func ticks(_ count: Int) -> [Int] {
        let step = count <= 7 ? 1 : (count <= 14 ? 3 : (count <= 31 ? 7 : max(count / 5, 1)))
        return Array(stride(from: 0, to: max(count, 1), by: step))
    }

    private func stepLabel(_ s: ReportsSnapshot, _ i: Int) -> String {
        guard s.buckets.indices.contains(i) else { return "" }
        let date = s.buckets[i].start
        switch s.unit {
        case .day: return DateFormatter.make(period.kind == .week ? "EEE" : "d").string(from: date)
        case .week: return DateFormatter.make("MMM d").string(from: date)
        case .month: return DateFormatter.make("MMM").string(from: date)
        }
    }

    private func chartUnit(_ s: ReportsSnapshot) -> Calendar.Component {
        switch s.unit {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        }
    }

    static func color(for category: ExpenseCategory) -> Color {
        switch category {
        case .fuel: return .orange
        case .saltAndMaterials: return .teal
        case .equipment: return .blue
        case .repairs: return .red
        case .insurance: return .indigo
        case .subcontractors: return .purple
        case .supplies: return .green
        case .other: return .gray
        }
    }
}

// MARK: - Pieces

/// "↑12%" in green, "↓3%" in red (the other way round when less is better), "New" when there was nothing before.
private struct ChangeChip: View {
    let change: Double?
    var against: String = ""
    var goodWhenUp = true
    var compact = false

    private var color: Color {
        guard let change else { return .blue }
        if change == 0 { return .secondary }
        return (change > 0) == goodWhenUp ? .green : .red
    }

    private var spoken: String {
        guard let change else { return "New, nothing \(against) to compare with" }
        if change == 0 { return "No change from \(against)" }
        return "\(change > 0 ? "Up" : "Down") \(String(format: "%g", abs(change))) percent from \(against)"
    }

    var body: some View {
        Text(ReportChange.text(change))
            .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, compact ? 6 : 8).padding(.vertical, compact ? 2 : 3)
            .background(color.opacity(0.14), in: Capsule())
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel(spoken)
    }
}

private struct LegendDot: View {
    let color: Color
    let text: String
    var dashed = false
    var body: some View {
        HStack(spacing: 6) {
            if dashed {
                Capsule().stroke(color, style: StrokeStyle(lineWidth: 2, dash: [3, 2])).frame(width: 14, height: 4)
            } else {
                Circle().fill(color).frame(width: 9, height: 9)
            }
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        }
    }
}

/// A small card: a number, its change and a line of how it moved through the period.
private struct ReportStatTile: View {
    let title: String
    let value: String
    let change: Double?
    let note: String?
    let series: [Double]
    let color: Color
    var goodWhenUp = true
    var valueColor: Color = .primary

    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(value).font(.system(.title2, design: .rounded).weight(.bold)).foregroundStyle(valueColor)
                    .lineLimit(1).minimumScaleFactor(0.55)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                } else {
                    ChangeChip(change: change, goodWhenUp: goodWhenUp, compact: true)
                }
                Sparkline(values: series, color: color).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        if let note { return "\(value). \(note)" }
        guard let change else { return "\(value), new" }
        if change == 0 { return "\(value), no change" }
        return "\(value), \(change > 0 ? "up" : "down") \(String(format: "%g", abs(change))) percent"
    }
}

private struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        #if canImport(Charts)
        let flat = values.allSatisfy { $0 == 0 }
        Chart {
            ForEach(Array(values.enumerated()), id: \.offset) { item in
                LineMark(x: .value("Step", item.offset), y: .value("Value", item.element))
                    .foregroundStyle(flat ? Color.secondary.opacity(0.4) : color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    .interpolationMethod(.monotone)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .frame(height: 34)
        #else
        EmptyView()
        #endif
    }
}

private struct OpTile: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String
    let change: Double?
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            IconTile(icon: icon, tint: tint, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary).lineLimit(2)
                Text(value).font(.system(.title3, design: .rounded).weight(.bold))
                ChangeChip(change: change, compact: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ClientStatRow: View {
    let label: String
    let value: String
    let change: Double?
    let against: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.semibold)
            if !against.isEmpty { ChangeChip(change: change, against: against, compact: true) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct DonutSlice: Identifiable {
    let id: String
    let name: String
    let amount: Money
    let color: Color
}

private struct DonutChart: View {
    let slices: [DonutSlice]
    let centerTitle: String
    let centerValue: String
    let what: String

    private var total: Int { slices.reduce(0) { $0 + max($1.amount.cents, 0) } }

    var body: some View {
        ZStack {
            #if canImport(Charts)
            Chart(slices) { slice in
                SectorMark(angle: .value("Amount", Double(max(slice.amount.cents, 0))), innerRadius: .ratio(0.64), angularInset: 1.5)
                    .cornerRadius(4)
                    .foregroundStyle(slice.color)
            }
            .chartLegend(.hidden)
            #endif
            VStack(spacing: 2) {
                Text(centerTitle).font(.caption).foregroundStyle(.secondary)
                Text(centerValue).font(.headline.weight(.bold)).lineLimit(1).minimumScaleFactor(0.5)
            }
            .frame(maxWidth: 110)
        }
        .frame(height: 200)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(what)
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        let parts: [String] = slices.map { s in
            let pct = total > 0 ? Int((Double(max(s.amount.cents, 0)) / Double(total) * 100).rounded()) : 0
            return "\(s.name) \(s.amount.formatted), \(pct) percent"
        }
        return "\(centerTitle) \(centerValue). " + parts.joined(separator: ", ")
    }
}

private struct DonutLegend: View {
    let slices: [DonutSlice]
    private var total: Int { slices.reduce(0) { $0 + max($1.amount.cents, 0) } }
    var body: some View {
        VStack(spacing: 10) {
            ForEach(slices) { s in
                HStack(spacing: 10) {
                    Circle().fill(s.color).frame(width: 10, height: 10)
                    Text(s.name).lineLimit(1)
                    Spacer()
                    if total > 0 {
                        Text("\(Int((Double(max(s.amount.cents, 0)) / Double(total) * 100).rounded()))%").foregroundStyle(.secondary)
                    }
                    Text(s.amount.formatted).fontWeight(.semibold)
                }
                .font(.subheadline)
            }
        }
        .accessibilityHidden(true)            // the chart above reads the same numbers out
    }
}

/// A faded made-up chart with a message on top, so an empty period still shows what will be there.
private struct PlaceholderChart: View {
    enum Style { case line, bars, donut }
    let style: Style
    let message: String

    private static let shape: [Double] = [2, 3, 3, 5, 6, 6, 8, 9, 9, 11, 12, 14]

    var body: some View {
        ZStack {
            #if canImport(Charts)
            Group {
                switch style {
                case .line:
                    Chart {
                        ForEach(Array(Self.shape.enumerated()), id: \.offset) { item in
                            LineMark(x: .value("Step", item.offset), y: .value("Value", item.element))
                                .interpolationMethod(.monotone).lineStyle(StrokeStyle(lineWidth: 3))
                        }
                    }
                case .bars:
                    Chart {
                        ForEach(Array(Self.shape.enumerated()), id: \.offset) { item in
                            BarMark(x: .value("Step", "\(item.offset)"), y: .value("Value", Double((item.offset * 5) % 7 + 2)))
                        }
                    }
                case .donut:
                    Chart {
                        ForEach([5.0, 3, 2, 1], id: \.self) { v in
                            SectorMark(angle: .value("Value", v), innerRadius: .ratio(0.64), angularInset: 1.5)
                                .foregroundStyle(by: .value("Slice", "\(v)"))
                        }
                    }
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .opacity(0.14)
            .allowsHitTesting(false)
            #endif
            Text(message).font(.callout.weight(.semibold)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(height: style == .donut ? 190 : 150)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message)
    }
}

// MARK: - PDF

/// The report as a one-page PDF for the share sheet, drawn by the system from a plain printable view.
struct ReportPDFFile: Transferable {
    struct Row: Hashable, Sendable {
        let label: String
        let value: String
    }

    let name: String
    let heading: String
    let rows: [Row]

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { file in await file.render() }
            .suggestedFileName { $0.name }
    }

    @MainActor func render() -> Data {
        let renderer = ImageRenderer(content: ReportPrintView(heading: heading, rows: rows))
        renderer.proposedSize = ProposedViewSize(width: 612, height: nil)
        let out = NSMutableData()
        renderer.render { size, draw in
            var box = CGRect(x: 0, y: 0, width: 612, height: max(size.height, 792))
            guard let consumer = CGDataConsumer(data: out as CFMutableData),
                  let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            pdf.translateBy(x: 0, y: box.height - size.height)       // start at the top of the page
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        return out as Data
    }
}

private struct ReportPrintView: View {
    let heading: String
    let rows: [ReportPDFFile.Row]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.system(size: 22, weight: .bold))
            Text("Made with Ridgeline Ops").font(.system(size: 11)).foregroundStyle(Color.gray)
                .padding(.bottom, 8)
            ForEach(rows, id: \.self) { row in
                HStack {
                    Text(row.label)
                    Spacer()
                    Text(row.value).fontWeight(.semibold)
                }
                .font(.system(size: 12))
                Divider()
            }
        }
        .padding(48)
        .frame(width: 612, alignment: .topLeading)
        .foregroundStyle(Color.black)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }
}
#endif
