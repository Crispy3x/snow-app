#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Per-storm and per-property reports (RidgelineCore/OpsReports.swift), with CSV and PDF to share.

private func lb(_ p: Double) -> String { p == 0 ? "0 lb" : (p == p.rounded() ? "\(Int(p)) lb" : String(format: "%.1f lb", p)) }
private func hrs(_ h: Double) -> String { String(format: h < 10 ? "%.1f h" : "%.0f h", h) }

/// Every storm of a season: visits, hours, salt, revenue, subcontractor and crew cost, margin.
struct OpsStormReportsView: View {
    @Environment(AppModel.self) private var model
    @State private var season = ""
    @State private var files: (csv: URL?, pdf: URL?) = (nil, nil)

    var body: some View {
        let now = Date()
        let seasons = OpsReports.stormSeasons(model.data, now: now)
        let chosen = season.isEmpty ? (seasons.first ?? SeasonWelcome.season(for: now)) : season
        let reports = OpsReports.storms(model.data, season: chosen, now: now)
        AppPage(title: "Storm reports", icon: "cloud.snow.fill") {
            if seasons.count > 1 {
                PillMenu(label: "Season", options: seasons.map { ($0, "Winter \($0)") }, selection: Binding(get: { chosen }, set: { season = $0; files = (nil, nil) }))
            }
            if reports.isEmpty {
                EmptyCard(icon: "cloud.snow", title: "No storms yet this season", message: "Each storm shows up here once visits are logged for it or a storm is started.")
            } else {
                totalsCard(reports, season: chosen)
                ForEach(reports) { r in OpsStormCard(report: r) }
                exportCard(reports, season: chosen)
            }
        }
        .onChange(of: model.data) { files = (nil, nil) }
    }

    private func totalsCard(_ reports: [OpsStormReport], season: String) -> some View {
        let revenue = reports.reduce(Money.zero) { $0 + $1.revenue }
        let costs = reports.reduce(Money.zero) { $0 + $1.costs }
        let margin = revenue - costs
        return CardGroup(title: "Season totals") {
            HStack(alignment: .top) {
                OpsBigNumber(label: "Revenue", value: revenue.formatted)
                Spacer()
                OpsBigNumber(label: "Margin", value: margin.formatted, color: margin.cents < 0 ? .red : .green, trailing: true)
            }
            RowDivider()
            FactRow(label: "Storms", value: "\(reports.count)")
            FactRow(label: "Visits", value: "\(reports.reduce(0) { $0 + $1.visits })")
            FactRow(label: "Salt", value: lb(reports.reduce(0) { $0 + $1.saltPounds }))
            FactRow(label: "Costs (crew, materials, subs)", value: costs.formatted)
        }
    }

    private func exportCard(_ reports: [OpsStormReport], season: String) -> some View {
        CardGroup(title: "Share", footer: "One row per storm, for your accountant or a spreadsheet.") {
            if files.csv == nil && files.pdf == nil {
                SecondaryActionButton(title: "Export CSV and PDF", icon: "square.and.arrow.up") {
                    files = model.stormReportFiles(reports, title: "Storm report \(season)")
                }
            }
            if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
            if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
        }
    }
}

/// A large number with a small label above it.
struct OpsBigNumber: View {
    let label: String
    let value: String
    var color: Color = .primary
    var trailing = false
    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title.bold()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

/// One storm's numbers.
struct OpsStormCard: View {
    let report: OpsStormReport

    var body: some View {
        let r = report
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(r.stormName).font(.title3.weight(.bold)).lineLimit(2)
                    Spacer()
                    if r.isActive { StatusPill(text: "Running", color: .blue) }
                }
                Text(dateLine(r)).font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    OpsStat(label: "Visits", value: "\(r.visits)")
                    OpsStat(label: "On site", value: hrs(r.hoursOnSite))
                    OpsStat(label: "Salt", value: lb(r.saltPounds))
                }
                RowDivider()
                FactRow(label: "Revenue", value: r.revenue.formatted)
                if r.collected.cents > 0 || r.revenue.cents > 0 { FactRow(label: "Collected", value: r.collected.formatted) }
                if r.crewHours > 0 || r.crewCost.cents > 0 { FactRow(label: "Crew (\(hrs(r.crewHours)))", value: r.crewCost.formatted) }
                if r.materialCost.cents > 0 { FactRow(label: "Materials", value: r.materialCost.formatted) }
                if r.subCost.cents > 0 { FactRow(label: "Subcontractors", value: r.subCost.formatted) }
                RowDivider()
                FactRow(label: "Margin" + (r.marginPercent.map { String(format: " (%.1f%%)", $0) } ?? ""), value: r.margin.formatted,
                        valueColor: r.margin.cents < 0 ? .red : .green)
                if r.propertiesPlanned > 0 || r.skipped > 0 {
                    Text(propertyLine(r)).font(.footnote).foregroundStyle(.secondary)
                }
                if !r.missingRates.isEmpty {
                    Label("No pay rate for \(r.missingRates.joined(separator: ", ")): their hours count as $0. Set a rate on Team or a labor cost in Settings.",
                          systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
            }
        }
    }

    private func dateLine(_ r: OpsStormReport) -> String {
        let start = r.start.formatted(date: .abbreviated, time: .shortened)
        if r.isActive { return "Started \(start)" }
        let sameDay = Calendar.current.isDate(r.start, inSameDayAs: r.end)
        return "\(start) to \(sameDay ? r.end.formatted(date: .omitted, time: .shortened) : r.end.formatted(date: .abbreviated, time: .shortened))"
    }

    private func propertyLine(_ r: OpsStormReport) -> String {
        var s = r.propertiesPlanned > 0 ? "\(r.propertiesServiced) of \(r.propertiesPlanned) properties serviced" : "\(r.propertiesServiced) properties serviced"
        if r.skipped > 0 { s += ", \(r.skipped) skipped" }
        if let d = r.deepestInches, d > 0 { s += String(format: ". Deepest %g in", d) }
        return s + "."
    }
}

