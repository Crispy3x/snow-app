#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Live arrival times on the client pages, from the phone of the crew that drives the route (RidgelineCore/LiveETA.swift).
// They ride along with "Show this truck to clients": each time the truck's position goes to the server, the times are
// worked out again here, and sent (PUT /v1/portal/eta) only when one moved by 2 minutes or more, a stop was arrived at
// or finished, or 5 minutes passed, and never more than once a minute.

/// The drive times measured at the last Optimize, for the day they were measured on.
struct RouteDriveTimes {
    let day: String
    let provider: any DriveTimeProvider
}

/// What Apple Maps last said about the drive from the truck to its next stop.
struct LiveLegMeasurement {
    let stopID: UUID
    let from: Coordinate
    let seconds: Double
    let at: Date
}

extension AppModel {
    /// Apple Maps is asked for the drive to the next stop at most this often; in between its answer is scaled down as
    /// the truck gets closer.
    static let liveLegRefreshSeconds: Double = 180

    /// Works out this crew's arrival times from the truck's last position and sends them when they changed enough.
    /// Only while this phone shares its truck, has a server, and may log visits (the same people who see "Show this
    /// truck to clients"); it uses the same server token as the truck's position.
    func liveETATick() async {
        #if canImport(CoreLocation)
        guard truckSharer.isSharing, truckSharingConfigured, data.can(.logVisits), !liveETABusy,
              let fix = truckSharer.lastFix, let client = truckClient() else { return }
        let now = Date()
        let route = data.liveCrewRoute(on: now)
        guard !route.stops.isEmpty || !route.doneSites.isEmpty || liveETASent != nil else { return }   // nothing to say
        liveETABusy = true
        defer { liveETABusy = false }
        let leg = await liveLegSeconds(route: route, fix: fix, now: now)
        // A position over 5 minutes old gives nil: the pages keep the planned window, and nothing is sent.
        guard let etas = LiveETAEngine.compute(route: route, position: fix, now: now, provider: liveDriveTimes(on: route.day),
                                               liveLegSeconds: leg) else { return }
        let done = Set(route.doneSites.keys)
        guard LiveETAThrottle.shouldPublish(last: liveETASent, etas: etas, done: done, now: now) else { return }
        let update = PortalETABuilder.build(data: data, etas: etas, doneSites: route.doneSites, source: truckSharer.sharedLabel)
        if (try? await client.publishETAs(update)) != nil {
            liveETASent = LiveETAPublishState(sentAt: now, etas: etas, done: done)
        }
        #endif
    }

    /// Between stops: the drive times from the last Optimize of this day (Apple Maps or the routing server, as measured
    /// then; pairs it did not measure fall back to the offline estimate). Without one, the offline estimate.
    func liveDriveTimes(on day: String) -> any DriveTimeProvider {
        if let cached = routeDriveTimes, cached.day == day { return cached.provider }
        return HaversineDriveTime()
    }

    /// The drive from the truck to its next stop, from Apple Maps when Apple Maps is the chosen drive-time source. Asked
    /// at most every 3 minutes (or when the next stop changes); in between, the last answer is scaled to the distance
    /// left. Nil when the crew is at a stop already, Apple Maps is not chosen, or it gave no answer (then the engine
    /// uses the offline estimate for this leg).
    func liveLegSeconds(route: LiveCrewRoute, fix: LocationFix, now: Date) async -> Double? {
        #if canImport(MapKit)
        guard data.routingProvider == .appleMaps, let next = route.stops.first, next.arrivedAt == nil,
              !route.stops.contains(where: { Geo.distanceMeters(fix.coordinate, $0.coordinate) <= LiveETAEngine.onSiteRadiusMeters }) else { return nil }
        if let last = liveLeg, last.stopID == next.id, now.timeIntervalSince(last.at) < Self.liveLegRefreshSeconds {
            return LiveETAEngine.scaledLeg(measuredSeconds: last.seconds, measuredFrom: last.from, now: fix.coordinate, to: next.coordinate)
        }
        guard let seconds = try? await appleETA.etaSeconds(from: fix.coordinate, to: next.coordinate), seconds.isFinite, seconds >= 0 else {
            return nil
        }
        liveLeg = LiveLegMeasurement(stopID: next.id, from: fix.coordinate, seconds: seconds, at: now)
        return seconds
        #else
        return nil
        #endif
    }
}
#endif
