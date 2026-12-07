#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// The assistant's wording of the weather outlook, and the forecast it was written for (`WeatherOutlook.aiCacheKey`).
public struct AIWeatherText: Equatable, Sendable {
    public let key: String
    public let text: String
}

extension AppModel {
    // MARK: the Weather screen

    /// Where the forecast comes from. The National Weather Service today; another `WeatherProvider` can replace it.
    var weatherProvider: WeatherProvider { NWSClient(userAgent: weatherUserAgent) }

    /// The last forecast is kept next to the data file, so the screen shows it at once. Never in screenshot or preview runs.
    private var weatherCacheURL: URL? {
        guard let store else { return nil }
        return store.url.deletingLastPathComponent().appendingPathComponent("weather.json")
    }

    /// The plan worked out on the device from the forecast and the sites' snow triggers.
    public func weatherOutlook(now: Date = Date()) -> WeatherOutlook? {
        guard let report = weatherReport else { return nil }
        return WeatherOutlook.make(report: report, sites: data.sites, services: Set(data.profile.services), now: now)
    }

    /// The assistant's wording, only when it was written for the forecast and sites on screen now.
    public func aiOutlookText(for outlook: WeatherOutlook) -> String? {
        guard let report = weatherReport, let ai = aiWeatherOutlook,
              ai.key == WeatherOutlook.aiCacheKey(report: report, outlook: outlook) else { return nil }
        return ai.text
    }

    /// Shows the saved forecast, then asks the weather service again if it is more than 15 minutes old.
    /// `wordWithAI` false skips asking the assistant to reword the outlook (the assistant itself is asking).
    public func loadWeatherIfNeeded(wordWithAI: Bool = true) async {
        loadCachedWeather()
        guard let depot = data.depot else { return }
        if weatherReportPlace != WeatherCache.placeKey(for: depot) {
            // The yard moved since this forecast was made.
            weatherReport = nil
            aiWeatherOutlook = nil
        }
        if let report = weatherReport, report.isFresh(now: Date()) {
            if wordWithAI { await refreshAIOutlook() }
            return
        }
        await refreshWeatherReport(wordWithAI: wordWithAI)
    }

    /// Asks the weather service for the yard's forecast. Only the yard, rounded to about 1 km, is sent; never a client address.
    public func refreshWeatherReport(wordWithAI: Bool = true) async {
        guard let depot = data.depot, !weatherLoading else { return }
        weatherLoading = true
        let place = WeatherCache.placeKey(for: depot)
        do {
            let report = try await weatherProvider.report(near: depot, now: Date())
            if data.depot.map(WeatherCache.placeKey(for:)) == place {      // the yard did not move while this loaded
                weatherReport = report
                weatherReportPlace = place
                weatherError = nil
                useForRestOfApp(report)
                saveWeatherCache()
            }
        } catch {
            weatherError = Self.weatherProblem(error)
        }
        weatherLoading = false
        if wordWithAI { await refreshAIOutlook() }
    }

    /// Home's weather line, the Storm planner and client pages use the same forecast.
    private func useForRestOfApp(_ report: WeatherReport) {
        forecast = report.summary(now: Date(), hours: 24)
        winterAlerts = report.alerts.filter(\.isWinter).map(\.winterAlert)
        weatherStatus = "Forecast updated for the next 24 hours."
    }

    private func loadCachedWeather() {
        guard !weatherCacheLoaded else { return }
        weatherCacheLoaded = true
        guard weatherReport == nil, let url = weatherCacheURL, let depot = data.depot,
              let cache = WeatherCache.load(from: url), cache.placeKey == WeatherCache.placeKey(for: depot) else { return }
        weatherReport = cache.report
        weatherReportPlace = cache.placeKey
        if let key = cache.aiKey, let text = cache.aiText { aiWeatherOutlook = AIWeatherText(key: key, text: text) }
        // A forecast from the last few hours is still a fair guess for Home until the new one arrives.
        if forecast == nil, Date().timeIntervalSince(cache.report.fetchedAt) < 3 * 3600 { useForRestOfApp(cache.report) }
    }

    private func saveWeatherCache() {
        guard let url = weatherCacheURL, let report = weatherReport, let place = weatherReportPlace else { return }
        try? WeatherCache(report: report, placeKey: place, aiKey: aiWeatherOutlook?.key, aiText: aiWeatherOutlook?.text).save(to: url)
    }

    /// Forgets the forecast and deletes the saved copy (Delete my account and data).
    func clearWeather() {
        weatherReport = nil
        weatherReportPlace = nil
        weatherError = nil
        aiWeatherOutlook = nil
        aiWeatherFailedKey = nil
        if let url = weatherCacheURL { try? FileManager.default.removeItem(at: url) }
    }

    /// When the assistant is switched on, it rewords the outlook from the forecast numbers and site counts only (no
    /// client names or addresses, no yard location). Once per forecast update. Any problem leaves the rule-based outlook.
    func refreshAIOutlook() async {
        guard ScreenshotMode.shot == nil, data.assistantConsented, !aiWeatherBusy,
              let report = weatherReport, let outlook = weatherOutlook() else { return }
        let key = WeatherOutlook.aiCacheKey(report: report, outlook: outlook)
        guard aiWeatherOutlook?.key != key, aiWeatherFailedKey != key, let transport = assistantTransport() else { return }
        aiWeatherBusy = true
        defer { aiWeatherBusy = false }
        let prompt = WeatherOutlook.aiPrompt(report: report, outlook: outlook, services: Set(data.profile.services), now: Date())
        guard let reply = try? await transport.send(messages: [.user(prompt)], tools: [], context: ""),
              let text = WeatherOutlook.cleanAIReply(reply.text) else {
            aiWeatherFailedKey = key
            return
        }
        guard weatherReport == report else { return }        // a newer forecast arrived while waiting
        aiWeatherOutlook = AIWeatherText(key: key, text: text)
        saveWeatherCache()
    }

    static func weatherProblem(_ error: Error) -> String {
        if let w = error as? WeatherError, w == .outsideCoverage {
            return "The National Weather Service covers the United States only, and your yard location is outside it."
        }
        if let code = (error as? URLError)?.code {
            switch code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "This device is offline. Connect to the internet and try again."
            case .timedOut:
                return "The weather service took too long to answer. Try again in a minute."
            default: break
            }
        }
        return "The weather service is not answering right now. Try again in a minute."
    }

    // MARK: debug screenshots

    /// A winter storm day with an alert and about 5 in. of snow, for the `weather` screenshot.
    func useSampleWeather(now: Date = Date()) {
        let report = WeatherReport.sampleWinterStorm(now: now)
        weatherReport = report
        weatherReportPlace = data.depot.map(WeatherCache.placeKey(for:))
        weatherCacheLoaded = true
        useForRestOfApp(report)
    }
}
#endif
