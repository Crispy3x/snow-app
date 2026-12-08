import Foundation

// Storm and property reports (Ridgeline Ops Pro, phase 8).
//
// Per storm: the visits, time on site, crew hours, materials, what was billed and collected, what subcontractors are owed,
// and the margin. Per property: each season's visits, salt, billed and collected, and the visit history.
//
// How the numbers are worked out (also shown under the reports):
// - A storm's visits are the visits logged with its name. Revenue is the invoice lines tagged with the storm (void
//   invoices left out), before tax. Collected is each invoice's payments in proportion to its storm lines.
// - Crew hours are clocked shifts that started during the storm (from its start to its finish, or to the last visit),
//   costed at each person's hourly rate, or the business's labor cost per hour for people without one.
// - Material cost is salt pounds times the salt cost per pound in Settings (other materials have no cost set).
// - Sub cost is what each subcontractor's statement says they are owed for the storm.
// - Margin = revenue - crew cost - material cost - sub cost.

/// One material's total, in its own unit.
public struct OpsMaterialTotal: Equatable, Sendable {
    public var type: MaterialType
    public var amount: Double
    public var text: String { "\(type.title): \(MaterialFormat.amount(amount, unit: type.unit))" }
}

public struct OpsStormReport: Equatable, Sendable, Identifiable {
    public var id: String { stormName }
    public var stormName: String
    public var start: Date
    public var end: Date
    public var isActive: Bool
    public var propertiesPlanned: Int
    public var propertiesServiced: Int
    public var visits: Int
    public var skipped: Int
    public var hoursOnSite: Double
    public var crewHours: Double
    public var crewCost: Money
    /// People who clocked hours with no rate while the business has no labor cost set: their cost is missing.
    public var missingRates: [String]
    public var saltPounds: Double
    public var materials: [OpsMaterialTotal]
    public var materialCost: Money
    public var revenue: Money
    public var collected: Money
    public var subCost: Money
    public var invoiceNumbers: [String]
    public var deepestInches: Double?

    public var costs: Money { crewCost + materialCost + subCost }
    public var margin: Money { revenue - costs }
    /// Margin as a share of revenue, one decimal. Nil without revenue.
    public var marginPercent: Double? {
        revenue.cents > 0 ? (Double(margin.cents) / Double(revenue.cents) * 1000).rounded() / 10 : nil
    }
    public var outstanding: Money { revenue - collected }
}

public struct OpsPropertyVisitRow: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var stormName: String
    public var completed: Bool
    public var outcome: String
    public var depthInches: Double
    public var minutesOnSite: Int?
    public var services: [String]
    public var materials: String
    public var crew: [String]
}

public struct OpsPropertySeason: Equatable, Sendable, Identifiable {
    public var id: String { season }
    /// "2026-27".
    public var season: String
    public var visits: Int
    public var skipped: Int
    public var storms: Int
    public var saltPounds: Double
    public var materials: [OpsMaterialTotal]
    public var billed: Money
    public var collected: Money
    public var outstanding: Money { billed - collected }
    public var invoiceCount: Int
}

public struct OpsPropertyReport: Equatable, Sendable {
    public var siteID: UUID
    public var address: String
    public var clientName: String
    /// Newest season first.
    public var seasons: [OpsPropertySeason]
    /// Newest visit first.
    public var visits: [OpsPropertyVisitRow]

    public var totalVisits: Int { seasons.reduce(0) { $0 + $1.visits } }
    public var totalSalt: Double { seasons.reduce(0) { $0 + $1.saltPounds } }
    public var totalBilled: Money { seasons.reduce(.zero) { $0 + $1.billed } }
    public var totalCollected: Money { seasons.reduce(.zero) { $0 + $1.collected } }
}

public enum OpsReports {
    /// Materials and salt over visits: structured entries in their own unit, older visits by their one material or salt.
    static func materials(_ visits: [VisitRecord]) -> (salt: Double, totals: [OpsMaterialTotal]) {
        var totals: [MaterialType: Double] = [:]
        var salt = 0.0
        for v in visits where v.status == .completed {
            for e in v.billingMaterialEntries {
                guard let amount = e.baseAmount, amount > 0 else { continue }
                totals[e.type, default: 0] += amount
                if e.type.isSalt { salt += amount }
            }
        }
        return (salt, MaterialType.allCases.compactMap { t in totals[t].map { OpsMaterialTotal(type: t, amount: $0) } })
    }

