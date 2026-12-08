import Foundation

// Ridgeline Ops Pro, phase 9: the ONE place that says what each plan costs, unlocks and allows.
//
// Change a limit, a feature or a placeholder price here and every screen, the paywall, the seat check and the tests follow.
// Prices charged are whatever App Store Connect says: the app shows Apple's price (StoreKit `displayPrice`) and uses the
// `fallback...` text below only while the App Store has not answered (no connection, products not approved yet).
//
// Plan matrix (also in the Phase 9 handoff of the plan):
//
// |                                   | Free        | Solo       | Crew       |
// |-----------------------------------|-------------|------------|------------|
// | Clients / properties              | 15 / 20     | no limit   | no limit   |
// | Saved routes                      | 1           | no limit   | no limit   |
// | Team members (employees + subs)   | owner only  | 1          | no limit   |
// | Clients, jobs, calendar           | yes         | yes        | yes        |
// | Route planner and Drive mode      | yes         | yes        | yes        |
// | Proof of service, verified weather| yes         | yes        | yes        |
// | Quotes and invoices               | yes         | yes        | yes        |
// | Storm planner, time clock         | yes         | yes        | yes        |
// | Client pages and website tracker  |             | yes        | yes        |
// | Card payments (Stripe)            |             | yes        | yes        |
// | Claim packet PDF                  |             | yes        | yes        |
// | Storm and property reports        |             | yes        | yes        |
// | Import clients (spreadsheet, contacts) |        | yes        | yes        |
// | QuickBooks Online sync            |             | yes        | yes        |
// | Storm dispatch, live board, crew map |          |            | yes        |
// | Automatic client emails, report queue |         |            | yes        |
// | Email blasts                      |             |            | yes        |
// | Subcontractors and their pay      |             |            | yes        |
// | Timesheet approval                |             |            | yes        |
// | Custom permissions per person     |             |            | yes        |
//
// Every new install gets the free trial (Crew, everything unlocked) first. When it ends with no purchase the business is
// on Free: nothing is deleted or locked away, records past a limit stay, and only adding more is stopped.
// The Winter pass is Crew paid once for one winter (an App Store non-renewing subscription); see `PlanSeasonPass`.

/// One plan the app offers.
public struct PlanDefinition: Equatable, Sendable {
    public let tier: PlanTier
    public let name: String
    /// One line under the name on the paywall.
    public let tagline: String
    /// Shown only until the App Store returns the real price. Nil for Free.
    public let fallbackMonthly: String?
    public let fallbackAnnual: String?
    public let limits: PlanLimits
    public let features: Set<Feature>
}

/// How much a plan allows. Nil means no limit.
public struct PlanLimits: Equatable, Sendable {
    /// Team members who are switched on: employees, office staff and subcontractors. The owner is never counted.
    public let seats: Int?
    public let clients: Int?
    public let properties: Int?
    public let savedRoutes: Int?

    public init(seats: Int?, clients: Int?, properties: Int?, savedRoutes: Int?) {
        self.seats = seats
        self.clients = clients
        self.properties = properties
        self.savedRoutes = savedRoutes
    }

    public static let unlimited = PlanLimits(seats: nil, clients: nil, properties: nil, savedRoutes: nil)

    public func limit(_ kind: PlanLimitKind) -> Int? {
        switch kind {
        case .seat: return seats
        case .client: return clients
        case .property: return properties
        case .savedRoute: return savedRoutes
        }
    }
}

/// Things a plan counts.
public enum PlanLimitKind: String, CaseIterable, Sendable {
    case seat, client, property, savedRoute

    public func noun(_ n: Int) -> String {
        switch self {
        case .seat: return n == 1 ? "team member" : "team members"
        case .client: return n == 1 ? "client" : "clients"
        case .property: return n == 1 ? "property" : "properties"
        case .savedRoute: return n == 1 ? "saved route" : "saved routes"
        }
    }
}

/// How an App Store product bills.
public enum PlanBilling: String, Codable, Sendable {
    case monthly, annual
    /// The Winter pass: one payment, does not renew.
    case season
}

