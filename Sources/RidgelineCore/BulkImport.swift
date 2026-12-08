import Foundation

// CSV import of clients and properties (Ridgeline Ops Pro, phase 8).
//
// A spreadsheet row is one property. Rows with the same client (same email, phone or name) become one client with several
// properties. Columns are matched by name: common exports from other field-service and accounting apps use different
// headers for the same thing ("Customer", "Display Name", "Service Street 1", "Billing ZIP"), so each field has a list of
// header spellings it answers to. The owner can change any match before importing.
//
// Nothing is saved until the owner taps Import. Then the import is recorded as a batch, so the whole import can be undone:
// every client and property it added goes again, except ones that have visits, invoices or quotes since (records).
// Nobody is ever imported as having agreed to messages.

/// A field the import can fill.
public enum BulkImportField: String, CaseIterable, Codable, Sendable {
    case clientName, company, firstName, lastName, email, phone
    case address, address2, city, state, zip
    case instructions, notes, tags, services, perPush, seasonal, trigger, priority

    public var title: String {
        switch self {
        case .clientName: return "Client name"
        case .company: return "Company"
        case .firstName: return "First name"
        case .lastName: return "Last name"
        case .email: return "Email"
        case .phone: return "Phone"
        case .address: return "Street address"
        case .address2: return "Address line 2"
        case .city: return "City"
        case .state: return "State"
        case .zip: return "ZIP"
        case .instructions: return "Gate code and instructions"
        case .notes: return "Client notes"
        case .tags: return "Tags"
        case .services: return "Services (with prices)"
        case .perPush: return "Price per push"
        case .seasonal: return "Season price"
        case .trigger: return "Trigger depth (in)"
        case .priority: return "Priority (1-5)"
        }
    }

    /// Header spellings this field answers to, most specific first. Headers are compared lowercased with everything but
    /// letters and digits removed ("Service Street 1" is "servicestreet1"). Service and property addresses come before
    /// shipping and billing ones, because the crew goes to the service address.
    public var aliases: [String] {
        switch self {
        case .clientName:
            return ["clientname", "customername", "displayname", "customerdisplayname", "fullname", "name", "client", "customer",
                    "contactname", "contact", "accountname", "account"]
        case .company: return ["companyname", "company", "businessname", "business", "organization", "organisation"]
        case .firstName: return ["firstname", "first", "givenname", "contactfirstname", "primarycontactfirstname"]
        case .lastName: return ["lastname", "last", "surname", "familyname", "contactlastname", "primarycontactlastname"]
        case .email: return ["email", "emailaddress", "emails", "email1", "mainemail", "primaryemail", "primaryemailaddress", "contactemail"]
        case .phone:
            return ["phone", "phonenumber", "mainphone", "primaryphone", "mobile", "mobilephone", "cell", "cellphone", "telephone",
                    "phone1", "homephone", "workphone", "contactphone"]
        case .address:
            return ["serviceaddress", "propertyaddress", "siteaddress", "jobaddress", "locationaddress", "serviceaddressline1",
                    "servicestreet", "servicestreet1", "propertystreet", "propertystreet1", "propertyaddressline1", "sitestreet",
                    "address", "streetaddress", "street", "address1", "addressline1", "street1",
                    "shippingaddress", "shippingaddressline1", "shippingstreet", "shippingstreet1", "shiptostreet1",
                    "billingaddress", "billingaddressline1", "billingstreet", "billingstreet1", "billaddressline1", "billaddress",
                    "property", "site", "location"]
        case .address2:
            return ["serviceaddressline2", "servicestreet2", "propertystreet2", "propertyaddressline2", "address2", "addressline2", "street2",
                    "shippingaddressline2", "shippingstreet2", "billingaddressline2", "billingstreet2", "billaddressline2", "unit", "suite", "apt"]
        case .city:
            return ["servicecity", "propertycity", "sitecity", "city", "town", "shippingcity", "shippingaddresscity",
                    "billingcity", "billingaddresscity", "billaddresscity"]
        case .state:
            return ["servicestate", "propertystate", "propertyprovince", "sitestate", "state", "province", "stateprovince", "region",
                    "shippingstate", "shippingaddressstate", "billingstate", "billingprovince", "billingaddressstate", "billaddressstate"]
        case .zip:
            return ["servicezip", "servicepostalcode", "propertyzip", "propertypostalcode", "sitezip", "zip", "zipcode", "postalcode", "postcode",
                    "shippingzip", "shippingpostalcode", "shippingaddresspostalcode", "billingzip", "billingzipcode", "billingpostalcode",
                    "billingaddresspostalcode", "billaddresspostalcode"]
        case .instructions:
            return ["instructions", "gatecode", "accessnotes", "accessinstructions", "specialinstructions", "sitenotes", "propertynotes",
                    "servicenotes", "crewnotes", "jobnotes"]
        case .notes: return ["notes", "note", "clientnotes", "customernotes", "comments", "comment", "memo"]
        case .tags: return ["tags", "tag", "labels", "label", "propertytype", "clienttype", "customertype", "category", "type"]
        case .services:
            return ["services", "service", "serviceslist", "servicetypes", "servicetype", "productsservices", "productservice",
                    "products", "lineitems", "workitems", "items"]
        case .perPush:
            return ["priceperpush", "perpush", "pushprice", "pushrate", "pricepervisit", "pervisit", "visitprice", "plowprice",
                    "plowrate", "perplow", "rate", "price"]
        case .seasonal:
            return ["seasonprice", "seasonalprice", "seasonal", "seasonalrate", "seasontotal", "seasonaltotal", "seasoncontract",
                    "contractamount", "contractprice", "flatrate"]
        case .trigger: return ["triggerdepth", "triggerinches", "triggerin", "trigger", "depthtrigger", "plowtrigger"]
        case .priority: return ["priority", "prioritylevel"]
        }
    }
}

