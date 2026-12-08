#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Account sync on each phone (AccountSync.swift has the rules): the "Synced / Waiting to sync / Offline" status, retries
/// with a growing wait while offline, quick sending after field work, files that came from another phone, when each
/// person's phone last reached the account, and signing the owner in with Apple or bringing a business back to a new phone.
extension AppModel {
    // MARK: status

    /// What the account card and the crew's status row show.
    public var accountSyncStatus: AccountSyncStatus {
        let link = data.teamSync
        let files = data.uploadQueue.pendingCount
        return AccountSyncStatus.make(linked: link != nil, signedIn: teamSyncRuntime.signedIn, busy: teamSyncRuntime.busy,
                                      offline: teamSyncRuntime.offline, pending: teamSyncRuntime.pending + files,
                                      lastSyncAt: link?.lastSyncAt, lastError: link?.lastError, now: Date())
    }

    /// Recounts the changes not on the account yet, off the main thread, shortly after a save.
    func refreshTeamPendingSoon(after seconds: Double = 0.8) {
        guard ScreenshotMode.shot == nil else { return }    // the pictures set their own numbers
        guard data.teamSync != nil else { teamSyncRuntime.pending = 0; return }
        teamSyncRuntime.pendingTask?.cancel()
        teamSyncRuntime.pendingTask = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            let snapshot = self.data
            let count = await Task.detached(priority: .utility) { TeamSync.pendingChangeCount(snapshot) }.value
            guard !Task.isCancelled else { return }
            self.teamSyncRuntime.pending = count
        }
    }

    /// After a failed round: try again by itself, waiting longer each time (30 s up to 5 min). A change, "Sync now" or
    /// coming back to the app tries sooner.
    func scheduleTeamSyncRetry() {
        guard data.teamSync != nil, teamSyncRuntime.signedIn else { return }
        scheduleTeamSync(after: TeamSync.retryDelay(afterFailures: teamSyncRuntime.failures))
    }

    nonisolated static func isOfflineError(_ error: Error) -> Bool {
        if let cloud = error as? TeamCloudError { return cloud == .offline }
        return error is URLError
    }

    /// Clock in or out, a visit or a timesheet sent in: goes out after 1 second instead of 5.
    func fieldWorkDelay() -> Double {
        let now = TeamSync.fieldPulse(data)
        defer { lastFieldPulse = now }
        return TeamSync.sendDelay(before: lastFieldPulse, after: now)
    }

    // MARK: presence (migration 0008)

    /// A crew phone says it reached the account; the owner's phone (or a manager's) reads when each person's phone last
    /// did, about every 2 minutes. Skipped quietly on a server without migration 0008.
    func noteTeamPresence(_ cloud: TeamCloud, businessID: UUID) async {
        guard let state = data.teamSync, state.serverLevel >= AccountSync.level else { return }
        if !state.isOwner { await cloud.noteSeen(businessID: businessID) }
        guard TeamSync.writer(for: data).permissions.contains(.manageTeam) || state.isOwner else { return }
        if let last = teamSyncRuntime.lastSeenFetchedAt, Date().timeIntervalSince(last) < 120 { return }
        teamSyncRuntime.lastSeenFetchedAt = Date()
        guard let rows = try? await cloud.teamLastSeen(businessID: businessID) else { return }
        // An ordinary edit: a person who was "Invited" becomes "Active", and that change syncs like any other.
        var copy = data
        TeamSync.applyLastSeen(rows, to: &copy)
        guard copy != data, data.teamSync?.businessID == businessID else { return }
        let teamChanged = copy.team != data.team
        if teamChanged {
            data = copy
            save()
        } else {
            mutateQuietly { $0 = copy }
        }
    }

    // MARK: downloads (a new phone, a reinstall, or files from another phone)

    /// Downloads the photos, documents and receipts this phone refers to but does not have, a few each round.
    func runMediaDownloads(_ cloud: TeamCloud) async {
        guard !mediaDownloadsRunning, MediaUploads.isEnabled(data), photoStorage != nil || documentStorage != nil else { return }
        mediaDownloadsRunning = true
        defer { mediaDownloadsRunning = false }
        let wanted = MediaUploads.downloadsWanted(data, now: Date(), limit: 12) { kind, name in self.hasLocalMediaFile(kind, name) }
        for item in wanted {
            guard let url = localMediaURL(item.kind, item.localFilename) else { continue }
            let outcome = await cloud.downloadObject(bucket: item.bucket, path: item.remotePath)
            switch outcome {
            case .downloaded(let bytes):
                guard MediaUploads.downloadMatches(item, bytes: bytes) else {
                    mutateQuietly { $0.mediaDownloads.noteFailure(item.remotePath, error: "The file did not match its record.", now: Date()) }
                    continue
                }
                let wrote: Bool = await Task.detached(priority: .utility) {
                    do {
                        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: url, options: .atomic)
                        return true
                    } catch { return false }
                }.value
                mutateQuietly { d in
                    if wrote { d.mediaDownloads.noteSuccess(item.remotePath) }
                    else { d.mediaDownloads.noteFailure(item.remotePath, error: "There was no room to save the file.", now: Date()) }
                }
            case .missing:
                mutateQuietly { $0.mediaDownloads.noteFailure(item.remotePath, error: "Not uploaded yet from the other phone.", now: Date()) }
            case .notAllowed:
                mutateQuietly { d in
                    for _ in 0..<MediaDownloadState.maxAttempts { d.mediaDownloads.noteFailure(item.remotePath, error: "This login may not open it.", now: Date()) }
                }
            case .failed(let why):
                mutateQuietly { $0.mediaDownloads.noteFailure(item.remotePath, error: why, now: Date()) }
            }
        }
    }

    /// "Try again" for files that could not be downloaded.
    public func retryFailedDownloads() {
        mutateQuietly { $0.mediaDownloads.retryAll(now: Date()) }
        scheduleTeamSync(after: 0.5)
    }

    // MARK: the owner's account

    /// The owner links this phone to an account with Sign in with Apple (the account is made on first use) and sends
    /// everything up. Needs the Apple provider on in the Supabase project; if it is off, the message says to use email.
    public func linkAccountWithApple(idToken: String, rawNonce: String, email: String) async -> String? {
        guard let cloud = teamCloud() else { return "Accounts are not available in this version of the app." }
        guard data.isOwnerSession, !previewingEmployee, data.teamSync?.isOwner ?? true else { return "Only the owner can do this." }
        guard !teamSyncRuntime.busy else { return "Syncing. Try again in a moment." }
        teamSyncRuntime.busy = true
        var problem: String?
        do {
            try await cloud.signInWithApple(idToken: idToken, nonce: rawNonce)
            let login = email.isEmpty ? (data.account?.email.isEmpty == false ? data.account!.email : "Apple ID") : LoginRules.normalizedUsername(email)
            problem = try await adoptOwnerBusiness(cloud, login: login)
        } catch {
            problem = teamCloudMessage(error)
        }
        teamSyncRuntime.busy = false
        if problem == nil { await syncTeamNow() }
        return problem
    }

    /// A new or reinstalled phone: signs in to the owner's account and brings the business back. Nothing on this phone is
    /// lost: what is here is merged with the account (TeamSync.swift). If signing in fails, the phone is left as it was.
    public func restoreFromAccount(email: String, password: String) async -> String? {
        let hadSession = data.session != nil
        if !hadSession, let problem = startOwnerWithoutAccount() { return problem }
        if let problem = await turnOnTeamSync(email: email, password: password) {
            if !hadSession { edit { $0.session = nil } }
            return problem
        }
        // The same email and password open the owner screen on this phone too.
        if !data.hasOwnerLogin && !data.ownerIsProtected {
            _ = createOwnerLogin(email: email, password: password, signIn: false)
        }
        return nil
    }

    /// The Home banner asking the owner to save their business to an account.
    public var showsAccountPrompt: Bool {
        teamSyncAvailable && data.teamSync == nil && data.isOwnerSession && !previewingEmployee && !isHintDismissed("accountPrompt")
    }
}
#endif
