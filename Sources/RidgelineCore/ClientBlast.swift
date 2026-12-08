import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Email blasts to a list of clients (Pro and Max: `Feature.clientBroadcasts`).
///
/// Who gets one: only clients who agreed to email, have not asked to stop (`optedOutAt`) or unsubscribed (`emailsStoppedAt`), and have an address that could
/// work. Everyone else is left out and counted by reason. Each email goes to one client on its own (no CC or BCC), through
/// the Ridgeline Ops server (POST /v1/send/blast), which adds a one-click unsubscribe link and List-Unsubscribe headers.
/// The link carries an opaque random token per client (`BlastUnsubscribeToken`), never the email address; when the client
/// taps it the server keeps the token, and the app collects it (GET /v1/portal/unsubscribes) and sets `emailsStoppedAt`.
///
/// Text messages are not blasted: hosted SMS needs carrier registration (10DLC) and per-message fees. Texting one client
/// from the owner's own Messages app stays on the client's page (ClientTexts.swift).
public enum BlastSkipReason: String, CaseIterable, Equatable, Sendable {
    case optedOut, noConsent, noValidEmail

    public var text: String {
        switch self {
        case .optedOut: return "asked to stop"
        case .noConsent: return "no email consent"
        case .noValidEmail: return "no valid email"
        }
    }
}

public struct BlastSkip: Equatable, Sendable {
    public let customerID: UUID
    public let name: String
    public let reason: BlastSkipReason
}

/// One email, already merged for its client.
public struct BlastEmail: Equatable, Sendable {
    public let customerID: UUID
    public let to: String
    public let subject: String
    public let body: String
    /// Keys the client's unsubscribe link. Made with `ClientBlast.ensureTokens` before sending.
    public let unsubscribeToken: String?
}

public struct BlastPlan: Equatable, Sendable {
    public let audienceCount: Int
    public let emails: [BlastEmail]
    public let skipped: [BlastSkip]
    /// Set when it is quiet hours now and the blast is not urgent: nothing may go out before this.
    public let heldUntil: Date?

    public func skippedCount(_ reason: BlastSkipReason) -> Int { skipped.filter { $0.reason == reason }.count }

    /// "42 clients · 38 email · 4 skipped (no email consent)".
    public var summary: String {
        var parts = ["\(audienceCount) client\(audienceCount == 1 ? "" : "s")", "\(emails.count) email"]
        if !skipped.isEmpty {
            let reasons = BlastSkipReason.allCases.filter { skippedCount($0) > 0 }.map { $0.text }
            parts.append("\(skipped.count) skipped (\(reasons.joined(separator: ", ")))")
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// A sent blast, kept in the app's own data for the history list.
public struct BlastRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var sentAt: Date
    public var channel: BroadcastChannel
    public var audienceCount: Int
    public var sentCount: Int
    public var subject: String
    public var message: String

    public init(id: UUID = UUID(), sentAt: Date, channel: BroadcastChannel = .email, audienceCount: Int, sentCount: Int, subject: String, message: String) {
        self.id = id
        self.sentAt = sentAt
        self.channel = channel
        self.audienceCount = audienceCount
        self.sentCount = sentCount
        self.subject = subject
        self.message = message
    }
}

/// The random value in one client's unsubscribe link. The server learns the token, never who it belongs to.
public struct BlastUnsubscribeToken: Equatable, Codable, Sendable {
    public var customerID: UUID
    public var token: String
    public var createdAt: Date

    public init(customerID: UUID, token: String, createdAt: Date) {
        self.customerID = customerID
        self.token = token
        self.createdAt = createdAt
    }
}

/// Everything about blasts the app saves: the history and each client's unsubscribe token.
public struct ClientBlastState: Equatable, Codable, Sendable {
    public var history: [BlastRecord] = []
    public var tokens: [BlastUnsubscribeToken] = []
    /// When unsubscribes were last collected from the server.
    public var lastOptOutSync: Date?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        history = (try? c.decodeIfPresent([BlastRecord].self, forKey: .history)) ?? []
        tokens = (try? c.decodeIfPresent([BlastUnsubscribeToken].self, forKey: .tokens)) ?? []
        lastOptOutSync = try? c.decodeIfPresent(Date.self, forKey: .lastOptOutSync)
    }

    public static let historyLimit = 200
}

public enum ClientBlast {
    public static let mergeFields = ["{first_name}", "{name}", "{address}", "{company}"]
    public static let maxSubject = 150
    public static let maxBody = 5000

    /// The clients a blast is for: the ones picked by hand when there are any, otherwise everyone the Clients page
    /// shows for the segment and search. Leads are never included.
    public static func audience(data: AppData, segment: ClientSegment = .all, query: String = "", selected: Set<UUID> = [], now: Date) -> [UUID] {
        let rows = ClientDirectory.rows(data: data, now: now)
        if !selected.isEmpty { return ClientDirectory.sort(rows.filter { selected.contains($0.id) }, by: .name).map(\.id) }
        return ClientDirectory.sort(ClientDirectory.filter(rows, segment: segment, query: query), by: .name).map(\.id)
    }

