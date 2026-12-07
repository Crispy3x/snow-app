#if canImport(SwiftUI)
import SwiftUI
#if canImport(MapKit)
import MapKit
#endif

/// How the route maps look: the street map, the satellite picture, or the satellite picture with road names.
/// One choice for every route map (the planner and Drive mode), remembered across launches.
enum RouteMapStyle: String, CaseIterable, Identifiable {
    case standard, satellite, hybrid

    /// The one setting every route map reads with `@AppStorage(RouteMapStyle.storageKey)`.
    static let storageKey = "routeMapStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .satellite: return "Satellite"
        case .hybrid: return "Hybrid"
        }
    }

    var detail: String {
        switch self {
        case .standard: return "Street map"
        case .satellite: return "Satellite picture"
        case .hybrid: return "Satellite with road names"
        }
    }

    var icon: String {
        switch self {
        case .standard: return "map"
        case .satellite: return "globe.americas.fill"
        case .hybrid: return "square.3.layers.3d"
        }
    }

    #if canImport(MapKit)
    /// `traffic` shows live traffic on the street map and road names (Drive mode).
    func mapStyle(traffic: Bool = false) -> MapStyle {
        switch self {
        case .standard: return .standard(elevation: .realistic, showsTraffic: traffic)
        case .satellite: return .imagery(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic, showsTraffic: traffic)
        }
    }
    #endif
}

/// A round button that floats over a map.
struct MapFloatingButton: View {
    let icon: String
    var active = false
    var body: some View {
        Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(active ? Color.white : Color.primary)
            .frame(width: 46, height: 46)
            .background(active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.ultraThinMaterial), in: Circle())
            .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
    }
}

/// The layers button over a route map: shows the current style and offers Standard, Satellite and Hybrid.
struct MapStyleButton: View {
    @Binding var style: RouteMapStyle

    var body: some View {
        Menu {
            Picker(selection: $style) {
                ForEach(RouteMapStyle.allCases) { s in
                    Label(s.title, systemImage: s.icon).tag(s)
                }
            } label: {
                Text("Map style")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.3.layers.3d").font(.system(size: 17, weight: .semibold))
                Text(style.title).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Map style")
        .accessibilityValue(style.title)
        .accessibilityHint("Choose Standard, Satellite or Hybrid")
    }
}
#endif
