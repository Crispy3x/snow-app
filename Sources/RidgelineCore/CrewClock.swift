import Foundation

// Crewmate clock-in (Ridgeline Ops Pro, phase 2): a crew lead on the clock can clock in the people riding along in the
// truck, who often have no phone with them, and clock them out again. The rules:
// - The lead is someone who proved who they are on this phone (their PIN on the shared clock, or their own sign-in):
//   the owner, or a team member who may use the time clock and is a crew lead or manager, or may manage the team.
// - The lead must be on the clock: a ride-along rides with someone who is working.
// - A crewmate is an active team member who may use the time clock, is not the lead and is not already on the clock.
//   Their PIN is not typed (the lead vouches for them, and the shift says so), but a crewmate whose PIN is locked after
//   wrong tries cannot be clocked in by someone else until the lock runs out.
// - A lead clocks out only their own ride-alongs (managers fix anything else on the timesheet, with a reason).
// The shift keeps who clocked the person in (`crewLead`), so the timesheet shows it.

public enum CrewClockError: Error, Equatable {
    /// This person may not clock in others.
    case notALead
    /// The lead has to clock in first.
    case leadNotOnClock
    case notFound
    /// Switched off, or not allowed to use the time clock.
    case cannotUseClock
    case sameAsLead
    case alreadyOnClock
    /// Their PIN is locked after wrong tries.
    case pinLocked
    /// Not riding with this lead.
    case notRidingWithLead

    public var message: String {
        switch self {
        case .notALead: return "Only the owner, a manager or a crew lead can clock in crewmates."
        case .leadNotOnClock: return "Clock yourself in first, then add the crew riding with you."
        case .notFound: return "That person is no longer on the team."
        case .cannotUseClock: return "That person can't use the time clock. The owner can turn it on in Team."
        case .sameAsLead: return "That's you. Use Clock in."
        case .alreadyOnClock: return "Already on the clock."
        case .pinLocked: return "Their PIN is locked after wrong tries. Try again when the lock runs out."
        case .notRidingWithLead: return "They were clocked in by someone else. A manager can change it on the timesheet."
        }
    }
}

extension AppData {
    private static func crewKey(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// The open shift for a name, if any.
    public func openShift(for name: String) -> TimeEntry? {
        let key = Self.crewKey(name)
        guard !key.isEmpty else { return nil }
        return timeEntries.first { $0.end == nil && Self.crewKey($0.memberName) == key }
    }

    /// May this person clock in ride-along crewmates? `memberID` nil is the owner.
    public func mayLeadCrew(memberID: UUID?) -> Bool {
        guard let memberID else { return true }
        guard let m = team.first(where: { $0.id == memberID }), m.status != .disabled, m.permissions.contains(.useTimeClock) else { return false }
        return m.role == .crewLead || m.role == .manager || m.permissions.contains(.manageTeam)
    }

    /// People who can be added to the lead's truck now, in name order.
    public func crewmateCandidates(lead: String, now: Date) -> [TeamMember] {
        let leadKey = Self.crewKey(lead)
        return team.filter { m in
            m.status != .disabled && m.permissions.contains(.useTimeClock) && Self.crewKey(m.name) != leadKey
                && !m.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && openShift(for: m.name) == nil
                && !(m.pinLockout?.isLocked(now: now) ?? false)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Shifts open now that this lead clocked in.
    public func rideAlongs(of lead: String) -> [TimeEntry] {
        let key = Self.crewKey(lead)
        guard !key.isEmpty else { return [] }
        return timeEntries.filter { $0.end == nil && $0.crewLead.map(Self.crewKey) == key }
            .sorted { $0.memberName.localizedCaseInsensitiveCompare($1.memberName) == .orderedAscending }
    }

    /// The crew names a visit starts with: the lead, then whoever is riding with them now.
    public func defaultVisitCrew(lead: String) -> [String] {
        FieldVisit.cleanCrew([lead] + rideAlongs(of: lead).map(\.memberName))
    }

    /// Clocks in a crewmate riding with `lead`. `leadMemberID` nil is the owner.
    public mutating func clockInCrewmate(_ memberID: UUID, lead: String, leadMemberID: UUID?, siteID: UUID? = nil, now: Date) throws {
        let leadName = lead.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !leadName.isEmpty, mayLeadCrew(memberID: leadMemberID) else { throw CrewClockError.notALead }
        guard openShift(for: leadName) != nil else { throw CrewClockError.leadNotOnClock }
        guard let m = team.first(where: { $0.id == memberID }) else { throw CrewClockError.notFound }
        guard m.id != leadMemberID, Self.crewKey(m.name) != Self.crewKey(leadName) else { throw CrewClockError.sameAsLead }
        guard m.status != .disabled, m.permissions.contains(.useTimeClock) else { throw CrewClockError.cannotUseClock }
        guard openShift(for: m.name) == nil else { throw CrewClockError.alreadyOnClock }
        guard !(m.pinLockout?.isLocked(now: now) ?? false) else { throw CrewClockError.pinLocked }
        timeEntries.append(TimeEntry(memberName: m.name.trimmingCharacters(in: .whitespacesAndNewlines), start: now, siteID: siteID,
                                     memberID: m.id, crewLead: leadName, crewLeadID: leadMemberID))
    }

    /// Clocks out one of the lead's ride-alongs.
    public mutating func clockOutCrewmate(name: String, lead: String, now: Date) throws {
        guard let open = openShift(for: name) else { throw OperationError.notClockedIn }
        guard open.crewLead.map(Self.crewKey) == Self.crewKey(lead), !Self.crewKey(lead).isEmpty else { throw CrewClockError.notRidingWithLead }
        guard let i = timeEntries.firstIndex(where: { $0.id == open.id }) else { throw OperationError.notClockedIn }
        timeEntries[i].end = max(now, timeEntries[i].start)
    }

    /// Clocks out the lead and, when `withCrew`, everyone riding with them. Returns the names clocked out.
    @discardableResult
    public mutating func clockOutLead(_ lead: String, withCrew: Bool, now: Date) throws -> [String] {
        let crew = withCrew ? rideAlongs(of: lead).map(\.memberName) : []
        try clockOut(member: lead, now: now)
        for name in crew { try? clockOutCrewmate(name: name, lead: lead, now: now) }
        return [lead.trimmingCharacters(in: .whitespacesAndNewlines)] + crew
    }
}
