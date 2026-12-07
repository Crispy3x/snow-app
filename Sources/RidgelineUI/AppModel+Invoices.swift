#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The Invoices page's actions (RidgelineCore/InvoiceList.swift holds the rules).
extension AppModel {
    /// Run billing: drafts for unbilled storms on each current contract and for finished priced jobs. Nothing is sent.
    func runBilling() -> String {
        var copy = data
        let result = copy.runBilling(now: Date())
        if !result.invoices.isEmpty {
            data = copy
            save()
        }
        return result.summary
    }

    /// Records the whole balance as paid today. Returns a message to show.
    func markInvoicePaid(number: String) -> String {
        guard let inv = data.invoices.first(where: { $0.number == number }) else { return "That invoice no longer exists." }
        let amount = inv.balance
        return updateInvoice(id: inv.id) { try $0.record(ManualPayment(amount: $0.balance, date: Date(), method: .other)) }
            ?? "\(number) marked paid (\(amount.formatted))."
    }

    /// Deletes a draft that was never sent. Returns a message to show.
    func deleteDraftInvoice(number: String) -> String {
        var copy = data
        do {
            try copy.deleteDraftInvoice(number: number, now: Date())
            data = copy
            save()
            return "Draft \(number) deleted."
        } catch InvoiceDeleteError.notADraft {
            return "\(number) is not a draft any more. Open it and void it instead, so it stays on record."
        } catch {
            return "That invoice no longer exists."
        }
    }

    func canRemind(invoiceNumber: String) -> Bool { data.canRemind(invoiceNumber: invoiceNumber, now: Date()) }

    /// Sends the friendly overdue reminder for one invoice, under the same rules as Send reminders (consent, quiet
    /// hours, at most three a week apart). Only a reminder that really went out is recorded.
    func sendReminder(number: String) async -> String {
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        let plan = reminderPlan()
        guard let i = plan.invoiceNumbers.firstIndex(of: number) else {
            return "No reminder can go out for \(number) right now. The client must have agreed to emails, and reminders are a week apart, three at most."
        }
        let message = plan.messages[i]
        guard message.sendAfter <= Date() else { return "The reminder for \(number) waits for quiet hours to end. Try again in the morning." }
        do {
            let ok = try await client.sendEmails([message])
            guard ok.first == true else { return "The reminder for \(number) could not be sent. Try again." }
            edit { $0.recordReminders([number], at: Date()) }
            return "Reminder for \(number) sent to \(message.to)."
        } catch {
            return "Could not send the reminder. Nothing was recorded as sent."
        }
    }
}
#endif
