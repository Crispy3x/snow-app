#if canImport(SwiftUI)
import SwiftUI
import Observation
import RidgelineCore
#if canImport(MapKit) && canImport(CoreLocation)
import MapKit
import CoreLocation
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(UIKit)
import UIKit
#endif

// Drive mode: the day's route driven inside the app. A map that follows the truck, the next turn at the top with its
// distance and a voice, and the stop at the bottom with the property's standing instructions (gate code), notes,
// Call and Text, Arrived (the usual check-in and Log visit), Done and Skip. Only while the app is open: no background
// location and no "Always" permission. When the phone was locked, guidance picks up again when the app is back.
// The decisions (which turn is next, what to say, when to ask for a new route, which stop is next) are in
// RidgelineCore/DriveGuidance.swift.

/// Opens Drive mode for one day's route.
struct DriveRequest: Identifiable, Equatable {
    let id = UUID()
    let day: Date
}

extension View {
    /// Drive mode over everything: full screen on iPhone and iPad, a large sheet on a Mac.
    @ViewBuilder func driveModeCover(item: Binding<DriveRequest?>) -> some View {
        #if canImport(MapKit) && canImport(CoreLocation)
        #if os(iOS)
        fullScreenCover(item: item) { DriveModeView(day: $0.day) }
        #else
        sheet(item: item) { DriveModeView(day: $0.day).frame(minWidth: 900, minHeight: 700) }
        #endif
        #else
        self
        #endif
    }
}

#if canImport(MapKit) && canImport(CoreLocation)

private extension Coordinate {
    var clPoint: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

private extension MKPolyline {
    var coordinateList: [Coordinate] {
        guard pointCount > 0 else { return [] }
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&coords, range: NSRange(location: 0, length: pointCount))
        return coords.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
    }
}

/// One stop of the route being driven, as it was when Drive mode opened.
struct DriveStop: Identifiable, Equatable {
    let id: UUID
    let jobID: UUID?
    let siteID: UUID?
    let customerID: UUID?
    /// The client's name, or the street for a one-off stop.
    let title: String
    let address: String
    let coordinate: Coordinate

    /// The planner's stops for `day`, in the saved order.
    static func load(_ d: AppData, day: Date) -> [DriveStop] {
        let jobs = Dictionary(d.jobs(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let adHoc = Dictionary(d.adHocStops(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return d.orderedPlannerStops(on: day).map { s -> DriveStop in
            if let job = jobs[s.id] {
                let site = job.siteID.flatMap { id in d.sites.first { $0.id == id } }
                let address = site?.address ?? s.name
                let who = d.customerName(forJob: job)
                let title = !who.isEmpty ? who : (!job.title.isEmpty ? job.title : RouteText.addressLines(address).street)
                return DriveStop(id: s.id, jobID: job.id, siteID: job.siteID, customerID: job.customerID ?? site?.customerID,
                                 title: title, address: address, coordinate: s.coordinate)
            }
            let address = adHoc[s.id]?.address ?? s.name
            return DriveStop(id: s.id, jobID: nil, siteID: nil, customerID: nil, title: RouteText.addressLines(address).street,
                             address: address, coordinate: s.coordinate)
        }
    }
}

/// Apple Maps directions for one leg, by car.
enum DriveDirections {
    static func route(from origin: Coordinate, to destination: Coordinate) async -> GuidanceRoute? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin.clPoint))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination.clPoint))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        guard let response = try? await MKDirections(request: request).calculate(), let r = response.routes.first else { return nil }
        let steps = r.steps.map { GuidanceStep(instruction: $0.instructions, distanceMeters: $0.distance, points: $0.polyline.coordinateList) }
        let route = GuidanceRoute(steps: steps, expectedSeconds: r.expectedTravelTime)
        return route.line.count > 1 ? route : nil
    }
}

