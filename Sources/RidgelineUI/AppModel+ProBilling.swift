#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Ridgeline Ops Pro, phase 4: quote links and e-signatures, storm batch invoicing, installments and card payments
/// (RidgelineCore/QuoteESign.swift, StormBatchInvoice.swift, Installments.swift, StripePayments.swift hold the rules).
extension AppModel {
    // MARK: quotes

    /// Puts the quote online, emails the customer the link when they have an email, and marks it sent.
    /// Returns a message and the link (to copy or text when there is no email).
    func sendQuoteLink(quoteID: UUID) async -> (message: String, link: String?) {
        guard let client = await readyPortalClient() else { return (Self.noPortalText, nil) }
        if let problem = edit({ try $0.prepareQuoteForPublishing(id: quoteID, now: Date()) }) { return (problem, nil) }
        do {
            try await client.publishQuotes(data.publishableQuotes(now: Date()))
        } catch {
            portalCallFailed(error)
            return ("Could not put the quote online. Check your connection and try again.", nil)
        }
        guard let quote = data.quotes.first(where: { $0.id == quoteID }), let link = data.quoteLink(quote) else {
            return ("The quote is online, but its link could not be made. Check the web address under Invoices and client messages in Settings.", nil)
        }
        let markSent = { _ = self.edit { d in if let i = d.quotes.firstIndex(where: { $0.id == quoteID }), d.quotes[i].sentAt == nil { d.quotes[i].markSent(at: Date()) } } }
        guard let message = data.quoteLinkMessage(quoteID: quoteID, now: Date()) else {
            markSent()
            return ("The quote is online. This customer has no email on file: copy the link and text it to them.", link)
        }
        let ok = (try? await client.sendEmails([message]))?.first == true
        if ok { markSent() }
        return (ok ? "Quote \(quote.number) was emailed to \(message.to). You get a notice when they sign." : "The quote is online, but the email could not be sent. Copy the link instead.", link)
    }

    /// Pulls customers' answers from quote pages: a valid signature turns the quote into the property's contract (with
    /// a deposit draft) and the customer is emailed the signed PDF. Quiet when there is no server.
    @discardableResult
    func syncQuoteDecisions() async -> Int {
        // The owner's phone only: one phone applies answers, so a synced team never makes the contract twice.
        guard data.isOwnerSession, data.quotes.contains(where: { $0.publicToken != nil }),
              let client = portalClient() else { return 0 }
        var applied = 0
        var cursor = data.onlinePayments.quoteCursor
        for _ in 0..<10 {
            guard let page = try? await client.quoteDecisions(after: cursor) else { break }
            var notes: [String] = []
            var signed: [UUID] = []
            edit { d in
                for w in page.events {
                    switch d.applyQuoteDecision(w, now: Date()) {
                    case .accepted(let number, let deposit):
                        applied += 1
                        notes.append("Quote \(number) was signed." + (deposit.map { " Deposit draft \($0) is ready to send." } ?? ""))
                        if let q = d.quotes.first(where: { $0.publicToken == w.token }) { signed.append(q.id) }
                    case .declined(let number):
                        applied += 1
                        notes.append("Quote \(number) was declined.")
                    case .rejected(let why):
                        notes.append("A signature could not be accepted: \(why)")
                    case .alreadyDone:
                        break
                    }
                }
                d.onlinePayments.quoteCursor = page.cursor
            }
            cursor = page.cursor
            for id in signed {
                if let m = data.signedAgreementMessage(quoteID: id) { _ = try? await client.sendEmails([m]) }
            }
            if let last = notes.last { notice = notes.count == 1 ? last : "\(notes.count) quote answers came in. \(last)" }
            if page.more != true { break }
        }
        if applied > 0 { _ = try? await client.publishQuotes(data.publishableQuotes(now: Date())) }
        return applied
    }

    // MARK: storm batch invoicing

    /// Drafts every property's invoice for the storm (never twice) and returns the review.
    func draftStormBatch(stormName: String) -> StormBatchReview {
        var review = data.stormBatchReview(stormName: stormName, now: Date())
        edit { review = $0.draftStormInvoices(stormName: stormName, now: Date()).review }
        return review
    }