/// A file read into rows: the header and the data rows, as text.
public struct BulkImportTable: Equatable, Sendable {
    public var header: [String]
    public var rows: [[String]]
    public init(header: [String], rows: [[String]]) {
        self.header = header
        self.rows = rows
    }

    /// The first non-empty value in a column, to show next to the column's name.
    public func sample(column: Int) -> String {
        for r in rows where column < r.count {
            let v = r[column].trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty { return String(v.prefix(60)) }
        }
        return ""
    }
}

/// Which column fills which field. A field with no column is left empty.
public struct BulkImportMapping: Equatable, Sendable {
    public var columns: [BulkImportField: Int]
    public init(columns: [BulkImportField: Int] = [:]) { self.columns = columns }

    public subscript(field: BulkImportField) -> Int? {
        get { columns[field] }
        set { columns[field] = newValue }
    }

    /// A name and an address are needed for a row to become a property.
    public var hasName: Bool { columns[.clientName] != nil || columns[.company] != nil || columns[.firstName] != nil || columns[.lastName] != nil }
    public var hasAddress: Bool { columns[.address] != nil }
    public var isUsable: Bool { hasName && hasAddress }

    /// What is missing, in words, or nil when the mapping can be used.
    public var problem: String? {
        if !hasName && !hasAddress { return "Pick the columns with the client's name and the street address." }
        if !hasName { return "Pick the column with the client's name (or first and last name, or company)." }
        if !hasAddress { return "Pick the column with the street address." }
        return nil
    }
}

/// What is wrong with a row. Errors and duplicates leave the row out; warnings keep it.
public struct BulkImportIssue: Equatable, Sendable {
    public enum Level: String, Sendable { case error, duplicate, warning }
    public var row: Int
    public var level: Level
    public var message: String
    public init(row: Int, level: Level, message: String) {
        self.row = row
        self.level = level
        self.message = message
    }
    /// "Row 12: Missing a street address".
    public var text: String { "Row \(row): \(message)" }
}

/// One property to add.
public struct BulkImportProperty: Equatable, Sendable {
    public var row: Int
    public var address: String
    public var instructions: String
    public var tags: [String]
    public var services: [PropertyServiceItem]
    public var perPush: Money?
    public var seasonal: Money?
    public var trigger: Double?
    public var priority: Int?
}

/// One client in the file: new, or an existing client the properties are added to.
public struct BulkImportClient: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var email: String
    public var phone: String
    public var notes: String
    /// Set when the client is already in the app: the properties are added to them and their details are left alone.
    public var existingID: UUID?
    public var properties: [BulkImportProperty]
}

/// What an import would do, shown before anything is saved.
public struct BulkImportPlan: Equatable, Sendable {
    public var clients: [BulkImportClient]
    public var issues: [BulkImportIssue]
    public var dataRows: Int

