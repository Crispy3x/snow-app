import Foundation

// The team sync engine: turns AppData into cloud rows and back, remembers what was last synced, and decides what to
// push and what a pulled row may overwrite. Pure and testable; the network part is `TeamSyncRemote` (TeamCloud.swift).
//
// Rules:
// - Each synced item has a fingerprint (SHA-256 of its JSON) saved in `AppData.teamSync` after it was pushed or pulled.
//   An item whose fingerprint differs has a local change to push; an item that vanished locally is a delete
//   (kept in `tombstones` until pushed as a row with deleted = true).
// - A round pushes first, then pulls. A pulled row replaces the local item (last write wins on the server), except while
//   the local item has a change not pushed yet that this login is allowed to push: that change is kept and wins next push.
// - Visits are append-only proof. A pulled visit is added once and never edited or removed (see VisitLog.appendSynced).
// - Audit entries (AuditTrail.swift) are append-only too: pushed once, never deleted, a pulled one is added once (only
//   the server time is filled in later).
// - Phase 1 kinds (invoices, quotes, storms, storm runs, route runs, audit entries, property pricing) are pushed only once
//   the server has migration 0004 (`TeamSyncState.serverLevel`), so a server without it never refuses them.
// - Pricing never reaches the crew: invoices, quotes and property prices (`sitePrivate`) are read only with revenue or
//   quote permissions, on the server (row security) and again here.

// Rows carry their `data` as JSONValue (AssistantTypes.swift), so it can be stored without knowing its type.

/// One row of the `records` table. Pulled rows carry `seq`; pushed rows send only the eight columns the app owns.
public struct SyncRow: Equatable, Sendable, Codable {
    public var businessID: UUID
    public var kind: String
    public var id: UUID
    public var data: JSONValue
    public var deleted: Bool
    public var assignees: [UUID]
    public var siteID: UUID?
    public var customerID: UUID?
    public var seq: Int64?
    public var updatedBy: String?
    /// The server's time for the row (pulled rows only). Never sent: the server sets it.
    public var updatedAt: Date?

    public init(businessID: UUID, kind: String, id: UUID, data: JSONValue, deleted: Bool = false, assignees: [UUID] = [],
                siteID: UUID? = nil, customerID: UUID? = nil, seq: Int64? = nil, updatedBy: String? = nil) {
        self.businessID = businessID
        self.kind = kind
        self.id = id
        self.data = data
        self.deleted = deleted
        self.assignees = assignees
        self.siteID = siteID
        self.customerID = customerID
        self.seq = seq
        self.updatedBy = updatedBy
    }

    public var key: String { TeamSync.key(kind, id) }

    enum CodingKeys: String, CodingKey {
        case businessID = "business_id", kind, id, data, deleted, assignees, siteID = "site_id", customerID = "customer_id", seq
        case updatedBy = "updated_by", updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        kind = try c.decode(String.self, forKey: .kind)
        id = try c.decode(UUID.self, forKey: .id)
        data = try c.decodeIfPresent(JSONValue.self, forKey: .data) ?? .null
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        assignees = try c.decodeIfPresent([UUID].self, forKey: .assignees) ?? []
        siteID = try c.decodeIfPresent(UUID.self, forKey: .siteID)
        customerID = try c.decodeIfPresent(UUID.self, forKey: .customerID)
        seq = try c.decodeIfPresent(Int64.self, forKey: .seq)
        updatedBy = try c.decodeIfPresent(String.self, forKey: .updatedBy)
        updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)).flatMap { $0.flatMap(TeamSync.parseServerTime) }
    }

    /// Exactly the columns of the contract's push body. The server sets updated_by, updated_at and seq.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(businessID.uuidString.lowercased(), forKey: .businessID)
        try c.encode(kind, forKey: .kind)
        try c.encode(id.uuidString.lowercased(), forKey: .id)
        try c.encode(data, forKey: .data)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(assignees.map { $0.uuidString.lowercased() }, forKey: .assignees)
        if let siteID { try c.encode(siteID.uuidString.lowercased(), forKey: .siteID) } else { try c.encodeNil(forKey: .siteID) }
        if let customerID { try c.encode(customerID.uuidString.lowercased(), forKey: .customerID) } else { try c.encodeNil(forKey: .customerID) }
    }
}

/// Synced kinds, in the order pulled rows are applied (people before pay, clients and sites before jobs and visits,
/// sites before their private part).
public enum SyncKind: String, CaseIterable, Codable, Sendable {
    case customer, site, member, memberPay, job, visit, timeEntry
    // Ridgeline Ops Pro, phase 1 (server migration 0004).
    case invoice, quote, storm, stormRun, routeRun, auditEntry, sitePrivate
    // Phase 3 (server migration 0006): who took which stop of a storm (StormDispatch.swift).
    case stopClaim
    // Phase 7 (server migration 0007): stops sent to a subcontractor (Subcontractors.swift), their pay statement and the
    // payments made to them (SubPay.swift), and weekly timesheet approvals (TimesheetApproval.swift).
    case subRoute, subStatement, subPayment, timesheetWeek
    // Account sync (server migration 0008, AccountSync.swift): contracts and expenses (revenue access), the verified
    // weather of each visit (append-only), and the business's settings in a few rows of fixed ids.
    case contract, expense, visitWeather, setting, moneySetting, ownerData
    // Security review (server migration 0009, JobPrivate.swift): a job's prices and billed visits, out of the job row.
    case jobPrivate

    /// The kinds synced since team sync first shipped (migration 0001).
    public static let roundOne: Set<SyncKind> = [.customer, .site, .member, .memberPay, .job, .visit, .timeEntry]

    /// The server migration level a kind needs before it is pushed.
    public var requiredServerLevel: Int {
        if SyncKind.roundOne.contains(self) { return 0 }
        switch self {
        case .stopClaim: return TeamSync.stormDispatchLevel
        case .subRoute, .subStatement, .subPayment, .timesheetWeek: return TeamSync.subcontractorLevel
        case .contract, .expense, .visitWeather, .setting, .moneySetting, .ownerData: return AccountSync.level
        case .jobPrivate: return TeamSync.jobPrivateLevel
        default: return TeamSync.proFoundationLevel
        }
    }

    /// Kinds the office's phone works out from other records (never typed): a sub's route cards and pay statement.
    /// Only phones that see everything they are made from send them; a subcontractor's phone keeps the ones it receives.
    public var isDerived: Bool { self == .subRoute || self == .subStatement }

    /// The only kinds a subcontractor's phone sends or receives. Everything else (clients, properties, jobs, prices,
    /// invoices, storms of the whole business, other people's pay) never reaches it.
    public static let subcontractorKinds: Set<SyncKind> = [.member, .visit, .timeEntry, .routeRun, .stopClaim, .subRoute, .subStatement, .timesheetWeek]
    /// Of those, what a subcontractor's phone may send.
    public static let subcontractorWritable: Set<SyncKind> = [.visit, .timeEntry, .routeRun, .stopClaim, .timesheetWeek]

    /// Append-only kinds: pushed once, never deleted, never overwritten by a pull.
    public var isAppendOnly: Bool { self == .visit || self == .auditEntry || self == .visitWeather }

    /// Settings rows of fixed ids (AccountSection): merged on pull, never deleted.
    public var isAccountSection: Bool { self == .setting || self == .moneySetting || self == .ownerData }
}