/// Reads the turns out loud, lowering other audio (music, a podcast) while it talks.
@MainActor
final class DriveVoice: NSObject, AVSpeechSynthesizerDelegate {
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func say(_ text: String) {
        guard !text.isEmpty else { return }
        #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        try? audio.setActive(true)
        #endif
        if synth.isSpeaking { synth.stopSpeaking(at: .word) }
        synth.speak(AVSpeechUtterance(string: text))
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        release()
    }

    private func release() {
        #if os(iOS)
        guard !synth.isSpeaking else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.release() }
    }
}

/// The live part of Drive mode: the phone's position, the route to the next stop, the turn coming up and the voice.
@MainActor @Observable
final class DriveSession: NSObject, CLLocationManagerDelegate {
    enum Destination: Equatable {
        case stop(UUID)
        case yard(Coordinate)
    }

    let stops: [DriveStop]
    private let fallbackStart: Coordinate?

    private(set) var queue = DriveStopQueue(order: [])
    private(set) var destination: Destination?
    private(set) var route: GuidanceRoute?
    private(set) var progress: GuidanceProgress?
    private(set) var position: Coordinate?
    private(set) var routing = false
    /// Location is off, or Apple Maps gave no route.
    private(set) var problem: String?
    /// The phone is inside the check-in circle of the destination.
    private(set) var arrived = false
    /// The driver tapped Arrived: guidance rests until the next stop.
    private(set) var holding = false
    private(set) var startedAt = Date()
    /// Screenshots only: a made-up route and position, no GPS and no voice.
    private(set) var isDemo = false
    var muted = false
    var metric = false

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let voice = DriveVoice()
    @ObservationIgnored private var accuracy: Double = -1
    @ObservationIgnored private var stepIndex = 0
    @ObservationIgnored private var announcer = AnnouncementTracker()
    @ObservationIgnored private var monitor = OffRouteMonitor()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var checkOnNextFix = false
    @ObservationIgnored private var running = false

    init(stops: [DriveStop], done: [UUID], start: Coordinate?) {
        self.stops = stops
        self.fallbackStart = start
        super.init()
        queue = DriveStopQueue(order: stops.map(\.id), done: done)
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        #if os(iOS)
        manager.activityType = .automotiveNavigation
        #endif
    }

    func stop(_ id: UUID) -> DriveStop? { stops.first { $0.id == id } }

    var currentStop: DriveStop? {
        if case .stop(let id)? = destination { return stop(id) }
        return nil
    }

    var yardDestination: Coordinate? {
        if case .yard(let c)? = destination { return c }
        return nil
    }

    var destinationCoordinate: Coordinate? { currentStop?.coordinate ?? yardDestination }
    var destinationName: String { currentStop?.title ?? "the yard" }
    var upcomingStops: [DriveStop] { queue.upcoming.compactMap { stop($0) } }

    /// Drive time left on the current route.
    var remainingSeconds: Double? {
        guard let route else { return nil }
        if let progress { return route.remainingSeconds(progress) }
        return route.expectedSeconds
    }

    // MARK: running

