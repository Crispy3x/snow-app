import XCTest
@testable import RidgelineCore

/// Phase 9: the plan matrix, old App Store ids, seat counting, the Winter pass and what a downgrade keeps.
final class PlanConfigTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: h))! }
    private let day: TimeInterval = 86_400
    private lazy var now = date(2026, 12, 8)

    // MARK: matrix

    func testPlanMatrix() {
        let free = Entitlements.features(of: .free)
        let solo = Entitlements.features(of: .solo)
        let crew = Entitlements.features(of: .crew)
        XCTAssertEqual(free, [.clientsAndJobs, .routePlanner, .proofOfService, .verifiedWeather, .invoicesAndQuotes, .stormPlanner, .timeClock])
        XCTAssertEqual(solo.subtracting(free), [.clientPages, .cardPayments, .claimPacket, .opsReports, .importClients, .quickBooks])
        XCTAssertEqual(crew.subtracting(solo), [.stormDispatch, .automaticEmails, .clientBroadcasts, .subcontractors, .timesheetApproval, .rolesAndReports])
        XCTAssertEqual(crew, Set(Feature.allCases))
        // Limits: Free is a small route for the owner alone; Solo has no caps on clients, properties or routes; Crew none at all.
        XCTAssertEqual(PlanConfig.definition(.free).limits, PlanLimits(seats: 0, clients: 15, properties: 20, savedRoutes: 1))
        XCTAssertEqual(PlanConfig.definition(.solo).limits, PlanLimits(seats: 1, clients: nil, properties: nil, savedRoutes: nil))
        XCTAssertEqual(PlanConfig.definition(.crew).limits, .unlimited)
        XCTAssertEqual(PlanConfig.plans.map(\.tier), [.free, .solo, .crew])
        XCTAssertEqual(PlanConfig.trialTier, .crew)
        for f in Feature.allCases {
            XCTAssertFalse(f.title.isEmpty)
            XCTAssertFalse(f.pitch.isEmpty)
            XCTAssertEqual(Entitlements.requiredTier(for: f), free.contains(f) ? .free : solo.contains(f) ? .solo : .crew, f.rawValue)
        }
        // Nothing on the paywall points outside the App Store.
        for p in PlanConfig.plans { XCTAssertFalse((p.tagline + p.name).lowercased().contains("ridgelineops.app")) }
    }

    // MARK: App Store ids

    func testOldProductIDsKeepTheirAccess() {
        let p = "com.supperwise.app"
        XCTAssertEqual(StoreProducts.plan(for: "\(p).solo.monthly")?.tier, .solo)
        XCTAssertEqual(StoreProducts.plan(for: "\(p).solo.annual")?.tier, .solo)
        XCTAssertEqual(StoreProducts.plan(for: "\(p).pro.monthly")?.tier, .crew)     // Pro had 5 phones: Crew has no limit
        XCTAssertEqual(StoreProducts.plan(for: "\(p).pro.annual")?.billing, .annual)
        XCTAssertEqual(StoreProducts.plan(for: "\(p).max.monthly")?.tier, .crew)
        XCTAssertEqual(StoreProducts.plan(for: "\(p).max.annual")?.tier, .crew)
        XCTAssertEqual(StoreProducts.plan(for: "\(p).crew.winter")?.billing, .season)
        XCTAssertNil(StoreProducts.plan(for: "com.other.app.pro.monthly"))
        XCTAssertNil(StoreProducts.plan(for: "\(p).fleet.monthly"))
        // Max is kept for its subscribers but not sold; everything starts with the old prefix.
        XCTAssertFalse(StoreProducts.onSaleIDs.contains("\(p).max.monthly"))
        XCTAssertEqual(Set(StoreProducts.onSaleIDs), ["\(p).solo.monthly", "\(p).solo.annual", "\(p).pro.monthly", "\(p).pro.annual", "\(p).crew.winter"])
        XCTAssertTrue(StoreProducts.allIDs.allSatisfy { $0.hasPrefix("\(p).") })
        XCTAssertEqual(StoreProducts.id(.crew, annual: false), "\(p).pro.monthly")
        XCTAssertEqual(StoreProducts.seasonPassID, "\(p).crew.winter")
        XCTAssertTrue(StoreProducts.isSeasonPass("\(p).crew.winter"))
    }

    func testSavedPlansFromOlderVersionsStillLoad() throws {
        // Data files from before phase 9 say solo / pro / max.
        struct Box: Codable { var plan: PlanTier?; var chosen: PlanTier? }
        let old = try JSONDecoder().decode(Box.self, from: Data(#"{"plan":"max","chosen":"pro"}"#.utf8))
        XCTAssertEqual(old.plan, .crew)
        XCTAssertEqual(old.chosen, .crew)
        XCTAssertEqual(try JSONDecoder().decode(Box.self, from: Data(#"{"plan":"solo"}"#.utf8)).plan, .solo)
        XCTAssertEqual(try JSONDecoder().decode(Box.self, from: Data(#"{"plan":"gold"}"#.utf8)).plan, .free)
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(Box(plan: .crew, chosen: nil)), as: UTF8.self), #"{"plan":"crew"}"#)
        // A whole subscription saved by the old app.
        let sub = try JSONDecoder().decode(Subscription.self, from: Data(#"{"plan":"pro","trialStart":0}"#.utf8))
        XCTAssertEqual(sub.state(now: now), .active(.crew))
        XCTAssertNil(sub.seasonPassEnds)
        // Nothing new is written for a subscription without a Winter pass.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(Subscription(plan: .solo)), as: UTF8.self).contains("seasonPass"))
    }

    func testEntitlementFromStorePurchases() {
        let p = "com.supperwise.app"
        func buy(_ id: String, _ when: Date, expires: Date? = nil, revoked: Bool = false) -> StorePurchase {
            StorePurchase(productID: id, purchaseDate: when, expirationDate: expires, revoked: revoked, checkedAt: now)
        }
        XCTAssertNil(StoreProducts.entitlement(from: []).plan)
        var e = StoreProducts.entitlement(from: [buy("\(p).solo.monthly", now - 3 * day, expires: now + 27 * day),
                                                 buy("\(p).max.annual", now - 100 * day, expires: now + 265 * day)])
        XCTAssertEqual(e.plan, .crew)
        XCTAssertNil(e.seasonPassEnds)
        e = StoreProducts.entitlement(from: [buy("\(p).pro.monthly", now - 40 * day, expires: now - 10 * day),       // lapsed
                                             buy("\(p).solo.annual", now - 3 * day, expires: now + 300 * day, revoked: true),   // refunded
                                             buy("com.other.thing", now - day)])
        XCTAssertNil(e.plan)
        e = StoreProducts.entitlement(from: [buy("\(p).crew.winter", date(2026, 11, 2))])
        XCTAssertNil(e.plan)
        XCTAssertEqual(e.seasonPassEnds, date(2027, 5, 1, 0))
        e = StoreProducts.entitlement(from: [buy("\(p).crew.winter", date(2026, 11, 2), revoked: true)])
        XCTAssertNil(e.seasonPassEnds)
    }

    // MARK: Winter pass

    func testWinterPassEndsAfterTheWinter() {
        XCTAssertEqual(PlanConfig.seasonPassEnd(startingAt: date(2026, 10, 1)), date(2027, 5, 1, 0))
        XCTAssertEqual(PlanConfig.seasonPassEnd(startingAt: date(2027, 1, 15)), date(2027, 5, 1, 0))
        XCTAssertEqual(PlanConfig.seasonPassEnd(startingAt: date(2027, 3, 1, 0)), date(2027, 5, 1, 0))     // 61 days left: this winter
        XCTAssertEqual(PlanConfig.seasonPassEnd(startingAt: date(2027, 3, 15)), date(2028, 5, 1, 0))       // too late: through next winter
        XCTAssertEqual(PlanConfig.seasonPassEnd(startingAt: date(2027, 6, 10)), date(2028, 5, 1, 0))       // bought in summer: next winter
        XCTAssertEqual(utc.component(.day, from: PlanConfig.seasonPassLastDay(date(2027, 5, 1, 0))), 30)
        // A second pass bought mid-winter starts when the first ends and covers the next winter.
        XCTAssertEqual(PlanConfig.seasonPassEnd(purchases: [date(2027, 1, 5), date(2026, 11, 1)]), date(2028, 5, 1, 0))
        XCTAssertNil(PlanConfig.seasonPassEnd(purchases: []))
    }

    func testWinterPassUnlocksCrewUntilItEnds() {
        let end = date(2027, 5, 1, 0)
        var sub = Subscription(trialStart: date(2026, 9, 1), plan: nil, seasonPassEnds: end)
        XCTAssertEqual(sub.state(now: date(2027, 2, 1)), .active(.crew))
        XCTAssertTrue(sub.seasonPassActive(now: date(2027, 4, 30)))
        XCTAssertTrue(sub.canUse(.stormDispatch, now: date(2027, 4, 30, 23)))
        XCTAssertEqual(sub.state(now: end), .free)                                  // ends at midnight UTC on May 1
        XCTAssertFalse(sub.canUse(.stormDispatch, now: end + day))
        XCTAssertTrue(sub.canUse(.proofOfService, now: end + day))
        // A Solo subscription under the pass: Crew while the pass runs, Solo after.
        sub.plan = .solo
        XCTAssertEqual(sub.tier(now: date(2027, 2, 1)), .crew)
        XCTAssertEqual(sub.tier(now: end + day), .solo)
    }

    // MARK: seats

    func testSeatsCountEmployeesAndSubsButNotTheOwnerOrSwitchedOff() throws {
        var d = AppData()
        d.subscription = Subscription(trialStart: now, plan: .crew)
        var g = SeededGenerator(state: 91)
        let a = try d.addTeamMember(name: "Ana", role: .crewMember, username: "ana", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        _ = try d.addTeamMember(name: "Ben", role: .office, username: "ben", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        _ = try d.addTeamMember(name: "Sub Co", role: .subcontractor, username: "subco", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        XCTAssertEqual(d.planUsage(.seat), 3)
        try d.setMemberEnabled(false, forMember: a.id)
        XCTAssertEqual(d.planUsage(.seat), 2)
        XCTAssertNil(d.planRoom(.seat, now: now))
        d.subscription = Subscription(trialStart: now, plan: .solo)
        XCTAssertEqual(d.planRoom(.seat, now: now), 0)                               // 2 on, 1 allowed: over, never negative
        XCTAssertEqual(d.planBlocksAdding(.seat, now: now), PlanLimitError(kind: .seat, limit: 1, tier: .solo))
        XCTAssertThrowsError(try d.setMemberEnabled(true, forMember: a.id))
        XCTAssertEqual(d.team.count, 3)                                               // nobody removed
        XCTAssertEqual(d.planUsageText(.seat, now: now), "2 of 1 team member")
    }

    // MARK: downgrade

    private func freeBusiness(clients: Int, sitesEach: Int = 1) -> AppData {
        var d = AppData()
        d.subscription = Subscription(trialStart: now - 40 * day)                      // trial long over: Free
        for i in 0..<clients {
            let c = Customer(name: "Client \(i)")
            d.customers.append(c)
            for j in 0..<sitesEach { d.sites.append(Site(customerID: c.id, address: "\(i * 10 + j) Main St")) }
        }
        return d
    }

    func testDowngradeKeepsEverythingAndOnlyStopsAdding() throws {
        var d = freeBusiness(clients: 30, sitesEach: 2)                                 // made during the trial
        XCTAssertEqual(d.planTier(now: now), .free)
        XCTAssertEqual(d.customers.count, 30)                                           // nothing deleted or hidden
        XCTAssertEqual(d.planRoom(.client, now: now), 0)
        XCTAssertEqual(d.planBlocksAdding(.client, now: now)?.upgradeTier, .solo)
        XCTAssertThrowsError(try d.addSite(customerID: d.customers[0].id, address: "99 New Rd", now: now)) {
            XCTAssertEqual($0 as? PlanLimitError, PlanLimitError(kind: .property, limit: 20, tier: .free))
        }
        XCTAssertEqual(d.sites.count, 60)
        XCTAssertEqual(d.planUsageText(.seat, now: now), "Owner only")               // never "0 of 0"
        XCTAssertEqual(d.planUsageText(.client, now: now), "30 of 15 clients")
        // Existing properties still edit.
        XCTAssertNoThrow(try d.setSiteTags(siteID: d.sites[0].id, tags: ["corner lot"]))
        // Upgrading lifts it.
        d.subscription.plan = .solo
        XCTAssertNoThrow(try d.addSite(customerID: d.customers[0].id, address: "99 New Rd", now: now))
    }

    func testFreeLimitsWithRoom() throws {
        var d = freeBusiness(clients: 14)
        XCTAssertEqual(d.planRoom(.client, now: now), 1)
        XCTAssertNil(d.planBlocksAdding(.client, now: now))
        XCTAssertNotNil(d.planBlocksAdding(.client, count: 2, now: now))
        d.customers.append(Customer(name: "A lead", isLead: true))                    // leads do not count
        XCTAssertEqual(d.planUsage(.client), 14)
        // One saved route on Free.
        let route = try d.addSavedRoute(name: "North", siteIDs: Array(d.sites.prefix(3).map(\.id)), now: now)
        XCTAssertThrowsError(try d.addSavedRoute(name: "South", siteIDs: [], now: now)) {
            XCTAssertEqual(($0 as? PlanLimitError)?.kind, .savedRoute)
        }
        // Changing the route that is there is fine.
        XCTAssertNoThrow(try d.renameSavedRoute(id: route.id, to: "North side", now: now))
        let draft = SavedRouteDraft(name: "North again", siteIDs: [d.sites[0].id], replacesID: route.id)
        XCTAssertNoThrow(try d.saveRouteDraft(draft, now: now))
    }

    func testAssistantRespectsTheClientLimit() {
        var d = freeBusiness(clients: 15)
        let out = AssistantTools.addClient(.object(["name": .string("New Person")]), &d, now)
        guard case .error(let message) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(message.contains("up to 15 clients"), message)
        XCTAssertEqual(d.customers.count, 15)
        // A lead is still welcome.
        if case .error = AssistantTools.addClient(.object(["name": .string("Maybe Later"), "is_lead": .bool(true)]), &d, now) { XCTFail() }
    }

    func testTeamPhonesAreNeverLockedByThePlan() throws {
        var d = freeBusiness(clients: 30)
        var g = SeededGenerator(state: 92)
        d.subscription = Subscription(trialStart: now, plan: .crew)
        let m = try d.addTeamMember(name: "Dee", role: .manager, username: "dee", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        d.subscription = Subscription(trialStart: now - 40 * day)
        XCTAssertFalse(d.planAllows(.stormDispatch, now: now))
        d.session = AppSession(role: .employee, memberID: m.id, startedAt: now)
        XCTAssertFalse(d.planEnforced)
        XCTAssertTrue(d.planAllows(.stormDispatch, now: now))
        XCTAssertNil(d.planLimit(.client, now: now))
        XCTAssertEqual(d.employeeLimit(now: now), Int.max)
    }

    func testLockedFeaturesWithRecordsOpenReadOnly() throws {
        var d = freeBusiness(clients: 2)
        var g = SeededGenerator(state: 93)
        d.subscription = Subscription(trialStart: now, plan: .crew)
        _ = try d.addTeamMember(name: "Sub Co", role: .subcontractor, username: "subco", password: "Plow-2027-ok", now: now, iterations: 2, using: &g)
        XCTAssertFalse(d.planReadOnly(.subcontractors, now: now))                     // Crew: fully usable
        d.subscription = Subscription(trialStart: now, plan: .solo)
        XCTAssertTrue(d.planReadOnly(.subcontractors, now: now))                      // Solo: kept to look at
        XCTAssertFalse(d.planReadOnly(.timesheetApproval, now: now))                  // no weeks: just locked
        XCTAssertFalse(d.planAllows(.timesheetApproval, now: now))
    }

    func testLimitMessages() {
        XCTAssertEqual(PlanLimitError(kind: .client, limit: 15, tier: .free).message,
                       "The Free plan includes up to 15 clients. Everything you have stays; Solo lets you add more.")
        XCTAssertEqual(PlanLimitError(kind: .seat, limit: 0, tier: .free).upgradeTier, .solo)
        XCTAssertEqual(PlanLimitError(kind: .seat, limit: 1, tier: .solo).upgradeTier, .crew)
        XCTAssertTrue(PlanLimitError(kind: .seat, limit: 0, tier: .free).message.hasPrefix("The Free plan is for the owner on their own"))
    }

    func testAutomaticEmailsStopOnThePlansWithoutThemAndComeBack() throws {
        var d = freeBusiness(clients: 1)
        d.customers[0].email = "pat@example.com"
        d.customers[0].emailConsent = true
        d.customerNotices.serviceReport = true
        d.customerNotices.paymentReminders = true
        d.ensurePortalLinks(now: now)
        _ = d.ensureNoticeTokens(now: now)
        let off = CustomerNotices.clientData(data: d, now: now)
        XCTAssertFalse(off.settings.report || off.settings.reminders || off.settings.onMyWay)
        XCTAssertTrue(off.pages.allSatisfy { $0.email == nil })
        XCTAssertTrue(d.customerNotices.serviceReport)                                  // the owner's choice is kept
        d.subscription.plan = .crew
        let on = CustomerNotices.clientData(data: d, now: now)
        XCTAssertTrue(on.settings.report && on.settings.reminders)
        XCTAssertEqual(on.pages.compactMap(\.email), ["pat@example.com"])
    }
}
