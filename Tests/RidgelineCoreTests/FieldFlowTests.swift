import XCTest
@testable import RidgelineCore

/// Ridgeline Ops Pro phase 2: check-in / check-out, services, materials with spread rate, crew, GPS point, breaks,
/// the route run record fed from Drive mode, crewmate clock-in and the visit log staying verifiable.
final class FieldFlowTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_765_000_000)

    private func site(services: [String] = [], area: Double? = nil) -> Site {
        var s = Site(customerID: UUID(), address: "14 Elm Ave", latitude: 44.9778, longitude: -93.2650)
        s.services = services.map { PropertyServiceItem(name: $0) }
        s.saltAreaSqFt = area
        return s
    }

    // MARK: spread rate

    func testSpreadRateIsAmountPerThousandSquareFeet() {
        XCTAssertEqual(VisitSpread.ratePer1000(amount: 200, areaSqFt: 20_000), 10)
        XCTAssertEqual(VisitSpread.ratePer1000(amount: 25, areaSqFt: 2_000)!, 12.5, accuracy: 0.0001)
        XCTAssertNil(VisitSpread.ratePer1000(amount: 200, areaSqFt: nil))
        XCTAssertNil(VisitSpread.ratePer1000(amount: 200, areaSqFt: 0))
        XCTAssertNil(VisitSpread.ratePer1000(amount: nil, areaSqFt: 1_000))
        XCTAssertNil(VisitSpread.ratePer1000(amount: -5, areaSqFt: 1_000))
        XCTAssertNil(VisitSpread.ratePer1000(amount: .infinity, areaSqFt: 1_000))
        XCTAssertEqual(VisitSpread.amount(forRate: 10, areaSqFt: 5_000), 50)
        XCTAssertEqual(VisitSpread.amount(forRate: 0, areaSqFt: 5_000), 0)
        XCTAssertEqual(VisitSpread.rateText(12.5, unit: .pounds), "12.5 lb per 1,000 sq ft")
        XCTAssertEqual(VisitSpread.rateText(4, unit: .gallons), "4 gal per 1,000 sq ft")
    }

    func testEntriesConvertToPoundsOrGallons() {
        XCTAssertEqual(VisitMaterialEntry(type: .rockSalt, quantity: 0.5, unit: .tons).baseAmount, 1_000)
        XCTAssertEqual(VisitMaterialEntry(type: .iceMelt, quantity: 3, unit: .bags).baseAmount, 150)              // 50 lb bags
        XCTAssertEqual(VisitMaterialEntry(type: .iceMelt, quantity: 3, unit: .bags, bagPounds: 40).baseAmount, 120)
        XCTAssertEqual(VisitMaterialEntry(type: .liquidBrine, quantity: 30).baseAmount, 30)
        XCTAssertEqual(VisitMaterialEntry(type: .liquidBrine, quantity: 30).unit, .gallons)
        // A unit that does not fit the material falls back to the material's own.
        XCTAssertEqual(VisitMaterialEntry(type: .liquidBrine, quantity: 30, unit: .pounds).unit, .gallons)
        XCTAssertEqual(VisitMaterialEntry(type: .iceMelt, quantity: 1).unit, .bags)
        XCTAssertEqual(VisitMaterialEntry(type: .rockSalt, quantity: -4).quantity, 0)

        let lot = VisitMaterialEntry(type: .rockSalt, quantity: 0.25, unit: .tons, areaSqFt: 25_000)
        XCTAssertEqual(lot.spreadRate, 20)
        XCTAssertEqual(lot.summary, "Rock salt, 0.25 tons (500 lb, 20 lb per 1,000 sq ft)")
        XCTAssertEqual(VisitMaterialEntry(type: .iceMelt, quantity: 1, unit: .bags).summary, "Ice melt, 1 bag (50 lb)")
        XCTAssertEqual(VisitMaterialEntry(type: .rockSalt, quantity: 200, areaSqFt: 10_000).summary, "Rock salt, 200 lb (20 lb per 1,000 sq ft)")
        XCTAssertEqual(MaterialFormat.amount(1, unit: .tons), "1 ton")
        XCTAssertEqual(MaterialFormat.amount(2, unit: .bags), "2 bags")
    }

    func testUnitsOfferedPerMaterial() {
        XCTAssertEqual(MaterialType.liquidBrine.units, [.gallons])
        XCTAssertEqual(MaterialType.rockSalt.units, [.pounds, .bags, .tons])
        XCTAssertEqual(MaterialType.iceMelt.entryUnit, .bags)
        XCTAssertFalse(MaterialType.fieldChoices.contains(.none))
        // Old saved raw values still decode.
        for raw in ["rockSalt", "treatedSalt", "sand", "liquidBrine", "none"] {
            XCTAssertNotNil(try? JSONDecoder().decode(MaterialType.self, from: Data("\"\(raw)\"".utf8)), raw)
        }
    }

    // MARK: the visit record

    func testFieldVisitRecordCarriesEverything() {
        let s = site(services: ["Plow driveway", "Shovel walks", "Salt steps"], area: 1_200)
        let point = VisitGPSPoint(latitude: 44.977812345, longitude: -93.265012345, accuracyMeters: 7.6, at: t0.addingTimeInterval(0.4))
        let materials = [VisitMaterialEntry(type: .rockSalt, quantity: 2, unit: .bags, areaSqFt: 1_200),
                         VisitMaterialEntry(type: .liquidBrine, quantity: 10, areaSqFt: 1_200),
                         VisitMaterialEntry(type: .rockSalt, quantity: 0)]                       // nothing spread: dropped
        let input = FieldVisitInput(siteID: s.id, stormID: "Dec 5", crewNames: [" Sam ", "Dana", "sam", ""], arrival: t0,
                                    departure: t0.addingTimeInterval(14 * 60), checkInMethod: .gps, checkOutMethod: .manual,
                                    gpsPoint: point, snowDepthInches: 3.5, services: ["Salt steps", "Plow driveway", "Haul snow"],
                                    materials: materials, photos: [], note: "  Salted steps ", routeRunID: UUID())
        let r = FieldVisit.record(input, site: s)
        XCTAssertEqual(r.crewMemberName, "Sam")
        XCTAssertEqual(r.crewNames, ["Sam", "Dana"])
        XCTAssertEqual(r.allCrewNames, ["Sam", "Dana"])
        XCTAssertEqual(r.servicesDone, ["Plow driveway", "Salt steps", "Haul snow"])   // property order, extras after
        XCTAssertEqual(r.secondsOnSite, 14 * 60)
        XCTAssertEqual(r.geofence, .inside)
        XCTAssertEqual(r.checkInMethod, .gps)
        XCTAssertEqual(r.checkOutMethod, .manual)
        XCTAssertEqual(r.gpsPoint?.latitude, 44.97781)
        XCTAssertEqual(r.gpsPoint?.accuracyMeters, 8)
        XCTAssertEqual(r.gpsPoint?.at, t0)
        XCTAssertEqual(r.materials?.count, 2)
        XCTAssertEqual(r.saltPounds, 100)                      // 2 bags of rock salt
        XCTAssertEqual(r.material, .rockSalt)
        XCTAssertEqual(r.materialAmount, 100)
        XCTAssertEqual(r.note, "Salted steps")
        XCTAssertEqual(r.materialSummary, "Rock salt, 2 bags (100 lb, 83.3 lb per 1,000 sq ft); Liquid brine, 10 gal (8.3 gal per 1,000 sq ft)")

        let proof = ProofPacket.proof(for: VisitLogEntry(record: r, previousHash: VisitLog.genesisHash,
                                                         hash: VisitLog.hash(r, previous: VisitLog.genesisHash)), logVerified: true,
                                      timeZone: TimeZone(identifier: "UTC")!)
        func value(_ label: String) -> String? { proof.facts.first { $0.label == label }?.value }
        XCTAssertEqual(value("Crew"), "Sam, Dana")
        XCTAssertEqual(value("Services"), "Plow driveway, Salt steps, Haul snow")
        XCTAssertEqual(value("Time on site"), "14 min")
        XCTAssertEqual(value("GPS"), "44.97781 N, 93.26501 W (within 8 m)")
        XCTAssertTrue(value("Arrived")?.hasSuffix(", by GPS") ?? false)
        XCTAssertTrue(value("Left")?.hasSuffix(", tapped by the crew") ?? false)
        XCTAssertEqual(value("Snow depth"), "3.5 in")
    }

    func testSkippedAndPlainVisits() {
        let s = site(services: ["Plow"])
        var input = FieldVisitInput(siteID: s.id, stormID: "S", crewNames: [], arrival: t0, departure: t0.addingTimeInterval(-60),
                                    checkInMethod: .manual, checkOutMethod: .manual, status: .skipped(reason: "Gate locked"),
                                    snowDepthInches: 4, services: ["Plow"], materials: [VisitMaterialEntry(type: .rockSalt, quantity: 50)])
        let skipped = FieldVisit.record(input, site: s)
        XCTAssertEqual(skipped.crewMemberName, "Name not entered")
        XCTAssertNil(skipped.crewNames)
        XCTAssertEqual(skipped.departure, t0)                 // never before the arrival
        XCTAssertEqual(skipped.snowDepthInches, 0)
        XCTAssertNil(skipped.servicesDone)
        XCTAssertNil(skipped.materials)
        XCTAssertEqual(skipped.saltPounds, 0)
        XCTAssertEqual(skipped.geofence, .unknown)             // checked in by hand, no point

        input.status = .completed
        input.materials = []
        input.gpsPoint = VisitGPSPoint(latitude: 45.1, longitude: -93.2650, accuracyMeters: 5, at: t0)   // far away
        let plain = FieldVisit.record(input, site: s)
        XCTAssertEqual(plain.materials, [])
        XCTAssertEqual(plain.material, MaterialType.none)
        XCTAssertEqual(plain.materialSummary, "None")
        XCTAssertEqual(plain.geofence, .outside)
        XCTAssertEqual(FieldVisit.defaultServices(for: s), ["Plow"])
        XCTAssertEqual(FieldVisit.defaultServices(for: nil), [])
        XCTAssertNil(VisitGPSPoint(fix: LocationFix(coordinate: Coordinate(latitude: 44, longitude: -93), accuracyMeters: -1, timestamp: t0)))
        XCTAssertNil(VisitGPSPoint(fix: LocationFix(coordinate: Coordinate(latitude: 0, longitude: 0), accuracyMeters: 5, timestamp: t0)))
    }

    func testMaterialsReachBillingAndStormTotals() {
        var d = AppData()
        let s = site()
        d.sites.append(s)
        d.saltCostPerPound = Money(cents: 20)
        let input = FieldVisitInput(siteID: s.id, stormID: "Dec 5", crewNames: ["Sam"], arrival: t0, departure: t0.addingTimeInterval(3600),
                                    checkInMethod: .gps, checkOutMethod: .gps,
                                    materials: [VisitMaterialEntry(type: .rockSalt, quantity: 0.1, unit: .tons),
                                                VisitMaterialEntry(type: .liquidBrine, quantity: 20)])
        d.visitLog.append(FieldVisit.record(input, site: s))
        d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: "Old", stormID: "Dec 5", arrival: t0, saltPounds: 50))   // older visit
        let visits = d.billingVisits(forSite: s.id)
        XCTAssertEqual(visits.map(\.materials), [Money(cents: 4_000), Money(cents: 1_000)])   // 200 lb and 50 lb at 20 cents
        let bill = SnowBilling.bill(terms: .timeAndMaterials(hourly: Money(dollars: 100), materialsMarkupPercent: 10), visits: visits)
        XCTAssertEqual(bill.total, Money(cents: 10_000 + 5_500))   // 1 h labor + $50 salt with 10% markup
        d.saltCostPerPound = .zero
        XCTAssertEqual(d.billingVisits(forSite: s.id).map(\.materials), [.zero, .zero])

        let run = StormRun(stormID: UUID(), stormName: "Dec 5", startedAt: t0, expectedInches: 3, siteIDs: [s.id], jobIDs: [])
        let sum = StormMode.summary(run: run, data: d)
        XCTAssertEqual(sum.saltPounds, 250)
        XCTAssertEqual(sum.materials.first { $0.material == .rockSalt }?.amount, 200)
        XCTAssertEqual(sum.materials.first { $0.material == .liquidBrine }?.amount, 20)
    }

    func testLastMaterialsAtASite() {
        var d = AppData()
        let s = site()
        XCTAssertEqual(d.lastMaterials(atSite: s.id), [])
        d.visitLog.append(VisitRecord(siteID: s.id, crewMemberName: "A", stormID: "1", arrival: t0, material: .rockSalt, materialAmount: 150))
        XCTAssertEqual(d.lastMaterials(atSite: s.id).map(\.quantity), [150])
        d.visitLog.append(FieldVisit.record(FieldVisitInput(siteID: s.id, stormID: "2", crewNames: ["A"], arrival: t0.addingTimeInterval(86_400),
                                                            departure: t0.addingTimeInterval(86_500), checkInMethod: .manual, checkOutMethod: .manual,
                                                            materials: [VisitMaterialEntry(type: .iceMelt, quantity: 2)]), site: s))
        let last = d.lastMaterials(atSite: s.id)
        XCTAssertEqual(last.map(\.type), [.iceMelt])
        XCTAssertEqual(last.map(\.unit), [.bags])
    }

    // MARK: the hash chain stays verifiable

    /// A log saved by the app before phase 2 (encoded by the old VisitRecord, fixture taken from the old build).
    private let oldLogJSON = #"{"entries":[{"hash":"cc36ea3f378c7022c7dac8a803675757dfd7a538d2eb39b76bd20ce33d23ec9f","previousHash":"0000000000000000000000000000000000000000000000000000000000000000","record":{"arrival":786692800,"crewMemberName":"Sam","departure":786693700,"geofence":"inside","id":"AAAAAAAA-0000-0000-0000-000000000001","material":"rockSalt","materialAmount":200,"note":"Salted steps","photos":[{"capturedAt":786692800,"filename":"a.jpg","kind":"before","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"saltPounds":200,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":3.5,"status":{"completed":{}},"stormID":"Dec 5","weatherNote":"Light snow"}},{"hash":"6340d74c6306c65612791fdcb2c0b4df90ae61f7a3d96ef0f492e76f959c4f9f","previousHash":"0000000000000000000000000000000000000000000000000000000000000000","record":{"arrival":786696400,"crewMemberName":"Dana","geofence":"unknown","id":"AAAAAAAA-0000-0000-0000-000000000002","note":"","photos":[],"saltPounds":0,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":0,"status":{"skipped":{"reason":"Gate locked"}},"stormID":"Dec 5","weatherNote":""},"synced":true},{"hash":"50372a39310aea818a2d035b3fccc350a01166a7d47b6aa88ba8d9361e940aba","previousHash":"cc36ea3f378c7022c7dac8a803675757dfd7a538d2eb39b76bd20ce33d23ec9f","record":{"arrival":786779200,"crewMemberName":"Sam","departure":786779800,"geofence":"unknown","id":"AAAAAAAA-0000-0000-0000-000000000003","note":"","photos":[],"saltPounds":0,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":0,"status":{"completed":{}},"stormID":"Dec 6","weatherNote":""}}]}"#

    func testOldLogStillVerifiesAndNewVisitsChainOnIt() throws {
        var log = try JSONDecoder().decode(VisitLog.self, from: Data(oldLogJSON.utf8))
        XCTAssertTrue(log.verify())
        XCTAssertNil(log.entries[0].record.crewNames)
        XCTAssertEqual(log.entries[0].record.allCrewNames, ["Sam"])
        XCTAssertEqual(log.entries[0].record.materialSummary, "Rock salt, 200 lb")
        // The old entries write back byte for byte: none of the new fields appear.
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(data: try e.encode(log), encoding: .utf8), oldLogJSON)

        let s = site(services: ["Plow"])
        let fresh = FieldVisit.record(FieldVisitInput(siteID: s.id, stormID: "Dec 7", crewNames: ["Sam", "Lee"], arrival: t0,
                                                      departure: t0.addingTimeInterval(600), checkInMethod: .gps, checkOutMethod: .gps,
                                                      gpsPoint: VisitGPSPoint(latitude: 44.9778, longitude: -93.265, accuracyMeters: 6, at: t0),
                                                      services: ["Plow"], materials: [VisitMaterialEntry(type: .rockSalt, quantity: 100)]), site: s)
        log.append(fresh)
        XCTAssertEqual(log.entries.last?.previousHash, log.entries[2].hash)   // joins this phone's chain, past the synced one
        XCTAssertTrue(log.verify())
        // A visit with the new fields from another phone checks on its own.
        var other = fresh
        other.id = UUID()
        XCTAssertTrue(log.appendSynced(other))
        XCTAssertTrue(log.verify())

        // Round trip through the saved file keeps everything verifiable.
        let reloaded = try JSONDecoder().decode(VisitLog.self, from: try JSONEncoder().encode(log))
        XCTAssertTrue(reloaded.verify())
        XCTAssertEqual(reloaded.entries[3].record.materials?.first?.quantity, 100)

        // Changing any new field after saving is caught.
        for change in [{ (r: inout VisitRecord) in r.crewNames = ["Sam"] }, { $0.servicesDone = [] },
                       { $0.gpsPoint = VisitGPSPoint(latitude: 44.9, longitude: -93.2, accuracyMeters: 6, at: self.t0) },
                       { $0.materials?[0].quantity = 10 }, { $0.checkInMethod = .manual }] {
            var tampered = reloaded
            tampered._tamper(at: 3, change)
            XCTAssertFalse(tampered.verify())
        }
    }

    // MARK: breaks and check-out on the route run

    private func makeRun(_ n: Int = 3) -> RouteRun {
        let stops = (0..<n).map { i in
            RouteRun.Stop(id: UUID(), siteID: UUID(), title: "Stop \(i)", address: "\(i) Main St",
                          coordinate: Coordinate(latitude: 44.97 + Double(i) * 0.01, longitude: -93.26))
        }
        return RouteRun(date: t0, stops: stops, now: t0)
    }

    func testCheckInCheckOutAndDraftsOnTheRun() throws {
        var r = makeRun()
        let a = r.stops[0].id
        let point = VisitGPSPoint(latitude: 44.97, longitude: -93.26, accuracyMeters: 5, at: t0)
        r.arrive(a, at: t0.addingTimeInterval(60), method: .gps, point: point)
        XCTAssertEqual(r.stop(a)?.checkInMethod, .gps)
        XCTAssertEqual(r.stop(a)?.arrivalPoint, point)
        r.markLeft(a, at: t0.addingTimeInterval(30))                // never before the arrival
        XCTAssertEqual(r.stop(a)?.leftAt, t0.addingTimeInterval(60))
        r.markLeft(a, at: t0.addingTimeInterval(900))               // the first departure stays
        XCTAssertEqual(r.stop(a)?.leftAt, t0.addingTimeInterval(60))
        r.markLeft(r.stops[1].id, at: t0)                            // not checked in: nothing
        XCTAssertNil(r.stops[1].leftAt)

        r.setFieldDrafts(a, services: ["Plow"], crew: ["Sam"], depthInches: 4, at: t0)
        r.setFieldDrafts(a, materials: [VisitMaterialEntry(type: .rockSalt, quantity: 50)], at: t0)
        XCTAssertEqual(r.stop(a)?.servicesDone, ["Plow"])          // nil left it alone
        XCTAssertEqual(r.stop(a)?.materials?.count, 1)
        XCTAssertEqual(r.lastDepthInches, 4)
        r.complete(a, at: t0.addingTimeInterval(1_000))
        r.setFieldDrafts(r.stops[1].id, depthInches: 6, at: t0.addingTimeInterval(1_100))
        r.arrive(r.stops[1].id, at: t0.addingTimeInterval(1_200))
        XCTAssertEqual(r.lastDepthInches, 6)

        // A route saved on the phone by the older version (no new keys) still opens.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(makeRun())) as! [String: Any]
        json.removeValue(forKey: "breaksTaken")
        let old = try JSONDecoder().decode(RouteRun.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(old.breaksTaken)
        XCTAssertNil(old.stops[0].checkInMethod)
    }

    func testBreaksTakenCountInTheFinishTime() {
        var r = makeRun(2)
        let rule = RouteBreak(minutes: 30, afterHours: 3)
        XCTAssertEqual(r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600)), 30)       // still ahead
        XCTAssertEqual(r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(4 * 3600)), 0)    // past the hours, as before
        XCTAssertEqual(r.breakMinutesLeft(rule: nil, now: t0), 0)

        XCTAssertTrue(r.startBreak(at: t0.addingTimeInterval(3600)))
        XCTAssertFalse(r.startBreak(at: t0.addingTimeInterval(3700)))                              // one at a time
        XCTAssertEqual(r.onBreakSince, t0.addingTimeInterval(3600))
        XCTAssertEqual(r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600 + 10 * 60)), 20)
        XCTAssertEqual(r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600 + 45 * 60)), 0)   // ran long
        XCTAssertEqual(r.breakSecondsTaken(now: t0.addingTimeInterval(3600 + 600)), 600)

        let onBreak = r.estimatedFinish(now: t0.addingTimeInterval(3600 + 600), from: nil, currentLegSeconds: 0,
                                        serviceMinutes: { _ in 10 }, provider: HaversineDriveTime(),
                                        breakMinutesLeft: r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600 + 600)))
        XCTAssertTrue(r.endBreak(at: t0.addingTimeInterval(3600 + 15 * 60)))
        XCTAssertFalse(r.endBreak(at: t0.addingTimeInterval(3600 + 16 * 60)))
        XCTAssertNil(r.onBreakSince)
        XCTAssertEqual(r.breakSecondsTaken(now: t0.addingTimeInterval(9 * 3600)), 15 * 60)
        XCTAssertEqual(r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600 + 16 * 60)), 0)   // taken: nothing ahead
        let after = r.estimatedFinish(now: t0.addingTimeInterval(3600 + 600), from: nil, currentLegSeconds: 0,
                                      serviceMinutes: { _ in 10 }, provider: HaversineDriveTime(),
                                      breakMinutesLeft: r.breakMinutesLeft(rule: rule, now: t0.addingTimeInterval(3600 + 16 * 60)))
        XCTAssertEqual(onBreak!.timeIntervalSince(after!), 20 * 60, accuracy: 1)

        // A window break that has passed is not counted; ending the route closes a break left open.
        let lunch = RouteBreak(minutes: 30, windowStartMinutes: 0, windowEndMinutes: 0)
        var r2 = makeRun(1)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(r2.breakMinutesLeft(rule: lunch, now: t0, calendar: utc), 0)
        r2.startBreak(at: t0)
        r2.end(at: t0.addingTimeInterval(300), skipRemaining: false)
        XCTAssertEqual(r2.breaksTaken?.first?.end, t0.addingTimeInterval(300))
        XCTAssertFalse(r2.startBreak(at: t0.addingTimeInterval(400)))
    }

    // MARK: the route run record from Drive mode

    func testRecorderKeepsGoodPointsAndSavesTheRecord() {
        var d = AppData()
        var r = makeRun(2)
        var rec = RouteRunRecorder()
        XCTAssertTrue(rec.isDue(now: t0))
        func fix(_ i: Int, accuracy: Double = 8) -> LocationFix {
            LocationFix(coordinate: Coordinate(latitude: 44.97 + Double(i) * 0.001, longitude: -93.26), accuracyMeters: accuracy,
                        timestamp: t0.addingTimeInterval(Double(i) * 10))
        }
        XCTAssertTrue(rec.add(fix(1)))
        XCTAssertFalse(rec.add(fix(2, accuracy: 80)))      // too rough for the trail
        XCTAssertFalse(rec.add(fix(1)))                    // same time again
        XCTAssertFalse(rec.add(LocationFix(coordinate: Coordinate(latitude: 0, longitude: 0), accuracyMeters: 5, timestamp: t0.addingTimeInterval(500))))
        XCTAssertTrue(rec.add(fix(3)))
        XCTAssertEqual(rec.pending.count, 2)

        r.arrive(r.stops[0].id, at: t0.addingTimeInterval(40))
        let drivers = [RouteRunDriver(memberID: nil, name: "Sam"), RouteRunDriver(memberID: nil, name: "Dana")]
        let first = rec.save(run: r, drivers: drivers, into: &d, now: t0.addingTimeInterval(60))
        XCTAssertEqual(rec.pending.count, 0)
        XCTAssertFalse(rec.isDue(now: t0.addingTimeInterval(120)))
        XCTAssertTrue(rec.isDue(now: t0.addingTimeInterval(60 + RouteRunRecorder.saveEverySeconds)))
        XCTAssertEqual(d.routeRunRecords.count, 1)
        XCTAssertEqual(first.trail.count, 2)
        XCTAssertEqual(first.driverNames, ["Sam", "Dana"])
        XCTAssertNil(first.endedAt)

        // The app restarts: a fresh recorder merges with what was saved, so the trail keeps growing.
        var again = RouteRunRecorder()
        XCTAssertTrue(again.add(fix(40)))
        r.startBreak(at: t0.addingTimeInterval(500))
        r.complete(r.stops[0].id, at: t0.addingTimeInterval(600))
        r.end(at: t0.addingTimeInterval(700), skipRemaining: true)
        let last = again.save(run: r, drivers: [RouteRunDriver(memberID: nil, name: "Sam")], into: &d, now: t0.addingTimeInterval(700))
        XCTAssertEqual(d.routeRunRecords.count, 1)
        XCTAssertEqual(last.trail.count, 3)
        XCTAssertEqual(last.endedAt, t0.addingTimeInterval(700))
        XCTAssertEqual(last.doneCount, 1)
        XCTAssertEqual(last.skippedCount, 1)
        XCTAssertEqual(last.driverNames, ["Sam", "Dana"])
        XCTAssertEqual(last.breaks.count, 1)
        XCTAssertEqual(last.breaks.first?.end, t0.addingTimeInterval(700))
        XCTAssertEqual(last.stops.first?.secondsOnSite, 560)
    }

    func testRecordWithoutBreaksIsWrittenAsBefore() throws {
        let record = RouteRunRecord.build(from: makeRun(1), drivers: [], breadcrumbs: [], now: t0)
        let json = String(data: try JSONEncoder().encode(record), encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("breaks"))
        let back = try JSONDecoder().decode(RouteRunRecord.self, from: Data(json.utf8))
        XCTAssertEqual(back, record)
    }

    // MARK: crewmate clock-in

    private func crewData() -> (AppData, lead: TeamMember, dana: TeamMember, lee: TeamMember, plain: TeamMember) {
        var d = AppData()
        let lead = TeamMember(name: "Sam Ortiz", role: .crewLead, status: .active, createdAt: t0)
        let dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: t0)
        let lee = TeamMember(name: "Lee Park", role: .crewMember, status: .active, createdAt: t0)
        let plain = TeamMember(name: "Pat Office", role: .office, status: .active, createdAt: t0)   // no time clock
        d.team = [lead, dana, lee, plain]
        return (d, lead, dana, lee, plain)
    }

    func testCrewLeadClocksInRideAlongs() throws {
        var (d, lead, dana, lee, plain) = crewData()
        XCTAssertTrue(d.mayLeadCrew(memberID: nil))          // the owner
        XCTAssertTrue(d.mayLeadCrew(memberID: lead.id))
        XCTAssertFalse(d.mayLeadCrew(memberID: dana.id))
        XCTAssertThrowsError(try d.clockInCrewmate(lee.id, lead: dana.name, leadMemberID: dana.id, now: t0)) {
            XCTAssertEqual($0 as? CrewClockError, .notALead)
        }
        XCTAssertThrowsError(try d.clockInCrewmate(dana.id, lead: lead.name, leadMemberID: lead.id, now: t0)) {
            XCTAssertEqual($0 as? CrewClockError, .leadNotOnClock)
        }
        try d.clockIn(member: lead.name, memberID: lead.id, now: t0)
        XCTAssertEqual(d.crewmateCandidates(lead: lead.name, now: t0).map(\.name), ["Dana Reyes", "Lee Park"])
        try d.clockInCrewmate(dana.id, lead: lead.name, leadMemberID: lead.id, siteID: nil, now: t0.addingTimeInterval(60))
        let shift = try XCTUnwrap(d.openShift(for: "dana reyes"))
        XCTAssertEqual(shift.crewLead, "Sam Ortiz")
        XCTAssertEqual(shift.crewLeadID, lead.id)
        XCTAssertEqual(shift.memberID, dana.id)
        XCTAssertEqual(d.crewmateCandidates(lead: lead.name, now: t0).map(\.name), ["Lee Park"])
        XCTAssertEqual(d.defaultVisitCrew(lead: lead.name), ["Sam Ortiz", "Dana Reyes"])
        XCTAssertEqual(d.defaultVisitCrew(lead: "Nobody"), ["Nobody"])

        for (who, error) in [(dana.id, CrewClockError.alreadyOnClock), (lead.id, .sameAsLead), (plain.id, .cannotUseClock), (UUID(), .notFound)] {
            XCTAssertThrowsError(try d.clockInCrewmate(who, lead: lead.name, leadMemberID: lead.id, now: t0)) { XCTAssertEqual($0 as? CrewClockError, error) }
        }
        // PIN rules hold: someone locked out after wrong tries cannot be clocked in by another person until it runs out.
        let i = d.team.firstIndex { $0.id == lee.id }!
        d.team[i].pinLockout = PINLockout(failures: 5, lockedUntil: t0.addingTimeInterval(300))
        XCTAssertThrowsError(try d.clockInCrewmate(lee.id, lead: lead.name, leadMemberID: lead.id, now: t0.addingTimeInterval(100))) {
            XCTAssertEqual($0 as? CrewClockError, .pinLocked)
        }
        XCTAssertEqual(d.crewmateCandidates(lead: lead.name, now: t0.addingTimeInterval(100)).count, 0)
        try d.clockInCrewmate(lee.id, lead: lead.name, leadMemberID: lead.id, now: t0.addingTimeInterval(400))
        d.team[d.team.firstIndex { $0.id == dana.id }!].status = .disabled
        XCTAssertFalse(d.crewmateCandidates(lead: lead.name, now: t0).contains { $0.id == dana.id })

        // Clock out: only the lead's own ride-alongs, then the lead with the crew.
        try d.clockIn(member: "Owner", now: t0)
        XCTAssertThrowsError(try d.clockOutCrewmate(name: lee.name, lead: "Owner", now: t0.addingTimeInterval(500))) {
            XCTAssertEqual($0 as? CrewClockError, .notRidingWithLead)
        }
        try d.clockOutCrewmate(name: lee.name, lead: lead.name, now: t0.addingTimeInterval(500))
        XCTAssertNil(d.openShift(for: lee.name))
        let out = try d.clockOutLead(lead.name, withCrew: true, now: t0.addingTimeInterval(3600))
        XCTAssertEqual(out, ["Sam Ortiz", "Dana Reyes"])
        XCTAssertTrue(d.rideAlongs(of: lead.name).isEmpty)
        XCTAssertNil(d.openShift(for: lead.name))
        XCTAssertNotNil(d.openShift(for: "Owner"))
    }

    func testRideAlongShiftsSyncToThePersonAndTheLead() throws {
        var (d, lead, dana, _, _) = crewData()
        try d.clockIn(member: lead.name, memberID: lead.id, now: t0)
        try d.clockInCrewmate(dana.id, lead: lead.name, leadMemberID: lead.id, now: t0)
        try d.clockIn(member: "Owner", now: t0)
        let items = TeamSync.localItems(d, only: [.timeEntry])
        let byName = Dictionary(uniqueKeysWithValues: d.timeEntries.map { ($0.id, $0.memberName) })
        for item in items {
            switch byName[item.id] {
            case "Dana Reyes": XCTAssertEqual(item.assignees, [dana.id, lead.id])
            case "Sam Ortiz": XCTAssertEqual(item.assignees, [lead.id])
            default: XCTAssertEqual(item.assignees, [])
            }
        }
        // An older entry (no member id) is written exactly as before.
        let old = TimeEntry(memberName: "X", start: t0)
        XCTAssertFalse(String(data: try JSONEncoder().encode(old), encoding: .utf8)!.contains("crewLead"))
    }

    // MARK: waiting to sync

    func testVisitsShowWaitingToSyncUntilPushed() {
        var d = AppData()
        let s = site()
        let v = VisitRecord(siteID: s.id, crewMemberName: "Sam", stormID: "1", arrival: t0)
        d.visitLog.append(v)
        XCTAssertNil(TeamSync.isPending(.visit, id: v.id, in: d))          // team sync off: nothing to wait for
        XCTAssertEqual(TeamSync.pendingIDs(.visit, in: d), [])
        d.teamSync = TeamSyncState(businessID: UUID())
        XCTAssertEqual(TeamSync.isPending(.visit, id: v.id, in: d), true)
        XCTAssertEqual(TeamSync.pendingIDs(.visit, in: d), [v.id])
        let item = TeamSync.localItems(d, only: [.visit], id: v.id)[0]
        d.teamSync?.fingerprints[item.key] = item.fingerprint               // as after a push
        XCTAssertEqual(TeamSync.isPending(.visit, id: v.id, in: d), false)
        XCTAssertEqual(TeamSync.isPending(.visit, id: UUID(), in: d), false)
    }

    func testFieldWorkerName() {
        var d = AppData()
        XCTAssertEqual(d.fieldWorkerName(storedName: " Sam "), "Sam")
        let m = TeamMember(name: "Dana Reyes", role: .crewLead, status: .active, createdAt: t0)
        d.team = [m]
        d.session = AppSession(role: .employee, memberID: m.id, startedAt: t0)
        XCTAssertEqual(d.fieldWorkerName(storedName: "Sam"), "Dana Reyes")
    }

    func testSiteSaltAreaIsOptionalInTheSavedSite() throws {
        var s = site()
        XCTAssertFalse(String(data: try JSONEncoder().encode(s), encoding: .utf8)!.contains("saltArea"))
        s.saltAreaSqFt = 2_400
        let back = try JSONDecoder().decode(Site.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.saltAreaSqFt, 2_400)
    }
}
