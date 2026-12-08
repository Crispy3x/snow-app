#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

// The Tools tab: everything the app can do that is not on another tab, as one list with a round colored icon per tool.
// What is listed, for whom, and what the plan unlocks comes from RidgelineCore/ToolCatalog.swift.

extension ToolID {
    var icon: String {
        switch self {
        case .route: return "point.topleft.down.to.point.bottomright.curvepath.fill"
        case .visits: return "checkmark.circle.fill"
        case .proof: return "camera.fill"
        case .timeClock: return "clock.fill"
        case .storm: return "cloud.snow.fill"
        case .weather: return "cloud.sun.fill"
        case .invoices: return "doc.text.fill"
        case .transactions: return "arrow.left.arrow.right"
        case .quotes: return "list.bullet.clipboard.fill"
        case .expenses: return "chart.pie.fill"
        case .revenue: return "dollarsign"
        case .reports: return "chart.xyaxis.line"
        case .jobCosts: return "chart.bar.fill"
        case .prices: return "tag.fill"
        case .pricingGuide: return "graduationcap.fill"
        case .taxCurrency: return "percent"
        case .emailBlast: return "envelope.badge.fill"
        case .whatsNew: return "gift.fill"
        case .requests: return "tray.full.fill"
        case .seasonLinks: return "paperplane.fill"
        case .reviews: return "star.fill"
        case .importClients: return "square.and.arrow.down.fill"
        case .team: return "person.2.fill"
        case .permissions: return "lock.shield.fill"
        case .timesheets: return "calendar.badge.clock"
        case .website: return "globe"
        case .assistant: return "sparkles"
        case .subscription: return "creditcard.fill"
        }
    }

    /// Each tool keeps its own color, so the list is easy to scan; neighbours never share one.
    var tint: Color {
        switch self {
        case .route: return .blue
        case .visits: return .green
        case .proof: return .teal
        case .timeClock: return .orange
        case .storm: return .indigo
        case .weather: return .cyan
        case .invoices: return .blue
        case .transactions: return .green
        case .quotes: return .indigo
        case .expenses: return .orange
        case .revenue: return .green
        case .reports: return .indigo
        case .jobCosts: return .teal
        case .prices: return .pink
        case .pricingGuide: return .yellow
        case .taxCurrency: return .mint
        case .emailBlast: return .blue
        case .whatsNew: return .pink
        case .requests: return .orange
        case .seasonLinks: return .purple
        case .reviews: return .yellow
        case .importClients: return .mint
        case .team: return .blue
        case .permissions: return .red
        case .timesheets: return .orange
        case .website: return .teal
        case .assistant: return Look.sparkle
        case .subscription: return .purple
        }
    }
}

/// A big round icon with a soft top-to-bottom gradient and a white glyph.
struct ToolIcon: View {
    let icon: String
    let tint: Color
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 54
    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
            .shadow(color: tint.opacity(0.35), radius: 6, y: 3)
            .accessibilityHidden(true)
    }
}

/// Everyone the Email clients tool would write to, picked when the sheet opens.
private struct BlastAudience: Identifiable {
    let id = UUID()
    let ids: [UUID]
}

struct ToolsView: View {
    @Environment(AppModel.self) private var model
    /// Opens a screen of the shell (Settings from the gear).
    let openScreen: (ShellScreen) -> Void
    let openRoute: () -> Void
    let openAssistant: () -> Void
    /// A tool to open as soon as the tab shows (a tapped request notification). Cleared once opened.
    @Binding var pendingTool: ToolID?
    @State private var search = ""
    @State private var path: [ToolID] = []
    @State private var showSeasonLinks = false
    @State private var upgrade = false
    @State private var blastAudience: BlastAudience?
    @State private var showBlastUpgrade = false
    /// A locked tool that was tapped: its upsell card (phase 9).
    @State private var lockedFeature: Feature?

    var body: some View {
        NavigationStack(path: $path) {
            list
                .hideNavBar()
                .navigationDestination(for: ToolID.self) { destination($0) }
        }
        .sheet(isPresented: $upgrade) { PlanPaywallSheet() }
        .onChange(of: upgrade) { _, open in if !open { FeedbackCenter.shared.record(.paywallDismissed) } }
        .sheet(isPresented: $showSeasonLinks) { SeasonLinksSheet() }
        .sheet(item: $blastAudience) { ClientBlastSheet(customerIDs: $0.ids, audienceName: "All clients") }   // ClientBlastViews.swift
        .sheet(isPresented: $showBlastUpgrade) { BlastUpgradeSheet() }
        .sheet(item: $lockedFeature, onDismiss: { FeedbackCenter.shared.record(.paywallDismissed) }) { PlanUpsellSheet(feature: $0) }
        .onChange(of: pendingTool, initial: true) {
            guard let tool = pendingTool else { return }
            pendingTool = nil
            path = [tool]
        }
        .onAppear {
            // Debug screenshots: the Requests screen now lives here.
            if ScreenshotMode.shot == "requests", path.isEmpty { path = [.requests] }
        }
    }

