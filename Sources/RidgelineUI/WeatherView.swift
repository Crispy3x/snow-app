#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The Weather screen: conditions at the yard, alerts, a plow/salt/mow outlook, the next 24 hours, expected snow
/// against the sites' triggers, and 7 days. Data from the National Weather Service (free, US only), kept on the device
/// so it shows at once and refreshed when it is more than 15 minutes old or when the page is pulled down.
struct WeatherView: View {
    @Environment(AppModel.self) private var model
    let openSettings: () -> Void
    @State private var showStart = false

    var body: some View {
        AppPage {
            if model.data.depot == nil {
                noYard
            } else if let report = model.weatherReport {
                WeatherContent(report: report, startStorm: { showStart = true })
            } else if let problem = model.weatherError, !model.weatherLoading {
                EmptyCard(icon: "wifi.exclamationmark", title: "Weather unavailable", message: problem)
                SecondaryActionButton(title: "Try again", icon: "arrow.clockwise") {
                    Task { await model.refreshWeatherReport() }
                }
            } else {
                Card {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Loading the forecast...").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 28)
                }
            }
            if model.data.depot != nil {
                Label(model.weatherProvider.attribution, systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .refreshable { await model.refreshWeatherReport() }
        .task(id: model.data.depot) { await model.loadWeatherIfNeeded() }
        .sheet(isPresented: $showStart) { StartStormSheet() }   // StormModeViews.swift
    }

    @ViewBuilder private var noYard: some View {
        EmptyCard(icon: "location.slash", title: "Set your yard location",
                  message: "The forecast is for your yard. Set its location once and the weather shows here.")
        if model.data.can(.manageSettings) || model.data.isOwnerSession {
            PrimaryActionButton(title: "Set it in Settings", icon: "gearshape") { openSettings() }
        } else {
            Text("Ask the owner to set the yard location in Settings.").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Everything shown once a forecast is loaded.
private struct WeatherContent: View {
    @Environment(AppModel.self) private var model
    let report: WeatherReport
    let startStorm: () -> Void

    private var doesSnow: Bool {
        let snowWork: Set<ServiceKind> = [.snowPlowing, .salting, .shoveling]
        return model.data.profile.services.isEmpty || !model.data.profile.services.isDisjoint(with: snowWork)
    }

    var body: some View {
        let now = Date()
        let outlook = model.weatherOutlook(now: now)
        VStack(spacing: 16) {
            CurrentConditionsCard(report: report, now: now)
            if let problem = model.weatherError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(Look.stormText)
                    Text("Showing the forecast from \(report.fetchedAt.formatted(date: .omitted, time: .shortened)). \(problem)")
                        .font(.footnote).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Retry") { Task { await model.refreshWeatherReport() } }
                        .font(.footnote.weight(.semibold)).buttonStyle(.bordered)
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            ForEach(Array(report.alerts.prefix(3).enumerated()), id: \.offset) { _, alert in
                WeatherAlertBanner(alert: alert)
            }
            if let outlook {
                OutlookCard(outlook: outlook, aiText: model.aiOutlookText(for: outlook))
            }
            HourlyStrip(hours: report.upcomingHours(now: now, count: 24))
            if let outlook, doesSnow || outlook.snowNext48 >= 0.1 {
                SnowfallCard(outlook: outlook, startStorm: startStorm)
            }
            DailyList(days: report.days())
        }
    }
}

// MARK: - Pieces

/// Colors for the weather symbols: the cloud in a soft grey, the sun, snow or rain in its own color. Both appearances.
enum WeatherLook {
    static let cloud = Color(light: Color(red: 0.55, green: 0.6, blue: 0.68), dark: Color(white: 0.86))
    static let sun = Color(light: .orange, dark: .yellow)
    static let moon = Color(light: Color(red: 0.4, green: 0.42, blue: 0.75), dark: Color(red: 0.78, green: 0.8, blue: 1))
    static let wet = Color(light: Color(red: 0.13, green: 0.5, blue: 0.95), dark: Color(red: 0.45, green: 0.72, blue: 1))
    static let snow = Color(light: Color(red: 0.2, green: 0.6, blue: 0.95), dark: Color(red: 0.62, green: 0.84, blue: 1))

    static func colors(_ symbol: String) -> (Color, Color) {
        switch symbol {
        case "sun.max.fill": return (sun, sun)
        case "moon.stars.fill": return (moon, sun)
        case "cloud.sun.fill": return (cloud, sun)
        case "cloud.moon.fill": return (cloud, moon)
        case "cloud.bolt.rain.fill": return (cloud, sun)
        case "cloud.fog.fill", "cloud.fill", "wind": return (cloud, cloud)
        case "cloud.snow.fill", "wind.snow", "cloud.sleet.fill": return (cloud, snow)
        default: return (cloud, wet)
        }
    }
}

extension View {
    func weatherSymbolStyle(_ symbol: String) -> some View {
        let c = WeatherLook.colors(symbol)
        return symbolRenderingMode(.palette).foregroundStyle(c.0, c.1)
    }
}

private func degrees(_ f: Double?) -> String {
    guard let f else { return "–" }
    return "\(Int(f.rounded()))°"
}

private func inchesText(_ x: Double) -> String {
    if x < 0.05 { return "0 in" }
    if x < 0.1 { return "Trace" }
    return String(format: "%.1f in", x)
}

/// The big temperature at the top, with the sky, today's range, wind, feels-like and the chance of rain or snow.
private struct CurrentConditionsCard: View {
    let report: WeatherReport
    let now: Date

    var body: some View {
        let current = report.current(now: now)
        let range = report.highLow(now: now)
        let feels = report.feelsLikeF(now: now)
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(report.place ?? "Your yard", systemImage: "location.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Text(degrees(current?.temperatureF))
                            .font(.system(size: 72, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                        Text(current?.shortForecast ?? "Forecast").font(.title3.weight(.semibold)).lineLimit(2)
                        if let range {
                            Text("H \(degrees(range.high))   L \(degrees(range.low))").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    let symbol = current?.symbol ?? "cloud.sun.fill"
                    Image(systemName: symbol).weatherSymbolStyle(symbol)
                        .font(.system(size: 64)).padding(.top, 28)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 10) {
                    WeatherFact(icon: "wind", title: "Wind", value: windText(current))
                    if let feels { WeatherFact(icon: "thermometer.medium", title: "Feels like", value: degrees(feels)) }
                    WeatherFact(icon: "drop.fill", title: "Precip", value: "\(current?.precipChance ?? 0)%")
                }
                Text("Updated \(report.fetchedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func windText(_ p: ForecastPeriod?) -> String {
        guard let p, let mph = p.windMph else { return "–" }
        let direction = p.windDirection.isEmpty ? "" : "\(p.windDirection) "
        return "\(direction)\(Int(mph.rounded())) mph"
    }
}

private struct WeatherFact: View {
    let icon: String
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title.uppercased(), systemImage: icon)
                .font(.caption2.weight(.semibold)).tracking(0.6).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A weather alert for the yard: red for warnings, orange for watches and advisories.
private struct WeatherAlertBanner: View {
    let alert: WeatherAlert

    var body: some View {
        let tint: Color = alert.isUrgent ? .red : .orange
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.event).font(.headline).foregroundStyle(.primary)
                if let ends = alert.ends {
                    Text("Until \(Self.when(ends))").font(.subheadline.weight(.semibold)).foregroundStyle(tint)
                }
                Text(alert.instruction ?? alert.headline).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    static func when(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if Calendar.current.isDateInTomorrow(date) { return "tomorrow \(date.formatted(date: .omitted, time: .shortened))" }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

/// What to do: plow, salt, mow or wait. Marked AI only when the assistant wrote the words.
private struct OutlookCard: View {
    let outlook: WeatherOutlook
    let aiText: String?

    private var tint: Color {
        switch outlook.kind {
        case .plow: return .blue
        case .salt: return .teal
        case .mow: return .green
        case .rain: return .indigo
        case .watch: return .orange
        case .quiet: return .green
        }
    }

    var body: some View {
        CardGroup(title: "Outlook") {
            HStack(alignment: .top, spacing: 14) {
                IconTile(icon: outlook.symbol, tint: tint, size: 48)
                VStack(alignment: .leading, spacing: 8) {
                    Text(aiText ?? outlook.text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    if aiText != nil {
                        let purple = Color(light: Look.sparkle, dark: Color(red: 0.74, green: 0.65, blue: 1))
                        Label("AI", systemImage: "sparkles")
                            .font(.caption.weight(.bold)).foregroundStyle(purple)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(purple.opacity(0.14), in: Capsule())
                            .accessibilityLabel("Written by the assistant")
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// The next 24 hours, side by side: time, sky, temperature and the chance of rain or snow.
private struct HourlyStrip: View {
    let hours: [ForecastPeriod]

    var body: some View {
        CardGroup(title: "Next 24 hours") {
            if hours.isEmpty {
                Text("The hourly forecast is not available right now.").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(hours.enumerated()), id: \.offset) { i, h in
                            let chance = h.precipChance ?? 0
                            VStack(spacing: 8) {
                                Text(i == 0 ? "Now" : h.start.formatted(.dateTime.hour()))
                                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                                Image(systemName: h.symbol).weatherSymbolStyle(h.symbol).font(.title2).frame(height: 30)
                                Text(degrees(h.temperatureF)).font(.headline).monospacedDigit()
                                Text(chance >= 10 ? "\(chance)%" : " ").font(.caption.weight(.semibold)).foregroundStyle(WeatherLook.wet)
                            }
                            .frame(width: 56).padding(.vertical, 8)
                            .background(i == 0 ? Look.pill.opacity(0.7) : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }
}

/// Expected snow against the sites' triggers, with the way into the storm flow.
private struct SnowfallCard: View {
    @Environment(AppModel.self) private var model
    let outlook: WeatherOutlook
    let startStorm: () -> Void

    private var canStart: Bool { model.data.can(.editJobs) && !model.data.sites.isEmpty }

    var body: some View {
        CardGroup(title: "Snowfall", footer: "Snow totals from the weather service's forecast. Triggers are set on each client's site.") {
            HStack(spacing: 12) {
                SnowNumber(title: "Next 24 h", inches: outlook.snowNext24)
                SnowNumber(title: "Next 48 h", inches: outlook.snowNext48)
            }
            if outlook.siteCount > 0 {
                FactRow(label: "Over their trigger in 24 h", value: "\(outlook.sitesOverTrigger24) of \(outlook.siteCount)",
                        valueColor: outlook.sitesOverTrigger24 > 0 ? .blue : .primary)
                if outlook.sitesOverTrigger48 != outlook.sitesOverTrigger24 {
                    FactRow(label: "Over their trigger in 48 h", value: "\(outlook.sitesOverTrigger48) of \(outlook.siteCount)")
                }
            }
            if let start = outlook.startAround {
                FactRow(label: "Start around", value: Self.startText(start))
            }
            if canStart {
                if model.data.activeStormRun != nil {
                    Text("A storm is in progress. Follow it on Home or in the Storm planner.").font(.footnote).foregroundStyle(.secondary)
                } else if outlook.sitesOverTrigger48 > 0 {
                    PrimaryActionButton(title: "Start a storm", icon: "snowflake", action: startStorm)
                } else {
                    SecondaryActionButton(title: "Start a storm", icon: "snowflake", action: startStorm)
                }
            }
        }
    }
}

extension SnowfallCard {
    /// "10 AM" today, "Tomorrow 4 AM", otherwise "Wed 4 AM".
    static func startText(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour())
        if Calendar.current.isDateInToday(date) { return time }
        if Calendar.current.isDateInTomorrow(date) { return "Tomorrow \(time)" }
        return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}

private struct SnowNumber: View {
    let title: String
    let inches: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(0.8).foregroundStyle(.secondary).lineLimit(1)
            Text(inchesText(inches)).font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Seven days: the day, the sky, the chance of rain or snow, any snow amount, and the high and low.
private struct DailyList: View {
    let days: [DayForecast]

    var body: some View {
        if !days.isEmpty {
            CardGroup(title: "7-day forecast") {
                ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                    VStack(alignment: .leading, spacing: 14) {
                        if i > 0 { RowDivider() }
                        HStack(spacing: 10) {
                            Text(label(i, d)).font(.headline).lineLimit(1).frame(width: 62, alignment: .leading)
                            Image(systemName: d.symbol).weatherSymbolStyle(d.symbol).font(.title3).frame(width: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.shortForecast).font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
                                if let detail = detail(d) {
                                    Text(detail).font(.caption.weight(.semibold)).foregroundStyle(WeatherLook.wet).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(degrees(d.highF)).font(.headline).monospacedDigit().frame(width: 38, alignment: .trailing)
                            Text(degrees(d.lowF)).font(.headline).foregroundStyle(.secondary).monospacedDigit().frame(width: 38, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func label(_ i: Int, _ d: DayForecast) -> String {
        if i == 0 { return d.isDaytime ? "Today" : "Tonight" }
        return d.start.formatted(.dateTime.weekday(.abbreviated))
    }

    private func detail(_ d: DayForecast) -> String? {
        var parts: [String] = []
        if let c = d.precipChance, c >= 20 { parts.append("\(c)%") }
        if d.snowInches >= 0.1 { parts.append("\(inchesText(d.snowInches)) snow") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
