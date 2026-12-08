#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// Debug builds only: the pictures of verified weather and the claim packet (Ridgeline Ops Pro, phase 5).
/// `proofWeather` is the proof screen with stamped visits, `claimPacket` the range picker, and `claimPacketPDF -uiPage N`
/// shows page N of a packet made from the sample, so the build machine can photograph the PDF itself.
extension ScreenshotMode {
    static let claimShots: Set<String> = ["proofWeather", "claimPacket", "claimPacketPDF"]

    /// `-uiPage 2` for the PDF picture. Pages count from 1.
    static var pdfPage: Int { max(1, UserDefaults.standard.integer(forKey: "uiPage")) }

    /// Sample photos by file name, made when the sample is set up, so their SHA-256 matches the visit record.
    @MainActor static var samplePhotos: [String: Data] = [:]

    /// Three days of history at the first property: a storm with its dispatch forecast and observed weather, a route run with
    /// its GPS trail, a finished visit with photos, salt and verified weather, a locked gate, and a customer who declined.
    @MainActor static func addClaimSamples(_ d: inout AppData) {
        guard let site = d.sites.first, let lat = site.latitude, let lon = site.longitude else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            cal.date(byAdding: .minute, value: hour * 60 + minute, to: cal.date(byAdding: .day, value: day, to: today) ?? today) ?? today
        }
        let here = Coordinate(latitude: (lat * 100).rounded() / 100, longitude: (lon * 100).rounded() / 100)
        let station = VerifiedWeatherStation(id: "KMSP", name: "Minneapolis-St Paul International Airport", latitude: 44.8831,
                                             longitude: -93.2289, distanceMiles: 6.8)

        // The storm, with the forecast saved when it was started and what the weather service observed.
        let stormName = "Alberta clipper"
        let event = StormEvent(name: stormName, start: at(-3, 1), forecastInches: 6)
        d.storms.append(event)
        let forecast = StormDispatchForecast(place: "Minneapolis, MN", retrievedAt: at(-3, 0, 40), savedAt: at(-3, 1),
                                             snowNext24Inches: 6.5, snowNext48Inches: 7, lowF: 18, highF: 27,
                                             alerts: ["Winter Weather Advisory: snow 4 to 7 inches until noon"])
        var run = StormRun(stormID: event.id, stormName: stormName, startedAt: at(-3, 1), expectedInches: 6, siteIDs: [site.id], jobIDs: [],
                           finishedAt: at(-3, 14), dispatchForecast: forecast)
        run.verifiedWeather = StormVerifiedWeather(retrievedAt: at(-3, 15), from: at(-3, 1), to: at(-3, 14), lookup: here, station: station,
                                                   observationCount: 14, precipitationInches: 0.48, minTemperatureF: 21, maxTemperatureF: 28,
                                                   maxSnowDepthInches: 6, conditions: ["Light Snow", "Snow", "Mostly Cloudy"],
                                                   grid: VerifiedWeatherGridEstimate(snowfallInches: 5.6, from: at(-3, 1), to: at(-3, 14), gridID: "MPX/107,71"))
        d.stormRuns.append(run)

        // Before and after photos, stamped like the camera does.
        let before = samplePhoto(title: "BEFORE", time: at(-3, 6, 4), address: site.address, snowy: true)
        let after = samplePhoto(title: "AFTER", time: at(-3, 6, 31), address: site.address, snowy: false)
        var photos: [PhotoRef] = []
        for (data, kind, time) in [(before, PhotoKind.before, at(-3, 6, 4)), (after, PhotoKind.after, at(-3, 6, 31))] {
            guard let data else { continue }
            let ref = PhotoRef.make(imageData: data, kind: kind, capturedAt: time)
            samplePhotos[ref.filename] = data
            photos.append(ref)
        }

