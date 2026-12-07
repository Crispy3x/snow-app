#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The shared edit log (AuditTrail.swift). Every save compares invoices, quotes, clients, properties and storms with
/// the last save and adds a line per changed field, so no screen has to remember to log. Changes that came in through
/// team sync are not logged again (they carry the lines made on the phone where they happened).
extension AppModel {
    /// Called by `save()`. Logs what changed since the last save, then makes the current records the new baseline.
    func recordAuditTrail() {
        let current = AuditSnapshot(data)
        defer {
            auditBaseline = current
            pendingAuditReason = nil
        }
        guard let before = auditBaseline, !teamSyncRuntime.applying, ScreenshotMode.shot == nil else { return }
        let entries = AuditTrail.changes(from: before, to: current, actor: AuditActor.current(data), at: Date(),
                                         reason: pendingAuditReason ?? "")
        data.appendAudit(entries)
    }

    /// Like `edit`, with a reason saved on the edit-log lines this change makes ("Client disputed the second push").
    @discardableResult
    public func edit(reason: String, _ change: (inout AppData) throws -> Void) -> String? {
        pendingAuditReason = reason
        defer { pendingAuditReason = nil }
        return edit(change)
    }

    /// Records a correction of an earlier edit-log line. The earlier line is never changed.
    @discardableResult
    public func correctAuditEntry(_ id: UUID, newValue: String, reason: String) -> String? {
        let actor = AuditActor.current(data)
        return edit { try $0.correctAuditEntry(id, newValue: newValue, reason: reason, actor: actor, at: Date()) }
    }

    /// Where property documents are kept on this phone, next to the photos.
    public var documentStorage: PropertyDocumentStorage? {
        photoStorage.map { PropertyDocumentStorage(directory: $0.directory.deletingLastPathComponent().appendingPathComponent("Documents")) }
    }
}
#endif