    public static func companyName(_ data: AppData) -> String {
        let n = data.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Your service crew" : n
    }

    /// Fills in {first_name}, {name}, {address} and {company}. An empty first name reads "there" ("Hi there").
    public static func merge(_ template: String, customer: Customer, data: AppData) -> String {
        let name = customer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = name.split(separator: " ").first.map(String.init) ?? ""
        let address = data.sites.first { $0.customerID == customer.id }?.address ?? ""
        return template
            .replacingOccurrences(of: "{first_name}", with: first.isEmpty ? "there" : first)
            .replacingOccurrences(of: "{name}", with: name.isEmpty ? "there" : name)
            .replacingOccurrences(of: "{address}", with: address.isEmpty ? "your property" : address)
            .replacingOccurrences(of: "{company}", with: companyName(data))
    }

    /// Who gets the email and what it says. Nothing is sent from here.
    public static func plan(data: AppData, customerIDs: [UUID], subject: String, body: String, urgent: Bool = false,
                            now: Date, calendar: Calendar = .current) -> BlastPlan {
        var emails: [BlastEmail] = []
        var skipped: [BlastSkip] = []
        var seen: Set<UUID> = []
        var seenAddresses: Set<String> = []
        let byID = Dictionary(data.customers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in customerIDs where seen.insert(id).inserted {
            guard let c = byID[id], !c.isLead else { continue }
            if c.emailStopped { skipped.append(BlastSkip(customerID: id, name: c.name, reason: .optedOut)); continue }
            if !c.emailConsent { skipped.append(BlastSkip(customerID: id, name: c.name, reason: .noConsent)); continue }
            guard ContactValidation.isValidEmail(c.email) else { skipped.append(BlastSkip(customerID: id, name: c.name, reason: .noValidEmail)); continue }
            // Two clients sharing one address get it once.
            guard seenAddresses.insert(c.email.lowercased()).inserted else { continue }
            emails.append(BlastEmail(customerID: id, to: c.email,
                                     subject: oneLine(merge(subject, customer: c, data: data), max: maxSubject),
                                     body: String(merge(body, customer: c, data: data).prefix(maxBody)),
                                     unsubscribeToken: data.clientBlasts.tokens.first { $0.customerID == id }?.token))
        }
        let allowed = data.broadcastSettings.quietHours.nextAllowed(after: now, calendar: calendar)
        return BlastPlan(audienceCount: seen.count, emails: emails, skipped: skipped, heldUntil: urgent || allowed <= now ? nil : allowed)
    }

    /// The email as one client would see it, for the preview: the first client in the audience, or a made-up one.
    public static func preview(data: AppData, customerIDs: [UUID], subject: String, body: String) -> (subject: String, body: String) {
        let c = customerIDs.lazy.compactMap { id in data.customers.first { $0.id == id } }.first
            ?? Customer(name: "Jordan Smith")
        return (oneLine(merge(subject, customer: c, data: data), max: maxSubject), merge(body, customer: c, data: data))
    }

    /// The test email to the owner: exactly what the first client would get, "[Test]" in front of the subject, and a
    /// note where the client's unsubscribe link goes. Sent like an invoice email (POST /v1/send/email).
    public static func testMessage(to: String, data: AppData, customerIDs: [UUID], subject: String, body: String, now: Date) -> PlannedMessage {
        let p = preview(data: data, customerIDs: customerIDs, subject: subject, body: body)
        return PlannedMessage(siteID: UUID(), customerID: UUID(), channel: .email, to: to, subject: oneLine("[Test] " + p.subject, max: maxSubject),
                              body: p.body + "\n\n--\nThis is a test. Your clients' emails end with a one-click unsubscribe link.", sendAfter: now)
    }

    /// What is wrong with the draft, or nil when it can be sent.
    public static func problem(subject: String, body: String) -> String? {
        if subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add a subject." }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write the message." }
        if body.count > maxBody { return "Keep the message under \(maxBody) characters." }
        return nil
    }

    static func oneLine(_ text: String, max: Int) -> String {
        let flat = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
        return String(flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ").prefix(max))
    }
}

extension AppData {
    /// Gives every listed client an unsubscribe token, once. Saved before sending so a link always maps back to a client.
    public mutating func ensureBlastTokens(for customerIDs: [UUID], now: Date) {
        var have = Set(clientBlasts.tokens.map(\.customerID))
        for id in customerIDs where !have.contains(id) {
            clientBlasts.tokens.append(BlastUnsubscribeToken(customerID: id, token: PortalToken.generate(length: 32), createdAt: now))
            have.insert(id)
        }
    }