/// An App Store product the app knows. `onSale` products are offered on the paywall; the others only keep the access of
/// people who bought them before (they still unlock their tier).
public struct PlanProduct: Equatable, Sendable {
    public let id: String
    public let tier: PlanTier
    public let billing: PlanBilling
    public let onSale: Bool
}

/// The Winter pass: Crew for one winter, paid once. Apple does not end a non-renewing subscription, so the app does:
/// a pass ends on the first `endMonth`/`endDay` (00:00 UTC, so the last full day is April 30) that is at least
/// `minimumDays` after it starts. A pass bought while another is still running starts when that one ends, so a second
/// pass bought mid-winter covers the next winter.
public struct PlanSeasonPass: Equatable, Sendable {
    public let productID: String
    public let name: String
    public let tier: PlanTier
    public let fallbackPrice: String
    public let endMonth: Int
    public let endDay: Int
    public let minimumDays: Int
}

public enum PlanConfig {
    public static let productPrefix = "com.supperwise.app"
    public static let trialDays = 14
    /// The plan the free trial unlocks.
    public static let trialTier: PlanTier = .crew

    /// Every plan, smallest first. Features of a smaller plan are repeated in the bigger ones (tests check it).
    public static let plans: [PlanDefinition] = [
        PlanDefinition(tier: .free, name: "Free", tagline: "A small route with proof of service and invoices.",
                       fallbackMonthly: nil, fallbackAnnual: nil,
                       limits: PlanLimits(seats: 0, clients: 15, properties: 20, savedRoutes: 1),
                       features: freeFeatures),
        PlanDefinition(tier: .solo, name: "Solo", tagline: "One operator, no caps on clients, properties or routes.",
                       fallbackMonthly: "$14.99", fallbackAnnual: "$149.99",
                       limits: PlanLimits(seats: 1, clients: nil, properties: nil, savedRoutes: nil),
                       features: freeFeatures.union(soloFeatures)),
        PlanDefinition(tier: .crew, name: "Crew", tagline: "Your whole crew and subs, storm dispatch and automatic emails.",
                       fallbackMonthly: "$39.00", fallbackAnnual: "$390.00",
                       limits: .unlimited,
                       features: Set(Feature.allCases)),
    ]

    static let freeFeatures: Set<Feature> = [.clientsAndJobs, .routePlanner, .proofOfService, .verifiedWeather,
                                             .invoicesAndQuotes, .stormPlanner, .timeClock]
    static let soloFeatures: Set<Feature> = [.clientPages, .cardPayments, .claimPacket, .opsReports, .importClients, .quickBooks]

    public static let seasonPass = PlanSeasonPass(productID: "\(productPrefix).crew.winter", name: "Winter pass", tier: .crew,
                                                  fallbackPrice: "$129.99", endMonth: 5, endDay: 1, minimumDays: 60)

    /// Every product id the app recognizes. The Solo and Crew subscriptions keep the ids first sold as Solo and Pro, so
    /// existing subscribers keep their subscription; old Max subscriptions still unlock Crew but are no longer offered.
    public static let products: [PlanProduct] = [
        PlanProduct(id: "\(productPrefix).solo.monthly", tier: .solo, billing: .monthly, onSale: true),
        PlanProduct(id: "\(productPrefix).solo.annual", tier: .solo, billing: .annual, onSale: true),
        PlanProduct(id: "\(productPrefix).pro.monthly", tier: .crew, billing: .monthly, onSale: true),
        PlanProduct(id: "\(productPrefix).pro.annual", tier: .crew, billing: .annual, onSale: true),
        PlanProduct(id: "\(productPrefix).max.monthly", tier: .crew, billing: .monthly, onSale: false),
        PlanProduct(id: "\(productPrefix).max.annual", tier: .crew, billing: .annual, onSale: false),
        PlanProduct(id: seasonPass.productID, tier: seasonPass.tier, billing: .season, onSale: true),
    ]

    public static func definition(_ tier: PlanTier) -> PlanDefinition {
        plans.first { $0.tier == tier } ?? plans[0]
    }

    public static func product(id: String) -> PlanProduct? { products.first { $0.id == id } }

