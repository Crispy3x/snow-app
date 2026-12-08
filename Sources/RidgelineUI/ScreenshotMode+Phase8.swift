#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: the pictures of phase 8. `bulkImportMap` matches a spreadsheet's columns, `bulkImportCheck` is the
/// check step (a duplicate, a row without an address, a bad email), `stormReports` and `propertyReport` the reports,
/// `quickBooks` a connected QuickBooks company with a conflict and a refused record.
extension ScreenshotMode {
    static let phase8Shots: Set<String> = ["bulkImportMap", "bulkImportCheck", "stormReports", "propertyReport", "quickBooks"]

    @MainActor static func addPhase8Samples(_ model: AppModel) {
        guard let shot else { return }
        var d = model.data
        switch shot {
        case "stormReports", "propertyReport":
            addReportSamples(&d)
        case "quickBooks":
            addReportSamples(&d)
            addQuickBooksSample(&d)
        default:
            break
        }
        model.data = d
    }

    @MainActor @ViewBuilder static func phase8View(_ model: AppModel) -> some View {
        switch shot {
        case "bulkImportMap": BulkImportSheet(table: importSample(model.data), fileName: "customers-export.csv")
        case "bulkImportCheck": BulkImportSheet(table: importSample(model.data), fileName: "customers-export.csv", startStep: 2)
        case "stormReports": NavigationStack { OpsStormReportsView().pageBackground() }
        case "propertyReport":
            if let site = reportSite(model.data) { NavigationStack { OpsPropertyReportView(siteID: site).pageBackground() } }
        case "quickBooks": NavigationStack { QuickBooksView().pageBackground() }
        default: EmptyView()
        }
    }

    /// An export as another app writes it: service address columns, services with prices, one client on two rows,
    /// one property already in the app, one row without an address and one bad email.
    static func importSample(_ d: AppData) -> BulkImportTable {
        let existing = d.sites.first.map { s in (d.customers.first { $0.id == s.customerID }?.name ?? "Pat Miller", s.address) } ?? ("Pat Miller", "12 Elm St")
        return BulkImportTable(
            header: ["Customer Name", "Email", "Mobile Phone", "Service Street 1", "Service City", "Service State", "Service Zip",
                     "Services", "Price Per Visit", "Gate Code", "Tags"],
            rows: [
                ["Hillcrest Dental", "office@hillcrestdental.com", "612-555-0141", "410 Hillcrest Ave", "Minneapolis", "MN", "55410",
                 "Plow lot 85; Salt lot 40", "", "Back lot first", "commercial"],
                ["Hillcrest Dental", "office@hillcrestdental.com", "612-555-0141", "418 Hillcrest Ave", "Minneapolis", "MN", "55410",
                 "Plow lot 60", "", "", "commercial"],
                ["Maria Gonzalez", "maria.g@example.com", "612-555-0187", "77 Birch Ln", "Edina", "MN", "55424", "Driveway; Walks 15", "45", "", ""],
                ["Tom Becker", "tom.becker@example", "612-555-0102", "903 Oak St", "Richfield", "MN", "55423", "", "40", "4411", "residential"],
                [existing.0, "", "", existing.1, "", "", "", "", "50", "", ""],
                ["Grace Lutheran Church", "", "612-555-0166", "", "Minneapolis", "MN", "55409", "Plow lot", "120", "", ""],
                ["Lakeview Townhomes HOA", "board@lakeviewhoa.org", "612-555-0120", "2200 Lakeview Dr", "Bloomington", "MN", "55431",
                 "Plow; Salt; Shovel walks", "", "Call Jim before 6 AM", "HOA"],
            ])
    }

    /// The property the property report shows: the one with the most visits.
    static func reportSite(_ d: AppData) -> UUID? {
        let counts = Dictionary(grouping: d.visitLog.entries.map(\.record.siteID), by: { $0 }).mapValues(\.count)
        return counts.max { $0.value < $1.value }?.key ?? d.sites.first?.id
    }

