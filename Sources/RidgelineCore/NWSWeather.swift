import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// National Weather Service (api.weather.gov): free, US only, no key. Parsing here follows the real
/// response shape: values are intervals like "2026-11-17T12:00:00+00:00/PT6H" in mm, degrees C and km/h.

public struct TimedValue: Equatable, Codable, Sendable {
    public let start: Date
    public let end: Date
    public let value: Double
    public init(start: Date, end: Date, value: Double) {
        self.start = start
        self.end = end
        self.value = value
    }
    public var durationSeconds: Double { end.timeIntervalSince(start) }
}

public enum NWSParsing {
    /// "PT2H", "PT30M", "P1DT12H", "P2D". Months and years are not used by NWS and are rejected.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        guard text.hasPrefix("P") else { return nil }
        var seconds = 0.0
        var number = ""
        var inTime = false
        for ch in text.dropFirst() {
            if ch == "T" { inTime = true; continue }
            if ch.isNumber || ch == "." { number.append(ch); continue }
            guard let n = Double(number) else { return nil }
            number = ""
            switch (ch, inTime) {
            case ("W", false): seconds += n * 604_800
            case ("D", false): seconds += n * 86_400
            case ("H", true): seconds += n * 3_600
            case ("M", true): seconds += n * 60
            case ("S", true): seconds += n
            default: return nil
            }
        }
        return number.isEmpty && seconds > 0 ? seconds : nil
    }

    public static func parseDate(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: text)
    }

    public static func parseInterval(_ text: String) -> (start: Date, end: Date)? {
        let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let start = parseDate(parts[0]), let duration = parseDuration(parts[1]) else { return nil }
        return (start, start.addingTimeInterval(duration))
    }

    /// Reads one series ({"values":[{"validTime":..., "value":...}]}). Null values and bad intervals are skipped.
    static func series(_ properties: [String: Any], _ key: String) -> [TimedValue] {
        guard let block = properties[key] as? [String: Any], let values = block["values"] as? [[String: Any]] else { return [] }
        return values.compactMap { item in
            guard let vt = item["validTime"] as? String, let interval = parseInterval(vt),
                  let v = (item["value"] as? NSNumber)?.doubleValue, v.isFinite else { return nil }
            return TimedValue(start: interval.start, end: interval.end, value: v)
        }
    }
}

public struct WeatherWindowSummary: Equatable, Sendable {
    public var snowfallInches: Double
    public var peakSnowRateInPerHour: Double
    /// Temperature when snow falls hardest, or the coldest temperature in the window if no snow.
    public var temperatureF: Double?
    public var minTemperatureF: Double?
    public var maxWindMph: Double?
    public var maxGustMph: Double?
    public var minVisibilityMiles: Double?

    /// Weather as numbers. The app currently uses only the snowfall total; the rest is available if weather-based routing is ever wanted.
    public var conditions: WeatherConditions {
        WeatherConditions(snowfallRateInPerHour: peakSnowRateInPerHour, accumulationInches: snowfallInches,
                          temperatureF: temperatureF ?? 30, windMph: maxWindMph ?? 0, visibilityMiles: minVisibilityMiles ?? 10)
    }
}

public struct NWSForecast: Equatable, Codable, Sendable {
    public var snowfallMM: [TimedValue]
    public var temperatureC: [TimedValue]
    public var windSpeedKmh: [TimedValue]
    public var windGustKmh: [TimedValue]
    public var visibilityM: [TimedValue]
    /// Ice that builds up on surfaces from freezing rain (gridpoint `iceAccumulation`), in mm.
    public var iceAccumulationMM: [TimedValue]
    /// "Feels like" (gridpoint `apparentTemperature`), in degrees C.
    public var apparentTemperatureC: [TimedValue]

    public init(snowfallMM: [TimedValue], temperatureC: [TimedValue], windSpeedKmh: [TimedValue],
                windGustKmh: [TimedValue], visibilityM: [TimedValue],
                iceAccumulationMM: [TimedValue] = [], apparentTemperatureC: [TimedValue] = []) {
        self.snowfallMM = snowfallMM
        self.temperatureC = temperatureC
        self.windSpeedKmh = windSpeedKmh
        self.windGustKmh = windGustKmh
        self.visibilityM = visibilityM
        self.iceAccumulationMM = iceAccumulationMM
        self.apparentTemperatureC = apparentTemperatureC
    }

    /// Reads the gridpoint response (`/gridpoints/{office}/{x},{y}`).
    public init(gridpointJSON data: Data) throws {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = root["properties"] as? [String: Any] else {
            throw RoutingError.badResponse("Weather response was not readable")
        }
        self.init(snowfallMM: NWSParsing.series(props, "snowfallAmount"),
                  temperatureC: NWSParsing.series(props, "temperature"),
                  windSpeedKmh: NWSParsing.series(props, "windSpeed"),
                  windGustKmh: NWSParsing.series(props, "windGust"),
                  visibilityM: NWSParsing.series(props, "visibility"),
                  iceAccumulationMM: NWSParsing.series(props, "iceAccumulation"),
                  apparentTemperatureC: NWSParsing.series(props, "apparentTemperature"))
    }

