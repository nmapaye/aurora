import AuroraCore
import Observation
import SwiftUI

enum HistoryRoute: Hashable {
    case sleep
    case caffeine
}

/// Where the app is: the history sheets and the modals. Deep links and
/// signal destinations go through here.
@MainActor
@Observable
final class Router {
    var sleepPath: [HistoryRoute] = []
    var logPath: [HistoryRoute] = []
    var showSettings = false
    var showReactionTest = false
    /// One source of truth for both the composer and the actual Health sheet.
    var showHealthConnection = false
    /// The one-time Terms and Privacy prompt for installs onboarded before
    /// Terms existed (or on an older version).
    var showTermsUpdate = false

    var coversCaffeineReview: Bool {
        showReactionTest || showHealthConnection || showSettings || showTermsUpdate
    }

    func open(_ link: DeepLink) {
        switch link {
        case .tab:
            // The conversation has no tabs; a tab link just opens the app.
            break
        case .reactionTest:
            showReactionTest = true
        case .settings:
            showSettings = true
        case .sleepHistory:
            sleepPath = [.sleep]
        case .caffeineHistory:
            logPath = [.caffeine]
        }
    }
}
