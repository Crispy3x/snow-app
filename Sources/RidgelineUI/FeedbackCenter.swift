#if canImport(SwiftUI)
import SwiftUI
import Observation
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif

// The app side of feedback (rules and wording in RidgelineCore/Feedback.swift). This keeps the prompt state and the
// outbox on this device, feeds the FrictionDetector, and sends what the person chose to send. Usage time and struggle
// signals never leave the phone; only a message the person reviewed and sent does.

@MainActor @Observable
final class FeedbackCenter {
    static let shared = FeedbackCenter()

    private static let stateKey = "feedbackPromptState"
    private static let deviceKey = "feedbackDeviceID"

    private(set) var state = FeedbackPromptState()
    private(set) var outbox = FeedbackOutbox()
    /// The card showing at the bottom of the main screen, if any.
    var card: FeedbackPromptKind?
    /// The screen the trouble banner was about, for the Problem form.
    private(set) var cardScreen = ""
    /// The feedback form opened from a card.
    var sheet: FeedbackSheetRequest?
    /// The screen in view on the main screen, for the form's context line.
    private(set) var currentScreen = "Home"

    @ObservationIgnored private var detector = FrictionDetector()
    @ObservationIgnored private var pendingTrouble: FrictionTrigger?
    @ObservationIgnored private var flushing = false
    /// Screenshot builds use sample data: nothing is remembered, and prompts only show when the picture asks for one.
    @ObservationIgnored private let remembers: Bool

    init(remembers: Bool = ScreenshotMode.shot == nil) {
        self.remembers = remembers
        guard remembers else { return }
        if let raw = UserDefaults.standard.data(forKey: Self.stateKey),
           let saved = try? JSONDecoder().decode(FeedbackPromptState.self, from: raw) { state = saved }
        if let url = Self.outboxURL, let raw = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(FeedbackOutbox.self, from: raw) { outbox = saved }
    }

    // MARK: prompts

    var promptsOn: Bool { !state.promptsOff }

    func setPromptsOn(_ on: Bool) {
        state.promptsOff = !on
        if !on { card = nil; pendingTrouble = nil }
        saveState()
    }

    func dontAskAgain() { setPromptsOn(false) }

    func becameActive() { state.becameActive(at: Date()); saveState() }
    func becameInactive() { state.becameInactive(at: Date()); saveState() }

    func screenShown(_ name: String) {
        guard !name.isEmpty else { return }
        currentScreen = name
        record(.screenShown(name))
        CrashReporter.shared.noteScreen(name)          // CrashReporter.swift: the screen name only, for a close-while-open report
    }

    /// One small thing noticed on this device. Kept in memory only.
    func record(_ event: FrictionEvent) {
        guard remembers, let trigger = detector.record(event, at: Date()) else { return }
        pendingTrouble = trigger
    }

    /// Shows a card when one is due and nothing is in the way. Called often; cheap.
    func evaluate(blockers: FeedbackPromptBlockers) {
        guard remembers, card == nil, sheet == nil else { return }
        let now = Date()
        if let t = pendingTrouble {
            if now.timeIntervalSince(t.at) > 15 * 60 { pendingTrouble = nil }           // the moment has passed
            else if state.mayPrompt(now: now, blockers: blockers) {
                pendingTrouble = nil
                show(.trouble, screen: t.screen, at: now)
                return
            }
        }
        if state.usagePromptDue(now: now, blockers: blockers) { show(.usage, screen: currentScreen, at: now) }
    }

    private func show(_ kind: FeedbackPromptKind, screen: String, at now: Date) {
        state.recordShown(kind, at: now)
        saveState()
        cardScreen = screen
        withAnimation(.easeInOut(duration: 0.25)) { card = kind }
    }

    /// Screenshots only: shows the card without touching any saved state.
    func showForScreenshot(_ kind: FeedbackPromptKind, screen: String) {
        cardScreen = screen
        card = kind
    }

    /// The card's main button: the form, as an idea for the usage card and as a problem for the trouble banner.
    func acceptCard() {
        guard let kind = card else { return }
        card = nil
        sheet = kind == .usage ? FeedbackSheetRequest(kind: .idea, source: .usagePrompt, screen: currentScreen)
                               : FeedbackSheetRequest(kind: .problem, source: .troublePrompt, screen: cardScreen)
    }

    func dismissCard() { withAnimation(.easeInOut(duration: 0.2)) { card = nil } }

    private func saveState() {
        guard remembers, let raw = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(raw, forKey: Self.stateKey)
    }

