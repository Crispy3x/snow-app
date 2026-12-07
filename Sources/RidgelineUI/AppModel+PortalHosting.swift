#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// The client tracker with no setup (RidgelineCore/PortalHosting.swift). With no server of the owner's own, client pages,
// requests, truck positions and invoice emails go to the Ridgeline Ops server built into the app, with this business's
// own key. The key is registered once, on first use, from the owner's phone, and kept in the Keychain only.
//
// With team sync on, the rest of the team needs no setup (table portal_keys, supabase/CONTRACT.md): the owner's phone
// puts the business key where only the owner's login can read it (their other phones and iPads use the same business
// and adopt its page links), and mints one crew key per team member who logs visits. A crew key may only send truck
// positions and live arrival times. Row security shows it only to that member while they are active, and the owner's
// phone revokes it on the server when they are switched off, removed or lose the permission.

extension AppModel {
    /// The Keychain entry that holds this business's id and key on the Ridgeline Ops server. Never in the data file.
    public static let portalCompanyKeyKey = "portalCompanyKey"
    /// The Keychain entry that holds this crew phone's key from the owner (team sync). Never in the data file.
    public static let portalCrewKeyKey = "portalCrewKey"
    static let noPortalText = "Client pages are not available right now. Check your connection, or your server in Settings."

    /// This business's key on the Ridgeline Ops server, if it has one.
    var storedCompanyKey: PortalCompanyKey? {
        #if canImport(Security)
        guard let text = KeychainStore.load(Self.portalCompanyKeyKey), !text.isEmpty else { return nil }
        return PortalCompanyKey(stored: text)
        #else
        return nil
        #endif
    }

    /// The crew key the owner's phone shared with this team member, if any.
    var storedCrewKey: PortalCompanyKey? {
        #if canImport(Security)
        guard let text = KeychainStore.load(Self.portalCrewKeyKey), !text.isEmpty else { return nil }
        return PortalCompanyKey(stored: text)
        #else
        return nil
        #endif
    }

    @discardableResult
    private func keepInKeychain(_ key: PortalCompanyKey?, as name: String) -> Bool {
        #if canImport(Security)
        return KeychainStore.save(key?.stored ?? "", for: name)
        #else
        return false
        #endif
    }

    /// Signing out of the team, being switched off, or deleting the account: this phone stops sending as the business.
    func forgetCrewKey() {
        guard storedCrewKey != nil else { return }
        keepInKeychain(nil, as: Self.portalCrewKeyKey)
        refreshServerFlag()
    }

    /// Where client pages go right now: the owner's own server, the Ridgeline Ops server, or nowhere. Only the owner's
    /// phone registers a business; a crew phone signed in to the owner's team never makes one of its own.
    func portalConnection() -> PortalConnection {
        #if canImport(Security)
        let ownToken = KeychainStore.load(Self.routingTokenKey)
        #else
        let ownToken: String? = nil
        #endif
        return PortalHosting.connection(ownServerURL: data.routingServerURL, ownToken: ownToken, builtIn: PortalBuiltIn.current,
                                        companyKey: storedCompanyKey, mayRegister: data.isOwnerSession,
                                        crewKey: teamSyncOn && !data.isOwnerSession ? storedCrewKey : nil)
    }

    /// The client to publish with, registering this business on the Ridgeline Ops server first when it has no key yet.
    /// Nil when client pages are off or registering failed (it is tried again after a few minutes).
    func readyPortalClient() async -> PortalClient? {
        if let client = portalClient() { return client }
        await ensureHostedPortalKey()
        return portalClient()
    }

    /// The client for truck positions and live times, registering first on the owner's phone like `readyPortalClient()`.
    func readyTruckClient() async -> PortalClient? {
        if let client = truckClient() { return client }
        await ensureHostedPortalKey()
        return truckClient()
    }

    /// Registers this business once and keeps its key in the Keychain. Calls that arrive while one is running wait for it.
    func ensureHostedPortalKey() async {
        guard case .hostedNeedsKey(let builtIn) = portalConnection() else { return }
        if let running = hostedRegistration { await running.value; return }
        if let failed = hostedRegistrationFailedAt, Date().timeIntervalSince(failed) < 300 { return }
        let task = Task { @MainActor in
            do {
                // With team sync, another device of the owner may have registered the business already: use that one.
                let shared = await self.ownerTeamCloud()
                if case let (cloud, businessID)? = shared {
                    let rows = try await cloud.portalKeys(businessID: businessID)
                    if let company = rows.first(where: { $0.slot == PortalTeamKeys.ownerSlot })?.company {
                        self.hostedRegistrationFailedAt = self.keepInKeychain(company, as: Self.portalCompanyKeyKey) ? nil : Date()
                        self.refreshServerFlag()
                        await self.adoptServerPages()
                        return
                    }
                }
                let company = try await PortalHosting.register(builtIn)
                self.hostedRegistrationFailedAt = self.keepInKeychain(company, as: Self.portalCompanyKeyKey) ? nil : Date()
                if case let (cloud, businessID)? = shared {
                    _ = try? await cloud.putPortalKey(PortalKeyRow(businessID: businessID, slot: PortalTeamKeys.ownerSlot, company: company))
                }
            } catch {
                self.hostedRegistrationFailedAt = Date()
            }
            self.refreshServerFlag()
        }
        hostedRegistration = task
        await task.value
        hostedRegistration = nil
    }

