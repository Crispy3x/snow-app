#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Clock in and out by name and 4-digit PIN (ClockPIN.swift).
///
/// - On the owner's phone (also used as a shared crew phone): pick a name, type that person's PIN, then clock in or out.
///   The phone goes back to the name list after each punch, so the next person can use it.
/// - The owner taps their own name and types their own PIN, if they set one in Team. Without one, or with nobody else who
///   can use the clock (Solo plan), the owner clocks in with one tap.
/// - A signed-in employee sees only their own name. If the owner set their PIN on this phone, they type it too;
///   otherwise their own sign-in is enough (a PIN hash only reaches phones that manage the team).
struct TimeClockView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("crewMemberName") private var ownerName = ""
    @State private var siteID: UUID?
    @State private var message: String?
    @State private var picked: Puncher?
    @State private var unlockedID: UUID?
    @State private var ownerUnlocked = false
    @State private var digits = ""
    @State private var shakes = 0
    @State private var wrongNote: String?
    @State private var search = ""
    @State private var problem: String?

    enum Puncher: Hashable { case owner, member(UUID) }

    private var signedInMember: TeamMember? { model.data.currentMember }
    private var isOwnerSide: Bool { signedInMember == nil }

    /// People who may punch the clock, in name order.
    private var clockable: [TeamMember] {
        model.data.team.filter { $0.status != .disabled && $0.permissions.contains(.useTimeClock) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Who this phone is punching for right now.
    private var current: Puncher? {
        if let m = signedInMember { return .member(m.id) }
        if let picked { return picked }
        return clockable.isEmpty ? .owner : nil
    }

    private var accountName: String { model.data.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    private func member(_ p: Puncher?) -> TeamMember? {
        guard case .member(let id) = p else { return nil }
        return model.data.team.first { $0.id == id }
    }

    /// The name the shift is saved under: the team member's name, or the owner's.
    private func clockName(_ p: Puncher?) -> String {
        switch p {
        case .owner: return (accountName.isEmpty ? ownerName : accountName).trimmingCharacters(in: .whitespacesAndNewlines)
        case .member: return member(p)?.name ?? ""
        case nil: return ""
        }
    }

    /// True once the person has proved who they are on this phone.
    private func unlocked(_ p: Puncher?) -> Bool {
        switch p {
        case .owner: return !model.data.ownerNeedsClockPIN || ownerUnlocked
        case .member(let id):
            guard let m = member(p) else { return false }
            if !m.hasClockPIN { return signedInMember?.id == id }   // signed in as themselves
            return unlockedID == id
        case nil: return false
        }
    }

    private func openEntry(_ name: String) -> TimeEntry? {
        name.isEmpty ? nil : model.data.timeEntries.first { $0.memberName == name && $0.end == nil }
    }

    /// Open shifts first, so one never scrolls out of view, then the most recent.
    /// An employee who may not see the team sees only their own shifts.
    private var recent: [TimeEntry] {
        var all = model.data.timeEntries
        if let me = signedInMember, !model.data.can(.viewTeam) {
            let name = me.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            all = all.filter { $0.memberName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name }
        }
        let open = all.filter { $0.end == nil }.sorted { $0.start > $1.start }
        let closed = all.filter { $0.end != nil }.sorted { $0.start > $1.start }
        return Array((open + closed).prefix(20))
    }

    private func siteName(_ id: UUID?) -> String { model.data.sites.first { $0.id == id }?.address ?? "General" }

    var body: some View {
        ScreenStack {
            AppPage {
                if let p = current {
                    if unlocked(p) {
                        punchCard(p)
                    } else {
                        pinCard(p)
                    }
                } else {
                    namePicker
                }
                if let message {
                    Label(message, systemImage: "checkmark.circle.fill").font(.callout.weight(.medium)).foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                }
                recentCard
            }
            .navigationTitle("Time clock")
        }
        .sensoryFeedback(.error, trigger: shakes)
        .onAppear(perform: screenshotSetup)
    }

    // MARK: 1. Who is clocking in

    private var namePicker: some View {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let people = clockable.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        let ownerLabel = clockName(.owner).isEmpty ? "Owner" : clockName(.owner)
        return VStack(alignment: .leading, spacing: 12) {
            if clockable.count > 6 { SearchField(prompt: "Find your name", text: $search) }
            CardGroup(title: "Who is clocking in?", footer: "Tap your name, then type your 4-digit PIN.") {
                ForEach(Array(people.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { RowDivider() }
                    nameRow(icon: "person.fill", title: m.name, detail: statusText(m.name, fallback: m.hasClockPIN ? nil : "No PIN yet")) { pick(.member(m.id)) }
                }
                if people.isEmpty {
                    Text("Nobody matches \"\(search)\".").foregroundStyle(.secondary)
                }
                if q.isEmpty || ownerLabel.lowercased().contains(q) {
                    RowDivider()
                    nameRow(icon: "crown.fill", title: clockName(.owner).isEmpty ? "Owner" : "\(ownerLabel) (owner)", detail: statusText(clockName(.owner), fallback: model.data.ownerNeedsClockPIN ? nil : "No PIN set")) { pick(.owner) }
                }
            }
        }
    }

    private func statusText(_ name: String, fallback: String?) -> String? {
        guard let open = openEntry(name) else { return fallback }
        return "On the clock since \(open.start.formatted(date: .omitted, time: .shortened))"
    }

    private func nameRow(icon: String, title: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) { CardLinkRow(icon: icon, title: title, detail: detail) }
            .buttonStyle(.plain)
    }

    private func pick(_ p: Puncher) {
        message = nil
        problem = nil
        wrongNote = nil
        digits = ""
        unlockedID = nil
        ownerUnlocked = false
        siteID = nil
        picked = p
    }

    private func backToNames() {
        picked = nil
        unlockedID = nil
        ownerUnlocked = false
        digits = ""
        wrongNote = nil
        search = ""
    }

    @ViewBuilder private var notYouButton: some View {
        if isOwnerSide && !clockable.isEmpty {
            SecondaryActionButton(title: "Not you? Pick another name", icon: "chevron.left") { backToNames() }
        }
    }

    // MARK: 2. PIN

    @ViewBuilder private func pinCard(_ p: Puncher) -> some View {
        if p == .owner, let owner = model.data.ownerClockPIN {
            keypadCard(title: "Hi, \(clockName(.owner).isEmpty ? "owner" : clockName(.owner))", name: clockName(.owner), lock: owner.lockout) { typed in
                react(model.checkOwnerClockPIN(typed)) { ownerUnlocked = true }
            }
        } else if let m = member(p) {
            if !m.hasClockPIN {
                CardGroup(title: m.name) {
                    Label("Ask your owner to set your PIN.", systemImage: "lock.circle").font(.title3.weight(.medium))
                    if model.data.can(.manageTeam) {
                        Text("Set it in Team, \(m.name), Time clock PIN.").font(.footnote).foregroundStyle(.secondary)
                    }
                    notYouButton
                }
            } else {
                keypadCard(title: "Hi, \(m.name)", name: m.name, lock: m.pinLockout) { typed in
                    react(model.checkClockPIN(typed, forMember: m.id)) { unlockedID = m.id }
                }
            }
        }
    }

    private func keypadCard(title: String, name: String, lock: PINLockout?, onTyped: @escaping (String) -> Void) -> some View {
        CardGroup(title: title) {
            TimelineView(.periodic(from: Date(), by: 1)) { context in
                let state = lock ?? PINLockout()
                let locked = state.isLocked(now: context.date)
                VStack(spacing: 18) {
                    Text(locked ? "PIN locked" : "Enter your PIN").font(.title3.weight(.semibold))
                    if let open = openEntry(name) {
                        Text("On the clock since \(open.start.formatted(date: .omitted, time: .shortened))").font(.callout).foregroundStyle(.secondary)
                    }
                    PINDots(digits: digits, shakes: shakes)
                    if locked {
                        Text("Too many wrong tries. Try again in \(Self.clockText(state.secondsLeft(now: context.date))).")
                            .font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center)
                    } else if let wrongNote {
                        Text(wrongNote).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                    PINKeypad(digits: $digits, disabled: locked, onComplete: onTyped)
                }
                .frame(maxWidth: .infinity)
            }
            notYouButton
        }
    }

    private func react(_ result: PINCheck, unlock: () -> Void) {
        switch result {
        case .ok:
            unlock()
            wrongNote = nil
        case .wrong(let left):
            wrongNote = "Wrong PIN. \(left) \(left == 1 ? "try" : "tries") left."
            shakes += 1
        case .locked:
            wrongNote = nil
            shakes += 1
        case .noPIN:
            wrongNote = nil
        }
        digits = ""
    }

    static func clockText(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: 3. Clock in or out

    @ViewBuilder private func punchCard(_ p: Puncher) -> some View {
        let name = clockName(p)
        let open = openEntry(name)
        CardGroup(title: open == nil ? "Ready to start" : "On the clock") {
            if p == .owner && accountName.isEmpty {
                PillField(label: "Your name", placeholder: "Name", text: $ownerName)
            } else {
                FactRow(label: "Name", value: name)
            }
            if let open {
                RowDivider()
                FactRow(label: "Job", value: siteName(open.siteID))
                TimelineView(.periodic(from: Date(), by: 60)) { context in
                    FactRow(label: "Since", value: "\(open.start.formatted(date: .omitted, time: .shortened)), \(String(format: "%.2f", open.hours(now: context.date))) h")
                }
                PrimaryActionButton(title: "Clock out", icon: "stop.fill") { punch(p, name: name, clockIn: false) }
            } else {
                PillMenu(label: "Job", options: [(UUID?.none, "General")] + model.data.sites.map { (UUID?.some($0.id), $0.address) }, selection: $siteID)
                PrimaryActionButton(title: "Clock in", icon: "play.fill") { punch(p, name: name, clockIn: true) }
                    .disabled(name.isEmpty)
                    .opacity(name.isEmpty ? 0.5 : 1)
            }
            notYouButton
        }
    }

    private func punch(_ p: Puncher, name: String, clockIn: Bool) {
        let now = Date()
        let error = model.edit {
            if clockIn { try $0.clockIn(member: name, siteID: siteID, now: now) } else { try $0.clockOut(member: name, now: now) }
        }
        problem = error
        if error != nil { message = nil; return }
        message = "\(name) clocked \(clockIn ? "in" : "out") at \(now.formatted(date: .omitted, time: .shortened))."
        // The next punch needs the PIN again. On the shared phone, go back to the name list for the next person.
        if case .member = p { unlockedID = nil } else { ownerUnlocked = false }
        if isOwnerSide && !clockable.isEmpty { backToNames() }
    }

    // MARK: recent shifts

    @ViewBuilder private var recentCard: some View {
        if recent.isEmpty {
            EmptyCard(icon: "clock", title: "No time recorded yet", message: "Clock in to start your first shift.")
        } else {
            CardGroup(title: "Recent") {
                ForEach(Array(recent.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { RowDivider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.memberName).font(.headline)
                            Spacer()
                            TimelineView(.periodic(from: Date(), by: 60)) { context in
                                Text("\(entry.hours(now: context.date), specifier: "%.2f") h").fontWeight(.semibold)
                            }
                        }
                        Text("\(siteName(entry.siteID)), \(entry.start.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if entry.end == nil && entry.hours(now: Date()) > 12 {
                            Text("Still clocked in after 12 hours. Check for a missed clock out.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
    }

    /// Debug screenshots (`-uiShot timeClockPin`): the first person with a PIN, two digits typed.
    private func screenshotSetup() {
        guard ScreenshotMode.shot == "timeClockPin", let m = clockable.first(where: { $0.hasClockPIN }) else { return }
        picked = .member(m.id)
        digits = "47"
    }
}
#endif
