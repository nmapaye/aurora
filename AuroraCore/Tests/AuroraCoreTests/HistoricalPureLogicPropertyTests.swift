import Foundation
import Testing
@testable import AuroraCore

@Suite("Historical Bug Properties: Pure Logic")
struct HistoricalPureLogicPropertyTests {
    private static let utc = LocalClock(timeZone: TimeZone(identifier: "UTC")!)
    private static let pacific = LocalClock(timeZone: TimeZone(identifier: "America/Los_Angeles")!)

    /// HBP-001 (39755ff3 #20, a38ab5c9 #95): Huge/non-finite stored numbers never trap in Int(_:), formatting, or displayMg.
    @Test func extremeNumbersNeverTrapAndSaturate() throws {
        try PropertyCheck.run("HBP-001", seed: 0x48425001, iterations: 250) { rng, ctx in
            let value = PropertyGen.extremeDouble(&rng)

            let sat = saturatingInt(value)
            if value.isNaN {
                #expect(sat == 0, ctx.comment("NaN must saturate to 0"))
            } else if value >= Double(Int.max) {
                #expect(sat == .max, ctx.comment("value=\(value) must saturate to Int.max"))
            } else if value <= Double(Int.min) {
                #expect(sat == .min, ctx.comment("value=\(value) must saturate to Int.min"))
            } else {
                #expect(sat == Int(value), ctx.comment("finite in-range value=\(value)"))
            }

            let roundedInt = jsRoundInt(value)
            if value.isNaN {
                #expect(roundedInt == 0, ctx.comment("jsRoundInt(NaN)"))
            } else if value.isFinite, abs(value) < 1e15 {
                #expect(Double(roundedInt) == jsRound(value), ctx.comment("jsRoundInt exactness for \(value)"))
            }

            let hm = formatHoursMinutes(durationMs: value)
            let gap = formatGap(durationMs: value)
            let target = OnboardingCopy.formatSleepTarget(value)
            let numTxt = numberText(value)
            #expect(!hm.isEmpty && !gap.isEmpty && !target.value.isEmpty && !numTxt.isEmpty, ctx.comment("formatted strings non-empty for \(value)"))

            let disp = CaffeineAtTime.displayMg(value)
            if !value.isFinite {
                #expect(disp == 0, ctx.comment("displayMg non-finite must be 0, got \(disp)"))
            } else {
                let limit = Int(CaffeineAtTime.displayLimit)
                #expect(abs(disp) <= limit, ctx.comment("displayMg out of bounds: \(disp)"))
                if abs(value) < 1e14 {
                    #expect(disp % 5 == 0, ctx.comment("displayMg must be multiple of 5 for \(value), got \(disp)"))
                }
            }
        }
    }