        let runID = UUID()
        let done = VisitRecord(siteID: site.id, crewMemberName: "Dana Reyes", stormID: stormName, arrival: at(-3, 6, 2), departure: at(-3, 6, 33),
                               geofence: .inside, snowDepthInches: 6, weatherNote: "Heavy wet snow, still coming down",
                               photos: photos, note: "Fire lane cleared first. Piled snow at the north end.",
                               crewNames: ["Dana Reyes", "Sam Lee"], servicesDone: ["Plow lot", "Shovel walks", "Salt walks and steps"],
                               gpsPoint: VisitGPSPoint(latitude: lat + 0.00004, longitude: lon - 0.00003, accuracyMeters: 5, at: at(-3, 6, 2)),
                               materials: [VisitMaterialEntry(type: .rockSalt, quantity: 150, unit: .pounds, areaSqFt: 9_000)], routeRunID: runID)
        let locked = VisitRecord(siteID: site.id, crewMemberName: "Sam Lee", stormID: "", arrival: at(-2, 7, 10),
                                 status: .skipped(reason: "Gate locked, no answer at the office"))
        let declined = VisitRecord(siteID: site.id, crewMemberName: "Sam Lee", stormID: "", arrival: at(-1, 8, 5), departure: at(-1, 8, 7),
                                   status: .skipped(reason: "Manager said the lot is closed today, no plowing"), outcome: .customerDeclined)
        for r in [done, locked, declined] { d.visitLog.append(r) }

        _ = d.visitLog.attachWeather(VerifiedWeather(
            retrievedAt: at(-3, 6, 36), forTime: at(-3, 6, 2), lookup: here, station: station,
            observation: VerifiedWeatherObservation(observedAt: at(-3, 5, 53), temperatureF: 24.1, precipLastHourInches: 0.06,
                                                    precipLast3HoursInches: 0.17, precipLast6HoursInches: 0.31, snowDepthInches: 5,
                                                    presentWeather: "Snow", windMph: 12),
            grid: VerifiedWeatherGridEstimate(snowfallInches: 5.1, from: at(-3, 1), to: at(-3, 6, 33), gridID: "MPX/107,71")), toVisit: done.id)
        _ = d.visitLog.attachWeather(VerifiedWeather(
            retrievedAt: at(-2, 7, 14), forTime: at(-2, 7, 10), lookup: here, station: station,
            observation: VerifiedWeatherObservation(observedAt: at(-2, 6, 53), temperatureF: 17.6, precipLastHourInches: 0,
                                                    presentWeather: "Partly Cloudy", windMph: 7),
            grid: VerifiedWeatherGridEstimate(snowfallInches: 0, from: at(-2, 0), to: at(-2, 7, 10), gridID: "MPX/107,71")), toVisit: locked.id)
        _ = d.visitLog.attachWeather(.notAvailable("The weather service had no report within 90 minutes of the visit.",
                                                   forTime: at(-1, 8, 5), retrievedAt: at(-1, 8, 9), lookup: here), toVisit: declined.id)

