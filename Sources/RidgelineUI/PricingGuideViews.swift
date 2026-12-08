#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// Pricing guide (Tools, Money): market price ranges for snow and lawn work, short lessons on how to price, and a
// "Price a job" calculator. The numbers, the regional adjustment and the math are in RidgelineCore (PricingGuide.swift,
// PricingGuideData.swift); the server can send a newer copy (GET /v1/pricing-guide). On every plan.
// Price fields elsewhere (Services and prices, a property's services, the quote editor) open it as a sheet through
// `PGRecommendedLink`, with a "Use this price" button that fills the field.

// MARK: - The guide and the area it prices for

/// The guide on screen (the bundled copy, or a newer one from the server) and the state it prices for.
@MainActor @Observable final class PricingGuideStore {
    static let shared = PricingGuideStore()

    private(set) var guide: PricingGuide
    /// The state found from the tax settings or the yard location, "MN". Nil until found.
    private(set) var autoCode: String?
    /// "" follows `autoCode`; "US" shows national prices; otherwise a state code the owner picked.
    var overrideCode: String {
        get { storedOverride }
        set {
            storedOverride = newValue
            if ScreenshotMode.shot == nil { UserDefaults.standard.set(newValue, forKey: Self.overrideKey) }
        }
    }
    private var storedOverride: String
    private var refreshing = false

    private static let overrideKey = "pricingGuideRegion"
    private static let checkedKey = "pricingGuideCheckedAt"

    private static var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("pricing-guide.json")
    }

    init() {
        let cached = ScreenshotMode.shot == nil ? Self.cacheURL.flatMap { try? Data(contentsOf: $0) } : nil
        guide = PGRemote.pick(current: .bundled, candidate: cached)
        storedOverride = ScreenshotMode.shot == nil ? (UserDefaults.standard.string(forKey: Self.overrideKey) ?? "") : ""
    }

    /// The state prices are adjusted for, or nil for the US average.
    var region: PGRegion? {
        if overrideCode == "US" { return nil }
        return guide.region(overrideCode.isEmpty ? autoCode : overrideCode)
    }

    /// Finds the business's state once: the tax settings' place first, then the yard location (TaxCurrencySettingsView.swift).
    func findArea(_ data: AppData) async {
        guard autoCode == nil else { return }
        if let place = data.profile.taxSettings?.suggestedFor, place.uppercased().hasPrefix("US-"), let r = guide.region(place) {
            autoCode = r.code
            return
        }
        if let place = await TaxPlace.find(depot: data.depot), place.country == "US", let r = guide.region(place.region) {
            autoCode = r.code
        }
    }

    /// Asks the server for a newer copy, at most once a day. Keeps the current one on any failure.
    func refresh() async {
        guard ScreenshotMode.shot == nil, !refreshing, let server = PortalBuiltIn.current else { return }
        let last = UserDefaults.standard.object(forKey: Self.checkedKey) as? Date
        guard PGRemote.isDue(lastChecked: last, now: Date()) else { return }
        refreshing = true
        defer { refreshing = false }
        guard let reply = try? await URLSessionHTTPClient().send(PGRemote.request(baseURL: server.baseURL)) else { return }
        UserDefaults.standard.set(Date(), forKey: Self.checkedKey)
        guard reply.status == 200 else { return }
        let picked = PGRemote.pick(current: guide, candidate: reply.data)
        if picked.version > guide.version {
            guide = picked
            if let url = Self.cacheURL { try? reply.data.write(to: url, options: .atomic) }
        }
    }

    func range(_ item: PGItem) -> PGRange { PGRegional.range(item, region: region) }
}

/// What "Use this price" does when the guide was opened from a price field. Nil when opened from Tools.
struct PGUseAction {
    var apply: (Money, PGItem) -> Void
}

private struct PGUseKey: EnvironmentKey { static let defaultValue: PGUseAction? = nil }

extension EnvironmentValues {
    var pricingGuideUse: PGUseAction? {
        get { self[PGUseKey.self] }
        set { self[PGUseKey.self] = newValue }
    }
}

/// Guide prices are US market prices, so they are always shown in dollars.
extension Money {
    var usd: String { formatted(currencyCode: "USD") }
}

// MARK: - Shared pieces

/// Finds the business's state for the regional prices on any guide screen, wherever it was opened.
private struct PGAreaTask: ViewModifier {
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        content.task { await PricingGuideStore.shared.findArea(model.data) }
    }
}

