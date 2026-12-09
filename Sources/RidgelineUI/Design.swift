#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The app's dark, rounded look: soft cards on a near-black page, blue accents, capsule buttons.
/// Each color has a light and a dark version, so the app also looks right when someone chooses the light appearance.
extension Color {
    init(light: Color, dark: Color) {
        #if canImport(UIKit)
        self.init(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
        #elseif canImport(AppKit)
        self.init(NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(dark) : NSColor(light) })
        #else
        self = dark
        #endif
    }
}

enum Look {
    /// Near-black (#111316) at night, a soft grey by day.
    static let page = Color(light: Color(red: 0.93, green: 0.94, blue: 0.965), dark: Color(red: 0.067, green: 0.075, blue: 0.086))
    /// Cards and rows (#1E2126).
    /// In light mode a faintly cool card (not pure white) with a soft shadow (`cardShadow`), so it reads as the same brand.
    static let card = Color(light: Color(red: 0.98, green: 0.984, blue: 0.996), dark: Color(red: 0.118, green: 0.129, blue: 0.149))
    /// The soft shadow under cards in light mode; none at night, where the card color does the work.
    static let cardShadow = Color(light: Color(red: 0.1, green: 0.16, blue: 0.3).opacity(0.10), dark: .clear)
    /// Secondary buttons and quiet fills (#26292F).
    static let pill = Color(light: Color(red: 0.89, green: 0.9, blue: 0.93), dark: Color(red: 0.149, green: 0.161, blue: 0.184))
    static let stroke = Color(light: Color.black.opacity(0.08), dark: Color.white.opacity(0.07))
    static let sparkle = Color(red: 0.49, green: 0.23, blue: 0.93)
    static let cardCorner: CGFloat = 22
    /// Space kept free at the bottom so content is never hidden behind the floating tab bar.
    static let tabBarClearance: CGFloat = 104

    // The paywall's look, shared by every screen.

    /// Storm and urgent (#F28C26): the storm glow, the Live tag, a crew running behind.
    static let storm = Color(red: 0.949, green: 0.549, blue: 0.149)
    /// Storm-colored text: light orange at night, a deep orange by day, both at least 4.5:1 on the page.
    static let stormText = Color(light: Color(red: 0.62, green: 0.31, blue: 0.0), dark: Color(red: 0.949, green: 0.651, blue: 0.353))
    /// Good status (synced, on the clock, ahead), at least 4.5:1 on the page and on cards.
    static let good = Color(light: Color(red: 0.08, green: 0.45, blue: 0.2), dark: Color(red: 0.435, green: 0.816, blue: 0.549))
    /// Red for overdue, errors and destructive text: 4.5:1 on the page and on cards in both modes.
    static let bad = Color(light: Color(red: 0.75, green: 0.1, blue: 0.1), dark: Color(red: 1.0, green: 0.45, blue: 0.42))
    /// Section headings above cards ("This visit", "Crews").
    static let sectionText = Color(light: Color(red: 0.22, green: 0.24, blue: 0.28), dark: Color(red: 0.78, green: 0.8, blue: 0.82))
    /// The neutral status chip under a hero headline.
    static let chipText = Color(light: Color(red: 0.25, green: 0.27, blue: 0.3), dark: Color(red: 0.78, green: 0.8, blue: 0.82))
    static let chipFill = Color(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.08))
    /// How far the accent glow reaches down the page.
    static let glowHeight: CGFloat = 360
    /// The pinned primary button: 58 pt, 64 pt in Drive mode.
    static let primaryHeight: CGFloat = 58
    static let drivePrimaryHeight: CGFloat = 64
    static let secondaryHeight: CGFloat = 50
    /// Round back, close and action buttons.
    static let roundButton: CGFloat = 44
}

/// A rounded card on the page.
struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.card, in: RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous).stroke(Look.stroke, lineWidth: 1))
            .shadow(color: Look.cardShadow, radius: 10, x: 0, y: 4)
    }
}

/// A capsule button with an icon, like Menu and Notifications at the top of the screen.
struct PillButton: View {
    let title: String
    let icon: String
    var badge: Int = 0
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium))
                Text(title).font(.title3.weight(.medium))
                if badge > 0 {
                    Text("\(badge)").font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.red, in: Capsule())
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Look.pill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) new" : title)
    }
}

