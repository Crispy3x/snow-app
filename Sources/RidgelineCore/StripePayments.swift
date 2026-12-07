import Foundation

// Card payments through Stripe Connect (Ridgeline Ops Pro, phase 4). Everything that touches Stripe runs on the portal
// server (server/stripe.mjs) and stays off until the server has STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET. The owner
// connects their own Stripe account (Connect Standard): the money goes straight to them, and the app never sees a card.
//
// The app publishes the invoices that can be paid online, each with a random pay code, and pulls back payments, failed
// automatic charges and saved cards. These are payments from the owner's customers for real-world services, never for
// app features (those go through the App Store).
//
// The owner's own pasted payment link (PayLinks.swift) keeps working: it is used whenever card payments are not on.

/// Card fee pass-through rules (surcharges). Researched December 2026; laws change, so the owner is told to check.
public enum CardFeeRules {
    /// Visa's limit for credit card surcharges (Mastercard allows 4%); the lower one applies to every card. 3% = 3000.
    public static let maxMillipercent = 3000
    /// States and territories where adding a card surcharge is not allowed.
    public static let bannedStates: Set<String> = ["CT", "MA", "ME", "PR"]
    /// States with a lower limit: Colorado allows at most 2%.
    public static let capByState: [String: Int] = ["CO": 2000]
    /// States that allow it only with the total card price shown up front (all-in pricing): New York, California.
    public static let disclosureStates: Set<String> = ["NY", "CA"]

    /// The most this state allows, in thousandths of a percent. Zero where surcharges are not allowed.
    public static func allowedMillipercent(state: String?) -> Int {
        guard let s = state?.uppercased(), !s.isEmpty else { return maxMillipercent }
        if bannedStates.contains(s) { return 0 }
        return min(capByState[s] ?? maxMillipercent, maxMillipercent)
    }

    /// The fee rate for one invoice: the owner's rate, limited by the business's state and the property's state.
    public static func effectiveMillipercent(_ settings: OnlinePaymentSettings, propertyState: String?) -> Int {
        // No fee until the business says which state it is in: the rules differ by state.
        guard settings.passCardFee, settings.businessState.trimmingCharacters(in: .whitespaces).count == 2 else { return 0 }
        let rate = min(max(settings.cardFeeMillipercent, 0), maxMillipercent)
        return min(rate, allowedMillipercent(state: settings.businessState), allowedMillipercent(state: propertyState))
    }

    /// The fee on an amount, rounded to the nearest cent (halves up).
    public static func fee(on amount: Money, millipercent: Int) -> Money {
        guard amount.cents > 0, millipercent > 0 else { return .zero }
        let rate = min(millipercent, maxMillipercent)
        return Money(cents: InvoiceTotals.roundHalfUp(Decimal(amount.cents) * Decimal(rate) / 100_000))
    }

    /// "Card fee (3%)".
    public static func label(millipercent: Int) -> String { "Card processing fee (\(TaxSettings.percentText(millipercent)))" }

    /// What the owner should know before turning the fee on, for their state.
    public static func warning(state: String?) -> String {
        var parts = ["A card fee may only be added to credit cards, never debit or prepaid cards: the server refunds the fee automatically when the card turns out to be debit or prepaid.",
                     "You must tell customers before they pay (the pay page shows the fee as its own line), and card networks ask you to register surcharging with your processor 30 days ahead.",
                     "The fee is capped at 3% and never more than your card costs. Rules change: check your state's current law."]
        if let s = state?.uppercased() {
            if bannedStates.contains(s) { parts.insert("Card fees are not allowed in \(s), so no fee is added there.", at: 0) }
            else if let cap = capByState[s] { parts.insert("\(s) allows at most \(TaxSettings.percentText(cap)).", at: 0) }
            else if disclosureStates.contains(s) { parts.insert("\(s) requires the total card price to be shown before the customer pays.", at: 0) }
        }
        return parts.joined(separator: " ")
    }

