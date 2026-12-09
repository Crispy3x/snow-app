#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

enum ShellTab: String, CaseIterable, Identifiable {
    case home, calendar, jobs, clients, tools
    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "Home"
        case .calendar: return "Calendar"
        case .jobs: return "Jobs"
        case .clients: return "Clients"
        case .tools: return "Tools"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .calendar: return "calendar"
        case .jobs: return "briefcase"
        case .clients: return "person.2"
        case .tools: return "square.grid.2x2"
        }
    }
    var selectedIcon: String {
        switch self {
        case .home: return "house.fill"
        case .calendar: return "calendar"
        case .jobs: return "briefcase.fill"
        case .clients: return "person.2.fill"
        case .tools: return "square.grid.2x2.fill"
        }
    }
}

/// Screens opened from the menu. They show on their own with a Home button to come back.
enum ShellScreen: String, Identifiable {
    case quotes, team, revenue, storm, visits, timeClock, proof, settings, profile, subscription, fieldWork, business, profit, weather
    var id: String { rawValue }
    /// Pages keep the Menu bar and the tab bar. The others open on their own with a round back button.
    var isPage: Bool {
        switch self {
        case .quotes, .team, .revenue, .storm, .visits, .timeClock, .proof, .fieldWork, .business, .profit, .weather: return true
        case .settings, .profile, .subscription: return false
        }
    }
    var title: String {
        switch self {
        case .quotes: return "Quotes"
        case .team: return "Team"
        case .revenue: return "Revenue"
        case .storm: return "Storm planner"
        case .visits: return "Log visits"
        case .timeClock: return "Time clock"
        case .proof: return "Proof of service"
        case .settings: return "Settings"
        case .profile: return "Profile"
        case .subscription: return "Subscription"
        case .fieldWork: return "Field work"
        case .business: return "Business"
        case .profit: return "Profit"
        case .weather: return "Weather"
        }
    }
    var icon: String {
        switch self {
        case .quotes: return "doc.text"
        case .team: return "person.2.badge.gearshape"
        case .revenue: return "dollarsign.circle"
        case .storm: return "cloud.snow"
        case .visits: return "checkmark.circle"
        case .timeClock: return "clock"
        case .proof: return "checkmark.seal"
        case .settings: return "gearshape"
        case .profile: return "person.crop.circle"
        case .subscription: return "creditcard"
        case .fieldWork: return "snowflake"
        case .business: return "briefcase"
        case .profit: return "chart.pie"
        case .weather: return "cloud.sun"
        }
    }
}

/// Where a menu entry leads.
private enum MenuTarget: Hashable {
    case tab(ShellTab)
    case screen(ShellScreen)
}

private struct MenuEntry: Identifiable {
    let target: MenuTarget
    let title: String
    let icon: String
    var id: String { title }
}

/// The signed-in app: a top bar with Menu and Notifications, the five main screens on a floating tab bar,
/// a side menu for everything else, and the Smart route button.
struct MainShell: View {
    @Environment(AppModel.self) private var model
    @State private var tab: ShellTab = .home
    @State private var screen: ShellScreen?
    @State private var menuOpen = false
    @State private var showNotifications = false
    @State private var showSmartRoute = false
    @State private var showSavedRoutes = false   // SavedRoutesViews.swift, from the What's New card
    @State private var driveShot: DriveRequest?   // screenshots only: Drive mode (DriveModeView.swift)
    @State private var showAssistant = false
    @State private var showTutorial = false
    @State private var tutorialChecked = false
    @State private var tutorialRequired = false
    @State private var pendingTool: ToolID?   // a tool the Tools tab opens next (a tapped request notification)

    private var role: SessionRole { model.data.isOwnerSession ? .owner : .employee }

    private var tabs: [ShellTab] {
        // A subcontractor: their routes on Home, field tools in Tools. No calendar, jobs or clients (FeatureAccess.swift).
        if model.data.isSubcontractorSession { return [.home, .tools] }
        return ShellTab.allCases.filter { t in
            switch t {
            case .home, .calendar, .jobs: return true
            case .clients: return model.data.can(.viewClients)
            case .tools: return true   // ToolsView.swift: everything else, Requests included
            }
        }
    }

