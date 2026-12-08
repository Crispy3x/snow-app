#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif

/// Ridgeline Ops Pro, phase 6: what the client page shows (service history with photos, invoices with PDFs, quotes) and
/// the automatic emails the server sends (RidgelineCore/CustomerNotices.swift has the rules; server/history.mjs and
/// server/notices.mjs do the rest). Quiet without a server, and never in screenshot mode.
@MainActor private enum CustomerNoticeRun {
    static var running = false
    static var historyTask: Task<Void, Never>?
    /// "<site>|<day>": Drive mode already told the server about this stop today (the server also sends each one once).
    static var onMyWayAsked: Set<String> = []
}

extension AppModel {
    /// The client data and history are sent again at least this often, even unchanged, so the server knows the invoice
    /// data is fresh (it sends no payment reminders from data over 3 days old).
    static let customerNoticeRefreshSeconds: Double = 6 * 3_600
    static let historyChunk = 250
    static let photosPerPass = 40

    /// The owner's phone: invoices, quotes and contacts for every client page, invoice PDFs, the service history with its
    /// photos, and the log of what the server emailed. Runs with the 5-minute checks and after settings change.
    func syncCustomerNotices(force: Bool = false) async {
        guard ScreenshotMode.shot == nil, data.isOwnerSession, serverConfigured, !CustomerNoticeRun.running, !data.portalLinks.isEmpty else { return }
        CustomerNoticeRun.running = true
        defer { CustomerNoticeRun.running = false }
        guard let client = await readyPortalClient() else { return }
        if data.ensureNoticeTokens(now: Date()) { save() }
        let now = Date()
        let stale = { (d: Date?) in d.map { now.timeIntervalSince($0) > Self.customerNoticeRefreshSeconds } ?? true }

        let body = CustomerNotices.clientData(data: data, now: now)
        let hash = CustomerNotices.fingerprint(body)
        if force || hash != data.customerNotices.lastClientDataHash || stale(data.customerNotices.lastClientDataAt) {
            guard (try? await client.putClientData(body)) != nil else { return }
            data.customerNotices.lastClientDataHash = hash
            data.customerNotices.lastClientDataAt = now
            save()
        }

        // A PDF of each invoice the client page lists, so the client can download it (a few per pass).
        for item in CustomerNotices.pdfsToUpload(data: data, limit: 10) {
            guard let pdf = data.invoicePDF(number: item.number) else { continue }
            do { try await client.putInvoicePDF(number: item.number, pdf: pdf.data) } catch { break }
            data.markPortalPDFUploaded(item.key)
            save()
        }

        await publishVisitHistory(client: client, siteIDs: nil, force: force)

        if let page = try? await client.noticeLog(after: data.customerNotices.logCursor), page.cursor != data.customerNotices.logCursor || !page.entries.isEmpty {
            data.applyNoticeLog(page)
            save()
        }
        if data.customerNotices.serviceReport, let status = try? await client.noticeStatus(), status.pendingReports != data.customerNotices.pendingReports {
            data.customerNotices.pendingReports = status.pendingReports
            save()
        }
    }

    /// Sends the service history (all properties, or the ones given) and then the photos the server asks for. From a crew
    /// phone (its crew key) it sends its own visits, without hidden flags or the photo choice, which only the owner makes.
    func publishVisitHistory(client: PortalClient, siteIDs: Set<UUID>?, force: Bool = false) async {
        let crewPhone = !data.isOwnerSession
        let upload = CustomerNotices.historyUpload(data: data, siteIDs: siteIDs, now: Date(), crewPhone: crewPhone)
        guard !upload.visits.isEmpty || (siteIDs == nil && !crewPhone) else { return }
        let hash = CustomerNotices.fingerprint(upload)
        let whole = siteIDs == nil && !crewPhone
        if whole, !force, hash == data.customerNotices.lastHistoryHash,
           let at = data.customerNotices.lastHistoryAt, Date().timeIntervalSince(at) < Self.customerNoticeRefreshSeconds { return }
        var needed: [String] = []
        var start = 0
        repeat {
            let chunk = Array(upload.visits[start..<min(start + Self.historyChunk, upload.visits.count)])
            guard let need = try? await client.putHistory(PortalHistoryUpload(timeZone: upload.timeZone, sharePhotos: upload.sharePhotos, visits: chunk)) else { return }
            needed += need
            start += Self.historyChunk
        } while start < upload.visits.count
        let photosDone = await uploadPortalPhotos(needed, client: client)
        if whole && photosDone {
            data.customerNotices.lastHistoryHash = hash
            data.customerNotices.lastHistoryAt = Date()
            save()
        }
    }

