import Foundation

/// Hand-off to Apple Maps or Google Maps for turn-by-turn. Our app decides the order; the maps app navigates.
public enum NavigationLinks {
    /// One leg in Apple Maps (the driver's "next stop"). Apple Maps links reliably take one destination.
    public static func appleMaps(to destination: Coordinate, from origin: Coordinate? = nil) -> URL? {
        var c = URLComponents(string: "https://maps.apple.com/")
        var items: [URLQueryItem] = []
        if let o = origin { items.append(URLQueryItem(name: "saddr", value: "\(o.latitude),\(o.longitude)")) }
        items.append(URLQueryItem(name: "daddr", value: "\(destination.latitude),\(destination.longitude)"))
        items.append(URLQueryItem(name: "dirflg", value: "d"))
        c?.queryItems = items
        return c?.url
    }

    /// Whole route in Google Maps. A link holds a limited number of waypoints (about 9), so long routes become
    /// several links, each starting where the last ended.
    public static func googleMaps(stops: [Coordinate], origin: Coordinate? = nil, maxWaypoints: Int = 9) -> [URL] {
        guard !stops.isEmpty else { return [] }
        let perLink = max(maxWaypoints, 0) + 1   // waypoints plus the destination
        var urls: [URL] = []
        var start = origin
        var index = 0
        while index < stops.count {
            let chunk = Array(stops[index..<min(index + perLink, stops.count)])
            var c = URLComponents(string: "https://www.google.com/maps/dir/")!
            var items = [URLQueryItem(name: "api", value: "1"), URLQueryItem(name: "travelmode", value: "driving")]
            if let s = start { items.append(URLQueryItem(name: "origin", value: "\(s.latitude),\(s.longitude)")) }
            let dest = chunk.last!
            items.append(URLQueryItem(name: "destination", value: "\(dest.latitude),\(dest.longitude)"))
            let waypoints = chunk.dropLast().map { "\($0.latitude),\($0.longitude)" }
            if !waypoints.isEmpty { items.append(URLQueryItem(name: "waypoints", value: waypoints.joined(separator: "|"))) }
            c.queryItems = items
            if let url = c.url { urls.append(url) }
            start = dest
            index += perLink
        }
        return urls
    }
}

/// The app that gives turn-by-turn when a crew taps Navigate. Each phone keeps its own choice (drivers have their
/// favourite). Ridgeline still decides the order of the stops; only the drive to the current stop is handed over.
public enum NavigationApp: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Turn-by-turn inside Ridgeline (Drive mode, directions from Apple Maps).
    case inApp
    case appleMaps
    case googleMaps
    case waze

    /// The one setting every Navigate button reads (`@AppStorage(NavigationApp.storageKey)` in the app).
    public static let storageKey = "navigationApp"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inApp: return "In-app (Apple Maps)"
        case .appleMaps: return "Apple Maps app"
        case .googleMaps: return "Google Maps"
        case .waze: return "Waze"
        }
    }

    /// The short name for a button: "Navigate in Waze".
    public var shortName: String {
        switch self {
        case .inApp, .appleMaps: return "Apple Maps"
        case .googleMaps: return "Google Maps"
        case .waze: return "Waze"
        }
    }

    public var detail: String {
        switch self {
        case .inApp: return "Turn-by-turn inside Ridgeline. Done and Failed are right on the map."
        case .appleMaps: return "Opens Apple Maps to the stop. Come back to Ridgeline to mark it done."
        case .googleMaps: return "Opens Google Maps to the stop (or the Google Maps website if the app is not installed)."
        case .waze: return "Opens Waze to the stop (or the Waze website if the app is not installed)."
        }
    }

    /// True when Navigate leaves Ridgeline.
    public var isExternal: Bool { self != .inApp }

    /// The URL scheme to ask about before opening the app (listed in LSApplicationQueriesSchemes). Nil when the links
    /// are web links that always open.
    public var appScheme: String? {
        switch self {
        case .googleMaps: return "comgooglemaps"
        case .waze: return "waze"
        case .inApp, .appleMaps: return nil
        }
    }

    /// An unknown or missing saved value is the in-app choice.
    public init(stored: String?) {
        self = stored.flatMap(NavigationApp.init(rawValue:)) ?? .inApp
    }
}