    /// Clients whose unsubscribe link was used get no more emails (`emailsStoppedAt`). Only emails: their client page and
    /// texts stay as they were, since an email unsubscribe only has to stop emails. Returns how many changed.
    ///
    /// Before this, the link set `optedOutAt`, which also took the client's page down. A client whose `optedOutAt` is the
    /// very time their link was used (within a second) was stopped that way, so it moves to `emailsStoppedAt` and their
    /// page comes back.
    @discardableResult
    public mutating func applyBlastOptOuts(_ tokens: [(token: String, at: Date)]) -> Int {
        var changed = 0
        for (token, at) in tokens {
            guard let id = clientBlasts.tokens.first(where: { $0.token == token })?.customerID,
                  let i = customers.firstIndex(where: { $0.id == id }) else { continue }
            if let old = customers[i].optedOutAt, abs(old.timeIntervalSince(at)) < 1 {
                customers[i].optedOutAt = nil
                customers[i].emailsStoppedAt = at
                changed += 1
            } else if customers[i].optedOutAt == nil, customers[i].emailsStoppedAt == nil {
                customers[i].emailsStoppedAt = at
                changed += 1
            }
        }
        return changed
    }

    /// Clients who resubscribed from the same link (after unsubscribing) can be emailed again. A later unsubscribe wins.
    @discardableResult
    public mutating func applyEmailResubscribes(_ tokens: [(token: String, at: Date)]) -> Int {
        var changed = 0
        for (token, at) in tokens {
            guard let id = clientBlasts.tokens.first(where: { $0.token == token })?.customerID,
                  let i = customers.firstIndex(where: { $0.id == id }),
                  let stopped = customers[i].emailsStoppedAt, at > stopped else { continue }
            customers[i].emailsStoppedAt = nil
            changed += 1
        }
        return changed
    }

    public mutating func recordBlast(_ record: BlastRecord) {
        clientBlasts.history.insert(record, at: 0)
        if clientBlasts.history.count > ClientBlastState.historyLimit { clientBlasts.history.removeLast(clientBlasts.history.count - ClientBlastState.historyLimit) }
    }
}

/// What the server did with a blast: one yes or no per email in order, and how many did not fit today's limit.
public struct BlastSendResult: Equatable, Sendable {
    public var ok: [Bool]
    public var limited: Int
    /// Clients the server already knows used their unsubscribe link (the app had not collected it yet).
    public var unsubscribed: Int

    public init(ok: [Bool], limited: Int, unsubscribed: Int) {
        self.ok = ok
        self.limited = limited
        self.unsubscribed = unsubscribed
    }

    public var sent: Int { ok.filter { $0 }.count }
}

extension PortalClient {
    private func blastRequest(_ method: String, _ path: String, body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path))
        r.httpMethod = method
        r.timeoutInterval = 60
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// Sends a blast through POST /v1/send/blast, 100 emails per call. The server adds each client's unsubscribe link.
    /// A day's limit reached part-way counts the rest as `limited`; nothing after that is tried.
    public func sendBlast(_ emails: [BlastEmail], company: String) async throws -> BlastSendResult {
        struct Out: Encodable { let to: String; let subject: String; let text: String; let unsubscribe: String }
        struct Body: Encodable { let company: String; let messages: [Out] }
        struct Item: Decodable { let index: Int; let ok: Bool; let error: String? }
        struct Wire: Decodable { let results: [Item] }
        var result = BlastSendResult(ok: [Bool](repeating: false, count: emails.count), limited: 0, unsubscribed: 0)
        var start = 0
        while start < emails.count {
            let chunk = Array(emails[start..<min(start + 100, emails.count)])
            let out = chunk.map { Out(to: $0.to, subject: $0.subject, text: $0.body, unsubscribe: $0.unsubscribeToken ?? "") }
            let (data, status) = try await client.send(blastRequest("POST", "v1/send/blast", body: try JSONEncoder().encode(Body(company: company, messages: out))))
            if status == 429 {                       // nothing more fits today
                result.limited += emails.count - start
                return result
            }
            guard status == 200 else { throw PortalError.server(status) }
            guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
            for r in wire.results where r.index >= 0 && r.index < chunk.count {
                result.ok[start + r.index] = r.ok
                if r.error == "daily_limit" { result.limited += 1 }
                if r.error == "unsubscribed" { result.unsubscribed += 1 }
            }
            if wire.results.contains(where: { $0.error == "daily_limit" }) {
                result.limited += emails.count - min(start + 100, emails.count)
                return result
            }
            start += 100
        }
        return result
    }

    /// Unsubscribe tokens this business's clients used (GET /v1/portal/unsubscribes), with when.
    public func fetchUnsubscribes() async throws -> [(token: String, at: Date)] {
        try await fetchEmailUnsubscribes().unsubscribed
    }

    /// Unsubscribe tokens in use now, and those whose client resubscribed after unsubscribing, each with when.
    public func fetchEmailUnsubscribes() async throws -> (unsubscribed: [(token: String, at: Date)], resubscribed: [(token: String, at: Date)]) {
        struct Item: Decodable { let token: String; let at: String }
        struct Wire: Decodable { let unsubscribes: [Item]; let resubscribes: [Item]? }
        let (data, status) = try await client.send(blastRequest("GET", "v1/portal/unsubscribes"))
        guard status == 200 else { throw PortalError.server(status) }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw PortalError.unreadable }
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func map(_ items: [Item]) -> [(token: String, at: Date)] {
            items.map { ($0.token, fractional.date(from: $0.at) ?? plain.date(from: $0.at) ?? Date()) }
        }
        return (map(wire.unsubscribes), map(wire.resubscribes ?? []))
    }
}