/// What a `memberPay` row holds: pay is kept out of the `member` row, which every employee can read.
/// It also carries the time clock PIN hash (ClockPIN.swift): a 4-digit PIN's hash must not reach every employee.
/// Nil fields are left out of the JSON, so rows without a PIN look exactly as they did before PINs existed.
public struct MemberPay: Equatable, Codable, Sendable {
    public var memberID: UUID
    public var hourlyRate: Money?
    public var pinHash: String?
    public var pinSalt: String?
    public var pinIterations: Int?
    /// How a subcontractor is paid (phase 7). Left out when nil, so other rows keep their bytes.
    public var subPay: SubPayTerms?
    public init(memberID: UUID, hourlyRate: Money?, pinHash: String? = nil, pinSalt: String? = nil, pinIterations: Int? = nil,
                subPay: SubPayTerms? = nil) {
        self.memberID = memberID
        self.hourlyRate = hourlyRate
        self.pinHash = pinHash
        self.pinSalt = pinSalt
        self.pinIterations = pinIterations
        self.subPay = subPay
    }

    init(_ m: TeamMember) {
        self.init(memberID: m.id, hourlyRate: m.hourlyRate, pinHash: m.pinHash, pinSalt: m.pinSalt, pinIterations: m.pinIterations,
                  subPay: m.subPayTerms)
    }

    /// Nothing private set: no pay and no PIN.
    var isEmpty: Bool { hourlyRate == nil && pinHash == nil && subPay == nil }
}

/// This device's link to a team sync business. Saved in AppData; holds no password and no token.
public struct TeamSyncState: Equatable, Codable, Sendable {
    public var businessID: UUID
    public var businessName: String = ""
    /// "owner", or the TeamRole raw value of the employee signed in on this device.
    public var role: String = "owner"
    /// For an employee: which TeamMember they are.
    public var memberID: UUID?
    /// For an employee: Permission raw values from their membership.
    public var permissions: [String] = []
    public var disabled = false
    /// The cloud login: the owner's email or the employee's username.
    public var login: String = ""
    /// Highest `seq` pulled so far.
    public var cursor: Int64 = 0
    /// Which set of kinds the cursor covers. When the app syncs more kinds, the cursor starts over.
    public var kindsVersion: Int = TeamSync.kindsVersion
    /// "kind/id" -> fingerprint of the item as last pushed or pulled.
    public var fingerprints: [String: String] = [:]
    /// "kind/id" -> when the item was found deleted here. Pushed as deleted rows, then dropped.
    public var tombstones: [String: Date] = [:]
    public var lastSyncAt: Date?
    public var lastError: String?
    /// Owner side: team member id (uuidString) -> username of their cloud login.
    public var cloudLogins: [String: String] = [:]
    /// Owner side: member id -> role, permissions and on/off as last sent to the `team` function.
    public var accessSent: [String: String] = [:]
    /// Saved routes (RouteSync.swift): route id -> its updatedAt as last pushed or pulled.
    public var routesSynced: [String: Date] = [:]
    /// Saved routes deleted here: route id -> when. Pushed as deleted rows, then dropped.
    public var routeTombstones: [String: Date] = [:]
    /// Which server migrations this business has (0 = team sync round 1; 4 = 0004_pro_foundation.sql). Checked by the app
    /// with the `ridgeline_schema_level` function; kinds that need a higher level stay on this phone until then.
    public var serverLevel: Int = 0
    public var serverLevelCheckedAt: Date?
    /// When this phone first pulled from a server with account sync (AccountSync.swift). Until then it sends none of its
    /// settings, so a new phone takes the account's instead of pushing blank ones over them.
    public var accountPulledAt: Date?
    /// Owner side: member id (uuidString) -> when their own phone last reached the account (`team_last_seen`).
    public var memberLastSeen: [String: Date] = [:]

    public init(businessID: UUID, businessName: String = "", role: String = "owner", memberID: UUID? = nil, login: String = "") {
        self.businessID = businessID
        self.businessName = businessName
        self.role = role
        self.memberID = memberID
        self.login = login
    }

    public var isOwner: Bool { role == "owner" }

    enum CodingKeys: String, CodingKey {
        case businessID, businessName, role, memberID, permissions, disabled, login, cursor, kindsVersion, fingerprints, tombstones
        case lastSyncAt, lastError, cloudLogins, accessSent, routesSynced, routeTombstones, serverLevel, serverLevelCheckedAt
        case accountPulledAt, memberLastSeen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        businessName = try c.decodeIfPresent(String.self, forKey: .businessName) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? "owner"
        memberID = try c.decodeIfPresent(UUID.self, forKey: .memberID)
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        login = try c.decodeIfPresent(String.self, forKey: .login) ?? ""
        cursor = try c.decodeIfPresent(Int64.self, forKey: .cursor) ?? 0
        kindsVersion = try c.decodeIfPresent(Int.self, forKey: .kindsVersion) ?? 0
        fingerprints = try c.decodeIfPresent([String: String].self, forKey: .fingerprints) ?? [:]
        tombstones = try c.decodeIfPresent([String: Date].self, forKey: .tombstones) ?? [:]
        lastSyncAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        cloudLogins = try c.decodeIfPresent([String: String].self, forKey: .cloudLogins) ?? [:]
        accessSent = try c.decodeIfPresent([String: String].self, forKey: .accessSent) ?? [:]
        routesSynced = (try? c.decodeIfPresent([String: Date].self, forKey: .routesSynced)) ?? [:]
        routeTombstones = (try? c.decodeIfPresent([String: Date].self, forKey: .routeTombstones)) ?? [:]
        serverLevel = (try? c.decodeIfPresent(Int.self, forKey: .serverLevel)) ?? 0
        serverLevelCheckedAt = try? c.decodeIfPresent(Date.self, forKey: .serverLevelCheckedAt)
        accountPulledAt = try? c.decodeIfPresent(Date.self, forKey: .accountPulledAt)
        memberLastSeen = (try? c.decodeIfPresent([String: Date].self, forKey: .memberLastSeen)) ?? [:]
    }

    /// After restoring a backup: keep the link, forget what was synced, so the backup's items are pushed and the
    /// rest comes back from the cloud (nothing is deleted because it is missing from the backup).
    public func resetForRestore() -> TeamSyncState {
        var copy = self
        copy.cursor = 0
        copy.fingerprints = [:]
        copy.tombstones = [:]
        copy.routesSynced = [:]
        copy.routeTombstones = [:]
        copy.lastError = nil
        return copy
    }
}

/// Who is pushing, and so which rows the row security will accept. Rows it would refuse are not sent.
public struct SyncWriter: Equatable, Sendable {
    public var isOwner: Bool
    public var memberID: UUID?
    public var permissions: Set<Permission>
    public var disabled: Bool
    /// A subcontractor's login (phase 7): only `SyncKind.subcontractorKinds`, and only what their role may do.
    public var isSubcontractor: Bool = false

    public static let owner = SyncWriter(isOwner: true, memberID: nil, permissions: Set(Permission.allCases), disabled: false)

    public init(isOwner: Bool, memberID: UUID?, permissions: Set<Permission>, disabled: Bool, isSubcontractor: Bool = false) {
        self.isOwner = isOwner
        self.memberID = memberID
        self.isSubcontractor = isSubcontractor && !isOwner
        self.permissions = self.isSubcontractor ? permissions.intersection(TeamRole.subcontractorPermissions) : permissions
        self.disabled = disabled
    }