    public var newClients: Int { clients.filter { $0.existingID == nil }.count }
    public var existingClients: Int { clients.filter { $0.existingID != nil }.count }
    public var properties: Int { clients.reduce(0) { $0 + $1.properties.count } }
    public var errors: [BulkImportIssue] { issues.filter { $0.level == .error } }
    public var duplicates: [BulkImportIssue] { issues.filter { $0.level == .duplicate } }
    public var warnings: [BulkImportIssue] { issues.filter { $0.level == .warning } }
    /// Rows that will not be imported (errors and duplicates).
    public var skippedRows: Int { Set(issues.filter { $0.level != .warning }.map(\.row)).count }
    /// Properties with no services from the file, which get the default services when some are chosen.
    public var propertiesWithoutServices: Int { clients.reduce(0) { $0 + $1.properties.filter { $0.services.isEmpty }.count } }
    public var propertiesWithoutPrice: Int { clients.reduce(0) { $0 + $1.properties.filter { $0.perPush == nil && $0.seasonal == nil }.count } }
    public var isEmpty: Bool { properties == 0 }
}

/// Choices made on the check screen that apply to the whole import.
public struct BulkImportOptions: Equatable, Sendable {
    /// Services (with prices) given to every property that has none in the file.
    public var defaultServices: [PropertyServiceItem]
    /// The per-push price for properties with no price in the file. Nil: no contract for them.
    public var defaultPerPush: Money?
    /// The trigger depth for properties with none in the file. Nil: the business's default.
    public var defaultTrigger: Double?

    public init(defaultServices: [PropertyServiceItem] = [], defaultPerPush: Money? = nil, defaultTrigger: Double? = nil) {
        self.defaultServices = defaultServices
        self.defaultPerPush = defaultPerPush
        self.defaultTrigger = defaultTrigger
    }
}

/// A finished import, kept so it can be undone as a whole.
public struct BulkImportBatch: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var at: Date
    public var fileName: String
    public var by: String
    /// Clients this import made (existing clients it added properties to are not listed).
    public var customerIDs: [UUID]
    /// Every property it added, also those added to existing clients.
    public var siteIDs: [UUID]
    public var contractIDs: [UUID]
    public var undoneAt: Date?
    /// After an undo: how many were kept because they have records now.
    public var keptOnUndo: Int?

    public init(id: UUID = UUID(), at: Date, fileName: String, by: String, customerIDs: [UUID], siteIDs: [UUID], contractIDs: [UUID]) {
        self.id = id
        self.at = at
        self.fileName = fileName
        self.by = by
        self.customerIDs = customerIDs
        self.siteIDs = siteIDs
        self.contractIDs = contractIDs
    }

    public var isUndone: Bool { undoneAt != nil }
    /// "12 clients, 15 properties".
    public var summary: String {
        "\(customerIDs.count) new client\(customerIDs.count == 1 ? "" : "s"), \(siteIDs.count) propert\(siteIDs.count == 1 ? "y" : "ies")"
    }
}

/// What an undo did.
public struct BulkImportUndoResult: Equatable, Sendable {
    public var removedClients: Int
    public var removedProperties: Int
    /// Properties and clients left in place, with the reason ("18 Elm St: has visits").
    public var kept: [String]

    public var message: String {
        var s = "Removed \(removedClients) client\(removedClients == 1 ? "" : "s") and \(removedProperties) propert\(removedProperties == 1 ? "y" : "ies")."
        if !kept.isEmpty { s += " Kept \(kept.count) with records since the import: \(kept.prefix(3).joined(separator: "; "))\(kept.count > 3 ? "; ..." : "")." }
        return s
    }
}

public enum BulkImport {
    public static let maxRows = 5000
    public static let maxServicesPerProperty = PropertyDetailsLimits.maxServices
    public static let batchesKept = 20

    // MARK: reading the file

