import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Ridgeline Ops Pro, phase 6: the client page's service history with photos, invoices and quotes, and automatic customer
// emails (On my way, the service report after a visit, payment reminders) sent by the server (server/history.mjs and
// server/notices.mjs). The rules for who gets what live here so they are tested on Linux; AppModel+CustomerNotices.swift
// only calls them and talks to the server.
//
// Who may get automatic emails: a client (not a lead) who agreed to email, has a valid address, did not ask to stop and
// was not switched off on their client page (`Customer.autoEmailsOff`). Everyone else is never sent to the server.
// Which photos: only before and after photos, never damage, gate or other photos (a gate photo can show a code).

/// What the owner chose for automatic emails and client page photos, plus what this phone already sent to the server.
public struct CustomerNoticeSettings: Equatable, Codable, Sendable {
    /// Email the client when the crew is heading to them (the next stop in Drive mode, or the live arrival times).
    public var onMyWay: Bool = false
    /// Email a report after each visit: time, services, depth, materials, weather, crew first names and photos.
    public var serviceReport: Bool = false
    /// Reports wait for the office to send them (Settings, Automatic emails, Reports to review). Off: they go by themselves.
    public var reportReview: Bool = true
    /// Email reminders 3 days before an invoice is due, on the day, and 7, 14 and 30 days late.
    public var paymentReminders: Bool = false
    /// Before and after photos on client pages and in reports. On unless the owner turns it off.
    public var sharePhotos: Bool = true
    /// Visits the owner took off the client page (and out of reports).
    public var hiddenVisitIDs: [UUID] = []
    /// Photo ids the server already has, so they are not uploaded again (newest last, at most `photoMemory`).
    public var uploadedPhotoIDs: [String] = []
    /// Invoice PDFs already uploaded, as "number|total cents|paid cents", so a changed invoice is uploaded again.
    public var uploadedPDFs: [String] = []
    /// The last client data and history sent, as a fingerprint, so nothing is sent again while nothing changed.
    public var lastClientDataHash: String? = nil
    public var lastClientDataAt: Date? = nil
    public var lastHistoryHash: String? = nil
    public var lastHistoryAt: Date? = nil
    /// The server's log of what went out, copied here so it shows on each client's record.
    public var logCursor: Int? = nil
    public var log: [CustomerNoticeLogEntry] = []
    /// How many reports were waiting for review at the last look (for the badge in Settings).
    public var pendingReports: Int = 0

    public static let photoMemory = 3000
    public static let logLimit = 1000
    public static let pdfMemory = 2000

    public init() {}

    public var anyEmailOn: Bool { onMyWay || serviceReport || paymentReminders }

    private enum CodingKeys: String, CodingKey {
        case onMyWay, serviceReport, reportReview, paymentReminders, sharePhotos, hiddenVisitIDs, uploadedPhotoIDs, uploadedPDFs
        case lastClientDataHash, lastClientDataAt, lastHistoryHash, lastHistoryAt, logCursor, log, pendingReports
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        onMyWay = (try? c.decodeIfPresent(Bool.self, forKey: .onMyWay)) ?? false
        serviceReport = (try? c.decodeIfPresent(Bool.self, forKey: .serviceReport)) ?? false
        reportReview = (try? c.decodeIfPresent(Bool.self, forKey: .reportReview)) ?? true
        paymentReminders = (try? c.decodeIfPresent(Bool.self, forKey: .paymentReminders)) ?? false
        sharePhotos = (try? c.decodeIfPresent(Bool.self, forKey: .sharePhotos)) ?? true
        hiddenVisitIDs = (try? c.decodeIfPresent([UUID].self, forKey: .hiddenVisitIDs)) ?? []
        uploadedPhotoIDs = (try? c.decodeIfPresent([String].self, forKey: .uploadedPhotoIDs)) ?? []
        uploadedPDFs = (try? c.decodeIfPresent([String].self, forKey: .uploadedPDFs)) ?? []
        lastClientDataHash = try? c.decodeIfPresent(String.self, forKey: .lastClientDataHash)
        lastClientDataAt = try? c.decodeIfPresent(Date.self, forKey: .lastClientDataAt)
        lastHistoryHash = try? c.decodeIfPresent(String.self, forKey: .lastHistoryHash)
        lastHistoryAt = try? c.decodeIfPresent(Date.self, forKey: .lastHistoryAt)
        logCursor = try? c.decodeIfPresent(Int.self, forKey: .logCursor)
        log = (try? c.decodeIfPresent([CustomerNoticeLogEntry].self, forKey: .log)) ?? []
        pendingReports = (try? c.decodeIfPresent(Int.self, forKey: .pendingReports)) ?? 0
    }
}

