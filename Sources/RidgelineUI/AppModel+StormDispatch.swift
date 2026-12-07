#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UserNotifications)
import UserNotifications
#endif

// Storm dispatch (Ridgeline Ops Pro phase 3): the glue between the rules in RidgelineCore/StormDispatch.swift and the
// screens. Making a storm from routes, dispatching, reordering, the crew phone's storm route in Drive mode, stop claims
// from Drive mode's record saves, and the local notifications when team sync brings a route or another driver has a stop.
//
// Drive mode (DriveModeView.swift) is not changed here. A storm route is driven like a saved route: its run is put in
// the phone's saved route run (RouteRunStore) with `savedRouteID` = the storm route's id, and Drive mode opens it as the
// route in progress. After each team sync round the saved run is lined up with the office (new order, stops other
// drivers took); an open Drive mode screen shows it the next time it opens (see the Phase 3 handoff for the live hook).
extension AppModel {
    /// The name the office's changes go under ("Owner", or the employee's name).
    var stormDispatcherName: String {
        if let m = data.currentMember { return m.name }
        let owner = data.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return owner.isEmpty ? "Owner" : owner
    }

    /// Who drives on this phone, to tell their stop claims from other drivers'.
    var stormClaimant: StormClaimant { StormClaimant(memberID: data.currentMember?.id, name: fieldLeadName.isEmpty ? stormDispatcherName : fieldLeadName) }

    private func stormEdit(_ change: (inout AppData) throws -> Void) -> String? {
        var copy = data
        do {
            try change(&copy)
        } catch let e as StormDispatchError {
            return e.message
        } catch let e as StormModeError {
            return Self.stormProblem(e)
        } catch {
            return Self.describe(error)
        }
        data = copy
        save()
        return nil
    }

    // MARK: the office

    /// Starts a storm from routes (and extra properties), saving the forecast in effect, and sends routes with a crew
    /// when `dispatch` is on. Returns a problem to show, or nil.
    func startStormFromRoutes(name: String, inches: Double, routes: [StormRouteDraft], extraSiteIDs: [UUID], dispatch: Bool) -> String? {
        guard data.can(.editJobs) else { return StormDispatchError.notAllowed.message }
        let now = Date()
        var started: StormRun?
        let problem = stormEdit { d in
            started = try d.startStormFromRoutes(baseName: name, expectedInches: inches, routes: routes, extraSiteIDs: extraSiteIDs,
                                                 forecast: StormDispatchForecast.make(report: weatherReport, now: now), dispatch: dispatch,
                                                 dispatcherName: stormDispatcherName, now: now)
        }
        guard problem == nil, let run = started else { return problem }
        stormName = run.stormName
        plannedRoute = nil
        let sent = run.routes?.filter(\.isDispatched).count ?? 0
        let routesText = "\(run.routes?.count ?? 0) route\(run.routes?.count == 1 ? "" : "s")"
        notice = "Storm \(run.stormName) started with \(routesText)." + (sent > 0 ? " Sent to \(sent) crew\(sent == 1 ? "" : "s")." : "")
        return nil
    }

    func dispatchStormRoute(_ id: UUID, crew: [UUID]? = nil) -> String? {
        guard data.can(.editJobs) else { return StormDispatchError.notAllowed.message }
        return stormEdit { try $0.dispatchStormRoute(id, crew: crew, by: stormDispatcherName, now: Date()) }
    }

    func setStormRouteCrew(_ id: UUID, crew: [UUID]) -> String? {
        guard data.can(.editJobs) else { return StormDispatchError.notAllowed.message }
        return stormEdit { try $0.setStormRouteCrew(id, crew: crew, by: stormDispatcherName, now: Date()) }
    }

    /// Sends every route with a crew that was not sent yet. Returns how many went.
    func dispatchAllStormRoutes() -> Int {
        guard data.can(.editJobs) else { return 0 }
        var count = 0
        _ = stormEdit { count = $0.dispatchAllStormRoutes(by: stormDispatcherName, now: Date()) }
        return count
    }

    func reorderStormRoute(_ id: UUID, remaining: [UUID]) -> String? {
        guard data.can(.editJobs) else { return StormDispatchError.notAllowed.message }
        return stormEdit { try $0.reorderStormRoute(id, remainingOrder: remaining, now: Date()) }
    }

    func releaseStormStop(siteID: UUID) {
        guard data.can(.editJobs), let run = data.activeStormRun else { return }
        _ = stormEdit { _ = $0.releaseStormStop(runID: run.id, siteID: siteID, now: Date()) }
    }

    /// While a storm runs, team sync goes every 45 seconds with the app open, so the board, dispatches and claims move.
    var stormNeedsLiveSync: Bool { teamSyncOn && data.activeStormRun != nil }

    // MARK: the crew phone

    /// The storm route's run saved on this phone, if Drive mode has it (not ended).
    func savedStormRouteRun(_ routeID: UUID) -> RouteRun? {
        guard let run = RouteRunStore.load(), !run.isEnded, run.savedRouteID == routeID else { return nil }
        return run
    }