    /// Reads CSV text: quoted fields with commas, quotes and line breaks inside, a byte-order mark, and files that use
    /// semicolons or tabs between fields (picked from the header row).
    public static func table(from text: String) -> BulkImportTable? {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let rows = parse(body, separator: separator(for: body))
        guard let header = rows.first else { return nil }
        let cleanHeader = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let data = rows.dropFirst().filter { r in r.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        return BulkImportTable(header: cleanHeader, rows: Array(data))
    }

    /// The separator the first line uses most, outside quotes: comma, semicolon or tab.
    static func separator(for text: String) -> Character {
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var inQuotes = false
        for c in text {
            if c == "\"" { inQuotes.toggle(); continue }
            if inQuotes { continue }
            if c == "\n" || c == "\r" || c == "\r\n" { break }
            if counts[c] != nil { counts[c, default: 0] += 1 }
        }
        let best = counts.max { a, b in a.value != b.value ? a.value < b.value : a.key != "," }
        return (best?.value ?? 0) > 0 ? best!.key : ","
    }

    static func parse(_ text: String, separator: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        func endField() { row.append(field); field = "" }
        func endRow() { endField(); if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }; row = [] }
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                inQuotes = true
            } else if c == separator {
                endField()
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                endRow()
            } else { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    // MARK: matching columns

    /// "Service Street 1" -> "servicestreet1".
    public static func headerKey(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
    }

    /// The columns matched by name. Each column fills at most one field; fields are matched in the order of
    /// `BulkImportField.allCases`, and for each field the most specific spelling wins.
    public static func suggestMapping(header: [String]) -> BulkImportMapping {
        let keys = header.map(headerKey)
        var used = Set<Int>()
        var m = BulkImportMapping()
        for field in BulkImportField.allCases {
            for alias in field.aliases {
                if let i = keys.indices.first(where: { !used.contains($0) && keys[$0] == alias }) {
                    m[field] = i
                    used.insert(i)
                    break
                }
            }
        }
        // A file with a "Name" column that turned out to be the company, and no person name: use it as the client name.
        if m[.clientName] == nil, m[.firstName] == nil, m[.lastName] == nil, let c = m[.company] { m[.clientName] = c; m[.company] = nil }
        return m
    }

    // MARK: cleaning values

    static func clean(_ s: String, _ max: Int) -> String {
        let flat = s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }
        return String(String(flat).split(whereSeparator: { $0 == " " }).joined(separator: " ").prefix(max))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// "$1,250.00", "1250", "65.5", "USD 40" -> cents. Nil for empty, negative or over a million.
    public static func money(_ raw: String) -> Money? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        s = String(s.filter { !"$,€£ ".contains($0) })
        if s.uppercased().hasPrefix("USD") || s.uppercased().hasPrefix("CAD") { s = String(s.dropFirst(3)) }
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), s.filter({ $0 == "." }).count <= 1 else { return nil }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int(parts[0].isEmpty ? "0" : String(parts[0])) else { return nil }
        var cents = 0
        if parts.count == 2 {
            let frac = String(parts[1].prefix(2))
            guard frac.count <= 2, parts[1].count <= 2 || parts[1].dropFirst(2).allSatisfy({ $0 == "0" }) else { return nil }
            cents = Int(frac.padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0
        }
        let total = whole * 100 + cents
        guard total <= 100_000_000 else { return nil }
        return Money(cents: total)
    }

