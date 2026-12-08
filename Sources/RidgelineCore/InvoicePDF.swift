import Foundation

/// Makes an invoice as a PDF file with no outside libraries, so it works the same on every device and can be tested.
/// The pay link is printed and also made tappable, so the client can pay straight from the PDF.
public enum InvoicePDF {
    public struct Content: Equatable, Sendable {
        public var company: String
        public var number: String
        public var issueDate: String
        public var dueDate: String
        public var billToName: String
        public var billToAddress: String
        /// Description and amount, already formatted, for example ("Push, Nov 18", "$60.00").
        public var lines: [(description: String, amount: String)]
        public var total: String
        public var paid: String?
        public var balance: String
        public var howToPay: String
        public var payLink: String?
        public var portalURL: String?
        public var notes: String
        /// Subtotal, discount and tax rows printed above the total (see `InvoiceTotals.summaryRows`). Empty: none.
        public var summary: [(label: String, amount: String)] = []
        /// The business's tax number, printed under the header, for example "GST/HST no. 123456789 RT0001".
        public var taxID: String = ""

        public init(company: String, number: String, issueDate: String, dueDate: String, billToName: String, billToAddress: String,
                    lines: [(description: String, amount: String)], total: String, paid: String? = nil, balance: String,
                    howToPay: String = "", payLink: String? = nil, portalURL: String? = nil, notes: String = "",
                    summary: [(label: String, amount: String)] = [], taxID: String = "") {
            self.company = company; self.number = number; self.issueDate = issueDate; self.dueDate = dueDate
            self.billToName = billToName; self.billToAddress = billToAddress; self.lines = lines; self.total = total
            self.paid = paid; self.balance = balance; self.howToPay = howToPay; self.payLink = payLink
            self.portalURL = portalURL; self.notes = notes; self.summary = summary; self.taxID = taxID
        }

        public static func == (a: Content, b: Content) -> Bool {
            a.company == b.company && a.number == b.number && a.total == b.total && a.balance == b.balance && a.lines.count == b.lines.count
        }
    }

    // MARK: text helpers

    /// The PDF's standard fonts only know basic Latin, so accents are folded away and anything else becomes "?".
    /// The pound, euro and yen signs are kept: the fonts' WinAnsi encoding has them (see `escape`).
    static func safe(_ text: String) -> String {
        let folded = text.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
        return String(folded.unicodeScalars.map { s -> Character in
            s.value >= 32 && s.value < 127 || winAnsi[s] != nil ? Character(s) : (s == "\n" || s == "\t" ? " " : "?")
        })
    }

    /// Currency signs outside basic Latin, as WinAnsi octal codes.
    static let winAnsi: [Unicode.Scalar: String] = ["\u{A3}": "\\243", "\u{20AC}": "\\200", "\u{A5}": "\\245", "\u{B0}": "\\260", "\u{B7}": "\\267"]