/// A tinted tip bar: an icon, a line of text and either a chevron or a close button.
struct BannerRow: View {
    let icon: String
    let title: String
    var onClose: (() -> Void)?
    let action: () -> Void
    @Environment(AppModel.self) private var model
    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        HStack(spacing: 12) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(tint)
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    if onClose == nil { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
                }
            }
            .buttonStyle(.plain)
            if let onClose {
                Button(action: onClose) { Image(systemName: "xmark").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(tint.opacity(0.35), lineWidth: 1))
    }
}

/// A round icon tile used in the menu and in lists.
struct IconTile: View {
    let icon: String
    var tint: Color = .accentColor
    var size: CGFloat = 52
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
    }
}

/// The big title on Jobs, Clients and the menu pages, drawn as the paywall's hero: one bold centred headline and the
/// short count in a rounded chip under it. `icon` is kept for callers; the hero has no tile.
struct ScreenHeader: View {
    let icon: String
    let title: String
    let trailing: String
    var body: some View {
        HeroHeader(title: title, chip: trailing.isEmpty ? nil : trailing)
            .padding(.bottom, 4)
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Look.card, in: Capsule())
        .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
    }
}

/// The empty state: a large icon, a heading and one line of help.
struct EmptyCard: View {
    let icon: String
    let title: String
    let message: String
    var body: some View {
        Card {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 44)).foregroundStyle(.secondary)
                Text(title).font(.title3.bold())
                Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 24)
        }
    }
}

/// The wide accent button at the bottom of Jobs and Clients.
struct PrimaryBar: View {
    let title: String
    let action: () -> Void
    var body: some View { PrimaryActionButton(title: title, action: action) }
}

extension JobStatus {
    var color: Color {
        switch self {
        case .scheduled: return .blue
        case .inProgress: return .orange
        case .done: return .green
        case .cancelled: return .gray
        }
    }
    /// The status tag's tone, in theme colors.
    var tone: ChipTone {
        switch self {
        case .scheduled: return .accent
        case .inProgress: return .storm
        case .done: return .good
        case .cancelled: return .neutral
        }
    }
}

extension DateFormatter {
    static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.dateFormat = format; return f
    }
}

// MARK: - The newer look: circle buttons, pill fields, step-by-step sheets

extension Look {
    static let field = Color(light: .white, dark: Color(red: 0.149, green: 0.161, blue: 0.184))
    static let fieldStroke = Color(light: Color.black.opacity(0.12), dark: Color.white.opacity(0.14))
    /// Kept for sheets that still paint a flat color: the same page color, so they meet the glow without a seam.
    static let sheet = page
}

/// A round button with one icon: back, close, next. Same as `RoundIconButton`.
struct CircleButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    var body: some View { RoundIconButton(icon: icon, label: label, action: action) }
}

/// The top bar of a screen that is opened on its own: a round back button and a centred title, clear over the glow.
struct ScreenTopBar: View {
    let title: String
    let onBack: () -> Void
    var body: some View {
        HStack {
            RoundIconButton(icon: "chevron.left", label: "Back", action: onBack)
            Spacer()
            Text(title).font(.headline).foregroundStyle(Look.sectionText).lineLimit(1)
            Spacer()
            Color.clear.frame(width: Look.roundButton, height: Look.roundButton)
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 8)
    }
}

/// For a screen pushed inside a navigation stack: hides the system back button and shows the round one instead.
struct CircleBackModifier: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    var action: (() -> Void)?
    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            #if os(iOS)
            .toolbarBackground(.hidden, for: .navigationBar)   // the page's glow shows through, no grey band on top
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CircleButton(icon: "chevron.left", label: "Back") { if let action { action() } else { dismiss() } }
                }
            }
    }
}

extension View {
    func circleBack(_ action: (() -> Void)? = nil) -> some View { modifier(CircleBackModifier(action: action)) }

    /// The page behind a list or form, with the accent glow at the top, so the standard controls sit on the same
    /// background as everything else.
    func pageBackground() -> some View {
        scrollContentBackground(.hidden).background(PageBackdrop())
    }

    @ViewBuilder func hideNavBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }
}

