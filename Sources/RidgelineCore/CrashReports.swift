import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Crash and freeze reports sent to the developer: "App crashes sent to developer".
//
// Apple's MetricKit hands the app a diagnostic for a crash, a hang (freeze), too much CPU or too many disk writes, usually
// on the next launch. The app glue (RidgelineUI/CrashReporter.swift) turns each one into a `CrashReport` here, keeps it in
// a small queue on the device, and sends it to the Ridgeline Ops server (POST /v1/crash, server/crash.mjs), which emails a
// short summary to support. A crash-free check at launch also notices when the app closed while it was open without a
// MetricKit report (a memory limit, for example).
//
// Privacy: a report holds only what the app was running when it failed (the call stack: binary names and addresses), the
// kind of failure, the app version, the system version and the phone model. MetricKit's own JSON goes through a strict
// list of allowed keys (`CrashReportRedactor`), so a message that could quote something typed (an exception's composed
// message and its arguments), the region setting and memory maps are dropped. Nothing from the business data (clients,
// addresses, notes, positions) is ever read. Settings, "Send crash reports to the developer" turns it off (on by default).

/// What went wrong.
public enum CrashReportKind: String, Codable, CaseIterable, Sendable {
    case crash, hang, cpuException, diskWriteException, uncleanExit

    public var title: String {
        switch self {
        case .crash: return "Crash"
        case .hang: return "Hang"
        case .cpuException: return "CPU exception"
        case .diskWriteException: return "Disk write exception"
        case .uncleanExit: return "Unexpected exit"
        }
    }
}

/// The app version, system and phone of this device now, used when MetricKit's own metadata does not say.
public struct CrashReportContext: Codable, Equatable, Sendable {
    public var appVersion: String
    public var osVersion: String
    public var deviceModel: String

    public init(appVersion: String, osVersion: String, deviceModel: String) {
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.deviceModel = deviceModel
    }
}

/// One report waiting to be sent.
public struct CrashReport: Codable, Equatable, Identifiable, Sendable {
    /// The cleaned MetricKit JSON is left out above this size; the summary and top frames still go.
    public static let maxDiagnosticBytes = 180_000
    public static let maxTopFrames = 12

    public var id: UUID
    public var kind: CrashReportKind
    public var occurredAt: Date
    public var appVersion: String
    public var osVersion: String
    public var deviceModel: String
    /// "EXC_BAD_ACCESS (SIGSEGV)", "Hang of 3.2 sec" and so on.
    public var summary: String
    /// The failing thread, innermost first: "RidgelineOps +0x1a2b3c".
    public var topFrames: [String]
    /// The screen in view, for an unexpected exit only (a screen name like "Route planner", never what was on it).
    public var screen: String?
    /// MetricKit's JSON after `CrashReportRedactor`, or nil.
    public var diagnosticJSON: String?

    public init(id: UUID = UUID(), kind: CrashReportKind, occurredAt: Date, appVersion: String, osVersion: String, deviceModel: String,
                summary: String, topFrames: [String], screen: String? = nil, diagnosticJSON: String? = nil) {
        self.id = id
        self.kind = kind
        self.occurredAt = occurredAt
        self.appVersion = appVersion
        self.osVersion = osVersion
        self.deviceModel = deviceModel
        self.summary = summary
        self.topFrames = topFrames
        self.screen = screen
        self.diagnosticJSON = diagnosticJSON
    }

