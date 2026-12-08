import XCTest
@testable import RidgelineCore

final class ClaimPacketTests: XCTestCase {
    let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func at(_ day: Int, _ hour: Int, month: Int = 12, minute: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// 16 x 12 blue JPEG.
    static let tinyJPEG = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAoHBwgHBgoICAgLCgoLDhgQDg0NDh0VFhEYIx8lJCIfIiEmKzcvJik0KSEiMEExNDk7Pj4+JS5ESUM8SDc9Pjv/2wBDAQoLCw4NDhwQEBw7KCIoOzs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozs7Ozv/wAARCAAMABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDn6KKK+yPEP//Z")!

    struct Sample {
        var data: AppData
        var site: Site
        var other: Site
        var customer: Customer
        var done: VisitRecord
        var skipped: VisitRecord
        var declined: VisitRecord
        var stormRun: StormRun
        var runHere: RouteRunRecord
    }

    func sample() -> Sample {
        var d = AppData()
        d.companyName = "Ridge Plow & Lawn"
        let c = Customer(name: "Pat Miller", phone: "612-555-0100", email: "pat@example.com")
        let site = Site(customerID: c.id, address: "14 Elm Ave, Minneapolis, MN", latitude: 44.9778, longitude: -93.265)
        let other = Site(customerID: c.id, address: "200 Oak St, Minneapolis, MN", latitude: 44.97, longitude: -93.27)
        d.customers = [c]
        d.sites = [site, other]
        let stormEvent = StormEvent(name: "Dec 1", start: at(1, 2), forecastInches: 5)
        d.storms = [stormEvent]
        var run = StormRun(stormID: stormEvent.id, stormName: "Dec 1", startedAt: at(1, 2), expectedInches: 5, siteIDs: [site.id, other.id], jobIDs: [])
        run.finishedAt = at(1, 14)
        let early = StormRun(stormID: UUID(), stormName: "Nov 20", startedAt: at(20, 2, month: 11), expectedInches: 3, siteIDs: [site.id], jobIDs: [],
                             finishedAt: at(20, 9, month: 11))
        let elsewhere = StormRun(stormID: UUID(), stormName: "Dec 2", startedAt: at(2, 2), expectedInches: 2, siteIDs: [other.id], jobIDs: [],
                                 finishedAt: at(2, 8))
        d.stormRuns = [early, elsewhere, run]

        let runID = UUID()
        // Added out of order on purpose: the packet sorts by time.
        let declined = VisitRecord(siteID: site.id, crewMemberName: "Sam", stormID: "", arrival: at(4, 9), departure: at(4, 9, minute: 2),
                                   status: .skipped(reason: "Not needed today"), outcome: .customerDeclined)
        let done = VisitRecord(siteID: site.id, crewMemberName: "Dana", stormID: "Dec 1", arrival: at(1, 6), departure: at(1, 6, minute: 25),
                               geofence: .inside, snowDepthInches: 4, weatherNote: "Heavy snow",
                               photos: [PhotoRef(kind: .before, filename: "b.jpg", capturedAt: at(1, 6), sha256: String(repeating: "a", count: 64)),
                                        PhotoRef(kind: .after, filename: "a.jpg", capturedAt: at(1, 6, minute: 24), sha256: String(repeating: "b", count: 64))],
                               note: "Piled snow by the garage", crewNames: ["Dana", "Lee"], servicesDone: ["Plow driveway", "Salt walks"],
                               gpsPoint: VisitGPSPoint(latitude: 44.97781, longitude: -93.26502, accuracyMeters: 6, at: at(1, 6)),
                               materials: [VisitMaterialEntry(type: .rockSalt, quantity: 50, unit: .pounds, areaSqFt: 2_500)], routeRunID: runID)
        let skipped = VisitRecord(siteID: site.id, crewMemberName: "Sam", stormID: "", arrival: at(3, 7), status: .skipped(reason: "Gate locked"))
        let before = VisitRecord(siteID: site.id, crewMemberName: "Sam", stormID: "Nov 20", arrival: at(20, 5, month: 11))
        let otherVisit = VisitRecord(siteID: other.id, crewMemberName: "Sam", stormID: "Dec 1", arrival: at(1, 7))
        for r in [before, declined, done, otherVisit, skipped] { d.visitLog.append(r) }

        let runHere = RouteRunRecord(id: runID, routeName: "Crew 1", day: "2026-12-01", driverNames: ["Dana"], startedAt: at(1, 5), endedAt: at(1, 12),
                                     updatedAt: at(1, 12), stops: [RouteRunStopRecord(id: UUID(), siteID: site.id, title: "14 Elm Ave", state: .done,
                                                                                      arrivedAt: at(1, 6), finishedAt: at(1, 6, minute: 25), visitID: done.id)],
                                     trail: [RouteBreadcrumb(at: at(1, 5, minute: 30), latitude: 44.96, longitude: -93.25),
                                             RouteBreadcrumb(at: at(1, 5), latitude: 44.95, longitude: -93.24),
                                             RouteBreadcrumb(at: at(1, 6), latitude: 44.9778, longitude: -93.265)], meters: 4_000)
        let runElsewhere = RouteRunRecord(id: UUID(), routeName: "Crew 2", day: "2026-12-01", startedAt: at(1, 5), updatedAt: at(1, 9),
                                          stops: [RouteRunStopRecord(id: UUID(), siteID: other.id, title: "200 Oak", state: .done)])
        let runEarly = RouteRunRecord(id: UUID(), routeName: "Crew 1", day: "2026-11-20", startedAt: at(20, 4, month: 11), endedAt: at(20, 9, month: 11),
                                      updatedAt: at(20, 9, month: 11), stops: [RouteRunStopRecord(id: UUID(), siteID: site.id, title: "14 Elm Ave", state: .done)])
        d.routeRunRecords = [runElsewhere, runEarly, runHere]

        d.contracts = [SnowContract(siteID: site.id, season: "2026-27", terms: .perPush(rate: Money(dollars: 60)))]

        func audit(_ when: Date, _ kind: AuditEntityKind, _ id: UUID, _ field: String, _ old: String = "", _ new: String = "") -> AuditEntry {
            AuditEntry(at: when, actorName: "Owner", entityKind: kind, entityID: id, entityLabel: "x", action: .changed, field: field, oldValue: old, newValue: new)
        }
        d.auditLog = [
            audit(at(2, 10), .site, site.id, "instructions", "", "Gate code 4411"),
            audit(at(1, 1, month: 11), .customer, c.id, "phone", "", "612-555-0100"),
            audit(at(2, 11), .sitePrivate, site.id, "prices", "$50", "$60"),                 // left out: prices
            audit(at(2, 12), .sitePrivate, site.id, "documents", "", "Insurance certificate"),
            audit(at(2, 13), .site, other.id, "instructions", "", "Other property"),          // another property
            audit(at(1, 15), .storm, stormEvent.id, "actualInches", "", "4"),
            audit(at(25, 0), .site, site.id, "address", "", "later"),                         // after the packet was made
        ]
        return Sample(data: d, site: site, other: other, customer: c, done: done, skipped: skipped, declined: declined, stormRun: run, runHere: runHere)
    }

    func packet(_ s: Sample) -> ClaimPacket {
        s.data.claimPacket(siteID: s.site.id, from: at(1, 0), to: at(4, 0), now: at(5, 8), calendar: utc,
                           photoCheck: { $0.filename == "a.jpg" ? .intact : .missing })!
    }

    func testPicksTheRightRecordsInOrder() {
        let s = sample()
        let p = packet(s)
        XCTAssertEqual(p.businessName, "Ridge Plow & Lawn")
        XCTAssertEqual(p.propertyAddress, "14 Elm Ave, Minneapolis, MN")
        XCTAssertEqual(p.clientName, "Pat Miller")
        XCTAssertEqual(p.clientContact, ["612-555-0100", "pat@example.com"])
        XCTAssertEqual(p.from, at(1, 0))
        XCTAssertEqual(p.to, at(5, 0).addingTimeInterval(-0.001))                   // the whole last day
        XCTAssertEqual(p.rangeText, "Dec 1, 2026 to Dec 4, 2026")
        XCTAssertTrue(p.logVerified)

        // Visits: only this property, only in range, oldest first.
        XCTAssertEqual(p.visits.map(\.id), [s.done.id, s.skipped.id, s.declined.id])
        XCTAssertEqual(p.visits.map(\.kind), [.done, .couldNotService, .customerDeclined])
        XCTAssertEqual(p.couldNotService.map(\.id), [s.skipped.id])
        XCTAssertEqual(p.declined.map(\.id), [s.declined.id])
        XCTAssertEqual(p.photoCount, 2)
        XCTAssertEqual(p.visits[0].stormName, "Dec 1")
        XCTAssertEqual(p.visits[0].photoChecks["a.jpg"], .intact)
        XCTAssertEqual(p.visits[0].photoChecks["b.jpg"], .missing)
        let facts = p.visits[0].proof.facts
        XCTAssertEqual(facts.first { $0.label == "Crew" }?.value, "Dana, Lee")
        XCTAssertEqual(facts.first { $0.label == "Services" }?.value, "Plow driveway, Salt walks")
        XCTAssertTrue(facts.first { $0.label == "Material" }?.value.contains("per 1,000 sq ft") ?? false)    // spread rate
        XCTAssertEqual(facts.first { $0.label == "Crew note (weather)" }?.value, "Heavy snow")
        XCTAssertEqual(facts.first { $0.label == "Time on site" }?.value, "25 min")

        // Storms: the one with a visit here; not the earlier one or one for another property.
        XCTAssertEqual(p.storms.map(\.name), ["Dec 1"])
        XCTAssertEqual(p.storms.first?.visitsHere, 1)

        // Route runs: the one that touched the property in range, trail sorted by time.
        XCTAssertEqual(p.routeRuns.map(\.id), [s.runHere.id])
        XCTAssertEqual(p.routeRuns.first?.trail.first, Coordinate(latitude: 44.95, longitude: -93.24))
        XCTAssertEqual(p.routeRuns.first?.visitPoints, [Coordinate(latitude: 44.97781, longitude: -93.26502)])
        XCTAssertEqual(p.routeRuns.first?.arrivedAt, at(1, 6))
        XCTAssertEqual(p.routeRuns.first?.site, Coordinate(latitude: 44.9778, longitude: -93.265))

        // Edit history: property, client, documents and the storm; not prices, another property or later edits.
        XCTAssertEqual(p.audit.map(\.field), ["phone", "actualInches", "instructions", "documents"])
        XCTAssertEqual(p.audit.map(\.at), p.audit.map(\.at).sorted())

        // The contract's terms stand in for an agreement when there is no quote.
        XCTAssertNil(p.agreement?.content)
        XCTAssertEqual(p.agreement?.summary.first, "Season: 2026-27")
        XCTAssertTrue(p.agreement?.summary.contains { $0.hasPrefix("Terms: ") } ?? false)
        XCTAssertEqual(p.filename, "Claim-packet-14-Elm-Ave-2026-12-01-to-2026-12-04.pdf")
    }

    func testPricesCanBeLeftOut() {
        let s = sample()
        let p = s.data.claimPacket(siteID: s.site.id, from: at(1, 0), to: at(4, 0), now: at(5, 8), calendar: utc, includePrices: false)!
        XCTAssertFalse(p.agreement?.summary.contains { $0.contains("$") } ?? true)
    }

    func testRangeIsWholeDaysEitherWayRound() {
        let s = sample()
        let oneDay = s.data.claimPacket(siteID: s.site.id, from: at(3, 23), to: at(3, 1), now: at(5, 8), calendar: utc)!
        XCTAssertEqual(oneDay.visits.map(\.id), [s.skipped.id])
        let none = s.data.claimPacket(siteID: s.site.id, from: at(10, 0), to: at(12, 0), now: at(13, 0), calendar: utc)!
        XCTAssertTrue(none.visits.isEmpty)
        XCTAssertTrue(none.storms.isEmpty)
        XCTAssertNil(s.data.claimPacket(siteID: UUID(), from: at(1, 0), to: at(2, 0), now: at(3, 0)))
    }

    func testWeatherStampsAndStormWeatherAreIncluded() {
        var s = sample()
        let w = VerifiedWeather(retrievedAt: at(1, 6, minute: 30), forTime: at(1, 6),
                                station: VerifiedWeatherStation(id: "KMSP", name: "Minneapolis-St Paul", latitude: 44.88, longitude: -93.23, distanceMiles: 6.2),
                                observation: VerifiedWeatherObservation(observedAt: at(1, 5, minute: 53), temperatureF: 27, precipLastHourInches: 0.04, presentWeather: "Snow"),
                                grid: VerifiedWeatherGridEstimate(snowfallInches: 4.2, from: at(1, 2), to: at(1, 6, minute: 25), gridID: "MPX/107,71"))
        XCTAssertTrue(s.data.stampVisitWeather(visitID: s.done.id, weather: w))
        XCTAssertTrue(s.data.stampStormWeather(runID: s.stormRun.id, weather: StormVerifiedWeather(retrievedAt: at(1, 15), from: at(1, 2), to: at(1, 14),
                                                                                                  observationCount: 12, precipitationInches: 0.4)))
        let p = packet(s)
        XCTAssertEqual(p.visits[0].weather?.station?.id, "KMSP")
        XCTAssertTrue(p.visits[0].proof.weather.contains { $0.label == "NWS grid estimate" && $0.value.hasPrefix("Snowfall 4.2 in") })
        XCTAssertNotNil(p.visits[0].proof.weatherFingerprint)
        XCTAssertEqual(p.storms.first?.observed?.observationCount, 12)
        XCTAssertTrue(p.canonicalText().contains("Weather stamp \(p.visits[0].proof.weatherFingerprint!)"))
    }

    func testFingerprintCoversTheContent() {
        let s = sample()
        let a = packet(s), b = packet(s)
        XCTAssertEqual(a.fingerprint, b.fingerprint)
        XCTAssertEqual(a.fingerprint.count, 64)
        XCTAssertTrue(a.canonicalText().contains("sha256 \(String(repeating: "a", count: 64))"))
        XCTAssertTrue(a.canonicalText().contains("fingerprint \(s.data.visitLog.entries.first { $0.record.id == s.done.id }!.hash)"))
        var changed = s
        changed.data.auditLog.append(AuditEntry(at: at(3, 0), actorName: "Owner", entityKind: .site, entityID: s.site.id, entityLabel: "x",
                                                action: .changed, field: "tags", newValue: "Priority"))
        XCTAssertNotEqual(packet(changed).fingerprint, a.fingerprint)
    }

    func testPresets() {
        let now = at(7, 15)
        XCTAssertEqual(ClaimPacketPreset.last7.range(now: now, calendar: utc).from, at(1, 0))
        XCTAssertEqual(ClaimPacketPreset.last7.range(now: now, calendar: utc).to, at(7, 0))
        XCTAssertEqual(ClaimPacketPreset.thisSeason.range(now: now, calendar: utc).from, at(1, 0, month: 10))
        let last = ClaimPacketPreset.lastSeason.range(now: now, calendar: utc)
        XCTAssertEqual(utc.dateComponents([.year, .month, .day], from: last.from), DateComponents(year: 2025, month: 10, day: 1))
        XCTAssertEqual(utc.dateComponents([.year, .month, .day], from: last.to), DateComponents(year: 2026, month: 4, day: 30))
        let february = utc.date(from: DateComponents(year: 2027, month: 2, day: 10))!
        XCTAssertEqual(utc.dateComponents([.year, .month], from: ClaimPacketPreset.thisSeason.range(now: february, calendar: utc).from),
                       DateComponents(year: 2026, month: 10))
    }

    func testJPEGSize() {
        let info = ClaimPacketPDF.jpegInfo(Self.tinyJPEG)
        XCTAssertEqual(info?.width, 16)
        XCTAssertEqual(info?.height, 12)
        XCTAssertEqual(info?.components, 3)
        XCTAssertNil(ClaimPacketPDF.jpegInfo(Data("not a jpeg".utf8)))
        XCTAssertNil(ClaimPacketPDF.jpegInfo(Data([0xFF, 0xD8, 0xFF])))
    }

    func testPDFIsWellFormed() throws {
        let s = sample()
        let p = packet(s)
        let pdf = ClaimPacketPDF.make(p, photos: ["a.jpg": Self.tinyJPEG, "b.jpg": Data("broken".utf8)], maps: [s.runHere.id: Self.tinyJPEG])
        let text = String(decoding: pdf, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("%PDF-1.4"))
        XCTAssertTrue(text.hasSuffix("%%EOF\n"))
        XCTAssertEqual(text.components(separatedBy: "/Subtype /Image").count - 1, 2)    // one photo and one map; the broken one is a box
        XCTAssertTrue(text.contains("/Filter /DCTDecode"))
        XCTAssertTrue(pdf.range(of: Self.tinyJPEG) != nil)                               // the JPEG bytes are embedded as they are
        XCTAssertTrue(text.contains("Proof of service: claim packet"))
        XCTAssertTrue(text.contains(p.fingerprint))
        XCTAssertTrue(text.contains("Customer declined service: Not needed today"))
        XCTAssertTrue(text.contains("Could not service: Gate locked"))

        // Page count matches, and every object offset in the cross-reference table points at its object.
        let pages = text.components(separatedBy: "/Type /Page ").count - 1
        XCTAssertGreaterThanOrEqual(pages, 7)                                            // cover and six sections
        XCTAssertTrue(text.contains("/Count \(pages)"))
        XCTAssertTrue(text.contains("Page 1 of \(pages)"))
        let bytes = [UInt8](pdf)
        let startxref = try XCTUnwrap(text.range(of: "startxref\n", options: .backwards))
        let xrefOffset = Int(text[startxref.upperBound...].prefix { $0.isNumber })!
        XCTAssertEqual(String(decoding: bytes[xrefOffset..<xrefOffset + 4], as: UTF8.self), "xref")
        let table = String(decoding: bytes[xrefOffset...], as: UTF8.self).split(separator: "\n")
        let count = Int(table[1].split(separator: " ")[1])!
        for i in 1..<count {
            let offset = Int(table[2 + i].prefix(10))!
            XCTAssertEqual(String(decoding: bytes[offset..<offset + "\(i) 0 obj".utf8.count], as: UTF8.self), "\(i) 0 obj")
        }
    }

    func testEmptyPacketStillMakesAPDF() {
        var d = AppData()
        let c = Customer(name: "New client")
        let site = Site(customerID: c.id, address: "1 Main St")
        d.customers = [c]
        d.sites = [site]
        let p = d.claimPacket(siteID: site.id, from: at(1, 0), to: at(2, 0), now: at(3, 0), calendar: utc)!
        XCTAssertNil(p.agreement)
        let pdf = String(decoding: ClaimPacketPDF.make(p), as: UTF8.self)
        XCTAssertTrue(pdf.contains("No agreement or contract is on file"))
        XCTAssertTrue(pdf.contains("No visits logged at this property in this range."))
        XCTAssertTrue(pdf.hasSuffix("%%EOF\n"))
    }

    /// Writes a full sample packet for a look (set CLAIM_PACKET_SAMPLE_DIR to a folder with photo1.jpg, photo2.jpg and map.jpg).
    func testWriteSamplePacketWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["CLAIM_PACKET_SAMPLE_DIR"] else { throw XCTSkip("Set CLAIM_PACKET_SAMPLE_DIR to write a sample") }
        let folder = URL(fileURLWithPath: dir)
        var s = sample()
        let photo1 = try Data(contentsOf: folder.appendingPathComponent("photo1.jpg"))
        let photo2 = try Data(contentsOf: folder.appendingPathComponent("photo2.jpg"))
        let map = try Data(contentsOf: folder.appendingPathComponent("map.jpg"))
        // Real hashes for the sample photos.
        var log = VisitLog()
        for e in s.data.visitLog.entries {
            var r = e.record
            if r.id == s.done.id {
                r.photos = [PhotoRef.make(imageData: photo1, kind: .before, capturedAt: at(1, 6)), PhotoRef.make(imageData: photo2, kind: .after, capturedAt: at(1, 6, minute: 24))]
            }
            log.append(r)
        }
        s.data.visitLog = log
        let w = VerifiedWeather(retrievedAt: at(1, 6, minute: 31), forTime: at(1, 6),
                                station: VerifiedWeatherStation(id: "KMSP", name: "Minneapolis-St Paul International Airport", latitude: 44.88, longitude: -93.23, distanceMiles: 6.2),
                                observation: VerifiedWeatherObservation(observedAt: at(1, 5, minute: 53), temperatureF: 26.6, precipLastHourInches: 0.04,
                                                                        precipLast3HoursInches: 0.11, precipLast6HoursInches: 0.2, snowDepthInches: 3, presentWeather: "Snow", windMph: 12),
                                grid: VerifiedWeatherGridEstimate(snowfallInches: 4.2, from: at(1, 2), to: at(1, 6, minute: 25), gridID: "MPX/107,71"))
        s.data.stampVisitWeather(visitID: s.done.id, weather: w)
        s.data.stampVisitWeather(visitID: s.skipped.id, weather: .notAvailable("No station report within 90 minutes of the visit (tried KMSP, KSTP, KFCM). The forecast grid no longer covers this time.", forTime: at(3, 7), retrievedAt: at(3, 9)))
        if let i = s.data.stormRuns.firstIndex(where: { $0.id == s.stormRun.id }) {
            s.data.stormRuns[i].dispatchForecast = StormDispatchForecast.make(report: WeatherReport.sampleWinterStorm(now: at(1, 2), calendar: utc), now: at(1, 2))
            s.data.stormRuns[i].verifiedWeather = StormVerifiedWeather(retrievedAt: at(1, 15), from: at(1, 2), to: at(1, 14),
                                                                       station: VerifiedWeatherStation(id: "KMSP", name: "Minneapolis-St Paul International Airport", latitude: 44.88, longitude: -93.23, distanceMiles: 6.2),
                                                                       observationCount: 14, precipitationInches: 0.41, minTemperatureF: 24, maxTemperatureF: 29,
                                                                       maxSnowDepthInches: 5, conditions: ["Light Snow", "Snow", "Heavy Snow"],
                                                                       grid: VerifiedWeatherGridEstimate(snowfallInches: 5.1, from: at(1, 2), to: at(1, 14), gridID: "MPX/107,71"))
        }
        let p = s.data.claimPacket(siteID: s.site.id, from: at(1, 0), to: at(4, 0), now: at(5, 8), calendar: utc, photoCheck: { _ in .intact })!
        let names = p.visits[0].record.photos.map(\.filename)
        let pdf = ClaimPacketPDF.make(p, photos: [names[0]: photo1, names[1]: photo2], maps: [s.runHere.id: map])
        try pdf.write(to: folder.appendingPathComponent("packet.pdf"))
    }
}