/// A labelled text field with a rounded, pill-shaped box.
struct PillField: View {
    enum Kind { case text, phone, email, number }
    let label: String
    var optional = false
    var required = false
    let placeholder: String
    @Binding var text: String
    var kind: Kind = .text

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(label).font(.title3.weight(.medium))
                if optional { Text("(optional)").font(.title3).foregroundStyle(.secondary) }
                if required { Text("*").font(.title3) }
            }
            TextField(placeholder, text: $text)
                .font(.title3)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(kind == .phone ? .phonePad : (kind == .email ? .emailAddress : (kind == .number ? .decimalPad : .default)))
                .textInputAutocapitalization(kind == .text ? .words : .never)
                #endif
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(Look.field, in: Capsule())
                .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
        }
    }
}

/// A labelled multi-line box for notes.
struct PillNotes: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) { Text(label).font(.title3.weight(.medium)); Text("(optional)").font(.title3).foregroundStyle(.secondary) }
            TextField(placeholder, text: $text, axis: .vertical).font(.title3).lineLimit(3...6)
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(Look.field, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Look.fieldStroke, lineWidth: 1))
        }
    }
}

/// A labelled drop-down in a pill.
struct PillMenu<T: Hashable>: View {
    let label: String
    var required = false
    let options: [(T, String)]
    @Binding var selection: T

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) { Text(label).font(.title3.weight(.medium)); if required { Text("*").font(.title3) } }
            Menu {
                ForEach(Array(options.enumerated()), id: \.offset) { _, o in Button(o.1) { selection = o.0 } }
            } label: {
                HStack {
                    Text(options.first { $0.0 == selection }?.1 ?? "Choose").font(.title3).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.down").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(Look.field, in: Capsule())
                .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }
}

/// A number with minus and plus buttons, in a pill.
struct PillStepper: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var format: (Double) -> String = { String(format: "%g", $0) }

    var body: some View {
        HStack {
            Text(label).font(.title3)
            Spacer()
            Button { value = max(range.lowerBound, value - step) } label: { Image(systemName: "minus.circle.fill").font(.title2) }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Less")
            Text(format(value)).font(.title3.weight(.semibold)).monospacedDigit().frame(minWidth: 56)
            Button { value = min(range.upperBound, value + step) } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("More")
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(Look.field, in: Capsule())
        .overlay(Capsule().stroke(Look.fieldStroke, lineWidth: 1))
    }
}

