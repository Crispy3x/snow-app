import XCTest
@testable import RidgelineCore

final class QuickBooksSyncTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let utc = TimeZone(identifier: "UTC")!

    private func sample() -> AppData {
        var d = AppData()
        let pat = Customer(name: "Pat Miller", phone: "555-111-2222", email: "pat@example.com")
        let lead = Customer(name: "Someone Asking")
        let noBills = Customer(name: "No Bills Yet")
        let site = Site(customerID: pat.id, address: "14 Elm Ave, Minneapolis, MN")
        d.customers = [pat, lead, noBills]
        d.sites = [site]
        var sent = Invoice(number: "1001", customerID: pat.id, siteID: site.id, issueDate: t0, dueDate: t0.addingTimeInterval(14 * 86_400),
                           lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 65))])
        try? sent.markSent(at: t0)
        try? sent.record(ManualPayment(amount: Money(dollars: 30), date: t0.addingTimeInterval(86_400), method: .check, note: "Check 204"))
        let draft = Invoice(number: "1002", customerID: pat.id, siteID: site.id, issueDate: t0, dueDate: t0)
        var old = Invoice(number: "0900", customerID: pat.id, siteID: site.id, issueDate: t0.addingTimeInterval(-400 * 86_400), dueDate: t0,
                          lines: [InvoiceLineItem(description: "Old", amount: Money(dollars: 10))])
        try? old.markSent(at: old.issueDate)
        d.invoices = [sent, draft, old]
        d.quickBooks.syncFrom = t0.addingTimeInterval(-100 * 86_400)
        return d
    }

    func testFirstBatchHasClientsWithInvoicesThenInvoicesThenPayments() {
        let d = sample()
        let b = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertEqual(b.customers.map(\.name), ["Pat Miller"], "only clients with invoices; drafts and older invoices don't count")
        XCTAssertEqual(b.customers[0].address, "14 Elm Ave, Minneapolis, MN")
        XCTAssertEqual(b.invoices.map(\.number), ["1001"], "drafts and invoices before the sync date stay out")
        XCTAssertEqual(b.invoices[0].date, "2027-01-15")
        XCTAssertEqual(b.invoices[0].totalMinor, 6500)
        XCTAssertEqual(b.payments.map(\.amountMinor), [3000])
        XCTAssertEqual(b.payments[0].method, "Check")
        XCTAssertEqual(b.payments[0].reference, "Check 204")
        XCTAssertEqual(b.count, 3)
        XCTAssertEqual(Set(b.fingerprints.keys), [QBOSync.key("customer", d.customers[0].id), QBOSync.key("invoice", d.invoices[0].id),
                                                   QBOSync.key("payment", d.invoices[0].payments[0].id)])
        XCTAssertEqual(b.currency, "USD")
        XCTAssertEqual(QBOSync.nextBatch(d, timeZone: utc, limit: 2).count, 2, "batches are capped")
    }

    func testAcceptedRecordsAreNotSentAgainUntilTheyChange() throws {
        var d = sample()
        let b = QBOSync.nextBatch(d, timeZone: utc)
        let answer = QBOPushAnswer(results: b.fingerprints.keys.sorted().map { QBOResultWire(key: $0, status: "created", qboId: "Q-\($0.prefix(3))", message: nil) })
        let out = d.applyQBOAnswer(answer, for: b, now: t0)
        XCTAssertEqual(out.created, 3)
        XCTAssertEqual(out.message, "3 added.")
        XCTAssertTrue(QBOSync.nextBatch(d, timeZone: utc).isEmpty, "idempotent: nothing changed, nothing sent")
        XCTAssertEqual(d.quickBooksPendingCount(timeZone: utc), 0)
        XCTAssertEqual(d.quickBooks.qboIDs.count, 3)

        // A change to the invoice sends it again (not the client or the payment).
        try d.invoices[0].markSent(at: t0)
        try d.invoices[0].record(ManualPayment(amount: Money(dollars: 35), date: t0.addingTimeInterval(2 * 86_400), method: .card))
        let next = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertEqual(next.invoices.count, 0, "a payment does not change the invoice record")
        XCTAssertEqual(next.payments.map(\.amountMinor), [3500])
        d.customers[0].phone = "555-999-0000"
        XCTAssertEqual(QBOSync.nextBatch(d, timeZone: utc).customers.count, 1)

        // Voiding sends the invoice once more (it is in QuickBooks); its payments are not sent.
        d.invoices[0].void()
        let v = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertEqual(v.invoices.first?.void, true)
        XCTAssertTrue(v.payments.isEmpty)
    }

    func testAVoidInvoiceThatNeverWentIsNotSent() {
        var d = sample()
        d.invoices[0].void()
        let b = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertTrue(b.invoices.isEmpty)
        XCTAssertTrue(b.customers.isEmpty)
    }

    func testConflictsWaitForTheOwnersChoice() {
        var d = sample()
        let b = QBOSync.nextBatch(d, timeZone: utc)
        let inv = QBOSync.key("invoice", d.invoices[0].id)
        let cust = QBOSync.key("customer", d.customers[0].id)
        let pay = QBOSync.key("payment", d.invoices[0].payments[0].id)
        let out = d.applyQBOAnswer(QBOPushAnswer(results: [
            QBOResultWire(key: cust, status: "linked", qboId: "58", message: nil),
            QBOResultWire(key: inv, status: "conflict", qboId: "130", message: "Changed in QuickBooks since the last sync"),
            QBOResultWire(key: pay, status: "error", qboId: nil, message: "The invoice is not in QuickBooks yet"),
            QBOResultWire(key: "invoice/not-sent", status: "created", qboId: "1", message: nil),
        ]), for: b, now: t0)
        XCTAssertEqual(out.conflicts, 1)
        XCTAssertEqual(out.errors, 1)
        XCTAssertEqual(out.created, 1)
        XCTAssertEqual(d.quickBooks.conflicts.map(\.label), ["Invoice 1001"])
        XCTAssertEqual(d.quickBooks.errors[pay], "The invoice is not in QuickBooks yet")
        XCTAssertNil(d.quickBooks.sent["invoice/not-sent"], "answers for records not sent are ignored")
        // While waiting, the invoice is not sent; the payment is tried again.
        let waiting = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertTrue(waiting.invoices.isEmpty)
        XCTAssertEqual(waiting.payments.count, 1)

        // Use Ridgeline's version: sent with force.
        d.useAppVersionInQuickBooks(inv)
        let forced = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertEqual(forced.invoices.count, 1)
        XCTAssertEqual(forced.force, [inv])
        d.applyQBOAnswer(QBOPushAnswer(results: [QBOResultWire(key: inv, status: "updated", qboId: "130", message: nil)]), for: forced, now: t0)
        XCTAssertTrue(d.quickBooks.forceKeys.isEmpty)
        XCTAssertTrue(d.quickBooks.conflicts.isEmpty)

        // Keep QuickBooks' version: not sent again until it changes here.
        d.invoices[0].notes = "Gate code 1234"
        var again = QBOSync.nextBatch(d, timeZone: utc)
        d.applyQBOAnswer(QBOPushAnswer(results: [QBOResultWire(key: inv, status: "conflict", qboId: "130", message: nil)]), for: again, now: t0)
        d.keepQuickBooksVersion(inv)
        XCTAssertTrue(QBOSync.nextBatch(d, timeZone: utc).invoices.isEmpty)
        d.invoices[0].notes = "Gate code 9999"
        again = QBOSync.nextBatch(d, timeZone: utc)
        XCTAssertEqual(again.invoices.count, 1)
    }

    func testFingerprintIsStableAndStateSurvivesSave() throws {
        var d = sample()
        let w = QBOSync.invoiceWire(d.invoices[0], timeZone: utc)
        XCTAssertEqual(QBOSync.fingerprint(w), QBOSync.fingerprint(w))
        XCTAssertEqual(QBOSync.fingerprint(w).count, 64)
        let b = QBOSync.nextBatch(d, timeZone: utc)
        d.applyQBOAnswer(QBOPushAnswer(results: b.fingerprints.keys.map { QBOResultWire(key: $0, status: "created", qboId: "9", message: nil) }), for: b, now: t0)
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.quickBooks, d.quickBooks)
        XCTAssertTrue(QBOSync.nextBatch(back, timeZone: utc).isEmpty)
        d.resetQuickBooksSync()
        XCTAssertEqual(d.quickBooks.syncFrom, t0.addingTimeInterval(-100 * 86_400), "the start date is kept")
        XCTAssertEqual(QBOSync.nextBatch(d, timeZone: utc).count, 3)
    }

    func testTaxAndDiscountAreInTheInvoiceWire() throws {
        let d = sample()
        var inv = Invoice(number: "1010", customerID: d.customers[0].id, siteID: d.sites[0].id, issueDate: t0, dueDate: t0,
                          lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 65))])
        try inv.setTax(InvoiceTax(label: "Sales tax", rateMillipercent: 7_000))
        let w = QBOSync.invoiceWire(inv, timeZone: utc)
        XCTAssertEqual(w.taxMinor, 455)
        XCTAssertEqual(w.totalMinor, 6955)
        XCTAssertEqual(w.lines.map(\.taxable), [true])
    }

    // MARK: accounting files

    func testQuickBooksAndXeroInvoiceLinesSpreadTaxAndShowDiscounts() throws {
        var d = sample()
        var inv = Invoice(number: "1003", customerID: d.customers[0].id, siteID: d.sites[0].id, issueDate: t0, dueDate: t0,
                          lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 100)),
                                  InvoiceLineItem(description: "Salt", amount: Money(dollars: 50)),
                                  InvoiceLineItem(description: "Late fee", amount: Money(dollars: 10), isLateFee: true)])
        try inv.setTax(InvoiceTax(label: "Tax", rateMillipercent: 10_000))
        try inv.setDiscount(.amount(Money(dollars: 15)))
        try inv.markSent(at: t0)
        d.invoices.append(inv)
        let lines = AccountingExportPro.lines(inv)
        XCTAssertEqual(lines.map(\.description), ["Plow", "Salt", "Late fee", "Discount"])
        XCTAssertEqual(lines.last?.amount, Money(dollars: -15))
        let lineSum = lines.reduce(Money.zero) { $0 + $1.amount } + lines.reduce(Money.zero) { $0 + $1.tax }
        XCTAssertEqual(lineSum, inv.total, "lines plus tax add up to the invoice total")
        XCTAssertEqual(lines[2].tax, .zero, "late fees are not taxed")

        let qb = AccountingExportPro.quickBooksInvoicesCSV(d, timeZone: utc)
        let rows = qb.components(separatedBy: "\r\n")
        XCTAssertEqual(rows[0], AccountingExportPro.quickBooksInvoiceColumns.joined(separator: ","))
        XCTAssertTrue(rows.contains("1001,Pat Miller,2027-01-15,2027-01-29,,Snow and ice services,Plow,1,65.00,65.00,NON,0.00,USD"))
        XCTAssertTrue(rows.contains { $0.hasPrefix("1003,Pat Miller,") && $0.contains(",Plow,1,100.00,100.00,TAX,") })
        XCTAssertFalse(qb.contains("1002"), "drafts stay out")
        let xero = AccountingExportPro.xeroInvoicesCSV(d, timeZone: utc)
        XCTAssertTrue(xero.hasPrefix("*ContactName,EmailAddress,"))
        XCTAssertTrue(xero.contains("Pat Miller,pat@example.com,\"14 Elm Ave, Minneapolis, MN\",1001,"))

        let customers = AccountingExportPro.customersCSV(d, now: t0)
        XCTAssertTrue(customers.contains("Pat Miller,pat@example.com,555-111-2222,\"14 Elm Ave, Minneapolis, MN\""))
        XCTAssertTrue(customers.contains("No Bills Yet"))
        let pays = AccountingExportPro.paymentsAndCreditsCSV(d, timeZone: utc)
        XCTAssertTrue(pays.contains("2027-01-16,Payment,1001,Pat Miller,30.00,Check,,Check 204"))
        XCTAssertTrue(pays.contains("2027-01-15,Credit (discount),1003,Pat Miller,15.00,,,"))
    }

    func testAutoSubmittedTimesheetReadsNaturally() {
        XCTAssertEqual(TimesheetWeekEvent(action: .autoSubmitted, by: "Automatic", at: t0).byLine, "Submitted automatically")
        XCTAssertEqual(TimesheetWeekEvent(action: .approved, by: "Jordan Lee", at: t0).byLine, "by Jordan Lee")
    }

    func testStatusSetsTheSeasonStartAndADifferentCompanyStartsOver() {
        var d = AppData()
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let dec = cal.date(from: DateComponents(year: 2026, month: 12, day: 8))!
        d.applyQBOStatus(QBOStatus(configured: true, connected: true, companyName: "Acme Snow", realmId: "111"), now: dec, calendar: cal)
        XCTAssertTrue(d.quickBooks.connected)
        XCTAssertEqual(d.quickBooks.syncFrom, cal.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        XCTAssertEqual(QBOSync.seasonStart(cal.date(from: DateComponents(year: 2027, month: 2, day: 3))!, calendar: cal),
                       cal.date(from: DateComponents(year: 2026, month: 7, day: 1)))
        d.quickBooks.sent["customer/x"] = "fp"
        d.applyQBOStatus(QBOStatus(configured: true, connected: true, companyName: "Acme Snow", realmId: "111"), now: dec, calendar: cal)
        XCTAssertEqual(d.quickBooks.sent.count, 1)
        d.applyQBOStatus(QBOStatus(configured: true, connected: true, companyName: "Other Co", realmId: "222"), now: dec, calendar: cal)
        XCTAssertTrue(d.quickBooks.sent.isEmpty)
        XCTAssertEqual(d.quickBooks.realmId, "222")
        d.applyQBOStatus(QBOStatus(configured: false, connected: false), now: dec, calendar: cal)
        XCTAssertFalse(d.quickBooks.connected)
    }
}
