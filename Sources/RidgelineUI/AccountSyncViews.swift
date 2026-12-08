#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif

/// Account sync screens (AccountSync.swift, AppModel+AccountSync.swift). All hidden when the app was built without an
/// account server, so the app looks exactly as before.

extension AccountSyncStatus.Tone {
    var color: Color {
        switch self {
        case .good: return .green
        case .waiting: return .orange
        case .problem: return .red
        case .off: return .secondary
        }
    }
}

/// "Synced", "Waiting to sync", "Offline" with one plain line under it. Large and readable with gloves on.
struct AccountStatusRow: View {
    let status: AccountSyncStatus

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: status.icon)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(status.tone.color)
                .frame(width: 44, height: 44)
                .background(status.tone.color.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(status.title).font(.title3.weight(.semibold))
                Text(status.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The owner's account card, at the top of Settings and in the first-run setup: asks to save the business to an account
/// when there is none, then shows whether everything is saved.
struct AccountBackupCard: View {
    @Environment(AppModel.self) private var model
    var title: String? = "Account"

    private var visible: Bool {
        model.teamSyncAvailable && model.data.isOwnerSession && !model.previewingEmployee && (model.data.teamSync?.isOwner ?? true)
    }

    var body: some View {
        if visible {
            if model.data.teamSync == nil {
                CardGroup(title: title, footer: "Your email and password, or your Apple ID, open the same business on any phone. Crew phones only ever get the jobs and clients you allow, never prices.") {
                    AccountStatusRow(status: model.accountSyncStatus)
                    AccountSignInForm(mode: .create)
                }
            } else if !model.teamSyncRuntime.signedIn && !model.teamSyncRuntime.busy {
                CardGroup(title: title) {
                    AccountStatusRow(status: model.accountSyncStatus)
                    AccountSignInForm(mode: .again)
                }
            } else {
                CardGroup(title: title, footer: "Clients, jobs, visits, photos, invoices, expenses and receipts, timesheets and your settings are saved to your account. Your passwords and this phone's own choices stay on this phone.") {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        AccountStatusRow(status: model.accountSyncStatus)
                    }
                    if let login = model.data.teamSync?.login, !login.isEmpty { FactRow(label: "Signed in as", value: login) }
                    TeamUploadStatusRows()
                    AccountDownloadRows()
                    SecondaryActionButton(title: model.teamSyncRuntime.busy ? "Syncing…" : "Sync now", icon: "arrow.triangle.2.circlepath") {
                        Task { await model.syncTeamNow() }
                    }
                    .disabled(model.teamSyncRuntime.busy)
                }
            }
        }
    }
}

/// Files from other phones that could not be downloaded, with Try again.
struct AccountDownloadRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let stuck = model.data.mediaDownloads.stuckCount
        if stuck > 0 {
            FactRow(label: "Files from other phones", value: stuck == 1 ? "1 not downloaded" : "\(stuck) not downloaded")
            SecondaryActionButton(title: "Try the downloads again", icon: "arrow.clockwise") { model.retryFailedDownloads() }
        }
    }
}

/// Email and password (and Sign in with Apple) for the owner's account: create one, sign in again, or bring a business
/// back to a new phone.
struct AccountSignInForm: View {
    enum Mode { case create, again, restore }
    @Environment(AppModel.self) private var model
    let mode: Mode
    var onDone: (() -> Void)?
    @State private var email = ""
    @State private var password = ""
    @State private var problem: String?
    @State private var working = false
    @State private var prefilled = false
    #if canImport(AuthenticationServices)
    @State private var nonce = ""
    #endif

