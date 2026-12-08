import Foundation

// Photo and document uploads (Ridgeline Ops Pro, phase 1): a queue of files waiting to go to the private Supabase
// Storage buckets (`photos` and `documents`, supabase/migrations/0004_pro_foundation.sql), with retry and backoff.
//
// - Opt-in: nothing is queued unless team sync is set up and the server has the phase 1 migration. With sync off,
//   photos and documents stay on the phone only, as before.
// - Pure logic here; the app's runner (RidgelineUI/MediaUploadRunner.swift) reads the files and calls
//   `TeamCloud.uploadObject`.
// - Files are stored under their SHA-256, so a retry or a second phone uploading the same file is harmless: the server
//   answering "already there" counts as done.

public enum MediaUploadKind: String, Codable, Sendable {
    /// A visit photo (photos bucket). `receipt`: an expense's receipt photo, kept in the documents bucket under the
    /// expense, readable only with revenue access (migration 0008). On the phone it lives in the photo folder.
    case photo, document, receipt

    public var bucket: String { self == .photo ? "photos" : "documents" }

    /// Largest file sent: photos and receipts 10 MB, documents 25 MB (the buckets allow the same).
    public var maxBytes: Int { self == .document ? PropertyDetailsLimits.maxDocumentBytes : 10 * 1024 * 1024 }

    /// Which folder on the phone holds it.
    public var inPhotoFolder: Bool { self != .document }
}

public enum MediaUploadState: String, Codable, Sendable {
    case pending, uploading, done, failed

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MediaUploadState(rawValue: raw) ?? .pending
    }
}

/// How one upload attempt ended, as the runner reports it.
public enum MediaUploadOutcome: Equatable, Sendable {
    /// Stored now.
    case uploaded
    /// The server already has this exact file (same path, which carries the SHA-256).
    case alreadyThere
    /// Will never work as it is (file gone, too large, not allowed): stops retrying.
    case rejected(String)
    /// Might work later (offline, server busy): retried with backoff.
    case failed(String)
}

public struct MediaUploadItem: Identifiable, Equatable, Codable, Sendable {
    public var id: UUID
    public var kind: MediaUploadKind
    /// The file's name in the photo or document folder on this device.
    public var localFilename: String
    public var sha256: String
    public var contentType: String
    /// Where it goes in the bucket: "<business id>/<site id>/<sha256>.jpg" or "<business id>/<site id>/<document kind>/<sha256>.pdf".
    public var remotePath: String
    public var state: MediaUploadState
    public var attempts: Int
    public var nextAttemptAt: Date?
    public var lastError: String?
    public var addedAt: Date
    public var finishedAt: Date?

    public init(id: UUID = UUID(), kind: MediaUploadKind, localFilename: String, sha256: String, contentType: String,
                remotePath: String, addedAt: Date) {
        self.id = id
        self.kind = kind
        self.localFilename = localFilename
        self.sha256 = sha256
        self.contentType = contentType
        self.remotePath = remotePath
        self.state = .pending
        self.attempts = 0
        self.addedAt = addedAt
    }

    public var bucket: String { kind.bucket }
}

public struct MediaUploadQueue: Equatable, Codable, Sendable {
    public private(set) var items: [MediaUploadItem] = []

