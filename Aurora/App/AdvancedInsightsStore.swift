import AuroraCore
import StoreKit
import SwiftUI

@MainActor @Observable final class AdvancedInsightsStore {
    private let productID: String?
    private let priorPaid: InsightsAccess.PriorPaid
    private var refreshGeneration = 0
    private(set) var locked = false
    private(set) var product: Product?
    private(set) var working = false
    private(set) var pending = false
    private(set) var notice: String?

    init(bundle: Bundle = .main) {
        let id = (bundle.object(forInfoDictionaryKey: "AuroraInsightsProductID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        productID = id?.isEmpty == false && id?.contains("$(") == false ? id : nil
        if let first = bundle.object(forInfoDictionaryKey: "AuroraFirstFreeBuild") as? String,
           !first.isEmpty, !first.contains("$(") {
            priorPaid = .beforeBuild(first)
        } else if bundle.object(forInfoDictionaryKey: "AuroraVerifiedNoPriorPaidDownloads") as? String == "YES" {
            priorPaid = .nobody
        } else {
            priorPaid = .unverified
        }
    }

    func listen() async {
        guard let productID, priorPaid != .unverified else { return }
        async let initial: Void = refresh()
        async let storefronts: Void = watchStorefront()
        for await candidate in StoreKit.Transaction.updates {
            guard case .verified(let transaction) = candidate, transaction.productID == productID else { continue }
            pending = false
            await refresh()
            await transaction.finish()
        }
        _ = await (initial, storefronts)
    }

    private func watchStorefront() async {
        for await _ in Storefront.updates {
            product = nil
            await refresh()
        }
    }

    func refresh() async {
        guard let productID, priorPaid != .unverified else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        let app = try? await AppTransaction.shared
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        guard let app, case .verified(let appTransaction) = app else {
            // A previous paid download may exist. Never sell an unlock while unsure.
            product = nil
            locked = false
            return
        }
        guard InsightsAccess.canOfferUnlock(productID: productID, priorPaid: priorPaid,
                                           originalBuild: appTransaction.originalAppVersion) else {
            product = nil
            locked = false
            return
        }
        let active = await hasEntitlement(productID)
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        guard let active else {
            product = nil
            locked = false
            return
        }
        if active { pending = false; notice = nil }
        locked = !active
        if locked {
            // Foreground and storefront changes must not reuse an old locale
            // or price while a fresh product lookup is in flight.
            product = nil
            let products = try? await Product.products(for: [productID])
            guard generation == refreshGeneration, !Task.isCancelled else { return }
            product = products?.first { $0.id == productID && $0.type == .nonConsumable }
        }
    }

    private func hasEntitlement(_ productID: String) async -> Bool? {
        var unverified = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let value) = result,
               value.productID == productID, value.productType == .nonConsumable,
               value.revocationDate == nil, !value.isUpgraded { return true }
            if case .unverified(let value, _) = result, value.productID == productID {
                // An untrusted result must neither establish ownership nor
                // cause the app to sell another unlock to a possible owner.
                unverified = true
            }
        }
        return unverified ? nil : false
    }

    func purchase() async {
        guard !working, !pending, locked, let product else { return }
        working = true
        notice = nil
        defer { working = false }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == productID, transaction.productType == .nonConsumable,
                      transaction.revocationDate == nil, !transaction.isUpgraded else {
                    notice = "The purchase could not be verified."
                    return
                }
                refreshGeneration += 1
                locked = false
                pending = false
                await transaction.finish()
            case .success(.unverified):
                notice = "The purchase could not be verified."
            case .pending:
                pending = true
            case .userCancelled:
                break
            @unknown default:
                notice = "The purchase could not be confirmed."
            }
        } catch { notice = "The purchase couldn’t complete. Try again later." }
    }

    func restore() async {
        guard !working, locked else { return }
        working = true
        notice = nil
        defer { working = false }
        do {
            try await AppStore.sync()
            await refresh()
            if locked {
                notice = pending ? "No approved unlock yet. Check again after the App Store responds."
                                 : "No verified unlock was found."
            }
        } catch { notice = "Purchases couldn’t be restored. Try again later." }
    }
}

struct AdvancedInsightsOffer: View {
    @Environment(AdvancedInsightsStore.self) private var store

    var body: some View {
        Card {
            Text("Advanced Insights").font(.headline)
            if let product = store.product {
                Button {
                    Task { await store.purchase() }
                } label: {
                    Text("Unlock for \(product.displayPrice)")
                }
                .buttonStyle(.auroraPrimary)
                .disabled(store.working || store.pending)
            } else {
                Text("Unlock unavailable in the App Store right now.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                Button("Check Price Again") { Task { await store.refresh() } }
                    .buttonStyle(.auroraSecondary)
            }
            Button("Restore Purchases") { Task { await store.restore() } }
                .buttonStyle(.auroraSecondary).disabled(store.working)
            if store.pending {
                Text("Purchase pending approval.").font(.footnote)
                Button("Check Purchase Status") { Task { await store.refresh() } }
                    .buttonStyle(.auroraSecondary).disabled(store.working)
            }
            if let notice = store.notice { Text(notice).font(.footnote) }
        }
        .accessibilityIdentifier("advanced-insights-offer")
    }
}