    /// Whether starting this storm route would replace another route in progress on this phone.
    func stormRouteReplacesAnotherRun(_ routeID: UUID) -> Bool {
        guard let run = RouteRunStore.load(), !run.isEnded else { return false }
        return run.savedRouteID != routeID
    }

    /// Gets the storm route ready in Drive mode and returns the request that opens it: the run already saved for it
    /// (lined up with the office, moved to today if the storm went past midnight), or a new one.
    func prepareStormRouteDrive(_ routeID: UUID) -> DriveRequest? {
        guard let stormRun = data.activeStormRun, let plan = data.activeStormRoute(routeID) else { return nil }
        let now = Date()
        var run: RouteRun
        if let saved = savedStormRouteRun(routeID) {
            run = saved
            if run.day != Job.dayKey(now) {
                var moved = RouteRun(id: saved.id, date: now, stops: saved.stops, now: saved.startedAt)
                moved.savedRouteID = saved.savedRouteID
                moved.savedRouteName = saved.savedRouteName
                moved.stormOrderRevision = saved.stormOrderRevision
                run = moved
            }
            run = StormRouteOrder.apply(plan: plan, run: stormRun, data: data, me: stormClaimant, to: run, now: now)
        } else {
            run = StormRouteOrder.newRun(for: plan, run: stormRun, data: data, me: stormClaimant, now: now)
        }
        guard !run.stops.isEmpty else {
            notice = "None of this route's stops are on the map yet, so Drive mode cannot open it."
            return nil
        }
        RouteRunStore.save(run)
        stormName = stormRun.stormName      // visits from this route go under the storm
        return DriveRequest(day: now, savedRouteID: routeID)
    }

    /// After a team sync round: announce routes newly sent to this person, and line up the saved storm route run with
    /// the office's order and other drivers' claims.
    func stormDispatchAfterPull(before: AppData) {
        guard ScreenshotMode.shot == nil else { return }
        if let run = data.activeStormRun, stormName != run.stormName, !data.stormRoutesDispatchedToMe.isEmpty {
            stormName = run.stormName
        }
        let fresh = StormDispatch.newDispatches(before: before, after: data, memberID: data.currentMember?.id)
        if let run = data.activeStormRun {
            for plan in fresh {
                let text = StormDispatch.readyText(plan, stormName: run.stormName)
                notice = text.title + "."
                postStormNotification(id: "ridgeline.storm.dispatch.\(plan.id.uuidString).\(Int(plan.dispatchedAt?.timeIntervalSince1970 ?? 0))",
                                      title: text.title, body: text.body)
            }
        }
        pickUpStormRouteChanges()
    }

    /// Lines up the storm route run saved on this phone with the office (new order, stops other drivers took, stops
    /// released back). Does nothing when no storm route is saved here.
    func pickUpStormRouteChanges() {
        guard ScreenshotMode.shot == nil, let saved = RouteRunStore.load(), !saved.isEnded, let routeID = saved.savedRouteID,
              let stormRun = data.activeStormRun, let plan = data.activeStormRoute(routeID) else { return }
        let updated = StormRouteOrder.apply(plan: plan, run: stormRun, data: data, me: stormClaimant, to: saved, now: Date())
        if updated != saved { RouteRunStore.save(updated) }
    }

    /// Called whenever Drive mode saves its record (AppModel+FieldFlow.swift): a storm route's check-ins, done and
    /// skipped stops become this driver's claims, and a stop another driver already holds is reported.
    func noteStormClaims(from run: RouteRun, into d: inout AppData) {
        guard let routeID = run.savedRouteID, let stormRun = d.activeStormRun, stormRun.routes?.contains(where: { $0.id == routeID }) == true else { return }
        let me = stormClaimant
        let taken = d.syncStormClaims(from: run, runID: stormRun.id, routeID: routeID, memberID: me.memberID, name: me.name, now: Date())
        for item in taken {
            let site = d.sites.first { $0.id == item.siteID }
            let place = site.map { RouteText.addressLines($0.address).street } ?? "That stop"
            let key = "ridgeline.storm.taken.\(stormRun.id.uuidString).\(item.siteID.uuidString)"
            guard !UserDefaults.standard.bool(forKey: key) else { continue }
            UserDefaults.standard.set(true, forKey: key)
            notice = "\(place) was already taken by \(item.takenBy)."
            postStormNotification(id: key, title: "\(place) is taken", body: "\(item.takenBy) checked in there first. Skip it and go to your next stop.")
        }
    }

    /// A notification made on this phone (no push service). Asks once for permission if it was never asked.
    func postStormNotification(id: String, title: String, body: String) {
        #if canImport(UserNotifications)
        guard ScreenshotMode.shot == nil else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
                status = await center.notificationSettings().authorizationStatus
            }
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = "storm"
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        #endif
    }
}
#endif
