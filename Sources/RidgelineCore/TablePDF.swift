import Foundation

/// A small PDF writer for reports made of headings, paragraphs and tables (timesheets, subcontractor statements).
/// No outside libraries, so it is tested on Linux like the invoice PDF. Letter size, page N of M footers.
public enum TablePDF {
    public struct Column: Sendable {
        public var title: String
        public var width: Double
        public var right: Bool
        public init(_ title: String, _ width: Double, right: Bool = false) {
            self.title = title
            self.width = width
            self.right = right
        }
    }

    private struct Page { var ops = "" }

    public struct Document: Sendable {
        public var title: String
        public var subtitle: String
        private var blocks: [Block] = []

        enum Block: Sendable {
            case heading(String)
            case paragraph(String, Double)
            case table([Column], [[String]])
        }

        public init(title: String, subtitle: String = "") {
            self.title = title
            self.subtitle = subtitle
        }

        public mutating func heading(_ s: String) { blocks.append(.heading(s)) }
        public mutating func paragraphs(_ lines: [String], size: Double = 10) {
            for l in lines where !l.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(.paragraph(l, size)) }
        }
        public mutating func table(columns: [Column], rows: [[String]]) { blocks.append(.table(columns, rows)) }

        /// The text of every block, for tests and search.
        public var plainText: String {
            var out = [title, subtitle]
            for b in blocks {
                switch b {
                case .heading(let s), .paragraph(let s, _): out.append(s)
                case .table(let cols, let rows):
                    out.append(cols.map(\.title).joined(separator: " | "))
                    out += rows.map { $0.joined(separator: " | ") }
                }
            }
            return out.joined(separator: "\n")
        }

        public func render() -> Data {
            let left = 54.0, top = 740.0, bottom = 60.0
            var pages: [Page] = []
            var page = Page()
            var y = top
            func text(_ x: Double, _ yy: Double, _ size: Double, _ font: String, _ s: String) {
                page.ops += "BT /\(font) \(f(size)) Tf \(f(x)) \(f(yy)) Td (\(InvoicePDF.escape(s))) Tj ET\n"
            }
            func rightText(_ rx: Double, _ yy: Double, _ size: Double, _ font: String, _ s: String) {
                let t = InvoicePDF.safe(s)
                text(rx - Double(t.count) * size * 0.5, yy, size, font, t)
            }
            func rule(_ yy: Double, gray: Bool = false) {
                page.ops += "\(gray ? "0.8 G 0.5 w" : "0 G 0.8 w") \(f(left)) \(f(yy)) m 558.00 \(f(yy)) l S 0 G\n"
            }
            func newPage() { pages.append(page); page = Page(); y = top; text(left, y, 10, "F2", title + " (continued)"); y -= 22 }
            func ensure(_ h: Double) { if y - h < bottom { newPage() } }

            text(left, y, 20, "F2", title); y -= 20
            if !subtitle.isEmpty { for l in InvoicePDF.wrap(subtitle, maxChars: 90) { text(left, y, 11, "F1", l); y -= 14 } }
            y -= 6; rule(y); y -= 18
            for b in blocks {
                switch b {
                case .heading(let s):
                    ensure(44); y -= 6
                    for l in InvoicePDF.wrap(s, maxChars: 80) { text(left, y, 12, "F2", l); y -= 15 }
                    y -= 2
                case .paragraph(let s, let size):
                    let lines = InvoicePDF.wrap(s, maxChars: Int(1000 / size))
                    ensure(Double(lines.count) * (size + 3))
                    for l in lines { text(left, y, size, "F1", l); y -= size + 3 }
                case .table(let cols, let rows):
                    // A left-aligned column right after a right-aligned one starts a little in, so the two never touch.
                    func pad(_ i: Int) -> Double { i > 0 && cols[i - 1].right ? 8 : 0 }
                    func header() {
                        var x = left
                        for (i, c) in cols.enumerated() {
                            if c.right { rightText(x + c.width - 10, y, 8.5, "F2", c.title.uppercased()) } else { text(x + pad(i), y, 8.5, "F2", c.title.uppercased()) }
                            x += c.width
                        }
                        y -= 5; rule(y); y -= 12
                    }
                    ensure(40); header()
                    for r in rows {
                        let wrapped = cols.enumerated().map { i, c -> [String] in
                            let cell = i < r.count ? r[i] : ""
                            return c.right ? [cell] : Array(InvoicePDF.wrap(cell, maxChars: max(4, Int(c.width / 4.6))).prefix(3))
                        }
                        let height = Double(max(1, wrapped.map(\.count).max() ?? 1)) * 11 + 4
                        if y - height < bottom { newPage(); header() }
                        var x = left
                        for (i, c) in cols.enumerated() {
                            for (j, l) in wrapped[i].enumerated() {
                                if c.right { rightText(x + c.width - 10, y - Double(j) * 11, 9, "F1", l) } else { text(x + pad(i), y - Double(j) * 11, 9, "F1", l) }
                            }
                            x += c.width
                        }
                        y -= height
                        rule(y + 7, gray: true)
                    }
                    if rows.isEmpty { text(left, y, 9, "F1", "Nothing to show."); y -= 13 }
                    y -= 8
                }
            }
            pages.append(page)
            for (i, _) in pages.enumerated() {
                var p = pages[i]
                p.ops += "BT /F1 8 Tf \(f(left)) 36.00 Td (\(InvoicePDF.escape(title))) Tj ET\n"
                p.ops += "BT /F1 8 Tf 500.00 36.00 Td (Page \(i + 1) of \(pages.count)) Tj ET\n"
                pages[i] = p
            }
            return TablePDF.assemble(pages.map(\.ops))
        }

        private func f(_ v: Double) -> String { String(format: "%.2f", v) }
    }

    static func assemble(_ contents: [String]) -> Data {
        var objects: [String] = ["<< /Type /Catalog /Pages 2 0 R >>", "PAGES",
                                 "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
                                 "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>"]
        var kids: [String] = []
        for ops in contents {
            let pageNumber = objects.count + 1
            kids.append("\(pageNumber) 0 R")
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents \(pageNumber + 1) 0 R >>")
            objects.append("<< /Length \(ops.utf8.count) >>\nstream\n\(ops)endstream")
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
