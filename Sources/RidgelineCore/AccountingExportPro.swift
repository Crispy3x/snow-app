import Foundation

// Accounting files that import into QuickBooks Online or Xero without retyping (Ridgeline Ops Pro, phase 8). They need
// no keys or accounts: the owner shares them with their bookkeeper or uses the import screen in QuickBooks or Xero.
//
// Invoices are one row per line (that is how both import invoices), with the tax worked out by the app spread over the
// taxable lines, and a discount as its own negative line. Void and draft invoices are left out.

public enum AccountingExportPro {
    public static let quickBooksInvoiceColumns = ["Invoice No", "Customer", "Invoice Date", "Due Date", "Memo", "Item(Product/Service)",
                                                  "Item Description", "Item Quantity", "Item Rate", "Item Amount", "Item Tax Code",
                                                  "Item Tax Amount", "Currency"]
    public static let xeroInvoiceColumns = ["*ContactName", "EmailAddress", "POAddressLine1", "*InvoiceNumber", "Reference", "*InvoiceDate",
                                            "*DueDate", "*Description", "*Quantity", "*UnitAmount", "*AccountCode", "*TaxType", "TaxAmount", "Currency"]
    public static let customerColumns = ["Name", "Email", "Phone", "Billing Address", "Properties", "Taxable", "Open Balance", "Notes"]
    public static let paymentColumns = ["Date", "Type", "Invoice No", "Customer", "Amount", "Method", "Reference", "Note"]

    /// The product or service name used on every line in QuickBooks (it must exist there, or QuickBooks offers to add it).
    public static let defaultItemName = "Snow and ice services"

    /// One line of an exported invoice.
    public struct Line: Equatable, Sendable {
        public var description: String
        public var amount: Money
        public var taxable: Bool
        public var tax: Money
    }

    /// The invoice's lines with the tax spread over the taxable lines (the last taxable line takes the rounding), and a
    /// discount line at the end. The lines plus tax add up to the invoice total.
    public static func lines(_ inv: Invoice) -> [Line] {
        let t = inv.totals
        var out = inv.lines.map { Line(description: $0.description.trimmingCharacters(in: .whitespacesAndNewlines), amount: $0.amount, taxable: $0.taxable, tax: .zero) }
        let taxedIdx = out.indices.filter { out[$0].taxable && out[$0].amount.cents > 0 }
        let base = taxedIdx.reduce(0) { $0 + out[$1].amount.cents }
        if t.tax.cents != 0, base > 0 {
            var left = t.tax.cents
            for (n, i) in taxedIdx.enumerated() {
                let part = n == taxedIdx.count - 1 ? left : Int((Double(t.tax.cents) * Double(out[i].amount.cents) / Double(base)).rounded())
                out[i].tax = Money(cents: part)
                left -= part
            }
        }
        // Inclusive prices: the lines already hold the tax, so the line amount shown is without it.
        if inv.tax?.pricesIncludeTax == true { for i in out.indices { out[i].amount = out[i].amount - out[i].tax } }
        if t.discount.cents > 0 { out.append(Line(description: "Discount", amount: Money(cents: -t.discount.cents), taxable: false, tax: .zero)) }
        return out
    }

    static func included(_ inv: Invoice, _ range: DateInterval?) -> Bool {
        !inv.isVoid && (inv.sentAt != nil || !inv.payments.isEmpty) && AccountingCSV.contains(range, inv.issueDate)
    }

    static func sorted(_ data: AppData, _ range: DateInterval?) -> [Invoice] {
        data.invoices.filter { included($0, range) }.sorted { $0.issueDate != $1.issueDate ? $0.issueDate < $1.issueDate : $0.number < $1.number }
    }

