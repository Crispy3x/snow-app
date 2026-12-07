import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import RidgelineCore

/// Answers only the exact URLs it was given (the weather service's links share prefixes, so prefix matching would mix them up).
private final class ExactHTTP: HTTPClient, @unchecked Sendable {
    var responses: [String: (Int, Data)] = [:]
    private(set) var requests: [URLRequest] = []
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        requests.append(request)
        guard let r = responses[request.url?.absoluteString ?? ""] else { return (Data(), 404) }
        return (r.1, r.0)
    }
}

private var chicago: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/Chicago")!
    return c
}

private func date(_ text: String) -> Date { NWSParsing.parseDate(text)! }

// MARK: - Fixtures shaped like real api.weather.gov responses (shortened)

private let pointsJSON = """
{"@context":["https://geojson.org/geojson-ld/geojson-context.jsonld"],"id":"https://api.weather.gov/points/44.98,-93.27","type":"Feature",
 "geometry":{"type":"Point","coordinates":[-93.27,44.98]},
 "properties":{"@id":"https://api.weather.gov/points/44.98,-93.27","gridId":"MPX","gridX":108,"gridY":72,
  "forecast":"https://api.weather.gov/gridpoints/MPX/108,72/forecast",
  "forecastHourly":"https://api.weather.gov/gridpoints/MPX/108,72/forecast/hourly",
  "forecastGridData":"https://api.weather.gov/gridpoints/MPX/108,72",
  "relativeLocation":{"type":"Feature","geometry":{"type":"Point","coordinates":[-93.26,44.96]},
   "properties":{"city":"Minneapolis","state":"MN","distance":{"unitCode":"wmoUnit:m","value":1503.2},"bearing":{"unitCode":"wmoUnit:degree_(angle)","value":10}}},
  "timeZone":"America/Chicago","radarStation":"KMPX"}}
"""

private let forecastJSON = """
{"type":"Feature","properties":{"units":"us","forecastGenerator":"BaselineForecastGenerator","generatedAt":"2026-12-07T23:41:12+00:00","periods":[
 {"number":1,"name":"Tonight","startTime":"2026-12-07T18:00:00-06:00","endTime":"2026-12-08T06:00:00-06:00","isDaytime":false,"temperature":22,"temperatureUnit":"F","temperatureTrend":null,
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":90},"windSpeed":"10 to 15 mph","windDirection":"NW",
  "icon":"https://api.weather.gov/icons/land/night/snow,90?size=medium","shortForecast":"Snow","detailedForecast":"Snow. Low around 22. New snow accumulation of 2 to 4 inches possible."},
 {"number":2,"name":"Tuesday","startTime":"2026-12-08T06:00:00-06:00","endTime":"2026-12-08T18:00:00-06:00","isDaytime":true,"temperature":27,"temperatureUnit":"F","temperatureTrend":null,
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":40},"windSpeed":"15 mph","windDirection":"NW",
  "icon":"https://api.weather.gov/icons/land/day/snow,40?size=medium","shortForecast":"Chance Snow Showers","detailedForecast":"A chance of snow showers."},
 {"number":3,"name":"Tuesday Night","startTime":"2026-12-08T18:00:00-06:00","endTime":"2026-12-09T06:00:00-06:00","isDaytime":false,"temperature":14,"temperatureUnit":"F","temperatureTrend":null,
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":null},"windSpeed":"5 mph","windDirection":"W",
  "icon":"https://api.weather.gov/icons/land/night/few?size=medium","shortForecast":"Mostly Clear","detailedForecast":"Mostly clear, with a low around 14."},
 {"number":4,"name":"Wednesday","startTime":"2026-12-09T06:00:00-06:00","endTime":"2026-12-09T18:00:00-06:00","isDaytime":true,"temperature":30,"temperatureUnit":"F","temperatureTrend":null,
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":null},"windSpeed":"5 to 10 mph","windDirection":"SW",
  "icon":"https://api.weather.gov/icons/land/day/skc?size=medium","shortForecast":"Sunny","detailedForecast":"Sunny, with a high near 30."},
 {"number":5,"name":"Wednesday Night","startTime":"2026-12-09T18:00:00-06:00","endTime":"2026-12-10T06:00:00-06:00","isDaytime":false,"temperature":18,"temperatureUnit":"F","temperatureTrend":null,
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":null},"windSpeed":"5 mph","windDirection":"S",
  "icon":"https://api.weather.gov/icons/land/night/sct?size=medium","shortForecast":"Partly Cloudy","detailedForecast":"Partly cloudy, with a low around 18."}
]}}
"""

private let hourlyJSON = """
{"type":"Feature","properties":{"units":"us","forecastGenerator":"HourlyForecastGenerator","periods":[
 {"number":1,"name":"","startTime":"2026-12-07T18:00:00-06:00","endTime":"2026-12-07T19:00:00-06:00","isDaytime":false,"temperature":28,"temperatureUnit":"F","temperatureTrend":"",
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":60},"dewpoint":{"unitCode":"wmoUnit:degC","value":-3.3333333333333335},
  "relativeHumidity":{"unitCode":"wmoUnit:percent","value":85},"windSpeed":"15 mph","windDirection":"NW",
  "icon":"https://api.weather.gov/icons/land/night/snow,60?size=small","shortForecast":"Light Snow Likely","detailedForecast":""},
 {"number":2,"name":"","startTime":"2026-12-07T19:00:00-06:00","endTime":"2026-12-07T20:00:00-06:00","isDaytime":false,"temperature":27,"temperatureUnit":"F","temperatureTrend":"",
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":80},"windSpeed":"15 mph","windDirection":"NW",
  "icon":"https://api.weather.gov/icons/land/night/snow,80?size=small","shortForecast":"Snow","detailedForecast":""},
 {"number":3,"name":"","startTime":"2026-12-07T20:00:00-06:00","endTime":"2026-12-07T21:00:00-06:00","isDaytime":false,"temperature":-3,"temperatureUnit":"C","temperatureTrend":"",
  "probabilityOfPrecipitation":{"unitCode":"wmoUnit:percent","value":null},"windSpeed":{"unitCode":"wmoUnit:km_h-1","value":32.18688},"windDirection":"NW",
  "icon":"https://api.weather.gov/icons/land/night/snow?size=small","shortForecast":"Snow","detailedForecast":""},
 {"number":4,"name":"","endTime":"2026-12-07T22:00:00-06:00","isDaytime":false,"temperature":25,"temperatureUnit":"F","shortForecast":"Snow"}
]}}
"""

