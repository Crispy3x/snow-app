import XCTest
@testable import RidgelineCore

final class OpsReportsTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // Jan 15 2027

    /// Two properties, a storm run "Jan 15" with three visits (one skipped), salt, two invoices (one paid in part, one with a
    /// non-storm line), a crew shift during the storm and one outside it, a subcontractor paid per visit.
    private func sample() -> (AppData, Site, Site) {
        var d = AppData()
        d.saltCostPerPound = Money(cents: 10)
        d.laborCostPerHour = Money(dollars: 20)
        let a = Customer(name: "Oak Ridge HOA"), b = Customer(name: "Pat Miller")
        let s1 = Site(customerID: a.id, address: "22 Oak Ridge Rd"), s2 = Site(customerID: b.id, address: "14 Elm Ave")
        d.customers = [a, b]
        d.sites = [s1, s2]
        d.stormRuns = [StormRun(stormID: UUID(), stormName: "Jan 15", startedAt: t0, expectedInches: 6, siteIDs: [s1.id, s2.id], jobIDs: [],
                                finishedAt: t0.addingTimeInterval(8 * 3600))]
        d.visitLog.append(VisitRecord(siteID: s1.id, crewMemberName: "Dana", stormID: "Jan 15", arrival: t0.addingTimeInterval(3600),
                                      departure: t0.addingTimeInterval(3600 + 30 * 60), snowDepthInches: 5,
                                      materials: [VisitMaterialEntry(type: .rockSalt, quantity: 200, unit: .pounds)]))
        d.visitLog.append(VisitRecord(siteID: s1.id, crewMemberName: "Dana", stormID: "Jan 15", arrival: t0.addingTimeInterval(5 * 3600),
                                      departure: t0.addingTimeInterval(5 * 3600 + 15 * 60), snowDepthInches: 7))
        d.visitLog.append(VisitRecord(siteID: s2.id, crewMemberName: "Mike", stormID: "Jan 15", arrival: t0.addingTimeInterval(2 * 3600),
                                      status: .skipped(reason: "Car in the drive")))
        let mike = TeamMember(name: "Mike", role: .subcontractor, status: .active, createdAt: t0, joinedAt: t0)
        var sub = mike
        sub.subPayTerms = SubPayTerms(rules: [.perVisit(Money(dollars: 40))])
        d.team = [sub, TeamMember(name: "Dana", role: .crewMember, status: .active, createdAt: t0, hourlyRate: Money(dollars: 25))]
        d.visitLog.append(VisitRecord(siteID: s2.id, crewMemberName: "Mike", stormID: "Jan 15", arrival: t0.addingTimeInterval(6 * 3600),
                                      departure: t0.addingTimeInterval(6 * 3600 + 20 * 60), snowDepthInches: 6, byMemberID: mike.id))
        d.timeEntries = [TimeEntry(memberName: "Dana", start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(1800 + 6 * 3600)),
                         TimeEntry(memberName: "Lee", start: t0.addingTimeInterval(1800), end: t0.addingTimeInterval(1800 + 2 * 3600)),
                         TimeEntry(memberName: "Dana", start: t0.addingTimeInterval(-3 * 86_400), end: t0.addingTimeInterval(-3 * 86_400 + 3600))]
        var inv1 = Invoice(number: "1001", customerID: a.id, siteID: s1.id, issueDate: t0.addingTimeInterval(86_400), dueDate: t0.addingTimeInterval(15 * 86_400),
                           lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 300), stormID: "Jan 15"),
                                   InvoiceLineItem(description: "Second pass", amount: Money(dollars: 100), stormID: "Jan 15")])
        try? inv1.record(ManualPayment(amount: Money(dollars: 200), date: t0.addingTimeInterval(2 * 86_400), method: .check))
        var inv2 = Invoice(number: "1002", customerID: b.id, siteID: s2.id, issueDate: t0.addingTimeInterval(86_400), dueDate: t0.addingTimeInterval(15 * 86_400),
                           lines: [InvoiceLineItem(description: "Push", amount: Money(dollars: 60), stormID: "Jan 15"),
                                   InvoiceLineItem(description: "Roof rake", amount: Money(dollars: 40))])
        try? inv2.record(ManualPayment(amount: Money(dollars: 100), date: t0.addingTimeInterval(2 * 86_400), method: .card))
        var void = Invoice(number: "1003", customerID: b.id, siteID: s2.id, issueDate: t0, dueDate: t0,
                           lines: [InvoiceLineItem(description: "Wrong", amount: Money(dollars: 999), stormID: "Jan 15")])
        void.void()
        d.invoices = [inv1, inv2, void]
        return (d, s1, s2)
    }

    func testStormReportMath() throws {
        let (d, _, _) = sample()
        let r = try XCTUnwrap(OpsReports.storm(d, name: "Jan 15", now: t0.addingTimeInterval(30 * 86_400)))
        XCTAssertEqual(r.visits, 3)
        XCTAssertEqual(r.skipped, 1)
        XCTAssertEqual(r.propertiesPlanned, 2)
        XCTAssertEqual(r.propertiesServiced, 2)
        XCTAssertEqual(r.hoursOnSite, (30.0 + 15 + 20) / 60, accuracy: 0.0001)
        XCTAssertEqual(r.crewHours, 8, accuracy: 0.0001, "Dana 6 h + Lee 2 h; Dana's earlier shift is outside the storm")
        XCTAssertEqual(r.crewCost, Money(dollars: 6 * 25 + 2 * 20), "Lee has no rate: the business's labor cost per hour")
        XCTAssertTrue(r.missingRates.isEmpty)
        XCTAssertEqual(r.saltPounds, 200)
        XCTAssertEqual(r.materialCost, Money(dollars: 20))
        XCTAssertEqual(r.revenue, Money(dollars: 460), "storm lines only, void invoice left out")
        // 1001: all storm lines, $200 paid. 1002: $60 of $100 is the storm, $100 paid -> $60.
        XCTAssertEqual(r.collected, Money(dollars: 260))
        XCTAssertEqual(r.outstanding, Money(dollars: 200))
        XCTAssertEqual(r.subCost, Money(dollars: 40))
        XCTAssertEqual(r.costs, Money(dollars: 190 + 20 + 40))
        XCTAssertEqual(r.margin, Money(dollars: 460 - 250))
        XCTAssertEqual(r.marginPercent, 45.7)
        XCTAssertEqual(r.invoiceNumbers, ["1001", "1002"])
        XCTAssertEqual(r.deepestInches, 7)
        XCTAssertFalse(r.isActive)
    }

    func testStormsWithoutARunAndMissingRates() throws {
        var (d, s1, _) = sample()
        d.laborCostPerHour = .zero
        d.visitLog.append(VisitRecord(siteID: s1.id, crewMemberName: "Dana", stormID: "Feb 2", arrival: t0.addingTimeInterval(18 * 86_400),
                                      departure: t0.addingTimeInterval(18 * 86_400 + 600)))
        d.timeEntries.append(TimeEntry(memberName: "Sam", start: t0.addingTimeInterval(18 * 86_400 - 1800), end: t0.addingTimeInterval(18 * 86_400 + 3600)))
        let all = OpsReports.storms(d, now: t0.addingTimeInterval(30 * 86_400))
        XCTAssertEqual(all.map(\.stormName), ["Feb 2", "Jan 15"], "newest first")
        let feb = all[0]
        XCTAssertEqual(feb.start, t0.addingTimeInterval(18 * 86_400 - 3600), "an hour before the first visit")
        XCTAssertEqual(feb.missingRates, ["Sam"])
        XCTAssertEqual(feb.crewCost, .zero)
        XCTAssertNil(feb.marginPercent, "no revenue, no margin percent")
        XCTAssertEqual(OpsReports.storms(d, season: "2025-26", now: t0), [])
        XCTAssertEqual(OpsReports.stormSeasons(d, now: t0), ["2026-27"])
        let jan = all[1]
        XCTAssertEqual(jan.missingRates, ["Lee"])
    }

    func testPropertyReportBySeason() throws {
        var (d, s1, _) = sample()
        // Last season: one visit and a paid invoice.
        let lastYear = t0.addingTimeInterval(-365 * 86_400)
        d.visitLog.append(VisitRecord(siteID: s1.id, crewMemberName: "Dana", stormID: "Dec 20", arrival: lastYear, departure: lastYear.addingTimeInterval(900),
                                      snowDepthInches: 3, saltPounds: 50))
        var old = Invoice(number: "0901", customerID: d.customers[0].id, siteID: s1.id, issueDate: lastYear, dueDate: lastYear,
                          lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 150))])
        try old.record(ManualPayment(amount: Money(dollars: 150), date: lastYear, method: .cash))
        d.invoices.append(old)
        let r = try XCTUnwrap(OpsReports.property(d, siteID: s1.id))
        XCTAssertEqual(r.address, "22 Oak Ridge Rd")
        XCTAssertEqual(r.clientName, "Oak Ridge HOA")
        XCTAssertEqual(r.seasons.map(\.season), ["2026-27", "2025-26"])
        XCTAssertEqual(r.seasons[0].visits, 2)
        XCTAssertEqual(r.seasons[0].storms, 1)
        XCTAssertEqual(r.seasons[0].saltPounds, 200)
        XCTAssertEqual(r.seasons[0].billed, Money(dollars: 400))
        XCTAssertEqual(r.seasons[0].collected, Money(dollars: 200))
        XCTAssertEqual(r.seasons[0].outstanding, Money(dollars: 200))
        XCTAssertEqual(r.seasons[1].saltPounds, 50, "older visits count their salt pounds")
        XCTAssertEqual(r.seasons[1].collected, Money(dollars: 150))
        XCTAssertEqual(r.totalVisits, 3)
        XCTAssertEqual(r.totalBilled, Money(dollars: 550))
        XCTAssertEqual(r.visits.first?.depthInches, 7, "newest first")
        XCTAssertEqual(r.visits.first?.minutesOnSite, 15)
        XCTAssertEqual(r.visits.last?.materials, "Rock salt 50 lb")
        XCTAssertNil(OpsReports.property(d, siteID: UUID()))
    }

    func testExportsCSVAndPDF() throws {
        let (d, s1, _) = sample()
        let storms = OpsReports.storms(d, now: t0.addingTimeInterval(30 * 86_400))
        let utc = TimeZone(identifier: "UTC")!
        let csv = OpsReports.stormsCSV(storms, timeZone: utc)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], OpsReports.stormColumns.joined(separator: ","))
        XCTAssertTrue(lines[1].hasPrefix("Jan 15,2027-01-15 08:00,2027-01-15 16:00,2,2,3,1,1.08,8.00,200,"), lines[1])
        XCTAssertTrue(lines[1].hasSuffix(",460.00,260.00,190.00,20.00,40.00,210.00,45.7%"), lines[1])
        let pdf = OpsReports.stormsPDF(storms, title: "Storm report", company: "Demo Plowing", now: t0, timeZone: utc)
        XCTAssertTrue(String(decoding: pdf.prefix(8), as: UTF8.self).hasPrefix("%PDF-1.4"))
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("Storm Jan 15"))

        let p = try XCTUnwrap(OpsReports.property(d, siteID: s1.id))
        let pcsv = OpsReports.propertyCSV(p, timeZone: utc)
        XCTAssertTrue(pcsv.hasPrefix("Season,Visits,Skipped,Storms,Salt (lb),Invoices,Billed,Collected,Outstanding\r\n2026-27,2,0,1,200,1,400.00,200.00,200.00\r\n"), pcsv)
        XCTAssertTrue(pcsv.contains("Date,Storm,Outcome,Depth (in),Minutes on site,Services,Materials,Crew"))
        XCTAssertTrue(pcsv.contains("2027-01-15 09:00,Jan 15,Done,5,30,,Rock salt 200 lb,Dana"))
        let ppdf = String(decoding: OpsReports.propertyPDF(p, company: "Demo", now: t0, timeZone: utc), as: UTF8.self)
        XCTAssertTrue(ppdf.contains("Property report"))
        XCTAssertTrue(ppdf.contains("kept for 7 years"))
    }

    func testRecordRetentionIsStatedInTheApp() {
        XCTAssertEqual(LegalText.retentionYears, 7)
        XCTAssertTrue(LegalText.privacy.contains("kept for at least 7 years"))
        XCTAssertTrue(LegalText.retentionNote.contains("at least 7 years"))
        XCTAssertTrue(LegalText.privacy.contains("QuickBooks Online (only if you connect it in Settings)"))
    }
}
