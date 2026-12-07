#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// MARK: - Keypad pieces

/// Four dots that fill as digits are typed. Shows the digits themselves when `reveal` is on (the owner choosing a PIN).
struct PINDots: View {
    let digits: String
    var reveal = false
    var shakes = 0
    @Environment(AppModel.self) private var model

    private var spoken: String {
        reveal ? "PIN " + digits.map { String($0) }.joined(separator: " ") : "\(digits.count) of \(ClockPIN.length) digits entered"
    }

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let typed = Array(digits)
        HStack(spacing: reveal ? 14 : 22) {
            ForEach(0..<ClockPIN.length, id: \.self) { i in
                if reveal {
                    Text(i < typed.count ? String(typed[i]) : " ")
                        .font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                        .frame(width: 56, height: 66)
                        .background(Look.field, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(i == typed.count ? tint : Look.fieldStroke, lineWidth: i == typed.count ? 2 : 1))
                } else {
                    Circle()
                        .fill(i < typed.count ? tint : Color.clear)
                        .overlay(Circle().stroke(i < typed.count ? tint : Color.secondary.opacity(0.5), lineWidth: 2))
                        .frame(width: 18, height: 18)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(ShakeEffect(shakes: CGFloat(shakes)))
        .animation(.default, value: shakes)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
    }
}

/// Side-to-side wobble after a wrong PIN, like the lock screen.
struct ShakeEffect: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(shakes * .pi * 4), y: 0))
    }
}

/// A phone-style number pad: 1 to 9, then clear, 0 and delete.
struct PINKeypad: View {
    @Binding var digits: String
    var disabled = false
    /// Called once the fourth digit is typed.
    var onComplete: (String) -> Void = { _ in }

    private let rows: [[String]] = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"], ["clear", "0", "delete"]]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 18) {
                    ForEach(row, id: \.self) { key in keyButton(key) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    @ViewBuilder private func keyButton(_ key: String) -> some View {
        Button {
            switch key {
            case "clear": digits = ""
            case "delete": if !digits.isEmpty { digits.removeLast() }
            default:
                guard digits.count < ClockPIN.length else { return }
                digits.append(key)
                if digits.count == ClockPIN.length { onComplete(digits) }
            }
        } label: {
            Group {
                switch key {
                case "clear": Text("Clear").font(.callout.weight(.medium))
                case "delete": Image(systemName: "delete.left").font(.title2)
                default: Text(key).font(.system(size: 30, weight: .medium, design: .rounded))
                }
            }
            .foregroundStyle(.primary)
            .frame(width: 76, height: 76)
            .background(key.count == 1 ? Look.pill : Color.clear, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key == "delete" ? "Delete" : (key == "clear" ? "Clear" : key))
    }
}

// MARK: - Owner area: a member's PIN

/// "Time clock PIN" on a team member's page. Only shown to people who manage the team. The PIN is never shown after
/// it is saved: the app keeps only a salted one-way hash. A made-up PIN is shown once, so the owner can pass it on.
struct MemberPINCard: View {
    @Environment(AppModel.self) private var model
    let member: TeamMember
    @State private var setting = false
    @State private var confirmRemove = false
    @State private var shownPIN: String?
    @State private var problem: String?

    var body: some View {
        CardGroup(title: "Time clock PIN",
                  footer: "\(member.name) picks their name on the time clock and types this 4-digit PIN. The app keeps only a scrambled copy, so it cannot show a PIN again.") {
            FactRow(label: "Status", value: member.hasClockPIN ? "PIN set" : "No PIN yet", valueColor: member.hasClockPIN ? .green : .orange)
            if let shownPIN {
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tell \(member.name) their new PIN").font(.title3.weight(.medium))
                    PINDots(digits: shownPIN, reveal: true)
                    Text("This is the only time it is shown.").font(.footnote).foregroundStyle(.secondary)
                    SecondaryActionButton(title: "Done, I've told them") { self.shownPIN = nil }
                }
            } else {
                RowDivider()
                SecondaryActionButton(title: member.hasClockPIN ? "Change PIN" : "Set PIN", icon: "circle.grid.3x3.fill") { setting = true }
                SecondaryActionButton(title: "Make a random PIN", icon: "dice") {
                    let r = model.generateClockPIN(forMember: member.id)
                    shownPIN = r.pin
                    problem = r.problem
                }
                if member.hasClockPIN {
                    PrimaryActionButton(title: "Remove PIN", destructive: true) { confirmRemove = true }
                }
            }
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $setting) { SetPINSheet(memberID: member.id) }
        .confirmationDialog("Remove \(member.name)'s PIN?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove PIN", role: .destructive) { problem = model.removeClockPIN(forMember: member.id) }
        } message: { Text("They cannot clock in on a shared phone until you set a new one.") }
    }
}