/// 2026-12-08T00:00Z is 6 PM on Dec 7 in Minneapolis: 2 in. of snow from 6 PM to midnight and 1 in. from midnight to 6 AM.
private let gridJSON = """
{"type":"Feature","properties":{"updateTime":"2026-12-07T23:12:45+00:00","validTimes":"2026-12-07T17:00:00+00:00/P7DT20H",
 "temperature":{"uom":"wmoUnit:degC","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT3H","value":-2.2222222222222223},{"validTime":"2026-12-08T03:00:00+00:00/PT9H","value":-5.555555555555555}]},
 "apparentTemperature":{"uom":"wmoUnit:degC","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT2H","value":-10},{"validTime":"2026-12-08T02:00:00+00:00/PT10H","value":-12.222222222222221}]},
 "windSpeed":{"uom":"wmoUnit:km_h-1","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT12H","value":24.076}]},
 "windGust":{"uom":"wmoUnit:km_h-1","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT12H","value":40.744}]},
 "snowfallAmount":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT6H","value":50.8},{"validTime":"2026-12-08T06:00:00+00:00/PT6H","value":25.4}]},
 "iceAccumulation":{"uom":"wmoUnit:mm","values":[{"validTime":"2026-12-08T00:00:00+00:00/PT12H","value":0}]}
}}
"""

private let alertsJSON = """
{"@context":{"@version":"1.1"},"type":"FeatureCollection","features":[
 {"id":"https://api.weather.gov/alerts/urn:oid:2.49.0.1.840.0.abc.001.1","type":"Feature","geometry":null,"properties":{
  "@id":"https://api.weather.gov/alerts/urn:oid:2.49.0.1.840.0.abc.001.1","id":"urn:oid:2.49.0.1.840.0.abc.001.1","areaDesc":"Hennepin; Ramsey",
  "sent":"2026-12-07T15:12:00-06:00","effective":"2026-12-07T15:12:00-06:00","onset":"2026-12-07T21:00:00-06:00","expires":"2026-12-08T06:00:00-06:00","ends":"2026-12-08T12:00:00-06:00",
  "status":"Actual","messageType":"Alert","category":"Met","severity":"Moderate","certainty":"Likely","urgency":"Expected","event":"Winter Storm Warning",
  "senderName":"NWS Twin Cities/Chanhassen MN","headline":"Winter Storm Warning issued December 7 at 3:12PM CST until December 8 at 12:00PM CST by NWS Twin Cities/Chanhassen MN",
  "description":"* WHAT...Heavy snow. Total snow accumulations of 4 to 7 inches.","instruction":"If you must travel, keep an extra flashlight, food, and water in your vehicle.\\n","response":"Prepare"}},
 {"id":"https://api.weather.gov/alerts/urn:2","type":"Feature","properties":{"id":"urn:2","status":"Actual","severity":"Minor","event":"Special Weather Statement",
  "headline":"Special Weather Statement issued December 7 at 1:00PM CST by NWS Twin Cities/Chanhassen MN","expires":"2026-12-07T20:00:00-06:00","instruction":null}},
 {"id":"https://api.weather.gov/alerts/urn:3","type":"Feature","properties":{"id":"urn:3","status":"Test","severity":"Extreme","event":"Test Message","headline":"This is a test"}}
]}
"""

private let base = "https://api.weather.gov"

private func scriptedService() -> ExactHTTP {
    let http = ExactHTTP()
    http.responses["\(base)/points/44.98,-93.27"] = (200, Data(pointsJSON.utf8))
    http.responses["\(base)/gridpoints/MPX/108,72"] = (200, Data(gridJSON.utf8))
    http.responses["\(base)/gridpoints/MPX/108,72/forecast"] = (200, Data(forecastJSON.utf8))
    http.responses["\(base)/gridpoints/MPX/108,72/forecast/hourly"] = (200, Data(hourlyJSON.utf8))
    http.responses["\(base)/alerts/active?point=44.98,-93.27"] = (200, Data(alertsJSON.utf8))
    return http
}

private let yard = Coordinate(latitude: 44.9778, longitude: -93.2650)

