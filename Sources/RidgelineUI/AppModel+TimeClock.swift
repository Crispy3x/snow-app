#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Time clock PINs (ClockPIN.swift): set, made up and removed by whoever manages the team, typed on the time clock.
extension AppModel {
    private static func describePIN(_ error: Error) -> String {
        switch error {
        case ClockPINError.notFourDigits: return "A PIN is exactly 4 digits."
        case ClockPINError.inUse: return "Someone else on the team already has that PIN. Pick another one."
        default: return describe(error)
        }
    }

    private func editPIN(_ change: (inout AppData) throws -> Void) -> String? {
        guard data.can(.manageTeam) else { return "Only the owner can change PINs." }
        var copy = data
        do { try change(&copy) } catch { return Self.describePIN(error) }
        data = copy
        save()
        return nil
    }

    /// Saves the PIN the owner typed. Returns a problem to show, or nil.
    public func setClockPIN(_ pin: String, forMember id: UUID) -> String? {
        editPIN { try $0.setClockPIN(pin, forMember: id) }
    }

    /// Makes a random PIN and returns it, to show the owner once.
    public func generateClockPIN(forMember id: UUID) -> (pin: String?, problem: String?) {
        var pin: String?
        let problem = editPIN { pin = try $0.generateClockPIN(forMember: id) }
        return (problem == nil ? pin : nil, problem)
    }

    public func removeClockPIN(forMember id: UUID) -> String? {
        editPIN { try $0.removeClockPIN(forMember: id) }
    }

    /// Checks a PIN typed on the time clock. Wrong tries are counted and saved, so leaving the screen does not reset them.
    public func checkClockPIN(_ pin: String, forMember id: UUID) -> PINCheck {
        var result: PINCheck = .noPIN
        edit { result = $0.checkClockPIN(pin, forMember: id, now: Date()) }
        return result
    }
}
#endif
