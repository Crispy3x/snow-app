import XCTest
@testable import RidgelineCore

final class InvoiceListTests: XCTestCase {
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    var now: Date { day(2026, 12, 7, 12) }

    private func invoice(_ number: String, customer: Customer, site: Site, issued: Date, due: Date, dollars: Int) -> Invoice {
        Invoice(number: number, customerID: customer.id, siteID: site.id, issueDate: issued, dueDate: due,
                lines: [InvoiceLineItem(description: "Driveway push", amount: Money(dollars: dollars))])
    }

    /// Five invoices, one of each kind, for three clients:
    /// INV-0001 paid last month (payment Nov 20), INV-0002 sent and overdue, INV-0003 sent and not due yet,
    /// INV-0004 a draft, INV-0005 partly paid this month and not due yet, INV-0006 void.
    private func world() -> AppData {
        var d = AppData()
        let pat = Customer(name: "Pat Miller"), zoe = Customer(name: "Zoë Martin"), clinic = Customer(name: "Lakeside Clinic")
        let elm = Site(customerID: pat.id, address: "14 Elm Ave"), spruce = Site(customerID: zoe.id, address: "51 Spruce Rd")
        let lake = Site(customerID: clinic.id, address: "900 Shore Dr")
        d.customers = [pat, zoe, clinic]
        d.sites = [elm, spruce, lake]

        var paid = invoice("INV-0001", customer: pat, site: elm, issued: day(2026, 11, 1), due: day(2026, 11, 15), dollars: 100)
        try! paid.markSent(at: day(2026, 11, 1))
        try! paid.record(ManualPayment(amount: Money(dollars: 100), date: day(2026, 11, 20), method: .check))

        var overdue = invoice("INV-0002", customer: zoe, site: spruce, issued: day(2026, 11, 10), due: day(2026, 11, 24), dollars: 250)
        try! overdue.markSent(at: day(2026, 11, 10))

        var sent = invoice("INV-0003", customer: clinic, site: lake, issued: day(2026, 12, 1), due: day(2026, 12, 15), dollars: 400)
        try! sent.markSent(at: day(2026, 12, 1))

        let draft = invoice("INV-0004", customer: pat, site: elm, issued: day(2026, 12, 6), due: day(2026, 12, 20), dollars: 45)

        var partial = invoice("INV-0005", customer: zoe, site: spruce, issued: day(2026, 12, 2), due: day(2026, 12, 16), dollars: 300)
        try! partial.markSent(at: day(2026, 12, 2))
        try! partial.record(ManualPayment(amount: Money(dollars: 120), date: day(2026, 12, 3), method: .cash))

        var void = invoice("INV-0006", customer: clinic, site: lake, issued: day(2026, 11, 5), due: day(2026, 11, 19), dollars: 999)
        try! void.markSent(at: day(2026, 11, 5))
        void.void()

        d.invoices = [paid, overdue, sent, draft, partial, void]
        return d
    }

    // MARK: status

    func testStatusComesFromDatesAndBalance() {
        let d = world()
        XCTAssertEqual(d.invoices.map { $0.status(now: now, calendar: utc) }, [.paid, .overdue, .sent, .draft, .partiallyPaid, .void])
        // Due Dec 15 is payable all that day, so it is overdue only from Dec 16.
        XCTAssertEqual(d.invoices[2].status(now: day(2026, 12, 15, 23), calendar: utc), .sent)
        XCTAssertEqual(d.invoices[2].status(now: day(2026, 12, 16, 0), calendar: utc), .overdue)
        // A part payment does not stop an invoice from becoming overdue.
        XCTAssertEqual(d.invoices[4].status(now: day(2026, 12, 17), calendar: utc), .overdue)
    }

    // MARK: summary

    func testSummaryCountsWhatClientsOweAndWhatCameInThisMonth() {
        let s = InvoiceList.summary(world().invoices, now: now, calendar: utc)
        // Overdue 250 + sent 400 + partial balance 180. The draft and the void invoice are not owed.
        XCTAssertEqual(s.outstanding, Money(dollars: 830))
        XCTAssertEqual(s.outstandingCount, 3)
        XCTAssertEqual(s.overdue, Money(dollars: 250))
        XCTAssertEqual(s.overdueCount, 1)
        // Only the December part payment: the November payment belongs to last month.
        XCTAssertEqual(s.paidThisMonth, Money(dollars: 120))
        XCTAssertEqual(s.paidThisMonthCount, 1)

        let november = InvoiceList.summary(world().invoices, now: day(2026, 11, 28), calendar: utc)
        XCTAssertEqual(november.paidThisMonth, Money(dollars: 100))
        XCTAssertEqual(november.overdueCount, 1)
    }

    func testSummaryOfNothingIsZero() {
        XCTAssertEqual(InvoiceList.summary([], now: now, calendar: utc), InvoiceSummary())
    }

    // MARK: filters

