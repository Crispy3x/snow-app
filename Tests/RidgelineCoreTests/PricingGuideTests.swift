import XCTest
@testable import RidgelineCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class PricingGuideTests: XCTestCase {
    private let guide = PricingGuide.bundled

    // MARK: the bundled data

    func testBundledGuideHasNoProblems() {
        XCTAssertEqual(guide.problems(), [])
        XCTAssertEqual(guide.schema, PricingGuide.supportedSchema)
        XCTAssertEqual(guide.lastReviewedText, "December 2026")
    }

    func testEveryStateAndDCIsThereOnce() {
        XCTAssertEqual(guide.regions.count, 51)
        XCTAssertEqual(Set(guide.regions.map(\.code)).count, 51)
        XCTAssertEqual(guide.region("CA")?.rpp, 110.7)       // BEA 2024 highest
        XCTAssertEqual(guide.region("AR")?.rpp, 86.9)        // BEA 2024 lowest
    }

    func testBothSectionsAndTheRequiredServicesAreCovered() {
        let ids = Set(guide.items.map(\.id))
        for id in ["snow.drive.1car", "snow.drive.2car", "snow.drive.large", "snow.inch.extra", "snow.season.2car", "snow.walk.visit",
                   "snow.salt.res", "snow.salt.ton", "snow.hr.pickup", "snow.hr.skid", "snow.hr.loader", "snow.lot.small", "snow.hr.dump",
                   "snow.minimum", "lawn.mow.quarter", "lawn.mow.half", "lawn.mow.acre", "lawn.mulch.installed", "lawn.clean.spring",
                   "lawn.clean.fall", "lawn.leaf.quarter", "lawn.aerate.quarter", "lawn.overseed.quarter", "lawn.fert.program",
                   "lawn.hedge.hour", "lawn.crew.hour", "lawn.gutter.one"] {
            XCTAssertTrue(ids.contains(id), id)
        }
        XCTAssertFalse(guide.groups(in: .snow).isEmpty)
        XCTAssertFalse(guide.groups(in: .landscaping).isEmpty)
    }

    func testGroupsKeepTheDataOrder() {
        let snow = guide.groups(in: .snow).map(\.group)
        XCTAssertEqual(snow.first, "Driveways")
        XCTAssertEqual(Set(snow).count, snow.count)
        XCTAssertEqual(guide.groups(in: .snow).first?.items.first?.id, "snow.drive.1car")
    }

    func testEveryLessonCitesASource() {
        XCTAssertGreaterThanOrEqual(guide.lessons.count, 6)
        for l in guide.lessons {
            XCTAssertFalse(l.sourceIDs.isEmpty, l.id)
            XCTAssertFalse(guide.sources(for: l.sourceIDs).isEmpty, l.id)
        }
        for id in ["models", "triggers", "minimums", "commercial", "margin", "raising", "liability"] { XCTAssertNotNil(guide.lesson(id), id) }
    }

    // MARK: lookups

    func testRegionLookupTakesCodesNamesAndTaxPlaces() {
        XCTAssertEqual(guide.region("mn")?.code, "MN")
        XCTAssertEqual(guide.region("US-NY")?.code, "NY")
        XCTAssertEqual(guide.region(" Minnesota ")?.code, "MN")
        XCTAssertNil(guide.region("ON"))
        XCTAssertNil(guide.region(""))
        XCTAssertNil(guide.region(nil))
    }

    func testSearchNeedsEveryWord() {
        XCTAssertTrue(guide.search("driveway").allSatisfy { $0.section == .snow })
        XCTAssertEqual(guide.search("driveway long").map(\.id), ["snow.drive.large", "snow.season.large"])
        XCTAssertEqual(guide.search("mulch").map(\.id), ["lawn.mulch.installed", "lawn.mulch.labor"])
        XCTAssertEqual(guide.search("", section: .landscaping).count, guide.items.filter { $0.section == .landscaping }.count)
        XCTAssertTrue(guide.search("zzzz").isEmpty)
    }

    func testServiceNamesFindTheirPrice() {
        XCTAssertEqual(guide.bestMatch(forService: "Driveway push")?.section, .snow)
        XCTAssertEqual(guide.bestMatch(forService: "Driveway push")?.unit, .push)
        XCTAssertEqual(guide.bestMatch(forService: "Lawn mow")?.id, "lawn.mow.quarter")
        XCTAssertEqual(guide.bestMatch(forService: "Fall cleanup")?.id, "lawn.clean.fall")
        XCTAssertEqual(guide.bestMatch(forService: "Salting")?.section, .snow)
        XCTAssertEqual(guide.bestMatch(forService: "Sidewalk shovel")?.id, "snow.walk.visit")
        XCTAssertNil(guide.bestMatch(forService: "Pool opening"))
        XCTAssertNil(guide.bestMatch(forService: ""))
    }

    // MARK: regional adjustment

    func testMultiplierFollowsRPPWithinLimits() {
        XCTAssertEqual(PGRegional.multiplier(rpp: 100), 1, accuracy: 0.0001)
        XCTAssertEqual(PGRegional.multiplier(rpp: 108.8), 1.088, accuracy: 0.0001)
        XCTAssertEqual(PGRegional.multiplier(rpp: 60), 0.85, accuracy: 0.0001)
        XCTAssertEqual(PGRegional.multiplier(rpp: 140), 1.15, accuracy: 0.0001)
        XCTAssertEqual(PGRegional.multiplier(rpp: .nan), 1)
        XCTAssertEqual(PGRegional.multiplier(rpp: 0), 1)
    }

    func testRangesMoveWithTheStateAndRoundLikeAQuote() throws {
        let item = try XCTUnwrap(guide.item("snow.drive.2car"))      // $50 / $75 / $125
        XCTAssertEqual(PGRegional.range(item, region: nil), item.range)
        let nj = try XCTUnwrap(guide.region("NJ"))                     // 1.088
        let r = PGRegional.range(item, region: nj)
        XCTAssertEqual(r, PGRange(low: 5_400, typical: 8_200, high: 13_500))   // 54.40 -> 54, 81.60 -> 82, 136 -> 135
        let ar = try XCTUnwrap(guide.region("AR"))                     // 0.869
        XCTAssertEqual(PGRegional.range(item, region: ar), PGRange(low: 4_300, typical: 6_500, high: 11_000))   // $108.63 -> $110
        XCTAssertTrue(r.isValid)
    }

    func testEveryAdjustedRangeStaysInOrder() {
        for region in guide.regions {
            for item in guide.items {
                XCTAssertTrue(PGRegional.range(item, region: region).isValid, "\(item.id) in \(region.code)")
            }
        }
    }

    func testRegionLabel() {
        XCTAssertEqual(PGRegional.label(1), "Same as the US average")
        XCTAssertEqual(PGRegional.label(1.088), "+9% vs US average")
        XCTAssertEqual(PGRegional.label(0.869), "-13% vs US average")
    }

    func testFriendlyRounding() {
        XCTAssertEqual(PGRound.friendly(0), 0)
        XCTAssertEqual(PGRound.friendly(-500), 0)
        XCTAssertEqual(PGRound.friendly(812), 800)          // $8.12 -> $8.00
        XCTAssertEqual(PGRound.friendly(838), 850)          // $8.38 -> $8.50
        XCTAssertEqual(PGRound.friendly(5_440), 5_400)      // $54.40 -> $54
        XCTAssertEqual(PGRound.friendly(27_300), 27_500)    // $273 -> $275
        XCTAssertEqual(PGRound.friendly(13_600), 13_500)    // $136 -> $135
    }

    // MARK: calculator

    func testMarginIsNotMarkup() {
        XCTAssertEqual(PGCalculator.price(costCents: 6_000, marginPercent: 25), 8_000)
        XCTAssertEqual(PGCalculator.price(costCents: 6_000, marginPercent: 0), 6_000)
        XCTAssertEqual(PGCalculator.price(costCents: 0, marginPercent: 30), 0)
        XCTAssertEqual(PGCalculator.price(costCents: 1_000, marginPercent: 99), 5_000)   // capped at 80%
        XCTAssertEqual(PGCalculator.price(costCents: 1_000, marginPercent: -10), 1_000)
        XCTAssertEqual(try XCTUnwrap(PGCalculator.margin(priceCents: 8_000, costCents: 6_000)), 25, accuracy: 0.001)
        XCTAssertNil(PGCalculator.margin(priceCents: 0, costCents: 10))
    }

    func testJobCostAddsTimeEquipmentMaterialsAndOverhead() {
        let c = PGJobCost(minutes: 30, laborPerHour: Money(dollars: 30), equipmentPerHour: Money(dollars: 20), materials: Money(dollars: 5), overheadPercent: 10)
        XCTAssertEqual(c.directCents, 3_000)     // half an hour of $50, plus $5
        XCTAssertEqual(c.totalCents, 3_300)
        let weird = PGJobCost(minutes: -5, laborPerHour: Money(cents: -100), equipmentPerHour: .zero, materials: Money(cents: -1), overheadPercent: 500)
        XCTAssertEqual(weird.directCents, 0)
        XCTAssertEqual(weird.totalCents, 0)
    }

    func testQuoteComparesWithTheLocalMarket() throws {
        let item = try XCTUnwrap(guide.item("snow.drive.2car"))
        let mn = try XCTUnwrap(guide.region("MN"))                 // 0.986: $49 / $74 / $125
        let cost = PGJobCost(minutes: 25, laborPerHour: Money(dollars: 28), equipmentPerHour: Money(dollars: 40), materials: .zero, overheadPercent: 15)
        // 25 min of $68 = $28.33, +15% = $32.58; at 40% margin = $54.30 -> $54
        let q = PGCalculator.quote(item: item, region: mn, cost: cost, marginPercent: 40)
        XCTAssertEqual(q.cost, Money(cents: 3_258))
        XCTAssertEqual(q.suggested, Money(cents: 5_400))
        XCTAssertEqual(q.profit, Money(cents: 2_142))
        XCTAssertEqual(q.verdict, .withinMarket)
        XCTAssertEqual(q.market, item.range.scaled(by: mn.multiplier))

        let cheap = PGCalculator.quote(item: item, region: mn, cost: PGJobCost(minutes: 10, laborPerHour: Money(dollars: 20), equipmentPerHour: .zero), marginPercent: 10)
        XCTAssertEqual(cheap.verdict, .belowMarket)
        let dear = PGCalculator.quote(item: item, region: mn, cost: PGJobCost(minutes: 120, laborPerHour: Money(dollars: 40), equipmentPerHour: Money(dollars: 60)), marginPercent: 30)
        XCTAssertEqual(dear.verdict, .aboveMarket)
    }

    func testVerdictEdges() {
        let r = PGRange(low: 100, typical: 200, high: 300)
        XCTAssertEqual(r.verdict(for: 99), .belowMarket)
        XCTAssertEqual(r.verdict(for: 100), .withinMarket)
        XCTAssertEqual(r.verdict(for: 300), .withinMarket)
        XCTAssertEqual(r.verdict(for: 301), .aboveMarket)
    }

    func testSeasonPriceFromPerPush() {
        XCTAssertEqual(PGSeasonal.contractPrice(perPush: Money(dollars: 55), events: 10), Money(dollars: 495))
        XCTAssertEqual(PGSeasonal.contractPrice(perPush: Money(dollars: 55), events: 10, discountPercent: 0), Money(dollars: 550))
        XCTAssertEqual(PGSeasonal.contractPrice(perPush: Money(dollars: 55), events: 0), .zero)
        XCTAssertEqual(PGSeasonal.contractPrice(perPush: Money(dollars: 100), events: 10, discountPercent: 90), Money(dollars: 500))   // capped at 50%
        XCTAssertEqual(PGSnowTier.heavy.defaultEvents, 14)
        XCTAssertEqual(PGSnowTier.none.defaultEvents, 0)
    }

    func testUnitsMapToPriceListUnits() {
        XCTAssertEqual(PGUnit.push.priceUnit, .visit)
        XCTAssertEqual(PGUnit.season.priceUnit, .season)
        XCTAssertEqual(PGUnit.manHour.priceUnit, .hour)
        XCTAssertEqual(PGUnit.cubicYard.priceUnit, .job)
        XCTAssertEqual(PGUnit.hour.defaultMinutes, 60)
    }

    // MARK: a copy from the server

    private func encoded(_ g: PricingGuide) throws -> Data { try JSONEncoder().encode(g) }

    func testNewerValidCopyIsUsed() throws {
        var newer = guide
        newer.version += 1
        newer.items[0].range = .dollars(45, 60, 80)
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(newer)), newer)
    }

    func testOlderBrokenOrFutureCopiesAreIgnored() throws {
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(guide)), guide)        // same version
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: nil), guide)
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: Data("not json".utf8)), guide)
        var broken = guide
        broken.version += 1
        broken.items[0].range = PGRange(low: 900, typical: 100, high: 50)
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(broken)), guide)
        var future = guide
        future.version += 1
        future.schema = PricingGuide.supportedSchema + 1
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(future)), guide)
        var empty = guide
        empty.version += 1
        empty.items = []
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(empty)), guide)
        var unknownSource = guide
        unknownSource.version += 1
        unknownSource.items[0].sourceIDs = ["nobody"]
        XCTAssertEqual(PGRemote.pick(current: guide, candidate: try encoded(unknownSource)), guide)
    }

    func testRefreshAtMostDaily() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(PGRemote.isDue(lastChecked: nil, now: now))
        XCTAssertFalse(PGRemote.isDue(lastChecked: now.addingTimeInterval(-3_600), now: now))
        XCTAssertTrue(PGRemote.isDue(lastChecked: now.addingTimeInterval(-90_000), now: now))
        XCTAssertTrue(PGRemote.isDue(lastChecked: now.addingTimeInterval(3_600), now: now))   // clock moved back
        let r = PGRemote.request(baseURL: URL(string: "https://ridgelineops.app")!)
        XCTAssertEqual(r.url?.absoluteString, "https://ridgelineops.app/v1/pricing-guide")
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
    }

    /// server/pricing-guide.json is the copy the server hands out: it must be the same guide as the app's.
    /// `PG_WRITE_JSON=1 swift test --filter PricingGuideTests` writes it after the numbers change.
    func testServerCopyMatchesTheBundledGuide() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("server/pricing-guide.json")
        if ProcessInfo.processInfo.environment["PG_WRITE_JSON"] == "1" {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try (enc.encode(guide) + Data("\n".utf8)).write(to: url)
        }
        let data = try Data(contentsOf: url)
        let server = try JSONDecoder().decode(PricingGuide.self, from: data)
        XCTAssertEqual(server, guide, "server/pricing-guide.json is out of step with PricingGuideData.swift")
    }

    func testTypicalLabelSitsUnderItsDotButClearOfTheEnds() {
        // Room to spare: centred under the dot (dot at 100, label 50 wide).
        XCTAssertEqual(PGRangeLabelPlacement.typicalLeading(center: 100, width: 50, lowEnd: 50, highStart: 250, gap: 8), 75)
        // Dot near the low end: pushed right so it starts past the low label.
        XCTAssertEqual(PGRangeLabelPlacement.typicalLeading(center: 40, width: 50, lowEnd: 50, highStart: 250, gap: 8), 58)
        // Dot near the high end: pulled left so it ends before the high label.
        XCTAssertEqual(PGRangeLabelPlacement.typicalLeading(center: 290, width: 50, lowEnd: 50, highStart: 250, gap: 8), 192)
        // No room between the two: in the middle of the space there is.
        XCTAssertEqual(PGRangeLabelPlacement.typicalLeading(center: 10, width: 50, lowEnd: 50, highStart: 90, gap: 8), 45)
    }
}
