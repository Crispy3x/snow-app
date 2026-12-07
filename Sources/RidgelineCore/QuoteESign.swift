import Foundation

// Customer accept and e-sign from a link (Ridgeline Ops Pro, phase 4).
//
// The app publishes each quote as one canonical JSON document (keys sorted, every amount and date already written out)
// to the portal server, which shows it at /q/<token>. The customer ticks optional items, types their name, draws a
// signature and ticks the consent box. The server records the signer's name, the time, the IP address, the browser
// (user agent), the SHA-256 of the exact document text they saw and a record hash that ties the document, the choices,
// the name, the time and the signature image together. The app pulls the signature on sync, checks both hashes against
// the document it published, and turns the quote into an active agreement for the property.
//
// server/quotes.mjs computes the same hashes; the test fixture in QuoteESignTests is checked on both sides.

/// What the customer signed, as recorded by the server and checked by the app.
public struct QuoteSignature: Equatable, Codable, Sendable {
    public var signerName: String
    public var signedAt: Date
    public var ipAddress: String
    public var userAgent: String
    /// SHA-256 (hex) of the exact quote document text the customer saw.
    public var documentHash: String
    /// SHA-256 (hex) of the document hash, the chosen optional items, the name, the time and the signature image.
    public var recordHash: String
    /// The optional lines the customer ticked (lowercased ids).
    public var selectedOptionalIDs: [String]
    /// The drawn signature as a PNG, base64. Kept with the quote as part of the record.
    public var signaturePNGBase64: String
    /// The same signature as pen strokes (points 0...1000 across and down the box), for the signed PDF.
    public var strokes: [[[Int]]]
    /// The consent the customer agreed to, word for word.
    public var consentText: String

    public init(signerName: String, signedAt: Date, ipAddress: String, userAgent: String, documentHash: String, recordHash: String,
                selectedOptionalIDs: [String], signaturePNGBase64: String, strokes: [[[Int]]], consentText: String) {
        self.signerName = signerName
        self.signedAt = signedAt
        self.ipAddress = ipAddress
        self.userAgent = userAgent
        self.documentHash = documentHash
        self.recordHash = recordHash
        self.selectedOptionalIDs = selectedOptionalIDs
        self.signaturePNGBase64 = signaturePNGBase64
        self.strokes = strokes
        self.consentText = consentText
    }
}

/// The document the customer's page shows. Every value is display text, so the server never needs billing logic.
public struct QuoteDocument: Equatable, Codable, Sendable {
    public struct Line: Equatable, Codable, Sendable {
        public var id: String
        public var title: String
        public var price: String
        public var notes: String
        public var optional: Bool
        public var selected: Bool
        /// The amount the line adds to the season total when ticked (minor units), so the page can show the new total.
        public var committedMinor: Int
    }
    public var version: Int
    public var company: String
    public var number: String
    public var customer: String
    public var address: String
    public var season: String
    public var issued: String
    public var validUntil: String
    public var lines: [Line]
    public var rules: [String]
    public var schedule: [String]
    /// "Season total: $1,200.00" and the deposit, tax and estimate rows.
    public var totals: [String]
    public var notes: String
    public var currency: String
    public var minorUnits: Int
    public var committedMinor: Int
    public var depositPercent: Int?
    public var depositMinor: Int
    public var consent: String
}

public enum QuoteESign {
    public static let documentVersion = 1

    /// The consent the customer agrees to before signing (ESIGN Act / UETA style). Also shown on the page and the PDF.
    public static func consentText(company: String) -> String {
        let who = company.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "the business" : company
        return "I agree to sign this agreement electronically and to receive it and related records electronically. My typed name and drawn signature are my signature. "
            + "I can download a copy now and keep it; I need a device with a web browser to view it. I can ask \(who) for a paper copy at no charge, "
            + "or withdraw my consent to electronic records by contacting \(who). Withdrawing does not undo an agreement already signed."
    }

    public static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    /// SHA-256 (hex) of the exact UTF-8 text.
    public static func sha256Hex(_ text: String) -> String { hex(SHA256.hash(Array(text.utf8))) }
    public static func sha256Hex(_ data: Data) -> String { hex(SHA256.hash(Array(data))) }

    /// The record hash: SHA-256 of these lines joined by "\n": the document hash, the chosen optional ids (lowercased,
    /// sorted, comma separated), the signer's name, the signing time (ISO 8601 UTC with milliseconds) and the SHA-256 of
    /// the signature PNG bytes. server/quotes.mjs `recordHash` is the same.
    public static func recordHash(documentHash: String, selected: [String], signerName: String, signedAtISO: String, signaturePNGBase64: String) -> String {
        let png = Data(base64Encoded: signaturePNGBase64) ?? Data()
        let ids = selected.map { $0.lowercased() }.sorted().joined(separator: ",")
        return sha256Hex([documentHash, ids, signerName, signedAtISO, sha256Hex(png)].joined(separator: "\n"))
    }

