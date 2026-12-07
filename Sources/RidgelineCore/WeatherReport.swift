import Foundation

/// The Weather screen's data: hourly and 12-hour forecasts, active alerts and the gridpoint numbers (snow, ice, feels-like).
/// Filled by the National Weather Service today (`NWSClient`). Anything that can produce a `WeatherReport`, such as
/// Apple WeatherKit later, can sit behind `WeatherProvider` without the screen changing.
public protocol WeatherProvider: Sendable {
    /// The line shown under the forecast, for example "Forecast from the National Weather Service".
    var attribution: String { get }
    func report(near coordinate: Coordinate, now: Date) async throws -> WeatherReport
}

public enum WeatherError: Error, Equatable, LocalizedError {
    /// The weather service has no forecast for this place (the NWS covers the United States only).
    case outsideCoverage

    public var errorDescription: String? {
        switch self {
        case .outsideCoverage: return "The National Weather Service covers the United States only."
        }
    }
}

/// Rain, snow or ice, read from a forecast's short text ("Chance Snow Showers", "Freezing Rain Likely").
public enum PrecipKind: String, Codable, Sendable {
    case dry, rain, snow, ice, thunder

    public init(shortForecast: String) {
        let s = shortForecast.lowercased()
        let iceWords = ["freezing rain", "freezing drizzle", "sleet", "ice pellets", "wintry mix", "ice storm"]
        if iceWords.contains(where: { s.contains($0) }) { self = .ice }
        else if s.contains("snow") || s.contains("flurries") || s.contains("blizzard") { self = .snow }
        else if s.contains("thunder") || s.contains("t-storm") { self = .thunder }
        else if s.contains("rain") || s.contains("shower") || s.contains("drizzle") { self = .rain }
        else { self = .dry }
    }
}

/// SF Symbol names for the weather service's short forecasts.
public enum WeatherSymbol {
    public static func name(for shortForecast: String, isDaytime: Bool) -> String {
        let s = shortForecast.lowercased()
        if s.contains("thunder") || s.contains("t-storm") { return "cloud.bolt.rain.fill" }
        if s.contains("blizzard") || (s.contains("blowing snow")) { return "wind.snow" }
        switch PrecipKind(shortForecast: shortForecast) {
        case .ice: return "cloud.sleet.fill"
        case .snow: return s.contains("rain") ? "cloud.sleet.fill" : "cloud.snow.fill"
        case .rain:
            if s.contains("drizzle") { return "cloud.drizzle.fill" }
            if s.contains("heavy") { return "cloud.heavyrain.fill" }
            return "cloud.rain.fill"
        case .thunder: return "cloud.bolt.rain.fill"
        case .dry: break
        }
        if s.contains("fog") || s.contains("haze") || s.contains("smoke") || s.contains("mist") { return "cloud.fog.fill" }
        if s.contains("mostly sunny") || s.contains("mostly clear") { return isDaytime ? "sun.max.fill" : "moon.stars.fill" }
        if s.contains("partly") { return isDaytime ? "cloud.sun.fill" : "cloud.moon.fill" }
        if s.contains("cloudy") || s.contains("overcast") { return "cloud.fill" }
        if s.contains("windy") || s.contains("breezy") || s.contains("blustery") { return "wind" }
        if s.contains("sunny") || s.contains("clear") || s.contains("fair") { return isDaytime ? "sun.max.fill" : "moon.stars.fill" }
        return isDaytime ? "cloud.sun.fill" : "cloud.moon.fill"
    }
}

/// One period of a forecast: an hour (hourly forecast) or a day or night (the 12-hour forecast).
public struct ForecastPeriod: Equatable, Codable, Sendable {
    /// "Tonight", "Tuesday", "Tuesday Night". Empty for hourly periods.
    public var name: String
    public var start: Date
    public var end: Date
    public var isDaytime: Bool
    public var temperatureF: Double
    /// Chance of rain or snow, 0 to 100. Nil when the weather service gives none.
    public var precipChance: Int?
    /// The top of the range ("10 to 15 mph" is 15).
    public var windMph: Double?
    public var windDirection: String
    public var shortForecast: String

    public init(name: String = "", start: Date, end: Date, isDaytime: Bool, temperatureF: Double, precipChance: Int? = nil,
                windMph: Double? = nil, windDirection: String = "", shortForecast: String) {
        self.name = name
        self.start = start
        self.end = end
        self.isDaytime = isDaytime
        self.temperatureF = temperatureF
        self.precipChance = precipChance
        self.windMph = windMph
        self.windDirection = windDirection
        self.shortForecast = shortForecast
    }