    /// The Ridgeline Ops server no longer knows this business's key (it was forgotten after a season with no pages, or
    /// replaced): drop it, so the next publish registers again.
    /// A crew phone whose key was revoked drops it too; the next team sync brings a new one if the owner made one.
    func portalCallFailed(_ error: Error) {
        FeedbackCenter.shared.record(.actionFailed(action: "client pages"))   // FeedbackViews.swift: on-device only
        guard (error as? PortalError) == .server(401) else { return }
        switch portalConnection() {
        case .hosted(_, let company):
            keepInKeychain(nil, as: Self.portalCompanyKeyKey)
            // The team's shared copy is the same dead key: take it out, so the next publish registers a new business
            // instead of picking it up again.
            Task { @MainActor in
                guard case let (cloud, businessID)? = await self.ownerTeamCloud(),
                      let rows = try? await cloud.portalKeys(businessID: businessID),
                      rows.first(where: { $0.slot == PortalTeamKeys.ownerSlot })?.company == company else { return }
                _ = try? await cloud.deletePortalKey(businessID: businessID, slot: PortalTeamKeys.ownerSlot)
            }
        case .hostedCrew: keepInKeychain(nil, as: Self.portalCrewKeyKey)
        default: return
        }
        refreshServerFlag()
    }

    // MARK: sharing with the team

    /// The team sync link when this device is the owner's and signed in to team sync.
    private func ownerTeamCloud() async -> (TeamCloud, UUID)? {
        guard teamSyncOn, data.isOwnerSession, let state = data.teamSync, state.isOwner, let cloud = teamCloud(),
              await cloud.isSignedIn else { return nil }
        return (cloud, state.businessID)
    }

    /// On another device of the owner: take the page links the business already has on the server, so each property keeps
    /// one link.
    func adoptServerPages() async {
        guard let client = portalClient(), let pages = try? await client.pages(), !pages.isEmpty else { return }
        mutateQuietly { _ = $0.adoptPortalPages(pages) }
    }

    /// After each team sync round (AppModel+TeamSync.swift). Best effort: anything that fails is tried again next round.
    /// Only on the Ridgeline Ops server; an owner's own server is left alone.
    func syncPortalKeysWithTeam(_ cloud: TeamCloud) async {
        guard let state = data.teamSync, let builtIn = PortalBuiltIn.current,
              data.routingServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let businessID = state.businessID
        if state.isOwner {
            guard data.isOwnerSession else { return }
            await shareOwnerKeys(cloud, businessID: businessID, builtIn: builtIn)
        } else if let memberID = state.memberID {
            // Row security returns this member's own row, and nothing once they are switched off or may not log visits.
            guard let rows = try? await cloud.portalKeys(businessID: businessID) else { return }
            let slot = PortalTeamKeys.slot(for: memberID)
            let mine = rows.first { $0.slot == slot }?.company
            if mine != storedCrewKey { keepInKeychain(mine, as: Self.portalCrewKeyKey) }
        }
        refreshServerFlag()
    }

    /// Owner: the business key goes in the owner slot (the copy already there wins, so all the owner's devices agree on
    /// one business), then each crew key is minted, or revoked and deleted, to match the team.
    private func shareOwnerKeys(_ cloud: TeamCloud, businessID: UUID, builtIn: PortalBuiltIn) async {
        guard let rows = try? await cloud.portalKeys(businessID: businessID) else { return }
        let shared = rows.first { $0.slot == PortalTeamKeys.ownerSlot }?.company
        var current = storedCompanyKey
        if let shared, shared != current {
            guard keepInKeychain(shared, as: Self.portalCompanyKeyKey) else { return }
            current = shared
            refreshServerFlag()
            await adoptServerPages()
        } else if shared == nil, let mine = current {
            let row = PortalKeyRow(businessID: businessID, slot: PortalTeamKeys.ownerSlot, company: mine)
            guard (try? await cloud.putPortalKey(row)) != nil else { return }
        }
        // Nothing registered yet: the first publish registers the business and shares it (ensureHostedPortalKey).
        guard let company = current else { return }
        let client = PortalClient(baseURL: builtIn.baseURL, token: company.key)
        guard let labels = try? await client.crewKeyLabels() else { return }
        let plan = PortalTeamKeys.plan(wanted: PortalTeamKeys.wantedSlots(team: data.team), serverLabels: Set(labels),
                                       cloudSlots: Set(rows.map(\.slot)))
        for slot in plan.mint {
            guard let crew = try? await client.mintCrewKey(label: slot) else { continue }
            _ = try? await cloud.putPortalKey(PortalKeyRow(businessID: businessID, slot: slot, company: crew))
        }
        for slot in plan.revoke { _ = try? await client.revokeCrewKey(label: slot) }
        for slot in plan.deleteRows { _ = try? await cloud.deletePortalKey(businessID: businessID, slot: slot) }
    }
}
#endif