    /// A short menu: the tab bar already has Home, Calendar, Jobs, Clients and Tools, so the menu only groups the rest.
    private var menuEntries: [MenuEntry] {
        var out: [MenuEntry] = []
        let d = model.data
        if d.can(.logVisits) || d.can(.useTimeClock) || d.can(.editJobs) {
            out.append(MenuEntry(target: .screen(.fieldWork), title: "Field work", icon: "snowflake"))
        }
        if d.can(.viewQuotes) || d.can(.viewRevenue) || d.can(.viewTeam) {
            out.append(MenuEntry(target: .screen(.business), title: "Business", icon: "briefcase"))
        }
        out.append(MenuEntry(target: .screen(.weather), title: "Weather", icon: "cloud.sun"))   // everyone: crews check it too
        if d.can(.manageSettings) || d.isOwnerSession { out.append(MenuEntry(target: .screen(.settings), title: "Settings", icon: "gearshape")) }
        return out
    }

    private var notificationCount: Int { Notifications.badgeCount(for: model.data, now: Date()) }

    /// Orange while a storm is running and Home is showing; the accent everywhere else.
    private var homeGlow: PageGlow { screen == nil && tab == .home && model.data.activeStormRun != nil ? .storm : .accent }

    private var companyName: String {
        let n = model.data.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Ridgeline Ops" : n
    }

    var body: some View {
        ZStack {
            // The paywall's glow at the top of every page: orange on Home while a storm is running.
            PageBackdrop(glow: homeGlow)
            VStack(spacing: 0) {
                StatusBanners()
                if let screen, !screen.isPage {
                    SecondaryScreen(screen: screen) { self.screen = nil }
                } else {
                    topBar
                    if let screen { PageScreen(screen: screen) { self.screen = $0 } } else { content.environment(\.pageGlow, homeGlow) }
                }
            }
            VStack {
                Spacer()
                // The assistant button sits beside the tab bar, so it never covers a button on the page.
                if screen == nil || screen?.isPage == true {
                    HStack(spacing: 10) {
                        FloatingTabBar(tabs: tabs, selection: screen == nil ? tab : nil) { picked in screen = nil; tab = picked }
                        if !model.data.isSubcontractorSession { SparkleButton { showAssistant = true } }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 10).padding(.top, 8)
                }
            }
            if menuOpen {
                SideMenu(entries: menuEntries, tab: tab, screen: screen, onSelect: select, onProfile: { menuOpen = false; screen = .profile },
                         onSignOut: { menuOpen = false; model.signOutOfApp() }, onClose: { menuOpen = false })
                    .transition(.move(edge: .leading))
                    .zIndex(2)
            }
            if showTutorial {
                TutorialView(role: role, required: tutorialRequired) { finishTutorial() }.zIndex(3)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: menuOpen)
        .animation(.easeInOut(duration: 0.2), value: showTutorial)
        .sheet(isPresented: $showNotifications) {
            NotificationsSheet { item in
                showNotifications = false
                openFromNotification(item)
            }
        }
        .routePlannerCover(isPresented: $showSmartRoute)   // RoutePlannerView.swift
        .driveModeCover(item: $driveShot)
        .sheet(isPresented: $showAssistant) { AssistantView() }
        .sheet(isPresented: $showSavedRoutes) { SavedRoutesSheet() }
        .activityRouting(openWeather: openWeather)          // ActivityNotifier.swift: a tapped client or weather notification
        .whatsNewSheet(blocked: !tutorialChecked || showTutorial, open: openWhatsNew)   // WhatsNewView.swift: once after an update
        .feedbackPrompts(screen: screen?.title ?? tab.title,       // FeedbackViews.swift: the feedback card and the trouble banner
                         covered: menuOpen || showTutorial || showNotifications || showAssistant || showSmartRoute || driveShot != nil)
        .onAppear {
            guard !tutorialChecked else { return }
            tutorialChecked = true
            if !model.hasSeenTutorial(role) { tutorialRequired = true; showTutorial = true }
            applyScreenshotMode()
            // A route left running when the app closed opens again (DriveModeView.swift).
            if ScreenshotMode.shot == nil, let run = RouteRunStore.resumable { driveShot = DriveRequest(day: run.date, savedRouteID: run.savedRouteID) }
        }
    }

    /// Debug builds only: opens the screen named by the `-uiShot` launch argument (see ScreenshotMode.swift).
    private func applyScreenshotMode() {
        guard let shot = ScreenshotMode.shot else { return }
        switch shot {
        case "menu": menuOpen = true
        case "assistant", "aiRoute": showAssistant = true
        case "route", "routeMap", "routeList", "savedRoutes": showSmartRoute = true
        case "drive", "driveSummary", "driveHere", "driveDetails", "driveBreak", "driveOffice": driveShot = DriveRequest(day: Date())
        case "notifications": showNotifications = true
        case "notificationSettings": screen = .settings      // NotificationSettingsView.swift opens the screen from there
        default:
            if shot == "requests" { tab = .tools } else if let t = ShellTab(rawValue: shot) { tab = t } else if let s = ShellScreen(rawValue: shot) { screen = s }
        }
    }

    // MARK: pieces

    /// Menu, the brand tile with the company name, and Notifications, clear over the glow like the paywall's top bar.
    private var topBar: some View {
        HStack(spacing: 12) {
            RoundIconButton(icon: "line.3.horizontal", label: "Menu") { menuOpen = true }
            HStack(spacing: 10) {
                PaywallBrandTile(size: 36)
                Text(companyName).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            RoundIconButton(icon: "bell", label: "Notifications", badge: notificationCount) { showNotifications = true }
        }
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 6)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .home where model.data.isSubcontractorSession:
            SubHomeView()   // SubcontractorViews.swift
        case .home:
            HomeView(startTour: { tutorialRequired = false; showTutorial = true }, openScreen: { screen = $0 }, openSmartRoute: { showSmartRoute = true })
        case .calendar: CalendarTabView()
        case .jobs: JobsTabView()
        case .clients: ClientsTabView()
        case .tools: ToolsView(openScreen: { screen = $0 }, openRoute: { showSmartRoute = true }, openAssistant: { showAssistant = true }, pendingTool: $pendingTool)
        }
    }

