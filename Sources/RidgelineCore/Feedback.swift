import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Feedback: "Suggest a feature" and "Report a problem" from Settings and Tools, a one-time "How's it going?" card after
// 15 minutes of use, and a gentle "Having trouble?" banner when the app sees someone struggling.
//
// Privacy: the usage time and the struggle signals (FrictionDetector) stay on this device and are never sent anywhere.
// Only what the person reads on the review step and taps Send for leaves the phone: their message, the type, an optional
// screenshot they picked, an optional contact email, and the app version, iOS version, device model, plan and screen.
// It goes to the Ridgeline Ops server (POST /v1/feedback, server/feedback.mjs), which emails it to support and keeps
// nothing but daily counts.
//
// This is feedback only. It never asks for an App Store rating (Apple allows only its own rating prompt for that).

/// What kind of feedback this is.
public enum FeedbackKind: String, Codable, CaseIterable, Sendable {
    case idea, problem, confusing

    public var title: String {
        switch self {
        case .idea: return "Idea"
        case .problem: return "Problem"
        case .confusing: return "Something confusing"
        }
    }

    public var placeholder: String {
        switch self {
        case .idea: return "What would make Ridgeline Ops better for your business?"
        case .problem: return "What happened, and what did you expect to happen?"
        case .confusing: return "What was hard to find or understand?"
        }
    }
}

/// Where the feedback sheet was opened from. Sent along so support knows whether it was asked for or volunteered.
public enum FeedbackSource: String, Codable, Sendable {
    case settings, tools, usagePrompt, troublePrompt

    public var title: String {
        switch self {
        case .settings: return "Settings"
        case .tools: return "Tools"
        case .usagePrompt: return "How's it going card"
        case .troublePrompt: return "Having trouble banner"
        }
    }
}

/// The non-personal details attached to every message, all shown to the person before sending.
public struct FeedbackContext: Codable, Equatable, Sendable {
    public var appVersion: String
    public var osVersion: String
    public var deviceModel: String
    public var plan: String
    public var screen: String
    public var source: FeedbackSource

    public init(appVersion: String, osVersion: String, deviceModel: String, plan: String, screen: String, source: FeedbackSource) {
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.plan = plan
        self.screen = screen
        self.source = source
    }

    /// Label and value pairs, in the order they are shown and emailed.
    public var lines: [(label: String, value: String)] {
        [("App version", appVersion), ("System", osVersion), ("Device", deviceModel), ("Plan", plan),
         ("Screen", screen.isEmpty ? "Unknown" : screen), ("Opened from", source.title)]
    }

    /// The plan as words: "Pro", "Free trial, 9 days left", "Trial ended".
    public static func planText(_ state: SubscriptionState) -> String {
        switch state {
        case .active(let tier): return tier.displayName
        case .trial(let days): return "Free trial, \(days) day\(days == 1 ? "" : "s") left"
        case .expired: return "Trial ended"
        }
    }
}

public enum FeedbackProblem: Error, Equatable, Sendable {
    case emptyMessage, messageTooLong, invalidEmail, screenshotTooLarge
}

/// One message the person chose to send, as it waits in the outbox.
public struct FeedbackSubmission: Codable, Equatable, Identifiable, Sendable {
    public static let maxMessageLength = 4000
    /// The screenshot is shrunk to a JPEG before this check; anything bigger is refused rather than sent.
    public static let maxScreenshotBytes = 1_500_000

    public var id: UUID
    public var kind: FeedbackKind
    public var message: String
    /// Nil unless the person ticked "OK to contact me" and left a valid address.
    public var contactEmail: String?
    public var context: FeedbackContext
    public var screenshotJPEG: Data?
    public var createdAt: Date

    public init(id: UUID = UUID(), kind: FeedbackKind, message: String, contactEmail: String?, context: FeedbackContext,
                screenshotJPEG: Data?, createdAt: Date) {
        self.id = id
        self.kind = kind
        self.message = message
        self.contactEmail = contactEmail
        self.context = context
        self.screenshotJPEG = screenshotJPEG
        self.createdAt = createdAt
    }