    /// "Send all": emails every reviewed draft whose client can be emailed. Only invoices that really went out are marked sent.
    func sendStormBatch(stormName: String) async -> String {
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        await publishCardPayments()
        let planned = data.stormBatchMessages(stormName: stormName, now: Date())
        guard !planned.isEmpty else { return "No drafts can be emailed. Add client emails, or send them from Invoices." }
        let ok = (try? await client.sendEmails(planned.map(\.message))) ?? []
        var sent = 0
        edit { d in
            for (i, p) in planned.enumerated() where i < ok.count && ok[i] {
                if (try? d.markInvoiceSent(number: p.number, at: Date())) != nil { sent += 1 }
            }
        }
        _ = await republishPortal()
        await publishCardPayments()
        let failed = planned.count - sent
        return failed == 0 ? "Sent \(sent) invoice\(sent == 1 ? "" : "s")." : "Sent \(sent). \(failed) could not be emailed and stay drafts."
    }

    // MARK: installments

    /// Drafts the deposits and seasonal installments that are due (or within a week). Returns how many were made.
    @discardableResult
    func billDueInstallments() -> Int {
        guard data.isOwnerSession else { return 0 }        // one phone drafts them, so a synced team never doubles one
        var made = 0
        edit { made = $0.billDueInstallments(now: Date()).count; if made > 0 { _ = $0.stampTaxOnNewInvoices() } }
        return made
    }

    // MARK: card payments (Stripe Connect)

    /// Asks the server about the connected Stripe account and saves the answer.
    @discardableResult
    func refreshStripeStatus() async -> StripeConnectStatus? {
        guard let client = await readyPortalClient(), let s = try? await client.stripeStatus() else { return nil }
        edit { $0.applyStripeStatus(s, now: Date()) }
        return s
    }

    /// The Stripe page where the owner connects their account, opened in Safari.
    func stripeOnboardingURL() async -> (url: URL?, message: String?) {
        guard let client = await readyPortalClient() else { return (nil, Self.noPortalText) }
        do { return (try await client.stripeOnboardingLink(), nil) }
        catch PortalError.server(503) { return (nil, "Card payments are not set up on the server yet.") }
        catch { portalCallFailed(error); return (nil, "Could not reach Stripe. Try again in a minute.") }
    }

    /// Gives open invoices their pay codes and puts them on the server's pay page. Quiet when card payments are off.
    func publishCardPayments() async {
        guard data.onlinePayments.isLive, let client = portalClient() else { return }
        edit { $0.ensurePayTokens(now: Date()) }
        let wires = data.stripeInvoiceWires(now: Date())
        guard !wires.isEmpty else { return }
        try? await client.publishStripeInvoices(wires)
    }

    /// Pulls card payments, saved cards and failed automatic charges, and records payments on their invoices.
    @discardableResult
    func syncCardPayments() async -> Int {
        guard data.isOwnerSession, data.onlinePayments.accountID != nil || data.onlinePayments.enabled, let client = portalClient() else { return 0 }
        var recorded = 0
        var cursor = data.onlinePayments.paymentCursor
        for _ in 0..<10 {
            guard let page = try? await client.stripeEvents(after: cursor) else { break }
            var notes: [String] = []
            edit { d in
                for e in page.events {
                    if let note = d.applyStripeEvent(e, now: Date()) {
                        notes.append(note)
                        if e.kind == "paid" { recorded += 1 }
                    }
                }
                d.onlinePayments.paymentCursor = page.cursor
            }
            cursor = page.cursor
            if let last = notes.last { notice = notes.count == 1 ? last : "\(notes.count) card payment updates. \(last)" }
            if page.more != true { break }
        }
        await publishCardPayments()
        return recorded
    }

    /// Everything phase 4 checks when requests are refreshed: quote answers, card payments, due installments.
    func syncProBilling() async {
        await syncQuoteDecisions()
        if data.onlinePayments.accountID != nil {
            if data.onlinePayments.statusCheckedAt.map({ Date().timeIntervalSince($0) > 3_600 }) ?? true { await refreshStripeStatus() }
            await syncCardPayments()
        }
        billDueInstallments()
        await autoSyncQuickBooks()          // QuickBooks Online every few hours when connected (AppModel+Phase8.swift)
    }
}
#endif