    func begin() {
        guard !running else { return }
        running = true
        startedAt = Date()
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            problem = "Location is off for this app, so the map cannot follow you. Turn it on in Settings."
        } else {
            if status == .notDetermined { manager.requestWhenInUseAuthorization() }
            manager.startUpdatingLocation()
        }
        goToCurrent()
    }

    func end() {
        running = false
        generation += 1
        manager.stopUpdatingLocation()
        voice.stop()
    }

    /// Back in the app after the phone was locked: fresh positions, and a new route at once if the truck left it.
    func resume() {
        guard running, !isDemo else { return }
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
        checkOnNextFix = true
    }

    // MARK: stops

    func markArrived() {
        holding = true
    }

    func markDone(_ id: UUID) {
        queue.markDone(id)
        goToCurrent()
    }

    func skip(_ id: UUID) {
        queue.skip(id)
        goToCurrent()
    }

    func revisitSkipped() {
        queue.revisitSkipped()
        goToCurrent()
    }

    func driveTo(yard: Coordinate) {
        setDestination(.yard(yard))
        say("Heading back to the yard.")
    }

    private func goToCurrent() {
        if let id = queue.current {
            setDestination(.stop(id))
        } else {
            setDestination(nil)
            if !queue.done.isEmpty { say("That was the last stop.") }
        }
    }

    private func setDestination(_ next: Destination?) {
        destination = next
        route = nil
        progress = nil
        stepIndex = 0
        arrived = false
        holding = false
        routing = false
        announcer.reset()
        generation += 1
        guard next != nil, running, !isDemo else { return }
        Task { await fetchRoute() }
    }

    // MARK: route

    private func fetchRoute() async {
        guard let target = destinationCoordinate else { return }
        let fromFix = position != nil
        let previous = queue.done.last.flatMap { stop($0)?.coordinate }
        guard let origin = position ?? previous ?? fallbackStart else { return }   // asked again on the first fix
        generation += 1
        let ticket = generation
        routing = true
        monitor.routeRequested(at: Date())
        let name = destinationName
        let found = await DriveDirections.route(from: origin, to: target)
        guard ticket == generation, running else { return }
        routing = false
        if let found {
            route = found
            if problem?.hasPrefix("Apple Maps") == true { problem = nil }
        } else {
            route = GuidanceRoute.straight(from: origin, to: target, name: name)
            problem = "Apple Maps gave no route, so this is a straight line. Open the stop in Apple Maps from the menu."
        }
        stepIndex = 0
        announcer.reset()
        if !fromFix { checkOnNextFix = true }
        if let here = position { update(at: here) }
    }

    private func handle(_ location: CLLocation) {
        guard running, location.horizontalAccuracy >= 0 else { return }
        let here = Coordinate(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        position = here
        accuracy = location.horizontalAccuracy
        if problem?.hasPrefix("Location") == true { problem = nil }
        guard route != nil else {
            if !routing && destination != nil { Task { await fetchRoute() } }
            return
        }
        update(at: here)
    }

    private func update(at here: Coordinate) {
        guard let route, let p = route.progress(at: here, currentStep: stepIndex) else { return }
        progress = p
        stepIndex = p.stepIndex
        guard !holding else { return }
        if !arrived, let target = destinationCoordinate,
           DriveGuidance.hasArrived(at: here, accuracyMeters: accuracy, stop: target) {
            arrived = true
            say(yardDestination != nil ? "You are back at the yard." : "Arriving at \(destinationName).")
            return
        }
        guard !arrived else { return }
        if let stage = announcer.due(stepIndex: p.stepIndex, distanceMeters: p.distanceToManeuverMeters) {
            say(DriveText.announcement(instruction: route.steps[p.stepIndex].instruction, distanceMeters: p.distanceToManeuverMeters,
                                       stage: stage, metric: metric))
        }
        var reroute = monitor.shouldReroute(offRouteMeters: p.offRouteMeters, accuracyMeters: accuracy, at: Date())
        if checkOnNextFix && accuracy >= 0 && accuracy <= monitor.maxAccuracyMeters {
            checkOnNextFix = false
            if p.offRouteMeters > monitor.thresholdMeters { reroute = true }
        }
        if reroute && !routing {
            Task { await fetchRoute() }
        }
    }

    private func say(_ text: String) {
        guard !muted, !isDemo, running else { return }
        voice.say(text)
    }

    // MARK: screenshots

    /// A made-up route to the first stop, for the screenshot: Apple Maps may not answer on the build machine.
    func startDemo() {
        isDemo = true
        running = true
        startedAt = Date().addingTimeInterval(-38 * 60)
        guard let id = queue.current, let s = stop(id) else { return }
        destination = .stop(id)
        let dest = s.coordinate
        let origin = Coordinate(latitude: dest.latitude - 0.004, longitude: dest.longitude - 0.004)
        let corner = Coordinate(latitude: dest.latitude, longitude: origin.longitude)
        let words = RouteText.addressLines(s.address).street.split(separator: " ").map(String.init)
        let road = words.count > 1 && words[0].allSatisfy(\.isNumber) ? words.dropFirst().joined(separator: " ") : words.joined(separator: " ")
        let r = GuidanceRoute(steps: [
            GuidanceStep(instruction: "", distanceMeters: 0, points: [origin]),
            GuidanceStep(instruction: "Head north on Summit Ave", distanceMeters: Geo.distanceMeters(origin, corner), points: [origin, corner]),
            GuidanceStep(instruction: "Turn right onto \(road)", distanceMeters: Geo.distanceMeters(corner, dest), points: [corner, dest]),
            GuidanceStep(instruction: "Arrive at \(s.address)", distanceMeters: 0, points: [dest]),
        ], expectedSeconds: 210)
        route = r
        let here = Coordinate(latitude: origin.latitude + 0.0012, longitude: origin.longitude)
        position = here
        accuracy = 5
        progress = r.progress(at: here)
        stepIndex = progress?.stepIndex ?? 0
    }

    /// Where the screenshot's camera looks: just ahead of the made-up truck, tilted like a driving view.
    var demoCamera: MapCamera? {
        guard isDemo, let here = position else { return nil }
        let ahead = Coordinate(latitude: here.latitude + 0.0016, longitude: here.longitude + 0.0006)
        return MapCamera(centerCoordinate: ahead.clPoint, distance: 1700, heading: 0, pitch: 45)
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.handle(last) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.running, !self.isDemo else { return }
            switch status {
            case .denied, .restricted:
                self.problem = "Location is off for this app, so the map cannot follow you. Turn it on in Settings."
            case .notDetermined:
                break
            default:
                self.manager.startUpdatingLocation()
            }
        }
    }
}