/// The owner's own PIN, on the Team page. Only the owner sees it (not managers). With it set, nobody else can clock the
/// owner in or out on the shared phone. Kept on this phone only.
struct OwnerPINCard: View {
    @Environment(AppModel.self) private var model
    @State private var setting = false
    @State private var confirmRemove = false
    @State private var shownPIN: String?
    @State private var problem: String?

    var body: some View {
        let isSet = model.data.ownerClockPIN != nil
        CardGroup(title: "Your time clock PIN",
                  footer: "With a PIN, nobody else can clock you in or out on a shared phone. It stays on this phone. With nobody else on the clock, you still clock in with one tap.") {
            FactRow(label: "Status", value: isSet ? "PIN set" : "No PIN yet", valueColor: isSet ? .green : .orange)
            if let shownPIN {
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your new PIN").font(.title3.weight(.medium))
                    PINDots(digits: shownPIN, reveal: true)
                    Text("This is the only time it is shown.").font(.footnote).foregroundStyle(.secondary)
                    SecondaryActionButton(title: "Done, I've noted it") { self.shownPIN = nil }
                }
            } else {
                RowDivider()
                SecondaryActionButton(title: isSet ? "Change PIN" : "Set PIN", icon: "circle.grid.3x3.fill") { setting = true }
                SecondaryActionButton(title: "Make a random PIN", icon: "dice") {
                    let r = model.generateOwnerClockPIN()
                    shownPIN = r.pin
                    problem = r.problem
                }
                if isSet {
                    PrimaryActionButton(title: "Remove PIN", destructive: true) { confirmRemove = true }
                }
            }
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.red)
            }
        }
        .sheet(isPresented: $setting) { SetPINSheet(memberID: nil) }
        .confirmationDialog("Remove your PIN?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove PIN", role: .destructive) { problem = model.removeOwnerClockPIN() }
        } message: { Text("Anyone using this phone could then clock you in or out.") }
    }
}

/// The owner types a 4-digit PIN for someone, or for themselves (`memberID` nil). Digits are shown while typing.
struct SetPINSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let memberID: UUID?
    @State private var digits = ""
    @State private var problem: String?

    private var member: TeamMember? { model.data.team.first { $0.id == memberID } }
    private var complete: Bool { digits.count == ClockPIN.length }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(memberID == nil ? "Your PIN" : "PIN for \(member?.name ?? "")").font(.title3.weight(.medium)).lineLimit(1)
                Spacer()
                CircleButton(icon: "xmark", label: "Cancel") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(footer: "Any 4 digits that nobody else on the team has. Saving lifts a lock from too many wrong tries.") {
                    PINDots(digits: digits, reveal: true)
                    if complete, let warning = ClockPIN.weaknessWarning(digits) {
                        Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                    if let problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                    PINKeypad(digits: $digits)
                        .onChange(of: digits) { problem = nil }
                }
                PrimaryActionButton(title: "Save PIN", icon: "checkmark") {
                    problem = memberID.map { model.setClockPIN(digits, forMember: $0) } ?? model.setOwnerClockPIN(digits)
                    if problem == nil { dismiss() }
                }
                .disabled(!complete)
                .opacity(complete ? 1 : 0.4)
            }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}
#endif
