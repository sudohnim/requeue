import Foundation

#if STORE
    import RevenueCat

    extension Shop {
        static let live: Shop? = Shop(
            start: { update in
                Purchases.logLevel = .error
                Purchases.configure(withAPIKey: "appl_cNIcBUAuUpgZwEeOngGTCcmQXrf")
                Task { for await info in Purchases.shared.customerInfoStream { await update(state(info)) } }
            },
            offer: {
                let product = try await package().storeProduct
                let trial = await Purchases.shared.checkTrialOrIntroDiscountEligibility(product: product)
                return Offer(price: product.localizedPriceString, hasTrial: trial == .eligible)
            },
            buy: { try await !Purchases.shared.purchase(package: package()).userCancelled },
            restore: { _ = try await Purchases.shared.restorePurchases() })

        private struct NoPackage: Error {}

        private static func package() async throws -> Package {
            guard let package = try await Purchases.shared.offerings().current?.annual else { throw NoPackage() }
            return package
        }

        private static func state(_ info: CustomerInfo) -> Plan.State {
            guard let plan = info.entitlements.active["requeue"] else { return .none }
            return .active(until: plan.expirationDate, isTrial: plan.periodType == .trial, renews: plan.willRenew)
        }
    }
#else
    extension Shop { static let live: Shop? = nil }
#endif

extension Shop {
    /// REQUEUE_PLAN replaces the App Store in a test copy: `none`, `used`, `trial` or `yearly`.
    static var current: Shop? {
        guard Preferences.home != nil else { return live }
        return ProcessInfo.processInfo.environment["REQUEUE_PLAN"].map(fake)
    }

    static func fake(_ name: String) -> Shop {
        var update: (@MainActor (Plan.State) -> Void)?
        let end = Date(timeIntervalSinceNow: 14 * 86400)
        return Shop(
            start: {
                update = $0
                let state: Plan.State =
                    ["trial", "yearly"].contains(name) ? .active(until: end, isTrial: name == "trial", renews: true) : .none
                Task { @MainActor in update?(state) }
            },
            offer: { Offer(price: "$9.99", hasTrial: name != "used") },
            buy: {
                await update?(.active(until: end, isTrial: name != "used", renews: true))
                return true
            }, restore: {})
    }
}
