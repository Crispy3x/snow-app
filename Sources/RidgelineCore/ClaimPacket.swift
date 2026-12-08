import Foundation

// One-tap claim packet (Ridgeline Ops Pro, phase 5). For one property and a date range, everything an insurer, a lawyer
// or the customer needs in one PDF, made from the data on the phone (it works offline):
// - a cover page: business, property, client, the range, when it was made, the log check and the packet's SHA-256;
// - the agreement (the signed quote with its signature block, or the contract's terms);
// - storm summaries: the forecast saved at dispatch and what the weather service observed;
// - every visit: times, time on site, crew, services, materials with spread rate, depth, notes, verified weather with
//   its source, GPS point, photos with their SHA-256, and the record's fingerprint in the hash-chained log;
// - a GPS trail map per route run that touched the property (the map picture is drawn by the app, MKMapSnapshotter);
// - "could not service" entries with the reason, and customer-declined-service notes;
// - the edit history (AuditEntry) of the property, the client, the agreement, the storms and the invoices.
// The content is assembled here (testable on Linux); `ClaimPacketPDF` lays it out with no outside libraries.

/// A ready-made date range for the range picker.
public enum ClaimPacketPreset: String, CaseIterable, Sendable {
    case last7, last30, thisSeason, lastSeason, custom

    public var title: String {
        switch self {
        case .last7: return "Last 7 days"
        case .last30: return "Last 30 days"
        case .thisSeason: return "This winter"
        case .lastSeason: return "Last winter"
        case .custom: return "Pick dates"
        }
    }

    /// The days the preset covers (whole days, `to` included). A winter runs October 1 to April 30.
    public func range(now: Date, calendar: Calendar = .current) -> (from: Date, to: Date) {
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today) ?? today }
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let seasonStartYear = month >= 10 ? year : year - 1
        func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d)) ?? today
        }
        switch self {
        case .last7: return (day(-6), today)
        case .last30, .custom: return (day(-29), today)
        case .thisSeason: return (date(seasonStartYear, 10, 1), today)
        case .lastSeason: return (date(seasonStartYear - 1, 10, 1), date(seasonStartYear, 4, 30))
        }
    }
}

/// How a visit ended, for the packet's sections.
public enum ClaimVisitKind: String, Sendable {
    case done, couldNotService, customerDeclined
}

public struct ClaimPacketVisit: Identifiable, Sendable {
    public var id: UUID { record.id }
    public let record: VisitRecord
    public let kind: ClaimVisitKind
    public let proof: VisitProof
    public let weather: VerifiedWeather?
    /// The storm's name when the visit was part of one.
    public let stormName: String?
    public let photoChecks: [String: PhotoCheck]
}

public struct ClaimPacketRouteRun: Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let startedAt: Date
    public let endedAt: Date?
    public let drivers: [String]
    public let meters: Double
    /// The breadcrumb trail, thinned to at most 400 points.
    public let trail: [Coordinate]
    /// The property, for the map's pin.
    public let site: Coordinate?
    /// Where the crew checked in at this property on this run.
    public let visitPoints: [Coordinate]
    public let arrivedAt: Date?
    public let finishedAt: Date?
    public let stopState: String
}

public struct ClaimPacketStorm: Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let startedAt: Date
    public let finishedAt: Date?
    public let forecast: StormDispatchForecast?
    public let observed: StormVerifiedWeather?
    public let visitsHere: Int
}

public struct ClaimPacketAgreement: Sendable {
    /// The quote's content (with the signature when signed). Nil when the property has a contract but no quote.
    public let content: InvoicePDF.AgreementContent?
    /// For a contract without a quote: season, summary, lines and rules.
    public let summary: [String]
    public let pricesShown: Bool
}

public struct ClaimPacket: Sendable {
    public let businessName: String
    public let businessContact: [String]
    public let propertyAddress: String
    public let propertyCoordinate: Coordinate?
    public let clientName: String
    public let clientContact: [String]
    public let from: Date
    public let to: Date
    public let generatedAt: Date
    public let timeZone: TimeZone
    public let agreement: ClaimPacketAgreement?
    public let visits: [ClaimPacketVisit]
    public let storms: [ClaimPacketStorm]
    public let routeRuns: [ClaimPacketRouteRun]
    public let audit: [AuditEntry]
    public let logVerified: Bool

    public var couldNotService: [ClaimPacketVisit] { visits.filter { $0.kind == .couldNotService } }
    public var declined: [ClaimPacketVisit] { visits.filter { $0.kind == .customerDeclined } }
    public var photoCount: Int { visits.reduce(0) { $0 + $1.record.photos.count } }

    func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    /// "Dec 1, 2026 to Dec 7, 2026".
    public var rangeText: String {
        let f = formatter("MMM d, yyyy")
        return "\(f.string(from: from)) to \(f.string(from: to))"
    }

