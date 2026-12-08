#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// One weather fetcher for the whole app: it keeps a small cache and spaces requests (VerifiedWeather.swift).
let ridgelineVerifiedWeatherFetcher = VerifiedWeatherFetcher()

@MainActor private enum VerifiedWeatherRun {
    static var running = false
}

extension AppModel {
    /// Looks up the verified weather for visits that do not have it yet (newest first, a dozen at a time) and for storms
    /// finished at least 30 minutes ago. Runs after a visit is saved, after each team sync and every few minutes while the
    /// app is open, so a visit saved with no signal gets its weather once the phone is back online (within 7 days).
    /// Only the property's location rounded to about 1 km is sent to the National Weather Service.
    func stampVerifiedWeather() async {
        guard ScreenshotMode.shot == nil, !VerifiedWeatherRun.running else { return }
        VerifiedWeatherRun.running = true
        defer { VerifiedWeatherRun.running = false }
        var changed = false
        visits: for task in data.pendingVisitWeather(now: Date(), limit: 12) {
            switch task {
            case .notAvailable(let id, let reason, let forTime):
                changed = data.stampVisitWeather(visitID: id, weather: .notAvailable(reason, forTime: forTime, retrievedAt: Date())) || changed
            case .fetch(let request):
                switch await ridgelineVerifiedWeatherFetcher.visitWeather(request, userAgent: weatherUserAgent, now: Date()) {
                case .stamp(let weather):
                    changed = data.stampVisitWeather(visitID: request.visitID, weather: weather) || changed
                case .retryLater(let why):
                    // No signal or the hourly limit: stop for now, the next run picks up from here.
                    if why.hasPrefix("No connection") || why.hasPrefix("Too many") { break visits }
                }
            }
        }
        // Storms are synced records: only a phone that may edit storms saves their weather, so phones do not race.
        if data.can(.editJobs) {
            for task in data.pendingStormWeather(now: Date()) {
                switch task {
                case .notAvailable(let id, let reason, let from, let to):
                    changed = data.stampStormWeather(runID: id, weather: StormVerifiedWeather(retrievedAt: Date(), from: from, to: to, notAvailableReason: reason)) || changed
                case .fetch(let request):
                    if case .stamp(let weather) = await ridgelineVerifiedWeatherFetcher.stormWeather(request, userAgent: weatherUserAgent, now: Date()) {
                        changed = data.stampStormWeather(runID: request.runID, weather: weather) || changed
                    }
                }
            }
        }
        if changed {
            save()
            publishRecentVisitHistory()       // AppModel+CustomerNotices.swift: the weather reaches the client page and the report
        }
    }

    /// After a visit is saved: give the phone a moment, then look the weather up (it waits if offline).
    func stampVerifiedWeatherSoon() {
        guard ScreenshotMode.shot == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await stampVerifiedWeather()
        }
    }
}
#endif
