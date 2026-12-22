import Foundation

/// Locale-dependent text for times and dates. Screens use `.current`; tests
/// pass fixed closures so results don't depend on the machine's locale.
public struct DateText: Sendable {
    /// "9:41 AM"
    public var clockTime: @Sendable (Millis) -> String
    /// "Sep 24"
    public var shortDate: @Sendable (Millis) -> String
    /// "Sun, Sep 21"
    public var weekdayDate: @Sendable (Millis) -> String
    /// "Sun, Sep 27, 2026, 9:41 AM"
    public var fullDateTime: @Sendable (Millis) -> String

    public init(
        clockTime: @escaping @Sendable (Millis) -> String,
        shortDate: @escaping @Sendable (Millis) -> String,
        weekdayDate: @escaping @Sendable (Millis) -> String,
        fullDateTime: @escaping @Sendable (Millis) -> String
    ) {
        self.clockTime = clockTime
        self.shortDate = shortDate
        self.weekdayDate = weekdayDate
        self.fullDateTime = fullDateTime
    }

    public static func localized(locale: Locale = .current, timeZone: TimeZone = .current) -> DateText {
        func formatter(_ template: String) -> @Sendable (Millis) -> String {
            { ms in
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.timeZone = timeZone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter.string(from: Date(timeIntervalSince1970: ms / 1000))
            }
        }
        return DateText(
            clockTime: formatter("jmm"),
            shortDate: formatter("MMMd"),
            weekdayDate: formatter("EEEMMMd"),
            fullDateTime: formatter("EEEMMMdyyyyjmm")
        )
    }

    public static var current: DateText { localized() }

    /// "4:00 PM" for a whole hour from 0 to 23.
    public func clockHour(_ hour: Double, clock: LocalClock) -> String {
        let whole = Int(clamp(jsRound(hour), 0, 23))
        let reference = clock.setTime(Millis(1_767_225_600_000), hour: whole)
        return clockTime(reference)
    }
}

/// "7h 5m" from milliseconds, rounded to the minute.
public func formatHoursMinutes(durationMs: Millis) -> String {
    let totalMinutes = jsRoundInt(durationMs / minuteMs)
    // Floor division, as Math.floor(total / 60) gave, without the
    // `hours * 60` that overflows when totalMinutes saturates at Int.min.
    let (quotient, remainder) = totalMinutes.quotientAndRemainder(dividingBy: 60)
    let hours = remainder < 0 ? quotient - 1 : quotient
    let minutes = remainder < 0 ? remainder + 60 : remainder
    return "\(hours)h \(minutes)m"
}

/// "7h 5m" from hours, rounded to the minute.
public func formatSleepHours(_ hours: Double) -> String {
    formatHoursMinutes(durationMs: hours * hourMs)
}

/// "40m", "2h", "7h 15m": compact gaps for context lines.
public func formatGap(durationMs: Millis) -> String {
    let totalMinutes = jsRoundInt(abs(durationMs) / minuteMs)
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    if hours == 0 { return "\(minutes)m" }
    return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
}

func plural(_ count: Int, _ one: String, _ many: String? = nil) -> String {
    "\(count) \(count == 1 ? one : (many ?? one + "s"))"
}

/// Whole-number text the way JavaScript prints a number: "95", "12.5".
public func numberText(_ value: Double) -> String {
    if value.rounded() == value, abs(value) < 1e15 {
        return String(Int64(value))
    }
    return String(value)
}

/// Locale- and timezone-exact labels for the timeline chart, self-labeled alertness
/// readouts, and AccessibilityXXXL endpoint summaries.
public enum TimelineLabels {
    public struct Endpoint: Equatable, Sendable {
        public let date: String?
        public let time: String

        public init(date: String?, time: String) {
            self.date = date
            self.time = time
        }
    }

    public static let alertnessEstimateLabel = "Alertness estimate"
    public static let missingAlertnessNote = "Needs 3h+ sleep in prior 18h for alertness."

    /// Formats a modeled alertness score with explicit `/100` denominator (never `%` or observed).
    public static func alertnessScoreValue(_ score: Int) -> String {
        "\(score)/100"
    }

    public static func alertnessSummaryText(_ score: Int) -> String {
        "\(alertnessEstimateLabel) \(alertnessScoreValue(score))"
    }