    /// Builds a report from one MetricKit diagnostic's `jsonRepresentation()`. The JSON is cleaned first; its own app
    /// version, system and phone win over `context`, since the crash may be from an older version.
    public static func fromMetricKit(kind: CrashReportKind, json: Data, context: CrashReportContext, now: Date, id: UUID = UUID()) -> CrashReport {
        let raw: Any = (try? JSONSerialization.jsonObject(with: json)) ?? [String: Any]()
        let cleaned = CrashReportRedactor.clean(raw)
        let root = cleaned as? [String: Any] ?? [:]
        let meta = root["diagnosticMetaData"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String { CrashReportRedactor.string(meta[key]) ?? "" }
        var version = text("appVersion")
        if !version.isEmpty, !text("appBuildVersion").isEmpty { version += " (\(text("appBuildVersion")))" }
        return CrashReport(id: id, kind: kind, occurredAt: now,
                           appVersion: version.isEmpty ? context.appVersion : version,
                           osVersion: text("osVersion").isEmpty ? context.osVersion : text("osVersion"),
                           deviceModel: text("deviceType").isEmpty ? context.deviceModel : text("deviceType"),
                           summary: summary(kind: kind, meta: meta),
                           topFrames: topFrames(root["callStackTree"]),
                           diagnosticJSON: CrashReportRedactor.fit(root, maxBytes: maxDiagnosticBytes))
    }

    /// A short line about the failure from MetricKit's metadata.
    static func summary(kind: CrashReportKind, meta: [String: Any]) -> String {
        func text(_ key: String) -> String? { CrashReportRedactor.string(meta[key]).flatMap { $0.isEmpty ? nil : $0 } }
        switch kind {
        case .crash:
            var head = ""
            if let e = CrashReportRedactor.int(meta["exceptionType"]) { head = machExceptionName(e) }
            if let s = CrashReportRedactor.int(meta["signal"]) { head += head.isEmpty ? signalName(s) : " (\(signalName(s)))" }
            var parts = head.isEmpty ? [] : [head]
            if let reason = meta["exceptionReason"] as? [String: Any], let name = CrashReportRedactor.string(reason["exceptionName"]), !name.isEmpty { parts.append(name) }
            if let t = text("terminationReason") { parts.append(t) }
            return parts.isEmpty ? "Crash" : parts.joined(separator: ", ")
        case .hang: return text("hangDuration").map { "Hang of \($0)" } ?? "Hang"
        case .cpuException:
            let cpu = text("totalCPUTime").map { " \($0) of CPU" } ?? ""
            let over = text("totalSampledTime").map { " in \($0)" } ?? ""
            return "Too much CPU:\(cpu)\(over)".trimmingCharacters(in: CharacterSet(charactersIn: ": "))
        case .diskWriteException: return text("writesCaused").map { "Too many disk writes: \($0)" } ?? "Too many disk writes"
        case .uncleanExit: return "Closed while open, with no crash report (memory limit, a freeze iOS ended, or the phone turned off)"
        }
    }

    static func machExceptionName(_ code: Int) -> String {
        let names = [1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 4: "EXC_EMULATION", 5: "EXC_SOFTWARE",
                     6: "EXC_BREAKPOINT", 7: "EXC_SYSCALL", 8: "EXC_MACH_SYSCALL", 9: "EXC_RPC_ALERT", 10: "EXC_CRASH",
                     11: "EXC_RESOURCE", 12: "EXC_GUARD", 13: "EXC_CORPSE_NOTIFY"]
        return names[code] ?? "Exception \(code)"
    }

    static func signalName(_ code: Int) -> String {
        let names = [1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 7: "SIGEMT", 8: "SIGFPE",
                     9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 12: "SIGSYS", 13: "SIGPIPE", 14: "SIGALRM", 15: "SIGTERM"]
        return names[code] ?? "signal \(code)"
    }

    /// The failing thread (or the first one) from MetricKit's call stack tree, innermost frame first. MetricKit names the
    /// binary's load address `offsetIntoBinaryTextSegment`, so the offset shown is `address` minus that, which stays the
    /// same on every phone running the same build (ready for `atos -l 0x100000000`... or Xcode's symbolication).
    static func topFrames(_ tree: Any?) -> [String] {
        guard let tree = tree as? [String: Any], let stacks = tree["callStacks"] as? [[String: Any]], !stacks.isEmpty else { return [] }
        let stack = stacks.first { CrashReportRedactor.bool($0["threadAttributed"]) == true } ?? stacks[0]
        var frame = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        var out: [String] = []
        while let f = frame, out.count < maxTopFrames {
            out.append(frameText(f))
            frame = (f["subFrames"] as? [[String: Any]])?.first
        }
        return out
    }

    static func frameText(_ f: [String: Any]) -> String {
        let name = CrashReportRedactor.string(f["binaryName"]).flatMap { $0.isEmpty ? nil : $0 } ?? "???"
        let address = CrashReportRedactor.uint(f["address"])
        let base = CrashReportRedactor.uint(f["offsetIntoBinaryTextSegment"])
        switch (address, base) {
        case let (a?, b?) where a >= b: return "\(name) +0x\(String(a - b, radix: 16))"
        case let (a?, _): return "\(name) 0x\(String(a, radix: 16))"
        case let (nil, b?): return "\(name) +0x\(String(b, radix: 16))"
        default: return name
        }
    }

    /// The report for an app that closed while it was open, from the marker the last session left behind.
    public static func uncleanExit(previous: CrashSessionMarker?, now: Date, id: UUID = UUID()) -> CrashReport? {
        guard let p = previous, p.foreground else { return nil }
        let screen = p.screen.map { CrashReportRedactor.oneLine($0, max: 60) }.flatMap { $0.isEmpty ? nil : $0 }
        return CrashReport(id: id, kind: .uncleanExit, occurredAt: p.lastSeen, appVersion: p.appVersion, osVersion: p.osVersion,
                           deviceModel: p.deviceModel, summary: summary(kind: .uncleanExit, meta: [:]), topFrames: [], screen: screen)
    }

    /// The JSON body of POST /v1/crash. `deviceID` is a random number made by the app, only for the server's daily limit.
    public func requestBody(deviceID: String) -> Data {
        var body: [String: Any] = [
            "deviceId": deviceID, "kind": kind.rawValue, "appVersion": appVersion, "osVersion": osVersion, "deviceModel": deviceModel,
            "summary": summary, "topFrames": topFrames, "occurredAt": ISO8601DateFormatter().string(from: occurredAt),
        ]
        if let screen { body["screen"] = screen }
        if let json = diagnosticJSON, let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
            body["diagnostic"] = object
        }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    /// Rough size on disk and on the wire, for the queue's cap.
    var approximateBytes: Int { (diagnosticJSON?.utf8.count ?? 0) + summary.utf8.count + topFrames.reduce(0) { $0 + $1.utf8.count } + 300 }
}

/// Keeps only the parts of MetricKit's JSON that describe the failure. Everything not on the list is dropped, so a key
/// Apple adds later is left out until someone looks at it and adds it here.
public enum CrashReportRedactor {
    /// Call stacks: binary names, their ids and addresses.
    static let stackKeys: Set<String> = ["callStackTree", "callStacks", "callStackPerThread", "threadAttributed", "callStackRootFrames",
                                         "subFrames", "binaryName", "binaryUUID", "offsetIntoBinaryTextSegment", "address", "sampleCount"]
    /// MetricKit's metadata about the device and the failure. Left out on purpose: `regionFormat` (the region setting),
    /// `pid`, `virtualMemoryRegionInfo` (a memory map), and an exception's `composedMessage` and `arguments`, which can
    /// quote values from the app.
    static let metaKeys: Set<String> = ["diagnosticMetaData", "appVersion", "appBuildVersion", "osVersion", "deviceType",
                                        "platformArchitecture", "bundleIdentifier", "isTestFlightApp", "lowPowerModeEnabled",
                                        "exceptionType", "exceptionCode", "signal", "terminationReason", "hangDuration",
                                        "totalCPUTime", "totalSampledTime", "writesCaused",
                                        "exceptionReason", "exceptionName", "className", "formatString"]
    /// The wrappers MetricKit puts around a diagnostic or a whole payload.
    static let wrapperKeys: Set<String> = ["version", "timeStampBegin", "timeStampEnd", "crashDiagnostics", "hangDiagnostics",
                                           "cpuExceptionDiagnostics", "diskWriteExceptionDiagnostics"]
    static let allowed = stackKeys.union(metaKeys).union(wrapperKeys)