final class WeatherParsingTests: XCTestCase {
    func testReadsTwelveHourForecast() throws {
        let periods = try NWSPeriods.parse(Data(forecastJSON.utf8))
        XCTAssertEqual(periods.count, 5)
        XCTAssertEqual(periods[0].name, "Tonight")
        XCTAssertFalse(periods[0].isDaytime)
        XCTAssertEqual(periods[0].temperatureF, 22)
        XCTAssertEqual(periods[0].precipChance, 90)
        XCTAssertEqual(periods[0].windMph, 15)              // "10 to 15 mph": the top of the range
        XCTAssertEqual(periods[0].windDirection, "NW")
        XCTAssertEqual(periods[0].shortForecast, "Snow")
        XCTAssertNil(periods[2].precipChance)                // null chance
        XCTAssertEqual(periods[3].windMph, 10)
        XCTAssertEqual(periods[0].start, date("2026-12-08T00:00:00Z"))
        XCTAssertThrowsError(try NWSPeriods.parse(Data("nope".utf8)))
        XCTAssertThrowsError(try NWSPeriods.parse(Data(#"{"properties":{}}"#.utf8)))
    }

    func testReadsHourlyForecastAndToleratesOddValues() throws {
        let hours = try NWSPeriods.parse(Data(hourlyJSON.utf8))
        XCTAssertEqual(hours.count, 3)                       // the period without a start time is skipped
        XCTAssertEqual(hours[0].precipChance, 60)
        XCTAssertEqual(hours[0].shortForecast, "Light Snow Likely")
        XCTAssertEqual(hours[2].temperatureF, 26.6, accuracy: 0.01)   // degrees C are converted
        XCTAssertEqual(hours[2].windMph!, 20, accuracy: 0.01)         // km/h in the newer object shape
        XCTAssertNil(hours[2].precipChance)
    }

    func testWindAndTemperatureShapes() {
        XCTAssertEqual(NWSPeriods.windMph("10 mph"), 10)
        XCTAssertEqual(NWSPeriods.windMph("5 to 15 mph"), 15)
        XCTAssertEqual(NWSPeriods.windMph("32 km/h")!, 32 / 1.609344, accuracy: 1e-9)
        XCTAssertNil(NWSPeriods.windMph("calm"))
        XCTAssertNil(NWSPeriods.windMph(nil))
        XCTAssertEqual(NWSPeriods.temperatureF(NSNumber(value: 0), unit: "C"), 32)
        XCTAssertEqual(NWSPeriods.temperatureF(["unitCode": "wmoUnit:degC", "value": NSNumber(value: 100)] as [String: Any], unit: nil), 212)
        XCTAssertEqual(NWSPeriods.temperatureF(NSNumber(value: 40), unit: "F"), 40)
        XCTAssertNil(NWSPeriods.temperatureF(nil, unit: "F"))
    }

    func testGridpointExtras() throws {
        let grid = try NWSForecast(gridpointJSON: Data(gridJSON.utf8))
        XCTAssertEqual(grid.apparentTemperatureC.count, 2)
        XCTAssertEqual(grid.iceAccumulationMM.count, 1)
        XCTAssertEqual(grid.snowfallMM.count, 2)
        // Older responses without the new series still read.
        let old = try NWSForecast(gridpointJSON: Data(#"{"properties":{"snowfallAmount":{"values":[]}}}"#.utf8))
        XCTAssertTrue(old.apparentTemperatureC.isEmpty)
        XCTAssertTrue(old.iceAccumulationMM.isEmpty)
    }

    func testAlertsKeepEveryRealAlertMostSevereFirst() throws {
        let alerts = try NWSAlerts.parseAlerts(Data(alertsJSON.utf8))
        XCTAssertEqual(alerts.map(\.event), ["Winter Storm Warning", "Special Weather Statement"])   // the test message is dropped
        let warning = alerts[0]
        XCTAssertEqual(warning.id, "urn:oid:2.49.0.1.840.0.abc.001.1")
        XCTAssertEqual(warning.ends, date("2026-12-08T12:00:00-06:00"))
        XCTAssertEqual(warning.onset, date("2026-12-07T21:00:00-06:00"))
        XCTAssertEqual(warning.instruction, "If you must travel, keep an extra flashlight, food, and water in your vehicle.")
        XCTAssertTrue(warning.isWinter)
        XCTAssertTrue(warning.isUrgent)                      // a warning shows in red even at Moderate
        XCTAssertEqual(alerts[1].ends, date("2026-12-07T20:00:00-06:00"))   // no "ends": falls back to "expires"
        XCTAssertNil(alerts[1].instruction)
        XCTAssertFalse(alerts[1].isWinter)
        XCTAssertFalse(alerts[1].isUrgent)
        XCTAssertEqual(try NWSAlerts.parseWinterAlerts(Data(alertsJSON.utf8)).map(\.event), ["Winter Storm Warning"])
        XCTAssertEqual(warning.winterAlert.headline, warning.headline)
        XCTAssertThrowsError(try NWSAlerts.parseAlerts(Data("x".utf8)))
    }

    func testPrecipKindsAndSymbols() {
        XCTAssertEqual(PrecipKind(shortForecast: "Chance Snow Showers"), .snow)
        XCTAssertEqual(PrecipKind(shortForecast: "Freezing Rain Likely"), .ice)
        XCTAssertEqual(PrecipKind(shortForecast: "Snow and Sleet"), .ice)
        XCTAssertEqual(PrecipKind(shortForecast: "Rain And Snow Likely"), .snow)
        XCTAssertEqual(PrecipKind(shortForecast: "Showers And Thunderstorms Likely"), .thunder)
        XCTAssertEqual(PrecipKind(shortForecast: "Slight Chance Rain Showers"), .rain)
        XCTAssertEqual(PrecipKind(shortForecast: "Patchy Freezing Fog"), .dry)
        XCTAssertEqual(PrecipKind(shortForecast: "Mostly Sunny"), .dry)

        XCTAssertEqual(WeatherSymbol.name(for: "Heavy Snow", isDaytime: false), "cloud.snow.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Blizzard", isDaytime: true), "wind.snow")
        XCTAssertEqual(WeatherSymbol.name(for: "Freezing Drizzle", isDaytime: true), "cloud.sleet.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Rain And Snow", isDaytime: true), "cloud.sleet.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Chance Showers And Thunderstorms", isDaytime: true), "cloud.bolt.rain.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Light Rain", isDaytime: true), "cloud.rain.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Drizzle", isDaytime: true), "cloud.drizzle.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Areas Of Fog", isDaytime: true), "cloud.fog.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Sunny", isDaytime: true), "sun.max.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Clear", isDaytime: false), "moon.stars.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Mostly Sunny", isDaytime: true), "sun.max.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Partly Cloudy", isDaytime: false), "cloud.moon.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Partly Sunny", isDaytime: true), "cloud.sun.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Mostly Cloudy", isDaytime: true), "cloud.fill")
        XCTAssertEqual(WeatherSymbol.name(for: "Breezy", isDaytime: true), "wind")
        XCTAssertEqual(WeatherSymbol.name(for: "", isDaytime: true), "cloud.sun.fill")
    }
}