public enum CustomerNoticeKind: String, Codable, CaseIterable, Sendable {
    case onMyWay, report, reminder

    public var title: String {
        switch self {
        case .onMyWay: return "On my way"
        case .report: return "Service report"
        case .reminder: return "Payment reminder"
        }
    }
}

/// One line of the server's log of automatic emails, kept on the client's record.
public struct CustomerNoticeLogEntry: Identifiable, Equatable, Codable, Sendable {
    /// The server's sequence number: unique and increasing.
    public var id: Int
    public var customerID: UUID?
    public var siteID: UUID?
    public var kind: String
    /// sent, failed, pending, skipped or unsubscribed.
    public var status: String
    public var at: Date
    public var subject: String
    public var invoice: String?
    public var stage: String?

    public init(id: Int, customerID: UUID?, siteID: UUID?, kind: String, status: String, at: Date, subject: String = "", invoice: String? = nil, stage: String? = nil) {
        self.id = id
        self.customerID = customerID
        self.siteID = siteID
        self.kind = kind
        self.status = status
        self.at = at
        self.subject = subject
        self.invoice = invoice
        self.stage = stage
    }

    /// "Service report sent", "Payment reminder (7 days late) sent", "On my way not sent: unsubscribed".
    public var title: String {
        var what = CustomerNoticeKind(rawValue: kind)?.title ?? "Email"
        if let stage, let words = CustomerNotices.stageWords[stage] { what += " (\(words))" }
        switch status {
        case "sent": return "\(what) sent"
        case "pending": return "\(what) waiting for review"
        case "skipped": return "\(what) skipped"
        case "unsubscribed": return "\(what) not sent: they unsubscribed"
        default: return "\(what) could not be sent"
        }
    }

    public var isProblem: Bool { status == "failed" || status == "unsubscribed" }
}

// MARK: - What goes to the server

public struct PortalClientDataSettings: Codable, Equatable, Sendable {
    public let onMyWay: Bool
    public let report: Bool
    public let reportReview: Bool
    public let reminders: Bool
    public let sharePhotos: Bool
}

/// A quote on the client page: open ones to sign, signed ones to keep.
public struct PortalQuoteSummary: Codable, Equatable, Sendable {
    public let token: String
    public let number: String
    public let label: String
    public let total: String
    /// open, accepted, declined or expired.
    public let status: String
    public let validUntil: String
}

public struct PortalClientDataPage: Codable, Equatable, Sendable {
    public let token: String
    public let ref: String
    public let label: String
    /// Only for a client who may get automatic emails, and only while one kind is on. Nil leaves them out.
    public let email: String?
    public let unsub: String?
    public let name: String?
    public let bills: [PortalBill]
    public let quotes: [PortalQuoteSummary]
}

/// PUT /v1/portal/client-data: every client page's invoices and quotes, and the contacts for automatic emails.
public struct PortalClientData: Codable, Equatable, Sendable {
    public let company: String
    public let timeZone: String
    public let settings: PortalClientDataSettings
    public let pages: [PortalClientDataPage]
}

public struct PortalHistoryPhoto: Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
}

