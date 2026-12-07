#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Saved routes (RidgelineCore/SavedRoutes.swift): named routes like "Crew 1" or "Commercial Snow Route". The route planner
// lists them, saves the day's stops as one, and opens each to edit its stops (add, remove, drag, Optimize), rename,
// duplicate, assign crew, delete and Start route (Drive mode, DriveModeView.swift). The assistant's build_route preview
// card is here too, and the "Your routes" card crew members see on Home.

extension AppModel {
    /// Orders a saved route's stops with the same drive times as the planner's Optimize (Apple Maps or the routing server
    /// when available, otherwise the offline estimate). Returns a problem to show, or nil.
    func optimizeSavedRoute(_ id: UUID) async -> String? {
        await fillMissingLocations()
        guard let route = data.savedRoutes.first(where: { $0.id == id }) else { return SavedRouteError.notFound.message }
        let stops = data.routeStops(forSites: route.siteIDs)
        guard let first = stops.first else { return "None of these stops has a map location yet. Check the addresses in Clients." }
        let start = data.routeStartCoordinate ?? first.coordinate
        var points = [start] + stops.map(\.coordinate)
        if let end = data.routeFinishCoordinate(start: start), end != start { points.append(end) }
        let provider = await routePlanner().planner.driveTimes(for: points)
        return edit { try $0.optimizeSavedRoute(id: id, provider: provider, now: Date()) }
    }
}

