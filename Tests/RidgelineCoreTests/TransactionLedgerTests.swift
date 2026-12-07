import XCTest
@testable import RidgelineCore

final class TransactionLedgerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)         // Fri 2027-01-15 08:00 UTC
    var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func day(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }

    /// Two clients, three payments (one on a void invoice), two expenses and two shifts (one for someone with no pay rate).
    func sample() throws -> AppData {
        var d = AppData()
        let pat = Customer(name: "Pat Miller"), clinic = Customer(name: "Lakeside Clinic")
        d.customers = [pat, clinic]
        let site = Site(customerID: clinic.id, address: "1 Lake Rd", latitude: 0, longitude: 0)
        d.sites = [site]

        var a = Invoice(number: "INV-0001", customerID: pat.id, siteID: UUID(), issueDate: day(2027, 1, 2), dueDate: day(2027, 1, 16),
                        lines: [InvoiceLineItem(description: "Plowing", amount: Money(dollars: 300))])
        try a.record(ManualPayment(amount: Money(dollars: 100), date: day(2027, 1, 5), method: .cash, note: "Left in mailbox"))
        try a.record(ManualPayment(amount: Money(cents: 4_550), date: day(2027, 1, 10), method: .check))
        var b = Invoice(number: "INV-0002", customerID: clinic.id, siteID: site.id, issueDate: day(2027, 1, 3), dueDate: day(2027, 1, 17),
                        lines: [InvoiceLineItem(description: "Lot", amount: Money(cents: 123_450))])
        try b.record(ManualPayment(amount: Money(cents: 123_450), date: day(2027, 1, 12), method: .card))
        var void = Invoice(number: "INV-0003", customerID: pat.id, siteID: UUID(), issueDate: day(2027, 1, 3), dueDate: day(2027, 1, 17),
                           lines: [InvoiceLineItem(description: "Oops", amount: Money(dollars: 50))])
        try void.record(ManualPayment(amount: Money(dollars: 50), date: day(2027, 1, 6), method: .cash))
        void.void()
        d.invoices = [a, b, void]

        d.expenses = [
            Expense(date: day(2027, 1, 5, 9), category: .fuel, amount: Money(dollars: 60), vendor: "Shell"),
            Expense(date: day(2026, 12, 20), category: .saltAndMaterials, amount: Money(dollars: 250), note: "Pallet of salt"),
        ]
        d.team = [TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: now, hourlyRate: Money(dollars: 20)),
                  TeamMember(name: "Lee Park", role: .crewMember, status: .active, createdAt: now)]
        d.timeEntries = [
            TimeEntry(memberName: "dana reyes", start: day(2027, 1, 11, 6), end: day(2027, 1, 11, 12).addingTimeInterval(1_800), siteID: site.id),
            TimeEntry(memberName: "Lee Park", start: day(2027, 1, 11, 6), end: day(2027, 1, 11, 10)),     // no hourly pay: not money
            TimeEntry(memberName: "Dana Reyes", start: day(2027, 1, 15, 6)),                                 // still on the clock
        ]
        return d
    }

    func testBuildsEveryKindFromTheRecordsWithoutVoidOrGuessedPay() throws {
        let data = try sample()   // one sample: each call makes new record ids
        let entries = TransactionLedger.entries(for: data, now: now)
        XCTAssertEqual(entries.map(\.kind), [.payment, .crewPay, .payment, .payment, .expense, .expense])   // newest first
        XCTAssertFalse(entries.contains { $0.invoiceNumber == "INV-0003" })

        let crew = try XCTUnwrap(entries.first { $0.kind == .crewPay })
        XCTAssertEqual(crew.name, "Dana Reyes")                                     // the team member's own spelling
        XCTAssertEqual(crew.amount, Money(dollars: 130))                            // 6.5 hours at $20
        XCTAssertEqual(crew.direction, .moneyOut)
        XCTAssertEqual(crew.note, "6.5 hours at $20.00/hr")
        XCTAssertNotNil(crew.customerID)                                            // the shift was at the clinic

        let cash = try XCTUnwrap(entries.first { $0.paymentMethod == .cash })
        XCTAssertEqual(cash.name, "Pat Miller")
        XCTAssertEqual(cash.note, "Left in mailbox")
        XCTAssertEqual(cash.detail, "Payment \u{B7} Cash \u{B7} INV-0001")
        if case .invoice(_, let number) = cash.link { XCTAssertEqual(number, "INV-0001") } else { XCTFail("links to its invoice") }

        let fuel = try XCTUnwrap(entries.first { $0.category == "Fuel" })
        XCTAssertEqual(fuel.name, "Shell")
        XCTAssertEqual(fuel.signedAmount.cents, -6_000)
        XCTAssertEqual(entries.first { $0.category == "Salt and materials" }?.name, "Salt and materials")   // no vendor: the category

        // Ids come from the records, so the same data always gives the same ids.
        XCTAssertEqual(entries.map(\.id), TransactionLedger.entries(for: data, now: now.addingTimeInterval(60)).map(\.id))
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
    }

    func testFiltersAndTotals() throws {
        let all = TransactionLedger.entries(for: try sample(), now: now)
        let totals = LedgerTotals(all)
        XCTAssertEqual(totals.moneyIn.cents, 10_000 + 4_550 + 123_450)
        XCTAssertEqual(totals.moneyOut.cents, 6_000 + 25_000 + 13_000)
        XCTAssertEqual(totals.net.cents, 138_000 - 44_000)

        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(filter: .moneyIn), to: all).count, 3)
        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(filter: .moneyOut), to: all).count, 3)
        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(filter: .kind(.expense)), to: all).count, 2)
        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(method: .check), to: all).map(\.amount.cents), [4_550])

        let january = DateInterval(start: day(2027, 1, 1, 0), end: day(2027, 2, 1, 0))
        let inJanuary = TransactionLedger.apply(LedgerQuery(range: january), to: all)
        XCTAssertFalse(inJanuary.contains { $0.category == "Salt and materials" })
        XCTAssertEqual(inJanuary.count, 5)

        let clients = TransactionLedger.clients(in: all)
        XCTAssertEqual(clients.map(\.name), ["Lakeside Clinic", "Pat Miller"])
        let clinicOnly = TransactionLedger.apply(LedgerQuery(customerID: clients[0].id), to: all)
        XCTAssertEqual(clinicOnly.map(\.kind), [.payment, .crewPay])
    }

    func testSearchFindsNamesNumbersNotesAndAmounts() throws {
        let all = TransactionLedger.entries(for: try sample(), now: now)
        func find(_ s: String) -> [LedgerEntry] { TransactionLedger.apply(LedgerQuery(search: s), to: all) }
        XCTAssertEqual(find("lakeside").count, 1)
        XCTAssertEqual(find("inv-0001").count, 2)
        XCTAssertEqual(find("mailbox").count, 1)
        XCTAssertEqual(find("salt").count, 1)                       // category and note
        XCTAssertEqual(find("check").count, 1)                      // method
        XCTAssertEqual(find("45.50").map(\.amount.cents), [4_550])
        XCTAssertEqual(find("$1,234.50").map(\.amount.cents), [123_450])
        XCTAssertEqual(find("1234").map(\.amount.cents), [123_450])
        XCTAssertEqual(find("  ").count, all.count)
        XCTAssertTrue(find("zzz").isEmpty)
    }

    func testSortingIsStable() throws {
        let all = TransactionLedger.entries(for: try sample(), now: now)
        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(sort: .largest), to: all).first?.amount.cents, 123_450)
        XCTAssertEqual(TransactionLedger.apply(LedgerQuery(sort: .smallest), to: all).first?.amount.cents, 4_550)
        let oldest = TransactionLedger.apply(LedgerQuery(sort: .oldest), to: all)
        XCTAssertEqual(oldest.first?.category, "Salt and materials")
        XCTAssertEqual(oldest.map(\.id), TransactionLedger.apply(LedgerQuery(sort: .oldest), to: all.reversed()).map(\.id))
    }

    func testGroupsByDayAndMonthWithTotals() throws {
        let all = TransactionLedger.entries(for: try sample(), now: now)
        let days = TransactionLedger.group(all, by: .day, calendar: utc)
        XCTAssertEqual(days.map(\.start), [day(2027, 1, 12, 0), day(2027, 1, 11, 0), day(2027, 1, 10, 0), day(2027, 1, 5, 0), day(2026, 12, 20, 0)])
        let fifth = days[3]
        XCTAssertEqual(fifth.entries.count, 2)                      // a payment and an expense
        XCTAssertEqual(fifth.totals.net.cents, 10_000 - 6_000)

        let months = TransactionLedger.group(all, by: .month, calendar: utc)
        XCTAssertEqual(months.map(\.start), [day(2027, 1, 1, 0), day(2026, 12, 1, 0)])
        XCTAssertEqual(months[1].totals.moneyOut.cents, 25_000)
    }

    func testCSVHasSignedAmountsAndGuardsFormulas() throws {
        var d = try sample()
        d.expenses.append(Expense(date: day(2027, 1, 14), category: .other, amount: Money(dollars: 5), vendor: "=HYPERLINK(\"x\")"))
        let csv = LedgerCSV.export(TransactionLedger.entries(for: d, now: now), timeZone: TimeZone(identifier: "UTC")!)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines[0], "Date,Type,Direction,Name,Invoice Number,Method,Category,Amount,Note")
        XCTAssertTrue(lines[1].hasPrefix("2027-01-14,Expense,Money out,\"'=HYPERLINK(\"\"x\"\")\""))
        XCTAssertTrue(lines[1].contains(",-5.00,"))
        XCTAssertTrue(csv.contains("2027-01-12,Payment,Money in,Lakeside Clinic,INV-0002,Card,,1234.50,"))
        XCTAssertTrue(csv.contains("2027-01-11,Crew pay,Money out,Dana Reyes,,,,-130.00,6.5 hours at $20.00/hr"))
    }

    func testEmptyData() {
        let entries = TransactionLedger.entries(for: AppData(), now: now)
        XCTAssertTrue(entries.isEmpty)
        XCTAssertEqual(LedgerTotals(entries).net, .zero)
        XCTAssertTrue(TransactionLedger.group(entries, by: .day).isEmpty)
        XCTAssertEqual(LedgerCSV.export(entries), "Date,Type,Direction,Name,Invoice Number,Method,Category,Amount,Note\r\n")
    }
}
