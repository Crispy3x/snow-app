import XCTest
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 7: the permission matrix. Owner, office, manager, dispatcher, crew lead, crew member and
// subcontractor, each with the role's default permissions, against every screen and action.

final class FeatureAccessTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func signedIn(_ role: TeamRole?) -> AppData {
        var d = AppData()
        guard let role else { return d }
        let m = TeamMember(name: role.title, role: role, status: .active, createdAt: t0)
        d.team = [m]
        d.session = AppSession(role: .employee, memberID: m.id, startedAt: t0)
        return d
    }

    private func allowed(_ role: TeamRole?) -> Set<AppFeature> {
        let d = signedIn(role)
        return Set(AppFeature.allCases.filter { d.allows($0) })
    }

    func testOwnerHasEverythingButTheSubsOwnScreens() {
        XCTAssertEqual(allowed(nil), Set(AppFeature.allCases).subtracting([.mySubStatement, .myTimesheet]))
    }

    func testSubcontractorGetsOnlyFieldToolsAndTheirOwnPay() {
        XCTAssertEqual(allowed(.subcontractor), [.logVisits, .driveRoutes, .proofOfService, .mySubStatement])
        // Even with every permission ticked on their row.
        var d = signedIn(.subcontractor)
        d.team[0].permissions = Set(Permission.allCases)
        let all = Set(AppFeature.allCases.filter { d.allows($0) })
        XCTAssertEqual(all, [.logVisits, .driveRoutes, .proofOfService, .timeClock, .myTimesheet, .mySubStatement])
        for f in [AppFeature.clients, .clientContactDetails, .invoices, .revenue, .quotes, .stormBilling, .crewMap, .claimPacket,
                  .stripeSettings, .reportQueue, .subPayStatements, .team, .settings] {
            XCTAssertFalse(d.allows(f), f.title)
        }
    }

    func testCrewMemberIsFieldOnly() {
        XCTAssertEqual(allowed(.crewMember), [.logVisits, .driveRoutes, .proofOfService, .timeClock, .myTimesheet])
    }

    func testCrewLeadSeesClientsForTheClaimPacketButNoMoney() {
        let a = allowed(.crewLead)
        XCTAssertTrue(a.isSuperset(of: [.clients, .claimPacket, .stormBoard, .team, .timesheetsAll, .logVisits, .timeClock]))
        XCTAssertTrue(a.isDisjoint(with: [.invoices, .revenue, .stormBilling, .stormFinish, .crewMap, .stripeSettings, .timesheetApproval,
                                          .subPayStatements, .reportQueue, .settings]))
    }

    func testOfficeHasMoneyAndClientsButNoFieldClockOrSettings() {
        let a = allowed(.office)
        XCTAssertTrue(a.isSuperset(of: [.clients, .invoices, .revenue, .quotes, .requests, .stormBilling, .stormFinish, .crewMap,
                                        .reportQueue, .subPayStatements]))
        XCTAssertTrue(a.isDisjoint(with: [.timeClock, .stripeSettings, .customerNoticeSettings, .settings, .timesheetApproval, .logVisits]))
    }

    func testDispatcherRunsStormsButNeverBillsThem() {
        let a = allowed(.dispatcher)
        XCTAssertTrue(a.isSuperset(of: [.stormStart, .stormDispatch, .stormBoard, .crewMap, .reportQueue, .claimPacket]))
        XCTAssertTrue(a.isDisjoint(with: [.stormBilling, .stormFinish, .invoices, .subPayStatements, .stripeSettings]))
    }

    func testManagerDoesAllButOwnerOnlySettings() {
        let a = allowed(.manager)
        XCTAssertTrue(a.isSuperset(of: [.timesheetApproval, .subPayStatements, .stormBilling, .crewMap, .manageTeam]))
        XCTAssertTrue(a.isDisjoint(with: [.stripeSettings, .customerNoticeSettings, .settings, .mySubStatement]))
    }

    func testSwitchedOffPeopleGetNothing() {
        var d = signedIn(.manager)
        d.team[0].status = .disabled
        XCTAssertTrue(AppFeature.allCases.filter { d.allows($0) }.isEmpty)
    }

    func testSubcontractorLoginFromTheCloudIsCappedBeforeTheMemberRowArrives() {
        var d = AppData()
        var s = TeamSyncState(businessID: UUID(), role: "subcontractor", memberID: UUID())
        s.permissions = Permission.allCases.map(\.rawValue)
        d.teamSync = s
        d.session = AppSession(role: .employee, memberID: s.memberID, startedAt: t0)
        XCTAssertTrue(d.isSubcontractorSession)
        XCTAssertFalse(d.allows(.invoices))
    }
}
