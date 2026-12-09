import Foundation

// Account sync: everything the business keeps is saved to the owner's account, not only on the phone.
//
// Records (clients, properties, jobs, visits, shifts, invoices, quotes, storms, ...) already went to the account as
// one `records` row each (TeamSync.swift). This file adds the rest:
// - `contract` and `expense` rows (one per contract / expense, revenue access only: they hold prices and money);
// - `visitWeather` rows: the verified weather of a visit (VerifiedWeather.swift), append-only like the visit itself, so a
//   new phone gets the weather of visits older than the weather service's 7 days of history;
// - the business's settings, in a few rows of fixed ids ("sections"), each with its own access:
//     setting       business   name, yard, route settings, timesheet week, quiet hours ... (every member, no money)
//     moneySetting  money      the business profile (payment terms, tax, pay links), labor and salt cost, price list,
//                              late fees (revenue access only)
//     ownerData     office     client page links, website tracker salt, message logs, requests, blasts, deleted
//                              shifts, import history (owner only)
//                   notices    automatic email choices (owner only)
//                   payments   card payment settings (owner only; no keys: Stripe keys live on the server)
//                   quickBooks what QuickBooks has (owner only; the QuickBooks tokens live on the server)
//
// Merging, so nothing typed on a phone is lost:
// - A phone that never sent a section waits for its first pull before sending it (`TeamSyncState.accountPulledAt`): a new
//   or reinstalled phone takes the account's settings instead of pushing its blank ones over them.
// - Section met for the first time with something already set here: the account's values win, lists are joined
//   (nothing on either side is dropped).
// - Section changed here and not sent yet: this phone's values win, lists are joined.
// - Otherwise the pulled section replaces the one here.
// Per-device choices stay on each phone: look (dark/light), phone reminders, notification choices, tips closed.

/// The settings rows. Each has a fixed id (the same on every phone), so a business has one row per section.
public enum AccountSection: String, CaseIterable, Codable, Sendable {
    case business, money, office, notices, payments, quickBooks

    public var kind: SyncKind {
        switch self {
        case .business: return .setting
        case .money: return .moneySetting
        case .office, .notices, .payments, .quickBooks: return .ownerData
        }
    }

    public var id: UUID {
        let n: Int
        switch self {
        case .business: n = 1
        case .money: n = 2
        case .office: n = 3
        case .notices: n = 4
        case .payments: n = 5
        case .quickBooks: n = 6
        }
        return UUID(uuidString: String(format: "A11CE000-0000-4000-8000-%012d", n))!
    }

    public init?(id: UUID) {
        guard let s = AccountSection.allCases.first(where: { $0.id == id }) else { return nil }
        self = s
    }

    public static func sections(of kind: SyncKind) -> [AccountSection] { allCases.filter { $0.kind == kind } }

    /// What it is, in the words the status screen uses.
    public var title: String {
        switch self {
        case .business: return "Business settings"
        case .money: return "Prices and payment terms"
        case .office: return "Client pages and message history"
        case .notices: return "Automatic email choices"
        case .payments: return "Card payment settings"
        case .quickBooks: return "QuickBooks link"
        }
    }
}

// MARK: - Section contents

/// Joins two lists: everything in `winner`, then what only `other` has (by `key`). Nothing is dropped.
func accountUnion<T>(_ winner: [T], _ other: [T], key: (T) -> String) -> [T] {
    var seen = Set(winner.map(key))
    var out = winner
    for item in other where !seen.contains(key(item)) {
        seen.insert(key(item))
        out.append(item)
    }
    return out
}

/// A key from the item's JSON, for logs whose entries have no id.
func accountJSONKey<T: Encodable>(_ value: T) -> String {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys]
    e.dateEncodingStrategy = .iso8601
    return (try? e.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? UUID().uuidString
}

/// The business: nothing about money, readable by every member (a crew phone shows the name, route start and break).
public struct AccountBusinessSettings: Equatable, Codable, Sendable {
    public var companyName = ""
    public var depot: Coordinate?
    public var routeSettings = RouteSettings()
    public var autoCheckInMarksDone = false
    public var timesheetSettings = TimesheetSettings()
    public var broadcastSettings = BroadcastSettings()
    public var crews: [Crew] = []
    public var routes: [Route] = []
    public var adHocStops: [AdHocStop] = []
    public var routeOrders: [SavedRouteOrder] = []

