import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The client tracker with no setup: the app is built with the Ridgeline Ops server's address and an app token
// (Info.plist RidgelinePortalURL and RidgelinePortalAppToken, from the build settings RIDGELINE_PORTAL_URL and
// RIDGELINE_PORTAL_APP_TOKEN). The app token may only register a business (POST /v1/portal/companies), which returns
// that business's own private publish key. The key is kept in the Keychain, never in the data file, and reaches only
// that business's client pages (server/portal.mjs). An owner who typed their own server and token in Settings uses
// that instead.

/// The client tracker server built into the app at build time.
public struct PortalBuiltIn: Equatable, Sendable {
    public let baseURL: URL
    public let appToken: String

    public init(baseURL: URL, appToken: String) {
        self.baseURL = baseURL
        self.appToken = appToken
    }

    /// Nil when either value is missing or empty, is a build setting that was never filled in (like
    /// "$(RIDGELINE_PORTAL_URL)"), or the address is not https.
    public static func make(url: String, appToken: String) -> PortalBuiltIn? {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = appToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains("$("), !address.contains("$("),
              let parsed = RoutingServerSettings.validatedURL(address), parsed.scheme?.lowercased() == "https" else { return nil }
        return PortalBuiltIn(baseURL: parsed, appToken: token)
    }

    /// From an Info.plist dictionary.
    public static func from(info: [String: Any]) -> PortalBuiltIn? {
        guard let url = info["RidgelinePortalURL"] as? String, let token = info["RidgelinePortalAppToken"] as? String else { return nil }
        return make(url: url, appToken: token)
    }

    /// The one built into this app, read once. Nil in tests and in builds made without the two settings.
    public static let current: PortalBuiltIn? = from(info: Bundle.main.infoDictionary ?? [:])

