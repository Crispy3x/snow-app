#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: the pictures of account sync. `accountPrompt` is Settings for an owner with no account yet,
/// `accountSheet` the sheet the Home banner opens, `accountSynced` Settings once everything is saved, `addMemberAccount`
/// the add-member sign-in step with the account on (and `addMemberNoAccount` without it), `crewSync` a crew phone's Home
/// with changes waiting while offline (`crewSynced` once they went out), and `teamSyncStatus` the owner's Team page with
/// when each person's phone last synced. These turn the account screens on although the build has no account server.
extension ScreenshotMode {
    static let accountSyncShots: Set<String> = ["accountPrompt", "accountSheet", "accountSynced", "addMemberAccount", "addMemberNoAccount",
                                                "crewSync", "crewSynced", "teamSyncStatus"]

    /// The account screens show in these pictures (AppModel.teamSyncAvailable).
    static var showsAccountSync: Bool {
        guard let shot else { return false }
        return accountSyncShots.contains(shot)
    }

    /// The add-member wizard opens on its sign-in step, with a name typed.
    static var addMemberStartsOnSignIn: Bool { shot == "addMemberAccount" || shot == "addMemberNoAccount" }

    @MainActor static func addAccountSyncSamples(_ model: AppModel) {
        guard let shot else { return }
        var d = model.data
        let business = UUID()
        let now = Date()
        func link(owner: Bool, memberID: UUID? = nil, login: String) -> TeamSyncState {
            var s = TeamSyncState(businessID: business, businessName: d.companyName, role: owner ? "owner" : "crewMember", memberID: memberID, login: login)
            s.serverLevel = AccountSync.level
            s.accountPulledAt = now.addingTimeInterval(-86_400)
            s.lastSyncAt = now.addingTimeInterval(-40)
            return s
        }
        func add(_ name: String, _ role: TeamRole, _ user: String) -> TeamMember? {
            var g = SystemRandomNumberGenerator()
            return try? d.addTeamMember(name: name, role: role, username: user, password: "snowday2024", now: now.addingTimeInterval(-9 * 86_400),
                                        iterations: 1_000, using: &g)
        }
        switch shot {
        case "accountSynced", "addMemberAccount":
            d.teamSync = link(owner: true, login: "owner@ridgeplow.com")
        case "crewSync", "crewSynced":
            guard let dana = add("Dana Cole", .crewMember, "dana") else { break }
            if let i = d.team.firstIndex(where: { $0.id == dana.id }) { d.team[i].status = .active; d.team[i].joinedAt = now.addingTimeInterval(-8 * 86_400) }
            for i in d.jobs.indices where Calendar.current.isDateInToday(d.jobs[i].start) { d.jobs[i].assigneeIDs = [dana.id] }
            d.teamSync = link(owner: false, memberID: dana.id, login: "dana")
            d.session = AppSession(role: .employee, memberID: dana.id, startedAt: now)
            if shot == "crewSync" {
                d.teamSync?.lastSyncAt = now.addingTimeInterval(-26 * 60)
                _ = try? d.clockIn(member: "Dana Cole", memberID: dana.id, now: now.addingTimeInterval(-50 * 60))
            }
        case "teamSyncStatus":
            var state = link(owner: true, login: "owner@ridgeplow.com")
            let people: [(String, TeamRole, String, Double?)] = [("Dana Cole", .crewLead, "dana", 3 * 60), ("Luis Ortega", .crewMember, "luis", 26 * 3_600),
                                                                 ("Sam Patel", .crewMember, "sam", nil)]
            for p in people {
                guard let m = add(p.0, p.1, p.2) else { continue }
                state.cloudLogins[m.id.uuidString] = p.2
                if let ago = p.3 { state.memberLastSeen[m.id.uuidString] = now.addingTimeInterval(-ago) }
            }
            d.teamSync = state
            TeamSync.applyLastSeen(state.memberLastSeen.compactMap { key, seen in UUID(uuidString: key).map { TeamLastSeen(memberID: $0, lastSeenAt: seen) } }, to: &d)
        default:
            break
        }
        model.data = d
        let runtime = model.teamSyncRuntime
        runtime.signedIn = d.teamSync != nil
        if shot == "crewSync" {
            runtime.offline = true
            runtime.pending = 3
        }
    }

    @MainActor @ViewBuilder static func accountSyncView(_ model: AppModel) -> some View {
        switch shot {
        case "accountPrompt", "accountSynced": NavigationStack { SettingsView() }
        case "accountSheet": AccountSignInSheet()
        case "addMemberAccount", "addMemberNoAccount": AddMemberSheet()
        case "crewSync", "crewSynced": NavigationStack { HomeView(startTour: {}, openScreen: { _ in }, openSmartRoute: {}).pageBackground() }
        case "teamSyncStatus": NavigationStack { TeamView().pageBackground() }
        default: EmptyView()
        }
    }
}
#endif
