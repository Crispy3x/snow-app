#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(MapKit)
import MapKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// One-tap claim packet (Ridgeline Ops Pro, phase 5): pick a property and dates, make the PDF on the phone from the
// records kept on it (no signal needed), then share it. The content and the layout are in RidgelineCore/ClaimPacket.swift;
// this file loads and checks the photos, draws the GPS trail maps and shows the range picker.

/// Makes the claim packet PDF off the main thread. Photos are checked against their SHA-256 and made smaller; the trail
/// maps are drawn with MKMapSnapshotter (when there is no signal the map tiles may be missing: the PDF then says so).
enum ClaimPacketMaker {
    struct Output: Sendable {
        let url: URL
        let packet: ClaimPacket
    }

    static func make(data: AppData, siteID: UUID, from: Date, to: Date, includePrices: Bool, storage: PhotoStorage?) async -> Output? {
        // 1. Photos: read and check every photo of the property's visits in range.
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: min(from, to))
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) ?? to
        let refs = data.visitLog.records(forSite: siteID).filter { $0.arrival >= start && $0.arrival < end }.flatMap(\.photos)
        let loaded = await Task.detached(priority: .userInitiated) { () -> (checks: [String: PhotoCheck], jpegs: [String: Data]) in
            var checks: [String: PhotoCheck] = [:]
            var jpegs: [String: Data] = [:]
            for ref in refs {
                guard let storage else { checks[ref.filename] = .notChecked; continue }
                do {
                    let bytes = try storage.data(for: ref)
                    checks[ref.filename] = .intact
                    if jpegs.count < ClaimPacketPDF.maxPhotos { jpegs[ref.filename] = smaller(bytes) ?? bytes }
                } catch PhotoStorageError.hashMismatch {
                    checks[ref.filename] = .changed
                } catch {
                    checks[ref.filename] = .missing
                }
            }
            return (checks, jpegs)
        }.value
        guard let packet = data.claimPacket(siteID: siteID, from: from, to: to, now: Date(), calendar: calendar, includePrices: includePrices,
                                            photoCheck: { loaded.checks[$0.filename] ?? .notChecked }) else { return nil }
        // 2. Maps, one per route run.
        var maps: [UUID: Data] = [:]
        for run in packet.routeRuns where run.trail.count >= 2 {
            if let jpeg = await mapPicture(run) { maps[run.id] = jpeg }
        }
        // 3. The PDF, written to a temporary file for the share sheet.
        let jpegs = loaded.jpegs
        return await Task.detached(priority: .userInitiated) { () -> Output? in
            let pdf = ClaimPacketPDF.make(packet, photos: jpegs, maps: maps)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(packet.filename)
            do { try pdf.write(to: url, options: .atomic) } catch { return nil }
            return Output(url: url, packet: packet)
        }.value
    }

    /// The photo at most 1,400 pixels on its long side, as JPEG, so a packet with many photos stays small enough to email.
    static func smaller(_ jpeg: Data) -> Data? {
        #if canImport(UIKit)
        guard let image = UIImage(data: jpeg) else { return nil }
        let longSide = max(image.size.width, image.size.height)
        guard longSide > 1400 else { return image.jpegData(compressionQuality: 0.6) }
        let scale = 1400 / longSide
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.6) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        #else
        return nil
        #endif
    }

    /// A map of the run's trail (blue), the property (red pin) and where the crew checked in (green), as JPEG.
    @MainActor static func mapPicture(_ run: ClaimPacketRouteRun) async -> Data? {
        #if canImport(UIKit) && canImport(MapKit)
        var points = run.trail
        if let site = run.site { points.append(site) }
        points += run.visitPoints
        guard let minLat = points.map(\.latitude).min(), let maxLat = points.map(\.latitude).max(),
              let minLon = points.map(\.longitude).min(), let maxLon = points.map(\.longitude).max() else { return nil }
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let span = MKCoordinateSpan(latitudeDelta: max((maxLat - minLat) * 1.3, 0.004), longitudeDelta: max((maxLon - minLon) * 1.3, 0.004))
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, span: span)
        options.size = CGSize(width: 1000, height: 500)
        options.traitCollection = UITraitCollection(traitsFrom: [UITraitCollection(displayScale: 1.5), UITraitCollection(userInterfaceStyle: .light)])
        options.pointOfInterestFilter = .excludingAll
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        let renderer = UIGraphicsImageRenderer(size: options.size, format: {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1.5
            return f
        }())
        return renderer.jpegData(withCompressionQuality: 0.75) { ctx in
            snapshot.image.draw(at: .zero)
            let c = ctx.cgContext
            func pt(_ p: Coordinate) -> CGPoint { snapshot.point(for: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)) }
            c.setLineWidth(5)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.setStrokeColor(UIColor.systemBlue.cgColor)
            if let first = run.trail.first {
                c.move(to: pt(first))
                for p in run.trail.dropFirst() { c.addLine(to: pt(p)) }
                c.strokePath()
            }
            for p in run.visitPoints {
                let q = pt(p)
                c.setFillColor(UIColor.systemGreen.cgColor)
                c.fillEllipse(in: CGRect(x: q.x - 8, y: q.y - 8, width: 16, height: 16))
            }
            if let site = run.site {
                let q = pt(site)
                c.setFillColor(UIColor.systemRed.cgColor)
                c.fillEllipse(in: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18))
                c.setStrokeColor(UIColor.white.cgColor)
                c.setLineWidth(3)
                c.strokeEllipse(in: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18))
            }
        }
        #else
        return nil
        #endif
    }
}

