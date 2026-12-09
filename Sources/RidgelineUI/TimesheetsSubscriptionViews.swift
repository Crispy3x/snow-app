#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// MARK: - Timesheets

/// Hours and pay owed for a week, a month or any dates, per person, with the shifts under it.
struct TimesheetsView: View {
    @Environment(AppModel.self) private var model
    @State private var period: TimesheetPeriod = .thisWeek
    @State private var from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    @State private var to = Date()
    /// Owners and managers tap a shift to fix it (TimesheetEditViews.swift).
    @State private var editing: TimeEntrySheetTarget?

    private var canEdit: Bool { model.data.canEditTimesheets }

    private var interval: DateInterval {
        period.interval(now: Date(), custom: min(from, to)...max(from, to))
    }

    var body: some View {
        let report = TimesheetReport.compute(for: model.data, interval: interval, now: Date())
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HeroHeader(label: "Team", title: "Timesheets", chip: rangeText, chipIcon: "calendar")
                    if model.data.allows(.timesheetApproval) {
                        NavigationLink { TimesheetApprovalView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                            Card(padding: 12) {
                                CardLinkRow(icon: "checkmark.rectangle.stack.fill", tint: .orange, title: "Approve weeks",
                                            detail: "Approve, send back with a note, export for payroll",
                                            badge: model.data.timesheetWeeks.filter { $0.status == .submitted }.count)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    HStack(spacing: 4) {
                        ForEach(TimesheetPeriod.allCases, id: \.self) { p in
                            Button { period = p } label: {
                                Text(p.title).font(.title3.weight(period == p ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(period == p ? Color.primary : Color.secondary)
                                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                                    .background(period == p ? Look.field : Color.clear, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(4).background(Look.card, in: Capsule()).overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
                    if period == .custom {
                        Card(padding: 12) {
                            VStack(spacing: 8) {
                                DatePicker("From", selection: $from, displayedComponents: .date)
                                DatePicker("To", selection: $to, displayedComponents: .date)
                            }
                        }
                    }
                    Text(rangeText).font(.title3).foregroundStyle(.secondary)
                    Card {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 6) { CapsLabel(text: "Hours"); Text(String(format: "%.1f", report.totalHours)).font(.system(size: 40, weight: .bold, design: .rounded)) }
                            Spacer()
                            Rectangle().fill(Look.stroke).frame(width: 1, height: 60)
                            Spacer()
                            VStack(alignment: .leading, spacing: 6) { CapsLabel(text: "Pay owed"); Text(report.payOwed.formatted).font(.system(size: 40, weight: .bold, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1) }
                        }
                    }
                    if !report.missingRates.isEmpty {
                        Label("Set hourly pay in Team to count pay for \(report.missingRates.joined(separator: ", ")).", systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(Look.stormText)
                    }
                    CapsLabel(text: "Timesheet")
                    if report.rows.isEmpty {
                        Text("No shifts in this period. Team members clock in and out from Time clock.").font(.title3).foregroundStyle(.secondary)
                    }
                    ForEach(report.rows) { row in
                        Card(padding: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(row.name).font(.headline)
                                    Spacer()
                                    Text(String(format: "%.1f h", row.hours)).font(.headline)
                                }
                                Text(row.rate.map { "\(row.pay.formatted) at \($0.formatted) an hour" } ?? "No hourly pay set").font(.footnote).foregroundStyle(.secondary)
                                ForEach(report.entries.filter { $0.memberName.lowercased() == row.name.lowercased() }.prefix(canEdit ? 60 : 8)) { e in
                                    Button { editing = .edit(e.id) } label: {
                                        HStack(spacing: 6) {
                                            Text(e.start.formatted(date: .abbreviated, time: .shortened)).font(.footnote)
                                            if e.isEdited { EditedMarker() }
                                            if model.data.isTimeEntryLocked(e) {
                                                Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Approved, locked")
                                            }
                                            Spacer()
                                            Text(e.end == nil ? "on the clock" : String(format: "%.1f h", e.hours(now: Date()))).font(.footnote).foregroundStyle(.secondary)
                                            if canEdit { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary) }
                                        }
                                        .foregroundStyle(.primary)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!canEdit)
                                }
                            }
                        }
                    }
                    if canEdit {
                        SecondaryActionButton(title: "Add a missed punch", icon: "plus") { editing = .add }
                    }
                    if model.data.can(.useTimeClock) {   // seeing the team's hours does not by itself allow punching the clock
                        NavigationLink { TimeClockView().environment(\.embeddedInStack, true).circleBack().pageBackground() } label: {
                            Label("Clock in or out", systemImage: "clock.badge.checkmark").font(.title3.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 16)
                                .background(Look.pill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, Look.tabBarClearance + 16)   // clear of the floating tab bar
            }
        }
        .background(PageBackdrop())
        .sheet(item: $editing) { target in TimeEntryEditSheet(target: target) }
    }

    private var rangeText: String {
        let f = DateFormatter.make("MMM d")
        let last = interval.end.addingTimeInterval(-1)
        return "\(f.string(from: interval.start)) \u{2013} \(f.string(from: min(last, Date())))"
    }
}

// The plan screen (SubscriptionView) moved to PlanPaywallViews.swift in phase 9.
#endif