    public init() {}

    public init(_ d: AppData) {
        companyName = d.companyName
        depot = d.depot
        routeSettings = d.routeSettings
        autoCheckInMarksDone = d.autoCheckInMarksDone
        timesheetSettings = d.timesheetSettings
        broadcastSettings = d.broadcastSettings
        crews = d.crews
        routes = d.routes
        adHocStops = d.adHocStops
        routeOrders = d.routeOrders
    }

    public func apply(to d: inout AppData) {
        d.companyName = companyName
        d.depot = depot
        d.routeSettings = routeSettings
        d.autoCheckInMarksDone = autoCheckInMarksDone
        d.timesheetSettings = timesheetSettings
        d.broadcastSettings = broadcastSettings
        d.crews = crews
        d.routes = routes
        d.adHocStops = adHocStops
        d.routeOrders = routeOrders
    }

    static func merged(_ winner: Self, _ other: Self) -> Self {
        var m = winner
        if m.companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { m.companyName = other.companyName }
        if m.depot == nil { m.depot = other.depot }
        m.crews = accountUnion(winner.crews, other.crews) { $0.id.uuidString }
        m.routes = accountUnion(winner.routes, other.routes) { $0.id.uuidString }
        m.adHocStops = accountUnion(winner.adHocStops, other.adHocStops) { $0.id.uuidString }
        m.routeOrders = accountUnion(winner.routeOrders, other.routeOrders) { $0.day }
        return m
    }

    enum CodingKeys: String, CodingKey {
        case companyName, depot, routeSettings, autoCheckInMarksDone, timesheetSettings, broadcastSettings, crews, routes, adHocStops, routeOrders
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        companyName = (try? c.decodeIfPresent(String.self, forKey: .companyName)) ?? ""
        depot = try? c.decodeIfPresent(Coordinate.self, forKey: .depot)
        routeSettings = (try? c.decodeIfPresent(RouteSettings.self, forKey: .routeSettings)) ?? RouteSettings()
        autoCheckInMarksDone = (try? c.decodeIfPresent(Bool.self, forKey: .autoCheckInMarksDone)) ?? false
        timesheetSettings = (try? c.decodeIfPresent(TimesheetSettings.self, forKey: .timesheetSettings)) ?? TimesheetSettings()
        broadcastSettings = (try? c.decodeIfPresent(BroadcastSettings.self, forKey: .broadcastSettings)) ?? BroadcastSettings()
        crews = (try? c.decodeIfPresent([Crew].self, forKey: .crews)) ?? []
        routes = (try? c.decodeIfPresent([Route].self, forKey: .routes)) ?? []
        adHocStops = (try? c.decodeIfPresent([AdHocStop].self, forKey: .adHocStops)) ?? []
        routeOrders = (try? c.decodeIfPresent([SavedRouteOrder].self, forKey: .routeOrders)) ?? []
    }
}

/// Prices and money: revenue access only, never a crew or subcontractor phone.
public struct AccountMoneySettings: Equatable, Codable, Sendable {
    /// The business profile without the per-device choices (look, phone reminders, the plan looked at during sign-up).
    public var profile = BusinessProfile()
    public var laborCostPerHour: Money = .zero
    public var saltCostPerPound: Money = .zero
    public var servicePrices: [ServicePrice]?
    public var lateFeePolicy = LateFeePolicy()

    public init() {}

    public init(_ d: AppData) {
        profile = Self.shared(d.profile)
        laborCostPerHour = d.laborCostPerHour
        saltCostPerPound = d.saltCostPerPound
        servicePrices = d.servicePrices
        lateFeePolicy = d.lateFeePolicy
    }

    /// The profile as it is shared: the choices that belong to one phone are left out.
    static func shared(_ p: BusinessProfile) -> BusinessProfile {
        var copy = p
        copy.appearance = nil
        copy.appearanceMigratedToDarkDefault = nil
        copy.remindersEnabled = nil
        copy.chosenPlan = nil
        return copy
    }

