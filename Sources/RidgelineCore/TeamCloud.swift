import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Team sync: the owner and each employee sign in on their own phones and share jobs, clients, visits and time
// through the cloud backend described in supabase/CONTRACT.md. Plain REST through `HTTPClient`, no SDK.
// Nothing here ever logs or prints a token or a password.

/// Where team sync lives. Built from the Info.plist values; empty or unfilled build settings mean team sync is off.
public struct TeamCloudConfig: Equatable, Sendable {
    public let url: URL
    public let anonKey: String

    /// Nil when either value is missing, empty, or still an unfilled build setting such as "$(RIDGELINE_SUPABASE_URL)".
    public init?(url text: String?, anonKey key: String?) {
        guard let text, let key else { return nil }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty, !k.contains("$("), !text.contains("$("), let url = RoutingServerSettings.validatedURL(text) else { return nil }
        self.url = url
        self.anonKey = k
    }
}

/// A signed-in cloud login. Kept in the Keychain by the app, never in the data file.
public struct TeamCloudSession: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    public var userID: String
    public var email: String

    public init(accessToken: String, refreshToken: String, expiresAt: Date, userID: String, email: String) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.userID = userID
        self.email = email
    }

    // Printing a session (logs, crash reports, debugger) never shows the secrets.
    public var description: String { "TeamCloudSession(user: \(userID), expires: \(expiresAt))" }
    public var debugDescription: String { description }
}

/// What went wrong, in words the person can act on.
public enum TeamCloudError: Error, Equatable, Sendable {
    /// Wrong email, username or password.
    case wrongLogin
    /// Sign up with an email that already has an account.
    case accountExists
    /// No session, or the saved one can no longer be renewed: sign in again.
    case signedOut
    case offline
    /// Row security or the function refused it.
    case notAllowed(String?)
    /// 409, for example a username that is taken.
    case conflict(String)
    /// 404 from the `team` function: no such username.
    case notFound(String)
    /// Any other refusal, with a plain sentence.
    case rejected(String)
    case unreadable

    public var message: String {
        switch self {
        case .wrongLogin: return "That username or password is not right."
        case .accountExists: return "That email already has a team sync account, and the password is not right."
        case .signedOut: return "Team sync needs you to sign in again."
        case .offline: return "No connection right now. Changes stay on this phone and sync when you are back online."
        case .notAllowed(let why): return why ?? "Your login is not allowed to do that."
        case .conflict(let why), .rejected(let why), .notFound(let why): return why
        case .unreadable: return "Team sync sent an answer the app could not read. Try again later."
        }
    }
}

/// One row of `my_membership`.
public struct TeamMembership: Equatable, Sendable, Decodable {
    public var businessID: UUID
    public var businessName: String
    /// "owner" or a TeamRole raw value.
    public var role: String
    public var memberID: UUID?
    public var permissions: [String]
    public var disabled: Bool

    public init(businessID: UUID, businessName: String, role: String, memberID: UUID?, permissions: [String], disabled: Bool) {
        self.businessID = businessID
        self.businessName = businessName
        self.role = role
        self.memberID = memberID
        self.permissions = permissions
        self.disabled = disabled
    }

    enum CodingKeys: String, CodingKey {
        case businessID = "business_id", businessName = "business_name", role, memberID = "member_id", permissions, disabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        businessName = try c.decodeIfPresent(String.self, forKey: .businessName) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        memberID = try c.decodeIfPresent(UUID.self, forKey: .memberID)
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
    }

    public var isOwner: Bool { role == "owner" }
    public var permissionSet: Set<Permission> { Set(permissions.compactMap(Permission.init(rawValue:))) }
}

/// The `team` Edge Function actions.
public enum TeamAction: Equatable, Sendable {
    case create(memberID: UUID, username: String, password: String, role: TeamRole, permissions: Set<Permission>)
    case resetPassword(username: String, password: String)
    case setAccess(username: String, role: TeamRole, permissions: Set<Permission>, disabled: Bool)
    case remove(username: String)