        // The route run that reached the property, with its trail from the yard.
        let yard = d.depot ?? AppData.sampleYard
        var trail: [RouteBreadcrumb] = []
        let steps = 24
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let bend = sin(f * .pi) * 0.006                       // a gentle curve, like streets
            trail.append(RouteBreadcrumb(at: at(-3, 5, 30 + i), latitude: yard.latitude + (lat - yard.latitude) * f + bend,
                                         longitude: yard.longitude + (lon - yard.longitude) * f))
        }
        d.routeRunRecords.append(RouteRunRecord(id: runID, routeName: "Truck 1", day: Self.dayKey(at(-3, 0)), driverNames: ["Dana Reyes"],
                                                startedAt: at(-3, 5, 30), endedAt: at(-3, 9), updatedAt: at(-3, 9),
                                                stops: [RouteRunStopRecord(id: UUID(), siteID: site.id, title: site.address, state: .done,
                                                                           arrivedAt: at(-3, 6, 2), finishedAt: at(-3, 6, 33), visitID: done.id)],
                                                trail: trail, meters: 3_900))

        d.auditLog.append(AuditEntry(at: at(-2, 10), actorName: "Owner", entityKind: .site, entityID: site.id, entityLabel: site.address,
                                     action: .changed, field: "instructions", oldValue: "Clear fire lane first.",
                                     newValue: "Clear fire lane first. Gate code 4411."))
    }

    static func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// A made-up driveway picture with the camera's stamp along the bottom.
    @MainActor static func samplePhoto(title: String, time: Date, address: String, snowy: Bool) -> Data? {
        #if canImport(UIKit)
        let size = CGSize(width: 800, height: 600)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            let g = ctx.cgContext
            UIColor(red: 0.55, green: 0.65, blue: 0.78, alpha: 1).setFill()             // sky
            g.fill(CGRect(x: 0, y: 0, width: 800, height: 260))
            UIColor(red: 0.42, green: 0.36, blue: 0.32, alpha: 1).setFill()             // building
            g.fill(CGRect(x: 420, y: 120, width: 380, height: 200))
            UIColor(white: snowy ? 0.95 : 0.38, alpha: 1).setFill()                     // lot
            g.fill(CGRect(x: 0, y: 260, width: 800, height: 340))
            if !snowy {
                UIColor(white: 0.97, alpha: 1).setFill()                                // banks either side
                g.fill(CGRect(x: 0, y: 260, width: 120, height: 340))
                g.fill(CGRect(x: 680, y: 260, width: 120, height: 340))
                UIColor(white: 0.85, alpha: 1).setStroke()
                g.setLineWidth(6)
                for x in stride(from: 200.0, through: 600.0, by: 100.0) { g.stroke(CGRect(x: x, y: 380, width: 1, height: 120)) }
            }
            UIColor(white: 0, alpha: 0.55).setFill()
            g.fill(CGRect(x: 0, y: 530, width: 800, height: 70))
            let f = DateFormatter()
            f.dateFormat = "MMM d, yyyy h:mm a"
            let stamp = "\(title)  \(f.string(from: time))  \(address)  44.9878, -93.2530"
            (stamp as NSString).draw(at: CGPoint(x: 18, y: 552), withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
                                                                                .foregroundColor: UIColor.white])
        }
        return image.jpegData(compressionQuality: 0.7)
        #else
        return nil
        #endif
    }
}

/// The PDF picture: makes the claim packet from the sample (with the sample photos and the drawn map) and shows one page.
struct ClaimPacketPagePreview: View {
    @Environment(AppModel.self) private var model
    let page: Int
    @State private var picture: Image?
    @State private var pageCount = 0

    var body: some View {
        ZStack {
            Color(white: 0.85).ignoresSafeArea()
            if let picture {
                VStack(spacing: 6) {
                    picture.resizable().scaledToFit().background(Color.white).shadow(radius: 3)
                    Text("Page \(page) of \(pageCount)").font(.caption).foregroundStyle(.black)
                }
                .padding(8)
            } else {
                ProgressView()
            }
        }
        .task { await render() }
    }

    @MainActor private func render() async {
        #if canImport(UIKit) && canImport(PDFKit)
        let data = model.data
        guard let site = data.sites.first else { return }
        let range = ClaimPacketPreset.last7.range(now: Date())
        let photos = ScreenshotMode.samplePhotos
        guard let packet = data.claimPacket(siteID: site.id, from: range.from, to: range.to, now: Date(),
                                            photoCheck: { photos[$0.filename] != nil ? .intact : .missing }) else { return }
        var maps: [UUID: Data] = [:]
        for run in packet.routeRuns { if let jpeg = await ClaimPacketMaker.mapPicture(run) { maps[run.id] = jpeg } }
        var small: [String: Data] = [:]
        for (name, bytes) in photos { small[name] = ClaimPacketMaker.smaller(bytes) ?? bytes }
        let pdf = ClaimPacketPDF.make(packet, photos: small, maps: maps)
        guard let doc = PDFDocument(data: pdf), let p = doc.page(at: min(page, doc.pageCount) - 1) else { return }
        pageCount = doc.pageCount
        let box = p.bounds(for: .mediaBox)
        let ui = p.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
        picture = Image(uiImage: ui)
        #endif
    }
}
#endif
