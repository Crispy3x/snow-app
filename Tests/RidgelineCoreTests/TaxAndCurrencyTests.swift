import XCTest
@testable import RidgelineCore

final class TaxAndCurrencyTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func invoice(_ lines: [InvoiceLineItem]) -> Invoice {
        Invoice(number: "INV-0001", customerID: UUID(), siteID: UUID(), issueDate: day, dueDate: day, lines: lines)
    }

    private func line(_ cents: Int, taxable: Bool = true) -> InvoiceLineItem {
        InvoiceLineItem(description: "Work", amount: Money(cents: cents), taxable: taxable)
    }

    // MARK: totals

    func testNoTaxNoDiscountTotalIsSumOfLines() throws {
        let inv = invoice([line(6_000), line(4_050)])
        XCTAssertEqual(inv.total, Money(cents: 10_050))
        XCTAssertEqual(inv.totals.tax, .zero)
        XCTAssertTrue(inv.totals.summaryRows().isEmpty)
    }

    func testExclusiveTax() throws {
        var inv = invoice([line(10_000), line(5_000)])
        try inv.setTax(InvoiceTax(label: "Sales tax", rateMillipercent: 8_875))
        let t = inv.totals
        XCTAssertEqual(t.subtotal, Money(cents: 15_000))
        XCTAssertEqual(t.tax, Money(cents: 1_331))          // 1331.25 rounds down
        XCTAssertEqual(t.total, Money(cents: 16_331))
        XCTAssertEqual(inv.total, Money(cents: 16_331))
        XCTAssertEqual(inv.balance, Money(cents: 16_331))
        XCTAssertEqual(t.totalBeforeTax, Money(cents: 15_000))
    }

    func testInclusiveTaxIsWorkedOutOfThePrice() throws {
        var inv = invoice([line(11_300)])
        try inv.setTax(InvoiceTax(label: "HST", rateMillipercent: 13_000, pricesIncludeTax: true))
        XCTAssertEqual(inv.totals.tax, Money(cents: 1_300))
        XCTAssertEqual(inv.total, Money(cents: 11_300))
        XCTAssertEqual(inv.totals.totalBeforeTax, Money(cents: 10_000))
    }

    func testRoundingIsHalfUpAtInvoiceLevel() throws {
        // 10 cents at 5% = 0.5 cent -> 1 cent.
        var a = invoice([line(10)])
        try a.setTax(InvoiceTax(label: "Tax", rateMillipercent: 5_000))
        XCTAssertEqual(a.totals.tax, Money(cents: 1))
        // Three lines of 10 cents: per line each would round to 1 (3 total); on the invoice 30 x 5% = 1.5 -> 2.
        var b = invoice([line(10), line(10), line(10)])
        try b.setTax(InvoiceTax(label: "Tax", rateMillipercent: 5_000))
        XCTAssertEqual(b.totals.tax, Money(cents: 2))
        // Credits round away from zero.
        XCTAssertEqual(InvoiceTotals.roundHalfUp(Decimal(string: "-2.5")!), -3)
        XCTAssertEqual(InvoiceTotals.roundHalfUp(Decimal(string: "2.4999")!), 2)
    }

    func testDiscountComesOffBeforeTax() throws {
        var inv = invoice([line(10_000)])
        try inv.setTax(InvoiceTax(label: "HST", rateMillipercent: 13_000))
        try inv.setDiscount(.percent(10_000))
        let t = inv.totals
        XCTAssertEqual(t.discount, Money(cents: 1_000))
        XCTAssertEqual(t.tax, Money(cents: 1_170))
        XCTAssertEqual(t.total, Money(cents: 10_170))
        XCTAssertEqual(t.summaryRows().map { $0.label }, ["Subtotal", "Discount", "HST (13%)"])
    }

    func testDiscountIsSharedBetweenTaxableAndNonTaxableLines() throws {
        var inv = invoice([line(10_000), line(10_000, taxable: false)])
        try inv.setTax(InvoiceTax(label: "Tax", rateMillipercent: 10_000))
        try inv.setDiscount(.amount(Money(cents: 2_000)))
        XCTAssertEqual(inv.totals.taxableAmount, Money(cents: 9_000))
        XCTAssertEqual(inv.totals.tax, Money(cents: 900))
        XCTAssertEqual(inv.total, Money(cents: 18_900))
    }

    func testDiscountCannotExceedSubtotalAndSkipsLateFees() throws {
        var inv = invoice([line(5_000)])
        try inv.setDiscount(.amount(Money(cents: 9_999)))
        XCTAssertEqual(inv.total, .zero)

        var late = invoice([line(10_000), InvoiceLineItem(description: "Late fee", amount: Money(cents: 500), isLateFee: true)])
        XCTAssertFalse(late.lines[1].taxable)
        try late.setTax(InvoiceTax(label: "Tax", rateMillipercent: 10_000))
        try late.setDiscount(.percent(10_000))
        XCTAssertEqual(late.totals.discount, Money(cents: 1_000))
        XCTAssertEqual(late.totals.tax, Money(cents: 900))
        XCTAssertEqual(late.total, Money(cents: 10_400))
    }

    func testPerLineTaxableToggle() throws {
        var inv = invoice([line(10_000), line(5_000)])
        try inv.setTax(InvoiceTax(label: "Tax", rateMillipercent: 10_000))
        try inv.setLineTaxable(id: inv.lines[1].id, false)
        XCTAssertEqual(inv.totals.tax, Money(cents: 1_000))
    }

    func testExemptInvoiceHasNoTax() throws {
        var inv = invoice([line(10_000)])
        try inv.setTax(InvoiceTax(label: "Sales tax", rateMillipercent: 8_000, exempt: true))
        XCTAssertEqual(inv.totals.tax, .zero)
        XCTAssertEqual(inv.total, Money(cents: 10_000))
        XCTAssertEqual(inv.tax?.lineLabel, "Sales tax (exempt)")
    }

    func testPaidInvoiceTaxCannotChange() throws {
        var inv = invoice([line(10_000)])
        try inv.record(ManualPayment(amount: Money(cents: 1_000), date: day, method: .cash))
        XCTAssertThrowsError(try inv.setTax(InvoiceTax(label: "Tax", rateMillipercent: 5_000)))
        XCTAssertThrowsError(try inv.setDiscount(.amount(Money(cents: 100))))
    }

    func testQuoteTotals() {
        var q = Quote(number: "Q-1", customerID: UUID(), address: "1 Main", season: "2026-27", terms: .seasonal(total: Money(dollars: 1_000)), createdAt: day)
        XCTAssertEqual(q.totals(for: Money(dollars: 1_000)).total, Money(dollars: 1_000))
        q.tax = InvoiceTax(label: "GST", rateMillipercent: 5_000)
        XCTAssertEqual(q.totals(for: Money(dollars: 1_000)).total, Money(dollars: 1_050))
    }

    // MARK: stamping and old files

    func testNewInvoicesAreStampedOnceWithCurrentTaxAndExemptClients() throws {
        var data = AppData()
        let payer = Customer(name: "Pat")
        var school = Customer(name: "School")
        school.taxExempt = true
        data.customers = [payer, school]
        data.profile.taxSettings = TaxSettings(enabled: true, label: "HST", rateMillipercent: 13_000, taxID: "123456789 RT0001")
        data.invoices = [
            Invoice(number: "INV-0001", customerID: payer.id, siteID: UUID(), issueDate: day, dueDate: day, lines: [line(10_000)]),
            Invoice(number: "INV-0002", customerID: school.id, siteID: UUID(), issueDate: day, dueDate: day, lines: [line(10_000)]),
        ]
        XCTAssertEqual(data.stampTaxOnNewInvoices(), 2)
        XCTAssertEqual(data.invoices[0].total, Money(cents: 11_300))
        XCTAssertEqual(data.invoices[0].tax?.taxID, "123456789 RT0001")
        XCTAssertEqual(data.invoices[1].total, Money(cents: 10_000))
        XCTAssertEqual(data.invoices[1].tax?.exempt, true)
        // Changing the settings later never rewrites an invoice already made.
        data.profile.taxSettings?.rateMillipercent = 15_000
        XCTAssertEqual(data.stampTaxOnNewInvoices(), 0)
        XCTAssertEqual(data.invoices[0].total, Money(cents: 11_300))
    }

    func testTaxOffStampsNoTax() {
        var data = AppData()
        data.invoices = [invoice([line(10_000)])]
        data.stampTaxOnNewInvoices()
        XCTAssertNil(data.invoices[0].tax)
        XCTAssertTrue(data.invoices[0].taxStamped)
        XCTAssertEqual(data.invoices[0].total, Money(cents: 10_000))
    }

    func testOldSavedInvoiceDecodesWithNoTaxAndIsNeverStamped() throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        var json = try JSONSerialization.jsonObject(with: enc.encode(invoice([line(10_000), line(2_500)]))) as! [String: Any]
        json["tax"] = nil; json["discount"] = nil; json["taxStamped"] = nil
        json["lines"] = (json["lines"] as! [[String: Any]]).map { var l = $0; l["taxable"] = nil; return l }
        let old = try dec.decode(Invoice.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.taxStamped)
        XCTAssertNil(old.tax)
        XCTAssertNil(old.discount)
        XCTAssertTrue(old.lines.allSatisfy(\.taxable))
        XCTAssertEqual(old.total, Money(cents: 12_500))

        var data = AppData()
        data.profile.taxSettings = TaxSettings(enabled: true, rateMillipercent: 8_000)
        data.invoices = [old]
        XCTAssertEqual(data.stampTaxOnNewInvoices(), 0)
        XCTAssertEqual(data.invoices[0].total, Money(cents: 12_500))
    }

    func testRoundTripKeepsTaxAndDiscount() throws {
        var inv = invoice([line(10_000)])
        try inv.setTax(InvoiceTax(label: "VAT", rateMillipercent: 20_000, pricesIncludeTax: true))
        try inv.setDiscount(.percent(12_500))
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(Invoice.self, from: enc.encode(inv))
        XCTAssertEqual(back, inv)
        XCTAssertEqual(back.total, Money(cents: 8_750))
    }

    func testOldCustomerAndProfileDecode() throws {
        let c = try JSONDecoder().decode(Customer.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Ann"}"#.utf8))
        XCTAssertFalse(c.taxExempt)
        let s = try JSONDecoder().decode(TaxSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(s, TaxSettings())
        let cur = try JSONDecoder().decode(CurrencySettings.self, from: Data("{}".utf8))
        XCTAssertEqual(cur.code, "USD")
        XCTAssertEqual(AppData().currency, .usd)
        XCTAssertNil(AppData().profile.taxSettings)
    }

    func testOnboardingSavesSuggestedTaxAndCurrency() throws {
        var data = AppData()
        var answers = OnboardingAnswers()
        answers.businessName = "Ridge Plow"
        var t = TaxSettings()
        t.adopt(try XCTUnwrap(TaxSuggestion.suggest(country: "CA", region: "ON")), force: true)
        t.enabled = true
        answers.taxSettings = t
        answers.currencySettings = CurrencySettings(code: "CAD", source: .suggested)
        try data.finishOnboarding(answers, now: day)
        XCTAssertEqual(data.taxSettings.rateMillipercent, 13_000)
        XCTAssertEqual(data.taxSettings.source, .suggested)
        XCTAssertEqual(data.currency.code, "CAD")
    }

    // MARK: percent text

    func testPercentParsingAndText() {
        XCTAssertEqual(TaxSettings.parsePercent("8.875"), 8_875)
        XCTAssertEqual(TaxSettings.parsePercent("14,975 %"), 14_975)
        XCTAssertEqual(TaxSettings.parsePercent("13"), 13_000)
        XCTAssertNil(TaxSettings.parsePercent("abc"))
        XCTAssertNil(TaxSettings.parsePercent("101"))
        XCTAssertNil(TaxSettings.parsePercent("-1"))
        XCTAssertEqual(TaxSettings.percentText(8_875), "8.875%")
        XCTAssertEqual(TaxSettings.percentText(13_000), "13%")
        XCTAssertEqual(TaxSettings.percentText(5_500), "5.5%")
    }

    // MARK: currency

    func testCurrencyFormatting() {
        XCTAssertEqual(Money(cents: 123_450).formatted(in: .usd), "$1,234.50")
        XCTAssertEqual(Money(cents: 1_250).formatted(currencyCode: "GBP"), "£12.50")
        XCTAssertEqual(Money(cents: -500).formatted(currencyCode: "EUR"), "-€5.00")
        XCTAssertEqual(Money(cents: 1_500).formatted(currencyCode: "JPY"), "¥1,500")
        XCTAssertEqual(Money(cents: 123_450).formatted(currencyCode: "SEK"), "kr 1,234.50")
        XCTAssertEqual(Money(cents: 99).formatted(currencyCode: "CAD"), "$0.99")
        XCTAssertEqual(Money(cents: 100).formatted(currencyCode: "XYZ"), "XYZ 1.00")
        XCTAssertEqual(Money(cents: 100).formatted(currencyCode: "nope"), "$1.00")
        XCTAssertEqual(Currency.forCode("jpy")?.plainAmount(1_500), "1500")
        XCTAssertEqual(Currency.usd.plainAmount(-1_005), "-10.05")
        XCTAssertEqual(Currency.usd.parseAmount("$1,234.50"), 123_450)
        XCTAssertEqual(Currency.usd.parseAmount("12,5"), 1_250)
        XCTAssertEqual(Currency.usd.parseAmount("150"), 15_000)
        XCTAssertEqual(Currency.forCode("JPY")?.parseAmount("1500"), 1_500)
        XCTAssertNil(Currency.usd.parseAmount("-3"))
        XCTAssertNil(Currency.usd.parseAmount("abc"))
        XCTAssertEqual(Currency.forCode("INR")?.pdfSafe.symbol, "INR")
        XCTAssertEqual(Currency.forCode("GBP")?.pdfSafe.symbol, "£")
    }

    func testProcessWideCurrencyDefaultsToDollars() {
        XCTAssertEqual(Currency.current, .usd)
        XCTAssertEqual(Money(cents: 123_450).formatted, "$1,234.50")
        Currency.current = Currency.forCode("GBP")!
        defer { Currency.current = .usd }
        XCTAssertEqual(Money(cents: 123_450).formatted, "£1,234.50")
    }

    func testPDFShowsTaxRowsAndPoundSign() throws {
        var data = AppData()
        let c = Customer(name: "Ann")
        let site = Site(customerID: c.id, address: "1 High St")
        data.customers = [c]; data.sites = [site]
        data.profile.currencySettings = CurrencySettings(code: "GBP")
        data.profile.taxSettings = TaxSettings(enabled: true, label: "VAT", rateMillipercent: 20_000, pricesIncludeTax: true, taxID: "GB123")
        data.invoices = [Invoice(number: "INV-0001", customerID: c.id, siteID: site.id, issueDate: day, dueDate: day, lines: [line(12_000)])]
        data.stampTaxOnNewInvoices()
        let pdf = try XCTUnwrap(data.invoicePDF(number: "INV-0001"))
        let text = String(decoding: pdf.data, as: UTF8.self)
        XCTAssertTrue(text.contains("Subtotal"))
        XCTAssertTrue(text.contains("VAT \\(20%, included\\)"))
        XCTAssertTrue(text.contains("\\243120.00"))     // £120.00 in the PDF's WinAnsi encoding
        XCTAssertTrue(text.contains("VAT no. GB123"))
    }

    // MARK: suggestions

    func testUSSuggestions() throws {
        let ny = try XCTUnwrap(TaxSuggestion.suggest(country: "US", region: "NY"))
        XCTAssertEqual(ny.rateMillipercent, 4_000)
        XCTAssertEqual(ny.place, "US-NY")
        XCTAssertEqual(ny.currencyCode, "USD")
        XCTAssertFalse(ny.pricesIncludeTax)
        XCTAssertEqual(TaxSuggestion.suggest(country: "us", region: "New York")?.place, "US-NY")
        XCTAssertEqual(TaxSuggestion.suggest(country: "US", region: "CA")?.rateMillipercent, 7_250)
        XCTAssertEqual(TaxSuggestion.suggest(country: "US", region: "MN")?.rateText, "6.875%")
        XCTAssertEqual(TaxSuggestion.suggest(country: "US", region: "OR")?.rateMillipercent, 0)
        XCTAssertEqual(TaxSuggestion.suggest(country: "USA", region: nil)?.rateMillipercent, 0)
        XCTAssertEqual(TaxSuggestion.usStates.count, 51)
    }

    func testCanadaSuggestions() throws {
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "ON")?.label, "HST")
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "ON")?.rateMillipercent, 13_000)
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "Nova Scotia")?.rateMillipercent, 14_000)
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "QC")?.rateText, "14.975%")
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "AB")?.rateMillipercent, 5_000)
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: "BC")?.label, "GST")
        XCTAssertEqual(TaxSuggestion.suggest(country: "CA", region: nil)?.currencyCode, "CAD")
        XCTAssertEqual(TaxSuggestion.caProvinces.count, 13)
    }

    func testVATSuggestionsAndCurrencies() throws {
        let uk = try XCTUnwrap(TaxSuggestion.suggest(country: "GB"))
        XCTAssertEqual(uk.label, "VAT"); XCTAssertEqual(uk.rateMillipercent, 20_000); XCTAssertEqual(uk.currencyCode, "GBP")
        XCTAssertTrue(uk.pricesIncludeTax)
        XCTAssertEqual(TaxSuggestion.suggest(country: "UK")?.place, "GB")
        XCTAssertEqual(TaxSuggestion.suggest(country: "DE")?.rateMillipercent, 19_000)
        XCTAssertEqual(TaxSuggestion.suggest(country: "IE")?.currencyCode, "EUR")
        XCTAssertEqual(TaxSuggestion.suggest(country: "FI")?.rateText, "25.5%")
        XCTAssertEqual(TaxSuggestion.suggest(country: "AU")?.label, "GST")
        XCTAssertEqual(TaxSuggestion.suggest(country: "NZ")?.rateMillipercent, 15_000)
        XCTAssertEqual(TaxSuggestion.suggest(country: "Japan")?.currencyCode, "JPY")
        XCTAssertNil(TaxSuggestion.suggest(country: "ZZ"))
        XCTAssertNil(TaxSuggestion.suggest(country: nil))
        XCTAssertEqual(TaxSuggestion.currencyCode(forCountry: "HK"), "HKD")
        XCTAssertEqual(TaxSuggestion.currencyCode(forCountry: "CA"), "CAD")
        // Every currency in the table can be formatted.
        for row in TaxSuggestion.countries.values { XCTAssertNotNil(Currency.forCode(row.currency)) }
    }

    func testSuggestionNeverReplacesAManualRate() throws {
        let on = try XCTUnwrap(TaxSuggestion.suggest(country: "CA", region: "ON"))
        var manual = TaxSettings(enabled: true, label: "Sales tax", rateMillipercent: 7_000, source: .manual)
        XCTAssertFalse(manual.adopt(on))
        XCTAssertEqual(manual.rateMillipercent, 7_000)
        XCTAssertTrue(manual.adopt(on, force: true))
        XCTAssertEqual(manual.rateMillipercent, 13_000)
        XCTAssertEqual(manual.source, .suggested)
        XCTAssertEqual(manual.suggestedFor, "CA-ON")
        XCTAssertEqual(manual.tableVersion, TaxSuggestion.tableVersion)
        XCTAssertTrue(manual.enabled)
    }
}
