import Foundation

/// First-run setup copy. Never reports Health access as granted: HealthKit
/// does not reveal read decisions.
public enum OnboardingCopy {
    public static let sleepTargetRange: ClosedRange<Double> = 5...10
    public static let sleepTargetStep: Double = 0.5
    public struct StepCopy: Equatable, Sendable {
        public var eyebrow: String
        public var title: String
        public var body: String
        public var summaryLabel: String
    }

    public static func stepCopy(step: Int, source: OnboardingSource) -> StepCopy {
        switch step {
        case 0:
            return StepCopy(
                eyebrow: "Your nights",
                title: "How much sleep do you aim for?",
                body: "Aurora compares your sleep with this nightly target. You can change it anytime in Settings.",
                summaryLabel: "Sleep target"
            )
        case 1:
            return StepCopy(
                eyebrow: "Your sleep record",
                title: "Where should sleep come from?",
                body: "Read recent nights from Apple Health, or log them yourself.",
                summaryLabel: "Sleep source"
            )
        default:
            return source == .manual
                ? StepCopy(
                    eyebrow: "Access",
                    title: "Ready for manual logging",
                    body: "Aurora will not ask for Health access. You can connect Health later from Sleep.",
                    summaryLabel: "Health access"
                )
                : StepCopy(
                    eyebrow: "Access",
                    title: "Read-only access to Health",
                    body: "Aurora asks to read sleep only. You choose what to share in the Health sheet.",
                    summaryLabel: "Health access"
                )
        }
    }

    public static func formatSleepTarget(_ hours: Double) -> (value: String, unit: String, spoken: String) {
        // A stored target can be any finite number; saturate rather than trap.
        let value = hours.rounded() == hours ? String(saturatingInt(hours)) : String(format: "%.1f", hours)
        return (value, "hours", "\(value) hours")
    }
}

public enum CutoffReminder {
    public static let identifier = "cutoff-reminder"

    public struct Content: Equatable, Sendable {
        public var title: String
        public var body: String
        public var hour: Int
        public var minute: Int
    }

    /// The daily reminder at the person's own cutoff time. It states the time
    /// they set: no directive and no prediction about sleep.
    public static func content(cutoffHour: Double, clock: LocalClock, text: DateText) -> Content {
        let hour = Int(clamp(jsRound(cutoffHour), 0, 23))
        return Content(
            title: "Your cutoff time",
            body: "\(text.clockHour(Double(hour), clock: clock)) · the time you set.",
            hour: hour,
            minute: 0
        )
    }
}

/// Aurora describes what was recorded and estimates alertness. It never
/// prescribes doses, bedtimes, wake times, sleep-cycle schedules or a
/// universal caffeine limit. Tests run every user-facing string through this.
public enum CopyRules {
    /// Owner decision (Nov 20, 2026): Aurora gives direct, practical guidance
    /// (when to have a drink, how much is still in you at bed, a suggested
    /// bedtime, "have it by 2 PM"), labeled as an estimate where it is one.
    /// Only two kinds of wording stay out: promising a caffeine amount is
    /// safe, and medical diagnosis or treatment claims. The reaction test is
    /// also never named after the clinical instrument it isn't.
    public static let forbiddenPattern =
        #"\b(safe (amount|dose|limit|level|intake)|(can|will|may) diagnose|diagnoses (your|sleep)|treats? (insomnia|sleep disorders?|narcolepsy)|cures? (insomnia|fatigue)|pvts?|psychomotor vigilance)\b"#

    /// Disclaimers that negate the idea are allowed.
    public static let allowedSentences = ["It is not a recommended or safe amount."]

    public static func violations(in text: String) -> [String] {
        var scrubbed = text
        for sentence in allowedSentences {
            scrubbed = scrubbed.replacingOccurrences(of: sentence, with: "")
        }
        guard let regex = try? NSRegularExpression(pattern: forbiddenPattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(scrubbed.startIndex..., in: scrubbed)
        return regex.matches(in: scrubbed, range: range).compactMap { match in
            Range(match.range, in: scrubbed).map { String(scrubbed[$0]) }
        }
    }
}