    /// Checks and tidies what was typed. The email is used only when `contactOK` is on.
    public static func make(kind: FeedbackKind, message: String, contactOK: Bool, email: String, context: FeedbackContext,
                            screenshotJPEG: Data?, now: Date, id: UUID = UUID()) -> Result<FeedbackSubmission, FeedbackProblem> {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .failure(.emptyMessage) }
        if text.count > maxMessageLength { return .failure(.messageTooLong) }
        var contact: String?
        if contactOK {
            let e = email.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidEmail(e) else { return .failure(.invalidEmail) }
            contact = e
        }
        if let shot = screenshotJPEG, shot.count > maxScreenshotBytes { return .failure(.screenshotTooLarge) }
        return .success(FeedbackSubmission(id: id, kind: kind, message: text, contactEmail: contact, context: context,
                                           screenshotJPEG: screenshotJPEG, createdAt: now))
    }

    public static func isValidEmail(_ t: String) -> Bool {
        guard t.count <= 254, !t.contains(where: { $0.isWhitespace || ",;<>".contains($0) }) else { return false }
        let parts = t.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].count <= 64 else { return false }
        let d = parts[1]
        return d.contains(".") && !d.hasPrefix(".") && !d.hasSuffix(".") && !d.contains("..")
    }

    public static func describe(_ p: FeedbackProblem) -> String {
        switch p {
        case .emptyMessage: return "Write a few words first."
        case .messageTooLong: return "That is a bit long. Keep it under \(maxMessageLength) characters."
        case .invalidEmail: return "Enter a valid email address, or turn off OK to contact me."
        case .screenshotTooLarge: return "That picture is too large. Pick a different screenshot."
        }
    }

    /// Everything that will be sent, as label and value pairs, for the review step. Nothing else is sent.
    public var reviewLines: [(label: String, value: String)] {
        var out: [(label: String, value: String)] = [("Type", kind.title), ("Message", message),
                                                     ("Contact email", contactEmail ?? "Not included"),
                                                     ("Screenshot", screenshotJPEG == nil ? "None" : "1 picture you chose")]
        out.append(contentsOf: context.lines)
        return out
    }

    /// The JSON body of POST /v1/feedback. `deviceID` is a random number made by the app, only for the daily limit.
    public func requestBody(deviceID: String) -> Data {
        struct Shot: Encodable { let filename: String; let contentType: String; let content: String }
        struct Ctx: Encodable { let appVersion, osVersion, deviceModel, plan, screen, source: String }
        struct Wire: Encodable {
            let deviceId: String
            let kind: String
            let message: String
            let contactEmail: String?
            let context: Ctx
            let screenshot: Shot?
        }
        let wire = Wire(deviceId: deviceID, kind: kind.rawValue, message: message, contactEmail: contactEmail,
                        context: Ctx(appVersion: context.appVersion, osVersion: context.osVersion, deviceModel: context.deviceModel,
                                     plan: context.plan, screen: context.screen, source: context.source.rawValue),
                        screenshot: screenshotJPEG.map { Shot(filename: "screenshot.jpg", contentType: "image/jpeg", content: $0.base64EncodedString()) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(wire)) ?? Data("{}".utf8)
    }
}

/// What happened to one send.
public enum FeedbackSendOutcome: Equatable, Sendable {
    case sent
    /// Offline, rate limited, or the server is not ready: keep it and try again later.
    case retryLater
    /// The server said the message itself is wrong (too big, malformed). Trying again cannot help.
    case rejected
}

public enum FeedbackAPI {
    public static func request(baseURL: URL, token: String, submission: FeedbackSubmission, deviceID: String) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent("v1/feedback"))
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = submission.requestBody(deviceID: deviceID)
        return r
    }

    public static func outcome(status: Int) -> FeedbackSendOutcome {
        switch status {
        case 200..<300: return .sent
        case 400, 413, 422: return .rejected
        default: return .retryLater          // 401/403 (a token being changed), 429, 5xx
        }
    }
}

/// Messages waiting to be sent: kept on the device when the phone is offline or the server is busy, and retried with
/// a growing wait. A message is dropped after `maxAttempts` tries or `maxAgeDays`, so nothing piles up forever.
public struct FeedbackOutbox: Codable, Equatable, Sendable {
    public static let maxItems = 10
    public static let maxAttempts = 8
    public static let maxAgeDays = 30.0

