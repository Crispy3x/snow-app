import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

private final class HostingHTTP: HTTPClient, @unchecked Sendable {
    var status = 201
    var body = Data()
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        return (body, status)
    }
}

final class PortalHostingTests: XCTestCase {
    // Obvious fakes: never a real token or key.
    private let builtIn = PortalBuiltIn(baseURL: URL(string: "https://tracker.example.com")!, appToken: "fake-app-token")
    private let companyID = "0123456789abcdef01234567"
    private let key = String(repeating: "k", count: 42) + "_"

    func testBuiltInNeedsBothValuesHttpsAndFilledInBuildSettings() {
        XCTAssertEqual(PortalBuiltIn.make(url: " https://tracker.example.com ", appToken: " fake-app-token ")?.appToken, "fake-app-token")
        XCTAssertEqual(PortalBuiltIn.make(url: "https://tracker.example.com/", appToken: "t")?.rootText, "https://tracker.example.com")
        XCTAssertNil(PortalBuiltIn.make(url: "https://tracker.example.com", appToken: ""))
        XCTAssertNil(PortalBuiltIn.make(url: "", appToken: "t"))
        XCTAssertNil(PortalBuiltIn.make(url: "$(RIDGELINE_PORTAL_URL)", appToken: "t"))
        XCTAssertNil(PortalBuiltIn.make(url: "https://tracker.example.com", appToken: "$(RIDGELINE_PORTAL_APP_TOKEN)"))
        XCTAssertNil(PortalBuiltIn.make(url: "http://tracker.example.com", appToken: "t"))
        XCTAssertNil(PortalBuiltIn.make(url: "http://localhost:8080", appToken: "t"))          // the built-in one is always https
        XCTAssertEqual(PortalBuiltIn.from(info: ["RidgelinePortalURL": "https://tracker.example.com", "RidgelinePortalAppToken": "t"])?.baseURL.host, "tracker.example.com")
        XCTAssertNil(PortalBuiltIn.from(info: ["RidgelinePortalURL": "https://tracker.example.com"]))
        XCTAssertNil(PortalBuiltIn.from(info: [:]))
        XCTAssertNil(PortalBuiltIn.current)                                                      // the test runner has neither key
    }

    func testCompanyKeyShapeAndKeychainText() {
        let k = PortalCompanyKey(companyID: companyID, key: key)
        XCTAssertNotNil(k)
        XCTAssertEqual(k?.stored, "\(companyID):\(key)")
        XCTAssertEqual(PortalCompanyKey(stored: "\(companyID):\(key)"), k)
        XCTAssertNil(PortalCompanyKey(stored: ""))
        XCTAssertNil(PortalCompanyKey(stored: companyID))
        XCTAssertNil(PortalCompanyKey(stored: "\(companyID):\(key):x"))
        XCTAssertNil(PortalCompanyKey(companyID: "0123456789ABCDEF01234567", key: key))           // lowercase hex only
        XCTAssertNil(PortalCompanyKey(companyID: "abc", key: key))
        XCTAssertNil(PortalCompanyKey(companyID: companyID, key: String(key.dropLast())))
        XCTAssertNil(PortalCompanyKey(companyID: companyID, key: String(repeating: "+", count: 43)))
    }

