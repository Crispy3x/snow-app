#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Storm dispatch screens (Ridgeline Ops Pro phase 3, RidgelineCore/StormDispatch.swift):
// - StormFromRoutesSheet: pick saved routes (and extra stops), check each crew, start and send in one tap. The NWS
//   forecast loaded on the phone is saved on the storm as the forecast in effect.
// - StormBoardView: the live board for the owner, office and dispatchers: per route done / skipped / left, the stop
//   being worked on, the last update and when it should be done. Tap a route for its stops.
// - StormRouteStopsSheet: a route's stops; the office drags the remaining ones into a new order (or taps Next), changes
//   the crew, sends the route, or releases a stop a driver left.
// - StormCrewRouteCard: on a crew phone, the route sent to them, ready to start in Drive mode.
// Field rule: big rows and buttons (at least 48 points, most 56+), one tap per action, readable at night.

/// Who drives: a menu of the team with a tick on each person picked.
struct StormCrewMenu: View {
    @Environment(AppModel.self) private var model
    let crew: [UUID]
    let onChange: ([UUID]) -> Void

    private var people: [TeamMember] { model.data.team.filter { $0.status != .disabled } }

    var body: some View {
        Menu {
            if people.isEmpty { Text("Add people in Team first") }
            ForEach(people) { m in
                Button {
                    var next = crew
                    if let i = next.firstIndex(of: m.id) { next.remove(at: i) } else { next.append(m.id) }
                    onChange(next)
                } label: {
                    if crew.contains(m.id) { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.2.fill").foregroundStyle(.secondary)
                Text(names.isEmpty ? "Pick crew" : names).font(.headline).foregroundStyle(names.isEmpty ? Color.orange : Color.primary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).frame(minHeight: 48)
            .background(Look.pill, in: Capsule())
        }
        .accessibilityLabel(names.isEmpty ? "Pick crew" : "Crew: \(names)")
    }

    private var names: String { people.filter { crew.contains($0.id) }.map(\.name).joined(separator: ", ") }
}

// MARK: - Start a storm from routes

struct StormFromRoutesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var inches = 2.0
    @State private var picked: [UUID] = []
    @State private var crews: [UUID: [UUID]] = [:]
    @State private var extras: Set<UUID> = []
    @State private var showExtras = false
    @State private var dispatchNow = true
    @State private var problem: String?
    @State private var loaded = false
    @State private var loadingForecast = false

    private var routes: [SavedRoute] { model.data.visibleSavedRoutes.filter { $0.serviceFilter != .landscaping } }
    private var tint: Color { Theme.accent(model.data.profile.accentColor) }
    private var forecast: StormDispatchForecast? { StormDispatchForecast.make(report: model.weatherReport, now: Date()) }

    private var drafts: [StormRouteDraft] {
        routes.filter { picked.contains($0.id) }.map { r in
            var d = StormRouteDraft(r)
            d.crewMemberIDs = crews[r.id] ?? r.crewMemberIDs
            return d
        }
    }
    private var onRoutes: Set<UUID> { Set(drafts.flatMap(\.siteIDs)) }
    private var stopCount: Int { onRoutes.union(extras).count }
    private var otherSites: [Site] {
        let on = onRoutes
        return model.data.sites.filter { !on.contains($0.id) }.sorted { ($0.priority, $0.address) < ($1.priority, $1.address) }
    }
    private var withoutCrew: Int { drafts.filter(\.crewMemberIDs.isEmpty).count }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                RoundIconButton(icon: "xmark", label: "Close") { dismiss() }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
            AppPage(clearTabBar: false) {
                HeroHeader(label: "Storm from routes", labelColor: Look.stormText, title: "\(stopCount) stop\(stopCount == 1 ? "" : "s")",
                           chip: "\(drafts.count) route\(drafts.count == 1 ? "" : "s") · \(String(format: "%g", inches)) in expected")
                forecastCard
                CardGroup(title: "Storm") {
                    PillStepper(label: "Expected snow", value: $inches, range: 0...36, step: 0.5, format: { String(format: "%.1f in", $0) })
                    PillField(label: "Storm name", placeholder: "Storm name", text: $name)
                }
                if routes.isEmpty {
                    EmptyCard(icon: "point.topleft.down.to.point.bottomright.curvepath", title: "No saved routes yet",
                              message: "Save your routes in the route planner (Crew 1, Commercial...), then start a storm from them here.")
                } else {
                    CardGroup(title: "Routes (\(picked.count) of \(routes.count))",
                              footer: "Each route keeps its stop order. A property on two routes is done once, on the first.") {
                        ForEach(Array(routes.enumerated()), id: \.element.id) { i, route in
                            if i > 0 { RowDivider() }
                            routeRow(route)
                        }
                    }
                }
                extrasCard
                CardGroup(footer: dispatchNow
                          ? "Each crew's phone gets its route ready to start in Drive mode, with a notification. \(withoutCrew > 0 ? "Routes with no crew wait on the board until you pick one." : "")"
                          : "Routes wait on the live board until you send them.") {
                    Toggle(isOn: $dispatchNow) {
                        Text("Send routes to crews now").font(.headline)
                    }
                    .tint(tint)
                    .frame(minHeight: 44)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red).padding(.horizontal, 6) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .pinnedBottomBar {
            PrimaryActionButton(title: startTitle, icon: dispatchNow ? "paperplane.fill" : "snowflake") { start() }
                .disabled(stopCount == 0)
                .opacity(stopCount == 0 ? 0.4 : 1)
        }
        .background(PageBackdrop())
        .onAppear(perform: load)
    }

    private var startTitle: String {
        let r = drafts.count + (extras.subtracting(onRoutes).isEmpty ? 0 : 1)
        // One line on a phone: the hero above already shows the stop count and the chip the routes.
        return dispatchNow ? "Start and send \(r) route\(r == 1 ? "" : "s")" : "Start storm · \(stopCount) stop\(stopCount == 1 ? "" : "s")"
    }

    @ViewBuilder private var forecastCard: some View {
        if let f = forecast {
            CardGroup(title: "Forecast at dispatch", footer: "Saved on the storm as the forecast in effect. It cannot be edited.") {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(icon: "cloud.snow.fill", tint: .blue, size: 44)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(f.summary).font(.headline)
                        if let first = f.periods.first { Text("\(first.name): \(first.shortForecast)").font(.subheadline).foregroundStyle(.secondary) }
                        if let alert = f.alerts.first { Text(alert).font(.subheadline.weight(.semibold)).foregroundStyle(.orange).lineLimit(2) }
                        Text("\(f.source) · retrieved \(f.retrievedAt.formatted(date: .omitted, time: .shortened))\(f.place.map { " · \($0)" } ?? "")")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } else {
            CardGroup(title: "Forecast at dispatch",
                      footer: model.data.depot == nil ? "Set your yard location in the Storm planner to get the forecast." : "Without a forecast, the storm is saved without one.") {
                Text("No current forecast on this phone.").foregroundStyle(.secondary)
                if model.data.depot != nil {
                    SecondaryActionButton(title: loadingForecast ? "Loading..." : "Load the National Weather Service forecast", icon: "cloud.sun") {
                        guard !loadingForecast else { return }
                        loadingForecast = true
                        Task {
                            await model.refreshWeatherReport(wordWithAI: false)
                            if let f = model.forecast { inches = StormMode.prefillInches(forecast: f.snowfallInches, fallback: inches) }
                            loadingForecast = false
                        }
                    }
                }
            }
        }
    }

    private func routeRow(_ route: SavedRoute) -> some View {
        let on = picked.contains(route.id)
        let stops = model.data.sites(of: route).count
        let crew = crews[route.id] ?? route.crewMemberIDs
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                if let i = picked.firstIndex(of: route.id) { picked.remove(at: i) } else { picked.append(route.id) }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title).foregroundStyle(on ? tint : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(route.name).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                        Text("\(stops) stop\(stops == 1 ? "" : "s")" + (route.notes.isEmpty ? "" : " · \(route.notes)"))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
            if on {
                StormCrewMenu(crew: crew) { crews[route.id] = $0 }
                    .padding(.leading, 44)
            }
        }
    }

    @ViewBuilder private var extrasCard: some View {
        let others = otherSites
        if !others.isEmpty {
            CardGroup(title: extras.isEmpty ? "Extra stops" : "Extra stops (\(extras.count))",
                      footer: "Properties not on the picked routes. They go on an Extra stops route you can send from the board.") {
                Button { withAnimation { showExtras.toggle() } } label: {
                    HStack {
                        Text(showExtras ? "Hide properties" : "Add properties not on these routes").font(.headline).foregroundStyle(tint)
                        Spacer()
                        Image(systemName: showExtras ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showExtras {
                    ForEach(others) { site in
                        RowDivider()
                        let on = extras.contains(site.id)
                        Button {
                            if on { extras.remove(site.id) } else { extras.insert(site.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(on ? tint : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.customerName(for: site)).font(.headline).foregroundStyle(.primary)
                                    Text(site.address).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                            }
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let current = model.stormName
        name = model.data.stormRuns.contains { $0.stormName == current }
            ? StormNaming.uniqueName(base: current, existing: model.data.storms.map(\.name))
            : current
        inches = StormMode.prefillInches(forecast: model.forecast?.snowfallInches, fallback: model.data.profile.defaultTriggerInches)
        picked = routes.filter { $0.serviceFilter == .snow }.map(\.id)
        if picked.isEmpty { picked = routes.map(\.id) }
    }

    private func start() {
        if let p = model.startStormFromRoutes(name: name, inches: inches, routes: drafts, extraSiteIDs: Array(extras), dispatch: dispatchNow) {
            problem = p
            return
        }
        dismiss()
    }
}

// MARK: - Live board

struct StormBoardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var openRoute: StormRouteSheetID?
    @State private var showMap = false
    @State private var problem: String?
    @State private var billing: String?

    private var canEdit: Bool { model.data.can(.editJobs) }

    private var unsent: Int { (model.data.activeStormRun?.routes ?? []).filter { !$0.isDispatched && !$0.crewMemberIDs.isEmpty }.count }
    private var showsCrewMap: Bool {
        #if canImport(MapKit)
        return model.data.allows(.crewMap)
        #else
        return false
        #endif
    }

    /// The live board in the paywall's look, with the orange storm glow: Close and a Live tag, the storm as the label,
    /// "27 of 42 done" as the headline, three small numbers, a card per crew route, and the main action pinned below.
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                RoundIconButton(icon: "xmark", label: "Close") { dismiss() }
                Spacer()
                if model.data.activeStormRun != nil { StatusChip(text: "Live", tone: .live) }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 4)
            TimelineView(.periodic(from: Date(), by: 30)) { context in
                AppPage(clearTabBar: false, drawsBackdrop: false) {
                    if let run = model.data.activeStormRun {
                        content(run, now: context.date)
                    } else {
                        EmptyCard(icon: "snowflake", title: "No storm in progress", message: "Start a storm from Home or the Storm planner.")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .pinnedBottomBar(isPresented: (canEdit && unsent > 0) || showsCrewMap) {
            if canEdit && unsent > 0 {
                PrimaryActionButton(title: "Send \(unsent) route\(unsent == 1 ? "" : "s") to crews", icon: "paperplane.fill") {
                    let n = model.dispatchAllStormRoutes()
                    model.notice = n == 0 ? nil : "Sent \(n) route\(n == 1 ? "" : "s") to the crews."
                }
            }
            if showsCrewMap {
                SecondaryActionButton(title: "Open crew map", icon: "map") { showMap = true }
            }
        }
        .background(PageBackdrop(glow: .storm))
        .environment(\.pageGlow, .storm)
        .sheet(item: $openRoute) { StormRouteStopsSheet(routeID: $0.id) }
        .sheet(item: Binding(get: { billing.map { StormBatchOpenInvoice(number: $0) } }, set: { billing = $0?.number })) {
            StormBatchReviewSheet(stormName: $0.number)          // AgreementViews.swift: draft the whole storm, review, send all
        }
        #if canImport(MapKit)
        .sheet(isPresented: $showMap) { CrewMapView() }
        #endif
    }

    @ViewBuilder private func content(_ run: StormRun, now: Date) -> some View {
        let rows = StormBoard.rows(run: run, data: model.data, now: now)
        let totals = StormBoard.totals(rows)
        let finish = rows.compactMap(\.finishETA).max()
        let crewsOut = rows.filter { $0.route.isDispatched && !$0.isFinished }.count
        let label = "Storm \(run.stormName) · started \(run.startedAt.formatted(date: .omitted, time: .shortened))"
        HeroHeader(label: label, labelColor: Look.stormText, title: totals.text,
                   chip: finish.map { "On pace to finish by \($0.formatted(date: .omitted, time: .shortened))" } ?? "\(totals.remaining) left")
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(label). Storm progress, \(totals.text)")
        HStack(spacing: 10) {
            MiniStat(value: "\(crewsOut)", caption: crewsOut == 1 ? "crew out" : "crews out")
            MiniStat(value: "\(totals.remaining)", caption: "stops left")
            MiniStat(value: "\(totals.skipped)", caption: "skipped")
        }
        .fixedSize(horizontal: false, vertical: true)
        if let f = run.dispatchForecast {
            CheckRow(text: "Forecast at dispatch: \(f.summary). \(f.source), retrieved \(f.retrievedAt.formatted(date: .omitted, time: .shortened)).",
                     icon: "cloud.snow.fill", tint: Look.storm, font: .footnote)
                .padding(.horizontal, 4)
        }
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: rows.count == 1 ? "Crew" : "Crews").padding(.leading, 4)
            ForEach(rows) { row in
                routeCard(row, now: now)
            }
        }
        if model.data.allows(.stormBilling) && totals.done > 0 {
            SecondaryActionButton(title: "Bill this storm (\(totals.done) done)", icon: "doc.text.fill") { billing = run.stormName }
        }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        Text("Moves as crews check in and finish stops: about every 45 seconds while phones have the app open and a signal.")
            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
    }

    /// Orange while a route has no crew or is not sent, green when finished, the accent while it runs.
    private func routeTint(_ row: StormBoardRow) -> Color {
        if row.isFinished { return .green }
        if row.crewNames.isEmpty || !row.route.isDispatched { return Look.storm }
        return Theme.accent(model.data.profile.accentColor)
    }

    private func routeCard(_ row: StormBoardRow, now: Date) -> some View {
        let tint = routeTint(row)
        return Button { openRoute = StormRouteSheetID(id: row.route.id) } label: {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center, spacing: 12) {
                        InitialsBadge(name: row.crewNames.first ?? row.route.name, tint: tint, size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.route.name).font(.headline).foregroundStyle(.primary)
                            Text(row.crewNames.isEmpty ? "No crew picked" : row.crewNames.joined(separator: ", "))
                                .font(.subheadline).foregroundStyle(row.crewNames.isEmpty ? Look.stormText : Color.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        statusPill(row)
                    }
                    PillProgress(value: Double(row.done + row.skipped) / Double(max(row.total, 1)), tint: tint)
                    Text("\(row.progressText)" + (row.skipped > 0 ? " · \(row.skipped) skipped" : "") + " · \(row.remaining) left")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).monospacedDigit()
                    if let current = row.current { currentLine(current, now: now) }
                    HStack {
                        Text(StormBoard.updatedText(row.lastUpdate, now: now)).font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        if let eta = row.finishETA {
                            Text("Done about \(eta.formatted(date: .omitted, time: .shortened))").font(.footnote.weight(.semibold)).foregroundStyle(.primary)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows the route's stops")
    }

    @ViewBuilder private func statusPill(_ row: StormBoardRow) -> some View {
        if row.isFinished { StatusChip(text: "Finished", tone: .good) }
        else if !row.route.isDispatched { StatusChip(text: "Not sent", tone: .storm) }
        else { StatusChip(text: "Sent", tone: .accent) }
    }

    @ViewBuilder private func currentLine(_ stop: StormBoardStop, now: Date) -> some View {
        switch stop.state {
        case .working(let by, let since):
            Label("At \(stop.title): \(by), \(max(1, Int(now.timeIntervalSince(since) / 60))) min", systemImage: "location.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Look.good).lineLimit(2)
        default:
            Label("Next: \(stop.title)", systemImage: "arrow.right.circle").font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
        }
    }
}

struct StormRouteSheetID: Identifiable, Equatable {
    let id: UUID
}

// MARK: - A route's stops

struct StormRouteStopsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let routeID: UUID

    @State private var problem: String?
    @State private var drive: DriveRequest?
    @State private var confirmReplace = false

    private var canEdit: Bool { model.data.can(.editJobs) }
    private var canDrive: Bool { model.data.can(.editJobs) || model.data.can(.logVisits) }
    private var tint: Color { Theme.accent(model.data.profile.accentColor) }

    var body: some View {
        VStack(spacing: 0) {
            if let run = model.data.activeStormRun, let row = StormBoard.rows(run: run, data: model.data, now: Date()).first(where: { $0.route.id == routeID }) {
                header(row)
                list(row)
            } else {
                HStack {
                    Text("Route").font(.title3.weight(.medium))
                    Spacer()
                    CircleButton(icon: "xmark", label: "Close") { dismiss() }
                }
                .padding(18)
                EmptyCard(icon: "snowflake", title: "No longer on the storm", message: "This route is not part of a storm in progress.").padding(16)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PageBackdrop(glow: .storm))
        .environment(\.pageGlow, .storm)
        .driveModeCover(item: $drive, onDismiss: { model.pickUpStormRouteChanges() })   // DriveModeView.swift
        .confirmationDialog("Replace the route in progress?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Drive this route instead", role: .destructive) { drive = model.prepareStormRouteDrive(routeID) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Another route is running on this phone. Its record is kept.")
        }
    }

    private func header(_ row: StormBoardRow) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.route.name).font(.title3.weight(.medium))
                    Text("\(row.progressText) · \(row.remaining) left").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            if canEdit {
                StormCrewMenu(crew: row.route.crewMemberIDs) { problem = model.setStormRouteCrew(routeID, crew: $0) }
                if !row.route.isDispatched && !row.route.crewMemberIDs.isEmpty {
                    PrimaryActionButton(title: "Send to crew", icon: "paperplane.fill") { problem = model.dispatchStormRoute(routeID) }
                }
            }
            if canDrive && row.remaining > 0 {
                SecondaryActionButton(title: model.savedStormRouteRun(routeID) == nil ? "Drive this route" : "Resume this route", icon: "steeringwheel") {
                    if model.stormRouteReplacesAnotherRun(routeID) { confirmReplace = true } else { drive = model.prepareStormRouteDrive(routeID) }
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8)
    }

    private func list(_ row: StormBoardRow) -> some View {
        let remaining = row.stops.filter { $0.state == .remaining }
        let working = row.stops.filter { if case .working = $0.state { return true } else { return false } }
        let closed = row.stops.filter(\.state.isClosed)
        return List {
            if !working.isEmpty {
                Section("Being worked on") {
                    ForEach(working) { stop in workingRow(stop) }
                }
            }
            Section {
                ForEach(Array(remaining.enumerated()), id: \.element.id) { i, stop in
                    remainingRow(stop, number: i + 1, first: i == 0, remaining: remaining)
                }
                .onMove(perform: canEdit ? mover(remaining) : nil)
            } header: {
                Text("Still to do (\(remaining.count))")
            } footer: {
                if canEdit && remaining.count > 1 {
                    Text("Drag to change the order, or tap Next. The crew's phone picks up the new order at its next sync.")
                }
            }
            if !closed.isEmpty {
                Section("Done and skipped (\(closed.count))") {
                    ForEach(closed) { stop in closedRow(stop) }
                }
            }
        }
        #if os(iOS)
        .environment(\.editMode, .constant(canEdit && remaining.count > 1 ? .active : .inactive))
        #endif
        .scrollContentBackground(.hidden)
    }

    private func remainingRow(_ stop: StormBoardStop, number: Int, first: Bool, remaining: [StormBoardStop]) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").font(.headline.monospacedDigit()).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(tint, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.title).font(.headline).lineLimit(1)
                Text(RouteText.addressLines(stop.address).street).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if canEdit && !first {
                Button {
                    var ids = remaining.map(\.siteID)
                    ids.removeAll { $0 == stop.siteID }
                    ids.insert(stop.siteID, at: 0)
                    problem = model.reorderStormRoute(routeID, remaining: ids)
                } label: {
                    Label("Next", systemImage: "arrow.up.to.line").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).frame(minHeight: 44).background(Look.pill, in: Capsule())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Do \(stop.title) next")
            }
        }
        .frame(minHeight: 56)
    }

    private func workingRow(_ stop: StormBoardStop) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "location.fill").font(.title3).foregroundStyle(.green).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(stop.title).font(.headline).lineLimit(1)
                if case .working(let by, let since) = stop.state {
                    Text("\(by) since \(since.formatted(date: .omitted, time: .shortened))").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if canEdit {
                Button("Release") { model.releaseStormStop(siteID: stop.siteID) }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).frame(minHeight: 44).background(Look.pill, in: Capsule())
                    .buttonStyle(.borderless)
                    .accessibilityHint("Frees the stop so another driver can take it")
            }
        }
        .frame(minHeight: 56)
    }

    private func closedRow(_ stop: StormBoardStop) -> some View {
        HStack(spacing: 12) {
            switch stop.state {
            case .done(let by, let at):
                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.title).font(.headline).lineLimit(1)
                    Text([by, at.map { $0.formatted(date: .omitted, time: .shortened) }].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            case .skipped(let reason, _):
                Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(.orange).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.title).font(.headline).lineLimit(1)
                    Text(reason).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
            default:
                Text(stop.title).font(.headline)
            }
            Spacer()
        }
        .frame(minHeight: 52)
    }

    private func mover(_ remaining: [StormBoardStop]) -> (IndexSet, Int) -> Void {
        { from, to in
            var ids = remaining.map(\.siteID)
            ids.move(fromOffsets: from, toOffset: to)
            problem = model.reorderStormRoute(routeID, remaining: ids)
        }
    }
}

// MARK: - The crew's storm route

/// On a crew phone: the storm route sent to them, ready to start in Drive mode.
struct StormCrewRouteCard: View {
    @Environment(AppModel.self) private var model
    let run: StormRun
    let route: StormRoutePlan
    let onDrive: (DriveRequest) -> Void
    @State private var confirmReplace = false

    var body: some View {
        let row = StormBoard.rows(run: run, data: model.data, now: Date()).first { $0.route.id == route.id }
        let resuming = model.savedStormRouteRun(route.id) != nil
        CardGroup(title: "Your storm route") {
            HStack(spacing: 12) {
                IconTile(icon: "steeringwheel", tint: .blue, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(route.name).font(.title2.weight(.semibold))
                    Text(row.map { "\($0.total) stops · \($0.done) done · \($0.remaining) left" } ?? "\(route.siteIDs.count) stops")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if let at = route.dispatchedAt {
                Text("Sent \(at.formatted(date: .omitted, time: .shortened))\(route.dispatchedBy.map { " by \($0)" } ?? ""). Stops another driver checks in at show as taken.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if (row?.remaining ?? 1) > 0 {
                PrimaryActionButton(title: resuming ? "Resume route" : "Start route", icon: "play.fill") {
                    if model.stormRouteReplacesAnotherRun(route.id) { confirmReplace = true } else { start() }
                }
            } else {
                Label("Every stop is done", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            }
            if model.data.teamSync?.serverLevel ?? 0 >= TeamSync.stormDispatchLevel {
                Text("While you are clocked in or on a route, the office sees where your truck is, only while this app is open.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Replace the route in progress?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Start the storm route", role: .destructive) { start() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Another route is running on this phone. Its record is kept.")
        }
    }

    private func start() {
        if let request = model.prepareStormRouteDrive(route.id) { onDrive(request) }
    }
}
#endif