    public struct Item: Codable, Equatable, Sendable {
        public var submission: FeedbackSubmission
        public var attempts: Int
        public var nextAttemptAt: Date
    }

    public var items: [Item] = []

    public init(items: [Item] = []) { self.items = items }

    public mutating func enqueue(_ s: FeedbackSubmission, now: Date) {
        items.removeAll { $0.submission.id == s.id }
        items.append(Item(submission: s, attempts: 0, nextAttemptAt: now))
        if items.count > Self.maxItems { items.removeFirst(items.count - Self.maxItems) }
    }

    /// Ready to try now, oldest first. Old messages are dropped first.
    public mutating func due(now: Date) -> [FeedbackSubmission] {
        items.removeAll { now.timeIntervalSince($0.submission.createdAt) > Self.maxAgeDays * 86_400 }
        return items.filter { $0.nextAttemptAt <= now }.map(\.submission)
    }

    /// Wait before the next try: 1 minute, then doubling, at most 6 hours.
    public static func backoff(attempts: Int) -> TimeInterval {
        min(60 * pow(2, Double(max(attempts - 1, 0))), 6 * 3600)
    }

    public mutating func record(_ outcome: FeedbackSendOutcome, for id: UUID, now: Date) {
        guard let i = items.firstIndex(where: { $0.submission.id == id }) else { return }
        switch outcome {
        case .sent, .rejected:
            items.remove(at: i)
        case .retryLater:
            items[i].attempts += 1
            if items[i].attempts >= Self.maxAttempts { items.remove(at: i); return }
            items[i].nextAttemptAt = now.addingTimeInterval(Self.backoff(attempts: items[i].attempts))
        }
    }
}

// MARK: - When to ask

/// What is going on in the app right now that means no prompt may appear.
public struct FeedbackPromptBlockers: Equatable, Sendable {
    public var clockedIn = false
    public var driveMode = false
    public var stormMode = false
    public var onboarding = false
    public var paywall = false
    public var sheetOpen = false

    public init(clockedIn: Bool = false, driveMode: Bool = false, stormMode: Bool = false, onboarding: Bool = false,
                paywall: Bool = false, sheetOpen: Bool = false) {
        self.clockedIn = clockedIn
        self.driveMode = driveMode
        self.stormMode = stormMode
        self.onboarding = onboarding
        self.paywall = paywall
        self.sheetOpen = sheetOpen
    }

    public var any: Bool { clockedIn || driveMode || stormMode || onboarding || paywall || sheetOpen }
}

public enum FeedbackPromptKind: String, Codable, Sendable {
    /// "How's Ridgeline working for you?" once, after 15 minutes of use in total.
    case usage
    /// "Having trouble? Tell us what happened" after the FrictionDetector fired.
    case trouble
}

/// The prompt rules and what this device remembers for them. Kept on the device only (UserDefaults), never sent.
///
/// - The usage card shows once, after 15 minutes in the app in total (foreground time, added up over every session).
/// - At most one automatic prompt (usage card or trouble banner) every 7 days, and at most 3 in any 90 days.
/// - Never while blocked (`FeedbackPromptBlockers`), and never again after "Don't ask again" or turning off
///   Settings, Feedback prompts.
public struct FeedbackPromptState: Codable, Equatable, Sendable {
    public static let usageThreshold: TimeInterval = 15 * 60
    public static let cooldown: TimeInterval = 7 * 86_400
    public static let window: TimeInterval = 90 * 86_400
    public static let maxInWindow = 3
    /// One stretch in the foreground counts at most this long, so a clock change or a phone left open overnight
    /// cannot count as hours of use.
    public static let maxStretch: TimeInterval = 2 * 3600

    public var foregroundSeconds: TimeInterval = 0
    public var activeSince: Date?
    public var usagePromptShown = false
    public var shownAt: [Date] = []
    /// "Don't ask again", or Settings, Feedback prompts turned off.
    public var promptsOff = false

    public init() {}

    public mutating func becameActive(at now: Date) {
        if activeSince == nil { activeSince = now }
    }

    public mutating func becameInactive(at now: Date) {
        guard let start = activeSince else { return }
        foregroundSeconds += min(max(now.timeIntervalSince(start), 0), Self.maxStretch)
        activeSince = nil
    }

