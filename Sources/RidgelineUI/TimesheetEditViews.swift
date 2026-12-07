#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Which shift sheet to open from Timesheets.
enum TimeEntrySheetTarget: Identifiable, Hashable {
    case edit(UUID)
    case add
    var id: String {
        switch self {
        case .edit(let id): return id.uuidString
        case .add: return "add"
        }
    }
}

/// A small "edited" tag on a shift an owner or manager changed or typed in.
struct EditedMarker: View {
    var body: some View {
        Text("edited").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Color.orange.opacity(0.15), in: Capsule())
            .accessibilityLabel("Edited")
    }
}

/// Owners and managers fix a shift (start, end, job), type in a missed punch, or delete a shift. Every change needs a
/// reason and is kept in the shift's history (TimesheetEdits.swift).
struct TimeEntryEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: TimeEntrySheetTarget
    @State private var member = ""
    @State private var start = Date()
    @State private var end = Date()
    @State private var stillOpen = false
    @State private var siteID: UUID?
    @State private var reason = ""
    @State private var problem: String?
    @State private var confirmDelete = false
    @State private var loaded = false

    private var entryID: UUID? { if case .edit(let id) = target { return id }; return nil }
    private var entry: TimeEntry? { entryID.flatMap { id in model.data.timeEntries.first { $0.id == id } } }

    /// Who can be picked for a missed punch: the team, then the owner.
    private var people: [String] {
        var names = model.data.team.filter { $0.status != .disabled }.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let owner = model.data.account?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let typed = (UserDefaults.standard.string(forKey: "crewMemberName") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        for n in [owner, typed] where !n.isEmpty && !names.contains(n) { names.append(n) }
        return names
    }

    private func siteName(_ id: UUID?) -> String { model.data.sites.first { $0.id == id }?.address ?? "General" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(entryID == nil ? "Add a missed punch" : "Edit shift").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Cancel") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                if entryID != nil && entry == nil {
                    Text("This shift no longer exists.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
                } else {
                    form
                    if let entry, !entry.adjustments.isEmpty { history(entry) }
                }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
        .onAppear(perform: load)
        .confirmationDialog("Delete this shift?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete shift", role: .destructive) {
                guard let id = entryID else { return }
                problem = model.deleteTimeEntry(id: id, reason: reason)
                if problem == nil { dismiss() }
            }
        } message: { Text("It comes off the timesheet and pay owed. A record of it, with your reason, is kept.") }
    }

    @ViewBuilder private var form: some View {
        CardGroup(footer: "Times can't be later than now or overlap another shift for the same person.") {
            if let entry {
                FactRow(label: "Who", value: entry.memberName)
            } else {
                PillMenu(label: "Who", options: people.map { ($0, $0) }, selection: $member)
            }
            RowDivider()
            DatePicker("Start", selection: $start, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            Toggle("Still on the clock", isOn: $stillOpen)
            if !stillOpen {
                DatePicker("End", selection: $end, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
            }
            RowDivider()
            PillMenu(label: "Job", options: [(UUID?.none, "General")] + model.data.sites.map { (UUID?.some($0.id), $0.address) }, selection: $siteID)
        }
        CardGroup(footer: "Saved with your name and the time, so the change can be checked later.") {
            PillField(label: "Reason", required: true, placeholder: entryID == nil ? "Forgot to clock in" : "Forgot to clock out", text: $reason)
        }
        if let problem {
            Text(problem).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
        }
        let ready = !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (entryID != nil || !member.isEmpty)
        PrimaryActionButton(title: entryID == nil ? "Add shift" : "Save changes", icon: "checkmark") { save() }
            .disabled(!ready)
            .opacity(ready ? 1 : 0.4)
        if entryID != nil {
            PrimaryActionButton(title: "Delete shift", destructive: true) {
                if reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problem = "Say why in Reason first, so the deletion can be checked later."
                } else {
                    confirmDelete = true
                }
            }
        }
    }

    private func history(_ entry: TimeEntry) -> some View {
        CardGroup(title: "History") {
            ForEach(Array(entry.adjustments.enumerated().reversed()), id: \.offset) { i, a in
                if i < entry.adjustments.count - 1 { RowDivider() }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(Self.title(a)).font(.headline)
                        Spacer()
                        Text(a.at.formatted(date: .abbreviated, time: .shortened)).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("By \(a.by)").font(.footnote).foregroundStyle(.secondary)
                    Text(change(a)).font(.footnote)
                    Text("Reason: \(a.reason)").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    static func title(_ a: TimeAdjustment) -> String {
        switch a.kind {
        case .added: return "Added by hand"
        case .deleted: return "Deleted"
        case .edited, nil: return "Edited"
        }
    }

    private func span(_ s: Date, _ e: Date?) -> String {
        let a = s.formatted(date: .abbreviated, time: .shortened)
        guard let e else { return "\(a) to still on the clock" }
        let sameDay = Calendar.current.isDate(s, inSameDayAs: e)
        return "\(a) to \(sameDay ? e.formatted(date: .omitted, time: .shortened) : e.formatted(date: .abbreviated, time: .shortened))"
    }

    private func change(_ a: TimeAdjustment) -> String {
        switch a.kind {
        case .added: return span(a.newStart ?? a.oldStart, a.newEnd ?? a.oldEnd) + ", \(siteName(a.newSiteID))"
        case .deleted: return span(a.oldStart, a.oldEnd)
        case .edited, nil:
            var parts: [String] = []
            let newStart = a.newStart ?? a.oldStart
            if newStart != a.oldStart || a.newEnd != a.oldEnd || a.kind == nil {
                parts.append("\(span(a.oldStart, a.oldEnd)) \u{2192} \(a.kind == nil ? "changed" : span(newStart, a.newEnd))")
            }
            if a.kind != nil && a.oldSiteID != a.newSiteID {
                parts.append("Job: \(siteName(a.oldSiteID)) \u{2192} \(siteName(a.newSiteID))")
            }
            return parts.joined(separator: "\n")
        }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let entry {
            start = entry.start
            end = entry.end ?? Date()
            stillOpen = entry.end == nil
            siteID = entry.siteID
        } else {
            member = people.first ?? ""
            let now = Date()
            start = Calendar.current.date(byAdding: .hour, value: -8, to: now) ?? now
            end = now
            stillOpen = false
        }
        if ScreenshotMode.shot == "timesheetEdit" { reason = "Forgot to clock out" }
    }

    private func save() {
        let newEnd = stillOpen ? nil : end
        if let id = entryID {
            problem = model.editTimeEntry(id: id, start: start, end: newEnd, siteID: siteID, reason: reason)
        } else {
            problem = model.addMissedPunch(member: member, start: start, end: newEnd, siteID: siteID, reason: reason)
        }
        if problem == nil { dismiss() }
    }
}
#endif
