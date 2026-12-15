import Foundation

/// Exports carry only what was recorded. A day with no entries is written
/// with a blank mg and a "no record" status, never 0 mg, and every row names
/// its data source so Sample Data is never mistaken for the user's entries.
public enum Export {
    public struct DailyTotal: Equatable, Sendable {
        public var date: String
        /// `nil`: nothing was recorded that day.
        public var mg: Int?
        public var entries: Int
        public var source: String?

        public init(date: String, mg: Int?, entries: Int, source: String? = nil) {
            self.date = date
            self.mg = mg
            self.entries = entries
            self.source = source
        }
    }

    static func cell(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func row(_ values: [String]) -> String {
        values.map(cell).joined(separator: ",")
    }

    static func dataSource(_ ids: [String]) -> String {
        RecordSource.of(ids: ids)?.rawValue ?? "Manual"
    }

    public static func dailyTotalsCSV(_ rows: [DailyTotal]) -> String {
        let lines = rows.map { total -> String in
            if let mg = total.mg {
                return row([total.date, "\(mg)", "\(total.entries)", "recorded", total.source ?? ""])
            }
            return row([total.date, "", "0", "no record", ""])
        }
        return (["date,mg,entries,status,data_source"] + lines).joined(separator: "\n")
    }

    /// Gap filling stops past this many days (about 100 years). A longer
    /// span only comes from a mistyped or damaged date, and filling it would
    /// mean millions of rows: -8.64e15 ms, the earliest time a store can
    /// hold, is about 100 million days ago.
    public static let maxFilledDays = 36_600

    /// One row per local calendar day from the first recorded day through
    /// today, stepping by calendar date so DST days are neither skipped nor
    /// doubled. When that span is longer than `maxFilledDays`, only days with
    /// entries are listed, so every recorded day is still exported and the
    /// work grows with the entries, not the span.
    public static func dailyTotalRows(_ doses: [Dose], now: Millis, clock: LocalClock) -> [DailyTotal] {
        // A dose without a calendar date can't be placed on a day; it still
        // appears in the entries export.
        let recorded = doses.filter { isValidRecordTime($0.timestamp) && $0.mg.isFinite && $0.timestamp <= now }
        guard let first = recorded.map(\.timestamp).min() else { return [] }
        var byDay: [String: [Dose]] = [:]
        for dose in recorded {
            byDay[clock.isoDay(dose.timestamp), default: []].append(dose)
        }
        func total(_ date: String, _ dayDoses: [Dose]) -> DailyTotal {
            DailyTotal(
                date: date,
                mg: jsRoundInt(dayDoses.reduce(0) { $0 + $1.mg }),
                entries: dayDoses.count,
                source: dataSource(dayDoses.map(\.id))
            )
        }
        var day = clock.startOfDay(first)
        let last = clock.startOfDay(now)
        guard (last - day) / dayMs <= Double(maxFilledDays) else {
            // Recorded days only, grouped by each day's absolute start and
            // listed oldest first; date strings don't sort across BC years.
            var byStart: [Millis: [Dose]] = [:]
            for dose in recorded {
                byStart[clock.startOfDay(dose.timestamp), default: []].append(dose)
            }
            return byStart.keys.sorted().map { start in
                total(clock.isoDay(start), byStart[start] ?? [])
            }
        }
        var rows: [DailyTotal] = []
        while day <= last {
            let date = clock.isoDay(day)
            if let dayDoses = byDay[date] {
                rows.append(total(date, dayDoses))
            } else {
                rows.append(DailyTotal(date: date, mg: nil, entries: 0))
            }
            let next = clock.addingDays(1, to: day)
            guard next > day else { break }
            day = next
        }
        return rows
    }

    public static func doseEntriesCSV(_ doses: [Dose], clock: LocalClock) -> String {
        let lines = AppState.stableSorted(doses.filter { $0.timestamp.isFinite && $0.mg.isFinite }) { $0.timestamp < $1.timestamp }
            .map { dose in
                row([
                    dose.id,
                    clock.isoDay(dose.timestamp),
                    numberText(dose.timestamp),
                    isoTimestamp(dose.timestamp),
                    numberText(dose.mg),
                    dose.source ?? "",
                    dose.note ?? "",
                    dataSource([dose.id]),
                ])
            }
        return (["id,local_date,timestamp,datetime,mg,drink,note,data_source"] + lines).joined(separator: "\n")
    }

    public static func sleepSessionsCSV(_ sessions: [SleepSession], clock: LocalClock) -> String {
        let rows = sessions.sorted { $0.start < $1.start }.map { session in
            row([session.id, clock.isoDay(session.end), isoTimestamp(session.start), isoTimestamp(session.end), numberText((session.end - session.start) / hourMs), session.type.rawValue, SleepModel.sourceLabel(id: session.id), session.note ?? ""])
        }
        return (["id,wake_local_date,start,end,duration_hours,type,data_source,note"] + rows).joined(separator: "\n")
    }

    /// One row per Reaction Test. `protocol` is the test's version: 1 is the
    /// earlier 60-second test, 2 the 30-second test. Scores from different
    /// versions aren't comparable. No rating column: results show no rating
    /// word, so exports don't carry one. The raw milliseconds stay.
    public static func vigilanceSessionsCSV(_ sessions: [VigilanceSession]) -> String {
        let header = [
            "id", "started_at", "completed_at", "duration_ms", "trial_count", "valid_reaction_count",
            "false_start_count", "lapse_count", "median_reaction_ms", "mean_reaction_ms",
            "fastest_reaction_ms", "reaction_std_dev_ms", "score", "data_source", "protocol",
        ].joined(separator: ",")
        let lines = sessions.map { session in
            row([
                session.id,
                isoTimestamp(session.startedAt),
                isoTimestamp(session.completedAt),
                numberText(session.durationMs),
                "\(session.trialCount)",
                "\(session.validReactionCount)",
                "\(session.falseStartCount)",
                "\(session.lapseCount)",
                session.medianReactionMs.map(numberText) ?? "",
                session.meanReactionMs.map(numberText) ?? "",
                session.fastestReactionMs.map(numberText) ?? "",
                session.reactionStdDevMs.map(numberText) ?? "",
                "\(session.score)",
                RecordID.isSample(session.id) ? "Sample Data" : "Recorded",
                "\(session.protocolVersion)",
            ])
        }
        return ([header] + lines).joined(separator: "\n")
    }
}

public enum ExportKind: String, CaseIterable, Identifiable, Sendable {
    case caffeineEntries
    case sleepRecords
    case reactionTests
    case energyCheckIns
    case dailyCaffeineTotals

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .caffeineEntries: "Caffeine entries"
        case .sleepRecords: "Sleep records"
        case .reactionTests: "Reaction tests"
        case .energyCheckIns: "Energy check-ins"
        case .dailyCaffeineTotals: "Daily caffeine totals"
        }
    }

    public var filename: String {
        switch self {
        case .caffeineEntries: "aurora-caffeine-entries.csv"
        case .sleepRecords: "aurora-sleep.csv"
        case .reactionTests: "aurora-reaction-tests.csv"
        case .energyCheckIns: "aurora-energy-check-ins.csv"
        case .dailyCaffeineTotals: "aurora-daily-caffeine.csv"
        }
    }

    public var symbol: String {
        switch self {
        case .caffeineEntries: "cup.and.saucer"
        case .sleepRecords: "moon"
        case .reactionTests: "hand.tap"
        case .energyCheckIns: "hand.raised"
        case .dailyCaffeineTotals: "chart.bar"
        }
    }

    public func subtitle(for state: AppState) -> String {
        switch self {
        case .caffeineEntries: "\(state.doses.count) \(state.doses.count == 1 ? "entry" : "entries"), with source"
        case .sleepRecords: "\(state.sleeps.count) \(state.sleeps.count == 1 ? "record" : "records"), with source"
        case .reactionTests: "\(state.vigilanceSessions.count) \(state.vigilanceSessions.count == 1 ? "test" : "tests"), with source"
        case .energyCheckIns: "\(state.energyCheckIns.count) \(state.energyCheckIns.count == 1 ? "check-in" : "check-ins")"
        case .dailyCaffeineTotals: "By day; empty days read “no record”"
        }
    }

    public func csv(state: AppState, now: Millis, clock: LocalClock) -> String {
        switch self {
        case .caffeineEntries: Export.doseEntriesCSV(state.doses, clock: clock)
        case .sleepRecords: Export.sleepSessionsCSV(state.sleeps, clock: clock)
        case .reactionTests: Export.vigilanceSessionsCSV(state.vigilanceSessions)
        case .energyCheckIns: Export.energyCheckInsCSV(state.energyCheckIns, clock: clock)
        case .dailyCaffeineTotals: Export.dailyTotalsCSV(Export.dailyTotalRows(state.doses, now: now, clock: clock))
        }
    }
}