    /// Time in the app so far, including the stretch going on now.
    public func foregroundTime(now: Date) -> TimeInterval {
        guard let start = activeSince else { return foregroundSeconds }
        return foregroundSeconds + min(max(now.timeIntervalSince(start), 0), Self.maxStretch)
    }

    /// Whether any automatic prompt may appear now (cooldown, 90-day cap, switched off, blocked).
    public func mayPrompt(now: Date, blockers: FeedbackPromptBlockers) -> Bool {
        guard !promptsOff, !blockers.any else { return false }
        let recent = shownAt.filter { now.timeIntervalSince($0) < Self.window && $0 <= now }
        if recent.count >= Self.maxInWindow { return false }
        if let last = shownAt.max(), now.timeIntervalSince(last) < Self.cooldown { return false }
        return true
    }

    public func usagePromptDue(now: Date, blockers: FeedbackPromptBlockers) -> Bool {
        !usagePromptShown && foregroundTime(now: now) >= Self.usageThreshold && mayPrompt(now: now, blockers: blockers)
    }

    public mutating func recordShown(_ kind: FeedbackPromptKind, at now: Date) {
        shownAt = shownAt.filter { now.timeIntervalSince($0) < Self.window }
        shownAt.append(now)
        if kind == .usage { usagePromptShown = true }
    }

    public mutating func dontAskAgain() { promptsOff = true }
}

// MARK: - Spotting trouble

/// The creation flows watched for "opened and closed without saving".
public enum FeedbackCreationFlow: String, Codable, CaseIterable, Sendable {
    case invoice, client, quote
}

/// Small things the app notices as it is used. They stay in memory on this device and are never sent.
public enum FrictionEvent: Equatable, Sendable {
    /// A form refused what was entered (the same form, by name).
    case validationError(form: String)
    /// Something that needed the network or another service failed (send, sync, the assistant).
    case actionFailed(action: String)
    /// A screen came into view.
    case screenShown(String)
    /// A question typed to the assistant.
    case assistantQuestion(String)
    /// An assistant reply marked as not helpful.
    case assistantUnhelpful
    /// A feature the plan does not include was tapped.
    case lockedFeatureTapped(String)
    case paywallDismissed
    /// A creation sheet was closed without saving.
    case creationAbandoned(FeedbackCreationFlow)
}

public enum FrictionSignal: String, Codable, CaseIterable, Sendable {
    case repeatedErrors, failingAction, screenBouncing, assistantStruggle, paywallAfterLockedFeature, abandonedCreation
}

public struct FrictionTrigger: Equatable, Sendable {
    public let signal: FrictionSignal
    /// The screen the person was on when it fired, for the Problem form.
    public let screen: String
    public let at: Date
}

/// Notices when someone seems to be struggling, from lightweight on-device events. Pure and clock-free: every event
/// carries its time, so tests drive it with any dates.
///
/// - Repeated errors: the same form refuses input 3 times within 2 minutes.
/// - Failing action: the same action fails 2 times within 10 minutes.
/// - Screen bouncing: 4 moves back and forth between the same two screens within 60 seconds.
/// - Assistant struggle: the question is asked again in other words twice in a row (3 similar questions, each within
///   3 minutes of the last), or 2 replies are marked unhelpful within 10 minutes.
/// - Paywall after a locked feature: the paywall is closed after tapping a locked feature twice within 10 minutes.
/// - Abandoned creation: an invoice, client or quote is started and closed without saving 3 times in one session.
///
/// A signal that fires starts over, so it does not fire again straight away.
public struct FrictionDetector: Sendable {
    public static let errorWindow: TimeInterval = 120
    public static let errorCount = 3
    public static let failureWindow: TimeInterval = 600
    public static let failureCount = 2
    public static let bounceWindow: TimeInterval = 60
    public static let bounceCount = 4
    public static let rephraseWindow: TimeInterval = 180
    public static let rephraseCount = 2
    public static let similarity = 0.5
    public static let unhelpfulWindow: TimeInterval = 600
    public static let lockedWindow: TimeInterval = 600
    public static let abandonCount = 3