    public init(state: TeamSyncState) {
        if state.isOwner {
            self = .owner
        } else {
            self = SyncWriter(isOwner: false, memberID: state.memberID,
                              permissions: Set(state.permissions.compactMap { Permission(rawValue: $0) }), disabled: state.disabled,
                              isSubcontractor: state.role == TeamRole.subcontractor.rawValue)
        }
    }

    /// `existing`: the row was synced before. A crew member who only logs visits may change an existing job assigned to
    /// them (its status), never create or delete one.
    /// `entity`: for an audit entry, the kind of record it is about.
    public func mayWrite(_ kind: SyncKind, assignees: [UUID] = [], existing: Bool = true, deleting: Bool = false,
                         entity: AuditEntityKind? = nil) -> Bool {
        if disabled { return false }
        if kind.isAppendOnly && deleting { return false }
        if isOwner { return true }
        if isSubcontractor && !SyncKind.subcontractorWritable.contains(kind) { return false }
        let p = permissions
        switch kind {
        case .customer, .site: return p.contains(.editClients)
        case .job:
            if p.contains(.editJobs) { return true }
            guard p.contains(.logVisits), existing, !deleting, let me = memberID else { return false }
            return assignees.contains(me)
        case .visit: return p.contains(.logVisits)
        case .timeEntry: return p.contains(.useTimeClock) || p.contains(.manageTeam)
        case .member, .memberPay: return p.contains(.manageTeam)
        case .invoice: return p.contains(.viewRevenue)
        case .quote: return p.contains(.editQuotes)
        case .sitePrivate: return p.contains(.viewRevenue) || p.contains(.editQuotes)
        case .storm, .stormRun: return p.contains(.editJobs)
        case .stopClaim:
            // A driver claims stops for themselves only (the server checks the claim names them too).
            if p.contains(.editJobs) { return true }
            guard p.contains(.logVisits), let me = memberID else { return false }
            return assignees == [me]
        case .routeRun:
            if p.contains(.editJobs) { return true }
            guard p.contains(.logVisits), let me = memberID else { return false }
            return assignees.contains(me)
        case .auditEntry:
            switch entity ?? .other {
            case .invoice: return p.contains(.viewRevenue)
            case .quote: return p.contains(.editQuotes) || p.contains(.viewRevenue)
            case .customer, .site: return p.contains(.editClients)
            case .sitePrivate: return p.contains(.viewRevenue) || p.contains(.editQuotes)
            case .storm: return p.contains(.editJobs)
            case .timesheet: return p.contains(.manageTeam)
            case .subPayment: return p.contains(.viewRevenue) || p.contains(.manageTeam)
            case .other: return false
            }
        case .subRoute: return p.contains(.editJobs)
        case .subStatement, .subPayment: return p.contains(.viewRevenue) || p.contains(.manageTeam)
        case .timesheetWeek:
            // Team managers approve; the person submits their own week (the server allows only "submitted" from them).
            if p.contains(.manageTeam) { return true }
            guard p.contains(.useTimeClock), let me = memberID else { return false }
            return assignees.contains(me)
        case .contract, .expense, .jobPrivate: return p.contains(.viewRevenue)
        case .visitWeather: return p.contains(.logVisits)
        case .setting: return p.contains(.manageSettings)
        case .moneySetting: return p.contains(.manageSettings) && p.contains(.viewRevenue)
        case .ownerData: return false
        }
    }

    /// Whether this phone works out the derived kinds (a sub's route cards and statements) and sends them: it must see
    /// everything they are made from, so two office phones do not send different versions.
    public func mayDerive(_ kind: SyncKind) -> Bool {
        guard kind.isDerived, !disabled, !isSubcontractor else { return false }
        if isOwner { return true }
        let p = permissions
        switch kind {
        case .subRoute: return p.contains(.editJobs) && p.contains(.viewClients) && p.contains(.viewAllJobs)
        case .subStatement: return (p.contains(.viewRevenue) || p.contains(.manageTeam)) && p.contains(.viewAllJobs)
        default: return false
        }
    }

    /// Whether this login may hold a pulled row of this kind. Row security already filters on the server; this is the
    /// same rule again on the phone, so pricing never lands on a crew phone even if a server policy were wrong.
    public func mayRead(_ kind: SyncKind, entity: AuditEntityKind? = nil) -> Bool {
        if isOwner { return true }
        if isSubcontractor { return SyncKind.subcontractorKinds.contains(kind) }
        let p = permissions
        let seesQuotes = p.contains(.viewQuotes) || p.contains(.editQuotes) || p.contains(.viewRevenue)
        switch kind {
        case .invoice: return p.contains(.viewRevenue)
        case .quote, .sitePrivate: return seesQuotes
        case .auditEntry:
            switch entity ?? .other {
            case .invoice: return p.contains(.viewRevenue)
            case .quote, .sitePrivate: return seesQuotes
            case .customer, .site: return p.contains(.viewClients) || p.contains(.editClients)
            case .storm: return true
            case .timesheet: return p.contains(.viewTeam) || p.contains(.manageTeam)
            case .subPayment: return p.contains(.viewRevenue) || p.contains(.manageTeam)
            case .other: return false
            }
        case .subPayment: return p.contains(.viewRevenue) || p.contains(.manageTeam)
        case .contract, .expense, .moneySetting, .jobPrivate: return p.contains(.viewRevenue)
        case .ownerData: return false
        default: return true
        }
    }
}

public enum TeamSync {
    /// Bump when the app starts syncing more kinds, so devices pull everything again.
    public static let kindsVersion = 5
    /// The server level of supabase/migrations/0004_pro_foundation.sql.
    public static let proFoundationLevel = 4
    /// The server level of supabase/migrations/0006_storms_dispatch.sql (stop claims and crew locations).
    public static let stormDispatchLevel = 6
    /// The server level of supabase/migrations/0007_subcontractors.sql (subcontractors, their pay, timesheet approvals).
    public static let subcontractorLevel = 7

