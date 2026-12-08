#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import RidgelineCore

/// One place for the app's look: the accent color the owner picked, a few sizes and two small building blocks.
/// Everything else uses the system's own fonts and colors, so the app looks at home on iPhone, iPad and Mac.
enum Theme {
    static func accent(_ name: String) -> Color {
        switch name {
        case "green": return .green
        case "orange": return .orange
        case "red": return .red
        case "purple": return .purple
        case "teal": return .teal
        case "gray": return .gray
        default: return .blue
        }
    }
    /// The accent for text and small labels: a lighter shade at night and a deeper one by day, so a label in the
    /// accent stays at least 4.5:1 on the page in both.
    static func accentText(_ name: String) -> Color {
        func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
        switch name {
        case "green": return Color(light: c(0.08, 0.45, 0.2), dark: c(0.435, 0.816, 0.549))
        case "orange": return Color(light: c(0.62, 0.31, 0.0), dark: c(0.949, 0.651, 0.353))
        case "red": return Color(light: c(0.75, 0.1, 0.1), dark: c(1.0, 0.45, 0.42))
        case "purple": return Color(light: c(0.45, 0.2, 0.75), dark: c(0.78, 0.6, 1.0))
        case "teal": return Color(light: c(0.0, 0.42, 0.45), dark: c(0.4, 0.82, 0.86))
        case "gray": return Color(light: c(0.33, 0.35, 0.38), dark: c(0.72, 0.74, 0.77))
        default: return Color(light: c(0.0, 0.38, 0.8), dark: c(0.302, 0.639, 1.0))
        }
    }
    static let corner: CGFloat = 14
    static let tile: CGFloat = 34
}

// MARK: - A screen that works on its own (tab) or inside another screen's navigation

private struct EmbeddedInStackKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True when a screen is opened from a hub list, which already provides the navigation bar.
    var embeddedInStack: Bool {
        get { self[EmbeddedInStackKey.self] }
        set { self[EmbeddedInStackKey.self] = newValue }
    }
}

/// Wraps a screen in its own navigation, unless it is being shown inside another screen's navigation.
struct ScreenStack<Content: View>: View {
    @Environment(\.embeddedInStack) private var embedded
    private let content: Content

    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    var body: some View {
        // Every list and form inside gets the app's page color and card-colored rows, so no screen falls back to plain black.
        Group {
            if embedded { content } else { NavigationStack { content } }
        }
        .scrollContentBackground(.hidden)
        .background(PageBackdrop())
        .onAppear { RowAppearance.apply() }
    }
}

// MARK: - Building blocks

/// A row in a hub list: a colored icon tile, a title, one line of explanation and an optional count.
struct HubRow: View {
    let icon: String
    let title: String
    let subtitle: String
    var badge: Int = 0
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Theme.tile, height: Theme.tile)
                .background(tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if badge > 0 {
                Text("\(badge)").font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Color.red, in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }
}

/// A short colored label, for example "Paid" or "Overdue".
struct StatusPill: View {
    let text: String
    var color: Color = .accentColor

    var body: some View {
        Text(text).font(.footnote.bold())
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(color.opacity(0.16), in: Capsule())
    }
}
#endif


/// Rows in lists and forms use the card color, like the cards on the rest of the app.
enum RowAppearance {
    @MainActor static func apply() {
        #if canImport(UIKit) && !os(watchOS)
        UICollectionViewListCell.appearance().backgroundColor = UIColor(Look.card)
        #endif
    }
}