extension View {
    func pricingGuideArea() -> some View { modifier(PGAreaTask()) }
}

/// Low, typical and high on one bar: the market range filled, the typical price as a dot, and an optional mark for a
/// price of your own. Reads as one sentence to VoiceOver.
struct PGRangeBar: View {
    let range: PGRange
    var yours: Int?
    var showLabels = true
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .body) private var barHeight: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 18

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let lo = Double(min(range.low, yours ?? range.low))
        let hi = Double(max(range.high, yours ?? range.high))
        // The bar runs from low to high so the labels under it line up with its ends; with your own price on it,
        // it widens to take that in, with a little room on each side.
        let wanted = yours == nil ? 0 : (hi - lo) * 0.08
        let pad = hi - lo + 2 * wanted > 0 ? wanted : 1   // one price only (low = high): a dot in the middle
        let start = lo - pad, span = (hi + pad) - (lo - pad)
        let x: (Int, CGFloat) -> CGFloat = { cents, width in CGFloat((Double(cents) - start) / span) * width }
        VStack(spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Look.pill).frame(height: barHeight)
                    Capsule().fill(tint.opacity(0.45))
                        .frame(width: max(x(range.high, w) - x(range.low, w), barHeight), height: barHeight)
                        .offset(x: x(range.low, w))
                    Circle().fill(tint).overlay(Circle().stroke(Look.card, lineWidth: 3))
                        .frame(width: dot, height: dot)
                        .offset(x: x(range.typical, w) - dot / 2)
                    if let yours {
                        Capsule().fill(Color.primary).frame(width: 4, height: dot + 8)
                            .offset(x: x(yours, w) - 2)
                    }
                }
                .frame(height: dot + 8)
            }
            .frame(height: dot + 8)
            if showLabels {
                // The typical price sits under its dot, kept clear of the low and high labels at the ends.
                PGRangeLabelsLayout(fraction: span > 0 ? (Double(range.typical) - start) / span : 0.5) {
                    Text(Money(cents: range.low).usd)
                    Text(Money(cents: range.typical).usd).fontWeight(.semibold).foregroundStyle(.primary)
                    Text(Money(cents: range.high).usd)
                }
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var s = "Market range: low \(Money(cents: range.low).usd), typical \(Money(cents: range.typical).usd), high \(Money(cents: range.high).usd)"
        if let yours { s += ". Your price \(Money(cents: yours).usd)" }
        return s
    }
}

/// The three labels under a range bar: low at the leading end, high at the trailing end, and typical centred at
/// `fraction` of the width (under its dot), nudged so it never runs into the other two (PGRangeLabelPlacement).
/// With no room for all three in full (very large text), the end labels give way and truncate.
struct PGRangeLabelsLayout: Layout {
    var fraction: Double
    var gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + 2 * gap
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let (low, typical, high) = (subviews[0], subviews[1], subviews[2])
        let typW = min(typical.sizeThatFits(.unspecified).width, bounds.width)
        var lowW = low.sizeThatFits(.unspecified).width
        var highW = high.sizeThatFits(.unspecified).width
        let room = bounds.width - typW - 2 * gap
        if lowW + highW > room {
            lowW = max(0, min(lowW, room / 2))
            highW = max(0, min(highW, room / 2))
        }
        let x = PGRangeLabelPlacement.typicalLeading(center: fraction * bounds.width, width: typW, lowEnd: lowW,
                                                     highStart: bounds.width - highW, gap: gap)
        let y = bounds.midY
        low.place(at: CGPoint(x: bounds.minX, y: y), anchor: .leading, proposal: ProposedViewSize(width: lowW, height: nil))
        typical.place(at: CGPoint(x: bounds.minX + x, y: y), anchor: .leading, proposal: ProposedViewSize(width: typW, height: nil))
        high.place(at: CGPoint(x: bounds.maxX, y: y), anchor: .trailing, proposal: ProposedViewSize(width: highW, height: nil))
    }
}

/// One price in a list: name and unit, the typical price, and the range bar.
struct PGPriceRow: View {
    let item: PGItem
    let range: PGRange
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.title3.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Text(item.unit.title).font(.footnote).foregroundStyle(.secondary)
                        if item.confidence == .estimate { StatusPill(text: item.confidence.title, color: .orange) }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }
            PGRangeBar(range: range)
        }
        .contentShape(Rectangle())
    }
}

