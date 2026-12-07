import Foundation

/// A short plain-English plan from the forecast and the business's own snow triggers: plow, salt, mow or wait.
/// It is worked out on the device with fixed rules, so it is always there. When the assistant is switched on, the
/// Weather screen may ask it to reword these same numbers (`aiPrompt`), and falls back to this text if it cannot.
public struct WeatherOutlook: Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case plow, salt, mow, rain, watch, quiet
    }

    public var kind: Kind
    public var text: String
    public var snowNext24: Double
    public var snowNext48: Double
    public var siteCount: Int
    public var sitesOverTrigger24: Int
    public var sitesOverTrigger48: Int
    /// When the snow first reaches the lowest trigger (the time to start), if it does in the next 48 hours.
    public var startAround: Date?

    public var symbol: String {
        switch kind {
        case .plow: return "snowflake"
        case .salt: return "aqi.medium"
        case .mow: return "leaf.fill"
        case .rain: return "cloud.rain.fill"
        case .watch: return "binoculars.fill"
        case .quiet: return "checkmark.circle.fill"
        }
    }

    static let snowServices: Set<ServiceKind> = [.snowPlowing, .salting, .shoveling]
    static let lawnServices: Set<ServiceKind> = [.mowing, .landscaping]

    public static func make(report: WeatherReport, sites: [Site], services: Set<ServiceKind>, now: Date,
                            calendar: Calendar = .current) -> WeatherOutlook {
        let doesSnow = services.isEmpty || !services.isDisjoint(with: snowServices)
        let doesLawn = services.isEmpty || !services.isDisjoint(with: lawnServices)
        let doesSalt = services.isEmpty || services.contains(.salting)
        let snow24 = report.snowInches(from: now, to: now.addingTimeInterval(24 * 3600))
        let snow48 = report.snowInches(from: now, to: now.addingTimeInterval(48 * 3600))
        func over(_ inches: Double) -> Int { inches < 0.5 ? 0 : sites.filter { $0.triggerInches <= inches }.count }
        let lowestTrigger = max(sites.map(\.triggerInches).min() ?? 2, 0.5)
        let words = Words(now: now, calendar: calendar)

        // Hour by hour snow for the next 48 hours, to find when it falls and when it reaches the lowest trigger.
        var hourly: [(start: Date, inches: Double)] = []
        for h in 0..<48 {
            let from = now.addingTimeInterval(Double(h) * 3600)
            hourly.append((from, report.snowInches(from: from, to: from.addingTimeInterval(3600))))
        }
        func firstTime(reaching amount: Double, within hours: Int) -> Date? {
            var sum = 0.0
            for slot in hourly.prefix(hours) {
                sum += slot.inches
                if sum >= amount - 1e-9 { return slot.start }
            }
            return nil
        }

        var outlook = WeatherOutlook(kind: .quiet, text: "", snowNext24: snow24, snowNext48: snow48, siteCount: sites.count,
                                     sitesOverTrigger24: over(snow24), sitesOverTrigger48: over(snow48), startAround: nil)
        let iceHour = report.upcomingHours(now: now, count: 24).first { $0.precip == .ice && ($0.precipChance ?? 50) >= 30 }
        let iceTotal = report.iceInches(from: now, to: now.addingTimeInterval(24 * 3600))
        var iceAt: Date? = iceHour?.start
        if iceAt == nil, iceTotal >= 0.01, let slot = report.grid.iceAccumulationMM.first(where: { $0.end > now && $0.value > 0 }) {
            iceAt = max(slot.start, now)
        }
        let iceName = iceHour.map { Self.iceName($0.shortForecast) } ?? "Freezing rain"

        // 1. Enough snow to plow.
        if doesSnow, snow48 >= lowestTrigger {
            let window = snow24 >= lowestTrigger ? 24 : 48
            let total = window == 24 ? snow24 : snow48
            let overCount = window == 24 ? outlook.sitesOverTrigger24 : outlook.sitesOverTrigger48
            let middle = firstTime(reaching: total / 2, within: window) ?? now
            let start = firstTime(reaching: lowestTrigger, within: window).map { calendar.dateInterval(of: .hour, for: $0)?.start ?? $0 }
            outlook.startAround = start
            var text = "\(Self.amount(total)) of snow \(words.dayPart(middle))"
            if !sites.isEmpty { text += ": " + Self.sitesClause(over: overCount, of: sites.count) }
            text += "."
            if let start, start > now.addingTimeInterval(15 * 60) {
                text += " Plan to start \(words.around(start))."
            } else {
                text += " Start as soon as you can."
            }
            let gust = report.grid.summary(from: now, to: now.addingTimeInterval(Double(window) * 3600)).maxGustMph ?? 0
            if let iceAt {
                text += " \(iceName) \(words.around(iceAt)) too: salt after you plow."
            } else if gust >= 30 {
                text += " Gusts to \(Int(gust.rounded())) mph will drift it."
            }
            outlook.kind = .plow
            outlook.text = text
            return outlook
        }

        // 2. Ice, or a little snow under every trigger: salt.
        if doesSnow, let iceAt {
            outlook.kind = .salt
            outlook.text = "\(iceName) \(words.around(iceAt)): salt first."
            return outlook
        }
        if doesSnow, snow24 >= 0.2 {
            let middle = firstTime(reaching: snow24 / 2, within: 24) ?? now
            let under = sites.isEmpty ? "" : ", under your triggers"
            outlook.kind = doesSalt ? .salt : .watch
            outlook.text = "\(Self.amount(snow24)) of snow \(words.dayPart(middle))\(under)." + (doesSalt ? " Salt walks and lots." : "")
            return outlook
        }

        // 3. Snow later in the week.
        if doesSnow, let later = report.periods.first(where: { $0.end > now && ($0.precip == .snow || $0.precip == .ice) && ($0.precipChance ?? 0) >= 30 }) {
            outlook.kind = .watch
            let when = Self.periodName(later.name)
            if later.start < now.addingTimeInterval(48 * 3600) {
                outlook.text = "Light snow possible \(when), under half an inch. Nothing to plow yet."
            } else {
                outlook.text = "Snow possible \(when). Nothing to plow before then."
            }
            return outlook
        }

        // 4. Rain, a good mowing day, or nothing to do.
        let daytime = report.periods.first { $0.isDaytime && $0.end > now }
        let wetHour = report.upcomingHours(now: now, count: 12).first { ($0.precip == .rain || $0.precip == .thunder) && ($0.precipChance ?? 0) >= 50 }
        if let wetHour {
            let what = wetHour.precip == .thunder ? "Storms" : "Rain"
            let chance = wetHour.precipChance.map { " (\($0)%)" } ?? ""
            outlook.kind = .rain
            outlook.text = "\(what) likely \(words.dayPart(wetHour.start))\(chance)." + (doesLawn ? " Plan lawn work around it." : "")
            return outlook
        }
        if doesLawn, let day = daytime, day.temperatureF >= 45, (day.precipChance ?? 0) < 30, day.precip == .dry {
            let when = Self.isTodayName(day.name) ? "" : " \(Self.periodName(day.name))"
            outlook.kind = .mow
            outlook.text = "Dry and \(Int(day.temperatureF.rounded()))°F\(when): good mowing day."
            return outlook
        }
        let high = daytime.map { " High \(Int($0.temperatureF.rounded()))°F." } ?? ""
        outlook.kind = .quiet
        outlook.text = doesSnow ? "No snow or ice in the next 2 days.\(high)" : "Quiet weather ahead.\(high)"
        return outlook
    }

    // MARK: wording

    /// "About 4 in.", "About 2.5 in.", "Under an inch".
    static func amount(_ inches: Double) -> String {
        guard inches >= 1 else { return "Under an inch" }
        let r = (inches * 2).rounded() / 2
        return r == r.rounded() ? "About \(Int(r)) in." : String(format: "About %.1f in.", r)
    }

    static func sitesClause(over: Int, of total: Int) -> String {
        if total == 1 { return over == 1 ? "your site is over its trigger" : "your site is not at its trigger yet" }
        if over == 0 { return "none of your \(total) sites reach their trigger yet" }
        if over == total { return "all \(total) of your sites are over their trigger" }
        return "\(over) of your \(total) sites \(over == 1 ? "is over its" : "are over their") trigger"
    }

    static func iceName(_ shortForecast: String) -> String {
        let s = shortForecast.lowercased()
        if s.contains("freezing drizzle") { return "Freezing drizzle" }
        if s.contains("freezing rain") { return "Freezing rain" }
        if s.contains("sleet") || s.contains("ice pellets") { return "Sleet" }
        return "An icy mix"
    }

    /// "Tuesday Night" reads "Tuesday night"; "Tonight" and "This Afternoon" read in lower case.
    static func periodName(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "later this week" }
        if n.hasPrefix("This ") || n == "Tonight" || n == "Today" || n == "Overnight" { return n.lowercased() }
        return n.replacingOccurrences(of: " Night", with: " night").replacingOccurrences(of: " Afternoon", with: " afternoon")
    }

    static func isTodayName(_ name: String) -> Bool {
        ["Today", "This Afternoon", "This Morning"].contains(name)
    }

    /// Times and parts of the day said the way a person would, in the device's time zone.
    struct Words {
        let now: Date
        let calendar: Calendar
        static let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

        private func dayOffset(_ date: Date) -> Int {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        }

        private func weekday(_ date: Date) -> String {
            Self.weekdays[(calendar.component(.weekday, from: date) + 6) % 7]
        }

        func clock(_ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = calendar.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
            return f.string(from: date)
        }

        /// "overnight", "this afternoon", "tomorrow morning", "Wednesday night".
        func dayPart(_ date: Date) -> String {
            let h = calendar.component(.hour, from: date)
            let nowHour = calendar.component(.hour, from: now)
            switch dayOffset(date) {
            case ...0:
                if h < 5 { return "early this morning" }
                if h < 12 { return "this morning" }
                if h < 17 { return "this afternoon" }
                if h < 21 { return "this evening" }
                return "tonight"
            case 1:
                if h < 6 { return nowHour >= 12 ? "overnight" : "early tomorrow" }
                if h < 12 { return "tomorrow morning" }
                if h < 17 { return "tomorrow afternoon" }
                return "tomorrow night"
            default:
                let w = weekday(date)
                if h < 12 { return "\(w) morning" }
                if h < 17 { return "\(w) afternoon" }
                return "\(w) night"
            }
        }

        /// "around 4 AM", "around 4 AM tomorrow", "around 4 AM Wednesday". Early next morning, seen in the evening, needs no day.
        func around(_ date: Date) -> String {
            let time = clock(date)
            let h = calendar.component(.hour, from: date)
            switch dayOffset(date) {
            case ...0: return "around \(time)"
            case 1: return h < 9 && calendar.component(.hour, from: now) >= 17 ? "around \(time)" : "around \(time) tomorrow"
            default: return "around \(time) \(weekday(date))"
            }
        }
    }

    // MARK: the assistant's version

    /// Changes when the forecast is updated or the site counts change, so the assistant is asked once per update.
    public static func aiCacheKey(report: WeatherReport, outlook: WeatherOutlook) -> String {
        "\(Int(report.fetchedAt.timeIntervalSince1970))|\(outlook.siteCount)|\(outlook.sitesOverTrigger24)|\(outlook.sitesOverTrigger48)|\(outlook.kind.rawValue)"
    }

    /// What is sent to the assistant: forecast numbers and site counts only. No client names, addresses or the yard location.
    public static func aiPrompt(report: WeatherReport, outlook: WeatherOutlook, services: Set<ServiceKind>, now: Date,
                                calendar: Calendar = .current) -> String {
        let words = Words(now: now, calendar: calendar)
        func f(_ x: Double) -> String { String(format: "%.1f", x) }
        var lines: [String] = []
        lines.append("Write a weather outlook for a snow removal and lawn care crew in 1 or 2 short, plain sentences (under 40 words). Say what to do and when. Use only the numbers below and do not make any up. Reply with the outlook only.")
        lines.append("Now: \(words.weekdayAndClock(now)).")
        let names = services.map(\.rawValue).sorted()
        if !names.isEmpty { lines.append("Services: \(names.joined(separator: ", ")).") }
        lines.append("Snow in the next 24 hours: \(f(outlook.snowNext24)) in. Next 48 hours: \(f(outlook.snowNext48)) in.")
        lines.append("Sites: \(outlook.siteCount). Over their trigger with 24-hour snow: \(outlook.sitesOverTrigger24). With 48-hour snow: \(outlook.sitesOverTrigger48).")
        if let start = outlook.startAround { lines.append("Snow reaches the lowest trigger \(words.around(start)).") }
        let hours = report.upcomingHours(now: now, count: 24)
        let sampled = stride(from: 0, to: hours.count, by: 3).map { hours[$0] }
        if !sampled.isEmpty {
            lines.append("Hourly (every 3 hours): " + sampled.map { h in
                "\(words.clock(h.start)) \(Int(h.temperatureF.rounded()))F \(h.precipChance ?? 0)% \(h.shortForecast)" + (h.windMph.map { " wind \(Int($0.rounded()))mph" } ?? "")
            }.joined(separator: "; ") + ".")
        }
        let days = report.days(limit: 3)
        if !days.isEmpty {
            lines.append("Days: " + days.map { d in
                var parts = [d.name]
                if let hi = d.highF { parts.append("high \(Int(hi.rounded()))F") }
                if let lo = d.lowF { parts.append("low \(Int(lo.rounded()))F") }
                parts.append(d.shortForecast)
                if let c = d.precipChance { parts.append("\(c)%") }
                return parts.joined(separator: " ")
            }.joined(separator: "; ") + ".")
        }
        let gust = report.grid.summary(from: now, to: now.addingTimeInterval(24 * 3600)).maxGustMph
        if let gust { lines.append("Strongest gust in 24 hours: \(Int(gust.rounded())) mph.") }
        let ice = report.iceInches(from: now, to: now.addingTimeInterval(24 * 3600))
        if ice >= 0.01 { lines.append("Ice in the next 24 hours: \(String(format: "%.2f", ice)) in.") }
        if !report.alerts.isEmpty { lines.append("Active alerts: \(report.alerts.prefix(3).map(\.event).joined(separator: ", ")).") }
        lines.append("Rule-based draft: \(outlook.text)")
        return lines.joined(separator: "\n")
    }

    /// The assistant's answer if it is usable: one short paragraph of plain text. Nil means use the rule-based outlook.
    public static func cleanAIReply(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        for prefix in ["Outlook:", "Plow outlook:", "**Outlook:**"] where text.lowercased().hasPrefix(prefix.lowercased()) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        let quotes = CharacterSet(charactersIn: "\"'“”*")
        text = text.trimmingCharacters(in: quotes).trimmingCharacters(in: .whitespaces)
        guard text.count >= 12, text.count <= 300, !text.contains("http"), !text.contains("#") else { return nil }
        let lower = text.lowercased()
        let refusals = ["i can't", "i cannot", "i'm unable", "i am unable", "as an ai", "sorry"]
        guard !refusals.contains(where: { lower.contains($0) }) else { return nil }
        return text
    }
}

extension WeatherOutlook.Words {
    /// "Monday 3 PM".
    func weekdayAndClock(_ date: Date) -> String {
        "\(Self.weekdays[(calendar.component(.weekday, from: date) + 6) % 7]) \(clock(date))"
    }
}

/// The last forecast, kept on the device so the Weather screen shows something at once. Saved next to the data file.
public struct WeatherCache: Codable, Equatable, Sendable {
    public var report: WeatherReport
    /// The yard location the forecast is for, rounded like the request. A different yard means the cache is not used.
    public var placeKey: String
    public var aiKey: String?
    public var aiText: String?

    public init(report: WeatherReport, placeKey: String, aiKey: String? = nil, aiText: String? = nil) {
        self.report = report
        self.placeKey = placeKey
        self.aiKey = aiKey
        self.aiText = aiText
    }

    public static func placeKey(for coordinate: Coordinate) -> String { NWSClient.rounded(coordinate) }

    public static func load(from url: URL) -> WeatherCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WeatherCache.self, from: data)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