    public func apply(to d: inout AppData) {
        var p = profile
        p.appearance = d.profile.appearance
        p.appearanceMigratedToDarkDefault = d.profile.appearanceMigratedToDarkDefault
        p.remindersEnabled = d.profile.remindersEnabled
        p.chosenPlan = d.profile.chosenPlan
        d.profile = p
        d.laborCostPerHour = laborCostPerHour
        d.saltCostPerPound = saltCostPerPound
        d.servicePrices = servicePrices
        d.lateFeePolicy = lateFeePolicy
    }

    static func merged(_ winner: Self, _ other: Self) -> Self {
        var m = winner
        if m.laborCostPerHour == .zero { m.laborCostPerHour = other.laborCostPerHour }
        if m.saltCostPerPound == .zero { m.saltCostPerPound = other.saltCostPerPound }
        if m.servicePrices == nil { m.servicePrices = other.servicePrices }
        if m.profile.onboardingCompletedAt == nil { m.profile.onboardingCompletedAt = other.profile.onboardingCompletedAt }
        return m
    }

    enum CodingKeys: String, CodingKey { case profile, laborCostPerHour, saltCostPerPound, servicePrices, lateFeePolicy }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profile = (try? c.decodeIfPresent(BusinessProfile.self, forKey: .profile)) ?? BusinessProfile()
        laborCostPerHour = (try? c.decodeIfPresent(Money.self, forKey: .laborCostPerHour)) ?? .zero
        saltCostPerPound = (try? c.decodeIfPresent(Money.self, forKey: .saltCostPerPound)) ?? .zero
        servicePrices = try? c.decodeIfPresent([ServicePrice].self, forKey: .servicePrices)
        lateFeePolicy = (try? c.decodeIfPresent(LateFeePolicy.self, forKey: .lateFeePolicy)) ?? LateFeePolicy()
    }
}

/// The office's records that are not one row each: owner only.
public struct AccountOfficeData: Equatable, Codable, Sendable {
    public var portalLinks: [PortalLink] = []
    public var portalLookupSalt = ""
    public var broadcastLog: [BroadcastRecord] = []
    public var seasonLinkLog: [SeasonLinkRecord] = []
    public var reminderLog: [ReminderRecord] = []
    public var serviceRequests: [ServiceRequest] = []
    public var clientBlasts = ClientBlastState()
    public var deletedTimeEntries: [TimeEntry] = []
    public var importBatches: [BulkImportBatch] = []

    public init() {}

    public init(_ d: AppData) {
        portalLinks = d.portalLinks
        portalLookupSalt = d.portalLookupSalt
        broadcastLog = d.broadcastLog
        seasonLinkLog = d.seasonLinkLog
        reminderLog = d.reminderLog
        serviceRequests = d.serviceRequests
        clientBlasts = d.clientBlasts
        deletedTimeEntries = d.deletedTimeEntries
        importBatches = d.importBatches
    }

    public func apply(to d: inout AppData) {
        d.portalLinks = portalLinks
        d.portalLookupSalt = portalLookupSalt
        d.broadcastLog = broadcastLog
        d.seasonLinkLog = seasonLinkLog
        d.reminderLog = reminderLog
        d.serviceRequests = serviceRequests
        d.clientBlasts = clientBlasts
        d.deletedTimeEntries = deletedTimeEntries
        d.importBatches = importBatches
    }

