import XCTest
@testable import RidgelineCore

final class CrashReportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let context = CrashReportContext(appVersion: "1.6 (120)", osVersion: "iOS 18.2", deviceModel: "iPhone16,1")

    /// Shaped like MXCrashDiagnostic.jsonRepresentation(), with the fields that must never be sent.
    private let crashJSON = Data("""
    {
      "version": "1.0.0",
      "callStackTree": {
        "callStackPerThread": true,
        "callStacks": [
          { "threadAttributed": false, "callStackRootFrames": [
            { "binaryName": "libsystem_kernel.dylib", "binaryUUID": "AAAA", "offsetIntoBinaryTextSegment": 6442450944, "address": 6442451200, "sampleCount": 1 } ] },
          { "threadAttributed": true, "callStackRootFrames": [
            { "binaryName": "RidgelineOps", "binaryUUID": "BBBB", "offsetIntoBinaryTextSegment": 4294967296, "address": 4295033412, "sampleCount": 1,
              "subFrames": [ { "binaryName": "SwiftUI", "binaryUUID": "CCCC", "offsetIntoBinaryTextSegment": 7000000000, "address": 7000000256, "sampleCount": 1,
                "subFrames": [ { "binaryName": "RidgelineOps", "binaryUUID": "BBBB", "offsetIntoBinaryTextSegment": 4294967296, "address": 4294971392, "sampleCount": 1 } ] } ] } ] }
        ]
      },
      "diagnosticMetaData": {
        "appVersion": "1.5", "appBuildVersion": "110", "osVersion": "iPhone OS 17.4 (21E219)", "deviceType": "iPhone15,2",
        "platformArchitecture": "arm64e", "bundleIdentifier": "com.ridgelineops.app", "regionFormat": "US", "pid": 4242,
        "exceptionType": 1, "exceptionCode": 0, "signal": 11, "terminationReason": "Namespace SIGNAL, Code 11",
        "virtualMemoryRegionInfo": "0 is not in any region",
        "exceptionReason": { "exceptionName": "NSInvalidArgumentException", "className": "NSException",
                             "composedMessage": "Client Jane Doe at 12 Elm Street not found", "formatString": "Client %@ not found",
                             "arguments": ["Jane Doe at 12 Elm Street"] },
        "customerNote": "gate code 1234"
      }
    }
    """.utf8)

    func testMetricKitCrashBecomesAReportWithItsOwnVersionAndTopFrames() {
        let r = CrashReport.fromMetricKit(kind: .crash, json: crashJSON, context: context, now: t0)
        XCTAssertEqual(r.appVersion, "1.5 (110)", "the version that crashed, not the one running now")
        XCTAssertEqual(r.osVersion, "iPhone OS 17.4 (21E219)")
        XCTAssertEqual(r.deviceModel, "iPhone15,2")
        XCTAssertEqual(r.summary, "EXC_BAD_ACCESS (SIGSEGV), NSInvalidArgumentException, Namespace SIGNAL, Code 11")
        XCTAssertEqual(r.topFrames, ["RidgelineOps +0x10244", "SwiftUI +0x100", "RidgelineOps +0x1000"], "the failing thread, offsets from the load address")
    }

    func testNothingThatCouldQuoteBusinessDataSurvives() throws {
        let r = CrashReport.fromMetricKit(kind: .crash, json: crashJSON, context: context, now: t0)
        let json = try XCTUnwrap(r.diagnosticJSON)
        for secret in ["Jane", "Elm", "gate code", "customerNote", "regionFormat", "4242", "virtualMemoryRegionInfo", "composedMessage", "arguments"] {
            XCTAssertFalse(json.contains(secret), secret)
        }
        for kept in ["RidgelineOps", "BBBB", "threadAttributed", "NSInvalidArgumentException", "Client %@ not found", "arm64e"] {
            XCTAssertTrue(json.contains(kept), kept)
        }
        let body = String(decoding: r.requestBody(deviceID: "device-1234"), as: UTF8.self)
        XCTAssertFalse(body.contains("Jane"))
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: r.requestBody(deviceID: "device-1234")) as? [String: Any])
        XCTAssertEqual(wire["kind"] as? String, "crash")
        XCTAssertEqual(wire["deviceId"] as? String, "device-1234")
        XCTAssertEqual(wire["topFrames"] as? [String], r.topFrames)
        XCTAssertNotNil(wire["diagnostic"] as? [String: Any], "the cleaned JSON goes as an object, not a string")
        XCTAssertNil(wire["screen"])
    }

    func testRedactorCapsStringsListsAndDepth() {
        let long = String(repeating: "x", count: 5000) + "\u{0007}"
        let input: [String: Any] = ["diagnosticMetaData": ["osVersion": long], "callStackTree": ["callStacks": Array(repeating: ["sampleCount": 1], count: 500)]]
        let cleaned = CrashReportRedactor.clean(input) as? [String: Any]
        XCTAssertEqual(((cleaned?["diagnosticMetaData"] as? [String: Any])?["osVersion"] as? String)?.count, CrashReportRedactor.maxString)
        XCTAssertEqual(((cleaned?["callStackTree"] as? [String: Any])?["callStacks"] as? [Any])?.count, CrashReportRedactor.maxArray)
        var deep: [String: Any] = ["binaryName": "x"]
        for _ in 0..<400 { deep = ["binaryName": "x", "subFrames": [deep]] }
        XCTAssertNotNil(CrashReportRedactor.clean(deep), "very deep trees are cut off, not crashed on")
    }

    func testAHugeDiagnosticKeepsOnlyTheFailingThreadOrIsLeftOut() {
        func stack(_ attributed: Bool, frames: Int) -> [String: Any] {
            var f: [String: Any] = ["binaryName": "RidgelineOps", "address": 4096, "offsetIntoBinaryTextSegment": 0]
            for i in 0..<frames { f = ["binaryName": "Lib\(i)", "address": 8192 + i, "offsetIntoBinaryTextSegment": 0, "subFrames": [f]] }
            return ["threadAttributed": attributed, "callStackRootFrames": [f]]
        }
        let big: [String: Any] = ["callStackTree": ["callStacks": [stack(true, frames: 20)] + Array(repeating: stack(false, frames: 100), count: 60)]]
        let json = try! JSONSerialization.data(withJSONObject: big)
        let r = CrashReport.fromMetricKit(kind: .hang, json: json, context: context, now: t0)
        XCTAssertEqual(r.appVersion, "1.6 (120)", "falls back to this device's details")
        let kept = try! XCTUnwrap(r.diagnosticJSON)
        XCTAssertLessThanOrEqual(kept.utf8.count, 20_000)
        XCTAssertEqual(r.topFrames.count, CrashReport.maxTopFrames)
        XCTAssertEqual(r.summary, "Hang")
        XCTAssertNil(CrashReportRedactor.fit(["callStackTree": ["callStacks": [stack(true, frames: 100)]]], maxBytes: 100))
    }

    func testSummariesForEachKind() {
        XCTAssertEqual(CrashReport.summary(kind: .hang, meta: ["hangDuration": "3.2 sec"]), "Hang of 3.2 sec")
        XCTAssertEqual(CrashReport.summary(kind: .cpuException, meta: ["totalCPUTime": "90 sec", "totalSampledTime": "180 sec"]), "Too much CPU: 90 sec of CPU in 180 sec")
        XCTAssertEqual(CrashReport.summary(kind: .diskWriteException, meta: ["writesCaused": "1,073 MB"]), "Too many disk writes: 1,073 MB")
        XCTAssertEqual(CrashReport.summary(kind: .crash, meta: ["exceptionType": 6, "signal": 5]), "EXC_BREAKPOINT (SIGTRAP)")
        XCTAssertEqual(CrashReport.summary(kind: .crash, meta: [:]), "Crash")
        XCTAssertEqual(CrashReport.frameText(["binaryName": "X", "address": "0x2000", "offsetIntoBinaryTextSegment": "0x1000"]), "X +0x1000")
    }

    func testUncleanExitOnlyWhenTheLastSessionEndedWhileOpen() throws {
        let open = CrashSessionMarker(context: context, foreground: true, screen: "Route planner", lastSeen: t0)
        let r = try XCTUnwrap(CrashReport.uncleanExit(previous: open, now: t0.addingTimeInterval(60)))
        XCTAssertEqual(r.kind, .uncleanExit)
        XCTAssertEqual(r.screen, "Route planner")
        XCTAssertEqual(r.occurredAt, t0)
        XCTAssertEqual(r.appVersion, "1.6 (120)")
        XCTAssertNil(CrashReport.uncleanExit(previous: CrashSessionMarker(context: context, foreground: false, screen: nil, lastSeen: t0), now: t0))
        XCTAssertNil(CrashReport.uncleanExit(previous: nil, now: t0))
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: r.requestBody(deviceID: "d-12345678")) as? [String: Any])
        XCTAssertEqual(wire["screen"] as? String, "Route planner")
        XCTAssertNil(wire["diagnostic"])
    }

    // MARK: the queue

    private func report(_ kind: CrashReportKind = .crash, at: Date? = nil, bytes: Int = 0) -> CrashReport {
        CrashReport(kind: kind, occurredAt: at ?? t0, appVersion: "1", osVersion: "iOS", deviceModel: "iPhone", summary: "s", topFrames: [],
                    diagnosticJSON: bytes > 0 ? String(repeating: "a", count: bytes) : nil)
    }

    func testQueueRetriesWithBackoffAndGivesUp() {
        var q = CrashReportQueue()
        let r = report()
        q.enqueue(r, now: t0)
        XCTAssertEqual(q.due(now: t0).map(\.id), [r.id])
        q.record(.retryLater, for: r.id, now: t0)
        XCTAssertTrue(q.due(now: t0.addingTimeInterval(119)).isEmpty)
        XCTAssertEqual(q.due(now: t0.addingTimeInterval(120)).count, 1)
        XCTAssertEqual(CrashReportQueue.backoff(attempts: 3), 480)
        XCTAssertEqual(CrashReportQueue.backoff(attempts: 30), 12 * 3600)
        for _ in 1..<CrashReportQueue.maxAttempts { q.record(.retryLater, for: r.id, now: t0) }
        XCTAssertTrue(q.items.isEmpty, "given up after maxAttempts")
        q.enqueue(r, now: t0); q.record(.rejected, for: r.id, now: t0)
        XCTAssertTrue(q.items.isEmpty)
        q.enqueue(r, now: t0); q.record(.sent, for: r.id, now: t0)
        XCTAssertTrue(q.items.isEmpty)
    }

    func testQueueIsCappedByCountSizeAndAge() {
        var q = CrashReportQueue()
        for _ in 0..<30 { q.enqueue(report(), now: t0) }
        XCTAssertEqual(q.items.count, CrashReportQueue.maxItems)
        var big = CrashReportQueue()
        for _ in 0..<12 { big.enqueue(report(bytes: 170_000), now: t0) }
        XCTAssertLessThanOrEqual(big.items.reduce(0) { $0 + $1.report.approximateBytes }, CrashReportQueue.maxTotalBytes)
        XCTAssertEqual(big.items.count, 8)
        var old = CrashReportQueue()
        old.enqueue(report(at: t0), now: t0)
        XCTAssertTrue(old.due(now: t0.addingTimeInterval(15 * 86_400)).isEmpty)
        XCTAssertTrue(old.items.isEmpty)
    }

    func testAnUnexpectedExitWaitsAndARealCrashReplacesIt() {
        var q = CrashReportQueue()
        let exit = report(.uncleanExit)
        q.enqueue(exit, now: t0)
        XCTAssertTrue(q.due(now: t0.addingTimeInterval(60)).isEmpty, "waits for MetricKit first")
        XCTAssertEqual(q.due(now: t0.addingTimeInterval(CrashReportQueue.uncleanExitDelay)).count, 1)
        let crash = report(.crash)
        q.enqueue(crash, now: t0.addingTimeInterval(30))
        XCTAssertEqual(q.items.map(\.report.id), [crash.id])
        q.enqueue(report(.uncleanExit), now: t0)
        q.enqueue(report(.hang), now: t0)
        XCTAssertEqual(q.items.count, 3, "a hang does not replace it")
    }

    func testRequestAndOutcomes() {
        let r = report()
        let req = CrashReportAPI.request(baseURL: URL(string: "https://ridgelineops.app")!, token: "tok", report: r, deviceID: "dev-12345678")
        XCTAssertEqual(req.url?.absoluteString, "https://ridgelineops.app/v1/crash")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(CrashReportAPI.outcome(status: 202), .sent)
        XCTAssertEqual(CrashReportAPI.outcome(status: 413), .rejected)
        XCTAssertEqual(CrashReportAPI.outcome(status: 429), .retryLater)
        XCTAssertEqual(CrashReportAPI.outcome(status: 503), .retryLater)
    }

    func testThePrivacyTextDescribesCrashReports() {
        for fact in ["Send crash reports to the developer", "on unless you turn it off", "never your clients"] {
            XCTAssertTrue(LegalText.privacy.contains(fact), fact)
        }
    }
}