    /// Uploads the photos the server asked for that this phone has, made small (about 1280 px) and re-encoded, which
    /// drops their location and camera details. True when nothing is left to send.
    func uploadPortalPhotos(_ needed: [String], client: PortalClient) async -> Bool {
        guard !needed.isEmpty, let storage = photoStorage else { return true }
        let folder = storage.directory
        let todo = CustomerNotices.photosToUpload(data: data, needed: needed, available: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.filename).path) })
        var done: [String] = []
        var complete = todo.count <= Self.photosPerPass
        for item in todo.prefix(Self.photosPerPass) {
            guard let raw = try? storage.data(for: item.photo) else { continue }         // a swapped file is never sent
            guard let jpeg = await Task.detached(priority: .utility, operation: { Self.portalJPEG(raw) }).value else { continue }
            do {
                try await client.putPhoto(item, jpeg: jpeg)
                done.append(item.id)
            } catch {
                complete = false                                                          // storage full or no signal: later
                break
            }
        }
        if !done.isEmpty {
            data.markPortalPhotosUploaded(done)
            save()
        }
        return complete
    }

    /// A photo for the client page: at most `maxSide` pixels on its long side, JPEG, no metadata.
    nonisolated static func portalJPEG(_ data: Data, maxSide: CGFloat = 1280) -> Data? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.72)
        #else
        return nil
        #endif
    }

    /// After a visit is saved, or its weather came in: send that property's history a few seconds later (so the photos
    /// and the weather stamp are in), from the owner's phone or a crew phone with its crew key.
    func publishVisitHistorySoon(siteIDs: Set<UUID>) {
        guard ScreenshotMode.shot == nil, !siteIDs.isEmpty else { return }
        CustomerNoticeRun.historyTask?.cancel()
        CustomerNoticeRun.historyTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            let client: PortalClient?
            if self.data.isOwnerSession { client = self.serverConfigured ? await self.readyPortalClient() : nil } else { client = self.truckClient() }
            guard let client else { return }
            await self.publishVisitHistory(client: client, siteIDs: siteIDs)
        }
    }

    /// The properties visited in the last day and a half, after the weather was stamped or a sync brought visits in.
    func publishRecentVisitHistory() {
        publishVisitHistorySoon(siteIDs: PortalHistory.recentlyVisitedSites(data: data, now: Date()))
    }

    // MARK: on my way

    /// Drive mode made this stop the next one. The server emails the client only when the business turned "On my way"
    /// on, and once per property per storm or day; this phone asks once a day per stop.
    func noteDriveNextStop(siteID: UUID?, etaSeconds: Double?) {
        guard ScreenshotMode.shot == nil, let siteID else { return }
        let day = Int(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
        let key = "\(siteID.uuidString)|\(day)"
        guard !CustomerNoticeRun.onMyWayAsked.contains(key) else { return }
        CustomerNoticeRun.onMyWayAsked.insert(key)
        Task { _ = await sendOnMyWay(siteID: siteID, etaSeconds: etaSeconds) }
    }

    /// The crew's own button: emails "On my way" now (the server still sends it once). Returns what to tell the crew.
    func sendOnMyWay(siteID: UUID, etaSeconds: Double?) async -> String {
        let client: PortalClient?
        if data.isOwnerSession { client = serverConfigured ? await readyPortalClient() : nil } else { client = truckClient() }
        guard let client else { return "Emails need the client page server. Ask the owner to set it up." }
        let arrival = etaSeconds.flatMap { $0.isFinite && $0 >= 0 && $0 < 5_400 ? Date().addingTimeInterval($0) : nil }
        do {
            let sent = try await client.sendOnMyWay(siteIDs: [siteID], arrival: arrival)
            return sent > 0 ? "On my way email sent to the client." : "No email sent: already sent today, the client gets no emails, or the owner has this email turned off."
        } catch {
            return "Could not reach the server. The text from your phone still works."
        }
    }

    // MARK: the report review queue

    func pendingServiceReports() async -> [PortalPendingReport]? {
        guard serverConfigured, let client = await readyPortalClient(), let list = try? await client.pendingReports() else { return nil }
        if list.count != data.customerNotices.pendingReports { data.customerNotices.pendingReports = list.count; save() }
        return list
    }

    func sendServiceReports(ids: [String], all: Bool = false) async -> String {
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        guard let r = try? await client.sendReports(ids: ids, all: all) else { return "Could not reach the server. Nothing was sent." }
        var text = r.sent == 1 ? "Sent 1 report." : "Sent \(r.sent) reports."
        if r.limited { text += " Today's email limit is reached: the rest wait for tomorrow." }
        await syncCustomerNotices()
        return text
    }

    func skipServiceReports(ids: [String]) async -> String {
        guard let client = await readyPortalClient(), (try? await client.skipReports(ids: ids)) != nil else { return "Could not reach the server." }
        return ids.count == 1 ? "Skipped. That report will not be sent." : "Skipped \(ids.count) reports."
    }

    func customerNoticeStatus() async -> PortalNoticeStatus? {
        guard serverConfigured, let client = await readyPortalClient() else { return nil }
        return try? await client.noticeStatus()
    }
}
#endif
