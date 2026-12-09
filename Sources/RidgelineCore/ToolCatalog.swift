import Foundation

/// The Tools tab: every screen the app has that is not one of the other tabs, grouped so an owner can find it.
/// Only screens that really exist are listed; each id maps to one screen in the app (RidgelineUI/ToolsView.swift).
public enum ToolSection: String, CaseIterable, Sendable {
    case field, money, clients, business

    public var title: String {
        switch self {
        case .field: return "In the field"
        case .money: return "Money"
        case .clients: return "Clients"
        case .business: return "Business"
        }
    }
}

public enum ToolID: String, CaseIterable, Sendable {
    // In the field
    case route, visits, proof, timeClock, storm, weather
    // Money
    case invoices, transactions, quotes, expenses, revenue, reports, jobCosts, prices, pricingGuide, taxCurrency
    // Clients
    case requests, emailBlast, seasonLinks, reviews, importClients
    // Business
    case team, permissions, timesheets, website, assistant, whatsNew, subscription
}

public struct ToolInfo: Identifiable, Equatable, Sendable {
    public let id: ToolID
    public let section: ToolSection
    public let title: String
    /// One plain line under the title.
    public let detail: String
    /// What a team member needs to see it. Nil: anyone who may see the tool at all.
    public let permission: Permission?
    /// Team members (not the owner) see it when they have `permission`. Money, team and settings tools are owner-only.
    public let crewVisible: Bool
    /// The plan feature it needs. When the plan lacks it, the row shows a lock and opens the upgrade screen.
    public let feature: Feature?
    /// Extra words the search box matches.
    public let keywords: [String]

    public init(_ id: ToolID, _ section: ToolSection, _ title: String, _ detail: String, permission: Permission? = nil,
                crewVisible: Bool = false, feature: Feature? = nil, keywords: [String] = []) {
        self.id = id
        self.section = section
        self.title = title
        self.detail = detail
        self.permission = permission
        self.crewVisible = crewVisible
        self.feature = feature
        self.keywords = keywords
    }
}

/// One section of the Tools tab with the tools left in it.
public struct ToolGroup: Identifiable, Equatable, Sendable {
    public let section: ToolSection
    public let tools: [ToolInfo]
    public var id: ToolSection { section }
}

public enum ToolCatalog {
    public static let all: [ToolInfo] = [
        ToolInfo(.route, .field, "Route planner", "Put today's stops in the best order, then drive them turn by turn",
                 crewVisible: true, keywords: ["drive", "map", "directions", "navigation", "smart route"]),
        ToolInfo(.visits, .field, "Log visits", "Check off today's stops as you finish them",
                 permission: .logVisits, crewVisible: true, keywords: ["today", "done", "check in"]),
        ToolInfo(.proof, .field, "Proof of service", "Time-stamped photos that show the job was done",
                 permission: .logVisits, crewVisible: true, keywords: ["photo", "camera", "dispute"]),
        ToolInfo(.timeClock, .field, "Time clock", "Clock in and out, and see your hours",
                 permission: .useTimeClock, crewVisible: true, keywords: ["hours", "punch", "shift", "pin"]),
        ToolInfo(.storm, .field, "Storm planner", "Plan a snowfall, run the route and bill it after",
                 permission: .editJobs, crewVisible: true, keywords: ["snow", "plow", "event", "salt"]),
        ToolInfo(.weather, .field, "Weather", "Forecast, alerts and when to plow, salt or mow",
                 crewVisible: true, keywords: ["forecast", "snow", "rain", "alert"]),

        ToolInfo(.invoices, .money, "Invoices", "Bill clients and see what is paid and what is late",
                 permission: .viewRevenue, keywords: ["bill", "payment", "owe", "paid"]),
        ToolInfo(.transactions, .money, "Transactions", "Every payment, expense and crew pay in one list",
                 permission: .viewRevenue, keywords: ["payments", "ledger", "money in", "money out", "history", "cash", "check"]),
        ToolInfo(.quotes, .money, "Quotes", "Price a job and send it for a yes",
                 permission: .viewQuotes, keywords: ["estimate", "bid", "price"]),
        ToolInfo(.expenses, .money, "Expenses and profit", "Log fuel, salt and other costs, and see what you keep",
                 permission: .viewRevenue, keywords: ["costs", "receipt", "spend", "profit"]),
        ToolInfo(.revenue, .money, "Revenue", "Money in this month and who still owes you",
                 permission: .viewRevenue, keywords: ["income", "sales", "money"]),
        ToolInfo(.reports, .money, "Reports", "Billed, paid, tax, storms, jobs and clients by period",
                 permission: .viewRevenue, keywords: ["charts", "totals", "tax", "tips", "discounts", "stats", "season"]),
        ToolInfo(.jobCosts, .money, "Job costs", "See which sites make money and which do not",
                 permission: .viewRevenue, keywords: ["margin", "sites"]),
        ToolInfo(.prices, .money, "Services and prices", "Save the services you sell so invoices fill in fast",
                 permission: .viewRevenue, keywords: ["items", "price list", "rates"]),
        // On every plan: no feature, so it is never locked.
        ToolInfo(.pricingGuide, .money, "Pricing guide", "Market prices for snow and lawn work, and how to set yours",
                 permission: .viewRevenue, keywords: ["rates", "how much", "charge", "market", "learn", "calculator", "margin", "estimate"]),
        ToolInfo(.taxCurrency, .money, "Tax and currency", "Sales tax, your tax ID and the currency you bill in",
                 permission: .manageSettings, keywords: ["vat", "gst", "hst", "sales tax", "exempt", "dollars", "euro"]),

        ToolInfo(.requests, .clients, "Requests", "What clients asked for on their own page",
                 permission: .viewRequests, crewVisible: true, keywords: ["inbox", "leads", "ask", "thanks"]),
        ToolInfo(.emailBlast, .clients, "Email clients", "Send one email to every client who agreed to get email",
                 permission: .editClients, feature: .clientBroadcasts, keywords: ["blast", "newsletter", "announce", "message", "marketing"]),
        ToolInfo(.seasonLinks, .clients, "Winter page links", "Send each client their private page for the season",
                 permission: .editClients, feature: .clientPages, keywords: ["portal", "text", "message", "link"]),
        ToolInfo(.reviews, .clients, "Review requests", "Ask happy clients for a Google review",
                 permission: .manageSettings, keywords: ["google", "yelp", "stars", "rating"]),
        ToolInfo(.importClients, .clients, "Import clients", "Bring in clients from a spreadsheet or your contacts",
                 permission: .editClients, feature: .importClients, keywords: ["csv", "spreadsheet", "contacts", "export"]),

        ToolInfo(.team, .business, "Team", "Add your crew, give each a login and set what they can do",
                 permission: .viewTeam, keywords: ["employees", "crew", "staff"]),
        ToolInfo(.permissions, .business, "Custom permissions", "Choose exactly what each person can see and change",
                 permission: .manageTeam, feature: .rolesAndReports, keywords: ["roles", "access"]),
        ToolInfo(.timesheets, .business, "Timesheets", "Everyone's hours, ready for payroll",
                 permission: .viewTeam, keywords: ["payroll", "hours", "wages"]),
        ToolInfo(.website, .business, "Website and tracker", "Put a live plow tracker and tips box on your website",
                 permission: .manageSettings, feature: .clientPages, keywords: ["embed", "wix", "squarespace", "wordpress"]),
        ToolInfo(.assistant, .business, "Ask Bob", "Your AI assistant: add a job, find a client, plan a day",
                 crewVisible: true, keywords: ["ai", "assistant", "bob", "chat", "help", "ask"]),
        ToolInfo(.whatsNew, .business, "What's new", "The latest changes to the app, in plain words",
                 crewVisible: true, keywords: ["updates", "release", "changes", "news"]),
        ToolInfo(.subscription, .business, "Subscription", "Your plan, the free trial, the Winter pass and upgrades",
                 keywords: ["plan", "billing", "upgrade", "solo", "crew", "winter pass", "free"]),
    ]