    public private(set) var currentScreen = ""
    private var errors: [String: [Date]] = [:]
    private var failures: [String: [Date]] = [:]
    private var visits: [(screen: String, at: Date)] = []
    private var lastQuestion: (words: Set<String>, at: Date)?
    private var rephrases = 0
    private var unhelpful: [Date] = []
    private var lockedTaps: [Date] = []
    private var abandoned: [FeedbackCreationFlow: Int] = [:]

    public init() {}

    /// Feeds one event. Returns a trigger when this event tips one of the rules over.
    public mutating func record(_ event: FrictionEvent, at now: Date) -> FrictionTrigger? {
        func fire(_ s: FrictionSignal) -> FrictionTrigger { FrictionTrigger(signal: s, screen: currentScreen, at: now) }
        switch event {
        case .validationError(let form):
            let key = form.isEmpty ? currentScreen : form
            var list = (errors[key] ?? []).filter { now.timeIntervalSince($0) < Self.errorWindow }
            list.append(now)
            if list.count >= Self.errorCount { errors[key] = nil; return fire(.repeatedErrors) }
            errors[key] = list
        case .actionFailed(let action):
            var list = (failures[action] ?? []).filter { now.timeIntervalSince($0) < Self.failureWindow }
            list.append(now)
            if list.count >= Self.failureCount { failures[action] = nil; return fire(.failingAction) }
            failures[action] = list
        case .screenShown(let screen):
            guard screen != currentScreen else { return nil }
            currentScreen = screen
            visits.append((screen, now))
            visits = visits.filter { now.timeIntervalSince($0.at) < Self.bounceWindow }
            if Self.bounces(in: visits.map(\.screen)) >= Self.bounceCount {
                visits = [(screen, now)]
                return fire(.screenBouncing)
            }
        case .assistantQuestion(let text):
            let words = Self.words(text)
            defer { lastQuestion = (words, now) }
            guard let last = lastQuestion, now.timeIntervalSince(last.at) < Self.rephraseWindow,
                  Self.jaccard(words, last.words) >= Self.similarity else { rephrases = 0; return nil }
            rephrases += 1
            if rephrases >= Self.rephraseCount { rephrases = 0; return fire(.assistantStruggle) }
        case .assistantUnhelpful:
            unhelpful = unhelpful.filter { now.timeIntervalSince($0) < Self.unhelpfulWindow } + [now]
            if unhelpful.count >= 2 { unhelpful = []; return fire(.assistantStruggle) }
        case .lockedFeatureTapped:
            lockedTaps = lockedTaps.filter { now.timeIntervalSince($0) < Self.lockedWindow } + [now]
        case .paywallDismissed:
            let recent = lockedTaps.filter { now.timeIntervalSince($0) < Self.lockedWindow }
            if recent.count >= 2 { lockedTaps = []; return fire(.paywallAfterLockedFeature) }
        case .creationAbandoned(let flow):
            let n = (abandoned[flow] ?? 0) + 1
            if n >= Self.abandonCount { abandoned[flow] = 0; return fire(.abandonedCreation) }
            abandoned[flow] = n
        }
        return nil
    }

    /// Moves at the end of the list that go back and forth between the same two screens (A B A B A is 4).
    static func bounces(in screens: [String]) -> Int {
        guard screens.count >= 3 else { return 0 }
        let n = screens.count
        let a = screens[n - 1], b = screens[n - 2]
        guard a != b else { return 0 }
        var moves = 1
        var i = n - 3
        while i >= 0 {
            let expected = (n - 1 - i) % 2 == 0 ? a : b
            guard screens[i] == expected else { break }
            moves += 1
            i -= 1
        }
        return moves
    }

    static func words(_ text: String) -> Set<String> {
        let parts = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return Set(parts.map(String.init).filter { $0.count > 2 })
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        let union = a.union(b)
        guard !union.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(union.count)
    }
}

extension AppData {
    /// The person using this phone is on the clock: an employee's own open shift, or for the owner an open shift under a
    /// name that is not one of the team's.
    public var feedbackPersonIsClockedIn: Bool {
        let open = timeEntries.filter { $0.end == nil }
        guard !open.isEmpty else { return false }
        if let me = currentMember { return open.contains { $0.memberName == me.name } }
        let teamNames = Set(team.map(\.name))
        return open.contains { !teamNames.contains($0.memberName) }
    }
}
