#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Email blasts to clients (RidgelineCore/ClientBlast.swift) and collecting the unsubscribe links clients used.
extension AppModel {
    /// Where a test blast goes: the owner's sign-in email, or the Apple ID email. Nil when there is no valid one.
    var blastTestAddress: String? {
        [data.ownerEmail, data.account?.email].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { ContactValidation.isValidEmail($0) }
    }

    /// Sends the blast. Tokens are saved first so every link maps back to a client; only emails that really went out
    /// are counted in the history. Returns what to tell the owner.
    func sendClientBlast(customerIDs: [UUID], subject: String, body: String, urgent: Bool) async -> String {
        guard canUse(.clientBroadcasts) else { return "Email blasts are part of the Pro and Max plans." }
        await syncBlastOptOuts()                // someone may have unsubscribed since the list was shown
        edit { $0.ensureBlastTokens(for: customerIDs, now: Date()) }
        let plan = ClientBlast.plan(data: data, customerIDs: customerIDs, subject: subject, body: body, urgent: urgent, now: Date())
        if let held = plan.heldUntil { return "It is quiet hours until \(held.formatted(date: .omitted, time: .shortened)). Turn on urgent to send now." }
        guard !plan.emails.isEmpty else { return "Nobody on this list can get email. Nothing was sent." }
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        do {
            let result = try await client.sendBlast(plan.emails, company: ClientBlast.companyName(data))
            if result.sent > 0 {
                edit { $0.recordBlast(BlastRecord(sentAt: Date(), audienceCount: plan.audienceCount, sentCount: result.sent, subject: subject, message: body)) }
            }
            await syncBlastOptOuts()
            var text = "Sent \(result.sent) email\(result.sent == 1 ? "" : "s")."
            if result.limited > 0 { text += " \(result.limited) did not fit today's email limit; send to them tomorrow." }
            if result.unsubscribed > 0 { text += " \(result.unsubscribed) had unsubscribed and were skipped." }
            let failed = plan.emails.count - result.sent - result.limited - result.unsubscribed
            if failed > 0 { text += " \(failed) could not be sent." }
            return text
        } catch {
            portalCallFailed(error)
            if (error as? PortalError) == .server(503) { return "Email is not set up on the server, so nothing was sent." }
            return "Could not reach the email server. Nothing was sent."
        }
    }

    /// One email to the owner, exactly as the first client would get it, with "[Test]" in front of the subject.
    func sendBlastTest(customerIDs: [UUID], subject: String, body: String) async -> String {
        guard let to = blastTestAddress else { return "Add your email in Settings to send yourself a test." }
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        let message = ClientBlast.testMessage(to: to, data: data, customerIDs: customerIDs, subject: subject, body: body, now: Date())
        do {
            let ok = try await client.sendEmails([message])
            return ok.first == true ? "Test sent to \(to)." : "The test could not be sent."
        } catch {
            portalCallFailed(error)
            return "Could not reach the email server."
        }
    }

    /// Clients who used the unsubscribe link in any email get no more emails (their page stays), and those who
    /// resubscribed from it can be emailed again. Quiet when there is no server.
    @discardableResult
    func syncBlastOptOuts() async -> Int {
        guard data.isOwnerSession || data.can(.editClients), !data.clientBlasts.tokens.isEmpty,
              let client = portalClient() else { return 0 }
        guard let list = try? await client.fetchEmailUnsubscribes() else { return 0 }
        var changed = 0
        edit {
            changed = $0.applyBlastOptOuts(list.unsubscribed) + $0.applyEmailResubscribes(list.resubscribed)
            $0.clientBlasts.lastOptOutSync = Date()
        }
        return changed
    }
}
#endif