    /// HBP-002 (2038adf5, 486210fd, d031d6ac, 1d14703e, d410c8ba): Sleep merge idempotence, 24h debt cap, and main-sleep eligibility.
    @Test func sleepMergeAndMainSleepEligibilityInvariants() throws {
        try PropertyCheck.run("HBP-002", seed: 0x48425002, iterations: 200) { rng, ctx in
            let now = PropertyGen.referenceNow
            let count = rng.nextInt(in: 0...10)
            let sleeps = (0..<count).map { PropertyGen.sleepSession(&rng, around: now, index: $0) }
            let doses = (0..<rng.nextInt(in: 0...6)).map { PropertyGen.dose(&rng, around: now, index: $0) }
            let gapMs: Millis = rng.pick(from: [0, SleepIntervals.briefAwakeningMs])

            let merged = SleepIntervals.merge(sleeps, gapMs: gapMs)
            // Idempotence
            #expect(SleepIntervals.merge(merged, gapMs: gapMs) == merged, ctx.comment("merge must be idempotent"))
            // Permutation invariance
            let shuffledSleeps = rng.shuffled(sleeps)
            #expect(SleepIntervals.merge(shuffledSleeps, gapMs: gapMs) == merged, ctx.comment("merge must be permutation-invariant"))
            // Strict ordering and gap > gapMs
            for idx in merged.indices {
                #expect(merged[idx].end > merged[idx].start, ctx.comment("merged interval empty"))
                if idx > 0 {
                    #expect(merged[idx].start - merged[idx - 1].end > gapMs, ctx.comment("adjacent merged intervals closer than gapMs"))
                }
            }
            let validInputs = sleeps.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            let inputTotal = validInputs.reduce(0.0) { $0 + ($1.end - $1.start) }
            let maxGapBudget = Double(max(0, validInputs.count - 1)) * gapMs
            let mergedTotal = merged.reduce(0.0) { $0 + ($1.end - $1.start) }
            #expect(mergedTotal <= inputTotal + maxGapBudget + 1e-6, ctx.comment("merged duration exceeded sum of inputs plus gap budget"))

            // Sleep debt bounded [0, 24] and invariant under duplicating sessions
            let hours24 = SleepDebt.totalHoursLast24(at: now, sleeps: sleeps)
            #expect(hours24 >= 0 && hours24 <= 24.0 + 1e-9, ctx.comment("totalHoursLast24 out of range: \(hours24)"))
            let duplicated = sleeps + sleeps.prefix(max(0, count / 2))
            let hoursDup = SleepDebt.totalHoursLast24(at: now, sleeps: duplicated)
            #expect(abs(hours24 - hoursDup) < 1e-9, ctx.comment("duplicate sleeps changed totalHoursLast24"))

            // Alertness eligibility iff merged clipped sleep >= 3h ending >= now - 18h
            let clipped = sleeps.filter { $0.start < now }.map { Interval(start: $0.start, end: min($0.end, now)) }
            let eligible = SleepIntervals.merge(clipped, gapMs: SleepIntervals.briefAwakeningMs).contains {
                $0.end >= now - 18 * hourMs && $0.end - $0.start >= 3 * hourMs
            }
            let inputs = EstimateInputs(halfLifeHours: 5, targetSleepHours: 8, clock: Self.utc)
            let est = Summary.estimateAlertness(at: now, doses: doses, sleeps: sleeps, inputs: inputs)
            let estShuffled = Summary.estimateAlertness(at: now, doses: rng.shuffled(doses), sleeps: shuffledSleeps, inputs: inputs)
            #expect(est == estShuffled, ctx.comment("estimateAlertness must be permutation-invariant"))
            switch est {
            case .estimated(let score, _, _):
                #expect(eligible, ctx.comment("scored without recent main sleep"))
                #expect((0...100).contains(score), ctx.comment("score \(score) out of 0...100"))
            case .needsSleep:
                #expect(!eligible, ctx.comment("returned needsSleep despite eligible main sleep"))
            }

            // Brief awakening (< 30m) inside a 6h recent sleep must remain eligible
            let fragmentStart = now - 8 * hourMs
            let fragmentA = SleepSession(id: "manual:sleep:a", start: fragmentStart, end: fragmentStart + 3 * hourMs)
            let fragmentB = SleepSession(id: "manual:sleep:b", start: fragmentStart + 3 * hourMs + 20 * minuteMs, end: fragmentStart + 6 * hourMs + 20 * minuteMs)
            let bridged = Summary.estimateAlertness(at: now, doses: doses, sleeps: [fragmentA, fragmentB], inputs: inputs)
            #expect(bridged.score != nil, ctx.comment("20m brief awakening should merge into eligible main sleep"))
        }
    }

