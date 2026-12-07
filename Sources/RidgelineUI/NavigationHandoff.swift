#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#endif

/// Every Navigate button in the app goes through here, so it opens the app this phone's driver picked (Settings in the
/// route planner and Drive mode: In-app, Apple Maps, Google Maps or Waze). Links are built in RidgelineCore
/// (NavigationLinks.swift). Google Maps and Waze open their own app when it is installed, else their website.
enum NavigationHandoff {
    /// The choice saved on this phone.
    static var choice: NavigationApp { NavigationApp(stored: UserDefaults.standard.string(forKey: NavigationApp.storageKey)) }

    /// Whether the app for `app` is on the phone (always true for Apple Maps). Needs the scheme in
    /// LSApplicationQueriesSchemes (project.yml).
    @MainActor static func isInstalled(_ app: NavigationApp) -> Bool {
        guard let scheme = app.appScheme else { return true }
        #if canImport(UIKit) && os(iOS)
        guard let url = URL(string: "\(scheme)://") else { return false }
        return UIApplication.shared.canOpenURL(url)
        #else
        return false
        #endif
    }

    /// The link for a stop: to its map position when it has one, otherwise to its address.
    @MainActor static func url(_ app: NavigationApp = choice, coordinate: Coordinate?, address: String = "",
                               from origin: Coordinate? = nil) -> URL? {
        guard let target = NavigationTarget.make(coordinate: coordinate, address: address) else { return nil }
        return NavigationLinks.handoffURL(app, to: target, from: origin, appInstalled: isInstalled(app))
    }

    /// "Navigate in Waze", or "Navigate" for the in-app choice.
    static func buttonTitle(_ app: NavigationApp = choice) -> String {
        app.isExternal ? "Navigate in \(app.shortName)" : "Navigate"
    }
}

/// The "Navigate with" choice as a menu: In-app (Apple Maps), Apple Maps app, Google Maps, Waze.
struct NavigationAppMenu<Label: View>: View {
    @AppStorage(NavigationApp.storageKey) private var app: NavigationApp = .inApp
    let label: (NavigationApp) -> Label

    init(@ViewBuilder label: @escaping (NavigationApp) -> Label) {
        self.label = label
    }

    var body: some View {
        Menu {
            Picker(selection: $app) {
                ForEach(NavigationApp.allCases) { a in
                    Text(a.title).tag(a)
                }
            } label: {
                Text("Navigate with")
            }
            .pickerStyle(.inline)
        } label: {
            label(app)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Navigate with")
        .accessibilityValue(app.title)
    }
}

extension NavigationApp {
    /// An SF Symbol for the choice.
    var icon: String {
        switch self {
        case .inApp: return "location.north.line.fill"
        case .appleMaps: return "map.fill"
        case .googleMaps: return "arrow.triangle.turn.up.right.diamond.fill"
        case .waze: return "car.fill"
        }
    }
}
#endif