/// The sources, when they were read, and the disclaimer under every section.
struct PGSourcesCard: View {
    let sourceIDs: [String]
    var title = "Sources"
    private var store: PricingGuideStore { .shared }

    var body: some View {
        let guide = store.guide
        CardGroup(title: title, footer: "Last reviewed \(guide.lastReviewedText). \(guide.disclaimer)") {
            ForEach(Array(guide.sources(for: sourceIDs).enumerated()), id: \.element.id) { index, s in
                if index > 0 { RowDivider() }
                VStack(alignment: .leading, spacing: 4) {
                    if let url = URL(string: s.url) {
                        Link(destination: url) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(s.name).font(.callout.weight(.semibold)).multilineTextAlignment(.leading)
                                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                            }
                        }
                    } else {
                        Text(s.name).font(.callout.weight(.semibold))
                    }
                    Text([s.published, "Read \(PGDateText.day(s.accessed))"].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .frame(minHeight: 44, alignment: .leading)
            }
        }
    }
}

enum PGDateText {
    /// "Dec 8, 2026" from "2026-12-08".
    static func day(_ iso: String) -> String {
        let f = DateFormatter.make("yyyy-MM-dd")
        guard let d = f.date(from: iso) else { return iso }
        return DateFormatter.make("MMM d, yyyy").string(from: d)
    }
}

// MARK: - Guide home

struct PricingGuideView: View {
    /// A service name from the field that opened the guide ("Driveway push"): its closest price is shown first.
    var matchFor: String = ""
    @Environment(AppModel.self) private var model
    @Environment(\.pricingGuideUse) private var use
    @State private var search = ""
    private var store: PricingGuideStore { .shared }

