#if canImport(SwiftUI)
import SwiftUI
import Observation
import RidgelineCore
#if canImport(MapKit)
import MapKit
#endif
#if canImport(VisionKit) && os(iOS)
import VisionKit
#endif

// The route planner: a full-screen map with a pin per stop, and a panel over it with search, the day, route setup
// (start, finish, break), the stops, and one big button: Optimize route, then Start route.

extension View {
    /// Opens the route planner over everything: full screen on iPhone and iPad, a large sheet on a Mac.
    @ViewBuilder func routePlannerCover(isPresented: Binding<Bool>) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { RoutePlannerView() }
        #else
        sheet(isPresented: isPresented) { RoutePlannerView() }
        #endif
    }
}

/// What Apple Maps measured while planning, so the note under the route can say so.
private final class PlannerReportBox: @unchecked Sendable { var report: SampledReport? }

extension AppModel {
    /// Orders `day`'s stops (client jobs and one-off stops) to drive the least, counting the drive to the finish, with
    /// drive times from Apple Maps or the routing server when available, otherwise the offline estimate.
    /// Also returns the drive times, so the screen can re-time the route when stops are dragged.
    func optimizeRoute(on day: Date) async -> (plan: RouteDayPlan?, provider: any DriveTimeProvider, note: String) {
        await fillMissingLocations()
        let stops = data.plannerStops(on: day)
        guard let first = stops.first else {
            return (nil, HaversineDriveTime(), "No stops that day. Search above to add one.")
        }
        let start = data.routeStartCoordinate ?? first.coordinate
        let end = data.routeFinishCoordinate(start: start)
        var points = [start] + stops.map(\.coordinate)
        if let end, end != start { points.append(end) }
        let box = PlannerReportBox()
        let chosen = routePlanner(onReport: { box.report = $0 })
        let provider = await chosen.planner.driveTimes(for: points)
        let startTime = data.routeStartTime(on: day)
        let breakRule = data.routeSettings.defaultBreak
        let plan = await Task.detached(priority: .userInitiated) {
            RouteDayPlanner.optimize(stops: stops, start: start, end: end, startTime: startTime, breakRule: breakRule, provider: provider)
        }.value
        var note: String
        if !chosen.isLive {
            note = "Drive times are an offline estimate."
        } else if let report = box.report, report.measured == 0 {
            note = "\(chosen.label) gave no answers, so drive times are an estimate."
        } else {
            note = "Drive times from \(chosen.label)."
        }
        if data.routeStartCoordinate == nil { note += " Set where you start for better times." }
        // Kept for the live arrival times on client pages, so they reuse what was measured here (AppModel+LiveETA.swift).
        routeDriveTimes = RouteDriveTimes(day: Job.dayKey(day), provider: provider)
        return (plan, provider, note)
    }
}

/// Everything the screen shows for one day, worked out once per redraw.
private struct DayRoute {
    let stops: [Stop]
    let start: Coordinate?
    let finish: Coordinate?
    let plan: RouteDayPlan?
    let order: SavedRouteOrder?
    let jobs: [UUID: Job]
    let adHoc: [UUID: AdHocStop]

    /// Numbers show once the route has an order (optimized, or dragged by hand).
    var numbered: Bool { order != nil && !stops.isEmpty }
    /// Every stop is in the saved order, so the route is ready to drive.
    var ready: Bool {
        guard let order, !stops.isEmpty else { return false }
        return Set(stops.map(\.id)).isSubset(of: Set(order.stopIDs))
    }

    func timed(_ id: UUID) -> TimedStop? { plan?.stops.first { $0.stop.id == id } }