    /// Two finished storms (crew hours with rates, salt, a subcontractor) billed and partly paid, one running, and last
    /// season's visits and invoice at the first property.
    static func addReportSamples(_ d: inout AppData) {
        _ = addSubSamples(&d)                            // ScreenshotMode+Phase7.swift: "Dec 28" done by a sub, "Jan 3" running
        let now = Date()
        d.saltCostPerPound = Money(cents: 9)
        let dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: now, joinedAt: now, hourlyRate: Money(dollars: 24))
        let sam = TeamMember(name: "Sam Ortiz", role: .crewMember, status: .active, createdAt: now, joinedAt: now, hourlyRate: Money(dollars: 22))
        d.team += [dana, sam]
        let sites = Array(d.sites.prefix(8))
        // "Dec 20": the crew, eight properties.
        let dec20 = now.addingTimeInterval(-14 * 86_400)
        for (i, s) in sites.enumerated() {
            let left = dec20.addingTimeInterval(Double(i + 1) * 20 * 60)
            d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: i % 2 == 0 ? "Dana Reyes" : "Sam Ortiz", stormID: "Dec 20",
                                          arrival: left.addingTimeInterval(-12 * 60), departure: left, snowDepthInches: 4,
                                          crewNames: [i % 2 == 0 ? "Dana Reyes" : "Sam Ortiz"],
                                          materials: [VisitMaterialEntry(type: .rockSalt, quantity: Double(100 + 25 * (i % 3)), unit: .pounds)]))
        }
        d.timeEntries += [TimeEntry(memberName: "Dana Reyes", start: dec20, end: dec20.addingTimeInterval(3.5 * 3600), memberID: dana.id),
                          TimeEntry(memberName: "Sam Ortiz", start: dec20, end: dec20.addingTimeInterval(3.25 * 3600), memberID: sam.id)]
        var number = 2101
        func bill(_ storm: String, _ siteIDs: [UUID], issued: Date, paidShare: Int) {
            for (i, id) in siteIDs.enumerated() {
                guard let s = d.sites.first(where: { $0.id == id }) else { continue }
                var inv = Invoice(number: "\(number)", customerID: s.customerID, siteID: id, issueDate: issued, dueDate: issued.addingTimeInterval(15 * 86_400),
                                  lines: [InvoiceLineItem(description: "Plowing, \(storm)", amount: Money(dollars: 55 + 10 * (i % 3)), stormID: storm),
                                          InvoiceLineItem(description: "Salt", amount: Money(dollars: 18), stormID: storm)])
                number += 1
                try? inv.markSent(at: issued)
                if i < paidShare { try? inv.record(ManualPayment(amount: inv.total, date: issued.addingTimeInterval(4 * 86_400), method: i % 2 == 0 ? .check : .card)) }
                d.invoices.append(inv)
            }
        }
        bill("Dec 20", sites.map(\.id), issued: dec20.addingTimeInterval(86_400), paidShare: 6)
        let dec28Sites = Array(Set(d.visitLog.entries.map(\.record).filter { $0.stormID == "Dec 28" }.map(\.siteID)))
        bill("Dec 28", dec28Sites, issued: now.addingTimeInterval(-5 * 86_400), paidShare: 2)
        // Last season at the first property.
        if let first = sites.first {
            let lastYear = now.addingTimeInterval(-340 * 86_400)
            for k in 0..<3 {
                let t = lastYear.addingTimeInterval(Double(k) * 9 * 86_400)
                d.visitLog.append(VisitRecord(siteID: first.id, crewMemberName: "Dana Reyes", stormID: "Storm \(k + 1)", arrival: t, departure: t.addingTimeInterval(15 * 60),
                                              snowDepthInches: 3 + Double(k), crewNames: ["Dana Reyes"],
                                              materials: [VisitMaterialEntry(type: .rockSalt, quantity: 150, unit: .pounds)]))
            }
            var old = Invoice(number: "1950", customerID: first.customerID, siteID: first.id, issueDate: lastYear.addingTimeInterval(30 * 86_400),
                              dueDate: lastYear.addingTimeInterval(45 * 86_400),
                              lines: [InvoiceLineItem(description: "Plowing, 3 storms", amount: Money(dollars: 195))])
            try? old.markSent(at: old.issueDate)
            try? old.record(ManualPayment(amount: old.total, date: old.issueDate.addingTimeInterval(10 * 86_400), method: .check))
            d.invoices.append(old)
        }
    }

    /// Connected to a sandbox company two hours ago: most records sent, one invoice changed in QuickBooks, one refused.
    static func addQuickBooksSample(_ d: inout AppData) {
        let now = Date()
        d.quickBooks.connected = true
        d.quickBooks.companyName = "Sandbox Company US 7f2a"
        d.quickBooks.realmId = "9341453050298"
        d.quickBooks.syncFrom = QBOSync.seasonStart(now)
        let body = QBOSync.nextBatch(d, limit: 1000)
        let results = body.fingerprints.keys.enumerated().map { i, k in QBOResultWire(key: k, status: "created", qboId: "\(100 + i)", message: nil) }
        d.applyQBOAnswer(QBOPushAnswer(results: results), for: body, now: now.addingTimeInterval(-2 * 3600))
        d.quickBooks.lastResult = "\(results.count) added."
        if let inv = d.invoices.first(where: { $0.paid.cents == 0 && $0.sentAt != nil }) {
            let key = QBOSync.key("invoice", inv.id)
            d.quickBooks.conflicts = [QBOConflict(key: key, label: QBOSync.label(key, data: d),
                                                  reason: "Changed in QuickBooks since the last sync: the amount or lines differ.",
                                                  fingerprint: d.quickBooks.sent[key] ?? "", at: now.addingTimeInterval(-2 * 3600))]
        }
        if let c = d.customers.last {
            d.quickBooks.errors = [QBOSync.key("customer", c.id): "QuickBooks refused the email address. Check it on the client."]
        }
    }
}
#endif
