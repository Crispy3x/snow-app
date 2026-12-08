import Foundation

// Weekly timesheets with approval (Ridgeline Ops Pro, phase 7).
//
// - A week belongs to one person. They (or anyone who manages the team) submit it; at the end of the week the office's
//   phone submits every week that has shifts and was not submitted (`autoSubmitTimesheets`).
// - Someone who manages the team approves it, or sends it back with a note. Approving keeps a copy of the shifts as
//   approved (`approved`), which is never changed again: the week is locked.
// - A later fix to a locked week is still allowed for team managers, with a reason, and is recorded as a TimeAdjustment
//   marked `afterApproval` plus a "corrected" event on the week. The approved copy stays as it was, so payroll can see
//   both what was approved and what changed after.
// - Every submit, approval, send-back and correction is a line in the edit log (AuditTrail, entity `timesheet`).
// - Synced as kind `timesheetWeek` (0007_subcontractors.sql): read by people who see or manage the team and by the
//   person; written by team managers, and by the person only to submit.

public struct TimesheetSettings: Equatable, Codable, Sendable {
    /// First day of the payroll week: 1 = Sunday ... 7 = Saturday. Monday by default.
    public var weekStartsOn: Int = 2
    /// Submit last week's timesheets automatically once the week is over.
    public var autoSubmit: Bool = true
    public init(weekStartsOn: Int = 2, autoSubmit: Bool = true) {
        self.weekStartsOn = min(max(weekStartsOn, 1), 7)
        self.autoSubmit = autoSubmit
    }
    private enum CodingKeys: String, CodingKey { case weekStartsOn, autoSubmit }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekStartsOn = min(max((try? c.decodeIfPresent(Int.self, forKey: .weekStartsOn)) ?? 2, 1), 7)
        autoSubmit = (try? c.decodeIfPresent(Bool.self, forKey: .autoSubmit)) ?? true
    }
}

public enum TimesheetWeekStatus: String, Codable, Sendable {
    case open, submitted, approved, sentBack

    public var title: String {
        switch self {
        case .open: return "Not submitted"
        case .submitted: return "Waiting for approval"
        case .approved: return "Approved"
        case .sentBack: return "Sent back"
        }
    }

    public init(from decoder: Decoder) throws {
        self = TimesheetWeekStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .open
    }
}

public struct TimesheetWeekEvent: Equatable, Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case submitted, autoSubmitted, approved, sentBack, corrected
        public init(from decoder: Decoder) throws {
            self = Action(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .corrected
        }
    }
    public var action: Action
    public var by: String
    public var at: Date
    public var note: String

    public init(action: Action, by: String, at: Date, note: String = "") {
        self.action = action
        self.by = by
        self.at = at
        self.note = note
    }

    public var text: String {
        switch action {
        case .submitted: return "Submitted by \(by)"
        case .autoSubmitted: return "Submitted automatically at the end of the week"
        case .approved: return "Approved by \(by)"
        case .sentBack: return "Sent back by \(by)"
        case .corrected: return "Corrected after approval by \(by)"
        }
    }

    /// The short line next to the status on the approval card: "by Dana Reyes", or "Submitted automatically" for a week
    /// the app sent in at the end of the week (no person did it).
    public var byLine: String {
        action == .autoSubmitted ? "Submitted automatically" : "by \(by)"
    }
}

/// One shift as it was approved.
public struct TimesheetApprovedEntry: Equatable, Codable, Sendable {
    public var id: UUID
    public var start: Date
    public var end: Date
    public var hours: Double
    public var siteID: UUID?
    public var crewLead: String?

    public init(_ e: TimeEntry) {
        id = e.id
        start = e.start
        end = e.end ?? e.start
        hours = (e.hours(now: e.end ?? e.start) * 100).rounded() / 100
        siteID = e.siteID
        crewLead = e.crewLead
    }
}