    static func escape(_ text: String) -> String {
        var out = safe(text).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "(", with: "\\(").replacingOccurrences(of: ")", with: "\\)")
        for (sign, code) in winAnsi { out = out.replacingOccurrences(of: String(Character(sign)), with: code) }
        return out
    }

    /// Breaks text into lines that fit, at spaces where possible. Helvetica is about half an em wide per character on average.
    static func wrap(_ text: String, maxChars: Int) -> [String] {
        let words = safe(text).split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var lines: [String] = [], current = ""
        for var word in words {
            while word.count > maxChars { // a very long word (a web address) is cut rather than run off the page
                if !current.isEmpty { lines.append(current); current = "" }
                lines.append(String(word.prefix(maxChars))); word = String(word.dropFirst(maxChars))
            }
            if current.isEmpty { current = word }
            else if current.count + 1 + word.count <= maxChars { current += " " + word }
            else { lines.append(current); current = word }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    // MARK: pages

    private struct Page {
        var ops = ""
        var links: [(rect: (Double, Double, Double, Double), url: String)] = []
        mutating func text(_ x: Double, _ y: Double, _ size: Double, _ font: String, _ s: String) {
            ops += "BT /\(font) \(size) Tf \(fmt(x)) \(fmt(y)) Td (\(InvoicePDF.escape(s))) Tj ET\n"
        }
        /// Amounts are set in Courier, where every character is exactly 0.6 em wide, so they line up on the right.
        mutating func amount(rightX: Double, _ y: Double, _ size: Double, _ s: String, bold: Bool = false) {
            let t = InvoicePDF.safe(s)
            text(rightX - Double(t.count) * size * 0.6, y, size, bold ? "F4" : "F3", t)
        }
        mutating func rule(_ y: Double, from: Double = 54, to: Double = 558) { ops += "0.8 w \(fmt(from)) \(fmt(y)) m \(fmt(to)) \(fmt(y)) l S\n" }
        mutating func fmt(_ v: Double) -> String { Self.f(v) }
        static func f(_ v: Double) -> String { String(format: "%.2f", v) }
    }
    private static func fmt(_ v: Double) -> String { String(format: "%.2f", v) }

    public static let maxLines = 400

    public static func make(_ c: Content) -> Data {
        var pages: [Page] = []
        var page = Page()
        var y = 740.0
        let left = 54.0, right = 558.0

        func header() {
            page.text(left, y, 20, "F2", c.company.isEmpty ? "Invoice" : String(c.company.prefix(48)))
            page.text(right - 120, y, 24, "F2", "INVOICE")
            y -= 26
            page.text(right - 120, y, 11, "F1", "Number: \(c.number)")
            y -= 15
            page.text(right - 120, y, 11, "F1", "Issued: \(c.issueDate)")
            y -= 15
            page.text(right - 120, y, 11, "F1", "Due: \(c.dueDate)")
            y -= 20
            if !c.taxID.isEmpty { page.text(left, y + 46, 9, "F1", String(c.taxID.prefix(70))) }
            page.text(left, y + 20, 10, "F2", "BILL TO")
            page.text(left, y + 6, 12, "F1", String(c.billToName.prefix(60)))
            for l in wrap(c.billToAddress, maxChars: 55).prefix(3) { y -= 14; page.text(left, y + 6, 11, "F1", l) }
            y -= 28
            page.text(left, y, 10, "F2", "DESCRIPTION")
            page.text(right - 60, y, 10, "F2", "AMOUNT")
            y -= 6; page.rule(y); y -= 18
        }
        header()

        func newPage() {
            pages.append(page); page = Page(); y = 740
            page.text(left, y, 11, "F2", "Invoice \(c.number) (continued)")
            y -= 24
        }

        for line in c.lines.prefix(maxLines) {
            let parts = wrap(line.description, maxChars: 62)
            let needed = Double(max(parts.count, 1)) * 15 + 4
            if y - needed < 150 { newPage() }
            for (i, part) in parts.enumerated() {
                page.text(left, y, 11, "F1", part)
                if i == 0 { page.amount(rightX: right, y, 11, line.amount) }
                y -= 15
            }
            if parts.isEmpty { y -= 15 }
            y -= 4
        }
        if c.lines.count > maxLines { page.text(left, y, 10, "F1", "(\(c.lines.count - maxLines) more lines not shown)"); y -= 16 }

        if y < 250 { newPage() }
        page.rule(y); y -= 20
        for row in c.summary {
            page.text(right - 230, y, 11, "F1", String(row.label.prefix(34)))
            page.amount(rightX: right, y, 11, row.amount)
            y -= 16
        }
        if !c.summary.isEmpty { y -= 2 }
        page.text(right - 230, y, 12, "F2", "Total")
        page.amount(rightX: right, y, 12, c.total, bold: true)
        if let paid = c.paid { y -= 18; page.text(right - 230, y, 11, "F1", "Paid"); page.amount(rightX: right, y, 11, "-" + paid.replacingOccurrences(of: "-", with: "")) }
        y -= 20
        page.text(right - 230, y, 13, "F2", "Balance due")
        page.amount(rightX: right, y, 13, c.balance, bold: true)
        y -= 34

        if let link = c.payLink, !link.isEmpty {
            page.text(left, y, 12, "F2", "Pay online"); y -= 16
            let shown = safe(link)
            for (i, part) in wrap(shown, maxChars: 80).enumerated() {
                page.text(left, y, 10, "F1", part)
                if i == 0 { page.links.append((rect: (left, y - 3, right, y + 11), url: link)) }
                y -= 13
            }
            y -= 8
        }
        if !c.howToPay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            page.text(left, y, 12, "F2", "How to pay"); y -= 16
            for l in wrap(c.howToPay, maxChars: 90).prefix(5) { page.text(left, y, 10, "F1", l); y -= 13 }
            y -= 8
        }
        if let portal = c.portalURL, !portal.isEmpty {
            page.text(left, y, 12, "F2", "Your page: bills, visits and requests"); y -= 16
            for (i, part) in wrap(portal, maxChars: 80).enumerated() {
                page.text(left, y, 10, "F1", part)
                if i == 0 { page.links.append((rect: (left, y - 3, right, y + 11), url: portal)) }
                y -= 13
            }
            y -= 8
        }
        if !c.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            page.text(left, y, 10, "F2", "NOTES"); y -= 14
            for l in wrap(c.notes, maxChars: 95).prefix(6) { page.text(left, y, 10, "F1", l); y -= 13 }
        }
        pages.append(page)
        return assemble(pages)
    }

    /// Writes the objects and the cross-reference table the PDF format needs.
    private static func assemble(_ pages: [Page]) -> Data {
        // Fixed objects: 1 catalog, 2 page tree, 3..6 fonts. Then for each page: the page, its content, and one object per link.
        var objects: [String] = []
        objects.append("<< /Type /Catalog /Pages 2 0 R >>")
        objects.append("PAGES")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Courier /Encoding /WinAnsiEncoding >>")
        objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Courier-Bold /Encoding /WinAnsiEncoding >>")
        var kids: [String] = []
        for p in pages {
            let pageNumber = objects.count + 1
            let contentNumber = pageNumber + 1
            var annotRefs: [String] = []
            var annotObjects: [String] = []
            for (i, l) in p.links.enumerated() {
                annotRefs.append("\(contentNumber + 1 + i) 0 R")
                let r = l.rect
                annotObjects.append("<< /Type /Annot /Subtype /Link /Rect [\(fmt(r.0)) \(fmt(r.1)) \(fmt(r.2)) \(fmt(r.3))] /Border [0 0 0] /A << /S /URI /URI (\(escape(l.url))) >> >>")
            }
            let annots = annotRefs.isEmpty ? "" : " /Annots [\(annotRefs.joined(separator: " "))]"
            kids.append("\(pageNumber) 0 R")
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R /F4 6 0 R >> >> /Contents \(contentNumber) 0 R\(annots) >>")
            objects.append("<< /Length \(p.ops.utf8.count) >>\nstream\n\(p.ops)endstream")
            objects.append(contentsOf: annotObjects)
        }
        objects[1] = "<< /Type /Pages /Kids [\(kids.joined(separator: " "))] /Count \(kids.count) >>"

        var out = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (i, body) in objects.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for o in offsets { out += String(format: "%010d 00000 n \n", o) }
        out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(out.utf8)
    }
}