    /// "Plow driveway: 65; Shovel walks $25 | Salt" -> three services, the first two priced. Items are split on ";", "|"
    /// or line breaks (on commas only when there is none of those, since a price may hold a comma).
    public static func services(_ raw: String) -> (items: [PropertyServiceItem], badPrices: [String]) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ([], []) }
        let hardSplit = text.contains(";") || text.contains("|") || text.contains("\n")
        let parts = text.split(whereSeparator: { hardSplit ? ($0 == ";" || $0 == "|" || $0.isNewline) : $0 == "," })
        var out: [PropertyServiceItem] = []
        var bad: [String] = []
        var seen = Set<String>()
        for p in parts {
            var item = p.trimmingCharacters(in: .whitespaces)
            if item.hasSuffix(")"), let open = item.lastIndex(of: "(") {      // "Plow (65)"
                let inside = String(item[item.index(after: open)..<item.index(before: item.endIndex)])
                if money(inside) != nil { item = String(item[..<open]) + " " + inside }
            }
            // The price is the run of digits, dots and commas at the end, after a separator.
            var priceText = ""
            var name = item
            if let range = item.range(of: #"[\s:=\-–@]+\$?\s*[0-9][0-9,]*(\.[0-9]+)?\s*$"#, options: .regularExpression) {
                priceText = String(item[range]).trimmingCharacters(in: CharacterSet(charactersIn: " :=-–@$\t"))
                name = String(item[..<range.lowerBound])
            } else if let range = item.range(of: #"\$\s*[0-9][0-9,]*(\.[0-9]+)?\s*$"#, options: .regularExpression) {
                priceText = String(item[range]).trimmingCharacters(in: CharacterSet(charactersIn: " $\t"))
                name = String(item[..<range.lowerBound])
            } else if let colon = item.firstIndex(where: { $0 == ":" || $0 == "=" || $0 == "$" }) {
                // "Plow: abc": something after the separator that is not a price.
                let rest = item[item.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                name = String(item[..<colon])
                if !rest.isEmpty { bad.append(item) }
            }
            name = clean(name, 80)
            guard !name.isEmpty, !name.allSatisfy({ $0.isNumber || $0 == "." || $0 == "$" }) else {
                if !item.isEmpty { bad.append(item) }
                continue
            }
            guard seen.insert(name.lowercased()).inserted else { continue }
            var price: Money? = nil
            if !priceText.isEmpty {
                price = money(priceText)
                if price == nil { bad.append(item) }
            }
            out.append(PropertyServiceItem(name: name, price: price))
            if out.count == maxServicesPerProperty { break }
        }
        return (out, bad)
    }

    /// Tags split on ";", "|" or ",", trimmed, without repeats, within the property limits.
    static func tags(_ raw: String) -> [String] {
        var out: [String] = []
        for t in raw.split(whereSeparator: { $0 == ";" || $0 == "|" || $0 == "," }) {
            let tag = clean(String(t), PropertyTags.maxLength)
            guard !tag.isEmpty, !out.contains(where: { $0.lowercased() == tag.lowercased() }) else { continue }
            out.append(tag)
            if out.count == PropertyTags.maxTags { break }
        }
        return out
    }

    /// The first working address in a cell that may hold several ("a@x.com, b@y.com").
    static func email(_ raw: String) -> (value: String, wasBad: Bool) {
        let candidates = raw.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " || $0.isNewline }).map(String.init)
        if let ok = candidates.first(where: { ContactValidation.isValidEmail($0) }) { return (String(ok.prefix(254)), false) }
        return ("", !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func phoneDigits(_ s: String) -> String {
        let d = s.filter { $0.isASCII && $0.isNumber }
        return d.count == 11 && d.hasPrefix("1") ? String(d.dropFirst()) : d
    }

    static func nameKey(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static let streetWords: [String: String] = [
        "street": "st", "avenue": "ave", "av": "ave", "road": "rd", "drive": "dr", "lane": "ln", "court": "ct", "boulevard": "blvd",
        "place": "pl", "terrace": "ter", "parkway": "pkwy", "highway": "hwy", "circle": "cir", "trail": "trl", "way": "way",
        "north": "n", "south": "s", "east": "e", "west": "w", "apartment": "apt", "suite": "ste", "unit": "unit",
    ]

    /// An address reduced for comparing: lowercase, no punctuation, common street words shortened ("Street" is "st").
    public static func addressKey(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { streetWords[String($0)] ?? String($0) }.joined(separator: " ")
    }

    /// The street part of an address (before the first comma), reduced the same way.
    static func streetKey(_ s: String) -> String {
        addressKey(String(s.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""))
    }

    /// "14 Elm Ave", "Apt 2", "Minneapolis", "MN", "55401" -> "14 Elm Ave, Apt 2, Minneapolis, MN 55401".
    static func oneLine(street: String, line2: String, city: String, state: String, zip: String) -> String {
        let stateZip = [state, zip].filter { !$0.isEmpty }.joined(separator: " ")
        var parts = [street, line2, city, stateZip].filter { !$0.isEmpty }
        // A street cell that already holds the city ("14 Elm Ave, Minneapolis, MN") is not given it twice.
        if !city.isEmpty, street.lowercased().contains(", \(city.lowercased())") { parts = [street, line2].filter { !$0.isEmpty } }
        return parts.joined(separator: ", ")
    }

    // MARK: the plan

    /// Works out what importing `table` with `mapping` would add to `existing`. Saves nothing.
    public static func plan(_ table: BulkImportTable, mapping: BulkImportMapping, existing: AppData) -> BulkImportPlan {
        var issues: [BulkImportIssue] = []
        guard mapping.isUsable else { return BulkImportPlan(clients: [], issues: [], dataRows: table.rows.count) }
        if table.rows.count > maxRows {
            return BulkImportPlan(clients: [], issues: [BulkImportIssue(row: 1, level: .error, message: "The file has more than \(maxRows) rows. Split it and import in parts.")],
                                  dataRows: table.rows.count)
        }

        // What is already in the app.
        var existingByEmail: [String: Customer] = [:], existingByPhone: [String: Customer] = [:], existingByName: [String: Customer] = [:]
        for c in existing.customers {
            let e = c.email.trimmingCharacters(in: .whitespaces).lowercased()
            if !e.isEmpty, existingByEmail[e] == nil { existingByEmail[e] = c }
            let p = phoneDigits(c.phone)
            if p.count >= 7, existingByPhone[p] == nil { existingByPhone[p] = c }
            let n = nameKey(c.name)
            if !n.isEmpty, existingByName[n] == nil { existingByName[n] = c }
        }
        let customerNames = Dictionary(existing.customers.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        var takenAddress: [String: String] = [:]          // full address key -> who has it
        var takenStreet: [String: (owner: String, customerID: UUID?, hasCity: Bool)] = [:]
        for s in existing.sites {
            let who = customerNames[s.customerID] ?? "another client"
            takenAddress[addressKey(s.address)] = who
            let street = streetKey(s.address)
            if !street.isEmpty, takenStreet[street] == nil { takenStreet[street] = (who, s.customerID, s.address.contains(",")) }
        }

        var clients: [BulkImportClient] = []
        var groupFor: [String: Int] = [:]               // "e:..", "p:..", "n:.." -> index in clients
        let defaultTriggerRange = 0.0...48.0

        for (offset, r) in table.rows.enumerated() {
            let rowNumber = offset + 2                   // the header is row 1, as a spreadsheet numbers it
            func cell(_ f: BulkImportField, _ max: Int = 200) -> String {
                guard let i = mapping[f], i < r.count else { return "" }
                return clean(r[i], max)
            }
            // Name: the client name column, else first + last, else the company.
            var name = cell(.clientName, 120)
            let person = [cell(.firstName, 60), cell(.lastName, 60)].filter { !$0.isEmpty }.joined(separator: " ")
            let company = cell(.company, 120)
            if name.isEmpty { name = person }
            if name.isEmpty { name = company }
            let street = cell(.address, 200)
            let address = oneLine(street: street, line2: cell(.address2, 60), city: cell(.city, 60), state: cell(.state, 30), zip: cell(.zip, 12))
            if name.isEmpty && street.isEmpty { issues.append(BulkImportIssue(row: rowNumber, level: .error, message: "Missing a name and a street address")); continue }
            if name.isEmpty { issues.append(BulkImportIssue(row: rowNumber, level: .error, message: "Missing the client's name")); continue }
            if street.isEmpty { issues.append(BulkImportIssue(row: rowNumber, level: .error, message: "Missing a street address for \(name)")); continue }

            let mail = email(mapping[.email].flatMap { $0 < r.count ? r[$0] : nil } ?? "")
            if mail.wasBad { issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "The email address does not look right, so it was left out")) }
            let phone = cell(.phone, 30)
            let digits = phoneDigits(phone)
            var notes = cell(.notes, 1000)
            if !company.isEmpty && company != name && !notes.lowercased().contains(company.lowercased()) {
                notes = notes.isEmpty ? "Company: \(company)" : "Company: \(company). \(notes)"
            }

            // The same client earlier in the file?
            let keys = [mail.value.isEmpty ? nil : "e:" + mail.value.lowercased(), digits.count >= 7 ? "p:" + digits : nil, "n:" + nameKey(name)].compactMap { $0 }
            var index = keys.lazy.compactMap { groupFor[$0] }.first
            if let i = index, keys.first == "e:" + mail.value.lowercased(), !mail.value.isEmpty, !clients[i].email.isEmpty,
               clients[i].email.lowercased() != mail.value.lowercased() {
                index = nil                              // same name, a different email: a different person
            }

            // Already a client in the app? Email first, then phone, then the name when the emails do not disagree.
            var match: Customer? = nil
            if index == nil {
                if !mail.value.isEmpty, let c = existingByEmail[mail.value.lowercased()] { match = c }
                else if digits.count >= 7, let c = existingByPhone[digits] { match = c }
                else if let c = existingByName[nameKey(name)] {
                    let theirs = c.email.trimmingCharacters(in: .whitespaces).lowercased()
                    if theirs.isEmpty || mail.value.isEmpty || theirs == mail.value.lowercased() { match = c }
                }
            }

            // Already a property in the app, or earlier in this file?
            let fullKey = addressKey(address), streetOnly = streetKey(address)
            let ownerID = index.flatMap { clients[$0].existingID } ?? match?.id
            if let who = takenAddress[fullKey] {
                issues.append(BulkImportIssue(row: rowNumber, level: .duplicate, message: "\(street) is already in your list (\(who))"))
                continue
            }
            if let t = takenStreet[streetOnly], !streetOnly.isEmpty, (t.customerID != nil && t.customerID == ownerID) || !t.hasCity || !address.contains(",") {
                issues.append(BulkImportIssue(row: rowNumber, level: .duplicate, message: "\(street) is already in your list (\(t.owner))"))
                continue
            }

            // The property's own details.
            let found = services(mapping[.services].flatMap { $0 < r.count ? r[$0] : nil } ?? "")
            if !found.badPrices.isEmpty { issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "Could not read the price in \"\(found.badPrices[0].prefix(40))\": that service has no price")) }
            func price(_ f: BulkImportField, _ label: String) -> Money? {
                let raw = cell(f, 30)
                guard !raw.isEmpty else { return nil }
                if let m = money(raw), m.cents > 0 { return m }
                if money(raw)?.cents == 0 { return nil }
                issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "Could not read the \(label) \"\(raw)\", so it was left out"))
                return nil
            }
            let perPush = price(.perPush, "price per push")
            let seasonal = price(.seasonal, "season price")
            if perPush != nil && seasonal != nil {
                issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "Has a season price and a price per push: the season price is used. Change it later with a quote"))
            }
            var trigger: Double? = nil
            let triggerText = cell(.trigger, 12).replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "in", with: "").trimmingCharacters(in: .whitespaces)
            if !triggerText.isEmpty {
                if let t = Double(triggerText), defaultTriggerRange.contains(t) { trigger = t }
                else { issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "Could not read the trigger depth \"\(triggerText)\": the default is used")) }
            }
            var priority: Int? = nil
            let priorityText = cell(.priority, 6)
            if !priorityText.isEmpty {
                if let p = Int(priorityText), (1...5).contains(p) { priority = p }
                else { issues.append(BulkImportIssue(row: rowNumber, level: .warning, message: "Priority \"\(priorityText)\" is not 1 to 5: 3 is used")) }
            }
            let property = BulkImportProperty(row: rowNumber, address: address, instructions: cell(.instructions, 1000), tags: tags(cell(.tags, 300)),
                                              services: found.items, perPush: seasonal == nil ? perPush : nil, seasonal: seasonal,
                                              trigger: trigger, priority: priority)
            takenAddress[fullKey] = name
            if !streetOnly.isEmpty, takenStreet[streetOnly] == nil { takenStreet[streetOnly] = (name, ownerID, address.contains(",")) }

            if let i = index {
                clients[i].properties.append(property)
                if clients[i].email.isEmpty && !mail.value.isEmpty { clients[i].email = mail.value }
                if clients[i].phone.isEmpty && !phone.isEmpty { clients[i].phone = phone }
                for k in keys where groupFor[k] == nil { groupFor[k] = i }
            } else {
                let client = BulkImportClient(id: keys.first ?? "row\(rowNumber)", name: match?.name ?? name, email: match?.email ?? mail.value,
                                              phone: match?.phone ?? phone, notes: notes, existingID: match?.id, properties: [property])
                clients.append(client)
                for k in keys where groupFor[k] == nil { groupFor[k] = clients.count - 1 }
            }
        }
        return BulkImportPlan(clients: clients, issues: issues.sorted { $0.row < $1.row }, dataRows: table.rows.count)
    }
}

