#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: the pictures of phase 7 (subcontractors, sub pay, weekly timesheet approval).
/// `subRoutes` is a subcontractor's own phone (their routes, no prices), `subMyPay` their statement, `subPay` the office's
/// statement for the sub, `timesheetApproval` last week's approval screen and `timesheetPDF -uiPage N` the crew PDF.
extension ScreenshotMode {
    static let phase7Shots: Set<String> = ["subRoutes", "subMyPay", "subPay", "timesheetApproval", "timesheetPDF"]

    @MainActor static func addPhase7Samples(_ model: AppModel) {
        guard let shot else { return }
        var d = model.data
        switch shot {
        case "subRoutes", "subMyPay", "subPay":
            let sub = addSubSamples(&d)
            if shot == "subPay" { model.data = d; return }
            model.data = subPhone(from: d, sub: sub)
        case "timesheetApproval", "timesheetPDF":
            addTimesheetSamples(&d, approveAll: shot == "timesheetPDF")
            model.data = d
        default:
            break
        }
    }

    @MainActor @ViewBuilder static func phase7View(_ model: AppModel) -> some View {
        switch shot {
        case "subPay":
            if let sub = model.data.subcontractors.first { NavigationStack { SubPayStatementView(memberID: sub.id).pageBackground() } }
        case "subMyPay": NavigationStack { MySubPayView().pageBackground() }
        case "timesheetApproval": NavigationStack { TimesheetApprovalView().pageBackground() }
        case "timesheetPDF": TimesheetPDFPagePreview(page: pdfPage)
        default: EmptyView()
        }
    }

    /// A subcontractor with a company, pay by depth plus salt, a saved route of six stops (gate codes, priced services),
    /// last week's storm (paid in part) and a storm in progress sent to them, two stops done.
    static func addSubSamples(_ d: inout AppData) -> TeamMember {
        var sub = TeamMember(name: "Mike Kowalski", role: .subcontractor, status: .active, createdAt: Date(), joinedAt: Date())
        sub.company = "Northside Plowing LLC"
        sub.subShowsClientPhone = true
        sub.subPayTerms = SubPayTerms(rules: [.perInch([SubPayInchTier(upToInches: 4, amount: Money(dollars: 45)),
                                                        SubPayInchTier(upToInches: 8, amount: Money(dollars: 60)),
                                                        SubPayInchTier(upToInches: nil, amount: Money(dollars: 85))]),
                                              .materials([SubMaterialRate(type: .rockSalt, unit: .pounds, rate: Money(cents: 12))])],
                                      requirePhotos: false, note: "Paid every two weeks by check")
        d.team.append(sub)
        let gates = ["Gate code 4411. Push snow to the east side, never on the flower beds.", "Side door key in the lockbox, code 2580.",
                     "Watch the curb by the mailbox.", "", "Plow the fire lane first.", "Dog in the yard: close the gate."]
        let stops = d.sites.filter { $0.latitude != nil }.prefix(6).map(\.id)
        for (i, id) in stops.enumerated() {
            guard let k = d.sites.firstIndex(where: { $0.id == id }) else { continue }
            d.sites[k].instructions = gates[i % gates.count]
            if d.sites[k].services.isEmpty {
                d.sites[k].services = [PropertyServiceItem(name: "Plow driveway", price: Money(dollars: 65)),
                                       PropertyServiceItem(name: "Shovel walks", price: Money(dollars: 25)),
                                       PropertyServiceItem(name: "Salt walks and steps", price: Money(dollars: 20))]
            }
        }
        let now = Date()
        guard let route = try? d.addSavedRoute(name: "North loop", siteIDs: Array(stops), serviceFilter: .snow, crewMemberIDs: [sub.id],
                                               notes: "Driveways first.", now: now) else { return sub }
        let lastWeek = now.addingTimeInterval(-6 * 86_400)
        for (i, id) in stops.prefix(5).enumerated() {
            let left = lastWeek.addingTimeInterval(Double(i + 1) * 22 * 60)
            d.visitLog.append(VisitRecord(siteID: id, crewMemberName: "Mike Kowalski", stormID: "Dec 28", arrival: left.addingTimeInterval(-14 * 60),
                                          departure: left, snowDepthInches: i < 2 ? 3 : 5, crewNames: ["Mike Kowalski", "Tony Reyes"],
                                          materials: [VisitMaterialEntry(type: .rockSalt, quantity: 150, unit: .pounds)], byMemberID: sub.id))
        }
        _ = try? d.recordSubPayment(memberID: sub.id, amount: Money(dollars: 200), paidAt: now.addingTimeInterval(-2 * 86_400), method: "Check 1042",
                                    stormName: "Dec 28", by: "Jordan Lee", now: now)
        let started = now.addingTimeInterval(-100 * 60)
        if let run = try? d.startStormFromRoutes(baseName: "Jan 3", expectedInches: 6, routes: [StormRouteDraft(route)], forecast: nil, dispatch: true,
                                                 dispatcherName: "Jordan Lee", now: started) {
            for (i, id) in stops.prefix(2).enumerated() {
                let left = started.addingTimeInterval(Double(i + 1) * 25 * 60)
                d.visitLog.append(VisitRecord(siteID: id, crewMemberName: "Mike Kowalski", stormID: run.stormName, arrival: left.addingTimeInterval(-16 * 60),
                                              departure: left, snowDepthInches: 6, crewNames: ["Mike Kowalski", "Tony Reyes"], byMemberID: sub.id))
            }
        }
        return sub
    }

