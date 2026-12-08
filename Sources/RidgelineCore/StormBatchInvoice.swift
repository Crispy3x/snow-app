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
    /// The deepest snow the crew recorded at the property in this storm. Billing uses this.
    public var recordedDepthInches: Double? = nil
    /// The National Weather Service grid estimate of snowfall for the storm at this property (VerifiedWeather.swift),
    /// shown next to the recorded depth. Never used for billing.
    public var verifiedSnowInches: Double? = nil
    public var id: UUID { siteID }

    /// "Recorded 5 in · NWS grid estimate 4.6 in", or nil without either number.
    public var depthComparison: String? {
        var parts: [String] = []
        if let r = recordedDepthInches { parts.append("Recorded \(MaterialFormat.number(r)) in") }
        if let v = verifiedSnowInches { parts.append("\(VerifiedWeatherGridEstimate.label) \(MaterialFormat.number(v)) in") }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// When recorded depth and the weather service's grid estimate disagree enough for the office to look.
public enum StormWeatherCheck {
    /// At least this many inches apart...
    public static let minInches = 2.0
    /// ...and the smaller is less than this share of the larger.
    public static let maxRatio = 0.5

    public static func disagrees(recorded: Double, verified: Double) -> Bool {
        let hi = max(recorded, verified), lo = min(recorded, verified)
        return hi - lo >= minInches && lo < hi * maxRatio
    }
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
                var flags = BillingFlags.review(visits: records.map { $0.asBillingVisit() }, triggerInches: site.triggerInches, checksDepth: true)
                let check = stormWeatherCheck(records: records, stormName: stormName)
                if let flag = check.flag { flags.append(flag) }
                var row = StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: .noContract, invoiceNumber: nil,
                                        total: .zero, flags: flags, canEmail: canEmail)
                row.recordedDepthInches = check.recorded
                row.verifiedSnowInches = check.verified
                rows.append(row)
                continue
            }
            let invoice = invoices.first { inv in inv.siteID == siteID && !inv.isVoid && inv.lines.contains { $0.stormID == stormName && !$0.isLateFee } }
            let billing = contractStormBilling(contract, stormID: stormName, excludingInvoice: invoice?.id)
            var flags = billing.flags.filter { $0.stormID == nil || $0.stormID == stormName }
            let check = stormWeatherCheck(records: records, stormName: stormName)
            if let flag = check.flag { flags.append(flag) }
            var row: StormBatchRow
            if let invoice {
                let state: StormBatchRow.State = invoice.status(now: now) == .draft ? .draft : .sent
                row = StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: state, invoiceNumber: invoice.number,
                                    total: invoice.total, flags: flags, canEmail: canEmail)
            } else {
                row = StormBatchRow(siteID: siteID, customerName: name, address: site.address, state: .nothingToBill, invoiceNumber: nil,
                                    total: .zero, flags: flags, canEmail: canEmail)
            }
            row.recordedDepthInches = check.recorded
            row.verifiedSnowInches = check.verified
            rows.append(row)
        }
        // Flagged rows first, so the office looks at them before sending.
        let sorted = rows.enumerated().sorted { a, b in
            let fa = a.element.flags.isEmpty ? 1 : 0, fb = b.element.flags.isEmpty ? 1 : 0
            return fa != fb ? fa < fb : a.offset < b.offset
        }.map(\.element)
        return StormBatchReview(stormName: stormName, rows: sorted)
    }

    /// Recorded depth against the weather service's grid estimate for one property in a storm: the deepest recorded depth,
    /// the largest grid estimate among the property's stamped visits (else the storm's own), and a flag when they are far apart.
    func stormWeatherCheck(records: [VisitRecord], stormName: String) -> (recorded: Double?, verified: Double?, flag: BillingFlag?) {
        let done = records.filter { $0.status == .completed }
        let depths = done.map(\.snowDepthInches).filter { $0 > 0 }
        let recorded = depths.max()
        var verified = done.compactMap { verifiedWeather(forVisit: $0.id)?.grid?.snowfallInches }.max()
        if verified == nil { verified = stormRuns.last(where: { $0.stormName == stormName })?.verifiedWeather?.grid?.snowfallInches }
        var flag: BillingFlag?
        if let r = recorded, let v = verified, StormWeatherCheck.disagrees(recorded: r, verified: v) {
            flag = BillingFlag(kind: .weatherDisagrees, stormID: stormName,
                               detail: "Recorded \(MaterialFormat.number(r)) in, \(VerifiedWeatherGridEstimate.label) \(MaterialFormat.number(v)) in. Billing uses the recorded depth.")
        }
        return (recorded, verified, flag)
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
