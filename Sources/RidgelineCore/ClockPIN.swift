import Foundation

// Time clock PINs: each team member clocks in by picking their name and typing a 4-digit PIN the owner gave them.
//
// - The PIN itself is never stored. Only a salted PBKDF2-HMAC-SHA256 hash is (the same hasher as passwords, with fewer
//   rounds), in `TeamMember.pinHash` / `pinSalt` / `pinIterations`.
// - A 4-digit PIN has only 10,000 values, so a hash alone cannot keep it secret from someone holding the hash. That is why
//   the hash never goes in the `member` sync row (every employee can read those) and travels only in the owner-only
//   `memberPay` row, next to pay, which only people who manage the team or see revenue can read (see TeamSync.swift).
// - Weak PINs (1234, 0000, 1212, ...) are allowed, with a warning: the owner picks them and hands them out face to face,
//   and a hard block would just push people to write the PIN down. Random PINs never come out weak.
// - Two people never share a PIN, so a PIN on its own also says who is clocking in. Checked by trying the candidate
//   against every other member's hash (there is nothing else to compare with).
// - Five wrong tries lock that person's PIN for five minutes (`PINLockout`), kept on this device only.

public enum ClockPINError: Error, Equatable {
    /// Not exactly four digits.
    case notFourDigits
    /// Someone else on the team already has this PIN.
    case inUse
}

public enum ClockPIN {
    public static let length = 4
    /// PBKDF2 rounds for a new PIN. Saved with the hash, so this can change later without breaking old PINs.
    public static let defaultIterations = 5_000

    /// The PIN as four ASCII digits, or nil. Spaces around it are ignored; anything else (letters, other digit scripts, 3 or 5 digits) is not a PIN.
    public static func normalized(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count == length, t.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
        return t
    }

    public static func isValid(_ text: String) -> Bool { normalized(text) != nil }

    /// PINs that are guessed first: one digit repeated, a straight run up or down, two digits repeated, and a few
    /// keypad and year patterns.
    public static func isWeak(_ pin: String) -> Bool {
        guard let p = normalized(pin) else { return false }
        let d = p.unicodeScalars.map { Int($0.value) - 48 }
        if Set(d).count == 1 { return true }                                   // 0000, 7777
        let steps = zip(d, d.dropFirst()).map { ($1 - $0 + 10) % 10 }
        if steps.allSatisfy({ $0 == 1 }) || steps.allSatisfy({ $0 == 9 }) { return true }   // 1234, 7890, 4321, 0987
        if d[0] == d[2] && d[1] == d[3] { return true }                        // 1212, 6969
        if d[0] == d[1] && d[2] == d[3] { return true }                        // 1122
        let common: Set<String> = ["2580", "0852", "1004", "2000", "1010", "1984", "2001", "1999", "2020", "2021", "2022",
                                   "2023", "2024", "2025", "2026", "2027", "1969", "4200", "1357", "2468", "1478", "3690"]
        return common.contains(p)
    }

    /// A soft warning for the owner, or nil. Never blocks saving.
    public static func weaknessWarning(_ pin: String) -> String? {
        isWeak(pin) ? "That PIN is easy to guess. It still works, but a random one is safer." : nil
    }

    public static func hash(_ pin: String, salt: [UInt8], iterations: Int) -> [UInt8] {
        PasswordHasher.pbkdf2(password: pin, salt: salt, iterations: max(1, iterations))
    }

    /// True when `pin` matches the stored hash. Compares in constant time.
    public static func verify(_ pin: String, hashHex: String, saltHex: String, iterations: Int) -> Bool {
        guard let p = normalized(pin), let stored = PasswordHasher.bytes(fromHex: hashHex),
              let salt = PasswordHasher.bytes(fromHex: saltHex), !stored.isEmpty, !salt.isEmpty else { return false }
        return PasswordHasher.constantTimeEqual(hash(p, salt: salt, iterations: iterations), stored)
    }

    /// A random PIN that is not weak and not one of `avoiding` (a check such as "someone already has it").
    public static func random<G: RandomNumberGenerator>(using generator: inout G, avoiding taken: (String) -> Bool = { _ in false }) -> String {
        var last = "0000"
        for _ in 0..<500 {
            let n = String(Int.random(in: 0...9999, using: &generator))
            last = String(repeating: "0", count: length - n.count) + n
            if !isWeak(last) && !taken(last) { return last }
        }
        return last   // only reached with a team far bigger than any plan allows
    }
}

/// Wrong-PIN tries for one person. Five in a row lock their PIN for five minutes. Pure state, the clock is passed in.
public struct PINLockout: Equatable, Codable, Sendable {
    public static let maxTries = 5
    public static let lockSeconds: TimeInterval = 5 * 60

