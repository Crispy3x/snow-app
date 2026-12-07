import Foundation

// MARK: - Period

/// The span the Reports page adds up. Season is a snow season: October 1 to April 30.
public enum ReportPeriodKind: String, CaseIterable, Codable, Sendable {
    case week, month, quarter, year, season, custom

    public var title: String {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        case .quarter: return "Quarter"
        case .year: return "Year"
        case .season: return "Season"
        case .custom: return "Custom"
        }
    }

    /// "vs last month", for the change under a number.
    public var previousPhrase: String {
        switch self {
        case .week: return "last week"
        case .month: return "last month"
        case .quarter: return "last quarter"
        case .year: return "last year"
        case .season: return "last season"
        case .custom: return "the days before"
        }
    }
}

/// One period on the Reports page: a kind and a date inside it (moved with the ‹ › buttons), or two days for Custom.
public struct ReportPeriod: Equatable, Sendable {
    public var kind: ReportPeriodKind
    /// Any moment inside the period.
    public var anchor: Date
    /// Custom only: the first and last day, both counted.
    public var customStart: Date?
    public var customEnd: Date?

    public init(kind: ReportPeriodKind, anchor: Date, customStart: Date? = nil, customEnd: Date? = nil) {
        self.kind = kind
        self.anchor = anchor
        self.customStart = customStart
        self.customEnd = customEnd
    }

    /// The start counts and the end does not, so a payment at midnight on the 1st is in one month, not two.
    public func interval(calendar: Calendar = .current) -> DateInterval {
        func date(_ y: Int, _ m: Int, _ d: Int = 1) -> Date {
            calendar.date(from: DateComponents(year: y, month: m, day: d)) ?? anchor
        }
        func span(_ a: Date, _ b: Date) -> DateInterval { DateInterval(start: min(a, b), end: max(a, b)) }
        let year = calendar.component(.year, from: anchor), month = calendar.component(.month, from: anchor)
        switch kind {
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: anchor) ?? DateInterval(start: calendar.startOfDay(for: anchor), duration: 7 * 86_400)
        case .month:
            return calendar.dateInterval(of: .month, for: anchor) ?? DateInterval(start: calendar.startOfDay(for: anchor), duration: 30 * 86_400)
        case .quarter:
            // Worked out by hand: Foundation's own quarter intervals are not reliable on every platform.
            let first = ((month - 1) / 3) * 3 + 1
            let start = date(year, first)
            return span(start, calendar.date(byAdding: .month, value: 3, to: start) ?? start.addingTimeInterval(91 * 86_400))
        case .year:
            return calendar.dateInterval(of: .year, for: anchor) ?? DateInterval(start: date(year, 1), duration: 365 * 86_400)
        case .season:
            let first = Self.seasonStartYear(year: year, month: month)
            return span(date(first, 10), date(first + 1, 5))
        case .custom:
            let a = calendar.startOfDay(for: customStart ?? anchor)
            let b = calendar.startOfDay(for: customEnd ?? customStart ?? anchor)
            let lo = min(a, b), hi = max(a, b)
            let end = calendar.date(byAdding: .day, value: 1, to: hi) ?? hi.addingTimeInterval(86_400)
            return DateInterval(start: lo, end: max(end, lo.addingTimeInterval(3600)))
        }
    }

    /// The span just before, of the same kind (same number of days for Custom).
    public func previousInterval(calendar: Calendar = .current) -> DateInterval {
        shifted(by: -1, calendar: calendar).interval(calendar: calendar)
    }

    /// The season a month belongs to, by the year it starts in. May to September count as the winter just ended.
    static func seasonStartYear(year: Int, month: Int) -> Int { month >= 10 ? year : year - 1 }

    /// The period `steps` periods later (earlier when negative).
    public func shifted(by steps: Int, calendar: Calendar = .current) -> ReportPeriod {
        guard steps != 0 else { return self }
        var copy = self
        func add(_ unit: Calendar.Component, _ n: Int, _ to: Date) -> Date { calendar.date(byAdding: unit, value: n, to: to) ?? to }
        switch kind {
        case .week: copy.anchor = add(.day, 7 * steps, anchor)
        case .month: copy.anchor = add(.month, steps, interval(calendar: calendar).start)
        case .quarter: copy.anchor = add(.month, 3 * steps, interval(calendar: calendar).start)
        case .year: copy.anchor = add(.year, steps, interval(calendar: calendar).start)
        case .season:
            let start = interval(calendar: calendar).start      // October 1
            copy.anchor = add(.day, 14, add(.year, steps, start))
        case .custom:
            let span = interval(calendar: calendar)
            let days = max(calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 1, 1)
            let start = add(.day, days * steps, span.start)
            copy.customStart = start
            copy.customEnd = add(.day, days - 1, start)
            copy.anchor = start
        }
        return copy
    }

    /// True when the period holds `now` or is later, so there is nothing newer to move to.
    public func isCurrentOrLater(now: Date, calendar: Calendar = .current) -> Bool {
        interval(calendar: calendar).end > now
    }

    /// "December 2026", "Dec 6 – 12, 2026", "Q4 2026", "2026", "Winter 2026–27".
    public func title(calendar: Calendar = .current) -> String {
        let span = interval(calendar: calendar)
        let last = span.end.addingTimeInterval(-1)
        func fmt(_ template: String, _ d: Date) -> String {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = calendar.locale ?? Locale(identifier: "en_US_POSIX")
            f.setLocalizedDateFormatFromTemplate(template)
            return f.string(from: d)
        }
        let y = calendar.component(.year, from: span.start)
        switch kind {
        case .month: return fmt("MMMMyyyy", span.start)
        case .year: return String(y)
        case .quarter: return "Q\((calendar.component(.month, from: span.start) - 1) / 3 + 1) \(y)"
        case .season: return "Winter \(y)\u{2013}\(String(format: "%02d", (y + 1) % 100))"
        case .week, .custom:
            let sameDay = calendar.isDate(span.start, inSameDayAs: last)
            if sameDay { return fmt("MMMdyyyy", span.start) }
            let sameYear = calendar.component(.year, from: last) == y
            return "\(fmt(sameYear ? "MMMd" : "MMMdyyyy", span.start)) \u{2013} \(fmt("MMMdyyyy", last))"
        }
    }

    /// Chart steps: days for a week or month, weeks for a quarter, months for a year or season.
    public func bucketUnit(calendar: Calendar = .current) -> ReportBucketUnit {
        switch kind {
        case .week, .month: return .day
        case .quarter: return .week
        case .year, .season: return .month
        case .custom:
            let span = interval(calendar: calendar)
            let days = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
            return days <= 62 ? .day : (days <= 190 ? .week : .month)
        }
    }
}

