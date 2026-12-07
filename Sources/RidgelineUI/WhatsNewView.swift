#if canImport(SwiftUI)
import SwiftUI
import Observation
import RidgelineCore

// What's New: after an update, a sheet of cards (version, date, headline, picture, a few lines and a link) opens once
// over the main app. Never on a first install, the welcome steps, sign-in or the paywall. The cards and the rules are in
// RidgelineCore/ReleaseNotes.swift; the last version seen is kept on this device. Settings, About, What's New lists
// every card any time.

/// The version this device last showed What's New for.
enum WhatsNewStore {
    static let key = "whatsNewLastSeenVersion"

    static var lastSeen: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// The app's own version (Info.plist), or the newest card's when that is older.
    static var currentVersion: String {
        let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return ReleaseNotes.currentVersion(appVersion: app)
    }

    private static var launchChecked = false

    /// Run once, as the app starts and before any welcome step: a device with no saved version and no data yet is a new
    /// install, so it just remembers this version. A device that already has data and no version is an update from a
    /// build older than What's New, so it is left for the main screen to show the cards.
    @MainActor static func checkAtLaunch(_ data: AppData) {
        guard !launchChecked else { return }
        launchChecked = true
        guard ScreenshotMode.shot == nil, lastSeen == nil else { return }
        let hadData = data.session != nil || !data.customers.isEmpty
        if case .recordOnly(let version) = ReleaseNotes.decide(lastSeen: nil, current: currentVersion, hadDataBefore: hadData) {
            lastSeen = version
        }
    }

    /// Whether this person can open the screen a card links to.
    static func canOpen(_ destination: ReleaseNote.Destination, _ data: AppData) -> Bool {
        switch destination {
        case .weather, .routePlanner, .assistant: return true
        case .notificationSettings: return data.isOwnerSession || data.can(.manageSettings)
        case .timeClock: return data.can(.useTimeClock)
        case .savedRoutes: return data.can(.editJobs) || data.can(.logVisits)
        }
    }
}

/// A card link tapped on the What's New page in Settings. The main screen opens it.
@Observable final class WhatsNewRouter {
    static let shared = WhatsNewRouter()
    var pending: ReleaseNote.Destination?
}

extension View {
    /// On the root view: notes a first install before any welcome step (see `WhatsNewStore.checkAtLaunch`).
    @MainActor func whatsNewLaunchCheck(_ model: AppModel) -> some View {
        WhatsNewStore.checkAtLaunch(model.data)
        return self
    }

    /// On the main screen: shows What's New once after an update, and opens the screen a card links to.
    /// `blocked` holds it back while something else covers the screen, like the first-time tour.
    func whatsNewSheet(blocked: Bool, open: @escaping (ReleaseNote.Destination) -> Void) -> some View {
        modifier(WhatsNewSheetModifier(blocked: blocked, open: open))
    }
}

private struct WhatsNewSheetModifier: ViewModifier {
    struct Batch: Identifiable {
        let id = UUID()
        let notes: [ReleaseNote]
    }

    let blocked: Bool
    let open: (ReleaseNote.Destination) -> Void
    @Environment(AppModel.self) private var model
    /// The cards on show. A sheet bound to an item gets the cards it was opened with, never an earlier empty list.
    @State private var batch: Batch?
    @State private var afterClose: ReleaseNote.Destination?
    @State private var router = WhatsNewRouter.shared

    func body(content: Content) -> some View {
        content
            .sheet(item: $batch, onDismiss: finish) { batch in
                WhatsNewView(notes: batch.notes, mode: .sheet) { picked in
                    afterClose = picked
                    self.batch = nil
                }
            }
            .onAppear(perform: check)
            .onChange(of: blocked) { check() }
            .onChange(of: router.pending) {
                guard let destination = router.pending else { return }
                router.pending = nil
                open(destination)
            }
    }

    private func check() {
        guard !blocked, batch == nil else { return }
        if let shot = ScreenshotMode.shot {
            guard shot == "whatsNew" else { return }
            batch = Batch(notes: ReleaseNotes.all)
            return
        }
        switch ReleaseNotes.decide(lastSeen: WhatsNewStore.lastSeen, current: WhatsNewStore.currentVersion, hadDataBefore: true) {
        case .nothing: break
        case .recordOnly(let version): WhatsNewStore.lastSeen = version
        case .show(let fresh, _):
            batch = Batch(notes: fresh)
        }
    }

    /// Closing in any way (X, Got it, a swipe or a card link) counts as seen.
    private func finish() {
        if ScreenshotMode.shot == nil { WhatsNewStore.lastSeen = WhatsNewStore.currentVersion }
        if let destination = afterClose {
            afterClose = nil
            open(destination)
        }
    }
}

/// The What's New page: a big title, then one card per change, newest first.
struct WhatsNewView: View {
    enum Mode { case sheet, history }

    let notes: [ReleaseNote]
    var mode: Mode = .history
    /// Called with a card's link, or nil for Close and Got it.
    var onClose: ((ReleaseNote.Destination?) -> Void)?