    /// Every fact the packet prints, in order, one per line. The packet's SHA-256 is taken over this text, which also
    /// carries each visit's log fingerprint, each weather stamp's hash and each photo's SHA-256.
    public func canonicalText() -> String {
        let full = formatter("yyyy-MM-dd HH:mm:ss ZZZZZ")
        var lines: [String] = ["Ridgeline Ops claim packet v1", "Business: \(businessName)"]
        lines += businessContact.map { "Business contact: \($0)" }
        lines.append("Property: \(propertyAddress)")
        lines.append("Client: \(clientName)")
        lines += clientContact.map { "Client contact: \($0)" }
        lines.append("Range: \(full.string(from: from)) to \(full.string(from: to))")
        lines.append("Generated: \(full.string(from: generatedAt))")
        lines.append("Log check: \(logVerified ? "passed" : "failed")")
        if let a = agreement {
            if let c = a.content {
                lines.append("Agreement \(c.number) \(c.season) \(c.signed == nil ? "unsigned" : "signed")")
                if a.pricesShown { lines += c.lines.map { "  \($0.title) | \($0.price) | \($0.note)" } }
                if let s = c.signed { lines.append("  Signed by \(s.name) at \(s.signedAt); document \(s.documentHash); record \(s.recordHash)") }
            }
            lines += a.summary.map { "  \($0)" }
        }
        for s in storms {
            lines.append("Storm \(s.name) \(full.string(from: s.startedAt)) to \(s.finishedAt.map(full.string(from:)) ?? "open"), visits here \(s.visitsHere)")
            if let f = s.forecast { lines.append("  Forecast \(f.source) retrieved \(full.string(from: f.retrievedAt)): 24 h \(f.snowNext24Inches) in, 48 h \(f.snowNext48Inches) in") }
            if let o = s.observed { lines += VerifiedWeatherText.stormFacts(o, timeZone: timeZone).map { "  \($0.label): \($0.value)" } }
        }
        for v in visits {
            lines.append("Visit \(v.record.id.uuidString) \(v.kind.rawValue) fingerprint \(v.proof.fingerprint)")
            lines += v.proof.facts.map { "  \($0.label): \($0.value)" }
            if !v.record.note.isEmpty { lines.append("  Notes: \(v.record.note)") }
            if let h = v.proof.weatherFingerprint { lines.append("  Weather stamp \(h)") }
            lines += v.proof.weather.map { "  \($0.label): \($0.value)" }
            lines += v.record.photos.map { "  Photo \($0.kind.rawValue) \(full.string(from: $0.capturedAt)) sha256 \($0.sha256)" }
        }
        for r in routeRuns {
            lines.append("Route run \(r.id.uuidString) \(r.name) \(full.string(from: r.startedAt)) trail points \(r.trail.count)")
        }
        for e in audit {
            lines.append("Edit \(e.id.uuidString) \(full.string(from: e.at)) \(e.actorName) \(e.entityKind.rawValue) \(e.entityLabel) \(e.action.rawValue) \(e.field): \(e.oldValue) -> \(e.newValue) \(e.reason)")
        }
        return lines.joined(separator: "\n")
    }

    /// SHA-256 of `canonicalText()`, printed on the cover.
    public var fingerprint: String { SHA256.hex(canonicalText()) }

    /// A short name for the file: "Claim-packet-14-Elm-Ave-2026-12-01-to-2026-12-07.pdf".
    public var filename: String {
        let f = formatter("yyyy-MM-dd")
        let street = propertyAddress.split(separator: ",").first.map(String.init) ?? "property"
        let safe = street.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return "Claim-packet-\(String(safe.prefix(40)))-\(f.string(from: from))-to-\(f.string(from: to)).pdf"
    }
}