    func testFiltersAndCounts() {
        let d = world()
        func numbers(_ f: InvoiceFilter) -> [String] {
            InvoiceList.rows(d, filter: f, sort: .dueDate, now: now, calendar: utc).map(\.invoice.number)
        }
        XCTAssertEqual(numbers(.all).count, 6)
        XCTAssertEqual(numbers(.unpaid), ["INV-0002", "INV-0003", "INV-0005"])
        XCTAssertEqual(numbers(.overdue), ["INV-0002"])
        XCTAssertEqual(numbers(.paid), ["INV-0001"])
        XCTAssertEqual(numbers(.draft), ["INV-0004"])
        let counts = InvoiceList.counts(d.invoices, now: now, calendar: utc)
        XCTAssertEqual(counts[.all], 6)
        XCTAssertEqual(counts[.unpaid], 3)
        XCTAssertEqual(counts[.overdue], 1)
        XCTAssertEqual(counts[.paid], 1)
        XCTAssertEqual(counts[.draft], 1)
    }

    func testRowsCarryTheClientAndAddress() {
        let row = InvoiceList.rows(world(), filter: .overdue, now: now, calendar: utc).first
        XCTAssertEqual(row?.clientName, "Zoë Martin")
        XCTAssertEqual(row?.address, "51 Spruce Rd")
        XCTAssertEqual(row?.status, .overdue)
    }

    // MARK: search

    func testSearchByNameAddressAndNumber() {
        let d = world()
        func numbers(_ q: String, _ f: InvoiceFilter = .all) -> [String] {
            InvoiceList.rows(d, filter: f, search: q, sort: .dueDate, now: now, calendar: utc).map(\.invoice.number)
        }
        XCTAssertEqual(numbers("pat"), ["INV-0001", "INV-0004"])
        XCTAssertEqual(numbers("zoe"), ["INV-0002", "INV-0005"])            // accents ignored
        XCTAssertEqual(numbers("SHORE"), ["INV-0006", "INV-0003"])
        XCTAssertEqual(numbers("0003"), ["INV-0003"])
        XCTAssertEqual(numbers("inv-0005"), ["INV-0005"])
        XCTAssertEqual(numbers("zoe spruce 0002"), ["INV-0002"])            // every word must match
        XCTAssertEqual(numbers("pat spruce"), [])
        XCTAssertEqual(numbers("zoe", .overdue), ["INV-0002"])               // search and filter together
        XCTAssertEqual(numbers("   ").count, 6)
    }

    // MARK: sort

    func testSortNewestDueDateAndAmount() {
        let d = world()
        func numbers(_ s: InvoiceSort) -> [String] {
            InvoiceList.rows(d, filter: .all, sort: s, now: now, calendar: utc).map(\.invoice.number)
        }
        XCTAssertEqual(numbers(.newest), ["INV-0004", "INV-0005", "INV-0003", "INV-0002", "INV-0006", "INV-0001"])
        XCTAssertEqual(numbers(.dueDate), ["INV-0001", "INV-0006", "INV-0002", "INV-0003", "INV-0005", "INV-0004"])
        XCTAssertEqual(numbers(.amount), ["INV-0006", "INV-0003", "INV-0005", "INV-0002", "INV-0001", "INV-0004"])
    }

    func testSameDayInvoicesSortByNumber() {
        var d = world()
        let c = d.customers[0], s = d.sites[0]
        d.invoices = [invoice("INV-0009", customer: c, site: s, issued: now, due: now, dollars: 10),
                      invoice("INV-0010", customer: c, site: s, issued: now, due: now, dollars: 10)]
        XCTAssertEqual(InvoiceList.rows(d, sort: .newest, now: now, calendar: utc).map(\.invoice.number), ["INV-0010", "INV-0009"])
        XCTAssertEqual(InvoiceList.rows(d, sort: .dueDate, now: now, calendar: utc).map(\.invoice.number), ["INV-0009", "INV-0010"])
    }

    // MARK: delete a draft

    func testOnlyADraftCanBeDeletedAndItsJobCanBeBilledAgain() throws {
        var d = world()
        d.profile.netDays = 14
        d.profile.invoiceAutomation = .off   // the job is billed here, not when it is marked done
        let pat = d.customers[0]
        let job = try d.addJob(title: "Mow and trim", kind: .lawnCare, customerID: pat.id, siteID: d.sites[0].id, start: day(2026, 12, 1), now: day(2026, 12, 1))
        try d.setJobPrice([JobPriceLine(name: "Lawn mow", quantity: 1, unitPrice: Money(dollars: 40))], id: job.id)
        try d.setOccurrenceStatus(.done, id: job.id, on: day(2026, 12, 1), calendar: utc)
        let made = try d.createInvoice(forJobVisit: job.id, on: day(2026, 12, 1), now: now, calendar: utc)
        XCTAssertTrue(d.uninvoicedWork(calendar: utc).isEmpty)

        try d.deleteDraftInvoice(number: made.number, now: now, calendar: utc)
        XCTAssertFalse(d.invoices.contains { $0.number == made.number })
        XCTAssertNil(d.jobs.first { $0.id == job.id }?.invoicedVisits)
        XCTAssertEqual(d.uninvoicedWork(calendar: utc).first?.visits.count, 1)

        XCTAssertThrowsError(try d.deleteDraftInvoice(number: "INV-0002", now: now, calendar: utc)) { XCTAssertEqual($0 as? InvoiceDeleteError, .notADraft) }
        XCTAssertThrowsError(try d.deleteDraftInvoice(number: "INV-0005", now: now, calendar: utc)) { XCTAssertEqual($0 as? InvoiceDeleteError, .notADraft) }
        XCTAssertThrowsError(try d.deleteDraftInvoice(number: "INV-0006", now: now, calendar: utc)) { XCTAssertEqual($0 as? InvoiceDeleteError, .notADraft) }
        XCTAssertThrowsError(try d.deleteDraftInvoice(number: "INV-9999", now: now, calendar: utc)) { XCTAssertEqual($0 as? InvoiceDeleteError, .notFound) }
        XCTAssertEqual(d.invoices.count, 6)
    }

