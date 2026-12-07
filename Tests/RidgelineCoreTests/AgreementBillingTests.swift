import XCTest
@testable import RidgelineCore

/// Multi-line agreements: billing math per storm, second passes, caps, materials, property prices, installments,
/// deposits, optional items, tax and card fees.
final class AgreementBillingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)     // Dec 2026
    private let day: TimeInterval = 86_400
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    private func v(_ storm: String, depth: Double = 4, hours: Double = 1, at offset: Double = 0, materials: Money = .zero,
                   entries: [VisitMaterialEntry] = [], services: [String] = [], gaps: [String] = [], status: VisitStatus = .completed) -> Visit {
        Visit(stormID: storm, date: t0 + offset, status: status, snowDepthInches: depth, hours: hours, materials: materials,
              materialEntries: entries, servicesDone: services, proofGaps: gaps)
    }
    private func total(_ r: BillingResult) -> Money { r.lines.reduce(.zero) { $0 + $1.amount } }

    // MARK: storm lines

    func testPerInchTiersPickTheDeepestTierReached() {
        let tiers = [DepthTier(minInches: 2, rate: Money(dollars: 60)), DepthTier(minInches: 6, rate: Money(dollars: 90)),
                     DepthTier(minInches: 12, rate: Money(dollars: 150))]
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perInch, title: "Plowing", tiers: tiers)], secondPass: .included)
        let r = AgreementBilling.bill(terms, visits: [v("A", depth: 3), v("B", depth: 6, at: day), v("C", depth: 14, at: 2 * day)])
        XCTAssertEqual(r.lines.map(\.amount), [Money(dollars: 60), Money(dollars: 90), Money(dollars: 150)])
        XCTAssertTrue(r.lines.allSatisfy { $0.kind == .storm })
        // Under the first tier: nothing billed, flagged for the office.
        let low = AgreementBilling.bill(terms, visits: [v("D", depth: 1)])
        XCTAssertTrue(low.lines.isEmpty)
        XCTAssertEqual(low.flags.map(\.kind), [.belowTrigger])
    }

    func testSecondPassRules() {
        let push = AgreementLine(kind: .perPush, title: "Plowing", amount: Money(dollars: 50))
        let storm = [v("A", at: 0), v("A", at: 3600), v("A", at: 7200)]       // two return trips
        let extra = AgreementBilling.bill(AgreementTerms(lines: [push], secondPass: .extraPush), visits: storm)
        XCTAssertEqual(total(extra), Money(dollars: 150))
        XCTAssertEqual(extra.lines.map(\.kind), [.storm, .secondPass])
        XCTAssertEqual(extra.pushesUsed, 3)
        let included = AgreementBilling.bill(AgreementTerms(lines: [push], secondPass: .included), visits: storm)
        XCTAssertEqual(total(included), Money(dollars: 50))
        XCTAssertEqual(included.pushesUsed, 1)
        let pct = AgreementBilling.bill(AgreementTerms(lines: [push], secondPass: .percent(50)), visits: storm)
        XCTAssertEqual(total(pct), Money(dollars: 100))                           // 50 + 2 x 25
        XCTAssertEqual(pct.lines.last?.kind, .secondPass)
        XCTAssertTrue(extra.flags.contains { $0.kind == .secondPass })
        // Per-inch return trips follow the same rule at the tier's rate.
        let inch = AgreementLine(kind: .perInch, tiers: [DepthTier(minInches: 1, rate: Money(dollars: 80))])
        XCTAssertEqual(total(AgreementBilling.bill(AgreementTerms(lines: [inch], secondPass: .percent(25)), visits: storm)), Money(dollars: 120))
    }

    func testIncludedPushesCountAcrossTheSeason() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(dollars: 900)),
                                           AgreementLine(kind: .perPush, amount: Money(dollars: 85), includedPushes: 2)])
        // Already used 1 push earlier; this storm has 2 visits (1 push + 1 return trip as a push): 1 free, 1 billed.
        let r = AgreementBilling.bill(terms, visits: [v("B"), v("B", at: 3600)], context: AgreementBillingContext(alreadyUsedPushes: 1))
        XCTAssertEqual(total(r), Money(dollars: 85))
        XCTAssertEqual(r.pushesUsed, 3)
        XCTAssertFalse(r.lines.contains { $0.description.contains("Seasonal") })   // the seasonal price is on the schedule, never per storm
    }

    func testTriggerSkipsSnowChargesButNotOtherWork() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 70)),
                                           AgreementLine(kind: .hourly, amount: Money(dollars: 60))], triggerInches: 2)
        let r = AgreementBilling.bill(terms, visits: [v("A", depth: 1.5, hours: 0.5)])
        XCTAssertEqual(r.lines.map(\.kind), [.hourly])
        XCTAssertEqual(total(r), Money(dollars: 30))
        XCTAssertEqual(r.flags.first?.kind, .belowTrigger)
        // No depth recorded: billed, but flagged.
        let none = AgreementBilling.bill(terms, visits: [v("B", depth: 0, hours: 0)])
        XCTAssertEqual(total(none), Money(dollars: 70))
        XCTAssertTrue(none.flags.contains { $0.kind == .noDepth })
    }

    func testSeasonalCapStopsChargesAndFlagsTheStorm() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 100))], seasonalCap: Money(dollars: 250))
        let r = AgreementBilling.bill(terms, visits: [v("A"), v("B", at: day), v("C", at: 2 * day), v("D", at: 3 * day)])
        XCTAssertEqual(r.lines.map(\.amount), [Money(dollars: 100), Money(dollars: 100), Money(dollars: 50)])
        XCTAssertTrue(r.lines[2].description.hasSuffix("(seasonal cap reached)"))
        XCTAssertTrue(r.capReached)
        XCTAssertEqual(r.flags.filter { $0.kind == .capReached }.map(\.stormID), ["C", "D"])
        // What was billed before counts.
        let later = AgreementBilling.bill(terms, visits: [v("E")], context: AgreementBillingContext(billedTowardCap: Money(dollars: 250)))
        XCTAssertTrue(later.lines.isEmpty)
        XCTAssertTrue(later.capReached)
    }

    func testMaterialsAreOutsideTheCapUnlessIncluded() {
        let salt = AgreementLine(kind: .materials, title: "Salt", amount: Money(cents: 25), materialType: .rockSalt, materialUnit: .pounds)
        let lines = [AgreementLine(kind: .perEvent, amount: Money(dollars: 100)), salt]
        let visits = [v("A", entries: [VisitMaterialEntry(type: .rockSalt, quantity: 200, unit: .pounds)])]
        let outside = AgreementBilling.bill(AgreementTerms(lines: lines, seasonalCap: Money(dollars: 100)), visits: visits)
        XCTAssertEqual(total(outside), Money(dollars: 150))
        let inside = AgreementBilling.bill(AgreementTerms(lines: lines, seasonalCap: Money(dollars: 100), capIncludesMaterials: true), visits: visits)
        XCTAssertEqual(total(inside), Money(dollars: 100))
    }

    func testMaterialsPerUnitPerVisitAndCostPlus() {
        let entries = [VisitMaterialEntry(type: .rockSalt, quantity: 150, unit: .pounds), VisitMaterialEntry(type: .liquidBrine, quantity: 10, unit: .gallons)]
        let visits = [v("A", materials: Money(dollars: 40), entries: entries), v("A", at: 3600, materials: Money(dollars: 20), entries: [VisitMaterialEntry(type: .rockSalt, quantity: 50, unit: .pounds)])]
        let perUnit = AgreementLine(kind: .materials, amount: Money(cents: 30), materialType: .rockSalt, materialUnit: .pounds)
        let perVisit = AgreementLine(kind: .materials, amount: Money(dollars: 35), materialType: .rockSalt, materialPricing: .perVisit)
        let brine = AgreementLine(kind: .materials, amount: Money(cents: 150), materialType: .liquidBrine, materialUnit: .gallons)
        let costPlus = AgreementLine(kind: .materials, materialPricing: .costPlus, markupPercent: 25)
        XCTAssertEqual(total(AgreementBilling.bill(AgreementTerms(lines: [perUnit]), visits: visits)), Money(dollars: 60))     // 200 lb x 0.30
        XCTAssertEqual(total(AgreementBilling.bill(AgreementTerms(lines: [perVisit]), visits: visits)), Money(dollars: 70))    // 2 visits
        XCTAssertEqual(total(AgreementBilling.bill(AgreementTerms(lines: [brine]), visits: visits)), Money(dollars: 15))       // 10 gal
        XCTAssertEqual(total(AgreementBilling.bill(AgreementTerms(lines: [costPlus]), visits: visits)), Money(dollars: 75))    // 60 x 1.25
        XCTAssertTrue(AgreementBilling.bill(AgreementTerms(lines: [perUnit]), visits: visits).lines.allSatisfy { $0.kind == .materials })
    }

    func testPropertyServicesUseThePropertysPrices() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .propertyServices, title: "Services")])
        let ctx = AgreementBillingContext(servicePrices: ["walkway shoveling": Money(dollars: 25), "salting": Money(dollars: 40)])
        let r = AgreementBilling.bill(terms, visits: [v("A", services: ["Walkway shoveling", "Roof rake"]), v("A", at: 3600, services: ["walkway shoveling", "Salting"])], context: ctx)
        XCTAssertEqual(r.lines.map(\.amount), [Money(dollars: 50), Money(dollars: 40)])        // 2 x 25, roof rake has no price
        XCTAssertEqual(r.lines.first?.description, "Walkway shoveling x 2, storm A")
        XCTAssertTrue(r.lines.allSatisfy { $0.kind == .services })
    }

    func testPriceListAppliesPropertyOverrides() {
        var d = AppData()
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Main St")
        d.customers = [c]; d.sites = [s]
        let base = d.priceList(forSite: nil)
        let map = d.servicePriceMap(forSite: s.id)
        XCTAssertEqual(d.priceList(forSite: s.id).count, base.count)
        XCTAssertEqual(map.count, base.count)
        for p in base { XCTAssertEqual(map[p.name.lowercased()], p.price) }
    }

    func testMissingProofIsFlagged() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 60))])
        let r = AgreementBilling.bill(terms, visits: [v("A", gaps: ["No after photo"])])
        XCTAssertTrue(r.flags.contains { $0.kind == .missingProof && $0.detail.contains("No after photo") })
    }

    func testSkippedVisitsAreNeverBilled() {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 60))])
        let r = AgreementBilling.bill(terms, visits: [v("A", status: .skipped(reason: "Blocked"))])
        XCTAssertTrue(r.lines.isEmpty)
        XCTAssertEqual(r.skippedVisitCount, 1)
    }

    // MARK: optional items, deposits, installments

    func testOptionalItemsCountOnlyWhenTicked() {
        let roof = AgreementLine(kind: .extra, title: "Roof rake", amount: Money(dollars: 150), isOptional: true, isSelected: false)
        let walk = AgreementLine(kind: .extra, title: "Walk salting", amount: Money(dollars: 20), perStorm: true, isOptional: true, isSelected: false)
        var a = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(dollars: 1200)), roof, walk])
        XCTAssertEqual(a.committedTotal, Money(dollars: 1200))
        XCTAssertTrue(AgreementBilling.bill(a, visits: [v("A")]).lines.isEmpty)
        a.applySelection([roof.id, walk.id, UUID()], start: t0, calendar: utc)
        XCTAssertEqual(a.committedTotal, Money(dollars: 1350))
        XCTAssertEqual(total(AgreementBilling.bill(a, visits: [v("A")])), Money(dollars: 20))   // the per-storm extra
        a.applySelection([], start: t0, calendar: utc)
        XCTAssertEqual(a.committedTotal, Money(dollars: 1200))
    }

    func testDepositsFixedAndPercent() {
        XCTAssertEqual(AgreementDeposit.fixed(Money(dollars: 200)).amount(of: Money(dollars: 1000)), Money(dollars: 200))
        XCTAssertEqual(AgreementDeposit.fixed(Money(dollars: 2000)).amount(of: Money(dollars: 1000)), Money(dollars: 1000))  // never more than the total
        XCTAssertEqual(AgreementDeposit.percent(25).amount(of: Money(dollars: 1000)), Money(dollars: 250))
        XCTAssertEqual(AgreementDeposit.percent(33).amount(of: Money(cents: 100_001)), Money(cents: 33_000))
        let e = try! JSONEncoder().encode(AgreementDeposit.percent(25))
        XCTAssertEqual(try JSONDecoder().decode(AgreementDeposit.self, from: e), .percent(25))
    }

    func testSeasonalInstallmentsAddUpToTheCent() {
        var a = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(cents: 100_000))], deposit: .percent(25),
                               installmentCount: 3, firstInstallmentDue: t0 + 30 * day)
        a.rebuildSchedule(start: t0, calendar: utc)
        XCTAssertEqual(a.schedule.map(\.label), ["Deposit", "Installment 1 of 3", "Installment 2 of 3", "Installment 3 of 3"])
        XCTAssertEqual(a.schedule.map(\.amount.cents), [25_000, 25_000, 25_000, 25_000])
        XCTAssertEqual(a.schedule[0].dueDate, t0)
        XCTAssertEqual(a.schedule[1].dueDate, t0 + 30 * day)
        XCTAssertTrue(a.schedule[2].dueDate > a.schedule[1].dueDate)
        // An odd total puts the remainder on the last payment; ids survive a rebuild.
        let ids = a.schedule.map(\.id)
        a.lines[0].amount = Money(cents: 100_001)
        a.rebuildSchedule(start: t0, calendar: utc)
        XCTAssertEqual(a.schedule.reduce(0) { $0 + $1.amount.cents }, 100_001)
        XCTAssertEqual(a.schedule.map(\.id), ids)
        // One payment: "Season payment".
        var one = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(dollars: 900))])
        one.rebuildSchedule(start: t0, calendar: utc)
        XCTAssertEqual(one.schedule.map(\.label), ["Season payment"])
    }

    func testInstallmentsBecomeDraftInvoicesOnceWhenDue() throws {
        var d = AppData()
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Main St")
        d.customers = [c]; d.sites = [s]
        var a = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(dollars: 1200))], deposit: .fixed(Money(dollars: 300)),
                               installmentCount: 3, firstInstallmentDue: t0 + 31 * day)
        a.rebuildSchedule(start: t0, calendar: utc)
        let contract = SnowContract(siteID: s.id, season: "2026-27", terms: a.primaryTerms, agreement: a)
        d.contracts = [contract]
        let first = d.billDueInstallments(now: t0, calendar: utc)
        XCTAssertEqual(first.map(\.total), [Money(dollars: 300)])
        XCTAssertEqual(first.first?.lines.first?.kind, .deposit)
        XCTAssertEqual(first.first?.agreementRef?.contractID, contract.id)
        XCTAssertTrue(d.billDueInstallments(now: t0, calendar: utc).isEmpty)              // once
        // A week before the first installment it is drafted too.
        let next = d.billDueInstallments(now: t0 + 25 * day, calendar: utc)
        XCTAssertEqual(next.map(\.total), [Money(dollars: 300)])
        XCTAssertEqual(next.first?.lines.first?.kind, .installment)
        let status = d.installmentStatus(contract, now: t0 + 25 * day)
        XCTAssertEqual(status.filter { $0.invoice != nil }.count, 2)
        XCTAssertEqual(status.count, 4)
    }

    func testCapProgressCountsBilledStormCharges() {
        var d = AppData()
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Main St")
        d.customers = [c]; d.sites = [s]
        let a = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 100))], seasonalCap: Money(dollars: 150))
        let contract = SnowContract(siteID: s.id, season: "2026-27", terms: a.primaryTerms, agreement: a)
        d.contracts = [contract]
        var inv = Invoice(number: "INV-1", customerID: c.id, siteID: s.id, issueDate: t0, dueDate: t0 + 14 * day,
                          lines: [InvoiceLineItem(description: "Storm A", amount: Money(dollars: 100), stormID: "A", kind: .storm),
                                  InvoiceLineItem(description: "Deposit", amount: Money(dollars: 500), kind: .deposit)])
        inv.agreementRef = InvoiceAgreementRef(contractID: contract.id)
        d.invoices = [inv]
        let p = d.capProgress(contract)
        XCTAssertEqual(p?.used, Money(dollars: 100))
        XCTAssertEqual(p?.reached, false)
        let r = d.contractStormBilling(contract, stormID: "B")
        XCTAssertEqual(r.lines.map(\.amount), [])            // no visits for B yet
    }

    // MARK: tax, card fee, online payments

    func testTaxOnAnAgreementInvoiceSkipsUntaxedLines() throws {
        let terms = AgreementTerms(lines: [AgreementLine(kind: .perEvent, amount: Money(dollars: 100)),
                                           AgreementLine(kind: .materials, amount: Money(dollars: 50), materialPricing: .perVisit, taxable: false)])
        let r = AgreementBilling.bill(terms, visits: [v("A", entries: [VisitMaterialEntry(type: .rockSalt, quantity: 10, unit: .pounds)])])
        var inv = Invoice.fromBilling(r, number: "INV-1", customerID: UUID(), siteID: UUID(), issueDate: t0)
        try inv.setTax(InvoiceTax(label: "Tax", rateMillipercent: 10_000))
        XCTAssertEqual(inv.total, Money(dollars: 160))        // 10% on the $100 only
    }

    func testCardFeeMathAndStateRules() {
        XCTAssertEqual(CardFeeRules.fee(on: Money(dollars: 100), millipercent: 3000), Money(dollars: 3))
        XCTAssertEqual(CardFeeRules.fee(on: Money(cents: 12_345), millipercent: 2900), Money(cents: 358))
        XCTAssertEqual(CardFeeRules.fee(on: Money(dollars: 100), millipercent: 5000), Money(dollars: 3))       // capped at 3%
        XCTAssertEqual(CardFeeRules.allowedMillipercent(state: "CT"), 0)
        XCTAssertEqual(CardFeeRules.allowedMillipercent(state: "ma"), 0)
        XCTAssertEqual(CardFeeRules.allowedMillipercent(state: "CO"), 2000)
        XCTAssertEqual(CardFeeRules.allowedMillipercent(state: "MN"), 3000)
        var s = OnlinePaymentSettings()
        s.passCardFee = true; s.cardFeeMillipercent = 2900
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "MN"), 0)     // no business state yet: no fee
        s.businessState = "MN"
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "MN"), 2900)
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "CO"), 2000)
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "CT"), 0)
        s.businessState = "MA"
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "NH"), 0)
        s.passCardFee = false; s.businessState = "MN"
        XCTAssertEqual(CardFeeRules.effectiveMillipercent(s, propertyState: "MN"), 0)
        XCTAssertEqual(CardFeeRules.stateCode(fromAddress: "14 Elm Ave, Minneapolis, MN 55401"), "MN")
        XCTAssertTrue(CardFeeRules.warning(state: "NY").hasPrefix("NY requires the total card price"))
        XCTAssertTrue(CardFeeRules.warning(state: "CT").hasPrefix("Card fees are not allowed in CT"))
    }

    func testOnlinePaymentAddsTheFeeLineOnceAndIsIdempotent() throws {
        var inv = Invoice(number: "INV-9", customerID: UUID(), siteID: UUID(), issueDate: t0, dueDate: t0 + 14 * day,
                          lines: [InvoiceLineItem(description: "Storm A", amount: Money(dollars: 100))])
        XCTAssertTrue(try inv.recordOnlinePayment(amount: Money(dollars: 100), fee: Money(dollars: 3), feeLabel: "Card processing fee (3%)", externalID: "pi_1", date: t0))
        XCTAssertFalse(try inv.recordOnlinePayment(amount: Money(dollars: 100), fee: Money(dollars: 3), feeLabel: "Card processing fee (3%)", externalID: "pi_1", date: t0))
        XCTAssertEqual(inv.lines.filter(\.isCardFee).count, 1)
        XCTAssertEqual(inv.total, Money(dollars: 103))
        XCTAssertEqual(inv.balance, .zero)
        XCTAssertEqual(inv.payments.count, 1)
        XCTAssertNotNil(inv.sentAt)
    }

    func testStripeEventsRecordPaymentsAndSavedCards() {
        var d = AppData()
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Main St, Duluth, MN")
        d.customers = [c]; d.sites = [s]
        var inv = Invoice(number: "INV-3", customerID: c.id, siteID: s.id, issueDate: t0, dueDate: t0 + 14 * day,
                          lines: [InvoiceLineItem(description: "Storm A", amount: Money(dollars: 100))])
        inv.payToken = "PayToken0000000000000001"
        try? inv.markSent(at: t0)
        d.invoices = [inv]
        let paid = StripePaymentEvent(seq: 1, kind: "paid", at: "2026-12-07T12:00:00.000Z", token: inv.payToken, number: "INV-3",
                                      amountMinor: 10_000, feeMinor: 300, paymentIntent: "pi_1")
        XCTAssertNotNil(d.applyStripeEvent(paid, now: t0))
        XCTAssertNil(d.applyStripeEvent(paid, now: t0))                         // pulled twice: once
        XCTAssertEqual(d.invoices[0].balance, .zero)
        XCTAssertEqual(d.invoices[0].lines.last?.description, CardFeeRules.label(millipercent: 3000))
        let ref = c.id.uuidString.lowercased()
        _ = d.applyStripeEvent(StripePaymentEvent(seq: 2, kind: "card_saved", at: "2026-12-07T12:00:00.000Z", customerRef: ref, card: "Visa ending 4242"), now: t0)
        XCTAssertEqual(d.onlinePayments.savedCards[ref], "Visa ending 4242")
        // Paid invoices are published as closed so the server forgets them.
        XCTAssertEqual(d.stripeInvoiceWires(now: t0, calendar: utc).first?.status, "paid")
    }

    func testAutoChargeRetryDays() {
        XCTAssertEqual(AutoChargeRetry.dayOffsets, [0, 3, 7])
        XCTAssertEqual(AutoChargeRetry.attemptDate(0, due: t0, calendar: utc), t0)
        XCTAssertEqual(AutoChargeRetry.attemptDate(1, due: t0, calendar: utc), t0 + 3 * day)
        XCTAssertEqual(AutoChargeRetry.attemptDate(2, due: t0, calendar: utc), t0 + 7 * day)
        XCTAssertNil(AutoChargeRetry.attemptDate(3, due: t0, calendar: utc))
    }

    // MARK: older data

    func testOldQuotesAndContractsLoadAndConvert() throws {
        let q = Quote(number: "Q-1", customerID: UUID(), address: "5 Pine", season: "2026-27",
                      terms: .hybrid(seasonalBase: Money(dollars: 900), includedPushes: 8, overagePerPush: Money(dollars: 85)), createdAt: t0)
        // Encode, then remove every new key, as an older app would have saved it.
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(q)) as! [String: Any]
        for k in ["agreement", "publicToken", "publishedDocument", "publishedAt", "signature", "declinedReason"] { obj.removeValue(forKey: k) }
        let old = try JSONDecoder().decode(Quote.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertNil(old.agreement)
        XCTAssertEqual(old.terms, q.terms)
        let a = old.effectiveAgreement
        XCTAssertEqual(a.lines.map(\.kind), [.seasonal, .perPush])
        XCTAssertEqual(a.lines[1].includedPushes, 8)
        XCTAssertEqual(a.primaryTerms, q.terms)
        for terms: ContractTerms in [.perPush(rate: Money(dollars: 55)), .seasonal(total: Money(dollars: 1400)),
                                     .perInch(tiers: [DepthTier(minInches: 2, rate: Money(dollars: 60))])] {
            XCTAssertEqual(AgreementTerms(legacy: terms).primaryTerms, terms)
        }
        // A legacy contract bills exactly like before.
        var d = AppData()
        let c = Customer(name: "Pat")
        let s = Site(customerID: c.id, address: "1 Main St")
        d.customers = [c]; d.sites = [s]
        let contract = SnowContract(siteID: s.id, season: "2026-27", terms: .perPush(rate: Money(dollars: 55)))
        XCTAssertNil(contract.agreement)
        let legacy = contract.bill(visits: [v("A"), v("A", at: 3600)])
        let before = SnowBilling.bill(terms: contract.terms, visits: [v("A"), v("A", at: 3600)], includeSeasonalBase: false)
        XCTAssertEqual(legacy.lines, before.lines)
        // Unknown line kinds from a newer app become extras instead of failing.
        let json = #"{"id":"AAAAAAAA-0000-0000-0000-000000000001","kind":"futureKind","title":"X","amount":{"cents":500}}"#
        XCTAssertEqual(try JSONDecoder().decode(AgreementLine.self, from: Data(json.utf8)).kind, .extra)
    }

    func testAgreementRoundTripsThroughJSON() throws {
        var a = AgreementTerms(lines: [AgreementLine(kind: .seasonal, amount: Money(dollars: 1000)),
                                       AgreementLine(kind: .perInch, tiers: [DepthTier(minInches: 2, rate: Money(dollars: 60))]),
                                       AgreementLine(kind: .extra, title: "Roof", amount: Money(dollars: 150), isOptional: true, isSelected: false)],
                               secondPass: .percent(50), triggerInches: 2, seasonalCap: Money(dollars: 3000), deposit: .percent(20),
                               installmentCount: 4, firstInstallmentDue: t0)
        a.rebuildSchedule(start: t0, calendar: utc)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let dd = JSONDecoder(); dd.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dd.decode(AgreementTerms.self, from: e.encode(a)), a)
        XCTAssertTrue(a.problems.isEmpty)
        XCTAssertFalse(AgreementTerms().problems.isEmpty)
    }
}
