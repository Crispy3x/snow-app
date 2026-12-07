import Foundation

// What's New: the short "newsletter" of changes shown once after an update.
//
// To announce a release, add entries to the top of `ReleaseNotes.all` (newest first) with the version they ship in.
// That is all: anyone whose last seen version is older sees the new cards the next time they open the app, and
// Settings, What's New always lists every entry. A first-ever install never sees them (the welcome steps cover it).

/// A dotted version number such as "3.0.0" or "3.10.2". Compared number by number, so 3.10.0 is newer than 3.9.0,
/// and missing parts count as zero (3.0 is the same as 3.0.0).
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// Nil for text that is not a version. A trailing label like "3.1.0-beta" or "3.1.0 (42)" is ignored.
    public init?(_ text: String) {
        let core = text.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "." }
        let pieces = core.split(separator: ".", omittingEmptySubsequences: false)
        guard !core.isEmpty, !pieces.isEmpty else { return nil }
        var out: [Int] = []
        for piece in pieces {
            guard let n = Int(piece), n >= 0 else { return nil }
            out.append(n)
        }
        parts = out
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    private func part(_ i: Int) -> Int { i < parts.count ? parts[i] : 0 }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) where a.part(i) != b.part(i) {
            return a.part(i) < b.part(i)
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        !(a < b) && !(b < a)
    }

    public func hash(into hasher: inout Hasher) {
        var trimmed = parts
        while trimmed.last == 0 { trimmed.removeLast() }
        hasher.combine(trimmed)
    }
}

/// One card on the What's New page.
public struct ReleaseNote: Identifiable, Equatable, Sendable {
    /// Where a card's link goes. The app maps each one to a screen.
    public enum Destination: String, CaseIterable, Sendable {
        case weather, routePlanner, notificationSettings, timeClock, assistant
        /// The saved routes list in the route planner (SavedRoutes.swift).
        case savedRoutes
    }

    /// The link at the bottom right of a card, like "See the forecast".
    public struct Action: Equatable, Sendable {
        public let label: String
        public let destination: Destination
        public init(_ label: String, opens destination: Destination) {
            self.label = label
            self.destination = destination
        }
    }

    /// The colors of a card's picture.
    public enum Art: String, CaseIterable, Sendable {
        case sky, night, sunrise, forest, sparkle, steel
    }

    public let id: String
    public let version: String
    public let date: Date
    public let headline: String
    public let body: String
    /// An SF Symbol for the card's picture.
    public let symbol: String
    public let art: Art
    public let action: Action?

    public init(id: String, version: String, date: Date, headline: String, body: String, symbol: String, art: Art, action: Action? = nil) {
        self.id = id
        self.version = version
        self.date = date
        self.headline = headline
        self.body = body
        self.symbol = symbol
        self.art = art
        self.action = action
    }

    public var appVersion: AppVersion? { AppVersion(version) }
}

public enum ReleaseNotes {
    /// What to do when the app opens.
    public enum Decision: Equatable, Sendable {
        /// Nothing new since last time.
        case nothing
        /// A first-ever install: remember this version, show nothing.
        case recordOnly(String)
        /// Show these cards, then remember the version.
        case show([ReleaseNote], version: String)
    }

    /// The version What's New counts up to: the newest of the app's own version and the newest note,
    /// so notes written for the build being shipped show even if the build number lags behind.
    public static func currentVersion(appVersion: String?, notes: [ReleaseNote] = all) -> String {
        let candidates = ([appVersion].compactMap { $0 } + notes.map(\.version)).compactMap(AppVersion.init)
        return candidates.max()?.description ?? "0"
    }

    /// Notes newer than `lastSeen` and no newer than `current`, newest first. Nil `lastSeen` means every note.
    public static func unseen(lastSeen: String?, current: String, notes: [ReleaseNote] = all) -> [ReleaseNote] {
        let seen = lastSeen.flatMap(AppVersion.init)
        let cap = AppVersion(current)
        return sorted(notes.filter { note in
            guard let v = note.appVersion else { return false }
            if let seen, v <= seen { return false }
            if let cap, v > cap { return false }
            return true
        })
    }

