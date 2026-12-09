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
// Call and Text, Photos and the stop's log (services, salt, crew, depth: FieldFlowViews.swift), check-in by GPS or by
// hand with the time on site, Done (checks out and logs the visit the usual way, so it is in the client's history,
// proof of service, reports and billing, with no extra sheet), Failed with a reason, breaks, the list of stops, and
// End route. The route run's record (trail, stops, breaks: RouteRunRecord.swift) is saved every two minutes, at each
// stop and at the end, and synced to the team.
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
    @ObservationIgnored private var lastFix: LocationFix?
    @ObservationIgnored private var departCount = 0
    @ObservationIgnored private var departSince: Date?
    /// GPS points for the route run's record, saved by the screen through `onRecordDue`.
    @ObservationIgnored var recorder = RouteRunRecorder()
    /// Called when the record should be saved (every two minutes while GPS points come in).
    @ObservationIgnored var onRecordDue: (@MainActor () -> Void)?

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

    /// Where the phone is now, as a point to save on a visit. Nil without a recent, usable fix.
    var currentPoint: VisitGPSPoint? {
        guard let fix = lastFix, Date().timeIntervalSince(fix.timestamp) < 120 else { return nil }
        return VisitGPSPoint(fix: fix)
    }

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

    func arrive(_ id: UUID, method: VisitCheckMethod, point: VisitGPSPoint?) {
        run.arrive(id, at: Date(), method: method, point: point)
        departCount = 0
        departSince = nil
        save()
    }

    /// Done: the stop is finished at `at` (when the GPS saw the truck leave, or now).
    func complete(_ id: UUID, visitID: UUID?, at: Date? = nil) {
        run.complete(id, at: at ?? Date(), visitID: visitID)
        save()
        goToCurrent()
    }

    func setFieldDrafts(_ id: UUID, services: [String]? = nil, materials: [VisitMaterialEntry]? = nil, crew: [String]? = nil,
                        depthInches: Double? = nil) {
        run.setFieldDrafts(id, services: services, materials: materials, crew: crew, depthInches: depthInches, at: Date())
        save()
    }

    func startBreak() {
        guard run.startBreak(at: Date()) else { return }
        save()
        say("Break started.")
    }

    func endBreak() {
        guard run.endBreak(at: Date()) else { return }
        save()
        say("Break over.")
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

    /// Takes the office's update to the run (new order after the current stop, stops other drivers took) while the
    /// screen stays open (DriveOfficeSync.swift), says it, and drives on to whatever is current now.
    /// Always saves, so the phone's stored run matches this screen (the model lines the stored run up after each sync too).
    func adopt(_ update: DriveOfficeUpdate) {
        guard !run.isEnded else { return }
        if update.run != run {
            run = update.run
            goToCurrent()
        }
        save()
        if let notice = update.notice { say(notice) }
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
        let fix = LocationFix(coordinate: here, accuracyMeters: location.horizontalAccuracy, timestamp: location.timestamp)
        lastFix = fix
        if !isDemo && !run.isEnded {
            recorder.add(fix)   // the breadcrumb trail (only accurate fixes are kept)
            if recorder.isDue(now: Date()) { onRecordDue?() }
            checkDeparture(at: here, fix: fix)
        }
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

    /// Automatic check-out: two good fixes in a row outside the departure circle of the stop the crew checked in at
    /// (the same rule as automatic check-in) save when they left. The stop stays open for Done or Failed.
    private func checkDeparture(at here: Coordinate, fix: LocationFix) {
        let rules = CheckInRules()
        guard let stop = currentStop, stop.state == .arrived, stop.leftAt == nil,
              fix.accuracyMeters >= 0, fix.accuracyMeters < rules.maxAccuracyMeters else { return }
        guard Geo.distanceMeters(here, stop.coordinate) > rules.departRadiusMeters else {
            departCount = 0
            departSince = nil
            return
        }
        if departCount == 0 { departSince = fix.timestamp }
        departCount += 1
        guard departCount >= rules.departConfirmFixes else { return }
        run.markLeft(stop.id, at: departSince ?? fix.timestamp)
        departCount = 0
        departSince = nil
        save()
        say("Left \(stop.title). Tap Done or Failed.")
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
    case work(UUID), skip(UUID), stops
    var id: String {
        switch self {
        case .work(let id): return "work-" + id.uuidString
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
    /// "Office changed the order", "Taken by Sam": shown under the banner for a few seconds after a sync.
    @State private var officeNotice: String?
    @State private var officeNoticeTask: Task<Void, Never>?
    @State private var idleBefore = false
    /// With Google Maps, Waze or the Apple Maps app: open the next stop there right after Done.
    @AppStorage("driveAutoOpenNext") private var autoOpenNext = true
    /// Stop or Map, picked at the top. Nil: the stop page once checked in, the map while driving.
    @State private var pane: DrivePane?

    private enum DrivePane: Hashable { case stop, map }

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
        .onChange(of: session?.currentStop?.id) { _, _ in pane = nil }   // each new stop starts on its own default
        .onChange(of: officeKey) { _, _ in pickUpOfficeChanges() }   // after each team sync during a storm
        .onChange(of: session?.currentStop?.id, initial: true) { _, _ in
            // The stop just became the next one: the server may email the client "On my way" (AppModel+CustomerNotices.swift).
            guard let s = session, !s.isDemo, let stop = s.currentStop, stop.state == .pending else { return }
            model.noteDriveNextStop(siteID: stop.siteID, etaSeconds: s.remainingSeconds)
        }
        .onChange(of: session?.arrived ?? false) { _, now in
            // The GPS says the truck is at the stop: the same check-in as Arrived.
            if now, let s = session, let stop = s.currentStop, stop.state == .pending {
                arrive(s, stop, method: .gps)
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

    /// The pane showing now, or nil when there is no stop to switch to (break, end of route, back to the yard).
    private func currentPane(_ s: DriveSession) -> DrivePane? {
        guard !s.run.isEnded, s.run.onBreakSince == nil, let stop = s.currentStop else { return nil }
        return pane ?? (stop.state == .arrived ? .stop : .map)
    }

    @ViewBuilder private func content(_ s: DriveSession) -> some View {
        if currentPane(s) == .stop, let stop = s.currentStop {
            stopPage(s, stop)
        } else {
            mapPane(s)
        }
    }

    /// Close on the left (the route keeps going), then Stop and Map, like the paywall's top bar.
    private func paneSwitch(_ current: DrivePane) -> some View {
        HStack(spacing: 10) {
            RoundIconButton(icon: "xmark", label: "Close Drive mode") { dismiss() }
                .accessibilityHint("Back to the planner. The route keeps going.")
            PillChoice(options: [(value: DrivePane.stop, title: "Stop", icon: nil), (value: DrivePane.map, title: "Map", icon: nil)],
                       selection: Binding(get: { current }, set: { pane = $0 }))
        }
    }

    private func mapPane(_ s: DriveSession) -> some View {
        ZStack(alignment: .top) {
            map(s).ignoresSafeArea()
            VStack(spacing: 10) {
                if let current = currentPane(s) {
                    // Over the map the switch gets a frosted backing, so it reads on streets and satellite tiles.
                    paneSwitch(current).padding(6).background(.regularMaterial, in: Capsule())
                }
                if !s.run.isEnded { banner(s) }
                // The map buttons float in the space between the banner and the stop card, so a tall card never pushes
                // the banner up under the status bar. With little room they fold down to the finish time, break and menu.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if !s.run.isEnded {
                            ViewThatFits(in: .vertical) {
                                mapButtons(s, compact: false)
                                mapButtons(s, compact: true)
                                HStack(spacing: 8) {   // one row: the finish time, break and the menu
                                    finishChip(s)
                                    breakButton(s)
                                    overflowMenu(s)
                                }
                                overflowMenu(s)
                            }
                        }
                    }
                    .overlay(alignment: .top) {   // over the map buttons for a few seconds, so the layout never shifts
                        if let officeNotice, !s.run.isEnded {
                            Label(officeNotice, systemImage: "arrow.triangle.2.circlepath")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Color.white)
                                .lineLimit(2).multilineTextAlignment(.leading)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.orange, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
                                .transition(.move(edge: .top).combined(with: .opacity))
                                .onTapGesture { withAnimation { self.officeNotice = nil } }
                                .accessibilityAddTraits(.isStaticText)
                        }
                    }
                bottomCard(s)
                if !s.run.isEnded { bottomBar(s) }
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            .frame(maxWidth: 640)
        }
    }

    // MARK: the stop page

    /// At a stop, in the paywall's look: the stop and route as the label, the street as the headline, the gate code in a
    /// chip, what this visit has done so far as a timeline, then Done, next stop pinned at the bottom (64 pt for gloves).
    private func stopPage(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
        let lines = RouteText.addressLines(stop.address)
        let street = lines.street.isEmpty ? stop.title : lines.street
        let second = [lines.rest, stop.title == lines.street ? "" : stop.title].filter { !$0.isEmpty }.joined(separator: " · ")
        let number = s.run.number(of: stop.id) ?? 1
        let routeName = (s.run.savedRouteName ?? "").trimmingCharacters(in: .whitespaces)
        let label = "Stop \(number) of \(s.run.count)" + (routeName.isEmpty ? "" : " · \(routeName)")
        let site = site(for: stop)
        let gate = site?.instructions.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let canEdit = site != nil && d.can(.editClients)
        let next = s.run.openStops.first { $0.id != stop.id }
        let logs = stop.siteID != nil && d.can(.logVisits)
        return VStack(spacing: 0) {
            paneSwitch(.stop).padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HeroHeader(label: label, title: street,
                               chip: gate.isEmpty ? (second.isEmpty ? nil : second) : gate,
                               chipIcon: gate.isEmpty ? nil : "key.fill",
                               chipTone: gate.isEmpty ? .neutral : .storm,
                               chipAction: !gate.isEmpty && canEdit && !editingNotes ? { beginEditing(gate) } : nil)
                        .accessibilityHint(Text(!gate.isEmpty && canEdit ? "Tap the instructions to edit them" : ""))
                    if editingNotes || gate.isEmpty { instructions(s, stop) }
                    VStack(alignment: .leading, spacing: 14) {
                        SectionLabel(text: "This visit")
                        TimelineView(.periodic(from: Date(), by: 30)) { context in
                            StepTimeline(steps: visitSteps(s, stop, logs: logs, now: context.date), dot: 40)
                        }
                        if stop.state == .pending { checkInRow(s, stop) }
                    }
                    notes(stop)
                    visitLine(s, stop)
                    if let problem {
                        ProblemText(message: problem, tone: .storm)
                    }
                    // Photo and Salt and log are in the bottom bar; Failed sits with Call and Text, out of the thumb's way.
                    actions(s, stop, includeLog: false, includePhotos: false, includeFailed: true)
                }
                .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(ScreenshotMode.anchor)
        }
        .pinnedBottomBar {
            if let next {
                Text("Next: \(next.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            PrimaryActionButton(title: next == nil ? "Done" : "Done, next stop", icon: "checkmark", height: Look.drivePrimaryHeight) { done(s, stop) }
                .accessibilityHint(logs ? "Check out, log the visit and go to the next stop" : "Go to the next stop")
            HStack(spacing: 10) {
                if logs {
                    SecondaryActionButton(title: stop.photoCount > 0 ? "Photos (\(stop.photoCount))" : "Add photo", icon: "camera.fill") { sheet = .work(stop.id) }
                        .accessibilityHint("Before and after photos, stamped with the time and GPS")
                }
                SecondaryActionButton(title: logs ? "Salt and log" : "Note", icon: logs ? "list.bullet.clipboard" : "square.and.pencil") { sheet = .work(stop.id) }
            }
        }
        .background(PageBackdrop(glow: .accent))
    }

    /// The visit as a timeline, like Drive.dc.html: checked in, then each service this visit logs. Once checked in the
    /// first service is Now and the rest Next; services unticked in Salt and log are left out. Photos show on the
    /// check-in step's line.
    private func visitSteps(_ s: DriveSession, _ stop: RouteRun.Stop, logs: Bool, now: Date) -> [TimelineStep] {
        let inSite = stop.state != .pending
        var steps: [TimelineStep] = []
        let photos = stop.photoCount == 0 ? nil : (stop.photoCount == 1 ? "1 photo saved" : "\(stop.photoCount) photos saved")
        if let at = stop.arrivedAt {
            let detail = [checkInText(stop, at: at, end: stop.leftAt ?? now), photos].compactMap { $0 }.joined(separator: " · ")
            steps.append(TimelineStep(label: at.formatted(date: .omitted, time: .shortened),
                                      title: stop.checkInMethod == .gps ? "Checked in on site" : "Checked in",
                                      detail: detail, icon: "mappin.and.ellipse", emphasis: .filled))
        } else {
            steps.append(TimelineStep(label: "Now", title: "Check in", detail: "The GPS checks you in when you pull in.",
                                      icon: "mappin.and.ellipse", emphasis: .ring, labelColor: Look.stormText))
        }
        let site = site(for: stop)
        let services = logs ? FieldVisit.ordered(stop.servicesDone ?? FieldVisit.defaultServices(for: site), site: site) : []
        for (i, name) in services.enumerated() {
            let current = inSite && i == 0
            let detail: String? = i == 0 ? (site.map { visitParts(s, stop, site: $0).dropFirst().joined(separator: " · ") } ?? nil) : nil
            steps.append(TimelineStep(label: current ? "Now" : "Next", title: name,
                                      detail: (detail?.isEmpty ?? true) ? nil : detail,
                                      emphasis: current ? .ring : .muted, labelColor: current ? Look.stormText : nil))
        }
        if services.isEmpty {
            steps.append(TimelineStep(label: "Next", title: "Done, next stop",
                                      detail: s.run.openStops.first { $0.id != stop.id }.map { "Then \($0.title)" } ?? "The last stop on this route",
                                      icon: "checkmark", emphasis: .muted))
        }
        return steps
    }

    private func breakButton(_ s: DriveSession) -> some View {
        Button { s.run.onBreakSince == nil ? s.startBreak() : s.endBreak(); saveRecord(s) } label: {
            MapFloatingButton(icon: "cup.and.saucer.fill", active: s.run.onBreakSince != nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(s.run.onBreakSince == nil ? "Start break" : "End break")
    }

    /// The floating buttons on the right of the map. Compact keeps the finish time, break and the menu (map style,
    /// voice and the rest are in the menu or wait for more room).
    private func mapButtons(_ s: DriveSession, compact: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            finishChip(s)
            breakButton(s)
            if !compact {
                MapStyleButton(style: $mapStyle)   // RouteMapStyle.swift
                Button { muted.toggle() } label: {
                    MapFloatingButton(icon: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(muted ? "Turn the voice on" : "Mute the voice")
            }
            if !s.isDemo && !camera.followsUserLocation {
                Button(action: recenter) { MapFloatingButton(icon: "location.north.line.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Follow my position")
            }
            overflowMenu(s)
        }
    }

    /// End route on the left, always there; the progress in the middle; the list of stops on the right.
    private func bottomBar(_ s: DriveSession) -> some View {
        let done = s.run.stops.filter { !$0.isOpen }.count
        return HStack(spacing: 10) {
            Button(action: requestEnd) {
                Image(systemName: "xmark").font(.system(size: 17, weight: .bold)).foregroundStyle(Look.bad)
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
        // The planned break while it is still ahead; what is left of it during a break; nothing once it was taken.
        let breakLeft = s.run.breakMinutesLeft(rule: d.routeSettings.defaultBreak, now: now)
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
        } else if let since = s.run.onBreakSince {
            breakCard(s, since: since)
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
                VStack(alignment: .leading, spacing: 3) {
                    Text(here ? "Here now" : etaText(s)).font(.footnote.weight(.semibold))
                        .foregroundStyle(here ? Look.good : Theme.accentText(d.profile.accentColor)).monospacedDigit().lineLimit(1)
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
                .frame(maxWidth: .infinity, alignment: .leading)
                checkInRow(s, stop)
                instructions(s, stop)
                notes(stop)
                visitLine(s, stop)
                if let problem {
                    ProblemText(message: problem, tone: .storm)
                }
                actions(s, stop)
                HStack(spacing: 10) {
                    outcomeButton("Failed", icon: "xmark", color: Look.bad) { sheet = .skip(stop.id) }
                        .frame(maxWidth: 140)
                        .accessibilityHint("Skip this stop with a reason")
                    PrimaryActionButton(title: "Done", icon: "checkmark", height: Look.drivePrimaryHeight) { done(s, stop) }
                        .accessibilityLabel("Done")
                        .accessibilityHint(stop.siteID != nil && d.can(.logVisits) ? "Check out, log the visit and go to the next stop" : "Go to the next stop")
                }
            }
        }
    }

    private func site(for stop: RouteRun.Stop) -> Site? { stop.siteID.flatMap { id in d.sites.first { $0.id == id } } }

    /// Check in by hand when the GPS has not done it yet; once in, when and how, and the time on site so far.
    @ViewBuilder private func checkInRow(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
        if stop.state == .pending {
            Button { arrive(s, stop, method: .manual) } label: {
                Label("Check in now", systemImage: "mappin.and.ellipse")
                    .font(.headline).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.4), lineWidth: 1.5))
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Starts the time on site. The GPS checks you in by itself when you pull in.")
        } else if let at = stop.arrivedAt {
            TimelineView(.periodic(from: Date(), by: 30)) { context in
                HStack(spacing: 8) {
                    Image(systemName: stop.leftAt == nil ? "clock.fill" : "arrow.right.circle.fill").foregroundStyle(Look.good)
                    Text(checkInText(stop, at: at, end: stop.leftAt ?? context.date))
                        .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(2)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// "In 10:42 AM (GPS) · 12 min on site", "In 10:42 AM (tapped) · Left 10:58 AM · 16 min on site".
    private func checkInText(_ stop: RouteRun.Stop, at: Date, end: Date) -> String {
        var text = "In \(at.formatted(date: .omitted, time: .shortened))"
        if let how = stop.checkInMethod { text += " (\(how.shortText))" }
        if let left = stop.leftAt { text += " · Left \(left.formatted(date: .omitted, time: .shortened))" }
        return text + " · \(ProofPacket.duration(end.timeIntervalSince(at))) on site"
    }

    /// What Done will save, so the crew sees the defaults without opening anything: services, salt, depth, crew.
    /// Tap to change them.
    @ViewBuilder private func visitLine(_ s: DriveSession, _ stop: RouteRun.Stop) -> some View {
        if let site = site(for: stop), d.can(.logVisits) {
            let parts = visitParts(s, stop, site: site)
            Button { sheet = .work(stop.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.clipboard.fill").font(.headline).foregroundStyle(tint)
                    Text(parts.joined(separator: " · ")).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .background(Look.pill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Saved with Done: \(parts.joined(separator: ", "))")
            .accessibilityHint("Change services, salt, snow depth and crew")
        }
    }

    private func visitParts(_ s: DriveSession, _ stop: RouteRun.Stop, site: Site) -> [String] {
        var parts: [String] = []
        if !site.services.isEmpty {
            let done = (stop.servicesDone ?? FieldVisit.defaultServices(for: site)).count
            parts.append("\(done)/\(site.services.count) services")
        }
        if let m = stop.materials, !m.isEmpty {
            parts.append(m.map { "\($0.type.title) \(MaterialFormat.amount($0.quantity, unit: $0.unit))" }.joined(separator: ", "))
        } else {
            parts.append("No salt")
        }
        if let depth = stop.depthInches ?? s.run.lastDepthInches, depth > 0 {
            parts.append(String(format: depth == depth.rounded() ? "%.0f in" : "%.1f in", depth))
        }
        let crew = stop.crew ?? model.fieldCrewNow
        if crew.count > 1 { parts.append("Crew of \(crew.count)") }
        return parts
    }

    /// A dark pill as tall as Done, with a colored icon: Failed (red x).
    private func outcomeButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 20, weight: .bold)).foregroundStyle(color)
                Text(title).font(.title3.weight(.bold)).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: Look.drivePrimaryHeight)
            .background(Look.pill, in: Capsule())
            .contentShape(Capsule())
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
                Image(systemName: "key.fill").font(.headline).foregroundStyle(Look.stormText)
                    .accessibilityHidden(true)
                Text(text).font(.headline).foregroundStyle(.primary).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Property instructions: \(text)")
                Spacer(minLength: 0)
                if canEdit {
                    Button { beginEditing(text) } label: {
                        Image(systemName: "pencil").font(.headline).foregroundStyle(Look.stormText).frame(width: 44, height: 44)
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

    /// Call, Text, Photos, Salt & log (or Note) and Navigate. The stop page has Salt and log in its bottom bar.
    @ViewBuilder private func actions(_ s: DriveSession, _ stop: RouteRun.Stop, includeLog: Bool = true, includePhotos: Bool = true,
                                      includeFailed: Bool = false) -> some View {
        let phone = stop.customerID.flatMap { id in d.customers.first { $0.id == id } }?.phone ?? ""
        let digits = phone.filter { $0.isNumber || $0 == "+" }
        let callURL = digits.count >= 7 ? URL(string: "tel:\(digits)") : nil
        let textURL = digits.count >= 7 ? URL(string: "sms:\(digits)") : nil
        HStack(alignment: .top, spacing: 6) {
            if let callURL { roundLink("Call", "phone.fill", callURL) }
            if let textURL { roundLink("Text", "message.fill", textURL) }
            if includePhotos && stop.siteID != nil && d.can(.logVisits) {
                roundButton(stop.photoCount > 0 ? "Photos (\(stop.photoCount))" : "Photos", "camera.fill") { sheet = .work(stop.id) }
            }
            if includeLog {
                if stop.siteID != nil && d.can(.logVisits) {
                    roundButton("Salt & log", "list.bullet.clipboard.fill") { sheet = .work(stop.id) }
                } else {
                    roundButton("Note", "square.and.pencil") { sheet = .work(stop.id) }
                }
            }
            if navApp.isExternal, let url = NavigationHandoff.url(navApp, coordinate: stop.coordinate, address: stop.address) {
                roundButton(navApp.shortName, "arrow.triangle.turn.up.right.diamond.fill") { openURL(url) }
                    .accessibilityLabel(NavigationHandoff.buttonTitle(navApp))
            }
            if includeFailed {
                roundButton("Failed", "xmark") { sheet = .skip(stop.id) }
                    .accessibilityHint("Skip this stop with a reason")
            }
        }
    }

    /// On a break: how long so far, and End break, big.
    private func breakCard(_ s: DriveSession, since: Date) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CapsLabel(text: "On break")
                TimelineView(.periodic(from: Date(), by: 30)) { context in
                    Text("Since \(since.formatted(date: .omitted, time: .shortened)) · \(ProofPacket.duration(context.date.timeIntervalSince(since)))")
                        .font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                if let next = s.currentStop {
                    Text("Next: \(next.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                PrimaryActionButton(title: "End break", icon: "play.fill") {
                    s.endBreak()
                    saveRecord(s)
                }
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
                let breakSeconds = s.run.breakSecondsTaken(now: Date())
                if breakSeconds > 0 {
                    Label("Breaks: \(ProofPacket.duration(breakSeconds))", systemImage: "cup.and.saucer")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                let waiting = s.run.stops.compactMap(\.visitID).filter { model.visitWaitingToSync($0) == true }.count
                if waiting > 0 {
                    Label("\(waiting) visit\(waiting == 1 ? "" : "s") waiting to sync. They go to the team when the phone has signal.",
                          systemImage: "icloud.and.arrow.up")
                        .font(.subheadline).foregroundStyle(Look.stormText)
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
            Toggle(isOn: $muted) { Label("Mute the voice", systemImage: "speaker.slash") }
            Button {
                if s.run.onBreakSince == nil { s.startBreak() } else { s.endBreak() }
                saveRecord(s)
            } label: {
                Label(s.run.onBreakSince == nil ? "Start break" : "End break", systemImage: "cup.and.saucer")
            }
            if navApp.isExternal {
                Toggle(isOn: $autoOpenNext) {
                    Label("Open the next stop in \(navApp.shortName) after Done", systemImage: "arrow.uturn.right")
                }
            }
            if let stop = s.currentStop {
                Button { sheet = .skip(stop.id) } label: { Label("Failed / skip this stop", systemImage: "xmark.square") }
                if let site = stop.siteID {
                    Button {
                        Task { problem = await model.sendOnMyWay(siteID: site, etaSeconds: s.remainingSeconds) }
                    } label: { Label("Email the client: on my way", systemImage: "envelope") }
                }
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
                    DriveStopDetailsSheet(session: s, stop: stop)   // FieldFlowViews.swift
                }
            case .skip(let id):
                if let stop = s.run.stop(id) {
                    DriveSkipSheet(stop: stop, canRecord: stop.siteID != nil && d.can(.logVisits)) { reason, record, declined in
                        skip(s, stop, reason: reason, record: record, declined: declined)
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
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private func smallButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(filled ? Color.white : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: filled ? .infinity : nil, minHeight: Look.roundButton)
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
                if let left = check.departedAt { run.complete(stop.id, at: left) } else { run.arrive(stop.id, at: check.arrivedAt, method: .gps) }
            }
        }
        if shot == "driveSummary" { run = Self.demoSummary(run) }
        if shot == "driveHere" || shot == "driveDetails" { run = Self.demoAtStop(run, d, now: now) }
        if shot == "driveBreak" { _ = run.startBreak(at: now.addingTimeInterval(-12 * 60)) }   // the break card
        if shot == "driveOffice", run.stops.count > 2 {   // a storm route the office changed: the second stop taken
            run.skip(run.stops[1].id, reason: StormRouteOrder.takenPrefix + "Sam Ortiz", at: now)
            let taken = run.stops[1].title
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                showOfficeNotice("Office changed the order. \(taken): taken by Sam Ortiz.")
            }
        }
        let s = DriveSession(run: run, start: d.routeStartCoordinate)
        s.muted = muted
        s.metric = metric
        session = s
        if let shot, shot.hasPrefix("drive") {
            s.startDemo()
            if let c = s.demoCamera { camera = .camera(c) }
            if shot == "driveDetails", let id = s.currentStop?.id {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { sheet = .work(id) }
            }
        } else {
            let m = model
            s.onRecordDue = { [weak s] in
                guard let s else { return }
                m.saveRouteRunRecord(s.run, recorder: &s.recorder)   // every two minutes: a crash loses little
            }
            s.begin()
            saveRecord(s)
        }
        #if os(iOS)
        idleBefore = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true   // the screen stays on while driving
        #endif
    }

    /// The pictures of the stop card and its log: checked in by GPS seven minutes ago at the first stop, a before
    /// photo, 50 lb of rock salt and two on the crew.
    private static func demoAtStop(_ fresh: RouteRun, _ d: AppData, now: Date) -> RouteRun {
        var run = fresh
        guard let first = run.current else { return run }
        let at = now.addingTimeInterval(-7 * 60)
        run.arrive(first.id, at: at, method: .gps,
                   point: VisitGPSPoint(latitude: first.coordinate.latitude, longitude: first.coordinate.longitude, accuracyMeters: 6, at: at))
        let photo = PhotoRef(kind: .before, filename: "sample.jpg", capturedAt: at, sha256: String(repeating: "0", count: 64))
        run.setDrafts(first.id, before: [photo], after: [], note: "", at: at)
        let area = first.siteID.flatMap { id in d.sites.first { $0.id == id } }?.saltAreaSqFt
        run.setFieldDrafts(first.id, materials: [VisitMaterialEntry(type: .rockSalt, quantity: 50, unit: .pounds, areaSqFt: area)],
                           crew: ["Sam Ortiz", "Dana Reyes"], depthInches: 3, at: at)
        return run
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
        if let s = session { saveRecord(s) }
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
        if let s = session { saveRecord(s) }   // the finished record: every stop, the whole trail, the breaks
    }

    /// What the office can change under an open storm route: the route's plan (order, stops) and the stop claims and
    /// visits team sync brings. Drive mode lines up when it changes.
    private struct DriveOfficeKey: Equatable {
        var plan: StormRoutePlan?
        var claims: [StormStopClaim]
        var visits: Int
    }

    private var officeKey: DriveOfficeKey {
        guard let routeID = session?.run.savedRouteID, let stormRun = d.activeStormRun, let plan = d.activeStormRoute(routeID) else {
            return DriveOfficeKey(plan: nil, claims: [], visits: 0)
        }
        return DriveOfficeKey(plan: plan, claims: d.stormStopClaims(runID: stormRun.id), visits: d.visitLog.entries.count)
    }

    /// A storm route open here: take the office's new order for the stops after the current one, and mark stops other
    /// drivers took, without leaving the screen. Done and skipped stops and the stop in hand do not move.
    private func pickUpOfficeChanges() {
        guard let s = session, !s.isDemo, !s.run.isEnded,
              let update = d.driveOfficeUpdate(for: s.run, me: model.stormClaimant, now: Date()) else { return }
        s.adopt(update)
        guard update.changed else { return }
        refreshLiveETA()
        if let text = update.notice { showOfficeNotice(text) }
    }

    private func showOfficeNotice(_ text: String) {
        officeNoticeTask?.cancel()
        withAnimation { officeNotice = text }
        officeNoticeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { officeNotice = nil }
        }
    }

    /// Saves the route run's record now (RouteRunRecord.swift), merged with the one saved before. Never in screenshots.
    private func saveRecord(_ s: DriveSession) {
        guard !s.isDemo else { return }
        model.saveRouteRunRecord(s.run, recorder: &s.recorder)
    }

    /// After Done, with Google Maps, Waze or the Apple Maps app chosen: the next stop opens there by itself.
    private func openNextStopIfWanted(_ s: DriveSession) {
        guard navApp.isExternal, autoOpenNext, !s.isDemo, let next = s.run.current,
              let url = NavigationHandoff.url(navApp, coordinate: next.coordinate, address: next.address) else { return }
        openURL(url)
    }

    /// Everything recorded at the stop, with the defaults for what was not touched: the property's services, the crew
    /// on the truck, the depth from the stop before.
    private func fieldInput(_ s: DriveSession, _ stop: RouteRun.Stop, site: Site, status: VisitStatus) -> FieldVisitInput {
        let now = Date()
        return FieldVisitInput(siteID: site.id, stormID: model.visitStormName, crewNames: stop.crew ?? model.fieldCrewNow,
                               arrival: stop.arrivedAt ?? now, departure: stop.leftAt ?? now,
                               checkInMethod: stop.checkInMethod ?? .manual, checkOutMethod: stop.leftAt != nil ? .gps : .manual,
                               gpsPoint: stop.arrivalPoint ?? s.currentPoint, status: status,
                               snowDepthInches: stop.depthInches ?? s.run.lastDepthInches ?? 0,
                               services: stop.servicesDone ?? FieldVisit.defaultServices(for: site),
                               materials: stop.materials ?? [], photos: stop.beforePhotos + stop.afterPhotos,
                               note: stop.visitNote, routeRunID: s.run.id)
    }

    /// Done on the summary: the route is over and no longer saved.
    private func finishSummary() {
        RouteRunStore.save(nil)
        dismiss()
    }

    /// Checks in: saves the arrival on today's job (the same check-in automatic check-in saves) and on the stop, with
    /// how it happened and where the phone was.
    private func arrive(_ s: DriveSession, _ stop: RouteRun.Stop, method: VisitCheckMethod) {
        problem = nil
        if let jobID = stop.jobID, Calendar.current.isDateInToday(day),
           let job = d.jobs.first(where: { $0.id == jobID }), d.canAutoCheckIn(job) {
            if let p = model.edit({ _ = try $0.recordArrival(jobID: jobID, at: Date()) }) { problem = p }
        }
        s.arrive(stop.id, method: method, point: s.currentPoint)
        refreshLiveETA()
        saveRecord(s)
    }

    /// Done, one tap: checks in if that has not happened yet, checks out (when the GPS saw the truck leave, or now),
    /// logs the visit with everything taken at the stop and the defaults for the rest, and moves on.
    private func done(_ s: DriveSession, _ stop: RouteRun.Stop) {
        editingNotes = false
        if stop.state == .pending { arrive(s, stop, method: .manual) }
        let current = s.run.stop(stop.id) ?? stop
        var visitID: UUID?
        if let site = site(for: current), d.can(.logVisits) {
            let record = FieldVisit.record(fieldInput(s, current, site: site, status: .completed), site: site)
            model.record(record)   // saved on the phone first; team sync sends it when there is signal
            visitID = record.id
        }
        markJobDone(current, at: current.leftAt ?? Date())
        s.complete(current.id, visitID: visitID, at: current.leftAt)
        refreshLiveETA()
        saveRecord(s)
        openNextStopIfWanted(s)
    }

    private func markJobDone(_ stop: RouteRun.Stop, at time: Date = Date()) {
        problem = nil
        guard let jobID = stop.jobID, let job = d.jobs.first(where: { $0.id == jobID }) else { return }
        if Calendar.current.isDateInToday(day), d.canAutoCheckIn(job) {
            if let p = model.edit({ _ = try $0.recordDeparture(jobID: jobID, at: time, markDone: true) }) { problem = p }
        } else if d.can(.editJobs) {
            if let p = model.setOccurrenceStatus(.done, id: jobID, on: day) { problem = p }
        }
    }

    /// Skips the stop with its reason. With `record`, a skipped visit goes in the proof of service (never billed).
    /// The job stays open, and the end of the route offers to go back to it.
    /// `declined`: the customer turned the service down; the visit is logged as skipped with outcome "customer declined".
    private func skip(_ s: DriveSession, _ stop: RouteRun.Stop, reason: String, record: Bool, declined: Bool = false) {
        problem = nil
        editingNotes = false
        var visitID: UUID?
        let current = s.run.stop(stop.id) ?? stop
        if record, let site = site(for: current), d.can(.logVisits) {
            let why = VisitStatus.skipped(reason: reason.trimmingCharacters(in: .whitespacesAndNewlines))
            var visit = FieldVisit.record(fieldInput(s, current, site: site, status: why), site: site)
            if declined { visit.outcome = .customerDeclined }
            model.record(visit)
            visitID = visit.id
        }
        s.skip(stop.id, reason: reason, visitID: visitID)
        saveRecord(s)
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
struct DriveSheetScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: title) { dismiss() }
            AppPage(clearTabBar: false) { content }
        }
        .background(PageBackdrop())
    }
}

/// Skip stop: why, and whether it goes in the proof of service as a skipped visit.
private struct DriveSkipSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    let stop: RouteRun.Stop
    let canRecord: Bool
    let onSkip: (String, Bool, Bool) -> Void

    @State private var reason = ""
    @State private var record = true
    /// The customer declined the service (phase 5): always recorded, the reason is optional.
    @State private var declined = false

    private static let reasons = ["Car or gate blocking the way", "Client asked to skip", "Not enough snow to clear", "Come back later today"]
    private var clean: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        DriveSheetScaffold(title: "Skip \(stop.title)") {
            if canRecord {
                CardGroup(footer: "Logged on the visit record for the client's proof of service and claim packet. Never billed.") {
                    FieldCheckRow(title: "Customer declined service", detail: "They turned the service down or asked the crew to leave",
                                  on: declined, tint: .orange) {
                        declined.toggle()
                        if declined { record = true }
                    }
                }
            }
            CardGroup(title: declined ? "Customer's reason (optional)" : "Why") {
                ForEach(Self.reasons, id: \.self) { r in
                    Button {
                        reason = r
                        record = r != "Come back later today"
                    } label: {
                        HStack {
                            Text(r).font(.body.weight(.medium)).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: reason == r ? "checkmark.circle.fill" : "circle").font(.title3)
                                .foregroundStyle(reason == r ? Theme.accent(model.data.profile.accentColor) : Color.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                }
                PillField(label: "Other reason", placeholder: "Type the reason", text: $reason)
            }
            if canRecord && !declined {
                CardGroup(footer: "A skipped visit goes in the client's proof of service with the reason. It is never billed.") {
                    Toggle("Record it as a skipped visit", isOn: $record).font(.body.weight(.medium))
                }
            }
            PrimaryActionButton(title: declined ? "Log declined and skip" : "Skip stop", icon: "forward.fill") {
                if declined && canRecord {
                    onSkip(clean.isEmpty ? "Declined by the customer" : clean, true, true)
                } else {
                    onSkip(clean, record && canRecord, false)
                }
                dismiss()
            }
            .disabled(clean.isEmpty && !declined)
            .opacity(clean.isEmpty && !declined ? 0.5 : 1)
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
            SheetHeader(title: "Stops", subtitle: "\(finished) of \(run.count) finished", onClose: { dismiss() }) {
                #if os(iOS)
                Button(editMode == .active ? "Done" : "Reorder") {
                    withAnimation { editMode = editMode == .active ? .inactive : .active }
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 14).frame(minHeight: Look.roundButton)
                .background(Look.pill, in: Capsule())
                .buttonStyle(.plain)
                #endif
            }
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
        .background(PageBackdrop())
    }

    /// The skip reason, the time on site for a finished stop, else the address.
    private func stopDetail(_ stop: RouteRun.Stop) -> String {
        if stop.state == .skipped { return stop.skipReason ?? "Skipped" }
        if stop.state == .done, let a = stop.arrivedAt, let f = stop.finishedAt {
            var text = "\(ProofPacket.duration(f.timeIntervalSince(a))) on site"
            if model.visitWaitingToSync(stop.visitID) == true { text += " · waiting to sync" }
            return text
        }
        return stop.address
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
                    Text(stopDetail(stop))
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if model.visitWaitingToSync(stop.visitID) == true {
                    Image(systemName: "icloud.and.arrow.up").font(.subheadline.weight(.semibold)).foregroundStyle(Look.stormText)
                        .accessibilityLabel("Visit waiting to sync")
                }
                switch stop.state {
                case .done: StatusPill(text: "Done", tone: .good)
                case .skipped: StatusPill(text: "Skipped", tone: .storm)
                case .arrived: StatusPill(text: "Here", tone: .accent)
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