    public var failures: Int = 0
    public var lockedUntil: Date?

    public init(failures: Int = 0, lockedUntil: Date? = nil) {
        self.failures = failures
        self.lockedUntil = lockedUntil
    }

    public func isLocked(now: Date) -> Bool { lockedUntil.map { now < $0 } ?? false }

    /// Seconds left on the lock, 0 when not locked.
    public func secondsLeft(now: Date) -> TimeInterval { max(0, (lockedUntil ?? now).timeIntervalSince(now)) }

    /// Tries left before the lock. A lock that has run out starts a fresh set of tries.
    public func triesLeft(now: Date) -> Int {
        if isLocked(now: now) { return 0 }
        if lockedUntil != nil { return Self.maxTries }
        return max(0, Self.maxTries - failures)
    }

    public mutating func recordFailure(now: Date) {
        if isLocked(now: now) { return }
        if lockedUntil != nil { self = PINLockout() }   // the earlier lock ran out
        failures += 1
        if failures >= Self.maxTries { lockedUntil = now.addingTimeInterval(Self.lockSeconds) }
    }

    public mutating func recordSuccess() { self = PINLockout() }
}

/// What a PIN try came to.
public enum PINCheck: Equatable, Sendable {
    case ok
    /// The owner has not set a PIN for this person (on this device).
    case noPIN
    case wrong(triesLeft: Int)
    case locked(until: Date)
}

extension TeamMember {
    public var hasClockPIN: Bool { pinHash != nil && pinSalt != nil }
}

/// The owner's own PIN for the shared time clock. The owner is not a TeamMember, so it lives in AppData, on this phone only.
public struct OwnerClockPIN: Equatable, Codable, Sendable {
    public var hash: String
    public var salt: String
    public var iterations: Int
    /// Wrong tries on this phone.
    public var lockout: PINLockout?

    public init(hash: String, salt: String, iterations: Int, lockout: PINLockout? = nil) {
        self.hash = hash
        self.salt = salt
        self.iterations = iterations
        self.lockout = lockout
    }

    public func matches(_ pin: String) -> Bool {
        ClockPIN.verify(pin, hashHex: hash, saltHex: salt, iterations: iterations)
    }
}

/// Owner PIN changes are for the owner alone, not managers.
public enum OwnerPINError: Error, Equatable {
    case ownerOnly
}

extension AppData {
    /// True when someone on the team other than `except` already has this PIN, or the owner has it (unless `exceptOwner`).
    public func clockPINInUse(_ pin: String, except memberID: UUID? = nil, exceptOwner: Bool = false) -> Bool {
        guard let p = ClockPIN.normalized(pin) else { return false }
        if !exceptOwner, let owner = ownerClockPIN, owner.matches(p) { return true }
        return team.contains { m in
            guard m.id != memberID, let h = m.pinHash, let s = m.pinSalt else { return false }
            return ClockPIN.verify(p, hashHex: h, saltHex: s, iterations: m.pinIterations ?? ClockPIN.defaultIterations)
        }
    }