public enum ReportBucketUnit: String, Sendable {
    case day, week, month
}

// MARK: - Change

public enum ReportChange {
    /// Percent more (or less, when negative) than before, to one decimal. Both zero is no change (0). Nothing before but
    /// something now has no fair percent, so it is nil: show "New" rather than an endless increase.
    public static func percent(_ current: Int, _ previous: Int) -> Double? {
        if previous == 0 { return current == 0 ? 0 : nil }
        let raw = Double(current - previous) / Double(abs(previous)) * 100
        return (raw * 10).rounded() / 10
    }

    public static func percent(_ current: Double, _ previous: Double) -> Double? {
        guard current.isFinite, previous.isFinite else { return nil }
        if abs(previous) < 0.000_001 { return abs(current) < 0.000_001 ? 0 : nil }
        return ((current - previous) / abs(previous) * 1000).rounded() / 10
    }

    public static func percent(_ current: Money, _ previous: Money) -> Double? { percent(current.cents, previous.cents) }

    /// "↑12%", "↓3.5%", "No change" or "New".
    public static func text(_ change: Double?) -> String {
        guard let change else { return "New" }
        if change == 0 { return "No change" }
        let size = abs(change)
        let number = size >= 10 || size == size.rounded() ? String(format: "%.0f", size) : String(format: "%.1f", size)
        return "\(change > 0 ? "\u{2191}" : "\u{2193}")\(number)%"
    }
}