    static func saltCost(_ pounds: Double, _ perPound: Money) -> Money {
        guard pounds > 0, perPound.cents > 0 else { return .zero }
        return Money(cents: Int((Double(perPound.cents) * pounds).rounded()))
    }

    /// The share of `paid` that belongs to `part` of an invoice worth `whole` (rounded to the cent).
    static func share(_ paid: Money, part: Money, whole: Money) -> Money {
        guard whole.cents > 0, part.cents > 0 else { return .zero }
        let p = min(max(paid.cents, 0), whole.cents)
        return Money(cents: Int((Double(p) * Double(min(part.cents, whole.cents)) / Double(whole.cents)).rounded()))
    }

    // MARK: storms

    /// Every storm with visits or a storm run, newest first. `season` ("2026-27") narrows it to one season.
    public static func storms(_ data: AppData, season: String? = nil, now: Date, calendar: Calendar = .current) -> [OpsStormReport] {
        var names: [String] = []
        for run in data.stormRuns where !names.contains(run.stormName) { names.append(run.stormName) }
        for e in data.visitLog.entries {
            let n = e.record.stormID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty && !names.contains(n) { names.append(n) }
        }
        return names.compactMap { storm(data, name: $0, now: now) }
            .filter { season == nil || SeasonWelcome.season(for: $0.start, calendar: calendar) == season }
            .sorted { $0.start > $1.start }
    }

    /// The seasons that have storms, newest first.
    public static func stormSeasons(_ data: AppData, now: Date, calendar: Calendar = .current) -> [String] {
        Array(Set(storms(data, now: now, calendar: calendar).map { SeasonWelcome.season(for: $0.start, calendar: calendar) })).sorted(by: >)
    }

    public static func storm(_ data: AppData, name: String, now: Date) -> OpsStormReport? {
        let run = data.stormRuns.last { $0.stormName == name }
        let records = data.visitLog.entries.map(\.record).filter { $0.stormID.trimmingCharacters(in: .whitespacesAndNewlines) == name }
        guard run != nil || !records.isEmpty else { return nil }
        let completed = records.filter { $0.status == .completed }
        let firstVisit = records.map(\.arrival).min()
        let lastVisit = records.map { $0.departure ?? $0.arrival }.max()
        let start = run?.startedAt ?? firstVisit.map { $0.addingTimeInterval(-3600) } ?? now
        var end = run?.finishedAt ?? (run != nil ? now : lastVisit.map { $0.addingTimeInterval(3600) } ?? now)
        if let lastVisit, lastVisit > end { end = lastVisit }
        end = max(end, start.addingTimeInterval(60))

        // Crew hours: shifts that started during the storm.
        let window = DateInterval(start: start, end: end)
        let labor = TimesheetReport.compute(for: data, interval: window, now: now)
        var crewCost = Money.zero
        var missing: [String] = []
        for row in labor.rows {
            if row.rate != nil { crewCost = crewCost + row.pay }
            else if data.laborCostPerHour.cents > 0 { crewCost = crewCost + Money(cents: Int((Double(data.laborCostPerHour.cents) * row.hours).rounded())) }
            else if row.hours > 0 { missing.append(row.name) }
        }

        let mats = materials(records)
        // Revenue: invoice lines tagged with this storm.
        var revenue = Money.zero, collected = Money.zero
        var numbers: [String] = []
        for inv in data.invoices where !inv.isVoid {
            let part = inv.lines.filter { $0.stormID == name }.reduce(Money.zero) { $0 + $1.amount }
            guard part.cents != 0 else { continue }
            revenue = revenue + part
            let whole = inv.lines.reduce(Money.zero) { $0 + $1.amount }
            collected = collected + share(inv.paid, part: part, whole: max(whole, inv.total))
            numbers.append(inv.number)
        }
        // Subcontractors: what their statements say they are owed for this storm.
        var subCost = Money.zero
        for sub in data.team where sub.role == .subcontractor {
            if let pay = data.subStormPays(memberID: sub.id).storms.first(where: { $0.key == name }) { subCost = subCost + pay.owed }
        }
        let depths = completed.map(\.snowDepthInches).filter { $0 > 0 }
        let planned = Set(run?.siteIDs ?? []).union(records.map(\.siteID))
        return OpsStormReport(stormName: name, start: start, end: end, isActive: run?.isActive ?? false,
                              propertiesPlanned: planned.count, propertiesServiced: Set(completed.map(\.siteID)).count,
                              visits: completed.count, skipped: records.count - completed.count,
                              hoursOnSite: completed.compactMap(\.secondsOnSite).reduce(0, +) / 3600,
                              crewHours: labor.totalHours, crewCost: crewCost, missingRates: missing,
                              saltPounds: mats.salt, materials: mats.totals, materialCost: saltCost(mats.salt, data.saltCostPerPound),
                              revenue: revenue, collected: collected, subCost: subCost, invoiceNumbers: numbers.sorted(), deepestInches: depths.max())
    }

