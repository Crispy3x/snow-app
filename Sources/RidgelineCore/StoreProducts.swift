import Foundation

/// The products sold through the App Store, read from PlanConfig. Prices are set in App Store Connect and shown exactly as
/// Apple returns them.
public enum StoreProducts {
    public static var prefix: String { PlanConfig.productPrefix }

    /// Every product id the app recognizes, on sale or kept for earlier subscribers.
    public static var allIDs: [String] { PlanConfig.products.map(\.id) }

    /// The ids the paywall offers.
    public static var onSaleIDs: [String] { PlanConfig.products.filter(\.onSale).map(\.id) }

    /// The subscription sold for a plan ("com.supperwise.app.pro.monthly" is Crew monthly). Nil for Free.
    public static func id(_ tier: PlanTier, annual: Bool) -> String? {
        PlanConfig.productOnSale(tier, billing: annual ? .annual : .monthly)?.id
    }

    public static var seasonPassID: String { PlanConfig.seasonPass.productID }

    /// Which plan a product id unlocks and how it bills. Old Pro and Max ids unlock Crew.
    public static func plan(for productID: String) -> (tier: PlanTier, billing: PlanBilling)? {
        PlanConfig.product(id: productID).map { ($0.tier, $0.billing) }
    }

    public static func isSeasonPass(_ productID: String) -> Bool { productID == seasonPassID }

    /// What Apple's current entitlements add up to: the best renewing plan, and when the Winter passes end (stacked by
    /// purchase date). Refunded or revoked purchases are left out by the caller. Unknown ids are ignored.
    public static func entitlement(from purchases: [StorePurchase]) -> (plan: PlanTier?, seasonPassEnds: Date?) {
        var best: PlanTier?
        var passes: [Date] = []
        for p in purchases where !p.revoked {
            guard let info = plan(for: p.productID) else { continue }
            if info.billing == .season { passes.append(p.purchaseDate); continue }
            if let exp = p.expirationDate, exp <= p.checkedAt { continue }
            if best.map({ info.tier > $0 }) ?? true { best = info.tier }
        }
        return (best, PlanConfig.seasonPassEnd(purchases: passes))
    }

    public static let termsURL = "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"
}

/// One purchase as StoreKit reports it, reduced to what the plan needs (so the rules can be tested on Linux).
public struct StorePurchase: Equatable, Sendable {
    public var productID: String
    public var purchaseDate: Date
    public var expirationDate: Date?
    public var revoked: Bool
    /// When the purchase was read (to drop a renewing plan whose period has passed).
    public var checkedAt: Date

    public init(productID: String, purchaseDate: Date, expirationDate: Date? = nil, revoked: Bool = false, checkedAt: Date) {
        self.productID = productID
        self.purchaseDate = purchaseDate
        self.expirationDate = expirationDate
        self.revoked = revoked
        self.checkedAt = checkedAt
    }
}
