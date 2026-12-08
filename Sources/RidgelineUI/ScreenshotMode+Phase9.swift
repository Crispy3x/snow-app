#if canImport(SwiftUI)
import SwiftUI
import RidgelineCore

/// Debug builds only: the pictures of phase 9 (plans). `paywall` is the plan screen on Free after the trial (also -mid and
/// -end), `planLocked` the card a locked feature opens (storm dispatch on Solo), `planSeatLimit` adding a team member on
/// Solo with its one seat taken, `planClientLimit` adding a client on Free with 15 clients, `planSettings` the Settings
/// cards on Free (locked rows), `planReadOnly` approved timesheets kept read-only after moving from Crew to Solo.
extension ScreenshotMode {
    static let phase9Shots: Set<String> = ["paywall", "planLocked", "planSeatLimit", "planClientLimit", "planSettings", "planReadOnly"]

    /// `-uiPaywallTier solo` and `-uiPaywallOption winter|monthly`: the plan screen opens with that plan or row selected.
    static var paywallTier: PlanTier? {
        guard shot != nil, let raw = UserDefaults.standard.string(forKey: "uiPaywallTier") else { return nil }
        return PlanTier(rawValue: raw)
    }

    static var paywallOption: PaywallOption? {
        guard shot != nil, let raw = UserDefaults.standard.string(forKey: "uiPaywallOption") else { return nil }
        return PaywallOption(rawValue: raw)
    }

    /// A trial that ended a month ago: the Free plan.
    static var freeSubscription: Subscription { Subscription(trialStart: Date().addingTimeInterval(-44 * 86_400)) }

    @MainActor static func addPhase9Samples(_ model: AppModel) {
        guard let shot else { return }
        var d = model.data
        switch shot {
        case "paywall", "planSettings":
            d.subscription = freeSubscription
            fillClients(&d, to: 12)
        case "planClientLimit":
            d.subscription = freeSubscription
            fillClients(&d, to: 15)
        case "planLocked":
            d.subscription = Subscription(trialStart: freeSubscription.trialStart, plan: .solo)
        case "planSeatLimit":
            d.subscription = Subscription(trialStart: freeSubscription.trialStart, plan: .solo)
            if d.team.isEmpty {
                d.team.append(TeamMember(name: "Dana Reyes", role: .crewMember, status: .active, createdAt: Date(), joinedAt: Date()))
            }
        case "planReadOnly":
            addTimesheetSamples(&d, approveAll: false)                 // ScreenshotMode+Phase7.swift
            d.subscription = Subscription(trialStart: freeSubscription.trialStart, plan: .solo)
        default:
            break
        }
        model.data = d
    }

    /// Sample clients up to `count` (non-lead), each with one property, so the Free limits show real numbers.
    static func fillClients(_ d: inout AppData, to count: Int) {
        let names = ["Hillcrest Dental", "Maria Gonzalez", "Tom Becker", "Grace Lutheran", "Lakeview HOA", "Ana Silva", "Ben Ortiz",
                     "Cedar Court", "Joan Park", "Kim Nguyen", "Lou Rossi", "Mia Chen", "Nate Hill", "Olga Petrov", "Paul Novak"]
        var i = 0
        while d.customers.filter({ !$0.isLead }).count < count, i < names.count {
            let c = Customer(name: names[i], phone: AppData.samplePhone)
            d.customers.append(c)
            d.sites.append(Site(customerID: c.id, address: "\(200 + i * 14) Birch Ln"))
            i += 1
        }
        while d.customers.filter({ !$0.isLead }).count > count, let k = d.customers.lastIndex(where: { !$0.isLead }) {
            let id = d.customers[k].id
            d.customers.remove(at: k)
            d.sites.removeAll { $0.customerID == id }
        }
    }

    @MainActor @ViewBuilder static func phase9View(_ model: AppModel) -> some View {
        switch shot {
        case "paywall": NavigationStack { SubscriptionView(showsClose: true).hideNavBar() }
        case "planLocked": PlanUpsellSheet(feature: .stormDispatch, title: "Start from routes")
        case "planSeatLimit": AddMemberSheet()
        case "planClientLimit": AddCustomerSheet()
        case "planSettings":
            NavigationStack {
                AppPage(title: "Settings", icon: "gearshape.fill") {
                    PlanGate(feature: .clientPages) { EmbedSettingsCard() }
                    PlanGate(feature: .cardPayments) { StripeSettingsCard() }
                    PlanGate(feature: .quickBooks) { QuickBooksSettingsCard() }
                    PlanGate(feature: .automaticEmails) { CustomerNoticeSettingsCard() }
                    ServicePricesCard()
                }
                .pageBackground()
            }
        case "planReadOnly":
            NavigationStack {
                PlanGatedPage(feature: .timesheetApproval, title: "Approve timesheets", icon: "checkmark.rectangle.stack.fill", allowReadOnly: true) {
                    TimesheetApprovalView()
                }
                .pageBackground()
            }
        default: EmptyView()
        }
    }
}
#endif