    public var symbol: String { WeatherSymbol.name(for: shortForecast, isDaytime: isDaytime) }
    public var precip: PrecipKind { PrecipKind(shortForecast: shortForecast) }
}

/// Reads `/gridpoints/{office}/{x},{y}/forecast` and `/forecast/hourly`: `{"properties":{"periods":[...]}}`.
public enum NWSPeriods {
    public static func parse(_ data: Data) throws -> [ForecastPeriod] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["properties"] as? [String: Any],
              let periods = props["periods"] as? [[String: Any]] else {
            throw RoutingError.badResponse("Forecast response was not readable")
        }
        return periods.compactMap { p -> ForecastPeriod? in
            guard let startText = p["startTime"] as? String, let start = NWSParsing.parseDate(startText),
                  let endText = p["endTime"] as? String, let end = NWSParsing.parseDate(endText), end > start,
                  let temp = temperatureF(p["temperature"], unit: p["temperatureUnit"] as? String) else { return nil }
            var chance: Int?
            if let pop = p["probabilityOfPrecipitation"] as? [String: Any], let v = (pop["value"] as? NSNumber)?.doubleValue, v.isFinite {
                chance = Int(min(max(v, 0), 100).rounded())
            }
            return ForecastPeriod(name: (p["name"] as? String) ?? "", start: start, end: end,
                                  isDaytime: (p["isDaytime"] as? Bool) ?? (p["isDaytime"] as? NSNumber)?.boolValue ?? true,
                                  temperatureF: temp, precipChance: chance,
                                  windMph: windMph(p["windSpeed"]), windDirection: (p["windDirection"] as? String) ?? "",
                                  shortForecast: (p["shortForecast"] as? String) ?? "")
        }
        .sorted { $0.start < $1.start }
    }

    /// A number with a unit ("F" or "C"), or the newer `{"unitCode":"wmoUnit:degC","value":-2.2}` shape.
    static func temperatureF(_ value: Any?, unit: String?) -> Double? {
        if let n = (value as? NSNumber)?.doubleValue, n.isFinite {
            return unit == "C" ? n * 9 / 5 + 32 : n
        }
        if let q = value as? [String: Any], let n = (q["value"] as? NSNumber)?.doubleValue, n.isFinite {
            return ((q["unitCode"] as? String) ?? "").hasSuffix("degC") ? n * 9 / 5 + 32 : n
        }
        return nil
    }

    /// "10 mph", "5 to 15 mph" (the larger number), "20 km/h", or `{"unitCode":"wmoUnit:km_h-1","value":24}`.
    static func windMph(_ value: Any?) -> Double? {
        if let text = value as? String {
            let numbers = text.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
            guard let top = numbers.max() else { return nil }
            return text.lowercased().contains("km") ? top / 1.609344 : top
        }
        if let q = value as? [String: Any], let n = (q["value"] as? NSNumber)?.doubleValue, n.isFinite {
            return ((q["unitCode"] as? String) ?? "").contains("km_h") ? n / 1.609344 : n
        }
        return nil
    }
}

/// An active weather alert for the yard (any kind, not only winter).
public struct WeatherAlert: Equatable, Codable, Sendable, Identifiable {
    public var id: String
    public var event: String
    public var severity: String
    public var headline: String
    public var onset: Date?
    public var ends: Date?
    public var instruction: String?

    public init(id: String, event: String, severity: String, headline: String, onset: Date? = nil, ends: Date? = nil, instruction: String? = nil) {
        self.id = id
        self.event = event
        self.severity = severity
        self.headline = headline
        self.onset = onset
        self.ends = ends
        self.instruction = instruction
    }

    public var isWinter: Bool { NWSAlerts.isWinter(event) }
    /// Warnings and the two worst severities are shown in red, the rest (watches, advisories) in orange.
    public var isUrgent: Bool { severity == "Extreme" || severity == "Severe" || event.lowercased().contains("warning") }
    public var winterAlert: WinterAlert {
        WinterAlert(event: event, severity: severity, headline: headline, onset: onset, ends: ends)
    }
}

/// A day in the 7-day list: the daytime period and the night after it (or just a night, for "Tonight").
public struct DayForecast: Equatable, Sendable, Identifiable {
    public var id: Date { start }
    /// The weather service's name for the first period: "Today", "This Afternoon", "Tonight", "Tuesday".
    public var name: String
    public var start: Date
    public var end: Date
    public var highF: Double?
    public var lowF: Double?
    public var shortForecast: String
    public var isDaytime: Bool
    public var precipChance: Int?
    public var snowInches: Double

    public var symbol: String { WeatherSymbol.name(for: shortForecast, isDaytime: isDaytime) }
}