    static func merged(_ winner: Self, _ other: Self) -> Self {
        var m = winner
        m.portalLinks = accountUnion(winner.portalLinks, other.portalLinks) { $0.siteID.uuidString }
        // The website tracker's hashes are made with the salt: the first one made stays, so published hashes keep working.
        if m.portalLookupSalt.isEmpty { m.portalLookupSalt = other.portalLookupSalt }
        m.broadcastLog = accountUnion(winner.broadcastLog, other.broadcastLog, key: accountJSONKey)
        m.seasonLinkLog = accountUnion(winner.seasonLinkLog, other.seasonLinkLog, key: accountJSONKey)
        m.reminderLog = accountUnion(winner.reminderLog, other.reminderLog, key: accountJSONKey)
        m.serviceRequests = accountUnion(winner.serviceRequests, other.serviceRequests) { $0.id.uuidString }
        m.clientBlasts.history = accountUnion(winner.clientBlasts.history, other.clientBlasts.history, key: accountJSONKey)
        m.clientBlasts.tokens = accountUnion(winner.clientBlasts.tokens, other.clientBlasts.tokens, key: accountJSONKey)
        m.deletedTimeEntries = accountUnion(winner.deletedTimeEntries, other.deletedTimeEntries) { $0.id.uuidString }
        m.importBatches = accountUnion(winner.importBatches, other.importBatches) { $0.id.uuidString }
        return m
    }

    enum CodingKeys: String, CodingKey {
        case portalLinks, portalLookupSalt, broadcastLog, seasonLinkLog, reminderLog, serviceRequests, clientBlasts, deletedTimeEntries, importBatches
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        portalLinks = (try? c.decodeIfPresent([PortalLink].self, forKey: .portalLinks)) ?? []
        portalLookupSalt = (try? c.decodeIfPresent(String.self, forKey: .portalLookupSalt)) ?? ""
        broadcastLog = (try? c.decodeIfPresent([BroadcastRecord].self, forKey: .broadcastLog)) ?? []
        seasonLinkLog = (try? c.decodeIfPresent([SeasonLinkRecord].self, forKey: .seasonLinkLog)) ?? []
        reminderLog = (try? c.decodeIfPresent([ReminderRecord].self, forKey: .reminderLog)) ?? []
        serviceRequests = (try? c.decodeIfPresent([ServiceRequest].self, forKey: .serviceRequests)) ?? []
        clientBlasts = (try? c.decodeIfPresent(ClientBlastState.self, forKey: .clientBlasts)) ?? ClientBlastState()
        deletedTimeEntries = (try? c.decodeIfPresent([TimeEntry].self, forKey: .deletedTimeEntries)) ?? []
        importBatches = (try? c.decodeIfPresent([BulkImportBatch].self, forKey: .importBatches)) ?? []
    }
}

/// The owner's automatic email choices. What was already sent to the server (photo and PDF memory, the email log) stays
/// on each phone: the server keeps it, and a new phone asks again.
public struct AccountNoticeSettings: Equatable, Codable, Sendable {
    public var onMyWay = false
    public var serviceReport = false
    public var reportReview = true
    public var paymentReminders = false
    public var sharePhotos = true
    public var hiddenVisitIDs: [UUID] = []

    public init() {}

    public init(_ d: AppData) {
        let n = d.customerNotices
        onMyWay = n.onMyWay
        serviceReport = n.serviceReport
        reportReview = n.reportReview
        paymentReminders = n.paymentReminders
        sharePhotos = n.sharePhotos
        hiddenVisitIDs = n.hiddenVisitIDs
    }

    public func apply(to d: inout AppData) {
        d.customerNotices.onMyWay = onMyWay
        d.customerNotices.serviceReport = serviceReport
        d.customerNotices.reportReview = reportReview
        d.customerNotices.paymentReminders = paymentReminders
        d.customerNotices.sharePhotos = sharePhotos
        d.customerNotices.hiddenVisitIDs = hiddenVisitIDs
    }

    static func merged(_ winner: Self, _ other: Self) -> Self {
        var m = winner
        m.hiddenVisitIDs = accountUnion(winner.hiddenVisitIDs, other.hiddenVisitIDs) { $0.uuidString }
        return m
    }

    enum CodingKeys: String, CodingKey { case onMyWay, serviceReport, reportReview, paymentReminders, sharePhotos, hiddenVisitIDs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        onMyWay = (try? c.decodeIfPresent(Bool.self, forKey: .onMyWay)) ?? false
        serviceReport = (try? c.decodeIfPresent(Bool.self, forKey: .serviceReport)) ?? false
        reportReview = (try? c.decodeIfPresent(Bool.self, forKey: .reportReview)) ?? true
        paymentReminders = (try? c.decodeIfPresent(Bool.self, forKey: .paymentReminders)) ?? false
        sharePhotos = (try? c.decodeIfPresent(Bool.self, forKey: .sharePhotos)) ?? true
        hiddenVisitIDs = (try? c.decodeIfPresent([UUID].self, forKey: .hiddenVisitIDs)) ?? []
    }
}

