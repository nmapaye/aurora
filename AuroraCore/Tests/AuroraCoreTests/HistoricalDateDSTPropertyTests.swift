import Foundation
import Testing
@testable import AuroraCore

@Suite("Historical Bug Properties: Dates & DST")
struct HistoricalDateDSTPropertyTests {
    /// HBP-013 (5b3ccb7e, 0ea3a252 #20, f2ae4804 #27): BC and AD dates never collide; invalid times blank/drop cleanly.
    @Test func bcAndAdNeverCollideAndInvalidTimesBlankOrDrop() throws {
        // 0001-01-01T00:00:00Z in ms
        let adEpochMs: Millis = -62_135_596_800_000
        try PropertyCheck.run("HBP-013", seed: 0x4842500D, iterations: 200) { rng, ctx in
            let tz = rng.pick(from: PropertyGen.dstTimeZones)
            let clock = LocalClock(timeZone: tz)

            // Random BC instant (between -maxRecordTime and just before 1 AD) and AD instant (>= 1 AD)
            let bcDelta = Double(rng.nextInt(in: 2...365_000)) * dayMs + Double(rng.nextInt(in: 0...86_399)) * 1000
            let bcMs = max(-maxRecordTime + dayMs, adEpochMs - bcDelta)
            let adMs = adEpochMs + Double(rng.nextInt(in: 2...800_000)) * dayMs + Double(rng.nextInt(in: 0...86_399)) * 1000

            #expect(isValidRecordTime(bcMs) && isValidRecordTime(adMs), ctx.comment("generated times must be valid"))
            #expect(clock.dayKey(bcMs) != clock.dayKey(adMs),
                    ctx.comment("BC and AD collided on dayKey: \(clock.dayKey(bcMs))"))
            #expect(clock.isoDay(bcMs) != clock.isoDay(adMs),
                    ctx.comment("BC and AD collided on isoDay: \(clock.isoDay(bcMs))"))