    /// HBP-003 (bb4f9a61 #20, 0693f220 #34, 273003eb #17): Sample Data and Health records stay read-only and never export.
    @Test func readOnlySampleAndHealthRecordsNeverMutateOrExport() throws {
        try PropertyCheck.run("HBP-003", seed: 0x48425003, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            var state = AppState()
            state.prefs.cutoffHour = 14
            state.appearanceMode = rng.pick(from: AppearanceMode.allCases)
            state.completeOnboarding(now: now)

            for i in 0..<rng.nextInt(in: 1...6) {
                state.addDose(PropertyGen.dose(&rng, around: now, index: i, allowSample: true, allowHealth: true))
            }
            for i in 0..<rng.nextInt(in: 1...6) {
                state.sleeps.append(PropertyGen.sleepSession(&rng, around: now, index: i, allowSample: true, allowHealth: true))
            }
            if rng.nextBool() {
                state.loadSampleData(now: now, clock: Self.pacific)
            }

            let initialReadOnlyDoses = state.doses.filter { RecordID.isSample($0.id) || RecordID.isHealthCaffeine($0.id) }
            let initialReadOnlySleeps = state.sleeps.filter { RecordID.isSample($0.id) || RecordID.isHealthSleep($0.id) }

            for dose in state.doses {
                if RecordID.isSample(dose.id) || RecordID.isHealthCaffeine(dose.id) {
                    #expect(state.enqueueHealthExport(.saveCaffeine, doseID: dose.id, now: now, id: "act-\(dose.id)") == nil,
                            ctx.comment("enqueued Health export for read-only dose \(dose.id)"))
                    state.updateDose(id: dose.id, timestamp: now, mg: 999, source: "Hacked", note: "Hacked")
                    state.removeDose(id: dose.id)
                }
            }
            for sleep in state.sleeps where RecordID.isSample(sleep.id) || RecordID.isHealthSleep(sleep.id) {
                state.updateManualSleep(id: sleep.id, end: now + hourMs)
                state.removeManualSleep(id: sleep.id)
            }

            let afterReadOnlyDoses = state.doses.filter { RecordID.isSample($0.id) || RecordID.isHealthCaffeine($0.id) }
            let afterReadOnlySleeps = state.sleeps.filter { RecordID.isSample($0.id) || RecordID.isHealthSleep($0.id) }
            #expect(afterReadOnlyDoses == initialReadOnlyDoses, ctx.comment("read-only doses mutated or deleted"))
            #expect(afterReadOnlySleeps == initialReadOnlySleeps, ctx.comment("read-only sleeps mutated or deleted"))

            let nonSampleDoses = state.doses.filter { !RecordID.isSample($0.id) }
            let nonSampleSleeps = state.sleeps.filter { !RecordID.isSample($0.id) }
            state.clearSampleData()
            #expect(state.doses == nonSampleDoses, ctx.comment("clearSampleData affected non-sample doses"))
            #expect(state.sleeps == nonSampleSleeps, ctx.comment("clearSampleData affected non-sample sleeps"))
            #expect(!state.demoMode, ctx.comment("demoMode remained true after clearSampleData"))

            let savedPrefs = state.prefs
            let savedAppearance = state.appearanceMode
            let savedOnboarding = state.onboarding
            state.deleteAllData()
            #expect(state.doses.isEmpty && state.sleeps.isEmpty && state.vigilanceSessions.isEmpty && state.energyCheckIns.isEmpty,
                    ctx.comment("deleteAllData left records behind"))
            #expect(state.prefs == savedPrefs && state.appearanceMode == savedAppearance && state.onboarding == savedOnboarding,
                    ctx.comment("deleteAllData altered settings/onboarding"))
        }
    }

    /// HBP-004 (959d73c6 #95): Signed, grouped, or malformed amount tokens yield nil value (never keep trailing digits); plain numbers parse.
    @Test func mgTokenRejectsSignedGroupedMalformedAndParsesPlain() throws {
        try PropertyCheck.run("HBP-004", seed: 0x48425004, iterations: 200) { rng, ctx in
            let whole = rng.nextInt(in: 1...999)
            let space = rng.nextBool() ? " " : ""
            let unit = rng.pick(from: ["mg", "MG", "Mg"])

            let sign = rng.pick(from: ["-", "+", "−"])
            let signed = "had \(sign)\(whole)\(space)\(unit) earlier"
            let signedMatches = MgToken.matches(in: signed)
            #expect(signedMatches.count == 1 && signedMatches[0].value == nil,
                    ctx.comment("signed token '\(signed)' parsed as \(String(describing: signedMatches.map(\.value)))"))

            let thousands = rng.nextInt(in: 1...9)
            let hundreds = String(format: "%03d", rng.nextInt(in: 0...999))
            let grouped = "about \(thousands),\(hundreds)\(space)\(unit)"
            let groupedMatches = MgToken.matches(in: grouped)
            #expect(groupedMatches.count == 1 && groupedMatches[0].value == nil,
                    ctx.comment("grouped token '\(grouped)' parsed as \(String(describing: groupedMatches.map(\.value)))"))

            let malformed = "drink \(rng.nextInt(in: 1...9)).\(rng.nextInt(in: 0...9)).\(rng.nextInt(in: 0...9))\(space)\(unit)"
            let malformedMatches = MgToken.matches(in: malformed)
            #expect(malformedMatches.count == 1 && malformedMatches[0].value == nil,
                    ctx.comment("malformed token '\(malformed)' parsed as \(String(describing: malformedMatches.map(\.value)))"))

            let plainNum: String
            let expected: Double
            if rng.nextBool() {
                plainNum = "\(whole)"
                expected = Double(whole)
            } else {
                let dec = rng.nextInt(in: 1...9)
                plainNum = "\(whole).\(dec)"
                expected = Double(plainNum)!
            }
            let plain = "coffee \(plainNum)\(space)\(unit)"
            let plainMatches = MgToken.matches(in: plain)
            #expect(plainMatches.count == 1 && plainMatches[0].value == expected,
                    ctx.comment("plain token '\(plain)' expected \(expected), got \(String(describing: plainMatches.map(\.value)))"))
        }
    }

    /// HBP-005 (a38ab5c9, b0b2b14b, 9c1b50b9 #95): Amount bounds (whole 1...1999), half-life guard, future dose exclusion, display rounding.
    @Test func caffeineAtTimeAmountBoundsFutureAndDisplayInvariants() throws {
        try PropertyCheck.run("HBP-005", seed: 0x48425005, iterations: 200) { rng, ctx in
            let now = PropertyGen.referenceNow
            let doses = (0..<rng.nextInt(in: 0...6)).map { PropertyGen.dose(&rng, around: now, index: $0) }
            let targetOffsets = (0..<rng.nextInt(in: 1...4)).map { Double($0 * rng.nextInt(in: 1...6)) * hourMs }
            let targets = targetOffsets.map { now + $0 }.sorted()

            // Invalid half-life or invalid unlogged amount must produce problems and empty rows
            let badHalfLife = rng.pick(from: [0.0, -3.0, .nan, .infinity, -.infinity])
            let hlRes = CaffeineAtTime.evaluate(doses: doses, unlogged: nil, halfLifeHours: badHalfLife, targets: targets, now: now)
            #expect(hlRes.problems.contains(.invalidHalfLife) && hlRes.rows.isEmpty,
                    ctx.comment("invalid halfLife \(badHalfLife) was not rejected"))

            let badAmount = rng.pick(from: [0.0, -50.0, 2000.0, 12.5, .nan, .infinity])
            let badUnlogged = CaffeineAtTime.UnloggedDrink(mg: badAmount, at: now, provenance: .typed)
            let amtRes = CaffeineAtTime.evaluate(doses: doses, unlogged: badUnlogged, halfLifeHours: 5, targets: targets, now: now)
            #expect(amtRes.problems.contains(.invalidAmount) && amtRes.rows.isEmpty,
                    ctx.comment("invalid unlogged amount \(badAmount) was not rejected"))

            // Valid evaluation invariants
            let validUnlogged: CaffeineAtTime.UnloggedDrink? = rng.nextBool()
                ? CaffeineAtTime.UnloggedDrink(mg: Double(rng.nextInt(in: 1...1999)), at: now - Double(rng.nextInt(in: 0...360)) * minuteMs, provenance: .typed)
                : nil
            let res = CaffeineAtTime.evaluate(doses: doses, unlogged: validUnlogged, halfLifeHours: rng.nextDouble(in: 2.5...10.0), targets: targets, now: now)
            #expect(res.problems.isEmpty, ctx.comment("unexpected problems: \(res.problems)"))

            let expectedExcluded = doses.filter { $0.timestamp > now }.count
            #expect(res.excludedFutureCount == expectedExcluded, ctx.comment("excludedFutureCount mismatch"))
            let knownOnly = doses.filter { $0.timestamp <= now }
            let resKnownOnly = CaffeineAtTime.evaluate(doses: knownOnly, unlogged: validUnlogged, halfLifeHours: res.halfLifeHours, targets: targets, now: now)
            #expect(res.rows == resKnownOnly.rows, ctx.comment("future doses leaked into evaluation rows"))

            var previousTotal: Double?
            for row in res.rows {
                #expect(row.totalMg >= 0, ctx.comment("negative totalMg \(row.totalMg)"))
                if row.contributing == 0 {
                    #expect(row.isNoRecord && row.displayMg == nil && row.valueText == CaffeineAtTime.noRecordText,
                            ctx.comment("zero contributing row must say 'No record'"))
                } else if row.displayMg == 0 {
                    #expect(row.isBelowDisplay && row.valueText == CaffeineAtTime.lessThanFiveText,
                            ctx.comment("sub-5mg contributing row must say 'Less than 5 mg'"))
                } else {
                    #expect(row.valueText == "About \(row.displayMg!) mg", ctx.comment("unexpected valueText \(row.valueText)"))
                }
                if let prev = previousTotal {
                    #expect(row.totalMg <= prev + 1e-9, ctx.comment("active caffeine increased after all known doses: \(prev) -> \(row.totalMg)"))
                }
                previousTotal = row.totalMg
            }
        }
    }

    /// HBP-006 (5c742083, 676f7d3e, 000616f8, 9fdbad7b): Question cues never parse as typed entries; SavePolicy gates confirm vs instant.
    @Test func typedEntryNeverParsesQuestionsAndSavePolicyGatesSaves() throws {
        let db = CaffeineDatabase.bundled
        let cues = ["what about", "how about", "what if", "impact", "effect", "affect", "difference", "bedtime", "tonight"]
        let prefixes = ["how", "what", "should", "could", "did", "was", "would"]
        let drinks = ["coffee", "espresso", "tea", "latte", "energy drink"]

        try PropertyCheck.run("HBP-006", seed: 0x48425006, iterations: 200) { rng, ctx in
            let now = PropertyGen.referenceNow
            let mg = rng.nextInt(in: 20...300)
            let drink = rng.pick(from: drinks)
            let query: String
            switch rng.nextInt(in: 0...2) {
            case 0:
                query = "\(rng.pick(from: cues)) \(mg) mg \(drink)"
            case 1:
                query = "\(rng.pick(from: prefixes)) i have \(drink) \(mg) mg"
            default:
                query = "\(drink) \(mg) mg?"
            }

            if case .entry = TypedDrinkEntry.parse(query, db: db, now: now, clock: Self.utc) {
                Issue.record(ctx.comment("question '\(query)' parsed as .entry"))
            }

            // SavePolicy gating across paths and settings
            for path in [SavePolicy.Path.photo, .modelInferred, .logDrinkShortcut, .reviewDrinkShortcut] {
                for setting in [SavePolicy.Setting.confirm, .instant] {
                    #expect(SavePolicy.decide(path, setting: setting) == .confirmCard,
                            ctx.comment("path \(path) under \(setting) must always return .confirmCard"))
                }
            }

            let source: TypedDrinkEntry.AmountSource = rng.pick(from: [
                .typedMg,
                .chipSize(presetID: "drip"),
                .quickAddDefault(presetID: "drip", serving: "8 fl oz"),
                .database(entryID: "fdc:171890", serving: "1 cup (8 fl oz)"),
                .scaled(entryID: "fdc:171890", volume: "12 fl oz"),
                .none,
            ])
            let draft = CustomDoseDraft(mg: "\(mg)", source: "Coffee", timestamp: now - minuteMs, note: "")
            let entry = TypedDrinkEntry.Entry(draft: draft, amountSource: source, provenance: "Test", timeStated: false)

            #expect(SavePolicy.typedEntrySavePolicy(entry, setting: .confirm) == .confirmCard,
                    ctx.comment("default .confirm setting must never instant-save"))

            let instantDecision = SavePolicy.typedEntrySavePolicy(entry, setting: .instant)
            switch source {
            case .typedMg, .chipSize:
                #expect(instantDecision == .instantWithUndo, ctx.comment("expected instantWithUndo for \(source)"))
            case .quickAddDefault, .database, .scaled, .none:
                #expect(instantDecision == .confirmCard, ctx.comment("non-user amount source \(source) must stay confirmCard"))
            }

            let dose = Dose(id: "d1", timestamp: now - dayMs, mg: Double(mg), source: "Drip")
            let prompt = RepeatDrinks.Prompt(doseID: dose.id, source: dose.source, mg: dose.mg, yesterdayAt: dose.timestamp, dueAt: now)
            let repeatDraft = RepeatDrinks.draft(prompt, now: now)
            #expect(SavePolicy.repeatDrinkSavePolicy(prompt, doses: [dose], draft: repeatDraft, now: now, setting: .confirm) == .confirmCard,
                    ctx.comment("repeatDrink under .confirm must return .confirmCard"))
        }
    }

    /// HBP-007 (3b568381, b69e31cd, a29314f4, d1c52863, 854f51cc #104, #105): Cached DB index parity & personal-word exclusion.
    @Test func caffeineContentQuestionIndexParityAndPersonalExclusion() throws {
        let db = try #require(CaffeineDatabase.bundled)
        let personalWords = ["my", "today", "tonight", "bedtime", "safe", "limit", "now", "yesterday", "tomorrow", "left"]
        let noCaf = Array(CaffeineContentQuestion.noCaffeineDrinks)
        let dbNames = db.entries.prefix(60).map(\.name)

        try PropertyCheck.run("HBP-007", seed: 0x48425007, iterations: 150) { rng, ctx in
            let drink = rng.nextBool() ? rng.pick(from: noCaf) : rng.pick(from: Array(dbNames))
            let personal = rng.pick(from: personalWords)
            let personalQuery = "how much caffeine does \(personal) \(drink) have"
            #expect(CaffeineContentQuestion.answer(personalQuery) == nil,
                    ctx.comment("personal query '\(personalQuery)' was hijacked by drink lookup"))

            let template = rng.pick(from: [
                "how much caffeine does \(drink) have?",
                "is there caffeine in \(drink)?",
                "\(drink) caffeine",
                "caffeine in \(drink)",
            ])
            let cached = CaffeineContentQuestion.answer(template)
            let fresh = CaffeineContentQuestion.answer(template, db: db)
            #expect(cached == fresh, ctx.comment("bundled index diverged from fresh Index(db) for '\(template)'"))
        }
    }

    /// HBP-008 (730e923b #34): Energy check-ins reject negative and out-of-range ratings on both KSS (1...9) and legacy energy5 (1...5).
    @Test func energyCheckInRejectsOutOfRangeRatings() throws {
        try PropertyCheck.run("HBP-008", seed: 0x48425008, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            let scale = rng.pick(from: CheckInScale.allCases)
            let rating = rng.nextInt(in: -10...15)
            let at = now - Double(rng.nextInt(in: 0...600)) * minuteMs
            let checkIn = EnergyCheckIn(id: "checkin:1:abc", recordedAt: at, rating: rating, scale: scale)
            let validation = checkIn.validate(now: now)

            if scale.range.contains(rating) {
                #expect(validation == .valid, ctx.comment("valid rating \(rating) on \(scale) failed validation"))
                #expect(checkIn.interpretation != nil, ctx.comment("valid rating \(rating) missing interpretation"))
            } else {
                #expect(validation != .valid, ctx.comment("out-of-range rating \(rating) on \(scale) validated"))
                #expect(scale.label(forRating: rating) == nil, ctx.comment("out-of-range rating \(rating) on \(scale) produced label"))
            }
        }
    }

    /// HBP-009 (6f077e2b #38, 4bbf14f0, 50a98359 #39): Reaction test session normalization is idempotent and enforces bounds.
    @Test func vigilanceNormalizationIdempotenceAndBounds() throws {
        try PropertyCheck.run("HBP-009", seed: 0x48425009, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            let rawProtocol = rng.nextInt(in: -3...3)
            var trials: [VigilanceTrial] = []
            for i in 0..<rng.nextInt(in: 0...8) {
                let cueAt = rng.nextInt(in: 0...3) == 0 ? PropertyGen.invalidRecordTime(&rng) : now - Double(i) * 2000
                let reaction: Double? = rng.pick(from: [nil, -5.0, .nan, .infinity, 240.0, 550.0])
                let latency: Double? = rng.pick(from: [nil, .nan, .infinity, 8.0])
                trials.append(VigilanceTrial(cueAt: cueAt, reactionMs: reaction, cueLatencyMs: latency))
            }
            var falseStarts: [VigilanceFalseStart] = []
            for i in 0..<rng.nextInt(in: 0...5) {
                let at = rng.nextInt(in: 0...3) == 0 ? PropertyGen.invalidRecordTime(&rng) : now - Double(i) * 1000
                let after: Double? = rng.pick(from: [nil, .nan, -.infinity, 42.0])
                falseStarts.append(VigilanceFalseStart(at: at, afterCueMs: after))
            }
            let modelStr = rng.pick(from: ["", "iPhone17,1", String(repeating: "X", count: Vigilance.deviceModelMaxLength + 25)])

            let session = VigilanceSession(
                id: "vig-1",
                startedAt: now - 30_000,
                completedAt: now,
                durationMs: 30_000,
                trialCount: trials.count,
                validReactionCount: 0,
                falseStartCount: falseStarts.count,
                lapseCount: 0,
                medianReactionMs: 250,
                meanReactionMs: 250,
                fastestReactionMs: 240,
                reactionStdDevMs: 10,
                score: 80,
                rating: .steady,
                protocolVersion: rawProtocol,
                trials: trials,
                falseStarts: falseStarts,
                deviceModel: modelStr
            )

            let norm = session.normalized()
            #expect(norm.normalized() == norm, ctx.comment("normalized() must be idempotent"))
            #expect(norm.protocolVersion >= 1, ctx.comment("protocolVersion < 1 after normalize"))
            #expect(norm.trials.allSatisfy { isValidRecordTime($0.cueAt) }, ctx.comment("invalid trial cueAt survived"))
            #expect(norm.trials.allSatisfy { t in (t.reactionMs.map { $0.isFinite && $0 >= 0 } ?? true) && (t.cueLatencyMs.map(\.isFinite) ?? true) },
                    ctx.comment("invalid reactionMs or cueLatencyMs survived"))
            #expect(norm.falseStarts.allSatisfy { isValidRecordTime($0.at) && ($0.afterCueMs.map(\.isFinite) ?? true) },
                    ctx.comment("invalid falseStart survived"))
            if let model = norm.deviceModel {
                #expect(!model.isEmpty && model.count <= Vigilance.deviceModelMaxLength, ctx.comment("deviceModel bounds violated"))
            }
        }
    }

    /// HBP-010 (45e7d7f5 #97/#106): Interrupted `.importing` status settles to `.idle` on launch; other statuses remain unchanged.
    @Test func healthSyncSettledAfterLaunchInvariants() throws {
        let statuses: [HealthImportStatus] = [.idle, .importing, .succeeded, .failed, .partial]
        try PropertyCheck.run("HBP-010", seed: 0x4842500A, iterations: 100) { rng, ctx in
            let status = rng.pick(from: statuses)
            let sync = HealthSync(
                lastSyncedAt: rng.nextBool() ? PropertyGen.referenceNow - Double(rng.nextInt(in: 1...1000)) * minuteMs : nil,
                lastMessage: rng.nextBool() ? "msg-\(rng.nextInt(in: 1...99))" : nil,
                importedCount: rng.nextInt(in: 0...200),
                importStatus: status
            )
            let settled = sync.settledAfterLaunch()
            #expect(settled.settledAfterLaunch() == settled, ctx.comment("settledAfterLaunch must be idempotent"))
            #expect(settled.lastSyncedAt == sync.lastSyncedAt && settled.lastMessage == sync.lastMessage && settled.importedCount == sync.importedCount,
                    ctx.comment("metadata changed during settle"))
            if status == .importing {
                #expect(settled.importStatus == .idle, ctx.comment(".importing must settle to .idle"))
            } else {
                #expect(settled == sync, ctx.comment("non-importing status \(status) modified"))
            }
        }
    }

    /// HBP-011a (92c5740a #34): CutoffScenario rejects invalid half-life, excludes future doses, and keeps feasible latestAt valid.
    @Test func cutoffScenarioMathAndValidationInvariants() throws {
        let zones = PropertyGen.dstTimeZones
        try PropertyCheck.run("HBP-011a", seed: 0x4842500B, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            let tz = rng.pick(from: zones)
            let doses = (0..<rng.nextInt(in: 0...6)).map { PropertyGen.dose(&rng, around: now, index: $0) }
            let bedAt = now + Double(rng.nextInt(in: 2...16)) * hourMs
            let bedLocal = CutoffScenario.LocalTime(bedAt, timeZone: tz)
            let threshold = rng.nextInt(in: 0...150)
            let amount = rng.nextInt(in: 10...300)
            let input = CutoffScenario.Input(bedtime: bedLocal, thresholdMg: "\(threshold)", drinkMg: "\(amount)")

            let badHL = rng.pick(from: [0.0, -4.0, .nan, .infinity])
            let badSnap = CutoffScenario.evaluate(input: input, doses: doses, halfLifeHours: badHL, now: now, timeZone: tz)
            #expect(badSnap.result.problems.contains(.invalidHalfLife), ctx.comment("invalid halfLife \(badHL) not reported"))

            let hl = rng.nextDouble(in: 2.5...9.0)
            let snap = CutoffScenario.evaluate(input: input, doses: doses, halfLifeHours: hl, now: now, timeZone: tz)
            let expectedExcluded = doses.filter { $0.timestamp > now }.count
            if let existing = snap.result.existing {
                #expect(existing.excludedFutureCount == expectedExcluded, ctx.comment("future doses leaked into existing"))
            }
            if case .feasible(let latestAt) = snap.result.latest, let bedtime = snap.result.bedtime {
                #expect(latestAt >= now && latestAt <= bedtime, ctx.comment("feasible latestAt outside [now, bedtime]"))
                let hypoMg = Caffeine.activeMg(at: bedtime, doses: [Dose(id: "h", timestamp: latestAt, mg: Double(amount))], halfLifeHours: hl)
                let totalAtBed = (snap.result.existing?.totalMg ?? 0) + hypoMg
                #expect(totalAtBed <= Double(threshold) + 1e-6,
                        ctx.comment("feasible latestAt exceeded threshold: \(totalAtBed) > \(threshold)"))
            }
        }
    }

    /// HBP-011b (6706302c, 84e999ee, 103b0d72 #38): Wake reminder normalization, cutoff cap, quiet hours, and copy rules.
    @Test func wakeReminderCutoffQuietHoursAndNormalizationInvariants() throws {
        try PropertyCheck.run("HBP-011b", seed: 0x4842500C, iterations: 150) { rng, ctx in
            let now = PropertyGen.referenceNow
            let clock = Self.pacific
            let rawOffsets = (0..<rng.nextInt(in: 0...8)).map { _ in rng.nextInt(in: -30...900) }
            let rawSettings = WakeReminderSettings(
                enabled: rng.nextBool(),
                offsetsMinutes: rawOffsets,
                usualWakeMinutes: rng.nextInt(in: -60...1600)
            )
            let normalized = rawSettings.normalized()
            #expect(normalized.normalized() == normalized, ctx.comment("WakeReminderSettings.normalized not idempotent"))
            #expect(normalized.offsetsMinutes.count <= WakeReminders.maxOffsets, ctx.comment("exceeded maxOffsets"))
            #expect(normalized.offsetsMinutes == normalized.offsetsMinutes.sorted(), ctx.comment("offsets not sorted"))
            #expect(Set(normalized.offsetsMinutes).count == normalized.offsetsMinutes.count, ctx.comment("duplicate offsets"))
            #expect(normalized.offsetsMinutes.allSatisfy { WakeReminders.offsetRange.contains($0) }, ctx.comment("out-of-range offset"))
            #expect((0..<1440).contains(normalized.usualWakeMinutes), ctx.comment("usualWakeMinutes out of day"))

            let sleeps = (0..<rng.nextInt(in: 0...4)).map { PropertyGen.sleepSession(&rng, around: now, index: $0) }
            let cutoffHour: Double? = rng.nextBool() ? Double(rng.nextInt(in: 10...20)) : nil
            var prefs = AssistantPreferences()
            prefs.quietStartHour = 21
            prefs.quietEndHour = 7
            let delivered: Set<String> = rng.nextBool() ? ["\(WakeReminders.identifierPrefix)\(clock.dayKey(clock.startOfDay(now)))-60"] : []

            let reminders = WakeReminders.plan(
                settings: rawSettings,
                cutoffHour: cutoffHour,
                sleeps: sleeps,
                now: now,
                clock: clock,
                text: PropertyGen.fixedDateText,
                delivered: delivered,
                quietHours: prefs
            )

            if !rawSettings.enabled || normalized.offsetsMinutes.isEmpty {
                #expect(reminders.isEmpty, ctx.comment("disabled/empty settings produced reminders"))
            }

            let today = clock.startOfDay(now)
            let plannedDays = [today, clock.addingDays(1, to: today)]
            for reminder in reminders {
                #expect(reminder.fireAt > now, ctx.comment("reminder scheduled in past"))
                #expect(!delivered.contains(reminder.id), ctx.comment("delivered reminder re-emitted"))
                if let cutoffHour,
                   let plannedDay = plannedDays.first(where: { reminder.id.hasPrefix("\(WakeReminders.identifierPrefix)\(clock.dayKey($0))-") }),
                   let cutoff = CutoffTime.at(dayStart: plannedDay, hour: cutoffHour, clock: clock) {
                    #expect(reminder.fireAt < cutoff, ctx.comment("reminder fired at or after cutoff"))
                }
                if case .usualWake = reminder.basis {
                    #expect(!ProactivePolicy.isQuiet(hour: clock.hour(reminder.fireAt), preferences: prefs),
                            ctx.comment("usualWake reminder fired during quiet hours"))
                }
                if case .recordedWake(let wakeAt) = reminder.basis {
                    let hasMatchingNonSampleSleep = sleeps.contains {
                        $0.type == .sleep && !RecordID.isSample($0.id) && $0.end == wakeAt
                    }
                    #expect(hasMatchingNonSampleSleep, ctx.comment("recordedWake derived from nap or sample sleep"))
                }
                #expect(CopyRules.violations(in: reminder.title + " " + reminder.body).isEmpty,
                        ctx.comment("reminder copy broke CopyRules"))
            }
        }
    }
}