    static func overlap(_ v: TimedValue, _ from: Date, _ to: Date) -> Double {
        max(0, min(v.end, to).timeIntervalSince(max(v.start, from)))
    }

    static func value(at t: Date, in series: [TimedValue]) -> Double? {
        series.first { $0.start <= t && t < $0.end }?.value
    }

    /// An amount (snow, ice) inside the window, each interval shared out in proportion to its overlap.
    static func total(_ series: [TimedValue], from: Date, to: Date) -> Double {
        guard to > from else { return 0 }
        return series.reduce(0) { sum, v in
            let o = overlap(v, from, to)
            guard o > 0, v.durationSeconds > 0 else { return sum }
            return sum + v.value * (o / v.durationSeconds)
        }
    }

    /// Snowfall is shared out in proportion to how much of each forecast interval falls inside the window.
    public func summary(from: Date, to: Date) -> WeatherWindowSummary {
        guard to > from else {
            return WeatherWindowSummary(snowfallInches: 0, peakSnowRateInPerHour: 0)
        }
        var totalMM = 0.0
        var peakRateMMperHr = 0.0
        var peakAt: Date?
        for v in snowfallMM {
            let o = Self.overlap(v, from, to)
            guard o > 0, v.durationSeconds > 0 else { continue }
            totalMM += v.value * (o / v.durationSeconds)
            let rate = v.value / (v.durationSeconds / 3600)
            if rate > peakRateMMperHr { peakRateMMperHr = rate; peakAt = max(v.start, from) }
        }
        let temps = temperatureC.filter { Self.overlap($0, from, to) > 0 }.map(\.value)
        let minTempF = temps.min().map { $0 * 9 / 5 + 32 }
        var tempF = minTempF
        if let t = peakAt, let c = Self.value(at: t, in: temperatureC) { tempF = c * 9 / 5 + 32 }

        func maxMph(_ s: [TimedValue]) -> Double? {
            s.filter { Self.overlap($0, from, to) > 0 }.map(\.value).max().map { $0 / 1.609344 }
        }
        let vis = visibilityM.filter { Self.overlap($0, from, to) > 0 }.map(\.value).min().map { $0 / 1609.344 }
        return WeatherWindowSummary(snowfallInches: totalMM / 25.4, peakSnowRateInPerHour: peakRateMMperHr / 25.4,
                                    temperatureF: tempF, minTemperatureF: minTempF,
                                    maxWindMph: maxMph(windSpeedKmh), maxGustMph: maxMph(windGustKmh),
                                    minVisibilityMiles: vis)
    }
}

public struct WinterAlert: Equatable, Sendable {
    public init(event: String, severity: String, headline: String, onset: Date?, ends: Date?) {
        self.event = event
        self.severity = severity
        self.headline = headline
        self.onset = onset
        self.ends = ends
    }

    public let event: String
    public let severity: String
    public let headline: String
    public let onset: Date?
    public let ends: Date?
}

public enum NWSAlerts {
    static let winterWords = ["winter", "snow", "blizzard", "ice storm", "freezing", "sleet", "wind chill", "squall"]

    static func isWinter(_ event: String) -> Bool {
        let lower = event.lowercased()
        return winterWords.contains(where: { lower.contains($0) })
    }

    /// Reads `/alerts/active` and keeps every real alert (not tests or drills), most severe first.
    public static func parseAlerts(_ data: Data) throws -> [WeatherAlert] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            throw RoutingError.badResponse("Alert response was not readable")
        }
        let rank = ["Extreme": 0, "Severe": 1, "Moderate": 2, "Minor": 3]
        return features.compactMap { f -> WeatherAlert? in
            guard let p = f["properties"] as? [String: Any], let event = p["event"] as? String, !event.isEmpty else { return nil }
            if let status = p["status"] as? String, status != "Actual" { return nil }
            let id = (p["id"] as? String) ?? (f["id"] as? String) ?? event
            let instruction = (p["instruction"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return WeatherAlert(id: id, event: event, severity: (p["severity"] as? String) ?? "Unknown",
                                headline: (p["headline"] as? String) ?? event,
                                onset: (p["onset"] as? String).flatMap(NWSParsing.parseDate),
                                ends: ((p["ends"] as? String) ?? (p["expires"] as? String)).flatMap(NWSParsing.parseDate),
                                instruction: (instruction?.isEmpty ?? true) ? nil : instruction)
        }
        .sorted { (rank[$0.severity] ?? 9, $0.event) < (rank[$1.severity] ?? 9, $1.event) }
    }

    /// Reads `/alerts/active` and keeps winter-related alerts, most severe first.
    public static func parseWinterAlerts(_ data: Data) throws -> [WinterAlert] {
        try parseAlerts(data).filter(\.isWinter).map(\.winterAlert)
    }
}