extension AppData {
    /// The invoice as a PDF, filled in from the saved data. Nil if the invoice or its client cannot be found.
    public func invoicePDF(number: String, calendar: Calendar = .current) -> (filename: String, data: Data)? {
        guard let invoice = invoices.first(where: { $0.number.caseInsensitiveCompare(number) == .orderedSame }),
              let customer = customers.first(where: { $0.id == invoice.customerID }),
              let site = sites.first(where: { $0.id == invoice.siteID }) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = calendar.timeZone; f.dateFormat = "MMM d, yyyy"
        let base = clientPageBaseURL
        let token = portalLinks.first { $0.siteID == site.id }?.token
        let portal = (RoutingServerSettings.validatedURL(base) != nil && token != nil) ? "\(base.hasSuffix("/") ? String(base.dropLast()) : base)/c/\(token!)" : nil
        let company = companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = self.currency.pdfSafe
        let content = InvoicePDF.Content(
            company: company, number: invoice.number, issueDate: f.string(from: invoice.issueDate), dueDate: f.string(from: invoice.dueDate),
            billToName: customer.name, billToAddress: site.address,
            lines: invoice.lines.map { ($0.description, $0.amount.formatted(in: currency)) }, total: invoice.total.formatted(in: currency),
            paid: invoice.paid.cents > 0 ? invoice.paid.formatted(in: currency) : nil, balance: invoice.balance.formatted(in: currency),
            howToPay: profile.paymentInstructions, payLink: invoicePayLink(invoice), portalURL: portal, notes: invoice.notes,
            summary: invoice.totals.summaryRows(currency: currency),
            taxID: invoice.tax.map { $0.taxID.isEmpty ? "" : "\($0.label) no. \($0.taxID)" } ?? "")
        let safeNumber = String(invoice.number.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(30))
        return ("Invoice-\(safeNumber.isEmpty ? "invoice" : safeNumber).pdf", InvoicePDF.make(content))
    }
}

// MARK: - Signed agreement (Ridgeline Ops Pro, phase 4)