    /// The address without a trailing slash, for client links.
    public var rootText: String {
        var text = baseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

/// A business's own id and private publish key on the shared server. Kept in the Keychain as `stored`.
public struct PortalCompanyKey: Equatable, Sendable {
    public let companyID: String
    public let key: String

    /// Both must have the exact shape the server makes: 24 lowercase hex characters, and 43 base64url characters.
    public init?(companyID: String, key: String) {
        guard Self.isCompanyID(companyID), Self.isKey(key) else { return nil }
        self.companyID = companyID
        self.key = key
    }

    public static func isCompanyID(_ text: String) -> Bool {
        text.count == 24 && text.allSatisfy { "0123456789abcdef".contains($0) }
    }

    public static func isKey(_ text: String) -> Bool {
        text.count == 43 && text.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" || $0 == "_" }
    }

    /// "<company id>:<key>", the text kept in the Keychain.
    public var stored: String { "\(companyID):\(key)" }

    public init?(stored: String) {
        let parts = stored.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        self.init(companyID: String(parts[0]), key: String(parts[1]))
    }
}

/// Where client pages, client requests, truck positions and invoice emails go right now.
public enum PortalConnection: Equatable, Sendable {
    /// The owner's own server, with the token they typed in Settings.
    case ownServer(baseURL: URL, token: String)
    /// The Ridgeline Ops server, with this business's own key.
    case hosted(baseURL: URL, company: PortalCompanyKey)
    /// The Ridgeline Ops server, but this business has no key yet: register first (`PortalHosting.register`).
    case hostedNeedsKey(PortalBuiltIn)
    /// The Ridgeline Ops server with a crew key from the owner (team sync): this phone may only send truck positions and
    /// live arrival times for the owner's business. No pages, requests or emails.
    case hostedCrew(baseURL: URL, company: PortalCompanyKey)
    /// The tracker is off: no server of their own, and none built into the app (or this phone may not register one).
    case off

    /// The address and the bearer token for `PortalClient`. Nil until there is something to send it with.
    public var credentials: (baseURL: URL, token: String)? {
        switch self {
        case .ownServer(let url, let token): return (url, token)
        case .hosted(let url, let company): return (url, company.key)
        case .hostedNeedsKey, .hostedCrew, .off: return nil
        }
    }

    /// The address and token for truck positions and live arrival times: everything `credentials` gives, plus a crew key.
    public var truckCredentials: (baseURL: URL, token: String)? {
        switch self {
        case .hostedCrew(let url, let company): return (url, company.key)
        default: return credentials
        }
    }

    /// True on the Ridgeline Ops server, with or without a key yet.
    public var isHosted: Bool {
        switch self {
        case .hosted, .hostedNeedsKey, .hostedCrew: return true
        case .ownServer, .off: return false
        }
    }

    /// True when pages can be published now or once a key is registered. A crew key publishes no pages.
    public var isAvailable: Bool {
        switch self {
        case .off, .hostedCrew: return false
        case .ownServer, .hosted, .hostedNeedsKey: return true
        }
    }
}

public enum PortalHosting {
    /// Decides the connection.
    /// - An address typed in Settings means the owner runs their own server: it is used with their token, and without a
    ///   token the tracker is off (it never silently goes to another server).
    /// - Otherwise the server built into the app, with this business's key, or registering one when this phone may
    ///   (the owner's phone; a crew phone signed in to the owner's team never makes a business of its own).
    /// - A crew phone uses the crew key the owner's phone shared through team sync (`crewKey`), for trucks and live times.
    public static func connection(ownServerURL: String, ownToken: String?, builtIn: PortalBuiltIn?,
                                  companyKey: PortalCompanyKey?, mayRegister: Bool,
                                  crewKey: PortalCompanyKey? = nil) -> PortalConnection {
        let typed = ownServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            let token = (ownToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = RoutingServerSettings.validatedURL(typed), !token.isEmpty else { return .off }
            return .ownServer(baseURL: url, token: token)
        }
        guard let builtIn else { return .off }
        if let companyKey { return .hosted(baseURL: builtIn.baseURL, company: companyKey) }
        if mayRegister { return .hostedNeedsKey(builtIn) }
        if let crewKey { return .hostedCrew(baseURL: builtIn.baseURL, company: crewKey) }
        return .off
    }

    /// The address client links start with: the client page address typed in Settings, else the Ridgeline Ops server
    /// when no server of their own is set up, else empty (no links).
    public static func clientPageBaseURL(typed: String, ownServerURL: String, builtIn: PortalBuiltIn?) -> String {
        let own = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !own.isEmpty { return own }
        guard ownServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let builtIn else { return "" }
        return builtIn.rootText
    }

    /// POST /v1/portal/companies with the app token. The body is empty: no business name or anything else is sent.
    public static func registrationRequest(_ builtIn: PortalBuiltIn) -> URLRequest {
        var r = URLRequest(url: builtIn.baseURL.appendingPathComponent("v1/portal/companies"))
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        r.setValue("Bearer \(builtIn.appToken)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("{}".utf8)
        return r
    }

    /// The server's answer: 201 with {"companyId": "...", "key": "..."}. Anything else throws.
    public static func parseRegistration(data: Data, status: Int) throws -> PortalCompanyKey {
        guard status == 201 || status == 200 else { throw PortalError.server(status) }
        struct Wire: Decodable { let companyId: String; let key: String }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              let company = PortalCompanyKey(companyID: wire.companyId, key: wire.key) else { throw PortalError.unreadable }
        return company
    }

    /// Registers this business once. The caller keeps the result in the Keychain.
    public static func register(_ builtIn: PortalBuiltIn, client: HTTPClient = URLSessionHTTPClient()) async throws -> PortalCompanyKey {
        let (data, status) = try await client.send(registrationRequest(builtIn))
        return try parseRegistration(data: data, status: status)
    }
}

/// One of this business's client pages on the server (GET /v1/portal/pages).
public struct PortalPage: Codable, Equatable, Sendable {
    public let token: String
    /// The app's site id, lowercase (`ref(for:)`); empty for pages published before refs existed.
    public let ref: String
    /// Milliseconds since 1970.
    public let publishedAt: Double?

    public init(token: String, ref: String, publishedAt: Double? = nil) {
        self.token = token
        self.ref = ref
        self.publishedAt = publishedAt
    }

    /// The site ref the server knows a page by: the app's own random site id, lowercase. Not a name or an address.
    public static func ref(for siteID: UUID) -> String { siteID.uuidString.lowercased() }
}

/// How the owner's phone shares the tracker through team sync (table portal_keys, supabase/CONTRACT.md): the business key
/// in the "owner" slot for the owner's other devices, and one crew key per team member who logs visits.
public enum PortalTeamKeys {
    public static let ownerSlot = "owner"

    public static func slot(for memberID: UUID) -> String { memberID.uuidString.lowercased() }

    /// The members who should have a crew key: not switched off, and allowed to log visits.
    public static func wantedSlots(team: [TeamMember]) -> Set<String> {
        Set(team.filter { $0.status != .disabled && $0.permissions.contains(.logVisits) }.map { slot(for: $0.id) })
    }

    public struct Plan: Equatable, Sendable {
        /// Mint (or mint again) and put in the team database.
        public var mint: [String]
        /// Revoke on the tracker server.
        public var revoke: [String]
        /// Delete from the team database.
        public var deleteRows: [String]
    }

    /// `serverLabels` are the crew keys the tracker server has; `cloudSlots` are the rows in the team database.
    public static func plan(wanted: Set<String>, serverLabels: Set<String>, cloudSlots: Set<String>) -> Plan {
        let mint = wanted.filter { !serverLabels.contains($0) || !cloudSlots.contains($0) }
        let revoke = serverLabels.subtracting(wanted)
        let deleteRows = cloudSlots.subtracting(wanted).subtracting([ownerSlot])
        return Plan(mint: mint.sorted(), revoke: revoke.sorted(), deleteRows: deleteRows.sorted())
    }
}

extension AppData {
    /// On another device of the owner: use the page links the server already has, so clients keep one link per property.
    /// A local link is kept when the server has it; otherwise the newest server page for that site replaces it. Returns
    /// true when anything changed.
    @discardableResult
    public mutating func adoptPortalPages(_ pages: [PortalPage]) -> Bool {
        var newest: [String: PortalPage] = [:]
        var tokensByRef: [String: Set<String>] = [:]
        for page in pages where !page.ref.isEmpty && EmbedSnippets.isToken(page.token) {
            tokensByRef[page.ref, default: []].insert(page.token)
            if let old = newest[page.ref], (old.publishedAt ?? 0) >= (page.publishedAt ?? 0) { continue }
            newest[page.ref] = page
        }
        var changed = false
        for site in sites {
            let ref = PortalPage.ref(for: site.id)
            guard let page = newest[ref] else { continue }
            if let local = portalLinks.first(where: { $0.siteID == site.id }), tokensByRef[ref]?.contains(local.token) == true { continue }
            portalLinks.removeAll { $0.siteID == site.id }
            portalLinks.append(PortalLink(siteID: site.id, token: page.token,
                                          createdAt: Date(timeIntervalSince1970: (page.publishedAt ?? 0) / 1000)))
            changed = true
        }
        return changed
    }

    /// The address client links start with (see `PortalHosting.clientPageBaseURL`): what the owner typed under
    /// Invoices and client messages, or the Ridgeline Ops server built into the app. Already trimmed.
    public var clientPageBaseURL: String {
        PortalHosting.clientPageBaseURL(typed: broadcastSettings.portalBaseURL, ownServerURL: routingServerURL, builtIn: PortalBuiltIn.current)
    }
}