/// One person's week.
public struct TimesheetWeek: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    /// The person's name, trimmed and lowercased (time entries are kept by name).
    public var personKey: String
    public var memberName: String
    public var memberID: UUID?
    /// The week's first day, "2027-01-04" (the business's week start, in its time zone).
    public var weekStart: String
    public var status: TimesheetWeekStatus
    public var events: [TimesheetWeekEvent]
    /// The shifts as approved. Set once, when approved; never changed afterwards.
    public var approved: [TimesheetApprovedEntry]?
    public var approvedHours: Double?
    public var approvedAt: Date?
    public var approvedBy: String?

    public init(personKey: String, memberName: String, memberID: UUID?, weekStart: String) {
        self.id = TimesheetWeek.weekID(personKey: personKey, weekStart: weekStart)
        self.personKey = personKey
        self.memberName = memberName
        self.memberID = memberID
        self.weekStart = weekStart
        self.status = .open
        self.events = []
    }

    public static func weekID(personKey: String, weekStart: String) -> UUID {
        RidgelineStableID.make("timesheetWeek|\(personKey)|\(weekStart)")
    }

    public var isLocked: Bool { status == .approved }
    /// The latest send-back note.
    public var sentBackNote: String? { events.last { $0.action == .sentBack }?.note }
}

public enum TimesheetApprovalError: Error, Equatable {
    case notAllowed
    case noShifts
    case openShift
    case weekNotOver
    case alreadyApproved
    case notSubmitted
    case noteRequired

    public var message: String {
        switch self {
        case .notAllowed: return "Your login cannot do that. Someone who manages the team can."
        case .noShifts: return "There are no shifts in that week."
        case .openShift: return "Someone is still on the clock that week. Clock them out (or fix the shift) first."
        case .weekNotOver: return "That week is not over yet."
        case .alreadyApproved: return "That week is already approved and locked. Fix a shift with a reason to record a correction."
        case .notSubmitted: return "That week has not been submitted."
        case .noteRequired: return "Say what needs fixing, so they know what to change."
        }
    }
}

/// One person's row on the weekly approval screen.
public struct TimesheetWeekRow: Equatable, Sendable, Identifiable {
    public var id: String { personKey }
    public let personKey: String
    public let name: String
    public let memberID: UUID?
    public let entries: [TimeEntry]
    public let hours: Double
    public let status: TimesheetWeekStatus
    public let record: TimesheetWeek?
    /// Shifts clocked in by a crew lead: "Lee Park" for each such shift.
    public var clockedInBy: [String] { entries.compactMap(\.crewLead) }
    /// Hours now minus hours approved (corrections after approval). Nil until approved.
    public var hoursChangedSinceApproval: Double? {
        guard let a = record?.approvedHours, status == .approved else { return nil }
        let d = ((hours - a) * 100).rounded() / 100
        return d == 0 ? nil : d
    }
    public var hasOpenShift: Bool { entries.contains { $0.end == nil } }
}

extension AppData {
    static func personKey(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// The payroll calendar: the device calendar with the business's first weekday.
    public var timesheetCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone.current
        c.firstWeekday = timesheetSettings.weekStartsOn
        c.minimumDaysInFirstWeek = 1
        return c
    }

    public func timesheetWeekStart(for date: Date) -> Date {
        timesheetCalendar.dateInterval(of: .weekOfYear, for: date)?.start ?? timesheetCalendar.startOfDay(for: date)
    }

