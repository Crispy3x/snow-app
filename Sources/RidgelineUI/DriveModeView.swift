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

// Drive mode: the day's route run inside the app. A map that follows the truck, the next turn at the top with its
// distance and a voice, and the stop at the bottom: the property's standing instructions (gate code) and notes,
// Call and Text, Photos and notes, Arrived, Complete stop (logs the visit the usual way, so it is in the client's
// history, proof of service, reports and billing), Skip with a reason, the list of stops, and End route.
// The route in progress is saved on the phone after every change (RouteRun in RidgelineCore/DriveGuidance.swift),
// so leaving the app or a restart resumes it, and an old one can always be resumed or ended from the planner.
// Only while the app is open: no background location and no "Always" permission.

/// Opens Drive mode for one day's route.
struct DriveRequest: Identifiable, Equatable {
    let id = UUID()
    let day: Date
    /// A saved route ("Crew 1", SavedRoutes.swift) to drive instead of the day's planned stops.
    var savedRouteID: UUID? = nil
}

/// The route in progress, saved on this phone only (each phone drives its own route).
enum RouteRunStore {
    static let key = "driveRouteRun"

    static func load() -> RouteRun? {
        guard ScreenshotMode.shot == nil, let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(RouteRun.self, from: data)
    }

    static func save(_ run: RouteRun?) {
        guard ScreenshotMode.shot == nil else { return }
        if let run, let data = try? JSONEncoder().encode(run) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// A route that was left running and is recent enough to open again by itself when the app starts.
    static var resumable: RouteRun? {
        guard let run = load(), !run.isEnded, !run.isStale(now: Date()) else { return nil }
        return run
    }
}

extension View {
    /// Drive mode over everything: full screen on iPhone and iPad, a large sheet on a Mac.
    @ViewBuilder func driveModeCover(item: Binding<DriveRequest?>, onDismiss: (() -> Void)? = nil) -> some View {
        #if canImport(MapKit) && canImport(CoreLocation)
        #if os(iOS)
        fullScreenCover(item: item, onDismiss: onDismiss) { DriveModeView(day: $0.day, savedRouteID: $0.savedRouteID) }
        #else
        sheet(item: item, onDismiss: onDismiss) { DriveModeView(day: $0.day, savedRouteID: $0.savedRouteID).frame(minWidth: 900, minHeight: 700) }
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

enum DriveStops {
    /// The planner's stops for `day`, in the saved order, as stops of a route run.
    static func load(_ d: AppData, day: Date) -> [RouteRun.Stop] {
        let jobs = Dictionary(d.jobs(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let adHoc = Dictionary(d.adHocStops(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return d.orderedPlannerStops(on: day).map { s -> RouteRun.Stop in
            if let job = jobs[s.id] {
                let site = job.siteID.flatMap { id in d.sites.first { $0.id == id } }
                let address = site?.address ?? s.name
                let who = d.customerName(forJob: job)
                let title = !who.isEmpty ? who : (!job.title.isEmpty ? job.title : RouteText.addressLines(address).street)
                return RouteRun.Stop(id: s.id, jobID: job.id, siteID: job.siteID, customerID: job.customerID ?? site?.customerID,
                                     title: title, address: address, coordinate: s.coordinate)
            }
            let address = adHoc[s.id]?.address ?? s.name
            return RouteRun.Stop(id: s.id, title: RouteText.addressLines(address).street, address: address, coordinate: s.coordinate)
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

/// The live part of Drive mode: the route run, the phone's position, the way to the next stop, the turn coming up
/// and the voice.
@MainActor @Observable
final class DriveSession: NSObject, CLLocationManagerDelegate {
    enum Destination: Equatable {
        case stop(UUID)
        case yard(Coordinate)
    }

    private let fallbackStart: Coordinate?

    private(set) var run: RouteRun
    private(set) var destination: Destination?
    private(set) var route: GuidanceRoute?
    private(set) var progress: GuidanceProgress?
    private(set) var position: Coordinate?
    private(set) var routing = false
    /// Location is off, or Apple Maps gave no route.
    private(set) var problem: String?
    /// The phone is inside the check-in circle of the destination.
    private(set) var arrived = false
    /// Screenshots only: a made-up route and position, no GPS, no voice and nothing saved.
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
    @ObservationIgnored private var lastGood: Coordinate?
    @ObservationIgnored private var lastSaved = Date.distantPast

    init(run: RouteRun, start: Coordinate?) {
        self.run = run
        self.fallbackStart = start
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 5
        #if os(iOS)
        manager.activityType = .automotiveNavigation
        #endif
    }

    var currentStop: RouteRun.Stop? {
        if case .stop(let id)? = destination { return run.stop(id) }
        return nil
    }

    var yardDestination: Coordinate? {
        if case .yard(let c)? = destination { return c }
        return nil
    }

    var destinationCoordinate: Coordinate? { currentStop?.coordinate ?? yardDestination }
    var destinationName: String { currentStop?.title ?? "the yard" }
    /// At the stop: the GPS says so, or the driver tapped Arrived.
    var atStop: Bool { arrived || currentStop?.state == .arrived }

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
        save()
        if run.isEnded { return }
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            problem = "Location is off for this app, so the map cannot follow you. Turn it on in Settings."
        } else {
            if status == .notDetermined { manager.requestWhenInUseAuthorization() }
            manager.startUpdatingLocation()
        }
        goToCurrent()
    }

    /// Drive mode closes. The route stays saved unless it was ended.
    func end() {
        save()
        running = false
        generation += 1
        manager.stopUpdatingLocation()
        voice.stop()
    }

    /// Back in the app after the phone was locked: fresh positions, and a new route at once if the truck left it.
    func resume() {
        guard running, !isDemo, !run.isEnded else { return }
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
        checkOnNextFix = true
    }

    /// The app goes to the background: keep what was driven.
    func pause() { save() }

    private func save() {
        guard !isDemo else { return }
        lastSaved = Date()
        RouteRunStore.save(run)
    }

    // MARK: stops

    func arrive(_ id: UUID) {
        run.arrive(id, at: Date())
        save()
    }

    func complete(_ id: UUID, visitID: UUID?) {
        run.complete(id, at: Date(), visitID: visitID)
        save()
        goToCurrent()
    }

    func skip(_ id: UUID, reason: String, visitID: UUID?) {
        run.skip(id, reason: reason, at: Date(), visitID: visitID)
        save()
        goToCurrent()
    }

    func jump(to id: UUID) {
        run.jump(to: id, at: Date())
        save()
        goToCurrent()
    }

    func move(_ id: UUID, to index: Int) {
        run.move(id, to: index, at: Date())
        save()
        goToCurrent()
    }

    func revisitSkipped() {
        run.revisitSkipped(at: Date())
        save()
        goToCurrent()
    }

    func setDrafts(_ id: UUID, before: [PhotoRef], after: [PhotoRef], note: String) {
        run.setDrafts(id, before: before, after: after, note: note, at: Date())
        save()
    }

    func notePropertyNoteSaved() {
        run.notePropertyNoteSaved(at: Date())
        save()
    }

    func endRoute(skipRemaining: Bool) {
        run.end(at: Date(), skipRemaining: skipRemaining)
        save()
        setDestination(nil)
        manager.stopUpdatingLocation()
        say("Route ended.")
    }

    func driveTo(yard: Coordinate) {
        setDestination(.yard(yard))
        say("Heading back to the yard.")
    }

    private func goToCurrent() {
        if let id = run.current?.id {
            if destination != .stop(id) { setDestination(.stop(id)) }
        } else if yardDestination == nil, destination != nil {
            setDestination(nil)
            say("That was the last stop.")
        }
    }

    private func setDestination(_ next: Destination?) {
        destination = next
        route = nil
        progress = nil
        stepIndex = 0
        arrived = false
        routing = false
        announcer.reset()
        generation += 1
        guard next != nil, running, !isDemo else { return }
        Task { await fetchRoute() }
    }

    // MARK: the way there

    private func fetchRoute() async {
        guard let target = destinationCoordinate else { return }
        let fromFix = position != nil
        let previous = run.stops.last { $0.state == .done }?.coordinate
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
        if accuracy < 50 {
            if let last = lastGood {
                let step = Geo.distanceMeters(last, here)
                if step < 300 { run.addDistance(step) }
            }
            lastGood = here
            if Date().timeIntervalSince(lastSaved) > 30 { save() }
        }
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
        guard currentStop?.state != .arrived else { return }   // working at the stop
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

    /// A made-up route to the current stop, for the screenshot: Apple Maps may not answer on the build machine.
    func startDemo() {
        isDemo = true
        running = true
        guard let s = run.current else { return }
        destination = .stop(s.id)
        let dest = s.coordinate
        let origin = Coordinate(latitude: dest.latitude - 0.004, longitude: dest.longitude - 0.004)
        let corner = Coordinate(latitude: dest.latitude, longitude: origin.longitude)
        let words = RouteText.addressLines(s.address).street.split(separator: " ").map(String.init)
        let road = words.count > 1 && words[0].allSatisfy(\.isNumber) ? words.dropFirst().joined(separator: " ") : words.joined(separator: " ")
        let r = GuidanceRoute(steps: [
            GuidanceStep(instruction: "", distanceMeters: 0, points: [origin]),
            GuidanceStep(instruction: "Head north on Summit Ave", distanceMeters: Geo.distanceMeters(origin, corner), points: [origin, corner]),
            GuidanceStep(instruction: "Turn right onto \(road)", distanceMeters: Geo.distanceMeters(corner, dest), points: [corner, dest]),
            GuidanceStep(instruction: "Arrive at \(RouteText.addressLines(s.address).street)", distanceMeters: 0, points: [dest]),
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
            guard self.running, !self.isDemo, !self.run.isEnded else { return }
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

/// The sheets Drive mode opens.
private enum DriveSheet: Identifiable {
    case work(UUID), complete(UUID), skip(UUID), stops
    var id: String {
        switch self {
        case .work(let id): return "work-" + id.uuidString
        case .complete(let id): return "complete-" + id.uuidString
        case .skip(let id): return "skip-" + id.uuidString
        case .stops: return "stops"
        }
    }
}

// MARK: - The screen

struct DriveModeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    let day: Date
    var savedRouteID: UUID? = nil

    @State private var session: DriveSession?
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @AppStorage(RouteMapStyle.storageKey) private var mapStyle: RouteMapStyle = .standard
    @AppStorage("driveVoiceMuted") private var muted = false
    /// Which app Navigate opens (NavigationHandoff.swift). In-app keeps the turn-by-turn here.
    @AppStorage(NavigationApp.storageKey) private var navApp: NavigationApp = .inApp
    @State private var sheet: DriveSheet?
    @State private var confirmEnd = false
    @State private var editingNotes = false
    @State private var notesDraft = ""
    @State private var problem: String?
    /// Stops the GPS put the truck at, so the visit's proof can say the location was checked.
    @State private var gpsArrivals: Set<UUID> = []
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { session?.resume() } else { session?.pause() }
        }
        .onChange(of: muted) { _, on in session?.muted = on }
        .onChange(of: session?.arrived ?? false) { _, now in
            // The GPS says the truck is at the stop: the same check-in as Arrived.
            if now, let s = session, let stop = s.currentStop, stop.state == .pending {
                gpsArrivals.insert(stop.id)
                arrive(s, stop)
            }
        }
        .sheet(item: $sheet) { which in sheetContent(which) }
        .confirmationDialog("End the route?", isPresented: $confirmEnd, titleVisibility: .visible) {
            let left = session?.run.openStops.count ?? 0
            Button("Mark \(left) left as skipped", role: .destructive) { endRoute(skipRemaining: true) }
            Button("Leave them unvisited") { endRoute(skipRemaining: false) }
            Button("Keep driving", role: .cancel) {}
        } message: {
            Text("\(session?.run.openStops.count ?? 0) stops are not done yet. Their jobs stay open either way.")
        }
    }

    // MARK: layout

    private func content(_ s: DriveSession) -> some View {
        ZStack(alignment: .top) {
            map(s).ignoresSafeArea()
            VStack(spacing: 10) {
                if !s.run.isEnded {
                    banner(s)
                    HStack(alignment: .top) {
                        Spacer()
                        VStack(alignment: .trailing, spacing: 10) {
                            finishChip(s)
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
                }
                Spacer(minLength: 0)
                bottomCard(s)
                if !s.run.isEnded { bottomBar(s) }
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            .frame(maxWidth: 640)
        }
    }

    /// End route on the left, always there; the progress in the middle; the list of stops on the right.
    private func bottomBar(_ s: DriveSession) -> some View {
        let done = s.run.stops.filter { !$0.isOpen }.count
        return HStack(spacing: 10) {
            Button(action: requestEnd) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(Color.red)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("End route")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(done) of \(s.run.count) finished").font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                ProgressView(value: Double(done), total: Double(max(s.run.count, 1))).tint(tint)
            }
            .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 48)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
            .accessibilityElement(children: .combine)
            Button { sheet = .stops } label: {
                Image(systemName: "list.bullet").font(.system(size: 18, weight: .bold)).foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("All stops, \(done) of \(s.run.count) finished")
        }
    }

    /// The flag chip: when the whole route should be done, from the drive to this stop, the time on site at every
    /// stop left, the drives between them, the drive to the finish and the break if it is still ahead.
    @ViewBuilder private func finishChip(_ s: DriveSession) -> some View {
        if let at = finishTime(s) {
            HStack(spacing: 6) {
                Image(systemName: "flag.checkered").font(.system(size: 15, weight: .semibold))
                Text(at.formatted(date: .omitted, time: .shortened)).font(.subheadline.weight(.bold)).monospacedDigit().lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Route done about \(at.formatted(date: .omitted, time: .shortened))")
        }
    }

    private func finishTime(_ s: DriveSession) -> Date? {
        let now = Date()
        var breakLeft = 0
        if let b = d.routeSettings.defaultBreak {
            if let w = b.window {
                let p = Calendar.current.dateComponents([.hour, .minute], from: now)
                if (p.hour ?? 0) * 60 + (p.minute ?? 0) < w.upperBound { breakLeft = b.minutes }
            } else if now.timeIntervalSince(s.run.startedAt) < b.afterHours * 3600 {
                breakLeft = b.minutes
            }
        }
        let finish = d.routeFinishCoordinate(start: d.routeStartCoordinate)
        return s.run.estimatedFinish(now: now, from: s.position, currentLegSeconds: s.currentStop == nil ? nil : s.remainingSeconds,
                                     serviceMinutes: { d.serviceMinutes(for: $0) }, finish: finish, breakMinutesLeft: breakLeft)
    }

    private func map(_ s: DriveSession) -> some View {
        Map(position: $camera) {
            UserAnnotation()
            if s.isDemo, let here = s.position, !s.run.isEnded {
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
            ForEach(s.run.stops) { stop in
                Annotation("", coordinate: stop.coordinate.clPoint, anchor: .center) {
                    DrivePin(text: "\(s.run.number(of: stop.id) ?? 0)", tint: tint, state: stop.state,
                             current: stop.id == s.currentStop?.id)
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
        .safeAreaPadding(.top, 170)
        .safeAreaPadding(.bottom, 320)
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
            return BannerLook(icon: "checkmark.seal.fill", tint: .green, distance: nil, text: "Every stop is done or skipped",
                              then: "End the route, or head back to the yard.")
        }
        if s.atStop {
            let text = s.yardDestination != nil ? "Back at the yard" : "At \(name)"
            let then = s.yardDestination != nil ? nil : "Take photos and notes, then tap Done."
            return BannerLook(icon: "mappin.circle.fill", tint: .green, distance: nil, text: text, then: s.problem ?? then)
        }
        guard let route = s.route else {
            if s.routing {
                return BannerLook(icon: "arrow.triangle.turn.up.right.diamond.fill", tint: tint, distance: nil,
                                  text: "Finding directions...", then: "To \(name)")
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

    // MARK: the bottom card

    @ViewBuilder private func bottomCard(_ s: DriveSession) -> some View {
        if s.run.isEnded {
            summaryCard(s)
        } else if let stop = s.currentStop {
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
                    PrimaryActionButton(title: "End route", icon: "flag.checkered") { requestEnd() }
                }
            }
        } else {
            finishedCard(s)
        }
    }

    /// The current stop: the street big, the town and client under it, "1/10 · ID A2 · ⏱ 10 min", the gate code and
    /// notes, Call, Text, Photos, Note (and Navigate when another app gives the directions), then Failed and Done.
    private func stopCard(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
        let here = s.atStop
        let lines = RouteText.addressLines(stop.address)
        let second = [lines.rest, stop.title == lines.street ? "" : stop.title].filter { !$0.isEmpty }.joined(separator: " · ")
        let code = d.routeStopCodes(s.run.stops.map { RouteStopKey(id: $0.id, siteID: $0.siteID, customerID: $0.customerID) })[stop.id]
        var meta = ["\(s.run.number(of: stop.id) ?? 1)/\(s.run.count)"]
        if let code { meta.append("ID \(code)") }
        let minutes = d.serviceMinutes(for: stop)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(lines.street.isEmpty ? stop.title : lines.street).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.75)
                        if !second.isEmpty { Text(second).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                        HStack(spacing: 4) {
                            Text(meta.joined(separator: " · ") + " ·")
                            Image(systemName: "timer").font(.caption.weight(.bold))
                            Text("\(minutes) min")
                        }
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Stop \(meta.joined(separator: ", ")), \(minutes) minutes on site")
                    }
                    Spacer(minLength: 4)
                    Text(here ? "Here now" : etaText(s)).font(.footnote.weight(.semibold))
                        .foregroundStyle(here ? Color.green : tint).monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2)
                }
                instructions(s, stop)
                notes(stop)
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.orange)
                }
                actions(s, stop)
                HStack(spacing: 10) {
                    outcomeButton("Failed", icon: "xmark.square.fill", color: .red) { sheet = .skip(stop.id) }
                        .accessibilityHint("Skip this stop with a reason")
                    outcomeButton("Done", icon: "checkmark.square.fill", color: .green) { done(s, stop) }
                        .accessibilityHint(stop.siteID != nil && d.can(.logVisits) ? "Log the visit and go to the next stop" : "Go to the next stop")
                }
            }
        }
    }

    /// A big square-cornered button with a box icon: Failed (red x) and Done (green check).
    private func outcomeButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 26, weight: .semibold)).foregroundStyle(color)
                Text(title).font(.title3.weight(.bold)).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(color.opacity(0.45), lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// The property's standing instructions (gate code, where to pile snow), big, and editable by people who may
    /// change clients. Saved on the site, so they sync and show the next time anyone drives there.
    @ViewBuilder private func instructions(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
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
                    smallButton("Save for this property", filled: true) { saveInstructions(s, site.id) }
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

    /// The job's notes (or a one-off stop's note), the note from the last visit logged here, and what was noted and
    /// photographed at this stop so far.
    @ViewBuilder private func notes(_ stop: RouteRun.Stop) -> some View {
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
        if !stop.visitNote.isEmpty || stop.photoCount > 0 {
            let photos = stop.photoCount == 1 ? "1 photo" : "\(stop.photoCount) photos"
            let text = stop.visitNote.isEmpty ? photos : (stop.photoCount > 0 ? "\(photos). \(stop.visitNote)" : stop.visitNote)
            Label("This visit: \(text)", systemImage: "camera.fill").font(.subheadline).foregroundStyle(tint).lineLimit(2)
        }
    }

    @ViewBuilder private func actions(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
        let phone = stop.customerID.flatMap { id in d.customers.first { $0.id == id } }?.phone ?? ""
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        let callURL = digits.count >= 7 ? URL(string: "tel:\(digits)") : nil
        let textURL = digits.count >= 7 ? URL(string: "sms:\(digits)") : nil
        HStack(alignment: .top, spacing: 6) {
            if let callURL { roundLink("Call", "phone.fill", callURL) }
            if let textURL { roundLink("Text", "message.fill", textURL) }
            if stop.siteID != nil && d.can(.logVisits) {
                roundButton(stop.photoCount > 0 ? "Photos (\(stop.photoCount))" : "Photos", "camera.fill") { sheet = .work(stop.id) }
            }
            roundButton("Note", "square.and.pencil") { sheet = .work(stop.id) }
            if navApp.isExternal, let url = NavigationHandoff.url(navApp, coordinate: stop.coordinate, address: stop.address) {
                roundButton(navApp.shortName, "arrow.triangle.turn.up.right.diamond.fill") { openURL(url) }
                    .accessibilityLabel(NavigationHandoff.buttonTitle(navApp))
            }
        }
    }

    private func finishedCard(_ s: DriveSession) -> some View {
        let yard = d.routeFinishCoordinate(start: d.routeStartCoordinate) ?? d.depot
        let skipped = s.run.stops.filter { $0.state == .skipped }.count
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                CapsLabel(text: "Last stop done")
                Text(DriveText.summary(done: s.run.stops.filter { $0.state == .done }.count, skipped: skipped,
                                       elapsedSeconds: Date().timeIntervalSince(s.run.startedAt)))
                    .font(.title3.weight(.semibold))
                if skipped > 0 {
                    SecondaryActionButton(title: "Go back to \(skipped) skipped", icon: "arrow.uturn.backward") { s.revisitSkipped() }
                }
                if let yard {
                    SecondaryActionButton(title: "Back to the yard", icon: "house.fill") { s.driveTo(yard: yard) }
                }
                PrimaryActionButton(title: "End route", icon: "flag.checkered") { requestEnd() }
            }
        }
    }

    /// The end of the route: what was done, and Done back to the planner.
    private func summaryCard(_ s: DriveSession) -> some View {
        let sum = s.run.summary(now: Date())
        let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
        return Card {
            VStack(alignment: .leading, spacing: 14) {
                CapsLabel(text: "Route summary")
                Text(s.run.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())).font(.title2.bold())
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    stat("\(sum.done)", "Done", .green)
                    stat("\(sum.skipped)", "Skipped", .orange)
                    stat("\(sum.unvisited)", "Not visited", .secondary)
                    stat(DriveText.duration(sum.elapsedSeconds), "On the road", tint)
                    stat(sum.meters > 0 ? DriveText.distance(sum.meters, metric: metric) : "–", "Driven", tint)
                    stat("\(sum.photos)", "Photos", tint)
                }
                if sum.notes > 0 {
                    Label(sum.notes == 1 ? "1 note added" : "\(sum.notes) notes added", systemImage: "square.and.pencil")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                let skips = s.run.stops.filter { $0.state == .skipped }
                if !skips.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(skips.prefix(3)) { stop in
                            Text("\(stop.title): \(stop.skipReason ?? "Skipped")").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if skips.count > 3 {
                            Text("and \(skips.count - 3) more").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                PrimaryActionButton(title: "Done", icon: "checkmark") { finishSummary() }
            }
        }
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.bold()).monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func overflowMenu(_ s: DriveSession) -> some View {
        Menu {
            if let c = s.destinationCoordinate,
               let url = NavigationHandoff.url(navApp == .inApp ? .appleMaps : navApp, coordinate: c, from: s.position) {
                Button { openURL(url) } label: { Label("Open in \(navApp.shortName)", systemImage: "map") }
            }
            Picker(selection: $navApp) {
                ForEach(NavigationApp.allCases) { a in Text(a.title).tag(a) }
            } label: {
                Label("Navigate with", systemImage: "arrow.triangle.turn.up.right.diamond")
            }
            .pickerStyle(.menu)
            Button { sheet = .stops } label: { Label("All stops", systemImage: "list.number") }
            if let stop = s.currentStop {
                Button { sheet = .skip(stop.id) } label: { Label("Failed / skip this stop", systemImage: "xmark.square") }
            }
            Divider()
            Button { dismiss() } label: { Label("Back to the planner (route keeps going)", systemImage: "chevron.down") }
            Button(role: .destructive, action: requestEnd) { Label("End route", systemImage: "xmark.circle") }
        } label: {
            MapFloatingButton(icon: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
    }

    // MARK: sheets

    @ViewBuilder private func sheetContent(_ which: DriveSheet) -> some View {
        if let s = session {
            switch which {
            case .work(let id):
                if let stop = s.run.stop(id) {
                    DriveStopWorkSheet(session: s, stop: stop)
                }
            case .complete(let id):
                if let stop = s.run.stop(id), let siteID = stop.siteID, let site = d.sites.first(where: { $0.id == siteID }) {
                    let gps = gpsArrivals.contains(id)
                    VisitSheet(site: site, stormID: model.visitStormName, arrivedAt: gps ? stop.arrivedAt : nil,   // TodayView.swift
                               startedAt: stop.arrivedAt, beforePhotos: stop.beforePhotos, afterPhotos: stop.afterPhotos,
                               note: stop.visitNote) { record in
                        visitSaved(s, stop, record)
                    }
                }
            case .skip(let id):
                if let stop = s.run.stop(id) {
                    DriveSkipSheet(stop: stop, canRecord: stop.siteID != nil && d.can(.logVisits)) { reason, record in
                        skip(s, stop, reason: reason, record: record)
                    }
                    .presentationDetents([.medium, .large])
                }
            case .stops:
                DriveStopsSheet(session: s)
                    .presentationDetents([.medium, .large])
            }
        }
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
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.7)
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

    // MARK: actions

    private func start() {
        guard session == nil else { return }
        let now = Date()
        let shot = ScreenshotMode.shot
        // A saved route (SavedRoutes.swift) drives its own stops in its own order; otherwise the day's planned stops.
        let route = savedRouteID.flatMap { id in d.savedRoutes.first { $0.id == id } }
        var run = RouteRun(date: day, stops: route.map { d.routeRunStops(for: $0, on: day) } ?? (savedRouteID == nil ? DriveStops.load(d, day: day) : []),
                           now: now)
        run.savedRouteID = savedRouteID
        run.savedRouteName = route?.name
        if shot == nil, var saved = RouteRunStore.load(), !saved.isEnded, saved.day == run.day, saved.savedRouteID == savedRouteID {
            if saved.savedRouteID == nil { saved.addNewStops(run.stops, at: now) }   // stops planned after the route started
            run = saved
        } else {
            if let id = route?.id, shot == nil { _ = model.edit { $0.markSavedRouteRun(id: id, at: now) } }
            // Check-ins already saved today (automatic check-in, or an earlier drive) carry over.
            for stop in run.stops {
                guard let jobID = stop.jobID, let check = d.jobs.first(where: { $0.id == jobID })?.checkIn(on: day) else { continue }
                if let left = check.departedAt { run.complete(stop.id, at: left) } else { run.arrive(stop.id, at: check.arrivedAt) }
            }
        }
        if shot == "driveSummary" { run = Self.demoSummary(run) }
        let s = DriveSession(run: run, start: d.routeStartCoordinate)
        s.muted = muted
        s.metric = metric
        session = s
        if shot == "drive" || shot == "driveSummary" {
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

    /// The screenshot of the end of a route: most stops done with photos, one skipped.
    private static func demoSummary(_ fresh: RouteRun) -> RouteRun {
        let started = Date().addingTimeInterval(-3 * 3600 - 25 * 60)
        var run = RouteRun(date: fresh.date, stops: fresh.stops, now: started)
        let photo = PhotoRef(kind: .after, filename: "sample.jpg", capturedAt: started, sha256: String(repeating: "0", count: 64))
        for (i, stop) in run.stops.enumerated() {
            let at = started.addingTimeInterval(Double(i + 1) * 12 * 60)
            if i == 4 {
                run.skip(stop.id, reason: "Car blocking the driveway", at: at)
                continue
            }
            run.arrive(stop.id, at: at)
            run.setDrafts(stop.id, before: [photo], after: [photo], note: i % 3 == 0 ? "Salted the steps" : "", at: at)
            run.complete(stop.id, at: at.addingTimeInterval(8 * 60))
        }
        run.addDistance(41_500)
        run.notePropertyNoteSaved(at: started.addingTimeInterval(3600))
        run.end(at: started.addingTimeInterval(3 * 3600 + 25 * 60), skipRemaining: false)
        return run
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

    private func requestEnd() {
        guard let s = session else { return }
        if s.run.isEnded {
            finishSummary()
        } else if s.run.openStops.isEmpty {
            endRoute(skipRemaining: false)
        } else {
            confirmEnd = true
        }
    }

    private func endRoute(skipRemaining: Bool) {
        editingNotes = false
        session?.endRoute(skipRemaining: skipRemaining)
    }

    /// Done on the summary: the route is over and no longer saved.
    private func finishSummary() {
        RouteRunStore.save(nil)
        dismiss()
    }

    /// Saves the arrival on today's job (the same check-in automatic check-in saves).
    private func arrive(_ s: DriveSession, _ stop: RouteRun.Stop) {
        problem = nil
        if let jobID = stop.jobID, Calendar.current.isDateInToday(day),
           let job = d.jobs.first(where: { $0.id == jobID }), d.canAutoCheckIn(job) {
            if let p = model.edit({ _ = try $0.recordArrival(jobID: jobID, at: Date()) }) { problem = p }
        }
        s.arrive(stop.id)
        refreshLiveETA()
    }

    /// Done: checks in at the stop if that has not happened yet (GPS or Arrived), then completes it.
    private func done(_ s: DriveSession, _ stop: RouteRun.Stop) {
        if stop.state == .pending { arrive(s, stop) }
        complete(s, s.run.stop(stop.id) ?? stop)
    }

    /// Complete stop: Log visit (with the photos and note taken here) for a client property, otherwise straight on.
    private func complete(_ s: DriveSession, _ stop: RouteRun.Stop) {
        if stop.siteID != nil && d.can(.logVisits) {
            sheet = .complete(stop.id)
        } else {
            markJobDone(stop)
            s.complete(stop.id, visitID: nil)
            refreshLiveETA()
        }
    }

    /// The visit is in the log (proof of service, client history, billing). A visit saved as "could not service"
    /// skips the stop with its reason.
    private func visitSaved(_ s: DriveSession, _ stop: RouteRun.Stop, _ record: VisitRecord) {
        if case .skipped(let reason) = record.status {
            s.skip(stop.id, reason: reason, visitID: record.id)
        } else {
            markJobDone(stop)
            s.complete(stop.id, visitID: record.id)
        }
        refreshLiveETA()
    }

    private func markJobDone(_ stop: RouteRun.Stop) {
        problem = nil
        guard let jobID = stop.jobID, let job = d.jobs.first(where: { $0.id == jobID }) else { return }
        if Calendar.current.isDateInToday(day), d.canAutoCheckIn(job) {
            if let p = model.edit({ _ = try $0.recordDeparture(jobID: jobID, at: Date(), markDone: true) }) { problem = p }
        } else if d.can(.editJobs) {
            if let p = model.setOccurrenceStatus(.done, id: jobID, on: day) { problem = p }
        }
    }

    /// Skips the stop with its reason. With `record`, a skipped visit goes in the proof of service (never billed).
    /// The job stays open, and the end of the route offers to go back to it.
    private func skip(_ s: DriveSession, _ stop: RouteRun.Stop, reason: String, record: Bool) {
        problem = nil
        editingNotes = false
        var visitID: UUID?
        if record, let siteID = stop.siteID, d.can(.logVisits) {
            let now = Date()
            let name = (d.currentMember?.name ?? UserDefaults.standard.string(forKey: "crewMemberName") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let visit = VisitRecord(siteID: siteID, crewMemberName: name.isEmpty ? "Name not entered" : name, stormID: model.visitStormName,
                                    arrival: stop.arrivedAt ?? now, departure: now,
                                    geofence: gpsArrivals.contains(stop.id) ? .inside : .unknown,
                                    status: .skipped(reason: reason.trimmingCharacters(in: .whitespacesAndNewlines)),
                                    photos: stop.beforePhotos + stop.afterPhotos, note: stop.visitNote)
            model.record(visit)
            visitID = visit.id
        }
        s.skip(stop.id, reason: reason, visitID: visitID)
    }

    private func beginEditing(_ text: String) {
        notesDraft = text
        editingNotes = true
    }

    private func saveInstructions(_ s: DriveSession, _ siteID: UUID) {
        if let p = model.edit({ try $0.setSiteInstructions(siteID: siteID, instructions: notesDraft) }) {
            problem = p
            return
        }
        problem = nil
        editingNotes = false
        s.notePropertyNoteSaved()
    }

    /// The client pages' arrival times move on at once when this phone shares its truck (AppModel+LiveETA.swift).
    /// Nothing is sent unless the owner or crew member already turned on "Show this truck to clients".
    private func refreshLiveETA() {
        Task { await model.liveETATick() }
    }
}

// MARK: - Sheets

/// A small sheet in the app's style: a title, a close button, then cards.
private struct DriveSheetScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) { content }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// Photos and notes at a stop: before and after photos and a note for this visit (they go on the visit when the stop
/// is completed, and are kept if the app closes), and the property's standing note for every visit.
private struct DriveStopWorkSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: DriveSession
    let stop: RouteRun.Stop

    @State private var before: [PhotoRef] = []
    @State private var after: [PhotoRef] = []
    @State private var note = ""
    @State private var propertyNote = ""
    @State private var loaded = false

    private var site: Site? { stop.siteID.flatMap { id in model.data.sites.first { $0.id == id } } }
    private var canEditProperty: Bool { site != nil && model.data.can(.editClients) }
    private var canPhoto: Bool { site != nil && model.data.can(.logVisits) }

    private var stampLines: (Date) -> [String] {
        let address = stop.address, coordinate = session.position
        return { PhotoStamp.lines(capturedAt: $0, address: address, coordinate: coordinate, weatherNote: "") }
    }

    var body: some View {
        DriveSheetScaffold(title: stop.title) {
            if canPhoto {
                CardGroup(title: "Photos", footer: "Stamped with the time, address and GPS. They go on the visit when you complete the stop.") {
                    PhotoCaptureRow(title: "Before", kind: .before, photos: $before, stamp: stampLines)   // PhotoCapture.swift
                    RowDivider()
                    PhotoCaptureRow(title: "After", kind: .after, photos: $after, stamp: stampLines)
                }
            }
            CardGroup(title: "This visit", footer: "Saved with the visit in the proof of service.") {
                PillNotes(label: "Note", placeholder: "What was done, anything the client should know", text: $note)
            }
            if canEditProperty {
                CardGroup(title: "This property", footer: "Shown to anyone who drives here, every visit: gate code, where to pile snow, dogs.") {
                    PillNotes(label: "Standing instructions", placeholder: "Gate code, where to pile snow...", text: $propertyNote)
                }
            } else if let site, !site.instructions.isEmpty {
                CardGroup(title: "This property") { Text(site.instructions).font(.callout) }
            }
            PrimaryActionButton(title: "Done", icon: "checkmark") { dismiss() }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let current = session.run.stop(stop.id) ?? stop
            before = current.beforePhotos
            after = current.afterPhotos
            note = current.visitNote
            propertyNote = site?.instructions ?? ""
        }
        .onDisappear(perform: commit)
    }

    private func commit() {
        session.setDrafts(stop.id, before: before, after: after, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        guard canEditProperty, let site else { return }
        let text = propertyNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != site.instructions else { return }
        if model.edit({ try $0.setSiteInstructions(siteID: site.id, instructions: text) }) == nil {
            session.notePropertyNoteSaved()
        }
    }
}

/// Skip stop: why, and whether it goes in the proof of service as a skipped visit.
private struct DriveSkipSheet: View {
    @Environment(\.dismiss) private var dismiss
    let stop: RouteRun.Stop
    let canRecord: Bool
    let onSkip: (String, Bool) -> Void

    @State private var reason = ""
    @State private var record = true

    private static let reasons = ["Car or gate blocking the way", "Client asked to skip", "Not enough snow to clear", "Come back later today"]
    private var clean: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        DriveSheetScaffold(title: "Skip \(stop.title)") {
            CardGroup(title: "Why") {
                ForEach(Self.reasons, id: \.self) { r in
                    Button {
                        reason = r
                        record = r != "Come back later today"
                    } label: {
                        HStack {
                            Text(r).font(.body.weight(.medium)).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: reason == r ? "checkmark.circle.fill" : "circle").font(.title3)
                                .foregroundStyle(reason == r ? Color.accentColor : Color.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                }
                PillField(label: "Other reason", placeholder: "Type the reason", text: $reason)
            }
            if canRecord {
                CardGroup(footer: "A skipped visit goes in the client's proof of service with the reason. It is never billed.") {
                    Toggle("Record it as a skipped visit", isOn: $record).font(.body.weight(.medium))
                }
            }
            PrimaryActionButton(title: "Skip stop", icon: "forward.fill") {
                onSkip(clean, record && canRecord)
                dismiss()
            }
            .disabled(clean.isEmpty)
            .opacity(clean.isEmpty ? 0.5 : 1)
        }
    }
}

/// Every stop on the route with what happened at it. Tap one to drive there next; reorder on iPhone and iPad.
private struct DriveStopsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: DriveSession
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    private var tint: Color { Theme.accent(model.data.profile.accentColor) }

    var body: some View {
        let run = session.run
        let finished = run.stops.filter { !$0.isOpen }.count
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Stops").font(.title3.weight(.semibold))
                    Text("\(finished) of \(run.count) finished").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                #if os(iOS)
                Button(editMode == .active ? "Done" : "Reorder") {
                    withAnimation { editMode = editMode == .active ? .inactive : .active }
                }
                .font(.subheadline.weight(.semibold))
                #endif
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            List {
                ForEach(run.stops) { stop in
                    row(run, stop)
                        .listRowBackground(Look.card)
                }
                .onMove { from, to in
                    guard let f = from.first, run.stops.indices.contains(f) else { return }
                    session.move(run.stops[f].id, to: to > f ? to - 1 : to)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            #if os(iOS)
            .environment(\.editMode, $editMode)
            #endif
        }
        .background(Look.sheet.ignoresSafeArea())
    }

    private func row(_ run: RouteRun, _ stop: RouteRun.Stop) -> some View {
        let isCurrent = run.current?.id == stop.id
        return Button {
            session.jump(to: stop.id)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text("\(run.number(of: stop.id) ?? 0)").font(.subheadline.weight(.bold)).monospacedDigit()
                    .foregroundStyle(isCurrent ? Color.white : tint)
                    .frame(minWidth: 30, minHeight: 30)
                    .background(isCurrent ? tint : tint.opacity(0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.title).font(.body.weight(.medium)).foregroundStyle(stop.isOpen ? Color.primary : Color.secondary).lineLimit(1)
                    Text(stop.state == .skipped ? (stop.skipReason ?? "Skipped") : stop.address)
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                switch stop.state {
                case .done: StatusPill(text: "Done", color: .green)
                case .skipped: StatusPill(text: "Skipped", color: .orange)
                case .arrived: StatusPill(text: "Here", color: .blue)
                case .pending: if isCurrent { StatusPill(text: "Next", color: tint) }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(stop.state == .done)
        .accessibilityHint(stop.state == .done ? "" : "Drive here next")
    }
}

/// A numbered stop on the Drive mode map. The stop being driven to is bigger; finished stops are grey.
private struct DrivePin: View {
    let text: String
    let tint: Color
    let state: RouteRun.StopState
    let current: Bool

    private var fill: Color {
        if current { return tint }
        switch state {
        case .done: return .green.opacity(0.75)
        case .skipped: return .gray
        case .pending, .arrived: return tint.opacity(0.85)
        }
    }

    var body: some View {
        Group {
            if state == .done && !current {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
            } else {
                Text(text).font(.system(size: current ? 16 : 13, weight: .bold)).monospacedDigit()
            }
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, text.count > 2 ? 6 : 0)
        .frame(minWidth: current ? 38 : 28, minHeight: current ? 38 : 28)
        .background(fill, in: Capsule())
        .overlay(Capsule().stroke(Color.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}
#endif
#endif
