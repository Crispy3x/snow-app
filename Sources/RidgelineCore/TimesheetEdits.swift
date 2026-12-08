import Foundation

// Timesheet editing for owners and managers: change a time entry's start, end or job, type in a missed punch, or take
// an entry off the timesheet. Every change needs a reason and is recorded as a TimeAdjustment (who, when, before and
// after), so the history can always be checked. Deleted entries are kept in `AppData.deletedTimeEntries` with their
// history, not thrown away. Employees cannot edit (the UI checks `canEditTimesheets`).

public enum TimesheetEditError: Error, Equatable {
    case notFound
    case emptyName
    case reasonRequired
    case endBeforeStart
    /// Start or end later than now.
    case inFuture
    /// Longer than a day: almost always a wrong date.
    case tooLong
    /// Overlaps another shift for the same person.
    case overlaps
    /// The same person already has an open shift.
    case alreadyOpen
    case nothingChanged
}

extension TimeEntry {
    /// True once an owner or manager changed or typed in this entry.
    public var isEdited: Bool { !adjustments.isEmpty }
}

extension AppData {
    public static let maxShiftHours: Double = 24

    /// Owners and the people they let manage the team.
    public var canEditTimesheets: Bool { can(.manageTeam) }

    /// The name changes are recorded under: the signed-in team member, else the owner.
    public var editorName: String {
        if let m = currentMember { return m.name }
        let owner = account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return owner.isEmpty ? "Owner" : "\(owner) (owner)"
    }

    private static func cleanReason(_ reason: String) throws -> String {
        let r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !r.isEmpty else { throw TimesheetEditError.reasonRequired }
        return String(r.prefix(200))
    }

    private func checkTimes(member: String, start: Date, end: Date?, ignoring id: UUID?, now: Date) throws {
        guard start <= now, (end ?? now) <= now else { throw TimesheetEditError.inFuture }
        if let end {
            guard end > start else { throw TimesheetEditError.endBeforeStart }
            guard end.timeIntervalSince(start) <= Self.maxShiftHours * 3600 else { throw TimesheetEditError.tooLong }
        }
        let key = member.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for other in timeEntries where other.id != id && other.memberName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key {
            if end == nil && other.end == nil { throw TimesheetEditError.alreadyOpen }
            let otherEnd = other.end ?? now
            let thisEnd = end ?? now
            if start < otherEnd && other.start < thisEnd { throw TimesheetEditError.overlaps }
        }
    }

    /// Changes an entry's start, end (nil keeps it open) or job. Records the change with the reason.
    public mutating func editTimeEntry(id: UUID, start: Date, end: Date?, siteID: UUID?, by: String, reason: String, now: Date) throws {
        guard let i = timeEntries.firstIndex(where: { $0.id == id }) else { throw TimesheetEditError.notFound }
        let why = try Self.cleanReason(reason)
        let e = timeEntries[i]
        guard e.start != start || e.end != end || e.siteID != siteID else { throw TimesheetEditError.nothingChanged }
        try checkTimes(member: e.memberName, start: start, end: end, ignoring: id, now: now)
        let locked = isTimeEntryLocked(e) || timesheetWeek(person: e.memberName, weekStart: start)?.isLocked == true
        timeEntries[i].adjustments.append(TimeAdjustment(by: by, reason: why, at: now, oldStart: e.start, oldEnd: e.end, kind: .edited,
                                                         newStart: start, newEnd: end, oldSiteID: e.siteID, newSiteID: siteID,
                                                         afterApproval: locked ? true : nil))
        timeEntries[i].start = start
        timeEntries[i].end = end
        timeEntries[i].siteID = siteID
        if locked {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE h:mm a"
            noteCorrectionAfterApproval(person: e.memberName, at: e.start, by: by, reason: why,
                                        summary: "Shift \(f.string(from: e.start)) changed to \(f.string(from: start))\(end.map { " - " + f.string(from: $0) } ?? "")", now: now)
        }
    }

    /// Types in a shift someone forgot to punch. It is marked as added, with who added it and why.
    @discardableResult
    public mutating func addMissedPunch(member: String, start: Date, end: Date?, siteID: UUID?, by: String, reason: String,
                                        now: Date) throws -> TimeEntry {
        let name = member.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TimesheetEditError.emptyName }
        let why = try Self.cleanReason(reason)
        try checkTimes(member: name, start: start, end: end, ignoring: nil, now: now)
        let locked = timesheetWeek(person: name, weekStart: start)?.isLocked == true
        let entry = TimeEntry(memberName: String(name.prefix(80)), start: start, end: end, siteID: siteID,
                              adjustments: [TimeAdjustment(by: by, reason: why, at: now, oldStart: start, oldEnd: end, kind: .added,
                                                           newStart: start, newEnd: end, oldSiteID: siteID, newSiteID: siteID,
                                                           afterApproval: locked ? true : nil)],
                              memberID: team.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased() }?.id)
        timeEntries.append(entry)
        if locked {
            noteCorrectionAfterApproval(person: name, at: start, by: by, reason: why, summary: "Missed punch added", now: now)
        }
        return entry
    }

    /// Takes an entry off the timesheet. It is kept, with the deletion recorded, in `deletedTimeEntries`.
    public mutating func deleteTimeEntry(id: UUID, by: String, reason: String, now: Date) throws {
        guard let i = timeEntries.firstIndex(where: { $0.id == id }) else { throw TimesheetEditError.notFound }
        let why = try Self.cleanReason(reason)
        let locked = isTimeEntryLocked(timeEntries[i])
        var e = timeEntries.remove(at: i)
        e.adjustments.append(TimeAdjustment(by: by, reason: why, at: now, oldStart: e.start, oldEnd: e.end, kind: .deleted,
                                            oldSiteID: e.siteID, afterApproval: locked ? true : nil))
        deletedTimeEntries.append(e)
        if locked { noteCorrectionAfterApproval(person: e.memberName, at: e.start, by: by, reason: why, summary: "Shift taken off", now: now) }
    }
}
