import XCTest
@testable import RidgelineCore

final class ReleaseNotesTests: XCTestCase {
    private func note(_ id: String, _ version: String, daysAgo: Double = 0) -> ReleaseNote {
        ReleaseNote(id: id, version: version, date: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400),
                    headline: id, body: "", symbol: "star", art: .sky)
    }

    // MARK: version numbers

    func testVersionsCompareNumberByNumber() throws {
        func v(_ s: String) throws -> AppVersion { try XCTUnwrap(AppVersion(s)) }
        XCTAssertLessThan(try v("3.0.0"), try v("3.10.0"))
        XCTAssertLessThan(try v("3.9.0"), try v("3.10.0"))
        XCTAssertLessThan(try v("2.51.0"), try v("3.0.0"))
        XCTAssertLessThan(try v("3.0.0"), try v("3.0.1"))
        XCTAssertEqual(try v("3.0"), try v("3.0.0"))
        XCTAssertEqual(try v("3"), try v("3.0.0"))
        XCTAssertFalse(try v("3.0.0") < v("3.0"))
        XCTAssertEqual(try v("3.1.0-beta").description, "3.1.0")
        XCTAssertEqual(try v(" 3.2.1 (42)").description, "3.2.1")
        XCTAssertEqual(Set([try v("3.0"), try v("3.0.0")]).count, 1)
    }

    func testTextThatIsNotAVersion() {
        XCTAssertNil(AppVersion(""))
        XCTAssertNil(AppVersion("beta"))
        XCTAssertNil(AppVersion("3..1"))
        XCTAssertNil(AppVersion("."))
    }

    // MARK: which notes are new

    func testUnseenKeepsOnlyNotesNewerThanLastSeen() {
        let notes = [note("a", "3.10.0"), note("b", "3.9.0"), note("c", "3.0.0"), note("d", "2.5.0")]
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: "3.0.0", current: "3.10.0", notes: notes).map(\.id), ["a", "b"])
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: "3.9.0", current: "3.10.0", notes: notes).map(\.id), ["a"])
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: "3.10.0", current: "3.10.0", notes: notes), [])
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: nil, current: "3.10.0", notes: notes).count, 4)
    }

    func testUnseenSkipsNotesForALaterVersion() {
        let notes = [note("next", "3.1.0"), note("now", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: "2.0.0", current: "3.0.0", notes: notes).map(\.id), ["now"])
    }

    func testUnseenIsNewestFirstWhateverTheCatalogOrder() {
        let notes = [note("old", "3.0.0"), note("new", "3.10.0"), note("mid", "3.2.0")]
        XCTAssertEqual(ReleaseNotes.unseen(lastSeen: nil, current: "4.0.0", notes: notes).map(\.id), ["new", "mid", "old"])
    }

    func testSameVersionKeepsCatalogOrder() {
        let notes = [note("first", "3.0.0"), note("second", "3.0.0"), note("third", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.sorted(notes).map(\.id), ["first", "second", "third"])
    }

    // MARK: what happens at launch

    func testFreshInstallRecordsTheVersionAndShowsNothing() {
        let notes = [note("a", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: nil, current: "3.0.0", hadDataBefore: false, notes: notes), .recordOnly("3.0.0"))
    }

    func testUpdateFromBeforeWhatsNewShowsEverything() {
        let notes = [note("a", "3.0.0"), note("b", "2.0.0")]
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: nil, current: "3.0.0", hadDataBefore: true, notes: notes), .show(notes, version: "3.0.0"))
    }

    func testUpdateShowsOnlyTheNewNotes() {
        let notes = [note("new", "3.1.0"), note("old", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: "3.0.0", current: "3.1.0", hadDataBefore: true, notes: notes),
                       .show([notes[0]], version: "3.1.0"))
    }

    func testNothingNewShowsNothing() {
        let notes = [note("a", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: "3.0.0", current: "3.0.0", hadDataBefore: true, notes: notes), .nothing)
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: "3.10.0", current: "3.9.0", hadDataBefore: true, notes: notes), .nothing)
    }

    func testUpdateWithoutNotesJustMovesTheVersionOn() {
        let notes = [note("a", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.decide(lastSeen: "3.0.0", current: "3.0.1", hadDataBefore: true, notes: notes), .recordOnly("3.0.1"))
    }

    func testCurrentVersionIsTheNewestOfAppAndNotes() {
        let notes = [note("a", "3.0.0")]
        XCTAssertEqual(ReleaseNotes.currentVersion(appVersion: "0.1.0", notes: notes), "3.0.0")
        XCTAssertEqual(ReleaseNotes.currentVersion(appVersion: "3.10.0", notes: notes), "3.10.0")
        XCTAssertEqual(ReleaseNotes.currentVersion(appVersion: nil, notes: notes), "3.0.0")
        XCTAssertEqual(ReleaseNotes.currentVersion(appVersion: nil, notes: []), "0")
    }

    // MARK: the catalog

    func testCatalogIsWellFormed() {
        let all = ReleaseNotes.all
        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids must be unique")
        for n in all {
            XCTAssertNotNil(n.appVersion, n.id)
            XCTAssertFalse(n.headline.isEmpty, n.id)
            XCTAssertFalse(n.body.isEmpty, n.id)
            XCTAssertFalse(n.symbol.isEmpty, n.id)
            if let a = n.action { XCTAssertFalse(a.label.isEmpty, n.id) }
        }
        XCTAssertEqual(ReleaseNotes.sorted(all), all, "keep the catalog newest first")
    }

    func testTheSavedRoutesCardOpensTheSavedRoutes() {
        let card = ReleaseNotes.all.first { $0.id == "3.0.0-saved-routes" }
        XCTAssertEqual(card?.action?.destination, .savedRoutes)
        XCTAssertTrue(card?.body.contains("Crew 1") ?? false)
        XCTAssertTrue(card?.body.contains("purple star") ?? false)
    }

    func testRelativeDates() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = ReleaseNotes.day(2026, 12, 21)
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2026, 12, 21), now: now, calendar: cal), "Today")
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2026, 12, 20), now: now, calendar: cal), "Yesterday")
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2026, 12, 7), now: now, calendar: cal), "14 days ago")
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2026, 9, 1), now: now, calendar: cal), "3 months ago")
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2024, 12, 1), now: now, calendar: cal), "2 years ago")
        XCTAssertEqual(ReleaseNotes.relativeDate(ReleaseNotes.day(2027, 1, 1), now: now, calendar: cal), "Today")
    }
}