/// Fetches NWS data. Weather is requested for the depot rounded to about 1 km, not for customer addresses.
/// NWS asks apps to identify themselves: pass a User-Agent with your app name and a contact address.
public struct NWSClient: Sendable {
    public let client: HTTPClient
    public let userAgent: String
    public let baseURL: URL

    public init(client: HTTPClient = URLSessionHTTPClient(), userAgent: String,
                baseURL: URL = URL(string: "https://api.weather.gov")!) {
        self.client = client
        self.userAgent = userAgent
        self.baseURL = baseURL
    }

    static func rounded(_ c: Coordinate) -> String {
        String(format: "%.2f,%.2f", c.latitude, c.longitude)
    }

    func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (data, status) = try await client.send(request)
        guard status == 200 else { throw RoutingError.badResponse("Weather service returned HTTP \(status)") }
        return data
    }

    /// The links `/points` gives for a place: the gridpoint numbers, the 12-hour and hourly forecasts, and the town name.
    public struct PointLinks: Equatable, Sendable {
        public var grid: URL
        public var forecast: URL?
        public var hourly: URL?
        public var place: String?
        /// The stations near the grid point, nearest first (`observationStations`). Used for verified weather.
        public var stations: URL? = nil
    }

    /// Only links that stay on the weather service are followed.
    private func onService(_ text: Any?) -> URL? {
        guard let s = text as? String, let url = URL(string: s), url.scheme == baseURL.scheme, url.host == baseURL.host else { return nil }
        return url
    }

    public func points(near coordinate: Coordinate) async throws -> PointLinks {
        let pointsURL = baseURL.appendingPathComponent("points/\(Self.rounded(coordinate))")
        var request = URLRequest(url: pointsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (pointsData, status) = try await client.send(request)
        // The weather service answers 404 for places it does not cover (outside the United States).
        if status == 404 { throw WeatherError.outsideCoverage }
        guard status == 200 else { throw RoutingError.badResponse("Weather service returned HTTP \(status)") }
        guard let root = try? JSONSerialization.jsonObject(with: pointsData) as? [String: Any],
              let props = root["properties"] as? [String: Any],
              props["forecastGridData"] is String else {
            throw RoutingError.badResponse("Weather location lookup was not readable")
        }
        guard let gridURL = onService(props["forecastGridData"]) else {
            throw RoutingError.badResponse("Weather service sent an unexpected link")
        }
        var place: String?
        if let rel = (props["relativeLocation"] as? [String: Any])?["properties"] as? [String: Any],
           let city = rel["city"] as? String, !city.isEmpty {
            place = (rel["state"] as? String).map { $0.isEmpty ? city : "\(city), \($0)" } ?? city
        }
        return PointLinks(grid: gridURL, forecast: onService(props["forecast"]), hourly: onService(props["forecastHourly"]), place: place,
                          stations: onService(props["observationStations"]))
    }

    public func forecast(near coordinate: Coordinate) async throws -> NWSForecast {
        let links = try await points(near: coordinate)
        return try NWSForecast(gridpointJSON: try await get(links.grid))
    }

    /// Everything the Weather screen shows. The gridpoint numbers are required; the hourly and 12-hour forecasts and the
    /// alerts are each optional, so one slow piece of the weather service does not leave the screen empty.
    public func report(near coordinate: Coordinate, now: Date) async throws -> WeatherReport {
        let links = try await points(near: coordinate)
        let grid = try NWSForecast(gridpointJSON: try await get(links.grid))
        var hourly: [ForecastPeriod] = []
        if let url = links.hourly, let data = try? await get(url) { hourly = (try? NWSPeriods.parse(data)) ?? [] }
        var periods: [ForecastPeriod] = []
        if let url = links.forecast, let data = try? await get(url) { periods = (try? NWSPeriods.parse(data)) ?? [] }
        var alerts: [WeatherAlert] = []
        if let url = alertsURL(coordinate), let data = try? await get(url) { alerts = (try? NWSAlerts.parseAlerts(data)) ?? [] }
        return WeatherReport(fetchedAt: now, place: links.place, hourly: hourly, periods: periods, alerts: alerts, grid: grid)
    }

    private func alertsURL(_ coordinate: Coordinate) -> URL? {
        var c = URLComponents(url: baseURL.appendingPathComponent("alerts/active"), resolvingAgainstBaseURL: false)
        c?.queryItems = [URLQueryItem(name: "point", value: Self.rounded(coordinate))]
        return c?.url
    }

    public func activeWinterAlerts(near coordinate: Coordinate) async throws -> [WinterAlert] {
        var c = URLComponents(url: baseURL.appendingPathComponent("alerts/active"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "point", value: Self.rounded(coordinate))]
        return try NWSAlerts.parseWinterAlerts(try await get(c.url!))
    }
}

extension NWSClient: WeatherProvider {
    public var attribution: String { "Forecast from the National Weather Service" }
}