    /// Postgres timestamps as PostgREST sends them ("2026-12-07T19:30:54.123456+00:00"); nil when unreadable.
    public static func parseServerTime(_ text: String) -> Date? {
        var t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "T")
        // Keep at most 3 fraction digits, which ISO8601DateFormatter reads everywhere.
        if let dot = t.firstIndex(of: "."), let tIndex = t.firstIndex(of: "T"), dot > tIndex {
            let afterDot = t[t.index(after: dot)...]
            let digits = afterDot.prefix { $0.isNumber }
            let rest = afterDot.dropFirst(digits.count)
            t = String(t[..<dot]) + "." + String((digits + "000").prefix(3)) + rest
        }
        if t.hasSuffix("+00") { t += ":00" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: t)
    }

    public static func key(_ kind: String, _ id: UUID) -> String { "\(kind)/\(id.uuidString.lowercased())" }
    public static func key(_ kind: SyncKind, _ id: UUID) -> String { key(kind.rawValue, id) }

    static func parse(_ key: String) -> (kind: SyncKind, id: UUID)? {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = SyncKind(rawValue: parts[0]), let id = UUID(uuidString: parts[1]) else { return nil }
        return (kind, id)
    }

    // MARK: encoding

    static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func hexDigest(_ data: Data) -> String {
        SHA256.hash([UInt8](data)).map { String(format: "%02x", $0) }.joined()
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) -> T? {
        guard let raw = try? JSONEncoder().encode(value) else { return nil }
        return try? makeDecoder().decode(type, from: raw)
    }

    /// The member as it goes in its row: no pay, no PIN hash, no PIN lock.
    static func publicMember(_ m: TeamMember) -> TeamMember {
        var copy = m
        copy.hourlyRate = nil
        copy.pinHash = nil
        copy.pinSalt = nil
        copy.pinIterations = nil
        copy.pinLockout = nil
        copy.subPayTerms = nil
        return copy
    }

    /// Permissions are a Set, whose JSON order changes from run to run, so the fingerprint uses them sorted.
    private struct MemberPrint: Encodable {
        let member: TeamMember
        let permissions: [String]
    }

    public static func memberFingerprint(_ m: TeamMember) -> String {
        var bare = publicMember(m)
        let perms = bare.permissions.map(\.rawValue).sorted()
        bare.permissions = []
        guard let data = try? makeEncoder().encode(MemberPrint(member: bare, permissions: perms)) else { return "" }
        return hexDigest(data)
    }

    /// Role, permissions and on/off: what the `team` function's set_access carries.
    public static func accessFingerprint(_ m: TeamMember) -> String {
        "\(m.role.rawValue)|\(m.permissions.map(\.rawValue).sorted().joined(separator: ","))|\(m.status == .disabled)"
    }

    // MARK: local items

    /// One syncable item as it stands on this device.
    public struct LocalItem: Sendable {
        public let kind: SyncKind
        public let id: UUID
        public let fingerprint: String
        let json: Data
        public let assignees: [UUID]
        public let siteID: UUID?
        public let customerID: UUID?
        /// For an audit entry: what it is about (decides who may write and read it).
        public var entity: AuditEntityKind? = nil
        public var key: String { TeamSync.key(kind, id) }
    }

    private static func item<T: Encodable>(_ kind: SyncKind, _ id: UUID, _ value: T, assignees: [UUID] = [], siteID: UUID? = nil,
                                           customerID: UUID? = nil, fingerprint: String? = nil, entity: AuditEntityKind? = nil) -> LocalItem? {
        guard let json = try? makeEncoder().encode(value) else { return nil }
        return LocalItem(kind: kind, id: id, fingerprint: fingerprint ?? hexDigest(json), json: json, assignees: assignees,
                         siteID: siteID, customerID: customerID, entity: entity)
    }

    /// Every synced item on this device, built for one kind or all.
    public static func localItems(_ data: AppData, only kinds: Set<SyncKind> = Set(SyncKind.allCases), id onlyID: UUID? = nil) -> [LocalItem] {
        var out: [LocalItem] = []
        let siteOwner = Dictionary(data.sites.map { ($0.id, $0.customerID) }, uniquingKeysWith: { a, _ in a })
        func wanted(_ id: UUID) -> Bool { onlyID == nil || onlyID == id }
        if kinds.contains(.customer) {
            for c in data.customers where wanted(c.id) { if let i = item(.customer, c.id, c, customerID: c.id) { out.append(i) } }
        }
        if kinds.contains(.site) {
            // Prices and contract documents never go in the site row, which crew phones can read (see `.sitePrivate`).
            for s in data.sites where wanted(s.id) { if let i = item(.site, s.id, s.publicCopy, siteID: s.id, customerID: s.customerID) { out.append(i) } }
        }
        if kinds.contains(.member) {
            for m in data.team where wanted(m.id) {
                if let i = item(.member, m.id, publicMember(m), fingerprint: memberFingerprint(m)) { out.append(i) }
            }
        }
        if kinds.contains(.memberPay) {
            for m in data.team where wanted(m.id) {
                if let i = item(.memberPay, m.id, MemberPay(m)) { out.append(i) }
            }
        }
        let splitPrices = splitsJobPrices(data)
        if kinds.contains(.job) {
            for j in data.jobs where wanted(j.id) {
                let customer = j.customerID ?? j.siteID.flatMap { siteOwner[$0] }
                // Once the server has 0009, prices never go in the job row, which assigned crew can read (see `.jobPrivate`).
                let row = splitPrices ? j.publicCopy : j
                if let i = item(.job, j.id, row, assignees: j.assigneeIDs, siteID: j.siteID, customerID: customer) { out.append(i) }
            }
        }
        if kinds.contains(.jobPrivate) && splitPrices {
            for j in data.jobs where wanted(j.id) {
                let customer = j.customerID ?? j.siteID.flatMap { siteOwner[$0] }
                if let i = item(.jobPrivate, j.id, j.privateDetails, siteID: j.siteID, customerID: customer) { out.append(i) }
            }
        }
        if kinds.contains(.visit) {
            for e in data.visitLog.entries where wanted(e.record.id) {
                let r = e.record
                if let i = item(.visit, r.id, r, siteID: r.siteID, customerID: siteOwner[r.siteID]) { out.append(i) }
            }
        }
        if kinds.contains(.timeEntry) {
            for t in data.timeEntries where wanted(t.id) {
                // The person and the lead who clocked them in can both read and close the shift (0005_crew_clock.sql).
                var people: [UUID] = []
                for p in [t.memberID, t.crewLeadID].compactMap({ $0 }) where !people.contains(p) { people.append(p) }
                if let i = item(.timeEntry, t.id, t, assignees: people, siteID: t.siteID, customerID: t.siteID.flatMap { siteOwner[$0] }) { out.append(i) }
            }
        }
        if kinds.contains(.invoice) {
            for v in data.invoices where wanted(v.id) {
                if let i = item(.invoice, v.id, v, siteID: v.siteID, customerID: v.customerID) { out.append(i) }
            }
        }
        if kinds.contains(.quote) {
            for q in data.quotes where wanted(q.id) { if let i = item(.quote, q.id, q, customerID: q.customerID) { out.append(i) } }
        }
        if kinds.contains(.storm) {
            for st in data.storms where wanted(st.id) { if let i = item(.storm, st.id, st) { out.append(i) } }
        }
        if kinds.contains(.stormRun) {
            for r in data.stormRuns where wanted(r.id) { if let i = item(.stormRun, r.id, r) { out.append(i) } }
        }
        if kinds.contains(.routeRun) {
            for r in data.routeRunRecords where wanted(r.id) { if let i = item(.routeRun, r.id, r, assignees: r.driverIDs) { out.append(i) } }
        }
        if kinds.contains(.auditEntry) {
            for e in data.auditLog where wanted(e.id) {
                let customer: UUID? = e.entityKind == .customer ? e.entityID : nil
                let site: UUID? = e.entityKind == .site || e.entityKind == .sitePrivate ? e.entityID : nil
                if let i = item(.auditEntry, e.id, e, siteID: site, customerID: customer ?? site.flatMap { siteOwner[$0] }, entity: e.entityKind) {
                    out.append(i)
                }
            }
        }
        if kinds.contains(.stopClaim) {
            for c in data.stormStopClaims where wanted(c.id) {
                if let i = item(.stopClaim, c.id, c, assignees: c.memberID.map { [$0] } ?? [], siteID: c.siteID, customerID: siteOwner[c.siteID]) {
                    out.append(i)
                }
            }
        }
        if kinds.contains(.sitePrivate) {
            for s in data.sites where wanted(s.id) {
                if let i = item(.sitePrivate, s.id, s.privateDetails, siteID: s.id, customerID: s.customerID) { out.append(i) }
            }
        }
        let writer = writer(for: data)
        if kinds.contains(.subRoute) && writer.mayDerive(.subRoute) {
            for c in data.derivedSubRouteCards() where wanted(c.id) {
                if let i = item(.subRoute, c.id, c, assignees: [c.memberID]) { out.append(i) }
            }
        }
        if kinds.contains(.subStatement) && writer.mayDerive(.subStatement) {
            for m in data.subcontractors where wanted(m.id) {
                guard let st = data.subStatement(memberID: m.id) else { continue }
                if let i = item(.subStatement, m.id, st, assignees: [m.id]) { out.append(i) }
            }
        }
        if kinds.contains(.subPayment) {
            for p in data.subPayments where wanted(p.id) { if let i = item(.subPayment, p.id, p, assignees: [p.memberID]) { out.append(i) } }
        }
        if kinds.contains(.timesheetWeek) {
            for w in data.timesheetWeeks where wanted(w.id) {
                if let i = item(.timesheetWeek, w.id, w, assignees: w.memberID.map { [$0] } ?? []) { out.append(i) }
            }
        }
        if kinds.contains(.contract) {
            for c in data.contracts where wanted(c.id) {
                if let i = item(.contract, c.id, c, siteID: c.siteID, customerID: siteOwner[c.siteID]) { out.append(i) }
            }
        }
        if kinds.contains(.expense) {
            for e in data.expenses where wanted(e.id) { if let i = item(.expense, e.id, e) { out.append(i) } }
        }
        if kinds.contains(.visitWeather) {
            let siteOf = Dictionary(data.visitLog.entries.map { ($0.record.id, $0.record.siteID) }, uniquingKeysWith: { a, _ in a })
            for stamp in data.visitLog.weatherStamps ?? [] where wanted(stamp.visitID) {
                let site = siteOf[stamp.visitID]
                if let i = item(.visitWeather, stamp.visitID, stamp.weather, siteID: site, customerID: site.flatMap { siteOwner[$0] }) { out.append(i) }
            }
        }
        for section in AccountSection.allCases where kinds.contains(section.kind) && wanted(section.id) {
            guard let value = AccountSync.payload(section, data), let i = item(section.kind, section.id, value) else { continue }
            out.append(i)
        }
        return out
    }

    static func localFingerprint(_ data: AppData, kind: SyncKind, id: UUID) -> String? {
        localItems(data, only: [kind], id: id).first?.fingerprint
    }

    // MARK: push

    /// What to push now.
    public struct Outgoing: Sendable {
        public var rows: [SyncRow] = []
        /// key -> fingerprint to save once pushed; nil for a delete.
        public var fingerprints: [String: String?] = [:]
        /// Keys newly found deleted here, to keep as tombstones until pushed.
        public var newTombstones: [String] = []
        /// Changes this login may not push (row security would refuse them). They stay on this device.
        public var notAllowed = 0
    }

    public static func writer(for data: AppData) -> SyncWriter {
        data.teamSync.map(SyncWriter.init(state:)) ?? .owner
    }

    /// Items changed or deleted since they were last synced, as rows. Does not change anything.
    public static func outgoing(_ data: AppData) -> Outgoing {
        guard let state = data.teamSync else { return Outgoing() }
        let writer = SyncWriter(state: state)
        var out = Outgoing()
        var present = Set<String>()
        let kinds = Set(SyncKind.allCases.filter { $0.requiredServerLevel <= state.serverLevel
            && (!writer.isSubcontractor || SyncKind.subcontractorWritable.contains($0))
            && (!$0.isDerived || writer.mayDerive($0)) })
        for item in localItems(data, only: kinds) {
            let key = item.key
            present.insert(key)
            let synced = state.fingerprints[key]
            guard synced != item.fingerprint else { continue }
            // No pay or PIN set and never shared: nothing to tell anyone (crew phones never see pay at all).
            if item.kind == .memberPay, synced == nil, data.team.first(where: { $0.id == item.id }).map({ MemberPay($0).isEmpty }) ?? true { continue }
            // Likewise a property with no prices and no contract documents that was never shared.
            if item.kind == .sitePrivate, synced == nil, data.sites.first(where: { $0.id == item.id }).map({ $0.privateDetails.isEmpty }) ?? true { continue }
            // And a job with no prices and nothing billed.
            if item.kind == .jobPrivate, synced == nil, data.jobs.first(where: { $0.id == item.id }).map({ $0.privateDetails.isEmpty }) ?? true { continue }
            // An audit entry is pushed once; it is never sent again (the server keeps the first copy anyway).
            if item.kind == .auditEntry, synced != nil { continue }
            if item.kind == .visitWeather, synced != nil { continue }
            // Settings: only after this phone took the account's (first pull), only by logins that may change them (others
            // keep theirs quietly, no warning), and never a new install's blank defaults.
            if item.kind.isAccountSection {
                guard state.accountPulledAt != nil, writer.mayWrite(item.kind) else { continue }
                if synced == nil, let section = AccountSection(id: item.id), AccountSync.isEmptyHere(section, data) { continue }
            }
            guard writer.mayWrite(item.kind, assignees: item.assignees, existing: synced != nil, entity: item.entity) else { out.notAllowed += 1; continue }
            guard let value = try? makeDecoder().decode(JSONValue.self, from: item.json) else { continue }
            out.rows.append(SyncRow(businessID: state.businessID, kind: item.kind.rawValue, id: item.id, data: value,
                                    assignees: item.assignees, siteID: item.siteID, customerID: item.customerID))
            out.fingerprints[key] = .some(item.fingerprint)
        }
        let gone = Set(state.fingerprints.keys).union(state.tombstones.keys).subtracting(present)
        for key in gone.sorted() {
            guard let parsed = parse(key), !parsed.kind.isAppendOnly else { continue }   // proof and the edit log are never deleted
            guard kinds.contains(parsed.kind) else { continue }
            if state.tombstones[key] == nil { out.newTombstones.append(key) }
            guard writer.mayWrite(parsed.kind, existing: true, deleting: true) else { out.notAllowed += 1; continue }
            out.rows.append(SyncRow(businessID: state.businessID, kind: parsed.kind.rawValue, id: parsed.id, data: .object([:]), deleted: true))
            out.fingerprints[key] = .some(nil)
        }
        return out
    }

    /// Saves the deletes found by `outgoing` as tombstones, so they are not forgotten if the push fails.
    public static func recordTombstones(_ out: Outgoing, in state: inout TeamSyncState, now: Date) {
        for key in out.newTombstones where state.tombstones[key] == nil {
            state.tombstones[key] = now
            state.fingerprints[key] = nil
        }
    }

    /// After a push: what was sent now counts as synced. Rows the server refused count too, so they are not sent again
    /// and again; they stay on this device as they are, and the next local change to them is tried again.
    public static func markPushed(_ out: Outgoing, refused: [String], in state: inout TeamSyncState) {
        for (key, value) in out.fingerprints {
            if let value { state.fingerprints[key] = value } else { state.fingerprints[key] = nil; state.tombstones[key] = nil }
        }
        let skipped = out.notAllowed + refused.count
        state.lastError = skipped == 0 ? nil
            : "\(skipped) change\(skipped == 1 ? " was" : "s were") not shared because your login is not allowed to make \(skipped == 1 ? "it" : "them"). \(skipped == 1 ? "It stays" : "They stay") on this phone."
    }

    // MARK: pull

    public static func cursor(for state: TeamSyncState) -> Int64 {
        state.kindsVersion < kindsVersion ? 0 : state.cursor
    }

    public struct ApplyResult: Equatable, Sendable {
        public var applied = 0
        /// Remote rows not applied because this device has a change to them that is not pushed yet.
        public var keptLocal = 0
        /// Unknown kinds (from a newer app) and rows that could not be read.
        public var skipped = 0
    }

    /// Applies pulled rows. Never crashes on partial data: a job whose site is missing here is kept as it is.
    @discardableResult
    public static func apply(_ rows: [SyncRow], to data: inout AppData) -> ApplyResult {
        guard var state = data.teamSync else { return ApplyResult() }
        let writer = SyncWriter(state: state)
        var result = ApplyResult()
        var subRoutesChanged = false
        var latest: [String: SyncRow] = [:]
        var highest = cursor(for: state)
        for row in rows where row.businessID == state.businessID {
            highest = max(highest, row.seq ?? highest)
            if let seen = latest[row.key], (seen.seq ?? 0) > (row.seq ?? 0) { continue }
            latest[row.key] = row
        }
        let order = Dictionary(uniqueKeysWithValues: SyncKind.allCases.enumerated().map { pair in (pair.element.rawValue, pair.offset) })
        let sorted = latest.values.sorted {
            let a = order[$0.kind] ?? Int.max, b = order[$1.kind] ?? Int.max
            return a != b ? a < b : ($0.seq ?? 0) < ($1.seq ?? 0)
        }
        for row in sorted {
            guard let kind = SyncKind(rawValue: row.kind) else { result.skipped += 1; continue }
            let entity: AuditEntityKind? = kind == .auditEntry ? decode(AuditEntityKindProbe.self, from: row.data)?.entityKind : nil
            guard writer.mayRead(kind, entity: entity) else { result.skipped += 1; continue }
            let key = row.key
            // A subcontractor's phone keeps what it is sent of the derived kinds, and sends none of them back.
            if writer.isSubcontractor && kind.isDerived {
                if row.deleted { remove(kind, row.id, from: &data) } else if !upsert(kind, row, into: &data) { result.skipped += 1; continue }
                subRoutesChanged = subRoutesChanged || kind == .subRoute
                result.applied += 1
                continue
            }
            // An office phone does not keep derived rows; it remembers what the server has, so it sends its own
            // version only when that differs. A phone that does not work them out ignores them.
            if kind.isDerived && !writer.mayDerive(kind) { result.skipped += 1; continue }
            // A phone that works them out only notes what the server holds: its own version goes up next push if it
            // differs (both office phones derive from the same records, so they settle on the same rows).
            if kind.isDerived {
                state.tombstones[key] = nil
                state.fingerprints[key] = row.deleted ? nil : derivedFingerprint(kind, row)
                result.applied += 1
                continue
            }
            if kind.isAccountSection {
                guard let section = AccountSection(id: row.id), section.kind == kind, !row.deleted else { result.skipped += 1; continue }
                let synced = state.fingerprints[key]
                let local = localFingerprint(data, kind: kind, id: row.id)
                let mayPush = writer.mayWrite(kind)
                // First meeting with something set here: join, the account's values first. A change made here and not
                // sent yet: join, this phone's values first. Otherwise the account's section replaces this phone's.
                let firstMeet = synced == nil && mayPush && !AccountSync.isEmptyHere(section, data)
                let unsent = synced != nil && local != synced && mayPush
                var asPulled = data
                guard AccountSync.apply(section, row.data, to: &asPulled, mergeWithLocal: false, localWins: false) else { result.skipped += 1; continue }
                let pulledPrint = localFingerprint(asPulled, kind: kind, id: row.id)
                if firstMeet || unsent {
                    AccountSync.apply(section, row.data, to: &data, mergeWithLocal: true, localWins: unsent)
                } else {
                    asPulled.teamSync = data.teamSync
                    data = asPulled
                }
                state.fingerprints[key] = pulledPrint
                state.tombstones[key] = nil
                result.applied += 1
                continue
            }
            let localItem = localItems(data, only: [kind], id: row.id).first
            let local = localItem?.fingerprint
            let synced = state.fingerprints[key]
            // A change made here and not pushed yet wins, if this login may push it. Otherwise the remote row wins.
            // A person who just arrived in this same batch has an empty pay item here; that is not an edit of ours.
            let emptyNewPay = kind == .memberPay && synced == nil && (data.team.first(where: { $0.id == row.id }).map { MemberPay($0).isEmpty } ?? true)
            // Likewise a property that just arrived has no prices here yet.
            let emptyNewPrivate = (kind == .sitePrivate && synced == nil && (data.sites.first(where: { $0.id == row.id }).map { $0.privateDetails.isEmpty } ?? true))
                || (kind == .jobPrivate && synced == nil && (data.jobs.first(where: { $0.id == row.id }).map { $0.privateDetails.isEmpty } ?? true))
            var unpushedEdit = local != nil && local != synced && !emptyNewPay && !emptyNewPrivate
            // Two drivers claimed the same stop: the same rule as the server decides, so every phone ends up agreeing.
            if unpushedEdit, kind == .stopClaim, !row.deleted, let mine = data.stormStopClaims.first(where: { $0.id == row.id }),
               let theirs = decode(StormStopClaim.self, from: row.data), StormStopClaims.winner(mine, theirs) == theirs {
                unpushedEdit = false
            }
            let unpushedDelete = local == nil && state.tombstones[key] != nil
            // A decided week (approved or sent back) from a manager wins over the person's own unsent "submitted".
            if unpushedEdit, kind == .timesheetWeek, !writer.permissions.contains(.manageTeam), !writer.isOwner,
               let theirs = decode(TimesheetWeek.self, from: row.data), theirs.status == .approved || theirs.status == .sentBack {
                unpushedEdit = false
            }
            if (unpushedEdit || unpushedDelete) && !kind.isAppendOnly
                && writer.mayWrite(kind, assignees: localItem?.assignees ?? [], existing: synced != nil, deleting: unpushedDelete, entity: localItem?.entity) {
                result.keptLocal += 1
                continue
            }
            if row.deleted {
                if !kind.isAppendOnly { remove(kind, row.id, from: &data) }
                state.fingerprints[key] = nil
                state.tombstones[key] = nil
                result.applied += 1
                continue
            }
            guard upsert(kind, row, into: &data) else { result.skipped += 1; continue }
            state.tombstones[key] = nil
            state.fingerprints[key] = localFingerprint(data, kind: kind, id: row.id)
            result.applied += 1
        }
        state.cursor = highest
        state.kindsVersion = kindsVersion
        data.teamSync = state
        if subRoutesChanged { data.applySubRoutes() }
        return result
    }

    /// The fingerprint a derived row would have if this phone had made it (decoded and encoded again the same way).
    static func derivedFingerprint(_ kind: SyncKind, _ row: SyncRow) -> String? {
        switch kind {
        case .subRoute: return decode(SubRouteCard.self, from: row.data).flatMap { try? makeEncoder().encode($0) }.map(hexDigest)
        case .subStatement: return decode(SubStatement.self, from: row.data).flatMap { try? makeEncoder().encode($0) }.map(hexDigest)
        default: return nil
        }
    }

    private static func upsert(_ kind: SyncKind, _ row: SyncRow, into data: inout AppData) -> Bool {
        func put<T: Identifiable>(_ value: T, _ list: inout [T]) where T.ID == UUID {
            if let i = list.firstIndex(where: { $0.id == value.id }) { list[i] = value } else { list.append(value) }
        }
        switch kind {
        case .customer:
            guard let v = decode(Customer.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.customers)
        case .site:
            guard let v = decode(Site.self, from: row.data), v.id == row.id else { return false }
            // The row has no prices or contract documents: keep the ones this phone has (they come in `sitePrivate`).
            let here = data.sites.first { $0.id == v.id }
            put(here.map { $0.mergingPrivate(into: v.publicCopy) } ?? v.publicCopy, &data.sites)
        case .job:
            guard let v = decode(Job.self, from: row.data), v.id == row.id else { return false }
            if splitsJobPrices(data) {
                // The row has no prices: keep the ones this phone has (they come in `jobPrivate`).
                let here = data.jobs.first { $0.id == v.id }
                put(here.map { $0.mergingPrivate(into: v.publicCopy) } ?? v.publicCopy, &data.jobs)
            } else {
                put(v, &data.jobs)
            }
        case .timeEntry:
            guard let v = decode(TimeEntry.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.timeEntries)
        case .visit:
            guard let v = decode(VisitRecord.self, from: row.data), v.id == row.id else { return false }
            data.visitLog.appendSynced(v)       // already there: left as recorded
        case .member:
            guard var v = decode(TeamMember.self, from: row.data), v.id == row.id else { return false }
            let here = data.team.first { $0.id == v.id }
            v.hourlyRate = here?.hourlyRate   // pay and the PIN come only from memberPay
            v.pinHash = here?.pinHash
            v.pinSalt = here?.pinSalt
            v.pinIterations = here?.pinIterations
            v.pinLockout = here?.pinLockout   // wrong tries stay on this device
            v.subPayTerms = here?.subPayTerms
            put(v, &data.team)
        case .memberPay:
            guard let v = decode(MemberPay.self, from: row.data), v.memberID == row.id else { return false }
            guard let i = data.team.firstIndex(where: { $0.id == v.memberID }) else { return true }   // person not visible here
            data.team[i].hourlyRate = v.hourlyRate.flatMap { $0.cents >= 0 && $0.cents <= 100_000 ? $0 : nil }
            let pinOK = v.pinHash.flatMap(PasswordHasher.bytes(fromHex:)) != nil && v.pinSalt.flatMap(PasswordHasher.bytes(fromHex:)) != nil
            if data.team[i].pinHash != (pinOK ? v.pinHash : nil) { data.team[i].pinLockout = nil }
            data.team[i].pinHash = pinOK ? v.pinHash : nil
            data.team[i].pinSalt = pinOK ? v.pinSalt : nil
            data.team[i].pinIterations = pinOK ? v.pinIterations.map { min(max($0, 1), 200_000) } : nil
            data.team[i].subPayTerms = v.subPay
        case .invoice:
            guard let v = decode(Invoice.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.invoices)
        case .quote:
            guard let v = decode(Quote.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.quotes)
        case .storm:
            guard let v = decode(StormEvent.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.storms)
        case .stormRun:
            guard let v = decode(StormRun.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.stormRuns)
        case .routeRun:
            guard let v = decode(RouteRunRecord.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.routeRunRecords)
        case .auditEntry:
            guard var v = decode(AuditEntry.self, from: row.data), v.id == row.id else { return false }
            if let i = data.auditLog.firstIndex(where: { $0.id == v.id }) {
                // Already here: left as recorded, except the server's time once it is known.
                if data.auditLog[i].serverAt == nil, let at = row.updatedAt ?? v.serverAt { data.auditLog[i].serverAt = at }
            } else {
                if v.serverAt == nil { v.serverAt = row.updatedAt }
                data.auditLog.append(v)
            }
        case .stopClaim:
            guard let v = decode(StormStopClaim.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.stormStopClaims)
        case .sitePrivate:
            guard let v = decode(SitePrivateDetails.self, from: row.data), v.siteID == row.id else { return false }
            guard let i = data.sites.firstIndex(where: { $0.id == v.siteID }) else { return true }   // property not visible here
            data.sites[i].applyPrivate(v)
        case .subRoute:
            guard let v = decode(SubRouteCard.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.subRoutes)
        case .subStatement:
            guard let v = decode(SubStatement.self, from: row.data), v.memberID == row.id else { return false }
            if data.currentMember?.id == nil || data.currentMember?.id == v.memberID { data.subOwnStatement = v }
        case .subPayment:
            guard let v = decode(SubPayment.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.subPayments)
        case .timesheetWeek:
            guard let v = decode(TimesheetWeek.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.timesheetWeeks)
        case .contract:
            guard let v = decode(SnowContract.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.contracts)
        case .expense:
            guard let v = decode(Expense.self, from: row.data), v.id == row.id else { return false }
            put(v, &data.expenses)
        case .visitWeather:
            guard let v = decode(VerifiedWeather.self, from: row.data) else { return false }
            data.visitLog.attachWeather(v, toVisit: row.id)     // already stamped here, or the visit is not here: left as is
        case .setting, .moneySetting, .ownerData:
            guard let section = AccountSection(id: row.id) else { return false }
            return AccountSync.apply(section, row.data, to: &data, mergeWithLocal: false, localWins: false)
        case .jobPrivate:
            guard let v = decode(JobPrivateDetails.self, from: row.data), v.jobID == row.id else { return false }
            guard let i = data.jobs.firstIndex(where: { $0.id == v.jobID }) else { return true }   // job not visible here
            data.jobs[i].applyPrivate(v)
        }
        return true
    }

    /// Reads only the entity kind of an audit entry row.
    private struct AuditEntityKindProbe: Decodable { let entityKind: AuditEntityKind }

    private static func remove(_ kind: SyncKind, _ id: UUID, from data: inout AppData) {
        switch kind {
        case .customer: data.customers.removeAll { $0.id == id }
        case .site: data.sites.removeAll { $0.id == id }
        case .job: data.jobs.removeAll { $0.id == id }
        case .timeEntry: data.timeEntries.removeAll { $0.id == id }
        case .visit: break
        case .member:
            data.team.removeAll { $0.id == id }
            data.logins.removeAll { $0.memberID == id }
            if data.session?.memberID == id { data.session = nil }
        case .memberPay:
            if let i = data.team.firstIndex(where: { $0.id == id }) {
                data.team[i].hourlyRate = nil
                data.team[i].pinHash = nil
                data.team[i].pinSalt = nil
                data.team[i].pinIterations = nil
                data.team[i].subPayTerms = nil
            }
        case .invoice: data.invoices.removeAll { $0.id == id }
        case .quote: data.quotes.removeAll { $0.id == id }
        case .storm: data.storms.removeAll { $0.id == id }
        case .stormRun: data.stormRuns.removeAll { $0.id == id }
        case .routeRun: data.routeRunRecords.removeAll { $0.id == id }
        case .auditEntry: break
        case .stopClaim: data.stormStopClaims.removeAll { $0.id == id }
        case .sitePrivate:
            if let i = data.sites.firstIndex(where: { $0.id == id }) { data.sites[i].applyPrivate(SitePrivateDetails(siteID: id)) }
        case .subRoute: data.subRoutes.removeAll { $0.id == id }
        case .subStatement: if data.subOwnStatement?.memberID == id { data.subOwnStatement = nil }
        case .subPayment: data.subPayments.removeAll { $0.id == id }
        case .timesheetWeek: data.timesheetWeeks.removeAll { $0.id == id }
        case .contract: data.contracts.removeAll { $0.id == id }
        case .expense: data.expenses.removeAll { $0.id == id }
        case .visitWeather, .setting, .moneySetting, .ownerData: break       // proof and settings are never removed
        case .jobPrivate:
            if let i = data.jobs.firstIndex(where: { $0.id == id }) { data.jobs[i].applyPrivate(JobPrivateDetails(jobID: id)) }
        }
    }

    // MARK: one round

    public struct RoundReport: Equatable, Sendable {
        public var pushed = 0
        public var refused = 0
        public var pulled = 0
        public var apply = ApplyResult()
    }

    /// Push what changed here, then pull and apply what changed elsewhere. The app runs the same steps (AppModel+TeamSync).
    @discardableResult
    public static func syncOnce(_ data: inout AppData, remote: TeamSyncRemote, now: Date) async throws -> RoundReport {
        guard let start = data.teamSync else { return RoundReport() }
        var report = RoundReport()
        let out = outgoing(data)
        if var s = data.teamSync { recordTombstones(out, in: &s, now: now); data.teamSync = s }
        var refused: [String] = []
        if !out.rows.isEmpty { refused = try await remote.push(out.rows) }
        if var s = data.teamSync { markPushed(out, refused: refused, in: &s); data.teamSync = s }
        report.pushed = out.rows.count - refused.count
        report.refused = refused.count
        let pullFrom = data.teamSync.map(cursor(for:)) ?? 0
        let rows = try await remote.pull(businessID: start.businessID, after: pullFrom)
        report.pulled = rows.count
        report.apply = apply(rows, to: &data)
        data.teamSync?.lastSyncAt = now
        if var s = data.teamSync { noteAccountPulled(&s, now: now); data.teamSync = s }
        return report
    }

    // MARK: employees

    /// Updates the link from `my_membership` and makes sure the employee's own TeamMember exists here with the
    /// permissions from the membership. Changes made this way are not local edits, so they are never pushed.
    public static func applyMembership(_ m: TeamMembership, to data: inout AppData, now: Date) {
        guard var state = data.teamSync, state.businessID == m.businessID else { return }
        if !m.businessName.isEmpty { state.businessName = m.businessName }
        state.role = m.role
        state.memberID = m.memberID
        state.permissions = m.permissions.sorted()
        state.disabled = m.disabled
        data.teamSync = state
        guard !m.isOwner, let id = m.memberID else { return }
        let memberKey = TeamSync.key(.member, id)
        let before = data.team.first { $0.id == id }
        let wasSynced = before.map { state.fingerprints[memberKey] == memberFingerprint($0) } ?? true
        var member = before ?? TeamMember(id: id, name: state.login.isEmpty ? "Me" : state.login,
                                          role: TeamRole(rawValue: m.role) ?? .crewMember, createdAt: now)
        if let role = TeamRole(rawValue: m.role) { member.role = role }
        member.permissions = m.permissionSet
        member.status = m.disabled ? .disabled : .active
        if member.joinedAt == nil && !m.disabled { member.joinedAt = now }
        if let i = data.team.firstIndex(where: { $0.id == id }) { data.team[i] = member } else { data.team.append(member) }
        if wasSynced { data.teamSync?.fingerprints[memberKey] = memberFingerprint(member) }
        if before == nil, let pay = localItems(data, only: [.memberPay], id: id).first {
            data.teamSync?.fingerprints[pay.key] = pay.fingerprint      // the stand-in's empty pay is never pushed
        }
        if m.disabled, data.session?.memberID == id { data.session = nil }
        // A permission taken away: what it showed leaves this phone now, not only what the server sends from here on.
        scrubUnreadable(&data)
    }

    /// True when the device holds business records worth keeping.
    public static func holdsBusinessRecords(_ data: AppData) -> Bool {
        !(data.customers.isEmpty && data.sites.isEmpty && data.invoices.isEmpty && data.jobs.isEmpty && data.quotes.isEmpty
          && data.team.isEmpty && data.timeEntries.isEmpty && data.visitLog.entries.isEmpty && data.expenses.isEmpty
          && data.contracts.isEmpty)
    }

    /// Why an employee may not link this device to `businessID`, or nil when they may. A device already linked to that
    /// business, or holding no business records, may join; any other records are never mixed into a team.
    public static func linkProblem(_ data: AppData, businessID: UUID) -> String? {
        if let linked = data.teamSync {
            return linked.businessID == businessID ? nil : "This phone holds another team's records, so it cannot join this team."
        }
        return holdsBusinessRecords(data) ? "This phone already holds a business's records. Sign in on your own phone." : nil
    }

    // MARK: owner side

    /// Team members whose role, permissions or on/off changed since last sent to the `team` function.
    public static func accessChanges(_ data: AppData) -> [(member: TeamMember, username: String)] {
        guard let state = data.teamSync else { return [] }
        return data.team.compactMap { m in
            guard let user = state.cloudLogins[m.id.uuidString], state.accessSent[m.id.uuidString] != accessFingerprint(m) else { return nil }
            return (m, user)
        }
    }

    /// Team members who are on but have no login for their own phone yet.
    public static func membersWithoutCloudLogin(_ data: AppData) -> [TeamMember] {
        guard let state = data.teamSync else { return [] }
        return data.team.filter { $0.status != .disabled && state.cloudLogins[$0.id.uuidString] == nil }
    }

    /// "Synced just now", "Synced 2 min ago", "Synced 3 hr ago", "Synced Nov 24".
    public static func syncedText(_ at: Date?, now: Date) -> String {
        guard let at else { return "Not synced yet" }
        let seconds = max(0, now.timeIntervalSince(at))
        if seconds < 60 { return "Synced just now" }
        if seconds < 3600 { return "Synced \(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "Synced \(Int(seconds / 3600)) hr ago" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return "Synced \(f.string(from: at))"
    }
}

// MARK: - Waiting to sync

extension TeamSync {
    /// Nil when team sync is off on this phone. Otherwise true when this item changed here and has not reached the team
    /// yet (no signal, or the server is not ready for its kind), false when it is up to date.
    public static func isPending(_ kind: SyncKind, id: UUID, in data: AppData) -> Bool? {
        guard let state = data.teamSync else { return nil }
        guard let item = localItems(data, only: [kind], id: id).first else { return false }
        return state.fingerprints[item.key] != item.fingerprint
    }

    /// The ids of every item of `kind` waiting to sync. Empty when team sync is off.
    public static func pendingIDs(_ kind: SyncKind, in data: AppData) -> Set<UUID> {
        guard let state = data.teamSync else { return [] }
        return Set(localItems(data, only: [kind]).filter { state.fingerprints[$0.key] != $0.fingerprint }.map(\.id))
    }
}