    func body(businessID: UUID) -> JSONValue {
        var o: [String: JSONValue] = ["business_id": .string(businessID.uuidString.lowercased())]
        func perms(_ p: Set<Permission>) -> JSONValue { .array(p.map(\.rawValue).sorted().map(JSONValue.string)) }
        switch self {
        case .create(let memberID, let username, let password, let role, let permissions):
            o["action"] = .string("create")
            o["member_id"] = .string(memberID.uuidString.lowercased())
            o["username"] = .string(username)
            o["password"] = .string(password)
            o["role"] = .string(role.rawValue)
            o["permissions"] = perms(permissions)
        case .resetPassword(let username, let password):
            o["action"] = .string("reset_password")
            o["username"] = .string(username)
            o["password"] = .string(password)
        case .setAccess(let username, let role, let permissions, let disabled):
            o["action"] = .string("set_access")
            o["username"] = .string(username)
            o["role"] = .string(role.rawValue)
            o["permissions"] = perms(permissions)
            o["disabled"] = .bool(disabled)
        case .remove(let username):
            o["action"] = .string("remove")
            o["username"] = .string(username)
        }
        return .object(o)
    }
}

/// Where pulled rows come from and pushed rows go. `TeamCloud` in the app, an in-memory fake in tests.
public protocol TeamSyncRemote: Sendable {
    /// Upserts the rows. Returns the keys (`TeamSync.key`) of rows the server refused for this login; they are not retried.
    func push(_ rows: [SyncRow]) async throws -> [String]
    /// Every row of the business with `seq` above the cursor, oldest first.
    func pull(businessID: UUID, after cursor: Int64) async throws -> [SyncRow]
}

