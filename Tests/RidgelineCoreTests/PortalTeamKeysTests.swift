import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

/// Answers by method and path, and remembers what was sent.
private final class RoutedHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    let handler: (URLRequest) -> (Int, String)

    init(_ handler: @escaping (URLRequest) -> (Int, String)) { self.handler = handler }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return sent }

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        lock.lock(); sent.append(request); lock.unlock()
        let (status, body) = handler(request)
        return (Data(body.utf8), status)
    }
}

final class PortalTeamKeysTests: XCTestCase {
    // Obvious fakes: never a real token or key.
    private let builtIn = PortalBuiltIn(baseURL: URL(string: "https://tracker.example.com")!, appToken: "fake-app-token")
    private let companyID = "0123456789abcdef01234567"
    private let ownerKey = String(repeating: "o", count: 43)
    private let crewKey = String(repeating: "c", count: 43)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: connection

    func testACrewPhoneUsesItsCrewKeyForTrucksAndLiveTimesOnly() {
        let crew = PortalCompanyKey(companyID: companyID, key: crewKey)!
        let owner = PortalCompanyKey(companyID: companyID, key: ownerKey)!
        let c = PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: builtIn, companyKey: nil, mayRegister: false, crewKey: crew)
        XCTAssertEqual(c, .hostedCrew(baseURL: builtIn.baseURL, company: crew))
        XCTAssertNil(c.credentials)                                 // no pages, requests or emails from a crew phone
        XCTAssertEqual(c.truckCredentials?.token, crewKey)
        XCTAssertEqual(c.truckCredentials?.baseURL, builtIn.baseURL)
        XCTAssertTrue(c.isHosted)
        XCTAssertFalse(c.isAvailable)
        // The business key, or a phone that may register, always comes first.
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: builtIn, companyKey: owner, mayRegister: false, crewKey: crew),
                       .hosted(baseURL: builtIn.baseURL, company: owner))
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: builtIn, companyKey: nil, mayRegister: true, crewKey: crew),
                       .hostedNeedsKey(builtIn))
        // An owner's own server is never mixed with a crew key, and with nothing built in the crew key is unused.
        let own = PortalHosting.connection(ownServerURL: "https://plow.example.com", ownToken: "own-token", builtIn: builtIn, companyKey: nil,
                                           mayRegister: false, crewKey: crew)
        XCTAssertEqual(own.truckCredentials?.token, "own-token")
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: nil, companyKey: nil, mayRegister: false, crewKey: crew), .off)
        // Truck credentials are the page credentials everywhere else.
        XCTAssertEqual(PortalConnection.hosted(baseURL: builtIn.baseURL, company: owner).truckCredentials?.token, ownerKey)
        XCTAssertNil(PortalConnection.hostedNeedsKey(builtIn).truckCredentials)
        XCTAssertNil(PortalConnection.off.truckCredentials)
    }

    // MARK: who gets a crew key

    func testCrewKeysGoToActiveMembersWhoLogVisits() {
        let crew = TeamMember(name: "Sam", role: .crewMember, status: .active, createdAt: now)
        let invited = TeamMember(name: "Ana", role: .crewLead, status: .invited, createdAt: now)
        let off = TeamMember(name: "Lee", role: .crewMember, status: .disabled, createdAt: now)
        let office = TeamMember(name: "Kim", role: .office, status: .active, createdAt: now)
        var noVisits = TeamMember(name: "Max", role: .crewMember, status: .active, createdAt: now)
        noVisits.permissions.remove(.logVisits)
        XCTAssertFalse(office.permissions.contains(.logVisits))
        XCTAssertEqual(PortalTeamKeys.wantedSlots(team: [crew, invited, off, office, noVisits]),
                       [crew.id.uuidString.lowercased(), invited.id.uuidString.lowercased()])
        XCTAssertEqual(PortalTeamKeys.slot(for: crew.id), crew.id.uuidString.lowercased())
    }

    func testPlanMintsMissingKeysRevokesOldOnesAndNeverTouchesTheOwnerRow() {
        let plan = PortalTeamKeys.plan(wanted: ["a", "b", "c"], serverLabels: ["a", "b", "x"], cloudSlots: ["owner", "a", "c", "y"])
        XCTAssertEqual(plan.mint, ["b", "c"])          // b has no row for the member to read; c is not on the server
        XCTAssertEqual(plan.revoke, ["x"])             // switched off, removed or no longer logs visits
        XCTAssertEqual(plan.deleteRows, ["y"])
        let settled = PortalTeamKeys.plan(wanted: ["a"], serverLabels: ["a"], cloudSlots: ["owner", "a"])
        XCTAssertEqual(settled, PortalTeamKeys.Plan(mint: [], revoke: [], deleteRows: []))
        let nobody = PortalTeamKeys.plan(wanted: [], serverLabels: ["a"], cloudSlots: ["owner", "a"])
        XCTAssertEqual(nobody, PortalTeamKeys.Plan(mint: [], revoke: ["a"], deleteRows: ["a"]))
    }

    // MARK: pages for the owner's other devices

    func testAnotherOwnerDeviceAdoptsTheServerPageLinks() {
        var d = AppData()
        var sites: [Site] = []
        for i in 0..<3 {
            let c = Customer(name: "Client \(i)")
            let s = Site(customerID: c.id, address: "\(i + 1) Elm Ave", latitude: 0, longitude: Double(i), priority: 3, triggerInches: 2)
            d.customers.append(c); d.sites.append(s); sites.append(s)
        }
        d.ensurePortalLinks(now: now)
        let mine = { (i: Int) in d.portalLinks.first { $0.siteID == sites[i].id }!.token }
        let kept = mine(0), replaced = mine(1), untouched = mine(2)
        let older = String(repeating: "A", count: 24), newer = String(repeating: "B", count: 24)
        let pages = [PortalPage(token: kept, ref: PortalPage.ref(for: sites[0].id), publishedAt: 1),
                     PortalPage(token: String(repeating: "Z", count: 24), ref: PortalPage.ref(for: sites[0].id), publishedAt: 9),
                     PortalPage(token: older, ref: PortalPage.ref(for: sites[1].id), publishedAt: 1_800_000_000_000),
                     PortalPage(token: newer, ref: PortalPage.ref(for: sites[1].id), publishedAt: 1_800_000_500_000),
                     PortalPage(token: "bad token!", ref: PortalPage.ref(for: sites[2].id), publishedAt: 9e12),
                     PortalPage(token: String(repeating: "C", count: 24), ref: "", publishedAt: 9e12),
                     PortalPage(token: String(repeating: "D", count: 24), ref: PortalPage.ref(for: UUID()), publishedAt: 9e12)]
        XCTAssertTrue(d.adoptPortalPages(pages))
        XCTAssertEqual(mine(0), kept)                   // the server already has this phone's link
        XCTAssertEqual(mine(1), newer)                  // the newest server page replaces this phone's own link
        XCTAssertNotEqual(mine(1), replaced)
        XCTAssertEqual(mine(2), untouched)              // malformed tokens and unknown refs are ignored
        XCTAssertEqual(d.portalLinks.filter { $0.siteID == sites[1].id }.count, 1)
        XCTAssertEqual(d.portalLinks.count, 3)
        XCTAssertFalse(d.adoptPortalPages(pages))       // nothing more to change
        // A site with no link yet gets the server's.
        d.portalLinks.removeAll { $0.siteID == sites[2].id }
        XCTAssertTrue(d.adoptPortalPages([PortalPage(token: older, ref: PortalPage.ref(for: sites[2].id))]))
        XCTAssertEqual(mine(2), older)
    }

    func testSnapshotsCarryTheSiteRefAndNoName() throws {
        var d = AppData()
        let c = Customer(name: "Client")
        let s = Site(customerID: c.id, address: "1 Elm Ave", latitude: 0, longitude: 0, priority: 3, triggerInches: 2)
        d.customers.append(c); d.sites.append(s)
        d.ensurePortalLinks(now: now)
        let snapshot = PortalSnapshotBuilder.build(data: d, storm: nil, now: now)
        XCTAssertEqual(snapshot.sites.first?.ref, s.id.uuidString.lowercased())
        XCTAssertEqual(PortalPage.ref(for: s.id), s.id.uuidString.lowercased())
    }

    // MARK: client calls

    func testCrewKeyAndPagesCallsUseTheBusinessKey() async throws {
        let label = "c0000000-0000-4000-8000-000000000001"
        let http = RoutedHTTP { r in
            switch (r.httpMethod ?? "", r.url?.path ?? "") {
            case ("POST", "/v1/portal/crew-keys"): return (200, #"{"companyId":"0123456789abcdef01234567","label":"\#(label)","key":"\#(String(repeating: "c", count: 43))"}"#)
            case ("GET", "/v1/portal/crew-keys"): return (200, #"{"labels":["\#(label)"]}"#)
            case ("DELETE", "/v1/portal/crew-keys/\(label)"): return (200, #"{"removed":1}"#)
            case ("GET", "/v1/portal/pages"): return (200, #"{"pages":[{"token":"AaAaAaAaAaAaAaAaAaAaAa01","ref":"\#(label)","publishedAt":1800000000000}]}"#)
            default: return (404, "{}")
            }
        }
        let client = PortalClient(baseURL: builtIn.baseURL, token: ownerKey, client: http)
        let minted = try await client.mintCrewKey(label: label)
        XCTAssertEqual(minted, PortalCompanyKey(companyID: companyID, key: crewKey))
        let body = try XCTUnwrap(http.requests.first?.httpBody)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["label": label])
        let labels = try await client.crewKeyLabels()
        XCTAssertEqual(labels, [label])
        try await client.revokeCrewKey(label: label)
        let pages = try await client.pages()
        XCTAssertEqual(pages, [PortalPage(token: "AaAaAaAaAaAaAaAaAaAaAa01", ref: label, publishedAt: 1_800_000_000_000)])
        XCTAssertEqual(http.requests.count, 4)
        for r in http.requests { XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer \(ownerKey)") }
        // A refusal throws; an unreadable key throws.
        let refused = PortalClient(baseURL: builtIn.baseURL, token: crewKey, client: RoutedHTTP { _ in (403, "{}") })
        do { _ = try await refused.mintCrewKey(label: label); XCTFail("should throw") } catch { XCTAssertEqual(error as? PortalError, .server(403)) }
        let garbled = PortalClient(baseURL: builtIn.baseURL, token: ownerKey, client: RoutedHTTP { _ in (200, #"{"companyId":"x","key":"y"}"#) })
        do { _ = try await garbled.mintCrewKey(label: label); XCTFail("should throw") } catch { XCTAssertEqual(error as? PortalError, .unreadable) }
    }

    // MARK: team database

    func testTeamDatabaseRowsReadWriteAndDelete() async throws {
        let config = TeamCloudConfig(url: "https://abc.supabase.co", anonKey: "anon-key")!
        let business = UUID()
        let member = UUID()
        let session = TeamCloudSession(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: now.addingTimeInterval(3600),
                                       userID: "user-1", email: "me@ridge.com")
        let b = business.uuidString.lowercased(), m = member.uuidString.lowercased()
        let http = RoutedHTTP { r in
            switch r.httpMethod ?? "" {
            case "GET": return (200, #"[{"business_id":"\#(b)","slot":"owner","company_id":"0123456789abcdef01234567","key":"\#(String(repeating: "o", count: 43))"},{"business_id":"\#(b)","slot":"\#(m)","company_id":"0123456789abcdef01234567","key":"short"}]"#)
            case "POST": return (201, "")
            case "DELETE": return (204, "")
            default: return (500, "{}")
            }
        }
        let fixed = now
        let cloud = TeamCloud(config: config, client: http, session: session, now: { fixed }, onSessionChange: { _ in })
        let rows = try await cloud.portalKeys(businessID: business)
        XCTAssertEqual(rows.map(\.slot), ["owner", m])
        XCTAssertEqual(rows[0].company, PortalCompanyKey(companyID: companyID, key: ownerKey))
        XCTAssertNil(rows[1].company)                                   // a value of the wrong shape is never used
        let get = http.requests[0]
        XCTAssertEqual(get.url?.path, "/rest/v1/portal_keys")
        let items = URLComponents(url: get.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(items.contains(URLQueryItem(name: "business_id", value: "eq.\(b)")))
        XCTAssertEqual(get.value(forHTTPHeaderField: "Authorization"), "Bearer access-1")

        try await cloud.putPortalKey(PortalKeyRow(businessID: business, slot: member.uuidString, company: PortalCompanyKey(companyID: companyID, key: crewKey)!))
        let post = http.requests[1]
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertTrue(post.value(forHTTPHeaderField: "Prefer")?.contains("resolution=merge-duplicates") ?? false)
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(post.httpBody)) as? [[String: String]])
        XCTAssertEqual(sent, [["business_id": b, "slot": m, "company_id": companyID, "key": crewKey]])

        try await cloud.deletePortalKey(businessID: business, slot: m)
        let del = http.requests[2]
        XCTAssertEqual(del.httpMethod, "DELETE")
        let delItems = URLComponents(url: del.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(delItems.contains(URLQueryItem(name: "slot", value: "eq.\(m)")))

        let refused = TeamCloud(config: config, client: RoutedHTTP { _ in (403, #"{"code":"42501","message":"new row violates row-level security policy"}"#) },
                                session: session, now: { fixed }, onSessionChange: { _ in })
        do {
            try await refused.putPortalKey(PortalKeyRow(businessID: business, slot: "owner", company: PortalCompanyKey(companyID: companyID, key: ownerKey)!))
            XCTFail("should throw")
        } catch {
            XCTAssertNotNil(error as? TeamCloudError)
        }
    }
}