    /// Tries before an item is marked failed (the owner can retry failed items).
    public static let maxAttempts = 8
    /// Wait after the first failure; doubled after each further failure, up to `maxDelay`.
    public static let baseDelay: TimeInterval = 30
    public static let maxDelay: TimeInterval = 3600
    /// An upload still "uploading" after this long (the app was closed mid-way) is tried again.
    public static let staleUploadSeconds: TimeInterval = 600
    /// Finished items kept for the status screen; older ones are dropped.
    public static let keepDone = 200

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([MediaUploadItem].self, forKey: .items)) ?? []
    }

    // MARK: counts

    public var pendingCount: Int { items.filter { $0.state == .pending || $0.state == .uploading }.count }
    public var failedCount: Int { items.filter { $0.state == .failed }.count }
    public var doneCount: Int { items.filter { $0.state == .done }.count }

    /// "3 photos waiting to upload", "All photos uploaded", "2 uploads failed".
    public var statusText: String {
        if failedCount > 0 { return "\(failedCount) upload\(failedCount == 1 ? "" : "s") failed. Tap to try again." }
        if pendingCount > 0 { return "\(pendingCount) file\(pendingCount == 1 ? "" : "s") waiting to upload" }
        return items.isEmpty ? "Nothing to upload" : "All files uploaded"
    }

    // MARK: changes

    /// Wait before the next try after `attempts` failures: 30 s, 1 min, 2 min, ... at most 1 hour.
    public static func backoff(afterAttempts attempts: Int) -> TimeInterval {
        guard attempts > 0 else { return 0 }
        return min(baseDelay * pow(2, Double(min(attempts - 1, 20))), maxDelay)
    }

    /// Why a file of this size may not be sent, or nil.
    public static func sizeProblem(bytes: Int, kind: MediaUploadKind) -> String? {
        if bytes <= 0 { return "The file is empty." }
        if bytes > kind.maxBytes { return "The file is larger than \(kind.maxBytes / (1024 * 1024)) MB." }
        return nil
    }

    /// Adds a file unless the same remote path is already queued. Returns true when it was added.
    @discardableResult
    public mutating func enqueue(_ item: MediaUploadItem) -> Bool {
        guard !item.remotePath.isEmpty, !items.contains(where: { $0.remotePath == item.remotePath }) else { return false }
        items.append(item)
        return true
    }

    /// Items to try now, oldest first: pending and due. At most `limit`.
    public func due(now: Date, limit: Int = 3) -> [MediaUploadItem] {
        Array(items.filter { $0.state == .pending && ($0.nextAttemptAt.map { $0 <= now } ?? true) }
            .sorted { $0.addedAt < $1.addedAt }
            .prefix(max(limit, 0)))
    }

    /// When the next pending item becomes due, for scheduling the runner. Nil when nothing waits.
    public func nextDueDate() -> Date? {
        items.filter { $0.state == .pending }.map { $0.nextAttemptAt ?? .distantPast }.min()
    }

    public mutating func markStarted(_ id: UUID, now: Date) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].state == .pending else { return }
        items[i].state = .uploading
        items[i].attempts += 1
        items[i].nextAttemptAt = now
    }

    /// Records how an attempt ended.
    public mutating func finish(_ id: UUID, outcome: MediaUploadOutcome, now: Date) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .uploaded, .alreadyThere:
            items[i].state = .done
            items[i].finishedAt = now
            items[i].lastError = nil
            items[i].nextAttemptAt = nil
        case .rejected(let why):
            items[i].state = .failed
            items[i].lastError = why
            items[i].nextAttemptAt = nil
        case .failed(let why):
            items[i].lastError = why
            if items[i].attempts >= Self.maxAttempts {
                items[i].state = .failed
                items[i].nextAttemptAt = nil
            } else {
                items[i].state = .pending
                items[i].nextAttemptAt = now.addingTimeInterval(Self.backoff(afterAttempts: items[i].attempts))
            }
        }
        pruneDone()
    }

    /// After a restart: uploads left "uploading" by a closed app go back to pending (the attempt still counts).
    public mutating func recoverInterrupted(now: Date) {
        for i in items.indices where items[i].state == .uploading {
            if now.timeIntervalSince(items[i].nextAttemptAt ?? .distantPast) >= Self.staleUploadSeconds || items[i].nextAttemptAt == nil {
                items[i].state = .pending
                items[i].nextAttemptAt = now
            }
        }
    }

    /// The owner taps "Try again": failed items start over.
    public mutating func retryFailed(now: Date) {
        for i in items.indices where items[i].state == .failed {
            items[i].state = .pending
            items[i].attempts = 0
            items[i].nextAttemptAt = now
            items[i].lastError = nil
        }
    }

    /// Drops everything (team sync switched off, or the account deleted). Files stay on the phone.
    public mutating func clear() { items = [] }

    private mutating func pruneDone() {
        let done = items.filter { $0.state == .done }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        guard done.count > Self.keepDone else { return }
        let drop = Set(done.dropFirst(Self.keepDone).map(\.id))
        items.removeAll { drop.contains($0.id) }
    }
}

