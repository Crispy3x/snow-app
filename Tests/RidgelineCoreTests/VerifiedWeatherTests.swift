import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

/// Answers by URL prefix; a missing prefix is a 404, and `failing` throws like a phone with no signal.
private final class WeatherHTTP: HTTPClient, @unchecked Sendable {
    var responses: [String: (Int, Data)] = [:]
    var failing = false
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        if failing { throw URLError(.notConnectedToInternet) }
        let key = request.url?.absoluteString ?? ""
        guard let r = responses.filter({ key.hasPrefix($0.key) }).max(by: { $0.key.count < $1.key.count })?.value else { return (Data(), 404) }
        return (r.1, r.0)
    }
}

/// Fixtures copied from live api.weather.gov responses (Dec 7, 2026, Burlington VT and Marquette MI), shortened.
fileprivate enum NWSFixtures {
    static let points = #"""
    {"id":"https://api.weather.gov/points/44.48,-73.21","type":"Feature","geometry":{"type":"Point","coordinates":[-73.21,44.48]},
     "properties":{"@id":"https://api.weather.gov/points/44.48,-73.21","cwa":"BTV","gridId":"BTV","gridX":89,"gridY":57,
      "forecast":"https://api.weather.gov/gridpoints/BTV/89,57/forecast","forecastHourly":"https://api.weather.gov/gridpoints/BTV/89,57/forecast/hourly",
      "forecastGridData":"https://api.weather.gov/gridpoints/BTV/89,57","observationStations":"https://api.weather.gov/gridpoints/BTV/89,57/stations",
      "relativeLocation":{"type":"Feature","geometry":{"type":"Point","coordinates":[-73.2388823,44.491927]},"properties":{"city":"Burlington","state":"VT"}}}}
    """#

    static let stations = #"""
    {"type":"FeatureCollection","features":[
     {"id":"https://api.weather.gov/stations/KBTV","type":"Feature","geometry":{"type":"Point","coordinates":[-73.15028,44.46806]},"properties":{"@id":"https://api.weather.gov/stations/KBTV","stationIdentifier":"KBTV","name":"Burlington, Burlington International Airport","timeZone":"America/New_York","distance":{"unitCode":"wmoUnit:m","value":4292.2847985992}}},
     {"id":"https://api.weather.gov/stations/KPBG","type":"Feature","geometry":{"type":"Point","coordinates":[-73.46667,44.65]},"properties":{"stationIdentifier":"KPBG","name":"Plattsburgh International Airport ","distance":{"unitCode":"wmoUnit:m","value":27979.32}}},
     {"id":"https://api.weather.gov/stations/KMVL","type":"Feature","geometry":{"type":"Point","coordinates":[-72.61625,44.53589]},"properties":{"stationIdentifier":"KMVL","name":"Morrisville-Stowe State Airport"}},
     {"id":"https://api.weather.gov/stations/KALB","type":"Feature","geometry":{"type":"Point","coordinates":[-73.80,42.75]},"properties":{"stationIdentifier":"KALB","name":"Albany International Airport"}},
     {"id":"bad","type":"Feature","geometry":null,"properties":{"stationIdentifier":"XXXX"}}
    ],"observationStations":["https://api.weather.gov/stations/KBTV"]}
    """#

    /// Reports around a visit at 11:10 UTC. The 10:54 one is the closest; 12:00 carries snow depth (4/003).
    static let observationsKBTV = #"""
    {"type":"FeatureCollection","features":[
     {"id":"x1","type":"Feature","properties":{"stationId":"KBTV","stationName":"Burlington, Burlington International Airport","timestamp":"2026-12-07T11:54:00+00:00","rawMessage":"","textDescription":"Snow","presentWeather":[{"intensity":null,"modifier":null,"weather":"snow","rawString":"SN"}],"temperature":{"unitCode":"wmoUnit:degC","value":-1.7,"qualityControl":"V"},"windSpeed":{"unitCode":"wmoUnit:km_h-1","value":18.36,"qualityControl":"V"},"precipitationLastHour":{"unitCode":"wmoUnit:mm","value":1.0,"qualityControl":"C"},"precipitationLast3Hours":{"unitCode":"wmoUnit:mm","value":null,"qualityControl":"Z"},"precipitationLast6Hours":{"unitCode":"wmoUnit:mm","value":null,"qualityControl":"Z"}}},
     {"id":"x2","type":"Feature","properties":{"stationId":"KBTV","stationName":"Burlington, Burlington International Airport","timestamp":"2026-12-07T10:54:00+00:00","rawMessage":"KBTV 071054Z 18008KT 2SM -SN OVC015 M01/M03 A2971 RMK AO2 SLP068 P0002 T10111033","textDescription":"Light Snow","presentWeather":[{"intensity":"light","modifier":null,"weather":"snow","rawString":"-SN"}],"temperature":{"unitCode":"wmoUnit:degC","value":-1.1,"qualityControl":"V"},"windSpeed":{"unitCode":"wmoUnit:km_h-1","value":14.76,"qualityControl":"V"},"precipitationLastHour":{"unitCode":"wmoUnit:mm","value":0.5,"qualityControl":"C"},"precipitationLast3Hours":{"unitCode":"wmoUnit:mm","value":1.3,"qualityControl":"C"},"precipitationLast6Hours":{"unitCode":"wmoUnit:mm","value":null,"qualityControl":"Z"}}},
     {"id":"x3","type":"Feature","properties":{"stationId":"KBTV","timestamp":"2026-12-07T12:00:00+00:00","rawMessage":"KBTV 071200Z 18008KT 1SM SN OVC010 M02/M03 A2970 RMK AO2 4/003 60009 T10171033","textDescription":"Snow","presentWeather":[{"weather":"snow"}],"temperature":{"unitCode":"wmoUnit:degC","value":99,"qualityControl":"X"},"precipitationLastHour":{"unitCode":"wmoUnit:mm","value":0.3,"qualityControl":"C"}}},
     {"id":"x4","type":"Feature","properties":{"stationId":"KBTV","timestamp":"2026-12-07T09:54:00+00:00","textDescription":"Cloudy","presentWeather":[],"temperature":{"unitCode":"wmoUnit:degC","value":-0.6,"qualityControl":"V"},"precipitationLastHour":{"unitCode":"wmoUnit:mm","value":null,"qualityControl":"Z"}}},
     {"id":"x5","type":"Feature","properties":{"stationId":"KBTV","timestamp":"not a time"}}
    ]}
    """#

    static let observationsKPBG = #"""
    {"type":"FeatureCollection","features":[
     {"id":"p1","type":"Feature","properties":{"stationId":"KPBG","stationName":"Plattsburgh International Airport","timestamp":"2026-12-07T11:00:00+00:00","textDescription":"Light Snow and Fog/Mist","presentWeather":[{"weather":"snow"},{"weather":"fog_mist"}],"temperature":{"unitCode":"wmoUnit:degC","value":-2,"qualityControl":"V"}}}
    ]}
    """#

    static let empty = #"{"type":"FeatureCollection","features":[]}"#

    /// Snowfall in 6-hour blocks from 06:00 UTC: 25.4 mm (1 in) then 50.8 mm (2 in).
    static let grid = #"""
    {"properties":{"updateTime":"2026-12-07T09:18:18+00:00","validTimes":"2026-12-07T06:00:00+00:00/P7DT13H",
     "snowfallAmount":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-12-07T06:00:00+00:00/PT6H","value":25.4},{"validTime":"2026-12-07T12:00:00+00:00/PT6H","value":50.8},{"validTime":"2026-12-07T18:00:00+00:00/PT6H","value":0}]},
     "temperature":{"uom":"wmoUnit:degC","values":[{"validTime":"2026-12-07T06:00:00+00:00/PT6H","value":-1.1}]},
     "windSpeed":{"uom":"wmoUnit:km_h-1","values":[]},"windGust":{"uom":"wmoUnit:km_h-1","values":[]},"visibility":{"uom":"wmoUnit:m","values":[]}}}
    """#

    static let outside404 = #"{"correlationId":"7c85aa1a","title":"Data Unavailable For Requested Point","type":"https://api.weather.gov/problems/InvalidPoint","status":404,"detail":"Unable to provide data for requested point 45.5,-73.57"}"#

    static func date(_ s: String) -> Date { NWSParsing.parseDate(s)! }
    static let lookup = Coordinate(latitude: 44.48, longitude: -73.21)
    static let visitTime = date("2026-12-07T11:10:00+00:00")

    fileprivate static func scripted() -> WeatherHTTP {
        let http = WeatherHTTP()
        http.responses = [
            "https://api.weather.gov/points/44.48,-73.21": (200, Data(points.utf8)),
            "https://api.weather.gov/gridpoints/BTV/89,57/stations": (200, Data(stations.utf8)),
            "https://api.weather.gov/gridpoints/BTV/89,57": (200, Data(grid.utf8)),
            "https://api.weather.gov/stations/KBTV/observations": (200, Data(observationsKBTV.utf8)),
            "https://api.weather.gov/stations/KPBG/observations": (200, Data(observationsKPBG.utf8)),
            "https://api.weather.gov/stations/KMVL/observations": (200, Data(empty.utf8)),
        ]
        return http
    }
}

final class NWSVerifiedParsingTests: XCTestCase {
    func testStationsParseNearestFirstAndSkipBadRows() throws {
        let s = try NWSStation.parseList(Data(NWSFixtures.stations.utf8))
        XCTAssertEqual(s.map(\.id), ["KBTV", "KPBG", "KMVL", "KALB"])
        XCTAssertEqual(s[0].name, "Burlington, Burlington International Airport")
        XCTAssertEqual(s[1].name, "Plattsburgh International Airport")      // trailing space trimmed
        XCTAssertEqual(s[0].coordinate.latitude, 44.46806, accuracy: 1e-9)
        XCTAssertEqual(s[0].coordinate.longitude, -73.15028, accuracy: 1e-9)
        XCTAssertThrowsError(try NWSStation.parseList(Data("nope".utf8)))
    }

    func testObservationsParseUnitsQualityAndSnowDepth() throws {
        let list = try NWSObservation.parseList(Data(NWSFixtures.observationsKBTV.utf8))
        XCTAssertEqual(list.count, 4)                                    // the bad timestamp is skipped
        XCTAssertEqual(list.map(\.timestamp), list.map(\.timestamp).sorted())
        let o = try XCTUnwrap(list.first { $0.timestamp == NWSFixtures.date("2026-12-07T10:54:00+00:00") })
        XCTAssertEqual(o.stationID, "KBTV")
        XCTAssertEqual(o.textDescription, "Light Snow")
        XCTAssertEqual(o.temperatureC!, -1.1, accuracy: 1e-9)
        XCTAssertEqual(o.precipLastHourMM!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(o.precipLast3HoursMM!, 1.3, accuracy: 1e-9)
        XCTAssertNil(o.precipLast6HoursMM)                               // null value
        XCTAssertNil(o.snowDepthInches)                                  // no 4/ group in this report
        XCTAssertEqual(o.weatherKinds, ["snow"])
        let synoptic = try XCTUnwrap(list.first { $0.timestamp == NWSFixtures.date("2026-12-07T12:00:00+00:00") })
        XCTAssertNil(synoptic.temperatureC)                              // quality control "X": rejected by the service
        XCTAssertEqual(synoptic.snowDepthInches, 3)
        let stored = o.asStored
        XCTAssertEqual(stored.temperatureF!, 30.0, accuracy: 0.05)
        XCTAssertEqual(stored.precipLastHourInches!, 0.02, accuracy: 1e-9)
        XCTAssertEqual(stored.precipLast3HoursInches!, 0.05, accuracy: 1e-9)
        XCTAssertEqual(stored.windMph, 9)
    }

    func testSnowDepthOnlyFromTheRemarks() {
        XCTAssertEqual(NWSObservation.snowDepthInches(fromMETAR: "KBTV 071200Z 1SM SN RMK AO2 4/012 T10171033"), 12)
        XCTAssertNil(NWSObservation.snowDepthInches(fromMETAR: "KBTV 071200Z 4/012 1SM SN"))          // not in the remarks
        XCTAssertNil(NWSObservation.snowDepthInches(fromMETAR: "KBTV 071200Z RMK AO2 4/01 T1017"))
        XCTAssertNil(NWSObservation.snowDepthInches(fromMETAR: ""))
    }

    func testValueConversions() {
        let p: [String: Any] = ["t": ["unitCode": "wmoUnit:degF", "value": 32.0], "p": ["unitCode": "wmoUnit:m", "value": 0.002],
                                "w": ["unitCode": "wmoUnit:m_s-1", "value": 10.0], "odd": ["unitCode": "wmoUnit:furlong", "value": 1.0]]
        XCTAssertEqual(NWSObservation.value(p, "t", "degC")!, 0, accuracy: 1e-9)
        XCTAssertEqual(NWSObservation.value(p, "p", "mm")!, 2, accuracy: 1e-9)
        XCTAssertEqual(NWSObservation.value(p, "w", "km_h-1")!, 36, accuracy: 1e-9)
        XCTAssertNil(NWSObservation.value(p, "odd", "mm"))
        XCTAssertNil(NWSObservation.value(p, "missing", "mm"))
    }

    func testPointsGivesTheStationsLink() async throws {
        let http = NWSFixtures.scripted()
        let links = try await NWSClient(client: http, userAgent: "test").points(near: NWSFixtures.lookup)
        XCTAssertEqual(links.stations?.absoluteString, "https://api.weather.gov/gridpoints/BTV/89,57/stations")
        XCTAssertEqual(VerifiedWeatherFetcher.gridID(links.grid), "BTV/89,57")
    }
}

final class VerifiedWeatherSelectionTests: XCTestCase {
    let stations = try! NWSStation.parseList(Data(NWSFixtures.stations.utf8))
    let kbtv = try! NWSObservation.parseList(Data(NWSFixtures.observationsKBTV.utf8))
    let kpbg = try! NWSObservation.parseList(Data(NWSFixtures.observationsKPBG.utf8))
    let grid = try! NWSForecast(gridpointJSON: Data(NWSFixtures.grid.utf8))

    func testCandidatesNearestFirstWithinFiftyMiles() {
        let c = VerifiedWeatherBuilder.candidates(stations, near: NWSFixtures.lookup)
        XCTAssertEqual(c.map(\.station.id), ["KBTV", "KPBG", "KMVL"])      // Albany is over 100 miles away
        XCTAssertEqual(c[0].miles, 3.1, accuracy: 0.2)
        XCTAssertLessThan(c[1].miles, c[2].miles)
    }

    func testClosestReportInTime() {
        let t = NWSFixtures.visitTime
        XCTAssertEqual(VerifiedWeatherBuilder.closest(kbtv, to: t)?.timestamp, NWSFixtures.date("2026-12-07T10:54:00+00:00"))
        // At 11:56 the 11:54 report (2 min) beats 12:00 (4 min).
        XCTAssertEqual(VerifiedWeatherBuilder.closest(kbtv, to: NWSFixtures.date("2026-12-07T11:56:00+00:00"))?.timestamp,
                       NWSFixtures.date("2026-12-07T11:54:00+00:00"))
        // A tie: the one with a temperature wins (12:00 was rejected by quality control).
        XCTAssertEqual(VerifiedWeatherBuilder.closest(kbtv, to: NWSFixtures.date("2026-12-07T11:57:00+00:00"))?.timestamp,
                       NWSFixtures.date("2026-12-07T11:54:00+00:00"))
        // Nothing within 90 minutes.
        XCTAssertNil(VerifiedWeatherBuilder.closest(kbtv, to: NWSFixtures.date("2026-12-07T15:00:00+00:00")))
        XCTAssertNil(VerifiedWeatherBuilder.closest([], to: t))
    }

    func testVisitWeatherFromNearestStationAndGrid() {
        let t = NWSFixtures.visitTime
        let w = VerifiedWeatherBuilder.visit(time: t, periodStart: NWSFixtures.date("2026-12-07T06:00:00+00:00"),
                                             periodEnd: NWSFixtures.date("2026-12-07T11:30:00+00:00"), lookup: NWSFixtures.lookup,
                                             stations: stations, observations: ["KBTV": kbtv], grid: grid, gridID: "BTV/89,57", retrievedAt: t.addingTimeInterval(1200))
        XCTAssertTrue(w.isAvailable)
        XCTAssertNil(w.notAvailableReason)
        XCTAssertEqual(w.source, "National Weather Service (api.weather.gov)")
        XCTAssertEqual(w.station?.id, "KBTV")
        XCTAssertEqual(w.station?.distanceMiles ?? 0, 3.1, accuracy: 0.2)
        XCTAssertEqual(w.observation?.observedAt, NWSFixtures.date("2026-12-07T10:54:00+00:00"))
        XCTAssertEqual(w.observation?.presentWeather, "Light Snow")
        XCTAssertEqual(w.lookupLatitude, 44.48)
        // 5.5 of the first 6-hour block's inch.
        XCTAssertEqual(w.grid?.snowfallInches ?? 0, 0.9, accuracy: 1e-9)
        XCTAssertNil(w.grid?.coveredFrom)
        XCTAssertEqual(w.grid?.gridID, "BTV/89,57")
        XCTAssertEqual(w.retrievedAt, t.addingTimeInterval(1200))

        let facts = VerifiedWeatherText.facts(w, timeZone: TimeZone(identifier: "UTC")!)
        func value(_ label: String) -> String? { facts.first { $0.label == label }?.value }
        XCTAssertEqual(value("Station"), "KBTV Burlington, Burlington International Airport, 3.1 mi away")
        XCTAssertEqual(value("Observed"), "Dec 7, 2026 10:54 AM (16 min before check-in)")
        XCTAssertEqual(value("Temperature"), "30\u{00B0}F")
        XCTAssertEqual(value("Precipitation"), "last 1 h 0.02 in, 3 h 0.05 in (liquid, melted)")
        XCTAssertEqual(value("Conditions"), "Light Snow")
        XCTAssertEqual(value("NWS grid estimate"), "Snowfall 0.9 in, Dec 7 6:00 AM to Dec 7 11:30 AM. Forecast model, not a measurement.")
        XCTAssertEqual(VerifiedWeatherText.summary(w), "30\u{00B0}F, Light Snow, KBTV 3.1 mi, NWS grid estimate 0.9 in")
    }

    func testFallsBackToTheNextStationWithAReport() {
        let w = VerifiedWeatherBuilder.visit(time: NWSFixtures.visitTime, periodStart: NWSFixtures.visitTime, periodEnd: NWSFixtures.visitTime,
                                             lookup: NWSFixtures.lookup, stations: stations, observations: ["KBTV": [], "KPBG": kpbg],
                                             grid: grid, gridID: "BTV/89,57", retrievedAt: NWSFixtures.visitTime)
        XCTAssertEqual(w.station?.id, "KPBG")
        XCTAssertEqual(w.observation?.temperatureF ?? 0, 28.4, accuracy: 0.05)
    }

    func testNotAvailableCasesKeepTheReason() {
        let t = NWSFixtures.visitTime
        // No stations, and a grid that no longer reaches back to the visit.
        let old = t.addingTimeInterval(-2 * 86_400)
        let w = VerifiedWeatherBuilder.visit(time: old, periodStart: old.addingTimeInterval(-3600), periodEnd: old, lookup: NWSFixtures.lookup,
                                             stations: [], observations: [:], grid: grid, gridID: "BTV/89,57", retrievedAt: t)
        XCTAssertFalse(w.isAvailable)
        XCTAssertNil(w.station)
        XCTAssertEqual(w.observationNote, "The weather service lists no reporting station for this area.")
        XCTAssertTrue(w.gridNote?.contains("no longer covers this time") == true)
        XCTAssertTrue(w.notAvailableReason?.contains("no reporting station") == true)
        let facts = VerifiedWeatherText.facts(w)
        XCTAssertTrue(facts.contains { $0.label == "Verified weather" && $0.value.hasPrefix("Not available: ") })

        // Stations too far away, no grid at all.
        let far = [NWSStation(id: "KALB", name: "Albany", coordinate: Coordinate(latitude: 42.75, longitude: -73.8))]
        let w2 = VerifiedWeatherBuilder.visit(time: t, periodStart: t, periodEnd: t, lookup: NWSFixtures.lookup, stations: far,
                                              observations: [:], grid: nil, gridID: "", retrievedAt: t)
        XCTAssertEqual(w2.observationNote, "No reporting station within 50 miles.")
        XCTAssertEqual(w2.gridNote, "The forecast grid could not be read.")
        XCTAssertNotNil(w2.notAvailableReason)

        // Stations near but none reported in time: the observation part says so, the grid part still counts.
        let w3 = VerifiedWeatherBuilder.visit(time: t, periodStart: t.addingTimeInterval(-3600), periodEnd: t, lookup: NWSFixtures.lookup,
                                              stations: stations, observations: ["KBTV": [], "KPBG": [], "KMVL": []], grid: grid,
                                              gridID: "BTV/89,57", retrievedAt: t)
        XCTAssertTrue(w3.isAvailable)
        XCTAssertNil(w3.notAvailableReason)
        XCTAssertEqual(w3.observationNote, "No station report within 90 minutes of the visit (tried KBTV, KPBG, KMVL).")
    }

    func testGridCoversOnlyPartOfThePeriod() {
        let (g, note) = VerifiedWeatherBuilder.gridEstimate(grid, gridID: "BTV/89,57", from: NWSFixtures.date("2026-12-07T03:00:00+00:00"),
                                                           to: NWSFixtures.date("2026-12-07T15:00:00+00:00"))
        XCTAssertEqual(g?.coveredFrom, NWSFixtures.date("2026-12-07T06:00:00+00:00"))
        XCTAssertEqual(g?.snowfallInches ?? 0, 2.0, accuracy: 1e-9)          // 1 in, then half of 2 in
        XCTAssertNotNil(note)
    }

    func testStormTotalsAcrossTheWindow() {
        let w = VerifiedWeatherBuilder.storm(from: NWSFixtures.date("2026-12-07T09:00:00+00:00"), to: NWSFixtures.date("2026-12-07T12:00:00+00:00"),
                                             lookup: NWSFixtures.lookup, stations: stations, observations: ["KBTV": kbtv], grid: grid,
                                             gridID: "BTV/89,57", retrievedAt: NWSFixtures.visitTime)
        XCTAssertEqual(w.station?.id, "KBTV")
        XCTAssertEqual(w.observationCount, 4)
        // Hours ending 11:00 (0.5 mm), 12:00 (the 11:54 report 1.0 mm beats 12:00's 0.3 mm): 1.5 mm.
        XCTAssertEqual(w.precipitationInches ?? 0, 0.06, accuracy: 1e-9)
        XCTAssertEqual(w.minTemperatureF ?? 0, 28.9, accuracy: 0.05)
        XCTAssertEqual(w.maxTemperatureF ?? 0, 30.9, accuracy: 0.05)
        XCTAssertEqual(w.maxSnowDepthInches, 3)
        XCTAssertEqual(w.conditions, ["Light Snow", "Snow"])
        XCTAssertEqual(w.grid?.snowfallInches ?? 0, 0.5, accuracy: 1e-9)       // half of the first 6-hour inch
        XCTAssertTrue(w.isAvailable)
        let facts = VerifiedWeatherText.stormFacts(w, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(facts.contains { $0.label == "Station" && $0.value.hasSuffix("4 reports") })
    }
}

final class VerifiedWeatherFetcherTests: XCTestCase {
    func request(_ t: Date = NWSFixtures.visitTime) -> VisitWeatherRequest {
        VisitWeatherRequest(visitID: UUID(), lookup: NWSFixtures.lookup, time: t, periodStart: NWSFixtures.date("2026-12-07T06:00:00+00:00"),
                            periodEnd: NWSFixtures.date("2026-12-07T11:30:00+00:00"))
    }

    func testStampsFromTheServiceAndCachesThePlace() async {
        let http = NWSFixtures.scripted()
        let fetcher = VerifiedWeatherFetcher(client: http, minSpacing: 0)
        let now = NWSFixtures.visitTime.addingTimeInterval(3 * 3600)
        guard case .stamp(let w) = await fetcher.visitWeather(request(), userAgent: "RidgelineOps test", now: now) else { return XCTFail() }
        XCTAssertEqual(w.station?.id, "KBTV")
        XCTAssertEqual(w.grid?.snowfallInches ?? 0, 0.9, accuracy: 1e-9)
        XCTAssertEqual(w.retrievedAt, now)
        XCTAssertTrue(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "RidgelineOps test" })
        let obs = http.requests.first { $0.url?.path.contains("/observations") == true }?.url?.absoluteString ?? ""
        XCTAssertTrue(obs.contains("start=2026-12-07T09:40:00Z"), obs)
        XCTAssertTrue(obs.contains("end=2026-12-07T12:40:00Z"), obs)
        let first = await fetcher.requestCount
        XCTAssertEqual(first, 4)                                     // points, stations, one station's reports, grid

        // A second visit at the same place: points, stations and grid come from the cache.
        _ = await fetcher.visitWeather(request(NWSFixtures.visitTime.addingTimeInterval(600)), userAgent: "RidgelineOps test", now: now)
        let second = await fetcher.requestCount
        XCTAssertEqual(second, 5)
    }

    func testOutsideTheUnitedStatesIsStampedNotAvailable() async {
        let http = WeatherHTTP()
        http.responses = ["https://api.weather.gov/points/": (404, Data(NWSFixtures.outside404.utf8))]
        let fetcher = VerifiedWeatherFetcher(client: http, minSpacing: 0)
        var r = request()
        r.lookup = Coordinate(latitude: 45.5, longitude: -73.57)        // Montreal
        guard case .stamp(let w) = await fetcher.visitWeather(r, userAgent: "t", now: NWSFixtures.visitTime) else { return XCTFail() }
        XCTAssertFalse(w.isAvailable)
        XCTAssertEqual(w.notAvailableReason, "The National Weather Service covers the United States only, and this property is outside it.")
        // Remembered: no second request for the same place.
        _ = await fetcher.visitWeather(r, userAgent: "t", now: NWSFixtures.visitTime)
        let count = await fetcher.requestCount
        XCTAssertEqual(count, 1)
    }

    func testNoSignalMeansTryLaterNotAStamp() async {
        let http = NWSFixtures.scripted()
        http.failing = true
        let fetcher = VerifiedWeatherFetcher(client: http, minSpacing: 0)
        guard case .retryLater(let why) = await fetcher.visitWeather(request(), userAgent: "t", now: NWSFixtures.visitTime) else { return XCTFail() }
        XCTAssertEqual(why, "No connection to the weather service.")
    }

    func testARecentVisitWaitsForTheStationsReport() async {
        let http = NWSFixtures.scripted()
        http.responses["https://api.weather.gov/stations/KBTV/observations"] = (200, Data(NWSFixtures.empty.utf8))
        http.responses["https://api.weather.gov/stations/KPBG/observations"] = (200, Data(NWSFixtures.empty.utf8))
        let fetcher = VerifiedWeatherFetcher(client: http, minSpacing: 0)
        guard case .retryLater = await fetcher.visitWeather(request(), userAgent: "t", now: NWSFixtures.visitTime.addingTimeInterval(1800)) else { return XCTFail() }
        // Three hours later the missing report is stamped with its reason.
        guard case .stamp(let w) = await fetcher.visitWeather(request(), userAgent: "t", now: NWSFixtures.visitTime.addingTimeInterval(3 * 3600)) else { return XCTFail() }
        XCTAssertNil(w.observation)
        XCTAssertNotNil(w.observationNote)
        XCTAssertNotNil(w.grid)
    }

    func testHourlyLimit() async {
        let fetcher = VerifiedWeatherFetcher(client: NWSFixtures.scripted(), minSpacing: 0, hourlyLimit: 2)
        guard case .retryLater(let why) = await fetcher.visitWeather(request(), userAgent: "t", now: NWSFixtures.visitTime) else { return XCTFail() }
        XCTAssertEqual(why, "Too many weather lookups this hour; the rest wait.")
    }

    func testStormWeatherFetch() async {
        let fetcher = VerifiedWeatherFetcher(client: NWSFixtures.scripted(), minSpacing: 0)
        let req = StormWeatherRequest(runID: UUID(), lookup: NWSFixtures.lookup, from: NWSFixtures.date("2026-12-07T09:00:00+00:00"),
                                      to: NWSFixtures.date("2026-12-07T12:00:00+00:00"))
        guard case .stamp(let w) = await fetcher.stormWeather(req, userAgent: "t", now: NWSFixtures.visitTime.addingTimeInterval(4 * 3600)) else { return XCTFail() }
        XCTAssertEqual(w.station?.id, "KBTV")
        XCTAssertEqual(w.observationCount, 4)
    }
}

final class VerifiedWeatherDataTests: XCTestCase {
    let now = NWSFixtures.date("2026-12-07T14:00:00+00:00")

    func sample() -> (AppData, Site, Site) {
        var d = AppData()
        let c = Customer(name: "Pat")
        let mapped = Site(customerID: c.id, address: "14 Elm Ave", latitude: 44.4812, longitude: -73.2149)
        let unmapped = Site(customerID: c.id, address: "No map")
        d.customers = [c]
        d.sites = [mapped, unmapped]
        return (d, mapped, unmapped)
    }

    func stamp(_ t: Date) -> VerifiedWeather {
        VerifiedWeather(retrievedAt: t, forTime: t, lookup: NWSFixtures.lookup,
                        station: VerifiedWeatherStation(id: "KBTV", name: "Burlington", latitude: 44.468, longitude: -73.150, distanceMiles: 3.1),
                        observation: VerifiedWeatherObservation(observedAt: t, temperatureF: 30, presentWeather: "Light Snow"),
                        grid: VerifiedWeatherGridEstimate(snowfallInches: 1.5, from: t.addingTimeInterval(-3600), to: t, gridID: "BTV/89,57"))
    }

    func testPendingVisitsAndTheirReasons() {
        var (d, mapped, unmapped) = sample()
        let recent = VisitRecord(siteID: mapped.id, crewMemberName: "Sam", stormID: "", arrival: now.addingTimeInterval(-3600), departure: now.addingTimeInterval(-3000))
        let gps = VisitRecord(siteID: unmapped.id, crewMemberName: "Sam", stormID: "", arrival: now.addingTimeInterval(-7200),
                              gpsPoint: VisitGPSPoint(latitude: 44.50123, longitude: -73.19876, accuracyMeters: 5, at: now))
        let nowhere = VisitRecord(siteID: unmapped.id, crewMemberName: "Sam", stormID: "", arrival: now.addingTimeInterval(-7300))
        let tenDays = VisitRecord(siteID: mapped.id, crewMemberName: "Sam", stormID: "", arrival: now.addingTimeInterval(-10 * 86_400))
        let ancient = VisitRecord(siteID: mapped.id, crewMemberName: "Sam", stormID: "", arrival: now.addingTimeInterval(-60 * 86_400))
        for r in [ancient, tenDays, nowhere, gps, recent] { d.visitLog.append(r) }
        let tasks = d.pendingVisitWeather(now: now)
        XCTAssertEqual(tasks.count, 4)                                   // the 60-day-old visit is left alone
        guard case .fetch(let first) = tasks[0] else { return XCTFail() }
        XCTAssertEqual(first.visitID, recent.id)
        XCTAssertEqual(first.lookup, Coordinate(latitude: 44.48, longitude: -73.21))     // rounded to about 1 km
        XCTAssertEqual(first.periodEnd, recent.departure)
        XCTAssertEqual(first.periodStart, recent.departure!.addingTimeInterval(-12 * 3600))
        guard case .fetch(let second) = tasks[1] else { return XCTFail() }
        XCTAssertEqual(second.lookup, Coordinate(latitude: 44.5, longitude: -73.2))      // the visit's GPS point when the property has no map point
        guard case .notAvailable(let id3, let reason3, _) = tasks[2] else { return XCTFail() }
        XCTAssertEqual(id3, nowhere.id)
        XCTAssertTrue(reason3.contains("not on the map"))
        guard case .notAvailable(let id4, let reason4, _) = tasks[3] else { return XCTFail() }
        XCTAssertEqual(id4, tenDays.id)
        XCTAssertTrue(reason4.contains("7 days"))

        XCTAssertTrue(d.stampVisitWeather(visitID: recent.id, weather: stamp(recent.arrival)))
        XCTAssertFalse(d.stampVisitWeather(visitID: recent.id, weather: stamp(now)))     // never replaced
        XCTAssertEqual(d.pendingVisitWeather(now: now).count, 3)
        XCTAssertEqual(d.verifiedWeather(forVisit: recent.id)?.station?.id, "KBTV")
        XCTAssertTrue(d.visitLog.verify())
    }

    func testStormPeriodForTheGrid() {
        var (d, mapped, _) = sample()
        let started = now.addingTimeInterval(-10 * 3600)
        d.stormRuns = [StormRun(stormID: UUID(), stormName: "Dec 7", startedAt: started, expectedInches: 5, siteIDs: [mapped.id], jobIDs: [])]
        let r = VisitRecord(siteID: mapped.id, crewMemberName: "Sam", stormID: "Dec 7", arrival: now.addingTimeInterval(-3600))
        let p = d.weatherPeriod(for: r)
        XCTAssertEqual(p.from, started)
        XCTAssertEqual(p.to, r.arrival)
    }

    func testPendingStormsAfterTheyFinish() {
        var (d, mapped, _) = sample()
        var run = StormRun(stormID: UUID(), stormName: "Dec 7", startedAt: now.addingTimeInterval(-8 * 3600), expectedInches: 5, siteIDs: [mapped.id], jobIDs: [])
        d.stormRuns = [run]
        XCTAssertTrue(d.pendingStormWeather(now: now).isEmpty)          // still running
        run.finishedAt = now.addingTimeInterval(-10 * 60)
        d.stormRuns = [run]
        XCTAssertTrue(d.pendingStormWeather(now: now).isEmpty)          // waits 30 minutes for the last reports
        guard case .fetch(let req) = d.pendingStormWeather(now: now.addingTimeInterval(3600)).first else { return XCTFail() }
        XCTAssertEqual(req.lookup, Coordinate(latitude: 44.48, longitude: -73.21))
        XCTAssertEqual(req.to, run.finishedAt)
        let w = StormVerifiedWeather(retrievedAt: now, from: req.from, to: req.to, observationCount: 3)
        XCTAssertTrue(d.stampStormWeather(runID: run.id, weather: w))
        XCTAssertFalse(d.stampStormWeather(runID: run.id, weather: w))
        XCTAssertTrue(d.pendingStormWeather(now: now.addingTimeInterval(3600)).isEmpty)
    }

    func testOldStormRunJSONStillLoads() throws {
        let run = StormRun(stormID: UUID(), stormName: "Dec 7", startedAt: now, expectedInches: 5, siteIDs: [], jobIDs: [])
        let json = String(data: try JSONEncoder().encode(run), encoding: .utf8)!
        XCTAssertFalse(json.contains("verifiedWeather"))                 // left out until set: older rows stay unchanged
        XCTAssertNil(try JSONDecoder().decode(StormRun.self, from: Data(json.utf8)).verifiedWeather)
    }

    func testStormReviewShowsGridNextToRecordedDepthAndFlagsBigGaps() {
        var (d, mapped, _) = sample()
        let a = AgreementTerms(lines: [AgreementLine(kind: .perPush, title: "Plowing", amount: Money(dollars: 60))], triggerInches: 2)
        d.contracts = [SnowContract(siteID: mapped.id, season: "2026-27", terms: a.primaryTerms, agreement: a)]
        let v = VisitRecord(siteID: mapped.id, crewMemberName: "Sam", stormID: "Dec 7", arrival: now.addingTimeInterval(-3600),
                            departure: now.addingTimeInterval(-3000), snowDepthInches: 6)
        d.visitLog.append(v)
        var review = d.stormBatchReview(stormName: "Dec 7", now: now)
        XCTAssertEqual(review.rows.first?.recordedDepthInches, 6)
        XCTAssertNil(review.rows.first?.verifiedSnowInches)
        XCTAssertFalse(review.rows.first?.flags.contains { $0.kind == .weatherDisagrees } ?? true)

        d.stampVisitWeather(visitID: v.id, weather: stamp(v.arrival))         // grid says 1.5 in
        review = d.stormBatchReview(stormName: "Dec 7", now: now)
        let row = review.rows.first
        XCTAssertEqual(row?.verifiedSnowInches, 1.5)
        XCTAssertEqual(row?.depthComparison, "Recorded 6 in \u{00B7} NWS grid estimate 1.5 in")
        XCTAssertTrue(row?.flags.contains { $0.kind == .weatherDisagrees } ?? false)

        XCTAssertTrue(StormWeatherCheck.disagrees(recorded: 6, verified: 1.5))
        XCTAssertFalse(StormWeatherCheck.disagrees(recorded: 5, verified: 4))      // close enough
        XCTAssertFalse(StormWeatherCheck.disagrees(recorded: 1.5, verified: 0.5))  // under 2 in apart
        XCTAssertTrue(StormWeatherCheck.disagrees(recorded: 1, verified: 4))
    }
}

final class VisitWeatherChainTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    func weather(_ t: Date, temp: Double = 30) -> VerifiedWeather {
        VerifiedWeather(retrievedAt: t, forTime: t, station: VerifiedWeatherStation(id: "KBTV", name: "Burlington", latitude: 44.47, longitude: -73.15, distanceMiles: 3),
                        observation: VerifiedWeatherObservation(observedAt: t, temperatureF: temp, presentWeather: "Snow"))
    }

    /// The pre-phase-2 log fixture from FieldFlowTests: weather can be added to it and it keeps verifying.
    private let oldLogJSON = #"{"entries":[{"hash":"cc36ea3f378c7022c7dac8a803675757dfd7a538d2eb39b76bd20ce33d23ec9f","previousHash":"0000000000000000000000000000000000000000000000000000000000000000","record":{"arrival":786692800,"crewMemberName":"Sam","departure":786693700,"geofence":"inside","id":"AAAAAAAA-0000-0000-0000-000000000001","material":"rockSalt","materialAmount":200,"note":"Salted steps","photos":[{"capturedAt":786692800,"filename":"a.jpg","kind":"before","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"saltPounds":200,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":3.5,"status":{"completed":{}},"stormID":"Dec 5","weatherNote":"Light snow"}},{"hash":"6340d74c6306c65612791fdcb2c0b4df90ae61f7a3d96ef0f492e76f959c4f9f","previousHash":"0000000000000000000000000000000000000000000000000000000000000000","record":{"arrival":786696400,"crewMemberName":"Dana","geofence":"unknown","id":"AAAAAAAA-0000-0000-0000-000000000002","note":"","photos":[],"saltPounds":0,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":0,"status":{"skipped":{"reason":"Gate locked"}},"stormID":"Dec 5","weatherNote":""},"synced":true},{"hash":"50372a39310aea818a2d035b3fccc350a01166a7d47b6aa88ba8d9361e940aba","previousHash":"cc36ea3f378c7022c7dac8a803675757dfd7a538d2eb39b76bd20ce33d23ec9f","record":{"arrival":786779200,"crewMemberName":"Sam","departure":786779800,"geofence":"unknown","id":"AAAAAAAA-0000-0000-0000-000000000003","note":"","photos":[],"saltPounds":0,"siteID":"11111111-2222-3333-4444-555555555555","snowDepthInches":0,"status":{"completed":{}},"stormID":"Dec 6","weatherNote":""}}]}"#

    func testOldLogTakesWeatherAndKeepsVerifying() throws {
        var log = try JSONDecoder().decode(VisitLog.self, from: Data(oldLogJSON.utf8))
        XCTAssertNil(log.weatherStamps)
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(data: try e.encode(log), encoding: .utf8), oldLogJSON)      // unchanged until the first stamp

        let first = log.entries[0].record.id, synced = log.entries[1].record.id
        XCTAssertTrue(log.attachWeather(weather(t0), toVisit: first))
        XCTAssertTrue(log.attachWeather(weather(t0, temp: 25), toVisit: synced))         // a visit from another phone can be stamped too
        XCTAssertFalse(log.attachWeather(weather(t0), toVisit: first))                    // once only
        XCTAssertFalse(log.attachWeather(weather(t0), toVisit: UUID()))                   // not in the log
        XCTAssertTrue(log.verify())
        XCTAssertEqual(log.weatherStamps?[1].previousHash, log.weatherStamps?[0].hash)
        XCTAssertEqual(log.weatherStamps?[0].visitHash, log.entries[0].hash)
        // The visit entries themselves are untouched: same hashes as before.
        XCTAssertEqual(log.entries[0].hash, "cc36ea3f378c7022c7dac8a803675757dfd7a538d2eb39b76bd20ce33d23ec9f")

        // New visits keep chaining, and the round trip through the saved file verifies.
        log.append(VisitRecord(siteID: UUID(), crewMemberName: "Lee", stormID: "", arrival: t0))
        XCTAssertTrue(log.attachWeather(weather(t0), toVisit: log.entries[3].record.id))
        let reloaded = try JSONDecoder().decode(VisitLog.self, from: try JSONEncoder().encode(log))
        XCTAssertTrue(reloaded.verify())
        XCTAssertEqual(reloaded.weatherStamp(for: first)?.weather.observation?.temperatureF, 30)
    }

    func testChangedWeatherOrVisitIsCaught() throws {
        var log = VisitLog()
        let a = VisitRecord(siteID: UUID(), crewMemberName: "Sam", stormID: "", arrival: t0)
        let b = VisitRecord(siteID: UUID(), crewMemberName: "Sam", stormID: "", arrival: t0.addingTimeInterval(60))
        log.append(a)
        log.append(b)
        log.attachWeather(weather(t0), toVisit: a.id)
        log.attachWeather(weather(t0), toVisit: b.id)
        XCTAssertTrue(log.verify())

        var changed = log
        changed._tamperWeather(at: 0) { $0.weather.observation?.temperatureF = 10 }
        XCTAssertFalse(changed.verify())
        XCTAssertFalse(changed.stampIntact(changed.weatherStamps![0]))

        var moved = log
        moved._tamperWeather(at: 1) { $0.visitID = a.id }                       // weather moved to another visit
        XCTAssertFalse(moved.verify())

        var removed = log
        removed._tamperWeather(at: 0) { $0.previousHash = String(repeating: "1", count: 64) }
        XCTAssertFalse(removed.verify())

        var visitEdited = log
        visitEdited._tamper(at: 0) { $0.snowDepthInches = 9 }
        XCTAssertFalse(visitEdited.verify())

        // The proof card shows the stamp and its hash, and calls out a changed stamp.
        let site = Site(id: a.siteID, customerID: UUID(), address: "1 Main")
        let proof = ProofPacket.visits(site: site, log: log).first
        XCTAssertEqual(proof?.weatherFingerprint, log.weatherStamps?[0].hash)
        XCTAssertTrue(proof?.weather.contains { $0.label == "Temperature" && $0.value == "30\u{00B0}F" } ?? false)
        XCTAssertEqual(ProofPacket.visits(site: site, log: changed).first?.custody, .recordAltered)
        XCTAssertTrue(ProofPacket.render(site: site, log: log).contains("Verified weather (set by the app, not editable):"))
    }

    func testCustomerDeclinedOutcome() throws {
        let r = VisitRecord(siteID: UUID(), crewMemberName: "Sam", stormID: "", arrival: t0, status: .skipped(reason: "Not needed today"),
                            outcome: .customerDeclined)
        XCTAssertTrue(r.isCustomerDeclined)
        XCTAssertEqual(r.outcomeText, "Customer declined service: Not needed today")
        XCTAssertEqual(r.asBillingVisit().status, .skipped(reason: "Not needed today"))     // never billed
        let json = String(data: try JSONEncoder().encode(r), encoding: .utf8)!
        XCTAssertTrue(json.contains("\"outcome\":\"customerDeclined\""))
        // A plain skip has no outcome in its JSON (older visits keep their hash), and a value from a later version still loads.
        let plain = VisitRecord(siteID: UUID(), crewMemberName: "Sam", stormID: "", arrival: t0, status: .skipped(reason: "Gate locked"))
        XCTAssertFalse(String(data: try JSONEncoder().encode(plain), encoding: .utf8)!.contains("outcome"))
        XCTAssertEqual(plain.outcomeText, "Could not service: Gate locked")
        let future = json.replacingOccurrences(of: "customerDeclined", with: "somethingNew")
        let loaded = try JSONDecoder().decode(VisitRecord.self, from: Data(future.utf8))
        XCTAssertEqual(loaded.outcome?.rawValue, "somethingNew")
        XCTAssertFalse(loaded.isCustomerDeclined)

        var log = VisitLog()
        log.append(r)
        XCTAssertTrue(log.verify())
        let site = Site(id: r.siteID, customerID: UUID(), address: "1 Main")
        XCTAssertEqual(ProofPacket.visits(site: site, log: log).first?.facts.first { $0.label == "Status" }?.value,
                       "Customer declined service: Not needed today")
        XCTAssertTrue(DisputePacket.render(site: site, log: log).contains("customer declined service (Not needed today)"))
    }
}