    func testOwnServerWinsThenTheBuiltInServerWithTheBusinessKey() {
        let company = PortalCompanyKey(companyID: companyID, key: key)!
        // The owner's own server and token, typed in Settings: used even when a server is built in.
        let own = PortalHosting.connection(ownServerURL: " https://plow.example.com ", ownToken: "own-token", builtIn: builtIn, companyKey: company, mayRegister: true)
        XCTAssertEqual(own, .ownServer(baseURL: URL(string: "https://plow.example.com")!, token: "own-token"))
        XCTAssertEqual(own.credentials?.token, "own-token")
        XCTAssertFalse(own.isHosted)
        // An address of their own without a token: off, never quietly sent somewhere else.
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "https://plow.example.com", ownToken: "", builtIn: builtIn, companyKey: company, mayRegister: true), .off)
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "http://plow.example.com", ownToken: "t", builtIn: builtIn, companyKey: company, mayRegister: true), .off)
        // No server of their own: the built-in one with this business's key.
        let hosted = PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: builtIn, companyKey: company, mayRegister: false)
        XCTAssertEqual(hosted, .hosted(baseURL: builtIn.baseURL, company: company))
        XCTAssertEqual(hosted.credentials?.token, key)
        XCTAssertEqual(hosted.credentials?.baseURL, builtIn.baseURL)
        XCTAssertTrue(hosted.isHosted && hosted.isAvailable)
        // No key yet: register first, but only on a phone that may (not a crew phone).
        let needs = PortalHosting.connection(ownServerURL: "  ", ownToken: "leftover", builtIn: builtIn, companyKey: nil, mayRegister: true)
        XCTAssertEqual(needs, .hostedNeedsKey(builtIn))
        XCTAssertNil(needs.credentials)
        XCTAssertTrue(needs.isHosted && needs.isAvailable)
        XCTAssertEqual(PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: builtIn, companyKey: nil, mayRegister: false), .off)
        // Nothing built in and nothing typed: the tracker is off.
        let off = PortalHosting.connection(ownServerURL: "", ownToken: nil, builtIn: nil, companyKey: company, mayRegister: true)
        XCTAssertEqual(off, .off)
        XCTAssertFalse(off.isAvailable || off.isHosted)
        XCTAssertNil(off.credentials)
    }

    func testClientLinksUseTheTypedAddressElseTheBuiltInServer() {
        XCTAssertEqual(PortalHosting.clientPageBaseURL(typed: " https://track.ridgeplow.com ", ownServerURL: "", builtIn: builtIn), "https://track.ridgeplow.com")
        XCTAssertEqual(PortalHosting.clientPageBaseURL(typed: "", ownServerURL: "", builtIn: builtIn), "https://tracker.example.com")
        XCTAssertEqual(PortalHosting.clientPageBaseURL(typed: "", ownServerURL: "https://plow.example.com", builtIn: builtIn), "")   // own server: they set the address
        XCTAssertEqual(PortalHosting.clientPageBaseURL(typed: "", ownServerURL: "", builtIn: nil), "")
        // In tests nothing is built in, so AppData keeps using only what was typed.
        var d = AppData()
        XCTAssertEqual(d.clientPageBaseURL, "")
        d.broadcastSettings.portalBaseURL = " https://track.ridgeplow.com/ "
        XCTAssertEqual(d.clientPageBaseURL, "https://track.ridgeplow.com/")
    }

    func testRegistrationSendsOnlyTheAppTokenAndReadsTheKey() async throws {
        let http = HostingHTTP()
        http.body = Data(#"{"companyId":"\#(companyID)","key":"\#(key)"}"#.utf8)
        let company = try await PortalHosting.register(builtIn, client: http)
        XCTAssertEqual(company, PortalCompanyKey(companyID: companyID, key: key))
        let r = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.absoluteString, "https://tracker.example.com/v1/portal/companies")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer fake-app-token")
        XCTAssertEqual(r.httpBody, Data("{}".utf8))                                              // no business name or anything else
    }

    func testRegistrationFailuresThrow() {
        XCTAssertThrowsError(try PortalHosting.parseRegistration(data: Data(), status: 401)) { XCTAssertEqual($0 as? PortalError, .server(401)) }
        XCTAssertThrowsError(try PortalHosting.parseRegistration(data: Data(), status: 429)) { XCTAssertEqual($0 as? PortalError, .server(429)) }
        XCTAssertThrowsError(try PortalHosting.parseRegistration(data: Data("nope".utf8), status: 201)) { XCTAssertEqual($0 as? PortalError, .unreadable) }
        XCTAssertThrowsError(try PortalHosting.parseRegistration(data: Data(#"{"companyId":"x","key":"y"}"#.utf8), status: 201)) { XCTAssertEqual($0 as? PortalError, .unreadable) }
        XCTAssertNoThrow(try PortalHosting.parseRegistration(data: Data(#"{"companyId":"\#(companyID)","key":"\#(key)"}"#.utf8), status: 201))
    }

    func testDeleteBusinessAndBusinessKeyAsBearer() async throws {
        let http = HostingHTTP()
        http.status = 200
        let company = PortalCompanyKey(companyID: companyID, key: key)!
        let creds = try XCTUnwrap(PortalConnection.hosted(baseURL: builtIn.baseURL, company: company).credentials)
        let client = PortalClient(baseURL: creds.baseURL, token: creds.token, client: http)
        try await client.deleteBusiness()
        let r = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(r.httpMethod, "DELETE")
        XCTAssertEqual(r.url?.absoluteString, "https://tracker.example.com/v1/portal/companies/me")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer \(key)")
    }

    func testWebsiteSnippetsNameTheBusinessOnTheSharedServer() {
        XCTAssertEqual(EmbedSnippets.script(portalBaseURL: "https://tracker.example.com", mode: .tips, companyID: companyID),
                       "<div data-ridgeline data-mode=\"tips\" data-company=\"\(companyID)\"></div>\n<script src=\"https://tracker.example.com/embed.js\" async></script>")
        XCTAssertEqual(EmbedSnippets.script(portalBaseURL: "https://tracker.example.com", companyID: companyID),
                       "<div data-ridgeline data-company=\"\(companyID)\"></div>\n<script src=\"https://tracker.example.com/embed.js\" async></script>")
        XCTAssertTrue(EmbedSnippets.iframe(portalBaseURL: "https://tracker.example.com", mode: .tips, companyID: companyID)?
            .contains("src=\"https://tracker.example.com/embed/tips?company=\(companyID)\"") == true)
        // Anything that is not a company id is left out, never pasted into the HTML.
        XCTAssertEqual(EmbedSnippets.script(portalBaseURL: "https://tracker.example.com", companyID: "\"><script>"),
                       EmbedSnippets.script(portalBaseURL: "https://tracker.example.com"))
        XCTAssertEqual(EmbedSnippets.iframe(portalBaseURL: "https://tracker.example.com", companyID: "x"),
                       EmbedSnippets.iframe(portalBaseURL: "https://tracker.example.com"))
    }
}