public enum MediaUploads {
    /// "jpg" -> "image/jpeg", "pdf" -> "application/pdf", ...
    public static func contentType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        default: return "application/octet-stream"
        }
    }

    static func lower(_ id: UUID) -> String { id.uuidString.lowercased() }

    static func safeExtension(_ filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        return !ext.isEmpty && ext.count <= 5 && ext.allSatisfy({ $0.isLetter || $0.isNumber }) ? ext : "bin"
    }

    /// "<business>/<site>/<sha256>.jpg": the photos bucket policy reads the business from the first folder.
    public static func photoPath(businessID: UUID, siteID: UUID, photo: PhotoRef) -> String {
        "\(lower(businessID))/\(lower(siteID))/\(photo.sha256).\(safeExtension(photo.filename))"
    }

    /// "<business>/<site>/<document kind>/<sha256>.pdf": the documents bucket policy also reads the kind (third folder),
    /// so contracts can be kept to people who see prices.
    public static func documentPath(businessID: UUID, siteID: UUID, document: PropertyDocument) -> String {
        "\(lower(businessID))/\(lower(siteID))/\(document.kind.rawValue)/\(document.sha256).\(document.fileExtension)"
    }

    /// "<business>/<expense>/receipt/<file name>": the documents bucket policy reads "receipt" (third folder) and allows
    /// it only with revenue access (migration 0008). Receipts carry no hash, so the path uses the file's unique name.
    public static func receiptPath(businessID: UUID, expenseID: UUID, filename: String) -> String? {
        let name = URL(fileURLWithPath: filename).lastPathComponent.lowercased()
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_.")
        guard !name.isEmpty, name.count <= 80, !name.hasPrefix("."), name.allSatisfy({ allowed.contains($0) }) else { return nil }
        return "\(lower(businessID))/\(lower(expenseID))/receipt/\(name)"
    }

    /// Whether uploads run at all: team sync is set up and the server has the storage policies (migration 0004).
    public static func isEnabled(_ data: AppData) -> Bool {
        guard let s = data.teamSync, !s.disabled else { return false }
        return s.serverLevel >= TeamSync.proFoundationLevel
    }

    /// Queues every visit photo, property document and receipt on this phone that is not queued yet. Only files this login
    /// may upload: visit photos need logVisits, documents need editClients (contracts also need revenue access), receipts
    /// need revenue access and the server at level 8. `hasFile` says whether the file is on this phone (a photo that came
    /// from another phone and was not downloaded yet is not queued). Returns how many were added.
    @discardableResult
    public static func enqueueNew(_ data: inout AppData, now: Date, hasFile: (MediaUploadKind, String) -> Bool = { _, _ in true }) -> Int {
        guard isEnabled(data), let state = data.teamSync else { return 0 }
        let writer = SyncWriter(state: state)
        var queue = data.uploadQueue
        var added = 0
        if writer.isOwner || writer.permissions.contains(.logVisits) {
            for entry in data.visitLog.entries {
                for photo in entry.record.photos where photo.sha256.count == 64 && hasFile(.photo, photo.filename) {
                    let item = MediaUploadItem(kind: .photo, localFilename: photo.filename, sha256: photo.sha256,
                                               contentType: contentType(forExtension: safeExtension(photo.filename)),
                                               remotePath: photoPath(businessID: state.businessID, siteID: entry.record.siteID, photo: photo),
                                               addedAt: now)
                    if queue.enqueue(item) { added += 1 }
                }
            }
        }
        if writer.isOwner || writer.permissions.contains(.editClients) {
            for site in data.sites {
                for doc in site.documents where doc.sha256.count == 64 && hasFile(.document, doc.filename) {
                    if doc.kind.isPrivate && !(writer.isOwner || writer.permissions.contains(.viewRevenue)) { continue }
                    let item = MediaUploadItem(kind: .document, localFilename: doc.filename, sha256: doc.sha256,
                                               contentType: contentType(forExtension: doc.fileExtension),
                                               remotePath: documentPath(businessID: state.businessID, siteID: site.id, document: doc),
                                               addedAt: now)
                    if queue.enqueue(item) { added += 1 }
                }
            }
        }
        if state.serverLevel >= AccountSync.level && writer.mayWrite(.expense) {
            for e in data.expenses {
                guard let name = e.receiptPhoto, hasFile(.receipt, name),
                      let path = receiptPath(businessID: state.businessID, expenseID: e.id, filename: name) else { continue }
                let local = URL(fileURLWithPath: name).lastPathComponent
                let item = MediaUploadItem(kind: .receipt, localFilename: local, sha256: "",
                                           contentType: contentType(forExtension: safeExtension(local)), remotePath: path, addedAt: now)
                if queue.enqueue(item) { added += 1 }
            }
        }
        if added > 0 { data.uploadQueue = queue }
        return added
    }
}

// MARK: - Downloads (a new or second phone gets the files)

/// One file this phone should have but does not: a visit photo, a property document or a receipt that was uploaded from
/// another phone (or before a reinstall).
public struct MediaDownloadItem: Equatable, Sendable {
    public var kind: MediaUploadKind
    public var remotePath: String
    /// The name it gets in the phone's photo or document folder (the name the record refers to).
    public var localFilename: String
    /// The SHA-256 the record carries; the download is kept only when it matches. Empty for receipts.
    public var sha256: String
    public var bucket: String { kind.bucket }
}

/// Files that could not be downloaded yet, with backoff, so a missing file is not asked for on every sync.
public struct MediaDownloadState: Equatable, Codable, Sendable {
    public struct Miss: Equatable, Codable, Sendable {
        public var attempts: Int
        public var nextAttemptAt: Date
        public var lastError: String
    }
    /// remote path -> the last failure.
    public var misses: [String: Miss] = [:]
    public var downloaded = 0