/// Claim packet: pick the property and the dates, see what goes in, make the PDF and share it.
struct ClaimPacketSheet: View {
    @Environment(AppModel.self) private var model
    /// The properties offered (one client's, or every property from the proof screen).
    let siteIDs: [UUID]
    var startSiteID: UUID?

    @State private var siteID: UUID?
    @State private var preset: ClaimPacketPreset = .thisSeason
    @State private var from = Date()
    @State private var to = Date()
    @State private var making = false
    @State private var output: ClaimPacketMaker.Output?
    @State private var problem: String?

    private var tint: Color { Theme.accent(model.data.profile.accentColor) }
    private var sites: [Site] { siteIDs.compactMap { id in model.data.sites.first { $0.id == id } } }
    private var chosen: UUID? { siteID ?? startSiteID ?? siteIDs.first }

    var body: some View {
        DriveSheetScaffold(title: "Claim packet") {
            if sites.isEmpty {
                EmptyCard(icon: "doc.richtext", title: "No property", message: "Add a property to make a claim packet.")
            } else if let chosen {
                if sites.count > 1 {
                    CardGroup {
                        PillMenu(label: "Property", options: sites.map { ($0.id, $0.address) },
                                 selection: Binding(get: { chosen }, set: { siteID = $0; output = nil }))
                    }
                }
                rangeCard
                preview(chosen)
                actions(chosen)
            }
        }
        .onAppear {
            let r = preset.range(now: Date())
            from = r.from
            to = r.to
        }
    }

    // MARK: dates