    public static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f
    }()

    /// The canonical text of a document: sorted keys, no escaped slashes. The same document always gives the same text.
    public static func canonicalText(_ doc: QuoteDocument) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? e.encode(doc)) ?? Data(), as: UTF8.self)
    }

    /// Why a signature does not match the published document, or nil when it checks out.
    public static func problem(with sig: QuoteSignature, publishedDocument: String?) -> String? {
        guard let doc = publishedDocument else { return "This quote was not published from this phone, so the signature cannot be checked." }
        if sha256Hex(doc) != sig.documentHash { return "The signed document does not match the quote that was published." }
        let again = recordHash(documentHash: sig.documentHash, selected: sig.selectedOptionalIDs, signerName: sig.signerName,
                               signedAtISO: isoFormatter.string(from: sig.signedAt), signaturePNGBase64: sig.signaturePNGBase64)
        if again != sig.recordHash { return "The signature record does not add up: it may have been changed." }
        if sig.signerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The signature has no name." }
        return nil
    }
}

extension AppData {
    /// The document the customer sees for a quote. Amounts in the business currency, dates in the phone's time zone.
    public func quoteDocument(_ quote: Quote, calendar: Calendar = .current) -> QuoteDocument {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "MMM d, yyyy"
        let cur = currency
        let a = quote.effectiveAgreement
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = a.lines.map { l in
            QuoteDocument.Line(id: l.id.uuidString.lowercased(), title: l.displayTitle, price: l.priceText, notes: l.notes,
                               optional: l.isOptional, selected: l.isActive, committedMinor: l.committedAmount.cents)
        }
        var totals: [String] = []
        if a.committedTotal.cents > 0 { totals.append("Season total: \(a.committedTotal.formatted(in: cur))") }
        if a.depositAmount.cents > 0 { totals.append("Deposit at signing: \(a.depositAmount.formatted(in: cur))") }
        if let tax = quote.tax, !tax.exempt, tax.rateMillipercent > 0 {
            totals.append(tax.pricesIncludeTax ? "Prices include \(tax.lineLabel)." : "Plus \(tax.lineLabel) on taxable items.")
        }
        if a.activeLines.contains(where: { $0.kind != .seasonal && !($0.kind == .extra && !$0.perStorm) }) {
            let range = SeasonEstimate.range(quote.terms, mild: .init(pushes: 6), heavy: .init(pushes: 16))
            if range.high.cents > 0 && a.committedTotal.cents == 0 {
                totals.append("Estimate for the season: \(range.low.formatted(in: cur)) (mild) to \(range.high.formatted(in: cur)) (heavy). Real cost depends on the snow.")
            } else {
                totals.append("Storm charges are billed after each storm, on top of the season total.")
            }
        }
        var depositPercent: Int?
        if case .percent(let p)? = a.deposit { depositPercent = p }
        return QuoteDocument(version: QuoteESign.documentVersion, company: company, number: quote.number,
                             customer: customers.first { $0.id == quote.customerID }?.name ?? "", address: quote.address,
                             season: quote.season, issued: f.string(from: quote.createdAt), validUntil: f.string(from: quote.validUntil),
                             lines: lines, rules: AgreementWording.rules(a), schedule: AgreementWording.schedule(a, calendar: calendar),
                             totals: totals, notes: quote.notes, currency: cur.code, minorUnits: cur.minorUnits,
                             committedMinor: a.committedTotal.cents, depositPercent: depositPercent, depositMinor: a.depositAmount.cents,
                             consent: QuoteESign.consentText(company: company))
    }

    /// Gives the quote its link code (once) and freezes the document the customer will see. Returns the document text.
    /// Only a quote still waiting for an answer can be published.
    @discardableResult
    public mutating func prepareQuoteForPublishing(id: UUID, now: Date, calendar: Calendar = .current) throws -> String {
        guard let i = quotes.firstIndex(where: { $0.id == id }) else { throw OperationError.notFound }
        let status = quotes[i].status(now: now)
        guard status == .draft || status == .sent else { throw QuoteError.alreadyDecided }
        if quotes[i].publicToken == nil { quotes[i].publicToken = PortalToken.generate(length: 32) }
        let text = QuoteESign.canonicalText(quoteDocument(quotes[i], calendar: calendar))
        quotes[i].publishedDocument = text
        quotes[i].publishedAt = now
        return text
    }
}