    public func timesheetWeekKey(_ weekStart: Date) -> String {
        let c = timesheetCalendar.dateComponents([.year, .month, .day], from: weekStart)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func timesheetWeekInterval(_ weekStart: Date) -> DateInterval {
        let start = timesheetWeekStart(for: weekStart)
        let end = timesheetCalendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// Who may approve, send back and auto-submit: the owner and people who manage the team.
    public var canApproveTimesheets: Bool { can(.manageTeam) }

    public func timesheetWeek(person: String, weekStart: Date) -> TimesheetWeek? {
        let id = TimesheetWeek.weekID(personKey: Self.personKey(person), weekStart: timesheetWeekKey(timesheetWeekStart(for: weekStart)))
        return timesheetWeeks.first { $0.id == id }
    }

    /// Every person with shifts that week (or a record), shifts oldest first, by name.
    public func timesheetWeekRows(weekStart: Date, now: Date) -> [TimesheetWeekRow] {
        let span = timesheetWeekInterval(weekStart)
        let key = timesheetWeekKey(span.start)
        var byPerson: [String: [TimeEntry]] = [:], shown: [String: String] = [:], ids: [String: UUID] = [:]
        for e in timeEntries where e.start >= span.start && e.start < span.end {
            let k = Self.personKey(e.memberName)
            guard !k.isEmpty else { continue }
            byPerson[k, default: []].append(e)
            if shown[k] == nil { shown[k] = e.memberName.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let m = e.memberID { ids[k] = m }
        }
        for w in timesheetWeeks where w.weekStart == key && byPerson[w.personKey] == nil {
            byPerson[w.personKey] = []
            shown[w.personKey] = w.memberName
            if let m = w.memberID { ids[w.personKey] = m }
        }
        return byPerson.keys.sorted().map { k in
            let entries = (byPerson[k] ?? []).sorted { $0.start < $1.start }
            let member = team.first { Self.personKey($0.name) == k }
            let record = timesheetWeeks.first { $0.id == TimesheetWeek.weekID(personKey: k, weekStart: key) }
            let hours = (entries.reduce(0) { $0 + $1.hours(now: now) } * 100).rounded() / 100
            return TimesheetWeekRow(personKey: k, name: member?.name ?? shown[k] ?? k, memberID: member?.id ?? ids[k] ?? record?.memberID,
                                    entries: entries, hours: hours, status: record?.status ?? .open, record: record)
        }
    }

    /// True when this shift's week is approved (locked).
    public func isTimeEntryLocked(_ e: TimeEntry) -> Bool {
        timesheetWeek(person: e.memberName, weekStart: e.start)?.isLocked ?? false
    }

    private mutating func putWeek(_ w: TimesheetWeek) {
        if let i = timesheetWeeks.firstIndex(where: { $0.id == w.id }) { timesheetWeeks[i] = w } else { timesheetWeeks.append(w) }
    }

    private func weekRecord(person: String, weekStart: Date) -> TimesheetWeek {
        let k = Self.personKey(person)
        let key = timesheetWeekKey(timesheetWeekStart(for: weekStart))
        if let w = timesheetWeeks.first(where: { $0.id == TimesheetWeek.weekID(personKey: k, weekStart: key) }) { return w }
        let member = team.first { Self.personKey($0.name) == k }
        let fromShift = timeEntries.first { Self.personKey($0.memberName) == k && $0.memberID != nil }?.memberID
        return TimesheetWeek(personKey: k, memberName: member?.name ?? person.trimmingCharacters(in: .whitespacesAndNewlines),
                             memberID: member?.id ?? fromShift, weekStart: key)
    }

    private mutating func auditWeek(_ w: TimesheetWeek, field: String, old: String, new: String, reason: String, now: Date) {
        let actor = AuditActor.current(self)
        appendAudit([AuditEntry(at: now, actorMemberID: actor.memberID, actorName: actor.name, entityKind: .timesheet, entityID: w.id,
                                entityLabel: "\(w.memberName), week of \(w.weekStart)", action: .changed, field: field,
                                oldValue: old, newValue: new, reason: String(reason.prefix(AuditTrail.maxValueLength)))])
    }

    /// Is this the signed-in person's own week?
    public func isMyTimesheet(person: String) -> Bool {
        guard let me = currentMember else { return false }
        return Self.personKey(me.name) == Self.personKey(person)
    }

    /// Submits a week for approval. The person may submit their own; team managers anyone's.
    public mutating func submitTimesheet(person: String, weekStart: Date, by: String, auto: Bool = false, now: Date) throws {
        guard auto || canApproveTimesheets || (isMyTimesheet(person: person) && can(.useTimeClock)) else { throw TimesheetApprovalError.notAllowed }
        var w = weekRecord(person: person, weekStart: weekStart)
        guard w.status == .open || w.status == .sentBack else {
            if w.status == .approved { throw TimesheetApprovalError.alreadyApproved }
            return   // already waiting: nothing to do
        }
        let row = timesheetWeekRows(weekStart: weekStart, now: now).first { $0.personKey == w.personKey }
        guard let row, !row.entries.isEmpty else { throw TimesheetApprovalError.noShifts }
        guard !row.hasOpenShift else { throw TimesheetApprovalError.openShift }
        let old = w.status
        w.status = .submitted
        w.events.append(TimesheetWeekEvent(action: auto ? .autoSubmitted : .submitted, by: auto ? "Automatic" : by, at: now))
        putWeek(w)
        auditWeek(w, field: "status", old: old.title, new: w.status.title, reason: auto ? "The week ended" : "Submitted for approval", now: now)
    }

    /// Approves and locks a week. A week that ended can be approved without being submitted first.
    public mutating func approveTimesheet(person: String, weekStart: Date, by: String, note: String = "", now: Date) throws {
        guard canApproveTimesheets else { throw TimesheetApprovalError.notAllowed }
        var w = weekRecord(person: person, weekStart: weekStart)
        guard w.status != .approved else { throw TimesheetApprovalError.alreadyApproved }
        let span = timesheetWeekInterval(weekStart)
        guard w.status == .submitted || span.end <= now else { throw TimesheetApprovalError.weekNotOver }
        guard let row = timesheetWeekRows(weekStart: weekStart, now: now).first(where: { $0.personKey == w.personKey }),
              !row.entries.isEmpty else { throw TimesheetApprovalError.noShifts }
        guard !row.hasOpenShift else { throw TimesheetApprovalError.openShift }
        let old = w.status
        w.status = .approved
        w.approved = row.entries.map(TimesheetApprovedEntry.init)
        w.approvedHours = ((w.approved ?? []).reduce(0) { $0 + $1.hours } * 100).rounded() / 100
        w.approvedAt = now
        w.approvedBy = by
        w.events.append(TimesheetWeekEvent(action: .approved, by: by, at: now, note: String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))))
        putWeek(w)
        auditWeek(w, field: "status", old: old.title, new: "Approved, \(String(format: "%.2f", w.approvedHours ?? 0)) h", reason: note.isEmpty ? "Approved" : note, now: now)
    }

    /// Sends a submitted week back with a note saying what to fix.
    public mutating func sendBackTimesheet(person: String, weekStart: Date, by: String, note: String, now: Date) throws {
        guard canApproveTimesheets else { throw TimesheetApprovalError.notAllowed }
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw TimesheetApprovalError.noteRequired }
        var w = weekRecord(person: person, weekStart: weekStart)
        guard w.status != .approved else { throw TimesheetApprovalError.alreadyApproved }
        guard w.status == .submitted else { throw TimesheetApprovalError.notSubmitted }
        w.status = .sentBack
        w.events.append(TimesheetWeekEvent(action: .sentBack, by: by, at: now, note: String(clean.prefix(200))))
        putWeek(w)
        auditWeek(w, field: "status", old: TimesheetWeekStatus.submitted.title, new: w.status.title, reason: clean, now: now)
    }