    /// Sets a member's PIN. Only the hash is kept. Clears any lock on their PIN.
    public mutating func setClockPIN<G: RandomNumberGenerator>(_ pin: String, forMember id: UUID,
                                                               iterations: Int = ClockPIN.defaultIterations, using generator: inout G) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        guard let p = ClockPIN.normalized(pin) else { throw ClockPINError.notFourDigits }
        guard !clockPINInUse(p, except: id) else { throw ClockPINError.inUse }
        let salt = PasswordHasher.makeSalt(using: &generator)
        team[i].pinSalt = PasswordHasher.hex(salt)
        team[i].pinHash = PasswordHasher.hex(ClockPIN.hash(p, salt: salt, iterations: iterations))
        team[i].pinIterations = iterations
        team[i].pinLockout = nil
    }

    public mutating func setClockPIN(_ pin: String, forMember id: UUID) throws {
        var g = SystemRandomNumberGenerator()
        try setClockPIN(pin, forMember: id, using: &g)
    }

    /// Makes and sets a random PIN, and returns it once so the owner can tell the person. It is not kept anywhere.
    @discardableResult
    public mutating func generateClockPIN<G: RandomNumberGenerator>(forMember id: UUID, iterations: Int = ClockPIN.defaultIterations,
                                                                    using generator: inout G) throws -> String {
        guard team.contains(where: { $0.id == id }) else { throw TeamError.notFound }
        let snapshot = self
        let pin = ClockPIN.random(using: &generator) { snapshot.clockPINInUse($0, except: id) }
        try setClockPIN(pin, forMember: id, iterations: iterations, using: &generator)
        return pin
    }

    @discardableResult
    public mutating func generateClockPIN(forMember id: UUID) throws -> String {
        var g = SystemRandomNumberGenerator()
        return try generateClockPIN(forMember: id, using: &g)
    }

    public mutating func removeClockPIN(forMember id: UUID) throws {
        guard let i = team.firstIndex(where: { $0.id == id }) else { throw TeamError.notFound }
        team[i].pinHash = nil
        team[i].pinSalt = nil
        team[i].pinIterations = nil
        team[i].pinLockout = nil
    }

    /// Checks a typed PIN for one person and counts wrong tries. Five wrong in a row lock their PIN for five minutes.
    public mutating func checkClockPIN(_ pin: String, forMember id: UUID, now: Date) -> PINCheck {
        guard let i = team.firstIndex(where: { $0.id == id }), let h = team[i].pinHash, let s = team[i].pinSalt else { return .noPIN }
        var lock = team[i].pinLockout ?? PINLockout()
        if lock.isLocked(now: now) { return .locked(until: lock.lockedUntil ?? now) }
        if ClockPIN.verify(pin, hashHex: h, saltHex: s, iterations: team[i].pinIterations ?? ClockPIN.defaultIterations) {
            team[i].pinLockout = nil
            return .ok
        }
        lock.recordFailure(now: now)
        team[i].pinLockout = lock
        if lock.isLocked(now: now) { return .locked(until: lock.lockedUntil ?? now) }
        return .wrong(triesLeft: lock.triesLeft(now: now))
    }
}

// MARK: - The owner's own PIN

extension AppData {
    /// With nobody else who can use the clock (Solo plan, no team yet), the owner clocks in with one tap, PIN or not.
    public var ownerNeedsClockPIN: Bool {
        ownerClockPIN != nil && team.contains { $0.status != .disabled && $0.permissions.contains(.useTimeClock) }
    }

    public mutating func setOwnerClockPIN<G: RandomNumberGenerator>(_ pin: String, iterations: Int = ClockPIN.defaultIterations,
                                                                    using generator: inout G) throws {
        guard isOwnerSession else { throw OwnerPINError.ownerOnly }
        guard let p = ClockPIN.normalized(pin) else { throw ClockPINError.notFourDigits }
        guard !clockPINInUse(p, exceptOwner: true) else { throw ClockPINError.inUse }
        let salt = PasswordHasher.makeSalt(using: &generator)
        ownerClockPIN = OwnerClockPIN(hash: PasswordHasher.hex(ClockPIN.hash(p, salt: salt, iterations: iterations)),
                                      salt: PasswordHasher.hex(salt), iterations: iterations)
    }

    public mutating func setOwnerClockPIN(_ pin: String) throws {
        var g = SystemRandomNumberGenerator()
        try setOwnerClockPIN(pin, using: &g)
    }

    /// Makes and sets a random owner PIN and returns it once.
    @discardableResult
    public mutating func generateOwnerClockPIN<G: RandomNumberGenerator>(iterations: Int = ClockPIN.defaultIterations,
                                                                         using generator: inout G) throws -> String {
        guard isOwnerSession else { throw OwnerPINError.ownerOnly }
        let snapshot = self
        let pin = ClockPIN.random(using: &generator) { snapshot.clockPINInUse($0, exceptOwner: true) }
        try setOwnerClockPIN(pin, iterations: iterations, using: &generator)
        return pin
    }

    @discardableResult
    public mutating func generateOwnerClockPIN() throws -> String {
        var g = SystemRandomNumberGenerator()
        return try generateOwnerClockPIN(using: &g)
    }

    public mutating func removeOwnerClockPIN() throws {
        guard isOwnerSession else { throw OwnerPINError.ownerOnly }
        ownerClockPIN = nil
    }

    /// Checks the owner's PIN on the time clock, with the same five-tries lock as everyone else.
    public mutating func checkOwnerClockPIN(_ pin: String, now: Date) -> PINCheck {
        guard var owner = ownerClockPIN else { return .noPIN }
        var lock = owner.lockout ?? PINLockout()
        if lock.isLocked(now: now) { return .locked(until: lock.lockedUntil ?? now) }
        if owner.matches(pin) {
            owner.lockout = nil
            ownerClockPIN = owner
            return .ok
        }
        lock.recordFailure(now: now)
        owner.lockout = lock
        ownerClockPIN = owner
        if lock.isLocked(now: now) { return .locked(until: lock.lockedUntil ?? now) }
        return .wrong(triesLeft: lock.triesLeft(now: now))
    }
}
