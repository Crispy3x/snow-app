#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif
#if canImport(PDFKit)
import PDFKit
#endif

// Ridgeline Ops Pro, phase 7: weekly timesheets with approval (TimesheetApproval.swift).
// - TimesheetApprovalView: one week, one card per person: hours, who clocked them in, Approve or Send back with a note.
//   Approved weeks lock; later fixes are corrections with a reason (TimesheetEdits.swift). CSV and PDF of approved weeks.
// - MyTimesheetWeekCard: on the time clock, the person's own week with Submit.

struct TimesheetApprovalView: View {
    @Environment(AppModel.self) private var model
    /// After a downgrade from Crew: weeks stay to look at and export, without Approve or Send back (PlanGateViews.swift).
    @Environment(\.planReadOnly) private var readOnly
    @State private var weekStart: Date?
    @State private var sendingBack: TimesheetWeekRow?
    @State private var problem: String?
    @State private var files: (csv: URL?, pdf: URL?)?
    @State private var personFiles: [String: (csv: URL?, pdf: URL?)] = [:]

    private var start: Date { weekStart ?? model.data.timesheetWeekStart(for: Date().addingTimeInterval(-7 * 86_400)) }
    private var thisWeek: Date { model.data.timesheetWeekStart(for: Date()) }
    private var weekOver: Bool { model.data.timesheetWeekInterval(start).end <= Date() }

    var body: some View {
        let rows = model.data.timesheetWeekRows(weekStart: start, now: Date())
        AppPage(title: "Approve timesheets", icon: "checkmark.rectangle.stack.fill") {
            weekStepper
            summary(rows)
            if rows.isEmpty {
                EmptyCard(icon: "clock", title: "No shifts this week", message: "Hours clocked this week show here, one card per person.")
            }
            ForEach(rows) { row in personCard(row) }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
            let approved = rows.filter { $0.status == .approved }
            if !approved.isEmpty {
                CardGroup(title: "Export", footer: "Approved weeks only, with every shift, corrections, and who clocked crewmates in.") {
                    if let files {
                        HStack(spacing: 10) {
                            if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
                            if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
                        }
                    } else {
                        SecondaryActionButton(title: "Whole crew: CSV and PDF", icon: "square.and.arrow.up") {
                            files = model.timesheetFiles(rows: approved, weekStart: start, label: "crew")
                        }
                    }
                }
            }
        }
        .onAppear { model.autoSubmitTimesheetsIfDue() }
        .onChange(of: start) { files = nil; personFiles = [:]; problem = nil }
        .sheet(item: $sendingBack) { row in SendBackTimesheetSheet(row: row, weekStart: start) }
    }

