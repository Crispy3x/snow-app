#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// The client tracker with no setup (RidgelineCore/PortalHosting.swift). With no server of the owner's own, client pages,
// requests, truck positions and invoice emails go to the Ridgeline Ops server built into the app, with this business's
// own key. The key is registered once, on first use, from the owner's phone, and kept in the Keychain only.

extension AppModel {
    /// The Keychain entry that holds this business's id and key on the Ridgeline Ops server. Never in the data file.
    public static let portalCompanyKeyKey = "portalCompanyKey"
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

    /// Where client pages go right now: the owner's own server, the Ridgeline Ops server, or nowhere. Only the owner's
    /// phone registers a business; a crew phone signed in to the owner's team never makes one of its own.
    func portalConnection() -> PortalConnection {
        #if canImport(Security)
        let ownToken = KeychainStore.load(Self.routingTokenKey)
        #else
        let ownToken: String? = nil
        #endif
        return PortalHosting.connection(ownServerURL: data.routingServerURL, ownToken: ownToken, builtIn: PortalBuiltIn.current,
                                        companyKey: storedCompanyKey, mayRegister: data.isOwnerSession)
    }

    /// The client to publish with, registering this business on the Ridgeline Ops server first when it has no key yet.
    /// Nil when client pages are off or registering failed (it is tried again after a few minutes).
    func readyPortalClient() async -> PortalClient? {
        if let client = portalClient() { return client }
        await ensureHostedPortalKey()
        return portalClient()
    }

    /// Registers this business once and keeps its key in the Keychain. Calls that arrive while one is running wait for it.
    func ensureHostedPortalKey() async {
        guard case .hostedNeedsKey(let builtIn) = portalConnection() else { return }
        if let running = hostedRegistration { await running.value; return }
        if let failed = hostedRegistrationFailedAt, Date().timeIntervalSince(failed) < 300 { return }
        let task = Task { @MainActor in
            do {
                let company = try await PortalHosting.register(builtIn)
                #if canImport(Security)
                self.hostedRegistrationFailedAt = KeychainStore.save(company.stored, for: Self.portalCompanyKeyKey) ? nil : Date()
                #endif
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
    func portalCallFailed(_ error: Error) {
        guard (error as? PortalError) == .server(401), case .hosted = portalConnection() else { return }
        #if canImport(Security)
        KeychainStore.save("", for: Self.portalCompanyKeyKey)
        #endif
        refreshServerFlag()
    }
}
#endif