    /// Submits every finished week (the last four) that has shifts, no open shift and was not submitted. Returns how many.
    @discardableResult
    public mutating func autoSubmitTimesheets(now: Date) -> Int {
        guard timesheetSettings.autoSubmit, canApproveTimesheets else { return 0 }
        var count = 0
        let thisWeek = timesheetWeekStart(for: now)
        for back in 1...4 {
            guard let start = timesheetCalendar.date(byAdding: .day, value: -7 * back, to: thisWeek) else { continue }
            for row in timesheetWeekRows(weekStart: start, now: now) where row.status == .open && row.record == nil && !row.entries.isEmpty && !row.hasOpenShift {
                if (try? submitTimesheet(person: row.name, weekStart: start, by: "Automatic", auto: true, now: now)) != nil { count += 1 }
            }
        }
        return count
    }

    /// Called after a shift in a locked week was changed (TimesheetEdits.swift): the week records the correction and
    /// the edit log gets a line. The approved copy is not touched.
    mutating func noteCorrectionAfterApproval(person: String, at shiftStart: Date, by: String, reason: String, summary: String, now: Date) {
        guard var w = timesheetWeek(person: person, weekStart: shiftStart), w.isLocked else { return }
        w.events.append(TimesheetWeekEvent(action: .corrected, by: by, at: now, note: String("\(summary): \(reason)".prefix(200))))
        putWeek(w)
        auditWeek(w, field: "shift", old: "Approved", new: summary, reason: reason, now: now)
    }
}

