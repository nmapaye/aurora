import Testing
@testable import AuroraCore

struct InsightsAccessTests {
    private let sku = "synthetic.test.insights"

    @Test func noAccidentalPaywall() {
        #expect(!InsightsAccess.canOfferUnlock(productID: nil, priorPaid: .nobody, originalBuild: "12"))
        #expect(!InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .unverified, originalBuild: "12"))
        #expect(!InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .nobody, originalBuild: nil))
        #expect(!InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .nobody, originalBuild: "1e2"))
        #expect(!InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .beforeBuild("1..2"), originalBuild: "12"))
    }

    @Test func paidCutoverComparesBuildComponentsNumerically() {
        #expect(!InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .beforeBuild("10"), originalBuild: "9.9"))
        #expect(InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .beforeBuild("10.0.0"), originalBuild: "10"))
        #expect(InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .beforeBuild("10.2"), originalBuild: "10.10"))
        #expect(InsightsAccess.canOfferUnlock(productID: sku, priorPaid: .nobody, originalBuild: "1"))
    }
}