    /// Invoices as QuickBooks Online's invoice import reads them: one row per line, tax code TAX or NON.
    public static func quickBooksInvoicesCSV(_ data: AppData, in range: DateInterval? = nil, itemName: String = defaultItemName, timeZone: TimeZone = .current) -> String {
        let day = AccountingCSV.dayFormatter(timeZone)
        let names = Dictionary(data.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var rows: [[String]] = []
        for inv in sorted(data, range) {
            for l in lines(inv) {
                rows.append([AccountingCSV.text(inv.number), AccountingCSV.text(names[inv.customerID] ?? ""), AccountingCSV.plain(day.string(from: inv.issueDate)),
                             AccountingCSV.plain(day.string(from: inv.dueDate)), AccountingCSV.text(inv.notes), AccountingCSV.text(itemName),
                             AccountingCSV.text(l.description), "1", AccountingCSV.amount(l.amount), AccountingCSV.amount(l.amount),
                             l.taxable && inv.tax != nil && inv.tax?.exempt != true ? "TAX" : "NON", AccountingCSV.amount(l.tax), data.currency.code])
            }
        }
        return AccountingCSV.file(header: quickBooksInvoiceColumns, rows: rows)
    }

    /// Invoices as Xero's sales invoice import reads them. `accountCode` is the sales account in the Xero chart of accounts
    /// (200 is "Sales" in Xero's default chart). Tax type is left for Xero to take from the account.
    public static func xeroInvoicesCSV(_ data: AppData, in range: DateInterval? = nil, accountCode: String = "200", timeZone: TimeZone = .current) -> String {
        let day = AccountingCSV.dayFormatter(timeZone)
        let customers = Dictionary(data.customers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sites = Dictionary(data.sites.map { ($0.id, $0.address) }, uniquingKeysWith: { a, _ in a })
        var rows: [[String]] = []
        for inv in sorted(data, range) {
            let c = customers[inv.customerID]
            for l in lines(inv) {
                rows.append([AccountingCSV.text(c?.name ?? ""), AccountingCSV.text(c.map { ContactValidation.isValidEmail($0.email) ? $0.email : "" } ?? ""),
                             AccountingCSV.text(sites[inv.siteID] ?? ""), AccountingCSV.text(inv.number), AccountingCSV.text(sites[inv.siteID] ?? ""),
                             AccountingCSV.plain(day.string(from: inv.issueDate)), AccountingCSV.plain(day.string(from: inv.dueDate)),
                             AccountingCSV.text(l.description.isEmpty ? "Service" : l.description), "1", AccountingCSV.amount(l.amount),
                             AccountingCSV.text(accountCode), "", AccountingCSV.amount(l.tax), data.currency.code])
            }
        }
        return AccountingCSV.file(header: xeroInvoiceColumns, rows: rows)
    }

    /// Clients for a customer import: name, email, phone, first property as the billing address, tax status, what they owe.
    /// Leads are left out.
    public static func customersCSV(_ data: AppData, now: Date) -> String {
        let rows = data.customers.filter { !$0.isLead }.sorted { $0.name.lowercased() < $1.name.lowercased() }.map { c -> [String] in
            let props = data.sites.filter { $0.customerID == c.id }.map(\.address)
            let owed = data.invoices.filter { $0.customerID == c.id && !$0.isVoid }.reduce(Money.zero) { $0 + Money(cents: max($1.balance.cents, 0)) }
            return [AccountingCSV.text(c.name), AccountingCSV.text(ContactValidation.isValidEmail(c.email) ? c.email : ""), AccountingCSV.text(c.phone),
                    AccountingCSV.text(props.first ?? ""), AccountingCSV.text(props.joined(separator: "; ")), c.taxExempt ? "No" : "Yes",
                    AccountingCSV.amount(owed), AccountingCSV.text(c.notes)]
        }
        return AccountingCSV.file(header: customerColumns, rows: rows)
    }

    /// Payments received and credits given (invoice discounts) in the range, oldest first. Card fees customers paid are
    /// on the invoice as their own line, so they are income in the invoice file, not here.
    public static func paymentsAndCreditsCSV(_ data: AppData, in range: DateInterval? = nil, timeZone: TimeZone = .current) -> String {
        let day = AccountingCSV.dayFormatter(timeZone)
        let names = Dictionary(data.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var found: [(date: Date, order: Int, row: [String])] = []
        for inv in data.invoices where !inv.isVoid {
            let who = names[inv.customerID] ?? ""
            for p in inv.payments where AccountingCSV.contains(range, p.date) {
                found.append((p.date, 0, [AccountingCSV.plain(day.string(from: p.date)), "Payment", AccountingCSV.text(inv.number), AccountingCSV.text(who),
                                          AccountingCSV.amount(p.amount), AccountingCSV.text(AccountingExport.methodTitle(p.method)),
                                          AccountingCSV.text(p.externalID ?? ""), AccountingCSV.text(p.note)]))
            }
            let discount = inv.totals.discount
            if discount.cents > 0, included(inv, range) {
                found.append((inv.issueDate, 1, [AccountingCSV.plain(day.string(from: inv.issueDate)), "Credit (discount)", AccountingCSV.text(inv.number),
                                                 AccountingCSV.text(who), AccountingCSV.amount(discount), "", "", ""]))
            }
        }
        found.sort { $0.date != $1.date ? $0.date < $1.date : $0.order < $1.order }
        return AccountingCSV.file(header: paymentColumns, rows: found.map(\.row))
    }
}