    /// What a subcontractor's Tools tab lists, at most (each still needs its permission).
    public static let subcontractorTools: Set<ToolID> = [.route, .visits, .proof, .timeClock, .weather, .whatsNew]

    public static func info(_ id: ToolID) -> ToolInfo { all.first { $0.id == id }! }

    /// Whether this person sees the tool. The owner sees every tool; a team member sees only crew tools they have permission for.
    public static func isVisible(_ tool: ToolInfo, isOwner: Bool, can: (Permission) -> Bool) -> Bool {
        if isOwner { return true }
        guard tool.crewVisible else { return false }
        return tool.permission.map(can) ?? true
    }

    /// Whether the plan lacks the tool's feature. A locked tool is still listed, with a lock, and opens the upgrade screen.
    public static func isLocked(_ tool: ToolInfo, canUse: (Feature) -> Bool) -> Bool {
        tool.feature.map { !canUse($0) } ?? false
    }

    /// True when the search text is empty or matches the title, the line under it, a keyword or the section.
    public static func matches(_ tool: ToolInfo, search: String) -> Bool {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        let haystack = [tool.title, tool.detail, tool.section.title] + tool.keywords
        return haystack.contains { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The tools this person sees, in section order, filtered by the search box. Sections with nothing left are dropped.
    public static func sections(isOwner: Bool, can: (Permission) -> Bool, search: String = "") -> [ToolGroup] {
        // Team members see their field tools first; the owner sees money first, the way the business runs.
        let order: [ToolSection] = isOwner ? [.money, .field, .clients, .business] : [.field, .clients, .business, .money]
        return order.compactMap { section in
            let tools = all.filter { $0.section == section && isVisible($0, isOwner: isOwner, can: can) && matches($0, search: search) }
            return tools.isEmpty ? nil : ToolGroup(section: section, tools: tools)
        }
    }
}

extension AppData {
    /// The Tools tab for whoever is signed in.
    public func toolSections(search: String = "") -> [ToolGroup] {
        let groups = ToolCatalog.sections(isOwner: isOwnerSession, can: { can($0) }, search: search)
        guard isSubcontractorSession else { return groups }
        // A subcontractor gets only the field tools for the stops sent to them (FeatureAccess.swift).
        return groups.compactMap { g in
            let tools = g.tools.filter { ToolCatalog.subcontractorTools.contains($0.id) }
            return tools.isEmpty ? nil : ToolGroup(section: g.section, tools: tools)
        }
    }

    /// Requests waiting for an answer: the badge on the Tools tab now that Requests lives there.
    public var pendingRequestCount: Int {
        guard can(.viewRequests) else { return 0 }
        return serviceRequests.filter { $0.status == .pending && $0.kind != .thanks }.count
    }
}