/// Two or more choices side by side, one selected, in pills.
struct PillChoice<T: Hashable>: View {
    let options: [(value: T, title: String, icon: String?)]
    @Binding var selection: T
    @Environment(AppModel.self) private var model

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        // Four or more choices (Week, Month, Season, Year, All) get a smaller label, so every pill keeps the same size
        // text instead of the longest word shrinking on its own.
        let compact = options.count > 3
        HStack(spacing: compact ? 8 : 12) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let on = o.value == selection
                Button { selection = o.value } label: {
                    HStack(spacing: 8) {
                        if let icon = o.icon { Image(systemName: icon) }
                        Text(o.title).font(compact ? .callout.weight(.semibold) : .title3.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .foregroundStyle(on ? Theme.accentText(model.data.profile.accentColor) : Color.primary)
                    .padding(.horizontal, compact ? 4 : 10)
                    .frame(maxWidth: .infinity, minHeight: Look.roundButton).padding(.vertical, compact ? 4 : 6)
                    .background(on ? tint.opacity(0.16) : Look.pill, in: Capsule())
                    .overlay(Capsule().stroke(on ? tint : Look.fieldStroke, lineWidth: on ? 2 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// The heading above a card ("This visit", "Crews"), like "How billing works" on the paywall. It stays in a text
/// color, not the accent: on iPhone colored text reads as something to tap.
struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.title3.bold()).foregroundStyle(Look.sectionText).accessibilityAddTraits(.isHeader)
    }
}

/// A small grey capital label, like STATUS or HOURS.
struct CapsLabel: View {
    let text: String
    var body: some View { Text(text.uppercased()).font(.subheadline.weight(.semibold)).tracking(1.2).foregroundStyle(.secondary) }
}

/// A sheet that walks through a few steps: close or back on the left, next or finish on the right, and a progress bar.
struct WizardScaffold<Content: View>: View {
    let title: String
    let steps: [String]
    @Binding var step: Int
    var canAdvance = true
    let onClose: () -> Void
    let onFinish: () -> Void
    @ViewBuilder var content: Content
    @Environment(AppModel.self) private var model

    private var last: Bool { step >= steps.count - 1 }

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        VStack(spacing: 14) {
            HStack {
                CircleButton(icon: step == 0 ? "xmark" : "chevron.left", label: step == 0 ? "Close" : "Back") { if step == 0 { onClose() } else { step -= 1 } }
                Spacer()
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                CircleButton(icon: last ? "checkmark" : "arrow.right", label: last ? "Save" : "Next") { if last { onFinish() } else { step += 1 } }
                    .disabled(!canAdvance).opacity(canAdvance ? 1 : 0.35)
            }
            if steps.count > 1 {
                HStack {
                    Text("Step \(step + 1) of \(steps.count)").font(.title3).foregroundStyle(.secondary)
                    Spacer()
                    Text(steps[min(step, steps.count - 1)]).font(.title3.weight(.medium))
                }
                HStack(spacing: 8) {
                    ForEach(0..<steps.count, id: \.self) { i in Capsule().fill(i <= step ? tint : Look.pill).frame(height: 5) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) { content }
                    .padding(.top, 8).padding(.bottom, 30)
            }
            .defaultScrollAnchor(ScreenshotMode.anchor)   // nil in normal use
        }
        .padding(.horizontal, 18).padding(.top, 16)
        .background(PageBackdrop())
    }
}

// MARK: - Page kit: every screen is built from these, so the whole app looks and acts the same

/// A full page in the app's style: an optional big title, then cards, on the page color, clear of the floating tab bar.
struct AppPage<Content: View>: View {
    var title: String?
    var icon: String?
    var trailing: String = ""
    var clearTabBar = true
    /// False when the screen around it already draws the page and its glow (the storm board), so there is one glow.
    var drawsBackdrop = true
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let title, let icon { ScreenHeader(icon: icon, title: title, trailing: trailing).padding(.top, 10) }
                content
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, clearTabBar ? Look.tabBarClearance : 24)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)   // nil in normal use; debug screenshots can start part-way down a page
        .scrollDismissesKeyboard(.interactively)
        .background { if drawsBackdrop { PageBackdrop() } }
    }
}

/// A titled card that holds rows, fields or buttons. Put `RowDivider()` between rows.
struct CardGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { SectionLabel(text: title).padding(.leading, 4) }
            Card { VStack(alignment: .leading, spacing: 14) { content } }
            if let footer { Text(footer).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6) }
        }
    }
}

struct RowDivider: View {
    var body: some View { Divider().overlay(Look.stroke) }
}

/// A tappable row inside a card or on its own: colored icon tile, title, optional detail line and a chevron.
/// Use inside a NavigationLink or Button label.
struct CardLinkRow: View {
    let icon: String
    var tint: Color = .accentColor
    let title: String
    var detail: String?
    var badge: Int = 0
    var body: some View {
        HStack(spacing: 14) {
            IconTile(icon: icon, tint: tint, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                if let detail, !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            if badge > 0 {
                Text("\(badge)").font(.footnote.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2).background(Color.red, in: Capsule())
            }
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
    }
}

/// A label with a value on the right, for facts inside a card.
struct FactRow: View {
    let label: String
    let value: String
    var valueColor: Color = .primary
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.semibold).foregroundStyle(valueColor).multilineTextAlignment(.trailing)
        }
    }
}

