/// Policy is kept outside StoreKit so historical and unverified cases can be tested.
public enum InsightsAccess {
    public enum PriorPaid: Equatable, Sendable {
        case unverified
        case nobody
        case beforeBuild(String)
    }

    /// A verified app transaction is necessary before gating this release.
    /// A missing cutoff, missing app transaction or unrecognized build cannot
    /// be used to classify a possible previous paid-download customer.
    public static func canOfferUnlock(productID: String?, priorPaid: PriorPaid, originalBuild: String?) -> Bool {
        guard let productID, !productID.isEmpty,
              let originalBuild, let original = version(originalBuild) else { return false }
        switch priorPaid {
        case .unverified: return false
        case .nobody: return true
        case .beforeBuild(let cutoff):
            guard let cutoff = version(cutoff) else { return false }
            let count = max(original.count, cutoff.count)
            for i in 0..<count {
                let a = i < original.count ? original[i] : 0
                let b = i < cutoff.count ? cutoff[i] : 0
                if a != b { return a > b }
            }
            return true
        }
    }

    private static func version(_ input: String) -> [UInt64]? {
        let pieces = input.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count) else { return nil }
        let values = pieces.compactMap { piece -> UInt64? in
            guard !piece.isEmpty, piece.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return UInt64(piece)
        }
        return values.count == pieces.count ? values : nil
    }
}