    private var rangeCard: some View {
        CardGroup(title: "Dates", footer: "Whole days, both ends included.") {
            let presets = ClaimPacketPreset.allCases
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(presets, id: \.self) { p in
                    let on = p == preset
                    Button {
                        preset = p
                        output = nil
                        if p != .custom {
                            let r = p.range(now: Date())
                            from = r.from
                            to = r.to
                        }
                    } label: {
                        Text(p.title).font(.headline)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(on ? AnyShapeStyle(tint) : AnyShapeStyle(Look.pill), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if preset == .custom {
                DatePicker("From", selection: Binding(get: { from }, set: { from = $0; output = nil }), displayedComponents: .date)
                    .font(.title3)
                DatePicker("To", selection: Binding(get: { to }, set: { to = $0; output = nil }), in: from..., displayedComponents: .date)
                    .font(.title3)
            } else {
                FactRow(label: "Range", value: rangeText)
            }
        }
    }

    private var rangeText: String {
        let f = DateFormatter.make("MMM d, yyyy")
        return "\(f.string(from: from)) to \(f.string(from: to))"
    }

    // MARK: what goes in

    @ViewBuilder private func preview(_ siteID: UUID) -> some View {
        if let p = model.data.claimPacket(siteID: siteID, from: from, to: to, now: Date(), includePrices: model.data.can(.viewRevenue)) {
            CardGroup(title: "What goes in") {
                FactRow(label: "Visits", value: "\(p.visits.count)")
                RowDivider()
                FactRow(label: "Could not service", value: "\(p.couldNotService.count)")
                RowDivider()
                FactRow(label: "Customer declined", value: "\(p.declined.count)")
                RowDivider()
                FactRow(label: "Photos", value: "\(p.photoCount)")
                RowDivider()
                FactRow(label: "Storms", value: "\(p.storms.count)")
                RowDivider()
                FactRow(label: "GPS trail maps", value: "\(p.routeRuns.count)")
                RowDivider()
                FactRow(label: "Agreement", value: p.agreement == nil ? "None on file" : (p.agreement?.content?.signed != nil ? "Signed" : "On file"))
                RowDivider()
                FactRow(label: "Edit history", value: p.audit.count == 1 ? "1 entry" : "\(p.audit.count) entries")
                RowDivider()
                let weather = p.visits.filter { $0.weather != nil }.count
                FactRow(label: "Weather looked up", value: p.visits.isEmpty ? "No visits" : "\(weather) of \(p.visits.count) visits",
                        valueColor: weather < p.visits.count ? .orange : .primary)
                Label(p.logVerified ? "Visit log verified: no changes since recording" : "Visit log has been altered",
                      systemImage: p.logVerified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(p.logVerified ? Color.green : Color.red)
            }
        }
    }

    // MARK: make and share

    @ViewBuilder private func actions(_ siteID: UUID) -> some View {
        if let output {
            CardGroup(footer: "Made on this phone from the records kept on it. The packet's SHA-256 is printed on the cover.") {
                Label("Claim packet ready", systemImage: "checkmark.circle.fill").font(.title3.weight(.semibold)).foregroundStyle(.green)
                Text(output.packet.filename).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                Text("SHA-256 " + String(output.packet.fingerprint.prefix(16)) + "...")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ShareLink(item: output.url) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("Share claim packet").font(.title3.weight(.semibold))
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(tint, in: Capsule())
            }
            .buttonStyle(.plain)
            SecondaryActionButton(title: "Make it again", icon: "arrow.clockwise") { Task { await make(siteID) } }
        } else if making {
            Card {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Checking photos and drawing maps...").font(.title3)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            }
        } else {
            PrimaryActionButton(title: "Make claim packet", icon: "doc.richtext") { Task { await make(siteID) } }
        }
        if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
    }

    private func make(_ siteID: UUID) async {
        guard !making else { return }
        making = true
        problem = nil
        output = nil
        let result = await ClaimPacketMaker.make(data: model.data, siteID: siteID, from: from, to: to,
                                                 includePrices: model.data.can(.viewRevenue), storage: model.photoStorage)
        making = false
        if let result { output = result } else { problem = "The claim packet could not be saved on this phone. Free up some space and try again." }
    }
}

/// The verified weather inside a visit's proof card: set by the app from the National Weather Service, never typed.
struct VerifiedWeatherBlock: View {
    let facts: [ProofFact]
    var fingerprint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue)
                Text("Verified weather").font(.headline)
                Spacer()
                Text("NWS").font(.caption.weight(.bold)).foregroundStyle(.blue)
                    .padding(.horizontal, 8).padding(.vertical, 3).background(Color.blue.opacity(0.12), in: Capsule())
            }
            if facts.isEmpty {
                Text("Not looked up yet. The app checks the National Weather Service when the phone is online.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    FactRow(label: fact.label, value: fact.value, valueColor: fact.tone == .warning ? .orange : .primary)
                        .font(.subheadline)
                }
                Text("Set by the app from the National Weather Service. It cannot be typed or edited.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
#endif