/// A visit to log from Drive mode (VisitSheet in TodayView.swift).
private struct DriveVisitTarget: Identifiable {
    let id = UUID()
    let site: Site
    /// Only when the GPS put the truck at the site, so the proof record does not claim a check it did not make.
    let arrivedAt: Date?
}

// MARK: - The screen

struct DriveModeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    let day: Date

    @State private var session: DriveSession?
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @AppStorage(RouteMapStyle.storageKey) private var mapStyle: RouteMapStyle = .standard
    @AppStorage("driveVoiceMuted") private var muted = false
    @State private var visit: DriveVisitTarget?
    @State private var editingNotes = false
    @State private var notesDraft = ""
    @State private var problem: String?
    /// Stops whose arrival is recorded (Arrived was tapped, or a check-in was already saved today).
    @State private var arrivedIDs: Set<UUID> = []
    @State private var idleBefore = false

    private var d: AppData { model.data }
    private var tint: Color { Theme.accent(d.profile.accentColor) }
    private var metric: Bool { Locale.current.measurementSystem == .metric }

    var body: some View {
        ZStack {
            Look.page.ignoresSafeArea()
            if let session {
                content(session)
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: start)
        .onDisappear(perform: stop)
        .onChange(of: scenePhase) { _, phase in if phase == .active { session?.resume() } }
        .onChange(of: muted) { _, on in session?.muted = on }
        .sheet(item: $visit) { v in
            VisitSheet(site: v.site, stormID: model.visitStormName, arrivedAt: v.arrivedAt)   // TodayView.swift
        }
    }

    // MARK: layout

    private func content(_ s: DriveSession) -> some View {
        ZStack(alignment: .top) {
            map(s).ignoresSafeArea()
            VStack(spacing: 10) {
                banner(s)
                HStack(alignment: .top) {
                    Spacer()
                    VStack(alignment: .trailing, spacing: 10) {
                        MapStyleButton(style: $mapStyle)   // RouteMapStyle.swift
                        Button { muted.toggle() } label: {
                            MapFloatingButton(icon: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(muted ? "Turn the voice on" : "Mute the voice")
                        if !s.isDemo && !camera.followsUserLocation {
                            Button(action: recenter) { MapFloatingButton(icon: "location.north.line.fill") }
                                .buttonStyle(.plain).accessibilityLabel("Follow my position")
                        }
                        overflowMenu(s)
                    }
                }
                Spacer(minLength: 0)
                bottomCard(s)
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            .frame(maxWidth: 640)
        }
    }

    private func map(_ s: DriveSession) -> some View {
        Map(position: $camera) {
            UserAnnotation()
            if s.isDemo, let here = s.position {
                Annotation("", coordinate: here.clPoint, anchor: .center) {
                    Image(systemName: "location.north.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.white)
                        .frame(width: 34, height: 34).background(Color.blue, in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 3))
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                }
            }
            if let line = s.route?.line, line.count > 1 {
                MapPolyline(coordinates: line.map(\.clPoint))
                    .stroke(tint, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            }
            ForEach(s.upcomingStops) { stop in
                Annotation("", coordinate: stop.coordinate.clPoint, anchor: .center) {
                    DrivePin(text: "\(s.queue.number(of: stop.id) ?? 0)", tint: tint, current: stop.id == s.currentStop?.id)
                        .accessibilityLabel(stop.title)
                }
            }
            if let yard = s.yardDestination {
                Annotation("", coordinate: yard.clPoint, anchor: .center) {
                    Image(systemName: "house.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.white)
                        .frame(width: 34, height: 34).background(Color.green, in: Circle())
                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                        .accessibilityLabel("The yard")
                }
            }
        }
        .mapStyle(mapStyle.mapStyle(traffic: true))
        .mapControls { MapCompass() }
        #if os(iOS)
        .safeAreaPadding(.top, 120)
        .safeAreaPadding(.bottom, 280)
        #endif
    }

    // MARK: the next turn

    private struct BannerLook {
        var icon: String
        var tint: Color
        var distance: String?
        var text: String
        var then: String?
    }

    private func bannerLook(_ s: DriveSession) -> BannerLook {
        let name = s.destinationName
        if s.destination == nil {
            return BannerLook(icon: "checkmark.seal.fill", tint: .green, distance: nil, text: "Route done", then: nil)
        }
        if s.arrived || s.holding || (s.currentStop.map { arrivedIDs.contains($0.id) } ?? false) {
            let text = s.yardDestination != nil ? "Back at the yard" : "Arrived at \(name)"
            return BannerLook(icon: "mappin.circle.fill", tint: .green, distance: nil, text: text, then: s.problem)
        }
        guard let route = s.route else {
            if s.routing {
                return BannerLook(icon: "arrow.triangle.turn.up.right.diamond.fill", tint: tint, distance: nil,
                                  text: "Finding the way to \(name)...", then: nil)
            }
            return BannerLook(icon: "location.slash.fill", tint: .orange, distance: nil,
                              text: s.problem ?? "Waiting for your position...", then: nil)
        }
        let index: Int = s.progress?.stepIndex ?? (route.steps.firstIndex { !$0.isSilent } ?? 0)
        guard route.steps.indices.contains(index) else {
            return BannerLook(icon: "arrow.up", tint: tint, distance: nil, text: "Drive to \(name)", then: s.problem)
        }
        let step = route.steps[index]
        let text = step.isSilent ? "Drive to \(name)" : step.instruction
        let distance = s.progress.map { DriveText.distance($0.distanceToManeuverMeters, metric: metric) }
        var then: String? = s.problem
        if then == nil, index + 1 < route.steps.count,
           let next = route.steps[(index + 1)...].first(where: { !$0.isSilent }) {
            let words: String = next.instruction.prefix(1).lowercased() + next.instruction.dropFirst()
            then = "Then " + words
        }
        return BannerLook(icon: step.maneuver.symbol, tint: tint, distance: distance, text: text, then: then)
    }

    private func banner(_ s: DriveSession) -> some View {
        let look = bannerLook(s)
        return HStack(spacing: 14) {
            Image(systemName: look.icon).font(.system(size: 30, weight: .bold)).foregroundStyle(Color.white)
                .frame(width: 62, height: 62)
                .background(look.tint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if let distance = look.distance {
                    Text(distance).font(.title.bold()).monospacedDigit().lineLimit(1)
                }
                Text(look.text).font(.title3.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                if let then = look.then {
                    Text(then).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(Look.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: the stop

    @ViewBuilder private func bottomCard(_ s: DriveSession) -> some View {
        if let stop = s.currentStop {
            stopCard(s, stop)
                .onChange(of: stop.id) { editingNotes = false }
        } else if s.yardDestination != nil {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        CapsLabel(text: "Back to the yard")
                        Spacer()
                        Text(etaText(s)).font(.subheadline.weight(.semibold)).foregroundStyle(tint).monospacedDigit()
                    }
                    Text(summaryText(s)).font(.headline)
                    PrimaryActionButton(title: "End route", icon: "checkmark") { dismiss() }
                }
            }
        } else {
            finishedCard(s)
        }
    }

    private func stopCard(_ s: DriveSession, _ stop: DriveStop) -> some View {
        let here = s.arrived || s.holding || arrivedIDs.contains(stop.id)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    CapsLabel(text: "Stop \(s.queue.number(of: stop.id) ?? 1) of \(s.queue.count)")
                    Spacer()
                    Text(here ? "Here now" : etaText(s)).font(.subheadline.weight(.semibold))
                        .foregroundStyle(here ? Color.green : tint).monospacedDigit().lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.title).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.8)
                    Text(stop.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                instructions(stop)
                notes(stop)
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
                actions(s, stop, here: here)
                if here {
                    PrimaryActionButton(title: "Done, next stop", icon: "checkmark") { finish(s, stop) }
                } else {
                    PrimaryActionButton(title: "Arrived", icon: "mappin.and.ellipse") { arrive(s, stop) }
                }
            }
        }
    }

    /// The property's standing instructions (gate code, where to pile snow), big, and editable by people who may
    /// change clients. Saved on the site, so they sync and show the next time anyone drives there.
    @ViewBuilder private func instructions(_ stop: DriveStop) -> some View {
        let site = stop.siteID.flatMap { id in d.sites.first { $0.id == id } }
        let text = site?.instructions ?? ""
        let canEdit = site != nil && d.can(.editClients)
        if editingNotes, let site {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Gate code, where to pile snow, dogs...", text: $notesDraft, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(12)
                    .background(Look.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Look.fieldStroke, lineWidth: 1))
                HStack(spacing: 8) {
                    smallButton("Cancel", filled: false) { editingNotes = false }
                    smallButton("Save for this property", filled: true) { saveInstructions(site.id) }
                }
            }
        } else if !text.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "key.fill").font(.headline).foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(text).font(.headline).foregroundStyle(.primary).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Property instructions: \(text)")
                Spacer(minLength: 0)
                if canEdit {
                    Button { beginEditing(text) } label: {
                        Image(systemName: "pencil").font(.headline).foregroundStyle(.orange).frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit the property instructions")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1))
        } else if canEdit {
            Button { beginEditing("") } label: {
                Label("Add a gate code or instructions", systemImage: "plus.circle.fill").font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .buttonStyle(.plain)
        }
    }

    /// The job's notes (or a one-off stop's note), and the note from the last visit logged at this property.
    @ViewBuilder private func notes(_ stop: DriveStop) -> some View {
        let job = stop.jobID.flatMap { id in d.jobs.first { $0.id == id } }
        let jobNote = job?.notes ?? d.adHocStops.first { $0.id == stop.id }?.note ?? ""
        if !jobNote.isEmpty {
            Label(jobNote, systemImage: "note.text").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        if let siteID = stop.siteID,
           let last = d.visitLog.records(forSite: siteID).filter({ !$0.note.isEmpty }).max(by: { $0.arrival < $1.arrival }) {
            Label("Last visit, \(last.arrival.formatted(.dateTime.month(.abbreviated).day())): \(last.note)",
                  systemImage: "clock.arrow.circlepath")
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    @ViewBuilder private func actions(_ s: DriveSession, _ stop: DriveStop, here: Bool) -> some View {
        let phone = stop.customerID.flatMap { id in d.customers.first { $0.id == id } }?.phone ?? ""
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        let callURL = digits.count >= 7 ? URL(string: "tel:\(digits)") : nil
        let textURL = digits.count >= 7 ? URL(string: "sms:\(digits)") : nil
        let canLog = stop.siteID != nil && d.can(.logVisits)
        HStack(alignment: .top, spacing: 8) {
            if let callURL { roundLink("Call", "phone.fill", callURL) }
            if let textURL { roundLink("Text", "message.fill", textURL) }
            if canLog {
                roundButton(here ? "Log visit" : "Visit note", "square.and.pencil") { openVisit(s, stop) }
            }
            roundButton("Skip", "forward.fill") { skip(s, stop) }
        }
    }

    private func finishedCard(_ s: DriveSession) -> some View {
        let yard = d.routeFinishCoordinate(start: d.routeStartCoordinate) ?? d.depot
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CapsLabel(text: "Route done")
                Text(summaryText(s)).font(.title3.weight(.semibold))
                if !s.queue.skipped.isEmpty {
                    SecondaryActionButton(title: "Go back to \(s.queue.skipped.count) skipped", icon: "arrow.uturn.backward") {
                        s.revisitSkipped()
                    }
                }
                if let yard {
                    PrimaryActionButton(title: "Back to the yard", icon: "house.fill") { s.driveTo(yard: yard) }
                }
                SecondaryActionButton(title: "End route", icon: "xmark") { dismiss() }
            }
        }
    }

    private func overflowMenu(_ s: DriveSession) -> some View {
        Menu {
            if let c = s.destinationCoordinate, let url = NavigationLinks.appleMaps(to: c, from: s.position) {
                Button { openURL(url) } label: { Label("Open in Apple Maps", systemImage: "map") }
            }
            if let stop = s.currentStop {
                Button { skip(s, stop) } label: { Label("Skip this stop", systemImage: "forward.fill") }
            }
            Divider()
            Button(role: .destructive) { dismiss() } label: { Label("End route", systemImage: "xmark.circle") }
        } label: {
            MapFloatingButton(icon: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
    }

    // MARK: small pieces

    private func roundLink(_ title: String, _ icon: String, _ url: URL) -> some View {
        Link(destination: url) { roundLabel(title, icon) }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title) the client")
    }

    private func roundButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { roundLabel(title, icon) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }

    private func roundLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 46, height: 46).background(tint.opacity(0.16), in: Circle())
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func smallButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(filled ? Color.white : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: filled ? .infinity : nil)
                .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(Look.pill), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func etaText(_ s: DriveSession) -> String {
        guard let seconds = s.remainingSeconds else { return s.routing ? "Finding the way..." : "" }
        let at = Date().addingTimeInterval(seconds).formatted(date: .omitted, time: .shortened)
        return "Arrive \(at) · \(DriveText.duration(seconds))"
    }

    private func summaryText(_ s: DriveSession) -> String {
        DriveText.summary(done: s.queue.done.count, skipped: s.queue.skipped.count, elapsedSeconds: Date().timeIntervalSince(s.startedAt))
    }

    // MARK: actions

    private func start() {
        guard session == nil else { return }
        let stops = DriveStop.load(d, day: day)
        var arrived = Set<UUID>()
        var left: [UUID] = []
        for stop in stops {
            guard let jobID = stop.jobID, let check = d.jobs.first(where: { $0.id == jobID })?.checkIn(on: day) else { continue }
            arrived.insert(stop.id)
            if check.departedAt != nil { left.append(stop.id) }
        }
        arrivedIDs = arrived
        let s = DriveSession(stops: stops, done: left, start: d.routeStartCoordinate)
        s.muted = muted
        s.metric = metric
        session = s
        if ScreenshotMode.shot == "drive" {
            s.startDemo()
            if let c = s.demoCamera { camera = .camera(c) }
        } else {
            s.begin()
        }
        #if os(iOS)
        idleBefore = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true   // the screen stays on while driving
        #endif
    }

    private func stop() {
        session?.end()
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = idleBefore
        #endif
    }

    private func recenter() {
        withAnimation { camera = .userLocation(followsHeading: true, fallback: .automatic) }
    }

    /// Saves the arrival on today's job (the same check-in automatic check-in saves), then opens Log visit.
    private func arrive(_ s: DriveSession, _ stop: DriveStop) {
        problem = nil
        let now = Date()
        if let jobID = stop.jobID, Calendar.current.isDateInToday(day),
           let job = d.jobs.first(where: { $0.id == jobID }), d.canAutoCheckIn(job) {
            if let p = model.edit({ _ = try $0.recordArrival(jobID: jobID, at: now) }) { problem = p }
        }
        let gps = s.arrived
        arrivedIDs.insert(stop.id)
        s.markArrived()
        refreshLiveETA()
        if stop.siteID != nil && d.can(.logVisits) {
            openVisit(s, stop, arrivedAt: gps ? now : nil)
        }
    }

    /// Saves the departure and marks the visit done, then drives on to the next stop.
    private func finish(_ s: DriveSession, _ stop: DriveStop) {
        problem = nil
        if let jobID = stop.jobID {
            let job = d.jobs.first { $0.id == jobID }
            if Calendar.current.isDateInToday(day), let job, d.canAutoCheckIn(job) {
                if let p = model.edit({ _ = try $0.recordDeparture(jobID: jobID, at: Date(), markDone: true) }) { problem = p }
            } else if job != nil && d.can(.editJobs) {
                if let p = model.setOccurrenceStatus(.done, id: jobID, on: day) { problem = p }
            }
        }
        editingNotes = false
        s.markDone(stop.id)
        refreshLiveETA()
    }

    /// Skips the stop for now. The job stays open, and the end of the route offers to go back to it.
    private func skip(_ s: DriveSession, _ stop: DriveStop) {
        problem = nil
        editingNotes = false
        s.skip(stop.id)
    }

    private func openVisit(_ s: DriveSession, _ stop: DriveStop, arrivedAt: Date? = nil) {
        guard d.can(.logVisits), let siteID = stop.siteID, let site = d.sites.first(where: { $0.id == siteID }) else { return }
        visit = DriveVisitTarget(site: site, arrivedAt: arrivedAt ?? (s.arrived ? Date() : nil))
    }

    private func beginEditing(_ text: String) {
        notesDraft = text
        editingNotes = true
    }

    private func saveInstructions(_ siteID: UUID) {
        if let p = model.edit({ try $0.setSiteInstructions(siteID: siteID, instructions: notesDraft) }) {
            problem = p
            return
        }
        problem = nil
        editingNotes = false
    }

    /// The client pages' arrival times move on at once when this phone shares its truck (AppModel+LiveETA.swift).
    /// Nothing is sent unless the owner or crew member already turned on "Show this truck to clients".
    private func refreshLiveETA() {
        Task { await model.liveETATick() }
    }
}

/// A numbered stop on the Drive mode map. The stop being driven to is bigger.
private struct DrivePin: View {
    let text: String
    let tint: Color
    let current: Bool
    var body: some View {
        Text(text).font(.system(size: current ? 16 : 13, weight: .bold)).monospacedDigit().foregroundStyle(Color.white)
            .padding(.horizontal, text.count > 2 ? 6 : 0)
            .frame(minWidth: current ? 38 : 28, minHeight: current ? 38 : 28)
            .background(current ? tint : Color.gray, in: Capsule())
            .overlay(Capsule().stroke(Color.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}
#endif
#endif