    /// The two-letter state in a US address ("14 Elm Ave, Minneapolis, MN 55401" -> "MN"), or nil.
    public static func stateCode(fromAddress address: String) -> String? {
        let tokens = address.uppercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        let states: Set<String> = ["AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY",
                                   "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT", "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH",
                                   "OK", "OR", "PA", "PR", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY"]
        // The last state-looking word wins ("Main St, Portland, ME 04101"), since a street can contain one ("Oak Ridge Rd").
        return tokens.reversed().first { $0.count == 2 && states.contains($0) }
    }
}

/// The owner's card payment settings. Kept on this phone (the owner's), not synced.
public struct OnlinePaymentSettings: Equatable, Codable, Sendable {
    /// The owner turned card payments on (after connecting Stripe).
    public var enabled: Bool = false
    /// What the server last said about the connected Stripe account.
    public var accountID: String?
    public var chargesEnabled: Bool = false
    public var statusCheckedAt: Date?
    /// Pass the card fee on to the customer as its own line.
    public var passCardFee: Bool = false
    /// The fee rate in thousandths of a percent (2.9% = 2900), at most 3%.
    public var cardFeeMillipercent: Int = 2900
    /// The business's state (two letters), for the card fee rules.
    public var businessState: String = ""
    /// Let customers save a card and pay due invoices and installments automatically.
    public var autopayEnabled: Bool = false
    /// Cursors for the server's payment and quote answer lists.
    public var paymentCursor: Int?
    public var quoteCursor: Int?
    /// Customers with a saved card, by customer id, with "Visa ending 4242".
    public var savedCards: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, accountID, chargesEnabled, statusCheckedAt, passCardFee, cardFeeMillipercent, businessState, autopayEnabled
        case paymentCursor, quoteCursor, savedCards
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        accountID = try c.decodeIfPresent(String.self, forKey: .accountID)
        chargesEnabled = try c.decodeIfPresent(Bool.self, forKey: .chargesEnabled) ?? false
        statusCheckedAt = try c.decodeIfPresent(Date.self, forKey: .statusCheckedAt)
        passCardFee = try c.decodeIfPresent(Bool.self, forKey: .passCardFee) ?? false
        cardFeeMillipercent = min(max(try c.decodeIfPresent(Int.self, forKey: .cardFeeMillipercent) ?? 2900, 0), CardFeeRules.maxMillipercent)
        businessState = try c.decodeIfPresent(String.self, forKey: .businessState) ?? ""
        autopayEnabled = try c.decodeIfPresent(Bool.self, forKey: .autopayEnabled) ?? false
        paymentCursor = try c.decodeIfPresent(Int.self, forKey: .paymentCursor)
        quoteCursor = try c.decodeIfPresent(Int.self, forKey: .quoteCursor)
        savedCards = (try? c.decodeIfPresent([String: String].self, forKey: .savedCards)) ?? [:]
    }

    /// Card payments are on and the connected account can take them.
    public var isLive: Bool { enabled && chargesEnabled && accountID != nil }
}

/// What the server says about card payments (GET /v1/stripe/connect/status).
public struct StripeConnectStatus: Codable, Equatable, Sendable {
    /// The server has its Stripe keys. False: card payments are not set up on this server.
    public var configured: Bool
    public var connected: Bool
    public var accountId: String?
    public var chargesEnabled: Bool
    public var detailsSubmitted: Bool
    public var applicationFeePercent: Double?

    public init(configured: Bool, connected: Bool, accountId: String?, chargesEnabled: Bool, detailsSubmitted: Bool, applicationFeePercent: Double? = nil) {
        self.configured = configured; self.connected = connected; self.accountId = accountId
        self.chargesEnabled = chargesEnabled; self.detailsSubmitted = detailsSubmitted; self.applicationFeePercent = applicationFeePercent
    }
}

/// One invoice the server may take payment for (PUT /v1/stripe/invoices). Amounts in minor units.
public struct StripeInvoiceWire: Codable, Equatable, Sendable {
    public var token: String
    public var number: String
    public var label: String
    public var amountMinor: Int
    public var currency: String
    /// "Dec 1, 2026", shown on the pay page.
    public var due: String
    /// The due day as yyyy-MM-dd, for automatic charges.
    public var dueDate: String
    public var feeMillipercent: Int
    public var state: String
    public var customerRef: String
    /// Charge the customer's saved card when due (with retries).
    public var autopay: Bool
    /// Show "Save a card for automatic payments" on the pay page.
    public var offerSavedCard: Bool = false
    /// "open", "paid" or "void". Paid and void invoices are taken off the server.
    public var status: String
}

/// One thing that happened on the server (GET /v1/stripe/events).
public struct StripePaymentEvent: Codable, Equatable, Sendable {
    public var seq: Int
    /// "paid", "failed", "card_saved" or "fee_refunded".
    public var kind: String
    public var at: String
    public var token: String?
    public var number: String?
    public var amountMinor: Int?
    public var feeMinor: Int?
    public var paymentIntent: String?
    public var customerRef: String?
    public var card: String?
    public var attempt: Int?
    public var nextRetryAt: String?
    public var message: String?