extension AppData {
    /// Saves the plan: new clients, their properties (with services, tags, instructions) and a contract for each priced
    /// property. Returns the batch, also kept in `importBatches` for undo. Nobody is marked as having agreed to messages.
    @discardableResult
    public mutating func applyBulkImport(_ plan: BulkImportPlan, options: BulkImportOptions, fileName: String, by: String, now: Date) -> BulkImportBatch {
        let season = SeasonWelcome.season(for: now)
        var newCustomers: [UUID] = [], newSites: [UUID] = [], newContracts: [UUID] = []
        for client in plan.clients where !client.properties.isEmpty {
            let customerID: UUID
            if let id = client.existingID, customers.contains(where: { $0.id == id }) {
                customerID = id
            } else {
                let c = Customer(name: client.name, phone: client.phone, email: client.email, notes: client.notes)
                customers.append(c)
                newCustomers.append(c.id)
                customerID = c.id
            }
            for p in client.properties {
                var site = Site(customerID: customerID, address: p.address, priority: p.priority ?? 3,
                                triggerInches: p.trigger ?? options.defaultTrigger ?? profile.defaultTriggerInches, instructions: p.instructions)
                site.tags = p.tags
                site.services = p.services.isEmpty ? options.defaultServices.map { PropertyServiceItem(name: $0.name, price: $0.price, notes: $0.notes) } : p.services
                sites.append(site)
                newSites.append(site.id)
                let terms: ContractTerms?
                if let s = p.seasonal { terms = .seasonal(total: s) }
                else if let rate = p.perPush ?? options.defaultPerPush, rate.cents > 0 { terms = .perPush(rate: rate) }
                else { terms = nil }
                if let terms {
                    let contract = SnowContract(siteID: site.id, season: season, terms: terms)
                    contracts.append(contract)
                    newContracts.append(contract.id)
                }
            }
        }
        ensurePortalLinks(now: now)
        let batch = BulkImportBatch(at: now, fileName: String(fileName.prefix(120)), by: by, customerIDs: newCustomers, siteIDs: newSites, contractIDs: newContracts)
        importBatches.append(batch)
        if importBatches.count > BulkImport.batchesKept { importBatches.removeFirst(importBatches.count - BulkImport.batchesKept) }
        return batch
    }