/// One answer from a customer's quote page, as the server sends it (GET /v1/portal/quote-events).
public struct QuoteDecisionWire: Codable, Equatable, Sendable {
    public var seq: Int
    public var token: String
    /// "accepted" or "declined".
    public var decision: String
    public var at: String
    public var signerName: String?
    public var ip: String?
    public var userAgent: String?
    public var documentHash: String?
    public var recordHash: String?
    public var selected: [String]?
    public var signaturePNG: String?
    public var strokes: [[[Int]]]?
    public var consentText: String?
    public var reason: String?

    public init(seq: Int, token: String, decision: String, at: String, signerName: String? = nil, ip: String? = nil, userAgent: String? = nil,
                documentHash: String? = nil, recordHash: String? = nil, selected: [String]? = nil, signaturePNG: String? = nil,
                strokes: [[[Int]]]? = nil, consentText: String? = nil, reason: String? = nil) {
        self.seq = seq; self.token = token; self.decision = decision; self.at = at; self.signerName = signerName; self.ip = ip
        self.userAgent = userAgent; self.documentHash = documentHash; self.recordHash = recordHash; self.selected = selected
        self.signaturePNG = signaturePNG; self.strokes = strokes; self.consentText = consentText; self.reason = reason
    }
}

public struct QuoteDecisionPage: Codable, Equatable, Sendable {
    public var events: [QuoteDecisionWire]
    public var cursor: Int
    public var more: Bool?
}

/// What applying one answer did.
public enum QuoteDecisionOutcome: Equatable, Sendable {
    /// Signed and turned into an agreement; the deposit invoice number when one was made.
    case accepted(quoteNumber: String, depositInvoice: String?)
    case declined(quoteNumber: String)
    /// Already applied (the same answer pulled twice).
    case alreadyDone
    /// Not for a quote on this phone, or the hashes did not check out (the reason).
    case rejected(String)
}

extension AppData {
    /// Applies a customer's answer from their quote page. A signature is checked against the published document before
    /// anything changes; then the quote is accepted with the customer's choices, the agreement becomes the property's
    /// contract and the deposit (if any) is invoiced as a draft. Pulling the same answer twice does nothing.
    @discardableResult
    public mutating func applyQuoteDecision(_ w: QuoteDecisionWire, now: Date, calendar: Calendar = .current) -> QuoteDecisionOutcome {
        guard let i = quotes.firstIndex(where: { $0.publicToken == w.token && w.token.count >= 22 }) else { return .rejected("No quote on this phone has that link.") }
        let quote = quotes[i]
        if w.decision == "declined" {
            guard quote.signature == nil, quote.status(now: now) != .declined, quote.status(now: now) != .accepted else { return .alreadyDone }
            quotes[i].declinedReason = StormBroadcast.clean(w.reason ?? "")
            do { try quotes[i].decline(at: QuoteESign.isoFormatter.date(from: w.at) ?? now) } catch { return .alreadyDone }
            return .declined(quoteNumber: quote.number)
        }
        guard w.decision == "accepted" else { return .rejected("Unknown answer.") }
        guard let signedAt = QuoteESign.isoFormatter.date(from: w.at), let docHash = w.documentHash, let recHash = w.recordHash,
              let name = w.signerName, let png = w.signaturePNG else { return .rejected("The signature is incomplete.") }
        if let existing = quote.signature { return existing.recordHash == recHash ? .alreadyDone : .rejected("This quote is already signed.") }
        let sig = QuoteSignature(signerName: String(name.prefix(120)), signedAt: signedAt, ipAddress: String((w.ip ?? "").prefix(64)),
                                 userAgent: String((w.userAgent ?? "").prefix(300)), documentHash: docHash, recordHash: recHash,
                                 selectedOptionalIDs: (w.selected ?? []).map { $0.lowercased() }, signaturePNGBase64: png,
                                 strokes: Array((w.strokes ?? []).prefix(60)), consentText: w.consentText ?? "")
        if let problem = QuoteESign.problem(with: sig, publishedDocument: quote.publishedDocument) { return .rejected(problem) }
        // The customer's ticks decide the optional lines; the schedule is rebuilt for the new total.
        if var a = quotes[i].agreement {
            let chosen = Set(sig.selectedOptionalIDs.compactMap { UUID(uuidString: $0) })
            a.applySelection(chosen, start: signedAt, calendar: calendar)
            quotes[i].setAgreement(a)
        }
        quotes[i].signature = sig
        let contract: SnowContract
        do { contract = try acceptQuote(id: quote.id, now: signedAt) } catch { return .rejected("The quote could not be accepted (it may have expired).") }
        let deposit = billDueInstallments(now: now, calendar: calendar, onlyContract: contract.id).first { inv in
            guard let ref = inv.agreementRef?.installmentID else { return false }
            return contract.agreement?.schedule.first { $0.id == ref }?.isDeposit ?? false
        }
        return .accepted(quoteNumber: quote.number, depositInvoice: deposit?.number)
    }