    // MARK: actions

    private func select(_ target: MenuTarget) {
        menuOpen = false
        switch target {
        case .tab(let t): screen = nil; tab = t
        case .screen(let s): screen = s
        }
    }

    private func finishTutorial() {
        showTutorial = false
        tutorialRequired = false
        model.markTutorialSeen(role)
    }

    /// A What's New card's link (RidgelineCore/ReleaseNotes.swift).
    private func openWhatsNew(_ destination: ReleaseNote.Destination) {
        switch destination {
        case .weather: openWeather()
        case .routePlanner: screen = nil; showSmartRoute = true
        case .notificationSettings: screen = .settings
        case .timeClock: screen = .timeClock
        case .assistant: showAssistant = true
        case .savedRoutes: screen = nil; showSavedRoutes = true
        }
    }

    /// The Weather screen when there is one, otherwise the storm planner.
    private func openWeather() {
        screen = ShellScreen(rawValue: "weather") ?? .storm
    }

    private func openFromNotification(_ item: AppNotification) {
        switch item.kind {
        case .request: screen = nil; if model.data.can(.viewRequests) { tab = .tools; pendingTool = .requests }
        case .invoice: if model.data.can(.viewRevenue) { screen = .revenue }
        case .job: screen = nil; tab = .home
        case .trial: if model.data.can(.viewRevenue) { screen = .revenue }
        case .team: if model.data.can(.viewTeam) { screen = .team }
        case .client: if let id = item.customerID { ActivityCenter.shared.pendingOpen = .client(id) }
        case .weather: openWeather()
        }
    }
}

// MARK: - Banners shown above everything