    // MARK: properties

    public static func property(_ data: AppData, siteID: UUID, calendar: Calendar = .current) -> OpsPropertyReport? {
        guard let site = data.sites.first(where: { $0.id == siteID }) else { return nil }
        let client = data.customers.first { $0.id == site.customerID }?.name ?? ""
        let records = data.visitLog.entries.map(\.record).filter { $0.siteID == siteID }
        let invoices = data.invoices.filter { $0.siteID == siteID && !$0.isVoid }
        var seasons = Set(records.map { SeasonWelcome.season(for: $0.arrival, calendar: calendar) })
        seasons.formUnion(invoices.map { SeasonWelcome.season(for: $0.issueDate, calendar: calendar) })
        let rows = seasons.sorted(by: >).map { season -> OpsPropertySeason in
            let mine = records.filter { SeasonWelcome.season(for: $0.arrival, calendar: calendar) == season }
            let done = mine.filter { $0.status == .completed }
            let bills = invoices.filter { SeasonWelcome.season(for: $0.issueDate, calendar: calendar) == season }
            let mats = materials(mine)
            let storms = Set(done.map { $0.stormID.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            return OpsPropertySeason(season: season, visits: done.count, skipped: mine.count - done.count, storms: storms.count,
                                     saltPounds: mats.salt, materials: mats.totals,
                                     billed: bills.reduce(.zero) { $0 + $1.total },
                                     collected: bills.reduce(.zero) { $0 + Money(cents: min($1.paid.cents, max($1.total.cents, 0))) },
                                     invoiceCount: bills.count)
        }
        let visits = records.sorted { $0.arrival > $1.arrival }.map { v -> OpsPropertyVisitRow in
            let outcome: String
            switch v.status {
            case .completed: outcome = "Done"
            case .skipped(let reason): outcome = v.outcome == .customerDeclined ? "Declined: \(reason)" : "Skipped: \(reason)"
            }
            let mats = v.billingMaterialEntries.map { "\($0.type.title) \(MaterialFormat.amount($0.quantity, unit: $0.unit))" }.joined(separator: ", ")
            return OpsPropertyVisitRow(id: v.id, date: v.arrival, stormName: v.stormID, completed: v.status == .completed, outcome: outcome,
                                       depthInches: v.snowDepthInches, minutesOnSite: v.secondsOnSite.map { Int(($0 / 60).rounded()) },
                                       services: v.servicesDone ?? [], materials: mats, crew: v.allCrewNames)
        }
        return OpsPropertyReport(siteID: siteID, address: site.address, clientName: client, seasons: rows, visits: visits)
    }

    // MARK: export

    private static func hours(_ h: Double) -> String { String(format: "%.2f", h) }
    private static func pounds(_ p: Double) -> String { p == p.rounded() ? String(Int(p)) : String(format: "%.1f", p) }
    private static func percent(_ p: Double?) -> String { p.map { String(format: "%.1f%%", $0) } ?? "" }

    public static let stormColumns = ["Storm", "Start", "End", "Properties planned", "Properties serviced", "Visits", "Skipped",
                                      "Hours on site", "Crew hours", "Salt (lb)", "Materials", "Revenue", "Collected", "Crew cost",
                                      "Material cost", "Sub cost", "Margin", "Margin %"]

    public static func stormsCSV(_ reports: [OpsStormReport], timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        let rows = reports.map { r -> [String] in
            [AccountingCSV.text(r.stormName), AccountingCSV.plain(f.string(from: r.start)), AccountingCSV.plain(f.string(from: r.end)),
             "\(r.propertiesPlanned)", "\(r.propertiesServiced)", "\(r.visits)", "\(r.skipped)", hours(r.hoursOnSite), hours(r.crewHours),
             pounds(r.saltPounds), AccountingCSV.text(r.materials.map(\.text).joined(separator: "; ")),
             AccountingCSV.amount(r.revenue), AccountingCSV.amount(r.collected), AccountingCSV.amount(r.crewCost),
             AccountingCSV.amount(r.materialCost), AccountingCSV.amount(r.subCost), AccountingCSV.amount(r.margin), percent(r.marginPercent)]
        }
        return AccountingCSV.file(header: stormColumns, rows: rows)
    }

    public static func stormsPDF(_ reports: [OpsStormReport], title: String, company: String, now: Date, timeZone: TimeZone = .current) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "MMM d, yyyy"
        var doc = TablePDF.Document(title: title, subtitle: [company, "Made \(f.string(from: now))"].filter { !$0.isEmpty }.joined(separator: " - "))
        let revenue = reports.reduce(Money.zero) { $0 + $1.revenue }, margin = reports.reduce(Money.zero) { $0 + $1.margin }
        doc.paragraphs(["\(reports.count) storm\(reports.count == 1 ? "" : "s"). Revenue \(revenue.formatted), margin \(margin.formatted)."], size: 11)
        doc.table(columns: [TablePDF.Column("Storm", 92), TablePDF.Column("Date", 70), TablePDF.Column("Visits", 42, right: true),
                            TablePDF.Column("Hours", 44, right: true), TablePDF.Column("Salt lb", 50, right: true),
                            TablePDF.Column("Revenue", 66, right: true), TablePDF.Column("Costs", 64, right: true),
                            TablePDF.Column("Margin", 76, right: true)],
                  rows: reports.map { r in
                      [r.stormName, f.string(from: r.start), "\(r.visits)", hours(r.crewHours), pounds(r.saltPounds), r.revenue.formatted,
                       r.costs.formatted, "\(r.margin.formatted) \(percent(r.marginPercent))".trimmingCharacters(in: .whitespaces)]
                  })
        for r in reports {
            doc.heading("Storm \(r.stormName)")
            var lines = ["\(f.string(from: r.start)) to \(f.string(from: r.end))\(r.isActive ? " (still going)" : ""). \(r.propertiesServiced) of \(r.propertiesPlanned) properties serviced, \(r.visits) visit\(r.visits == 1 ? "" : "s"), \(r.skipped) skipped\(r.deepestInches.map { ", deepest \(pounds($0)) in" } ?? "")."]
            lines.append("Time on site \(hours(r.hoursOnSite)) h. Crew clocked \(hours(r.crewHours)) h, cost \(r.crewCost.formatted).")
            if !r.missingRates.isEmpty { lines.append("No hourly rate for \(r.missingRates.joined(separator: ", ")): their pay is not in the crew cost.") }
            lines.append("Materials: \(r.materials.isEmpty ? "none recorded" : r.materials.map(\.text).joined(separator: ", ")). Salt cost \(r.materialCost.formatted).")
            lines.append("Billed \(r.revenue.formatted), collected \(r.collected.formatted)\(r.invoiceNumbers.isEmpty ? "" : " (invoices \(r.invoiceNumbers.prefix(12).joined(separator: ", "))\(r.invoiceNumbers.count > 12 ? ", ..." : ""))"). Subcontractors owed \(r.subCost.formatted).")
            lines.append("Margin \(r.margin.formatted)\(r.marginPercent.map { " (\(String(format: "%.1f", $0))%)" } ?? "").")
            doc.paragraphs(lines)
        }
        doc.paragraphs(["How it is worked out: revenue is invoice lines tagged with the storm, before tax. Crew hours are shifts that started during the storm. Material cost is salt at the cost per pound in Settings. Sub cost is what subcontractor statements say is owed. Margin is revenue minus those costs."], size: 8.5)
        return doc.render()
    }

    public static let propertyColumns = ["Date", "Storm", "Outcome", "Depth (in)", "Minutes on site", "Services", "Materials", "Crew"]

    /// Season totals first, then one row per visit.
    public static func propertyCSV(_ r: OpsPropertyReport, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        var out = AccountingCSV.file(header: ["Season", "Visits", "Skipped", "Storms", "Salt (lb)", "Invoices", "Billed", "Collected", "Outstanding"],
                                     rows: r.seasons.map { s in
                                         [AccountingCSV.plain(s.season), "\(s.visits)", "\(s.skipped)", "\(s.storms)", pounds(s.saltPounds), "\(s.invoiceCount)",
                                          AccountingCSV.amount(s.billed), AccountingCSV.amount(s.collected), AccountingCSV.amount(s.outstanding)]
                                     })
        out += "\r\n"
        out += AccountingCSV.file(header: propertyColumns, rows: r.visits.map { v in
            [AccountingCSV.plain(f.string(from: v.date)), AccountingCSV.text(v.stormName), AccountingCSV.text(v.outcome), String(format: "%g", v.depthInches),
             v.minutesOnSite.map(String.init) ?? "", AccountingCSV.text(v.services.joined(separator: "; ")), AccountingCSV.text(v.materials),
             AccountingCSV.text(v.crew.joined(separator: "; "))]
        })
        return out
    }

    public static func propertyPDF(_ r: OpsPropertyReport, company: String, now: Date, timeZone: TimeZone = .current) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "MMM d, yyyy h:mm a"
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = timeZone; d.dateFormat = "MMM d, yyyy"
        var doc = TablePDF.Document(title: "Property report", subtitle: [r.address, r.clientName, company].filter { !$0.isEmpty }.joined(separator: " - "))
        doc.paragraphs(["\(r.totalVisits) visit\(r.totalVisits == 1 ? "" : "s"), \(pounds(r.totalSalt)) lb salt, billed \(r.totalBilled.formatted), collected \(r.totalCollected.formatted). Made \(d.string(from: now))."], size: 11)
        doc.heading("Seasons")
        doc.table(columns: [TablePDF.Column("Season", 70), TablePDF.Column("Visits", 50, right: true), TablePDF.Column("Storms", 50, right: true),
                            TablePDF.Column("Salt lb", 60, right: true), TablePDF.Column("Billed", 90, right: true),
                            TablePDF.Column("Collected", 90, right: true), TablePDF.Column("Owed", 94, right: true)],
                  rows: r.seasons.map { s in [s.season, "\(s.visits)", "\(s.storms)", pounds(s.saltPounds), s.billed.formatted, s.collected.formatted, s.outstanding.formatted] })
        doc.heading("Visits")
        doc.table(columns: [TablePDF.Column("Date", 104), TablePDF.Column("Storm", 62), TablePDF.Column("Outcome", 72), TablePDF.Column("Depth", 40, right: true),
                            TablePDF.Column("Min", 34, right: true), TablePDF.Column("Services and materials", 192)],
                  rows: r.visits.map { v in
                      [f.string(from: v.date), v.stormName, v.outcome, v.depthInches > 0 ? String(format: "%g in", v.depthInches) : "",
                       v.minutesOnSite.map(String.init) ?? "", [v.services.joined(separator: ", "), v.materials].filter { !$0.isEmpty }.joined(separator: "; ")]
                  })
        doc.paragraphs(["Billed is the total of this property's invoices dated in the season (void invoices left out); collected is what was paid on them. Proof-of-service records are kept for 7 years."], size: 8.5)
        return doc.render()
    }
}