/// A small boxed number inside a card.
struct OpsStat: View {
    let label: String
    let value: String
    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6).monospacedDigit()
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(Look.pill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Pick a property to see its report.
struct OpsPropertyReportsList: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let sites = model.data.sites.filter { s in
            q.isEmpty || s.address.lowercased().contains(q) || model.customerName(for: s).lowercased().contains(q)
        }.sorted { model.customerName(for: $0).localizedCaseInsensitiveCompare(model.customerName(for: $1)) == .orderedAscending }
        AppPage(title: "Property reports", icon: "house.fill") {
            PillField(label: "Find a property", placeholder: "Name or address", text: $search)
            if model.data.sites.isEmpty {
                EmptyCard(icon: "house", title: "No properties yet", message: "Add clients with an address first.")
            }
            ForEach(sites.prefix(200)) { site in
                NavigationLink { OpsPropertyReportView(siteID: site.id).circleBack().pageBackground() } label: {
                    Card(padding: 12) { CardLinkRow(icon: "house.fill", tint: .blue, title: model.customerName(for: site), detail: site.address) }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One property's seasons: visits, salt, billed and collected, and every visit.
struct OpsPropertyReportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let siteID: UUID
    var showsClose = false
    @State private var files: (csv: URL?, pdf: URL?) = (nil, nil)
    @State private var allVisits = false

    var body: some View {
        VStack(spacing: 0) {
            if showsClose {
                HStack {
                    Text("Property report").font(.title3.weight(.medium))
                    Spacer()
                    CircleButton(icon: "xmark", label: "Close") { dismiss() }
                }
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            }
            AppPage(clearTabBar: !showsClose) {
                if let r = OpsReports.property(model.data, siteID: siteID) { content(r) } else {
                    EmptyCard(icon: "house", title: "Property not found", message: "It may have been deleted.")
                }
            }
        }
        .background((showsClose ? Look.sheet : Color.clear).ignoresSafeArea())
        .onChange(of: model.data) { files = (nil, nil) }
    }

    @ViewBuilder private func content(_ r: OpsPropertyReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(r.address).font(.title2.bold())
            if !r.clientName.isEmpty { Text(r.clientName).font(.title3).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        CardGroup(title: "All seasons") {
            HStack(alignment: .top) {
                OpsBigNumber(label: "Billed", value: r.totalBilled.formatted)
                Spacer()
                OpsBigNumber(label: "Collected", value: r.totalCollected.formatted, color: .green, trailing: true)
            }
            RowDivider()
            HStack(spacing: 10) {
                OpsStat(label: "Visits", value: "\(r.totalVisits)")
                OpsStat(label: "Salt", value: lb(r.totalSalt))
                OpsStat(label: "Unpaid", value: (r.totalBilled - r.totalCollected).formatted)
            }
        }
        if r.seasons.isEmpty {
            EmptyCard(icon: "clock", title: "No history yet", message: "Visits and invoices for this property show up here.")
        }
        ForEach(r.seasons) { s in
            CardGroup(title: "Winter \(s.season)") {
                FactRow(label: "Visits", value: "\(s.visits)" + (s.skipped > 0 ? " (\(s.skipped) skipped)" : ""))
                FactRow(label: "Storms", value: "\(s.storms)")
                FactRow(label: "Salt", value: lb(s.saltPounds))
                ForEach(s.materials.filter { !$0.type.isSalt }, id: \.type) { m in FactRow(label: m.type.title, value: MaterialFormat.amount(m.amount, unit: m.type.unit)) }
                RowDivider()
                FactRow(label: "Billed (\(s.invoiceCount) invoice\(s.invoiceCount == 1 ? "" : "s"))", value: s.billed.formatted)
                FactRow(label: "Collected", value: s.collected.formatted, valueColor: .green)
                if s.outstanding.cents > 0 { FactRow(label: "Unpaid", value: s.outstanding.formatted, valueColor: .orange) }
            }
        }
        if !r.visits.isEmpty {
            let shown = allVisits ? r.visits : Array(r.visits.prefix(10))
            CardGroup(title: "Visits") {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, v in
                    if index > 0 { RowDivider() }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(v.date.formatted(date: .abbreviated, time: .shortened)).font(.title3.weight(.semibold))
                            Spacer()
                            StatusPill(text: v.completed ? "Done" : "Skipped", color: v.completed ? .green : .orange)
                        }
                        Text(visitLine(v)).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if r.visits.count > shown.count {
                    SecondaryActionButton(title: "Show all \(r.visits.count) visits") { allVisits = true }
                }
            }
        }
        CardGroup(title: "Share", footer: "Proof-of-service records are kept for \(LegalText.retentionYears) years.") {
            if files.csv == nil && files.pdf == nil {
                SecondaryActionButton(title: "Export CSV and PDF", icon: "square.and.arrow.up") { files = model.propertyReportFiles(r) }
            }
            if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
            if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
        }
    }

    private func visitLine(_ v: OpsPropertyVisitRow) -> String {
        var parts: [String] = []
        if !v.stormName.isEmpty { parts.append(v.stormName) }
        if !v.completed { parts.append(v.outcome) }
        if v.depthInches > 0 { parts.append(String(format: "%g in", v.depthInches)) }
        if let m = v.minutesOnSite { parts.append("\(m) min") }
        if !v.services.isEmpty { parts.append(v.services.joined(separator: ", ")) }
        if !v.materials.isEmpty { parts.append(v.materials) }
        if !v.crew.isEmpty { parts.append(v.crew.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}
#endif