    /// The email with the signed agreement attached, for a client with a valid email who has not asked to stop.
    public func signedAgreementMessage(quoteID: UUID, calendar: Calendar = .current) -> PlannedMessage? {
        guard let q = quotes.first(where: { $0.id == quoteID }), let sig = q.signature,
              let c = customers.first(where: { $0.id == q.customerID }), c.optedOutAt == nil, ContactValidation.isValidEmail(c.email),
              let pdf = signedAgreementPDF(quoteID: quoteID, calendar: calendar) else { return nil }
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Your snow crew" : companyName
        let siteID = sites.first { $0.customerID == c.id && AppData.normalizedAddress($0.address) == AppData.normalizedAddress(q.address) }?.id ?? UUID()
        let body = ["Hello \(c.name),", "",
                    "Thank you for signing agreement \(q.number) with \(company) for \(q.address).",
                    "Signed by \(sig.signerName) on \(QuoteESign.isoFormatter.string(from: sig.signedAt)) (UTC).",
                    "A PDF copy is attached for your records. Document fingerprint (SHA-256): \(sig.documentHash)", "",
                    "You can ask \(company) for a paper copy at any time.", "", company].joined(separator: "\n")
        var m = PlannedMessage(siteID: siteID, customerID: c.id, channel: .email, to: c.email,
                               subject: StormBroadcast.clean("Your signed agreement \(q.number) from \(company)"), body: body, sendAfter: Date())
        m.attachment = EmailAttachment(filename: pdf.filename, data: pdf.data)
        return m
    }
}

// MARK: sending the link, and what the app publishes

extension AppData {
    /// The customer's link to read and sign a quote, or nil before it is published or without a server.
    public func quoteLink(_ quote: Quote) -> String? {
        guard let token = quote.publicToken, let base = payPageBase else { return nil }
        return "\(base)/q/\(token)"
    }

    /// The quotes to keep online: published, still waiting for an answer, not expired.
    public func publishableQuotes(now: Date) -> [(token: String, document: String, validUntil: Date)] {
        quotes.compactMap { q in
            guard let token = q.publicToken, let doc = q.publishedDocument, q.signature == nil else { return nil }
            let s = q.status(now: now)
            guard s == .draft || s == .sent else { return nil }
            return (token, doc, q.validUntil)
        }
    }

    /// The email with the quote link, for a client with a valid email who has not asked to stop. Nil otherwise
    /// (the owner can still copy the link and text it).
    public func quoteLinkMessage(quoteID: UUID, now: Date, calendar: Calendar = .current) -> PlannedMessage? {
        guard let q = quotes.first(where: { $0.id == quoteID }), let link = quoteLink(q),
              let c = customers.first(where: { $0.id == q.customerID }), c.optedOutAt == nil, ContactValidation.isValidEmail(c.email) else { return nil }
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Your snow crew" : companyName
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "MMM d, yyyy"
        let body = ["Hello \(c.name),", "",
                    "Here is your snow service quote \(q.number) for \(q.address).",
                    "You can read it, choose any optional items and sign it online here:", link, "",
                    "The quote is good until \(f.string(from: q.validUntil)). Reply to this email with any questions.", "", company].joined(separator: "\n")
        let siteID = sites.first { $0.customerID == c.id && AppData.normalizedAddress($0.address) == AppData.normalizedAddress(q.address) }?.id ?? UUID()
        return PlannedMessage(siteID: siteID, customerID: c.id, channel: .email, to: c.email,
                              subject: StormBroadcast.clean("Your quote \(q.number) from \(company)"), body: body, sendAfter: now)
    }
}

extension AppData {
    /// Saves what the server says about the connected Stripe account. Card payments stay on only while it can take them.
    public mutating func applyStripeStatus(_ s: StripeConnectStatus, now: Date) {
        onlinePayments.accountID = s.connected ? s.accountId : nil
        onlinePayments.chargesEnabled = s.configured && s.connected && s.chargesEnabled
        onlinePayments.statusCheckedAt = now
        if !s.configured || !s.connected { onlinePayments.enabled = false }
    }
}