    /// The product the paywall sells for this plan and billing. Nil for Free, and for a season pass on anything but its tier.
    public static func productOnSale(_ tier: PlanTier, billing: PlanBilling) -> PlanProduct? {
        products.first { $0.onSale && $0.tier == tier && $0.billing == billing }
    }

    /// The smallest plan that has the feature.
    public static func lowestTier(for feature: Feature) -> PlanTier {
        PlanTier.allCases.sorted().first { definition($0).features.contains(feature) } ?? .crew
    }

    // MARK: Winter pass

    /// When one pass that starts at `start` ends.
    public static func seasonPassEnd(startingAt start: Date) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let year = cal.component(.year, from: start)
        let earliest = start.addingTimeInterval(Double(seasonPass.minimumDays) * 86_400)
        for y in year...(year + 2) {
            if let end = cal.date(from: DateComponents(year: y, month: seasonPass.endMonth, day: seasonPass.endDay)), end >= earliest {
                return end
            }
        }
        return earliest
    }

    /// When the passes bought at these times end, stacked one after another. Nil when there are none.
    public static func seasonPassEnd(purchases: [Date]) -> Date? {
        var end: Date?
        for bought in purchases.sorted() {
            let start = end.map { Swift.max($0, bought) } ?? bought
            end = seasonPassEnd(startingAt: start)
        }
        return end
    }

    /// The last full day a pass ending at `end` covers (the day before, in UTC), for "until April 30, 2027".
    public static func seasonPassLastDay(_ end: Date) -> Date { end.addingTimeInterval(-86_400) }
}

/// Feature names and the one line the paywall and the upsell cards use.
extension Feature {
    public var title: String {
        switch self {
        case .clientsAndJobs: return "Clients, jobs and calendar"
        case .routePlanner: return "Route planner and Drive mode"
        case .proofOfService: return "Proof of service with photos and GPS"
        case .verifiedWeather: return "Verified NWS weather on every visit"
        case .invoicesAndQuotes: return "Quotes and invoices"
        case .stormPlanner: return "Storm planner"
        case .timeClock: return "Time clock"
        case .clientPages: return "Client pages and website tracker"
        case .cardPayments: return "Card payments on invoices"
        case .claimPacket: return "Claim packet PDF"
        case .opsReports: return "Storm and property reports"
        case .importClients: return "Import clients"
        case .quickBooks: return "QuickBooks Online sync"
        case .stormDispatch: return "Storm dispatch, live board and crew map"
        case .automaticEmails: return "Automatic client emails"
        case .clientBroadcasts: return "Email blasts to client lists"
        case .subcontractors: return "Subcontractors and their pay"
        case .timesheetApproval: return "Timesheet approval"
        case .rolesAndReports: return "Custom permissions per person"
        }
    }

    /// What it does, for the card shown when the plan does not have it.
    public var pitch: String {
        switch self {
        case .clientsAndJobs, .routePlanner, .proofOfService, .verifiedWeather, .invoicesAndQuotes, .stormPlanner, .timeClock:
            return "Included in every plan."
        case .clientPages: return "Give each client a private page with the live truck, arrival time, invoices and requests, and put a tracker on your website."
        case .cardPayments: return "Let clients pay invoices by card through your own Stripe account."
        case .claimPacket: return "One PDF with every visit, photo, GPS trail, salt log and verified weather for a property, ready for an insurer."
        case .opsReports: return "Revenue, cost and margin for every storm, and the full history of each property."
        case .importClients: return "Bring in clients and properties from a spreadsheet or your contacts in one go."
        case .quickBooks: return "Send clients, invoices and payments to QuickBooks Online on their own."
        case .stormDispatch: return "Start a storm from your saved routes, send each crew its route in one tap and watch stops get done live."
        case .automaticEmails: return "On-my-way emails, service reports with photos and payment reminders, sent for you."
        case .clientBroadcasts: return "Send one email to every client who agreed to get email."
        case .subcontractors: return "Give subs their routes without prices, and track what each one is owed per storm."
        case .timesheetApproval: return "Crew submit their week, you approve or send it back, and export it for payroll."
        case .rolesAndReports: return "Choose exactly what each person can see and change."
        }
    }
}
