import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

// Ridgeline Ops Pro, phase 1: property details, the edit log, route run records, the upload queue, the version 2 data
// file and the new team sync kinds.

/// An in-memory `records` table, like TeamSyncTests' fake, that can also stamp `updated_at` the way the server does.
private final class ProFakeServer: TeamSyncRemote, @unchecked Sendable {
    let businessID: UUID
    var rows: [String: SyncRow] = [:]
    var seq: Int64 = 0
    var pushes: [[SyncRow]] = []
    var serverTime = Date(timeIntervalSince1970: 1_800_000_500)

    init(_ businessID: UUID) { self.businessID = businessID }

    func push(_ rows: [SyncRow]) async throws -> [String] {
        pushes.append(rows)
        for row in rows {
            var wire = try JSONDecoder().decode(SyncRow.self, from: JSONEncoder().encode(row))
            // Append-only kinds keep their first copy (the 0004 trigger skips updates to them).
            if SyncKind(rawValue: row.kind)?.isAppendOnly == true, self.rows[wire.key] != nil { continue }
            seq += 1
            wire.seq = seq
            wire.updatedAt = serverTime
            self.rows[wire.key] = wire
        }
        return []
    }

    func pull(businessID: UUID, after cursor: Int64) async throws -> [SyncRow] {
        rows.values.filter { $0.businessID == businessID && ($0.seq ?? 0) > cursor }.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
    }

    func row(_ kind: SyncKind, _ id: UUID) -> SyncRow? { rows[TeamSync.key(kind, id)] }
}

final class ProFoundationTests: XCTestCase {
    private let biz = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let customer = Customer(name: "Acme Plaza", phone: "555-0100")
    private lazy var site: Site = {
        var s = Site(customerID: customer.id, address: "1 Main St", latitude: 45, longitude: -93, instructions: "Gate 4411")
        s.tags = ["Commercial"]
        s.services = [PropertyServiceItem(name: "Plow lot", price: Money(dollars: 85)), PropertyServiceItem(name: "Salt walks", price: Money(dollars: 30), notes: "Front only")]
        s.siteNotes = PropertySiteNotes(text: "Pile in the NE corner", items: [PropertySiteNoteItem(kind: .drain, label: "By the loading dock")])
        s.documents = [PropertyDocument(kind: .contract, filename: "c.pdf", title: "Contract 2026.pdf", addedAt: t0, sha256: String(repeating: "a", count: 64), byteSize: 1200),
                       PropertyDocument(kind: .siteMap, filename: "m.jpg", title: "Map.jpg", addedAt: t0 + 1, sha256: String(repeating: "b", count: 64), byteSize: 900)]
        return s
    }()
    private lazy var dana = TeamMember(name: "Dana", role: .crewMember, createdAt: t0)

    private func linked(role: String = "owner", member: UUID? = nil, permissions: Set<Permission> = [], level: Int = TeamSync.proFoundationLevel) -> AppData {
        var d = AppData()
        var s = TeamSyncState(businessID: biz, role: role, memberID: member)
        s.permissions = permissions.map(\.rawValue).sorted()
        s.serverLevel = level
        d.teamSync = s
        return d
    }

