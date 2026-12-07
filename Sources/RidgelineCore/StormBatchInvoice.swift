import Foundation

// Batch-invoice a whole storm in one action (Ridgeline Ops Pro, phase 4). From the storm board or when a storm is
// finished, the office drafts every property's invoice for the storm, reviews one list with flags (below trigger,
// second pass, cap reached, missing proof), and then sends all the drafts that can be emailed with one tap.

/// One property in the storm's review list.
public struct StormBatchRow: Identifiable, Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        /// A draft is waiting to be sent.
        case draft
        /// The storm's invoice was sent (or paid).
        case sent
        /// Serviced, but the contract bills nothing for this storm (seasonal, under the trigger, inside included pushes).
        case nothingToBill
        /// Serviced, but the property has no contract: bill it by hand.
        case noContract
        /// Only skipped visits.
        case skipped
    }

    public let siteID: UUID
    public let customerName: String
    public let address: String
    public let state: State
    public let invoiceNumber: String?
    public let total: Money
    public let flags: [BillingFlag]
    /// The client can be emailed (agreed to messages, valid address, not opted out).
    public let canEmail: Bool
    public var id: UUID { siteID }
}

public struct StormBatchReview: Equatable, Sendable {
    public let stormName: String
    public let rows: [StormBatchRow]

    public var drafts: [StormBatchRow] { rows.filter { $0.state == .draft } }
    /// Drafts that "Send all" will email.
    public var sendable: [StormBatchRow] { drafts.filter(\.canEmail) }
    public var draftTotal: Money { drafts.reduce(Money.zero) { $0 + $1.total } }
    public var flaggedCount: Int { rows.filter { !$0.flags.isEmpty }.count }

    /// How many rows carry each flag, for the chips above the list.
    public var flagCounts: [(kind: BillingFlagKind, count: Int)] {
        BillingFlagKind.allCases.compactMap { k in
            let n = rows.filter { $0.flags.contains { $0.kind == k } }.count
            return n > 0 ? (k, n) : nil
        }
    }
}

extension AppData {
    /// Every property serviced in the storm with its invoice (if any) and the flags to check.
    public func stormBatchReview(stormName: String, now: Date) -> StormBatchReview {
        var order: [UUID] = []
        for r in visitLog.entries.map(\.record) where r.stormID == stormName && !order.contains(r.siteID) { order.append(r.siteID) }
        var rows: [StormBatchRow] = []
        for siteID in order {
            guard let site = sites.first(where: { $0.id == siteID }) else { continue }
            let customer = customers.first { $0.id == site.customerID }
            let canEmail = customer.map { $0.optedOutAt == nil && $0.emailConsent && ContactValidation.isValidEmail($0.email) } ?? false
            let records = visitLog.records(forSite: siteID).filter { $0.stormID == stormName }
            let name = customer?.name ?? "Client"
            guard records.contains(where: { $0.status == .completed }) else {
                rows.append(StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: .skipped, invoiceNumber: nil,
                                          total: .zero, flags: [], canEmail: canEmail))
                continue
            }
            guard let contract = contracts.last(where: { $0.siteID == siteID }) else {
                let flags = BillingFlags.review(visits: records.map { $0.asBillingVisit() }, triggerInches: site.triggerInches, checksDepth: true)
                rows.append(StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: .noContract, invoiceNumber: nil,
                                          total: .zero, flags: flags, canEmail: canEmail))
                continue
            }
            let invoice = invoices.first { inv in inv.siteID == siteID && !inv.isVoid && inv.lines.contains { $0.stormID == stormName && !$0.isLateFee } }
            let billing = contractStormBilling(contract, stormID: stormName, excludingInvoice: invoice?.id)
            let flags = billing.flags.filter { $0.stormID == nil || $0.stormID == stormName }
            if let invoice {
                let state: StormBatchRow.State = invoice.status(now: now) == .draft ? .draft : .sent
                rows.append(StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: state, invoiceNumber: invoice.number,
                                          total: invoice.total, flags: flags, canEmail: canEmail))
            } else {
                rows.append(StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: .nothingToBill, invoiceNumber: nil,
                                          total: .zero, flags: flags, canEmail: canEmail))
            }
        }
        // Flagged rows first, so the office looks at them before sending.
        let sorted = rows.enumerated().sorted { a, b in
            let fa = a.element.flags.isEmpty ? 1 : 0, fb = b.element.flags.isEmpty ? 1 : 0
            return fa != fb ? fa < fb : a.offset < b.offset
        }.map(\.element)
        return StormBatchReview(stormName: stormName, rows: sorted)
    }

    /// Drafts every property's invoice for the storm that is not invoiced yet (never twice), then the review.
    @discardableResult
    public mutating func draftStormInvoices(stormName: String, now: Date) -> (outcome: StormInvoiceOutcome, review: StormBatchReview) {
        let outcome = billStorm(named: stormName, now: now)
        _ = stampTaxOnNewInvoices()
        return (outcome, stormBatchReview(stormName: stormName, now: now))
    }

    /// The emails "Send all" sends: one per draft whose client can be emailed, each with its PDF and pay link.
    public func stormBatchMessages(stormName: String, now: Date, calendar: Calendar = .current) -> [(number: String, message: PlannedMessage)] {
        stormBatchReview(stormName: stormName, now: now).sendable.compactMap { row in
            guard let number = row.invoiceNumber, case .ready(let m) = invoiceEmail(number: number, calendar: calendar) else { return nil }
            return (number, m)
        }
    }
}
