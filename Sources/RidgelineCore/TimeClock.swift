import Foundation

/// One change to a time entry: who made it, when, why, and what it was before and after. Never removed.
/// Fields after `oldEnd` came later, so they are optional and older saved files still load.
public struct TimeAdjustment: Equatable, Codable, Sendable {
    public var by: String
    public var reason: String
    public var at: Date
    public var oldStart: Date
    public var oldEnd: Date?
    /// Nil on changes saved before this was recorded: those were edits of the times.
    public var kind: TimeAdjustmentKind?
    public var newStart: Date?
    public var newEnd: Date?
    public var oldSiteID: UUID?
    public var newSiteID: UUID?
    /// Phase 7: true when the shift's week was already approved (TimesheetApproval.swift). The approved copy stays as it
    /// was; this change is a correction on top of it. Nil (left out) on every other change.
    public var afterApproval: Bool?

    public init(by: String, reason: String, at: Date, oldStart: Date, oldEnd: Date?, kind: TimeAdjustmentKind? = nil,
                newStart: Date? = nil, newEnd: Date? = nil, oldSiteID: UUID? = nil, newSiteID: UUID? = nil, afterApproval: Bool? = nil) {
        self.afterApproval = afterApproval
        self.by = by
        self.reason = reason
        self.at = at
        self.oldStart = oldStart
        self.oldEnd = oldEnd
        self.kind = kind
        self.newStart = newStart
        self.newEnd = newEnd
        self.oldSiteID = oldSiteID
        self.newSiteID = newSiteID
    }
}

public enum TimeAdjustmentKind: String, Codable, Sendable {
    /// Start, end or job changed.
    case edited
    /// A missed punch typed in by an owner or manager.
    case added
    /// Taken off the timesheet (kept in `AppData.deletedTimeEntries`).
    case deleted
}

/// A shift or a per-job timer. Missed punches can be corrected, but every correction is kept.
public struct TimeEntry: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var memberName: String
    public var start: Date
    public var end: Date?
    /// Set for per-job timers.
    public var siteID: UUID?
    public var adjustments: [TimeAdjustment]
    // Crewmate clock-in (CrewClock.swift). Optional and left out of the saved JSON when nil, so older entries keep
    // their sync fingerprint.
    /// The team member this shift belongs to, when known. Lets their own phone read the row (0005_crew_clock.sql).
    public var memberID: UUID?
    /// Set when a crew lead clocked this person in as a ride-along: the lead's name.
    public var crewLead: String?
    /// The crew lead's team member id (nil for the owner).
    public var crewLeadID: UUID?

    public init(id: UUID = UUID(), memberName: String, start: Date, end: Date? = nil,
                siteID: UUID? = nil, adjustments: [TimeAdjustment] = [], memberID: UUID? = nil, crewLead: String? = nil,
                crewLeadID: UUID? = nil) {
        self.id = id
        self.memberName = memberName
        self.start = start
        self.end = end
        self.siteID = siteID
        self.adjustments = adjustments
        self.memberID = memberID
        self.crewLead = crewLead
        self.crewLeadID = crewLeadID
    }

    public func hours(now: Date) -> Double {
        max((end ?? now).timeIntervalSince(start), 0) / 3600
    }

    public func adjusted(newStart: Date, newEnd: Date?, by: String, reason: String, at: Date) -> TimeEntry {
        var copy = self
        copy.adjustments.append(TimeAdjustment(by: by, reason: reason, at: at, oldStart: start, oldEnd: end, kind: .edited,
                                               newStart: newStart, newEnd: newEnd, oldSiteID: siteID, newSiteID: siteID))
        copy.start = newStart
        copy.end = newEnd
        return copy
    }
}

public enum Timesheet {
    public static func totalHours(_ entries: [TimeEntry], member: String, from: Date, to: Date, now: Date) -> Double {
        entries
            .filter { $0.memberName == member && $0.start >= from && $0.start < to }
            .reduce(0) { $0 + $1.hours(now: now) }
    }

    /// Labor cost for one site's job timers.
    public static func laborCost(_ entries: [TimeEntry], site: UUID, hourlyRate: Money, now: Date) -> Money {
        let hours = entries.filter { $0.siteID == site }.reduce(0) { $0 + $1.hours(now: now) }
        return Money(cents: Int((Double(hourlyRate.cents) * hours).rounded()))
    }

    /// People still clocked in after a long time, likely a missed punch-out.
    public static func openLongerThan(_ entries: [TimeEntry], hours limit: Double, now: Date) -> [TimeEntry] {
        entries.filter { $0.end == nil && $0.hours(now: now) > limit }
    }
}

public enum GeofencePrompt {
    /// Prompt, don't auto-punch: ask "You arrived, start the job?" once the crew is inside the radius.
    public static func shouldPrompt(distanceMeters: Double, radiusMeters: Double = 75, alreadyClockedIn: Bool) -> Bool {
        !alreadyClockedIn && distanceMeters <= radiusMeters
    }

    /// iOS limits region monitoring to 20 regions, so only monitor the next few stops.
    public static func regionsToMonitor(nextStops: [Stop], limit: Int = 20) -> [Stop] {
        Array(nextStops.prefix(min(limit, 20)))
    }
}
