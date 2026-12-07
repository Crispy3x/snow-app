import XCTest
@testable import RidgelineCore

final class ReportsSnapshotTests: XCTestCase {
    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 1
        c.locale = Locale(identifier: "en_US")
        return c
    }
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    lazy var now = day(2026, 12, 15, 10)

    // MARK: periods

    func testPeriodSpansAndTitles() {
        let month = ReportPeriod(kind: .month, anchor: now)
        XCTAssertEqual(month.interval(calendar: utc), DateInterval(start: day(2026, 12, 1, 0), end: day(2027, 1, 1, 0)))
        XCTAssertEqual(month.previousInterval(calendar: utc), DateInterval(start: day(2026, 11, 1, 0), end: day(2026, 12, 1, 0)))
        XCTAssertEqual(month.title(calendar: utc), "December 2026")

        let quarter = ReportPeriod(kind: .quarter, anchor: now)
        XCTAssertEqual(quarter.interval(calendar: utc), DateInterval(start: day(2026, 10, 1, 0), end: day(2027, 1, 1, 0)))
        XCTAssertEqual(quarter.previousInterval(calendar: utc).start, day(2026, 7, 1, 0))
        XCTAssertEqual(quarter.title(calendar: utc), "Q4 2026")

        let year = ReportPeriod(kind: .year, anchor: now)
        XCTAssertEqual(year.title(calendar: utc), "2026")
        XCTAssertEqual(year.previousInterval(calendar: utc).start, day(2025, 1, 1, 0))

        let week = ReportPeriod(kind: .week, anchor: now)                       // Tuesday Dec 15
        XCTAssertEqual(week.interval(calendar: utc).start, day(2026, 12, 13, 0))
        XCTAssertEqual(week.title(calendar: utc), "Dec 13 \u{2013} Dec 19, 2026")
    }

    func testSnowSeasonRunsOctoberToApril() {
        let winter = ReportPeriod(kind: .season, anchor: day(2027, 2, 3))
        XCTAssertEqual(winter.interval(calendar: utc), DateInterval(start: day(2026, 10, 1, 0), end: day(2027, 5, 1, 0)))
        XCTAssertEqual(winter.title(calendar: utc), "Winter 2026\u{2013}27")
        XCTAssertEqual(winter.previousInterval(calendar: utc), DateInterval(start: day(2025, 10, 1, 0), end: day(2026, 5, 1, 0)))
        // In summer the season shown is the winter that just ended.
        XCTAssertEqual(ReportPeriod(kind: .season, anchor: day(2026, 7, 4)).interval(calendar: utc).start, day(2025, 10, 1, 0))
        XCTAssertEqual(ReportPeriod(kind: .season, anchor: day(2026, 10, 1, 0)).interval(calendar: utc).start, day(2026, 10, 1, 0))
        XCTAssertEqual(winter.shifted(by: 1, calendar: utc).interval(calendar: utc).start, day(2027, 10, 1, 0))
        XCTAssertEqual(winter.bucketUnit(calendar: utc), .month)
    }

    func testCustomPeriodComparesWithTheSameNumberOfDaysBefore() {
        let custom = ReportPeriod(kind: .custom, anchor: now, customStart: day(2026, 12, 1), customEnd: day(2026, 12, 10))
        XCTAssertEqual(custom.interval(calendar: utc), DateInterval(start: day(2026, 12, 1, 0), end: day(2026, 12, 11, 0)))
        XCTAssertEqual(custom.previousInterval(calendar: utc), DateInterval(start: day(2026, 11, 21, 0), end: day(2026, 12, 1, 0)))
        XCTAssertEqual(custom.title(calendar: utc), "Dec 1 \u{2013} Dec 10, 2026")
        let backwards = ReportPeriod(kind: .custom, anchor: now, customStart: day(2026, 12, 10), customEnd: day(2026, 12, 1))
        XCTAssertEqual(backwards.interval(calendar: utc), custom.interval(calendar: utc))
    }

    func testMovingBetweenPeriods() {
        let jan31 = ReportPeriod(kind: .month, anchor: day(2027, 1, 31))
        XCTAssertEqual(jan31.shifted(by: 1, calendar: utc).title(calendar: utc), "February 2027")       // never skips a short month
        XCTAssertEqual(jan31.shifted(by: -2, calendar: utc).title(calendar: utc), "November 2026")
        XCTAssertTrue(ReportPeriod(kind: .month, anchor: now).isCurrentOrLater(now: now, calendar: utc))
        XCTAssertFalse(ReportPeriod(kind: .month, anchor: now).shifted(by: -1, calendar: utc).isCurrentOrLater(now: now, calendar: utc))
    }

    // MARK: change

    func testPercentChangeHandlesZeroBaselines() {
        XCTAssertEqual(ReportChange.percent(120, 100), 20)
        XCTAssertEqual(ReportChange.percent(50, 200), -75)
        XCTAssertEqual(ReportChange.percent(0, 0), 0)
        XCTAssertNil(ReportChange.percent(10, 0))                    // nothing before: "New", not an endless increase
        XCTAssertEqual(ReportChange.percent(0, 40), -100)
        XCTAssertEqual(ReportChange.percent(-50, -100), 50)          // a smaller loss is better
        XCTAssertEqual(ReportChange.percent(1, 3), -66.7)
        XCTAssertEqual(ReportChange.text(12), "\u{2191}12%")
        XCTAssertEqual(ReportChange.text(-3.5), "\u{2193}3.5%")
        XCTAssertEqual(ReportChange.text(0), "No change")
        XCTAssertEqual(ReportChange.text(nil), "New")
    }

    // MARK: snapshot

    private func business() -> (AppData, [Customer]) {
        var d = AppData()
        let a = Customer(name: "Ann"), b = Customer(name: "Bob"), c = Customer(name: "Cy"), lead = Customer(name: "Lee", isLead: true)
        d.customers = [a, b, c, lead]
        d.sites = [a, b, c].map { Site(customerID: $0.id, address: "\($0.name) St") }
        func invoice(_ who: Customer, _ dollars: Int, _ date: Date, paid: Int = 0, paidOn: Date? = nil, sent: Bool = true,
                     line: String = "Driveway push", storm: String? = nil) {
            var inv = Invoice(number: "INV-\(d.invoices.count + 1)", customerID: who.id, siteID: d.sites.first { $0.customerID == who.id }!.id,
                              issueDate: date, dueDate: date.addingTimeInterval(14 * 86_400),
                              lines: [InvoiceLineItem(description: line, amount: Money(dollars: dollars), stormID: storm)])
            if sent { try! inv.markSent(at: date) }
            if paid > 0 { try! inv.record(ManualPayment(amount: Money(dollars: paid), date: paidOn ?? date, method: .cash)) }
            d.invoices.append(inv)
        }
        invoice(a, 300, day(2026, 12, 2), paid: 300, paidOn: day(2026, 12, 3), storm: "Dec storm")
        invoice(b, 200, day(2026, 12, 5), paid: 50, paidOn: day(2026, 12, 6), line: "Salt walkways")
        invoice(a, 100, day(2026, 11, 20), line: "Mow and trim")            // November, unpaid and overdue now
        invoice(c, 999, day(2026, 12, 7), sent: false)                      // a draft is not invoiced
        invoice(c, 150, day(2026, 11, 10), paid: 150, paidOn: day(2026, 12, 1))  // paid in December, invoiced in November
        try! d.saveExpense(Expense(date: day(2026, 12, 4), category: .fuel, amount: Money(dollars: 80)))
        try! d.saveExpense(Expense(date: day(2026, 12, 9), category: .saltAndMaterials, amount: Money(dollars: 120)))
        try! d.saveExpense(Expense(date: day(2026, 11, 9), category: .fuel, amount: Money(dollars: 60)))
        d.timeEntries = [TimeEntry(memberName: "Sam", start: day(2026, 12, 2, 6), end: day(2026, 12, 2, 10))]
        d.visitLog.append(VisitRecord(siteID: d.sites[0].id, crewMemberName: "Sam", stormID: "Dec storm", arrival: day(2026, 12, 2, 7)))
        d.visitLog.append(VisitRecord(siteID: d.sites[1].id, crewMemberName: "Sam", stormID: "dec storm ", arrival: day(2026, 12, 2, 8)))
        d.visitLog.append(VisitRecord(siteID: d.sites[2].id, crewMemberName: "Sam", stormID: "Dec storm", arrival: day(2026, 12, 2, 9),
                                      status: .skipped(reason: "Car in drive")))
        d.stormRuns = [StormRun(stormID: UUID(), stormName: "Dec storm", startedAt: day(2026, 12, 2, 5), expectedInches: 4, siteIDs: [], jobIDs: []),
                       StormRun(stormID: UUID(), stormName: "Clipper", startedAt: day(2026, 12, 11, 5), expectedInches: 2, siteIDs: [], jobIDs: [])]
        var done = Job(title: "Plow", kind: .snowPlowing, start: day(2026, 12, 2), status: .done, createdAt: now)
        done.siteID = d.sites[0].id
        let open = Job(title: "Plow", start: day(2026, 12, 3), createdAt: now)
        let task = Job(title: "Buy salt", start: day(2026, 12, 3), status: .done, isTask: true, createdAt: now)
        var weekly = Job(title: "Mow", kind: .lawnCare, start: day(2026, 11, 1), createdAt: now)
        weekly.repeatRule = RepeatRule(frequency: .weekly)
        weekly.occurrenceStatuses = ["2026-11-29": .done, "2026-12-06": .done, "2026-12-13": .cancelled]
        d.jobs = [done, open, task, weekly]
        d.activity.feed = [ActivityItem(id: "client.1", kind: .tip, at: day(2026, 12, 8), title: "Ann", body: ""),
                           ActivityItem(id: "client.2", kind: .coffee, at: day(2026, 12, 9), title: "Bob", body: ""),
                           ActivityItem(id: "client.3", kind: .note, at: day(2026, 12, 9), title: "Bob", body: "")]
        return (d, [a, b, c])
    }

    func testMonthTotals() {
        let (d, customers) = business()
        let s = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        let f = s.current
        XCTAssertEqual(f.invoiced, Money(dollars: 500))
        XCTAssertEqual(f.invoiceCount, 2)
        XCTAssertEqual(f.paid, Money(dollars: 350))
        XCTAssertEqual(f.unpaid, Money(dollars: 150))
        XCTAssertEqual(f.overdue, .zero)                                    // Bob's is due Dec 19
        XCTAssertEqual(f.received, Money(dollars: 500))                     // 300 + 50 + 150 paid in December
        XCTAssertEqual(f.averageInvoice, Money(dollars: 250))
        XCTAssertEqual(f.expenses, Money(dollars: 200))
        XCTAssertEqual(f.netProfit, Money(dollars: 300))                    // Sam has no rate, so no crew pay
        XCTAssertEqual(s.missingRates, ["Sam"])
        XCTAssertEqual(f.crewHours, 4, accuracy: 0.001)
        XCTAssertEqual(f.jobsCompleted, 2)                                  // the one-off plow and Dec 6 mow; not the task
        XCTAssertEqual(f.visits, 2)                                         // the skipped visit is not counted
        XCTAssertEqual(f.stormsWorked, 2)                                   // "Dec storm" once, plus the Clipper
        XCTAssertEqual(f.tipTaps, 2)
        XCTAssertEqual(f.clientsInvoiced, 2)
        XCTAssertEqual(f.newClients, 1)                                     // Bob; Ann and Cy were first billed in November
        XCTAssertEqual(s.totalClients, 3)                                   // the lead is left out
        XCTAssertEqual(f.tax, .zero)
        XCTAssertEqual(f.discounts, .zero)

        // November, for the comparison.
        XCTAssertEqual(s.previous.invoiced, Money(dollars: 250))
        XCTAssertEqual(s.previous.overdue, Money(dollars: 100))
        XCTAssertEqual(s.previous.newClients, 2)
        XCTAssertEqual(s.change(\.invoiced), 100)
        XCTAssertEqual(s.change(\.expenses), ReportChange.percent(200, 60))

        // Breakdowns.
        XCTAssertEqual(s.revenueByClient.map(\.name), ["Ann", "Bob"])
        XCTAssertEqual(s.revenueByClient.first?.id, customers[0].id.uuidString)
        XCTAssertEqual(Set(s.revenueByService.map(\.name)), ["Snow plowing", "Salting"])
        XCTAssertEqual(s.expensesByCategory.map(\.category), [.saltAndMaterials, .fuel])
        XCTAssertFalse(s.isEmpty)
    }

    func testTaxAndDiscountsComeFromTheInvoiceTotals() throws {
        var d = AppData()
        let c = Customer(name: "Ann")
        d.customers = [c]
        d.sites = [Site(customerID: c.id, address: "1 St")]
        var inv = Invoice(number: "INV-1", customerID: c.id, siteID: d.sites[0].id, issueDate: day(2026, 12, 3), dueDate: day(2026, 12, 17),
                          lines: [InvoiceLineItem(description: "Driveway push", amount: Money(dollars: 200))])
        try inv.setTax(InvoiceTax(label: "Sales tax", rateMillipercent: 10_000))      // 10%
        try inv.setDiscount(.amount(Money(dollars: 20)))
        try inv.markSent(at: day(2026, 12, 3))
        d.invoices = [inv]
        let s = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        XCTAssertEqual(s.current.discounts, Money(dollars: 20))
        XCTAssertEqual(s.current.tax, Money(dollars: 18))                                // 10% of 180
        XCTAssertEqual(s.current.invoiced, Money(dollars: 198))
        XCTAssertEqual(s.buckets[2].tax, Money(dollars: 18))
        XCTAssertEqual(s.buckets[2].discounts, Money(dollars: 20))
        XCTAssertNil(s.change(\.tax))                                                   // nothing in November: "New"
    }

    func testDailySeriesAndRunningTotal() {
        let (d, _) = business()
        let s = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        XCTAssertEqual(s.unit, .day)
        XCTAssertEqual(s.buckets.count, 31)
        XCTAssertEqual(s.previousBuckets.count, 30)
        XCTAssertEqual(s.buckets[1].invoiced, Money(dollars: 300))          // Dec 2
        XCTAssertEqual(s.buckets[4].paid, Money(dollars: 50))
        XCTAssertEqual(s.buckets[4].unpaid, Money(dollars: 150))
        XCTAssertEqual(s.buckets[3].expenses, Money(dollars: 80))
        XCTAssertEqual(s.buckets[7].tipTaps, 1)
        XCTAssertEqual(s.cumulativeInvoiced.count, 15)                       // up to today, Dec 15
        XCTAssertEqual(s.cumulativeInvoiced.last, Money(dollars: 500))
        XCTAssertEqual(s.previousCumulativeInvoiced.count, 30)
        XCTAssertEqual(s.previousCumulativeInvoiced.last, Money(dollars: 250))
    }

    func testRevenueByClientGathersTheRestIntoOther() {
        var d = AppData()
        for i in 0..<7 {
            let c = Customer(name: "Client \(i)")
            d.customers.append(c)
            d.sites.append(Site(customerID: c.id, address: "\(i) St"))
            var inv = Invoice(number: "INV-\(i)", customerID: c.id, siteID: d.sites[i].id, issueDate: day(2026, 12, 2), dueDate: day(2026, 12, 20),
                              lines: [InvoiceLineItem(description: "Push", amount: Money(dollars: 100 * (i + 1)))])
            try! inv.markSent(at: day(2026, 12, 2))
            d.invoices.append(inv)
        }
        let s = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc, topClients: 3)
        XCTAssertEqual(s.revenueByClient.map(\.name), ["Client 6", "Client 5", "Client 4", "Other clients"])
        XCTAssertEqual(s.revenueByClient.last?.amount, Money(dollars: 1000))   // 100 + 200 + 300 + 400
        XCTAssertTrue(s.revenueByClient.last?.isOther ?? false)
    }

    func testQuarterUsesWeeksAndYearUsesMonths() {
        let (d, _) = business()
        let q = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .quarter, anchor: now), now: now, calendar: utc)
        XCTAssertEqual(q.unit, .week)
        XCTAssertEqual(q.buckets.count, 14)                                 // 92 days in 7-day steps
        XCTAssertEqual(q.current.invoiced, Money(dollars: 750))
        let y = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .year, anchor: now), now: now, calendar: utc)
        XCTAssertEqual(y.buckets.count, 12)
        XCTAssertEqual(y.buckets[11].invoiced, Money(dollars: 500))
        XCTAssertEqual(y.buckets[10].invoiced, Money(dollars: 250))
    }

    func testEmptyBusiness() {
        let s = ReportsSnapshot.compute(for: AppData(), period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(s.change(\.invoiced), 0)
        XCTAssertTrue(s.revenueByClient.isEmpty)
        XCTAssertEqual(s.current.averageInvoice, .zero)
    }

    func testServiceNames() {
        XCTAssertEqual(ReportsSnapshot.serviceName(for: InvoiceLineItem(description: "Late fee", amount: .zero, isLateFee: true), jobKind: nil), "Late fees")
        XCTAssertEqual(ReportsSnapshot.serviceName(for: InvoiceLineItem(description: "Anything", amount: .zero, stormID: "x"), jobKind: .lawnCare), "Snow plowing")
        XCTAssertEqual(ReportsSnapshot.serviceName(for: InvoiceLineItem(description: "Visit", amount: .zero), jobKind: .cleanup), "Cleanup")
        XCTAssertEqual(ReportsSnapshot.serviceName(for: InvoiceLineItem(description: "Weekly mow", amount: .zero), jobKind: nil), "Lawn care")
        XCTAssertEqual(ReportsSnapshot.serviceName(for: InvoiceLineItem(description: "Gutter work", amount: .zero), jobKind: nil), "Other")
    }

    // MARK: export and sample

    func testCSVHasTotalsAndBreakdowns() {
        let (d, _) = business()
        let s = ReportsSnapshot.compute(for: d, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        let csv = ReportsCSV.export(s, title: "December 2026")
        let rows = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(rows.first, "Section,Item,This period,Previous period,Change")
        XCTAssertTrue(rows.contains("Money,Total invoiced,500.00,250.00,100.0%"))
        XCTAssertTrue(rows.contains("Operations,Storms worked,2,0,"))
        XCTAssertTrue(rows.contains("Revenue by client,Ann,300.00,,"))
        XCTAssertTrue(rows.contains("Expenses by category,Salt and materials,120.00,,"))
        XCTAssertFalse(csv.contains("$"))
        XCTAssertEqual(ReportsCSV.filename(title: "Dec 1 \u{2013} Dec 10, 2026"), "Ridgeline report Dec 1 - Dec 10- 2026.csv")
    }

    func testSampleDataFillsEveryChart() {
        let data = ReportsSample.data(now: now, calendar: utc)
        XCTAssertTrue(data.customers.allSatisfy { $0.name.hasPrefix("Sample") })
        for kind in [ReportPeriodKind.month, .year, .season] {
            let s = ReportsSnapshot.compute(for: data, period: ReportPeriod(kind: kind, anchor: now), now: now, calendar: utc)
            XCTAssertGreaterThan(s.current.invoiced.cents, 0, kind.rawValue)
            XCTAssertGreaterThan(s.current.paid.cents, 0, kind.rawValue)
            XCTAssertGreaterThan(s.current.expenses.cents, 0, kind.rawValue)
            XCTAssertGreaterThan(s.current.visits, 0, kind.rawValue)
            XCTAssertGreaterThan(s.current.stormsWorked, 0, kind.rawValue)
            XCTAssertGreaterThan(s.previous.invoiced.cents, 0, kind.rawValue)
            XCTAssertFalse(s.revenueByClient.isEmpty)
            XCTAssertFalse(s.expensesByCategory.isEmpty)
        }
        let month = ReportsSnapshot.compute(for: data, period: ReportPeriod(kind: .month, anchor: now), now: now, calendar: utc)
        XCTAssertGreaterThan(month.current.unpaid.cents, 0)
        XCTAssertGreaterThan(month.current.tipTaps, 0)
        XCTAssertGreaterThan(month.current.tax.cents, 0)
        XCTAssertGreaterThan(month.current.discounts.cents, 0)
    }
}
