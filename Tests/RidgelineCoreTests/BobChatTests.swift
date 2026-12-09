import XCTest
@testable import RidgelineCore

final class BobChatTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }()
    private let locale = Locale(identifier: "en_US")

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// Newer ICU puts a narrow no-break space before AM/PM; the words are what matter here.
    private func line(_ date: Date, now: Date) -> String {
        BobChat.timeLine(date, now: now, calendar: calendar, locale: locale)
            .replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testTimeLinesReadLikeMessages() {
        let now = at(2026, 12, 9, 21, 45)
        XCTAssertEqual(line(at(2026, 12, 9, 21, 38), now: now), "Today 9:38 PM")
        XCTAssertEqual(line(at(2026, 12, 8, 7, 5), now: now), "Yesterday 7:05 AM")
        XCTAssertEqual(line(at(2026, 12, 5, 13, 0), now: now), "Saturday 1:00 PM")
        XCTAssertEqual(line(at(2026, 11, 20, 9, 30), now: now), "Nov 20 9:30 AM")
        XCTAssertEqual(line(at(2025, 12, 3, 9, 30), now: now), "Dec 3, 2025 9:30 AM")
    }

    func testBubblesFromOneSenderGroupAndATimeLineStartsEachPause() {
        let t = at(2026, 12, 9, 9, 0)
        let lines: [(sender: BobChat.Sender, date: Date)] = [
            (.me, t),                                  // 0: first line, time shown
            (.bob, t.addingTimeInterval(8)),           // 1: Bob's answer
            (.bob, t.addingTimeInterval(20)),          // 2: and a second bubble: same group as 1
            (.system, t.addingTimeInterval(30)),       // 3: a note, on its own
            (.system, t.addingTimeInterval(31)),       // 4: notes never group
            (.me, t.addingTimeInterval(60)),           // 5
            (.me, t.addingTimeInterval(61)),           // 6: same group as 5
            (.me, t.addingTimeInterval(20 * 60)),      // 7: after a pause: new time line and new group
        ]
        let p = BobChat.placements(lines)
        XCTAssertEqual(p.map(\.showsTime), [true, false, false, false, false, false, false, true])
        XCTAssertEqual(p.map(\.startsGroup), [true, true, false, true, true, true, false, true])
        XCTAssertEqual(p.map(\.endsGroup), [true, false, true, true, true, false, true, true])
        XCTAssertTrue(BobChat.placements([]).isEmpty)
    }

    func testSameSenderAfterSixMinutesStartsANewGroupWithoutATimeLine() {
        let t = at(2026, 12, 9, 9, 0)
        let p = BobChat.placements([(.me, t), (.me, t.addingTimeInterval(6 * 60))])
        XCTAssertEqual(p, [BobChat.Placement(showsTime: true, startsGroup: true, endsGroup: true),
                           BobChat.Placement(showsTime: false, startsGroup: true, endsGroup: true)])
    }

    func testChangesGetTheRightCard() {
        XCTAssertEqual(BobChat.changeKind("Created invoice INV-0004 for Pat Miller"), .invoice)
        XCTAssertEqual(BobChat.changeKind("Created draft INV-0005 for $45.00."), .invoice)
        XCTAssertEqual(BobChat.changeKind("Recorded $45.00 on INV-0004 (cash). It is now paid in full."), .payment)
        XCTAssertEqual(BobChat.changeKind("Added Pat Miller."), .client)
        XCTAssertEqual(BobChat.changeKind("Added Sam's Auto as a lead."), .client)
        XCTAssertEqual(BobChat.changeKind("Created job \"Plow driveway\" for Fri, Dec 11 at 6:00 AM"), .job)
        XCTAssertEqual(BobChat.changeKind("Marked \"Plow driveway\" done."), .job)
        XCTAssertEqual(BobChat.changeKind("Marked the message as read."), .request)
        XCTAssertEqual(BobChat.changeKind("Something else happened"), .other)
    }

    func testAllowanceLineOnlyWhenLowOrUsedUp() {
        XCTAssertFalse(BobChat.showsAllowanceLine(usedPercent: nil))
        XCTAssertFalse(BobChat.showsAllowanceLine(usedPercent: 0))
        XCTAssertFalse(BobChat.showsAllowanceLine(usedPercent: 79))
        XCTAssertTrue(BobChat.showsAllowanceLine(usedPercent: 80))
        XCTAssertTrue(BobChat.showsAllowanceLine(usedPercent: 100))
        XCTAssertTrue(BobChat.showsAllowanceLine(usedPercent: 140))
    }

    func testBobIsNamedAndIntroducesHimself() {
        XCTAssertEqual(BobChat.name, "Bob")
        XCTAssertTrue(BobChat.intro.hasPrefix("Hi, I'm Bob."))
        XCTAssertTrue(AssistantPrompt.system.contains("You are Bob"))
    }
}
