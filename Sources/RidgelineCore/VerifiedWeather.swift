import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Verified weather on every visit and storm (Ridgeline Ops Pro, phase 5).
//
// Source: the National Weather Service API (api.weather.gov). Free, no key, United States only. For each visit the app
// asks for the property's approximate location (rounded to about 1 km) and stores:
// - the nearest reporting station's observation closest in time to the check-in: temperature, liquid precipitation in the
//   last 1, 3 and 6 hours when the station reports it, snow depth when the station's report carries it (the METAR
//   "4/sss" remark, mostly at 00, 06, 12 and 18 UTC at staffed airports), and the present weather text;
// - the NWS forecast grid's snowfall amount for the visit's period, labelled "NWS grid estimate": a model estimate on a
//   2.5 km grid, not a measurement, and only available while the grid still covers the time (about half a day back);
// - the source, station id, name and distance, the observation time and the retrieval time.
// The verified block is set by code only. There is no screen to type or change it. Once attached to a visit it is
// part of the visit log's hash chain (VisitLog.swift), so a change is detectable. If the weather service has nothing
// (outside the United States, no station near, no report in time), "not available" is stored with the reason.

// MARK: - What is stored

public struct VerifiedWeatherStation: Equatable, Codable, Sendable {
    /// "KMSP".
    public var id: String
    /// "Minneapolis-St Paul International Airport".
    public var name: String
    public var latitude: Double
    public var longitude: Double
    /// From the property's rounded location to the station.
    public var distanceMiles: Double

    public init(id: String, name: String, latitude: Double, longitude: Double, distanceMiles: Double) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.distanceMiles = (distanceMiles * 10).rounded() / 10
    }

    /// "KMSP Minneapolis-St Paul International Airport, 6.2 mi away".
    public var text: String {
        let label = name.isEmpty ? id : "\(id) \(name)"
        return "\(label), \(MaterialFormat.number(distanceMiles)) mi away"
    }
}

/// One station report, converted to US units. Nil fields were not reported.
public struct VerifiedWeatherObservation: Equatable, Codable, Sendable {
    public var observedAt: Date
    public var temperatureF: Double?
    /// Liquid precipitation (melted snow included), as the station reported it.
    public var precipLastHourInches: Double?
    public var precipLast3HoursInches: Double?
    public var precipLast6HoursInches: Double?
    /// Snow on the ground, only when the station's report carried it.
    public var snowDepthInches: Double?
    /// "Light Snow", "Mostly Cloudy". Empty when the station gave none.
    public var presentWeather: String
    public var windMph: Double?

    public init(observedAt: Date, temperatureF: Double? = nil, precipLastHourInches: Double? = nil, precipLast3HoursInches: Double? = nil,
                precipLast6HoursInches: Double? = nil, snowDepthInches: Double? = nil, presentWeather: String = "", windMph: Double? = nil) {
        self.observedAt = observedAt
        self.temperatureF = temperatureF.map { ($0 * 10).rounded() / 10 }
        self.precipLastHourInches = precipLastHourInches.map(Self.hundredths)
        self.precipLast3HoursInches = precipLast3HoursInches.map(Self.hundredths)
        self.precipLast6HoursInches = precipLast6HoursInches.map(Self.hundredths)
        self.snowDepthInches = snowDepthInches
        self.presentWeather = presentWeather
        self.windMph = windMph.map { $0.rounded() }
    }

    static func hundredths(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}

/// The NWS forecast grid's snowfall for a period. A model estimate, never shown as a measurement.
public struct VerifiedWeatherGridEstimate: Equatable, Codable, Sendable {
    public static let label = "NWS grid estimate"

    public var snowfallInches: Double
    public var from: Date
    public var to: Date
    /// When the grid no longer reached back to `from`: the start of the part it covered.
    public var coveredFrom: Date?
    /// "MPX/107,71": the forecast office and grid cell.
    public var gridID: String

    public init(snowfallInches: Double, from: Date, to: Date, coveredFrom: Date? = nil, gridID: String) {
        self.snowfallInches = (snowfallInches * 10).rounded() / 10
        self.from = from
        self.to = to
        self.coveredFrom = coveredFrom
        self.gridID = gridID
    }
}

/// The verified weather for one visit. Made by `VerifiedWeatherBuilder`, never typed by a person.
public struct VerifiedWeather: Equatable, Codable, Sendable {
    public static let nwsSource = "National Weather Service (api.weather.gov)"

    public var source: String
    /// When the weather service was asked.
    public var retrievedAt: Date
    /// The time the weather is for (the check-in).
    public var forTime: Date
    /// The location sent to the weather service, rounded to two decimals (about 1 km). Nil when there was none.
    public var lookupLatitude: Double?
    public var lookupLongitude: Double?
    public var station: VerifiedWeatherStation?
    public var observation: VerifiedWeatherObservation?
    /// Why there is no observation.
    public var observationNote: String?
    public var grid: VerifiedWeatherGridEstimate?
    /// Why there is no grid estimate, or a note on it.
    public var gridNote: String?
    /// Set when nothing at all is available, with the reason.
    public var notAvailableReason: String?

    public init(source: String = VerifiedWeather.nwsSource, retrievedAt: Date, forTime: Date, lookup: Coordinate? = nil,
                station: VerifiedWeatherStation? = nil, observation: VerifiedWeatherObservation? = nil, observationNote: String? = nil,
                grid: VerifiedWeatherGridEstimate? = nil, gridNote: String? = nil, notAvailableReason: String? = nil) {
        self.source = source
        self.retrievedAt = retrievedAt
        self.forTime = forTime
        self.lookupLatitude = lookup?.latitude
        self.lookupLongitude = lookup?.longitude
        self.station = station
        self.observation = observation
        self.observationNote = observationNote
        self.grid = grid
        self.gridNote = gridNote
        self.notAvailableReason = notAvailableReason
    }