    static let maxString = 200
    static let maxArray = 64
    static let maxDepth = 160

    /// A copy with only allowed keys, short strings, and bounded nesting and list lengths.
    public static func clean(_ value: Any, depth: Int = 0) -> Any? {
        guard depth < maxDepth else { return nil }
        switch value {
        case let d as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in d where allowed.contains(k) { if let c = clean(v, depth: depth + 1) { out[k] = c } }
            return out
        case let a as [Any]:
            return a.prefix(maxArray).compactMap { clean($0, depth: depth + 1) }
        case let s as String:
            return oneLine(s, max: maxString)
        case let n as NSNumber:          // JSON numbers and booleans on Apple platforms
            return n
        case let b as Bool:
            return b
        case let i as Int:
            return i
        case let d as Double:
            return d
        default:
            return nil
        }
    }

    /// The cleaned JSON as text when it fits; otherwise only the failing thread; otherwise nil.
    static func fit(_ root: [String: Any], maxBytes: Int) -> String? {
        func encoded(_ o: [String: Any]) -> String? {
            guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), d.count <= maxBytes else { return nil }
            return String(data: d, encoding: .utf8)
        }
        if let s = encoded(root) { return s }
        guard var tree = root["callStackTree"] as? [String: Any], let stacks = tree["callStacks"] as? [[String: Any]], !stacks.isEmpty else { return nil }
        tree["callStacks"] = [stacks.first { bool($0["threadAttributed"]) == true } ?? stacks[0]]
        var smaller = root
        smaller["callStackTree"] = tree
        return encoded(smaller)
    }