/// Where to drive: a map position when the stop has one, otherwise its address.
public enum NavigationTarget: Equatable, Sendable {
    case coordinate(Coordinate)
    case address(String)

    /// The position when there is one, else the address (nil when the address is empty too).
    public static func make(coordinate: Coordinate?, address: String) -> NavigationTarget? {
        if let coordinate { return .coordinate(coordinate) }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : .address(text)
    }
}

extension NavigationLinks {
    static func pair(_ c: Coordinate) -> String { "\(c.latitude),\(c.longitude)" }

    private static func url(_ base: String, _ items: [(String, String)]) -> URL? {
        var c = URLComponents(string: base)
        c?.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        return c?.url
    }

    /// Apple Maps directions by car to a position or an address. `origin` only applies with a position.
    public static func appleMaps(to target: NavigationTarget, from origin: Coordinate? = nil) -> URL? {
        switch target {
        case .coordinate(let c): return appleMaps(to: c, from: origin)
        case .address(let a): return url("https://maps.apple.com/", [("daddr", a), ("dirflg", "d")])
        }
    }

    /// The Google Maps app: `comgooglemaps://?daddr=LAT,LNG&directionsmode=driving`. Starts from where the phone is.
    public static func googleMapsApp(to target: NavigationTarget) -> URL? {
        switch target {
        case .coordinate(let c): return url("comgooglemaps://", [("daddr", pair(c)), ("directionsmode", "driving")])
        case .address(let a): return url("comgooglemaps://", [("daddr", a), ("directionsmode", "driving")])
        }
    }

    /// The Google Maps website (also opens the app when it is installed, through a universal link).
    public static func googleMapsWeb(to target: NavigationTarget) -> URL? {
        let dest: String
        switch target {
        case .coordinate(let c): dest = pair(c)
        case .address(let a): dest = a
        }
        return url("https://www.google.com/maps/dir/", [("api", "1"), ("destination", dest), ("travelmode", "driving")])
    }

    /// The Waze app: `waze://?ll=LAT,LNG&navigate=yes`, or a search for the address.
    public static func wazeApp(to target: NavigationTarget) -> URL? {
        switch target {
        case .coordinate(let c): return url("waze://", [("ll", pair(c)), ("navigate", "yes")])
        case .address(let a): return url("waze://", [("q", a), ("navigate", "yes")])
        }
    }

    /// The Waze website, for phones without Waze.
    public static func wazeWeb(to target: NavigationTarget) -> URL? {
        switch target {
        case .coordinate(let c): return url("https://waze.com/ul", [("ll", pair(c)), ("navigate", "yes")])
        case .address(let a): return url("https://waze.com/ul", [("q", a), ("navigate", "yes")])
        }
    }

    /// The links to try for `app`, best first: the app's own link, then a web link that always opens. The in-app
    /// choice hands over to Apple Maps when a screen has no map of its own (a client's page, a job).
    public static func handoff(_ app: NavigationApp, to target: NavigationTarget, from origin: Coordinate? = nil) -> [URL] {
        switch app {
        case .inApp, .appleMaps: return [appleMaps(to: target, from: origin)].compactMap { $0 }
        case .googleMaps: return [googleMapsApp(to: target), googleMapsWeb(to: target)].compactMap { $0 }
        case .waze: return [wazeApp(to: target), wazeWeb(to: target)].compactMap { $0 }
        }
    }

    /// The link to open when it is known whether the app is installed: its own link when it is, else the web link.
    public static func handoffURL(_ app: NavigationApp, to target: NavigationTarget, from origin: Coordinate? = nil,
                                  appInstalled: Bool) -> URL? {
        let links = handoff(app, to: target, from: origin)
        if app.appScheme != nil && !appInstalled { return links.last }
        return links.first
    }
}