    // MARK: run billing

    func testRunBillingBillsUnbilledStormsOnTheCurrentContractAndFinishedJobsOnce() throws {
        var d = AppData()
        d.profile.netDays = 14
        d.profile.invoiceAutomation = .off   // the job is billed here, not when it is marked done
        let pat = Customer(name: "Pat Miller"), sam = Customer(name: "Sam Lee")
        let elm = Site(customerID: pat.id, address: "14 Elm Ave"), oak = Site(customerID: sam.id, address: "2 Oak St")
        d.customers = [pat, sam]
        d.sites = [elm, oak]
        // Last season's contract at an old price, then this season's: only the newest one bills.
        d.contracts = [SnowContract(siteID: elm.id, season: "2025-26", terms: .perPush(rate: Money(dollars: 30))),
                       SnowContract(siteID: elm.id, season: "2026-27", terms: .perPush(rate: Money(dollars: 55)))]
        d.visitLog.append(VisitRecord(siteID: elm.id, crewMemberName: "Alex", stormID: "Dec 2", arrival: day(2026, 12, 2, 6)))
        d.visitLog.append(VisitRecord(siteID: elm.id, crewMemberName: "Alex", stormID: "Dec 5", arrival: day(2026, 12, 5, 6)))
        let job = try d.addJob(title: "Salt walkways", kind: .lawnCare, customerID: sam.id, siteID: oak.id, start: day(2026, 12, 3), now: day(2026, 12, 3))
        try d.setJobPrice([JobPriceLine(name: "Salting", quantity: 1, unitPrice: Money(dollars: 35))], id: job.id)
        try d.setOccurrenceStatus(.done, id: job.id, on: day(2026, 12, 3), calendar: utc)

        let first = d.runBilling(now: now, calendar: utc)
        XCTAssertEqual(first.contractInvoices.count, 1)
        XCTAssertEqual(first.contractInvoices.first?.total, Money(dollars: 110))
        XCTAssertEqual(first.jobs.invoices.count, 1)
        XCTAssertEqual(first.total, Money(dollars: 145))
        XCTAssertEqual(first.summary, "2 draft invoices created for \(Money(dollars: 145).formatted). Nothing was sent.")
        XCTAssertTrue(d.invoices.allSatisfy { $0.sentAt == nil && !$0.lines.contains(where: \.isLateFee) })
        XCTAssertEqual(Set(d.invoices.map(\.number)).count, 2)

        let again = d.runBilling(now: now, calendar: utc)
        XCTAssertTrue(again.invoices.isEmpty)
        XCTAssertEqual(again.summary, "Nothing new to bill.")
        XCTAssertEqual(d.invoices.count, 2)
    }

    func testCurrentContractsKeepTheNewestPerAddress() {
        var d = AppData()
        let a = UUID(), b = UUID()
        let old = SnowContract(siteID: a, season: "2025-26", terms: .perPush(rate: Money(dollars: 30)))
        let other = SnowContract(siteID: b, season: "2026-27", terms: .perPush(rate: Money(dollars: 40)))
        let new = SnowContract(siteID: a, season: "2026-27", terms: .perPush(rate: Money(dollars: 55)))
        d.contracts = [old, other, new]
        XCTAssertEqual(d.currentContracts.map(\.id), [other.id, new.id])
    }

    // MARK: reminders

    func testRemindOnlyForOverdueInvoicesOfClientsWhoAgreedToEmail() {
        var d = world()
        XCTAssertFalse(d.canRemind(invoiceNumber: "INV-0002", now: now, calendar: utc))     // no consent, no email
        d.customers[1].email = "zoe@example.com"
        XCTAssertFalse(d.canRemind(invoiceNumber: "INV-0002", now: now, calendar: utc))     // email but no consent
        d.customers[1].emailConsent = true
        XCTAssertTrue(d.canRemind(invoiceNumber: "INV-0002", now: now, calendar: utc))
        XCTAssertFalse(d.canRemind(invoiceNumber: "INV-0005", now: now, calendar: utc))     // same client, not overdue
        d.customers[1].optedOutAt = now
        XCTAssertFalse(d.canRemind(invoiceNumber: "INV-0002", now: now, calendar: utc))     // asked to stop
    }
}