// MARK: - Sections in team sync

public enum AccountSync {
    /// The server level of supabase/migrations/0008_account_sync.sql. Below it the new kinds stay on the phone.
    public static let level = 8

    /// The section's JSON as it goes in its row. Sets in the profile are sorted, so the fingerprint is the same every run.
    static func payload(_ section: AccountSection, _ d: AppData) -> JSONValue? {
        let encoder = TeamSync.makeEncoder()
        let raw: Data?
        switch section {
        case .business: raw = try? encoder.encode(AccountBusinessSettings(d))
        case .money: raw = try? encoder.encode(AccountMoneySettings(d))
        case .office: raw = try? encoder.encode(AccountOfficeData(d))
        case .notices: raw = try? encoder.encode(AccountNoticeSettings(d))
        case .payments: raw = try? encoder.encode(d.onlinePayments)
        case .quickBooks: raw = try? encoder.encode(d.quickBooks)
        }
        guard let raw, var value = try? TeamSync.makeDecoder().decode(JSONValue.self, from: raw) else { return nil }
        if section == .money { value = sortedProfileSets(value) }
        return value
    }

    private static func sortedProfileSets(_ value: JSONValue) -> JSONValue {
        guard case .object(var top) = value, case .object(var profile)? = top["profile"] else { return value }
        for key in ["services", "clientTypes"] {
            if case .array(let items)? = profile[key] {
                profile[key] = .array(items.sorted { a, b in
                    if case .string(let x) = a, case .string(let y) = b { return x < y }
                    return false
                })
            }
        }
        top["profile"] = .object(profile)
        return .object(top)
    }

    /// True when this phone holds nothing of its own in the section (a new install's defaults).
    public static func isEmptyHere(_ section: AccountSection, _ d: AppData) -> Bool {
        payload(section, d) == payload(section, AppData())
    }

    /// Puts a pulled section into the data. `mergeWithLocal`: join it with what this phone has (lists joined, nothing
    /// dropped), with this phone's values first when `localWins`. False when the row could not be read.
    @discardableResult
    static func apply(_ section: AccountSection, _ value: JSONValue, to d: inout AppData, mergeWithLocal: Bool, localWins: Bool) -> Bool {
        func read<T: Decodable>(_ t: T.Type) -> T? { TeamSync.decode(t, from: value) }
        switch section {
        case .business:
            guard let remote = read(AccountBusinessSettings.self) else { return false }
            let here = AccountBusinessSettings(d)
            let result = !mergeWithLocal ? remote : (localWins ? AccountBusinessSettings.merged(here, remote) : AccountBusinessSettings.merged(remote, here))
            result.apply(to: &d)
        case .money:
            guard let remote = read(AccountMoneySettings.self) else { return false }
            let here = AccountMoneySettings(d)
            let result = !mergeWithLocal ? remote : (localWins ? AccountMoneySettings.merged(here, remote) : AccountMoneySettings.merged(remote, here))
            result.apply(to: &d)
        case .office:
            guard let remote = read(AccountOfficeData.self) else { return false }
            let here = AccountOfficeData(d)
            let result = !mergeWithLocal ? remote : (localWins ? AccountOfficeData.merged(here, remote) : AccountOfficeData.merged(remote, here))
            result.apply(to: &d)
        case .notices:
            guard let remote = read(AccountNoticeSettings.self) else { return false }
            let here = AccountNoticeSettings(d)
            let result = !mergeWithLocal ? remote : (localWins ? AccountNoticeSettings.merged(here, remote) : AccountNoticeSettings.merged(remote, here))
            result.apply(to: &d)
        case .payments:
            guard let remote = read(OnlinePaymentSettings.self) else { return false }
            var result = remote
            if mergeWithLocal {
                let here = d.onlinePayments
                result = localWins ? here : remote
                let loser = localWins ? remote : here
                result.savedCards.merge(loser.savedCards) { mine, _ in mine }
            }
            d.onlinePayments = result
        case .quickBooks:
            guard let remote = read(QBOSyncState.self) else { return false }
            var result = remote
            if mergeWithLocal {
                let here = d.quickBooks
                result = localWins ? here : remote
                let loser = localWins ? remote : here
                result.sent.merge(loser.sent) { mine, _ in mine }
                result.qboIDs.merge(loser.qboIDs) { mine, _ in mine }
            }
            d.quickBooks = result
        }
        return true
    }
}