/// Talks to the team sync backend: sign up, sign in, renew, the two RPCs, the `team` function, pull and push.
public actor TeamCloud: TeamSyncRemote, SavedRouteRemote {
    public nonisolated let config: TeamCloudConfig
    private let client: HTTPClient
    private let now: @Sendable () -> Date
    private let onSessionChange: @Sendable (TeamCloudSession?) -> Void
    public private(set) var session: TeamCloudSession?
    private var refreshing: Task<TeamCloudSession, Error>?

    public static let crewDomain = "crew.ridgelineops.app"
    public static let pageSize = 500
    public static let pushBatchSize = 200
    /// The server accepts passwords of 8 to 72 characters.
    public static let maxPasswordLength = 72

    public init(config: TeamCloudConfig, client: HTTPClient = URLSessionHTTPClient(), session: TeamCloudSession? = nil,
                now: @escaping @Sendable () -> Date = { Date() },
                onSessionChange: @escaping @Sendable (TeamCloudSession?) -> Void = { _ in }) {
        self.config = config
        self.client = client
        self.session = session
        self.now = now
        self.onSessionChange = onSessionChange
    }

    public var isSignedIn: Bool { session != nil }
    public var userID: String? { session?.userID }

    /// The hidden email behind an employee username. Nobody sees it and no mail can arrive there.
    public static func crewEmail(for username: String) -> String {
        "\(LoginRules.normalizedUsername(username))@\(crewDomain)"
    }

    /// 3 to 32 of a-z, 0-9, dot, dash, underscore, after lowercasing.
    public static func isValidUsername(_ text: String) -> Bool {
        let u = LoginRules.normalizedUsername(text)
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        return (3...32).contains(u.count) && u.allSatisfy { allowed.contains($0) }
    }

    // MARK: auth

    @discardableResult
    public func signIn(email: String, password: String) async throws -> TeamCloudSession {
        let mail = LoginRules.normalizedUsername(email)
        let body = try JSONEncoder().encode(["email": mail, "password": password])
        let req = request("POST", "/auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "password")], body: body, bearer: nil)
        let (data, status) = try await transport(req)
        guard status == 200 else { throw Self.authError(status: status, data: data) }
        let fresh = try parseSession(data, email: mail)
        setSession(fresh)
        return fresh
    }

    @discardableResult
    public func signIn(username: String, password: String) async throws -> TeamCloudSession {
        guard Self.isValidUsername(username) else { throw TeamCloudError.wrongLogin }
        return try await signIn(email: Self.crewEmail(for: username), password: password)
    }

    /// Signs in (or makes the account on first use) with Sign in with Apple: the identity token Apple gave the app, and the
    /// raw nonce whose SHA-256 was put in Apple's request. Needs the Apple provider switched on in the Supabase project.
    @discardableResult
    public func signInWithApple(idToken: String, nonce: String) async throws -> TeamCloudSession {
        let body = try JSONEncoder().encode(["provider": "apple", "id_token": idToken, "nonce": nonce])
        let req = request("POST", "/auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "id_token")], body: body, bearer: nil)
        let (data, status) = try await transport(req)
        guard status == 200 else { throw Self.authError(status: status, data: data, apple: true) }
        let fresh = try parseSession(data, email: "")
        setSession(fresh)
        return fresh
    }

    /// Makes the owner's cloud account. Email confirmation is off in the project, so a session comes back at once;
    /// if it does not, a normal sign-in is tried.
    @discardableResult
    public func signUp(email: String, password: String) async throws -> TeamCloudSession {
        let mail = LoginRules.normalizedUsername(email)
        let body = try JSONEncoder().encode(["email": mail, "password": password])
        let (data, status) = try await transport(request("POST", "/auth/v1/signup", body: body, bearer: nil))
        guard (200..<300).contains(status) else { throw Self.authError(status: status, data: data, signingUp: true) }
        if let fresh = try? parseSession(data, email: mail) {
            setSession(fresh)
            return fresh
        }
        return try await signIn(email: mail, password: password)
    }

    /// Forgets the session here and tells the server, best effort. With `onlyIfUserID`, a newer login made since is kept.
    public func signOut(onlyIfUserID: String? = nil) async {
        guard let current = session else { return }
        if let onlyIfUserID, current.userID != onlyIfUserID { return }
        setSession(nil)
        _ = try? await transport(request("POST", "/auth/v1/logout", bearer: current.accessToken))
    }

    /// Renews the access token with the refresh token. Two callers at once share one renewal.
    @discardableResult
    public func refresh() async throws -> TeamCloudSession {
        if let running = refreshing { return try await running.value }
        guard let current = session else { throw TeamCloudError.signedOut }
        let task = Task { try await self.exchange(refreshToken: current.refreshToken, email: current.email) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            setSession(fresh)
            return fresh
        } catch TeamCloudError.signedOut {
            setSession(nil)
            throw TeamCloudError.signedOut
        }
    }

    private func exchange(refreshToken: String, email: String) async throws -> TeamCloudSession {
        let body = try JSONEncoder().encode(["refresh_token": refreshToken])
        let req = request("POST", "/auth/v1/token", query: [URLQueryItem(name: "grant_type", value: "refresh_token")], body: body, bearer: nil)
        let (data, status) = try await transport(req)
        if status == 400 || status == 401 || status == 403 { throw TeamCloudError.signedOut }
        guard status == 200 else { throw Self.dataError(status: status, data: data) }
        return try parseSession(data, email: email)
    }

    // MARK: RPCs

    /// Makes the business; the caller becomes its owner.
    public func createBusiness(name: String) async throws -> UUID {
        let body = try JSONEncoder().encode(["p_name": name])
        let (data, status) = try await authorized { self.request("POST", "/rest/v1/rpc/create_business", body: body, bearer: $0) }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        if let id = try? JSONDecoder().decode(UUID.self, from: data) { return id }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"[]")))
        guard let id = UUID(uuidString: text) else { throw TeamCloudError.unreadable }
        return id
    }

    /// The businesses this login belongs to (empty when none).
    public func myMembership() async throws -> [TeamMembership] {
        let (data, status) = try await authorized { self.request("POST", "/rest/v1/rpc/my_membership", body: Data("{}".utf8), bearer: $0) }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([TeamMembership].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    // MARK: team function

    public func team(_ action: TeamAction, businessID: UUID) async throws {
        let body = try JSONEncoder().encode(action.body(businessID: businessID))
        let (data, status) = try await authorized { self.request("POST", "/functions/v1/team", body: body, bearer: $0) }
        guard (200..<300).contains(status) else { throw Self.functionError(status: status, data: data) }
    }

    /// Deletes this person's cloud login (and, for an owner, the business with all its records and employee logins).
    public func deleteMe() async throws {
        let body = Data(#"{"action":"delete_me"}"#.utf8)
        let (data, status) = try await authorized { self.request("POST", "/functions/v1/team", body: body, bearer: $0) }
        guard (200..<300).contains(status) else { throw Self.functionError(status: status, data: data) }
    }

    // MARK: records

    public func pull(businessID: UUID, after cursor: Int64) async throws -> [SyncRow] {
        var all: [SyncRow] = []
        var position = cursor
        for _ in 0..<10_000 {
            let page = try await pullPage(businessID: businessID, after: position)
            all += page
            let highest = page.compactMap(\.seq).max() ?? position
            if page.count < Self.pageSize || highest <= position { break }
            position = highest
        }
        return all
    }

    private func pullPage(businessID: UUID, after cursor: Int64) async throws -> [SyncRow] {
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "seq", value: "gt.\(cursor)"),
                     URLQueryItem(name: "order", value: "seq.asc"),
                     URLQueryItem(name: "limit", value: "\(Self.pageSize)")]
        let (data, status) = try await authorized { self.request("GET", "/rest/v1/records", query: query, bearer: $0) }
        guard status == 200 else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([SyncRow].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    /// Upserts in batches of 200. One refused row fails its whole batch, so a refused batch (403 row security, or a 400
    /// such as a crew member changing more than a job's status) is sent again one row at a time; the refused rows are
    /// returned and the rest go through.
    public func push(_ rows: [SyncRow]) async throws -> [String] {
        var refused: [String] = []
        var start = 0
        while start < rows.count {
            let batch = Array(rows[start..<min(start + Self.pushBatchSize, rows.count)])
            start += Self.pushBatchSize
            do {
                try await pushBatch(batch)
            } catch is RowsRefused {
                guard batch.count > 1 else { refused.append(batch[0].key); continue }
                for row in batch {
                    do { try await pushBatch([row]) } catch is RowsRefused { refused.append(row.key) }
                }
            }
        }
        return refused
    }

    /// The server turned down the rows themselves (400, 403, 409, 422), not the connection or the login.
    private struct RowsRefused: Error {}

    private func pushBatch(_ batch: [SyncRow]) async throws {
        let body = try JSONEncoder().encode(batch)
        let (data, status) = try await authorized { token -> URLRequest in
            var req = self.request("POST", "/rest/v1/records", body: body, bearer: token)
            req.setValue("resolution=merge-duplicates,return=representation", forHTTPHeaderField: "Prefer")
            return req
        }
        if [400, 403, 409, 422].contains(status) { throw RowsRefused() }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
    }

    // MARK: server level and file storage (migration 0004)

    /// Which migrations the server has: 4 once 0004_pro_foundation.sql has been run, 0 before (the function is missing).
    public func schemaLevel() async throws -> Int {
        let (data, status) = try await authorized { self.request("POST", "/rest/v1/rpc/ridgeline_schema_level", body: Data("{}".utf8), bearer: $0) }
        if status == 404 || Self.isMissingTable(status: status, data: data) { return 0 }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"[]")))
        return Int(text) ?? 0
    }

    /// Uploads one file to a private bucket ("photos" or "documents") at `path`, never overwriting. A file already at that
    /// path counts as done: paths carry the file's SHA-256, so it is the same file.
    public func uploadObject(bucket: String, path: String, data body: Data, contentType: String) async -> MediaUploadOutcome {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_./")
        guard ["photos", "documents"].contains(bucket), !path.isEmpty, !path.contains(".."), path.allSatisfy({ allowed.contains($0) }) else {
            return .rejected("That file name cannot be uploaded.")
        }
        do {
            let (data, status) = try await authorized { token -> URLRequest in
                var req = self.request("POST", "/storage/v1/object/\(bucket)/\(path)", body: body, bearer: token)
                req.setValue(contentType, forHTTPHeaderField: "Content-Type")
                req.setValue("false", forHTTPHeaderField: "x-upsert")
                req.timeoutInterval = 120
                return req
            }
            return Self.uploadOutcome(status: status, data: data)
        } catch TeamCloudError.signedOut {
            return .failed("Signed out of team sync.")
        } catch {
            return .failed("No connection. It will try again.")
        }
    }

    static func uploadOutcome(status: Int, data: Data) -> MediaUploadOutcome {
        if (200..<300).contains(status) { return .uploaded }
        let body = ErrorBody.read(data)
        let said = [body?.error, body?.message, body?.code].compactMap { $0?.lowercased() }.joined(separator: " ")
        // Storage answers 409, or 400 with "Duplicate" / statusCode 409, when the object already exists.
        if status == 409 || said.contains("duplicate") || said.contains("already exists") { return .alreadyThere }
        if status == 413 || said.contains("too large") || said.contains("maximum allowed size") { return .rejected("The file is too large to upload.") }
        if status == 403 || status == 401 || said.contains("row-level security") || said.contains("unauthorized") {
            return .rejected("Your login is not allowed to upload this file.")
        }
        if status == 404 { return .rejected("Team storage is not set up yet.") }
        if status == 429 || status >= 500 { return .failed("Team storage is busy. It will try again.") }
        return .rejected("The upload was refused (code \(status)).")
    }

    /// Downloads one file from a private bucket (another phone uploaded it). Never throws: the outcome says what happened.
    public func downloadObject(bucket: String, path: String) async -> MediaDownloadOutcome {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_./")
        guard ["photos", "documents"].contains(bucket), !path.isEmpty, !path.contains(".."), path.allSatisfy({ allowed.contains($0) }) else {
            return .notAllowed
        }
        do {
            let (data, status) = try await authorized { token -> URLRequest in
                var req = self.request("GET", "/storage/v1/object/authenticated/\(bucket)/\(path)", bearer: token)
                req.setValue("*/*", forHTTPHeaderField: "Accept")
                req.timeoutInterval = 120
                return req
            }
            return Self.downloadOutcome(status: status, data: data)
        } catch TeamCloudError.signedOut {
            return .failed("Signed out of team sync.")
        } catch {
            return .failed("No connection. It will try again.")
        }
    }

    static func downloadOutcome(status: Int, data: Data) -> MediaDownloadOutcome {
        if status == 200 { return .downloaded(data) }
        let said = [ErrorBody.read(data)?.error, ErrorBody.read(data)?.message].compactMap { $0?.lowercased() }.joined(separator: " ")
        // Storage answers 400 or 404 "Object not found" both for a missing file and for one row security hides.
        if status == 404 || said.contains("not found") { return .missing }
        if status == 401 || status == 403 { return .notAllowed }
        if status == 429 || status >= 500 { return .failed("Team storage is busy. It will try again.") }
        return .failed("The download was refused (code \(status)).")
    }

    // MARK: last seen (migration 0008)

    /// Tells the server this login's phone just synced (members.last_seen_at). Quietly does nothing before migration 0008.
    public func noteSeen(businessID: UUID) async {
        let body = Data(#"{"p_business":"\#(businessID.uuidString.lowercased())"}"#.utf8)
        _ = try? await authorized { self.request("POST", "/rest/v1/rpc/note_seen", body: body, bearer: $0) }
    }

    /// When each person's own phone last synced (owner, manageTeam or viewTeam). Nil before migration 0008.
    public func teamLastSeen(businessID: UUID) async throws -> [TeamLastSeen]? {
        let body = Data(#"{"p_business":"\#(businessID.uuidString.lowercased())"}"#.utf8)
        let (data, status) = try await authorized { self.request("POST", "/rest/v1/rpc/team_last_seen", body: body, bearer: $0) }
        if status == 404 || Self.isMissingTable(status: status, data: data) { return nil }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([TeamLastSeen].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    // MARK: client tracker keys (table portal_keys)

    /// The tracker key rows this login may read for the business: every row for the owner, only their own row for an
    /// active employee who logs visits (row security), none otherwise.
    public func portalKeys(businessID: UUID) async throws -> [PortalKeyRow] {
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "select", value: "business_id,slot,company_id,key")]
        let (data, status) = try await authorized { self.request("GET", "/rest/v1/portal_keys", query: query, bearer: $0) }
        guard status == 200 else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([PortalKeyRow].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    /// Owner only: adds or replaces one row.
    public func putPortalKey(_ row: PortalKeyRow) async throws {
        let body = try JSONEncoder().encode([row])
        let (data, status) = try await authorized { token -> URLRequest in
            var req = self.request("POST", "/rest/v1/portal_keys", query: [URLQueryItem(name: "on_conflict", value: "business_id,slot")],
                                   body: body, bearer: token)
            req.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
            return req
        }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
    }

    /// Owner only: removes one row (harmless when it is not there).
    public func deletePortalKey(businessID: UUID, slot: String) async throws {
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "slot", value: "eq.\(slot)")]
        let (data, status) = try await authorized { self.request("DELETE", "/rest/v1/portal_keys", query: query, bearer: $0) }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
    }

    // MARK: saved routes (table saved_routes, RouteSync.swift)

    /// Every saved route row this login may read for the business; nil when the server has no saved_routes table yet.
    public func pullSavedRoutes(businessID: UUID) async throws -> [SavedRouteRow]? {
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "select", value: "business_id,id,data,deleted,crew,updated_at")]
        let (data, status) = try await authorized { self.request("GET", "/rest/v1/saved_routes", query: query, bearer: $0) }
        if Self.isMissingTable(status: status, data: data) { return nil }
        guard status == 200 else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([SavedRouteRow].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    /// Upserts in batches of 200; the server keeps the newer of two copies. False when there is no saved_routes table yet.
    public func pushSavedRoutes(_ rows: [SavedRouteRow]) async throws -> Bool {
        var start = 0
        while start < rows.count {
            let body = try JSONEncoder().encode(Array(rows[start..<min(start + Self.pushBatchSize, rows.count)]))
            start += Self.pushBatchSize
            let (data, status) = try await authorized { token -> URLRequest in
                var req = self.request("POST", "/rest/v1/saved_routes", query: [URLQueryItem(name: "on_conflict", value: "business_id,id")],
                                       body: body, bearer: token)
                req.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
                return req
            }
            if Self.isMissingTable(status: status, data: data) { return false }
            guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        }
        return true
    }

    // MARK: crew map (table crew_locations, CrewLocations.swift, migration 0006)

    /// Writes this phone's row (one per login). False when the server has no crew_locations table yet.
    public func putCrewLocation(_ row: CrewLocationRow) async throws -> Bool {
        let body = try JSONEncoder().encode([row])
        let (data, status) = try await authorized { token -> URLRequest in
            var req = self.request("POST", "/rest/v1/crew_locations", query: [URLQueryItem(name: "on_conflict", value: "business_id,user_id")],
                                   body: body, bearer: token)
            req.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
            return req
        }
        if Self.isMissingTable(status: status, data: data) { return false }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
        return true
    }

    /// Removes this login's row (at clock-out). Harmless when there is none.
    public func deleteCrewLocation(businessID: UUID) async throws {
        guard let user = session?.userID else { return }
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "user_id", value: "eq.\(user)")]
        let (data, status) = try await authorized { self.request("DELETE", "/rest/v1/crew_locations", query: query, bearer: $0) }
        if Self.isMissingTable(status: status, data: data) { return }
        guard (200..<300).contains(status) else { throw Self.dataError(status: status, data: data) }
    }

    /// Every fresh row this login may read; nil when the server has no crew_locations table yet.
    public func crewLocations(businessID: UUID) async throws -> [CrewLocationRow]? {
        let query = [URLQueryItem(name: "business_id", value: "eq.\(businessID.uuidString.lowercased())"),
                     URLQueryItem(name: "select", value: "business_id,user_id,member_id,name,latitude,longitude,accuracy_m,clocked_in,route_name,trail,fix_at,updated_at")]
        let (data, status) = try await authorized { self.request("GET", "/rest/v1/crew_locations", query: query, bearer: $0) }
        if Self.isMissingTable(status: status, data: data) { return nil }
        guard status == 200 else { throw Self.dataError(status: status, data: data) }
        guard let rows = try? JSONDecoder().decode([CrewLocationRow].self, from: data) else { throw TeamCloudError.unreadable }
        return rows
    }

    /// PostgREST's answer for a table that is not there (migration not run yet): 404 with PGRST205 (or the older
    /// PGRST202/42P01 codes).
    static func isMissingTable(status: Int, data: Data) -> Bool {
        let code = ErrorBody.read(data)?.code ?? ""
        if ["PGRST205", "42P01"].contains(code) { return true }
        return status == 404 && (code.isEmpty || code.hasPrefix("PGRST2"))
    }

    // MARK: plumbing

    private func setSession(_ new: TeamCloudSession?) {
        session = new
        onSessionChange(new)
    }

    private func endpoint(_ path: String, _ query: [URLQueryItem]) -> URL {
        var base = config.url.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        var parts = URLComponents(string: base + path) ?? URLComponents()
        if !query.isEmpty { parts.queryItems = query }
        return parts.url ?? config.url
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, bearer: String?) -> URLRequest {
        var req = URLRequest(url: endpoint(path, query))
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue(config.anonKey, forHTTPHeaderField: "apikey")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func transport(_ req: URLRequest) async throws -> (data: Data, status: Int) {
        do {
            return try await client.send(req)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TeamCloudError.offline
        }
    }

    /// Sends with the access token, renewing it first when it is about to run out, and once more after a 401.
    private func authorized(_ make: (String) -> URLRequest) async throws -> (data: Data, status: Int) {
        guard var current = session else { throw TeamCloudError.signedOut }
        var renewed = false
        if current.expiresAt.timeIntervalSince(now()) < 60 {
            current = try await refresh()
            renewed = true
        }
        var result = try await transport(make(current.accessToken))
        if result.status == 401 && !renewed {
            current = try await refresh()
            result = try await transport(make(current.accessToken))
        }
        if result.status == 401 { throw TeamCloudError.signedOut }
        return result
    }

    private struct AuthReply: Decodable {
        struct User: Decodable { let id: String; let email: String? }
        let accessToken: String?
        let refreshToken: String?
        let expiresIn: Double?
        let expiresAt: Double?
        let user: User?
        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in", expiresAt = "expires_at", user
        }
    }

    private func parseSession(_ data: Data, email: String) throws -> TeamCloudSession {
        guard let reply = try? JSONDecoder().decode(AuthReply.self, from: data), let access = reply.accessToken, !access.isEmpty,
              let refreshToken = reply.refreshToken, let user = reply.user else { throw TeamCloudError.unreadable }
        let expiry = reply.expiresAt.map { Date(timeIntervalSince1970: $0) } ?? now().addingTimeInterval(reply.expiresIn ?? 3600)
        return TeamCloudSession(accessToken: access, refreshToken: refreshToken, expiresAt: expiry, userID: user.id,
                                email: user.email ?? email)
    }

    /// The error shapes GoTrue, PostgREST and the Edge Function use.
    struct ErrorBody: Decodable {
        var error: String?
        var errorDescription: String?
        var errorCode: String?
        var msg: String?
        var message: String?
        var code: String?

        enum CodingKeys: String, CodingKey {
            case error, errorDescription = "error_description", errorCode = "error_code", msg, message, code
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            error = try? c.decodeIfPresent(String.self, forKey: .error)
            errorDescription = try? c.decodeIfPresent(String.self, forKey: .errorDescription)
            errorCode = try? c.decodeIfPresent(String.self, forKey: .errorCode)
            msg = try? c.decodeIfPresent(String.self, forKey: .msg)
            message = try? c.decodeIfPresent(String.self, forKey: .message)
            if let text = try? c.decodeIfPresent(String.self, forKey: .code) { code = text }
            else if let number = try? c.decodeIfPresent(Int.self, forKey: .code) { code = String(number) }
        }

        static func read(_ data: Data) -> ErrorBody? { try? JSONDecoder().decode(ErrorBody.self, from: data) }
    }

    /// Makes a server phrase into a sentence: capital first letter, full stop at the end.
    static func sentence(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = t.first else { return t }
        t = first.uppercased() + t.dropFirst()
        if let last = t.last, !".!?".contains(last) { t += "." }
        return t
    }

    static func authError(status: Int, data: Data, signingUp: Bool = false, apple: Bool = false) -> TeamCloudError {
        let body = ErrorBody.read(data)
        let code = (body?.errorCode ?? body?.error ?? "").lowercased()
        let text = (body?.msg ?? body?.errorDescription ?? body?.message ?? "").lowercased()
        if status == 429 || code.contains("rate_limit") { return .rejected("Too many tries. Wait a minute and try again.") }
        if apple {
            if code == "provider_disabled" || text.contains("not enabled") || text.contains("unsupported provider") {
                return .rejected("Sign in with Apple is not set up for accounts yet. Use your email and a password instead.")
            }
            if status >= 500 { return .rejected("Accounts are having trouble right now. Try again in a few minutes.") }
            return .rejected("Apple's sign-in was not accepted. Try again, or use your email and a password.")
        }
        if code == "user_already_exists" || code == "email_exists" || text.contains("already registered") { return .accountExists }
        if code == "weak_password" || text.contains("password should") { return .rejected("Pick a stronger password with at least 8 characters.") }
        if code == "email_not_confirmed" || text.contains("not confirmed") {
            return .rejected("This email has to be confirmed before team sync can use it.")
        }
        if code == "signup_disabled" || text.contains("signups not allowed") { return .rejected("New team sync accounts are switched off right now.") }
        if code == "invalid_credentials" || code == "invalid_grant" || text.contains("invalid login") { return .wrongLogin }
        if status >= 500 { return .rejected("Team sync is having trouble right now. Try again in a few minutes.") }
        if signingUp, status == 422 || status == 400 { return .rejected("That email cannot be used for team sync. Check it and try again.") }
        return status == 400 || status == 401 ? .wrongLogin : .rejected("Signing in did not work (code \(status)). Try again later.")
    }

    /// PostgREST and RPC errors carry their sentence in `message` (for example "You already belong to a business.").
    static func dataError(status: Int, data: Data) -> TeamCloudError {
        let body = ErrorBody.read(data)
        if status == 401 { return .signedOut }
        if status == 403 || body?.code == "42501" { return .notAllowed(nil) }
        if status >= 500 { return .rejected("Team sync is having trouble right now. Try again in a few minutes.") }
        if let text = body?.message ?? body?.error, !text.isEmpty {
            return status == 409 ? .conflict(sentence(text)) : .rejected(sentence(text))
        }
        return .rejected("Team sync could not save that (code \(status)). Try again later.")
    }

    /// The `team` function answers `{error: "plain sentence"}`; that sentence is shown as is.
    static func functionError(status: Int, data: Data) -> TeamCloudError {
        let said = ErrorBody.read(data)?.error.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        if said.lowercased() == "username taken" { return .conflict("That username is taken. Pick another.") }
        if status == 401 { return .signedOut }
        if !said.isEmpty {
            if status == 409 { return .conflict(sentence(said)) }
            if status == 403 { return .notAllowed(sentence(said)) }
            if status == 404 { return .notFound(sentence(said)) }
            return .rejected(sentence(said))
        }
        if status == 404 { return .notFound("That login was not found.") }
        if status == 403 { return .notAllowed(nil) }
        if status == 409 { return .conflict("That already exists.") }
        if status >= 500 { return .rejected("Team sync is having trouble right now. Try again in a few minutes.") }
        return .rejected("Team sync could not do that (code \(status)). Try again later.")
    }
}

/// One row of portal_keys: slot "owner" holds the business key, a member id slot holds that member's crew key.
public struct PortalKeyRow: Codable, Equatable, Sendable {
    public var businessID: UUID
    public var slot: String
    public var companyID: String
    public var key: String

    public init(businessID: UUID, slot: String, company: PortalCompanyKey) {
        self.businessID = businessID
        self.slot = slot.lowercased()
        self.companyID = company.companyID
        self.key = company.key
    }

    /// Nil when the stored values do not have the shape the tracker server makes.
    public var company: PortalCompanyKey? { PortalCompanyKey(companyID: companyID, key: key) }

    enum CodingKeys: String, CodingKey {
        case businessID = "business_id", slot, companyID = "company_id", key
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        businessID = try c.decode(UUID.self, forKey: .businessID)
        slot = try c.decode(String.self, forKey: .slot)
        companyID = try c.decode(String.self, forKey: .companyID)
        key = try c.decode(String.self, forKey: .key)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(businessID.uuidString.lowercased(), forKey: .businessID)
        try c.encode(slot, forKey: .slot)
        try c.encode(companyID, forKey: .companyID)
        try c.encode(key, forKey: .key)
    }
}