    public static func notAvailable(_ reason: String, forTime: Date, retrievedAt: Date, lookup: Coordinate? = nil) -> VerifiedWeather {
        VerifiedWeather(retrievedAt: retrievedAt, forTime: forTime, lookup: lookup, notAvailableReason: reason)
    }

    public var isAvailable: Bool { observation != nil || grid != nil }
}

/// The verified weather for a whole storm: totals across the storm window at the nearest station, and the grid's
/// snowfall for the window. Saved on the storm by code once the storm is finished.
public struct StormVerifiedWeather: Equatable, Codable, Sendable {
    public var source: String
    public var retrievedAt: Date
    public var from: Date
    public var to: Date
    public var lookupLatitude: Double?
    public var lookupLongitude: Double?
    public var station: VerifiedWeatherStation?
    public var observationCount: Int
    /// Liquid precipitation (melted snow included), the sum of the station's hourly reports in the window.
    public var precipitationInches: Double?
    public var minTemperatureF: Double?
    public var maxTemperatureF: Double?
    public var maxSnowDepthInches: Double?
    /// Distinct present weather texts in the window, in order seen: "Light Snow", "Snow", "Freezing Rain".
    public var conditions: [String]
    public var observationNote: String?
    public var grid: VerifiedWeatherGridEstimate?
    public var gridNote: String?
    public var notAvailableReason: String?

    public init(source: String = VerifiedWeather.nwsSource, retrievedAt: Date, from: Date, to: Date, lookup: Coordinate? = nil,
                station: VerifiedWeatherStation? = nil, observationCount: Int = 0, precipitationInches: Double? = nil,
                minTemperatureF: Double? = nil, maxTemperatureF: Double? = nil, maxSnowDepthInches: Double? = nil, conditions: [String] = [],
                observationNote: String? = nil, grid: VerifiedWeatherGridEstimate? = nil, gridNote: String? = nil, notAvailableReason: String? = nil) {
        self.source = source
        self.retrievedAt = retrievedAt
        self.from = from
        self.to = to
        self.lookupLatitude = lookup?.latitude
        self.lookupLongitude = lookup?.longitude
        self.station = station
        self.observationCount = observationCount
        self.precipitationInches = precipitationInches.map(VerifiedWeatherObservation.hundredths)
        self.minTemperatureF = minTemperatureF.map { ($0 * 10).rounded() / 10 }
        self.maxTemperatureF = maxTemperatureF.map { ($0 * 10).rounded() / 10 }
        self.maxSnowDepthInches = maxSnowDepthInches
        self.conditions = conditions
        self.observationNote = observationNote
        self.grid = grid
        self.gridNote = gridNote
        self.notAvailableReason = notAvailableReason
    }

    public var isAvailable: Bool { observationCount > 0 || grid != nil }
}

// MARK: - Reading the weather service

/// A reporting station from `/gridpoints/{wfo}/{x},{y}/stations` (nearest first).
public struct NWSStation: Equatable, Sendable {
    public var id: String
    public var name: String
    public var coordinate: Coordinate

    public init(id: String, name: String, coordinate: Coordinate) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
    }