            let bcISO = isoTimestamp(bcMs)
            let adISO = isoTimestamp(adMs)
            #expect(!bcISO.isEmpty && !adISO.isEmpty, ctx.comment("valid timestamp produced empty isoTimestamp"))
            #expect(bcISO.hasPrefix("-") || bcISO.hasPrefix("0000-"),
                    ctx.comment("BC isoTimestamp must use astronomical year <= 0000, got \(bcISO)"))

            // Invalid times must blank without trapping
            let bad = PropertyGen.invalidRecordTime(&rng)
            #expect(!isValidRecordTime(bad), ctx.comment("expected invalid time"))
            #expect(clock.calendarDay(bad) == (0, 0, 0), ctx.comment("invalid time non-zero calendarDay"))
            #expect(clock.isoDay(bad).isEmpty, ctx.comment("invalid time non-empty isoDay"))
            #expect(isoTimestamp(bad).isEmpty, ctx.comment("invalid time non-empty isoTimestamp"))

            // AppState.droppingInvalidTimes() is idempotent and removes every invalid time
            var state = AppState()
            state.doses = [
                Dose(id: "good-d", timestamp: adMs, mg: 95),
                Dose(id: "bad-d", timestamp: bad, mg: 95),
            ]
            state.sleeps = [
                SleepSession(id: "good-s", start: adMs - 7 * hourMs, end: adMs),
                SleepSession(id: "bad-s", start: bad, end: adMs),
                SleepSession(id: "bad-s2", start: adMs, end: bad),
            ]
            state.vigilanceSessions = [
                VigilanceSession(
                    id: "bad-v", startedAt: bad, completedAt: adMs, durationMs: 30_000,
                    trialCount: 0, validReactionCount: 0, falseStartCount: 0, lapseCount: 0,
                    medianReactionMs: nil, meanReactionMs: nil, fastestReactionMs: nil, reactionStdDevMs: nil,
                    score: 50, rating: .steady
                )
            ]
            state.onboarding.completedAt = bad
            state.healthSync.lastSyncedAt = bad

            let cleaned = state.droppingInvalidTimes()
            #expect(cleaned.droppingInvalidTimes() == cleaned, ctx.comment("droppingInvalidTimes must be idempotent"))
            #expect(cleaned.doses.map(\.id) == ["good-d"], ctx.comment("bad dose survived"))
            #expect(cleaned.sleeps.map(\.id) == ["good-s"], ctx.comment("bad sleep survived"))
            #expect(cleaned.vigilanceSessions.isEmpty, ctx.comment("bad vigilance survived"))
            #expect(cleaned.onboarding.completedAt == nil && cleaned.healthSync.lastSyncedAt == nil,
                    ctx.comment("bad metadata timestamps survived"))
        }
    }

    /// HBP-014 (3aff8aee #20): Daily totals export bounds far-past spans, keeps empty days as "no record", and quotes CSV safely.
    @Test func exportDailyTotalsBoundedHonestAndCSVSafe() throws {
        try PropertyCheck.run("HBP-014", seed: 0x4842500E, iterations: 120) { rng, ctx in
            let now = PropertyGen.referenceNow
            let clock = LocalClock(timeZone: rng.pick(from: PropertyGen.dstTimeZones))
            var doses: [Dose] = []

            let farPast = rng.nextBool()
            if farPast {
                // Span far beyond Export.maxFilledDays (e.g., 500 years or BC)
                let yearsAgo = Double(rng.nextInt(in: 200...3000))
                let pastTs = max(-maxRecordTime + dayMs, now - yearsAgo * 365.25 * dayMs)
                doses.append(Dose(id: "far-past", timestamp: pastTs, mg: Double(rng.nextInt(in: 10...200)), source: "Drip"))
            }

            let count = rng.nextInt(in: 0...8)
            for i in 0..<count {
                let offsetDays = rng.nextInt(in: 0...30)
                let ts = now - Double(offsetDays) * dayMs - Double(rng.nextInt(in: 0...12)) * hourMs
                let special = rng.pick(from: ["Drip", "Cafe \"Au Lait\"", "Tea, Black", "Line1\nLine2", "Espresso"])
                doses.append(Dose(id: "d-\(i)", timestamp: ts, mg: Double(rng.nextInt(in: 5...250)), source: special, note: special))
            }
            if rng.nextBool() {
                doses.append(Dose(id: "invalid-d", timestamp: PropertyGen.invalidRecordTime(&rng), mg: 95))
            }
            if rng.nextBool() {
                doses.append(Dose(id: "future-d", timestamp: now + 2 * hourMs, mg: 95))
            }

            let rows = Export.dailyTotalRows(doses, now: now, clock: clock)
            let validRecorded = doses.filter { isValidRecordTime($0.timestamp) && $0.mg.isFinite && $0.timestamp <= now }

            if validRecorded.isEmpty {
                #expect(rows.isEmpty, ctx.comment("expected empty rows with no valid recorded doses"))
            } else {
                let firstDay = clock.startOfDay(validRecorded.map(\.timestamp).min()!)
                let lastDay = clock.startOfDay(now)
                if (lastDay - firstDay) / dayMs > Double(Export.maxFilledDays) {
                    let expectedDays = Set(validRecorded.map { clock.startOfDay($0.timestamp) }).count
                    #expect(rows.count == expectedDays, ctx.comment("far-past export must list only recorded days (\(expectedDays)), got \(rows.count)"))
                    #expect(rows.allSatisfy { $0.mg != nil && $0.entries > 0 }, ctx.comment("far-past fallback must not emit empty gap rows"))
                } else {
                    #expect(rows.count <= Export.maxFilledDays + 2, ctx.comment("dailyTotalRows exceeded bound: \(rows.count)"))
                }

                // Every zero-entry gap row must have mg == nil and CSV line "no record"
                let totalsCSV = Export.dailyTotalsCSV(rows)
                for row in rows where row.entries == 0 {
                    #expect(row.mg == nil, ctx.comment("empty day must have nil mg, never 0"))
                }
                let emptyRowCount = rows.filter { $0.entries == 0 }.count
                if emptyRowCount > 0 {
                    #expect(totalsCSV.contains("\"no record\""), ctx.comment("CSV missing 'no record' status for empty day"))
                }
            }

            // RFC-4180 quote parity across dose & sleep CSVs
            let doseCSV = Export.doseEntriesCSV(doses, clock: clock)
            let quoteCount = doseCSV.filter { $0 == "\"" }.count
            #expect(quoteCount.isMultiple(of: 2), ctx.comment("unbalanced quotes in doseEntriesCSV"))
            #expect(doseCSV.hasPrefix("id,local_date,timestamp,datetime,mg,drink,note,data_source"), ctx.comment("missing CSV header"))
        }
    }

    /// HBP-015a (6261e829 #95, 92247045 #34): DST resolution round-trips exact/repeated times and never shifts skipped/invalid times.
    @Test func dstResolutionRoundTripAndAmbiguityInvariants() throws {
        let transitionDays: [(year: Int, month: Int, day: Int)] = [
            (2025, 3, 9), (2025, 11, 2),
            (2026, 3, 8), (2026, 11, 1),
            (2026, 3, 29), (2026, 10, 25),
            (2026, 4, 5), (2026, 10, 4),
        ]
        let invalidDates: [CutoffScenario.LocalTime] = [
            .init(year: 2026, month: 2, day: 29, hour: 12, minute: 0),
            .init(year: 2026, month: 2, day: 30, hour: 10, minute: 0),
            .init(year: 2026, month: 4, day: 31, hour: 10, minute: 0),
            .init(year: 2026, month: 13, day: 1, hour: 10, minute: 0),
            .init(year: 2026, month: 6, day: 15, hour: 24, minute: 0),
            .init(year: 2026, month: 6, day: 15, hour: 12, minute: 60),
        ]

        try PropertyCheck.run("HBP-015a", seed: 0x4842500F, iterations: 250) { rng, ctx in
            let tz = rng.pick(from: PropertyGen.dstTimeZones)

            if rng.nextInt(in: 0...5) == 0 {
                let bad = rng.pick(from: invalidDates)
                #expect(CutoffScenario.resolve(bad, in: tz) == .invalid,
                        ctx.comment("invalid date \(bad) did not return .invalid"))
                return
            }

            let date = rng.pick(from: transitionDays)
            let hour = rng.nextInt(in: 0...3) // concentrate on 00:00..03:59 DST transition window
            let minute = rng.pick(from: [0, 15, 30, 45])
            let local = CutoffScenario.LocalTime(year: date.year, month: date.month, day: date.day, hour: hour, minute: minute)
            let res = CutoffScenario.resolve(local, in: tz)

            switch res {
            case .exact(let ms):
                #expect(CutoffScenario.LocalTime(ms, timeZone: tz) == local,
                        ctx.comment("exact instant \(ms) did not round-trip to \(local) in \(tz.identifier)"))
            case .repeated(let first, let second):
                #expect(first < second, ctx.comment("repeated instants out of order"))
                #expect(CutoffScenario.LocalTime(first, timeZone: tz) == local && CutoffScenario.LocalTime(second, timeZone: tz) == local,
                        ctx.comment("repeated instants did not both round-trip to \(local) in \(tz.identifier)"))
            case .skipped:
                // Probe every 15 minutes around the UTC equivalent to verify no instant maps to `local`
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = TimeZone(identifier: "UTC")!
                let approx = utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day, hour: hour, minute: minute))!.timeIntervalSince1970 * 1000
                for step in -120...120 {
                    let probe = approx + Double(step) * 15 * minuteMs
                    #expect(CutoffScenario.LocalTime(probe, timeZone: tz) != local,
                            ctx.comment("skipped local time \(local) actually existed at \(probe) in \(tz.identifier)"))
                }
            case .invalid:
                Issue.record(ctx.comment("valid calendar date \(local) returned .invalid"))
            }
        }
    }

    /// HBP-015b (6261e829, 2829af54 #95): SleepTimeChip resolves through shared DST resolver; unsupported day words clarify/showCapabilities.
    @Test func sleepChipAndDayWordRoutingInvariants() throws {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        let eastern = TimeZone(identifier: "America/New_York")!
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!

        // 2026-03-08 08:00 UTC = 00:00 PST (before 02:00 spring forward)
        let springMidnightPST = utc.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 8, minute: 0))!.timeIntervalSince1970 * 1000
        // 2026-11-01 07:00 UTC = 00:00 PDT (before 01:00 fall back)
        let fallMidnightPDT = utc.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 7, minute: 0))!.timeIntervalSince1970 * 1000

        let springChip = CaffeineAtTime.SleepTimeChip(minuteOfDay: 2 * 60 + 30, nights: 5)
        let fallChip = CaffeineAtTime.SleepTimeChip(minuteOfDay: 1 * 60 + 30, nights: 5)

        let unsupportedDays = ["monday", "tuesday", "friday", "weekend", "next week", "in 3 days", "march 15", "12/25"]
        let pastDayQueries = [
            "how much caffeine did i have yesterday at 3pm?",
            "how much caffeine was in me last night at 10pm?",
            "how much caffeine did i have at 2pm yesterday?",
        ]

        try PropertyCheck.run("HBP-015b", seed: 0x48425010, iterations: 120) { rng, ctx in
            let tz = rng.pick(from: [pacific, eastern])
            let springOffset = tz == pacific ? 0.0 : -3 * hourMs
            let fallOffset = tz == pacific ? 0.0 : -1 * hourMs

            let springRes = springChip.nextStart(after: springMidnightPST + springOffset, timeZone: tz)
            #expect(springRes == .skipped, ctx.comment("SleepTimeChip 2:30 AM on spring-forward must be .skipped, got \(springRes)"))

            let fallRes = fallChip.nextStart(after: fallMidnightPDT + fallOffset, timeZone: tz)
            guard case .repeated(let first, let second) = fallRes, first < second else {
                Issue.record(ctx.comment("SleepTimeChip 1:30 AM on fall-back must be .repeated, got \(fallRes)"))
                return
            }

            let badDay = rng.pick(from: unsupportedDays)
            let dayQuery = "how much caffeine will i have at \(rng.nextInt(in: 1...11))pm \(badDay)?"
            #expect(CaffeineQuestion.route(dayQuery) == .clarify(CaffeineQuestion.dayClarification),
                    ctx.comment("unsupported day query '\(dayQuery)' did not clarify"))

            let pastQuery = rng.pick(from: pastDayQueries)
            #expect(CaffeineQuestion.route(pastQuery) == .showCapabilities,
                    ctx.comment("past-day query '\(pastQuery)' did not route to .showCapabilities"))
        }
    }

    /// HBP-015c (5b3ccb7e, 92247045 #34): LocalClock dayBounds span 23–25h across DST; cutoffAnnotation keeps local hour across DST.
    @Test func dstDayBoundsAndCutoffAnnotationInvariants() throws {
        try PropertyCheck.run("HBP-015c", seed: 0x48425011, iterations: 150) { rng, ctx in
            let tz = rng.pick(from: PropertyGen.dstTimeZones)
            let clock = LocalClock(timeZone: tz)
            // Sample around 2026 transition months as well as arbitrary days
            let dayShift = Double(rng.nextInt(in: -365...365)) * dayMs
            let minuteShift = Double(rng.nextInt(in: 0...1439)) * minuteMs
            let instant = PropertyGen.referenceNow + dayShift + minuteShift

            let bounds = clock.dayBounds(instant)
            #expect(bounds.start <= instant && instant < bounds.end,
                    ctx.comment("instant \(instant) outside own dayBounds \(bounds)"))
            let length = bounds.end - bounds.start
            #expect(length >= 23 * hourMs && length <= 25 * hourMs,
                    ctx.comment("day length \(length / hourMs)h outside 23...25h in \(tz.identifier)"))

            // cutoffAnnotation nil when unset/non-finite; keeps local hour when moving to tomorrow
            #expect(Summary.cutoffAnnotation(now: instant, cutoffHour: nil, doses: [], clock: clock, formatTime: PropertyGen.fixedDateText.clockTime) == nil,
                    ctx.comment("nil cutoffHour produced annotation"))
            #expect(Summary.cutoffAnnotation(now: instant, cutoffHour: .nan, doses: [], clock: clock, formatTime: PropertyGen.fixedDateText.clockTime) == nil,
                    ctx.comment("NaN cutoffHour produced annotation"))

            let cutoffHour = Double(rng.nextInt(in: 0...23))
            let doses = [Dose(id: "d1", timestamp: clock.startOfDay(instant) + hourMs, mg: 95)]
            if let ann = Summary.cutoffAnnotation(now: instant, cutoffHour: cutoffHour, doses: doses, clock: clock, formatTime: PropertyGen.fixedDateText.clockTime) {
                #expect(clock.hour(ann.at) == Int(cutoffHour), ctx.comment("annotation at wrong local hour"))
                #expect(clock.hour(ann.nextAt) == Int(cutoffHour), ctx.comment("annotation nextAt drifted local hour across DST"))
            }
        }
    }
}
