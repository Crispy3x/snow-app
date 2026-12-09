#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The top of Home, in the paywall's look: a hero (the storm in progress, snow on the way, or today's jobs), a few
/// check rows, then the four numbers an owner checks first thing. Employees see their own day, without money.
struct HomeSummaryCard: View {
    @Environment(AppModel.self) private var model
    let openScreen: (ShellScreen) -> Void
    let openRoute: () -> Void

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "Good morning" : (hour < 18 ? "Good afternoon" : "Good evening")
        guard let first = model.data.currentMember?.name.split(separator: " ").first else { return part }
        return "\(part), \(first)"
    }

    private var jobsToday: [Job] { model.data.jobs(on: Date()).filter { !$0.isTask && $0.status != .cancelled } }

    private var nextJob: Job? { jobsToday.filter { $0.status.isOpen }.min { $0.start < $1.start } }

    private var owed: (total: Money, overdue: Int) {
        let now = Date()
        var total = Money.zero, overdue = 0
        for inv in model.data.invoices {
            let status = inv.status(now: now)
            guard status == .sent || status == .partiallyPaid || status == .overdue else { continue }
            total = total + inv.balance
            if status == .overdue { overdue += 1 }
        }
        return (total, overdue)
    }

    private var weatherLine: String? {
        guard let f = model.forecast else { return nil }
        var parts: [String] = []
        if f.snowfallInches >= 0.1 { parts.append(String(format: "%.1f in of snow expected", f.snowfallInches)) } else { parts.append("No snow expected") }
        if let low = f.minTemperatureF { parts.append("low \(Int(low.rounded()))°F") }
        if let wind = f.maxWindMph, wind >= 15 { parts.append("wind \(Int(wind.rounded())) mph") }
        return parts.joined(separator: " · ")
    }

    /// The storm in progress, or snow in the forecast, decides the hero's label and headline.
    private var snowExpected: Bool {
        StormMode.forecastSaysSnow(forecastInches: model.forecast?.snowfallInches, hasWinterAlert: !model.winterAlerts.isEmpty, sites: model.data.sites)
    }

    /// "4–6 in expected", the forecast as a range like the storm message's "around 4 to 6 inches".
    private var snowHeadline: String {
        guard let x = model.forecast?.snowfallInches, x >= 0.5 else { return model.winterAlerts.first?.event ?? "Snow on the way" }
        if x < 1 { return "Up to 1 in expected" }
        let low = max(1, Int((x * 0.75).rounded(.down)))
        let high = max(low + 1, Int((x * 1.25).rounded(.up)))
        return "\(low)–\(high) in expected"
    }

    private struct Hero {
        var label: String
        var labelColor: Color?
        var title: String
        var chip: String?
        var chipIcon: String?
        var opensWeather = false
    }

    private func hero(jobs: [Job], done: Int) -> Hero {
        if let run = model.data.activeStormRun {
            let p = StormMode.progress(run: run, data: model.data)
            let started = run.startedAt.formatted(date: .omitted, time: .shortened)
            return Hero(label: "Storm \(run.stormName) · in progress", labelColor: Look.stormText, title: p.text,
                        chip: "Started \(started) · \(p.remaining) left", chipIcon: nil)
        }
        if snowExpected {
            return Hero(label: "Snow on the way", labelColor: Look.stormText, title: snowHeadline,
                        chip: weatherLine.map { "National Weather Service · \($0)" } ?? "National Weather Service",
                        chipIcon: "cloud.snow.fill", opensWeather: true)
        }
        let title: String
        if jobs.isEmpty { title = "No jobs today" } else if done == jobs.count { title = "All \(jobs.count) done" } else if done == 0 { title = "\(jobs.count) job\(jobs.count == 1 ? "" : "s") today" } else { title = "\(done) of \(jobs.count) done" }
        let date = Date().formatted(.dateTime.weekday(.wide).month(.wide).day())
        return Hero(label: greeting, labelColor: nil, title: title, chip: weatherLine ?? date,
                    chipIcon: weatherLine == nil ? nil : "cloud.snow.fill", opensWeather: weatherLine != nil)
    }

    /// Two or three facts under the hero, as check rows.
    private func facts(jobs: [Job], done: Int) -> [(text: String, icon: String, tint: Color?)] {
        var out: [(text: String, icon: String, tint: Color?)] = []
        let onClock = model.data.timeEntries.filter { $0.end == nil }.count
        if model.data.can(.viewTeam), onClock > 0 {
            out.append(("\(onClock) on the clock and ready", "checkmark.circle.fill", nil))
        }
        if let next = nextJob {
            let who = [model.data.customerName(forJob: next), next.title].first { !$0.isEmpty } ?? ""
            out.append(("Next stop \(next.start.formatted(date: .omitted, time: .shortened))\(who.isEmpty ? "" : " · \(who)")", "checkmark.circle.fill", nil))
        } else if !jobs.isEmpty {
            out.append(("Route finished for today", "checkmark.circle.fill", Look.good))
        }
        if model.data.can(.viewRevenue) {
            let money = owed
            if money.overdue > 0 {
                out.append(("\(money.overdue) invoice\(money.overdue == 1 ? " is" : "s are") past due", "exclamationmark.circle.fill", Look.storm))
            } else if money.total.cents > 0 {
                out.append(("\(money.total.formatted) owed to you", "checkmark.circle.fill", nil))
            }
        }
        return out
    }

    var body: some View {
        let jobs = jobsToday
        let done = jobs.filter { $0.status == .done }.count
        let h = hero(jobs: jobs, done: done)
        VStack(alignment: .leading, spacing: 18) {
            HeroHeader(label: h.label, labelColor: h.labelColor, title: h.title, chip: h.chip, chipIcon: h.chipIcon,
                       chipAction: h.opensWeather ? { openScreen(.weather) } : nil)
                .accessibilityHint(Text(h.opensWeather ? "Opens the weather" : ""))
            let lines = facts(jobs: jobs, done: done)
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        CheckRow(text: line.text, icon: line.icon, tint: line.tint)
                    }
                }
                .padding(.horizontal, 8)
            }
            HStack(spacing: 12) {
                StatTile(title: "Jobs today", value: jobs.isEmpty ? "0" : "\(done)/\(jobs.count)",
                         detail: jobs.isEmpty ? "Nothing scheduled" : (done == jobs.count ? "All done" : "\(jobs.count - done) to go"),
                         icon: "briefcase.fill", tint: .blue, action: openRoute)
                if let next = nextJob {
                    StatTile(title: "Next stop", value: next.start.formatted(date: .omitted, time: .shortened),
                             detail: [model.data.customerName(forJob: next), next.title].first { !$0.isEmpty } ?? "",
                             icon: "location.fill", tint: .teal, action: openRoute)
                } else {
                    StatTile(title: "Next stop", value: "None", detail: jobs.isEmpty ? "Add a job" : "Route finished",
                             icon: "location.fill", tint: .teal, action: openRoute)
                }
            }
            .fixedSize(horizontal: false, vertical: true)   // both tiles as tall as the taller one
            if model.data.can(.viewRevenue) {
                let money = owed
                HStack(spacing: 12) {
                    StatTile(title: "Owed to you", value: money.total.formatted,
                             detail: money.total.cents == 0 ? "All paid up" : "Unpaid invoices",
                             icon: "dollarsign.circle.fill", tint: .green) { openScreen(.revenue) }
                    StatTile(title: "Overdue", value: "\(money.overdue)",
                             detail: money.overdue == 0 ? "Nothing late" : (money.overdue == 1 ? "invoice is late" : "invoices are late"),
                             icon: "exclamationmark.circle.fill", tint: money.overdue == 0 ? .gray : .orange) { openScreen(.revenue) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small tappable card with one number.
struct StatTile: View {
    let title: String
    let value: String
    let detail: String
    let icon: String
    var tint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                    Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary).lineLimit(1)
                        .minimumScaleFactor(0.75)   // "CLIENTS" fits a third of a phone width
                }
                Text(value).font(.title2.weight(.heavy)).foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.vertical, 14)
            // Tiles in a row share one height and start at the top, even when a long amount is drawn smaller.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: Look.cardShadow, radius: 8, x: 0, y: 3)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Look.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value). \(detail)")
    }
}
#endif
