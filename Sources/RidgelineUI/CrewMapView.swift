#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(MapKit)
import MapKit
#endif
#if canImport(CoreLocation)
import CoreLocation
#endif

// The owner's crew map (Ridgeline Ops Pro phase 3, RidgelineCore/CrewLocations.swift). Crew phones send their position
// to the team's `crew_locations` table about every 45 seconds while the person is clocked in or driving a route and the
// app is open (foreground only: no background location, no "Always" permission). The map reads the table every 45
// seconds while it is open and draws each truck with its trail since the shift or route began.

#if canImport(CoreLocation)
/// Keeps this phone's latest position and its trail while the crew member is clocked in or driving. Only while the app
/// is open: it stops when the app goes to the background.
@MainActor @Observable
final class CrewLocationReporter: NSObject, CLLocationManagerDelegate {
    private(set) var isSharing = false
    private(set) var lastSentAt: Date?
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private(set) var lastFix: LocationFix?
    @ObservationIgnored private(set) var trail: [RouteBreadcrumb] = []
    @ObservationIgnored private var trailKey = ""
    @ObservationIgnored var sending = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 25
    }

    /// Starts following the phone for the shift or route `key`. A new key starts a new trail.
    func start(key: String) {
        if key != trailKey {
            trailKey = key
            trail = []
        }
        guard !isSharing else { return }
        let status = manager.authorizationStatus
        guard status != .denied && status != .restricted else { return }
        isSharing = true
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    /// Stops following. `forget` also drops the trail (the shift ended).
    func stop(forget: Bool) {
        if isSharing { manager.stopUpdatingLocation() }
        isSharing = false
        if forget {
            trail = []
            trailKey = ""
            lastFix = nil
            lastSentAt = nil
        }
    }

    func noteSent(at date: Date) { lastSentAt = date }

    private func take(_ location: CLLocation) {
        guard isSharing, location.horizontalAccuracy >= 0, location.horizontalAccuracy < 200 else { return }
        let fix = LocationFix(coordinate: Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude),
                              accuracyMeters: location.horizontalAccuracy, timestamp: location.timestamp)
        guard fix.timestamp > (lastFix?.timestamp ?? .distantPast) else { return }
        lastFix = fix
        if RouteBreadcrumbs.accepts(accuracyMeters: fix.accuracyMeters) {
            trail = CrewLocations.extend(trail, with: RouteBreadcrumb(at: fix.timestamp, latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.take(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
#endif

extension AppModel {
    /// One look, every 45 seconds while the app is open (TeamSyncModifier): sends this phone's position when the person
    /// is an employee who is clocked in or driving a route and the server has the crew map table; otherwise stops, and
    /// removes the row once the shift is over.
    func crewLocationTick() async {
        #if canImport(CoreLocation)
        guard ScreenshotMode.shot == nil, teamSyncOn, let state = data.teamSync, let cloud = teamCloud() else { return }
        let lead = fieldLeadName
        let shift = lead.isEmpty ? nil : data.openShift(for: lead)
        let run = RouteRunStore.resumable
        let share = CrewLocations.shouldShare(serverLevel: state.serverLevel, isEmployee: !state.isOwner,
                                              clockedIn: shift != nil, routeRunning: run != nil)
        guard share else {
            if crewLocator.isSharing || crewLocator.lastSentAt != nil {
                crewLocator.stop(forget: true)
                try? await cloud.deleteCrewLocation(businessID: state.businessID)
            }
            return
        }
        crewLocator.start(key: run?.id.uuidString ?? shift?.id.uuidString ?? "shift")
        guard !crewLocator.sending, let fix = crewLocator.lastFix, Date().timeIntervalSince(fix.timestamp) < 180,
              let user = await cloud.userID else { return }
        let row = CrewLocationRow(businessID: state.businessID, userID: user, memberID: data.currentMember?.id,
                                  name: data.currentMember?.name ?? lead, latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                                  accuracyMeters: fix.accuracyMeters.isFinite ? (fix.accuracyMeters * 10).rounded() / 10 : nil,
                                  clockedIn: shift != nil, routeName: run?.savedRouteName, trail: crewLocator.trail, fixAt: fix.timestamp)
        crewLocator.sending = true
        if (try? await cloud.putCrewLocation(row)) == true { crewLocator.noteSent(at: Date()) }
        crewLocator.sending = false
        #endif
    }

    /// The app went to the background: stop following the phone (the trail is kept for when it comes back).
    func pauseCrewLocation() {
        #if canImport(CoreLocation)
        crewLocator.stop(forget: false)
        #endif
    }

    /// True while this phone is sending its position to the office.
    var sharingCrewLocation: Bool {
        #if canImport(CoreLocation)
        return crewLocator.isSharing
        #else
        return false
        #endif
    }

    /// The trucks to draw, and a problem to show instead when there are none to read.
    func fetchCrewLocations() async -> (rows: [CrewLocationRow], problem: String?) {
        if ScreenshotMode.shot != nil { return (CrewMapSample.rows(data), nil) }
        guard teamSyncOn, let state = data.teamSync, let cloud = teamCloud() else {
            return ([], "The crew map needs team logins, so each crew member uses the app on their own phone.")
        }
        guard state.serverLevel >= TeamSync.stormDispatchLevel else {
            return ([], "Your team server needs the storm update (migration 0006) before trucks can show here.")
        }
        do {
            guard let rows = try await cloud.crewLocations(businessID: state.businessID) else {
                return ([], "Your team server needs the storm update (migration 0006) before trucks can show here.")
            }
            return (CrewLocations.visible(rows, now: Date()), nil)
        } catch {
            return ([], teamCloudMessage(error))
        }
    }
}

/// Made-up trucks for the crew map picture: two crews on routes near the yard, one clocked in at the shop.
enum CrewMapSample {
    static func rows(_ d: AppData) -> [CrewLocationRow] {
        let yard = d.depot ?? AppData.sampleYard
        let now = Date()
        func trail(_ points: [(Double, Double)], minutesAgo: Double) -> [RouteBreadcrumb] {
            points.enumerated().map { i, p in
                RouteBreadcrumb(at: now.addingTimeInterval(-minutesAgo * 60 + Double(i) * 90), latitude: yard.latitude + p.0, longitude: yard.longitude + p.1)
            }
        }
        let a = trail([(0, 0), (0.004, 0.003), (0.009, 0.004), (0.014, 0.008), (0.018, 0.015), (0.022, 0.018), (0.026, 0.012), (0.03, 0.006)], minutesAgo: 14)
        let b = trail([(0, 0), (-0.004, -0.006), (-0.008, -0.012), (-0.012, -0.02), (-0.018, -0.026), (-0.022, -0.03), (-0.026, -0.036)], minutesAgo: 12)
        let biz = d.teamSync?.businessID ?? UUID()
        func row(_ name: String, _ t: [RouteBreadcrumb], route: String?, ago: Double) -> CrewLocationRow {
            let last = t.last ?? RouteBreadcrumb(at: now, latitude: yard.latitude, longitude: yard.longitude)
            return CrewLocationRow(businessID: biz, userID: name, memberID: d.team.first { $0.name == name }?.id, name: name,
                                   latitude: last.latitude, longitude: last.longitude, accuracyMeters: 6, clockedIn: true, routeName: route,
                                   trail: t, fixAt: now.addingTimeInterval(-ago), updatedAt: now.addingTimeInterval(-ago))
        }
        let shop = RouteBreadcrumb(at: now, latitude: yard.latitude + 0.001, longitude: yard.longitude - 0.002)
        return [row("Dana Reyes", a, route: "Storm Jan 3 · North", ago: 20),
                row("Sam Ortiz", b, route: "Storm Jan 3 · South", ago: 50),
                row("Lee Park", [shop], route: nil, ago: 140)]
    }
}

#if canImport(MapKit)
/// The crew map: every clocked-in truck with its trail, refreshed every 45 seconds while it is open.
struct CrewMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [CrewLocationRow] = []
    @State private var problem: String?
    @State private var loaded = false
    @State private var camera: MapCameraPosition = .automatic

    private static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal]
    private func color(_ i: Int) -> Color { Self.colors[i % Self.colors.count] }

    var body: some View {
        VStack(spacing: 0) {
            // Close, the title and a Live tag over the storm glow, like the live board.
            HStack {
                RoundIconButton(icon: "xmark", label: "Close") { dismiss() }
                Spacer()
                Text("Crew map").font(.headline).foregroundStyle(Look.sectionText)
                Spacer()
                StatusChip(text: "Live", tone: .live)
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 10)
            map
                .frame(maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(Look.stroke, lineWidth: 1))
                .padding(.horizontal, 16)
            list
                .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
        }
        .background(PageBackdrop(glow: model.data.activeStormRun == nil ? .accent : .storm))
        .task {
            while !Task.isCancelled {
                let result = await model.fetchCrewLocations()
                rows = result.rows
                problem = result.problem
                loaded = true
                try? await Task.sleep(nanoseconds: UInt64(CrewLocations.sendEverySeconds * 1_000_000_000))
            }
        }
    }

    private var map: some View {
        Map(position: $camera) {
            if let yard = model.data.depot {
                Annotation("Yard", coordinate: CLLocationCoordinate2D(latitude: yard.latitude, longitude: yard.longitude)) {
                    Image(systemName: "house.fill").font(.caption).foregroundStyle(.white).padding(6).background(Color.gray, in: Circle())
                }
            }
            ForEach(Array(rows.enumerated()), id: \.element.userID) { i, row in
                if row.trail.count > 1 {
                    MapPolyline(coordinates: row.trail.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) })
                        .stroke(color(i).opacity(0.75), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                Annotation(row.name, coordinate: CLLocationCoordinate2D(latitude: row.latitude, longitude: row.longitude)) {
                    Image(systemName: "truck.box.fill")
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 38, height: 38).background(color(i), in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2.5))
                        .shadow(radius: 2)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !loaded {
                ProgressView("Finding trucks...").frame(maxWidth: .infinity).padding(.vertical, 12)
            } else if let problem {
                Text(problem).font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            } else if rows.isEmpty {
                Text("No one is clocked in with the app open right now. Trucks show here while a crew member is clocked in or driving a route.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.userID) { i, row in
                    Button { focus(row) } label: { truckRow(row, color: color(i)) }
                        .buttonStyle(.plain)
                    if i < rows.count - 1 { RowDivider() }
                }
            }
            Text("Updated about every 45 seconds while crew phones have the app open. Only while clocked in or on a route.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func truckRow(_ row: CrewLocationRow, color: Color) -> some View {
        HStack(spacing: 12) {
            InitialsBadge(name: row.name.isEmpty ? "Crew member" : row.name, tint: color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name.isEmpty ? "Crew member" : row.name).font(.headline)
                Text(row.routeName ?? (row.clockedIn ? "Clocked in" : "On the move")).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(CrewLocations.agoText(row.updatedAt ?? row.fixAt, now: Date())).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows this truck on the map")
    }

    private func focus(_ row: CrewLocationRow) {
        withAnimation {
            camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: row.latitude, longitude: row.longitude),
                                                latitudinalMeters: 1800, longitudinalMeters: 1800))
        }
    }
}
#endif
#endif