    private var buttonTitle: String {
        if working { return mode == .restore ? "Bringing it back…" : "Signing in…" }
        switch mode {
        case .create: return "Save to my account"
        case .again: return "Sign in"
        case .restore: return "Sign in and bring it back"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PillField(label: "Email", placeholder: "name@company.com", text: $email, kind: .email)
            TeamSyncPasswordField(label: "Password", placeholder: mode == .create ? "At least \(LoginRules.minPasswordLength) characters" : "Password", text: $password)
            PrimaryActionButton(title: buttonTitle, icon: "icloud.and.arrow.up") { submit() }
                .disabled(working || email.isEmpty || password.isEmpty)
                .opacity(working || email.isEmpty || password.isEmpty ? 0.4 : 1)
            if mode == .create {
                Text("New here? This makes your account. Already have one? The same email and password sign you in, and what is on this phone is added to it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #if canImport(AuthenticationServices)
            if mode != .restore && ScreenshotMode.shot == nil {
                SignInWithAppleButton(.continue, onRequest: { request in
                    request.requestedScopes = [.fullName, .email]
                    nonce = UUID().uuidString + UUID().uuidString
                    request.nonce = SHA256.hash(Array(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
                }, onCompletion: handleApple)
                .frame(height: 52)
            }
            #endif
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
            }
        }
        .onAppear {
            guard !prefilled else { return }
            prefilled = true
            let account = model.data.account?.email ?? ""
            email = model.data.teamSync?.login ?? model.data.ownerEmail ?? account
            if email == "Apple ID" { email = "" }
        }
    }

    private func submit() {
        working = true
        problem = nil
        let mail = email, secret = password
        Task { @MainActor in
            problem = mode == .restore ? await model.restoreFromAccount(email: mail, password: secret)
                                       : await model.turnOnTeamSync(email: mail, password: secret)
            working = false
            if problem == nil { password = ""; onDone?() }
        }
    }

    #if canImport(AuthenticationServices)
    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
                problem = "Apple did not send a sign-in. Try again, or use your email and a password."
                return
            }
            if model.data.account == nil {
                let name = PersonNameComponentsFormatter().string(from: credential.fullName ?? PersonNameComponents())
                _ = model.signIn(appleUserID: credential.user, name: name, email: credential.email ?? "")
            }
            working = true
            problem = nil
            let raw = nonce, mail = credential.email ?? ""
            Task { @MainActor in
                problem = await model.linkAccountWithApple(idToken: token, rawNonce: raw, email: mail)
                working = false
                if problem == nil { onDone?() }
            }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                problem = "Apple sign-in did not work. Try again, or use your email and a password."
            }
        }
    }
    #endif
}

/// The owner's Home banner: save the business to an account. Closing it hides it; Settings keeps the card.
struct AccountPromptBanner: View {
    @Environment(AppModel.self) private var model
    @State private var showSheet = false

    var body: some View {
        if model.showsAccountPrompt {
            BannerRow(icon: "icloud.and.arrow.up", title: "Save your business to an account", onClose: { model.dismissHint("accountPrompt") }) {
                showSheet = true
            }
            .sheet(isPresented: $showSheet) { AccountSignInSheet() }
        }
    }
}

/// The account sign-in as its own sheet (from the Home banner).
struct AccountSignInSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Your account").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(footer: "Right now your records are only on this phone. If it breaks or is lost, they are gone. With an account they are saved online and come back when you sign in on a new phone. Your team's phones send their hours, visits and photos to it too.") {
                    AccountStatusRow(status: model.accountSyncStatus)
                    AccountSignInForm(mode: .create) { dismiss() }
                }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// For a crew member on their own phone: is what they did on the boss's phone yet? On Home and the time clock.
struct CrewSyncStatusCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.teamSyncAvailable, let link = model.data.teamSync, !link.isOwner, !model.data.isOwnerSession {
            Card(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        AccountStatusRow(status: model.accountSyncStatus)
                    }
                    if model.accountSyncStatus.tone != .good && model.teamSyncRuntime.signedIn {
                        SecondaryActionButton(title: model.teamSyncRuntime.busy ? "Syncing…" : "Send now", icon: "arrow.up.circle") {
                            Task { await model.syncTeamNow() }
                        }
                        .disabled(model.teamSyncRuntime.busy)
                    }
                }
            }
        }
    }
}
#endif
