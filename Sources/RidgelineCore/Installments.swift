import Foundation

// Seasonal installments (Ridgeline Ops Pro, phase 4): an agreement's payment schedule (Agreements.swift) becomes
// scheduled invoices. The deposit is invoiced when the customer signs; each installment is invoiced as a draft a week
// before it is due, with the installment's own due date. Each payment is invoiced once (void the invoice to make it
// again). With card payments and saved cards on, the server charges due installments automatically (StripePayments.swift).

public enum AgreementInstallments {
    /// An installment is invoiced this many days before it is due, so the customer has the bill in time.
    public static let leadDays = 7

    /// Whether an installment should be invoiced by now.
    public static func isDue(_ p: AgreementInstallment, now: Date) -> Bool {
        p.isDeposit || p.dueDate.addingTimeInterval(-Double(leadDays) * 86_400) <= now
    }
}

extension AppData {
    /// The invoice already made for a payment of a schedule (void invoices do not count).
    public func installmentInvoice(_ installmentID: UUID) -> Invoice? {
        invoices.first { !$0.isVoid && $0.agreementRef?.installmentID == installmentID }
    }

    /// Makes a draft for every deposit and installment that is due (or within a week of it) and not invoiced yet, on
    /// each current contract with an agreement. Nothing is sent. Returns the new invoices.
    @discardableResult
    public mutating func billDueInstallments(now: Date, calendar: Calendar = .current, onlyContract: UUID? = nil) -> [Invoice] {
        var made: [Invoice] = []
        for contract in currentContracts where onlyContract == nil || contract.id == onlyContract {
            guard let a = contract.agreement, let site = sites.first(where: { $0.id == contract.siteID }) else { continue }
            let quoteNumber = contract.quoteID.flatMap { id in quotes.first { $0.id == id }?.number }
            let taxable = a.activeLines.contains { $0.kind == .seasonal && $0.taxable }
            for p in a.schedule where p.amount.cents > 0 && AgreementInstallments.isDue(p, now: now) {
                guard installmentInvoice(p.id) == nil else { continue }
                let number = InvoiceNumbering.next(existing: invoices.map(\.number))
                let what = quoteNumber.map { " (agreement \($0))" } ?? ""
                let line = InvoiceLineItem(description: "Seasonal agreement, \(p.label.lowercased())\(what)", amount: p.amount, taxable: taxable,
                                           kind: p.isDeposit ? .deposit : .installment)
                let due = p.isDeposit ? now : max(p.dueDate, now)
                var inv = Invoice(number: number, customerID: site.customerID, siteID: site.id, issueDate: now, dueDate: due, lines: [line])
                inv.agreementRef = InvoiceAgreementRef(contractID: contract.id, installmentID: p.id)
                invoices.append(inv)
                made.append(inv)
            }
        }
        return made
    }

    /// The schedule of a contract with what is invoiced and paid, for the contract card.
    public func installmentStatus(_ contract: SnowContract, now: Date) -> [(installment: AgreementInstallment, invoice: Invoice?, status: InvoiceStatus?)] {
        (contract.agreement?.schedule ?? []).map { p in
            let inv = installmentInvoice(p.id)
            return (p, inv, inv?.status(now: now))
        }
    }

    /// The seasonal cap of a contract: used, left, and whether it is reached. Nil without a cap.
    public func capProgress(_ contract: SnowContract) -> (used: Money, cap: Money, reached: Bool)? {
        guard let cap = contract.agreement?.seasonalCap else { return nil }
        let used = billedTowardCap(contract)
        return (used, cap, used >= cap)
    }
}
