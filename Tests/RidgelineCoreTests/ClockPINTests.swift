import XCTest
@testable import RidgelineCore

/// A repeatable random source, so generated PINs and salts are the same on every run.
private struct PINSeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

final class ClockPINTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    /// Few rounds, so the tests stay fast in debug builds. The stored rounds are used to check, whatever they are.
    private let fast = 10

    private func team(_ names: [String] = ["Dana", "Sam", "Lee"]) -> AppData {
        var d = AppData()
        d.team = names.map { TeamMember(name: $0, role: .crewMember, createdAt: t0) }
        return d
    }

    // MARK: validation

    func testOnlyExactlyFourASCIIDigitsArePINs() {
        XCTAssertEqual(ClockPIN.normalized("4821"), "4821")
        XCTAssertEqual(ClockPIN.normalized(" 0042 "), "0042")
        for bad in ["", "123", "12345", "12a4", "12 4", "-123", "١٢٣٤", "１２３４", "12.4", "+123"] {
            XCTAssertNil(ClockPIN.normalized(bad), bad)
            XCTAssertFalse(ClockPIN.isValid(bad), bad)
        }
    }

    func testWeakPINsWarnButAreAllowed() throws {
        for weak in ["0000", "7777", "1234", "7890", "4321", "0987", "1212", "1122", "2580", "2024"] {
            XCTAssertTrue(ClockPIN.isWeak(weak), weak)
            XCTAssertNotNil(ClockPIN.weaknessWarning(weak))
        }
        for ok in ["4821", "3907", "6150", "0472"] {
            XCTAssertFalse(ClockPIN.isWeak(ok), ok)
            XCTAssertNil(ClockPIN.weaknessWarning(ok))
        }
        // A soft warning only: a weak PIN can still be saved.
        var d = team()
        var g = PINSeededGenerator(state: 1)
        try d.setClockPIN("1234", forMember: d.team[0].id, iterations: fast, using: &g)
        XCTAssertTrue(d.team[0].hasClockPIN)
    }

    // MARK: hashing

    func testHashVerifiesAndNeverStoresThePIN() throws {
        var d = team()
        var g = PINSeededGenerator(state: 2)
        let id = d.team[0].id
        try d.setClockPIN("4821", forMember: id, iterations: fast, using: &g)
        let m = d.team[0]
        let hash = try XCTUnwrap(m.pinHash)
        let salt = try XCTUnwrap(m.pinSalt)
        XCTAssertEqual(m.pinIterations, fast)
        XCTAssertEqual(hash.count, 64)
        XCTAssertEqual(salt.count, 32)
        XCTAssertFalse(hash.contains("4821"))
        XCTAssertTrue(ClockPIN.verify("4821", hashHex: hash, saltHex: salt, iterations: fast))
        XCTAssertFalse(ClockPIN.verify("4822", hashHex: hash, saltHex: salt, iterations: fast))
        XCTAssertFalse(ClockPIN.verify("4821", hashHex: hash, saltHex: salt, iterations: fast + 1))
        XCTAssertFalse(ClockPIN.verify("482", hashHex: hash, saltHex: salt, iterations: fast))
        XCTAssertFalse(ClockPIN.verify("4821", hashHex: "zz", saltHex: salt, iterations: fast))
        // The saved file holds no trace of the PIN.
        let json = String(decoding: try JSONEncoder().encode(d.team), as: UTF8.self)
        XCTAssertFalse(json.contains("4821"))

        // The same PIN for two people gets two different hashes (different salts).
        var other = team()
        try other.setClockPIN("4821", forMember: other.team[1].id, iterations: fast, using: &g)
        XCTAssertNotEqual(other.team[1].pinHash, hash)
    }

    func testWrongLengthOrUnknownMemberIsRefused() {
        var d = team()
        var g = PINSeededGenerator(state: 3)
        XCTAssertThrowsError(try d.setClockPIN("12", forMember: d.team[0].id, iterations: fast, using: &g)) {
            XCTAssertEqual($0 as? ClockPINError, .notFourDigits)
        }
        XCTAssertThrowsError(try d.setClockPIN("4821", forMember: UUID(), iterations: fast, using: &g)) {
            XCTAssertEqual($0 as? TeamError, .notFound)
        }
        XCTAssertFalse(d.team[0].hasClockPIN)
    }

    // MARK: uniqueness

    func testTwoPeopleNeverShareAPIN() throws {
        var d = team()
        var g = PINSeededGenerator(state: 4)
        let (dana, sam) = (d.team[0].id, d.team[1].id)
        try d.setClockPIN("4821", forMember: dana, iterations: fast, using: &g)
        XCTAssertTrue(d.clockPINInUse("4821"))
        XCTAssertFalse(d.clockPINInUse("4821", except: dana))
        XCTAssertThrowsError(try d.setClockPIN("4821", forMember: sam, iterations: fast, using: &g)) {
            XCTAssertEqual($0 as? ClockPINError, .inUse)
        }
        // Setting the same PIN again for its own owner is fine.
        XCTAssertNoThrow(try d.setClockPIN("4821", forMember: dana, iterations: fast, using: &g))
        XCTAssertNoThrow(try d.setClockPIN("3907", forMember: sam, iterations: fast, using: &g))
    }

    func testRandomPINsAreStrongUniqueAndReturnedOnce() throws {
        var d = team(["A", "B", "C", "D", "E", "F"])
        var g = PINSeededGenerator(state: 5)
        var pins: [String] = []
        for m in d.team {
            let pin = try d.generateClockPIN(forMember: m.id, iterations: fast, using: &g)
            XCTAssertTrue(ClockPIN.isValid(pin))
            XCTAssertFalse(ClockPIN.isWeak(pin))
            pins.append(pin)
        }
        XCTAssertEqual(Set(pins).count, pins.count)
        for (m, pin) in zip(d.team, pins) {
            XCTAssertTrue(ClockPIN.verify(pin, hashHex: m.pinHash!, saltHex: m.pinSalt!, iterations: m.pinIterations!))
        }
        // The generator skips anything already taken.
        var g2 = PINSeededGenerator(state: 6)
        let first = ClockPIN.random(using: &g2)
        var g3 = PINSeededGenerator(state: 6)
        XCTAssertNotEqual(ClockPIN.random(using: &g3) { $0 == first }, first)
    }

    func testRemovingAPINClearsEverything() throws {
        var d = team()
        var g = PINSeededGenerator(state: 7)
        let id = d.team[0].id
        try d.setClockPIN("4821", forMember: id, iterations: fast, using: &g)
        _ = d.checkClockPIN("0000", forMember: id, now: t0)
        try d.removeClockPIN(forMember: id)
        XCTAssertFalse(d.team[0].hasClockPIN)
        XCTAssertNil(d.team[0].pinIterations)
        XCTAssertNil(d.team[0].pinLockout)
        XCTAssertEqual(d.checkClockPIN("4821", forMember: id, now: t0), .noPIN)
    }

    // MARK: lockout

    func testFiveWrongTriesLockForFiveMinutes() throws {
        var d = team()
        var g = PINSeededGenerator(state: 8)
        let id = d.team[0].id
        try d.setClockPIN("4821", forMember: id, iterations: fast, using: &g)
        for left in [4, 3, 2, 1] {
            XCTAssertEqual(d.checkClockPIN("1111", forMember: id, now: t0), .wrong(triesLeft: left))
        }
        let until = t0 + PINLockout.lockSeconds
        XCTAssertEqual(d.checkClockPIN("1111", forMember: id, now: t0), .locked(until: until))
        // Locked: even the right PIN is refused, and tries do not extend the lock.
        XCTAssertEqual(d.checkClockPIN("4821", forMember: id, now: t0 + 60), .locked(until: until))
        XCTAssertEqual(d.team[0].pinLockout?.secondsLeft(now: t0 + 60), 240)
        XCTAssertEqual(d.checkClockPIN("4821", forMember: id, now: until - 1), .locked(until: until))
        // After five minutes the right PIN works and the count starts over.
        XCTAssertEqual(d.checkClockPIN("4821", forMember: id, now: until), .ok)
        XCTAssertNil(d.team[0].pinLockout)
        // Other people are not affected by someone else's lock.
        try d.setClockPIN("3907", forMember: d.team[1].id, iterations: fast, using: &g)
        for _ in 0..<5 { _ = d.checkClockPIN("1111", forMember: id, now: until) }
        XCTAssertEqual(d.checkClockPIN("3907", forMember: d.team[1].id, now: until), .ok)
        // Setting a new PIN lifts the lock.
        try d.setClockPIN("6150", forMember: id, iterations: fast, using: &g)
        XCTAssertEqual(d.checkClockPIN("6150", forMember: id, now: until), .ok)
    }

    func testLockoutStateOnItsOwn() {
        var lock = PINLockout()
        XCTAssertEqual(lock.triesLeft(now: t0), 5)
        for _ in 0..<4 { lock.recordFailure(now: t0) }
        XCTAssertFalse(lock.isLocked(now: t0))
        XCTAssertEqual(lock.triesLeft(now: t0), 1)
        lock.recordFailure(now: t0)
        XCTAssertTrue(lock.isLocked(now: t0 + 299))
        XCTAssertEqual(lock.triesLeft(now: t0 + 299), 0)
        XCTAssertFalse(lock.isLocked(now: t0 + 300))
        XCTAssertEqual(lock.triesLeft(now: t0 + 300), 5)
        // A wrong try after the lock ran out starts a fresh count.
        lock.recordFailure(now: t0 + 400)
        XCTAssertEqual(lock.failures, 1)
        XCTAssertNil(lock.lockedUntil)
        lock.recordSuccess()
        XCTAssertEqual(lock, PINLockout())
    }

    // MARK: saved files

    func testOldTeamMemberJSONWithoutPINFieldsStillLoads() throws {
        let old = """
        {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Dana","phone":"","email":"","role":"crewMember",
         "permissions":["logVisits","useTimeClock"],"status":"active","createdAt":1800000000}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let m = try decoder.decode(TeamMember.self, from: Data(old.utf8))
        XCTAssertEqual(m.name, "Dana")
        XCTAssertNil(m.pinHash)
        XCTAssertNil(m.pinSalt)
        XCTAssertNil(m.pinIterations)
        XCTAssertNil(m.pinLockout)
        XCTAssertFalse(m.hasClockPIN)
        // A member with no PIN writes no PIN keys, so older app versions read it unchanged.
        let json = String(decoding: try JSONEncoder().encode(m), as: UTF8.self)
        XCTAssertFalse(json.contains("pin"))
    }

    func testPINRoundTripsThroughTheSavedFile() throws {
        var d = team()
        var g = PINSeededGenerator(state: 9)
        try d.setClockPIN("4821", forMember: d.team[0].id, iterations: fast, using: &g)
        _ = d.checkClockPIN("0000", forMember: d.team[0].id, now: t0)
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.team, d.team)
        XCTAssertEqual(back.team[0].pinLockout?.failures, 1)
    }

    // MARK: team sync

    func testPINHashStaysOutOfTheMemberRowAndRidesInMemberPay() throws {
        var d = team()
        var g = PINSeededGenerator(state: 10)
        try d.setClockPIN("4821", forMember: d.team[0].id, iterations: fast, using: &g)
        _ = d.checkClockPIN("0000", forMember: d.team[0].id, now: t0)
        let m = d.team[0]
        let publicRow = TeamSync.publicMember(m)
        XCTAssertNil(publicRow.pinHash)
        XCTAssertNil(publicRow.pinSalt)
        XCTAssertNil(publicRow.pinIterations)
        XCTAssertNil(publicRow.pinLockout)
        let pay = MemberPay(m)
        XCTAssertEqual(pay.pinHash, m.pinHash)
        XCTAssertEqual(pay.pinSalt, m.pinSalt)
        XCTAssertEqual(pay.pinIterations, fast)
        XCTAssertFalse(pay.isEmpty)
        // Setting a PIN does not change the member row's fingerprint, so nothing new goes to every employee.
        XCTAssertEqual(TeamSync.memberFingerprint(m), TeamSync.memberFingerprint(team().team[0].withID(m.id)))
        // A pay row with no PIN looks exactly as before PINs existed.
        let plain = String(decoding: try JSONEncoder().encode(MemberPay(memberID: m.id, hourlyRate: Money(dollars: 20))), as: UTF8.self)
        XCTAssertFalse(plain.contains("pin"))
    }

    // MARK: the owner's own PIN

    func testOwnerPINIsHashedRequiredWithATeamAndOneTapWhenSolo() throws {
        var d = AppData()
        var g = PINSeededGenerator(state: 11)
        XCTAssertFalse(d.ownerNeedsClockPIN)
        try d.setOwnerClockPIN("4821", iterations: fast, using: &g)
        let owner = try XCTUnwrap(d.ownerClockPIN)
        XCTAssertFalse(owner.hash.contains("4821"))
        XCTAssertTrue(owner.matches("4821"))
        XCTAssertFalse(owner.matches("4822"))
        // Solo, nobody else on the clock: still one tap.
        XCTAssertFalse(d.ownerNeedsClockPIN)
        d.team = [TeamMember(name: "Dana", role: .crewMember, createdAt: t0)]
        XCTAssertTrue(d.ownerNeedsClockPIN)
        // Someone without the time clock, or switched off, does not count.
        d.team[0].permissions.remove(.useTimeClock)
        XCTAssertFalse(d.ownerNeedsClockPIN)
        d.team[0].permissions.insert(.useTimeClock)
        d.team[0].status = .disabled
        XCTAssertFalse(d.ownerNeedsClockPIN)
        // Not saved in the file as the PIN.
        let json = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
        XCTAssertFalse(json.contains("\"4821\""))
        try d.removeOwnerClockPIN()
        XCTAssertNil(d.ownerClockPIN)
    }

    func testOwnerPINLocksAfterFiveWrongTries() throws {
        var d = AppData()
        var g = PINSeededGenerator(state: 12)
        try d.setOwnerClockPIN("4821", iterations: fast, using: &g)
        XCTAssertEqual(d.checkOwnerClockPIN("1111", now: t0), .wrong(triesLeft: 4))
        for _ in 0..<3 { _ = d.checkOwnerClockPIN("1111", now: t0) }
        XCTAssertEqual(d.checkOwnerClockPIN("1111", now: t0), .locked(until: t0 + 300))
        XCTAssertEqual(d.checkOwnerClockPIN("4821", now: t0 + 299), .locked(until: t0 + 300))
        XCTAssertEqual(d.checkOwnerClockPIN("4821", now: t0 + 300), .ok)
        XCTAssertNil(d.ownerClockPIN?.lockout)
        XCTAssertEqual(AppData().checkOwnerClockPINCopy("4821", now: t0), .noPIN)
    }

    func testOwnerAndTeamNeverShareAPIN() throws {
        var d = team()
        var g = PINSeededGenerator(state: 13)
        try d.setClockPIN("4821", forMember: d.team[0].id, iterations: fast, using: &g)
        XCTAssertThrowsError(try d.setOwnerClockPIN("4821", iterations: fast, using: &g)) { XCTAssertEqual($0 as? ClockPINError, .inUse) }
        try d.setOwnerClockPIN("3907", iterations: fast, using: &g)
        XCTAssertThrowsError(try d.setClockPIN("3907", forMember: d.team[1].id, iterations: fast, using: &g)) { XCTAssertEqual($0 as? ClockPINError, .inUse) }
        // The owner can set their own PIN again.
        XCTAssertNoThrow(try d.setOwnerClockPIN("3907", iterations: fast, using: &g))
        let random = try d.generateOwnerClockPIN(iterations: fast, using: &g)
        XCTAssertNotEqual(random, "4821")
        XCTAssertFalse(ClockPIN.isWeak(random))
    }

    func testOnlyTheOwnerChangesTheOwnerPIN() {
        var d = team()
        d.team[0].role = .manager
        d.team[0].permissions = TeamRole.manager.defaultPermissions
        d.session = AppSession(role: .employee, memberID: d.team[0].id, startedAt: t0)
        var g = PINSeededGenerator(state: 14)
        XCTAssertThrowsError(try d.setOwnerClockPIN("4821", iterations: fast, using: &g)) { XCTAssertEqual($0 as? OwnerPINError, .ownerOnly) }
        XCTAssertThrowsError(try d.removeOwnerClockPIN()) { XCTAssertEqual($0 as? OwnerPINError, .ownerOnly) }
    }

    func testOlderSavedFileHasNoOwnerPINOrDeletedShifts() throws {
        let d = try JSONDecoder().decode(AppData.self, from: Data(#"{"companyName":"Ridge"}"#.utf8))
        XCTAssertNil(d.ownerClockPIN)
        XCTAssertTrue(d.deletedTimeEntries.isEmpty)
    }
}

private extension AppData {
    func checkOwnerClockPINCopy(_ pin: String, now: Date) -> PINCheck {
        var copy = self
        return copy.checkOwnerClockPIN(pin, now: now)
    }
}

private extension TeamMember {
    func withID(_ id: UUID) -> TeamMember {
        var copy = self
        copy.id = id
        return copy
    }
}