    public static func parseList(_ data: Data) throws -> [NWSStation] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            throw RoutingError.badResponse("Station list was not readable")
        }
        return features.compactMap { f in
            guard let p = f["properties"] as? [String: Any], let id = p["stationIdentifier"] as? String, !id.isEmpty,
                  let geometry = f["geometry"] as? [String: Any], let c = geometry["coordinates"] as? [Any], c.count >= 2,
                  let lon = (c[0] as? NSNumber)?.doubleValue, let lat = (c[1] as? NSNumber)?.doubleValue,
                  lat.isFinite, lon.isFinite else { return nil }
            let name = ((p["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return NWSStation(id: id, name: name, coordinate: Coordinate(latitude: lat, longitude: lon))
        }
    }
}

/// One report from `/stations/{id}/observations`, in the service's units (degrees C, mm, km/h).
public struct NWSObservation: Equatable, Sendable {
    public var stationID: String
    public var stationName: String
    public var timestamp: Date
    public var textDescription: String
    public var temperatureC: Double?
    public var precipLastHourMM: Double?
    public var precipLast3HoursMM: Double?
    public var precipLast6HoursMM: Double?
    public var windKmh: Double?
    /// From the raw METAR's "4/sss" remark, in inches.
    public var snowDepthInches: Double?
    /// Short names of the present weather ("snow", "rain", "freezing_rain"), for storm conditions.
    public var weatherKinds: [String]

    public init(stationID: String, stationName: String = "", timestamp: Date, textDescription: String = "", temperatureC: Double? = nil,
                precipLastHourMM: Double? = nil, precipLast3HoursMM: Double? = nil, precipLast6HoursMM: Double? = nil,
                windKmh: Double? = nil, snowDepthInches: Double? = nil, weatherKinds: [String] = []) {
        self.stationID = stationID
        self.stationName = stationName
        self.timestamp = timestamp
        self.textDescription = textDescription
        self.temperatureC = temperatureC
        self.precipLastHourMM = precipLastHourMM
        self.precipLast3HoursMM = precipLast3HoursMM
        self.precipLast6HoursMM = precipLast6HoursMM
        self.windKmh = windKmh
        self.snowDepthInches = snowDepthInches
        self.weatherKinds = weatherKinds
    }

    /// A value block like {"unitCode":"wmoUnit:degC","value":4,"qualityControl":"V"}, converted to `wanted`.
    /// Values the service marked as rejected (quality control "X") are dropped.
    static func value(_ props: [String: Any], _ key: String, _ wanted: String) -> Double? {
        guard let block = props[key] as? [String: Any], let v = (block["value"] as? NSNumber)?.doubleValue, v.isFinite else { return nil }
        if let qc = block["qualityControl"] as? String, qc == "X" { return nil }
        let unit = (block["unitCode"] as? String ?? "").replacingOccurrences(of: "wmoUnit:", with: "").replacingOccurrences(of: "unit:", with: "")
        switch (unit, wanted) {
        case (wanted, _), ("", _): return v
        case ("degF", "degC"): return (v - 32) * 5 / 9
        case ("m", "mm"): return v * 1000
        case ("cm", "mm"): return v * 10
        case ("m_s-1", "km_h-1"): return v * 3.6
        default: return nil
        }
    }

    /// Snow depth from a METAR's remarks: "4/005" is 5 inches on the ground.
    public static func snowDepthInches(fromMETAR raw: String) -> Double? {
        guard let rmk = raw.range(of: " RMK ") else { return nil }
        for token in raw[rmk.upperBound...].split(separator: " ") where token.count == 5 && token.hasPrefix("4/") {
            let digits = token.dropFirst(2)
            if digits.allSatisfy(\.isNumber), let n = Double(digits) { return n }
        }
        return nil
    }

    public static func parseList(_ data: Data) throws -> [NWSObservation] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            throw RoutingError.badResponse("Station reports were not readable")
        }
        return features.compactMap { f -> NWSObservation? in
            guard let p = f["properties"] as? [String: Any], let ts = p["timestamp"] as? String, let at = NWSParsing.parseDate(ts) else { return nil }
            let id = (p["stationId"] as? String) ?? ((p["station"] as? String)?.split(separator: "/").last.map(String.init) ?? "")
            let kinds = ((p["presentWeather"] as? [[String: Any]]) ?? []).compactMap { $0["weather"] as? String }
            return NWSObservation(stationID: id, stationName: (p["stationName"] as? String) ?? "", timestamp: at,
                                  textDescription: ((p["textDescription"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                  temperatureC: value(p, "temperature", "degC"),
                                  precipLastHourMM: value(p, "precipitationLastHour", "mm"),
                                  precipLast3HoursMM: value(p, "precipitationLast3Hours", "mm"),
                                  precipLast6HoursMM: value(p, "precipitationLast6Hours", "mm"),
                                  windKmh: value(p, "windSpeed", "km_h-1"),
                                  snowDepthInches: (p["rawMessage"] as? String).flatMap(snowDepthInches(fromMETAR:)),
                                  weatherKinds: kinds)
        }
        .sorted { $0.timestamp < $1.timestamp }
    }

    var asStored: VerifiedWeatherObservation {
        VerifiedWeatherObservation(observedAt: timestamp, temperatureF: temperatureC.map { $0 * 9 / 5 + 32 },
                                   precipLastHourInches: precipLastHourMM.map { $0 / 25.4 },
                                   precipLast3HoursInches: precipLast3HoursMM.map { $0 / 25.4 },
                                   precipLast6HoursInches: precipLast6HoursMM.map { $0 / 25.4 },
                                   snowDepthInches: snowDepthInches, presentWeather: textDescription,
                                   windMph: windKmh.map { $0 / 1.609344 })
    }
}

// MARK: - Choosing the station, the report and the grid period (pure, tested)

public enum VerifiedWeatherBuilder {
    /// A report more than this far from the visit is not used.
    public static let maxObservationGap: TimeInterval = 90 * 60
    /// Stations farther than this from the property are not used.
    public static let maxStationMiles = 50.0
    /// How many of the nearest stations are tried before giving up on an observation.
    public static let stationsTried = 3
    /// The weather service keeps station reports for about seven days.
    public static let observationHistory: TimeInterval = 7 * 86_400

    /// The location sent to the weather service: two decimals, about 1 km.
    public static func rounded(_ c: Coordinate) -> Coordinate {
        Coordinate(latitude: (c.latitude * 100).rounded() / 100, longitude: (c.longitude * 100).rounded() / 100)
    }

    public static func miles(_ a: Coordinate, _ b: Coordinate) -> Double { Geo.distanceMeters(a, b) / 1609.344 }

    /// The stations to try, nearest first, within `maxStationMiles`.
    public static func candidates(_ stations: [NWSStation], near point: Coordinate) -> [(station: NWSStation, miles: Double)] {
        stations.map { ($0, miles(point, $0.coordinate)) }
            .filter { $0.1 <= maxStationMiles }
            .sorted { $0.1 < $1.1 }
            .prefix(stationsTried).map { (station: $0.0, miles: $0.1) }
    }

    /// The report closest in time to `t`, within `maxObservationGap`. On a tie the earlier report wins; a report with a
    /// temperature beats one without when both are equally close.
    public static func closest(_ observations: [NWSObservation], to t: Date) -> NWSObservation? {
        observations
            .filter { abs($0.timestamp.timeIntervalSince(t)) <= maxObservationGap }
            .min { a, b in
                let da = abs(a.timestamp.timeIntervalSince(t)), db = abs(b.timestamp.timeIntervalSince(t))
                if da != db { return da < db }
                if (a.temperatureC != nil) != (b.temperatureC != nil) { return a.temperatureC != nil }
                return a.timestamp < b.timestamp
            }
    }

    /// The grid's snowfall for the period, or the reason there is none.
    public static func gridEstimate(_ grid: NWSForecast?, gridID: String, from: Date, to: Date) -> (VerifiedWeatherGridEstimate?, String?) {
        guard let grid else { return (nil, "The forecast grid could not be read.") }
        let periodEnd = max(to, from.addingTimeInterval(60))
        guard let earliest = grid.snowfallMM.map(\.start).min(), let latest = grid.snowfallMM.map(\.end).max() else {
            return (nil, "The forecast grid had no snowfall numbers.")
        }
        guard earliest < periodEnd, latest > from else {
            return (nil, "The forecast grid no longer covers this time. The weather service keeps only the current forecast, about half a day back.")
        }
        let start = max(from, earliest)
        let end = min(periodEnd, latest)
        let inches = NWSForecast.total(grid.snowfallMM, from: start, to: end) / 25.4
        let estimate = VerifiedWeatherGridEstimate(snowfallInches: inches, from: from, to: periodEnd,
                                                   coveredFrom: start > from ? start : nil, gridID: gridID)
        return (estimate, start > from ? "Covers only part of the period: the grid did not reach back further." : nil)
    }

    /// The verified weather for a visit from what the weather service sent.
    /// - observations: reports per station id (only the stations tried need to be present).
    public static func visit(time: Date, periodStart: Date, periodEnd: Date, lookup: Coordinate, stations: [NWSStation],
                             observations: [String: [NWSObservation]], grid: NWSForecast?, gridID: String, retrievedAt: Date) -> VerifiedWeather {
        let tried = candidates(stations, near: lookup)
        var station: VerifiedWeatherStation?
        var observation: VerifiedWeatherObservation?
        var note: String?
        if tried.isEmpty {
            note = stations.isEmpty ? "The weather service lists no reporting station for this area."
                                    : "No reporting station within \(Int(maxStationMiles)) miles."
        } else {
            for c in tried {
                if let o = closest(observations[c.station.id] ?? [], to: time) {
                    station = VerifiedWeatherStation(id: c.station.id, name: c.station.name, latitude: c.station.coordinate.latitude,
                                                     longitude: c.station.coordinate.longitude, distanceMiles: c.miles)
                    observation = o.asStored
                    break
                }
            }
            if observation == nil {
                let ids = tried.map(\.station.id).joined(separator: ", ")
                note = "No station report within \(Int(maxObservationGap / 60)) minutes of the visit (tried \(ids))."
            }
        }
        let (estimate, gridNote) = gridEstimate(grid, gridID: gridID, from: periodStart, to: periodEnd)
        var weather = VerifiedWeather(retrievedAt: retrievedAt, forTime: time, lookup: lookup, station: station, observation: observation,
                                      observationNote: note, grid: estimate, gridNote: gridNote)
        if !weather.isAvailable {
            weather.notAvailableReason = [note, gridNote].compactMap { $0 }.joined(separator: " ")
        }
        return weather
    }

    /// Hour buckets for precipitation: a routine report near the end of the hour (:45 or later) closes the next hour.
    static func hourKey(_ d: Date) -> Int {
        let s = Int(d.timeIntervalSince1970)
        let hour = s / 3600
        return (s % 3600) >= 45 * 60 ? hour + 1 : hour
    }

    /// The storm's totals at the nearest station that reported in the window, and the grid's snowfall for it.
    public static func storm(from: Date, to: Date, lookup: Coordinate, stations: [NWSStation], observations: [String: [NWSObservation]],
                             grid: NWSForecast?, gridID: String, retrievedAt: Date) -> StormVerifiedWeather {
        let tried = candidates(stations, near: lookup)
        var result = StormVerifiedWeather(retrievedAt: retrievedAt, from: from, to: to, lookup: lookup)
        let slack: TimeInterval = 30 * 60
        var found = false
        for c in tried {
            let inWindow = (observations[c.station.id] ?? []).filter { $0.timestamp >= from.addingTimeInterval(-slack) && $0.timestamp <= to.addingTimeInterval(slack) }
            guard !inWindow.isEmpty else { continue }
            found = true
            result.station = VerifiedWeatherStation(id: c.station.id, name: c.station.name, latitude: c.station.coordinate.latitude,
                                                    longitude: c.station.coordinate.longitude, distanceMiles: c.miles)
            result.observationCount = inWindow.count
            let temps = inWindow.compactMap(\.temperatureC).map { $0 * 9 / 5 + 32 }
            result.minTemperatureF = temps.min().map { ($0 * 10).rounded() / 10 }
            result.maxTemperatureF = temps.max().map { ($0 * 10).rounded() / 10 }
            result.maxSnowDepthInches = inWindow.compactMap(\.snowDepthInches).max()
            // One value per hour: the largest "last hour" amount reported for that hour (a special report mid-hour
            // counts from the last routine report, so the routine one at the end of the hour holds the hour's total).
            var perHour: [Int: Double] = [:]
            for o in inWindow where o.timestamp >= from && o.timestamp <= to.addingTimeInterval(slack) {
                guard let mm = o.precipLastHourMM else { continue }
                perHour[hourKey(o.timestamp), default: 0] = max(perHour[hourKey(o.timestamp)] ?? 0, mm)
            }
            if !perHour.isEmpty { result.precipitationInches = VerifiedWeatherObservation.hundredths(perHour.values.reduce(0, +) / 25.4) }
            var seen: [String] = []
            for o in inWindow where !o.textDescription.isEmpty && !o.weatherKinds.isEmpty && !seen.contains(o.textDescription) {
                seen.append(o.textDescription)
            }
            result.conditions = Array(seen.prefix(6))
            break
        }
        if !found {
            result.observationNote = tried.isEmpty ? "No reporting station within \(Int(maxStationMiles)) miles."
                                                   : "No station reports in the storm window (tried \(tried.map(\.station.id).joined(separator: ", ")))."
        }
        let (estimate, gridNote) = gridEstimate(grid, gridID: gridID, from: from, to: to)
        result.grid = estimate
        result.gridNote = gridNote
        if !result.isAvailable { result.notAvailableReason = [result.observationNote, gridNote].compactMap { $0 }.joined(separator: " ") }
        return result
    }
}

// MARK: - What to look up

/// A visit that still needs its verified weather.
public struct VisitWeatherRequest: Equatable, Sendable {
    public var visitID: UUID
    /// Rounded to about 1 km.
    public var lookup: Coordinate
    public var time: Date
    public var periodStart: Date
    public var periodEnd: Date

    public init(visitID: UUID, lookup: Coordinate, time: Date, periodStart: Date, periodEnd: Date) {
        self.visitID = visitID
        self.lookup = lookup
        self.time = time
        self.periodStart = periodStart
        self.periodEnd = periodEnd
    }
}

public enum VisitWeatherTask: Equatable, Sendable {
    /// Ask the weather service.
    case fetch(VisitWeatherRequest)
    /// Nothing to ask: stamp "not available" with this reason now.
    case notAvailable(visitID: UUID, reason: String, forTime: Date)
}

public struct StormWeatherRequest: Equatable, Sendable {
    public var runID: UUID
    public var lookup: Coordinate
    public var from: Date
    public var to: Date
}

public enum StormWeatherTask: Equatable, Sendable {
    case fetch(StormWeatherRequest)
    case notAvailable(runID: UUID, reason: String, from: Date, to: Date)
}

public enum VerifiedWeatherOutcome<Stamp: Sendable>: Sendable {
    /// Store this (it may say "not available" with a reason).
    case stamp(Stamp)
    /// Nothing stored: try again later (no signal, the service is busy, the station has not reported yet).
    case retryLater(String)
}

extension AppData {
    /// Visits are stamped only if logged in the last 30 days, so a phone that just got the update does not stamp years
    /// of history with "not available".
    public static let verifiedWeatherLookback: TimeInterval = 30 * 86_400

    /// The location a visit's weather is looked up for: the property's map point, else the visit's GPS point, rounded.
    public func weatherLookup(for record: VisitRecord) -> Coordinate? {
        if let site = sites.first(where: { $0.id == record.siteID }), let lat = site.latitude, let lon = site.longitude {
            return VerifiedWeatherBuilder.rounded(Coordinate(latitude: lat, longitude: lon))
        }
        return record.gpsPoint.map { VerifiedWeatherBuilder.rounded($0.coordinate) }
    }

    /// The grid period for a visit: from the storm's start (when the visit belongs to a storm that began at most 48 hours
    /// before) or the 12 hours before check-out, to check-out (or check-in).
    public func weatherPeriod(for record: VisitRecord) -> (from: Date, to: Date) {
        let end = max(record.departure ?? record.arrival, record.arrival)
        let stormName = record.stormID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stormName.isEmpty, let run = stormRuns.last(where: { $0.stormName == stormName && $0.startedAt <= record.arrival }),
           record.arrival.timeIntervalSince(run.startedAt) <= 48 * 3600 {
            return (run.startedAt, end)
        }
        return (end.addingTimeInterval(-12 * 3600), end)
    }

    /// What still needs verified weather, newest visits first.
    public func pendingVisitWeather(now: Date, limit: Int = 20) -> [VisitWeatherTask] {
        let stamped = Set((visitLog.weatherStamps ?? []).map(\.visitID))
        var out: [VisitWeatherTask] = []
        for entry in visitLog.entries.reversed() {
            let r = entry.record
            guard !stamped.contains(r.id), r.arrival <= now.addingTimeInterval(5 * 60),
                  now.timeIntervalSince(r.arrival) <= Self.verifiedWeatherLookback else { continue }
            if now.timeIntervalSince(r.arrival) > VerifiedWeatherBuilder.observationHistory {
                out.append(.notAvailable(visitID: r.id, reason: "The weather service keeps station reports for about 7 days, and this visit reached this phone after that.", forTime: r.arrival))
            } else if let lookup = weatherLookup(for: r) {
                let period = weatherPeriod(for: r)
                out.append(.fetch(VisitWeatherRequest(visitID: r.id, lookup: lookup, time: r.arrival, periodStart: period.from, periodEnd: period.to)))
            } else {
                out.append(.notAvailable(visitID: r.id, reason: "The property is not on the map and the visit has no GPS point, so there was no place to look up.", forTime: r.arrival))
            }
            if out.count >= limit { break }
        }
        return out
    }

    /// Attaches the verified weather to a visit (once; never replaced). Returns false if it was already stamped or the
    /// visit is not in the log.
    @discardableResult
    public mutating func stampVisitWeather(visitID: UUID, weather: VerifiedWeather) -> Bool {
        visitLog.attachWeather(weather, toVisit: visitID)
    }

    public func verifiedWeather(forVisit id: UUID) -> VerifiedWeather? { visitLog.weatherStamp(for: id)?.weather }

    /// A storm's lookup point: the middle of its properties on the map, else the yard.
    public func weatherLookup(forStorm run: StormRun) -> Coordinate? {
        let points = run.siteIDs.compactMap { id in sites.first { $0.id == id } }.compactMap { s -> Coordinate? in
            guard let lat = s.latitude, let lon = s.longitude else { return nil }
            return Coordinate(latitude: lat, longitude: lon)
        }
        if !points.isEmpty {
            let lat = points.map(\.latitude).reduce(0, +) / Double(points.count)
            let lon = points.map(\.longitude).reduce(0, +) / Double(points.count)
            return VerifiedWeatherBuilder.rounded(Coordinate(latitude: lat, longitude: lon))
        }
        return depot.map(VerifiedWeatherBuilder.rounded)
    }

    /// Finished storms without verified weather, 30 minutes after they were finished (so the last reports are in).
    public func pendingStormWeather(now: Date) -> [StormWeatherTask] {
        stormRuns.compactMap { run -> StormWeatherTask? in
            guard run.verifiedWeather == nil, let end = run.finishedAt, now.timeIntervalSince(end) >= 30 * 60,
                  now.timeIntervalSince(end) <= Self.verifiedWeatherLookback else { return nil }
            let from = min(run.startedAt, end)
            // The weather service keeps about a week of reports; a storm longer than three days is read for its last three.
            let start = max(from, end.addingTimeInterval(-3 * 86_400))
            if now.timeIntervalSince(start) > VerifiedWeatherBuilder.observationHistory {
                return .notAvailable(runID: run.id, reason: "The weather service keeps station reports for about 7 days, and this storm was finished before this phone could look it up.", from: from, to: end)
            }
            guard let lookup = weatherLookup(forStorm: run) else {
                return .notAvailable(runID: run.id, reason: "None of the storm's properties are on the map and no yard is set, so there was no place to look up.", from: from, to: end)
            }
            return .fetch(StormWeatherRequest(runID: run.id, lookup: lookup, from: start, to: end))
        }
    }

    /// Saves the storm's verified weather (once; never replaced).
    @discardableResult
    public mutating func stampStormWeather(runID: UUID, weather: StormVerifiedWeather) -> Bool {
        guard let i = stormRuns.firstIndex(where: { $0.id == runID }), stormRuns[i].verifiedWeather == nil else { return false }
        stormRuns[i].verifiedWeather = weather
        return true
    }
}

// MARK: - Fetching, with a cache and a rate limit

/// Asks the weather service for verified weather. One shared instance per app: it keeps station lists for a day, grid
/// numbers for an hour and station reports for ten minutes, spaces requests at least `minSpacing` apart and stops at
/// `hourlyLimit` requests an hour (the weather service asks apps to be gentle; it is free).
public actor VerifiedWeatherFetcher {
    public enum FetchError: Error, Equatable { case rateLimited }

    private let client: HTTPClient
    private let baseURL: URL
    private let minSpacing: TimeInterval
    private let hourlyLimit: Int
    private var lastRequestAt: Date?
    private var requestTimes: [Date] = []
    private var placeCache: [String: (at: Date, links: NWSClient.PointLinks, stations: [NWSStation])] = [:]
    private var gridCache: [URL: (at: Date, grid: NWSForecast)] = [:]
    private var observationCache: [String: (at: Date, list: [NWSObservation])] = [:]
    private var outside: [String: Date] = [:]
    /// How many HTTP requests were sent, for tests.
    public private(set) var requestCount = 0

    public init(client: HTTPClient = URLSessionHTTPClient(), baseURL: URL = URL(string: "https://api.weather.gov")!,
                minSpacing: TimeInterval = 1, hourlyLimit: Int = 150) {
        self.client = client
        self.baseURL = baseURL
        self.minSpacing = minSpacing
        self.hourlyLimit = hourlyLimit
    }

    private func pace() async throws {
        let now = Date()
        requestTimes = requestTimes.filter { now.timeIntervalSince($0) < 3600 }
        guard requestTimes.count < hourlyLimit else { throw FetchError.rateLimited }
        if let last = lastRequestAt, minSpacing > 0 {
            let wait = minSpacing - now.timeIntervalSince(last)
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
        }
        lastRequestAt = Date()
        requestTimes.append(Date())
        requestCount += 1
    }

    private func nws(_ userAgent: String) -> NWSClient { NWSClient(client: client, userAgent: userAgent, baseURL: baseURL) }

    /// The gridpoint links and the stations for a place, cached for a day.
    private func place(_ lookup: Coordinate, userAgent: String, now: Date) async throws -> (links: NWSClient.PointLinks, stations: [NWSStation]) {
        let key = NWSClient.rounded(lookup)
        if let c = placeCache[key], now.timeIntervalSince(c.at) < 86_400 { return (c.links, c.stations) }
        if let at = outside[key], now.timeIntervalSince(at) < 86_400 { throw WeatherError.outsideCoverage }
        try await pace()
        let links: NWSClient.PointLinks
        do {
            links = try await nws(userAgent).points(near: lookup)
        } catch WeatherError.outsideCoverage {
            outside[key] = now
            throw WeatherError.outsideCoverage
        }
        var stations: [NWSStation] = []
        if let url = links.stations {
            try await pace()
            stations = try NWSStation.parseList(try await nws(userAgent).get(url))
        }
        placeCache[key] = (now, links, stations)
        return (links, stations)
    }

    private func grid(_ url: URL, userAgent: String, now: Date) async -> NWSForecast? {
        if let c = gridCache[url], now.timeIntervalSince(c.at) < 3600 { return c.grid }
        guard (try? await pace()) != nil, let data = try? await nws(userAgent).get(url),
              let grid = try? NWSForecast(gridpointJSON: data) else { return nil }
        gridCache[url] = (now, grid)
        return grid
    }

    private func observations(_ stationID: String, from: Date, to: Date, userAgent: String, now: Date) async throws -> [NWSObservation] {
        let key = "\(stationID)|\(Int(from.timeIntervalSince1970))|\(Int(to.timeIntervalSince1970))"
        if let c = observationCache[key], now.timeIntervalSince(c.at) < 600 { return c.list }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        var comps = URLComponents(url: baseURL.appendingPathComponent("stations/\(stationID)/observations"), resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "start", value: f.string(from: from)), URLQueryItem(name: "end", value: f.string(from: to))]
        guard let url = comps?.url else { return [] }
        try await pace()
        let list = try NWSObservation.parseList(try await nws(userAgent).get(url))
        observationCache[key] = (now, list)
        return list
    }

    static func gridID(_ url: URL) -> String {
        let parts = url.path.split(separator: "/")
        guard let i = parts.firstIndex(of: "gridpoints"), parts.count > i + 2 else { return url.lastPathComponent }
        return "\(parts[i + 1])/\(parts[i + 2])"
    }

    static func retryReason(_ error: Error) -> String {
        if error as? FetchError == .rateLimited { return "Too many weather lookups this hour; the rest wait." }
        if let code = (error as? URLError)?.code,
           [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .timedOut, .cannotConnectToHost, .cannotFindHost].contains(code) {
            return "No connection to the weather service."
        }
        return "The weather service did not answer."
    }

    /// The verified weather for one visit, or "try later". A report that may still come in (the visit is under two
    /// hours old) is waited for rather than stamped as missing.
    public func visitWeather(_ req: VisitWeatherRequest, userAgent: String, now: Date) async -> VerifiedWeatherOutcome<VerifiedWeather> {
        let place: (links: NWSClient.PointLinks, stations: [NWSStation])
        do {
            place = try await self.place(req.lookup, userAgent: userAgent, now: now)
        } catch WeatherError.outsideCoverage {
            return .stamp(.notAvailable("The National Weather Service covers the United States only, and this property is outside it.",
                                        forTime: req.time, retrievedAt: now, lookup: req.lookup))
        } catch {
            return .retryLater(Self.retryReason(error))
        }
        var observations: [String: [NWSObservation]] = [:]
        let window = VerifiedWeatherBuilder.maxObservationGap
        for c in VerifiedWeatherBuilder.candidates(place.stations, near: req.lookup) {
            do {
                let list = try await self.observations(c.station.id, from: req.time.addingTimeInterval(-window),
                                                       to: min(req.time.addingTimeInterval(window), now), userAgent: userAgent, now: now)
                observations[c.station.id] = list
                if VerifiedWeatherBuilder.closest(list, to: req.time) != nil { break }
            } catch {
                return .retryLater(Self.retryReason(error))
            }
        }
        let grid = await self.grid(place.links.grid, userAgent: userAgent, now: now)
        let weather = VerifiedWeatherBuilder.visit(time: req.time, periodStart: req.periodStart, periodEnd: req.periodEnd, lookup: req.lookup,
                                                   stations: place.stations, observations: observations, grid: grid,
                                                   gridID: Self.gridID(place.links.grid), retrievedAt: now)
        if weather.observation == nil && !place.stations.isEmpty && now.timeIntervalSince(req.time) < 2 * 3600 {
            return .retryLater("Waiting for the station's next report.")
        }
        if grid == nil && weather.observation == nil { return .retryLater("The weather service did not answer.") }
        return .stamp(weather)
    }

    /// The verified weather for a finished storm, or "try later".
    public func stormWeather(_ req: StormWeatherRequest, userAgent: String, now: Date) async -> VerifiedWeatherOutcome<StormVerifiedWeather> {
        let place: (links: NWSClient.PointLinks, stations: [NWSStation])
        do {
            place = try await self.place(req.lookup, userAgent: userAgent, now: now)
        } catch WeatherError.outsideCoverage {
            return .stamp(StormVerifiedWeather(retrievedAt: now, from: req.from, to: req.to, lookup: req.lookup,
                                               notAvailableReason: "The National Weather Service covers the United States only, and these properties are outside it."))
        } catch {
            return .retryLater(Self.retryReason(error))
        }
        var observations: [String: [NWSObservation]] = [:]
        for c in VerifiedWeatherBuilder.candidates(place.stations, near: req.lookup) {
            do {
                let list = try await self.observations(c.station.id, from: req.from.addingTimeInterval(-1800), to: min(req.to.addingTimeInterval(1800), now),
                                                       userAgent: userAgent, now: now)
                observations[c.station.id] = list
                if !list.isEmpty { break }
            } catch {
                return .retryLater(Self.retryReason(error))
            }
        }
        let grid = await self.grid(place.links.grid, userAgent: userAgent, now: now)
        let weather = VerifiedWeatherBuilder.storm(from: req.from, to: req.to, lookup: req.lookup, stations: place.stations,
                                                   observations: observations, grid: grid, gridID: Self.gridID(place.links.grid), retrievedAt: now)
        if grid == nil && weather.observationCount == 0 && !place.stations.isEmpty { return .retryLater("The weather service did not answer.") }
        return .stamp(weather)
    }
}

// MARK: - Wording, shared by the proof screen, the text packet and the claim packet PDF

public enum VerifiedWeatherText {
    static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = format
        return f
    }

    static func inches(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return "trace" }
        return "\(MaterialFormat.hundredths(v)) in"
    }

    static func temp(_ f: Double) -> String { "\(Int(f.rounded()))\u{00B0}F" }

    /// "4 min before check-in", "at check-in", "12 min after check-in".
    static func offset(_ observed: Date, from t: Date) -> String {
        let minutes = Int((observed.timeIntervalSince(t) / 60).rounded())
        if minutes == 0 { return "at check-in" }
        return minutes < 0 ? "\(-minutes) min before check-in" : "\(minutes) min after check-in"
    }

    /// The facts shown for a visit's verified weather, in order.
    public static func facts(_ w: VerifiedWeather, timeZone: TimeZone = .current) -> [ProofFact] {
        let full = formatter("MMM d, yyyy h:mm a", timeZone)
        let clock = formatter("MMM d h:mm a", timeZone)
        var out: [ProofFact] = [ProofFact("Source", w.source)]
        if let reason = w.notAvailableReason, !w.isAvailable {
            out.append(ProofFact("Verified weather", "Not available: \(reason)", tone: .warning))
            out.append(ProofFact("Checked", full.string(from: w.retrievedAt)))
            return out
        }
        if let s = w.station, let o = w.observation {
            out.append(ProofFact("Station", s.text))
            out.append(ProofFact("Observed", "\(full.string(from: o.observedAt)) (\(offset(o.observedAt, from: w.forTime)))"))
            if let t = o.temperatureF { out.append(ProofFact("Temperature", temp(t))) }
            var precip: [String] = []
            if let v = o.precipLastHourInches { precip.append("last 1 h \(inches(v))") }
            if let v = o.precipLast3HoursInches { precip.append("3 h \(inches(v))") }
            if let v = o.precipLast6HoursInches { precip.append("6 h \(inches(v))") }
            out.append(ProofFact("Precipitation", precip.isEmpty ? "None reported" : precip.joined(separator: ", ") + " (liquid, melted)"))
            if let d = o.snowDepthInches { out.append(ProofFact("Snow on ground", "\(MaterialFormat.number(d)) in (station report)")) }
            out.append(ProofFact("Conditions", o.presentWeather.isEmpty ? "Not reported" : o.presentWeather))
        } else if let note = w.observationNote {
            out.append(ProofFact("Station", "Not available: \(note)", tone: .warning))
        }
        if let g = w.grid {
            var value = "Snowfall \(MaterialFormat.number(g.snowfallInches)) in, \(clock.string(from: g.coveredFrom ?? g.from)) to \(clock.string(from: g.to))"
            value += g.coveredFrom != nil ? " (part of the period)" : ""
            value += ". Forecast model, not a measurement."
            out.append(ProofFact(VerifiedWeatherGridEstimate.label, value))
        } else if let note = w.gridNote {
            out.append(ProofFact(VerifiedWeatherGridEstimate.label, "Not available: \(note)", tone: .warning))
        }
        out.append(ProofFact("Retrieved", full.string(from: w.retrievedAt)))
        return out
    }

    /// One line for lists: "28°F, Light Snow, KMSP 6.2 mi · NWS grid estimate 2.3 in".
    public static func summary(_ w: VerifiedWeather) -> String {
        guard w.isAvailable else { return "Verified weather not available" }
        var parts: [String] = []
        if let o = w.observation {
            if let t = o.temperatureF { parts.append(temp(t)) }
            if !o.presentWeather.isEmpty { parts.append(o.presentWeather) }
            if let s = w.station { parts.append("\(s.id) \(MaterialFormat.number(s.distanceMiles)) mi") }
        }
        if let g = w.grid { parts.append("\(VerifiedWeatherGridEstimate.label) \(MaterialFormat.number(g.snowfallInches)) in") }
        return parts.joined(separator: ", ")
    }

    /// The facts for a storm's observed weather.
    public static func stormFacts(_ w: StormVerifiedWeather, timeZone: TimeZone = .current) -> [ProofFact] {
        let full = formatter("MMM d, yyyy h:mm a", timeZone)
        let clock = formatter("MMM d h:mm a", timeZone)
        var out: [ProofFact] = [ProofFact("Source", w.source), ProofFact("Window", "\(clock.string(from: w.from)) to \(clock.string(from: w.to))")]
        if let reason = w.notAvailableReason, !w.isAvailable {
            out.append(ProofFact("Observed weather", "Not available: \(reason)", tone: .warning))
            return out
        }
        if let s = w.station, w.observationCount > 0 {
            out.append(ProofFact("Station", "\(s.text), \(w.observationCount) reports"))
            if let p = w.precipitationInches { out.append(ProofFact("Precipitation", "\(inches(p)) total (liquid, melted; sum of hourly reports)")) }
            else { out.append(ProofFact("Precipitation", "None reported")) }
            if let lo = w.minTemperatureF, let hi = w.maxTemperatureF { out.append(ProofFact("Temperature", "\(temp(lo)) to \(temp(hi))")) }
            if let d = w.maxSnowDepthInches { out.append(ProofFact("Snow on ground", "Up to \(MaterialFormat.number(d)) in (station report)")) }
            out.append(ProofFact("Conditions", w.conditions.isEmpty ? "No precipitation reported" : w.conditions.joined(separator: ", ")))
        } else if let note = w.observationNote {
            out.append(ProofFact("Station", "Not available: \(note)", tone: .warning))
        }
        if let g = w.grid {
            out.append(ProofFact(VerifiedWeatherGridEstimate.label, "Snowfall \(MaterialFormat.number(g.snowfallInches)) in\(g.coveredFrom != nil ? " (from \(clock.string(from: g.coveredFrom!)))" : ""). Forecast model, not a measurement."))
        } else if let note = w.gridNote {
            out.append(ProofFact(VerifiedWeatherGridEstimate.label, "Not available: \(note)", tone: .warning))
        }
        out.append(ProofFact("Retrieved", full.string(from: w.retrievedAt)))
        return out
    }
}