    var body: some View {
        Group {
            AppPage(title: use == nil ? "Pricing guide" : nil, icon: use == nil ? "graduationcap.fill" : nil, clearTabBar: use == nil) {
                if use == nil {
                    Text("What snow and lawn work sells for in your area, and how to set prices that cover your costs.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                SearchField(prompt: "Search prices, like mulch or loader", text: $search)
                if !search.trimmingCharacters(in: .whitespaces).isEmpty {
                    results
                } else {
                    if let match = store.guide.bestMatch(forService: matchFor) {
                        CardGroup(title: "Closest to \(matchFor)") { row(match) }
                    }
                    sectionsCard
                    PGAreaCard()
                    Text("Last reviewed \(store.guide.lastReviewedText). \(store.guide.disclaimer)")
                        .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task {
            await store.findArea(model.data)
            await store.refresh()
        }
    }

    private var sectionsCard: some View {
        CardGroup(title: "Guide") {
            NavigationLink { PGSectionView(section: .snow).circleBack().pageBackground() } label: {
                CardLinkRow(icon: "snowflake", tint: .cyan, title: "Snow and ice prices", detail: "Driveways, walks, salt, seasons and commercial lots")
            }
            .buttonStyle(.plain)
            RowDivider()
            NavigationLink { PGSectionView(section: .landscaping).circleBack().pageBackground() } label: {
                CardLinkRow(icon: "leaf.fill", tint: .green, title: "Lawn and landscaping prices", detail: "Mowing, cleanups, mulch, aeration and trimming")
            }
            .buttonStyle(.plain)
            RowDivider()
            NavigationLink { PGLessonsView().circleBack().pageBackground() } label: {
                CardLinkRow(icon: "book.fill", tint: .indigo, title: "How to price", detail: "Short lessons: billing styles, triggers, margin, raises")
            }
            .buttonStyle(.plain)
            RowDivider()
            NavigationLink { PGCalculatorView().circleBack().pageBackground() } label: {
                CardLinkRow(icon: "function", tint: .orange, title: "Price a job", detail: "Your costs and margin, against the market range")
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var results: some View {
        let found = store.guide.search(search)
        if found.isEmpty {
            EmptyCard(icon: "magnifyingglass", title: "No prices match", message: "Try another word, like driveway, salt or mowing.")
        } else {
            CardGroup(title: found.count == 1 ? "1 price" : "\(found.count) prices") {
                ForEach(Array(found.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowDivider() }
                    row(item)
                }
            }
        }
    }

    private func row(_ item: PGItem) -> some View {
        NavigationLink { PGItemDetailView(itemID: item.id).circleBack().pageBackground() } label: {
            PGPriceRow(item: item, range: store.range(item))
        }
        .buttonStyle(.plain)
    }
}

/// Where prices are adjusted for, with a way to pick another state or the US average.
struct PGAreaCard: View {
    private var store: PricingGuideStore { .shared }

    var body: some View {
        @Bindable var bindable = PricingGuideStore.shared
        let region = store.region
        CardGroup(title: "Your area", footer: store.guide.regionNote) {
            FactRow(label: "Prices for", value: region?.name ?? "US average")
            if let region {
                FactRow(label: "Cost of living", value: PGRegional.label(region.multiplier))
                FactRow(label: "Snow", value: region.snow == .none ? region.snow.title : "\(region.snow.title), about \(region.snow.defaultEvents) storms")
            }
            PillMenu(label: "Change area", options: areaOptions, selection: $bindable.overrideCode)
        }
    }

    private var areaOptions: [(String, String)] {
        let auto = store.autoCode.flatMap { store.guide.region($0)?.name }.map { "Automatic (\($0))" } ?? "Automatic"
        return [("", auto), ("US", "US average")] + store.guide.regions.map { ($0.code, $0.name) }
    }
}

// MARK: - A section's prices

struct PGSectionView: View {
    let section: PGSection
    @Environment(\.pricingGuideUse) private var use
    private var store: PricingGuideStore { .shared }

    var body: some View {
        let guide = store.guide
        let groups = guide.groups(in: section)
        Group {
            AppPage(title: section == .snow ? "Snow and ice" : "Lawn care", icon: section == .snow ? "snowflake" : "leaf.fill",
                    trailing: store.region?.code ?? "US", clearTabBar: use == nil) {
                Text(store.region.map { "Market ranges for \($0.name) (\(PGRegional.label($0.multiplier))). Tap a price for its sources and notes." }
                     ?? "US market ranges. Tap a price for its sources and notes.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                ForEach(groups, id: \.group) { g in
                    CardGroup(title: g.group) {
                        ForEach(Array(g.items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { RowDivider() }
                            NavigationLink { PGItemDetailView(itemID: item.id).circleBack().pageBackground() } label: {
                                PGPriceRow(item: item, range: store.range(item))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                PGSourcesCard(sourceIDs: sourceIDs(groups.flatMap(\.items)))
            }
        }
        .pricingGuideArea()
    }

    private func sourceIDs(_ items: [PGItem]) -> [String] {
        var seen = Set<String>()
        return items.flatMap(\.sourceIDs).filter { seen.insert($0).inserted }
    }
}

// MARK: - One price

struct PGItemDetailView: View {
    let itemID: String
    @Environment(\.pricingGuideUse) private var use
    @State private var point: Point = .typical
    private var store: PricingGuideStore { .shared }

    enum Point: Hashable { case low, typical, high }

    var body: some View {
        if let item = store.guide.item(itemID) {
            let range = store.range(item)
            Group {
                AppPage(clearTabBar: use == nil) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text("\(item.group) · \(item.unit.title)").font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    CardGroup(title: "Market range", footer: store.region.map { "Adjusted for \($0.name). US average: \(item.range.lowMoney.usd) to \(item.range.highMoney.usd)." }) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(range.typicalMoney.usd).font(.largeTitle.bold()).monospacedDigit()
                            Text("typical, \(item.unit.title)").font(.callout).foregroundStyle(.secondary)
                        }
                        PGRangeBar(range: range)
                        RowDivider()
                        FactRow(label: "Low", value: range.lowMoney.usd)
                        FactRow(label: "Typical", value: range.typicalMoney.usd)
                        FactRow(label: "High", value: range.highMoney.usd)
                        HStack { StatusPill(text: item.confidence.title, color: item.confidence == .sourced ? .green : .orange); Spacer() }
                        if !item.note.isEmpty { Text(item.note).font(.callout).foregroundStyle(.secondary) }
                    }
                    if let use {
                        CardGroup(title: "Use a price", footer: "Fills the price you were editing. You can still change it.") {
                            PillChoice(options: [(Point.low, "Low", nil), (Point.typical, "Typical", nil), (Point.high, "High", nil)], selection: $point)
                            PrimaryActionButton(title: "Use \(Money(cents: cents(range)).usd)", icon: "checkmark") { use.apply(Money(cents: cents(range)), item) }
                        }
                    }
                    NavigationLink { PGCalculatorView(itemID: item.id).circleBack().pageBackground() } label: {
                        Card(padding: 12) { CardLinkRow(icon: "function", tint: .orange, title: "Price this job", detail: "Start from your own costs and margin") }
                    }
                    .buttonStyle(.plain)
                    PGSourcesCard(sourceIDs: item.sourceIDs)
                }
            }
            .pricingGuideArea()
        }
    }

    private func cents(_ r: PGRange) -> Int {
        switch point {
        case .low: return r.low
        case .typical: return r.typical
        case .high: return r.high
        }
    }
}

// MARK: - How to price

struct PGLessonsView: View {
    @Environment(\.pricingGuideUse) private var use
    private var store: PricingGuideStore { .shared }

    var body: some View {
        Group {
            AppPage(title: "How to price", icon: "book.fill", clearTabBar: use == nil) {
                CardGroup(footer: "Last reviewed \(store.guide.lastReviewedText). General guidance, not legal or tax advice.") {
                    ForEach(Array(store.guide.lessons.enumerated()), id: \.element.id) { index, lesson in
                        if index > 0 { RowDivider() }
                        NavigationLink { PGLessonView(lessonID: lesson.id).circleBack().pageBackground() } label: {
                            CardLinkRow(icon: icon(lesson.id), tint: .indigo, title: lesson.title, detail: lesson.summary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func icon(_ id: String) -> String {
        switch id {
        case "models": return "list.bullet.rectangle"
        case "triggers": return "ruler"
        case "minimums": return "arrow.down.to.line"
        case "commercial": return "building.2.fill"
        case "margin": return "chart.pie.fill"
        case "raising": return "arrow.up.right"
        case "liability": return "exclamationmark.shield.fill"
        case "seasonal": return "calendar"
        default: return "book.fill"
        }
    }
}

struct PGLessonView: View {
    let lessonID: String
    @Environment(\.pricingGuideUse) private var use
    private var store: PricingGuideStore { .shared }

    var body: some View {
        if let lesson = store.guide.lesson(lessonID) {
            Group {
                AppPage(clearTabBar: use == nil) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lesson.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text(lesson.summary).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Card {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(lesson.paragraphs.enumerated()), id: \.offset) { _, p in
                                if p.hasPrefix("- ") {
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text("•").font(.body.bold()).accessibilityHidden(true)
                                        Text(String(p.dropFirst(2))).font(.body)
                                    }
                                } else {
                                    Text(p).font(.body)
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    PGSourcesCard(sourceIDs: lesson.sourceIDs)
                }
            }
        }
    }
}

// MARK: - Price a job

struct PGCalculatorView: View {
    var itemID: String = "snow.drive.2car"
    @Environment(AppModel.self) private var model
    @Environment(\.pricingGuideUse) private var use
    @State private var selected = ""
    @State private var minutes: Double = 30
    @State private var laborPerHour: Double = 30
    @State private var equipmentPerHour: Double = 25
    @State private var materials: Double = 0
    @State private var overhead: Double = 15
    @State private var margin: Double = 25
    @State private var loaded = false
    private var store: PricingGuideStore { .shared }

    var body: some View {
        @Bindable var bindable = PricingGuideStore.shared
        let item = store.guide.item(selected) ?? store.guide.item(itemID) ?? store.guide.items[0]
        let cost = PGJobCost(minutes: minutes, laborPerHour: dollars(laborPerHour), equipmentPerHour: dollars(equipmentPerHour),
                             materials: dollars(materials), overheadPercent: overhead)
        let quote = PGCalculator.quote(item: item, region: store.region, cost: cost, marginPercent: margin)
        Group {
            AppPage(title: "Price a job", icon: "function", clearTabBar: use == nil) {
                CardGroup(title: "The job") {
                    PillMenu(label: "Service", options: store.guide.items.map { ($0.id, "\($0.name), \($0.unit.title)") }, selection: $selected)
                    PillMenu(label: "Area", options: [("", "Automatic"), ("US", "US average")] + store.guide.regions.map { ($0.code, $0.name) },
                             selection: $bindable.overrideCode)
                }
                CardGroup(title: "Your costs", footer: "For one \(unitWord(item.unit)). Crew cost is what an hour of your crew costs you, with payroll taxes and insurance. Overhead covers insurance, phone, software and the yard.") {
                    PillStepper(label: "Minutes, with driving", value: $minutes, range: 5...600, step: 5, format: { "\(Int($0))" })
                    PillStepper(label: "Crew cost an hour", value: $laborPerHour, range: 0...300, step: 1, format: { "$\(Int($0))" })
                    PillStepper(label: "Truck and fuel an hour", value: $equipmentPerHour, range: 0...400, step: 5, format: { "$\(Int($0))" })
                    PillStepper(label: "Materials", value: $materials, range: 0...5_000, step: 5, format: { "$\(Int($0))" })
                    PillStepper(label: "Overhead", value: $overhead, range: 0...60, step: 1, format: { "\(Int($0))%" })
                    PillStepper(label: "Target margin", value: $margin, range: 0...PGCalculator.maxMargin, step: 1, format: { "\(Int($0))%" })
                }
                result(item, quote)
                PGSourcesCard(sourceIDs: item.sourceIDs, title: "Where the market range comes from")
            }
        }
        .pricingGuideArea()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            selected = itemID
            minutes = item.unit.defaultMinutes
            if model.data.laborCostPerHour.cents > 0 { laborPerHour = Double(model.data.laborCostPerHour.cents) / 100 }
            if item.section == .landscaping { equipmentPerHour = 15 }
        }
        .onChange(of: selected) { _, id in
            if let i = store.guide.item(id) { minutes = i.unit.defaultMinutes }
        }
    }

    @ViewBuilder private func result(_ item: PGItem, _ q: PGQuote) -> some View {
        CardGroup(title: "Suggested price") {
            HStack(alignment: .firstTextBaseline) {
                Text(q.suggested.usd).font(.largeTitle.bold()).monospacedDigit()
                Text(item.unit.title).font(.callout).foregroundStyle(.secondary)
            }
            FactRow(label: "Your cost", value: q.cost.usd)
            FactRow(label: "Profit", value: q.profit.usd, valueColor: q.profit.cents < 0 ? .red : .primary)
            RowDivider()
            Text(store.region.map { "Market range in \($0.name)" } ?? "US market range").font(.callout.weight(.semibold))
            PGRangeBar(range: q.market, yours: q.suggested.cents)
            Label(q.verdict.title, systemImage: q.verdict == .withinMarket ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(q.verdict == .withinMarket ? .green : .orange)
            Text(q.verdict.advice).font(.callout).foregroundStyle(.secondary)
            if let use, q.suggested.cents > 0 {
                PrimaryActionButton(title: "Use \(q.suggested.usd)", icon: "checkmark") { use.apply(q.suggested, item) }
            }
        }
    }

    private func dollars(_ d: Double) -> Money { Money(cents: Int((d * 100).rounded())) }

    private func unitWord(_ u: PGUnit) -> String {
        switch u {
        case .push: return "push"
        case .inch: return "inch"
        case .season: return "visit of the season"
        case .visit: return "visit"
        case .hour, .manHour: return "hour"
        case .application: return "application"
        case .ton: return "ton"
        case .cubicYard: return "cubic yard"
        case .gallon: return "gallon"
        case .linearFoot: return "foot"
        case .shrub: return "shrub"
        }
    }
}

// MARK: - From a price field

/// The guide over a price field, with "Use this price" filling the field and closing it.
struct PricingGuideSheet: View {
    var matchFor: String = ""
    let onUse: (Money, PGItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Recommended prices").font(.title3.weight(.medium))
                Spacer()
                CircleButton(icon: "xmark", label: "Close") { dismiss() }
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 6)
            NavigationStack {
                PricingGuideView(matchFor: matchFor).environment(\.embeddedInStack, true).hideNavBar()
            }
            .environment(\.pricingGuideUse, PGUseAction { money, item in
                onUse(money, item)
                dismiss()
            })
        }
        .background(Look.sheet.ignoresSafeArea())
    }
}

/// The small "See recommended prices" link under a price field.
struct PGRecommendedLink: View {
    var matchFor: String = ""
    let onUse: (Money, PGItem) -> Void
    @State private var open = false
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { open = true } label: {
            Label("See recommended prices", systemImage: "graduationcap.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Theme.accent(model.data.profile.accentColor))
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens market prices for this kind of work")
        .sheet(isPresented: $open) { PricingGuideSheet(matchFor: matchFor, onUse: onUse) }
    }
}
#endif