// MARK: - Status shown on each phone

/// "Synced", "Waiting to sync" or "Offline", for the crew's phone and the owner's account card.
public struct AccountSyncStatus: Equatable, Sendable {
    public enum Tone: String, Equatable, Sendable { case good, waiting, problem, off }
    public var title: String
    public var detail: String
    public var tone: Tone
    public var icon: String

    /// - `pending`: changes made here not on the account yet (records plus files waiting to upload).
    /// - `offline`: the last try could not reach the server.
    public static func make(linked: Bool, signedIn: Bool, busy: Bool, offline: Bool, pending: Int, lastSyncAt: Date?,
                            lastError: String?, now: Date) -> AccountSyncStatus {
        guard linked else {
            return AccountSyncStatus(title: "Only on this phone", detail: "Sign in to an account so your records are saved and come back on a new phone.",
                                     tone: .off, icon: "iphone")
        }
        let synced = TeamSync.syncedText(lastSyncAt, now: now)
        let waiting = pending == 1 ? "1 change waiting" : "\(pending) changes waiting"
        if !signedIn {
            return AccountSyncStatus(title: "Signed out", detail: pending > 0 ? "\(waiting). Sign in again to send them." : "Sign in again to keep syncing.",
                                     tone: .problem, icon: "person.crop.circle.badge.exclamationmark")
        }
        if busy {
            return AccountSyncStatus(title: "Syncing…", detail: pending > 0 ? "Sending \(waiting.replacingOccurrences(of: " waiting", with: ""))." : synced,
                                     tone: .waiting, icon: "arrow.triangle.2.circlepath")
        }
        if offline {
            return AccountSyncStatus(title: "Offline", detail: pending > 0 ? "\(waiting). Saved on this phone; they go out when you have signal." : "No connection. \(synced).",
                                     tone: .problem, icon: "wifi.slash")
        }
        if pending > 0 {
            return AccountSyncStatus(title: "Waiting to sync", detail: "\(waiting). Sending in a moment.", tone: .waiting, icon: "clock.arrow.circlepath")
        }
        if lastSyncAt == nil {
            return AccountSyncStatus(title: "Not synced yet", detail: "Sending in a moment.", tone: .waiting, icon: "clock.arrow.circlepath")
        }
        let last = synced.replacingOccurrences(of: "Synced", with: "Everything is saved. Last synced")
        return AccountSyncStatus(title: "Synced", detail: last + (lastError.map { ". " + $0 } ?? ""), tone: .good, icon: "checkmark.icloud.fill")
    }
}

extension TeamSync {
    /// How many changes on this phone have not reached the account (rows to push). Files are counted by the upload queue.
    public static func pendingChangeCount(_ data: AppData) -> Int {
        outgoing(data).rows.count
    }

    /// The newest migration level the app knows about.
    public static var latestServerLevel: Int { TeamSync.jobPrivateLevel }

    /// Whether to ask the server again which migrations it has: while it is below the newest level, every 15 minutes.
    public static func needsServerLevelCheck(_ state: TeamSyncState, now: Date) -> Bool {
        guard state.serverLevel < latestServerLevel else { return false }
        guard let checked = state.serverLevelCheckedAt else { return true }
        return now.timeIntervalSince(checked) >= 15 * 60
    }

    /// After a pull: once the server has account sync, this phone has taken the account's settings and may send its own.
    public static func noteAccountPulled(_ state: inout TeamSyncState, now: Date) {
        if state.accountPulledAt == nil && state.serverLevel >= AccountSync.level { state.accountPulledAt = now }
    }
}