/// One visit as the client page shows it.
public struct PortalHistoryVisit: Codable, Equatable, Sendable {
    public let id: String
    public let ref: String
    /// Milliseconds since 1970.
    public let at: Int64
    public let doneAt: Int64?
    /// done or skipped.
    public let status: String
    public let reason: String?
    public let services: [String]
    public let depthInches: Double?
    public let materials: String
    public let weather: String
    /// First names only.
    public let crew: [String]
    public let hidden: Bool
    public let photos: [PortalHistoryPhoto]
}

/// PUT /v1/portal/history.
public struct PortalHistoryUpload: Codable, Equatable, Sendable {
    public let timeZone: String
    /// Nil from a crew phone: only the owner's phone decides.
    public let sharePhotos: Bool?
    public let visits: [PortalHistoryVisit]

    public init(timeZone: String, sharePhotos: Bool?, visits: [PortalHistoryVisit]) {
        self.timeZone = timeZone
        self.sharePhotos = sharePhotos
        self.visits = visits
    }
}

/// A photo the server asked for, with what the upload needs.
public struct PortalPhotoUpload: Equatable, Sendable {
    public let id: String
    public let ref: String
    public let visitID: String
    public let kind: String
    public let photo: PhotoRef
}

/// A service report waiting for the office (GET /v1/portal/notices/reports).
public struct PortalPendingReport: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let token: String
    public let visit: String
    public let label: String
    public let readyAt: String
    public let when: String
    public let services: [String]
    public let photos: Int
    public let weather: Bool

    public init(id: String, token: String, visit: String, label: String, readyAt: String, when: String, services: [String], photos: Int, weather: Bool) {
        self.id = id; self.token = token; self.visit = visit; self.label = label; self.readyAt = readyAt
        self.when = when; self.services = services; self.photos = photos; self.weather = weather
    }
}

/// GET /v1/portal/notices/status.
public struct PortalNoticeStatus: Codable, Equatable, Sendable {
    public let emailReady: Bool
    public let contacts: Int
    public let pendingReports: Int
    public let sentToday: Int
    public let dailyCap: Int

    public init(emailReady: Bool, contacts: Int, pendingReports: Int, sentToday: Int, dailyCap: Int) {
        self.emailReady = emailReady; self.contacts = contacts; self.pendingReports = pendingReports
        self.sentToday = sentToday; self.dailyCap = dailyCap
    }
}

/// One entry of GET /v1/portal/notices/log.
public struct PortalNoticeLogWire: Codable, Equatable, Sendable {
    public let seq: Int
    public let at: String
    public let token: String?
    public let kind: String
    public let status: String
    public let subject: String?
    public let visit: String?
    public let invoice: String?
    public let stage: String?

    public init(seq: Int, at: String, token: String?, kind: String, status: String, subject: String? = nil, visit: String? = nil, invoice: String? = nil, stage: String? = nil) {
        self.seq = seq; self.at = at; self.token = token; self.kind = kind; self.status = status
        self.subject = subject; self.visit = visit; self.invoice = invoice; self.stage = stage
    }
}

public struct PortalNoticeLogPage: Codable, Equatable, Sendable {
    public let entries: [PortalNoticeLogWire]
    public let cursor: Int
    public let more: Bool?
}

/// A row in the report review queue: the server's report with the client's name from this phone.
public struct CustomerNoticeReportRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let clientName: String
    public let address: String
    public let when: String
    public let detail: String
}

public enum CustomerNotices {
    public static let stageWords = ["dueSoon": "due soon", "dueToday": "due today", "overdue7": "7 days late", "overdue14": "14 days late", "overdue30": "30 days late"]
    public static let photoKinds: Set<PhotoKind> = [.before, .after]
    public static let maxPhotosPerVisit = 6
    public static let historyDays = 365

    /// May this client get automatic emails at all.
    public static func canEmail(_ c: Customer) -> Bool {
        !c.isLead && !c.emailStopped && c.emailConsent && !c.autoEmailsOff && ContactValidation.isValidEmail(c.email)
    }