    static func make(_ d: AppData, day: Date, provider: any DriveTimeProvider) -> DayRoute {
        let stops = d.orderedPlannerStops(on: day)
        let start = d.routeStartCoordinate ?? stops.first?.coordinate
        let finish = d.routeFinishCoordinate(start: start)
        let plan = start.map {
            RouteDayPlanner.timeline(order: stops, start: $0, end: finish, startTime: d.routeStartTime(on: day),
                                     breakRule: d.routeSettings.defaultBreak, provider: provider)
        }
        return DayRoute(stops: stops, start: start, finish: finish, plan: plan, order: d.routeOrder(on: day),
                        jobs: Dictionary(d.jobs(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                        adHoc: Dictionary(d.adHocStops(on: day).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
    }
}

private enum PlannerSheet: Identifiable, Equatable {
    case day, start, finish, rest, scan, stop(UUID)
    /// Saved routes (SavedRoutesViews.swift): the list, optionally opened at one route, and Save as route.
    case routes(UUID?), saveRoute
    var id: String {
        switch self {
        case .routes(let id): return "routes-" + (id?.uuidString ?? "")
        case .saveRoute: return "saveRoute"
        case .day: return "day"
        case .start: return "start"
        case .finish: return "finish"
        case .rest: return "break"
        case .scan: return "scan"
        case .stop(let id): return "stop-" + id.uuidString
        }
    }
}

private func clockText(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

// MARK: - The screen

struct RoutePlannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var day = Date()
    @State private var loaded = false
    @State private var sheet: PlannerSheet?
    @State private var detent: PresentationDetent = ScreenshotMode.routeDetent
    @State private var note: String?
    /// Drive times from the last Optimize. Until then, the offline estimate.
    @State private var provider: any DriveTimeProvider = HaversineDriveTime()
    @State private var working = false
    @State private var showPanel = true
    @State private var closing = false
    @AppStorage(RouteMapStyle.storageKey) private var mapStyle: RouteMapStyle = .standard
    /// Set by Start route: opens Drive mode (DriveModeView.swift) for this day.
    @State private var drive: DriveRequest?
    /// A route left running (DriveModeView.swift): offered to resume or end, so it can never get stuck.
    @State private var savedRun: RouteRun?
    #if canImport(MapKit)
    @State private var camera: MapCameraPosition = .automatic
    #endif

    private var tint: Color { Theme.accent(model.data.profile.accentColor) }

    var body: some View {
        let r = DayRoute.make(model.data, day: day, provider: provider)
        content(r)
            .task { await load() }
            .onChange(of: day) {
                provider = HaversineDriveTime()
                note = nil
                recenter()
            }
            .onChange(of: r.stops.map(\.id)) { recenter() }
    }

    @ViewBuilder private func content(_ r: DayRoute) -> some View {
        #if os(iOS)
        mapArea(r)
            .sheet(isPresented: $showPanel, onDismiss: { if closing { dismiss() } }) {
                panel
                    .presentationDetents([.height(220), .medium, .large], selection: $detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .presentationBackground(Look.page)
                    .presentationCornerRadius(28)
                    .presentationDragIndicator(.visible)
                    .interactiveDismissDisabled()
            }
        #else
        HStack(spacing: 0) {
            mapArea(r)
            panel.frame(width: 400).background(Look.page)
        }
        .frame(minWidth: 900, minHeight: 640)
        #endif
    }

    private var panel: some View {
        RoutePlannerPanel(day: $day, sheet: $sheet, detent: $detent, note: $note, provider: provider, working: working,
                          savedRun: savedRun, onOptimize: { Task { await optimize() } }, onStart: startRoute,
                          onResume: resumeRoute, onEndSaved: endSavedRoute, onClose: close)
            .driveModeCover(item: $drive, onDismiss: { savedRun = RouteRunStore.load() })   // DriveModeView.swift
            .onAppear { savedRun = RouteRunStore.load() }
    }

    // MARK: map

    private func mapArea(_ r: DayRoute) -> some View {
        ZStack(alignment: .top) {
            mapLayer(r).ignoresSafeArea()
            HStack(alignment: .top) {
                Button(action: close) { floating(icon: "chevron.down") }
                    .buttonStyle(.plain).accessibilityLabel("Close")
                Spacer()
                VStack(alignment: .trailing, spacing: 10) {
                    MapStyleButton(style: $mapStyle)   // RouteMapStyle.swift
                    Button(action: recenter) { floating(icon: "scope") }
                        .buttonStyle(.plain).accessibilityLabel("Show the whole route")
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
    }

    private func floating(icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
            .frame(width: 46, height: 46)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
    }

    @ViewBuilder private func mapLayer(_ r: DayRoute) -> some View {
        #if canImport(MapKit)
        Map(position: $camera) {
            UserAnnotation()
            if r.numbered, let start = r.start {
                MapPolyline(coordinates: routeLine(r, start: start))
                    .stroke(tint.opacity(0.75), lineWidth: 4)
            }
            if let start = r.start, model.data.routeStartCoordinate != nil {
                Annotation("", coordinate: start.mapPoint, anchor: .center) {
                    PlacePin(icon: "house.fill", tint: .green).accessibilityLabel("Start")
                }
            }
            if let finish = r.finish, finish != r.start {
                Annotation("", coordinate: finish.mapPoint, anchor: .center) {
                    PlacePin(icon: "flag.checkered", tint: .orange).accessibilityLabel("Finish")
                }
            }
            ForEach(Array(r.stops.enumerated()), id: \.element.id) { i, s in
                Annotation("", coordinate: s.coordinate.mapPoint, anchor: .center) {
                    Button { sheet = .stop(s.id) } label: {
                        StopPin(text: pinText(r, index: i, stop: s), tint: tint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(s.name)
                }
            }
        }
        .mapStyle(mapStyle.mapStyle())
        #if os(iOS)
        .safeAreaPadding(.bottom, 240)
        #endif
        #else
        Look.page
        #endif
    }

    #if canImport(MapKit)
    private func routeLine(_ r: DayRoute, start: Coordinate) -> [CLLocationCoordinate2D] {
        var points = [start] + r.stops.map(\.coordinate)
        if let finish = r.finish { points.append(finish) }
        return points.map(\.mapPoint)
    }
    #endif

    private func pinText(_ r: DayRoute, index: Int, stop: Stop) -> String {
        if r.numbered { return "\(index + 1)" }
        let label = stopLabel(model.data, r, stop)
        return label.isEmpty ? "•" : label
    }

    private func recenter() {
        #if canImport(MapKit)
        withAnimation { camera = .automatic }
        #endif
    }

    // MARK: actions

    private func load() async {
        guard !loaded else { return }
        loaded = true
        day = model.nextRouteDay(from: Date())
        await model.fillMissingLocations()
    }

    private func optimize() async {
        guard !working else { return }
        working = true
        note = nil
        let planned = day
        let began = Date()
        let outcome = await model.optimizeRoute(on: planned)
        // Long enough to read the Optimizing card and follow the change.
        let elapsed = Date().timeIntervalSince(began)
        if elapsed < 1.5 { try? await Task.sleep(nanoseconds: UInt64((1.5 - elapsed) * 1_000_000_000)) }
        withAnimation(.easeOut(duration: 0.2)) { working = false }
        guard planned == day else { return }
        provider = outcome.provider
        note = outcome.note
        guard let plan = outcome.plan else { return }
        withAnimation(.snappy) {
            _ = model.edit { $0.setRouteOrder(plan.stops.map(\.stop.id), on: planned, optimized: true) }
        }
        if Calendar.current.isDateInToday(planned) { model.plannedRoute = plan.result }
        recenter()
    }

    /// Drives the route inside the app: turn-by-turn, the stop's instructions and notes, arrive and done (DriveModeView.swift).
    private func startRoute(_ r: DayRoute) {
        guard !r.stops.isEmpty else { return }
        drive = DriveRequest(day: day)
    }

    /// Opens the route left running, on its own day.
    private func resumeRoute() {
        guard let run = savedRun, !run.isEnded else { return }
        day = run.date
        drive = DriveRequest(day: run.date, savedRouteID: run.savedRouteID)
    }

    /// Ends a route left running without opening it. Its jobs stay as they are; nothing is lost from the visit log.
    private func endSavedRoute() {
        RouteRunStore.save(nil)
        savedRun = nil
    }

    private func close() {
        #if os(iOS)
        closing = true
        showPanel = false
        #else
        dismiss()
        #endif
    }
}

/// The short tinted label on the right of a stop before the route has an order: the client's initials.
private func stopLabel(_ d: AppData, _ r: DayRoute, _ stop: Stop) -> String {
    if let job = r.jobs[stop.id] {
        let who = d.customerName(forJob: job)
        return RouteText.initials(who.isEmpty ? job.title : who)
    }
    return RouteText.initials(RouteText.addressLines(stop.name).street)
}

// MARK: - The panel

private struct RoutePlannerPanel: View {
    @Environment(AppModel.self) private var model
    @Binding var day: Date
    @Binding var sheet: PlannerSheet?
    @Binding var detent: PresentationDetent
    @Binding var note: String?
    let provider: any DriveTimeProvider
    let working: Bool
    let savedRun: RouteRun?
    let onOptimize: () -> Void
    let onStart: (DayRoute) -> Void
    let onResume: () -> Void
    let onEndSaved: () -> Void
    let onClose: () -> Void

    @State private var search = ""
    @State private var adding = false
    @State private var completer = AddressCompleter()
    @FocusState private var searchFocused: Bool
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif
    #if canImport(Speech) && os(iOS)
    @State private var speech = SpeechInput()
    #endif

    private var d: AppData { model.data }
    private var tint: Color { Theme.accent(d.profile.accentColor) }
    private var canPlan: Bool { d.can(.editJobs) || d.can(.logVisits) }
    private var canAddClientStops: Bool { d.can(.editJobs) && d.can(.viewClients) }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !query.isEmpty }

    @MainActor private var canScan: Bool {
        #if canImport(VisionKit) && os(iOS)
        return DataScannerViewController.isSupported && DataScannerViewController.isAvailable
        #else
        return false
        #endif
    }

    private var speechProblem: String? {
        #if canImport(Speech) && os(iOS)
        return speech.problem
        #else
        return nil
        #endif
    }

    var body: some View {
        let r = DayRoute.make(d, day: day, provider: provider)
        VStack(spacing: 0) {
            searchBar(r).padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 8)
            if let problem = speechProblem {
                ProblemText(message: problem, tone: .storm)
                    .padding(.horizontal, 22).padding(.bottom, 6)
            }
            if isSearching { suggestions(r) } else { routeList(r) }
        }
        .background(Look.page)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isSearching { bottomBar(r) }
        }
        .overlay {
            if working || ScreenshotMode.showOptimizing {
                RouteOptimizingCard(tint: tint, stopCount: r.stops.count)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: working)
        .sheet(item: $sheet) { which in sheetContent(which) }
        .onChange(of: search) { _, text in completer.update(text) }
        .onChange(of: searchFocused) { _, focused in if focused { detent = .large } }
        #if canImport(Speech) && os(iOS)
        .onChange(of: speech.transcript) { _, text in if speech.isListening { search = text } }
        #endif
        .onAppear { completer.near(d.routeStartCoordinate) }
        .task {
            guard ScreenshotMode.shot == "savedRoutes" else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            sheet = .routes(nil)
        }
    }

    /// The day's client properties in driving order, for Save as route. One-off addresses are not client properties.
    private func routeSiteIDs(_ r: DayRoute) -> [UUID] {
        var seen = Set<UUID>()
        return r.stops.compactMap { r.jobs[$0.id]?.siteID }.filter { seen.insert($0).inserted }
    }

    // MARK: search

    private func searchBar(_ r: DayRoute) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(canPlan ? "Add or find stops" : "Find stops", text: $search)
                    .focused($searchFocused)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { submitSearch(r) }
                if adding {
                    ProgressView().controlSize(.small)
                } else if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Clear")
                }
                if canPlan && canScan {
                    Button { sheet = .scan } label: { Image(systemName: "text.viewfinder").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Scan an address")
                }
                #if canImport(Speech) && os(iOS)
                Button { Task { await speech.toggle() } } label: {
                    Image(systemName: speech.isListening ? "stop.circle.fill" : "mic.fill")
                        .foregroundStyle(speech.isListening ? Look.bad : Color.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel(speech.isListening ? "Stop listening" : "Say an address")
                #endif
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .background(Look.card, in: Capsule())
            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
            moreMenu(r)
        }
    }

    private func moreMenu(_ r: DayRoute) -> some View {
        Menu {
            if r.numbered {
                Button(action: onOptimize) { Label("Optimize again", systemImage: "arrow.triangle.2.circlepath") }
            }
            Button { sheet = .day } label: { Label("Pick a day", systemImage: "calendar") }
            if canPlan {
                Picker(selection: Binding(get: { d.routeSettings.defaultServiceMinutes }, set: { m in
                    _ = model.edit { data in
                        var s = data.routeSettings
                        s.defaultServiceMinutes = m
                        data.setRouteSettings(s)
                    }
                })) {
                    ForEach([5, 10, 15, 20, 30, 45, 60], id: \.self) { m in Text("\(m) min").tag(m) }
                } label: {
                    Label("Time per new stop", systemImage: "timer")
                }
                .pickerStyle(.menu)
            }
            Divider()
            Button(action: onClose) { Label("Close planner", systemImage: "xmark") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: 48, height: 48).background(Look.card, in: Circle())
                .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("More")
    }

    private struct SiteMatch: Identifiable {
        let site: Site
        let client: String
        var id: UUID { site.id }
    }

    private func stopMatches(_ r: DayRoute) -> [Stop] {
        Array(r.stops.filter { $0.name.localizedCaseInsensitiveContains(query) }.prefix(5))
    }

    private func siteMatches(_ r: DayRoute) -> [SiteMatch] {
        guard query.count >= 2, canAddClientStops else { return [] }
        let onRoute = Set(r.jobs.values.filter { $0.status.isOpen }.compactMap(\.siteID))
        let names = Dictionary(d.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let q = query
        let found = d.sites.filter { s in
            !onRoute.contains(s.id) && (s.address.localizedCaseInsensitiveContains(q) || (names[s.customerID] ?? "").localizedCaseInsensitiveContains(q))
        }
        return found.prefix(6).map { SiteMatch(site: $0, client: names[$0.customerID] ?? "") }
    }

    private func suggestions(_ r: DayRoute) -> some View {
        let stops = stopMatches(r)
        let sites = siteMatches(r)
        let places = canPlan ? completer.results : []
        return List {
            if !stops.isEmpty {
                sectionTitle("On this route").plannerRow()
                ForEach(stops) { s in
                    suggestionRow(icon: "mappin", tint: tint, title: RouteText.addressLines(s.name).street,
                                  detail: RouteText.addressLines(s.name).rest) { sheet = .stop(s.id) }
                }
            }
            if !sites.isEmpty {
                sectionTitle("Clients").plannerRow()
                ForEach(sites) { m in
                    suggestionRow(icon: "person.fill", tint: .green, title: m.client.isEmpty ? m.site.address : m.client,
                                  detail: m.site.address) { addSite(m.site) }
                }
            }
            if !places.isEmpty {
                sectionTitle("Addresses").plannerRow()
                ForEach(places) { p in
                    suggestionRow(icon: "plus", tint: .orange, title: p.title, detail: p.subtitle) {
                        Task { await addAddress(p.text) }
                    }
                }
            }
            if stops.isEmpty && sites.isEmpty && places.isEmpty {
                Text(canPlan ? "No matches yet. Keep typing the address, then press Search to add it." : "No stops match.")
                    .font(.callout).foregroundStyle(.secondary).plannerRow()
            }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.secondary).plannerRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private func suggestionRow(icon: String, tint: Color, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                IconTile(icon: icon, tint: tint, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .plannerRow()
    }

    private func submitSearch(_ r: DayRoute) {
        guard !query.isEmpty, !adding else { return }
        if let m = siteMatches(r).first { addSite(m.site); return }
        guard canPlan else { return }
        let text = completer.results.first?.text ?? query
        Task { await addAddress(text) }
    }

    /// A client site: adds a job there for this day, the same way New Job does.
    private func addSite(_ site: Site) {
        let last = d.jobs.last { $0.siteID == site.id && !$0.isTask }
        let client = d.customers.first { $0.id == site.customerID }?.name ?? ""
        let title = last?.title ?? (client.isEmpty ? "Visit" : client)
        // An employee who does not see every job only sees jobs assigned to them.
        let mine: [UUID] = d.isOwnerSession ? [] : (d.currentMember.map { [$0.id] } ?? [])
        if let problem = model.addJob(title: title, kind: last?.kind ?? .other, customerID: site.customerID, siteID: site.id,
                                      start: d.routeStartTime(on: day), durationMinutes: d.routeSettings.defaultServiceMinutes,
                                      assigneeIDs: mine, notes: "", isTask: false) {
            note = problem
            return
        }
        finishAdding()
        if site.latitude == nil || site.longitude == nil {
            // The job is saved, but only a site with a map location is a stop. Say so instead of showing nothing.
            let siteID = site.id
            let place = site.address.isEmpty ? "that site" : site.address
            Task {
                await model.fillMissingLocations()
                if let s = model.data.sites.first(where: { $0.id == siteID }), s.latitude == nil || s.longitude == nil {
                    note = "The job at \(place) was added, but the address was not found on the map, so it is not on the route. Check the address in the client's details."
                }
            }
        }
    }

    /// Any other address: a one-off stop for this day.
    private func addAddress(_ text: String) async {
        guard canPlan, !adding else { return }
        adding = true
        let planned = day
        let found = await AddressCompleter.coordinate(for: text)
        adding = false
        guard let point = found else {
            note = "Could not find \"\(text)\" on the map. Try the full address."
            return
        }
        if let problem = model.edit({ _ = try $0.addAdHocStop(address: text, coordinate: point, on: planned, now: Date()) }) {
            note = problem
            return
        }
        finishAdding()
    }

    private func finishAdding() {
        search = ""
        searchFocused = false
        note = nil
        detent = .medium
    }

    // MARK: the route

    private func routeList(_ r: DayRoute) -> some View {
        List {
            header(r).plannerRow()
            SavedRoutesBar(currentSiteIDs: routeSiteIDs(r), onOpenList: { sheet = .routes(nil) },   // SavedRoutesViews.swift
                           onSaveCurrent: { sheet = .saveRoute }).plannerRow()
            sectionTitle("Route setup").plannerRow()
            setupRows(r)
            HStack {
                sectionTitle("Stops")
                Spacer()
                if r.numbered && !working {
                    plannerPill("Optimize again", action: onOptimize).padding(.top, 12)
                }
                #if os(iOS)
                if r.stops.count > 1 {
                    plannerPill(editMode == .active ? "Done" : "Reorder") {
                        withAnimation { editMode = editMode == .active ? .inactive : .active }
                    }
                    .padding(.top, 12)
                }
                #endif
            }
            .plannerRow()
            if r.stops.isEmpty {
                Text(canPlan ? "No stops this day. Search above to add a client or any address." : "No stops this day.")
                    .font(.callout).foregroundStyle(.secondary).plannerRow()
            }
            let codes = d.routeStopCodes(d.routeStopKeys(r.stops, on: day))   // RidgelineCore/RouteStopCodes.swift
            ForEach(Array(r.stops.enumerated()), id: \.element.id) { i, s in
                stopRow(r, index: i, stop: s, code: codes[s.id]).plannerCardRow(.only)
            }
            .onMove { from, to in move(r, from: from, to: to) }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.secondary).plannerRow()
            }
            if let plan = r.plan, r.numbered {
                NextStopTextButton(plan: plan.result, day: day).plannerRow()   // ClientTextViews.swift
            }
            #if canImport(CoreLocation)
            if Calendar.current.isDateInToday(day) {
                AutoCheckInCard().plannerRow()   // AutoCheckInViews.swift
            }
            #endif
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .defaultScrollAnchor(ScreenshotMode.anchor)
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
    }

    /// The paywall's hero: the route's length as the label, the weekday as the headline, the date chip opens the day picker.
    private func header(_ r: DayRoute) -> some View {
        HeroHeader(label: r.stops.isEmpty ? "No stops yet" : (r.plan.map(RouteText.summary) ?? "\(r.stops.count) stops"),
                   title: day.formatted(.dateTime.weekday(.wide)),
                   chip: day.formatted(.dateTime.month(.abbreviated).day()), chipIcon: "calendar",
                   chipAction: { sheet = .day })
            .accessibilityHint("Pick another day")
            .padding(.top, 2)
    }

    /// A small dark pill button in a section heading: Optimize again, Reorder. 44 pt tall for gloves.
    private func plannerPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 14).frame(minHeight: Look.roundButton)
                .background(Look.pill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
    }

    private func sectionTitle(_ text: String) -> some View {
        SectionLabel(text: text).padding(.top, 12).padding(.leading, 4)
    }

    @ViewBuilder private func setupRows(_ r: DayRoute) -> some View {
        let s = d.routeSettings
        let startTime = d.routeStartTime(on: day)
        let startTitle: String = {
            if s.startKind == .custom, s.startCoordinate != nil, !s.startAddress.isEmpty { return RouteText.addressLines(s.startAddress).street }
            return d.depot == nil ? "Set where you start" : "Start at the yard"
        }()
        setupRow(leading: clockText(startTime), title: startTitle, detail: "Leave at \(clockText(startTime))",
                 icon: "house.fill", tint: .green, position: .first) { sheet = .start }
        let finishTitle: String = {
            switch s.finishKind {
            case .returnToStart: return "Finish back at the start"
            case .endAtLastStop: return "Finish at the last stop"
            case .custom: return s.finishAddress.isEmpty ? "Set where you finish" : "Finish at \(RouteText.addressLines(s.finishAddress).street)"
            }
        }()
        let finishDetail: String? = r.stops.isEmpty ? nil : r.plan.map { "Done about \(clockText($0.endTime))" }
        setupRow(leading: nil, title: finishTitle, detail: finishDetail, icon: "flag.checkered", tint: .orange, position: .middle) { sheet = .finish }
        if let b = s.defaultBreak {
            let at = r.plan?.breakStart.map { " at \(clockText($0))" } ?? ""
            setupRow(leading: nil, title: "\(b.minutes) min break\(at)", detail: RouteText.breakDetail(b),
                     icon: "cup.and.saucer.fill", tint: .brown, position: .middle) { sheet = .rest }
        } else {
            setupRow(leading: nil, title: "No break set", detail: "Set a default break", icon: "cup.and.saucer.fill", tint: .brown, position: .middle) { sheet = .rest }
        }
        // Which app Navigate opens on this phone (NavigationHandoff.swift). Anyone can pick it: it is their own phone.
        NavigationAppMenu { app in
            HStack(spacing: 12) {
                Circle().fill(Color.blue).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Navigate with \(app == .inApp ? "Ridgeline" : app.shortName)").font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    Text(app == .inApp ? "In-app turn-by-turn (Apple Maps)" : "Opens \(app.shortName), come back to mark Done")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: app.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.blue)
                    .frame(width: 38, height: 38)
                    .background(Color.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .plannerCardRow(.last)
    }

    private func setupRow(leading: String?, title: String, detail: String?, icon: String, tint: Color, position: PlannerCardPosition,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Circle().fill(tint).frame(width: 8, height: 8)
                if let leading {
                    Text(leading).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 8)
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canPlan)
        .plannerCardRow(position)
    }

    /// One stop, laid out like a route list in a delivery app: its number in the drive order on the left, the street,
    /// the town and client, then chips for the time on site (tap to change it), the stop ID and the arrival time.
    private func stopRow(_ r: DayRoute, index: Int, stop: Stop, code: String?) -> some View {
        let lines = RouteText.addressLines(stop.name)
        let timed = r.timed(stop.id)
        let job = r.jobs[stop.id]
        let who = job.map { d.customerName(forJob: $0) } ?? ""
        let second = [lines.rest, who].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            Button { sheet = .stop(stop.id) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text(r.numbered ? RouteText.stopNumber(index + 1) : "--")
                        .font(.system(.subheadline, design: .rounded).weight(.bold)).monospacedDigit()
                        .foregroundStyle(r.numbered ? tint : Color.secondary)
                        .frame(minWidth: 26, alignment: .leading)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        if let timed, timed.breakBefore, let b = d.routeSettings.defaultBreak {
                            Label("\(b.minutes) min break first", systemImage: "cup.and.saucer.fill").font(.caption.weight(.semibold))
                                .foregroundStyle(Look.stormText)
                        }
                        Text(lines.street).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        if !second.isEmpty { Text(second).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 4)
                    if r.numbered, let timed {
                        Text(clockText(timed.arrival)).font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(.primary).lineLimit(1).fixedSize()
                            .padding(.top, 2)
                            .accessibilityLabel("Arrive \(clockText(timed.arrival))")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HStack(spacing: 8) {
                serviceChip(r, stop: stop)
                if let code {
                    PlannerChip(icon: "number", text: "ID \(code)", tint: .secondary)
                        .accessibilityLabel("Stop ID \(code)")
                }
                if r.adHoc[stop.id] != nil {
                    PlannerChip(icon: nil, text: "One-off", tint: .secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 38)
        }
        .padding(.vertical, 6)
    }

    /// "⏱ 15 min": tap to change the time on site. Saved on the job (or the one-off stop), so ETAs move at once.
    @ViewBuilder private func serviceChip(_ r: DayRoute, stop: Stop) -> some View {
        let minutes = Int(stop.serviceMinutes.rounded())
        let canEdit = r.adHoc[stop.id] != nil ? canPlan : d.can(.editJobs)
        if canEdit {
            Menu {
                Picker(selection: Binding(get: { minutes }, set: { setServiceMinutes(r, stop: stop, minutes: $0) })) {
                    ForEach(Self.serviceChoices(including: minutes), id: \.self) { m in Text("\(m) min").tag(m) }
                } label: {
                    Text("Time on site")
                }
                .pickerStyle(.inline)
            } label: {
                PlannerChip(icon: "timer", text: "\(minutes) min", tint: tint)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Time on site, \(minutes) minutes")
            .accessibilityHint("Change the time on site")
        } else {
            PlannerChip(icon: "timer", text: "\(minutes) min", tint: .secondary)
        }
    }

    private static func serviceChoices(including m: Int) -> [Int] {
        Array(Set([5, 10, 15, 20, 25, 30, 45, 60, 90, 120, m])).filter { $0 > 0 }.sorted()
    }

    private func setServiceMinutes(_ r: DayRoute, stop: Stop, minutes: Int) {
        if let a = r.adHoc[stop.id] {
            _ = model.edit { try $0.updateAdHocStop(id: a.id, serviceMinutes: minutes, note: a.note) }
        } else if r.jobs[stop.id] != nil {
            _ = model.edit { try $0.setJobServiceMinutes(minutes, id: stop.id) }
        }
        let planned = day
        if Calendar.current.isDateInToday(planned), let plan = DayRoute.make(model.data, day: planned, provider: provider).plan {
            model.plannedRoute = plan.result
        }
    }

    /// The user dragged a stop: keep their order until they tap Optimize again.
    private func move(_ r: DayRoute, from: IndexSet, to: Int) {
        var ids = r.stops.map(\.id)
        ids.move(fromOffsets: from, toOffset: to)
        let planned = day
        _ = model.edit { $0.setRouteOrder(ids, on: planned, optimized: false) }
        if Calendar.current.isDateInToday(planned), let plan = DayRoute.make(model.data, day: planned, provider: provider).plan {
            model.plannedRoute = plan.result
        }
    }

    /// A route left running: how far it got, Resume and End. An old one (another day, or untouched for hours) says so.
    private func savedRunRow(_ run: RouteRun) -> some View {
        let finished = run.stops.filter { !$0.isOpen }.count
        let stale = run.isStale(now: Date())
        let title = stale ? "Unfinished route from \(run.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))"
                          : "Route in progress"
        return HStack(spacing: 10) {
            Image(systemName: stale ? "exclamationmark.triangle.fill" : "location.fill").foregroundStyle(stale ? Look.stormText : tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(finished) of \(run.count) stops finished").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Button("End", action: onEndSaved).font(.subheadline.weight(.semibold)).foregroundStyle(Look.bad).buttonStyle(.borderless)
            Button("Resume", action: onResume).font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Look.stroke, lineWidth: 1))
        .padding(.horizontal, 16).padding(.top, 8)
    }

    @ViewBuilder private func bottomBar(_ r: DayRoute) -> some View {
        if let run = savedRun, !run.isEnded, run.day != Job.dayKey(day) || run.isStale(now: Date()) {
            // Another day's route, or one left for hours: Resume or End it, never stuck.
            VStack(spacing: 0) {
                savedRunRow(run)
                startButton(r, resuming: false)
            }
            .background(Look.page)
        } else {
            startButton(r, resuming: savedRun.map { !$0.isEnded && $0.day == Job.dayKey(day) } ?? false)
        }
    }

    private func startButton(_ r: DayRoute, resuming: Bool) -> some View {
        let ready = r.ready || resuming
        return PinnedBottomBar {
            PrimaryActionButton(title: resuming ? "Resume route" : (ready ? "Start route" : "Optimize route"),
                                icon: ready ? "location.fill" : "arrow.triangle.2.circlepath", busy: working) {
                if resuming { onResume() } else if ready { onStart(r) } else { onOptimize() }
            }
            .opacity(r.stops.isEmpty && !resuming ? 0.45 : 1)
            .disabled(working || (r.stops.isEmpty && !resuming))
            .accessibilityLabel(working ? "Optimizing" : (resuming ? "Resume route" : (ready ? "Start route" : "Optimize route")))
        }
    }

    // MARK: sheets

    @ViewBuilder private func sheetContent(_ which: PlannerSheet) -> some View {
        switch which {
        case .day:
            DayPickerSheet(day: $day).presentationDetents([.medium, .large])
        case .start:
            RouteStartSheet().presentationDetents([.medium, .large])
        case .finish:
            RouteFinishSheet().presentationDetents([.medium, .large])
        case .rest:
            RouteBreakSheet().presentationDetents([.medium, .large])
        case .scan:
            #if canImport(VisionKit) && os(iOS)
            AddressScanSheet { text in
                search = text
                searchFocused = true
            }
            #else
            EmptyView()
            #endif
        case .stop(let id):
            let r = DayRoute.make(d, day: day, provider: provider)
            let index = r.stops.firstIndex { $0.id == id }
            PlannerStopSheet(stopID: id, day: day, number: r.numbered ? index.map { $0 + 1 } : nil,
                             arrival: r.numbered ? r.timed(id)?.arrival : nil)
                .presentationDetents([.medium, .large])
        case .routes(let id):
            SavedRoutesSheet(openID: id).presentationDetents([.large])
        case .saveRoute:
            let r = DayRoute.make(d, day: day, provider: provider)
            let ids = routeSiteIDs(r)
            SaveRouteSheet(siteIDs: ids, onSaved: { id in
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 450_000_000)
                    sheet = .routes(id)
                }
            }, leftOut: r.stops.filter { r.adHoc[$0.id] != nil }.count)
            .presentationDetents([.large])
        }
    }
}

private extension View {
    /// A row in the planner's list: no separator, even insets, and the panel's background (or a card color).
    func plannerRow(_ background: Color = .clear) -> some View {
        self.listRowBackground(background)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }

    /// A row drawn as part of a 22 pt card on the planner's page: rounded on top for the first row, at the bottom for
    /// the last, both for a card on its own (a stop).
    func plannerCardRow(_ position: PlannerCardPosition) -> some View {
        let r = Look.cardCorner
        let top: CGFloat = position == .first || position == .only ? r : 0
        let bottom: CGFloat = position == .last || position == .only ? r : 0
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
                                           topTrailingRadius: top, style: .continuous)
        return self.listRowBackground(
                shape.fill(Look.card)
                    .padding(.horizontal, 16)
                    .padding(.top, position == .only ? 4 : 0).padding(.bottom, position == .only ? 4 : 0)
            )
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: position == .only ? 10 : 6, leading: 30, bottom: position == .only ? 10 : 6, trailing: 30))
    }
}

/// Where a row sits in a planner card.
enum PlannerCardPosition { case only, first, middle, last }

/// A small outlined chip under a stop: "⏱ 15 min", "# ID A2".
private struct PlannerChip: View {
    let icon: String?
    let text: String
    let tint: Color
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.caption2.weight(.bold)) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold)).monospacedDigit()
        .foregroundStyle(tint == .secondary ? Color.secondary : tint)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background((tint == .secondary ? Color.secondary : tint).opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke((tint == .secondary ? Color.secondary : tint).opacity(0.35), lineWidth: 1))
        .fixedSize()
    }
}

/// "Optimizing route / Finding the best order...": shown over the planner while Optimize works, with a bar that fills.
private struct RouteOptimizingCard: View {
    let tint: Color
    let stopCount: Int
    @State private var progress = 0.04
    @State private var shimmer = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath.fill")
                    .font(.system(size: 30, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 64, height: 64)
                    .background(tint.opacity(0.16), in: Circle())
                VStack(spacing: 4) {
                    Text("Optimizing route").font(.title3.weight(.bold))
                    Text(stopCount > 0 ? "Finding the best order for \(stopCount) stops..." : "Finding the best order...")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Look.pill)
                        Capsule().fill(tint)
                            .frame(width: max(geo.size.width * progress, 10))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.35)).frame(width: 36)
                                    .offset(x: shimmer ? max(geo.size.width * progress - 36, 0) : 0)
                            }
                            .clipShape(Capsule())
                    }
                }
                .frame(height: 10)
                .accessibilityLabel("Optimizing")
                .accessibilityValue("\(Int(progress * 100)) percent")
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Look.stroke, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 8)
            .padding(.horizontal, 32)
        }
        .transition(.opacity)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4)) { progress = 0.92 }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { shimmer = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Pins

private struct StopPin: View {
    let text: String
    let tint: Color
    var body: some View {
        Text(text).font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(Color.white)
            .padding(.horizontal, text.count > 2 ? 6 : 0)
            .frame(minWidth: 30, minHeight: 30)
            .background(tint, in: Capsule())
            .overlay(Capsule().stroke(Color.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}

private struct PlacePin: View {
    let icon: String
    let tint: Color
    var body: some View {
        Image(systemName: icon).font(.system(size: 14, weight: .bold)).foregroundStyle(Color.white)
            .frame(width: 34, height: 34)
            .background(tint, in: Circle())
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
    }
}

#if canImport(MapKit)
private extension Coordinate {
    var mapPoint: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Address suggestions while typing, from Apple Maps.
@MainActor @Observable
final class AddressCompleter: NSObject, MKLocalSearchCompleterDelegate {
    struct Suggestion: Identifiable, Hashable {
        let id = UUID()
        let title: String
        let subtitle: String
        var text: String { subtitle.isEmpty ? title : "\(title), \(subtitle)" }
    }

    private(set) var results: [Suggestion] = []
    @ObservationIgnored private let engine = MKLocalSearchCompleter()

    override init() {
        super.init()
        engine.delegate = self
        engine.resultTypes = [.address, .pointOfInterest]
    }

    func update(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3 else {
            results = []
            return
        }
        engine.queryFragment = t
    }

    /// Prefer places near where the route starts.
    func near(_ c: Coordinate?) {
        guard let c else { return }
        engine.region = MKCoordinateRegion(center: c.mapPoint, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
    }

    private func refresh() {
        results = engine.results.prefix(6).map { Suggestion(title: $0.title, subtitle: $0.subtitle) }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        Task { @MainActor in self.refresh() }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.results = [] }
    }

    /// The map position of an address or place name, from Apple Maps, then Apple's geocoder.
    static func coordinate(for text: String) async -> Coordinate? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = clean
        if let response = try? await MKLocalSearch(request: request).start(), let item = response.mapItems.first {
            let c = item.placemark.coordinate
            return Coordinate(latitude: c.latitude, longitude: c.longitude)
        }
        #if canImport(CoreLocation)
        return await AddressGeocoder.coordinate(for: clean)
        #else
        return nil
        #endif
    }
}
#endif

// MARK: - Small sheets

/// A small sheet in the app's style: a title, a close button, then cards.
private struct PlannerSheetScaffold<Content: View>: View {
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

/// One choice with a tick on the right.
private struct PlannerChoiceRow: View {
    let title: String
    var detail: String?
    let on: Bool
    let action: () -> Void
    @Environment(AppModel.self) private var model
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(on ? Theme.accent(model.data.profile.accentColor) : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct DayPickerSheet: View {
    @Binding var day: Date
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        PlannerSheetScaffold(title: "Pick a day") {
            Card {
                DatePicker("Day", selection: $day, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
            }
            PrimaryActionButton(title: "Done", icon: "checkmark") { dismiss() }
        }
    }
}

private struct RouteStartSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: RouteSettings.StartKind = .yard
    @State private var address = ""
    @State private var coordinate: Coordinate?
    /// The address text the coordinate was found for. Typing something else means it has to be found again.
    @State private var foundFor = ""
    @State private var time = Date()
    @State private var problem: String?
    @State private var working = false
    @State private var loaded = false
    #if canImport(CoreLocation)
    @State private var locator = LocationFetcher()
    #endif

    var body: some View {
        PlannerSheetScaffold(title: "Start") {
            CardGroup(title: "Leave at") {
                DatePicker("Start time", selection: $time, displayedComponents: .hourAndMinute)
            }
            CardGroup(title: "Start from") {
                PlannerChoiceRow(title: "The yard", detail: model.data.depot == nil ? "No yard set yet. Set it in Settings." : nil,
                                 on: kind == .yard) { kind = .yard }
                RowDivider()
                #if canImport(CoreLocation)
                PlannerChoiceRow(title: "Where I am now", detail: nil, on: false) { useHere() }
                RowDivider()
                #endif
                PlannerChoiceRow(title: "Another address", detail: nil, on: kind == .custom) { kind = .custom }
                if kind == .custom {
                    TextField("Street, town", text: $address).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                }
            }
            if let problem { ProblemText(message: problem, tone: .storm) }
            PrimaryActionButton(title: working ? "Finding..." : "Save", icon: "checkmark") { Task { await save() } }
                .disabled(working)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let s = model.data.routeSettings
            kind = s.startKind
            address = s.startAddress
            coordinate = s.startCoordinate
            foundFor = s.startAddress
            time = model.data.routeStartTime(on: Date())
        }
    }

    #if canImport(CoreLocation)
    private func useHere() {
        working = true
        problem = nil
        Task {
            if let here = await locator.currentLocation() {
                kind = .custom
                address = "My location"
                foundFor = address
                coordinate = here
            } else {
                problem = "Could not get your location. Check the location permission."
            }
            working = false
        }
    }
    #endif

    private func save() async {
        var s = model.data.routeSettings
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        s.startMinutes = (parts.hour ?? 7) * 60 + (parts.minute ?? 0)
        s.startKind = kind
        if kind == .custom {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { problem = "Type the address first."; return }
            var found = foundFor == text ? coordinate : nil
            if found == nil {
                working = true
                found = await AddressCompleter.coordinate(for: text)
                working = false
            }
            guard let point = found else { problem = "Could not find that address on the map."; return }
            s.startAddress = text
            s.startCoordinate = point
        }
        _ = model.edit { $0.setRouteSettings(s) }
        dismiss()
    }
}

private struct RouteFinishSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var kind: RouteSettings.FinishKind = .returnToStart
    @State private var address = ""
    @State private var coordinate: Coordinate?
    @State private var foundFor = ""
    @State private var problem: String?
    @State private var working = false
    @State private var loaded = false

    var body: some View {
        PlannerSheetScaffold(title: "Finish") {
            CardGroup(title: "Where the day ends", footer: "Optimize counts the drive to the finish, so the last stops end up close to it.") {
                PlannerChoiceRow(title: "Back to the start", on: kind == .returnToStart) { kind = .returnToStart }
                RowDivider()
                PlannerChoiceRow(title: "At the last stop", on: kind == .endAtLastStop) { kind = .endAtLastStop }
                RowDivider()
                PlannerChoiceRow(title: "Another address", on: kind == .custom) { kind = .custom }
                if kind == .custom {
                    TextField("Street, town", text: $address).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                }
            }
            if let problem { ProblemText(message: problem, tone: .storm) }
            PrimaryActionButton(title: working ? "Finding..." : "Save", icon: "checkmark") { Task { await save() } }
                .disabled(working)
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let s = model.data.routeSettings
            kind = s.finishKind
            address = s.finishAddress
            coordinate = s.finishCoordinate
            foundFor = s.finishAddress
        }
    }

    private func save() async {
        var s = model.data.routeSettings
        s.finishKind = kind
        if kind == .custom {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { problem = "Type the address first."; return }
            var found = foundFor == text ? coordinate : nil
            if found == nil {
                working = true
                found = await AddressCompleter.coordinate(for: text)
                working = false
            }
            guard let point = found else { problem = "Could not find that address on the map."; return }
            s.finishAddress = text
            s.finishCoordinate = point
        }
        _ = model.edit { $0.setRouteSettings(s) }
        dismiss()
    }
}

private struct RouteBreakSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private enum When: String, CaseIterable { case afterWork, window }
    @State private var on = false
    @State private var minutes = 30.0
    @State private var after = 4.0
    @State private var when: When = .afterWork
    @State private var from = Date()
    @State private var until = Date()
    @State private var loaded = false

    private static func date(_ minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
    }
    private static func minutes(_ date: Date) -> Int {
        let p = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (p.hour ?? 0) * 60 + (p.minute ?? 0)
    }

    var body: some View {
        PlannerSheetScaffold(title: "Break") {
            CardGroup(footer: "The break is counted in every arrival time and in when the route is done. It always falls between two stops.") {
                Toggle("Take a break", isOn: $on).font(.body.weight(.medium))
            }
            if on {
                PillStepper(label: "Length", value: $minutes, range: 5...120, step: 5, format: { "\(Int($0)) min" })
                CardGroup(title: "When", footer: when == .window
                          ? "Taken after the first stop finished once the window opens."
                          : "Taken after the stop where the work time (driving and time on site) passes this many hours.") {
                    Picker("When", selection: $when) {
                        Text("After hours of work").tag(When.afterWork)
                        Text("Time window").tag(When.window)
                    }
                    .pickerStyle(.segmented)
                    if when == .window {
                        DatePicker("From", selection: $from, displayedComponents: .hourAndMinute)
                        RowDivider()
                        DatePicker("Until", selection: $until, in: from..., displayedComponents: .hourAndMinute)
                    }
                }
                if when == .afterWork {
                    PillStepper(label: "After", value: $after, range: 0.5...10, step: 0.5, format: { String(format: "%g h", $0) })
                }
            }
            PrimaryActionButton(title: "Save", icon: "checkmark") {
                var s = model.data.routeSettings
                if on {
                    var b = RouteBreak(minutes: Int(minutes), afterHours: after)
                    if when == .window {
                        b.windowStartMinutes = Self.minutes(from)
                        b.windowEndMinutes = max(Self.minutes(until), Self.minutes(from))
                    }
                    s.defaultBreak = b
                } else {
                    s.defaultBreak = nil
                }
                _ = model.edit { $0.setRouteSettings(s) }
                dismiss()
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            from = Self.date(12 * 60)
            until = Self.date(13 * 60)
            if let b = model.data.routeSettings.defaultBreak {
                on = true
                minutes = Double(b.minutes)
                after = b.afterHours
                if let w = b.window {
                    when = .window
                    from = Self.date(w.lowerBound)
                    until = Self.date(w.upperBound)
                }
            }
        }
    }
}

/// One stop: time on site, a note, navigate, text the client, or take it off this day.
private struct PlannerStopSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let stopID: UUID
    let day: Date
    let number: Int?
    let arrival: Date?

    @State private var minutes = 20.0
    @State private var note = ""
    @State private var loaded = false
    @State private var removed = false
    @State private var problem: String?

    private var d: AppData { model.data }
    private var job: Job? { d.jobs(on: day).first { $0.id == stopID } }
    private var adHoc: AdHocStop? { d.adHocStops.first { $0.id == stopID } }
    private var site: Site? { job?.siteID.flatMap { id in d.sites.first { $0.id == id } } }
    private var canEdit: Bool { adHoc != nil ? (d.can(.editJobs) || d.can(.logVisits)) : d.can(.editJobs) }
    private var coordinate: Coordinate? {
        if let a = adHoc { return a.coordinate }
        guard let site, let lat = site.latitude, let lon = site.longitude else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }

    var body: some View {
        let address = adHoc?.address ?? site?.address ?? job?.title ?? "Stop"
        let lines = RouteText.addressLines(address)
        PlannerSheetScaffold(title: number.map { "Stop \($0)" } ?? "Stop") {
            if job == nil && adHoc == nil {
                EmptyCard(icon: "mappin.slash", title: "Not on this day", message: "This stop was removed or finished.")
            } else {
                CardGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lines.street).font(.title3.weight(.semibold))
                        if !lines.rest.isEmpty { Text(lines.rest).foregroundStyle(.secondary) }
                    }
                    if let job {
                        RowDivider()
                        let who = d.customerName(forJob: job)
                        if !who.isEmpty { FactRow(label: "Client", value: who) }
                        FactRow(label: "Job", value: job.title)
                    }
                    if let arrival {
                        RowDivider()
                        FactRow(label: "Arrive about", value: clockText(arrival))
                    }
                    if let site, !site.instructions.isEmpty {
                        RowDivider()
                        Text(site.instructions).font(.callout)
                    }
                    if let job, !job.notes.isEmpty {
                        RowDivider()
                        Text(job.notes).font(.callout).foregroundStyle(.secondary)
                    }
                }
                PillStepper(label: "Time on site", value: $minutes, range: 5...240, step: 5, format: { "\(Int($0)) min" })
                    .disabled(!canEdit).opacity(canEdit ? 1 : 0.6)
                if adHoc != nil {
                    PillNotes(label: "Note", placeholder: "What to do here", text: $note).disabled(!canEdit)
                }
                if let url = NavigationHandoff.url(coordinate: coordinate, address: address) {   // NavigationHandoff.swift
                    PrimaryActionButton(title: NavigationHandoff.choice.isExternal ? NavigationHandoff.buttonTitle() : "Navigate in Apple Maps",
                                        icon: "location.fill") { openURL(url) }
                }
                if let job { ClientTextSection(job: job) }   // ClientTextViews.swift: "On my way" for today's client jobs
                if canEdit {
                    SecondaryActionButton(title: adHoc != nil ? "Remove stop" : "Skip this visit", icon: "minus.circle") { remove() }
                }
                if let problem { ProblemText(message: problem, tone: .storm) }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            minutes = Double(adHoc?.serviceMinutes ?? job?.durationMinutes ?? d.routeSettings.defaultServiceMinutes)
            note = adHoc?.note ?? ""
        }
        .onDisappear(perform: commit)
    }

    /// Saves the time on site and note when the sheet closes.
    private func commit() {
        guard canEdit, !removed else { return }
        let m = Int(minutes)
        if let a = adHoc {
            if a.serviceMinutes != m || a.note != note { _ = model.edit { try $0.updateAdHocStop(id: a.id, serviceMinutes: m, note: note) } }
        } else if let j = job, j.durationMinutes != m {
            _ = model.edit { try $0.setJobServiceMinutes(m, id: j.id) }
        }
    }

    private func remove() {
        let result: String?
        if let a = adHoc {
            result = model.edit { try $0.removeAdHocStop(id: a.id) }
        } else if let j = job {
            result = model.edit { try $0.skipOccurrence(id: j.id, on: day) }
        } else {
            result = nil
        }
        if let result { problem = result; return }
        removed = true
        dismiss()
    }
}

#if canImport(VisionKit) && os(iOS)
/// Point the camera at a sign, a work order or a letter, then tap the address.
private struct AddressScanSheet: View {
    let onText: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack(alignment: .top) {
            TextScannerView { text in
                onText(text)
                dismiss()
            }
            .ignoresSafeArea()
            HStack {
                Text("Tap the address").font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(16)
        }
    }
}

private struct TextScannerView: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.text()], isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onText: (String) -> Void
        init(onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .text(let text) = item { onText(text.transcript) }
        }
    }
}
#endif
#endif