    /// What the sub's own phone holds: the cards the office sent, the stand-ins made from them, their own visits and statement.
    static func subPhone(from office: AppData, sub: TeamMember) -> AppData {
        var p = AppData()
        p.subscription = office.subscription
        p.companyName = office.companyName
        p.profile.appearance = office.profile.appearance
        p.tutorialsSeen = ["employee", "owner"]
        p.team = office.team.filter { $0.id == sub.id }
        p.subRoutes = office.derivedSubRouteCards().filter { $0.memberID == sub.id }
        p.applySubRoutes()
        p.savedRoutes = office.savedRoutes.filter { $0.crewMemberIDs.contains(sub.id) }
        for v in office.subVisits(memberID: sub.id) { p.visitLog.append(v) }
        p.subOwnStatement = office.subStatement(memberID: sub.id)
        p.session = AppSession(role: .employee, memberID: sub.id, startedAt: Date())
        return p
    }

    /// Last week for three people: Dana submitted (one shift clocked in by Lee), Sam approved and corrected after, Lee
    /// sent in automatically. `approveAll` approves everyone (the PDF picture).
    static func addTimesheetSamples(_ d: inout AppData, approveAll: Bool) {
        let dana = TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date(), hourlyRate: Money(dollars: 24))
        let sam = TeamMember(name: "Sam Ortiz", role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date(), hourlyRate: Money(dollars: 22))
        let lee = TeamMember(name: "Lee Park", role: .crewLead, status: .active, createdAt: Date(), joinedAt: Date(), hourlyRate: Money(dollars: 28))
        d.team += [dana, sam, lee]
        let cal = d.timesheetCalendar
        let week = cal.date(byAdding: .day, value: -7, to: d.timesheetWeekStart(for: Date())) ?? Date()
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
            cal.date(byAdding: .minute, value: h * 60 + m, to: cal.date(byAdding: .day, value: day, to: week) ?? week) ?? week
        }
        let site = d.sites.first?.id
        d.timeEntries += [
            TimeEntry(memberName: "Dana Reyes", start: at(0, 5, 30), end: at(0, 13, 15), siteID: site, memberID: dana.id),
            TimeEntry(memberName: "Dana Reyes", start: at(1, 4, 45), end: at(1, 11, 30), siteID: site, memberID: dana.id, crewLead: "Lee Park", crewLeadID: lee.id),
            TimeEntry(memberName: "Dana Reyes", start: at(3, 6), end: at(3, 14), memberID: dana.id),
            TimeEntry(memberName: "Sam Ortiz", start: at(0, 5, 30), end: at(0, 12), siteID: site, memberID: sam.id),
            TimeEntry(memberName: "Sam Ortiz", start: at(2, 7), end: at(2, 15, 30), memberID: sam.id),
            TimeEntry(memberName: "Lee Park", start: at(0, 5, 15), end: at(0, 13, 30), siteID: site, memberID: lee.id),
            TimeEntry(memberName: "Lee Park", start: at(1, 4, 45), end: at(1, 11, 45), siteID: site, memberID: lee.id),
            TimeEntry(memberName: "Lee Park", start: at(4, 6), end: at(4, 10), memberID: lee.id),
        ]
        try? d.submitTimesheet(person: "Dana Reyes", weekStart: week, by: "Dana Reyes", now: at(5, 9))
        try? d.submitTimesheet(person: "Sam Ortiz", weekStart: week, by: "Sam Ortiz", now: at(5, 10))
        try? d.approveTimesheet(person: "Sam Ortiz", weekStart: week, by: "Jordan Lee", now: at(7, 8))
        if let shift = d.timeEntries.first(where: { $0.memberName == "Sam Ortiz" }) {
            try? d.editTimeEntry(id: shift.id, start: shift.start, end: at(0, 12, 30), siteID: shift.siteID, by: "Jordan Lee",
                                 reason: "Left at 12:30, forgot to clock out", now: at(7, 9))
        }
        _ = d.autoSubmitTimesheets(now: at(7, 1))
        if approveAll {
            try? d.approveTimesheet(person: "Dana Reyes", weekStart: week, by: "Jordan Lee", now: at(7, 10))
            try? d.approveTimesheet(person: "Lee Park", weekStart: week, by: "Jordan Lee", now: at(7, 10))
        }
    }
}
#endif