/// The main action: a full-width accent pill, 58 pt tall like the paywall's Continue (64 pt in Drive mode).
struct PrimaryActionButton: View {
    let title: String
    var icon: String?
    var destructive = false
    var height: CGFloat = Look.primaryHeight
    /// Shows a spinner in place of the title.
    var busy = false
    var tint: Color?
    let action: () -> Void
    @Environment(AppModel.self) private var model
    var body: some View {
        Button(action: action) {
            ZStack {
                if busy {
                    ProgressView().tint(.white)
                } else {
                    HStack(spacing: 10) {
                        if let icon { Image(systemName: icon).fontWeight(.bold) }
                        Text(title).font(.title3.bold()).multilineTextAlignment(.center)
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(destructive ? Color.red : (tint ?? Theme.accent(model.data.profile.accentColor)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A quieter button: a dark filled pill, 50 pt tall.
struct SecondaryActionButton: View {
    let title: String
    var icon: String?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon) }
                Text(title).font(.headline).multilineTextAlignment(.center)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: Look.secondaryHeight)
            .background(Look.pill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A small pill for actions inside a card or a row (Save, Edit, Cancel, Start): accent when prominent, dark otherwise.
/// 44 pt tall, so it stays glove-friendly.
struct CompactPillButton: View {
    let title: String
    var icon: String?
    var prominent = false
    let action: () -> Void
    @Environment(AppModel.self) private var model
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.subheadline.weight(.bold)) }
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 16).frame(minHeight: Look.roundButton)
            .background(prominent ? AnyShapeStyle(Theme.accent(model.data.profile.accentColor)) : AnyShapeStyle(Look.pill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - The paywall's look, shared: glow, hero, chips, check rows, selectable cards, timeline, pinned bar

/// Which glow sits at the top of the page: the accent (normal), orange (a storm in progress) or none.
enum PageGlow: Sendable { case accent, storm, none }

private struct PageGlowKey: EnvironmentKey { static let defaultValue: PageGlow = .accent }

extension EnvironmentValues {
    /// The glow pages draw behind their top. Storm screens set `.storm`.
    var pageGlow: PageGlow {
        get { self[PageGlowKey.self] }
        set { self[PageGlowKey.self] = newValue }
    }
}

/// The page color with a soft glow at the top, like the paywall: the accent (#0E2A4D into the page over about
/// 360 pt with the default blue) or orange for a storm in progress (#3A2410). The glow is lined up with the top of the
/// screen, not of the view, so a page under the Home top bar or a list inside a sheet continues it without a seam.
struct PageBackdrop: View {
    /// Nil follows `\.pageGlow`.
    var glow: PageGlow?
    @Environment(\.pageGlow) private var environmentGlow
    @Environment(\.colorScheme) private var scheme
    @Environment(AppModel.self) private var model

    var body: some View {
        let g = glow ?? environmentGlow
        let color = g == .storm ? Look.storm : Theme.accent(model.data.profile.accentColor)
        // Light mode gets a deeper wash than before, so it reads as the same brand as the dark look.
        let strength: Double = scheme == .dark ? (g == .storm ? 0.22 : 0.26) : (g == .storm ? 0.24 : 0.22)
        // Read during layout (no state), so the glow is lined up with the screen's top on the first frame.
        GeometryReader { proxy in
            let top = max(0, proxy.frame(in: .global).minY)
            ZStack(alignment: .top) {
                Look.page
                if g != .none && top < Look.glowHeight {
                    LinearGradient(colors: [color.opacity(strength), color.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Look.glowHeight)
                        .offset(y: -top)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Puts the glowing page behind this view (a sheet, a full-screen cover, a screen of its own).
    func pageBackdrop(_ glow: PageGlow? = nil) -> some View { background(PageBackdrop(glow: glow)) }

    /// A primary button (and optional lines) pinned to the bottom of the screen over a fade of the page color, like
    /// the paywall's price and Continue. `clearTabBar` lifts it above the floating tab bar.
    func pinnedBottomBar<Bar: View>(isPresented: Bool = true, clearTabBar: Bool = false, @ViewBuilder _ bar: () -> Bar) -> some View {
        // A little extra room under the last card, so it scrolls fully clear of the bar's fade, not just to its edge.
        contentMargins(.bottom, isPresented ? 24 : 0, for: .scrollContent)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isPresented { PinnedBottomBar(clearTabBar: clearTabBar) { bar() } }
            }
    }
}

/// The bottom bar itself. Prefer `.pinnedBottomBar { }`.
struct PinnedBottomBar<Content: View>: View {
    var clearTabBar = false
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: spacing) { content }
            .padding(.horizontal, 20).padding(.top, 12)
            .padding(.bottom, clearTabBar ? Look.tabBarClearance - 22 : 6)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .background {
                Look.page
                    .overlay(alignment: .top) {
                        LinearGradient(colors: [Look.page.opacity(0), Look.page], startPoint: .top, endPoint: .bottom)
                            .frame(height: 22).offset(y: -22).allowsHitTesting(false)
                    }
                    .ignoresSafeArea(edges: .bottom)
            }
    }
}

/// A round 44 pt button on a material circle: back, close, notifications, share.
struct RoundIconButton: View {
    let icon: String
    let label: String
    var badge: Int = 0
    var size: CGFloat = Look.roundButton
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary)
                .frame(width: size, height: size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Look.stroke, lineWidth: 1))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                            .background(Color.red, in: Capsule())
                            .offset(x: 4, y: -4)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(label), \(badge) new" : label)
    }
}

/// The top of every sheet: a round close button on the left, the sheet's title centred, and an optional round button
/// or tag on the right, clear over the page's glow. Like the invoice and crew map sheets.
struct SheetHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var closeIcon: String = "xmark"
    var closeLabel: String = "Close"
    var closeDisabled = false
    let onClose: () -> Void
    private let hasTrailing: Bool
    private let trailing: Trailing

    init(title: String, subtitle: String? = nil, closeIcon: String = "xmark", closeLabel: String = "Close",
         closeDisabled: Bool = false, onClose: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) {
        self.title = title; self.subtitle = subtitle; self.closeIcon = closeIcon; self.closeLabel = closeLabel
        self.closeDisabled = closeDisabled; self.onClose = onClose; self.trailing = trailing(); self.hasTrailing = true
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundIconButton(icon: closeIcon, label: closeLabel, action: onClose)
                .disabled(closeDisabled).opacity(closeDisabled ? 0.35 : 1)
            VStack(spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Look.sectionText)
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            if hasTrailing {
                trailing.frame(minWidth: Look.roundButton, minHeight: Look.roundButton)
            } else {
                Color.clear.frame(width: Look.roundButton, height: Look.roundButton).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
    }
}

extension SheetHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, closeIcon: String = "xmark", closeLabel: String = "Close",
         closeDisabled: Bool = false, onClose: @escaping () -> Void) {
        self.title = title; self.subtitle = subtitle; self.closeIcon = closeIcon; self.closeLabel = closeLabel
        self.closeDisabled = closeDisabled; self.onClose = onClose; self.trailing = EmptyView(); self.hasTrailing = false
    }
}

/// A problem line under a form or action: a warning icon and the message in the readable red (4.5:1 in both modes).
struct ProblemText: View {
    let message: String
    var icon: String = "exclamationmark.triangle.fill"
    /// `.storm` for a warning that is not an error.
    var tone: ChipTone = .bad
    var body: some View {
        Label(message, systemImage: icon)
            .font(.callout)
            .foregroundStyle(tone == .storm ? Look.stormText : Look.bad)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A card with a spinner and an optional line, while something loads.
struct LoadingCard: View {
    var text: String?
    var body: some View {
        Card {
            VStack(spacing: 12) {
                ProgressView()
                if let text { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 28)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The tone of a status chip.
enum ChipTone: Sendable { case neutral, accent, good, storm, live, bad }

/// The rounded status chip under a hero headline ("Due Dec 20 · 3 storms this month"), or a status tag in a top bar.
struct StatusChip: View {
    let text: String
    var icon: String?
    var tone: ChipTone = .neutral
    @Environment(AppModel.self) private var model

    var body: some View {
        let accent = Theme.accent(model.data.profile.accentColor)
        let (fg, iconColor, fill): (Color, Color, Color) = {
            switch tone {
            case .neutral: return (Look.chipText, Look.chipText, Look.chipFill)
            case .accent: return (Theme.accentText(model.data.profile.accentColor), Theme.accentText(model.data.profile.accentColor), accent.opacity(0.16))
            case .good: return (Look.good, Look.good, Color.green.opacity(0.16))
            case .storm: return (Color.primary, Look.stormText, Look.storm.opacity(0.18))
            case .live: return (Look.liveText, Look.liveText, Look.liveFill)
            case .bad: return (Look.bad, Look.bad, Color.red.opacity(0.16))
            }
        }()
        HStack(spacing: 7) {
            if tone == .live && icon == nil {
                Circle().fill(Look.liveText).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            if let icon { Image(systemName: icon).font(.footnote.weight(.bold)).foregroundStyle(iconColor).accessibilityHidden(true) }
            Text(text).font(tone == .live ? .subheadline.weight(.bold) : .subheadline.weight(.medium)).foregroundStyle(fg)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(fill, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

extension Look {
    /// The filled Live tag: dark text on orange, readable in sun and at night.
    static let liveFill = Color(light: storm, dark: Color(red: 0.949, green: 0.651, blue: 0.353))
    static let liveText = Color(red: 0.067, green: 0.075, blue: 0.086)
}

/// The hero at the top of a main screen, like the paywall's: an optional brand tile or badge, a small colored label,
/// one big bold centred headline (the screen's key fact) and one status chip.
struct HeroHeader<Top: View>: View {
    var label: String?
    /// Nil: the accent. Storm screens pass `Look.stormText`.
    var labelColor: Color?
    let title: String
    var chip: String?
    var chipIcon: String?
    var chipTone: ChipTone = .neutral
    /// Makes the chip a button (the Home weather chip opens Weather).
    var chipAction: (() -> Void)?
    /// A long headline (the paywall's) in a smaller size.
    var compact = false
    @ViewBuilder var top: Top
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            top
            if let label, !label.isEmpty {
                Text(label).font(.headline)
                    .foregroundStyle(labelColor ?? Theme.accentText(model.data.profile.accentColor))
                    .multilineTextAlignment(.center)
            }
            Text(title)
                .font(compact ? .title.bold() : .largeTitle.weight(.heavy))
                .multilineTextAlignment(.center)
                .lineLimit(3).minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let chip, !chip.isEmpty {
                if let chipAction {
                    Button(action: chipAction) {
                        HStack(spacing: 4) {
                            StatusChip(text: chip, icon: chipIcon, tone: chipTone)
                        }
                        .frame(minHeight: Look.roundButton)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    StatusChip(text: chip, icon: chipIcon, tone: chipTone).padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

extension HeroHeader where Top == EmptyView {
    init(label: String? = nil, labelColor: Color? = nil, title: String, chip: String? = nil, chipIcon: String? = nil,
         chipTone: ChipTone = .neutral, chipAction: (() -> Void)? = nil, compact: Bool = false) {
        self.init(label: label, labelColor: labelColor, title: title, chip: chip, chipIcon: chipIcon, chipTone: chipTone,
                  chipAction: chipAction, compact: compact) { EmptyView() }
    }
}

/// A line with a tinted circle check in front, like the paywall's benefits.
struct CheckRow: View {
    let text: String
    var icon: String = "checkmark.circle.fill"
    /// Nil: the accent.
    var tint: Color?
    /// The paywall's benefits use `.title3`.
    var font: Font = .body
    @Environment(AppModel.self) private var model
    var body: some View {
        let t = tint ?? Theme.accent(model.data.profile.accentColor)
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: icon)
                .symbolRenderingMode(.palette)
                .foregroundStyle(t, t.opacity(0.22))
                .font(.title3.weight(.semibold))
                .accessibilityHidden(true)
            Text(text).font(font).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The circle in front of a selectable card: an accent check when selected, an empty ring when not.
struct SelectionMark: View {
    let selected: Bool
    @Environment(AppModel.self) private var model
    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected ? Color.white : Color.secondary, selected ? tint : Color.secondary)
            .font(.title2)
            .accessibilityHidden(true)
    }
}

/// The background of a big selectable card: a 22 pt rounded card, a 2 pt accent outline and tint when selected, and
/// an optional badge pill on its top edge ("Save 16%", "Runs first").
struct SelectableCardBackground: ViewModifier {
    let selected: Bool
    var badge: String?
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let shape = RoundedRectangle(cornerRadius: Look.cardCorner, style: .continuous)
        content
            .background {
                shape.fill(Look.card)
                    .overlay(shape.fill(selected ? tint.opacity(0.12) : Color.clear))
                    .shadow(color: Look.cardShadow, radius: 10, x: 0, y: 4)
            }
            .overlay(shape.stroke(selected ? tint : Look.stroke, lineWidth: selected ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text(badge).font(.footnote.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 11).padding(.vertical, 4)
                        .background(tint, in: Capsule())
                        .offset(x: -18, y: -12)
                }
            }
            .contentShape(shape)
            .padding(.top, badge == nil ? 0 : 6)
    }
}

extension View {
    func selectableCard(selected: Bool, badge: String? = nil) -> some View {
        modifier(SelectableCardBackground(selected: selected, badge: badge))
    }
}

/// A big rounded card you pick, like the paywall's plan rows: the selection circle, a title and detail, and a value on
/// the right. The caller adds its own accessibility label where the parts need joining in a different order.
struct SelectableCard: View {
    let selected: Bool
    var badge: String?
    let title: String
    var detail: String?
    var value: String?
    var valueDetail: String?
    /// Shows the selection circle (off for cards that open something instead of being picked).
    var showsMark = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                if showsMark { SelectionMark(selected: selected) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if value != nil || valueDetail != nil {
                    VStack(alignment: .trailing, spacing: 2) {
                        if let value { Text(value).font(.title3.weight(.bold)).monospacedDigit().foregroundStyle(.primary) }
                        if let valueDetail { Text(valueDetail).font(.callout).foregroundStyle(.secondary) }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(maxWidth: .infinity, minHeight: 76)
            .selectableCard(selected: selected, badge: badge)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// How a timeline step's circle is drawn: filled (done or now), tinted (done), a ring (now, in Drive mode) or grey (next).
enum TimelineEmphasis: Sendable { case filled, tinted, ring, muted }

/// One step of a vertical timeline, like the paywall's "How billing works".
struct TimelineStep: Identifiable {
    var id: String { label + "|" + title }
    let label: String
    let title: String
    var detail: String?
    var icon: String?
    var emphasis: TimelineEmphasis = .tinted
    /// Nil: the accent (grey for a muted step). "Now" passes `Look.stormText`.
    var labelColor: Color?
}

/// A vertical timeline: a circle per step joined by a line, with a small colored label, a bold title and a detail line.
struct StepTimeline: View {
    let steps: [TimelineStep]
    var dot: CGFloat = 44
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                row(step, last: i == steps.count - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ step: TimelineStep, last: Bool) -> some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let muted = step.emphasis == .muted
        return VStack(alignment: .leading, spacing: 3) {
            Text(step.label).font(.subheadline.weight(.semibold))
                .foregroundStyle(step.labelColor ?? (muted ? Color.secondary : Theme.accentText(model.data.profile.accentColor)))
            Text(step.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if let detail = step.detail, !detail.isEmpty {
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, dot + 18).padding(.bottom, last ? 0 : 22)
        .frame(maxWidth: .infinity, minHeight: dot, alignment: .topLeading)
        .background(alignment: .topLeading) {
            VStack(spacing: 6) {
                ZStack {
                    switch step.emphasis {
                    case .filled: Circle().fill(tint)
                    case .tinted: Circle().fill(tint.opacity(0.18))
                    case .ring: Circle().fill(Look.pill).overlay(Circle().strokeBorder(tint, lineWidth: 2))
                    case .muted: Circle().fill(Look.pill)
                    }
                    if let icon = step.icon {
                        Image(systemName: icon).font(.system(size: dot * 0.4, weight: .semibold))
                            .foregroundStyle(step.emphasis == .filled ? Color.white : (muted ? Color.secondary : tint))
                    }
                }
                .frame(width: dot, height: dot)
                if !last { Capsule().fill(muted ? Look.stroke : tint.opacity(0.35)).frame(width: 2) }
            }
            .frame(width: dot)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Round initials, for crew members and clients.
struct InitialsBadge: View {
    let name: String
    var tint: Color = .accentColor
    var size: CGFloat = 44
    var body: some View {
        Text(Self.initials(name)).font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.2), in: Circle())
            .accessibilityHidden(true)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" }).prefix(2)
        let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
        return letters.isEmpty ? "?" : letters
    }
}

/// A small number with a caption under it, three to a row ("3 crews out", "1.1 t salt down").
struct MiniStat: View {
    let value: String
    let caption: String
    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
        }
        .padding(.vertical, 14).padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Look.cardShadow, radius: 8, x: 0, y: 3)
        .accessibilityElement(children: .combine)
    }
}

/// A thick rounded progress bar on a dark track.
struct PillProgress: View {
    let value: Double
    var tint: Color = .accentColor
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Look.pill)
                Capsule().fill(tint).frame(width: max(8, geo.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

#endif
