#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Field flow (Ridgeline Ops Pro phase 2): the route run record saved from Drive mode, crewmate clock-in, the property's
// salt area, and whether a visit is still waiting to sync. Rules live in RidgelineCore (FieldVisit.swift,
// CrewClock.swift, RouteRunRecord.swift); this is the glue that saves and syncs.
extension AppModel {
    /// The name visits and shifts go under on this phone.
    var fieldLeadName: String {
        data.fieldWorkerName(storedName: UserDefaults.standard.string(forKey: "crewMemberName") ?? "")
    }

    /// Who is on the truck now: this phone's person, then whoever they clocked in as ride-alongs.
    var fieldCrewNow: [String] {
        let lead = fieldLeadName
        return lead.isEmpty ? [] : data.defaultVisitCrew(lead: lead)
    }

    /// The drivers for the route run record: the crew now, with team member ids where the names match.
    func routeRunDrivers() -> [RouteRunDriver] {
        fieldCrewNow.map { name in
            let id = data.team.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased() }?.id
            return RouteRunDriver(memberID: name == fieldLeadName ? data.currentMember?.id : id, name: name)
        }
    }

    /// Saves the route run's record (trail, stops, breaks) and lets team sync send it. Nothing in screenshots.
    func saveRouteRunRecord(_ run: RouteRun, recorder: inout RouteRunRecorder) {
        guard ScreenshotMode.shot == nil else { return }
        let drivers = routeRunDrivers()
        var copy = data
        recorder.save(run: run, drivers: drivers, into: &copy, now: Date())
        noteStormClaims(from: run, into: &copy)   // a storm route's check-ins claim the stop (AppModel+StormDispatch.swift)
        data = copy
        save()
    }

    /// Nil when team sync is off; otherwise whether the visit has not reached the team yet.
    func visitWaitingToSync(_ id: UUID?) -> Bool? {
        guard let id else { return nil }
        return TeamSync.isPending(.visit, id: id, in: data)
    }

    // MARK: crewmate clock-in (CrewClock.swift)

    private func crewEdit(_ change: (inout AppData) throws -> Void) -> String? {
        var copy = data
        do {
            try change(&copy)
        } catch let e as CrewClockError {
            return e.message
        } catch {
            return Self.describe(error)
        }
        data = copy
        save()
        return nil
    }

    /// Clocks in the lead (unless already on) and then each crewmate picked. Returns a problem to show, or nil.
    func clockInWithCrew(lead: String, leadMemberID: UUID?, siteID: UUID?, crewmates: [UUID]) -> String? {
        let now = Date()
        return crewEdit { d in
            if d.openShift(for: lead) == nil { try d.clockIn(member: lead, siteID: siteID, memberID: leadMemberID, now: now) }
            for id in crewmates { try d.clockInCrewmate(id, lead: lead, leadMemberID: leadMemberID, siteID: siteID, now: now) }
        }
    }

    func clockInCrewmate(_ id: UUID, lead: String, leadMemberID: UUID?, siteID: UUID?) -> String? {
        crewEdit { try $0.clockInCrewmate(id, lead: lead, leadMemberID: leadMemberID, siteID: siteID, now: Date()) }
    }

    func clockOutCrewmate(name: String, lead: String) -> String? {
        crewEdit { try $0.clockOutCrewmate(name: name, lead: lead, now: Date()) }
    }

    func clockOutLead(_ lead: String, withCrew: Bool) -> String? {
        crewEdit { try $0.clockOutLead(lead, withCrew: withCrew, now: Date()) }
    }

    // MARK: property

    /// Saves the area the crew salts at a property (people who may change clients).
    func setSaltArea(siteID: UUID, sqFt: Double?) -> String? {
        guard data.can(.editClients) else { return nil }
        return edit { d in
            guard let i = d.sites.firstIndex(where: { $0.id == siteID }) else { throw OperationError.notFound }
            d.sites[i].saltAreaSqFt = sqFt.flatMap { $0.isFinite && $0 > 0 ? min($0, 50_000_000) : nil }
        }
    }
}
#endif