    private func ownerData(level: Int = TeamSync.proFoundationLevel) -> AppData {
        var d = linked(level: level)
        d.customers = [customer]
        d.sites = [site]
        d.team = [dana]
        d.invoices = [Invoice(number: "1001", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0 + 14 * 86_400,
                              lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 85))])]
        d.quotes = [Quote(number: "Q-1", customerID: customer.id, address: "1 Main St", season: "2026-27", terms: .seasonal(total: Money(dollars: 1400)), createdAt: t0)]
        d.storms = [StormEvent(name: "Jan 3", start: t0, forecastInches: 4)]
        d.stormRuns = [StormRun(stormID: d.storms[0].id, stormName: "Jan 3", startedAt: t0, expectedInches: 4, siteIDs: [site.id], jobIDs: [])]
        d.routeRunRecords = [RouteRunRecord(id: UUID(), day: "2027-01-03", driverIDs: [dana.id], driverNames: ["Dana"], startedAt: t0, updatedAt: t0)]
        d.appendAudit([AuditEntry(at: t0, actorName: "Owner", entityKind: .invoice, entityID: d.invoices[0].id, entityLabel: "Invoice 1001",
                                  action: .changed, field: "dueDate", oldValue: "a", newValue: "b")])
        return d
    }

    // MARK: property details

    func testEmptyPropertyDetailsAreLeftOutSoOldSitesKeepTheirJSON() throws {
        let plain = Site(customerID: customer.id, address: "9 Oak", latitude: 1, longitude: 2)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: TeamSync.makeEncoder().encode(plain)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["id", "customerID", "address", "latitude", "longitude", "priority", "triggerInches", "instructions"])
        // With details, everything round-trips.
        let back = try FileStore.decoder.decode(Site.self, from: FileStore.encoder.encode(site))
        XCTAssertEqual(back, site)
    }

    func testUnknownKindsFromANewerAppDoNotLoseTheSite() throws {
        let raw = #"{"id":"\#(UUID().uuidString)","customerID":"\#(customer.id.uuidString)","address":"x","priority":3,"triggerInches":2,"instructions":"","siteNotes":{"text":"t","items":[{"id":"\#(UUID().uuidString)","kind":"newThing","label":"L"}]},"documents":[{"id":"\#(UUID().uuidString)","kind":"newDoc","filename":"f.pdf","title":"F","addedAt":"2027-01-01T00:00:00Z","sha256":"x","byteSize":1}]}"#
        let s = try FileStore.decoder.decode(Site.self, from: Data(raw.utf8))
        XCTAssertEqual(s.siteNotes.items.first?.kind, .other)
        XCTAssertEqual(s.documents.first?.kind, .siteMap)
    }

    func testTagsServicesNotesAndDocumentsEditing() throws {
        var d = AppData()
        d.customers = [customer]
        d.sites = [Site(customerID: customer.id, address: "1 Main St")]
        let id = d.sites[0].id
        try d.setSiteTags(siteID: id, tags: ["  Commercial ", "commercial", "Priority   lot", ""])
        XCTAssertEqual(d.sites[0].tags, ["Commercial", "Priority lot"])
        XCTAssertEqual(PropertyTags.parse("a, b ,a"), ["a", "b"])
        XCTAssertEqual(PropertyTags.normalize((1...20).map { "t\($0)" }).count, PropertyTags.maxTags)

        let plow = PropertyServiceItem(name: " Plow ", price: Money(dollars: 50))
        let salt = PropertyServiceItem(name: "Salt", price: Money(cents: -5))
        try d.setSiteServices(siteID: id, services: [plow, salt, PropertyServiceItem(name: "  ")])
        XCTAssertEqual(d.sites[0].services.map(\.name), ["Plow", "Salt"])
        XCTAssertNil(d.sites[0].services[1].price)                    // negative price cleared
        try d.moveSiteService(siteID: id, serviceID: salt.id, to: 0)
        XCTAssertEqual(d.sites[0].services.map(\.name), ["Salt", "Plow"])

        try d.setSiteNotes(siteID: id, notes: PropertySiteNotes(text: "  piles NE  ", items: [PropertySiteNoteItem(kind: .walkway, label: "front", latitude: 99, longitude: 0)]))
        XCTAssertEqual(d.sites[0].siteNotes.text, "piles NE")
        XCTAssertNil(d.sites[0].siteNotes.items[0].latitude)          // impossible position dropped
        XCTAssertEqual(d.sites[0].siteNotes.items[0].text, "Walkway: front")

        let doc = PropertyDocument(kind: .insuranceCertificate, filename: "i.pdf", title: "COI", addedAt: t0, sha256: "x", byteSize: 1)
        try d.addSiteDocument(siteID: id, document: doc)
        try d.addSiteDocument(siteID: id, document: doc)               // same id: once
        XCTAssertEqual(d.sites[0].documents.count, 1)
        try d.removeSiteDocument(siteID: id, documentID: doc.id)
        XCTAssertTrue(d.sites[0].documents.isEmpty)
        XCTAssertThrowsError(try d.setSiteTags(siteID: UUID(), tags: []))
    }

    func testPricesAndContractsSplitFromTheCrewReadableSite() {
        let pub = site.publicCopy
        XCTAssertTrue(pub.services.allSatisfy { $0.price == nil })
        XCTAssertEqual(pub.documents.map(\.kind), [.siteMap])
        XCTAssertEqual(pub.tags, site.tags)
        XCTAssertEqual(pub.siteNotes, site.siteNotes)
        let priv = site.privateDetails
        XCTAssertEqual(priv.prices.count, 2)
        XCTAssertEqual(priv.documents.map(\.kind), [.contract])
        XCTAssertEqual(site.mergingPrivate(into: pub), site)
    }

    func testDocumentStorageKeepsTheHashAndCapsTheSize() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("docs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PropertyDocumentStorage(directory: dir)
        let bytes = Data("%PDF-1.4 hello".utf8)
        let doc = try store.save(bytes, title: "Insurance 2026.PDF", kind: .insuranceCertificate, addedAt: t0)
        XCTAssertEqual(doc.fileExtension, "pdf")
        XCTAssertEqual(doc.sha256, TeamSync.hexDigest(bytes))
        XCTAssertEqual(doc.byteSize, bytes.count)
        XCTAssertEqual(try store.data(for: doc), bytes)
        try Data("swapped".utf8).write(to: store.url(for: doc))
        XCTAssertThrowsError(try store.data(for: doc)) { XCTAssertEqual($0 as? PropertyDocumentError, .hashMismatch) }
        XCTAssertThrowsError(try store.save(Data(), title: "x", kind: .siteMap, addedAt: t0))
        XCTAssertThrowsError(try store.save(Data(count: PropertyDetailsLimits.maxDocumentBytes + 1), title: "x", kind: .siteMap, addedAt: t0))
    }

    // MARK: data file version 2

    static let v1Fixture = #"""
{"activity":{"feed":[]},"adHocStops":[],"autoCheckInMarksDone":false,"broadcastLog":[],"broadcastSettings":{"portalBaseURL":"","quietHours":{"endHour":6,"startHour":21}},"clientBlasts":{"history":[],"tokens":[]},"companyName":"Ridge Snow","contracts":[{"id":"33333333-3333-3333-3333-333333333333","season":"2026-27","siteID":"22222222-2222-2222-2222-222222222222","terms":{"perPush":{"counting":"perStorm","rate":{"cents":5500}}}}],"crews":[],"customers":[{"consentSource":"","email":"acme@example.com","emailConsent":false,"id":"11111111-1111-1111-1111-111111111111","isLead":false,"name":"Acme Plaza","notes":"","phone":"555-0100","portalLastName":"","smsConsent":false,"taxExempt":false}],"deletedTimeEntries":[],"dismissedHints":[],"expenses":[],"invoices":[{"customerID":"11111111-1111-1111-1111-111111111111","dueDate":"2027-01-06T04:26:40Z","id":"44444444-4444-4444-4444-444444444444","isVoid":false,"issueDate":"2026-12-23T04:26:40Z","lateFeeApplied":false,"lines":[{"amount":{"cents":5500},"description":"Plow, Jan 3 storm","id":"55555555-5555-5555-5555-555555555555","isLateFee":false,"stormID":"Jan 3","taxable":true}],"notes":"","number":"1001","payments":[{"amount":{"cents":2000},"date":"2026-12-24T04:26:40Z","id":"66666666-6666-6666-6666-666666666666","method":"check","note":""}],"sentAt":"2026-12-23T04:26:40Z","siteID":"22222222-2222-2222-2222-222222222222","taxStamped":false}],"jobs":[],"laborCostPerHour":{"cents":0},"lateFeePolicy":{"flatFee":{"cents":0},"graceDays":14,"monthlyPercent":0},"logins":[],"notificationSettings":{"clientNotes":true,"clientRequests":true,"clientReviews":true,"clientTips":true,"freezeWarning":true,"morningOutlook":false,"morningOutlookMinutes":300,"overdueInvoices":true,"quietEndMinutes":360,"quietHoursOn":false,"quietStartMinutes":1320,"snowOverTriggers":true,"tomorrowsJobs":true,"weatherAlerts":true},"portalLinks":[],"portalLookupSalt":"","profile":{"accentColor":"blue","clientTypes":["residential"],"crewCount":1,"defaultSnowBilling":"perPush","defaultTriggerInches":2,"invoiceAutomation":"draft","netDays":14,"paymentInstructions":"","portalShowsAmounts":true,"services":["snowPlowing"],"skippedSteps":[],"stormMessagesOn":true},"quotes":[{"address":"1 Main St","createdAt":"2026-12-23T04:26:40Z","customerID":"11111111-1111-1111-1111-111111111111","id":"77777777-7777-7777-7777-777777777777","notes":"","number":"Q-1","season":"2026-27","terms":{"seasonal":{"total":{"cents":140000}}},"validUntil":"2027-01-22T04:26:40Z"}],"reminderLog":[],"routeOrders":[],"routeSettings":{"defaultServiceMinutes":20,"finishAddress":"","finishKind":"returnToStart","startAddress":"","startKind":"yard","startMinutes":420},"routes":[],"routingProvider":"appleMaps","routingServerURL":"","saltCostPerPound":{"cents":0},"savedRoutes":[],"schemaVersion":1,"seasonLinkLog":[],"serviceRequests":[],"sites":[{"address":"1 Main St","customerID":"11111111-1111-1111-1111-111111111111","id":"22222222-2222-2222-2222-222222222222","instructions":"Gate 4411","latitude":45,"lawnAreaSqFt":5400,"longitude":-93,"priority":1,"triggerInches":2}],"stormRuns":[],"storms":[{"actualInches":5,"forecastInches":4,"id":"88888888-8888-8888-8888-888888888888","name":"Jan 3","start":"2026-12-23T04:26:40Z"}],"subscription":{},"team":[],"teamSync":{"accessSent":{},"businessID":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","businessName":"Ridge Snow","cloudLogins":{},"cursor":0,"disabled":false,"fingerprints":{},"kindsVersion":1,"login":"owner@example.com","permissions":[],"role":"owner","routeTombstones":{},"routesSynced":{},"tombstones":{}},"timeEntries":[],"tutorialsSeen":[],"visitLog":{"entries":[{"hash":"2a8883afda9e4d9a028075d0acc0e4e81f1ad3330737c95ea8d5b96825bf389d","previousHash":"0000000000000000000000000000000000000000000000000000000000000000","record":{"arrival":"2026-12-23T04:26:40Z","crewMemberName":"Owner","departure":"2026-12-23T04:56:40Z","geofence":"unknown","id":"99999999-9999-9999-9999-999999999999","note":"","photos":[],"saltPounds":0,"siteID":"22222222-2222-2222-2222-222222222222","snowDepthInches":5,"status":{"completed":{}},"stormID":"Jan 3","weatherNote":""}}]}}
"""#

    func testVersionOneFileLoadsMigratesAndRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("v1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileStore(url: dir.appendingPathComponent("data.json"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(Self.v1Fixture.utf8).write(to: store.url)

        let loaded = try store.load()
        XCTAssertEqual(loaded.schemaVersion, 2)
        XCTAssertEqual(loaded.companyName, "Ridge Snow")
        XCTAssertEqual(loaded.customers.map(\.name), ["Acme Plaza"])
        let s = try XCTUnwrap(loaded.sites.first)
        XCTAssertEqual(s.instructions, "Gate 4411")
        XCTAssertEqual(s.lawnAreaSqFt, 5400)
        XCTAssertEqual(s.tags, [])
        XCTAssertEqual(s.services, [])
        XCTAssertTrue(s.siteNotes.isEmpty)
        XCTAssertEqual(s.documents, [])
        XCTAssertEqual(loaded.invoices.first?.number, "1001")
        XCTAssertEqual(loaded.invoices.first?.payments.count, 1)
        XCTAssertEqual(loaded.quotes.first?.number, "Q-1")
        XCTAssertEqual(loaded.storms.first?.actualInches, 5)
        XCTAssertTrue(loaded.visitLog.verify())
        XCTAssertEqual(loaded.visitLog.entries.count, 1)
        XCTAssertEqual(loaded.teamSync?.login, "owner@example.com")
        XCTAssertEqual(loaded.teamSync?.serverLevel, 0)
        XCTAssertTrue(loaded.auditLog.isEmpty)
        XCTAssertTrue(loaded.routeRunRecords.isEmpty)
        XCTAssertTrue(loaded.uploadQueue.items.isEmpty)
        // An old site's sync JSON is exactly what it was, so nothing is pushed again just because of the upgrade.
        let fixture = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(Self.v1Fixture.utf8)) as? [String: Any])
        let oldSite = try XCTUnwrap((fixture["sites"] as? [[String: Any]])?.first)
        let newSite = try XCTUnwrap(try JSONSerialization.jsonObject(with: TeamSync.makeEncoder().encode(s)) as? [String: Any])
        XCTAssertEqual(Set(newSite.keys), Set(oldSite.keys))

        // Save and load again: identical.
        try store.save(loaded)
        let again = try store.load()
        XCTAssertEqual(again, loaded)
        XCTAssertEqual(SchemaMigrations.version(of: try Data(contentsOf: store.url)), 2)
    }

    func testTheVersionTwoStepFillsOnlyMissingFields() throws {
        let file = Data(#"{"schemaVersion":1,"sites":[{"id":"x","tags":["Keep"]},{"id":"y"}]}"#.utf8)
        let out = try XCTUnwrap(try JSONSerialization.jsonObject(with: SchemaMigrations.migrate(file)) as? [String: Any])
        let sites = try XCTUnwrap(out["sites"] as? [[String: Any]])
        XCTAssertEqual(sites[0]["tags"] as? [String], ["Keep"])
        XCTAssertEqual(sites[1]["tags"] as? [String], [])
        XCTAssertNotNil(sites[1]["siteNotes"] as? [String: Any])
        XCTAssertNotNil(out["auditLog"] as? [Any])
        XCTAssertEqual(out["schemaVersion"] as? Int, 2)
        // A backup made by version 1 restores through the same step.
        XCTAssertEqual(try DataExport.restore(from: Data(Self.v1Fixture.utf8)).data.schemaVersion, 2)
    }

    // MARK: edit log

    private let owner = AuditActor(memberID: nil, name: "Owner")

    func testChangesBecomeEntriesWithFieldOldAndNew() {
        var before = AppData()
        before.customers = [customer]
        before.sites = [site]
        before.invoices = [Invoice(number: "1001", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0 + 86_400,
                                   lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 85))])]
        var after = before
        after.customers[0].phone = "555-0199"
        after.invoices[0].notes = "Gate was locked"
        let entries = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0, reason: "Client called")
        XCTAssertEqual(entries.count, 2)
        let phone = entries.first { $0.entityKind == .customer }
        XCTAssertEqual(phone?.field, "phone")
        XCTAssertEqual(phone?.oldValue, "555-0100")
        XCTAssertEqual(phone?.newValue, "555-0199")
        XCTAssertEqual(phone?.reason, "Client called")
        XCTAssertEqual(phone?.actorName, "Owner")
        XCTAssertEqual(phone?.summary, "Phone: 555-0100 -> 555-0199")
        XCTAssertEqual(entries.first { $0.entityKind == .invoice }?.entityLabel, "Invoice 1001")
        // Nothing changed: nothing logged.
        XCTAssertTrue(AuditTrail.changes(from: AuditSnapshot(after), to: AuditSnapshot(after), actor: owner, at: t0).isEmpty)
    }

    func testInvoiceTotalsCreateAndDeleteAreLogged() throws {
        var before = AppData()
        let inv = Invoice(number: "7", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0,
                          lines: [InvoiceLineItem(description: "Plow", amount: Money(dollars: 50))])
        var after = before
        after.invoices = [inv]
        let made = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0)
        XCTAssertEqual(made.map(\.action), [.created])
        before = after
        try after.invoices[0].addLine(InvoiceLineItem(description: "Salt", amount: Money(dollars: 20)))
        let changed = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0)
        XCTAssertEqual(changed.first { $0.field == "total" }?.newValue, Money(dollars: 70).formatted)
        XCTAssertEqual(changed.first { $0.field == "lines" }?.newValue, "2 items")
        before = after
        after.invoices = []
        let gone = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0)
        XCTAssertEqual(gone.map(\.action), [.deleted])
        XCTAssertEqual(gone.first?.oldValue, "Invoice 7")
    }

    func testPriceChangesGoUnderSitePrivateNeverInTheSiteEntry() throws {
        var before = AppData()
        before.sites = [site]
        var after = before
        after.sites[0].services[0].price = Money(dollars: 95)
        after.sites[0].tags = ["Commercial", "Priority"]
        let entries = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0)
        let priced = try XCTUnwrap(entries.first { $0.entityKind == .sitePrivate })
        XCTAssertEqual(priced.field, "prices")
        XCTAssertTrue(priced.newValue.contains(Money(dollars: 95).formatted))
        let siteEntries = entries.filter { $0.entityKind == .site }
        XCTAssertEqual(siteEntries.map(\.field), ["tags"])
        XCTAssertEqual(siteEntries.first?.newValue, "Commercial, Priority")
        for e in siteEntries { XCTAssertFalse(e.newValue.contains("$") || e.oldValue.contains("$")) }
    }

    func testBulkImportIsOneLineAndStormsAreLogged() {
        let before = AppData()
        var after = before
        after.customers = (0..<40).map { Customer(name: "C\($0)") }
        after.storms = [StormEvent(name: "Jan 3", start: t0, forecastInches: 4)]
        let entries = AuditTrail.changes(from: AuditSnapshot(before), to: AuditSnapshot(after), actor: owner, at: t0)
        XCTAssertEqual(entries.filter { $0.entityKind == .customer }.count, 1)
        XCTAssertEqual(entries.first { $0.entityKind == .customer }?.field, "bulk")
        var more = after
        more.storms[0].actualInches = 6
        let storm = AuditTrail.changes(from: AuditSnapshot(after), to: AuditSnapshot(more), actor: owner, at: t0)
        XCTAssertEqual(storm.map(\.field), ["actualInches"])
        XCTAssertEqual(storm.first?.newValue, "6")
    }

    func testCorrectionsAreNewEntriesNeverOverwrites() throws {
        var d = AppData()
        let original = AuditEntry(at: t0, actorName: "Dana", entityKind: .storm, entityID: UUID(), entityLabel: "Jan 3", action: .changed,
                                  field: "actualInches", oldValue: "4", newValue: "60")
        d.appendAudit([original])
        var tampered = original
        tampered.newValue = "6"
        d.appendAudit([tampered])                                     // same id: ignored, the log is append-only
        XCTAssertEqual(d.auditLog, [original])
        let fix = try d.correctAuditEntry(original.id, newValue: "6", reason: "Typo", actor: owner, at: t0 + 60)
        XCTAssertEqual(d.auditLog.count, 2)
        XCTAssertEqual(d.auditLog[0], original)
        XCTAssertEqual(fix.corrects, original.id)
        XCTAssertEqual(fix.action, .correction)
        XCTAssertEqual(fix.oldValue, "60")
        XCTAssertEqual(d.auditHistory(.storm, id: original.entityID).map(\.id), [original.id, fix.id])
        XCTAssertThrowsError(try d.correctAuditEntry(UUID(), newValue: "", reason: "", actor: owner, at: t0))
    }

    func testActorIsTheSignedInPerson() {
        var d = AppData()
        XCTAssertEqual(AuditActor.current(d).name, "Owner")
        d.team = [dana]
        d.session = AppSession(role: .employee, memberID: dana.id, startedAt: t0)
        XCTAssertEqual(AuditActor.current(d), AuditActor(memberID: dana.id, name: "Dana"))
    }

    // MARK: route run records

    private func makeRun() -> RouteRun {
        let a = RouteRun.Stop(id: UUID(), siteID: site.id, title: "Acme", address: "1 Main", coordinate: Coordinate(latitude: 45, longitude: -93))
        let b = RouteRun.Stop(id: UUID(), title: "Oak", address: "2 Oak", coordinate: Coordinate(latitude: 45.01, longitude: -93))
        let c = RouteRun.Stop(id: UUID(), title: "Elm", address: "3 Elm", coordinate: Coordinate(latitude: 45.02, longitude: -93))
        var r = RouteRun(date: t0, stops: [a, b, c], now: t0)
        r.savedRouteID = UUID()
        r.savedRouteName = "Crew 1"
        r.arrive(a.id, at: t0 + 600)
        r.complete(a.id, at: t0 + 1200, visitID: UUID())
        r.skip(b.id, reason: "Car in drive", at: t0 + 1800)
        r.addDistance(4200)
        return r
    }

    func testRecordIsBuiltFromTheRun() {
        let r = makeRun()
        let crumbs = (0..<10).map { RouteBreadcrumb(at: t0 + Double($0) * 30, latitude: 45 + Double($0) * 0.001, longitude: -93) }
        let rec = RouteRunRecord.build(from: r, drivers: [RouteRunDriver(memberID: dana.id, name: "Dana")], breadcrumbs: crumbs, now: t0 + 1900)
        XCTAssertEqual(rec.id, r.id)
        XCTAssertEqual(rec.routeID, r.savedRouteID)
        XCTAssertEqual(rec.routeName, "Crew 1")
        XCTAssertEqual(rec.driverIDs, [dana.id])
        XCTAssertEqual(rec.stops.map(\.state), [.done, .skipped, .pending])
        XCTAssertEqual(rec.stops[0].secondsOnSite, 600)
        XCTAssertEqual(rec.stops[1].skipReason, "Car in drive")
        XCTAssertNotNil(rec.stops[0].visitID)
        XCTAssertTrue(rec.isOngoing)
        XCTAssertEqual(rec.meters, 4200)
        XCTAssertEqual(rec.trail.count, 10)                           // ~111 m apart: all kept

        // Later: a second driver and more points are merged, never lost.
        var r2 = r
        r2.end(at: t0 + 3600, skipRemaining: true)
        let more = [RouteBreadcrumb(at: t0 + 3000, latitude: 45.05, longitude: -93)]
        let rec2 = RouteRunRecord.build(from: r2, drivers: [RouteRunDriver(memberID: nil, name: "Owner")], breadcrumbs: more, previous: rec, now: t0 + 3600)
        XCTAssertEqual(rec2.driverIDs, [dana.id])
        XCTAssertEqual(rec2.driverNames, ["Dana", "Owner"])
        XCTAssertEqual(rec2.trail.count, 11)
        XCTAssertFalse(rec2.isOngoing)
        XCTAssertEqual(rec2.stops.last?.skipReason, "Not reached")
    }

    func testBreadcrumbsAreDownsampledAndCompact() throws {
        // A point every second, creeping 1 m at a time for 10 minutes: kept every 25 m or every 2 minutes.
        let slow = (0..<600).map { RouteBreadcrumb(at: t0 + Double($0), latitude: 45 + Double($0) * 0.000009, longitude: -93) }
        let kept = RouteBreadcrumbs.downsample(slow)
        XCTAssertLessThan(kept.count, 40)
        XCTAssertEqual(kept.first?.at, t0)
        XCTAssertEqual(kept.last?.at, t0 + 599)
        for (a, b) in zip(kept, kept.dropFirst()) {
            XCTAssertTrue(Geo.distanceMeters(a.coordinate, b.coordinate) >= 24 || b.at.timeIntervalSince(a.at) >= 120 || b == kept.last)
        }
        // Bad fixes are dropped; duplicates in the same second too.
        let bad = [RouteBreadcrumb(at: t0, latitude: .nan, longitude: 1), RouteBreadcrumb(at: t0, latitude: 0, longitude: 0),
                   RouteBreadcrumb(at: t0, latitude: 45, longitude: -93), RouteBreadcrumb(at: t0, latitude: 46, longitude: -93)]
        XCTAssertEqual(RouteBreadcrumbs.downsample(bad).count, 1)
        // Long trails are thinned to the cap, keeping both ends.
        let long = (0..<5000).map { RouteBreadcrumb(at: t0 + Double($0) * 10, latitude: 45 + Double($0) * 0.001, longitude: -93) }
        let thin = RouteBreadcrumbs.downsample(long)
        XCTAssertEqual(thin.count, RouteBreadcrumbs.maxPoints)
        XCTAssertEqual(thin.first?.at, long.first?.at)
        XCTAssertEqual(thin.last?.at, long.last?.at)
        // Stored as [time, lat, lon] rounded to ~1 m.
        let one = RouteBreadcrumb(at: Date(timeIntervalSince1970: 1_800_000_000.4), latitude: 45.1234567, longitude: -93.7654321).rounded
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(one), as: UTF8.self), "[1800000000,45.12346,-93.76543]")
        XCTAssertEqual(try JSONDecoder().decode(RouteBreadcrumb.self, from: JSONEncoder().encode(one)), one)
        XCTAssertTrue(RouteBreadcrumbs.accepts(accuracyMeters: 10))
        XCTAssertFalse(RouteBreadcrumbs.accepts(accuracyMeters: 200))
        XCTAssertFalse(RouteBreadcrumbs.accepts(accuracyMeters: -1))
    }

    // MARK: upload queue

    private func item(_ name: String, kind: MediaUploadKind = .photo) -> MediaUploadItem {
        MediaUploadItem(kind: kind, localFilename: name, sha256: String(repeating: "c", count: 64), contentType: "image/jpeg",
                        remotePath: "\(biz.uuidString.lowercased())/\(name)", addedAt: t0)
    }

    func testQueueRetriesWithBackoffThenGivesUp() {
        var q = MediaUploadQueue()
        let a = item("a.jpg")
        XCTAssertTrue(q.enqueue(a))
        XCTAssertFalse(q.enqueue(item("a.jpg")))                      // same remote path: once
        XCTAssertEqual(q.due(now: t0).map(\.id), [a.id])
        q.markStarted(a.id, now: t0)
        XCTAssertTrue(q.due(now: t0).isEmpty)                         // uploading: not handed out twice
        q.finish(a.id, outcome: .failed("offline"), now: t0)
        XCTAssertEqual(q.items[0].state, .pending)
        XCTAssertEqual(q.items[0].nextAttemptAt, t0 + 30)
        XCTAssertTrue(q.due(now: t0 + 29).isEmpty)
        XCTAssertEqual(q.due(now: t0 + 30).count, 1)
        XCTAssertEqual((1...9).map { MediaUploadQueue.backoff(afterAttempts: $0) }, [30, 60, 120, 240, 480, 960, 1920, 3600, 3600])
        var now = t0
        for _ in 2...MediaUploadQueue.maxAttempts {
            now += 3600
            q.markStarted(a.id, now: now)
            q.finish(a.id, outcome: .failed("offline"), now: now)
        }
        XCTAssertEqual(q.items[0].state, .failed)
        XCTAssertEqual(q.failedCount, 1)
        XCTAssertTrue(q.statusText.contains("failed"))
        q.retryFailed(now: now)
        XCTAssertEqual(q.items[0].attempts, 0)
        XCTAssertEqual(q.due(now: now).count, 1)
        q.markStarted(a.id, now: now)
        q.finish(a.id, outcome: .alreadyThere, now: now)
        XCTAssertEqual(q.items[0].state, .done)
        XCTAssertEqual(q.statusText, "All files uploaded")
    }

    func testRejectedStopsAndInterruptedUploadsComeBack() {
        var q = MediaUploadQueue()
        let a = item("a.jpg"), b = item("b.jpg")
        q.enqueue(a); q.enqueue(b)
        q.markStarted(a.id, now: t0)
        q.finish(a.id, outcome: .rejected("too large"), now: t0)
        XCTAssertEqual(q.items[0].state, .failed)
        q.markStarted(b.id, now: t0)                                 // the app is closed mid-upload
        q.recoverInterrupted(now: t0 + 60)
        XCTAssertEqual(q.items[1].state, .uploading)                 // still might be running
        q.recoverInterrupted(now: t0 + 700)
        XCTAssertEqual(q.items[1].state, .pending)
        XCTAssertEqual(MediaUploadQueue.sizeProblem(bytes: 11 * 1024 * 1024, kind: .photo), "The file is larger than 10 MB.")
        XCTAssertNil(MediaUploadQueue.sizeProblem(bytes: 11 * 1024 * 1024, kind: .document))
        XCTAssertNotNil(MediaUploadQueue.sizeProblem(bytes: 0, kind: .document))
    }

    func testNothingIsQueuedUnlessSyncAndStorageAreSetUp() {
        var d = AppData()
        d.sites = [site]
        let photo = PhotoRef(kind: .before, filename: "p.jpg", capturedAt: t0, sha256: String(repeating: "d", count: 64))
        d.visitLog.append(VisitRecord(siteID: site.id, crewMemberName: "Owner", stormID: "S", arrival: t0, photos: [photo]))
        XCTAssertEqual(MediaUploads.enqueueNew(&d, now: t0), 0)       // no team sync: photos stay on the phone
        d.teamSync = TeamSyncState(businessID: biz)
        XCTAssertEqual(MediaUploads.enqueueNew(&d, now: t0), 0)       // server without migration 0004
        d.teamSync?.serverLevel = TeamSync.proFoundationLevel
        XCTAssertEqual(MediaUploads.enqueueNew(&d, now: t0), 3)       // the photo, the contract and the site map
        XCTAssertEqual(MediaUploads.enqueueNew(&d, now: t0), 0)       // already queued
        let b = biz.uuidString.lowercased(), s = site.id.uuidString.lowercased()
        XCTAssertEqual(Set(d.uploadQueue.items.map(\.remotePath)),
                       ["\(b)/\(s)/\(String(repeating: "d", count: 64)).jpg",
                        "\(b)/\(s)/contract/\(String(repeating: "a", count: 64)).pdf",
                        "\(b)/\(s)/siteMap/\(String(repeating: "b", count: 64)).jpg"])
        XCTAssertEqual(Set(d.uploadQueue.items.map(\.bucket)), ["photos", "documents"])

        // A crew member only uploads visit photos.
        var crew = d
        crew.uploadQueue = MediaUploadQueue()
        crew.teamSync?.role = "crewMember"
        crew.teamSync?.permissions = [Permission.logVisits.rawValue]
        XCTAssertEqual(MediaUploads.enqueueNew(&crew, now: t0), 1)
        XCTAssertEqual(crew.uploadQueue.items.map(\.kind), [.photo])
    }

    func testStorageAnswersAreSortedIntoRetryOrStop() {
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 200, data: Data()), .uploaded)
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 409, data: Data()), .alreadyThere)
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 400, data: Data(#"{"statusCode":"409","error":"Duplicate","message":"The resource already exists"}"#.utf8)), .alreadyThere)
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 413, data: Data()), .rejected("The file is too large to upload."))
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 400, data: Data(#"{"error":"Unauthorized","message":"new row violates row-level security policy"}"#.utf8)),
                       .rejected("Your login is not allowed to upload this file."))
        XCTAssertEqual(TeamCloud.uploadOutcome(status: 503, data: Data()), .failed("Team storage is busy. It will try again."))
    }

    // MARK: team sync of the new kinds

    func testNewKindsWaitForTheServerMigration() async throws {
        let server = ProFakeServer(biz)
        var owner = ownerData(level: 0)
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        XCTAssertEqual(Set(server.rows.values.map(\.kind)), ["customer", "site", "member"])
        XCTAssertNil(owner.teamSync?.lastError)                       // waiting is not an error
        // Even before 0004, the site row never carries prices or the contract.
        let siteRow = try XCTUnwrap(server.row(.site, site.id))
        guard case .array(let services)? = siteRow.data["services"], case .array(let docs)? = siteRow.data["documents"] else { return XCTFail("no details") }
        XCTAssertEqual(services.count, 2)
        XCTAssertTrue(services.allSatisfy { $0["price"] == nil })
        XCTAssertEqual(docs.map { $0["kind"] }, [.string("siteMap")])

        owner.teamSync?.serverLevel = TeamSync.proFoundationLevel
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        XCTAssertEqual(Set(server.rows.values.map(\.kind)),
                       ["customer", "site", "member", "invoice", "quote", "storm", "stormRun", "routeRun", "auditEntry", "sitePrivate"])
        XCTAssertEqual(server.row(.routeRun, owner.routeRunRecords[0].id)?.assignees, [dana.id])
        XCTAssertEqual(server.row(.invoice, owner.invoices[0].id)?.customerID, customer.id)
        XCTAssertEqual(server.row(.auditEntry, owner.auditLog[0].id)?.data["entityKind"], .string("invoice"))
    }

    func testOfficeGetsEverythingCrewNeverGetsPricing() async throws {
        let server = ProFakeServer(biz)
        var owner = ownerData()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)

        var other = linked()
        try await TeamSync.syncOnce(&other, remote: server, now: t0)
        XCTAssertEqual(other.sites, owner.sites)                      // prices and the contract came back through sitePrivate
        XCTAssertEqual(other.invoices, owner.invoices)
        XCTAssertEqual(other.quotes, owner.quotes)
        XCTAssertEqual(other.storms, owner.storms)
        XCTAssertEqual(other.stormRuns, owner.stormRuns)
        XCTAssertEqual(other.routeRunRecords, owner.routeRunRecords)
        XCTAssertEqual(other.auditLog.map(\.id), owner.auditLog.map(\.id))

        // The fake server sends every row; the phone still refuses what this login may not hold.
        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock, .viewClients])
        let report = try await TeamSync.syncOnce(&crew, remote: server, now: t0)
        XCTAssertTrue(crew.invoices.isEmpty)
        XCTAssertTrue(crew.quotes.isEmpty)
        XCTAssertTrue(crew.auditLog.isEmpty)                          // the entry is about an invoice
        XCTAssertEqual(crew.sites.first?.services.compactMap(\.price), [])
        XCTAssertEqual(crew.sites.first?.documents.map(\.kind), [.siteMap])
        XCTAssertEqual(crew.storms.count, 1)
        XCTAssertEqual(crew.routeRunRecords.count, 1)
        XCTAssertGreaterThanOrEqual(report.apply.skipped, 4)
        XCTAssertTrue(TeamSync.outgoing(crew).rows.isEmpty)           // nothing echoed back
    }

    func testCrewPushesTheirOwnRouteRunButNoPricing() {
        var crew = linked(role: "crewMember", member: dana.id, permissions: [.logVisits, .useTimeClock])
        crew.routeRunRecords = [RouteRunRecord(id: UUID(), day: "d", driverIDs: [dana.id], startedAt: t0, updatedAt: t0),
                                RouteRunRecord(id: UUID(), day: "d", driverIDs: [UUID()], startedAt: t0, updatedAt: t0)]
        crew.invoices = [Invoice(number: "9", customerID: customer.id, siteID: site.id, issueDate: t0, dueDate: t0)]
        crew.appendAudit([AuditEntry(at: t0, actorName: "Dana", entityKind: .invoice, entityID: UUID(), entityLabel: "Invoice 9", action: .created, field: "record")])
        let out = TeamSync.outgoing(crew)
        XCTAssertEqual(out.rows.map(\.kind), ["routeRun"])
        XCTAssertEqual(out.notAllowed, 3)
    }

    func testUnpushedLocalEditWinsAndRemoteEditOtherwiseApplies() async throws {
        let server = ProFakeServer(biz)
        var owner = ownerData()
        var office = linked()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&office, remote: server, now: t0)

        // Office changes the invoice notes and the storm's snowfall, and pushes.
        office.invoices[0].notes = "From the office"
        office.storms[0].actualInches = 7
        try await TeamSync.syncOnce(&office, remote: server, now: t0)

        // The owner changed the same invoice and has not pushed yet: the owner's edit is kept; the storm is applied.
        owner.invoices[0].notes = "From the owner"
        let rows = try await server.pull(businessID: biz, after: owner.teamSync?.cursor ?? 0)
        let result = TeamSync.apply(rows, to: &owner)
        XCTAssertEqual(result.keptLocal, 1)
        XCTAssertEqual(owner.invoices[0].notes, "From the owner")
        XCTAssertEqual(owner.storms[0].actualInches, 7)

        // Next round: the owner's edit is pushed and wins everywhere (last write wins).
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&office, remote: server, now: t0)
        XCTAssertEqual(office.invoices[0].notes, "From the owner")

        // Deletes travel for ordinary kinds.
        owner.quotes.removeAll()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        try await TeamSync.syncOnce(&office, remote: server, now: t0)
        XCTAssertTrue(office.quotes.isEmpty)
    }

    func testAuditEntriesAreAppendOnlyAcrossPhones() async throws {
        let server = ProFakeServer(biz)
        var owner = ownerData()
        try await TeamSync.syncOnce(&owner, remote: server, now: t0)
        let entry = owner.auditLog[0]
        // The owner's own entry gets the server's time when its row comes back.
        XCTAssertEqual(owner.auditLog[0].serverAt, server.serverTime)
        XCTAssertEqual(owner.auditLog[0].at, entry.at)

        var office = linked()
        try await TeamSync.syncOnce(&office, remote: server, now: t0)
        XCTAssertEqual(office.auditLog.first?.serverAt, server.serverTime)

        // Someone rewrites the entry's row and another marks it deleted: phones keep what they have.
        var forged = try XCTUnwrap(server.row(.auditEntry, entry.id))
        forged.data = .object(["id": .string(entry.id.uuidString), "at": .string("2027-01-01T00:00:00Z"), "actorName": .string("Mallory"),
                               "entityKind": .string("invoice"), "entityID": .string(entry.entityID.uuidString), "entityLabel": .string("x"),
                               "action": .string("changed"), "field": .string("total"), "oldValue": .string(""), "newValue": .string("$0"), "reason": .string("")])
        server.seq += 1; forged.seq = server.seq
        server.rows[forged.key] = forged
        var tomb = forged
        server.seq += 1; tomb.seq = server.seq; tomb.deleted = true
        _ = TeamSync.apply([forged, tomb], to: &office)
        XCTAssertEqual(office.auditLog.count, 1)
        XCTAssertEqual(office.auditLog[0].actorName, "Owner")

        // Locally the log is never pushed again or deleted, even if the list loses the entry.
        office.auditLog.removeAll()
        let out = TeamSync.outgoing(office)
        XCTAssertFalse(out.rows.contains { $0.kind == "auditEntry" })
    }

    func testServerTimesAreRead() throws {
        XCTAssertEqual(TeamSync.parseServerTime("2026-12-07T19:30:54.123456+00:00"), Date(timeIntervalSince1970: 1_796_671_854.123))
        XCTAssertEqual(TeamSync.parseServerTime("2026-12-07T19:30:54Z"), Date(timeIntervalSince1970: 1_796_671_854))
        XCTAssertEqual(TeamSync.parseServerTime("2026-12-07 19:30:54.5+00"), Date(timeIntervalSince1970: 1_796_671_854.5))
        XCTAssertNil(TeamSync.parseServerTime("yesterday"))
        let raw = #"{"business_id":"\#(biz.uuidString)","kind":"auditEntry","id":"\#(UUID().uuidString)","data":{},"updated_at":"2026-12-07T19:30:54.1+00:00","seq":3}"#
        XCTAssertEqual(try JSONDecoder().decode(SyncRow.self, from: Data(raw.utf8)).updatedAt, Date(timeIntervalSince1970: 1_796_671_854.1))
        // updated_at is never sent: the server sets it.
        var row = try JSONDecoder().decode(SyncRow.self, from: Data(raw.utf8))
        row.updatedAt = Date()
        let sent = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        XCTAssertNil(sent["updated_at"])
    }

    func testOlderSyncStateReadsAsLevelZeroAndKindsStartOver() throws {
        let raw = #"{"businessID":"\#(biz.uuidString)","cursor":42,"kindsVersion":1}"#
        let s = try JSONDecoder().decode(TeamSyncState.self, from: Data(raw.utf8))
        XCTAssertEqual(s.serverLevel, 0)
        XCTAssertEqual(TeamSync.cursor(for: s), 0)                   // pulls everything once, to pick up the new kinds
    }
}
