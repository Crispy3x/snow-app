#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Time clock PINs (ClockPIN.swift): set, made up and removed by whoever manages the team, typed on the time clock.
extension AppModel {
    private static func describePIN(_ error: Error) -> String {
        switch error {
        case ClockPINError.notFourDigits: return "A PIN is exactly 4 digits."
        case ClockPINError.inUse: return "Someone else on the team already has that PIN. Pick another one."
        case OwnerPINError.ownerOnly: return "Only the owner can change the owner's PIN."
        case TimesheetEditError.notFound: return "That shift no longer exists."
        case TimesheetEditError.emptyName: return "Pick who worked."
        case TimesheetEditError.reasonRequired: return "Say why, so the change can be checked later."
        case TimesheetEditError.endBeforeStart: return "The end has to be after the start."
        case TimesheetEditError.inFuture: return "Times can't be later than now."
        case TimesheetEditError.tooLong: return "A shift can't be longer than \(Int(AppData.maxShiftHours)) hours. Check the dates."
        case TimesheetEditError.overlaps: return "That overlaps another shift for the same person."
        case TimesheetEditError.alreadyOpen: return "They are already on the clock. Clock them out or give this shift an end."
        case TimesheetEditError.nothingChanged: return "Nothing was changed."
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

    // MARK: the owner's own PIN

    private func editOwnerPIN(_ change: (inout AppData) throws -> Void) -> String? {
        guard data.isOwnerSession, !previewingEmployee else { return "Only the owner can change the owner's PIN." }
        var copy = data
        do { try change(&copy) } catch { return Self.describePIN(error) }
        data = copy
        save()
        return nil
    }

    public func setOwnerClockPIN(_ pin: String) -> String? { editOwnerPIN { try $0.setOwnerClockPIN(pin) } }

    public func generateOwnerClockPIN() -> (pin: String?, problem: String?) {
        var pin: String?
        let problem = editOwnerPIN { pin = try $0.generateOwnerClockPIN() }
        return (problem == nil ? pin : nil, problem)
    }

    public func removeOwnerClockPIN() -> String? { editOwnerPIN { try $0.removeOwnerClockPIN() } }

    public func checkOwnerClockPIN(_ pin: String) -> PINCheck {
        var result: PINCheck = .noPIN
        edit { result = $0.checkOwnerClockPIN(pin, now: Date()) }
        return result
    }

    // MARK: timesheet edits (TimesheetEdits.swift)

    private func editTimesheet(_ change: (inout AppData, String) throws -> Void) -> String? {
        guard data.canEditTimesheets else { return "Only the owner or a manager can change timesheets." }
        var copy = data
        do { try change(&copy, copy.editorName) } catch { return Self.describePIN(error) }
        data = copy
        save()
        return nil
    }

    public func editTimeEntry(id: UUID, start: Date, end: Date?, siteID: UUID?, reason: String) -> String? {
        editTimesheet { try $0.editTimeEntry(id: id, start: start, end: end, siteID: siteID, by: $1, reason: reason, now: Date()) }
    }

    public func addMissedPunch(member: String, start: Date, end: Date?, siteID: UUID?, reason: String) -> String? {
        editTimesheet { try $0.addMissedPunch(member: member, start: start, end: end, siteID: siteID, by: $1, reason: reason, now: Date()) }
    }

    public func deleteTimeEntry(id: UUID, reason: String) -> String? {
        editTimesheet { try $0.deleteTimeEntry(id: id, by: $1, reason: reason, now: Date()) }
    }

    /// Checks a PIN typed on the time clock. Wrong tries are counted and saved, so leaving the screen does not reset them.
    public func checkClockPIN(_ pin: String, forMember id: UUID) -> PINCheck {
        var result: PINCheck = .noPIN
        edit { result = $0.checkClockPIN(pin, forMember: id, now: Date()) }
        return result
    }
}
#endif
