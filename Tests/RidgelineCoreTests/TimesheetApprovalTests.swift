import XCTest
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 7: weekly timesheets, submitted, approved and locked, corrections after approval, exports.

final class TimesheetApprovalTests: XCTestCase {
    private lazy var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        return c
    }()
    /// Monday Jan 4 2027, 00:00 local.
    private lazy var monday: Date = cal.date(from: DateComponents(year: 2027, month: 1, day: 4))!
    private lazy var dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: monday, hourlyRate: Money(dollars: 22))
    private lazy var lee = TeamMember(name: "Lee Park", role: .crewLead, status: .active, createdAt: monday)
    private lazy var mgr = TeamMember(name: "Morgan", role: .manager, status: .active, createdAt: monday)

    private func at(_ day: Int, _ hour: Int) -> Date { monday + Double(day) * 86_400 + Double(hour) * 3600 }

    private func data() -> AppData {
        var d = AppData()
        d.team = [dana, lee, mgr]
        d.timeEntries = [TimeEntry(memberName: "Dana Reyes", start: at(0, 6), end: at(0, 14), memberID: dana.id),
                         TimeEntry(memberName: "Dana Reyes", start: at(1, 6), end: at(1, 10), memberID: dana.id, crewLead: "Lee Park", crewLeadID: lee.id),
                         TimeEntry(memberName: "Lee Park", start: at(1, 6), end: at(1, 12), memberID: lee.id)]
        return d
    }

    private func as_(_ d: AppData, _ m: TeamMember) -> AppData {
        var c = d
        c.session = AppSession(role: .employee, memberID: m.id, startedAt: monday)
        return c
    }

    func testWeekStartsOnMondayAndRowsGroupEachPerson() {
        let d = data()
        XCTAssertEqual(d.timesheetWeekKey(d.timesheetWeekStart(for: at(3, 12))), "2027-01-04")
        let rows = d.timesheetWeekRows(weekStart: monday, now: at(8, 0))
        XCTAssertEqual(rows.map(\.name), ["Dana Reyes", "Lee Park"])
        XCTAssertEqual(rows[0].hours, 12)
        XCTAssertEqual(rows[0].clockedInBy, ["Lee Park"])
        XCTAssertEqual(rows[0].status, .open)
    }

    func testCrewSubmitsOwnWeekOnlyAndManagerApprovesAndItLocks() throws {
        var crew = as_(data(), dana)
        XCTAssertThrowsError(try crew.submitTimesheet(person: "Lee Park", weekStart: monday, by: "Dana Reyes", now: at(5, 0))) {
            XCTAssertEqual($0 as? TimesheetApprovalError, .notAllowed)
        }
        try crew.submitTimesheet(person: "Dana Reyes", weekStart: monday, by: "Dana Reyes", now: at(5, 0))
        XCTAssertEqual(crew.timesheetWeek(person: "Dana Reyes", weekStart: monday)?.status, .submitted)
        XCTAssertThrowsError(try crew.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Dana Reyes", now: at(5, 0)))

        var m = as_(crew, mgr)
        try m.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", now: at(7, 9))
        let w = try XCTUnwrap(m.timesheetWeek(person: "Dana Reyes", weekStart: monday))
        XCTAssertTrue(w.isLocked)
        XCTAssertEqual(w.approvedHours, 12)
        XCTAssertEqual(w.approved?.count, 2)
        XCTAssertEqual(w.approvedBy, "Morgan")
        XCTAssertTrue(m.isTimeEntryLocked(m.timeEntries[0]))
        XCTAssertFalse(m.isTimeEntryLocked(m.timeEntries[2]))
        XCTAssertThrowsError(try m.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", now: at(7, 10))) {
            XCTAssertEqual($0 as? TimesheetApprovalError, .alreadyApproved)
        }
        let audit = m.auditLog.filter { $0.entityKind == .timesheet }
        XCTAssertEqual(audit.count, 2, "submitted and approved are in the edit log")
        XCTAssertTrue(audit.contains { $0.actorName == "Morgan" })
    }

    func testCorrectionAfterApprovalIsAnAdjustmentAndTheApprovedCopyStays() throws {
        var m = as_(data(), mgr)
        try m.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", now: at(8, 0))
        let id = m.timeEntries[0].id
        XCTAssertThrowsError(try m.editTimeEntry(id: id, start: at(0, 6), end: at(0, 15), siteID: nil, by: "Morgan", reason: "", now: at(9, 0)))
        try m.editTimeEntry(id: id, start: at(0, 6), end: at(0, 15), siteID: nil, by: "Morgan", reason: "Forgot to clock out", now: at(9, 0))
        let entry = try XCTUnwrap(m.timeEntries.first { $0.id == id })
        XCTAssertEqual(entry.adjustments.last?.afterApproval, true)
        XCTAssertEqual(entry.adjustments.last?.oldEnd, at(0, 14))
        let w = try XCTUnwrap(m.timesheetWeek(person: "Dana Reyes", weekStart: monday))
        XCTAssertEqual(w.approvedHours, 12, "the approved copy is never changed")
        XCTAssertEqual(w.events.last?.action, .corrected)
        let row = try XCTUnwrap(m.timesheetWeekRows(weekStart: monday, now: at(9, 0)).first)
        XCTAssertEqual(row.hoursChangedSinceApproval, 1)
        XCTAssertTrue(m.auditLog.contains { $0.entityKind == .timesheet && $0.reason.contains("Forgot") })
    }

    func testSendBackNeedsANoteAndTheWeekCanBeResubmitted() throws {
        var crew = as_(data(), dana)
        try crew.submitTimesheet(person: "Dana Reyes", weekStart: monday, by: "Dana Reyes", now: at(5, 0))
        var m = as_(crew, mgr)
        XCTAssertThrowsError(try m.sendBackTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", note: "  ", now: at(7, 0))) {
            XCTAssertEqual($0 as? TimesheetApprovalError, .noteRequired)
        }
        try m.sendBackTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", note: "Tuesday is missing lunch", now: at(7, 0))
        XCTAssertEqual(m.timesheetWeek(person: "Dana Reyes", weekStart: monday)?.sentBackNote, "Tuesday is missing lunch")
        var back = as_(m, dana)
        try back.submitTimesheet(person: "Dana Reyes", weekStart: monday, by: "Dana Reyes", now: at(7, 2))
        XCTAssertEqual(back.timesheetWeek(person: "Dana Reyes", weekStart: monday)?.status, .submitted)
    }

    func testAutoSubmitAfterTheWeekEndsSkipsOpenShiftsAndCurrentWeek() {
        var d = data()
        d.timeEntries.append(TimeEntry(memberName: "Lee Park", start: at(2, 6), end: nil, memberID: lee.id))
        d.timeEntries.append(TimeEntry(memberName: "Dana Reyes", start: at(8, 6), end: at(8, 9), memberID: dana.id))
        XCTAssertEqual(d.autoSubmitTimesheets(now: at(9, 0)), 1)
        XCTAssertEqual(d.timesheetWeek(person: "Dana Reyes", weekStart: monday)?.events.last?.action, .autoSubmitted)
        XCTAssertNil(d.timesheetWeek(person: "Lee Park", weekStart: monday))
        XCTAssertNil(d.timesheetWeek(person: "Dana Reyes", weekStart: at(8, 0)), "this week is not over")
        XCTAssertEqual(d.autoSubmitTimesheets(now: at(9, 0)), 0, "done once")
        var off = data()
        off.timesheetSettings.autoSubmit = false
        XCTAssertEqual(off.autoSubmitTimesheets(now: at(9, 0)), 0)
    }

    func testApproveARunningWeekNeedsASubmission() {
        var d = data()
        XCTAssertThrowsError(try d.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Owner", now: at(3, 0))) {
            XCTAssertEqual($0 as? TimesheetApprovalError, .weekNotOver)
        }
    }

    func testExportListsApprovedWeeksOnlyWithWhoClockedThemIn() throws {
        var d = data()
        try d.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Owner", now: at(8, 0))
        let rows = d.timesheetWeekRows(weekStart: monday, now: at(8, 0))
        let csv = TimesheetExport.csv(rows: rows, data: d, includePay: true)
        XCTAssertTrue(csv.contains("Dana Reyes"))
        XCTAssertTrue(csv.contains("Lee Park"), "who clocked Dana in")
        XCTAssertFalse(csv.split(separator: "\n").contains { $0.hasPrefix("Lee Park") || $0.hasPrefix("\"Lee Park\"") }, "Lee's week is not approved")
        XCTAssertTrue(csv.contains("22.00") || csv.contains("264.00"))
        let noPay = TimesheetExport.csv(rows: rows, data: d, includePay: false)
        XCTAssertFalse(noPay.contains("264.00"))
        let pdf = TimesheetExport.pdf(rows: rows, data: d, weekStart: monday, includePay: false, now: at(8, 0))
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        XCTAssertTrue(String(decoding: pdf, as: UTF8.self).contains("Dana Reyes"))
    }

    func testTablePDFBreaksPagesAndNumbersThem() {
        var doc = TablePDF.Document(title: "Test", subtitle: "Many rows")
        doc.table(columns: [.init("A", 200), .init("B", 100, right: true)], rows: (0..<200).map { ["Row \($0)", "\($0)"] })
        let text = String(decoding: doc.render(), as: UTF8.self)
        XCTAssertTrue(text.contains("Page 1 of"))
        XCTAssertTrue(text.contains("Row 199"))
        XCTAssertFalse(text.contains("Page 1 of 1)"))
    }

    func testOnPhoneSyncTheManagersDecisionBeatsAnUnsentSubmit() throws {
        let biz = UUID()
        var crew = as_(data(), dana)
        var s = TeamSyncState(businessID: biz, role: "crewMember", memberID: dana.id)
        s.permissions = ["logVisits", "useTimeClock"]
        s.serverLevel = 7
        crew.teamSync = s
        try crew.submitTimesheet(person: "Dana Reyes", weekStart: monday, by: "Dana Reyes", now: at(5, 0))
        let row = try XCTUnwrap(TeamSync.outgoing(crew).rows.first { $0.kind == "timesheetWeek" })
        XCTAssertEqual(row.assignees, [dana.id])
        var m = as_(data(), mgr)
        try m.approveTimesheet(person: "Dana Reyes", weekStart: monday, by: "Morgan", now: at(8, 0))
        let w = try XCTUnwrap(m.timesheetWeeks.first)
        let value = try TeamSync.makeDecoder().decode(JSONValue.self, from: TeamSync.makeEncoder().encode(w))
        TeamSync.apply([SyncRow(businessID: biz, kind: "timesheetWeek", id: w.id, data: value, assignees: [dana.id], seq: 5)], to: &crew)
        XCTAssertEqual(crew.timesheetWeeks.first?.status, .approved)
    }
}