// MARK: - Team page: when each person's phone last reached the account

/// One row of the `team_last_seen` RPC (migration 0008).
public struct TeamLastSeen: Equatable, Sendable, Decodable {
    public var memberID: UUID
    public var lastSeenAt: Date?

    public init(memberID: UUID, lastSeenAt: Date?) {
        self.memberID = memberID
        self.lastSeenAt = lastSeenAt
    }

    enum CodingKeys: String, CodingKey { case memberID = "member_id", lastSeenAt = "last_seen_at" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memberID = try c.decode(UUID.self, forKey: .memberID)
        lastSeenAt = (try? c.decodeIfPresent(String.self, forKey: .lastSeenAt)).flatMap { $0.flatMap(TeamSync.parseServerTime) }
    }
}

extension TeamSync {
    /// "Synced 3 min ago from their phone", "Has not signed in on their phone yet", "No login for their own phone".
    public static func memberPhoneText(_ member: TeamMember, state: TeamSyncState?, now: Date) -> String {
        guard let state else { return "Signs in on this phone only" }
        guard state.cloudLogins[member.id.uuidString] != nil else { return "No login for their own phone yet" }
        guard let seen = state.memberLastSeen[member.id.uuidString] else { return "Has not signed in on their phone yet" }
        return syncedText(seen, now: now).replacingOccurrences(of: "Synced", with: "Phone synced")
    }

    /// The owner's phone learns that people signed in on their own phones: invited becomes active (an edit that syncs).
    public static func applyLastSeen(_ rows: [TeamLastSeen], to data: inout AppData) {
        guard data.teamSync != nil else { return }
        for row in rows {
            guard let seen = row.lastSeenAt else { continue }
            data.teamSync?.memberLastSeen[row.memberID.uuidString] = seen
            if let i = data.team.firstIndex(where: { $0.id == row.memberID }), data.team[i].status == .invited {
                data.team[i].status = .active
                if data.team[i].joinedAt == nil { data.team[i].joinedAt = seen }
            }
        }
    }
}

// MARK: - Quick sync after field work

extension TeamSync {
    /// A cheap summary of the field work on this phone: shifts, open shifts, visits and submitted weeks. When it changes
    /// after a save (a clock in or out, a visit, a timesheet sent in), the change goes out after 1 second, not 5.
    public static func fieldPulse(_ d: AppData) -> [Int] {
        [d.timeEntries.count, d.timeEntries.filter { $0.end == nil }.count, d.visitLog.entries.count,
         d.timesheetWeeks.filter { $0.status == .submitted }.count]
    }

    /// Seconds to wait before sending a change: 1 after field work, 5 otherwise (so typing is not sent letter by letter).
    public static func sendDelay(before: [Int]?, after: [Int]) -> Double {
        guard let before else { return 5 }
        return before == after ? 5 : 1
    }

    /// How long to wait before trying again after a round failed: 30 s, 1, 2, 4, then every 5 minutes.
    public static func retryDelay(afterFailures n: Int) -> Double {
        guard n > 0 else { return 30 }
        return min(300, 30 * pow(2, Double(min(n, 8) - 1)))
    }
}

// MARK: - Adding a team member: a username made from the name

extension LoginRules {
    /// "Dana Cole" -> "dana", or "dana.c" / "dana2" when taken. Letters and digits only (accents dropped), 3 to 32
    /// characters, so it works for the person's own phone too. Empty when the name has no usable letters.
    public static func suggestedUsername(forName name: String, taken: Set<String>) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
        let words = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "." })
            .map { String($0.filter { allowed.contains($0) }) }.filter { !$0.isEmpty }
        guard var base = words.first else { return "" }
        if base.count < 3, words.count > 1 { base += words[1] }
        while base.count < 3 { base += "1" }
        base = String(base.prefix(28))
        let taken = Set(taken.map(normalizedUsername))
        if !taken.contains(base) { return base }
        if words.count > 1, let initial = words[1].first, !taken.contains("\(base).\(initial)") { return "\(base).\(initial)" }
        for n in 2...999 where !taken.contains("\(base)\(n)") { return "\(base)\(n)" }
        return ""
    }
}