extension InvoicePDF {
    /// What the agreement PDF shows. The signature block is left out of an unsigned quote.
    public struct AgreementContent: Equatable, Sendable {
        public struct Signed: Equatable, Sendable {
            public var name: String
            public var signedAt: String
            public var ipAddress: String
            public var userAgent: String
            public var documentHash: String
            public var recordHash: String
            /// Pen strokes, points 0...1000 across and down the signature box.
            public var strokes: [[[Int]]]
            public init(name: String, signedAt: String, ipAddress: String, userAgent: String, documentHash: String, recordHash: String, strokes: [[[Int]]]) {
                self.name = name; self.signedAt = signedAt; self.ipAddress = ipAddress; self.userAgent = userAgent
                self.documentHash = documentHash; self.recordHash = recordHash; self.strokes = strokes
            }
        }
        public var company: String
        public var number: String
        public var customer: String
        public var address: String
        public var season: String
        public var issued: String
        /// Title, price text, and "Optional, chosen" / "Optional, not chosen" / "".
        public var lines: [(title: String, price: String, note: String)]
        public var rules: [String]
        public var schedule: [String]
        public var totals: [String]
        public var notes: String
        public var consent: String
        public var signed: Signed?

        public init(company: String, number: String, customer: String, address: String, season: String, issued: String,
                    lines: [(title: String, price: String, note: String)], rules: [String], schedule: [String], totals: [String],
                    notes: String, consent: String, signed: Signed?) {
            self.company = company; self.number = number; self.customer = customer; self.address = address; self.season = season
            self.issued = issued; self.lines = lines; self.rules = rules; self.schedule = schedule; self.totals = totals
            self.notes = notes; self.consent = consent; self.signed = signed
        }

        public static func == (a: AgreementContent, b: AgreementContent) -> Bool {
            a.number == b.number && a.lines.count == b.lines.count && a.signed == b.signed && a.totals == b.totals
        }
    }

    /// The agreement as a PDF: the priced lines, the rules, the payment schedule and, once signed, a signature block
    /// with the drawn signature, the signer, the time, the IP address and the document's SHA-256.
    public static func agreement(_ c: AgreementContent) -> Data {
        var pages: [Page] = []
        var page = Page()
        var y = 740.0
        let left = 54.0, right = 558.0

        func ensure(_ needed: Double) {
            if y - needed < 60 {
                pages.append(page); page = Page(); y = 740
                page.text(left, y, 11, "F2", "Agreement \(c.number) (continued)")
                y -= 24
            }
        }
        func heading(_ s: String) { ensure(40); y -= 6; page.text(left, y, 12, "F2", s); y -= 16 }
        func para(_ s: String, size: Double = 10, maxChars: Int = 95) {
            for l in wrap(s, maxChars: maxChars) { ensure(14); page.text(left, y, size, "F1", l); y -= size + 3 }
        }

        page.text(left, y, 20, "F2", c.company.isEmpty ? "Agreement" : String(c.company.prefix(40)))
        page.text(right - 170, y, 18, "F2", c.signed == nil ? "QUOTE" : "AGREEMENT")
        y -= 24
        page.text(right - 170, y, 11, "F1", "Number: \(c.number)"); y -= 15
        page.text(right - 170, y, 11, "F1", "Season: \(c.season)"); y -= 15
        page.text(right - 170, y, 11, "F1", "Issued: \(c.issued)")
        page.text(left, y + 30, 10, "F2", "FOR")
        page.text(left, y + 16, 12, "F1", String(c.customer.prefix(60)))
        for l in wrap(c.address, maxChars: 55).prefix(2) { page.text(left, y + 2, 11, "F1", l); y -= 14 }
        y -= 20

        heading("Prices")
        page.rule(y + 10)
        for line in c.lines.prefix(maxLines) {
            let titleParts = wrap(line.title + (line.note.isEmpty ? "" : " (\(line.note))"), maxChars: 48)
            let priceParts = wrap(line.price, maxChars: 40)
            let rows = max(titleParts.count, priceParts.count, 1)
            ensure(Double(rows) * 14 + 4)
            for r in 0..<rows {
                if r < titleParts.count { page.text(left, y, 10.5, "F1", titleParts[r]) }
                if r < priceParts.count { page.text(320, y, 10.5, "F1", priceParts[r]) }
                y -= 14
            }
            y -= 4
        }
        if !c.totals.isEmpty { heading("Totals"); for t in c.totals { para(t, size: 10.5) } }
        if !c.schedule.isEmpty { heading("Payment schedule"); for s in c.schedule { para(s, size: 10.5) } }
        if !c.rules.isEmpty { heading("Terms"); for r in c.rules { para("- " + r) } }
        if !c.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { heading("Notes"); para(c.notes) }
        heading("Electronic signature consent")
        para(c.consent, size: 9, maxChars: 105)

        if let s = c.signed {
            ensure(190)
            y -= 8
            page.text(left, y, 12, "F2", "Signed electronically"); y -= 10
            let boxTop = y, boxH = 70.0, boxW = 260.0
            page.ops += "0.5 w \(Page.f(left)) \(Page.f(boxTop - boxH)) \(Page.f(boxW)) \(Page.f(boxH)) re S\n"
            page.ops += "1.4 w 1 J 1 j\n"
            for stroke in s.strokes.prefix(60) {
                let pts = stroke.prefix(400).compactMap { p -> (Double, Double)? in
                    guard p.count >= 2 else { return nil }
                    let px = Double(min(max(p[0], 0), 1000)), py = Double(min(max(p[1], 0), 1000))
                    return (left + 6 + px / 1000 * (boxW - 12), boxTop - 6 - py / 1000 * (boxH - 12))
                }
                guard let first = pts.first else { continue }
                var op = "\(Page.f(first.0)) \(Page.f(first.1)) m"
                for p in pts.dropFirst() { op += " \(Page.f(p.0)) \(Page.f(p.1)) l" }
                if pts.count == 1 { op += " \(Page.f(first.0 + 0.5)) \(Page.f(first.1)) l" }
                page.ops += op + " S\n"
            }
            page.ops += "0.8 w\n"
            y = boxTop - boxH - 16
            para("Signer: \(s.name)", size: 10.5)
            para("Signed at: \(s.signedAt) (UTC)", size: 10.5)
            para("IP address: \(s.ipAddress)", size: 9)
            para("Browser: \(String(s.userAgent.prefix(160)))", size: 9, maxChars: 110)
            para("Document SHA-256: \(s.documentHash)", size: 8.5, maxChars: 120)
            para("Record SHA-256: \(s.recordHash)", size: 8.5, maxChars: 120)
            para("The document fingerprint is the SHA-256 of the exact quote text the signer was shown. Any change to that text gives a different fingerprint.", size: 8.5, maxChars: 120)
        }
        pages.append(page)
        return assemble(pages)
    }
}