    /// Why a property may not be removed by an undo, or nil.
    func importUndoBlocker(siteID: UUID) -> String? {
        if visitLog.entries.contains(where: { $0.record.siteID == siteID }) { return "has visits" }
        if invoices.contains(where: { $0.siteID == siteID }) { return "has invoices" }
        return nil
    }

    /// Takes a whole import out again. A property with visits, invoices or quotes since stays (they are records), and so
    /// does its client; everything else the import added goes, with the contracts, client page links and jobs made for it.
    @discardableResult
    public mutating func undoBulkImport(id: UUID, now: Date) -> BulkImportUndoResult? {
        guard let bi = importBatches.firstIndex(where: { $0.id == id }), importBatches[bi].undoneAt == nil else { return nil }
        let batch = importBatches[bi]
        var kept: [String] = []
        var removeSites = Set<UUID>()
        for siteID in batch.siteIDs {
            guard let site = sites.first(where: { $0.id == siteID }) else { continue }      // already deleted by hand
            if let why = importUndoBlocker(siteID: siteID) { kept.append("\(site.address): \(why)") } else { removeSites.insert(siteID) }
        }
        sites.removeAll { removeSites.contains($0.id) }
        contracts.removeAll { removeSites.contains($0.siteID) }
        portalLinks.removeAll { removeSites.contains($0.siteID) }
        serviceRequests.removeAll { removeSites.contains($0.siteID) }
        jobs.removeAll { $0.siteID.map(removeSites.contains) ?? false }
        var removedClients = 0
        for cid in batch.customerIDs {
            guard let c = customers.first(where: { $0.id == cid }) else { continue }
            let stillHasSites = sites.contains { $0.customerID == cid }
            let hasRecords = invoices.contains { $0.customerID == cid } || quotes.contains { $0.customerID == cid }
            if stillHasSites || hasRecords {
                if !stillHasSites { kept.append("\(c.name): has invoices or quotes") }
                continue
            }
            customers.removeAll { $0.id == cid }
            jobs.removeAll { $0.customerID == cid }
            removedClients += 1
        }
        pruneSavedRoutes()
        importBatches[bi].undoneAt = now
        importBatches[bi].keptOnUndo = kept.count
        return BulkImportUndoResult(removedClients: removedClients, removedProperties: removeSites.count, kept: kept)
    }
}