final class WeatherClientTests: XCTestCase {
    func testReportFollowsEveryLinkOnTheWeatherService() async throws {
        let http = scriptedService()
        let client = NWSClient(client: http, userAgent: "RidgelineOpsTest")
        let now = date("2026-12-07T18:30:00-06:00")
        let report = try await client.report(near: yard, now: now)
        XCTAssertEqual(report.place, "Minneapolis, MN")
        XCTAssertEqual(report.fetchedAt, now)
        XCTAssertEqual(report.hourly.count, 3)
        XCTAssertEqual(report.periods.count, 5)
        XCTAssertEqual(report.alerts.count, 2)
        XCTAssertEqual(report.grid.snowfallMM.count, 2)
        XCTAssertEqual(http.requests.count, 5)
        XCTAssertTrue(http.requests.allSatisfy { $0.url?.host == "api.weather.gov" })
        XCTAssertTrue(http.requests.allSatisfy { $0.value(forHTTPHeaderField: "User-Agent") == "RidgelineOpsTest" })
        XCTAssertEqual(http.requests[0].url?.path, "/points/44.98,-93.27")      // the yard, rounded to about 1 km
        XCTAssertEqual(client.attribution, "Forecast from the National Weather Service")
    }

    func testOptionalPiecesMayFail() async throws {
        let http = scriptedService()
        http.responses["\(base)/gridpoints/MPX/108,72/forecast/hourly"] = (500, Data())
        http.responses["\(base)/alerts/active?point=44.98,-93.27"] = (200, Data("garbage".utf8))
        let report = try await NWSClient(client: http, userAgent: "t").report(near: yard, now: Date())
        XCTAssertTrue(report.hourly.isEmpty)
        XCTAssertTrue(report.alerts.isEmpty)
        XCTAssertEqual(report.periods.count, 5)
    }

    func testGridpointNumbersAreRequired() async {
        let http = scriptedService()
        http.responses["\(base)/gridpoints/MPX/108,72"] = (503, Data())
        do {
            _ = try await NWSClient(client: http, userAgent: "t").report(near: yard, now: Date())
            XCTFail("expected an error")
        } catch {}
    }

    func testForecastLinksToOtherHostsAreNotFollowed() async throws {
        let http = scriptedService()
        let evil = pointsJSON.replacingOccurrences(of: "https://api.weather.gov/gridpoints/MPX/108,72/forecast\"",
                                                   with: "https://evil.example.com/forecast\"")
        http.responses["\(base)/points/44.98,-93.27"] = (200, Data(evil.utf8))
        let report = try await NWSClient(client: http, userAgent: "t").report(near: yard, now: Date())
        XCTAssertTrue(report.periods.isEmpty)
        XCTAssertFalse(http.requests.contains { $0.url?.host == "evil.example.com" })
        XCTAssertEqual(report.hourly.count, 3)
    }

    func testPlacesOutsideTheUSSayWhy() async {
        let http = ExactHTTP()      // everything answers 404, like /points does outside the United States
        do {
            _ = try await NWSClient(client: http, userAgent: "t").report(near: Coordinate(latitude: 51.5, longitude: -0.12), now: Date())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? WeatherError, .outsideCoverage)
            XCTAssertEqual(error.localizedDescription, "The National Weather Service covers the United States only.")
        }
    }
}

final class WeatherReportTests: XCTestCase {
    private func fixtureReport(now: Date) throws -> WeatherReport {
        WeatherReport(fetchedAt: now, place: "Minneapolis, MN", hourly: try NWSPeriods.parse(Data(hourlyJSON.utf8)),
                      periods: try NWSPeriods.parse(Data(forecastJSON.utf8)), alerts: try NWSAlerts.parseAlerts(Data(alertsJSON.utf8)),
                      grid: try NWSForecast(gridpointJSON: Data(gridJSON.utf8)))
    }

    func testCurrentConditionsAndHelpers() throws {
        let now = date("2026-12-07T18:30:00-06:00")
        let r = try fixtureReport(now: now)
        XCTAssertEqual(r.current(now: now)?.temperatureF, 28)
        XCTAssertEqual(r.current(now: date("2026-12-07T17:00:00-06:00"))?.temperatureF, 28)   // before the first hour: the next one
        XCTAssertEqual(r.upcomingHours(now: date("2026-12-07T19:10:00-06:00")).count, 2)
        XCTAssertEqual(r.upcomingHours(now: now, count: 1).count, 1)
        let hl = try XCTUnwrap(r.highLow(now: now))
        XCTAssertEqual(hl.high, 28)
        XCTAssertEqual(hl.low, 26.6, accuracy: 0.01)
        XCTAssertEqual(r.feelsLikeF(now: now)!, 14, accuracy: 0.01)
        XCTAssertNil(r.feelsLikeF(now: date("2026-12-09T18:00:00-06:00")))
        XCTAssertEqual(r.snowInches(from: date("2026-12-07T18:00:00-06:00"), to: date("2026-12-08T06:00:00-06:00")), 3, accuracy: 1e-9)
        XCTAssertEqual(r.snowInches(from: date("2026-12-07T21:00:00-06:00"), to: date("2026-12-08T00:00:00-06:00")), 1, accuracy: 1e-9)
        XCTAssertEqual(r.iceInches(from: now, to: now.addingTimeInterval(86_400)), 0)
        XCTAssertEqual(r.summary(now: date("2026-12-07T18:00:00-06:00")).snowfallInches, 3, accuracy: 1e-9)
    }