extension AppData {
    /// The claim packet for one property and a range of whole days (`to` included). Nil when the property is unknown.
    /// - photoCheck: the result of checking each stored photo against its SHA-256 (PhotoStorage.check).
    /// - includePrices: false leaves prices out of the agreement section (for roles that may not see prices).
    public func claimPacket(siteID: UUID, from: Date, to: Date, now: Date, calendar: Calendar = .current,
                            includePrices: Bool = true, photoCheck: (PhotoRef) -> PhotoCheck = { _ in .notChecked }) -> ClaimPacket? {
        guard let site = sites.first(where: { $0.id == siteID }) else { return nil }
        let start = calendar.startOfDay(for: min(from, to))
        let lastDay = calendar.startOfDay(for: max(from, to))
        let end = (calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay).addingTimeInterval(-0.001)
        let customer = customers.first { $0.id == site.customerID }
        let verified = visitLog.verify()
        let tz = calendar.timeZone

        // Visits at the property in the range, oldest first.
        let entries = visitLog.entries
            .filter { $0.record.siteID == siteID && $0.record.arrival >= start && $0.record.arrival <= end }
            .sorted { ($0.record.arrival, $0.record.id.uuidString) < ($1.record.arrival, $1.record.id.uuidString) }
        let stormNames = Set(entries.map { $0.record.stormID.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let visits = entries.map { entry -> ClaimPacketVisit in
            let r = entry.record
            let stamp = visitLog.weatherStamp(for: r.id)
            var checks: [String: PhotoCheck] = [:]
            for p in r.photos { checks[p.filename] = photoCheck(p) }
            let proof = ProofPacket.proof(for: entry, logVerified: verified, timeZone: tz, photoCheck: { checks[$0.filename] ?? .notChecked },
                                          weather: stamp, weatherIntact: stamp.map(visitLog.stampIntact) ?? true)
            let kind: ClaimVisitKind
            switch r.status {
            case .completed: kind = .done
            case .skipped: kind = r.isCustomerDeclined ? .customerDeclined : .couldNotService
            }
            let storm = r.stormID.trimmingCharacters(in: .whitespacesAndNewlines)
            return ClaimPacketVisit(record: r, kind: kind, proof: proof, weather: stamp?.weather, stormName: storm.isEmpty ? nil : storm, photoChecks: checks)
        }

        // Storms with a visit here in the range, or that included the property while they ran in the range.
        let storms = stormRuns.filter { run in
            let runEnd = run.finishedAt ?? now
            return stormNames.contains(run.stormName) || (run.siteIDs.contains(siteID) && run.startedAt <= end && runEnd >= start)
        }
        .sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
        .map { run in
            ClaimPacketStorm(id: run.id, name: run.stormName, startedAt: run.startedAt, finishedAt: run.finishedAt, forecast: run.dispatchForecast,
                             observed: run.verifiedWeather, visitsHere: entries.filter { $0.record.stormID == run.stormName }.count)
        }

        // Route runs that touched the property in the range.
        let visitIDs = Set(entries.map(\.record.id))
        let runIDs = Set(entries.compactMap(\.record.routeRunID))
        let siteCoordinate = site.latitude.flatMap { lat in site.longitude.map { Coordinate(latitude: lat, longitude: $0) } }
        let runs = routeRunRecords.filter { r in
            let touches = runIDs.contains(r.id) || r.stops.contains { $0.siteID == siteID || ($0.visitID.map(visitIDs.contains) ?? false) }
            return touches && r.startedAt <= end && (r.endedAt ?? r.updatedAt) >= start
        }
        .sorted { ($0.startedAt, $0.id.uuidString) < ($1.startedAt, $1.id.uuidString) }
        .map { r -> ClaimPacketRouteRun in
            let stop = r.stops.first { $0.siteID == siteID || ($0.visitID.map(visitIDs.contains) ?? false) }
            let points = entries.filter { $0.record.routeRunID == r.id }.compactMap { $0.record.gpsPoint?.coordinate }
            let trail = RouteBreadcrumbs.thin(r.trail.sorted { $0.at < $1.at }, to: 400).map(\.coordinate)
            return ClaimPacketRouteRun(id: r.id, name: r.routeName.isEmpty ? "Route" : r.routeName, startedAt: r.startedAt, endedAt: r.endedAt,
                                       drivers: r.driverNames, meters: r.meters, trail: trail, site: siteCoordinate, visitPoints: points,
                                       arrivedAt: stop?.arrivedAt, finishedAt: stop?.finishedAt, stopState: stop?.state.rawValue ?? "")
        }

        // The agreement: the contract's signed quote, else the client's latest accepted quote for this address, else the
        // contract's own terms.
        let contract = contracts.last { $0.siteID == siteID }
        var quote = contract?.quoteID.flatMap { id in quotes.first { $0.id == id } }
        if quote == nil {
            quote = quotes.filter { $0.customerID == site.customerID && $0.address == site.address && $0.acceptedAt != nil }
                .max { ($0.acceptedAt ?? .distantPast) < ($1.acceptedAt ?? .distantPast) }
        }
        var agreement: ClaimPacketAgreement?
        if let q = quote, let content = agreementContent(quoteID: q.id, calendar: calendar) {
            agreement = ClaimPacketAgreement(content: content, summary: [], pricesShown: includePrices)
        } else if let c = contract {
            let a = c.effectiveAgreement
            var summary = ["Season: \(c.season)"]
            if includePrices {
                summary.append("Terms: \(c.summary)")
                summary += a.activeLines.map { "\($0.displayTitle): \($0.priceText)" }
            }
            summary += AgreementWording.rules(a)
            agreement = ClaimPacketAgreement(content: nil, summary: summary, pricesShown: includePrices)
        }

        // Edit history of the records in the packet. Price changes on the property are left out (they are not about the
        // service); document changes stay.
        var ids: Set<UUID> = [siteID]
        if let customer { ids.insert(customer.id) }
        if let q = quote { ids.insert(q.id) }
        for run in stormRuns where storms.contains(where: { $0.id == run.id }) { ids.insert(run.stormID); ids.insert(run.id) }
        for inv in invoices where inv.siteID == siteID && inv.issueDate >= start && inv.issueDate <= end { ids.insert(inv.id) }
        let audit = auditLog
            .filter { ids.contains($0.entityID) && $0.at <= now && !($0.entityKind == .sitePrivate && $0.field == "prices") }
            .sorted { ($0.at, $0.id.uuidString) < ($1.at, $1.id.uuidString) }

        var business: [String] = []
        if let a = account {
            if !a.displayName.isEmpty { business.append(a.displayName) }
            if !a.email.isEmpty { business.append(a.email) }
        }
        var client: [String] = []
        if let c = customer {
            if !c.phone.isEmpty { client.append(c.phone) }
            if !c.email.isEmpty { client.append(c.email) }
        }
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return ClaimPacket(businessName: company.isEmpty ? "Business name not set" : company, businessContact: business,
                           propertyAddress: site.address.isEmpty ? "No address" : site.address, propertyCoordinate: siteCoordinate,
                           clientName: customer?.name ?? "Client not found", clientContact: client, from: start, to: end, generatedAt: now,
                           timeZone: tz, agreement: agreement, visits: visits, storms: storms, routeRuns: runs, audit: audit, logVerified: verified)
    }
}

// MARK: - The PDF

/// Lays out a claim packet as a PDF, with photos and map pictures as JPEG images. No outside libraries.
public enum ClaimPacketPDF {
    /// Photos printed per packet at most; the rest are listed with their SHA-256.
    public static let maxPhotos = 80

    /// Width and height of a baseline or progressive JPEG, and its color components (1 gray, 3 color). Nil if unreadable.
    public static func jpegInfo(_ data: Data) -> (width: Int, height: Int, components: Int)? {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i + 9 < b.count {
            guard b[i] == 0xFF else { i += 1; continue }
            let marker = b[i + 1]
            if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) || marker == 0xFF { i += marker == 0xFF ? 1 : 2; continue }
            let length = Int(b[i + 2]) << 8 | Int(b[i + 3])
            if (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC {
                let h = Int(b[i + 5]) << 8 | Int(b[i + 6])
                let w = Int(b[i + 7]) << 8 | Int(b[i + 8])
                let comps = Int(b[i + 9])
                guard w > 0, h > 0 else { return nil }
                return (w, h, comps)
            }
            if marker == 0xDA || length < 2 { return nil }
            i += 2 + length
        }
        return nil
    }

    // MARK: writer

    struct Image {
        let name: String
        let data: Data
        let width: Int
        let height: Int
        let gray: Bool
    }

    struct Page {
        var ops = ""
        var images: [String] = []
    }

    struct Writer {
        var pages: [Page] = []
        var page = Page()
        var y = 738.0
        let left = 54.0, right = 558.0, top = 738.0, bottom = 64.0
        var images: [Image] = []
        let runningTitle: String

        init(runningTitle: String) { self.runningTitle = runningTitle }

        static func f(_ v: Double) -> String { String(format: "%.2f", v) }

        mutating func text(_ x: Double, _ y: Double, _ size: Double, _ font: String, _ s: String, gray: Double? = nil) {
            if let gray { page.ops += "\(Self.f(gray)) g\n" }
            page.ops += "BT /\(font) \(Self.f(size)) Tf \(Self.f(x)) \(Self.f(y)) Td (\(InvoicePDF.escape(s))) Tj ET\n"
            if gray != nil { page.ops += "0 g\n" }
        }

        mutating func rule(_ y: Double, gray: Double = 0.75) {
            page.ops += "\(Self.f(gray)) G 0.6 w \(Self.f(left)) \(Self.f(y)) m \(Self.f(right)) \(Self.f(y)) l S 0 G\n"
        }

        mutating func newPage() {
            pages.append(page)
            page = Page()
            y = top
        }

        mutating func ensure(_ needed: Double) {
            if y - needed < bottom { newPage() }
        }

        mutating func title(_ s: String) {
            ensure(60)
            text(left, y, 17, "F2", s)
            y -= 10
            rule(y, gray: 0.2)
            y -= 20
        }

        mutating func heading(_ s: String, size: Double = 12.5) {
            ensure(44)
            y -= 4
            text(left, y, size, "F2", s)
            y -= size + 6
        }

        mutating func para(_ s: String, size: Double = 10, font: String = "F1", indent: Double = 0, gray: Double? = nil) {
            let chars = Int((right - left - indent) / (size * 0.5))
            for l in InvoicePDF.wrap(s, maxChars: max(chars, 20)) {
                ensure(size + 4)
                text(left + indent, y, size, font, l, gray: gray)
                y -= size + 3.5
            }
        }

        /// Label on the left, value wrapped on the right.
        mutating func fact(_ label: String, _ value: String, size: Double = 9.5, labelWidth: Double = 128, indent: Double = 0) {
            let x = left + indent + labelWidth
            let chars = Int((right - x) / (size * 0.5))
            let parts = InvoicePDF.wrap(value, maxChars: max(chars, 20))
            let labelParts = InvoicePDF.wrap(label, maxChars: Int(labelWidth / (size * 0.52)))
            let rows = max(parts.count, labelParts.count, 1)
            ensure(Double(rows) * (size + 3) + 2)
            for r in 0..<rows {
                if r < labelParts.count { text(left + indent, y, size, "F2", labelParts[r], gray: 0.3) }
                if r < parts.count { text(x, y, size, "F1", parts[r]) }
                y -= size + 3
            }
            y -= 1.5
        }

        /// Places a JPEG to fit in `w` x `h` at the left edge `x`, top at the current `y`. Returns the height used.
        mutating func image(_ data: Data, x: Double, maxW: Double, maxH: Double, top: Double) -> (w: Double, h: Double)? {
            guard let info = ClaimPacketPDF.jpegInfo(data), info.components == 1 || info.components == 3 else { return nil }
            let scale = min(maxW / Double(info.width), maxH / Double(info.height))
            let w = Double(info.width) * scale, h = Double(info.height) * scale
            let name = "Im\(images.count + 1)"
            images.append(Image(name: name, data: data, width: info.width, height: info.height, gray: info.components == 1))
            page.images.append(name)
            page.ops += "q \(Self.f(w)) 0 0 \(Self.f(h)) \(Self.f(x)) \(Self.f(top - h)) cm /\(name) Do Q\n"
            page.ops += "0.7 G 0.5 w \(Self.f(x)) \(Self.f(top - h)) \(Self.f(w)) \(Self.f(h)) re S 0 G\n"
            return (w, h)
        }

        /// A gray box with a short note, where a photo or map could not be drawn.
        mutating func placeholder(x: Double, w: Double, h: Double, top: Double, _ note: String) {
            page.ops += "0.94 g \(Self.f(x)) \(Self.f(top - h)) \(Self.f(w)) \(Self.f(h)) re f 0 g\n"
            page.ops += "0.7 G 0.5 w \(Self.f(x)) \(Self.f(top - h)) \(Self.f(w)) \(Self.f(h)) re S 0 G\n"
            var ty = top - h / 2 + 6
            for l in InvoicePDF.wrap(note, maxChars: Int(w / 4.6)).prefix(4) {
                text(x + 8, ty, 8.5, "F1", l, gray: 0.35)
                ty -= 11
            }
        }

        /// Signature strokes (points 0...1000) inside a box.
        mutating func signature(_ strokes: [[[Int]]], x: Double, top: Double, w: Double, h: Double) {
            page.ops += "0.5 w \(Self.f(x)) \(Self.f(top - h)) \(Self.f(w)) \(Self.f(h)) re S\n1.3 w 1 J 1 j\n"
            for stroke in strokes.prefix(60) {
                let pts = stroke.prefix(400).compactMap { p -> (Double, Double)? in
                    guard p.count >= 2 else { return nil }
                    let px = Double(min(max(p[0], 0), 1000)), py = Double(min(max(p[1], 0), 1000))
                    return (x + 6 + px / 1000 * (w - 12), top - 6 - py / 1000 * (h - 12))
                }
                guard let first = pts.first else { continue }
                var op = "\(Self.f(first.0)) \(Self.f(first.1)) m"
                for p in pts.dropFirst() { op += " \(Self.f(p.0)) \(Self.f(p.1)) l" }
                if pts.count == 1 { op += " \(Self.f(first.0 + 0.5)) \(Self.f(first.1)) l" }
                page.ops += op + " S\n"
            }
            page.ops += "0.8 w 0 J 0 j\n"
        }

        /// Ends the document: adds "page N of M" footers, then writes the file.
        mutating func finish(footer: String) -> Data {
            pages.append(page)
            page = Page()
            let total = pages.count
            for i in pages.indices {
                var p = Page()
                swap(&p, &pages[i])
                let line = "\(footer)    Page \(i + 1) of \(total)"
                p.ops += "0.45 g BT /F1 7.5 Tf \(Self.f(left)) 36.00 Td (\(InvoicePDF.escape(line))) Tj ET 0 g\n"
                pages[i] = p
            }
            return ClaimPacketPDF.assemble(pages, images: images)
        }
    }

    /// Writes the PDF objects as bytes (images are binary), with the cross-reference table.
    static func assemble(_ pages: [Page], images: [Image]) -> Data {
        // 1 catalog, 2 page tree, 3..6 fonts, then one object per image, then page + content per page.
        var bodies: [Data] = []
        func add(_ s: String) { bodies.append(Data(s.utf8)) }
        add("<< /Type /Catalog /Pages 2 0 R >>")
        add("PAGES")
        add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
        add("<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>")
        add("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Oblique /Encoding /WinAnsiEncoding >>")
        var imageObject: [String: Int] = [:]
        for img in images {
            var d = Data("<< /Type /XObject /Subtype /Image /Width \(img.width) /Height \(img.height) /ColorSpace /\(img.gray ? "DeviceGray" : "DeviceRGB") /BitsPerComponent 8 /Filter /DCTDecode /Length \(img.data.count) >>\nstream\n".utf8)
            d.append(img.data)
            d.append(Data("\nendstream".utf8))
            bodies.append(d)
            imageObject[img.name] = bodies.count
        }
        var kids: [String] = []
        for p in pages {
            let pageNumber = bodies.count + 1
            kids.append("\(pageNumber) 0 R")
            let xobjects = p.images.isEmpty ? "" : " /XObject << \(p.images.compactMap { n in imageObject[n].map { "/\(n) \($0) 0 R" } }.joined(separator: " ")) >>"
            add("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R /F4 6 0 R >>\(xobjects) >> /Contents \(pageNumber + 1) 0 R >>")
            add("<< /Length \(p.ops.utf8.count) >>\nstream\n\(p.ops)endstream")
        }
        bodies[1] = Data("<< /Type /Pages /Kids [\(kids.joined(separator: " "))] /Count \(kids.count) >>".utf8)

        var out = Data("%PDF-1.4\n%\u{E2}\u{E3}\u{CF}\u{D3}\n".utf8)
        var offsets: [Int] = []
        for (i, body) in bodies.enumerated() {
            offsets.append(out.count)
            out.append(Data("\(i + 1) 0 obj\n".utf8))
            out.append(body)
            out.append(Data("\nendobj\n".utf8))
        }
        let xref = out.count
        var tail = "xref\n0 \(bodies.count + 1)\n0000000000 65535 f \n"
        for o in offsets { tail += String(format: "%010d 00000 n \n", o) }
        tail += "trailer\n<< /Size \(bodies.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        out.append(Data(tail.utf8))
        return out
    }

    // MARK: layout

    /// The packet as a PDF.
    /// - photos: JPEG bytes by photo file name (already checked against their SHA-256 and made smaller by the app).
    ///   A photo missing here is printed as a box saying so, with its SHA-256.
    /// - maps: a JPEG map picture per route run id (the app draws them with MKMapSnapshotter).
    public static func make(_ packet: ClaimPacket, photos: [String: Data] = [:], maps: [UUID: Data] = [:]) -> Data {
        let fingerprint = packet.fingerprint
        let full = packet.formatter("MMM d, yyyy h:mm a")
        let clock = packet.formatter("h:mm a")
        let day = packet.formatter("EEE, MMM d, yyyy")
        let zone = packet.timeZone.abbreviation(for: packet.generatedAt) ?? packet.timeZone.identifier
        var w = Writer(runningTitle: "Claim packet")

        // Cover
        w.text(w.left, w.y, 24, "F2", "Proof of service: claim packet")
        w.y -= 22
        w.text(w.left, w.y, 12, "F1", packet.rangeText, gray: 0.3)
        w.y -= 26
        w.rule(w.y + 8, gray: 0.2)
        w.heading("Business")
        w.para(packet.businessName, size: 12, font: "F2")
        for c in packet.businessContact { w.para(c) }
        w.heading("Property")
        w.para(packet.propertyAddress, size: 12, font: "F2")
        if let c = packet.propertyCoordinate { w.para("Map location: \(PhotoStamp.format(c))") }
        w.heading("Client")
        w.para(packet.clientName, size: 12, font: "F2")
        for c in packet.clientContact { w.para(c) }
        w.heading("This packet")
        w.fact("Date range", packet.rangeText)
        w.fact("Generated", "\(full.string(from: packet.generatedAt)) (\(zone)), on the device, from records kept on it")
        let done = packet.visits.filter { $0.kind == .done }.count
        w.fact("Visits", "\(packet.visits.count) in range: \(done) done, \(packet.couldNotService.count) could not service, \(packet.declined.count) declined by the customer")
        w.fact("Photos", "\(packet.photoCount)")
        w.fact("Storms", "\(packet.storms.count)")
        w.fact("Route runs", "\(packet.routeRuns.count) with GPS trail")
        w.fact("Edit history", packet.audit.count == 1 ? "1 entry" : "\(packet.audit.count) entries")
        w.heading("Integrity")
        w.fact("Visit log check", packet.logVerified ? "PASSED: every visit record and weather stamp matches the hash chain it was saved in"
                                                     : "FAILED: a saved record was changed after it was logged")
        w.fact("Packet SHA-256", fingerprint, size: 8.5)
        w.para("The packet SHA-256 is computed over all the text in this packet, including each visit's record fingerprint, each weather stamp's hash and each photo's SHA-256. Each visit's fingerprint links to the one before it in the visit log, so a record changed after it was saved no longer matches. Times are set by the phone's clock when the crew tapped, and GPS points by the phone. Weather marked as verified was fetched from the National Weather Service by the app and cannot be typed or edited. Proof-of-service records are kept for 7 years.", size: 8.5, gray: 0.25)
        w.heading("Contents")
        var contents = ["1. Agreement", "2. Storms: forecast at dispatch and observed weather", "3. Visits, with verified weather, GPS and photos",
                        "4. GPS trail maps", "5. Could not service and customer declined", "6. Edit history"]
        if packet.storms.isEmpty { contents[1] += " (none in range)" }
        for c in contents { w.para(c) }

        // 1. Agreement
        w.newPage()
        w.title("1. Agreement")
        if let a = packet.agreement {
            if let c = a.content {
                w.fact("Document", "\(c.signed == nil ? "Quote" : "Signed agreement") \(c.number), season \(c.season), issued \(c.issued)")
                w.fact("For", "\(c.customer), \(c.address)")
                if a.pricesShown {
                    w.heading("Prices", size: 11)
                    for l in c.lines { w.fact(l.title + (l.note.isEmpty ? "" : " (\(l.note))"), l.price, labelWidth: 230) }
                    for t in c.totals { w.para(t, size: 9.5) }
                    if !c.schedule.isEmpty { w.heading("Payment schedule", size: 11); for s in c.schedule { w.para(s, size: 9.5) } }
                } else {
                    w.para("Prices are left out of this packet.", gray: 0.35)
                }
                if !c.rules.isEmpty { w.heading("Terms", size: 11); for r in c.rules { w.para("- " + r, size: 9.5) } }
                if let s = c.signed {
                    w.heading("Signature", size: 11)
                    w.ensure(150)
                    w.signature(s.strokes, x: w.left, top: w.y, w: 240, h: 64)
                    w.y -= 76
                    w.fact("Signer", s.name)
                    w.fact("Signed at", "\(s.signedAt) (UTC)")
                    w.fact("IP address", s.ipAddress)
                    w.fact("Browser", String(s.userAgent.prefix(160)), size: 8.5)
                    w.fact("Document SHA-256", s.documentHash, size: 8)
                    w.fact("Record SHA-256", s.recordHash, size: 8)
                } else {
                    w.para("Not signed electronically.", gray: 0.35)
                }
            } else {
                for s in a.summary { w.para(s, size: 10) }
            }
        } else {
            w.para("No agreement or contract is on file for this property.", gray: 0.35)
        }

        // 2. Storms
        w.newPage()
        w.title("2. Storms")
        if packet.storms.isEmpty { w.para("No storm events in this range.", gray: 0.35) }
        for s in packet.storms {
            w.heading("Storm \(s.name)")
            w.fact("Started", full.string(from: s.startedAt))
            w.fact("Finished", s.finishedAt.map(full.string(from:)) ?? "Still open when this packet was made")
            w.fact("Visits here", "\(s.visitsHere)")
            if let f = s.forecast {
                w.para("Forecast in effect at dispatch", size: 10, font: "F2")
                w.fact("Source", f.source, indent: 10)
                w.fact("Retrieved", full.string(from: f.retrievedAt) + (f.place.map { ", for \($0)" } ?? ""), indent: 10)
                var snow = "Next 24 h \(MaterialFormat.number(f.snowNext24Inches)) in, next 48 h \(MaterialFormat.number(f.snowNext48Inches)) in"
                if f.iceNext24Inches > 0 { snow += ", ice \(MaterialFormat.hundredths(f.iceNext24Inches)) in" }
                w.fact("Snow forecast", snow, indent: 10)
                if let lo = f.lowF, let hi = f.highF { w.fact("Temperature", "\(Int(lo.rounded()))\u{00B0}F to \(Int(hi.rounded()))\u{00B0}F", indent: 10) }
                for p in f.periods { w.fact(p.name, "\(p.shortForecast), \(Int(p.temperatureF.rounded()))\u{00B0}F", indent: 10) }
                for a in f.alerts { w.fact("Alert", a, indent: 10) }
            } else {
                w.para("No forecast was saved when this storm was started.", size: 9.5, gray: 0.35)
            }
            w.para("Observed weather (verified, set by the app)", size: 10, font: "F2")
            if let o = s.observed {
                for f in VerifiedWeatherText.stormFacts(o, timeZone: packet.timeZone) { w.fact(f.label, f.value, indent: 10) }
            } else {
                w.para("Not looked up yet. The app checks the weather service 30 minutes after a storm is finished.", size: 9.5, gray: 0.35)
            }
            w.y -= 6
        }

        // 3. Visits
        w.newPage()
        w.title("3. Visits")
        if packet.visits.isEmpty { w.para("No visits logged at this property in this range.", gray: 0.35) }
        var photosPrinted = 0
        for v in packet.visits {
            w.ensure(140)
            w.heading(v.proof.heading + (v.kind == .done ? "" : v.kind == .customerDeclined ? " (customer declined)" : " (could not service)"))
            for f in v.proof.facts { w.fact(f.label, f.value) }
            if !v.record.note.isEmpty { w.fact("Notes", v.record.note) }
            w.fact("Chain of custody", v.proof.custody.text)
            w.fact("Record fingerprint", v.proof.fingerprint, size: 8)
            w.ensure(48)
            w.para("Verified weather (set by the app from the National Weather Service, not editable)", size: 10, font: "F2")
            if v.proof.weather.isEmpty {
                w.para("Not looked up yet. The app looks it up when the phone is online, within 7 days of the visit.", size: 9.5, gray: 0.35)
            } else {
                for f in v.proof.weather { w.fact(f.label, f.value, indent: 10) }
                if let h = v.proof.weatherFingerprint { w.fact("Weather stamp hash", h, size: 8, indent: 10) }
            }
            // Photos, two across.
            let refs = v.record.photos
            if !refs.isEmpty {
                let colW = (w.right - w.left - 14) / 2
                let boxH = 190.0
                w.ensure(boxH + 66)          // keep the heading with the first row
                w.para("Photos", size: 10, font: "F2")
                var index = 0
                while index < refs.count {
                    w.ensure(boxH + 56)
                    let rowTop = w.y
                    var captionBottom = rowTop
                    for col in 0..<2 where index < refs.count {
                        let ref = refs[index]
                        let x = w.left + Double(col) * (colW + 14)
                        var used = boxH
                        if photosPrinted < maxPhotos, let data = photos[ref.filename], let size = w.image(data, x: x, maxW: colW, maxH: boxH, top: rowTop) {
                            used = size.h
                            photosPrinted += 1
                        } else {
                            let why: String
                            switch v.photoChecks[ref.filename] ?? .notChecked {
                            case .missing: why = "Photo not on this phone. It stays on the phone that took it until photo sync uploads it."
                            case .changed: why = "Photo file changed since it was taken: its SHA-256 no longer matches. Not printed."
                            default: why = photosPrinted >= maxPhotos ? "Not printed: this packet already shows \(maxPhotos) photos." : "Photo could not be read."
                            }
                            w.placeholder(x: x, w: colW, h: 70, top: rowTop, why)
                            used = 70
                        }
                        var cy = rowTop - used - 11
                        let check: String
                        switch v.photoChecks[ref.filename] ?? .notChecked {
                        case .intact: check = "matches"
                        case .changed: check = "DOES NOT MATCH"
                        case .missing: check = "not on this phone"
                        case .notChecked: check = "not checked"
                        }
                        w.text(x, cy, 8.5, "F2", "\(ref.kind.rawValue.capitalized), \(full.string(from: ref.capturedAt))")
                        cy -= 10
                        w.text(x, cy, 7, "F3", "SHA-256 \(ref.sha256.prefix(32))")
                        cy -= 8.5
                        w.text(x, cy, 7, "F3", "        \(ref.sha256.dropFirst(32))")
                        cy -= 9.5
                        w.text(x, cy, 7.5, "F1", "Fingerprint check: \(check).", gray: 0.3)
                        cy -= 9
                        w.text(x, cy, 7.5, "F1", "Time, address and GPS stamped on the photo when taken.", gray: 0.3)
                        captionBottom = min(captionBottom, cy - 8)
                        index += 1
                    }
                    w.y = captionBottom - 4
                }
            }
            w.rule(w.y + 6)
            w.y -= 8
        }

        // 4. Maps
        w.newPage()
        w.title("4. GPS trail maps")
        if packet.routeRuns.isEmpty { w.para("No route run with a GPS trail touched this property in this range.", gray: 0.35) }
        for r in packet.routeRuns {
            w.ensure(330)
            w.heading("\(r.name), \(day.string(from: r.startedAt))")
            var times = "Started \(clock.string(from: r.startedAt))"
            if let e = r.endedAt { times += ", ended \(clock.string(from: e))" }
            w.fact("Run", times + (r.meters > 0 ? ", \(MaterialFormat.number(r.meters / 1609.344)) mi driven" : ""))
            if !r.drivers.isEmpty { w.fact("Drivers", r.drivers.joined(separator: ", ")) }
            if let a = r.arrivedAt {
                w.fact("At this property", "Arrived \(clock.string(from: a))" + (r.finishedAt.map { ", left \(clock.string(from: $0))" } ?? ""))
            }
            w.fact("Trail", "\(r.trail.count) GPS points recorded by the phone while Drive mode was open")
            let top = w.y - 4
            if let data = maps[r.id], let size = w.image(data, x: w.left, maxW: w.right - w.left, maxH: 250, top: top) {
                w.y = top - size.h - 8
                w.para("Blue line: the trail. Red pin: this property. Green dots: where the crew checked in here.", size: 8, gray: 0.35)
            } else {
                w.placeholder(x: w.left, w: w.right - w.left, h: 60, top: top,
                              r.trail.count < 2 ? "No GPS trail was recorded for this run." : "The map picture could not be drawn on this phone. The trail points are kept in the app.")
                w.y = top - 68
            }
            w.y -= 8
        }

        // 5. Could not service / declined
        w.newPage()
        w.title("5. Could not service and customer declined")
        w.heading("Could not service", size: 11.5)
        if packet.couldNotService.isEmpty { w.para("None in this range.", gray: 0.35) }
        for v in packet.couldNotService {
            w.fact(full.string(from: v.record.arrival), "\(v.record.outcomeText). Crew: \(v.record.allCrewNames.joined(separator: ", "))" +
                   (v.record.note.isEmpty ? "" : ". Note: \(v.record.note)") + (v.record.photos.isEmpty ? "" : ". \(v.record.photos.count) photo(s), see section 3."),
                   labelWidth: 140)
        }
        w.heading("Customer declined service", size: 11.5)
        if packet.declined.isEmpty { w.para("None in this range.", gray: 0.35) }
        for v in packet.declined {
            w.fact(full.string(from: v.record.arrival), "\(v.record.outcomeText). Crew: \(v.record.allCrewNames.joined(separator: ", "))" +
                   (v.record.note.isEmpty ? "" : ". Note: \(v.record.note)"), labelWidth: 140)
        }

        // 6. Edit history
        w.newPage()
        w.title("6. Edit history")
        w.para("Changes to the property, the client, the agreement, the storms and the invoices in this packet, as recorded by the app. Entries are never edited or removed; a correction is a new entry. Visit records cannot be edited at all.", size: 9, gray: 0.3)
        w.y -= 4
        if packet.audit.isEmpty { w.para("No edits recorded.", gray: 0.35) }
        for e in packet.audit {
            var what = "\(e.entityKind.title) \(e.entityLabel): \(e.action.rawValue)"
            if e.field != "record" { what += " \(e.field)" }
            if !e.oldValue.isEmpty || !e.newValue.isEmpty { what += ", \(e.oldValue.isEmpty ? "(empty)" : e.oldValue) -> \(e.newValue.isEmpty ? "(empty)" : e.newValue)" }
            if !e.reason.isEmpty { what += ". Reason: \(e.reason)" }
            what += ". By \(e.actorName)"
            if let s = e.serverAt { what += ", server time \(full.string(from: s))" }
            w.fact(full.string(from: e.at), what, size: 8.5, labelWidth: 120)
        }

        let street = packet.propertyAddress.split(separator: ",").first.map(String.init) ?? packet.propertyAddress
        return w.finish(footer: "Claim packet, \(street), \(packet.rangeText). Packet SHA-256 \(fingerprint.prefix(16))")
    }
}