struct StatusBanners: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if model.previewingEmployee, let member = model.data.currentMember {
                HStack {
                    Text("Previewing as \(member.name)").font(.footnote.bold())
                    Spacer()
                    CompactPillButton(title: "Exit preview") { model.exitPreview() }
                }
                .padding(8).background(.orange.opacity(0.25))
            }
            if let notice = model.loadNotice {
                VStack(spacing: 4) {
                    Text(notice).font(.footnote)
                    if !model.savingIsBlocked {
                        CompactPillButton(title: "Dismiss") { model.dismissLoadNotice() }
                    }
                    if model.data.isOwnerSession { RestoreEarlierCopyButton(compact: true) }   // SavedCopiesSheet.swift
                }
                .frame(maxWidth: .infinity).padding(6).background(.red.opacity(0.2))
            }
            if let problem = model.saveError {
                Text(problem).font(.footnote).frame(maxWidth: .infinity).padding(6).background(.red.opacity(0.2))
            }
            if let note = model.notice {
                HStack {
                    Text(note).font(.footnote)
                    Spacer()
                    CompactPillButton(title: "OK") { model.notice = nil }
                }
                .padding(8).background(.green.opacity(0.15))
            }
            SubscriptionBanner()
        }
    }
}

// MARK: - Floating tab bar and Smart route button

struct FloatingTabBar: View {
    let tabs: [ShellTab]
    /// The highlighted tab. Nil on a page that is not one of the tabs.
    let selection: ShellTab?
    let onSelect: (ShellTab) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let tint = Theme.accent(model.data.profile.accentColor)
        let waiting = model.data.pendingRequestCount
        HStack(spacing: 4) {
            ForEach(tabs) { t in
                Button { onSelect(t) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: selection == t ? t.selectedIcon : t.icon).font(.system(size: 19, weight: .medium)).frame(height: 22)
                            .overlay(alignment: .topTrailing) { if t == .tools, waiting > 0 { TabBadge(count: waiting) } }   // requests waiting
                        Text(t.title).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(selection == t ? tint : Color.secondary)
                    .padding(.horizontal, 2).padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(selection == t ? tint.opacity(0.18) : Color.clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t == .tools && waiting > 0 ? "\(t.title), \(waiting) request\(waiting == 1 ? "" : "s") waiting" : t.title)
                .accessibilityAddTraits(selection == t ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Look.card.opacity(0.85), in: Capsule())
        .overlay(Capsule().stroke(Look.stroke, lineWidth: 1))
    }
}

/// The small red count on a tab icon.
private struct TabBadge: View {
    let count: Int
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 17)
            .background(Color.red, in: Capsule())
            .offset(x: 10, y: -6)
            .accessibilityHidden(true)
    }
}

/// The round purple button that opens the assistant.
struct SparkleButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "sparkles").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Look.sparkle, in: Circle())
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Assistant")
    }
}

// MARK: - Side menu

private struct SideMenu: View {
    @Environment(AppModel.self) private var model
    let entries: [MenuEntry]
    let tab: ShellTab
    let screen: ShellScreen?
    let onSelect: (MenuTarget) -> Void
    let onProfile: () -> Void
    let onSignOut: () -> Void
    let onClose: () -> Void

    private var workspace: String {
        guard model.data.isOwnerSession else { return "TEAM MEMBER" }
        switch model.subscriptionState {
        case .active(let tier): return "\(tier.displayName.uppercased()) WORKSPACE"
        case .trial: return "FREE TRIAL"
        case .free: return "FREE PLAN"
        }
    }