// MARK: - Tax and discounts

/// Where the Reports page reads tax and discounts from an invoice: its own totals (see `InvoiceTotals`), so the report
/// always agrees with the bill the client got.
public enum ReportInvoiceAmounts {
    public static func tax(_ invoice: Invoice) -> Money { invoice.totals.tax }
    public static func discount(_ invoice: Invoice) -> Money { invoice.totals.discount }
    /// True now that invoices carry tax and discounts. The screen hides its "not on invoices yet" notes.
    public static let tracksTaxAndDiscounts = true
}

// MARK: - Snapshot

/// One chart step: a day, a week or a month.
public struct ReportBucket: Equatable, Identifiable, Sendable {
    public let index: Int
    public let start: Date
    /// Invoices dated in this step, split by what is paid so far and what is still owed.
    public var invoiced: Money = .zero
    public var paid: Money = .zero
    public var unpaid: Money = .zero
    /// Payments received in this step.
    public var received: Money = .zero
    public var expenses: Money = .zero
    public var tax: Money = .zero
    public var discounts: Money = .zero
    public var tipTaps: Int = 0
    public var id: Int { index }

    public init(index: Int, start: Date) {
        self.index = index
        self.start = start
    }
}

/// A named share of a total, for the donut charts. "Other" gathers what did not make the top list.
public struct ReportSlice: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let amount: Money
    public let isOther: Bool

    public init(id: String, name: String, amount: Money, isOther: Bool = false) {
        self.id = id
        self.name = name
        self.amount = amount
        self.isOther = isOther
    }
}

/// Every number for one period.
public struct ReportFigures: Equatable, Sendable {
    /// Sent invoices dated in the period (drafts and void invoices are left out).
    public var invoiced: Money = .zero
    public var invoiceCount = 0
    /// Of those invoices, what has been paid so far and what is still owed.
    public var paid: Money = .zero
    public var unpaid: Money = .zero
    /// Of the unpaid, what is past its due date today.
    public var overdue: Money = .zero
    /// Payments received in the period, on any invoice. This is what profit is worked out from.
    public var received: Money = .zero
    public var tax: Money = .zero
    public var discounts: Money = .zero
    public var expenses: Money = .zero
    public var laborCost: Money = .zero
    /// Received minus expenses and crew pay (the same sum as the Profit screen).
    public var netProfit: Money = .zero
    public var jobsCompleted = 0
    public var visits = 0
    public var stormsWorked = 0
    public var crewHours: Double = 0
    /// Times clients tapped Tip the crew or Send a coffee. The money goes straight to the crew, so amounts are not known.
    public var tipTaps = 0
    /// Clients whose first invoice ever is in the period.
    public var newClients = 0
    public var clientsInvoiced = 0

    public var averageInvoice: Money { invoiceCount > 0 ? Money(cents: Int((Double(invoiced.cents) / Double(invoiceCount)).rounded())) : .zero }

    public init() {}
}

/// Everything on the Reports page for one period, next to the period before it.
public struct ReportsSnapshot: Equatable, Sendable {
    public let period: ReportPeriod
    public let interval: DateInterval
    public let previousInterval: DateInterval
    public let unit: ReportBucketUnit
    public let current: ReportFigures
    public let previous: ReportFigures
    /// Clients on the books today (leads left out).
    public let totalClients: Int
    public let buckets: [ReportBucket]
    public let previousBuckets: [ReportBucket]
    /// Running total of invoiced money, one value per step up to today (steps still in the future are left out).
    public let cumulativeInvoiced: [Money]
    public let previousCumulativeInvoiced: [Money]
    public let expensesByCategory: [ExpenseCategoryTotal]
    public let revenueByClient: [ReportSlice]
    public let revenueByService: [ReportSlice]
    /// People with clocked hours but no hourly rate, so their pay is missing from net profit.
    public let missingRates: [String]

    /// True when the period has nothing at all to show.
    public var isEmpty: Bool {
        current.invoiceCount == 0 && current.received.cents == 0 && current.expenses.cents == 0 && current.jobsCompleted == 0
            && current.visits == 0 && current.crewHours == 0
    }