    // MARK: sending

    /// A random number made on this phone, only so the server can limit how much one phone sends a day.
    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: Self.deviceKey), !id.isEmpty { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.deviceKey)
        return id
    }

    private static var outboxURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RidgelineOps/FeedbackOutbox.json")
    }

    private func saveOutbox() {
        guard remembers, let url = Self.outboxURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(outbox).write(to: url, options: .atomic)
        } catch {
            // Losing a queued message is not worth bothering anyone about; the next send writes the file again.
        }
    }

    /// Puts the message in the outbox and tries to send it now. Returns what happened to it.
    func submit(_ s: FeedbackSubmission) async -> FeedbackSendOutcome {
        guard remembers else { return .sent }                    // screenshot builds never send
        outbox.enqueue(s, now: Date())
        saveOutbox()
        let outcome = await send(s)
        outbox.record(outcome, for: s.id, now: Date())
        saveOutbox()
        if outcome == .sent { await flush() }                    // the connection works: send anything older too
        return outcome
    }

    /// Tries everything in the outbox that is due. Run when the app comes to the front.
    func flush() async {
        guard remembers, !flushing else { return }
        flushing = true
        defer { flushing = false }
        for s in outbox.due(now: Date()) {
            let outcome = await send(s)
            outbox.record(outcome, for: s.id, now: Date())
            if outcome == .retryLater { break }                  // still offline or busy: try the rest later
        }
        saveOutbox()
    }

    private func send(_ s: FeedbackSubmission) async -> FeedbackSendOutcome {
        guard let server = PortalBuiltIn.current else { return .retryLater }
        let request = FeedbackAPI.request(baseURL: server.baseURL, token: server.appToken, submission: s, deviceID: deviceID)
        guard let reply = try? await URLSessionHTTPClient().send(request) else { return .retryLater }
        return FeedbackAPI.outcome(status: reply.status)
    }

    // MARK: what is attached

    /// The app version, system, device model, plan and screen: shown on the review step, nothing personal.
    static func context(model: AppModel, screen: String, source: FeedbackSource) -> FeedbackContext {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return FeedbackContext(appVersion: "\(version) (\(build))", osVersion: osVersion, deviceModel: deviceModel,
                               plan: model.data.isOwnerSession ? FeedbackContext.planText(model.subscriptionState) : "Team member",
                               screen: screen, source: source)
    }

    static var osVersion: String {
        #if canImport(UIKit)
        return "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        #else
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #endif
    }

    /// The hardware model code, like iPhone16,1. On the simulator, the simulated model.
    static var deviceModel: String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"], !sim.isEmpty { return "\(sim) (simulator)" }
        var info = utsname()
        uname(&info)
        let code = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return code.isEmpty ? "Unknown" : code
    }

    /// The email to prefill for "OK to contact me": the Apple sign-in email, or the owner login's.
    static func accountEmail(_ data: AppData) -> String {
        if let e = data.account?.email, FeedbackSubmission.isValidEmail(e) { return e }
        if data.isOwnerSession, let e = data.ownerEmail, FeedbackSubmission.isValidEmail(e) { return e }
        return ""
    }

    /// True when a sheet, full-screen cover or alert is up over the main screen, so a prompt would land behind it.
    static var somethingPresented: Bool {
        #if canImport(UIKit)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.contains { $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil }
        #else
        return false
        #endif
    }
}

/// The feedback form to open: its type, where it came from and the screen it is about.
struct FeedbackSheetRequest: Identifiable, Equatable {
    let id = UUID()
    var kind: FeedbackKind
    var source: FeedbackSource
    var screen: String
}

/// Shrinks a chosen picture to a JPEG under the size limit: at most 1600 points on the long side, lower quality if needed.
func feedbackScreenshotJPEG(from data: Data) -> Data? {
    #if canImport(UIKit)
    guard let image = UIImage(data: data) else { return nil }
    let longest = max(image.size.width, image.size.height)
    let scale = longest > 1600 ? 1600 / longest : 1
    let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    for quality in [0.7, 0.5, 0.35, 0.2] as [CGFloat] {
        if let jpeg = resized.jpegData(compressionQuality: quality), jpeg.count <= FeedbackSubmission.maxScreenshotBytes { return jpeg }
    }
    return nil
    #else
    guard let jpeg = jpegData(from: data), jpeg.count <= FeedbackSubmission.maxScreenshotBytes else { return nil }
    return jpeg
    #endif
}
#endif
