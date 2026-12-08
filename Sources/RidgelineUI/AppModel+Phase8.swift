#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Ridgeline Ops Pro, phase 8: spreadsheet import with undo, storm and property reports, QuickBooks Online sync.
/// The rules live in RidgelineCore (BulkImport.swift, OpsReports.swift, QuickBooksSync.swift, AccountingExportPro.swift).
extension AppModel {
    // MARK: import

    /// Reads a CSV (or tab or semicolon separated) file into rows. Files over 5 MB are refused.
    func readBulkImportFile(at url: URL) -> (table: BulkImportTable?, problem: String?) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let bytes = try? Data(contentsOf: url) else { return (nil, "Could not read that file.") }
        guard bytes.count <= 5_000_000 else { return (nil, "That file is larger than 5 MB. Split it and import in parts.") }
        guard let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) else { return (nil, "That file is not text.") }
        guard let table = BulkImport.table(from: text) else {
            return (nil, "No rows were found. Save the spreadsheet as CSV with a header row (Name, Address, ...) and try again.")
        }
        return (table, nil)
    }

    /// Adds everything in the plan, as one import that can be undone.
    func applyBulkImport(_ plan: BulkImportPlan, options: BulkImportOptions, fileName: String) -> BulkImportBatch? {
        var batch: BulkImportBatch?
        let by = AuditActor.current(data).name
        edit(reason: "Imported \(fileName)") { batch = $0.applyBulkImport(plan, options: options, fileName: fileName, by: by, now: Date()) }
        return batch
    }

    func undoBulkImport(_ id: UUID) -> String {
        var result: BulkImportUndoResult?
        edit(reason: "Undid an import") { result = $0.undoBulkImport(id: id, now: Date()) }
        return result?.message ?? "That import was already undone."
    }

    // MARK: reports

    func stormReportFiles(_ reports: [OpsStormReport], title: String) -> (csv: URL?, pdf: URL?) {
        let base = title.replacingOccurrences(of: " ", with: "-")
        return (exportFile(named: "\(base).csv", data: Data(OpsReports.stormsCSV(reports).utf8)),
                exportFile(named: "\(base).pdf", data: OpsReports.stormsPDF(reports, title: title, company: data.companyName, now: Date())))
    }

    func propertyReportFiles(_ r: OpsPropertyReport) -> (csv: URL?, pdf: URL?) {
        let base = "Property-report-\(r.address)".replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ",", with: "")
        return (exportFile(named: "\(base).csv", data: Data(OpsReports.propertyCSV(r).utf8)),
                exportFile(named: "\(base).pdf", data: OpsReports.propertyPDF(r, company: data.companyName, now: Date())))
    }

    // MARK: QuickBooks Online

    /// Asks the server whether QuickBooks is set up and connected. Nil when the server cannot be reached.
    @discardableResult
    func refreshQuickBooksStatus() async -> QBOStatus? {
        guard data.isOwnerSession, let client = await readyPortalClient(), let s = try? await client.qboStatus() else { return nil }
        edit { $0.applyQBOStatus(s, now: Date()) }
        return s
    }

    /// The Intuit page where the owner signs in and picks their company, opened in Safari.
    func quickBooksConnectURL() async -> (url: URL?, message: String?) {
        guard let client = await readyPortalClient() else { return (nil, Self.noPortalText) }
        do { return (try await client.qboConnectLink(), nil) }
        catch PortalError.server(503) { return (nil, "QuickBooks is not set up on the server yet.") }
        catch { portalCallFailed(error); return (nil, "Could not reach QuickBooks. Try again in a minute.") }
    }

    /// Sends what changed since the last sync, 100 records at a time, until nothing is left or something stops it.
    func syncQuickBooks() async -> String {
        guard data.isOwnerSession else { return "Only the owner's phone syncs with QuickBooks." }
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        if data.quickBooks.syncFrom == nil { edit { $0.quickBooks.syncFrom = QBOSync.seasonStart(Date()) } }
        var total = QBOSyncOutcome()
        for _ in 0..<50 {
            let body = QBOSync.nextBatch(data)
            if body.isEmpty { break }
            do {
                let answer = try await client.qboPush(body)
                var out = QBOSyncOutcome()
                edit { out = $0.applyQBOAnswer(answer, for: body, now: Date()) }
                total.sent += out.sent; total.created += out.created; total.updated += out.updated
                total.unchanged += out.unchanged; total.conflicts += out.conflicts; total.errors += out.errors
                // Everything left was refused or is waiting for the owner: sending it again now would not help.
                if out.created + out.updated + out.unchanged == 0 { break }
            } catch PortalError.server(409) {
                await refreshQuickBooksStatus()
                let text = data.quickBooks.connected ? "A sync is already running. Try again in a minute." : "QuickBooks is not connected. Connect again."
                edit { $0.quickBooks.lastResult = text }
                return text
            } catch PortalError.server(503) {
                return "QuickBooks is not set up on the server yet."
            } catch {
                portalCallFailed(error)
                let text = total.sent > 0 ? total.message + " The rest waits: the connection dropped." : "Could not reach QuickBooks. Nothing changed."
                edit { $0.quickBooks.lastResult = text }
                return text
            }
        }
        if total.sent == 0 { edit { $0.quickBooks.lastSyncAt = Date(); $0.quickBooks.lastResult = total.message } }
        else { edit { $0.quickBooks.lastResult = total.message } }
        return total.message
    }

    /// Every few hours while the owner's app is open, when QuickBooks is connected and automatic sync is on.
    func autoSyncQuickBooks() async {
        let q = data.quickBooks
        // QuickBooks sync is part of Solo and Crew (phase 9). On Free it pauses; the connection and links stay for an upgrade.
        guard data.isOwnerSession, q.connected, q.autoSync, canUse(.quickBooks),
              q.lastSyncAt.map({ Date().timeIntervalSince($0) > QBOSync.autoInterval }) ?? true else { return }
        _ = await syncQuickBooks()
    }

    func disconnectQuickBooks() async -> String {
        guard let client = await readyPortalClient() else { return Self.noPortalText }
        do { try await client.qboDisconnect() } catch { portalCallFailed(error); return "Could not reach the server. QuickBooks is still connected." }
        edit { $0.resetQuickBooksSync(); $0.quickBooks.connected = false; $0.quickBooks.companyName = ""; $0.quickBooks.realmId = "" }
        return "QuickBooks is disconnected. Nothing in QuickBooks was deleted."
    }
}
#endif