public struct WeatherReport: Equatable, Codable, Sendable {
    public var fetchedAt: Date
    /// The nearest town, for example "Minneapolis, MN".
    public var place: String?
    public var hourly: [ForecastPeriod]
    public var periods: [ForecastPeriod]
    public var alerts: [WeatherAlert]
    public var grid: NWSForecast

    public init(fetchedAt: Date, place: String?, hourly: [ForecastPeriod], periods: [ForecastPeriod], alerts: [WeatherAlert], grid: NWSForecast) {
        self.fetchedAt = fetchedAt
        self.place = place
        self.hourly = hourly
        self.periods = periods
        self.alerts = alerts
        self.grid = grid
    }

    /// Fresh enough to show without asking the weather service again (15 minutes by default).
    public func isFresh(now: Date, maxAge: TimeInterval = 15 * 60) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age >= -60 && age < maxAge
    }

    /// The hour that holds `now`, or the next one.
    public func current(now: Date) -> ForecastPeriod? {
        hourly.first { $0.start <= now && now < $0.end } ?? hourly.first { $0.end > now }
    }

    public func feelsLikeF(now: Date) -> Double? {
        NWSForecast.value(at: now, in: grid.apparentTemperatureC).map { $0 * 9 / 5 + 32 }
    }

    /// The next `count` hours, starting with the one that holds `now`.
    public func upcomingHours(now: Date, count: Int = 24) -> [ForecastPeriod] {
        Array(hourly.filter { $0.end > now }.prefix(max(count, 0)))
    }

    /// Highest and lowest temperature over the next `hours`, from the hourly forecast.
    public func highLow(now: Date, hours: Int = 24) -> (high: Double, low: Double)? {
        let temps = upcomingHours(now: now, count: hours).map(\.temperatureF)
        guard let high = temps.max(), let low = temps.min() else { return nil }
        return (high, low)
    }

    public func snowInches(from: Date, to: Date) -> Double {
        NWSForecast.total(grid.snowfallMM, from: from, to: to) / 25.4
    }

    public func iceInches(from: Date, to: Date) -> Double {
        NWSForecast.total(grid.iceAccumulationMM, from: from, to: to) / 25.4
    }

    /// The numbers the rest of the app already uses (Home's weather line, the Storm planner, client pages).
    public func summary(now: Date, hours: Double = 24) -> WeatherWindowSummary {
        grid.summary(from: now, to: now.addingTimeInterval(hours * 3600))
    }

    /// The 12-hour forecast paired into days, up to `limit` of them.
    public func days(limit: Int = 7) -> [DayForecast] {
        var out: [DayForecast] = []
        var i = 0
        while i < periods.count && out.count < limit {
            let p = periods[i]
            var day = DayForecast(name: p.name, start: p.start, end: p.end, highF: p.isDaytime ? p.temperatureF : nil,
                                  lowF: p.isDaytime ? nil : p.temperatureF, shortForecast: p.shortForecast, isDaytime: p.isDaytime,
                                  precipChance: p.precipChance, snowInches: 0)
            if p.isDaytime, i + 1 < periods.count, !periods[i + 1].isDaytime {
                let night = periods[i + 1]
                day.lowF = night.temperatureF
                day.end = night.end
                if let n = night.precipChance { day.precipChance = max(day.precipChance ?? 0, n) }
                i += 2
            } else {
                i += 1
            }
            day.snowInches = snowInches(from: day.start, to: day.end)
            out.append(day)
        }
        return out
    }
}

// MARK: - Sample forecast (debug screenshots and previews)