// MARK: - Export (payroll)

public enum TimesheetExport {
    private static func esc(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "\"", with: "\"\"")
        return t.contains(",") || t.contains("\"") || t.contains("\n") ? "\"\(t)\"" : t
    }

    private static func formatters(_ calendar: Calendar) -> (day: DateFormatter, time: DateFormatter) {
        let d = DateFormatter(); d.locale = Locale(identifier: "en_US_POSIX"); d.calendar = calendar; d.timeZone = calendar.timeZone
        d.dateFormat = "yyyy-MM-dd"
        let t = DateFormatter(); t.locale = Locale(identifier: "en_US_POSIX"); t.calendar = calendar; t.timeZone = calendar.timeZone
        t.dateFormat = "HH:mm"
        return (d, t)
    }

    /// Approved weeks only, one row per approved shift, then corrections made after approval. `rows` is a week's rows
    /// (the whole crew, or one person). With `rates`, adds the hourly rate and gross pay for payroll.
    public static func csv(rows: [TimesheetWeekRow], data: AppData, includePay: Bool, calendar: Calendar? = nil) -> String {
        let cal = calendar ?? data.timesheetCalendar
        let f = formatters(cal)
        let sites = Dictionary(data.sites.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
        var header = "Person,Week of,Date,Clock in,Clock out,Hours,Property,Clocked in by,Status,Approved by,Approved at,Note"
        if includePay { header += ",Hourly rate,Pay" }
        var out = [header]
        for row in rows where row.status == .approved {
            guard let w = row.record, let approved = w.approved else { continue }
            let rate = data.team.first { $0.id == row.memberID }?.hourlyRate
            for e in approved {
                var cols = [row.name, w.weekStart, f.day.string(from: e.start), f.time.string(from: e.start), f.time.string(from: e.end),
                            String(format: "%.2f", e.hours), e.siteID.flatMap { sites[$0] } ?? "", e.crewLead ?? "", "Approved",
                            w.approvedBy ?? "", w.approvedAt.map { "\(f.day.string(from: $0)) \(f.time.string(from: $0))" } ?? "", ""]
                if includePay {
                    cols.append(rate.map { String(format: "%.2f", Double($0.cents) / 100) } ?? "")
                    cols.append(rate.map { String(format: "%.2f", Double(SubPay.times($0, e.hours).cents) / 100) } ?? "")
                }
                out.append(cols.map(esc).joined(separator: ","))
            }
            for ev in w.events where ev.action == .corrected {
                var cols = [row.name, w.weekStart, f.day.string(from: ev.at), "", "", "", "", "", "Corrected after approval", ev.by, "", ev.note]
                if includePay { cols += ["", ""] }
                out.append(cols.map(esc).joined(separator: ","))
            }
            if let delta = row.hoursChangedSinceApproval {
                var cols = [row.name, w.weekStart, "", "", "", String(format: "%+.2f", delta), "", "", "Hours changed after approval", "", "", "Approved \(String(format: "%.2f", w.approvedHours ?? 0)) h, now \(String(format: "%.2f", row.hours)) h"]
                if includePay { cols += ["", ""] }
                out.append(cols.map(esc).joined(separator: ","))
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Approved weeks as a PDF: one section per person with the approved shifts, who clocked crewmates in, the approval
    /// stamp and any correction after approval.
    public static func pdf(rows: [TimesheetWeekRow], data: AppData, weekStart: Date, includePay: Bool, now: Date) -> Data {
        let cal = data.timesheetCalendar
        let f = formatters(cal)
        let pretty = DateFormatter(); pretty.locale = Locale(identifier: "en_US_POSIX"); pretty.calendar = cal; pretty.timeZone = cal.timeZone
        pretty.dateFormat = "EEE MMM d"
        let long = DateFormatter(); long.locale = Locale(identifier: "en_US_POSIX"); long.calendar = cal; long.timeZone = cal.timeZone
        long.dateFormat = "MMM d, yyyy h:mm a"
        let span = data.timesheetWeekInterval(weekStart)
        let sites = Dictionary(data.sites.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
        let approvedRows = rows.filter { $0.status == .approved && $0.record?.approved != nil }
        var doc = TablePDF.Document(title: "Approved timesheets",
                                    subtitle: "\(data.companyName.isEmpty ? "" : data.companyName + " · ")Week of \(pretty.string(from: span.start)) to \(pretty.string(from: span.end.addingTimeInterval(-1)))")
        let total = approvedRows.reduce(0.0) { $0 + ($1.record?.approvedHours ?? 0) }
        var facts = ["\(approvedRows.count) approved timesheet\(approvedRows.count == 1 ? "" : "s"), \(String(format: "%.2f", total)) hours."]
        let waiting = rows.filter { $0.status != .approved && !$0.entries.isEmpty }.map(\.name)
        if !waiting.isEmpty { facts.append("Not approved yet (left out): \(waiting.joined(separator: ", ")).") }
        facts.append("Made \(long.string(from: now)). Approved shifts are locked; later changes are listed as corrections.")
        doc.paragraphs(facts)
        for row in approvedRows {
            guard let w = row.record, let approved = w.approved else { continue }
            let rate = data.team.first { $0.id == row.memberID }?.hourlyRate
            var head = "\(row.name): \(String(format: "%.2f", w.approvedHours ?? 0)) h approved"
            if includePay, let rate { head += " · \(SubPay.times(rate, w.approvedHours ?? 0).formatted) at \(rate.formatted)/h" }
            doc.heading(head)
            doc.table(columns: [.init("Day", 78), .init("In", 46), .init("Out", 46), .init("Hours", 46, right: true), .init("Property", 190), .init("Clocked in by", 98)],
                      rows: approved.map { e in
                          [pretty.string(from: e.start), f.time.string(from: e.start), f.time.string(from: e.end), String(format: "%.2f", e.hours),
                           e.siteID.flatMap { sites[$0] } ?? "", e.crewLead ?? "Self"]
                      })
            var stamp = ["Approved by \(w.approvedBy ?? "") on \(w.approvedAt.map { long.string(from: $0) } ?? "").",
                         w.events.filter { $0.action != .corrected }.map(\.text).joined(separator: " · ")]
            for ev in w.events where ev.action == .corrected { stamp.append("Correction \(long.string(from: ev.at)) by \(ev.by): \(ev.note)") }
            if let d = row.hoursChangedSinceApproval { stamp.append("Hours now \(String(format: "%.2f", row.hours)) (\(String(format: "%+.2f", d)) since approval).") }
            doc.paragraphs(stamp, size: 9)
        }
        return doc.render()
    }
}
