#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(MetricKit)
import MetricKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// The app side of crash reports (model, cleaning and queue in RidgelineCore/CrashReports.swift). Subscribes to Apple's
// MetricKit at launch, turns each crash, hang, CPU or disk-write diagnostic into a report, notices a close while the
// app was open, keeps the reports in a small queue on this device and sends them to the Ridgeline Ops server
// (POST /v1/crash), which emails support. Only call stacks and versions are sent; nothing from the business data is read.
// Settings, "Send crash reports to the developer" turns it off (on by default).

/// Call `start()` once from the app's `init()`.
public enum RidgelineCrashReporting {
    public static func start() {
        if Thread.isMainThread { MainActor.assumeIsolated { CrashReporter.shared.start() } }
        else { Task { @MainActor in CrashReporter.shared.start() } }
    }
}

@MainActor
final class CrashReporter {
    static let shared = CrashReporter()

    private static let offKey = "crashReportsOff"
    private static let markerKey = "crashSessionMarker"
    /// The same random number feedback uses (FeedbackCenter), only for the server's daily limit.
    private static let deviceKey = "feedbackDeviceID"

    private(set) var queue = CrashReportQueue()
    private var started = false
    private var flushing = false
    private var foreground = false
    private var screen: String?
    private var observers: [NSObjectProtocol] = []
    #if canImport(MetricKit)
    private var subscriber: CrashMetricSubscriber?
    #endif

    var enabled: Bool { !UserDefaults.standard.bool(forKey: Self.offKey) }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(!on, forKey: Self.offKey)
        if !on { queue = CrashReportQueue(); saveQueue() }       // turning it off drops anything not sent yet
        else { Task { await flush() } }
    }

    func start() {
        guard !started, ScreenshotMode.shot == nil else { return }  // screenshot builds never report
        started = true
        if let url = Self.queueURL, let raw = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(CrashReportQueue.self, from: raw) { queue = saved }
        #if !DEBUG
        // Stopping the app from Xcode looks like a close while open, so debug builds skip this.
        if enabled, let report = CrashReport.uncleanExit(previous: loadMarker(), now: Date()) { queue.enqueue(report, now: Date()) }
        #endif
        saveMarker()
        saveQueue()
        #if canImport(MetricKit)
        let s = CrashMetricSubscriber()
        MXMetricManager.shared.add(s)
        subscriber = s
        #endif
        #if canImport(UIKit)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CrashReporter.shared.becameActive(true) }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CrashReporter.shared.becameActive(false) }
        })
        #endif
        Task { await flush() }
    }

    // MARK: closed while open

    private func becameActive(_ active: Bool) {
        foreground = active
        saveMarker()
        if active { Task { await flush() } }
    }

    /// The screen in view (a name like "Route planner"), for a close-while-open report. Called by FeedbackCenter.
    func noteScreen(_ name: String) {
        guard started, name != screen else { return }
        screen = name
        if foreground { saveMarker() }
    }

    private func loadMarker() -> CrashSessionMarker? {
        guard let raw = UserDefaults.standard.data(forKey: Self.markerKey) else { return nil }
        return try? JSONDecoder().decode(CrashSessionMarker.self, from: raw)
    }

    private func saveMarker() {
        let marker = CrashSessionMarker(context: Self.context, foreground: foreground, screen: screen, lastSeen: Date())
        if let raw = try? JSONEncoder().encode(marker) { UserDefaults.standard.set(raw, forKey: Self.markerKey) }
    }

    // MARK: MetricKit

    fileprivate func received(_ diagnostics: [(kind: CrashReportKind, json: Data)]) {
        guard enabled else { return }
        let now = Date()
        for d in diagnostics {
            queue.enqueue(CrashReport.fromMetricKit(kind: d.kind, json: d.json, context: Self.context, now: now), now: now)
        }
        saveQueue()
        Task { await flush() }
    }

    // MARK: sending

    /// Sends everything due, oldest first; stops at the first "try later" (offline or busy).
    func flush() async {
        guard started, enabled, !flushing, let server = PortalBuiltIn.current else { return }
        flushing = true
        defer { flushing = false }
        for report in queue.due(now: Date()) {
            let request = CrashReportAPI.request(baseURL: server.baseURL, token: server.appToken, report: report, deviceID: deviceID)
            let outcome: FeedbackSendOutcome
            if let reply = try? await URLSessionHTTPClient().send(request) { outcome = CrashReportAPI.outcome(status: reply.status) }
            else { outcome = .retryLater }
            queue.record(outcome, for: report.id, now: Date())
            if outcome == .retryLater { break }
        }
        saveQueue()
    }

    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: Self.deviceKey), !id.isEmpty { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.deviceKey)
        return id
    }

    private static var queueURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RidgelineOps/CrashReports.json")
    }

    private func saveQueue() {
        guard let url = Self.queueURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(queue).write(to: url, options: .atomic)
        } catch {
            // A lost crash report is not worth bothering anyone about; App Store Connect has its own copy.
        }
    }

    /// This app's version, the system and the phone model: the same details feedback shows.
    static var context: CrashReportContext {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return CrashReportContext(appVersion: "\(version) (\(build))", osVersion: FeedbackCenter.osVersion, deviceModel: FeedbackCenter.deviceModel)
    }
}

#if canImport(MetricKit)
/// MetricKit calls this off the main thread, usually soon after launch, with what happened since the last delivery.
final class CrashMetricSubscriber: NSObject, MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        var found: [(kind: CrashReportKind, json: Data)] = []
        for p in payloads {
            for d in p.crashDiagnostics ?? [] { found.append((.crash, d.jsonRepresentation())) }
            for d in p.hangDiagnostics ?? [] { found.append((.hang, d.jsonRepresentation())) }
            for d in p.cpuExceptionDiagnostics ?? [] { found.append((.cpuException, d.jsonRepresentation())) }
            for d in p.diskWriteExceptionDiagnostics ?? [] { found.append((.diskWriteException, d.jsonRepresentation())) }
        }
        guard !found.isEmpty else { return }
        let reports = found
        Task { @MainActor in CrashReporter.shared.received(reports) }
    }
}
#endif

/// Settings: the switch for crash reports, next to Help and feedback.
struct CrashReportSettingsCard: View {
    @State private var on = CrashReporter.shared.enabled

    var body: some View {
        CardGroup(footer: "On unless you turn it off. When the app crashes or freezes, a report of what its code was doing, the app and iOS version and the phone model goes to the developer so it can be fixed. Never your clients, addresses, notes, photos or locations.") {
            Toggle("Send crash reports to the developer", isOn: $on)
                .font(.title3)
                .onChange(of: on) { _, value in CrashReporter.shared.setEnabled(value) }
        }
    }
}
#endif