    static func oneLine(_ s: String, max: Int) -> String {
        let flat = s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        return String(flat.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(max))
    }

    static func bool(_ v: Any?) -> Bool? {
        switch v {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        default: return nil
        }
    }

    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: return oneLine(s, max: maxString)
        case let i as Int: return String(i)
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    static func int(_ v: Any?) -> Int? {
        switch v {
        case let i as Int: return i
        case let n as NSNumber: return n.intValue
        case let s as String: return Int(s.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }

    static func uint(_ v: Any?) -> UInt64? {
        switch v {
        case let i as Int: return i >= 0 ? UInt64(i) : nil
        case let n as NSNumber: return n.uint64Value
        case let s as String:
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            return t.hasPrefix("0x") ? UInt64(t.dropFirst(2), radix: 16) : UInt64(t)
        default: return nil
        }
    }
}

/// What the app writes down while it runs, to notice next launch that it closed while open. `foreground` is set when the
/// app becomes active and cleared as soon as it is not (the app switcher, the home screen, a call), so swiping the app
/// away is never counted.
public struct CrashSessionMarker: Codable, Equatable, Sendable {
    public var appVersion: String
    public var osVersion: String
    public var deviceModel: String
    public var foreground: Bool
    public var screen: String?
    public var lastSeen: Date

    public init(context: CrashReportContext, foreground: Bool, screen: String?, lastSeen: Date) {
        appVersion = context.appVersion
        osVersion = context.osVersion
        deviceModel = context.deviceModel
        self.foreground = foreground
        self.screen = screen
        self.lastSeen = lastSeen
    }
}

/// Reports waiting to be sent, kept on the device and retried with a growing wait. Small on purpose: at most
/// `maxItems` reports and `maxTotalBytes`, oldest dropped first, and a report is given up after `maxAttempts` tries
/// or `maxAgeDays`.
public struct CrashReportQueue: Codable, Equatable, Sendable {
    public static let maxItems = 20
    public static let maxTotalBytes = 1_500_000
    public static let maxAttempts = 10
    public static let maxAgeDays = 14.0
    /// An unexpected exit waits this long first: when MetricKit then delivers the real crash, that one replaces it.
    public static let uncleanExitDelay: TimeInterval = 10 * 60

    public struct Item: Codable, Equatable, Sendable {
        public var report: CrashReport
        public var attempts: Int
        public var nextAttemptAt: Date
    }

    public var items: [Item] = []

    public init(items: [Item] = []) { self.items = items }

    public mutating func enqueue(_ r: CrashReport, now: Date) {
        items.removeAll { $0.report.id == r.id }
        if r.kind == .crash { items.removeAll { $0.report.kind == .uncleanExit && $0.attempts == 0 } }   // the same incident, now with a stack
        let wait = r.kind == .uncleanExit ? Self.uncleanExitDelay : 0
        items.append(Item(report: r, attempts: 0, nextAttemptAt: now.addingTimeInterval(wait)))
        trim()
    }

    /// Oldest first, until both caps hold.
    mutating func trim() {
        if items.count > Self.maxItems { items.removeFirst(items.count - Self.maxItems) }
        while items.count > 1, items.reduce(0, { $0 + $1.report.approximateBytes }) > Self.maxTotalBytes { items.removeFirst() }
    }

    /// Ready to send now, oldest first. Reports past their age are dropped first.
    public mutating func due(now: Date) -> [CrashReport] {
        items.removeAll { now.timeIntervalSince($0.report.occurredAt) > Self.maxAgeDays * 86_400 }
        return items.filter { $0.nextAttemptAt <= now }.map(\.report)
    }

    /// Wait before the next try: 2 minutes, then doubling, at most 12 hours.
    public static func backoff(attempts: Int) -> TimeInterval {
        min(120 * pow(2, Double(max(attempts - 1, 0))), 12 * 3600)
    }

    public mutating func record(_ outcome: FeedbackSendOutcome, for id: UUID, now: Date) {
        guard let i = items.firstIndex(where: { $0.report.id == id }) else { return }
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

public enum CrashReportAPI {
    public static func request(baseURL: URL, token: String, report: CrashReport, deviceID: String) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent("v1/crash"))
        r.httpMethod = "POST"
        r.timeoutInterval = 30
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = report.requestBody(deviceID: deviceID)
        return r
    }

    /// The same rules as feedback: 2xx sent; a malformed or too-large report is dropped; anything else is tried later.
    public static func outcome(status: Int) -> FeedbackSendOutcome { FeedbackAPI.outcome(status: status) }
}