    public init(seq: Int, kind: String, at: String, token: String? = nil, number: String? = nil, amountMinor: Int? = nil, feeMinor: Int? = nil,
                paymentIntent: String? = nil, customerRef: String? = nil, card: String? = nil, attempt: Int? = nil, nextRetryAt: String? = nil, message: String? = nil) {
        self.seq = seq; self.kind = kind; self.at = at; self.token = token; self.number = number; self.amountMinor = amountMinor
        self.feeMinor = feeMinor; self.paymentIntent = paymentIntent; self.customerRef = customerRef; self.card = card
        self.attempt = attempt; self.nextRetryAt = nextRetryAt; self.message = message
    }
}

public struct StripeEventPage: Codable, Equatable, Sendable {
    public var events: [StripePaymentEvent]
    public var cursor: Int
    public var more: Bool?
}

/// Automatic charges of due invoices: the first try on the due day, then 3 and 7 days later (server/stripe.mjs uses the same days).
public enum AutoChargeRetry {
    public static let dayOffsets = [0, 3, 7]

    /// When try number `attempt` (0, 1, 2) is due for an invoice due on `due`, or nil after the last try.
    public static func attemptDate(_ attempt: Int, due: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> Date? {
        guard attempt >= 0, attempt < dayOffsets.count else { return nil }
        return calendar.date(byAdding: .day, value: dayOffsets[attempt], to: due)
    }
}

extension AppData {
    /// The web address of the server the client pages and pay pages are on, without a trailing slash. Nil when there is none.
    var payPageBase: String? {
        let base = clientPageBaseURL
        guard RoutingServerSettings.validatedURL(base) != nil else { return nil }
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    /// The link a customer pays this invoice with: the card payment page when card payments are on, else the owner's
    /// own pasted payment link. Nil when there is neither.
    public func invoicePayLink(_ invoice: Invoice) -> String? {
        if onlinePayments.isLive, let token = invoice.payToken, let base = payPageBase { return "\(base)/p/\(token)" }
        return profile.payLink.flatMap(PayLink.clean)
    }

    /// Gives every open invoice its pay code (once), so links in emails and on client pages work. Returns how many got one.
    @discardableResult
    public mutating func ensurePayTokens(now: Date) -> Int {
        guard onlinePayments.isLive else { return 0 }
        var n = 0
        for i in invoices.indices where invoices[i].payToken == nil && !invoices[i].isVoid && invoices[i].balance.cents > 0 {
            invoices[i].payToken = PortalToken.generate(length: 32)
            n += 1
        }
        return n
    }

    /// The invoices to publish for online payment: every invoice with a pay code. Sent invoices and scheduled
    /// installments are open (payable); drafts are left off; paid and void ones are published as closed so the server forgets them.
    public func stripeInvoiceWires(now: Date, calendar: Calendar = .current) -> [StripeInvoiceWire] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "MMM d, yyyy"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.timeZone = calendar.timeZone; day.dateFormat = "yyyy-MM-dd"
        var out: [StripeInvoiceWire] = []
        for inv in invoices {
            guard let token = inv.payToken else { continue }
            let site = sites.first { $0.id == inv.siteID }
            let isInstallment = inv.agreementRef?.installmentID != nil
            let status: String
            if inv.isVoid { status = "void" } else if inv.balance.cents <= 0 { status = "paid" }
            else if inv.sentAt != nil || isInstallment { status = "open" } else { continue }
            let state = site.flatMap { CardFeeRules.stateCode(fromAddress: $0.address) }
            let customerRef = inv.customerID.uuidString.lowercased()
            let autopay = onlinePayments.autopayEnabled && onlinePayments.savedCards[customerRef] != nil
            out.append(StripeInvoiceWire(token: token, number: inv.number, label: site?.address ?? "", amountMinor: max(inv.balance.cents, 0),
                                         currency: currency.code, due: f.string(from: inv.dueDate), dueDate: day.string(from: inv.dueDate),
                                         feeMillipercent: CardFeeRules.effectiveMillipercent(onlinePayments, propertyState: state),
                                         state: state ?? onlinePayments.businessState.uppercased(), customerRef: customerRef,
                                         autopay: autopay, offerSavedCard: onlinePayments.autopayEnabled, status: status))
        }
        return out
    }

