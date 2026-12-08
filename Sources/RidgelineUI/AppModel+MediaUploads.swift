#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Photo and document uploads to the team's private storage (MediaUploads.swift has the queue and its rules).
/// Runs after each team sync round, only when team sync is set up and the server has migration 0004. With team sync
/// off nothing is queued and photos stay on this phone.
extension AppModel {
    /// Asks the server once in a while which migrations it has, until it reports the Pro foundation (0004).
    func refreshTeamServerLevel(_ cloud: TeamCloud) async {
        // Until it reports the newest level (account sync, 0008), not only 0004: a server updated later is noticed too.
        guard let state = data.teamSync, TeamSync.needsServerLevelCheck(state, now: Date()) else { return }
        guard let level = try? await cloud.schemaLevel() else { return }
        let businessID = state.businessID
        mutateQuietly { d in
            guard var link = d.teamSync, link.businessID == businessID else { return }
            link.serverLevel = max(link.serverLevel, level)
            link.serverLevelCheckedAt = Date()
            d.teamSync = link
        }
    }

    /// Queues new files and uploads what is due, a few at a time. Never fails the sync round.
    func runMediaUploads(_ cloud: TeamCloud) async {
        guard !mediaUploadsRunning, MediaUploads.isEnabled(data) else { return }
        mediaUploadsRunning = true
        defer { mediaUploadsRunning = false }
        mutateQuietly { d in
            d.uploadQueue.recoverInterrupted(now: Date())
            MediaUploads.enqueueNew(&d, now: Date()) { kind, name in self.hasLocalMediaFile(kind, name) }
        }
        var tried = 0
        while tried < 30, MediaUploads.isEnabled(data) {
            let batch = data.uploadQueue.due(now: Date(), limit: 3)
            if batch.isEmpty { break }
            for item in batch {
                tried += 1
                mutateQuietly { $0.uploadQueue.markStarted(item.id, now: Date()) }
                let outcome = await uploadOne(item, cloud)
                mutateQuietly { $0.uploadQueue.finish(item.id, outcome: outcome, now: Date()) }
            }
        }
    }

    /// The owner taps "Try again" on failed uploads.
    public func retryFailedUploads() {
        mutateQuietly { $0.uploadQueue.retryFailed(now: Date()) }
        scheduleTeamSync(after: 0.5)
    }

    private func localFileURL(_ item: MediaUploadItem) -> URL? {
        localMediaURL(item.kind, item.localFilename)
    }

    /// Where a photo, receipt or document lives on this phone. Only ever a file directly inside its folder.
    func localMediaURL(_ kind: MediaUploadKind, _ filename: String) -> URL? {
        let name = URL(fileURLWithPath: filename).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let folder = kind.inPhotoFolder ? photoStorage?.directory : documentStorage?.directory
        return folder?.appendingPathComponent(name)
    }

    func hasLocalMediaFile(_ kind: MediaUploadKind, _ filename: String) -> Bool {
        guard let url = localMediaURL(kind, filename) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func uploadOne(_ item: MediaUploadItem, _ cloud: TeamCloud) async -> MediaUploadOutcome {
        guard let url = localFileURL(item) else { return .rejected("There is no place for files on this phone.") }
        let expected = item.sha256
        let kind = item.kind
        // Read and check the file off the main thread: a document can be 25 MB.
        let read: Result<Data, MediaFileProblem> = await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path), let bytes = try? Data(contentsOf: url) else { return .failure(.missing) }
            if let problem = MediaUploadQueue.sizeProblem(bytes: bytes.count, kind: kind) { return .failure(.size(problem)) }
            let hash = SHA256.hash(Array(bytes)).map { String(format: "%02x", $0) }.joined()
            return expected.isEmpty || hash == expected ? .success(bytes) : .failure(.changed)   // receipts carry no hash
        }.value
        switch read {
        case .failure(let problem): return .rejected(problem.message)
        case .success(let bytes):
            return await cloud.uploadObject(bucket: item.bucket, path: item.remotePath, data: bytes, contentType: item.contentType)
        }
    }
}

private enum MediaFileProblem: Error {
    case missing, changed, size(String)
    var message: String {
        switch self {
        case .missing: return "The file is no longer on this phone."
        case .changed: return "The file changed after it was saved, so it was not uploaded."
        case .size(let text): return text
        }
    }
}
#endif