    public func change(_ figure: KeyPath<ReportFigures, Money>) -> Double? {
        ReportChange.percent(current[keyPath: figure], previous[keyPath: figure])
    }

    public func change(_ figure: KeyPath<ReportFigures, Int>) -> Double? {
        ReportChange.percent(current[keyPath: figure], previous[keyPath: figure])
    }

    public static func compute(for data: AppData, period: ReportPeriod, now: Date, calendar: Calendar = .current,
                               topClients: Int = 5) -> ReportsSnapshot {
        let span = period.interval(calendar: calendar)
        let before = period.previousInterval(calendar: calendar)
        let unit = period.bucketUnit(calendar: calendar)
        let firstInvoice = firstInvoiceDates(data)
        let cur = Tally(data, span, unit: unit, now: now, calendar: calendar, firstInvoice: firstInvoice)
        let prev = Tally(data, before, unit: unit, now: now, calendar: calendar, firstInvoice: firstInvoice)

        func running(_ buckets: [ReportBucket], upTo limit: Date?) -> [Money] {
            var total = 0
            var out: [Money] = []
            for b in buckets {
                if let limit, b.start > limit { break }
                total += b.invoiced.cents
                out.append(Money(cents: total))
            }
            return out
        }

        // Revenue by client: largest first, the rest gathered into Other.
        var byClient: [UUID: Int] = [:]
        for inv in cur.invoices { byClient[inv.customerID, default: 0] += inv.total.cents }
        let names = Dictionary(data.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        let ranked = byClient.map { (id: $0.key, cents: $0.value, name: names[$0.key] ?? "Removed client") }
            .sorted { $0.cents != $1.cents ? $0.cents > $1.cents : $0.name < $1.name }
        let keep = max(topClients, 1)
        var clientSlices = ranked.prefix(keep).map { ReportSlice(id: $0.id.uuidString, name: $0.name, amount: Money(cents: $0.cents)) }
        let rest = ranked.dropFirst(keep).reduce(0) { $0 + $1.cents }
        if rest != 0 { clientSlices.append(ReportSlice(id: "other", name: "Other clients", amount: Money(cents: rest), isOther: true)) }

        // Revenue by service: storm lines are snow work; otherwise the job the visit came from, then the line's words.
        var kindOfInvoice: [UUID: JobKind] = [:]
        for job in data.jobs { for invoiceID in (job.invoicedVisits ?? [:]).values { kindOfInvoice[invoiceID] = job.kind } }
        var byService: [String: Int] = [:]
        for inv in cur.invoices {
            for line in inv.lines {
                byService[serviceName(for: line, jobKind: kindOfInvoice[inv.id]), default: 0] += line.amount.cents
            }
        }
        let serviceSlices = byService.filter { $0.value != 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { ReportSlice(id: $0.key, name: $0.key, amount: Money(cents: $0.value)) }

        return ReportsSnapshot(period: period, interval: span, previousInterval: before, unit: unit,
                               current: cur.figures, previous: prev.figures,
                               totalClients: data.customers.filter { !$0.isLead }.count,
                               buckets: cur.buckets, previousBuckets: prev.buckets,
                               cumulativeInvoiced: running(cur.buckets, upTo: now),
                               previousCumulativeInvoiced: running(prev.buckets, upTo: nil),
                               expensesByCategory: cur.byCategory, revenueByClient: clientSlices,
                               revenueByService: serviceSlices, missingRates: cur.missingRates)
    }

    /// The service an invoice line was for, in words for the chart.
    static func serviceName(for line: InvoiceLineItem, jobKind: JobKind?) -> String {
        if line.isLateFee { return "Late fees" }
        if line.stormID != nil { return JobKind.snowPlowing.title }
        if let jobKind, jobKind != .other { return jobKind.title }
        let words = line.description.lowercased()
        if words.contains("salt") || words.contains("ice") || words.contains("sand") { return JobKind.salting.title }
        if words.contains("plow") || words.contains("snow") || words.contains("push") || words.contains("shovel") { return JobKind.snowPlowing.title }
        if words.contains("mow") || words.contains("lawn") || words.contains("trim") || words.contains("fertil") { return JobKind.lawnCare.title }
        if words.contains("cleanup") || words.contains("clean-up") || words.contains("leaf") || words.contains("leaves") { return JobKind.cleanup.title }
        return JobKind.other.title
    }

    /// When each client was first sent an invoice, for counting new clients.
    static func firstInvoiceDates(_ data: AppData) -> [UUID: Date] {
        var first: [UUID: Date] = [:]
        for inv in data.invoices where counts(inv) {
            if let seen = first[inv.customerID], seen <= inv.issueDate { continue }
            first[inv.customerID] = inv.issueDate
        }
        return first
    }

    /// Sent and not void. A draft has not been billed to anyone yet.
    static func counts(_ invoice: Invoice) -> Bool { !invoice.isVoid && invoice.sentAt != nil }

    /// The start of each chart step in the span.
    static func bucketStarts(_ span: DateInterval, unit: ReportBucketUnit, calendar: Calendar) -> [Date] {
        var out: [Date] = []
        var next = span.start
        var i = 0
        while next < span.end && i < 400 {
            out.append(next)
            i += 1
            let step: Date?
            switch unit {
            case .day: step = calendar.date(byAdding: .day, value: i, to: span.start)
            case .week: step = calendar.date(byAdding: .day, value: 7 * i, to: span.start)
            case .month: step = calendar.date(byAdding: .month, value: i, to: span.start)
            }
            guard let s = step, s > next else { break }
            next = s
        }
        return out
    }

    /// Everything added up for one span.
    private struct Tally {
        var figures = ReportFigures()
        var buckets: [ReportBucket]
        var invoices: [Invoice] = []
        var byCategory: [ExpenseCategoryTotal] = []
        var missingRates: [String] = []

        init(_ data: AppData, _ span: DateInterval, unit: ReportBucketUnit, now: Date, calendar: Calendar, firstInvoice: [UUID: Date]) {
            func inSpan(_ d: Date) -> Bool { d >= span.start && d < span.end }
            let starts = ReportsSnapshot.bucketStarts(span, unit: unit, calendar: calendar)
            buckets = starts.enumerated().map { ReportBucket(index: $0.offset, start: $0.element) }
            func slot(_ d: Date) -> Int? {
                guard inSpan(d), !starts.isEmpty else { return nil }
                var lo = 0, hi = starts.count - 1
                while lo < hi {                                 // the last step that starts on or before the date
                    let mid = (lo + hi + 1) / 2
                    if starts[mid] <= d { lo = mid } else { hi = mid - 1 }
                }
                return lo
            }

            var f = ReportFigures()
            var clients = Set<UUID>()
            for inv in data.invoices where ReportsSnapshot.counts(inv) {
                for p in inv.payments where inSpan(p.date) {
                    f.received = f.received + p.amount
                    if let i = slot(p.date) { buckets[i].received = buckets[i].received + p.amount }
                }
                guard inSpan(inv.issueDate) else { continue }
                invoices.append(inv)
                let owed = Money(cents: max(inv.balance.cents, 0))
                let paid = inv.total - owed
                let tax = ReportInvoiceAmounts.tax(inv), discount = ReportInvoiceAmounts.discount(inv)
                f.invoiced = f.invoiced + inv.total
                f.invoiceCount += 1
                f.paid = f.paid + paid
                f.unpaid = f.unpaid + owed
                if inv.status(now: now, calendar: calendar) == .overdue { f.overdue = f.overdue + owed }
                f.tax = f.tax + tax
                f.discounts = f.discounts + discount
                clients.insert(inv.customerID)
                if let i = slot(inv.issueDate) {
                    buckets[i].invoiced = buckets[i].invoiced + inv.total
                    buckets[i].paid = buckets[i].paid + paid
                    buckets[i].unpaid = buckets[i].unpaid + owed
                    buckets[i].tax = buckets[i].tax + tax
                    buckets[i].discounts = buckets[i].discounts + discount
                }
            }
            f.clientsInvoiced = clients.count
            f.newClients = firstInvoice.values.filter(inSpan).count

            // Spending and crew pay come from the Profit screen's own sums, so the two screens always agree.
            let profit = ProfitReport.compute(for: data, interval: span, previous: nil, now: now)
            f.expenses = profit.expensesTotal
            f.laborCost = profit.laborCost
            f.crewHours = profit.laborHours
            f.netProfit = profit.profit
            byCategory = profit.byCategory
            missingRates = profit.missingRates
            for e in profit.expenses { if let i = slot(e.date) { buckets[i].expenses = buckets[i].expenses + e.amount } }

            // Jobs: a one-off job by its day; a repeating job by each visit marked done.
            for job in data.jobs where !job.isTask {
                if job.repeats {
                    guard job.status != .cancelled else { continue }
                    for (key, status) in job.occurrenceStatuses ?? [:] where status == .done {
                        if let day = Self.day(key, calendar: calendar), inSpan(day) { f.jobsCompleted += 1 }
                    }
                } else if job.status == .done && inSpan(job.start) {
                    f.jobsCompleted += 1
                }
            }

            // Visits and storms: a storm counts once whether it was run in Storm mode, logged on visits, or both.
            var storms = Set<String>()
            func stormKey(_ s: String) -> String? {
                let k = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return k.isEmpty ? nil : k
            }
            for entry in data.visitLog.entries where inSpan(entry.record.arrival) {
                guard case .completed = entry.record.status else { continue }
                f.visits += 1
                if let k = stormKey(entry.record.stormID) { storms.insert(k) }
            }
            for run in data.stormRuns where inSpan(run.startedAt) {
                if let k = stormKey(run.stormName) { storms.insert(k) } else { storms.insert(run.stormID.uuidString) }
            }
            f.stormsWorked = storms.count

            for item in data.activity.feed where (item.kind == .tip || item.kind == .coffee) && inSpan(item.at) {
                f.tipTaps += 1
                if let i = slot(item.at) { buckets[i].tipTaps += 1 }
            }
            figures = f
        }

        /// "2027-01-15" back to the start of that day.
        static func day(_ key: String, calendar: Calendar) -> Date? {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
        }
    }
}

// MARK: - Spreadsheet

public enum ReportsCSV {
    public static let columns = ["Section", "Item", "This period", "Previous period", "Change"]

    /// The whole report as one spreadsheet: the totals next to the period before, then the breakdowns.
    /// Amounts are plain numbers (no currency sign), so a spreadsheet can add them up.
    public static func export(_ s: ReportsSnapshot, title: String) -> String {
        func pct(_ c: Double?) -> String { c.map { String(format: "%.1f%%", $0) } ?? "" }
        func money(_ section: String, _ name: String, _ kp: KeyPath<ReportFigures, Money>) -> [String] {
            [AccountingCSV.text(section), AccountingCSV.text(name), AccountingCSV.plain(AccountingCSV.amount(s.current[keyPath: kp])),
             AccountingCSV.plain(AccountingCSV.amount(s.previous[keyPath: kp])), AccountingCSV.plain(pct(s.change(kp)))]
        }
        func count(_ section: String, _ name: String, _ kp: KeyPath<ReportFigures, Int>) -> [String] {
            [AccountingCSV.text(section), AccountingCSV.text(name), AccountingCSV.plain(String(s.current[keyPath: kp])),
             AccountingCSV.plain(String(s.previous[keyPath: kp])), AccountingCSV.plain(pct(s.change(kp)))]
        }
        var rows: [[String]] = [[AccountingCSV.text("Report"), AccountingCSV.text(title), "", "", ""]]
        rows += [
            money("Money", "Total invoiced", \.invoiced), money("Money", "Paid", \.paid), money("Money", "Unpaid", \.unpaid),
            money("Money", "Overdue", \.overdue), money("Money", "Payments received", \.received),
            money("Money", "Average invoice", \.averageInvoice), money("Money", "Tax", \.tax),
            money("Money", "Discounts", \.discounts), money("Money", "Expenses", \.expenses),
            money("Money", "Crew pay", \.laborCost), money("Money", "Net profit", \.netProfit),
            count("Operations", "Invoices", \.invoiceCount), count("Operations", "Jobs completed", \.jobsCompleted),
            count("Operations", "Visits logged", \.visits), count("Operations", "Storms worked", \.stormsWorked),
            [AccountingCSV.text("Operations"), AccountingCSV.text("Crew hours"), AccountingCSV.plain(String(format: "%.2f", s.current.crewHours)),
             AccountingCSV.plain(String(format: "%.2f", s.previous.crewHours)),
             AccountingCSV.plain(pct(ReportChange.percent(s.current.crewHours, s.previous.crewHours)))],
            count("Operations", "Tip taps", \.tipTaps),
            [AccountingCSV.text("Clients"), AccountingCSV.text("Total clients"), AccountingCSV.plain(String(s.totalClients)), "", ""],
            count("Clients", "New clients", \.newClients), count("Clients", "Clients invoiced", \.clientsInvoiced),
        ]
        for c in s.expensesByCategory {
            rows.append([AccountingCSV.text("Expenses by category"), AccountingCSV.text(c.category.title), AccountingCSV.plain(AccountingCSV.amount(c.total)), "", ""])
        }
        for c in s.revenueByClient {
            rows.append([AccountingCSV.text("Revenue by client"), AccountingCSV.text(c.name), AccountingCSV.plain(AccountingCSV.amount(c.amount)), "", ""])
        }
        for c in s.revenueByService {
            rows.append([AccountingCSV.text("Revenue by service"), AccountingCSV.text(c.name), AccountingCSV.plain(AccountingCSV.amount(c.amount)), "", ""])
        }
        return AccountingCSV.file(header: columns, rows: rows)
    }

    /// "Ridgeline report December 2026.csv"
    public static func filename(title: String) -> String {
        let safe = title.map { $0.isLetter || $0.isNumber || $0 == " " ? $0 : "-" }
        return "Ridgeline report \(String(safe)).csv"
    }
}

// MARK: - Sample numbers

/// Made-up numbers for the Reports page's Sample data switch and the screenshots, so a new business can see what the page
/// will show. Every client is called "Sample …" so the numbers can never be mistaken for real ones. Nothing here is saved.
public enum ReportsSample {
    public static func data(now: Date, calendar: Calendar = .current) -> AppData {
        var d = AppData()
        add(to: &d, now: now, calendar: calendar)
        return d
    }

    /// Adds sample clients, invoices, payments, expenses, visits, storms and crew hours covering the last fifteen months.
    public static func add(to d: inout AppData, now: Date, calendar: Calendar = .current) {
        let names = ["Sample Lakeside Clinic", "Sample Oak Ridge HOA", "Sample Maple Plaza", "Sample Pat Miller", "Sample Sam's Auto",
                     "Sample Dana Reyes", "Sample Northgate Mall", "Sample Hilltop Storage", "Sample Grace Kim", "Sample Ben Carter",
                     "Sample River Apartments", "Sample Ava Brooks"]
        let weights = [9, 8, 6, 2, 5, 2, 10, 4, 1, 2, 7, 1]          // bigger lots bill more
        var customers: [Customer] = [], sites: [Site] = []
        for (i, n) in names.enumerated() {
            let c = Customer(name: n, phone: AppData.samplePhone)
            customers.append(c)
            sites.append(Site(customerID: c.id, address: "\(100 + i * 12) Sample St"))
        }
        d.customers += customers
        d.sites += sites
        let today = calendar.startOfDay(for: now)
        var number = 9000
        let lines = [("Plow and salt, storm", true), ("Driveway push", true), ("Salt walkways", false), ("Lot plowing", true),
                     ("Fall cleanup", false), ("Mow and trim", false)]
        // Invoices every couple of days going back 15 months; this month a bit busier than last, so the change is upward.
        for back in stride(from: 455, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { continue }
            let month = calendar.component(.month, from: day)
            let winter = month >= 11 || month <= 3
            let every = winter ? 2 : 4
            guard back % every == 0 else { continue }
            let who = (back * 7 + month) % names.count
            let kind = winter ? (back % 6 == 0 ? 2 : (back % 4 == 0 ? 0 : (back % 3 == 0 ? 3 : 1))) : (back % 3 == 0 ? 4 : 5)
            let base = 45 + weights[who] * (winter ? 38 : 14) + (back % 5) * 9
            let boost = back < 31 ? 1.15 : 1.0
            number += 1
            var inv = Invoice(number: "S-\(number)", customerID: customers[who].id, siteID: sites[who].id,
                              issueDate: day.addingTimeInterval(9 * 3600), dueDate: day.addingTimeInterval(15 * 86_400),
                              lines: [InvoiceLineItem(description: lines[kind].0, amount: Money(dollars: Int(Double(base) * boost)),
                                                      stormID: lines[kind].1 && winter ? "Sample storm \(month)" : nil)])
            // Sales tax on everything, and a tenth off now and then, so the Tax and Discounts tiles have numbers.
            try? inv.setTax(InvoiceTax(label: "Sales tax", rateMillipercent: 6_875))
            if back % 5 == 0 { try? inv.setDiscount(.percent(10_000)) }
            try? inv.markSent(at: inv.issueDate)
            // Older invoices are paid; about half of the last three weeks are still open.
            if back > 21 || back % 4 == 0 {
                let paidOn = min(inv.issueDate.addingTimeInterval(Double(3 + back % 6) * 86_400), now)
                try? inv.record(ManualPayment(amount: inv.total, date: paidOn, method: back % 2 == 0 ? .check : .card))
            }
            d.invoices.append(inv)
        }
        // Spending: fuel weekly, salt in winter, the odd repair, insurance monthly.
        for back in stride(from: 455, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -back, to: today)?.addingTimeInterval(14 * 3600) else { continue }
            let month = calendar.component(.month, from: day), winter = month >= 11 || month <= 3
            if back % 7 == 3 { try? d.saveExpense(Expense(date: day, category: .fuel, amount: Money(dollars: winter ? 210 : 120), vendor: "Sample fuel")) }
            if winter && back % 9 == 1 { try? d.saveExpense(Expense(date: day, category: .saltAndMaterials, amount: Money(dollars: 640), vendor: "Sample salt yard")) }
            if back % 37 == 5 { try? d.saveExpense(Expense(date: day, category: .repairs, amount: Money(dollars: 380), vendor: "Sample truck shop")) }
            if calendar.component(.day, from: day) == 1 { try? d.saveExpense(Expense(date: day, category: .insurance, amount: Money(dollars: 290), vendor: "Sample insurer")) }
            if back % 60 == 11 { try? d.saveExpense(Expense(date: day, category: .equipment, amount: Money(dollars: 520), vendor: "Sample equipment")) }
            // Crew time and visits on storm days.
            if winter && back % 5 == 0 {
                d.timeEntries.append(TimeEntry(memberName: "Sample Crew", start: day.addingTimeInterval(-10 * 3600), end: day.addingTimeInterval(-3 * 3600)))
                d.storms.append(StormEvent(name: "Sample storm \(back)", start: day.addingTimeInterval(-12 * 3600), forecastInches: 4))
                for k in 0..<4 {
                    d.visitLog.append(VisitRecord(siteID: sites[(back + k) % sites.count].id, crewMemberName: "Sample Crew",
                                                  stormID: "Sample storm \(back)", arrival: day.addingTimeInterval(Double(-9 + k) * 3600)))
                }
                _ = try? d.addJob(title: "Sample plow run", kind: .snowPlowing, customerID: customers[back % customers.count].id,
                                  siteID: sites[back % sites.count].id, start: day.addingTimeInterval(-9 * 3600), now: day)
                if let last = d.jobs.indices.last { d.jobs[last].status = .done }
            }
            if back % 6 == 2 && back < 30 {
                d.activity.feed.append(ActivityItem(id: "sample.tip.\(back)", kind: back % 12 == 2 ? .coffee : .tip, at: day,
                                                    title: names[back % names.count], body: "Tapped Tip the crew on your tracker."))
            }
        }
    }
}
