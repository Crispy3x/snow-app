import Foundation

public enum ServiceKind: String, Codable, CaseIterable, Sendable {
    case snowPlowing, salting, shoveling, mowing, landscaping, other
}

public enum ClientType: String, Codable, CaseIterable, Sendable {
    case residential, commercial, hoaOrPropertyManager
}

public enum SnowBillingChoice: String, Codable, CaseIterable, Sendable {
    case perPush, seasonal, perInch, hybrid
}

/// What an invoice does when a stop is completed.
public enum InvoiceAutomation: String, Codable, CaseIterable, Sendable {
    /// Nothing happens automatically.
    case off
    /// A draft invoice is created for you to look at and send.
    case draft
    /// The invoice is created and emailed to clients who agreed to messages. Others stay as drafts.
    case send
}

/// The owner's answers from the welcome questions, kept as the app's defaults.
public struct BusinessProfile: Equatable, Codable, Sendable {
    public var services: Set<ServiceKind> = [.snowPlowing]
    public var clientTypes: Set<ClientType> = [.residential]
    public var defaultSnowBilling: SnowBillingChoice = .perPush
    public var defaultTriggerInches: Double = 2
    public var crewCount: Int = 1
    /// Days a client has to pay.
    public var netDays: Int = 14
    /// Shown on invoice emails, for example "Check or e-transfer to Ridge Plow".
    public var paymentInstructions: String = ""
    /// A payment link from the owner's own account (optional). Stored only if it passes `PayLink.clean`.
    public var payLink: String?
    /// The crew's own Venmo, PayPal and Cash App links. Clients reach them from the Tip the crew and Send a coffee buttons on their page.
    /// Stored only if they pass `PayLink.clean`.
    /// Nil means on. When off, client pages show no tip or coffee buttons.
    public var tippingEnabled: Bool?
    public var tippingIsOn: Bool { tippingEnabled ?? true }
    public var venmoLink: String?
    public var paypalLink: String?
    public var cashAppLink: String?
    /// The plan the owner looked at during sign-up (the paywall opens on it). The trial unlocks everything whatever is picked,
    /// and only an App Store purchase sets the plan. Nil until they choose.
    public var chosenPlan: PlanTier?
    /// "dark", "light" or "system". Nil means dark, the app's default look.
    public var appearance: String?
    /// Set once the one-time move to the dark default has run (`migrateAppearanceToDarkDefault`), so a person who picks
    /// Match my device again afterwards keeps it. Nil on installs from before the move.
    public var appearanceMigratedToDarkDefault: Bool?
    /// Phone reminders (tomorrow's jobs, overdue invoices, snow coming, trial ending). Nil means off until turned on in Settings.
    public var remindersEnabled: Bool?
    public var remindersOn: Bool { remindersEnabled ?? false }
    public var stormMessagesOn: Bool = true
    public var invoiceAutomation: InvoiceAutomation = .draft
    public var accentColor: String = "blue"
    /// Whether the client page shows invoice amounts (otherwise only paid or due).
    public var portalShowsAmounts: Bool = true
    /// Where happy clients leave a review (Google, Yelp, Facebook, Nextdoor). Stored only if it passes `ReviewLink.clean`.
    public var reviewLink: String?
    /// Suggest asking for a review after a paid invoice or a thank-you message. Nil means on.
    public var reviewSuggestionsEnabled: Bool?
    /// The owner's own website page with the "Track your service" box (Settings, Put it on your website), for example
    /// https://ridgeplow.com/track. When set, season emails and Share page link send https://.../track?code=<token>.
    /// Stored only if it passes `EmbedSnippets.cleanWebsitePage`. Nil means links go to the server page.
    public var websiteTrackingPage: String?
    public var onboardingCompletedAt: Date?
    public var skippedSteps: [String] = []
    /// Sales tax / GST / VAT (TaxAndCurrency.swift). Nil until set up: no tax is charged.
    public var taxSettings: TaxSettings?
    /// The currency invoices are in. Nil until chosen: US dollars, as before.
    public var currencySettings: CurrencySettings?

    public init() {}

    /// The look the app opens in: "dark" (also for nil and anything unknown), "light" or "system".
    public var resolvedAppearance: String {
        switch appearance {
        case "light": return "light"
        case "system": return "system"
        default: return "dark"
        }
    }

    /// Dark is the app's default look. Installs from before saved "system" (Match my device), which showed the light
    /// variant on phones in light mode. This moves a stored "system" to "dark" once; afterwards the flag keeps a later
    /// choice of Match my device or Light as it is. Returns true when something changed and should be saved.
    @discardableResult
    public mutating func migrateAppearanceToDarkDefault() -> Bool {
        guard appearanceMigratedToDarkDefault != true else { return false }
        if appearance == "system" { appearance = "dark" }
        appearanceMigratedToDarkDefault = true
        return true
    }
}

public enum OnboardingStepID: String, CaseIterable, Codable, Sendable {
    case business, services, clients, snowBilling, homeBase, team, plan, importClients, payment, messages, branding
}