    @Environment(AppModel.self) private var model

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        VStack(spacing: 0) {
            if mode == .sheet {
                HStack {
                    Spacer()
                    CircleButton(icon: "xmark", label: "Close") { onClose?(nil) }
                }
                .padding(.horizontal, 18).padding(.top, 18)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("What's new").font(.largeTitle.bold())
                            Image(systemName: "party.popper.fill").font(.title.weight(.semibold))
                                .foregroundStyle(.orange, tint).accessibilityHidden(true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                        Text(mode == .sheet ? "Here's what changed since you last opened Ridgeline Ops." : "Every update, newest first.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                    ForEach(notes) { note in
                        let action = note.action.flatMap { WhatsNewStore.canOpen($0.destination, model.data) ? $0 : nil }
                        ReleaseNoteCard(note: note, action: action, tint: tint) {
                            if let action { tapped(action.destination) }
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, mode == .sheet ? 4 : 8).padding(.bottom, 24)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            if mode == .sheet {
                PrimaryActionButton(title: "Got it") { onClose?(nil) }
                    .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 14)
                    .background(Look.page)
                    .overlay(alignment: .top) { Rectangle().fill(Look.stroke).frame(height: 1) }
            }
        }
        .background(Look.page.ignoresSafeArea())
    }

    private func tapped(_ destination: ReleaseNote.Destination) {
        if let onClose { onClose(destination) } else { WhatsNewRouter.shared.pending = destination }
    }
}

/// One change: version and date, headline, picture, a few lines and the link.
private struct ReleaseNoteCard: View {
    let note: ReleaseNote
    let action: ReleaseNote.Action?
    let tint: Color
    let onTap: () -> Void

    var body: some View {
        Group {
            if action != nil {
                Button(action: onTap) { card }.buttonStyle(.plain)
            } else {
                card
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(note.headline). Version \(note.version), \(ReleaseNotes.relativeDate(note.date, now: Date())). \(note.body)")
        .accessibilityHint(action?.label ?? "")
        .accessibilityAddTraits(action == nil ? [] : .isButton)
    }

    private var card: some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(note.version).font(.subheadline.weight(.medium)).monospacedDigit()
                    Spacer()
                    Text(ReleaseNotes.relativeDate(note.date, now: Date())).font(.subheadline)
                }
                .foregroundStyle(.secondary)
                Text(note.headline).font(.title2.bold()).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                ReleaseNoteArt(art: note.art, symbol: note.symbol)
                Text(note.body).font(.body).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if let action {
                    HStack(spacing: 4) {
                        Spacer()
                        Text(action.label).font(.headline)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(tint)
                }
            }
        }
    }
}

/// A card's picture: the note's symbol large and white on a gradient, with a few faint shapes behind it.
private struct ReleaseNoteArt: View {
    let art: ReleaseNote.Art
    let symbol: String
    @ScaledMetric(relativeTo: .title) private var height: CGFloat = 150
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    private var colors: [Color] {
        switch art {
        case .sky: return [Color(red: 0.25, green: 0.56, blue: 0.98), Color(red: 0.42, green: 0.82, blue: 0.98)]
        case .night: return [Color(red: 0.11, green: 0.16, blue: 0.36), Color(red: 0.26, green: 0.38, blue: 0.78)]
        case .sunrise: return [Color(red: 0.98, green: 0.45, blue: 0.36), Color(red: 1.0, green: 0.74, blue: 0.32)]
        case .forest: return [Color(red: 0.07, green: 0.55, blue: 0.43), Color(red: 0.36, green: 0.8, blue: 0.5)]
        case .sparkle: return [Look.sparkle, Color(red: 0.82, green: 0.42, blue: 0.96)]
        case .steel: return [Color(red: 0.2, green: 0.24, blue: 0.32), Look.sparkle]
        }
    }

    /// Small faint symbols scattered behind the main one.
    private var accents: [String] {
        switch art {
        case .sky: return ["snowflake", "cloud.fill", "snowflake"]
        case .night: return ["mappin", "location.north.fill", "mappin"]
        case .sunrise: return ["bell.fill", "hand.wave.fill", "message.fill"]
        case .forest: return ["person.fill", "number", "person.fill"]
        case .sparkle, .steel: return ["sparkle", "star.fill", "sparkle"]
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ForEach(Array(accents.enumerated()), id: \.offset) { i, name in
                    let spots: [(CGFloat, CGFloat, CGFloat)] = [(0.16, 0.28, 0.2), (0.84, 0.3, 0.26), (0.78, 0.8, 0.16)]
                    let spot = spots[i % spots.count]
                    Image(systemName: name)
                        .font(.system(size: h * spot.2, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.22))
                        .position(x: w * spot.0, y: h * spot.1)
                }
                Circle().fill(.white.opacity(0.1)).frame(width: h * 1.1).position(x: w * 0.12, y: h * 1.0)
                Circle().fill(.white.opacity(0.08)).frame(width: h * 0.9).position(x: w * 0.95, y: h * 0.02)
            }
            Image(systemName: symbol)
                .font(.system(size: height * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.82)
                .opacity(appeared || reduceMotion ? 1 : 0)
        }
        .frame(height: min(height, 240))
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .accessibilityHidden(true)
        .onAppear {
            guard !appeared else { return }
            if reduceMotion || ScreenshotMode.shot != nil { appeared = true } else {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) { appeared = true }
            }
        }
    }
}
#endif