    func testFreshness() throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let r = try fixtureReport(now: now)
        XCTAssertTrue(r.isFresh(now: now))
        XCTAssertTrue(r.isFresh(now: now.addingTimeInterval(14 * 60)))
        XCTAssertFalse(r.isFresh(now: now.addingTimeInterval(16 * 60)))
        XCTAssertFalse(r.isFresh(now: now.addingTimeInterval(-3600)))     // saved "in the future": the clock changed, so refresh
        XCTAssertTrue(r.isFresh(now: now.addingTimeInterval(50 * 60), maxAge: 3600))
    }

    func testDaysPairDaytimeWithTheNightAfter() throws {
        let r = try fixtureReport(now: date("2026-12-07T18:30:00-06:00"))
        let days = r.days()
        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].name, "Tonight")
        XCTAssertNil(days[0].highF)
        XCTAssertEqual(days[0].lowF, 22)
        XCTAssertEqual(days[0].snowInches, 3, accuracy: 1e-9)
        XCTAssertEqual(days[0].symbol, "cloud.snow.fill")
        XCTAssertEqual(days[1].name, "Tuesday")
        XCTAssertEqual(days[1].highF, 27)
        XCTAssertEqual(days[1].lowF, 14)
        XCTAssertEqual(days[1].precipChance, 40)
        XCTAssertEqual(days[1].end, date("2026-12-09T06:00:00-06:00"))
        XCTAssertEqual(days[2].highF, 30)
        XCTAssertEqual(days[2].lowF, 18)
        XCTAssertNil(days[2].precipChance)
        XCTAssertEqual(days[2].symbol, "sun.max.fill")
        XCTAssertEqual(r.days(limit: 2).count, 2)
    }

    func testCacheRoundTripsAndChecksThePlace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("weather-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("weather.json")
        let report = try fixtureReport(now: Date(timeIntervalSince1970: 1_900_000_000))
        let cache = WeatherCache(report: report, placeKey: WeatherCache.placeKey(for: yard), aiKey: "k", aiText: "Plow at 4 AM.")
        try cache.save(to: url)
        let back = try XCTUnwrap(WeatherCache.load(from: url))
        XCTAssertEqual(back, cache)
        XCTAssertEqual(back.placeKey, "44.98,-93.27")
        XCTAssertNil(WeatherCache.load(from: dir.appendingPathComponent("missing.json")))
        try Data("not json".utf8).write(to: url)
        XCTAssertNil(WeatherCache.load(from: url))
    }

    func testSampleWinterStorm() {
        let now = date("2026-12-07T15:00:00-06:00")
        let r = WeatherReport.sampleWinterStorm(now: now, calendar: chicago)
        XCTAssertEqual(r.hourly.count, 72)
        XCTAssertEqual(r.alerts.count, 1)
        XCTAssertTrue(r.alerts[0].isUrgent)
        XCTAssertEqual(r.snowInches(from: now, to: now.addingTimeInterval(86_400)), 5.2, accuracy: 1e-6)
        XCTAssertEqual(r.days().count, 7)
        XCTAssertEqual(r.periods.first?.name, "Today")
        XCTAssertEqual(r.periods[1].name, "Tonight")
        XCTAssertEqual(r.periods[2].name, "Tuesday")
        XCTAssertEqual(r.periods[3].name, "Tuesday Night")
        XCTAssertNotNil(r.feelsLikeF(now: now))
        XCTAssertEqual(r.current(now: now)?.shortForecast, "Cloudy")
        var sites: [Site] = []
        for i in 0..<10 { sites.append(Site(customerID: UUID(), address: "\(i) Main St", triggerInches: i < 6 ? 2 : 6)) }
        let o = WeatherOutlook.make(report: r, sites: sites, services: [.snowPlowing, .salting, .mowing], now: now, calendar: chicago)
        XCTAssertEqual(o.kind, .plow)
        XCTAssertTrue(o.text.hasPrefix("About 5 in. of snow tonight: 6 of your 10 sites are over their trigger."), o.text)
        XCTAssertTrue(o.text.contains("Gusts to 35 mph"), o.text)
    }
}

final class WeatherOutlookTests: XCTestCase {
    /// 6 PM on Monday Dec 7, 2026, in Minneapolis.
    private let evening = date("2026-12-07T18:00:00-06:00")

    private func report(now: Date, snow: [Int: Double] = [:], text: [Int: (String, Int)] = [:], base: (String, Int) = ("Cloudy", 10),
                        tempF: Double = 28, gustMph: Double = 15, ice: [Int: Double] = [:], periods: [ForecastPeriod] = []) -> WeatherReport {
        var hourly: [ForecastPeriod] = []
        var snowMM: [TimedValue] = [], iceMM: [TimedValue] = [], gusts: [TimedValue] = []
        for h in 0..<72 {
            let start = now.addingTimeInterval(Double(h) * 3600), end = start.addingTimeInterval(3600)
            let look = text[h] ?? ((snow[h] ?? 0) > 0 ? ("Snow", 90) : base)
            let hour = chicago.component(.hour, from: start)
            hourly.append(ForecastPeriod(start: start, end: end, isDaytime: (6..<18).contains(hour), temperatureF: tempF,
                                         precipChance: look.1, windMph: 10, windDirection: "NW", shortForecast: look.0))
            snowMM.append(TimedValue(start: start, end: end, value: (snow[h] ?? 0) * 25.4))
            iceMM.append(TimedValue(start: start, end: end, value: (ice[h] ?? 0) * 25.4))
            gusts.append(TimedValue(start: start, end: end, value: gustMph * 1.609344))
        }
        let grid = NWSForecast(snowfallMM: snowMM, temperatureC: [], windSpeedKmh: [], windGustKmh: gusts, visibilityM: [],
                               iceAccumulationMM: iceMM, apparentTemperatureC: [])
        return WeatherReport(fetchedAt: now, place: nil, hourly: hourly, periods: periods, alerts: [], grid: grid)
    }