public struct OnboardingStep: Equatable, Sendable {
    public let id: OnboardingStepID
    public let title: String
    public let question: String
    /// Why we ask, shown under the question so it never feels like paperwork.
    public let why: String
    public let required: Bool
}

public enum Onboarding {
    /// The eleven welcome steps, in order. Only the business name is required; everything else has a sensible default
    /// and can be skipped or changed later in Settings.
    public static let steps: [OnboardingStep] = [
        OnboardingStep(id: .business, title: "Your business", question: "What is your business called?",
                       why: "Clients see this on messages and invoices.", required: true),
        OnboardingStep(id: .services, title: "Your services", question: "What do you do?",
                       why: "We keep this on your profile and will use it to tailor the app.", required: false),
        OnboardingStep(id: .clients, title: "Your clients", question: "Who do you work for?",
                       why: "We keep this on your profile and will use it to tailor the app.", required: false),
        OnboardingStep(id: .snowBilling, title: "Snow pricing", question: "How do you usually bill snow, and at what depth do you start?",
                       why: "New clients start with this depth and billing style (per push or per season). You can change any client later.", required: false),
        OnboardingStep(id: .homeBase, title: "Home base", question: "Where do your trucks start?",
                       why: "Routes start here, and the weather forecast is for this spot.", required: false),
        OnboardingStep(id: .team, title: "Your crews", question: "How many crews or trucks do you run?",
                       why: "We set up your trucks for routes and storms.", required: false),
        OnboardingStep(id: .plan, title: "Your plan", question: "Which plan fits your business?",
                       why: "Free for 14 days with everything unlocked. You pay for the plan. Your employees never pay.", required: false),
        OnboardingStep(id: .importClients, title: "Your clients list", question: "Do you have clients to bring in?",
                       why: "Skip this and add them as you go.", required: false),
        OnboardingStep(id: .payment, title: "Getting paid", question: "How long do clients have to pay, and how should they pay you?",
                       why: "This goes on every invoice.", required: false),
        OnboardingStep(id: .messages, title: "Messages", question: "Should we send clients a message at the start of each storm, and what should happen to invoices when a stop is done?",
                       why: "Fewer 'did you come?' texts. You choose what is automatic.", required: false),
        OnboardingStep(id: .branding, title: "Your look", question: "Pick a color for your client pages.",
                       why: "Last step. Then you are ready to go.", required: false),
    ]
}

public struct OnboardingAnswers: Equatable, Sendable {
    public var businessName = ""
    public var services: Set<ServiceKind> = [.snowPlowing]
    public var clientTypes: Set<ClientType> = [.residential]
    public var snowBilling: SnowBillingChoice = .perPush
    public var triggerInches: Double = 2
    public var homeBase: Coordinate?
    public var crewCount = 1
    public var plan: PlanTier = .crew
    public var netDays = 14
    public var paymentInstructions = ""
    public var payLink = ""
    public var stormMessagesOn = true
    public var invoiceAutomation: InvoiceAutomation = .draft
    public var accentColor = "blue"
    public var skippedSteps: [OnboardingStepID] = []
    /// Tax and currency shown pre-filled from the location suggestion on the Getting paid step. Nil: left as they are.
    public var taxSettings: TaxSettings?
    public var currencySettings: CurrencySettings?

    public init() {}

    /// Problems that stop the owner from finishing. Only the business name is required.
    public var problems: [String] {
        businessName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ["Enter your business name."] : []
    }
}

extension AppData {
    public static let accentColors = ["blue", "green", "orange", "red", "purple", "teal", "gray"]

    /// Applies the welcome answers. Safe to run again: it updates the profile and only adds crews that are missing.
    public mutating func finishOnboarding(_ a: OnboardingAnswers, now: Date) throws {
        guard a.problems.isEmpty else { throw OperationError.emptyName }
        companyName = a.businessName.trimmingCharacters(in: .whitespacesAndNewlines)
        var p = profile
        p.services = a.services.isEmpty ? [.snowPlowing] : a.services
        p.clientTypes = a.clientTypes.isEmpty ? [.residential] : a.clientTypes
        p.defaultSnowBilling = a.snowBilling
        p.defaultTriggerInches = min(max(a.triggerInches, 0.5), 24)
        p.crewCount = min(max(a.crewCount, 1), 50)
        p.chosenPlan = a.plan
        p.netDays = min(max(a.netDays, 0), 120)
        p.paymentInstructions = String(a.paymentInstructions.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        p.payLink = PayLink.clean(a.payLink)
        p.stormMessagesOn = a.stormMessagesOn
        p.invoiceAutomation = a.invoiceAutomation
        p.accentColor = Self.accentColors.contains(a.accentColor) ? a.accentColor : "blue"
        p.skippedSteps = a.skippedSteps.map(\.rawValue)
        p.onboardingCompletedAt = now
        if let t = a.taxSettings { p.taxSettings = t }
        if let c = a.currencySettings { p.currencySettings = c }
        profile = p
        if let home = a.homeBase { depot = home }
        while crews.count < p.crewCount { crews.append(Crew(name: "Crew \(crews.count + 1)")) }
    }
}