    public init() {}

    /// Tries per file before it waits for "Try again" (it may simply not be uploaded yet from the other phone).
    public static let maxAttempts = 10

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        misses = (try? c.decodeIfPresent([String: Miss].self, forKey: .misses)) ?? [:]
        downloaded = (try? c.decodeIfPresent(Int.self, forKey: .downloaded)) ?? 0
    }

    public func isDue(_ path: String, now: Date) -> Bool {
        guard let m = misses[path] else { return true }
        return m.attempts < Self.maxAttempts && m.nextAttemptAt <= now
    }

    public mutating func noteFailure(_ path: String, error: String, now: Date) {
        let attempts = (misses[path]?.attempts ?? 0) + 1
        misses[path] = Miss(attempts: attempts, nextAttemptAt: now.addingTimeInterval(MediaUploadQueue.backoff(afterAttempts: attempts)), lastError: error)
    }

    public mutating func noteSuccess(_ path: String) {
        misses[path] = nil
        downloaded += 1
    }

    /// Files given up on (shown with a Try again button).
    public var stuckCount: Int { misses.values.filter { $0.attempts >= Self.maxAttempts }.count }

    public mutating func retryAll(now: Date) {
        for key in misses.keys { misses[key] = Miss(attempts: 0, nextAttemptAt: now, lastError: misses[key]?.lastError ?? "") }
    }
}

/// How one download ended.
public enum MediaDownloadOutcome: Equatable, Sendable {
    case downloaded(Data)
    /// Not in storage (not uploaded yet from the other phone): tried again later.
    case missing
    /// This login may not read it (row security): not tried again until "Try again".
    case notAllowed
    case failed(String)
}

extension MediaUploads {
    /// The files this phone refers to but does not have, that this login may read, newest visits first. `hasFile` says
    /// whether the file is on this phone already. Empty until uploads are on (team sync and migration 0004).
    public static func downloadsWanted(_ data: AppData, now: Date, limit: Int = 40,
                                       hasFile: (MediaUploadKind, String) -> Bool) -> [MediaDownloadItem] {
        guard isEnabled(data), let state = data.teamSync else { return [] }
        let writer = SyncWriter(state: state)
        var out: [MediaDownloadItem] = []
        func add(_ item: MediaDownloadItem) -> Bool {
            guard data.mediaDownloads.isDue(item.remotePath, now: now), !out.contains(where: { $0.remotePath == item.remotePath }) else { return true }
            out.append(item)
            return out.count < limit
        }
        for entry in data.visitLog.entries.reversed() {
            for photo in entry.record.photos where photo.sha256.count == 64 && !hasFile(.photo, photo.filename) {
                let local = URL(fileURLWithPath: photo.filename).lastPathComponent
                guard !add(MediaDownloadItem(kind: .photo, remotePath: photoPath(businessID: state.businessID, siteID: entry.record.siteID, photo: photo),
                                             localFilename: local, sha256: photo.sha256)) else { continue }
                return out
            }
        }
        let seesPrivate = writer.isOwner || writer.permissions.contains(.viewRevenue) || writer.permissions.contains(.viewQuotes)
            || writer.permissions.contains(.editQuotes)
        for site in data.sites {
            for doc in site.documents where doc.sha256.count == 64 && !hasFile(.document, doc.filename) {
                if doc.kind.isPrivate && !seesPrivate { continue }
                let local = URL(fileURLWithPath: doc.filename).lastPathComponent
                guard !add(MediaDownloadItem(kind: .document, remotePath: documentPath(businessID: state.businessID, siteID: site.id, document: doc),
                                             localFilename: local, sha256: doc.sha256)) else { continue }
                return out
            }
        }
        if state.serverLevel >= AccountSync.level && writer.mayRead(.expense) {
            for e in data.expenses.sorted(by: { $0.date > $1.date }) {
                guard let name = e.receiptPhoto, !hasFile(.receipt, name),
                      let path = receiptPath(businessID: state.businessID, expenseID: e.id, filename: name) else { continue }
                guard !add(MediaDownloadItem(kind: .receipt, remotePath: path, localFilename: URL(fileURLWithPath: name).lastPathComponent, sha256: "")) else { continue }
                return out
            }
        }
        return out
    }

    /// Whether downloaded bytes may be kept: the hash the record carries matches (receipts carry none).
    public static func downloadMatches(_ item: MediaDownloadItem, bytes: Data) -> Bool {
        guard !bytes.isEmpty, bytes.count <= item.kind.maxBytes else { return false }
        return item.sha256.isEmpty || TeamSync.hexDigest(bytes) == item.sha256
    }
}