    private func sites(_ triggers: [(Double, Int)]) -> [Site] {
        var out: [Site] = []
        for (trigger, count) in triggers {
            for i in 0..<count { out.append(Site(customerID: UUID(), address: "\(i + 1) Lake St", triggerInches: trigger)) }
        }
        return out
    }

    /// 0.5 in. an hour from 1 AM to 9 AM Tuesday: 4 in. in all, 2 in. by 5 AM.
    private var overnightSnow: [Int: Double] { Dictionary(uniqueKeysWithValues: (7...14).map { ($0, 0.5) }) }
    private let snowServices: Set<ServiceKind> = [.snowPlowing, .salting]

    func testPlowOutlookCountsSitesOverTheirTrigger() {
        let r = report(now: evening, snow: overnightSnow)
        let o = WeatherOutlook.make(report: r, sites: sites([(2, 12), (6, 6)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .plow)
        XCTAssertEqual(o.text, "About 4 in. of snow overnight: 12 of your 18 sites are over their trigger. Plan to start around 4 AM.")
        XCTAssertEqual(o.snowNext24, 4, accuracy: 1e-9)
        XCTAssertEqual(o.sitesOverTrigger24, 12)
        XCTAssertEqual(o.sitesOverTrigger48, 12)
        XCTAssertEqual(o.siteCount, 18)
        XCTAssertEqual(o.startAround, date("2026-12-08T04:00:00-06:00"))
        XCTAssertEqual(o.symbol, "snowflake")
    }

    func testPlowWording() {
        let all = WeatherOutlook.make(report: report(now: evening, snow: overnightSnow), sites: sites([(2, 18)]),
                                      services: snowServices, now: evening, calendar: chicago)
        XCTAssertTrue(all.text.contains("all 18 of your sites are over their trigger"), all.text)

        let none = WeatherOutlook.make(report: report(now: evening, snow: overnightSnow), sites: [],
                                       services: [], now: evening, calendar: chicago)
        XCTAssertEqual(none.text, "About 4 in. of snow overnight. Plan to start around 4 AM.")

        let windy = WeatherOutlook.make(report: report(now: evening, snow: overnightSnow, gustMph: 35), sites: sites([(2, 3)]),
                                        services: snowServices, now: evening, calendar: chicago)
        XCTAssertTrue(windy.text.hasSuffix("Gusts to 35 mph will drift it."), windy.text)

        let icy = WeatherOutlook.make(report: report(now: evening, snow: overnightSnow, text: [16: ("Freezing Rain", 60)]),
                                      sites: sites([(2, 3)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertTrue(icy.text.hasSuffix("Freezing rain around 10 AM tomorrow too: salt after you plow."), icy.text)

        let already = WeatherOutlook.make(report: report(now: evening, snow: [0: 2.5, 1: 1]), sites: sites([(2, 3)]),
                                          services: snowServices, now: evening, calendar: chicago)
        XCTAssertTrue(already.text.hasSuffix("Start as soon as you can."), already.text)
    }

    func testSnowAfterTomorrowUsesTheTwoDayWindow() {
        // 3 in. on Wednesday afternoon (hours 44 to 46 from Monday 6 PM).
        let r = report(now: evening, snow: [44: 1, 45: 1, 46: 1])
        let o = WeatherOutlook.make(report: r, sites: sites([(2, 4), (4, 1)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .plow)
        XCTAssertEqual(o.sitesOverTrigger24, 0)
        XCTAssertEqual(o.sitesOverTrigger48, 4)
        XCTAssertEqual(o.text, "About 3 in. of snow Wednesday afternoon: 4 of your 5 sites are over their trigger. Plan to start around 3 PM Wednesday.")
    }

    func testFreezingRainMeansSaltFirst() {
        let r = report(now: evening, text: [12: ("Freezing Rain Likely", 60)])
        let o = WeatherOutlook.make(report: r, sites: sites([(2, 5)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .salt)
        XCTAssertEqual(o.text, "Freezing rain around 6 AM: salt first.")
        // Ice only in the gridpoint numbers still counts.
        let gridOnly = WeatherOutlook.make(report: report(now: evening, ice: [3: 0.05]), sites: [], services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(gridOnly.text, "Freezing rain around 9 PM: salt first.")
        // A low chance of sleet is not enough.
        let unlikely = WeatherOutlook.make(report: report(now: evening, text: [12: ("Slight Chance Sleet", 20)]), sites: [], services: snowServices, now: evening, calendar: chicago)
        XCTAssertNotEqual(unlikely.kind, .salt)
    }

    func testLightSnowUnderTheTriggers() {
        let r = report(now: evening, snow: [2: 0.2, 3: 0.2, 4: 0.2])
        let o = WeatherOutlook.make(report: r, sites: sites([(2, 5)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .salt)
        XCTAssertEqual(o.text, "Under an inch of snow tonight, under your triggers. Salt walks and lots.")
        let plowOnly = WeatherOutlook.make(report: r, sites: sites([(2, 5)]), services: [.snowPlowing], now: evening, calendar: chicago)
        XCTAssertEqual(plowOnly.kind, .watch)
        XCTAssertEqual(plowOnly.text, "Under an inch of snow tonight, under your triggers.")
    }

    private func week(from now: Date, looks: [(String, String, Int?, Double)]) -> [ForecastPeriod] {
        // Starts with "Tonight" at 6 PM; each period is 12 hours.
        looks.enumerated().map { i, look in
            ForecastPeriod(name: look.0, start: now.addingTimeInterval(Double(i) * 43_200), end: now.addingTimeInterval(Double(i + 1) * 43_200),
                           isDaytime: i % 2 == 1, temperatureF: look.3, precipChance: look.2, shortForecast: look.1)
        }
    }

    func testSnowLaterInTheWeek() {
        let periods = week(from: evening, looks: [("Tonight", "Mostly Clear", nil, 20), ("Tuesday", "Sunny", nil, 31),
                                                  ("Tuesday Night", "Clear", nil, 18), ("Wednesday", "Sunny", nil, 30),
                                                  ("Wednesday Night", "Mostly Cloudy", 20, 22), ("Thursday", "Chance Snow Showers", 40, 29)])
        let o = WeatherOutlook.make(report: report(now: evening, periods: periods), sites: sites([(2, 5)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .watch)
        XCTAssertEqual(o.text, "Snow possible Thursday. Nothing to plow before then.")

        let soon = week(from: evening, looks: [("Tonight", "Chance Light Snow", 30, 20), ("Tuesday", "Sunny", nil, 31)])
        let s = WeatherOutlook.make(report: report(now: evening, snow: [3: 0.1], periods: soon), sites: sites([(2, 5)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(s.text, "Light snow possible tonight, under half an inch. Nothing to plow yet.")
    }

    func testQuietWinterDay() {
        let periods = week(from: evening, looks: [("Tonight", "Mostly Clear", nil, 20), ("Tuesday", "Sunny", nil, 31)])
        let o = WeatherOutlook.make(report: report(now: evening, periods: periods), sites: sites([(2, 5)]), services: snowServices, now: evening, calendar: chicago)
        XCTAssertEqual(o.kind, .quiet)
        XCTAssertEqual(o.text, "No snow or ice in the next 2 days. High 31°F.")
        // A lawn-only business is never told to plow.
        let lawn = WeatherOutlook.make(report: report(now: evening, snow: overnightSnow, periods: periods), sites: sites([(2, 5)]),
                                       services: [.mowing], now: evening, calendar: chicago)
        XCTAssertEqual(lawn.kind, .quiet)
        XCTAssertEqual(lawn.text, "Quiet weather ahead. High 31°F.")
    }

    func testSummerMowingAndRain() {
        let morning = date("2026-06-08T09:00:00-05:00")
        let today = [ForecastPeriod(name: "Today", start: morning, end: date("2026-06-08T19:00:00-05:00"), isDaytime: true,
                                    temperatureF: 68, precipChance: nil, shortForecast: "Sunny"),
                     ForecastPeriod(name: "Tonight", start: date("2026-06-08T19:00:00-05:00"), end: date("2026-06-09T06:00:00-05:00"),
                                    isDaytime: false, temperatureF: 52, precipChance: nil, shortForecast: "Clear")]
        let dry = WeatherOutlook.make(report: report(now: morning, base: ("Sunny", 5), tempF: 66, periods: today), sites: [],
                                      services: [.mowing, .landscaping], now: morning, calendar: chicago)
        XCTAssertEqual(dry.kind, .mow)
        XCTAssertEqual(dry.text, "Dry and 68°F: good mowing day.")
        XCTAssertEqual(dry.symbol, "leaf.fill")

        let wet = WeatherOutlook.make(report: report(now: morning, text: [5: ("Showers And Thunderstorms Likely", 70)], base: ("Sunny", 5), periods: today),
                                      sites: [], services: [.mowing], now: morning, calendar: chicago)
        XCTAssertEqual(wet.kind, .rain)
        XCTAssertEqual(wet.text, "Storms likely this afternoon (70%). Plan lawn work around it.")

        let tomorrow = [ForecastPeriod(name: "Tuesday", start: date("2026-06-09T06:00:00-05:00"), end: date("2026-06-09T18:00:00-05:00"),
                                       isDaytime: true, temperatureF: 74, precipChance: 10, shortForecast: "Mostly Sunny")]
        let evening = date("2026-06-08T20:00:00-05:00")
        let next = WeatherOutlook.make(report: report(now: evening, base: ("Clear", 0), periods: tomorrow), sites: [],
                                       services: [.mowing], now: evening, calendar: chicago)
        XCTAssertEqual(next.text, "Dry and 74°F Tuesday: good mowing day.")
    }

    func testWords() {
        XCTAssertEqual(WeatherOutlook.amount(0.4), "Under an inch")
        XCTAssertEqual(WeatherOutlook.amount(1.2), "About 1 in.")
        XCTAssertEqual(WeatherOutlook.amount(2.4), "About 2.5 in.")
        XCTAssertEqual(WeatherOutlook.amount(5.2), "About 5 in.")
        XCTAssertEqual(WeatherOutlook.sitesClause(over: 1, of: 18), "1 of your 18 sites is over its trigger")
        XCTAssertEqual(WeatherOutlook.sitesClause(over: 0, of: 4), "none of your 4 sites reach their trigger yet")
        XCTAssertEqual(WeatherOutlook.sitesClause(over: 1, of: 1), "your site is over its trigger")
        XCTAssertEqual(WeatherOutlook.iceName("Sleet Likely"), "Sleet")
        XCTAssertEqual(WeatherOutlook.iceName("Freezing Drizzle"), "Freezing drizzle")
        XCTAssertEqual(WeatherOutlook.iceName("Wintry Mix"), "An icy mix")
        XCTAssertEqual(WeatherOutlook.periodName("Tuesday Night"), "Tuesday night")
        XCTAssertEqual(WeatherOutlook.periodName("This Afternoon"), "this afternoon")

        let w = WeatherOutlook.Words(now: evening, calendar: chicago)
        XCTAssertEqual(w.clock(date("2026-12-08T04:00:00-06:00")), "4 AM")
        XCTAssertEqual(w.clock(date("2026-12-08T16:30:00-06:00")), "4:30 PM")
        XCTAssertEqual(w.dayPart(date("2026-12-07T22:00:00-06:00")), "tonight")
        XCTAssertEqual(w.dayPart(date("2026-12-08T03:00:00-06:00")), "overnight")
        XCTAssertEqual(w.dayPart(date("2026-12-08T09:00:00-06:00")), "tomorrow morning")
        XCTAssertEqual(w.dayPart(date("2026-12-08T14:00:00-06:00")), "tomorrow afternoon")
        XCTAssertEqual(w.dayPart(date("2026-12-09T20:00:00-06:00")), "Wednesday night")
        XCTAssertEqual(w.around(date("2026-12-07T21:00:00-06:00")), "around 9 PM")
        XCTAssertEqual(w.around(date("2026-12-08T05:00:00-06:00")), "around 5 AM")
        XCTAssertEqual(w.around(date("2026-12-08T13:00:00-06:00")), "around 1 PM tomorrow")
        XCTAssertEqual(w.around(date("2026-12-10T07:00:00-06:00")), "around 7 AM Thursday")

        let early = WeatherOutlook.Words(now: date("2026-12-07T08:00:00-06:00"), calendar: chicago)
        XCTAssertEqual(early.dayPart(date("2026-12-07T10:00:00-06:00")), "this morning")
        XCTAssertEqual(early.dayPart(date("2026-12-08T03:00:00-06:00")), "early tomorrow")
        XCTAssertEqual(early.around(date("2026-12-08T05:00:00-06:00")), "around 5 AM tomorrow")
        XCTAssertEqual(early.weekdayAndClock(date("2026-12-07T08:00:00-06:00")), "Monday 8 AM")
    }

    func testAIPromptHoldsOnlyNumbersAndCounts() {
        let r = report(now: evening, snow: overnightSnow, periods: week(from: evening, looks: [("Tonight", "Snow", 90, 22), ("Tuesday", "Mostly Cloudy", 20, 27)]))
        let s = sites([(2, 12), (6, 6)])
        let o = WeatherOutlook.make(report: r, sites: s, services: snowServices, now: evening, calendar: chicago)
        let prompt = WeatherOutlook.aiPrompt(report: r, outlook: o, services: snowServices, now: evening, calendar: chicago)
        XCTAssertTrue(prompt.contains("Snow in the next 24 hours: 4.0 in. Next 48 hours: 4.0 in."), prompt)
        XCTAssertTrue(prompt.contains("Sites: 18. Over their trigger with 24-hour snow: 12. With 48-hour snow: 12."), prompt)
        XCTAssertTrue(prompt.contains("Snow reaches the lowest trigger around 4 AM."), prompt)
        XCTAssertTrue(prompt.contains("Now: Monday 6 PM."), prompt)
        XCTAssertTrue(prompt.contains("Services: salting, snowPlowing."), prompt)
        XCTAssertTrue(prompt.contains("Days: Tonight low 22F Snow 90%; Tuesday high 27F Mostly Cloudy 20%."), prompt)
        XCTAssertTrue(prompt.contains("Rule-based draft: \(o.text)"))
        XCTAssertFalse(prompt.contains("Lake St"))                    // no addresses
        XCTAssertFalse(prompt.contains("44.9"))                       // no yard location
        XCTAssertFalse(prompt.contains(s[0].customerID.uuidString))

        let key = WeatherOutlook.aiCacheKey(report: r, outlook: o)
        var later = r
        later.fetchedAt = r.fetchedAt.addingTimeInterval(900)
        XCTAssertNotEqual(key, WeatherOutlook.aiCacheKey(report: later, outlook: o))
        let fewer = WeatherOutlook.make(report: r, sites: Array(s.prefix(10)), services: snowServices, now: evening, calendar: chicago)
        XCTAssertNotEqual(key, WeatherOutlook.aiCacheKey(report: r, outlook: fewer))
        XCTAssertEqual(key, WeatherOutlook.aiCacheKey(report: r, outlook: o))
    }

    func testCleaningTheAssistantsReply() {
        XCTAssertEqual(WeatherOutlook.cleanAIReply("  \"About 4 in. overnight. Start around 4 AM.\"\n"), "About 4 in. overnight. Start around 4 AM.")
        XCTAssertEqual(WeatherOutlook.cleanAIReply("Outlook: Plow at 4 AM,\nthen salt."), "Plow at 4 AM, then salt.")
        XCTAssertNil(WeatherOutlook.cleanAIReply(""))
        XCTAssertNil(WeatherOutlook.cleanAIReply("OK"))
        XCTAssertNil(WeatherOutlook.cleanAIReply(String(repeating: "Snow tonight. ", count: 40)))
        XCTAssertNil(WeatherOutlook.cleanAIReply("Sorry, I can't help with weather forecasts."))
        XCTAssertNil(WeatherOutlook.cleanAIReply("# Outlook\nSee https://weather.gov for details"))
    }
}
