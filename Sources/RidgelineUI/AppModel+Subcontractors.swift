#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Ridgeline Ops Pro, phase 7: subcontractor details and pay (SubPay.swift, Subcontractors.swift) and weekly timesheet
// approval (TimesheetApproval.swift). Each action returns a problem to show, or nil.

extension AppModel {
    // MARK: subcontractors

    public func setSubcontractorDetails(company: String?, showsClientPhone: Bool, forMember id: UUID) -> String? {
        guard data.can(.manageTeam) else { return "Only someone who manages the team can change this." }
        return edit { try $0.setSubcontractorDetails(company: company, showsClientPhone: showsClientPhone, forMember: id) }
    }

    public func setSubPayTerms(_ terms: SubPayTerms?, forMember id: UUID) -> String? {
        guard data.canManageSubPay else { return "Only the owner, or someone who sees revenue or manages the team, sets sub pay." }
        return edit { try $0.setSubPayTerms(terms, forMember: id) }
    }

    public func recordSubPayment(memberID: UUID, amount: Money, paidAt: Date, method: String, note: String, stormName: String?) -> String? {
        guard data.canManageSubPay else { return "Only the owner, or someone who sees revenue or manages the team, records sub pay." }
        let by = data.editorName
        return edit { _ = try $0.recordSubPayment(memberID: memberID, amount: amount, paidAt: paidAt, method: method, note: note,
                                                  stormName: stormName, by: by, now: Date()) }
    }

    /// A file in the temporary folder, ready for the share sheet.
    func exportFile(named name: String, data bytes: Data) -> URL? {
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
        do { try bytes.write(to: url, options: .atomic); return url } catch { return nil }
    }

    func subStatementFiles(_ s: SubStatement) -> (csv: URL?, pdf: URL?) {
        let base = "Pay statement \(s.displayName)".replacingOccurrences(of: " ", with: "-")
        return (exportFile(named: "\(base).csv", data: Data(SubStatementExport.csv(s).utf8)),
                exportFile(named: "\(base).pdf", data: SubStatementExport.pdf(s, company: data.companyName, now: Date())))
    }

    // MARK: timesheets

    private func timesheetAction(_ change: (inout AppData, String) throws -> Void) -> String? {
        var copy = data
        do { try change(&copy, copy.editorName) } catch let e as TimesheetApprovalError { return e.message } catch { return Self.describe(error) }
        data = copy
        save()
        return nil
    }

    public func submitTimesheet(person: String, weekStart: Date) -> String? {
        timesheetAction { try $0.submitTimesheet(person: person, weekStart: weekStart, by: $1, now: Date()) }
    }

    public func approveTimesheet(person: String, weekStart: Date, note: String = "") -> String? {
        timesheetAction { try $0.approveTimesheet(person: person, weekStart: weekStart, by: $1, note: note, now: Date()) }
    }

    public func sendBackTimesheet(person: String, weekStart: Date, note: String) -> String? {
        timesheetAction { try $0.sendBackTimesheet(person: person, weekStart: weekStart, by: $1, note: note, now: Date()) }
    }

    /// Weeks that ended are submitted on their own (when the business has that on). Runs on a manager's or the owner's phone.
    func autoSubmitTimesheetsIfDue() {
        guard data.timesheetSettings.autoSubmit, data.canApproveTimesheets, ScreenshotMode.shot == nil else { return }
        var copy = data
        if copy.autoSubmitTimesheets(now: Date()) > 0 {
            data = copy
            save()
        }
    }

    func timesheetFiles(rows: [TimesheetWeekRow], weekStart: Date, label: String) -> (csv: URL?, pdf: URL?) {
        let pay = data.can(.manageTeam)
        let key = data.timesheetWeekKey(weekStart)
        let base = "Timesheet-\(label.replacingOccurrences(of: " ", with: "-"))-\(key)"
        return (exportFile(named: "\(base).csv", data: Data(TimesheetExport.csv(rows: rows, data: data, includePay: pay).utf8)),
                exportFile(named: "\(base).pdf", data: TimesheetExport.pdf(rows: rows, data: data, weekStart: weekStart, includePay: pay, now: Date())))
    }
}
#endif