    /// Applies a payment event from the server. A payment is recorded once (by its Stripe id) with the card fee as its own
    /// line. Returns a sentence for the owner's notifications, or nil when nothing changed.
    @discardableResult
    public mutating func applyStripeEvent(_ e: StripePaymentEvent, now: Date) -> String? {
        let at = QuoteESign.isoFormatter.date(from: e.at) ?? now
        switch e.kind {
        case "paid":
            guard let token = e.token, let pi = e.paymentIntent, let amount = e.amountMinor, amount > 0,
                  let i = invoices.firstIndex(where: { $0.payToken == token }) else { return nil }
            let fee = Money(cents: max(e.feeMinor ?? 0, 0))
            let rate = invoices[i].balance.cents > 0 && fee.cents > 0 ? Int((Double(fee.cents) / Double(amount) * 100_000).rounded()) : 0
            let label = fee.cents > 0 ? CardFeeRules.label(millipercent: min(rate, CardFeeRules.maxMillipercent)) : ""
            guard (try? invoices[i].recordOnlinePayment(amount: Money(cents: amount), fee: fee, feeLabel: label, externalID: pi, date: at)) == true else { return nil }
            return "Invoice \(invoices[i].number) was paid online: \(Money(cents: amount + fee.cents).formatted)."
        case "fee_refunded":
            return e.number.map { "The card fee on invoice \($0) was refunded: the card was debit or prepaid." }
        case "failed":
            let next = e.nextRetryAt.flatMap { QuoteESign.isoFormatter.date(from: $0) }
            let number = e.number ?? "an invoice"
            return next == nil ? "The automatic card charge for \(number) failed again. The customer was emailed a pay link."
                               : "The automatic card charge for \(number) failed. It will be tried again."
        case "card_saved":
            guard let ref = e.customerRef else { return nil }
            onlinePayments.savedCards[ref] = e.card ?? "Card on file"
            let name = customers.first { $0.id.uuidString.lowercased() == ref }?.name ?? "A customer"
            return "\(name) saved a card for automatic payments."
        default:
            return nil
        }
    }
}

extension PortalClient {
    public func stripeStatus() async throws -> StripeConnectStatus {
        let data = try await call("GET", "v1/stripe/connect/status")
        guard let s = try? JSONDecoder().decode(StripeConnectStatus.self, from: data) else { throw PortalError.unreadable }
        return s
    }

    /// The Stripe page where the owner connects (or finishes setting up) their account. Opened in Safari.
    public func stripeOnboardingLink() async throws -> URL {
        struct Wire: Decodable { let url: String }
        let data = try await call("POST", "v1/stripe/connect/link", body: Data("{}".utf8))
        guard let w = try? JSONDecoder().decode(Wire.self, from: data), let url = URL(string: w.url), url.scheme == "https" else { throw PortalError.unreadable }
        return url
    }

    public func publishStripeInvoices(_ invoices: [StripeInvoiceWire]) async throws {
        struct Body: Encodable { let invoices: [StripeInvoiceWire] }
        _ = try await call("PUT", "v1/stripe/invoices", body: try JSONEncoder().encode(Body(invoices: invoices)))
    }

    public func stripeEvents(after cursor: Int?) async throws -> StripeEventPage {
        let query = cursor.map { [URLQueryItem(name: "after", value: String(max(0, $0)))] } ?? []
        let data = try await call("GET", "v1/stripe/events", query: query)
        guard let p = try? JSONDecoder().decode(StripeEventPage.self, from: data) else { throw PortalError.unreadable }
        return p
    }

    // MARK: quotes (server/quotes.mjs)

    /// Puts quotes online at /q/<token>, each with the exact document text the customer will sign.
    public func publishQuotes(_ quotes: [(token: String, document: String, validUntil: Date)]) async throws {
        struct Q: Encodable { let token: String; let document: String; let validUntil: Int }
        struct Body: Encodable { let quotes: [Q] }
        let body = Body(quotes: quotes.map { Q(token: $0.token, document: $0.document, validUntil: Int($0.validUntil.timeIntervalSince1970 * 1000)) })
        _ = try await call("PUT", "v1/portal/quotes", body: try JSONEncoder().encode(body))
    }

    public func quoteDecisions(after cursor: Int?) async throws -> QuoteDecisionPage {
        let query = cursor.map { [URLQueryItem(name: "after", value: String(max(0, $0)))] } ?? []
        let data = try await call("GET", "v1/portal/quote-events", query: query)
        guard let p = try? JSONDecoder().decode(QuoteDecisionPage.self, from: data) else { throw PortalError.unreadable }
        return p
    }
}
