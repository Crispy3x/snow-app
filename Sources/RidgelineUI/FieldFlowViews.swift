#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Field flow screens (Ridgeline Ops Pro phase 2), built for gloves, night and one hand: rows and buttons at least 56 pt,
// big plus and minus buttons, one-tap amounts, and everything already filled in so Done on the stop card is enough.
// The rules are in RidgelineCore/FieldVisit.swift; the stop card itself is in DriveModeView.swift.

/// A number with large minus and plus buttons, the value big in the middle.
struct FieldBigStepper: View {
    let title: String
    @Binding var value: Double
    let step: Double
    var range: ClosedRange<Double> = 0...1_000_000
    let format: (Double) -> String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            stepButton("minus", label: "Less \(title)") { change(-step) }
            VStack(spacing: 2) {
                Text(format(value)).font(.system(size: 30, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            stepButton("plus", label: "More \(title)") { change(step) }
        }
    }

    private func change(_ by: Double) {
        let next = ((value + by) * 100).rounded() / 100
        value = min(max(next, range.lowerBound), range.upperBound)
    }

    private func stepButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 24, weight: .bold)).foregroundStyle(Color.white)
                .frame(width: 64, height: 64)
                .background(tint, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// One-tap amounts in a row of capsules, the chosen one filled.
struct FieldPresetChips: View {
    let values: [Double]
    let selected: Double?
    let format: (Double) -> String
    let tint: Color
    let pick: (Double) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(values, id: \.self) { v in
                    let on = selected.map { abs($0 - v) < 0.001 } ?? false
                    Button { pick(v) } label: {
                        Text(format(v)).font(.headline).monospacedDigit()
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .padding(.horizontal, 16).frame(minHeight: 50)
                            .background(on ? AnyShapeStyle(tint) : AnyShapeStyle(Look.pill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
    }
}

/// A big row with a check circle: tap anywhere to turn it on or off.
struct FieldCheckRow: View {
    let title: String
    var detail: String? = nil
    let on: Bool
    let tint: Color
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 14) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 30))
                    .foregroundStyle(on ? tint : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title3.weight(.medium)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

#if canImport(MapKit) && canImport(CoreLocation)

/// Everything about the stop in one sheet: before and after photos, the property's services (all checked to start),
/// salt and de-icer with big steppers and the spread rate, snow depth, the crew on the truck, the visit note and the
/// property's standing instructions. Saved on the route as it is changed and put on the visit when Done is tapped.
struct DriveStopDetailsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: DriveSession
    let stop: RouteRun.Stop

    @State private var before: [PhotoRef] = []
    @State private var after: [PhotoRef] = []
    @State private var note = ""
    @State private var propertyNote = ""
    @State private var services: [String] = []
    @State private var materials: [VisitMaterialEntry] = []
    @State private var crew: [String] = []
    @State private var depth = 0.0
    @State private var area = 0.0
    @State private var newName = ""
    @State private var loaded = false
    @State private var start = Snapshot()

    /// What the sheet opened with, so untouched defaults stay defaults on the stop.
    private struct Snapshot: Equatable {
        var services: [String] = []
        var crew: [String] = []
        var depth = 0.0
    }

    private var d: AppData { model.data }
    private var tint: Color { Theme.accent(d.profile.accentColor) }
    private var site: Site? { stop.siteID.flatMap { id in d.sites.first { $0.id == id } } }
    private var canEditProperty: Bool { site != nil && d.can(.editClients) }
    private var canLog: Bool { site != nil && d.can(.logVisits) }

    private var stampLines: (Date) -> [String] {
        let address = stop.address, coordinate = session.position
        return { PhotoStamp.lines(capturedAt: $0, address: address, coordinate: coordinate, weatherNote: "") }
    }

    var body: some View {
        DriveSheetScaffold(title: stop.title) {
            if canLog {
                CardGroup(title: "Photos", footer: "Stamped with the time, address and GPS. They go on the visit when you tap Done.") {
                    PhotoCaptureRow(title: "Before", kind: .before, photos: $before, stamp: stampLines)   // PhotoCapture.swift
                    RowDivider()
                    PhotoCaptureRow(title: "After", kind: .after, photos: $after, stamp: stampLines)
                }
                servicesCard
                materialsCard
                depthCard
                crewCard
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
        .onAppear(perform: load)
        .onDisappear(perform: commit)
    }

    // MARK: services

    @ViewBuilder private var servicesCard: some View {
        let all = FieldVisit.defaultServices(for: site)
        if !all.isEmpty {
            CardGroup(title: "Services done", footer: "The property's list, in order. All are checked; tap one the crew did not do.") {
                ForEach(Array(all.enumerated()), id: \.offset) { i, name in
                    if i > 0 { RowDivider() }
                    let on = services.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
                    FieldCheckRow(title: name, on: on, tint: tint) {
                        if on { services.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame } } else { services.append(name) }
                    }
                }
            }
        }
    }

    // MARK: salt and de-icer

    private static let quickTypes: [MaterialType] = [.rockSalt, .treatedSalt, .saltSandMix, .iceMelt, .liquidBrine, .sand]

    private var materialsCard: some View {
        let last = site.map { d.lastMaterials(atSite: $0.id) } ?? []
        return CardGroup(title: "Salt and de-icer", footer: area > 0
                         ? "Spread rate is worked out from the area salted."
                         : "Set the area salted to see the spread rate (lb per 1,000 sq ft).") {
            ForEach($materials) { $entry in
                materialEditor($entry)
                RowDivider()
            }
            if materials.isEmpty, !last.isEmpty {
                Button { materials = last.map { withArea($0) } } label: {
                    Label("Same as last time: " + last.map { "\($0.type.title) \(MaterialFormat.amount($0.quantity, unit: $0.unit))" }.joined(separator: ", "),
                          systemImage: "arrow.counterclockwise")
                        .font(.headline).foregroundStyle(tint).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .padding(.horizontal, 14)
                        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Text(materials.isEmpty ? "What did you spread?" : "Add another").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(Self.quickTypes, id: \.self) { t in
                    Button { materials.append(withArea(VisitMaterialEntry(type: t, quantity: 0))) } label: {
                        Label(t.title, systemImage: "plus").font(.headline).foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Look.pill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(t.title)")
                }
            }
            RowDivider()
            FieldBigStepper(title: "Area salted, sq ft", value: Binding(get: { area }, set: { setArea($0) }), step: 250,
                            range: 0...5_000_000, format: { $0 > 0 ? MaterialFormat.grouped($0) : "Not set" }, tint: tint)
            FieldPresetChips(values: VisitSpread.areaPresets, selected: area, format: { MaterialFormat.grouped($0) }, tint: tint) { setArea($0) }
        }
    }

    private func materialEditor(_ entry: Binding<VisitMaterialEntry>) -> some View {
        let e = entry.wrappedValue
        let quantity = Binding(get: { entry.wrappedValue.quantity }, set: { entry.wrappedValue.quantity = max($0, 0) })
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(MaterialType.fieldChoices, id: \.self) { t in
                        Button(t.title) { entry.wrappedValue = retype(entry.wrappedValue, to: t) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(e.type.title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                        Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 48)
                }
                .accessibilityLabel("Material: \(e.type.title). Change")
                Spacer()
                Button { materials.removeAll { $0.id == e.id } } label: {
                    Image(systemName: "trash").font(.title3).foregroundStyle(Color.red).frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(e.type.title)")
            }
            if e.type.units.count > 1 {
                HStack(spacing: 8) {
                    ForEach(e.type.units, id: \.self) { u in
                        let on = u == e.unit
                        Button { entry.wrappedValue = retype(entry.wrappedValue, to: e.type, unit: u) } label: {
                            Text(u.title).font(.headline).foregroundStyle(on ? Color.white : Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(on ? AnyShapeStyle(tint) : AnyShapeStyle(Look.pill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            FieldBigStepper(title: e.unit.title, value: quantity, step: VisitSpread.step(for: e.unit),
                            format: { MaterialFormat.amount($0, unit: e.unit) }, tint: tint)
            FieldPresetChips(values: VisitSpread.presets(for: e.unit), selected: e.quantity,
                             format: { MaterialFormat.amount($0, unit: e.unit) }, tint: tint) { quantity.wrappedValue = $0 }
            if e.unit == .bags {
                HStack(spacing: 8) {
                    Text("Bag size").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach([40.0, 50.0], id: \.self) { lb in
                        let on = (e.bagPounds ?? VisitMaterialEntry.defaultBagPounds) == lb
                        Button { entry.wrappedValue.bagPounds = lb } label: {
                            Text("\(Int(lb)) lb").font(.headline).foregroundStyle(on ? Color.white : Color.primary)
                                .padding(.horizontal, 16).frame(minHeight: 48)
                                .background(on ? AnyShapeStyle(tint) : AnyShapeStyle(Look.pill), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let rate = e.spreadRate {
                Label(VisitSpread.rateText(rate, unit: e.type.unit), systemImage: "gauge.with.dots.needle.33percent")
                    .font(.headline).foregroundStyle(tint)
            }
        }
        .padding(.vertical, 4)
    }

    private func retype(_ e: VisitMaterialEntry, to type: MaterialType, unit: MaterialUnit? = nil) -> VisitMaterialEntry {
        let u = unit ?? (type.units.contains(e.unit) ? e.unit : type.entryUnit)
        return VisitMaterialEntry(id: e.id, type: type, quantity: u == e.unit ? e.quantity : 0, unit: u,
                                  areaSqFt: area > 0 ? area : nil, bagPounds: e.bagPounds)
    }

    private func withArea(_ e: VisitMaterialEntry) -> VisitMaterialEntry {
        var copy = e
        copy.areaSqFt = area > 0 ? area : nil
        return copy
    }

    private func setArea(_ value: Double) {
        area = max(value, 0)
        for i in materials.indices { materials[i].areaSqFt = area > 0 ? area : nil }
    }

    // MARK: depth

    private var depthCard: some View {
        CardGroup(title: "Snow depth", footer: "Starts from the stop before. Billing uses it for per-inch contracts.") {
            FieldBigStepper(title: "Inches", value: $depth, step: 0.5, range: 0...60, format: { Self.inches($0) }, tint: tint)
            FieldPresetChips(values: [1, 2, 3, 4, 6, 8, 12], selected: depth, format: { Self.inches($0) }, tint: tint) { depth = $0 }
        }
    }

    static func inches(_ v: Double) -> String {
        v <= 0 ? "Not set" : String(format: v == v.rounded() ? "%.0f in" : "%.1f in", v)
    }

    // MARK: crew

    private var crewCard: some View {
        let others = d.team.filter { m in
            m.status != .disabled && (m.permissions.contains(.useTimeClock) || m.permissions.contains(.logVisits))
                && !crew.contains { $0.caseInsensitiveCompare(m.name) == .orderedSame }
        }
        .map(\.name).sorted()
        return CardGroup(title: "Crew", footer: "Who was on the truck. It starts with you and anyone you clocked in to ride along.") {
            ForEach(Array(crew.enumerated()), id: \.element) { i, name in
                if i > 0 { RowDivider() }
                FieldCheckRow(title: name, detail: i == 0 ? "Logging this visit" : nil, on: true, tint: tint) {
                    if crew.count > 1 { crew.removeAll { $0 == name } }
                }
            }
            ForEach(others, id: \.self) { name in
                RowDivider()
                FieldCheckRow(title: name, on: false, tint: tint) { crew.append(name) }
            }
            RowDivider()
            HStack(spacing: 10) {
                TextField("Add a name", text: $newName)
                    .font(.title3)
                    .padding(.horizontal, 18).frame(minHeight: 56)
                    .background(Look.field, in: Capsule())
                    .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
                    .submitLabel(.done)
                    .onSubmit(addName)
                Button(action: addName) {
                    Image(systemName: "plus").font(.title2.weight(.bold)).foregroundStyle(Color.white)
                        .frame(width: 56, height: 56).background(tint, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add to the crew")
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func addName() {
        crew = FieldVisit.cleanCrew(crew + [newName])
        newName = ""
    }

    // MARK: load and save

    private func load() {
        guard !loaded else { return }
        loaded = true
        let current = session.run.stop(stop.id) ?? stop
        before = current.beforePhotos
        after = current.afterPhotos
        note = current.visitNote
        propertyNote = site?.instructions ?? ""
        services = current.servicesDone ?? FieldVisit.defaultServices(for: site)
        crew = current.crew ?? model.fieldCrewNow
        depth = current.depthInches ?? session.run.lastDepthInches ?? 0
        area = current.materials?.compactMap(\.areaSqFt).first ?? site?.saltAreaSqFt ?? 0
        materials = current.materials ?? []
        start = Snapshot(services: services, crew: crew, depth: depth)
    }

    private func commit() {
        session.setDrafts(stop.id, before: before, after: after, note: note.trimmingCharacters(in: .whitespacesAndNewlines))
        if canLog {
            let current = session.run.stop(stop.id) ?? stop
            // A field left as it opened keeps following the defaults (the property's list, the crew on the truck).
            session.setFieldDrafts(stop.id,
                                   services: services != start.services || current.servicesDone != nil ? services : nil,
                                   materials: materials.filter { $0.quantity > 0 },
                                   crew: crew != start.crew || current.crew != nil ? crew : nil,
                                   depthInches: depth != start.depth || current.depthInches != nil ? depth : nil)
            if let site, area > 0, area != site.saltAreaSqFt ?? 0 { _ = model.setSaltArea(siteID: site.id, sqFt: area) }
        }
        guard canEditProperty, let site else { return }
        let text = propertyNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != site.instructions else { return }
        if model.edit({ try $0.setSiteInstructions(siteID: site.id, instructions: text) }) == nil {
            session.notePropertyNoteSaved()
        }
    }
}
#endif
#endif
