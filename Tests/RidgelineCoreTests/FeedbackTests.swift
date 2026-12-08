import XCTest
@testable import RidgelineCore

final class FeedbackTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private let day: TimeInterval = 86_400

    private var context: FeedbackContext {
        FeedbackContext(appVersion: "1.4 (88)", osVersion: "iOS 18.2", deviceModel: "iPhone16,1", plan: "Pro", screen: "Invoices", source: .settings)
    }

    // MARK: 15 minutes of use

    func testForegroundTimeAddsUpAcrossSessions() {
        var s = FeedbackPromptState()
        s.becameActive(at: at(0)); s.becameInactive(at: at(6 * 60))
        s.becameActive(at: at(3600)); s.becameInactive(at: at(3600 + 5 * 60))
        XCTAssertEqual(s.foregroundSeconds, 11 * 60, accuracy: 0.001)
        s.becameActive(at: at(7200))
        XCTAssertFalse(s.usagePromptDue(now: at(7200 + 3 * 60), blockers: .init()))
        XCTAssertTrue(s.usagePromptDue(now: at(7200 + 4 * 60), blockers: .init()), "11 + 4 minutes = 15")
    }

    func testOneLongStretchIsCappedAndBackwardsClockCountsNothing() {
        var s = FeedbackPromptState()
        s.becameActive(at: at(0)); s.becameInactive(at: at(10 * 3600))
        XCTAssertEqual(s.foregroundSeconds, FeedbackPromptState.maxStretch)
        var b = FeedbackPromptState()
        b.becameActive(at: at(100)); b.becameInactive(at: at(0))
        XCTAssertEqual(b.foregroundSeconds, 0)
    }

    func testUsagePromptShowsOnlyOnce() {
        var s = FeedbackPromptState()
        s.foregroundSeconds = 20 * 60
        XCTAssertTrue(s.usagePromptDue(now: at(0), blockers: .init()))
        s.recordShown(.usage, at: at(0))
        XCTAssertFalse(s.usagePromptDue(now: at(365 * day), blockers: .init()))
    }

    // MARK: never nag

    func testCooldownOfSevenDaysBetweenAnyPrompts() {
        var s = FeedbackPromptState()
        s.recordShown(.trouble, at: at(0))
        XCTAssertFalse(s.mayPrompt(now: at(6 * day), blockers: .init()))
        XCTAssertTrue(s.mayPrompt(now: at(7 * day), blockers: .init()))
        s.foregroundSeconds = 3600
        XCTAssertFalse(s.usagePromptDue(now: at(2 * day), blockers: .init()), "the trouble banner also counts for the usage card")
    }

    func testAtMostThreeInNinetyDays() {
        var s = FeedbackPromptState()
        s.recordShown(.trouble, at: at(0))
        s.recordShown(.trouble, at: at(8 * day))
        s.recordShown(.trouble, at: at(16 * day))
        XCTAssertFalse(s.mayPrompt(now: at(30 * day), blockers: .init()))
        XCTAssertFalse(s.mayPrompt(now: at(89 * day), blockers: .init()))
        XCTAssertTrue(s.mayPrompt(now: at(91 * day), blockers: .init()), "the first one is older than 90 days now")
    }

    func testBlockersAndDontAskAgain() {
        var s = FeedbackPromptState()
        s.foregroundSeconds = 3600
        for b in [FeedbackPromptBlockers(clockedIn: true), .init(driveMode: true), .init(stormMode: true), .init(onboarding: true),
                  .init(paywall: true), .init(sheetOpen: true)] {
            XCTAssertFalse(s.mayPrompt(now: at(0), blockers: b))
            XCTAssertFalse(s.usagePromptDue(now: at(0), blockers: b))
        }
        s.dontAskAgain()
        XCTAssertFalse(s.mayPrompt(now: at(400 * day), blockers: .init()))
    }

    func testStateRoundTripsThroughJSON() throws {
        var s = FeedbackPromptState()
        s.foregroundSeconds = 42
        s.recordShown(.usage, at: at(0))
        let back = try JSONDecoder().decode(FeedbackPromptState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    // MARK: friction

    func testThreeValidationErrorsOnTheSameFormWithinTwoMinutes() {
        var d = FrictionDetector()
        _ = d.record(.screenShown("Clients"), at: at(0))
        XCTAssertNil(d.record(.validationError(form: "New client"), at: at(0)))
        XCTAssertNil(d.record(.validationError(form: "Invoice"), at: at(10)))
        XCTAssertNil(d.record(.validationError(form: "New client"), at: at(30)))
        let fired = d.record(.validationError(form: "New client"), at: at(100))
        XCTAssertEqual(fired?.signal, .repeatedErrors)
        XCTAssertEqual(fired?.screen, "Clients")
        XCTAssertNil(d.record(.validationError(form: "New client"), at: at(101)), "starts over after firing")
    }

    func testValidationErrorsSpreadOutDoNotFire() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.validationError(form: "F"), at: at(0)))
        XCTAssertNil(d.record(.validationError(form: "F"), at: at(70)))
        XCTAssertNil(d.record(.validationError(form: "F"), at: at(140)), "the first one is over 2 minutes old")
    }

    func testTwoFailuresOfTheSameAction() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.actionFailed(action: "send"), at: at(0)))
        XCTAssertNil(d.record(.actionFailed(action: "sync"), at: at(5)))
        XCTAssertEqual(d.record(.actionFailed(action: "send"), at: at(300))?.signal, .failingAction)
        XCTAssertNil(d.record(.actionFailed(action: "sync"), at: at(700)), "the first sync failure is over 10 minutes old")
    }

    func testBouncingBetweenTwoScreens() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.screenShown("Jobs"), at: at(0)))
        XCTAssertNil(d.record(.screenShown("Calendar"), at: at(5)))
        XCTAssertNil(d.record(.screenShown("Jobs"), at: at(10)))
        XCTAssertNil(d.record(.screenShown("Calendar"), at: at(15)))
        XCTAssertEqual(d.record(.screenShown("Jobs"), at: at(20))?.signal, .screenBouncing)
    }

    func testNormalBrowsingIsNotBouncing() {
        var d = FrictionDetector()
        let screens = ["Home", "Jobs", "Clients", "Jobs", "Calendar", "Home", "Jobs", "Home"]
        for (i, s) in screens.enumerated() { XCTAssertNil(d.record(.screenShown(s), at: at(Double(i) * 5))) }
        var slow = FrictionDetector()
        for (i, s) in ["A", "B", "A", "B", "A"].enumerated() { XCTAssertNil(slow.record(.screenShown(s), at: at(Double(i) * 20))) }
    }

    func testRephrasingTheSameQuestion() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.assistantQuestion("Invoice Pat Miller for the driveway"), at: at(0)))
        XCTAssertNil(d.record(.assistantQuestion("Make an invoice for Pat Miller driveway"), at: at(40)))
        XCTAssertEqual(d.record(.assistantQuestion("Please invoice Pat Miller for driveway plowing"), at: at(80))?.signal, .assistantStruggle)
    }

    func testDifferentQuestionsAreNotRephrasing() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.assistantQuestion("What's on for today?"), at: at(0)))
        XCTAssertNil(d.record(.assistantQuestion("Invoice Pat Miller for a driveway push"), at: at(30)))
        XCTAssertNil(d.record(.assistantQuestion("Plan the route for tomorrow morning"), at: at(60)))
    }

    func testTwoUnhelpfulReplies() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.assistantUnhelpful, at: at(0)))
        XCTAssertEqual(d.record(.assistantUnhelpful, at: at(60))?.signal, .assistantStruggle)
    }

    func testPaywallClosedAfterTwoLockedTaps() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.lockedFeatureTapped("Custom permissions"), at: at(0)))
        XCTAssertNil(d.record(.paywallDismissed, at: at(5)), "one tap is just curiosity")
        XCTAssertNil(d.record(.lockedFeatureTapped("Custom permissions"), at: at(30)))
        XCTAssertEqual(d.record(.paywallDismissed, at: at(35))?.signal, .paywallAfterLockedFeature)
    }

    func testThreeAbandonedCreationsOfTheSameKind() {
        var d = FrictionDetector()
        XCTAssertNil(d.record(.creationAbandoned(.invoice), at: at(0)))
        XCTAssertNil(d.record(.creationAbandoned(.client), at: at(10)))
        XCTAssertNil(d.record(.creationAbandoned(.invoice), at: at(20)))
        XCTAssertEqual(d.record(.creationAbandoned(.invoice), at: at(9000))?.signal, .abandonedCreation)
    }

    // MARK: the message

    func testSubmissionChecks() {
        func make(_ msg: String, contact: Bool = false, email: String = "", shot: Data? = nil) -> FeedbackProblem? {
            if case .failure(let p) = FeedbackSubmission.make(kind: .idea, message: msg, contactOK: contact, email: email, context: context,
                                                              screenshotJPEG: shot, now: t0) { return p }
            return nil
        }
        XCTAssertEqual(make("   \n"), .emptyMessage)
        XCTAssertEqual(make(String(repeating: "a", count: 4001)), .messageTooLong)
        XCTAssertEqual(make("Hi", contact: true, email: "not an email"), .invalidEmail)
        XCTAssertNil(make("Hi", contact: false, email: "not an email"), "the email is ignored unless contact is OK")
        XCTAssertEqual(make("Hi", shot: Data(count: 1_600_000)), .screenshotTooLarge)
        XCTAssertNil(make("Hi", contact: true, email: " owner@ridgeplow.com "))
    }

    func testRequestBodyHoldsOnlyWhatIsShown() throws {
        guard case .success(let s) = FeedbackSubmission.make(kind: .problem, message: " The invoice will not send ", contactOK: false,
                                                             email: "owner@ridgeplow.com", context: context,
                                                             screenshotJPEG: Data([0xFF, 0xD8, 0xFF]), now: t0) else { return XCTFail() }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: s.requestBody(deviceID: "dev-1")) as? [String: Any])
        XCTAssertEqual(Set(json.keys), Set(["deviceId", "kind", "message", "context", "screenshot"]))
        XCTAssertEqual(json["kind"] as? String, "problem")
        XCTAssertEqual(json["message"] as? String, "The invoice will not send")
        XCTAssertNil(json["contactEmail"], "no contact email unless the person allowed it")
        let ctx = try XCTUnwrap(json["context"] as? [String: String])
        XCTAssertEqual(ctx, ["appVersion": "1.4 (88)", "osVersion": "iOS 18.2", "deviceModel": "iPhone16,1", "plan": "Pro", "screen": "Invoices", "source": "settings"])
        let shot = try XCTUnwrap(json["screenshot"] as? [String: String])
        XCTAssertEqual(shot["content"], "/9j/")
        XCTAssertEqual(shot["contentType"], "image/jpeg")
        let review = s.reviewLines.map(\.label)
        XCTAssertEqual(review, ["Type", "Message", "Contact email", "Screenshot", "App version", "System", "Device", "Plan", "Screen", "Opened from"])
    }

    func testRequestShapeAndOutcomes() {
        guard case .success(let s) = FeedbackSubmission.make(kind: .idea, message: "Dark map", contactOK: false, email: "", context: context,
                                                             screenshotJPEG: nil, now: t0) else { return XCTFail() }
        let r = FeedbackAPI.request(baseURL: URL(string: "https://ridgelineops.app")!, token: "tok", submission: s, deviceID: "d")
        XCTAssertEqual(r.url?.absoluteString, "https://ridgelineops.app/v1/feedback")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
        XCTAssertEqual(FeedbackAPI.outcome(status: 202), .sent)
        XCTAssertEqual(FeedbackAPI.outcome(status: 413), .rejected)
        XCTAssertEqual(FeedbackAPI.outcome(status: 400), .rejected)
        XCTAssertEqual(FeedbackAPI.outcome(status: 429), .retryLater)
        XCTAssertEqual(FeedbackAPI.outcome(status: 503), .retryLater)
        XCTAssertEqual(FeedbackAPI.outcome(status: 401), .retryLater)
        XCTAssertEqual(FeedbackContext.planText(.trial(daysLeft: 1)), "Free trial, 1 day left")
        XCTAssertEqual(FeedbackContext.planText(.active(.crew)), "Crew")
        XCTAssertEqual(FeedbackContext.planText(.free), "Free plan")
    }

    // MARK: outbox

    func testOutboxRetriesWithBackoffAndGivesUp() {
        guard case .success(let s) = FeedbackSubmission.make(kind: .idea, message: "x", contactOK: false, email: "", context: context,
                                                             screenshotJPEG: nil, now: t0) else { return XCTFail() }
        var box = FeedbackOutbox()
        box.enqueue(s, now: t0)
        XCTAssertEqual(box.due(now: t0).map(\.id), [s.id])
        box.record(.retryLater, for: s.id, now: t0)
        XCTAssertTrue(box.due(now: at(30)).isEmpty, "waits a minute after the first failure")
        XCTAssertEqual(box.due(now: at(60)).count, 1)
        box.record(.retryLater, for: s.id, now: at(60))
        XCTAssertTrue(box.due(now: at(60 + 119)).isEmpty, "then two minutes")
        for _ in 0..<10 { box.record(.retryLater, for: s.id, now: at(60)) }
        XCTAssertTrue(box.items.isEmpty, "dropped after the last try")
        XCTAssertEqual(FeedbackOutbox.backoff(attempts: 30), 6 * 3600)
    }

    func testOutboxDropsSentRejectedOldAndOverflow() {
        var box = FeedbackOutbox()
        var ids: [UUID] = []
        for i in 0..<12 {
            guard case .success(let s) = FeedbackSubmission.make(kind: .idea, message: "m\(i)", contactOK: false, email: "", context: context,
                                                                 screenshotJPEG: nil, now: t0) else { return XCTFail() }
            box.enqueue(s, now: t0); ids.append(s.id)
        }
        XCTAssertEqual(box.items.count, FeedbackOutbox.maxItems)
        XCTAssertEqual(box.items.first?.submission.id, ids[2])
        box.record(.sent, for: ids[2], now: t0)
        box.record(.rejected, for: ids[3], now: t0)
        XCTAssertEqual(box.items.count, 8)
        XCTAssertTrue(box.due(now: at(31 * day)).isEmpty)
        XCTAssertTrue(box.items.isEmpty, "a month-old message is dropped")
    }

    func testClockedInPerson() {
        var d = AppData()
        XCTAssertFalse(d.feedbackPersonIsClockedIn)
        d.timeEntries.append(TimeEntry(memberName: "Pat Owner", start: t0))
        XCTAssertTrue(d.feedbackPersonIsClockedIn, "the owner's own shift")
        d.timeEntries = []
        d.team.append(TeamMember(name: "Sam", role: .crewMember, status: .active, createdAt: t0, joinedAt: t0))
        d.timeEntries.append(TimeEntry(memberName: "Sam", start: t0))
        XCTAssertFalse(d.feedbackPersonIsClockedIn, "a crew member's shift does not stop the owner's prompts")
    }
}