    private var groups: [ToolGroup] { model.data.toolSections(search: search) }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    Text("Tools").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if model.data.can(.manageSettings) {
                        CircleButton(icon: "gearshape.fill", label: "Settings") { openScreen(.settings) }
                    }
                }
                SearchField(prompt: "Search tools", text: $search)
                if groups.isEmpty {
                    EmptyCard(icon: "magnifyingglass", title: "No tools match", message: "Try another word, like invoice, route or photos.")
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        CapsLabel(text: group.section.title).padding(.leading, 6).accessibilityAddTraits(.isHeader)
                        Card(padding: 4) {
                            VStack(spacing: 0) {
                                ForEach(Array(group.tools.enumerated()), id: \.element.id) { index, tool in
                                    if index > 0 { Divider().overlay(Look.stroke).padding(.leading, 82) }
                                    row(tool)
                                }
                            }
                        }
                    }
                }
                if search.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        CapsLabel(text: "Help").padding(.leading, 6).accessibilityAddTraits(.isHeader)
                        Card(padding: 4) { VStack(spacing: 0) { FeedbackEntryRows(source: .tools, screen: "Tools", toolStyle: true) } }   // FeedbackViews.swift
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, Look.tabBarClearance)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(ScreenshotMode.anchor)   // nil in normal use; debug screenshots can start part-way down
        .scrollDismissesKeyboard(.interactively)
        .background(PageBackdrop())
    }

    private func row(_ tool: ToolInfo) -> some View {
        let locked = ToolCatalog.isLocked(tool) { model.canUse($0) }
        let badge = tool.id == .requests ? model.data.pendingRequestCount : 0
        return Button { open(tool, locked: locked) } label: {
            HStack(spacing: 14) {
                ToolIcon(icon: tool.id.icon, tint: tool.id.tint)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(tool.title).font(.headline).foregroundStyle(.primary)
                        if locked, let tier = tool.feature.map(Entitlements.requiredTier(for:)) {
                            Label(tier.displayName, systemImage: "lock.fill").labelStyle(.titleAndIcon)
                                .font(.caption2.weight(.bold)).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.purple, in: Capsule())
                        }
                    }
                    Text(tool.detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                if badge > 0 {
                    Text("\(badge)").font(.footnote.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(Color.red, in: Capsule())
                }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(tool, locked: locked, badge: badge))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(locked ? "Opens the plans to upgrade." : "")
    }

    private func accessibilityText(_ tool: ToolInfo, locked: Bool, badge: Int) -> String {
        var parts = [tool.title, tool.detail]
        if badge > 0 { parts.append("\(badge) waiting") }
        if locked, let tier = tool.feature.map(Entitlements.requiredTier(for:)) { parts.append("Locked, comes with \(tier.displayName)") }
        return parts.joined(separator: ". ")
    }

    private func open(_ tool: ToolInfo, locked: Bool) {
        if locked {
            FeedbackCenter.shared.record(.lockedFeatureTapped(tool.id.rawValue))   // FeedbackViews.swift
            // A short card on what the feature does and which plan has it (PlanGateViews.swift), with the plans one tap on.
            if let f = tool.feature { lockedFeature = f } else { upgrade = true }
            return
        }
        switch tool.id {
        case .route: openRoute()
        case .assistant: openAssistant()
        case .seasonLinks: showSeasonLinks = true
        case .emailBlast: blastAudience = BlastAudience(ids: ClientBlast.audience(data: model.data, now: Date()))
        default: path.append(tool.id)
        }
    }

    // MARK: destinations

    @ViewBuilder private func destination(_ id: ToolID) -> some View {
        switch id {
        case .visits: titled(id) { TodayView() }
        case .proof: titled(id) { ProofView() }
        case .timeClock: titled(id) { TimeClockView() }
        case .storm: titled(id) { StormView() }
        case .weather: titled(id) { WeatherView(openSettings: { openScreen(.settings) }) }
        case .quotes: titled(id) { QuotesView() }
        case .invoices: pushed(InvoicesView())
        case .transactions: pushed(TransactionsView())          // TransactionsView.swift
        case .expenses: pushed(ProfitView())
        case .revenue: pushed(RevenueView())
        case .reports: pushed(ReportsView())
        case .jobCosts: pushed(JobCostsView())
        case .prices: card(id) { ServicePricesCard() }          // QuickInvoiceViews.swift
        case .pricingGuide: pushed(PricingGuideView())          // PricingGuideViews.swift
        case .requests: pushed(RequestsView())
        case .reviews: card(id) { ReviewSettingsCard() }        // ReviewRequestViews.swift
        case .importClients: pushed(CustomersView())
        case .team, .permissions: pushed(TeamView())
        case .timesheets: pushed(TimesheetsView())
        case .website: card(id) { EmbedSettingsCard() }         // EmbedSettingsCard.swift
        case .subscription: pushed(SubscriptionView())
        case .taxCurrency: pushed(TaxCurrencySettingsView())    // TaxCurrencySettingsView.swift
        case .whatsNew: pushed(WhatsNewView(notes: ReleaseNotes.all))   // WhatsNewView.swift
        case .route, .assistant, .seasonLinks, .emailBlast: EmptyView()      // opened over everything, never pushed
        }
    }

    /// A screen pushed from the list, with the round back button.
    private func pushed<V: View>(_ view: V) -> some View {
        view.environment(\.embeddedInStack, true).circleBack().pageBackground()
    }

    /// A screen that has no big title of its own gets the tool's.
    private func titled<V: View>(_ id: ToolID, @ViewBuilder _ view: () -> V) -> some View {
        let info = ToolCatalog.info(id)
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                ToolIcon(icon: id.icon, tint: id.tint)
                Text(info.title).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
            view()
        }
        .environment(\.embeddedInStack, true).circleBack().pageBackground()
    }

    /// A tool that is one card of settings gets a page of its own.
    private func card<V: View>(_ id: ToolID, @ViewBuilder _ view: () -> V) -> some View {
        let info = ToolCatalog.info(id)
        return AppPage(title: info.title, icon: id.icon) { view() }
            .environment(\.embeddedInStack, true).circleBack().pageBackground()
    }
}
#endif