enum SavedRouteText {
    /// "14 stops · Dana Reyes · Last run Dec 3"
    static func detail(_ route: SavedRoute, _ d: AppData) -> String {
        let count = d.sites(of: route).count
        var parts = ["\(count) stop\(count == 1 ? "" : "s")"]
        let crew = d.crewNames(of: route)
        parts.append(crew.isEmpty ? "No crew" : crew)
        parts.append(route.lastRunAt.map { "Last run \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "Never run")
        return parts.joined(separator: " \u{00B7} ")
    }

    static func icon(_ filter: RouteServiceFilter) -> String {
        switch filter {
        case .snow: return "snowflake"
        case .landscaping: return "leaf.fill"
        case .any: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        }
    }
}

extension PendingAction {
    /// Assistant cards with Save, Edit and Start instead of Send.
    var isRouteAction: Bool {
        switch kind {
        case .saveRoutes, .startRoute: return true
        default: return false
        }
    }
}

/// A sheet in the app's style: a title, a close button, then the content.
private struct RouteSheetScaffold<Content: View>: View {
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

// MARK: - In the planner

/// Two small buttons under the planner's day: the saved routes, and Save as route for the day's stops.
struct SavedRoutesBar: View {
    @Environment(AppModel.self) private var model
    /// The day's client stops, in order, that Save as route would keep.
    let currentSiteIDs: [UUID]
    let onOpenList: () -> Void
    let onSaveCurrent: () -> Void

    var body: some View {
        let d = model.data
        let tint = Theme.accent(d.profile.accentColor)
        let count = d.visibleSavedRoutes.count
        if count > 0 || d.canEditSavedRoutes {
            HStack(spacing: 10) {
                Button(action: onOpenList) {
                    Label(count == 0 ? "Saved routes" : "Saved routes (\(count))", systemImage: "bookmark.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(tint).lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(tint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                if d.canEditSavedRoutes && !currentSiteIDs.isEmpty {
                    Button(action: onSaveCurrent) {
                        Label("Save as route", systemImage: "square.and.arrow.down")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(Look.card, in: Capsule())
                            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// The saved routes, and each one's page when tapped. `openID` opens one route straight away.
struct SavedRoutesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var openID: UUID? = nil
    @State private var path: [UUID] = []
    @State private var creating = false
    @State private var loaded = false

    var body: some View {
        NavigationStack(path: $path) {
            list
                .navigationDestination(for: UUID.self) { id in
                    SavedRouteDetailView(routeID: id)
                }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let openID { path = [openID] }
        }
        .sheet(isPresented: $creating) {
            SaveRouteSheet(siteIDs: []) { id in path = [id] }
        }
    }

    private var list: some View {
        let d = model.data
        let routes = d.visibleSavedRoutes
        return VStack(spacing: 0) {
            HStack {
                Text("Saved routes").font(.title3.weight(.semibold))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                if routes.isEmpty {
                    EmptyCard(icon: "bookmark", title: "No saved routes yet",
                              message: d.canEditSavedRoutes ? "Save a route like Crew 1 or Commercial Snow Route and start it any day. Or ask the assistant: build a snow route named Crew 1 for all my clients."
                                                            : "Routes assigned to you show here.")
                } else {
                    CardGroup {
                        ForEach(Array(routes.enumerated()), id: \.element.id) { i, r in
                            if i > 0 { RowDivider() }
                            NavigationLink(value: r.id) {
                                CardLinkRow(icon: SavedRouteText.icon(r.serviceFilter), tint: Theme.accent(d.profile.accentColor),
                                            title: r.name, detail: SavedRouteText.detail(r, d))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if d.canEditSavedRoutes {
                    SecondaryActionButton(title: "New route", icon: "plus") { creating = true }
                }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .hideNavBar()
    }
}

/// Save as route: a name ("Crew 1", "Commercial Snow Route"), the kind of work, and who drives it.
struct SaveRouteSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let siteIDs: [UUID]
    var onSaved: ((UUID) -> Void)? = nil
    /// Day stops that are one-off addresses, not client properties: they cannot be kept on a saved route.
    var leftOut: Int = 0

    @State private var name = ""
    @State private var service: RouteServiceFilter = .any
    @State private var crew: [UUID] = []
    @State private var problem: String?

    var body: some View {
        RouteSheetScaffold(title: "Save as route") {
            PillField(label: "Route name", required: true, placeholder: "Crew 1 or Commercial Snow Route", text: $name)
            VStack(alignment: .leading, spacing: 10) {
                Text("Work").font(.title3.weight(.medium))
                PillChoice(options: RouteServiceFilter.allCases.map { (value: $0, title: $0 == .any ? "Any" : $0.title, icon: nil as String?) }, selection: $service)
            }
            CrewPickerCard(selected: $crew)
            CardGroup(footer: leftOut > 0 ? "\(leftOut) one-off stop\(leftOut == 1 ? " is" : "s are") not a client property, so \(leftOut == 1 ? "it stays" : "they stay") on this day only." : nil) {
                FactRow(label: "Stops", value: siteIDs.isEmpty ? "Add them next" : "\(siteIDs.count)")
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.orange) }
            PrimaryActionButton(title: "Save route", icon: "checkmark") { save() }
        }
    }

    private func save() {
        problem = nil
        var savedID: UUID?
        if let p = model.edit({ savedID = try $0.addSavedRoute(name: name, siteIDs: siteIDs, serviceFilter: service, crewMemberIDs: crew, now: Date()).id }) {
            problem = p
            return
        }
        dismiss()
        if let savedID { onSaved?(savedID) }
    }
}

/// Team members to tick, for who drives a route.
struct CrewPickerCard: View {
    @Environment(AppModel.self) private var model
    @Binding var selected: [UUID]

    var body: some View {
        let d = model.data
        let people = d.team.filter { $0.status != .disabled }
        let tint = Theme.accent(d.profile.accentColor)
        CardGroup(title: "Crew", footer: people.isEmpty ? "Add people in Team to assign the route to them. Crew members see their routes on Home." : nil) {
            if people.isEmpty {
                Text("No team members yet").foregroundStyle(.secondary)
            }
            ForEach(Array(people.enumerated()), id: \.element.id) { i, m in
                if i > 0 { RowDivider() }
                let on = selected.contains(m.id)
                Button {
                    if on { selected.removeAll { $0 == m.id } } else { selected.append(m.id) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                            Text(m.role.title).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? tint : Color.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - One route

struct SavedRouteDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let routeID: UUID

    @State private var working = false
    @State private var note: String?
    @State private var drive: DriveRequest?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var confirmReplaceRun = false
    @State private var addingStops = false
    @State private var pickingCrew = false
    @State private var editingNotes = false
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    private var d: AppData { model.data }
    private var route: SavedRoute? { d.savedRoutes.first { $0.id == routeID } }
    private var tint: Color { Theme.accent(d.profile.accentColor) }

    var body: some View {
        Group {
            if let route { content(route) } else {
                AppPage(clearTabBar: false) {
                    EmptyCard(icon: "bookmark.slash", title: "Route deleted", message: "This route is no longer saved.")
                }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .circleBack()
        .toolbar {
            if route != nil && d.canEditSavedRoutes {
                ToolbarItem(placement: .primaryAction) { moreMenu }
            }
        }
        .driveModeCover(item: $drive)   // DriveModeView.swift
        .alert("Rename route", isPresented: $renaming) {
            TextField("Crew 1", text: $newName)
            Button("Save") { note = model.edit { try $0.renameSavedRoute(id: routeID, to: newName, now: Date()) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this route?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete route", role: .destructive) {
                if model.edit({ try $0.deleteSavedRoute(id: routeID) }) == nil { dismiss() }
            }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("The clients and their jobs stay. Only the saved route goes.")
        }
        .confirmationDialog("A route is in progress", isPresented: $confirmReplaceRun, titleVisibility: .visible) {
            Button("Start \(route?.name ?? "this route") instead") { beginDrive() }
            Button("Keep the other route", role: .cancel) {}
        } message: {
            Text("Starting this route stops the one in progress. Visits already logged stay in the log.")
        }
        .sheet(isPresented: $addingStops) { AddRouteStopsSheet(routeID: routeID) }
        .sheet(isPresented: $pickingCrew) { RouteCrewSheet(routeID: routeID) }
        .sheet(isPresented: $editingNotes) { RouteDetailsSheet(routeID: routeID) }
    }

    private var moreMenu: some View {
        Menu {
            Button { newName = route?.name ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
            Button { duplicate() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
            Button { pickingCrew = true } label: { Label("Assign crew", systemImage: "person.2.fill") }
            Button { editingNotes = true } label: { Label("Work and notes", systemImage: "note.text") }
            Divider()
            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete route", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: 40, height: 40).background(Look.card, in: Circle())
                .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
        }
        .accessibilityLabel("More")
    }

    private func content(_ route: SavedRoute) -> some View {
        let sites = d.sites(of: route)
        let canEdit = d.canEditSavedRoutes
        let driveTime = d.estimatedDriveSeconds(sites.map(\.id), provider: HaversineDriveTime())
        let unmapped = sites.filter { $0.latitude == nil || $0.longitude == nil }.count
        // The same stop IDs as the route list and Drive mode (RidgelineCore/RouteStopCodes.swift).
        let codes = d.routeStopCodes(sites.map { RouteStopKey(id: $0.id, siteID: $0.id, customerID: $0.customerID) })
        return List {
            VStack(alignment: .leading, spacing: 6) {
                Text(route.name).font(.largeTitle.bold()).lineLimit(2)
                Text(SavedRouteText.detail(route, d)).font(.subheadline).foregroundStyle(.secondary)
                if let driveTime, !sites.isEmpty {
                    Label("About \(RouteText.duration(driveTime)) of driving", systemImage: "car.fill").font(.subheadline).foregroundStyle(.secondary)
                }
                if !route.notes.isEmpty { Text(route.notes).font(.callout).padding(.top, 2) }
            }
            .routeRow()
            if d.canStart(route) {
                PrimaryActionButton(title: "Start route", icon: "location.fill") { start(route) }
                    .disabled(sites.count == unmapped)
                    .opacity(sites.count == unmapped ? 0.45 : 1)
                    .routeRow()
            }
            if canEdit {
                HStack(spacing: 10) {
                    chip(working ? "Optimizing..." : "Optimize", icon: "arrow.triangle.2.circlepath") { optimize() }
                        .disabled(working || sites.count < 2)
                    chip("Add stops", icon: "plus") { addingStops = true }
                    #if os(iOS)
                    if sites.count > 1 {
                        chip(editMode == .active ? "Done" : "Reorder", icon: editMode == .active ? "checkmark" : "arrow.up.arrow.down") {
                            withAnimation { editMode = editMode == .active ? .inactive : .active }
                        }
                    }
                    #endif
                    Spacer(minLength: 0)
                }
                .routeRow()
            }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).routeRow() }
            if unmapped > 0 {
                Label("\(unmapped) stop\(unmapped == 1 ? " has" : "s have") no map location yet, so Optimize and Start skip \(unmapped == 1 ? "it" : "them"). Check the address in Clients.",
                      systemImage: "mappin.slash").font(.footnote).foregroundStyle(.orange).routeRow()
            }
            Text("Stops").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8).routeRow()
            if sites.isEmpty {
                Text(canEdit ? "No stops yet. Tap Add stops to pick clients." : "No stops yet.").font(.callout).foregroundStyle(.secondary).routeRow()
            }
            ForEach(Array(sites.enumerated()), id: \.element.id) { i, site in
                stopRow(i, site, code: codes[site.id]).routeRow(Look.card)
            }
            .onMove { from, to in
                guard canEdit else { return }
                var ids = sites.map(\.id)
                ids.move(fromOffsets: from, toOffset: to)
                note = model.edit { try $0.setSavedRouteStops(id: routeID, siteIDs: ids, now: Date()) }
            }
            .onDelete { offsets in
                guard canEdit else { return }
                var ids = sites.map(\.id)
                ids.remove(atOffsets: offsets)
                note = model.edit { try $0.setSavedRouteStops(id: routeID, siteIDs: ids, now: Date()) }
            }
            .deleteDisabled(!canEdit)
            .moveDisabled(!canEdit)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        #if os(iOS)
        .environment(\.editMode, $editMode)
        #endif
    }

    private func stopRow(_ i: Int, _ site: Site, code: String?) -> some View {
        let who = d.customers.first { $0.id == site.customerID }?.name ?? ""
        let lines = RouteText.addressLines(site.address)
        return HStack(spacing: 12) {
            Text("\(i + 1)").font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(tint)
                .frame(minWidth: 30, minHeight: 30)
                .background(tint.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(who.isEmpty ? lines.street : who).font(.body.weight(.medium)).lineLimit(1)
                Text(who.isEmpty ? lines.rest : site.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if site.latitude == nil || site.longitude == nil {
                Image(systemName: "mappin.slash").foregroundStyle(.orange).accessibilityLabel("No map location")
            }
            if let code {
                Text(code).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Look.pill, in: Capsule())
                    .accessibilityLabel("Stop ID \(code)")
            }
        }
        .padding(.vertical, 4)
    }

    private func chip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Look.card, in: Capsule())
                .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
        }
        .buttonStyle(.borderless)
    }

    private func optimize() {
        guard !working else { return }
        working = true
        note = nil
        Task {
            note = await model.optimizeSavedRoute(routeID) ?? "Stops put in the quickest driving order."
            working = false
        }
    }

    private func duplicate() {
        var made: SavedRoute?
        if let p = model.edit({ made = try $0.duplicateSavedRoute(id: routeID, now: Date()) }) { note = p; return }
        if let made { note = "Made \(made.name). Find it in Saved routes." }
    }

    private func start(_ route: SavedRoute) {
        if let run = RouteRunStore.load(), !run.isEnded, run.savedRouteID != route.id { confirmReplaceRun = true } else { beginDrive() }
    }

    private func beginDrive() {
        drive = DriveRequest(day: Date(), savedRouteID: routeID)
    }
}

private extension View {
    func routeRow(_ background: Color = .clear) -> some View {
        self.listRowBackground(background)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
    }
}

/// Pick clients to add to a route.
private struct AddRouteStopsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let routeID: UUID
    @State private var search = ""
    @State private var picked: [UUID] = []

    var body: some View {
        let d = model.data
        let tint = Theme.accent(d.profile.accentColor)
        let on = Set(d.savedRoutes.first { $0.id == routeID }?.siteIDs ?? [])
        let names = Dictionary(d.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let q = search.trimmingCharacters(in: .whitespaces)
        let choices = d.sites.filter { s in
            !on.contains(s.id) && (q.isEmpty || s.address.localizedCaseInsensitiveContains(q) || (names[s.customerID] ?? "").localizedCaseInsensitiveContains(q))
        }
        .sorted { (names[$0.customerID] ?? "").localizedStandardCompare(names[$1.customerID] ?? "") == .orderedAscending }
        RouteSheetScaffold(title: "Add stops") {
            SearchField(prompt: "Find a client or address", text: $search)
            if choices.isEmpty {
                EmptyCard(icon: "person.crop.circle.badge.questionmark", title: "No clients to add", message: q.isEmpty ? "Every client is already on this route." : "No client matches.")
            } else {
                CardGroup {
                    ForEach(Array(choices.prefix(80).enumerated()), id: \.element.id) { i, s in
                        if i > 0 { RowDivider() }
                        let chosen = picked.contains(s.id)
                        Button {
                            if chosen { picked.removeAll { $0 == s.id } } else { picked.append(s.id) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(names[s.customerID] ?? s.address).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                    Text(s.address).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(chosen ? tint : Color.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            PrimaryActionButton(title: picked.isEmpty ? "Add stops" : "Add \(picked.count) stop\(picked.count == 1 ? "" : "s")", icon: "plus") {
                guard let route = model.data.savedRoutes.first(where: { $0.id == routeID }), !picked.isEmpty else { dismiss(); return }
                _ = model.edit { try $0.setSavedRouteStops(id: routeID, siteIDs: route.siteIDs + picked, now: Date()) }
                dismiss()
            }
        }
    }
}

private struct RouteCrewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let routeID: UUID
    @State private var crew: [UUID] = []
    @State private var loaded = false

    var body: some View {
        RouteSheetScaffold(title: "Assign crew") {
            CrewPickerCard(selected: $crew)
            PrimaryActionButton(title: "Save", icon: "checkmark") {
                _ = model.edit { try $0.setSavedRouteCrew(id: routeID, memberIDs: crew, now: Date()) }
                dismiss()
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            crew = model.data.savedRoutes.first { $0.id == routeID }?.crewMemberIDs ?? []
        }
    }
}

private struct RouteDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let routeID: UUID
    @State private var service: RouteServiceFilter = .any
    @State private var notes = ""
    @State private var loaded = false

    var body: some View {
        RouteSheetScaffold(title: "Work and notes") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Work").font(.title3.weight(.medium))
                PillChoice(options: RouteServiceFilter.allCases.map { (value: $0, title: $0 == .any ? "Any" : $0.title, icon: nil as String?) }, selection: $service)
            }
            PillNotes(label: "Notes for the crew", placeholder: "Start with the hospital lot", text: $notes)
            PrimaryActionButton(title: "Save", icon: "checkmark") {
                _ = model.edit { try $0.setSavedRouteDetails(id: routeID, serviceFilter: service, notes: notes, now: Date()) }
                dismiss()
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let r = model.data.savedRoutes.first(where: { $0.id == routeID }) {
                service = r.serviceFilter
                notes = r.notes
            }
        }
    }
}

// MARK: - Home: the routes assigned to a crew member

struct AssignedRoutesCard: View {
    @Environment(AppModel.self) private var model
    @State private var drive: DriveRequest?
    @State private var open: UUID?

    var body: some View {
        let d = model.data
        let routes = d.savedRoutesAssignedToMe
        if !routes.isEmpty {
            CardGroup(title: "Your routes") {
                ForEach(Array(routes.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { RowDivider() }
                    HStack(spacing: 12) {
                        Button { open = r.id } label: {
                            HStack(spacing: 12) {
                                IconTile(icon: SavedRouteText.icon(r.serviceFilter), tint: Theme.accent(d.profile.accentColor), size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name).font(.title3.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                    Text(SavedRouteText.detail(r, d)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if d.canStart(r) {
                            Button("Start") { drive = DriveRequest(day: Date(), savedRouteID: r.id) }
                                .font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            .driveModeCover(item: $drive)
            .sheet(isPresented: Binding(get: { open != nil }, set: { if !$0 { open = nil } })) {
                if let id = open { SavedRoutesSheet(openID: id) }
            }
        }
    }
}

// MARK: - The assistant's preview card

/// The routes the assistant built (Save, Edit, Cancel), or a saved route to drive (Start, Cancel). Nothing happens
/// until the person taps.
struct RoutePendingCard: View {
    @Environment(AppModel.self) private var model
    let action: PendingAction
    @State private var working = false
    @State private var editing: EditTarget?
    @State private var drive: DriveRequest?

    struct EditTarget: Identifiable { let id = UUID(); let routeID: UUID? }

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        VStack(alignment: .leading, spacing: 10) {
            switch action.kind {
            case .saveRoutes(let drafts):
                ForEach(Array(drafts.enumerated()), id: \.offset) { _, draft in preview(draft, tint: tint) }
                HStack {
                    Button { save(drafts, thenEdit: false) } label: { Label(working ? "Saving..." : "Save", systemImage: "bookmark.fill") }
                        .buttonStyle(.borderedProminent).disabled(working)
                    Button("Edit") { save(drafts, thenEdit: true) }.buttonStyle(.bordered).disabled(working)
                    Button("Cancel") { model.cancelPending(action) }.buttonStyle(.bordered).disabled(working)
                }
            case .startRoute(let id, _):
                Text(action.title).font(.headline)
                Text(action.detail).font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button {
                        working = true
                        Task {
                            await model.confirmPending(action)
                            drive = DriveRequest(day: Date(), savedRouteID: id)
                        }
                    } label: { Label("Start", systemImage: "location.fill") }
                    .buttonStyle(.borderedProminent).disabled(working)
                    Button("Cancel") { model.cancelPending(action) }.buttonStyle(.bordered).disabled(working)
                }
            default:
                EmptyView()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.page, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .driveModeCover(item: $drive)
        .sheet(item: $editing) { target in SavedRoutesSheet(openID: target.routeID) }
    }

    private func preview(_ draft: SavedRouteDraft, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                IconTile(icon: SavedRouteText.icon(draft.serviceFilter), tint: tint, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(draft.name).font(.headline)
                    Text(draftLine(draft)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(draft.previewStops.enumerated()), id: \.offset) { i, stop in
                HStack(spacing: 8) {
                    Text("\(i + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(tint).frame(width: 18)
                    Text(stop).font(.footnote).lineLimit(1)
                }
            }
            if draft.stopCount > draft.previewStops.count {
                Text("and \(draft.stopCount - draft.previewStops.count) more").font(.footnote).foregroundStyle(.secondary).padding(.leading, 26)
            }
            if draft.unlocatedCount > 0 {
                Label("\(draft.unlocatedCount) without a map location yet", systemImage: "mappin.slash").font(.caption).foregroundStyle(.orange)
            }
            if draft.replacesID != nil {
                Label("Replaces the saved route with this name", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func draftLine(_ d: SavedRouteDraft) -> String {
        var parts = ["\(d.stopCount) stop\(d.stopCount == 1 ? "" : "s")"]
        if let t = d.estimatedDriveSeconds { parts.append("about \(RouteText.duration(t)) driving") }
        let crew = model.data.team.filter { d.crewMemberIDs.contains($0.id) }.map(\.name).joined(separator: ", ")
        if !crew.isEmpty { parts.append(crew) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func save(_ drafts: [SavedRouteDraft], thenEdit: Bool) {
        working = true
        Task {
            await model.confirmPending(action)
            working = false
            guard thenEdit else { return }
            let saved = drafts.compactMap { model.data.savedRoute(named: $0.name)?.id }
            if !saved.isEmpty { editing = EditTarget(routeID: saved.count == 1 ? saved[0] : nil) }
        }
    }
}

// MARK: - Screenshots

extension ScreenshotMode {
    /// Three saved routes for the Saved routes picture: the morning's homes for Dana, the businesses, and a lawn route.
    static func addSavedRouteSamples(_ d: inout AppData) {
        let dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date())
        let sam = TeamMember(name: "Sam Ortiz", role: .crewLead, status: .active, createdAt: Date(), joinedAt: Date())
        d.team += [dana, sam]
        let now = Date()
        let homes = d.sites.filter { s in !SiteTraits.isCommercial(d.customers.first { $0.id == s.customerID } ?? Customer(name: "")) }
        let businesses = d.sites.filter { s in SiteTraits.isCommercial(d.customers.first { $0.id == s.customerID } ?? Customer(name: "")) }
        if let r = try? d.addSavedRoute(name: "Crew 1", siteIDs: homes.map(\.id), serviceFilter: .snow, crewMemberIDs: [dana.id],
                                        notes: "Driveways first, then walks.", now: now) {
            try? d.optimizeSavedRoute(id: r.id, provider: HaversineDriveTime(), now: now)
            d.markSavedRouteRun(id: r.id, at: now.addingTimeInterval(-86_400))
        }
        if let r = try? d.addSavedRoute(name: "Commercial Snow Route", siteIDs: businesses.map(\.id), serviceFilter: .snow,
                                        crewMemberIDs: [sam.id], now: now) {
            d.markSavedRouteRun(id: r.id, at: now.addingTimeInterval(-3 * 86_400))
        }
        _ = try? d.addSavedRoute(name: "Tuesday Lawns", siteIDs: Array(homes.prefix(6).map(\.id)), serviceFilter: .landscaping, now: now)
    }

    /// The assistant picture: "build a snow route named Crew 1 for all my clients", answered with the real preview card.
    @MainActor static func addAssistantRouteSample(_ model: AppModel) {
        var copy = model.data
        let outcome = AssistantTools.execute(ToolCall(id: "shot", name: "build_route",
                                                      input: .object(["name": .string("Crew 1"), "service_type": .string("snow")])),
                                             data: &copy, now: Date())
        model.screenshotAssistantReady = true
        var answer = AssistantLine(kind: .assistant, text: "Here is Crew 1 with all your snow clients, in the quickest driving order. Tap Save to keep it, or Edit to change the stops first.")
        if case .needsConfirmation(let action, _) = outcome { answer.pending = [action] }
        model.assistantLines = [AssistantLine(kind: .user, text: "Build a snow route named Crew 1 for all my clients"), answer]
    }
}
#endif