extension AppData {
    /// The quote or signed agreement as a PDF. Nil when the quote cannot be found.
    public func signedAgreementPDF(quoteID: UUID, calendar: Calendar = .current) -> (filename: String, data: Data)? {
        guard let q = quotes.first(where: { $0.id == quoteID }), let content = agreementContent(quoteID: quoteID, calendar: calendar) else { return nil }
        let safe = String(q.number.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(30))
        return ("\(q.signature == nil ? "Quote" : "Agreement")-\(safe.isEmpty ? "quote" : safe).pdf", InvoicePDF.agreement(content))
    }

    /// What the quote or signed agreement PDF shows, also used by the claim packet (ClaimPacket.swift).
    public func agreementContent(quoteID: UUID, calendar: Calendar = .current) -> InvoicePDF.AgreementContent? {
        guard let q = quotes.first(where: { $0.id == quoteID }) else { return nil }
        // The signed version prints what the customer saw (the published document), so the PDF matches the hash.
        let doc: QuoteDocument
        if let text = q.publishedDocument, q.signature != nil, let parsed = try? JSONDecoder().decode(QuoteDocument.self, from: Data(text.utf8)) {
            doc = parsed
        } else {
            doc = quoteDocument(q, calendar: calendar)
        }
        let chosen = Set(q.signature?.selectedOptionalIDs ?? [])
        let lines = doc.lines.map { l -> (title: String, price: String, note: String) in
            guard l.optional else { return (l.title, l.price, "") }
            let picked = q.signature == nil ? l.selected : chosen.contains(l.id)
            return (l.title, l.price, picked ? "optional, chosen" : "optional, not chosen")
        }
        var signed: InvoicePDF.AgreementContent.Signed?
        if let s = q.signature {
            signed = .init(name: s.signerName, signedAt: QuoteESign.isoFormatter.string(from: s.signedAt), ipAddress: s.ipAddress,
                           userAgent: s.userAgent, documentHash: s.documentHash, recordHash: s.recordHash, strokes: s.strokes)
        }
        // After signing, the schedule is the one for the customer's choices.
        let schedule = q.signature != nil ? AgreementWording.schedule(q.effectiveAgreement, calendar: calendar) : doc.schedule
        return InvoicePDF.AgreementContent(company: doc.company, number: doc.number, customer: doc.customer, address: doc.address,
                                           season: doc.season, issued: doc.issued, lines: lines, rules: doc.rules, schedule: schedule,
                                           totals: doc.totals, notes: doc.notes, consent: doc.consent, signed: signed)
    }
}
