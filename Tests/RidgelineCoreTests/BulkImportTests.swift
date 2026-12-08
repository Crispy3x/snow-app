import XCTest
@testable import RidgelineCore

final class BulkImportTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)   // Jan 2027

    private func plan(_ csv: String, _ data: AppData = AppData()) -> (BulkImportPlan, BulkImportTable, BulkImportMapping) {
        let table = BulkImport.table(from: csv)!
        let mapping = BulkImport.suggestMapping(header: table.header)
        return (BulkImport.plan(table, mapping: mapping, existing: data), table, mapping)
    }

    // MARK: reading

    func testReadsQuotesSemicolonsTabsAndByteOrderMark() {
        let t = BulkImport.table(from: "\u{FEFF}Name;Address\n\"Miller; Pat\";\"14 Elm Ave\"\n;\n")!
        XCTAssertEqual(t.header, ["Name", "Address"])
        XCTAssertEqual(t.rows, [["Miller; Pat", "14 Elm Ave"]])                         // the empty row is dropped
        let tab = BulkImport.table(from: "Name\tAddress\r\nPat\t\"14 Elm, Apt 2\"\r\n")!
        XCTAssertEqual(tab.rows, [["Pat", "14 Elm, Apt 2"]])
        let comma = BulkImport.table(from: "Name,Address,Notes\n\"Pat \"\"PJ\"\" Miller\",14 Elm,\"line one\nline two\"\n")!
        XCTAssertEqual(comma.rows.first?[0], "Pat \"PJ\" Miller")
        XCTAssertEqual(comma.rows.first?[2], "line one\nline two")
        XCTAssertNil(BulkImport.table(from: ""))
    }

    // MARK: matching columns

    func testHeadersFromCommonExportsAreMatched() {
        // An accounting-app style customer list.
        let qb = BulkImport.suggestMapping(header: ["Customer", "Company", "First Name", "Last Name", "Main Phone", "Email",
                                                     "Billing Address Line 1", "Billing City", "Billing State", "Billing ZIP",
                                                     "Shipping Address Line 1", "Shipping City", "Notes"])
        XCTAssertEqual(qb[.clientName], 0)
        XCTAssertEqual(qb[.company], 1)
        XCTAssertEqual(qb[.phone], 4)
        XCTAssertEqual(qb[.email], 5)
        XCTAssertEqual(qb[.address], 10, "the shipping (service) address beats the billing address")
        XCTAssertEqual(qb[.city], 11)
        XCTAssertEqual(qb[.state], 8)
        XCTAssertEqual(qb[.zip], 9)
        XCTAssertEqual(qb[.notes], 12)
        // A field-service style client export.
        let fs = BulkImport.suggestMapping(header: ["Display Name", "E-mails", "Phone Number", "Service Street 1", "Service Street 2", "Service City",
                                                     "Service State", "Service Zip", "Tags", "Billing Street 1"])
        XCTAssertEqual(fs[.clientName], 0)
        XCTAssertEqual(fs[.email], 1)
        XCTAssertEqual(fs[.phone], 2)
        XCTAssertEqual(fs[.address], 3)
        XCTAssertEqual(fs[.address2], 4)
        XCTAssertEqual(fs[.city], 5)
        XCTAssertEqual(fs[.tags], 8)
        // A snow-route style property list.
        let snow = BulkImport.suggestMapping(header: ["Customer Name", "Property Address", "Services", "Price Per Push", "Season Price", "Trigger", "Gate Code"])
        XCTAssertEqual(snow[.clientName], 0)
        XCTAssertEqual(snow[.address], 1)
        XCTAssertEqual(snow[.services], 2)
        XCTAssertEqual(snow[.perPush], 3)
        XCTAssertEqual(snow[.seasonal], 4)
        XCTAssertEqual(snow[.trigger], 5)
        XCTAssertEqual(snow[.instructions], 6)
        // Only a company column: it becomes the client name.
        let co = BulkImport.suggestMapping(header: ["Company Name", "Street"])
        XCTAssertEqual(co[.clientName], 0)
        XCTAssertNil(co[.company])
        XCTAssertTrue(co.isUsable)
        XCTAssertNotNil(BulkImport.suggestMapping(header: ["Foo", "Bar"]).problem)
        XCTAssertEqual(BulkImport.headerKey("Service Street #1 "), "servicestreet1")
    }

    // MARK: values

    func testMoneyAndServicesAreRead() {
        XCTAssertEqual(BulkImport.money("$1,250.00"), Money(cents: 125_000))
        XCTAssertEqual(BulkImport.money("65.5"), Money(cents: 6_550))
        XCTAssertEqual(BulkImport.money("USD 40"), Money(cents: 4_000))
        XCTAssertNil(BulkImport.money("-5"))
        XCTAssertNil(BulkImport.money("abc"))
        XCTAssertNil(BulkImport.money("12.345"))
        XCTAssertNil(BulkImport.money("99999999"))

        let s = BulkImport.services("Plow driveway: 65; Shovel walks $25 | Salt (20) ; Roof rake")
        XCTAssertEqual(s.items.map(\.name), ["Plow driveway", "Shovel walks", "Salt", "Roof rake"])
        XCTAssertEqual(s.items.map(\.price), [Money(dollars: 65), Money(dollars: 25), Money(dollars: 20), nil])
        XCTAssertTrue(s.badPrices.isEmpty)
        let commas = BulkImport.services("Plow, Salt 30, Shovel walks")        // no ; or |: split on commas
        XCTAssertEqual(commas.items.map(\.name), ["Plow", "Salt", "Shovel walks"])
        XCTAssertEqual(commas.items[1].price, Money(dollars: 30))
        let dup = BulkImport.services("Plow; plow; Salt")
        XCTAssertEqual(dup.items.map(\.name), ["Plow", "Salt"])
        XCTAssertEqual(BulkImport.services("  ").items, [])
    }

    func testAddressKeysIgnoreSpellingOfStreetWords() {
        XCTAssertEqual(BulkImport.addressKey("14 Elm Street, Minneapolis"), BulkImport.addressKey("14  elm st.  minneapolis"))
        XCTAssertEqual(BulkImport.addressKey("9 North Aspen Avenue"), "9 n aspen ave")
        XCTAssertEqual(BulkImport.oneLine(street: "14 Elm Ave", line2: "Apt 2", city: "Minneapolis", state: "MN", zip: "55401"),
                       "14 Elm Ave, Apt 2, Minneapolis, MN 55401")
        XCTAssertEqual(BulkImport.oneLine(street: "14 Elm Ave, Minneapolis, MN", line2: "", city: "Minneapolis", state: "MN", zip: ""),
                       "14 Elm Ave, Minneapolis, MN")
    }

    // MARK: the plan

    func testSeveralPropertiesPerClientRowErrorsAndWarnings() {
        let csv = """
        Customer Name,Email,Phone,Property Address,City,State,Zip,Services,Price Per Push,Season Price,Trigger,Priority,Tags
        Oak Ridge HOA,board@oakridge.org,555-201-0000,22 Oak Ridge Rd,Edina,MN,55424,Plow lot: 180; Salt: 90,180,,3,1,Commercial; HOA
        Oak Ridge HOA,,,24 Oak Ridge Rd,Edina,MN,55424,Plow lot: 120,120,,,2,Commercial
        Pat Miller,pat@example,555-111-2222,14 Elm Ave,Minneapolis,MN,55401,,45,900,2,9,
        ,,,77 Willow St,Minneapolis,MN,,,,,,,
        Ben Carter,,,,Minneapolis,MN,,,,,,,
        Ava Brooks,ava@example.com,,260 Summit Ave,St Paul,MN,,Plow: abc,cheap,,deep,,
        Oak Ridge HOA,board@oakridge.org,,22 Oak Ridge Road,Edina,MN,55424,,,,,,
        """
        let (p, _, mapping) = plan(csv)
        XCTAssertTrue(mapping.isUsable)
        XCTAssertEqual(p.dataRows, 7)
        XCTAssertEqual(p.newClients, 3)
        XCTAssertEqual(p.properties, 4)
        let hoa = p.clients.first { $0.name == "Oak Ridge HOA" }!
        XCTAssertEqual(hoa.properties.map(\.address), ["22 Oak Ridge Rd, Edina, MN 55424", "24 Oak Ridge Rd, Edina, MN 55424"])
        XCTAssertEqual(hoa.properties[0].services.map(\.price), [Money(dollars: 180), Money(dollars: 90)])
        XCTAssertEqual(hoa.properties[0].tags, ["Commercial", "HOA"])
        XCTAssertEqual(hoa.properties[0].trigger, 3)
        XCTAssertEqual(hoa.properties[0].priority, 1)
        XCTAssertEqual(hoa.properties[1].perPush, Money(dollars: 120))
        XCTAssertEqual(hoa.email, "board@oakridge.org")

        let pat = p.clients.first { $0.name == "Pat Miller" }!
        XCTAssertEqual(pat.email, "", "a bad email is dropped, the client kept")
        XCTAssertEqual(pat.properties[0].seasonal, Money(dollars: 900))
        XCTAssertNil(pat.properties[0].perPush, "the season price wins over the per-push price")
        XCTAssertNil(pat.properties[0].priority)

        let byRow = Dictionary(grouping: p.issues, by: \.row)
        XCTAssertEqual(byRow[4]?.map(\.level), [.warning, .warning, .warning])          // bad email, both prices, priority 9
        XCTAssertEqual(byRow[5]?.first?.level, .error)
        XCTAssertTrue(byRow[5]?.first?.message.contains("name") == true)
        XCTAssertEqual(byRow[6]?.first?.level, .error)
        XCTAssertTrue(byRow[6]?.first?.message.contains("street address") == true)
        XCTAssertEqual(byRow[7]?.count, 3)                                               // bad service price, bad per-push, bad trigger
        XCTAssertEqual(byRow[8]?.first?.level, .duplicate, "Road and Rd are the same street")
        XCTAssertEqual(p.skippedRows, 3)
        XCTAssertEqual(p.propertiesWithoutServices, 1)
    }

    func testExistingClientsAndPropertiesAreDetected() {
        var d = AppData()
        let pat = Customer(name: "Pat Miller", phone: "(555) 111-2222", email: "pat@example.com")
        let lake = Customer(name: "Lakeside Clinic")
        let other = Customer(name: "Sam Lee", email: "sam@old.com")
        d.customers = [pat, lake, other]
        d.sites = [Site(customerID: pat.id, address: "14 Elm Ave"), Site(customerID: lake.id, address: "100 Lake St, Minneapolis, MN")]
        let csv = """
        Name,Email,Phone,Address
        PAT MILLER,,1-555-111-2222,99 Oak St
        Patricia Miller,pat@example.com,,14 Elm Avenue
        Lakeside Clinic,,,100 Lake Street
        Lakeside Clinic,,,5 Clinic Way
        Sam Lee,sam@new.com,,1 New St
        """
        let (p, _, _) = plan(csv, d)
        let addedToPat = p.clients.filter { $0.existingID == pat.id }
        XCTAssertEqual(addedToPat.flatMap(\.properties).map(\.address), ["99 Oak St"], "matched by phone; 14 Elm is already Pat's")
        XCTAssertEqual(p.duplicates.map(\.row), [3, 4])
        XCTAssertEqual(p.clients.first { $0.existingID == lake.id }?.properties.map(\.address), ["5 Clinic Way"])
        let sam = p.clients.first { $0.name == "Sam Lee" }!
        XCTAssertNil(sam.existingID, "same name, a different email: a new client")
        XCTAssertEqual(p.newClients, 1)
        XCTAssertEqual(p.existingClients, 2)
    }

    func testTooManyRowsIsOneError() {
        let rows = (0...BulkImport.maxRows).map { "C\($0),\($0) Main St" }.joined(separator: "\n")
        let (p, _, _) = plan("Name,Address\n" + rows)
        XCTAssertTrue(p.isEmpty)
        XCTAssertEqual(p.errors.count, 1)
    }

    // MARK: apply and undo

    func testApplyAddsClientsPropertiesServicesAndContractsThenUndoKeepsRecords() {
        var d = AppData()
        d.profile.defaultTriggerInches = 2
        let existing = Customer(name: "Lakeside Clinic")
        d.customers = [existing]
        d.sites = [Site(customerID: existing.id, address: "100 Lake St")]
        let csv = """
        Name,Address,Services,Price Per Push,Season Price,Trigger
        Lakeside Clinic,5 Clinic Way,,,1500,
        Oak Ridge HOA,22 Oak Ridge Rd,Plow lot: 180,,,3
        Oak Ridge HOA,24 Oak Ridge Rd,,,,
        Pat Miller,14 Elm Ave,,,,
        """
        let (p, _, _) = plan(csv, d)
        let options = BulkImportOptions(defaultServices: [PropertyServiceItem(name: "Plow driveway", price: Money(dollars: 50))],
                                        defaultPerPush: Money(dollars: 45), defaultTrigger: nil)
        let batch = d.applyBulkImport(p, options: options, fileName: "clients.csv", by: "Jordan", now: now)
        XCTAssertEqual(batch.customerIDs.count, 2)
        XCTAssertEqual(batch.siteIDs.count, 4)
        XCTAssertEqual(d.customers.count, 3)
        XCTAssertEqual(d.sites.count, 5)
        XCTAssertEqual(d.importBatches.map(\.id), [batch.id])
        let clinicNew = d.sites.first { $0.address == "5 Clinic Way" }!
        XCTAssertEqual(clinicNew.customerID, existing.id)
        XCTAssertEqual(d.contracts.first { $0.siteID == clinicNew.id }?.terms, .seasonal(total: Money(dollars: 1500)))
        let oak22 = d.sites.first { $0.address == "22 Oak Ridge Rd" }!
        XCTAssertEqual(oak22.services.map(\.name), ["Plow lot"], "services from the file are kept")
        XCTAssertEqual(oak22.triggerInches, 3)
        let oak24 = d.sites.first { $0.address == "24 Oak Ridge Rd" }!
        XCTAssertEqual(oak24.services.map(\.name), ["Plow driveway"], "default services for a property with none")
        XCTAssertEqual(oak24.triggerInches, 2)
        XCTAssertEqual(d.contracts.first { $0.siteID == oak24.id }?.terms, .perPush(rate: Money(dollars: 45)))
        XCTAssertEqual(d.contracts.first { $0.siteID == oak24.id }?.season, "2026-27")
        XCTAssertEqual(batch.contractIDs.count, 4)
        XCTAssertTrue(d.customers.allSatisfy { !$0.emailConsent && !$0.smsConsent }, "nobody is imported as agreeing to messages")
        XCTAssertNotEqual(oak22.services.first?.id, nil)

        // Records since the import: a visit at 22 Oak Ridge, an invoice for Pat.
        d.visitLog.append(VisitRecord(siteID: oak22.id, crewMemberName: "Sam", stormID: "Jan 3", arrival: now))
        let pat = d.customers.first { $0.name == "Pat Miller" }!
        let patSite = d.sites.first { $0.customerID == pat.id }!
        d.invoices.append(Invoice(number: "1001", customerID: pat.id, siteID: patSite.id, issueDate: now, dueDate: now,
                                  lines: [InvoiceLineItem(description: "Push", amount: Money(dollars: 45))]))
        let result = d.undoBulkImport(id: batch.id, now: now.addingTimeInterval(60))!
        XCTAssertEqual(result.removedProperties, 2)                                        // 5 Clinic Way and 24 Oak Ridge
        XCTAssertEqual(result.removedClients, 0)                                           // both new clients still have a kept property
        XCTAssertEqual(result.kept.count, 2)
        XCTAssertTrue(result.message.contains("Kept 2"))
        XCTAssertNil(d.sites.first { $0.address == "5 Clinic Way" })
        XCTAssertNotNil(d.sites.first { $0.address == "22 Oak Ridge Rd" })
        XCTAssertNil(d.contracts.first { $0.siteID == oak24.id })
        XCTAssertNotNil(d.customers.first { $0.id == existing.id }, "an existing client is never removed")
        XCTAssertEqual(d.importBatches.first?.keptOnUndo, 2)
        XCTAssertNil(d.undoBulkImport(id: batch.id, now: now), "an import is undone once")
    }

    func testUndoRemovesAnUntouchedImportCompletely() {
        var d = AppData()
        let (p, _, _) = plan("Name,Address\nA,1 Main St\nA,2 Main St\nB,3 Main St\n")
        let batch = d.applyBulkImport(p, options: BulkImportOptions(), fileName: "a.csv", by: "Owner", now: now)
        XCTAssertTrue(d.contracts.isEmpty, "no price, no contract")
        XCTAssertEqual(batch.summary, "2 new clients, 3 properties")
        let r = d.undoBulkImport(id: batch.id, now: now)!
        XCTAssertEqual(r.removedClients, 2)
        XCTAssertEqual(r.removedProperties, 3)
        XCTAssertTrue(d.customers.isEmpty)
        XCTAssertTrue(d.sites.isEmpty)
        XCTAssertTrue(d.portalLinks.isEmpty)
        XCTAssertTrue(d.importBatches[0].isUndone)
    }

    func testBatchesSurviveSaveAndOldFilesLoad() throws {
        var d = AppData()
        let (p, _, _) = plan("Name,Address\nA,1 Main St\n")
        d.applyBulkImport(p, options: BulkImportOptions(), fileName: "a.csv", by: "Owner", now: now)
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        XCTAssertEqual(back.importBatches, d.importBatches)
        let old = try JSONDecoder().decode(AppData.self, from: Data("{}".utf8))
        XCTAssertTrue(old.importBatches.isEmpty)
        XCTAssertEqual(old.quickBooks, QBOSyncState())
    }
}
