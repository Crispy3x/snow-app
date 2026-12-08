#if canImport(SwiftUI) && canImport(StoreKit)
import SwiftUI
import StoreKit
import RidgelineCore

/// Buying a plan with the Apple ID. Apple sets and shows the prices; the app only reads them (PlanConfig's prices are only
/// placeholder text while the App Store has not answered). A plan counts while Apple says the subscription is active, on
/// every device signed in to the same Apple ID. The Winter pass is a non-renewing subscription: Apple never ends it, so its
/// end date comes from PlanConfig.seasonPassEnd (all passes on this Apple ID, stacked by purchase date).
@Observable @MainActor
final class PurchaseStore {
    private(set) var products: [Product] = []
    private(set) var loading = false
    private(set) var purchasing = false
    private(set) var loadFailed = false
    var message: String?
    /// Called with the best renewing plan Apple says is active (nil when none) and when the Winter pass ends (nil when never bought).
    var onEntitlement: ((PlanTier?, Date?) -> Void)?
    /// Apple's signed transaction (JWS) for the plan in force. Sent with assistant questions so the assistant server can check
    /// Apple's signature and give the business its plan's AI allowance. Kept in memory only, never in the data file.
    private(set) var entitlementJWS: String?
    private var listener: Task<Void, Never>?

    var isAvailable: Bool { !products.isEmpty }

    func start() {
        guard listener == nil else { return }
        listener = Task { [weak self] in
            for await result in StoreKit.Transaction.updates { await self?.handle(result) }
        }
        Task { await load(); await refreshEntitlements() }
    }

    func load() async {
        loading = true
        defer { loading = false }
        do {
            products = try await Product.products(for: StoreProducts.onSaleIDs)
            loadFailed = false
        } catch {
            loadFailed = true
        }
    }

    func product(_ tier: PlanTier, billing: PlanBilling) -> Product? {
        guard let id = PlanConfig.productOnSale(tier, billing: billing)?.id else { return nil }
        return products.first { $0.id == id }
    }

    /// Buys a product. True when Apple signed the purchase (the plan is active); false when it is pending, cancelled or failed.
    @discardableResult
    func purchase(_ product: Product) async -> Bool {
        purchasing = true
        message = nil
        defer { purchasing = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                // Only a purchase Apple has signed counts. Anything else is not treated as a plan.
                let verified = await handle(result)
                message = verified ? "Thank you. Your plan is active."
                                   : "Apple could not confirm this purchase. If you were charged, tap Restore purchases."
                return verified
            case .pending: message = "Waiting for approval from the Apple ID owner."
            case .userCancelled: break
            @unknown default: break
            }
        } catch {
            message = "The purchase did not go through. You were not charged."
        }
        return false
    }

    func restore() async {
        message = nil
        do {
            try await AppStore.sync()
            let found = await refreshEntitlements()
            message = found.map { "Your \($0.displayName) plan is restored." } ?? "No active plan or Winter pass was found for this Apple ID."
        } catch {
            message = "Could not reach the App Store. Try again."
        }
    }

    @discardableResult
    private func handle(_ result: VerificationResult<StoreKit.Transaction>) async -> Bool {
        guard case .verified(let transaction) = result else { return false }
        await transaction.finish()
        await refreshEntitlements()
        return true
    }

    /// Tells the app what Apple says is paid for, and returns the plan in force now (nil when none).
    @discardableResult
    func refreshEntitlements() async -> PlanTier? {
        let now = Date()
        var purchases: [StorePurchase] = []
        var jws: [String: String] = [:]          // product id -> the newest signed transaction for it
        var passJWS: (date: Date, jws: String)?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let t) = result, !StoreProducts.isSeasonPass(t.productID) else { continue }
            purchases.append(StorePurchase(productID: t.productID, purchaseDate: t.purchaseDate, expirationDate: t.expirationDate,
                                           revoked: t.revocationDate != nil, checkedAt: now))
            jws[t.productID] = result.jwsRepresentation
        }
        // Every Winter pass ever bought on this Apple ID (currentEntitlements gives only the latest one), so passes stack.
        for await result in StoreKit.Transaction.all {
            guard case .verified(let t) = result, StoreProducts.isSeasonPass(t.productID) else { continue }
            purchases.append(StorePurchase(productID: t.productID, purchaseDate: t.purchaseDate, revoked: t.revocationDate != nil, checkedAt: now))
            if t.revocationDate == nil, passJWS.map({ t.purchaseDate > $0.date }) ?? true { passJWS = (t.purchaseDate, result.jwsRepresentation) }
        }
        let found = StoreProducts.entitlement(from: purchases)
        let sub = Subscription(trialStart: nil, plan: found.plan, seasonPassEnds: found.seasonPassEnds)
        let inForce = sub.paidTier(now: now)
        // The proof sent to the assistant server: the renewing plan, unless the Winter pass is what gives the better plan.
        let renewingProof = purchases.first { p in !p.revoked && StoreProducts.plan(for: p.productID)?.tier == found.plan && jws[p.productID] != nil }
            .flatMap { jws[$0.productID] }
        if sub.seasonPassActive(now: now), found.plan.map({ $0 < PlanConfig.seasonPass.tier }) ?? true {
            entitlementJWS = passJWS?.jws
        } else {
            entitlementJWS = renewingProof
        }
        onEntitlement?(found.plan, found.seasonPassEnds)
        return inForce
    }
}
#endif
