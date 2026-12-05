import XCTest
@testable import RidgelineCore

/// The website tracker sign-in hashes (PortalLookup.swift). The vector is the same one server/test/lookup.test.mjs uses,
/// so the phone and the server agree on every byte.
final class PortalLookupTests: XCTestCase {
    private let salt = "0123456789abcdef0123456789abcdef"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private let vector = "ab508baedc83fe128f13848a6210cf0da0fc9ee4a8ffa58aad168f5ac2765649"

    func testEmailIsTrimmedAndLowercasedButDotsAndPlusTagsAreKept() {
        XCTAssertEqual(PortalLookup.normalizeEmail("  Pat.Miller@Example.COM "), "pat.miller@example.com")
        XCTAssertEqual(PortalLookup.normalizeEmail("jose+snow@example.com"), "jose+snow@example.com")
        XCTAssertEqual(PortalLookup.normalizeEmail("patmiller@example.com"), "patmiller@example.com")
        XCTAssertNotEqual(PortalLookup.normalizeEmail("pat.miller@example.com"), PortalLookup.normalizeEmail("patmiller@example.com"))
        for bad in ["", "   ", "pat", "@example.com", "pat@", "pat miller@example.com", "a@" + String(repeating: "b", count: 260)] {
            XCTAssertEqual(PortalLookup.normalizeEmail(bad), "", bad)
        }
    }

    func testHouseNumberIsTheLeadingDigitsOfTheAddress() {
        XCTAssertEqual(PortalLookup.houseNumber("14B Elm Ave"), "14")
        XCTAssertEqual(PortalLookup.houseNumber("  221 Baker St"), "221")
        XCTAssertEqual(PortalLookup.houseNumber("Elm Ave 14"), "")
    }

    func testHashMatchesTheKnownVectorTheServerTestUses() {
        // sha256("0123456789abcdef0123456789abcdef|pat.miller@example.com|14"), the same as server/test/lookup.test.mjs.
        XCTAssertEqual(PortalLookup.lookup(salt: salt, email: "pat.miller@example.com", houseNumber: "14"), vector)
        XCTAssertEqual(PortalLookup.lookup(salt: salt, email: " Pat.Miller@EXAMPLE.com", houseNumber: "14"), vector)
        XCTAssertNotEqual(PortalLookup.lookup(salt: salt, email: "patmiller@example.com", houseNumber: "14"), vector)
        XCTAssertNil(PortalLookup.lookup(salt: "short", email: "pat.miller@example.com", houseNumber: "14"))
        XCTAssertNil(PortalLookup.lookup(salt: salt, email: "pat.miller@example.com", houseNumber: ""))
        XCTAssertNil(PortalLookup.lookup(salt: salt, email: "", houseNumber: "14"))
        let c = Customer(name: "Pat Miller", email: "Pat.Miller@example.com")
        XCTAssertEqual(PortalLookup.lookup(salt: salt, customer: c, site: Site(customerID: c.id, address: "14B Elm Ave", triggerInches: 2)), vector)
        XCTAssertNil(PortalLookup.lookup(salt: salt, customer: Customer(name: "No Email"), site: Site(customerID: c.id, address: "14 Elm Ave", triggerInches: 2)))
    }

    func testSaltIsMadeOnceAndIsThirtyTwoHexCharacters() {
        var d = AppData()
        XCTAssertEqual(d.portalLookupSalt, "")
        d.ensurePortalLookupSalt()
        let first = d.portalLookupSalt
        XCTAssertTrue(PortalLookup.isSalt(first))
        d.ensurePortalLookupSalt()
        XCTAssertEqual(d.portalLookupSalt, first)
        XCTAssertNotEqual(PortalLookup.newSalt(), PortalLookup.newSalt())
    }

    func testSaltSurvivesSavingAndTheOldTrackerNameStillLoads() throws {
        var d = AppData()
        d.portalLookupSalt = salt
        var c = Customer(name: "Lakeside Clinic")
        c.portalLastName = "Lakeside"                       // no longer used for sign-in, but kept in saved files
        d.customers = [c]
        let back = try JSONDecoder().decode(AppData.self, from: try JSONEncoder().encode(d))
        XCTAssertEqual(back.portalLookupSalt, salt)
        XCTAssertEqual(back.customers[0].portalLastName, "Lakeside")
        let old = try JSONDecoder().decode(AppData.self, from: Data(#"{"customers":[{"id":"\#(UUID().uuidString)","name":"Pat"}]}"#.utf8))
        XCTAssertEqual(old.portalLookupSalt, "")
        XCTAssertEqual(old.customers[0].portalLastName, "")
    }

    func testSnapshotCarriesTheHashSaltAndReviewLinkButNeverTheEmail() throws {
        var d = AppData()
        d.companyName = "Ridge Plow"
        d.portalLookupSalt = salt
        d.profile.reviewLink = "https://g.page/r/ridgeplow/review"
        let c = Customer(name: "Pat Miller", email: "pat.miller@example.com")
        let s = Site(customerID: c.id, address: "14B Elm Ave", latitude: 44.97, longitude: -93.26, priority: 3, triggerInches: 2)
        let other = Customer(name: "Lee Park")                // no email: no hash, the private link still works
        let s2 = Site(customerID: other.id, address: "9 Oak St", priority: 3, triggerInches: 2)
        d.customers = [c, other]; d.sites = [s, s2]
        d.ensurePortalLinks(now: t0)
        let storm = StormEvent(name: "Nov 18", start: t0, forecastInches: 4)
        let snap = PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 4, servedSiteIDs: [s.id, s2.id], visitStormName: "Nov 18",
                                               now: t0, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(snap.lookupSalt, salt)
        XCTAssertEqual(snap.reviewURL, "https://g.page/r/ridgeplow/review")
        XCTAssertEqual(snap.sites.first { $0.label == "14B Elm Ave" }?.lookup, vector)
        XCTAssertNil(snap.sites.first { $0.label == "9 Oak St" }?.lookup)
        XCTAssertEqual(snap.sites.count, 2)
        let json = String(data: try JSONEncoder().encode(snap), encoding: .utf8)!
        for key in ["lookupSalt", "reviewURL", "\"lookup\""] { XCTAssertTrue(json.contains(key), key) }
        for secret in ["pat.miller", "example.com", "Pat Miller", "Miller", "lookupName", "Lee Park"] { XCTAssertFalse(json.contains(secret), secret) }

        // A review link that fails the ReviewLink rules is not sent; without a salt no hashes are sent.
        d.profile.reviewLink = "https://evil.example.com/review"
        d.portalLookupSalt = ""
        let plain = PortalSnapshotBuilder.build(data: d, storm: storm, forecastInches: 4, servedSiteIDs: [s.id], visitStormName: "Nov 18",
                                                now: t0, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertNil(plain.reviewURL)
        XCTAssertNil(plain.lookupSalt)
        XCTAssertTrue(plain.sites.allSatisfy { $0.lookup == nil })
    }
}