    /// Newest version first, then newest date, keeping the catalog's order for ties.
    public static func sorted(_ notes: [ReleaseNote]) -> [ReleaseNote] {
        notes.enumerated().sorted { a, b in
            let va = a.element.appVersion ?? AppVersion("0")!, vb = b.element.appVersion ?? AppVersion("0")!
            if va != vb { return va > vb }
            if a.element.date != b.element.date { return a.element.date > b.element.date }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Decides what to show at launch.
    /// - Parameters:
    ///   - lastSeen: the version saved on this device last time, nil if none was ever saved.
    ///   - current: `currentVersion(appVersion:)`.
    ///   - hadDataBefore: true when this device already had the business's data before this launch. With no saved
    ///     version that means an update from a build older than What's New, so the cards show; without data it is a
    ///     brand-new install and nothing shows.
    public static func decide(lastSeen: String?, current: String, hadDataBefore: Bool, notes: [ReleaseNote] = all) -> Decision {
        if lastSeen == nil && !hadDataBefore { return .recordOnly(current) }
        let fresh = unseen(lastSeen: lastSeen, current: current, notes: notes)
        if fresh.isEmpty {
            if let lastSeen, let a = AppVersion(lastSeen), let b = AppVersion(current), a >= b { return .nothing }
            return .recordOnly(current)
        }
        return .show(fresh, version: current)
    }

    /// "Today", "Yesterday", "14 days ago", "3 months ago".
    public static func relativeDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2..<45: return "\(days) days ago"
        case 45..<365:
            let months = max(days / 30, 1)
            return "\(months) month\(months == 1 ? "" : "s") ago"
        default:
            let years = max(days / 365, 1)
            return "\(years) year\(years == 1 ? "" : "s") ago"
        }
    }

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var c = DateComponents()
        c.year = year; c.month = month; c.day = day; c.hour = 12
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        return cal.date(from: c) ?? Date(timeIntervalSince1970: 0)
    }

    // MARK: - The catalog: newest first. Add new releases at the top.

    public static let all: [ReleaseNote] = [
        ReleaseNote(
            id: "3.0.0-weather", version: "3.0.0", date: day(2026, 12, 7),
            headline: "Know What the Sky Is Doing Before Your Crew Does",
            body: "The new Weather screen shows the forecast, National Weather Service alerts and a simple plow, salt or mow outlook for the next few days, so you can line up crews and salt before the first flake.",
            symbol: "cloud.snow.fill", art: .sky,
            action: ReleaseNote.Action("See the forecast", opens: .weather)),
        ReleaseNote(
            id: "3.0.0-drive-mode", version: "3.0.0", date: day(2026, 12, 7),
            headline: "Drive Your Route Without Leaving the App",
            body: "Start a route and drive mode takes over with turn-by-turn directions on a satellite map. Gate codes, property notes and what the last crew wrote show up as you pull in, so nothing gets missed.",
            symbol: "steeringwheel", art: .night,
            action: ReleaseNote.Action("Plan a route", opens: .routePlanner)),
        ReleaseNote(
            id: "3.0.0-saved-routes", version: "3.0.0", date: day(2026, 12, 7),
            headline: "Save Your Routes by Name",
            body: "Save a route as Crew 1 or Commercial Snow Route, assign it to your crew and start it any day in the saved order. Or tap the purple star and say \"build a snow route named Crew 1 for all my clients\": you see a preview and tap Save.",
            symbol: "bookmark.fill", art: .sparkle,
            action: ReleaseNote.Action("See saved routes", opens: .savedRoutes)),
        ReleaseNote(
            id: "3.0.0-notifications", version: "3.0.0", date: day(2026, 12, 7),
            headline: "Get a Heads-Up When It Matters",
            body: "Turn on alerts for winter storm warnings, snow over your triggers and freezing nights, plus a note when a client leaves a tip or a message. Pick exactly which ones you want and set quiet hours.",
            symbol: "bell.badge.fill", art: .sunrise,
            action: ReleaseNote.Action("Choose notifications", opens: .notificationSettings)),
        ReleaseNote(
            id: "3.0.0-time-clock", version: "3.0.0", date: day(2026, 12, 7),
            headline: "A Time Clock Your Crew Can Share",
            body: "Leave one phone or tablet in the truck or shop. Each crew member clocks in and out with their own PIN, and their hours land on the timesheet ready for payroll.",
            symbol: "clock.badge.checkmark.fill", art: .forest,
            action: ReleaseNote.Action("Open the time clock", opens: .timeClock)),
        ReleaseNote(
            id: "3.0.0-assistant", version: "3.0.0", date: day(2026, 12, 7),
            headline: "Your AI Assistant Is Included",
            body: "Ask what's on today, make an invoice or move a job just by typing or talking. The assistant now comes with your plan, with no key or extra account to set up.",
            symbol: "sparkles", art: .steel,
            action: ReleaseNote.Action("Ask the assistant", opens: .assistant)),
    ]
}