    /// Why a client gets no automatic emails, for their page. Nil when they do (or nothing is turned on).
    public static func blocker(_ c: Customer, settings: CustomerNoticeSettings) -> String? {
        guard settings.anyEmailOn else { return nil }
        if c.isLead { return "Leads get no automatic emails." }
        if c.optedOutAt != nil { return "This client asked to stop emails." }
        if c.emailsStoppedAt != nil { return "This client unsubscribed from emails. Their page stays open." }
        if c.autoEmailsOff { return "Switched off for this client." }
        if !ContactValidation.isValidEmail(c.email) { return "Add an email address to send these." }
        if !c.emailConsent { return "Record the client's email consent to send these." }
        return nil
    }

    static func firstName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").first.map(String.init) ?? ""
    }

    /// The pages: every property with a client page whose client did not ask to stop (as on the storm snapshot).
    static func pages(_ data: AppData) -> [(link: PortalLink, site: Site, customer: Customer)] {
        let sites = Dictionary(data.sites.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let customers = Dictionary(data.customers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return data.portalLinks.compactMap { link in
            guard let site = sites[link.siteID], let customer = customers[site.customerID], customer.optedOutAt == nil else { return nil }
            return (link, site, customer)
        }.sorted { $0.link.token < $1.link.token }
    }

    /// The quotes the client page lists for a property: published ones for its client, at that address (or the client's
    /// only property), open or signed.
    static func quotes(for site: Site, customer: Customer, data: AppData, now: Date, timeZone: TimeZone) -> [PortalQuoteSummary] {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        f.timeZone = timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        let onlySite = data.sites.filter { $0.customerID == customer.id }.count == 1
        return data.quotes
            .filter { $0.customerID == customer.id && $0.publicToken != nil && (onlySite || $0.address == site.address) }
            .sorted { $0.createdAt > $1.createdAt }
            .compactMap { q -> PortalQuoteSummary? in
                guard let token = q.publicToken else { return nil }
                let status: String
                switch q.status(now: now) {
                case .accepted: status = "accepted"
                case .declined: status = "declined"
                case .expired: status = "expired"
                case .sent: status = "open"
                case .draft: return nil
                }
                guard status == "open" || status == "accepted" else { return nil }
                let committed = q.effectiveAgreement.committedTotal
                let total = data.profile.portalShowsAmounts && committed.cents > 0 ? committed.formatted(in: data.currency) : ""
                return PortalQuoteSummary(token: token, number: q.number, label: String(q.summary.prefix(140)), total: total, status: status,
                                          validUntil: f.string(from: q.validUntil))
            }
            .prefix(10).map { $0 }
    }

    /// Everything PUT /v1/portal/client-data sends. Contacts only while a kind of email is on, for clients who may get them,
    /// and only with an unsubscribe token (made first with `AppData.ensureNoticeTokens`).
    public static func clientData(data: AppData, now: Date, timeZone: TimeZone = .current) -> PortalClientData {
        let s = data.customerNotices
        // Automatic emails are part of the Crew plan (PlanConfig.swift). Without it the server is told every kind is off and
        // gets no addresses, so it sends nothing; the owner's choices stay saved and come back with the plan.
        let emailsAllowed = data.planAllows(.automaticEmails, now: now)
        let company = data.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = pages(data).map { entry -> PortalClientDataPage in
            let (link, site, customer) = entry
            let token = data.clientBlasts.tokens.first { $0.customerID == customer.id }?.token
            let contact = emailsAllowed && s.anyEmailOn && canEmail(customer) && token != nil
            return PortalClientDataPage(token: link.token, ref: PortalPage.ref(for: site.id), label: site.address,
                                        email: contact ? customer.email : nil, unsub: contact ? token : nil,
                                        name: contact ? firstName(customer.name) : nil,
                                        bills: PortalSnapshotBuilder.bills(for: site, data: data, now: now, timeZone: timeZone),
                                        quotes: quotes(for: site, customer: customer, data: data, now: now, timeZone: timeZone))
        }
        return PortalClientData(company: company.isEmpty ? "Your service crew" : company, timeZone: timeZone.identifier,
                                settings: PortalClientDataSettings(onMyWay: emailsAllowed && s.onMyWay, report: emailsAllowed && s.serviceReport,
                                                                   reportReview: s.reportReview, reminders: emailsAllowed && s.paymentReminders,
                                                                   sharePhotos: s.sharePhotos),
                                pages: list)
    }

    /// A fingerprint of what would be sent, to skip sending the same thing again.
    public static func fingerprint<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return SHA256.hex((try? e.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }

    /// The photo's id on the client page: the same on every phone for the same photo of the same visit, and it says
    /// nothing about the file name.
    public static func photoID(visitID: UUID, photo: PhotoRef) -> String {
        String(SHA256.hex("\(visitID.uuidString.lowercased())|\(photo.sha256)").prefix(32))
    }

    /// The photos a visit may put on the client page: before and after only, at most six, befores first.
    public static func shareablePhotos(_ r: VisitRecord) -> [PhotoRef] {
        let before = r.photos.filter { $0.kind == .before }, after = r.photos.filter { $0.kind == .after }
        return Array((before.prefix(3) + after.prefix(3)).prefix(maxPhotosPerVisit))
    }

    /// The last visits of each property with a client page (or only of `siteIDs`), newest first, 12 per property, from
    /// the past year. A crew phone sends `crewPhone: true`: no hidden flags and no photo choice, which only the owner makes.
    public static func history(data: AppData, siteIDs: Set<UUID>? = nil, now: Date, crewPhone: Bool = false) -> [PortalHistoryVisit] {
        let s = data.customerNotices
        let hidden = Set(s.hiddenVisitIDs)
        let since = now.addingTimeInterval(-Double(historyDays) * 86_400)
        let ms = { (d: Date) -> Int64 in Int64((d.timeIntervalSince1970 * 1000).rounded()) }
        var out: [PortalHistoryVisit] = []
        // The owner's phone sends the properties with a client page; a crew phone has page links of its own (or none), so it
        // sends every property and the server keeps the ones with a page of the business.
        let customersByID = Dictionary(data.customers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let siteList = crewPhone ? data.sites.filter { customersByID[$0.customerID].map { $0.optedOutAt == nil } ?? false } : pages(data).map { $0.site }
        for site in siteList where siteIDs == nil || siteIDs!.contains(site.id) {
            let ref = PortalPage.ref(for: site.id)
            let records = data.visitLog.records(forSite: site.id).filter { $0.arrival >= since && $0.arrival <= now.addingTimeInterval(86_400) }
                .sorted { $0.arrival > $1.arrival }.prefix(PortalHistory.visitsPerProperty)
            for r in records {
                var status = "done"
                var reason: String?
                if case .skipped(let why) = r.status {
                    status = "skipped"
                    reason = r.isCustomerDeclined ? (why.isEmpty ? "Service declined at the property" : "Service declined at the property: \(why)") : why
                }
                var weather = ""
                if let w = data.visitLog.weatherStamp(for: r.id)?.weather, w.isAvailable { weather = VerifiedWeatherText.summary(w) }
                let crew = r.allCrewNames.map(firstName).filter { !$0.isEmpty }
                let photos = shareablePhotos(r).map { PortalHistoryPhoto(id: photoID(visitID: r.id, photo: $0), kind: $0.kind.rawValue) }
                out.append(PortalHistoryVisit(id: r.id.uuidString.lowercased(), ref: ref, at: ms(r.arrival), doneAt: r.departure.map(ms), status: status,
                                              reason: reason, services: r.servicesDone ?? [], depthInches: r.snowDepthInches > 0 ? r.snowDepthInches : nil,
                                              materials: r.billingMaterialEntries.isEmpty ? "" : r.materialSummary, weather: weather,
                                              crew: Array(crew.prefix(6)), hidden: crewPhone ? false : hidden.contains(r.id), photos: photos))
            }
        }
        return out
    }

    public static func historyUpload(data: AppData, siteIDs: Set<UUID>? = nil, now: Date, timeZone: TimeZone = .current, crewPhone: Bool = false) -> PortalHistoryUpload {
        PortalHistoryUpload(timeZone: timeZone.identifier, sharePhotos: crewPhone ? nil : data.customerNotices.sharePhotos,
                            visits: history(data: data, siteIDs: siteIDs, now: now, crewPhone: crewPhone))
    }

    /// The photos to upload: the ones the server asked for that this phone has a file for (by `available`), not uploaded before.
    public static func photosToUpload(data: AppData, needed: [String], available: (PhotoRef) -> Bool) -> [PortalPhotoUpload] {
        let want = Set(needed).subtracting(data.customerNotices.uploadedPhotoIDs)
        guard !want.isEmpty else { return [] }
        var out: [PortalPhotoUpload] = []
        for entry in data.visitLog.entries {
            let r = entry.record
            for p in shareablePhotos(r) {
                let id = photoID(visitID: r.id, photo: p)
                guard want.contains(id), available(p), !out.contains(where: { $0.id == id }) else { continue }
                out.append(PortalPhotoUpload(id: id, ref: PortalPage.ref(for: r.siteID), visitID: r.id.uuidString.lowercased(), kind: p.kind.rawValue, photo: p))
            }
        }
        return out
    }

    /// Sent invoices shown on client pages whose PDF the server does not have in its current form, oldest first.
    public static func pdfsToUpload(data: AppData, limit: Int = 20) -> [(number: String, key: String)] {
        let done = Set(data.customerNotices.uploadedPDFs)
        let paged = Set(pages(data).map { $0.site.id })
        return data.invoices
            .filter { !$0.isVoid && $0.sentAt != nil && paged.contains($0.siteID) }
            .sorted { $0.issueDate < $1.issueDate }
            .map { ($0.number, "\($0.number)|\($0.total.cents)|\($0.paid.cents)") }
            .filter { !done.contains($0.1) }
            .prefix(limit).map { (number: $0.0, key: $0.1) }
    }
}

public enum PortalHistory {
    public static let visitsPerProperty = 12

    /// Properties with a visit in the last `hours` (to send their history again after a weather stamp or a sync).
    public static func recentlyVisitedSites(data: AppData, now: Date, hours: Double = 36) -> Set<UUID> {
        let since = now.addingTimeInterval(-hours * 3600)
        return Set(data.visitLog.entries.map(\.record).filter { $0.arrival >= since }.map(\.siteID))
    }
}

extension AppData {
    /// Gives every client who may get automatic emails an unsubscribe token (the same one email blasts use). True when
    /// one was made, so the caller saves before sending.
    @discardableResult
    public mutating func ensureNoticeTokens(now: Date) -> Bool {
        guard customerNotices.anyEmailOn else { return false }
        let before = clientBlasts.tokens.count
        ensureBlastTokens(for: customers.filter(CustomerNotices.canEmail).map(\.id), now: now)
        return clientBlasts.tokens.count != before
    }

    /// Shows a visit on the client page again, or takes it off (and out of any report not sent yet).
    public mutating func setVisitHiddenOnPortal(_ visitID: UUID, hidden: Bool) {
        customerNotices.hiddenVisitIDs.removeAll { $0 == visitID }
        if hidden { customerNotices.hiddenVisitIDs.append(visitID) }
        customerNotices.lastHistoryHash = nil
    }

    public func isVisitHiddenOnPortal(_ visitID: UUID) -> Bool { customerNotices.hiddenVisitIDs.contains(visitID) }

    public mutating func markPortalPhotosUploaded(_ ids: [String]) {
        var list = customerNotices.uploadedPhotoIDs.filter { !ids.contains($0) } + ids
        if list.count > CustomerNoticeSettings.photoMemory { list.removeFirst(list.count - CustomerNoticeSettings.photoMemory) }
        customerNotices.uploadedPhotoIDs = list
    }

    public mutating func markPortalPDFUploaded(_ key: String) {
        let number = key.split(separator: "|").first.map(String.init) ?? key
        var list = customerNotices.uploadedPDFs.filter { !$0.hasPrefix("\(number)|") } + [key]
        if list.count > CustomerNoticeSettings.pdfMemory { list.removeFirst(list.count - CustomerNoticeSettings.pdfMemory) }
        customerNotices.uploadedPDFs = list
    }

    /// Adds the server's log entries to the clients' records (each once), and keeps the cursor. Returns how many were new.
    @discardableResult
    public mutating func applyNoticeLog(_ page: PortalNoticeLogPage) -> Int {
        var seen = Set(customerNotices.log.map(\.id))
        var added = 0
        for w in page.entries where seen.insert(w.seq).inserted {
            let site: UUID? = w.token.flatMap { self.siteID(forToken: $0) }
            let customerID = site.flatMap { id in self.sites.first { $0.id == id }?.customerID }
            let at = QuoteESign.isoFormatter.date(from: w.at) ?? ISO8601DateFormatter().date(from: w.at) ?? Date()
            customerNotices.log.append(CustomerNoticeLogEntry(id: w.seq, customerID: customerID, siteID: site, kind: w.kind, status: w.status, at: at,
                                                              subject: w.subject ?? "", invoice: w.invoice, stage: w.stage))
            added += 1
        }
        customerNotices.log.sort { $0.id < $1.id }
        if customerNotices.log.count > CustomerNoticeSettings.logLimit { customerNotices.log.removeFirst(customerNotices.log.count - CustomerNoticeSettings.logLimit) }
        customerNotices.logCursor = page.cursor
        return added
    }

    /// A client's automatic emails, newest first.
    public func noticeLog(forCustomer id: UUID) -> [CustomerNoticeLogEntry] {
        customerNotices.log.filter { $0.customerID == id }.sorted { $0.id > $1.id }
    }

    /// The review queue with names from this phone (the server knows only page tokens and addresses).
    public func reportRows(_ reports: [PortalPendingReport]) -> [CustomerNoticeReportRow] {
        reports.map { r in
            let site = siteID(forToken: r.token).flatMap { id in sites.first { $0.id == id } }
            let name = site.flatMap { s in customers.first { $0.id == s.customerID }?.name } ?? ""
            var detail: [String] = []
            if !r.services.isEmpty { detail.append(r.services.joined(separator: ", ")) }
            detail.append(r.photos == 1 ? "1 photo" : "\(r.photos) photos")
            if r.weather { detail.append("weather in") }
            return CustomerNoticeReportRow(id: r.id, clientName: name.isEmpty ? (site?.address ?? r.label) : name, address: site?.address ?? r.label,
                                           when: r.when, detail: detail.joined(separator: " \u{00B7} "))
        }
    }
}

// MARK: - Server calls

extension PortalClient {
    private func rawRequest(_ method: String, _ path: String, query: [URLQueryItem], body: Data, contentType: String) -> URLRequest {
        var c = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 60
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue(contentType, forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        return r
    }

    /// PUT /v1/portal/client-data. Returns how many contacts the server kept and whether it can send email.
    public func putClientData(_ body: PortalClientData) async throws -> (contacts: Int, emailReady: Bool) {
        struct Wire: Decodable { let contacts: Int?; let emailReady: Bool? }
        let data = try await call("PUT", "v1/portal/client-data", body: try JSONEncoder().encode(body))
        let w = try? JSONDecoder().decode(Wire.self, from: data)
        return (w?.contacts ?? 0, w?.emailReady ?? false)
    }

    /// PUT /v1/portal/history. Returns the photo ids the server still needs.
    public func putHistory(_ body: PortalHistoryUpload) async throws -> [String] {
        struct Wire: Decodable { let needPhotos: [String]? }
        let data = try await call("PUT", "v1/portal/history", body: try JSONEncoder().encode(body))
        return (try? JSONDecoder().decode(Wire.self, from: data))?.needPhotos ?? []
    }

    /// PUT /v1/portal/photos/<id>: one JPEG (already made small, without its location). Throws `.server(507)` when the
    /// server's photo storage is full.
    public func putPhoto(_ upload: PortalPhotoUpload, jpeg: Data) async throws {
        let r = rawRequest("PUT", "v1/portal/photos/\(upload.id)", query: [URLQueryItem(name: "ref", value: upload.ref), URLQueryItem(name: "visit", value: upload.visitID),
                                                                           URLQueryItem(name: "kind", value: upload.kind)], body: jpeg, contentType: "image/jpeg")
        let (_, status) = try await client.send(r)
        guard status == 200 else { throw PortalError.server(status) }
    }

    /// PUT /v1/portal/invoice-pdf: the invoice's PDF for the Download link on the client page.
    public func putInvoicePDF(number: String, pdf: Data) async throws {
        let (_, status) = try await client.send(rawRequest("PUT", "v1/portal/invoice-pdf", query: [URLQueryItem(name: "number", value: number)], body: pdf, contentType: "application/pdf"))
        guard status == 200 else { throw PortalError.server(status) }
    }

    public func noticeStatus() async throws -> PortalNoticeStatus {
        let data = try await call("GET", "v1/portal/notices/status")
        guard let s = try? JSONDecoder().decode(PortalNoticeStatus.self, from: data) else { throw PortalError.unreadable }
        return s
    }

    public func noticeLog(after cursor: Int?) async throws -> PortalNoticeLogPage {
        let data = try await call("GET", "v1/portal/notices/log", query: cursor.map { [URLQueryItem(name: "after", value: String(max(0, $0)))] } ?? [])
        guard let page = try? JSONDecoder().decode(PortalNoticeLogPage.self, from: data) else { throw PortalError.unreadable }
        return page
    }

    public func pendingReports() async throws -> [PortalPendingReport] {
        struct Wire: Decodable { let reports: [PortalPendingReport] }
        let data = try await call("GET", "v1/portal/notices/reports")
        guard let w = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        return w.reports
    }

    /// Sends reports from the review queue: the ones listed, or every waiting one. Returns how many went out and whether
    /// today's email limit stopped the rest.
    public func sendReports(ids: [String], all: Bool = false) async throws -> (sent: Int, limited: Bool) {
        struct Body: Encodable { let ids: [String]; let all: Bool }
        struct Wire: Decodable { let sent: Int; let limited: Bool? }
        let data = try await call("POST", "v1/portal/notices/reports/send", body: try JSONEncoder().encode(Body(ids: ids, all: all)))
        guard let w = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        return (w.sent, w.limited ?? false)
    }

    public func skipReports(ids: [String]) async throws {
        struct Body: Encodable { let ids: [String] }
        _ = try await call("POST", "v1/portal/notices/reports/skip", body: try JSONEncoder().encode(Body(ids: ids)))
    }

    /// POST /v1/portal/notices/on-my-way: the crew is heading to these properties (by the app's site id). The server
    /// sends the email only when the business turned it on, and once per property per storm or day. Returns how many went.
    @discardableResult
    public func sendOnMyWay(siteIDs: [UUID], arrival: Date?, timeZone: TimeZone = .current) async throws -> Int {
        struct Body: Encodable { let refs: [String]; let arrival: Int64?; let timeZone: String }
        struct Wire: Decodable { let sent: Int }
        let body = Body(refs: siteIDs.map { PortalPage.ref(for: $0) }, arrival: arrival.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }, timeZone: timeZone.identifier)
        let data = try await call("POST", "v1/portal/notices/on-my-way", body: try JSONEncoder().encode(body))
        return (try? JSONDecoder().decode(Wire.self, from: data))?.sent ?? 0
    }
}