    private var weekStepper: some View {
        HStack(spacing: 10) {
            CircleButton(icon: "chevron.left", label: "Week before") {
                weekStart = model.data.timesheetCalendar.date(byAdding: .day, value: -7, to: start)
            }
            Spacer()
            VStack(spacing: 2) {
                Text("Week of \(start.formatted(.dateTime.month(.abbreviated).day()))").font(.title3.weight(.semibold))
                Text(start == thisWeek ? "This week, still running" : (weekOver ? "Finished" : "")).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            CircleButton(icon: "chevron.right", label: "Week after") {
                if let next = model.data.timesheetCalendar.date(byAdding: .day, value: 7, to: start), next <= thisWeek { weekStart = next }
            }
            .opacity(start < thisWeek ? 1 : 0.3)
        }
    }

    private func summary(_ rows: [TimesheetWeekRow]) -> some View {
        let waiting = rows.filter { $0.status == .submitted }.count
        let approved = rows.filter { $0.status == .approved }.count
        let hours = rows.reduce(0) { $0 + $1.hours }
        return Card {
            HStack(alignment: .top) {
                stat("Waiting", "\(waiting)", waiting > 0 ? .orange : .primary)
                Spacer()
                stat("Approved", "\(approved) of \(rows.count)", .primary)
                Spacer()
                stat("Hours", String(format: "%.1f", hours), .primary)
            }
        }
    }

    private func stat(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            CapsLabel(text: label)
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private func statusColor(_ s: TimesheetWeekStatus) -> Color {
        switch s {
        case .open: return .gray
        case .submitted: return .orange
        case .approved: return .green
        case .sentBack: return .red
        }
    }

    @ViewBuilder private func personCard(_ row: TimesheetWeekRow) -> some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(row.name).font(.title3.weight(.bold))
                    Spacer()
                    Text(String(format: "%.2f h", row.hours)).font(.title3.weight(.semibold)).monospacedDigit()
                }
                HStack(spacing: 8) {
                    StatusPill(text: row.status.title, color: statusColor(row.status))
                    if row.status == .approved { Image(systemName: "lock.fill").font(.footnote).foregroundStyle(.secondary) }
                    if let last = row.record?.events.last, row.status != .open {
                        Text(last.byLine).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer()
                    Text("\(row.entries.count) shift\(row.entries.count == 1 ? "" : "s")").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(row.entries.prefix(7)) { e in
                    HStack(spacing: 6) {
                        Text(e.start.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.callout)
                        if e.isEdited { EditedMarker() }
                        if let lead = e.crewLead { Text("clocked in by \(lead)").font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                        Spacer()
                        Text(e.end == nil ? "on the clock" : String(format: "%.2f h", e.hours(now: Date()))).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                if row.entries.count > 7 { Text("And \(row.entries.count - 7) more shifts.").font(.footnote).foregroundStyle(.secondary) }
                if row.status == .sentBack, let note = row.record?.sentBackNote {
                    Label("Sent back: \(note)", systemImage: "arrow.uturn.backward").font(.callout).foregroundStyle(.red)
                }
                if let delta = row.hoursChangedSinceApproval {
                    Label(String(format: "Corrected after approval: %+.2f h (approved %.2f h)", delta, row.record?.approvedHours ?? 0),
                          systemImage: "pencil.circle").font(.callout).foregroundStyle(.orange)
                }
                actions(row)
            }
        }
    }

    @ViewBuilder private func actions(_ row: TimesheetWeekRow) -> some View {
        if !model.data.canApproveTimesheets {
            EmptyView()
        } else if row.status == .approved {
            if let files = personFiles[row.personKey] {
                HStack(spacing: 10) {
                    if let csv = files.csv { ShareLink(item: csv) { exportLabel("CSV", "tablecells") }.buttonStyle(.plain) }
                    if let pdf = files.pdf { ShareLink(item: pdf) { exportLabel("PDF", "doc.richtext") }.buttonStyle(.plain) }
                }
            } else {
                SecondaryActionButton(title: "Export \(row.name.split(separator: " ").first.map(String.init) ?? row.name)'s week", icon: "square.and.arrow.up") {
                    personFiles[row.personKey] = model.timesheetFiles(rows: [row], weekStart: start, label: row.name)
                }
            }
        } else if readOnly {
            Text("Approving is part of the Crew plan. The week and its shifts are kept.").font(.footnote).foregroundStyle(.secondary)
        } else if row.hasOpenShift {
            Label("Still on the clock. Clock them out or fix the shift first.", systemImage: "clock.badge.exclamationmark")
                .font(.callout).foregroundStyle(.orange)
        } else if row.status == .submitted || weekOver {
            HStack(spacing: 10) {
                PrimaryActionButton(title: "Approve", icon: "checkmark") {
                    problem = model.approveTimesheet(person: row.name, weekStart: start)
                }
                if row.status == .submitted {
                    SecondaryActionButton(title: "Send back", icon: "arrow.uturn.backward") { sendingBack = row }
                }
            }
        } else {
            Text("The week is still running. It goes in for approval when it ends.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct SendBackTimesheetSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let row: TimesheetWeekRow
    let weekStart: Date
    @State private var note = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                CircleButton(icon: "xmark", label: "Cancel") { dismiss() }
                Spacer()
                Text("Send back").font(.title3.weight(.semibold))
                Spacer()
                Color.clear.frame(width: 50, height: 50)
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            AppPage(clearTabBar: false) {
                CardGroup(footer: "\(row.name) sees this note and sends the week in again after fixing it.") {
                    PillNotes(label: "What needs fixing", placeholder: "Tuesday is missing your clock out", text: $note)
                    PrimaryActionButton(title: "Send back to \(row.name)") {
                        problem = model.sendBackTimesheet(person: row.name, weekStart: weekStart, note: note)
                        if problem == nil { dismiss() }
                    }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.4 : 1)
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// The signed-in person's own last week and this week, with Submit. Shown on the time clock to crew (not the owner).
struct MyTimesheetWeekCard: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?

    var body: some View {
        if let me = model.data.currentMember, model.data.allows(.myTimesheet) {
            let thisWeek = model.data.timesheetWeekStart(for: Date())
            let lastWeek = model.data.timesheetCalendar.date(byAdding: .day, value: -7, to: thisWeek) ?? thisWeek
            CardGroup(title: "My week", footer: "Send your week in for approval. Once approved it is locked; the office fixes any mistake with a note.") {
                ForEach([lastWeek, thisWeek], id: \.self) { start in
                    weekRow(me.name, start: start, isCurrent: start == thisWeek)
                    if start == lastWeek { RowDivider() }
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            }
        }
    }

    @ViewBuilder private func weekRow(_ name: String, start: Date, isCurrent: Bool) -> some View {
        let row = model.data.timesheetWeekRows(weekStart: start, now: Date()).first { $0.personKey == name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let status = row?.status ?? .open
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(isCurrent ? "This week" : "Last week").font(.title3.weight(.semibold))
                Spacer()
                Text(String(format: "%.2f h", row?.hours ?? 0)).font(.title3).monospacedDigit()
            }
            HStack {
                StatusPill(text: status.title, color: status == .approved ? .green : (status == .sentBack ? .red : (status == .submitted ? .orange : .gray)))
                Spacer()
            }
            if status == .sentBack, let note = row?.record?.sentBackNote {
                Label(note, systemImage: "arrow.uturn.backward").font(.callout).foregroundStyle(.red)
            }
            if (status == .open || status == .sentBack), let row, !row.entries.isEmpty, !row.hasOpenShift {
                PrimaryActionButton(title: status == .sentBack ? "Send it in again" : "Submit for approval", icon: "paperplane.fill") {
                    problem = model.submitTimesheet(person: name, weekStart: start)
                }
            }
        }
    }
}

/// Screenshots only: page N of the approved crew timesheet PDF for the sample week.
struct TimesheetPDFPagePreview: View {
    @Environment(AppModel.self) private var model
    let page: Int
    @State private var picture: Image?
    @State private var pageCount = 0

    var body: some View {
        ZStack {
            Color(white: 0.85).ignoresSafeArea()
            if let picture {
                VStack(spacing: 6) {
                    picture.resizable().scaledToFit().background(Color.white).shadow(radius: 3)
                    Text("Page \(page) of \(pageCount)").font(.caption).foregroundStyle(.black)
                }
                .padding(8)
            } else {
                ProgressView()
            }
        }
        .task { render() }
    }

    @MainActor private func render() {
        #if canImport(UIKit) && canImport(PDFKit)
        let d = model.data
        let start = d.timesheetWeekStart(for: Date().addingTimeInterval(-7 * 86_400))
        let rows = d.timesheetWeekRows(weekStart: start, now: Date()).filter { $0.status == .approved }
        let pdf = TimesheetExport.pdf(rows: rows, data: d, weekStart: start, includePay: true, now: Date())
        guard let doc = PDFDocument(data: pdf), doc.pageCount > 0, let p = doc.page(at: min(page, doc.pageCount) - 1) else { return }
        pageCount = doc.pageCount
        let box = p.bounds(for: .mediaBox)
        picture = Image(uiImage: p.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox))
        #endif
    }
}
#endif
