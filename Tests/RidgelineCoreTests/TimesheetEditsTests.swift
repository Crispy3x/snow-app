import XCTest
@testable import RidgelineCore

final class TimesheetEditsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let site = UUID()
    private let otherSite = UUID()
    private var now: Date { t0 + 86_400 }

    private func sample() -> (AppData, UUID) {
        var d = AppData()
        let e = TimeEntry(memberName: "Dana", start: t0, end: t0 + 12 * 3600, siteID: site)
        d.timeEntries = [e]
        return (d, e.id)
    }

    // MARK: edit

    func testEditRecordsWhoWhenWhyAndBeforeAfter() throws {
        var (d, id) = sample()
        try d.editTimeEntry(id: id, start: t0 - 120, end: t0 + 8 * 3600, siteID: otherSite, by: "Owner", reason: "  Forgot to clock out  ", now: now)
        let e = d.timeEntries[0]
        XCTAssertEqual(e.start, t0 - 120)
        XCTAssertEqual(e.end, t0 + 8 * 3600)
        XCTAssertEqual(e.siteID, otherSite)
        XCTAssertTrue(e.isEdited)
        let a = try XCTUnwrap(e.adjustments.last)
        XCTAssertEqual(a.kind, .edited)
        XCTAssertEqual(a.by, "Owner")
        XCTAssertEqual(a.reason, "Forgot to clock out")
        XCTAssertEqual(a.at, now)
        XCTAssertEqual(a.oldStart, t0)
        XCTAssertEqual(a.oldEnd, t0 + 12 * 3600)
        XCTAssertEqual(a.newStart, t0 - 120)
        XCTAssertEqual(a.newEnd, t0 + 8 * 3600)
        XCTAssertEqual(a.oldSiteID, site)
        XCTAssertEqual(a.newSiteID, otherSite)
        // A second change adds to the history; nothing is overwritten.
        try d.editTimeEntry(id: id, start: t0, end: t0 + 8 * 3600, siteID: otherSite, by: "Dana Manager", reason: "Typo", now: now + 60)
        XCTAssertEqual(d.timeEntries[0].adjustments.count, 2)
        XCTAssertEqual(d.timeEntries[0].adjustments[0].reason, "Forgot to clock out")
        XCTAssertEqual(d.timeEntries[0].adjustments[1].oldStart, t0 - 120)
    }

    func testEditCanReopenOrCloseAShift() throws {
        var (d, id) = sample()
        try d.editTimeEntry(id: id, start: t0, end: nil, siteID: site, by: "Owner", reason: "Still working", now: now)
        XCTAssertNil(d.timeEntries[0].end)
        XCTAssertEqual(d.timeEntries[0].adjustments.last?.oldEnd, t0 + 12 * 3600)
        XCTAssertNil(d.timeEntries[0].adjustments.last?.newEnd)
    }

    func testEditRulesAreChecked() {
        var (d, id) = sample()
        _ = id
        func attempt(_ start: Date, _ end: Date?, reason: String = "fix", siteID: UUID? = nil) -> TimesheetEditError? {
            do { try d.editTimeEntry(id: id, start: start, end: end, siteID: siteID ?? site, by: "Owner", reason: reason, now: now); return nil }
            catch { return error as? TimesheetEditError }
        }
        XCTAssertEqual(attempt(t0, t0 + 3600, reason: "   "), .reasonRequired)
        XCTAssertEqual(attempt(t0 + 3600, t0), .endBeforeStart)
        XCTAssertEqual(attempt(t0, t0), .endBeforeStart)
        XCTAssertEqual(attempt(t0, now + 60), .inFuture)
        XCTAssertEqual(attempt(now + 60, nil), .inFuture)
        XCTAssertEqual(attempt(t0 - 7200, t0 + 23 * 3600), .tooLong)
        XCTAssertEqual(attempt(t0, t0 + 12 * 3600), .nothingChanged)
        XCTAssertThrowsError(try d.editTimeEntry(id: UUID(), start: t0, end: nil, siteID: nil, by: "Owner", reason: "x", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .notFound)
        }
        // Nothing failed changed anything.
        XCTAssertTrue(d.timeEntries[0].adjustments.isEmpty)
        XCTAssertEqual(d.timeEntries[0].end, t0 + 12 * 3600)
    }

    func testNoOverlapWithTheSamePersonsOtherShifts() throws {
        var (d, id) = sample()
        let later = TimeEntry(memberName: " dana ", start: t0 + 13 * 3600, end: t0 + 15 * 3600)
        let someoneElse = TimeEntry(memberName: "Sam", start: t0 + 12 * 3600, end: t0 + 16 * 3600)
        d.timeEntries += [later, someoneElse]
        XCTAssertThrowsError(try d.editTimeEntry(id: id, start: t0, end: t0 + 14 * 3600, siteID: site, by: "Owner", reason: "x", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .overlaps)
        }
        // Touching end to start is fine, and other people's shifts don't matter.
        XCTAssertNoThrow(try d.editTimeEntry(id: id, start: t0, end: t0 + 13 * 3600, siteID: site, by: "Owner", reason: "x", now: now))
    }

    // MARK: missed punch

    func testMissedPunchIsAddedAndMarked() throws {
        var (d, _) = sample()
        let e = try d.addMissedPunch(member: " Sam ", start: t0 + 3600, end: t0 + 5 * 3600, siteID: site, by: "Owner", reason: "Forgot to clock in", now: now)
        XCTAssertEqual(e.memberName, "Sam")
        XCTAssertTrue(e.isEdited)
        XCTAssertEqual(e.adjustments.count, 1)
        XCTAssertEqual(e.adjustments[0].kind, .added)
        XCTAssertEqual(e.adjustments[0].newStart, t0 + 3600)
        XCTAssertEqual(e.adjustments[0].newEnd, t0 + 5 * 3600)
        XCTAssertEqual(d.timeEntries.count, 2)
        // It counts on the timesheet like any shift.
        XCTAssertEqual(Timesheet.totalHours(d.timeEntries, member: "Sam", from: t0, to: now, now: now), 4, accuracy: 0.001)
    }

    func testMissedPunchRules() {
        var (d, _) = sample()
        XCTAssertThrowsError(try d.addMissedPunch(member: "  ", start: t0, end: t0 + 60, siteID: nil, by: "Owner", reason: "x", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .emptyName)
        }
        XCTAssertThrowsError(try d.addMissedPunch(member: "Sam", start: t0, end: t0 + 60, siteID: nil, by: "Owner", reason: "", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .reasonRequired)
        }
        XCTAssertThrowsError(try d.addMissedPunch(member: "Dana", start: t0 + 3600, end: t0 + 7200, siteID: nil, by: "Owner", reason: "x", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .overlaps)
        }
        d.timeEntries.append(TimeEntry(memberName: "Sam", start: now - 600))
        XCTAssertThrowsError(try d.addMissedPunch(member: "Sam", start: now - 7200, end: nil, siteID: nil, by: "Owner", reason: "x", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .alreadyOpen)
        }
        XCTAssertEqual(d.timeEntries.count, 2)
    }

    // MARK: delete

    func testDeleteKeepsARecordWithTheReason() throws {
        var (d, id) = sample()
        XCTAssertThrowsError(try d.deleteTimeEntry(id: id, by: "Owner", reason: " ", now: now)) {
            XCTAssertEqual($0 as? TimesheetEditError, .reasonRequired)
        }
        try d.deleteTimeEntry(id: id, by: "Owner", reason: "Clocked in by mistake", now: now)
        XCTAssertTrue(d.timeEntries.isEmpty)
        XCTAssertEqual(d.deletedTimeEntries.count, 1)
        let a = try XCTUnwrap(d.deletedTimeEntries[0].adjustments.last)
        XCTAssertEqual(a.kind, .deleted)
        XCTAssertEqual(a.reason, "Clocked in by mistake")
        XCTAssertEqual(a.oldStart, t0)
        XCTAssertEqual(a.oldEnd, t0 + 12 * 3600)
        XCTAssertEqual(a.at, now)
        // Off the timesheet and pay owed.
        XCTAssertEqual(Timesheet.totalHours(d.timeEntries, member: "Dana", from: t0, to: now, now: now), 0)
        // Survives a save and load.
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.deletedTimeEntries, d.deletedTimeEntries)
    }

    // MARK: who may edit, and old files

    func testOnlyOwnersAndManagersMayEdit() {
        var d = AppData()
        let crew = TeamMember(name: "Dana", role: .crewMember, createdAt: t0)
        let manager = TeamMember(name: "Max", role: .manager, createdAt: t0)
        d.team = [crew, manager]
        XCTAssertTrue(d.canEditTimesheets)            // owner
        XCTAssertEqual(d.editorName, "Owner")
        d.session = AppSession(role: .employee, memberID: crew.id, startedAt: t0)
        XCTAssertFalse(d.canEditTimesheets)
        d.session = AppSession(role: .employee, memberID: manager.id, startedAt: t0)
        XCTAssertTrue(d.canEditTimesheets)
        XCTAssertEqual(d.editorName, "Max")
    }

    func testOldAdjustmentJSONStillLoads() throws {
        let old = #"{"by":"Owner","reason":"forgot","at":0,"oldStart":0}"#
        let a = try JSONDecoder().decode(TimeAdjustment.self, from: Data(old.utf8))
        XCTAssertEqual(a.reason, "forgot")
        XCTAssertNil(a.kind)
        XCTAssertNil(a.newStart)
        XCTAssertNil(a.oldEnd)
        // The older helper still works and now records before and after.
        let e = TimeEntry(memberName: "Dana", start: t0).adjusted(newStart: t0, newEnd: t0 + 60, by: "Owner", reason: "x", at: t0 + 99)
        XCTAssertEqual(e.adjustments[0].kind, .edited)
        XCTAssertEqual(e.adjustments[0].newEnd, t0 + 60)
    }
}