    public static func windowDurationLabel(start: Millis, end: Millis) -> String {
        let totalMinutes = max(0, jsRoundInt((end - start) / minuteMs))
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if minutes == 0 {
            return plural(hours, "hour")
        }
        if hours == 0 {
            return "\(minutes)m"
        }
        return "\(hours)h \(minutes)m"
    }

    public static func projectionCardTitle(
        isCaffeineMode: Bool,
        windowStart: Millis,
        windowEnd: Millis
    ) -> String {
        let prefix = isCaffeineMode ? "Estimated caffeine" : EnergyEstimate.title
        return "\(prefix) · \(windowDurationLabel(start: windowStart, end: windowEnd))"
    }

    public static func projectionAccessibilitySummary(
        isCaffeineMode: Bool,
        windowStart: Millis,
        windowEnd: Millis,
        clock: LocalClock,
        text: DateText
    ) -> String {
        let prefix = isCaffeineMode ? "Estimated caffeine" : EnergyEstimate.title
        let duration = windowDurationLabel(start: windowStart, end: windowEnd)
        let range = windowRange(start: windowStart, end: windowEnd, clock: clock, text: text)
        return "\(prefix), \(duration). \(range). Modeled."
    }

    public static func caffeineSecondaryWithoutAlertness(kindText: String) -> String {
        "\(kindText) · Alertness needs sleep"
    }

    /// True when two instants fall on different local calendar days in `clock.timeZone`.
    public static func spansMultipleDays(start: Millis, end: Millis, clock: LocalClock) -> Bool {
        clock.dayKey(start) != clock.dayKey(end)
    }

    /// Unambiguous window range across midnight and DST transitions.
    public static func windowRange(start: Millis, end: Millis, clock: LocalClock, text: DateText) -> String {
        if spansMultipleDays(start: start, end: end, clock: clock) {
            return "\(text.shortDate(start)), \(text.clockTime(start)) – \(text.shortDate(end)), \(text.clockTime(end))"
        }
        return "\(text.shortDate(start)), \(text.clockTime(start)) – \(text.clockTime(end))"
    }

    /// Includes the short local date only when `instant` falls on a different calendar day than `reference`.
    public static func contextualTime(_ instant: Millis, reference: Millis, clock: LocalClock, text: DateText) -> String {
        if clock.dayKey(instant) != clock.dayKey(reference) {
            return "\(text.shortDate(instant)), \(text.clockTime(instant))"
        }
        return text.clockTime(instant)
    }

    public static func compactHour(_ instant: Millis, locale: Locale = .current, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("j")
        return formatter.string(from: Date(timeIntervalSince1970: instant / 1000))
    }

    /// Builds a sparse axis endpoint pair with a short calendar date when the window crosses midnight.
    public static func endpoint(
        at instant: Millis,
        windowStart: Millis,
        windowEnd: Millis,
        clock: LocalClock,
        text: DateText,
        locale: Locale = .current
    ) -> Endpoint {
        let multiDay = spansMultipleDays(start: windowStart, end: windowEnd, clock: clock)
        let hour = compactHour(instant, locale: locale, timeZone: clock.timeZone)
        let startHour = compactHour(windowStart, locale: locale, timeZone: clock.timeZone)
        let endHour = compactHour(windowEnd, locale: locale, timeZone: clock.timeZone)
        let timeText = (!multiDay && startHour == endHour) ? text.clockTime(instant) : hour
        return Endpoint(date: multiDay ? text.shortDate(instant) : nil, time: timeText)
    }

    /// Compact local short-date cue placed on the first strided time tick of a new calendar day.
    public static func strideTickDateCue(
        at instant: Millis,
        windowStart: Millis,
        strideHours: Int = 6,
        clock: LocalClock,
        text: DateText
    ) -> String? {
        let tickDay = clock.dayKey(instant)
        guard tickDay != clock.dayKey(windowStart) else { return nil }
        let previous = instant - Double(strideHours) * hourMs
        guard clock.dayKey(previous) != tickDay else { return nil }
        let dayStart = clock.startOfDay(instant)
        if dayStart >= windowStart && clock.hour(instant) >= strideHours {
            return nil
        }
        return text.shortDate(instant)
    }
}
