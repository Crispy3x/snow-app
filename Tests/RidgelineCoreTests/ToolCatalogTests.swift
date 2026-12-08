import XCTest
@testable import RidgelineCore

final class ToolCatalogTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func employee(_ role: TeamRole, extra: Set<Permission> = []) throws -> AppData {
        var d = AppData()
        var g = SeededGenerator(state: 9)
        var m = try d.addTeamMember(name: "Dana", role: role, username: "dana", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        if !extra.isEmpty, let i = d.team.firstIndex(where: { $0.id == m.id }) {
            d.team[i].permissions.formUnion(extra)
            m = d.team[i]
        }
        d.session = AppSession(role: .employee, memberID: m.id, startedAt: now)
        return d
    }

    private func ids(_ d: AppData, search: String = "") -> [ToolID] { d.toolSections(search: search).flatMap { $0.tools.map(\.id) } }

    func testEveryToolIsListedOnceWithAPlainLine() {
        XCTAssertEqual(ToolCatalog.all.count, ToolID.allCases.count)
        XCTAssertEqual(Set(ToolCatalog.all.map(\.id)), Set(ToolID.allCases))
        for t in ToolCatalog.all {
            XCTAssertFalse(t.title.isEmpty)
            XCTAssertFalse(t.detail.isEmpty, t.title)
            XCTAssertLessThanOrEqual(t.detail.count, 70, t.title)   // one line under the title on a phone
        }
    }

    func testOwnerSeesEverythingMoneyFirst() {
        let d = AppData()
        XCTAssertTrue(d.isOwnerSession)
        XCTAssertEqual(Set(ids(d)), Set(ToolID.allCases))
        XCTAssertEqual(d.toolSections().map(\.section), [.money, .field, .clients, .business])
    }

    func testCrewMemberSeesOnlyFieldTools() throws {
        let d = try employee(.crewMember)
        XCTAssertEqual(ids(d), [.route, .visits, .proof, .timeClock, .weather, .assistant, .whatsNew])
        XCTAssertEqual(d.toolSections().first?.section, .field)
    }

    func testTeamMembersNeverSeeMoneyTeamOrSettingsTools() throws {
        // Even a manager with every permission but settings gets crew tools only here; money and team stay with the owner.
        let d = try employee(.manager, extra: Set(Permission.allCases))
        let seen = Set(ids(d))
        for id: ToolID in [.invoices, .transactions, .taxCurrency, .emailBlast, .quotes, .expenses, .revenue, .reports, .jobCosts, .prices, .team, .permissions, .timesheets,
                           .website, .subscription, .seasonLinks, .reviews, .importClients] {
            XCTAssertFalse(seen.contains(id), id.rawValue)
        }
        XCTAssertTrue(seen.isSuperset(of: [.route, .visits, .proof, .timeClock, .storm, .weather, .requests]))
    }

    func testRequestsFollowThePermission() throws {
        XCTAssertTrue(ids(try employee(.dispatcher)).contains(.requests))
        XCTAssertFalse(ids(try employee(.crewMember)).contains(.requests))
        XCTAssertFalse(ids(try employee(.office)).contains(.timeClock))
    }

    func testPlanLocksToolsFromPlanConfig() {
        let perms = ToolCatalog.info(.permissions)
        let solo = Subscription(trialStart: now, plan: .solo)
        let crew = Subscription(trialStart: now, plan: .crew)
        let trial = Subscription.startTrial(at: now)
        let free = Subscription(trialStart: now.addingTimeInterval(-30 * 86_400))
        XCTAssertTrue(ToolCatalog.isLocked(perms) { solo.canUse($0, now: self.now) })
        XCTAssertFalse(ToolCatalog.isLocked(perms) { crew.canUse($0, now: self.now) })
        XCTAssertFalse(ToolCatalog.isLocked(perms) { trial.canUse($0, now: self.now) })
        let lockedOnSolo = ToolCatalog.all.filter { t in ToolCatalog.isLocked(t) { solo.canUse($0, now: self.now) } }.map(\.id)
        XCTAssertEqual(lockedOnSolo, [.emailBlast, .permissions])
        let lockedOnFree = ToolCatalog.all.filter { t in ToolCatalog.isLocked(t) { free.canUse($0, now: self.now) } }.map(\.id)
        XCTAssertEqual(lockedOnFree, [.emailBlast, .seasonLinks, .importClients, .permissions, .website])
        XCTAssertTrue(ToolCatalog.all.filter { t in ToolCatalog.isLocked(t) { crew.canUse($0, now: self.now) } }.isEmpty)
    }

    func testSearchMatchesTitlesLinesAndKeywords() throws {
        let d = AppData()
        XCTAssertEqual(ids(d, search: "invoice"), [.invoices, .prices])
        XCTAssertTrue(ids(d, search: "CSV").contains(.importClients))
        XCTAssertTrue(ids(d, search: "  receipt ").contains(.expenses))
        XCTAssertEqual(ids(d, search: "zzzz"), [])
        XCTAssertEqual(ids(d, search: "   ").count, ToolID.allCases.count)
        // Search never shows a team member a tool they cannot see.
        XCTAssertEqual(ids(try employee(.crewMember), search: "invoice"), [])
    }

    func testPendingRequestBadge() throws {
        var d = AppData()
        let site = UUID()
        d.serviceRequests = [ServiceRequest(siteID: site, kind: .service, createdAt: now),
                             ServiceRequest(siteID: site, kind: .thanks, createdAt: now)]
        XCTAssertEqual(d.pendingRequestCount, 1)
        var crew = try employee(.crewMember)
        crew.serviceRequests = d.serviceRequests
        XCTAssertEqual(crew.pendingRequestCount, 0)
    }
}