    private var title: String {
        if let m = model.data.currentMember { return m.name }
        let n = model.data.companyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Ridgeline Ops" : n
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture(perform: onClose)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Button(action: onProfile) {
                        HStack(spacing: 14) {
                            PaywallBrandTile(size: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title).font(.title3.bold()).foregroundStyle(.primary).lineLimit(1)
                                Text(workspace).font(.caption.weight(.semibold)).tracking(1.5).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    RoundIconButton(icon: "xmark", label: "Close menu", action: onClose)
                }
                .padding(.bottom, 18)
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(entries) { entry in
                            let selected = isSelected(entry.target)
                            Button { onSelect(entry.target) } label: {
                                HStack(spacing: 14) {
                                    IconTile(icon: entry.icon, tint: selected ? .white : Theme.accent(model.data.profile.accentColor), size: 46)
                                        .background(selected ? Theme.accent(model.data.profile.accentColor) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                                    Text(entry.title).font(.title3.weight(.medium))
                                        .foregroundStyle(selected ? Theme.accent(model.data.profile.accentColor) : .primary)
                                    Spacer()
                                }
                                .padding(8)
                                .background(selected ? Look.card : .clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button(action: onSignOut) {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right").font(.title3).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).padding(.top, 12).padding(.leading, 8)
            }
            .padding(20)
            .frame(width: 330)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(PageBackdrop(glow: .accent))
            .overlay(alignment: .trailing) { Rectangle().fill(Look.stroke).frame(width: 1).ignoresSafeArea() }
        }
    }

    private func isSelected(_ target: MenuTarget) -> Bool {
        switch target {
        case .tab(let t): return screen == nil && tab == t
        case .screen(let s): return screen == s
        }
    }
}

// MARK: - Screens from the menu

/// A screen that opens on its own: a round back button and a centred title, like Subscription.
private struct SecondaryScreen: View {
    let screen: ShellScreen
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScreenTopBar(title: screen == .subscription ? screen.title : "", onBack: onClose)
                destination.pageBackground()
            }
            .background(PageBackdrop(glow: .accent))
            .environment(\.embeddedInStack, true)
            .hideNavBar()
        }
    }

    @ViewBuilder private var destination: some View {
        switch screen {
        case .settings: SettingsView()
        case .profile: ProfileView()
        case .subscription: SubscriptionView()
        default: EmptyView()
        }
    }
}

/// A page from the menu. It keeps the Menu bar and the tab bar, and starts with the same big title the tabs have.
private struct PageScreen: View {
    let screen: ShellScreen
    /// Opens another screen from this one (the Weather screen's "Set it in Settings").
    var open: (ShellScreen) -> Void = { _ in }

    var body: some View {
        NavigationStack {
            content
                .background(PageBackdrop(glow: .accent))
                .environment(\.embeddedInStack, true)
                .hideNavBar()
        }
    }

    @ViewBuilder private var content: some View {
        switch screen {
        case .team: TeamView()
        case .revenue: RevenueView()
        case .fieldWork: MenuHub(screen: screen, items: fieldItems)
        case .business: MenuHub(screen: screen, items: businessItems)
        case .profit: ProfitView()   // ExpensesViews.swift
        case .timeClock: TimeClockView()   // its own hero, with how many are on the clock
        default:
            VStack(spacing: 0) {
                ScreenHeader(icon: screen.icon, title: screen.title, trailing: "")
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                existing.pageBackground()
            }
        }
    }

    @Environment(AppModel.self) private var model

    private var fieldItems: [HubItem] {
        let d = model.data
        var out: [HubItem] = []
        if d.can(.logVisits) { out.append(HubItem(title: "Log visits", icon: "checkmark.circle", tint: .green, screen: .visits)) }
        if d.can(.logVisits) { out.append(HubItem(title: "Proof of service", icon: "checkmark.seal", tint: .teal, screen: .proof)) }
        if d.can(.useTimeClock) { out.append(HubItem(title: "Time clock", icon: "clock", tint: .orange, screen: .timeClock)) }
        if d.can(.editJobs) { out.append(HubItem(title: "Storm planner", icon: "cloud.snow", tint: .blue, screen: .storm)) }
        return out
    }

    private var businessItems: [HubItem] {
        let d = model.data
        var out: [HubItem] = []
        if d.can(.viewQuotes) { out.append(HubItem(title: "Quotes", icon: "doc.text", tint: .indigo, screen: .quotes)) }
        if d.can(.viewRevenue) { out.append(HubItem(title: "Revenue", icon: "dollarsign.circle", tint: .green, screen: .revenue)) }
        if d.can(.viewRevenue) { out.append(HubItem(title: "Profit and expenses", icon: "chart.pie", tint: .orange, screen: .profit)) }
        if d.can(.viewTeam) { out.append(HubItem(title: "Team", icon: "person.2.badge.gearshape", tint: .purple, screen: .team)) }
        return out
    }

