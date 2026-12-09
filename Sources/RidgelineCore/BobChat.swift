import Foundation

/// The rules behind the Bob chat screen (AssistantView.swift) that can be checked without a screen: which bubbles sit
/// together, where a time line goes between them, what kind of card a change gets, and when the allowance is worth a line.
public enum BobChat {
    /// The assistant's name, shown in the chat header and wherever the feature is labelled.
    public static let name = "Bob"
    public static let subtitle = "Ridgeline assistant"
    public static let intro = "Hi, I'm Bob. I can check your schedule, add clients, create jobs and send invoices. What do you need?"

    /// Who a line in the chat is from. `.system` lines (notes, problems) sit in the middle and break a group.
    public enum Sender: Equatable, Sendable { case me, bob, system }

    /// How one line is drawn: a time line above it, and where it falls in its run of bubbles from the same sender.
    /// The last bubble of a run gets the tail, like Messages.
    public struct Placement: Equatable, Sendable {
        public var showsTime: Bool
        public var startsGroup: Bool
        public var endsGroup: Bool
        public init(showsTime: Bool, startsGroup: Bool, endsGroup: Bool) {
            self.showsTime = showsTime; self.startsGroup = startsGroup; self.endsGroup = endsGroup
        }
    }

    /// A new time line after this long a pause (Messages uses about a quarter of an hour).
    public static let timeGap: TimeInterval = 15 * 60
    /// Bubbles from the same sender this close together share a group (one tail, tight spacing).
    public static let groupGap: TimeInterval = 5 * 60

    /// One placement per line, in order. The first line always gets a time line.
    public static func placements(_ lines: [(sender: Sender, date: Date)]) -> [Placement] {
        var result: [Placement] = []
        for (i, line) in lines.enumerated() {
            let previous = i > 0 ? lines[i - 1] : nil
            let showsTime = previous.map { line.date.timeIntervalSince($0.date) >= timeGap } ?? true
            let joinsPrevious = !showsTime && previous.map { joins($0, line) } == true
            result.append(Placement(showsTime: showsTime, startsGroup: !joinsPrevious, endsGroup: true))
            if joinsPrevious { result[i - 1].endsGroup = false }
        }
        return result
    }

    private static func joins(_ a: (sender: Sender, date: Date), _ b: (sender: Sender, date: Date)) -> Bool {
        a.sender == b.sender && a.sender != .system && b.date.timeIntervalSince(a.date) < groupGap
    }

    /// "Today 9:38 PM", "Yesterday 9:38 PM", "Monday 9:38 PM" within the last week, then "Dec 3 9:38 PM"
    /// ("Dec 3, 2025 9:38 PM" in another year). The time follows the phone's 12 or 24 hour setting.
    public static func timeLine(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        func format(_ template: String) -> String {
            let f = DateFormatter()
            f.locale = locale
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: locale) ?? template
            return f.string(from: date)
        }
        let time = format("jmm")
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) { return "Yesterday \(time)" }
        let startOfToday = calendar.startOfDay(for: now)
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday), date >= weekAgo, date < startOfToday {
            return "\(format("EEEE")) \(time)"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return "\(format(sameYear ? "MMMd" : "yMMMd")) \(time)"
    }

    /// What a change Bob made is about, for the small card under his bubble.
    public enum ChangeKind: String, Equatable, Sendable {
        case invoice, payment, job, client, request, other

        public var title: String {
            switch self {
            case .invoice: return "Invoice"
            case .payment: return "Payment"
            case .job: return "Job"
            case .client: return "Client"
            case .request: return "Client request"
            case .other: return "Done"
            }
        }

        public var icon: String {
            switch self {
            case .invoice: return "doc.text.fill"
            case .payment: return "dollarsign.circle.fill"
            case .job: return "calendar"
            case .client: return "person.crop.circle.fill"
            case .request: return "tray.fill"
            case .other: return "checkmark.circle.fill"
            }
        }
    }

    /// Reads the first line of a tool's result ("Created invoice INV-0004 for Pat Miller", "Added Pat Miller.",
    /// "Created job \"Plow\" for ...", "Marked \"Plow\" done.", "Recorded $45.00 on INV-0004 (cash). ...", "Created draft INV-0005 for $45.00.").
    public static func changeKind(_ text: String) -> ChangeKind {
        let t = text.lowercased()
        if t.contains("payment") || t.contains(" paid") || t.hasPrefix("recorded") { return .payment }
        if t.contains("invoice") || t.contains("billed") || t.contains("draft") || t.contains("inv-") { return .invoice }
        if t.contains("request") || t.contains("message as read") { return .request }
        if t.contains("job") || t.contains("task") || t.contains("visit") || t.hasPrefix("marked") || t.hasPrefix("scheduled") { return .job }
        if t.hasPrefix("added") || t.contains("client") || t.contains("lead") { return .client }
        return .other
    }

    /// Under this share left (80% used), the chat shows a small line about the allowance. Above it, it lives in the menu.
    public static let lowAllowanceUsedPercent = 80

    public static func showsAllowanceLine(usedPercent: Int?) -> Bool {
        guard let used = usedPercent else { return false }
        return used >= lowAllowanceUsedPercent
    }
}
