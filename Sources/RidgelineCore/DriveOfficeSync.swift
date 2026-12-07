import Foundation

// Drive mode, live (Ridgeline Ops Pro phases 2 and 3): while Drive mode is open on a storm route, each team sync can
// bring a new order from the office and stops other drivers took. This lines the open run up with them the same way
// StormRouteOrder.apply does for the saved run, with one more rule for a screen in use: the stop the crew is driving to
// or working at stays the current stop, and done and skipped stops keep their place. Only the stops after it move.
// What changed is returned, so the screen can say so ("Office changed the order", "Taken by Dana").

public struct DriveOfficeUpdate: Equatable, Sendable {
    public var run: RouteRun
    /// The stops still to do are in a different order.
    public var reordered: Bool
    /// Stops the office added to the route.
    public var added: Int
    /// Stops newly marked as another driver's, with the mark ("Taken by Dana").
    public var taken: [DriveOfficeTaken]
    /// Stops the office released back to this route.
    public var reopened: Int

    public var changed: Bool { reordered || added > 0 || !taken.isEmpty || reopened > 0 }

    /// A short line for the screen, or nil when nothing the crew would notice changed.
    public var notice: String? {
        var parts: [String] = []
        if reordered { parts.append("Office changed the order") }
        if added > 0 { parts.append(added == 1 ? "1 stop added" : "\(added) stops added") }
        if taken.count == 1, let t = taken.first { parts.append("\(t.title): \(t.reason.prefix(1).lowercased() + t.reason.dropFirst())") }
        if taken.count > 1 { parts.append("\(taken.count) stops taken by other drivers") }
        if reopened > 0 { parts.append(reopened == 1 ? "1 stop back on your route" : "\(reopened) stops back on your route") }
        return parts.isEmpty ? nil : parts.joined(separator: ". ") + "."
    }
}

public struct DriveOfficeTaken: Equatable, Sendable {
    public var stopID: UUID
    public var title: String
    public var reason: String
}

public enum DriveOfficeSync {
    /// The open run lined up with the office. Returns the run unchanged (and `changed` false) when it is not this
    /// storm route, the route is ended, or nothing differs.
    public static func merge(plan: StormRoutePlan, stormRun: StormRun, data: AppData, me: StormClaimant, into run: RouteRun,
                             now: Date) -> DriveOfficeUpdate {
        var out = DriveOfficeUpdate(run: run, reordered: false, added: 0, taken: [], reopened: 0)
        guard !run.isEnded, run.savedRouteID == plan.id else { return out }
        let currentID = run.current?.id
        var r = StormRouteOrder.apply(plan: plan, run: stormRun, data: data, me: me, to: run, now: now)
        // The stop in hand stays current: back to the first open place if the new order moved it.
        if let id = currentID, let stop = r.stop(id), stop.isOpen,
           let firstOpen = r.stops.firstIndex(where: \.isOpen), r.stops[firstOpen].id != id {
            r.move(id, to: firstOpen, at: now)
        }
        let before = Dictionary(run.stops.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for stop in r.stops {
            guard let old = before[stop.id] else { continue }
            if stop.state == .skipped, old.state != .skipped, StormRouteOrder.isOtherDriverMark(stop.skipReason) {
                out.taken.append(DriveOfficeTaken(stopID: stop.id, title: stop.title, reason: stop.skipReason ?? ""))
            } else if old.state == .skipped, StormRouteOrder.isOtherDriverMark(old.skipReason), stop.isOpen {
                out.reopened += 1
            }
        }
        out.added = r.stops.filter { before[$0.id] == nil }.count
        // Reordered: the stops open both before and after are in a different order.
        let stillOpen = Set(r.stops.filter(\.isOpen).map(\.id))
        let oldOrder = run.stops.filter { $0.isOpen && stillOpen.contains($0.id) }.map(\.id)
        let wasOpen = Set(oldOrder)
        let newOrder = r.stops.filter { $0.isOpen && wasOpen.contains($0.id) }.map(\.id)
        out.reordered = oldOrder != newOrder
        out.run = r
        return out
    }
}

extension AppData {
    /// The live update for an open Drive mode run, when it is a route of the storm in progress.
    public func driveOfficeUpdate(for run: RouteRun, me: StormClaimant, now: Date) -> DriveOfficeUpdate? {
        guard let routeID = run.savedRouteID, let stormRun = activeStormRun, let plan = activeStormRoute(routeID) else { return nil }
        return DriveOfficeSync.merge(plan: plan, stormRun: stormRun, data: self, me: me, into: run, now: now)
    }
}