    @ViewBuilder private var existing: some View {
        switch screen {
        case .quotes: QuotesView()
        case .storm: StormView()
        case .visits: TodayView()
        case .timeClock: TimeClockView()
        case .proof: ProofView()
        case .weather: WeatherView(openSettings: { open(.settings) })   // WeatherView.swift
        default: EmptyView()
        }
    }
}

struct HubItem: Identifiable {
    let title: String
    let icon: String
    let tint: Color
    let screen: ShellScreen
    var id: String { title }
}

/// A menu entry that groups several screens: a big title and one card per screen, each opening on its own with a round back button.
private struct MenuHub: View {
    let screen: ShellScreen
    let items: [HubItem]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ScreenHeader(icon: screen.icon, title: screen.title, trailing: "")
                ForEach(items) { item in
                    NavigationLink { destination(item.screen) } label: {
                        Card(padding: 12) {
                            HStack(spacing: 14) {
                                IconTile(icon: item.icon, tint: item.tint, size: 48)
                                Text(item.title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, Look.tabBarClearance)
        }
        .background(PageBackdrop())
    }

    @ViewBuilder private func destination(_ s: ShellScreen) -> some View {
        Group {
            switch s {
            // These four have no hero of their own (the menu page and Tools give them one), so they get the same one here.
            case .visits: heroed(s) { TodayView() }
            case .proof: heroed(s) { ProofView() }
            case .timeClock: TimeClockView()
            case .storm: heroed(s) { StormView() }
            case .quotes: heroed(s) { QuotesView() }
            case .revenue: RevenueView()
            case .team: TeamView()
            case .profit: ProfitView()
            default: EmptyView()
            }
        }
        .environment(\.embeddedInStack, true)
        .circleBack()
        .pageBackground()
    }

    private func heroed<V: View>(_ s: ShellScreen, @ViewBuilder _ view: () -> V) -> some View {
        VStack(spacing: 0) {
            ScreenHeader(icon: s.icon, title: s.title, trailing: "")
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
            view()
        }
    }
}

// MARK: - Notifications

struct NotificationsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onSelect: (AppNotification) -> Void

    var body: some View {
        let items = Notifications.items(for: model.data, now: Date())
        VStack(spacing: 0) {
            SheetHeader(title: "Notifications") { dismiss() }
            AppPage(clearTabBar: false) {
                if items.isEmpty {
                    EmptyCard(icon: "checkmark.circle", title: "You are all caught up.", message: "New requests, invoices, jobs, client notes and tips, and weather alerts show up here.")
                }
                ForEach(items) { item in
                    Button { onSelect(item) } label: {
                        Card(padding: 12) {
                            HStack(spacing: 14) {
                                IconTile(icon: icon(item.kind), tint: tint(item.kind), size: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.title3.weight(.semibold)).foregroundStyle(.primary).multilineTextAlignment(.leading)
                                    Text(item.detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(PageBackdrop())
        .onAppear {
            // Client activity and weather seen here no longer count on the badge.
            guard ScreenshotMode.shot == nil else { return }
            model.data.activity.seenAt = Date()
            model.save()
        }
    }

    private func icon(_ k: AppNotification.Kind) -> String {
        switch k {
        case .request: return "tray.full.fill"
        case .invoice: return "doc.text.fill"
        case .job: return "briefcase.fill"
        case .trial: return "gift.fill"
        case .team: return "person.2.fill"
        case .client: return "hand.wave.fill"
        case .weather: return "cloud.snow.fill"
        }
    }
    private func tint(_ k: AppNotification.Kind) -> Color {
        switch k {
        case .request: return .orange
        case .invoice: return .red
        case .job: return .blue
        case .trial: return .purple
        case .team: return .teal
        case .client: return .pink
        case .weather: return .cyan
        }
    }
}
#endif