extension WeatherReport {
    /// A winter storm day: snow starting in about two hours, about 5 in. by morning, gusty, with a Winter Storm Warning.
    public static func sampleWinterStorm(now: Date, calendar: Calendar = .current) -> WeatherReport {
        let hourStart = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        func hour(_ h: Int) -> Date { hourStart.addingTimeInterval(Double(h) * 3600) }
        // Snow in inches for each hour from now.
        let snowByHour: [Int: Double] = [2: 0.1, 3: 0.3, 4: 0.5, 5: 0.7, 6: 0.8, 7: 0.8, 8: 0.7, 9: 0.5, 10: 0.4, 11: 0.2, 12: 0.1, 13: 0.1]
        var hourly: [ForecastPeriod] = []
        var snow: [TimedValue] = [], temps: [TimedValue] = [], feels: [TimedValue] = [], wind: [TimedValue] = [], gust: [TimedValue] = []
        for h in 0..<72 {
            let s = snowByHour[h] ?? 0
            let tempF = h < 14 ? 28 - Double(h) * 0.4 : (h < 24 ? 22 + Double(h - 14) * 0.6 : 26 + 4 * sin(Double(h) / 24 * 2 * .pi))
            let windMph = h >= 3 && h <= 12 ? 22.0 : 12.0
            let text: String
            let chance: Int
            switch s {
            case 0.6...: text = "Heavy Snow"; chance = 100
            case 0.25..<0.6: text = "Snow"; chance = 95
            case 0.01..<0.25: text = "Light Snow"; chance = 80
            default:
                if h < 2 { text = "Cloudy"; chance = 40 } else if h < 18 { text = "Mostly Cloudy"; chance = 15 } else { text = "Partly Sunny"; chance = 5 }
            }
            let slotStart = hour(h), slotEnd = hour(h + 1)
            let localHour = calendar.component(.hour, from: slotStart)
            hourly.append(ForecastPeriod(start: slotStart, end: slotEnd, isDaytime: (7..<17).contains(localHour), temperatureF: tempF.rounded(),
                                         precipChance: chance, windMph: windMph, windDirection: "NW", shortForecast: text))
            snow.append(TimedValue(start: slotStart, end: slotEnd, value: s * 25.4))
            temps.append(TimedValue(start: slotStart, end: slotEnd, value: (tempF - 32) * 5 / 9))
            feels.append(TimedValue(start: slotStart, end: slotEnd, value: (tempF - 11 - 32) * 5 / 9))
            wind.append(TimedValue(start: slotStart, end: slotEnd, value: windMph * 1.609344))
            gust.append(TimedValue(start: slotStart, end: slotEnd, value: (windMph + 13) * 1.609344))
        }
        // The 12-hour forecast, in days and nights that turn over at 6 AM and 6 PM.
        let weekdays = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let looks: [(String, Int?)] = [
            ("Heavy Snow", 100), ("Snow", 100), ("Mostly Cloudy", 20), ("Partly Cloudy", 10), ("Sunny", nil),
            ("Mostly Clear", nil), ("Chance Snow Showers", 40), ("Snow Showers Likely", 60), ("Mostly Cloudy", 20),
            ("Partly Cloudy", nil), ("Mostly Sunny", nil), ("Mostly Clear", nil), ("Partly Sunny", 10), ("Cloudy", 20),
        ]
        var periods: [ForecastPeriod] = []
        let nowHour = calendar.component(.hour, from: now)
        var isDay = (6..<18).contains(nowHour)
        var start = now
        let today = calendar.startOfDay(for: now)
        var boundary = calendar.date(byAdding: .hour, value: isDay ? 18 : (nowHour < 6 ? 6 : 30), to: today) ?? now.addingTimeInterval(12 * 3600)
        let highs: [Double] = [29, 24, 31, 35, 27, 30, 33, 36]
        let lows: [Double] = [22, 18, 20, 24, 19, 21, 25, 26]
        for i in 0..<14 {
            let day = i == 0 ? 0 : calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: start)).day ?? 0
            let name: String
            if i == 0 { name = isDay ? "Today" : "Tonight" }
            else {
                let weekday = weekdays[(calendar.component(.weekday, from: start) - 1) % 7]
                name = isDay ? (day == 0 ? "Today" : weekday) : (day == 0 ? "Tonight" : "\(weekday) Night")
            }
            let look = looks[i % looks.count]
            let index = min(i / 2, highs.count - 1)
            periods.append(ForecastPeriod(name: name, start: start, end: boundary, isDaytime: isDay,
                                          temperatureF: isDay ? highs[index] : lows[index], precipChance: look.1,
                                          windMph: i < 2 ? 25 : 10, windDirection: "NW", shortForecast: look.0))
            start = boundary
            boundary = boundary.addingTimeInterval(12 * 3600)
            isDay.toggle()
        }
        let onset = hour(2), ends = hour(20)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "MMMM d 'at' h:mma zzz"
        let alert = WeatherAlert(id: "sample-winter-storm-warning", event: "Winter Storm Warning", severity: "Moderate",
                                 headline: "Winter Storm Warning issued \(f.string(from: hourStart)) until \(f.string(from: ends)) by NWS Twin Cities/Chanhassen MN",
                                 onset: onset, ends: ends,
                                 instruction: "Travel could be very difficult. The hazardous conditions could impact the morning commute.")
        let grid = NWSForecast(snowfallMM: snow, temperatureC: temps, windSpeedKmh: wind, windGustKmh: gust, visibilityM: [],
                               iceAccumulationMM: [], apparentTemperatureC: feels)
        return WeatherReport(fetchedAt: now, place: "Minneapolis, MN", hourly: hourly, periods: periods, alerts: [alert], grid: grid)
    }
}
