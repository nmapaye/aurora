import Foundation
import Testing
@testable import AuroraCore

@Suite struct CaffeinePharmacokineticsTests {
    static let zones = ["UTC", "America/Los_Angeles"]
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let utc = TimeZone(identifier: "UTC")!

    private func instant(in zone: TimeZone, _ y: Int, _ m: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Millis {
        guard case .exact(let ms) = CutoffScenario.resolve(.init(year: y, month: m, day: d, hour: h, minute: mi), in: zone) else {
            Issue.record("Expected exact instant for \(y)-\(m)-\(d) \(h):\(mi) in \(zone.identifier)")
            return 0
        }
        return ms
    }

    // MARK: - 1. Future vs Measured Ablation

    @Test(arguments: zones)
    func futureDosesUnfinishedSleepAndFutureReactionsAreExcluded(zoneID: String) {
        let tz = TimeZone(identifier: zoneID)!
        let clock = LocalClock(timeZone: tz)
        let now = instant(in: tz, 2026, 11, 16, 15, 0)

        var measuredState = AppState()
        measuredState.prefs.plannedBedtimeMinute = 23 * 60
        measuredState.doses = [
            Dose(id: "manual:1", timestamp: now - 4 * hourMs, mg: 150, source: "Drip"),
            Dose(id: "healthkit:caffeine:h1", timestamp: now - hourMs, mg: 80, source: "Espresso"),
        ]
        measuredState.sleeps = [
            SleepSession(id: "manual:sleep:1", start: now - 16 * hourMs, end: now - 8 * hourMs),
        ]
        measuredState.vigilanceSessions = [
            VigilanceSession(
                id: "vig-past", startedAt: now - 2 * hourMs, completedAt: now - 2 * hourMs + 30_000,
                durationMs: 30_000, trialCount: 8, validReactionCount: 8, falseStartCount: 0, lapseCount: 0,
                medianReactionMs: 265, meanReactionMs: 270, fastestReactionMs: 220, reactionStdDevMs: 20,
                score: 86, rating: .steady, protocolVersion: 2
            ),
        ]

        var withFutureState = measuredState
        withFutureState.doses.append(Dose(id: "manual:future", timestamp: now + 2 * hourMs, mg: 300, source: "Bang"))
        withFutureState.sleeps.append(SleepSession(id: "manual:sleep:ongoing", start: now - 30 * minuteMs, end: now + 30 * minuteMs))
        withFutureState.vigilanceSessions.append(
            VigilanceSession(
                id: "vig-future", startedAt: now + hourMs, completedAt: now + hourMs + 30_000,
                durationMs: 30_000, trialCount: 8, validReactionCount: 8, falseStartCount: 0, lapseCount: 0,
                medianReactionMs: 400, meanReactionMs: 410, fastestReactionMs: 320, reactionStdDevMs: 40,
                score: 40, rating: .sluggish, protocolVersion: 2
            )
        )

        let baseline = CaffeineTimeline.build(state: measuredState, now: now, clock: clock)
        let ablated = CaffeineTimeline.build(state: withFutureState, now: now, clock: clock)

        #expect(ablated.points == baseline.points)
        #expect(ablated.bedtimeEstimate == baseline.bedtimeEstimate)
        #expect(ablated.drinkMarkers == baseline.drinkMarkers)
        #expect(ablated.sleepMarkers == baseline.sleepMarkers)
        #expect(ablated.reactionMarkers == baseline.reactionMarkers)
        #expect(ablated.modelDetails.provenance.excludedFutureDoseCount == 1)
        #expect(ablated.modelDetails.provenance.manualDoseCount == 1)
        #expect(ablated.modelDetails.provenance.healthDoseCount == 1)
    }

    // MARK: - 2. Missing Bedtime & Bedtime Resolution

    @Test(arguments: zones)
    func missingBedtimeNeverInventsDefaultAndExplicitOverridesRecentSleep(zoneID: String) {
        let tz = TimeZone(identifier: zoneID)!
        let clock = LocalClock(timeZone: tz)
        let now = instant(in: tz, 2026, 11, 16, 16, 0)

        var state = AppState()
        state.doses = [Dose(id: "m1", timestamp: now - 2 * hourMs, mg: 100)]
        // Only 2 recorded nights (< 3 minimum): bedtime must stay unset.
        state.sleeps = [
            SleepSession(id: "manual:sleep:1", start: instant(in: tz, 2026, 11, 14, 23, 0), end: instant(in: tz, 2026, 11, 15, 7, 0)),
            SleepSession(id: "manual:sleep:2", start: instant(in: tz, 2026, 11, 15, 23, 20), end: instant(in: tz, 2026, 11, 16, 7, 0)),
        ]

        let unsetTimeline = CaffeineTimeline.build(state: state, now: now, clock: clock)
        #expect(unsetTimeline.bedtimeResolution == .unset)
        #expect(unsetTimeline.bedtimeEstimate == nil)
        #expect(unsetTimeline.modelDetails.provenance.bedtimeSource == "No bedtime set")

        // Adding a 3rd qualifying night resolves recent sleep start (median 23:20).
        state.sleeps.append(
            SleepSession(id: "manual:sleep:3", start: instant(in: tz, 2026, 11, 13, 23, 30), end: instant(in: tz, 2026, 11, 14, 7, 0))
        )
        let recentTimeline = CaffeineTimeline.build(state: state, now: now, clock: clock)
        #expect(recentTimeline.bedtimeResolution == .resolved(PlannedBedtime(
            at: instant(in: tz, 2026, 11, 16, 23, 20),
            minuteOfDay: 23 * 60 + 20,
            source: .recentSleepStart,
            recordedNights: 3
        )))
        #expect(recentTimeline.bedtimeEstimate != nil)

        // Explicit planned bedtime overrides recent sleep start, and clearing falls back cleanly.
        state.prefs.plannedBedtimeMinute = 22 * 60 + 15
        let selectedSummary = CaffeineTimeline.bedtimeSummary(state: state, now: now, clock: clock)
        #expect(selectedSummary.bedtimeResolution == .resolved(PlannedBedtime(
            at: instant(in: tz, 2026, 11, 16, 22, 15),
            minuteOfDay: 22 * 60 + 15,
            source: .selected,
            recordedNights: nil
        )))
        state.prefs.plannedBedtimeMinute = nil
        let clearedSummary = CaffeineTimeline.bedtimeSummary(state: state, now: now, clock: clock)
        #expect(clearedSummary.bedtimeResolution.resolvedBedtime?.source == .recentSleepStart)
    }

    // MARK: - 3. Cross-Midnight & DST Invariants

    @Test func dstSkippedRepeatedAndCrossMidnightBedtime() {
        let clock = LocalClock(timeZone: la)

        // Spring forward: March 8, 2026 02:30 AM does not exist in America/Los_Angeles.
        let springNow = instant(in: la, 2026, 3, 8, 0, 30)
        var springState = AppState()
        springState.prefs.plannedBedtimeMinute = 2 * 60 + 30
        let springTimeline = CaffeineTimeline.build(state: springState, now: springNow, clock: clock)
        #expect(springTimeline.bedtimeResolution == .skipped(minuteOfDay: 150, source: .selected))
        #expect(springTimeline.bedtimeEstimate == nil)

        // Fall back: Nov 1, 2026 01:30 AM happens twice; never guessed, and both instants differ by 1 real hour.
        let fallNow = instant(in: la, 2026, 11, 1, 0, 30)
        var fallState = AppState()
        fallState.prefs.plannedBedtimeMinute = 90
        fallState.doses = [Dose(id: "d1", timestamp: instant(in: la, 2026, 10, 31, 20, 0), mg: 100)]
        let unresolved = CaffeineTimeline.build(state: fallState, now: fallNow, clock: clock)
        guard case .repeated(let minute, let first, let second, .selected) = unresolved.bedtimeResolution else {
            Issue.record("Expected repeated bedtime, got \(unresolved.bedtimeResolution)")
            return
        }
        #expect(minute == 90 && second - first == hourMs)
        #expect(unresolved.bedtimeEstimate == nil)

        let firstChoice = CaffeineTimeline.build(state: fallState, now: fallNow, clock: clock, bedtimeOccurrence: .first)
        let secondChoice = CaffeineTimeline.build(state: fallState, now: fallNow, clock: clock, bedtimeOccurrence: .second)
        let firstMg = firstChoice.bedtimeEstimate?.estimatedMg ?? 0
        let secondMg = secondChoice.bedtimeEstimate?.estimatedMg ?? 0
        #expect(abs(firstMg - 100 * pow(0.5, 5.5 / 5.0)) < 1e-9)
        #expect(abs(secondMg - 100 * pow(0.5, 6.5 / 5.0)) < 1e-9)
        #expect(secondMg < firstMg)

        // Cross-midnight bedtime (12:30 AM from 10:00 AM) resolves to next day and is included in timeline window.
        let morning = instant(in: la, 2026, 11, 16, 10, 0)
        var crossState = AppState()
        crossState.prefs.plannedBedtimeMinute = 30
        crossState.doses = [Dose(id: "d2", timestamp: morning - hourMs, mg: 95)]
        let crossTimeline = CaffeineTimeline.build(state: crossState, now: morning, clock: clock)
        let crossBed = instant(in: la, 2026, 11, 17, 0, 30)
        #expect(crossTimeline.bedtimeResolution.resolvedBedtime?.at == crossBed)
        #expect(crossTimeline.windowEnd >= crossBed)
        #expect(crossTimeline.points.contains { $0.t == crossBed })
    }

    // MARK: - 4. Stacking / Linear Superposition & Permutation Invariance

    @Test(arguments: [false, true])
    func stackingSuperpositionAndOrderInvariance(useRamp: Bool) throws {
        let clock = LocalClock(timeZone: utc)
        let now = instant(in: utc, 2026, 11, 16, 14, 0)
        let doseA = Dose(id: "a", timestamp: now - 3 * hourMs, mg: 95)
        let doseB = Dose(id: "b", timestamp: now - 45 * minuteMs, mg: 150)

        var stateA = AppState()
        stateA.prefs.gradualCaffeineOnset = useRamp
        stateA.prefs.plannedBedtimeMinute = 23 * 60
        stateA.doses = [doseA]

        var stateB = stateA
        stateB.doses = [doseB]

        var stateAB = stateA
        stateAB.doses = [doseA, doseB]

        var stateBA = stateA
        stateBA.doses = [doseB, doseA]

        let tlA = CaffeineTimeline.build(state: stateA, now: now, clock: clock)
        let tlB = CaffeineTimeline.build(state: stateB, now: now, clock: clock)
        let tlAB = CaffeineTimeline.build(state: stateAB, now: now, clock: clock)
        let tlBA = CaffeineTimeline.build(state: stateBA, now: now, clock: clock)

        #expect(tlAB.points.count == tlBA.points.count)
        for (pAB, pBA) in zip(tlAB.points, tlBA.points) {
            #expect(pAB.t == pBA.t)
            #expect(abs(pAB.estimatedMg - pBA.estimatedMg) < 1e-9)
        }
        // Check superposition at every timestamp in tlAB (grid + dose + peak instants).
        for p in tlAB.points {
            if let aVal = tlA.points.first(where: { $0.t == p.t })?.estimatedMg,
               let bVal = tlB.points.first(where: { $0.t == p.t })?.estimatedMg {
                #expect(abs(p.estimatedMg - (aVal + bVal)) < 1e-9)
            }
            let directA = Caffeine.activeMg(at: p.t, doses: [doseA], halfLifeHours: stateA.prefs.halfLife, useAbsorptionRamp: useRamp)
            let directB = Caffeine.activeMg(at: p.t, doses: [doseB], halfLifeHours: stateA.prefs.halfLife, useAbsorptionRamp: useRamp)
            #expect(abs(p.estimatedMg - (directA + directB)) < 1e-9)
        }
        let sumBed = (tlA.bedtimeEstimate?.estimatedMg ?? -1) + (tlB.bedtimeEstimate?.estimatedMg ?? -1)
        #expect(abs((tlAB.bedtimeEstimate?.estimatedMg ?? 0) - sumBed) < 1e-9)
    }

    // MARK: - 5. No-Dose Invariants

    @Test func noDoseNeverRendersAsZeroMg() {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 16, 0)
        var state = AppState()
        state.prefs.plannedBedtimeMinute = 23 * 60

        let tl = CaffeineTimeline.build(state: state, now: now, clock: clock)
        #expect(!tl.points.isEmpty)
        #expect(tl.points.allSatisfy { $0.isNoRecord && $0.valueText == "No record" && $0.displayMg == nil })
        #expect(tl.bedtimeEstimate?.isNoRecord == true)
        #expect(tl.bedtimeEstimate?.valueText == "No record")

        let summary = CaffeineTimeline.bedtimeSummary(state: state, now: now, clock: clock)
        #expect(summary.activeNowText == "No record")
        #expect(summary.bedtimeEstimate?.valueText == "No record")
    }

    // MARK: - 6. Half-Life, Onset Ramp, Sensitivity & Invalid Input Invariants

    @Test func halfLifeExactDecayAndSensitivityOrdering() throws {
        let clock = LocalClock(timeZone: utc)
        let doseAt = instant(in: utc, 2026, 11, 16, 8, 0)
        let now = doseAt + 5 * hourMs

        var state = AppState()
        state.prefs.halfLife = 5.0
        state.prefs.plannedBedtimeMinute = 23 * 60 // 15 hours = 3 half-lives after 8:00
        state.doses = [Dose(id: "m1", timestamp: doseAt, mg: 200)]

        let tl = CaffeineTimeline.build(state: state, now: now, clock: clock)
        // At 1 half-life (now = 13:00): exactly 100 mg; at 3 half-lives (23:00): exactly 25 mg.
        #expect(abs(tl.points[tl.currentIndex].estimatedMg - 100.0) < 1e-9)
        let bed = try #require(tl.bedtimeEstimate)
        #expect(abs(bed.estimatedMg - 25.0) < 1e-9)

        // Sensitivity invariants: faster <= estimate <= slower strictly after dose, equal at dose.
        let sens = try #require(tl.modelDetails.sensitivity)
        #expect(sens.fasterHalfLifeHours == 3.5 && sens.slowerHalfLifeHours == 7.0)
        for point in tl.points where point.t > doseAt {
            let faster = try #require(point.fasterMg)
            let slower = try #require(point.slowerMg)
            #expect(faster <= point.estimatedMg + 1e-12 && point.estimatedMg <= slower + 1e-12)
        }
        let atDose = try #require(tl.points.first { $0.t == doseAt })
        #expect(atDose.fasterMg == atDose.estimatedMg && atDose.slowerMg == atDose.estimatedMg)

        // Gradual onset ramp starts at 0, peaks at peakAbsorptionMinutes, and stays <= instant curve.
        state.prefs.gradualCaffeineOnset = true
        let rampTL = CaffeineTimeline.build(state: state, now: now, clock: clock)
        let peakAt = doseAt + Caffeine.peakAbsorptionMinutes(halfLifeHours: 5.0) * minuteMs
        let rampAtDose = try #require(rampTL.points.first { $0.t == doseAt })
        let rampAtPeak = try #require(rampTL.points.first { abs($0.t - peakAt) < 1.0 })
        #expect(rampAtDose.estimatedMg == 0)
        #expect(rampAtPeak.estimatedMg > 170 && rampAtPeak.estimatedMg < 200)
        #expect(rampTL.modelDetails.modelVersion == CaffeineModelDetails.gradualOnsetModelVersion)

        // Invalid half-life never traps or produces NaN.
        for bad in [0.0, -3.0, .nan, .infinity] {
            var badState = state
            badState.prefs.halfLife = bad
            let badTL = CaffeineTimeline.build(state: badState, now: now, clock: clock)
            #expect(badTL.points.isEmpty && badTL.bedtimeEstimate == nil)
            #expect(!badTL.modelDetails.hasValidHalfLife && badTL.modelDetails.sensitivity == nil)
        }
    }

    // MARK: - 7. Observed Markers Stay Strictly Separate from PK

    @Test func observedSleepAndReactionTestsDoNotAlterCaffeineModel() {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 16, 0)
        var base = AppState()
        base.prefs.halfLife = 5.0
        base.prefs.plannedBedtimeMinute = 23 * 60
        base.doses = [Dose(id: "d1", timestamp: now - 3 * hourMs, mg: 120, source: "Coffee")]

        var withObserved = base
        withObserved.sleeps = [
            SleepSession(id: "healthkit:sleep:sample:1", start: now - 15 * hourMs, end: now - 7 * hourMs),
        ]
        withObserved.vigilanceSessions = [
            VigilanceSession(
                id: "vig-1", startedAt: now - hourMs, completedAt: now - hourMs + 30_000,
                durationMs: 30_000, trialCount: 8, validReactionCount: 8, falseStartCount: 0, lapseCount: 0,
                medianReactionMs: 320, meanReactionMs: 325, fastestReactionMs: 250, reactionStdDevMs: 25,
                score: 64, rating: .steady, protocolVersion: 2
            ),
        ]

        let tlBase = CaffeineTimeline.build(state: base, now: now, clock: clock)
        let tlObserved = CaffeineTimeline.build(state: withObserved, now: now, clock: clock)

        #expect(tlObserved.points == tlBase.points)
        #expect(tlObserved.bedtimeEstimate == tlBase.bedtimeEstimate)
        #expect(tlObserved.modelDetails.halfLifeHours == 5.0)
        #expect(tlObserved.sleepMarkers.count == 1)
        #expect(tlObserved.reactionMarkers.count == 1)
        #expect(tlObserved.reactionMarkers.first?.score == 64)
        #expect(withObserved.prefs.halfLife == 5.0)
    }

    // MARK: - 8. Citations, CopyRules & Codable Compatibility

    @Test func modelDetailsCitationsCopyRulesAndCodableRoundTrip() throws {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 15, 0)
        var state = AppState()
        state.prefs.plannedBedtimeMinute = 22 * 60 + 30
        state.doses = [Dose(id: "demo:1", timestamp: now - hourMs, mg: 95, source: "Drip")]
        state.sleeps = [SleepSession(id: "manual:sleep:1", start: now - 14 * hourMs, end: now - 7 * hourMs)]

        let snapshot = EnergySnapshot.capture(state: state, now: now, clock: clock, includeProjection: true)
        let timeline = try #require(snapshot.caffeineTimeline)
        #expect(timeline.includesSample)
        #expect(timeline.modelDetails.schemaVersion == 1)
        let citationIDs = Set(timeline.modelDetails.assumptions.flatMap(\.citations).map(\.id))
        #expect(citationIDs == ["blanchard-sawers-1983", "liguori-1997", "grzegorzewski-2022"])

        let allText = [
            timeline.modelDetails.estimateNotice,
            CaffeineModelDetails.illustrativeSensitivityNotice,
            timeline.modelDetails.provenance.halfLifeSource,
            timeline.modelDetails.provenance.absorptionMode,
            timeline.modelDetails.provenance.bedtimeSource,
        ] + timeline.modelDetails.assumptions.flatMap { [$0.title, $0.summary, $0.limit] + $0.citations.map(\.fullCitation) }
        for line in allText {
            #expect(CopyRules.violations(in: line).isEmpty, "CopyRules violation: \(line)")
        }

        // Snapshot & Prefs round-trip; Prefs.defaults omits plannedBedtimeMinute.
        let encodedSnapshot = try JSONEncoder().encode(snapshot)
        let decodedSnapshot = try JSONDecoder().decode(EnergySnapshot.self, from: encodedSnapshot)
        #expect(decodedSnapshot == snapshot)

        let defaultPrefsJSON = String(decoding: try JSONEncoder().encode(Prefs.defaults), as: UTF8.self)
        #expect(!defaultPrefsJSON.contains("plannedBedtimeMinute"))
        let encodedState = try JSONEncoder().encode(state)
        let decodedState = try JSONDecoder().decode(AppState.self, from: encodedState)
        #expect(decodedState.prefs.plannedBedtimeMinute == 22 * 60 + 30)
    }

    // MARK: - 9. Fresh Drink / Per-Drink Curve / Continuous Alertness Plot Score

    @Test func freshDrinkWithNoSleepProducesUsefulProjectedCaffeineAndNoAlertnessZero() throws {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 14, 0)
        var state = AppState()
        state.doses = [Dose(id: "fresh", timestamp: now, mg: 95, source: "Drip")]
        state.sleeps = []
        state.prefs.plannedBedtimeMinute = nil

        let snapshot = EnergySnapshot.capture(state: state, now: now, clock: clock, includeProjection: true)
        let timeline = try #require(snapshot.caffeineTimeline)
        let projection = try #require(snapshot.projection)

        #expect(timeline.drinkMarkers.count == 1)
        #expect(timeline.drinkMarkers.first?.at == now)
        #expect(timeline.drinkMarkers.first?.mg == 95)
        #expect(timeline.bedtimeResolution == .unset)
        #expect(timeline.bedtimeEstimate == nil)

        #expect(timeline.points[timeline.currentIndex].kind == .current)
        #expect(abs(timeline.points[timeline.currentIndex].estimatedMg - 95) < 1e-9)
        let projected = timeline.points.filter { $0.kind == .projected }
        #expect(projected.count > 20)
        #expect(zip(projected, projected.dropFirst()).allSatisfy { $0.estimatedMg > $1.estimatedMg && $1.estimatedMg > 0 })
        #expect(projection.points.allSatisfy { $0.modeledScore == nil && $0.continuousScore == nil && $0.plotScore == nil })
    }

    @Test func perDrinkCurveIsFullPrecisionAndSeparateFromAggregate() throws {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 14, 0)
        let firstAt = now - 3 * hourMs
        let secondAt = now - hourMs

        for ramp in [false, true] {
            var state = AppState()
            state.prefs.halfLife = 5.0
            state.prefs.gradualCaffeineOnset = ramp
            state.doses = [
                Dose(id: "d1", timestamp: firstAt, mg: 100, source: "Drip"),
                Dose(id: "d2", timestamp: secondAt, mg: 80, source: "Espresso"),
            ]

            let unsetTimeline = CaffeineTimeline.build(state: state, now: now, clock: clock)
            let unsetCurve = try #require(unsetTimeline.drinkCurve(for: "d2"))
            #expect(unsetCurve.points.allSatisfy { $0.t >= secondAt })
            #expect(unsetCurve.milestones.remainingAtBedtimeMg == nil)

            if ramp {
                let peakAt = try #require(unsetCurve.milestones.peakAt)
                let peakMg = try #require(unsetCurve.milestones.peakMg)
                #expect(abs(peakAt - (secondAt + Caffeine.peakAbsorptionMinutes(halfLifeHours: 5.0) * minuteMs)) < 1e-6)
                #expect(peakMg > 0)
            } else {
                #expect(unsetCurve.milestones.peakAt == nil)
                #expect(unsetCurve.milestones.peakMg == nil)
                #expect(abs(unsetCurve.milestones.halfLifeMg - 40.0) < 1e-9)
            }

            state.prefs.plannedBedtimeMinute = 23 * 60
            let bedtimeTimeline = CaffeineTimeline.build(state: state, now: now, clock: clock)
            let bedCurve = try #require(bedtimeTimeline.drinkCurve(for: "d2"))
            let expectedAtSecondNow = Caffeine.singleDoseMg(mg: 80, elapsedMs: now - secondAt, halfLifeHours: 5.0, useAbsorptionRamp: ramp)
            #expect(abs(bedCurve.milestones.remainingAtNowMg - expectedAtSecondNow) < 1e-9)
            #expect(bedCurve.milestones.remainingAtBedtimeMg != nil)

            let bedAt = try #require(bedtimeTimeline.bedtimeEstimate?.bedtime.at)
            let aggAtBed = try #require(bedtimeTimeline.bedtimeEstimate?.estimatedMg)
            let singleAtBed = try #require(bedCurve.milestones.remainingAtBedtimeMg)
            #expect(singleAtBed < aggAtBed)
            let expectedSingleBed = Caffeine.singleDoseMg(mg: 80, elapsedMs: bedAt - secondAt, halfLifeHours: 5.0, useAbsorptionRamp: ramp)
            #expect(abs(singleAtBed - expectedSingleBed) < 1e-9)

            for pt in bedCurve.points {
                let expected = Caffeine.singleDoseMg(mg: 80, elapsedMs: pt.t - secondAt, halfLifeHours: 5.0, useAbsorptionRamp: ramp)
                #expect(abs(pt.estimatedMg - expected) < 1e-9)
            }
        }
    }

    @Test func energyProjectionPreservesFractionalContinuousScoreAndOldSchemaAndGaps() throws {
        let clock = LocalClock(timeZone: la)
        let now = instant(in: la, 2026, 11, 16, 14, 0)
        var state = AppState()
        state.doses = [Dose(id: "d1", timestamp: now - 90 * minuteMs, mg: 150, source: "Coffee")]
        state.sleeps = [SleepSession(id: "s1", start: now - 14 * hourMs, end: now - 7 * hourMs)]

        let snapshot = EnergySnapshot.capture(state: state, now: now, clock: clock, includeProjection: true)
        let projection = try #require(snapshot.projection)
        let scored = projection.points.filter { $0.modeledScore != nil }
        #expect(!scored.isEmpty)
        #expect(scored.allSatisfy { pt in
            guard let continuous = pt.continuousScore, let rounded = pt.modeledScore else { return false }
            return jsRoundInt(continuous) == rounded && pt.plotScore == continuous
        })
        #expect(scored.contains { abs(($0.continuousScore ?? 0) - Double($0.modeledScore ?? 0)) > 1e-4 })

        // Future gap beyond 18h post-wake stays nil (no floor/0).
        let unscored = projection.points.filter { $0.modeledScore == nil }
        #expect(!unscored.isEmpty)
        #expect(unscored.allSatisfy { $0.continuousScore == nil && $0.plotScore == nil })

        // Legacy snapshots without `continuousScore` decode cleanly without backfill or 0s.
        let legacyScoredJSON = #"{"t":1700000000000,"kind":"current","modeledScore":74,"includesSample":false}"#
        let legacyScored = try JSONDecoder().decode(EnergyProjection.Point.self, from: Data(legacyScoredJSON.utf8))
        #expect(legacyScored.modeledScore == 74)
        #expect(legacyScored.continuousScore == nil)
        #expect(legacyScored.plotScore == 74.0)

        let legacyMissingJSON = #"{"t":1700000000000,"kind":"projected","modeledScore":null,"includesSample":false}"#
        let legacyMissing = try JSONDecoder().decode(EnergyProjection.Point.self, from: Data(legacyMissingJSON.utf8))
        #expect(legacyMissing.modeledScore == nil)
        #expect(legacyMissing.continuousScore == nil)
        #expect(legacyMissing.plotScore == nil)
    }

    // MARK: - 10. Timeline Labels (Alertness Self-Labeling, Cross-Midnight & DST)

    @Test func timelineAlertnessScoreAndMissingLabelsObeyCopyRules() {
        let scoreValue = TimelineLabels.alertnessScoreValue(99)
        let summary = TimelineLabels.alertnessSummaryText(99)
        #expect(TimelineLabels.alertnessEstimateLabel == "Alertness estimate")
        #expect(scoreValue == "99/100")
        #expect(summary == "Alertness estimate 99/100")
        #expect(!scoreValue.contains("%"))
        #expect(!summary.lowercased().contains("observed"))

        let missing = TimelineLabels.missingAlertnessNote
        #expect(!missing.isEmpty)
        #expect(missing.contains("sleep"))
        #expect(!missing.contains("/100"))
        #expect(!missing.contains("No score"))

        for line in [TimelineLabels.alertnessEstimateLabel, scoreValue, summary, missing] {
            #expect(CopyRules.violations(in: line).isEmpty, "CopyRules violation: \(line)")
        }
    }

    private func norm(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func normEndpoint(_ ep: TimelineLabels.Endpoint) -> TimelineLabels.Endpoint {
        .init(date: ep.date.map(norm), time: norm(ep.time))
    }

    @Test(arguments: zones)
    func timelineDateLabelsDistinguishSameDayAndCrossMidnight(zoneID: String) {
        let tz = TimeZone(identifier: zoneID)!
        let clock = LocalClock(timeZone: tz)
        let enUS = Locale(identifier: "en_US")
        let text = DateText.localized(locale: enUS, timeZone: tz)

        // Same local calendar day: single short date, endpoints omit redundant date.
        let sameDayStart = instant(in: tz, 2026, 12, 7, 8, 0)
        let sameDayEnd = instant(in: tz, 2026, 12, 7, 20, 0)
        #expect(!TimelineLabels.spansMultipleDays(start: sameDayStart, end: sameDayEnd, clock: clock))
        let sameDayRange = TimelineLabels.windowRange(start: sameDayStart, end: sameDayEnd, clock: clock, text: text)
        #expect(norm(sameDayRange) == "Dec 7, 8:00 AM – 8:00 PM")
        let sameStartEp = TimelineLabels.endpoint(at: sameDayStart, windowStart: sameDayStart, windowEnd: sameDayEnd, clock: clock, text: text, locale: enUS)
        let sameEndEp = TimelineLabels.endpoint(at: sameDayEnd, windowStart: sameDayStart, windowEnd: sameDayEnd, clock: clock, text: text, locale: enUS)
        #expect(normEndpoint(sameStartEp) == .init(date: nil, time: "8 AM"))
        #expect(normEndpoint(sameEndEp) == .init(date: nil, time: "8 PM"))

        // Same-day, same-hour fallback keeps minute precision rather than showing duplicate "5 AM – 5 AM".
        let sameHourStart = instant(in: tz, 2026, 12, 7, 5, 0)
        let sameHourEnd = instant(in: tz, 2026, 12, 7, 5, 45)
        #expect(normEndpoint(TimelineLabels.endpoint(at: sameHourStart, windowStart: sameHourStart, windowEnd: sameHourEnd, clock: clock, text: text, locale: enUS)) == .init(date: nil, time: "5:00 AM"))
        #expect(normEndpoint(TimelineLabels.endpoint(at: sameHourEnd, windowStart: sameHourStart, windowEnd: sameHourEnd, clock: clock, text: text, locale: enUS)) == .init(date: nil, time: "5:45 AM"))

        // Cross-midnight 24h and extended 26h+ windows include both distinct calendar dates.
        let crossStart = instant(in: tz, 2026, 12, 7, 5, 0)
        let crossEnd24 = instant(in: tz, 2026, 12, 8, 5, 0)
        let crossEndExt = instant(in: tz, 2026, 12, 8, 7, 25)
        #expect(TimelineLabels.spansMultipleDays(start: crossStart, end: crossEnd24, clock: clock))
        #expect(norm(TimelineLabels.windowRange(start: crossStart, end: crossEnd24, clock: clock, text: text)) == "Dec 7, 5:00 AM – Dec 8, 5:00 AM")
        #expect(norm(TimelineLabels.windowRange(start: crossStart, end: crossEndExt, clock: clock, text: text)) == "Dec 7, 5:00 AM – Dec 8, 7:25 AM")
        #expect(normEndpoint(TimelineLabels.endpoint(at: crossStart, windowStart: crossStart, windowEnd: crossEnd24, clock: clock, text: text, locale: enUS)) == .init(date: "Dec 7", time: "5 AM"))
        #expect(normEndpoint(TimelineLabels.endpoint(at: crossEnd24, windowStart: crossStart, windowEnd: crossEnd24, clock: clock, text: text, locale: enUS)) == .init(date: "Dec 8", time: "5 AM"))
        #expect(normEndpoint(TimelineLabels.endpoint(at: crossEndExt, windowStart: crossStart, windowEnd: crossEndExt, clock: clock, text: text, locale: enUS)) == .init(date: "Dec 8", time: "7 AM"))

        // Contextual timestamps only qualify instants on another local calendar day.
        let reference = instant(in: tz, 2026, 12, 7, 17, 25)
        let sameDayDrink = instant(in: tz, 2026, 12, 7, 9, 0)
        let nextDayBed = instant(in: tz, 2026, 12, 8, 6, 25)
        let priorDaySleep = instant(in: tz, 2026, 12, 6, 23, 0)
        #expect(norm(TimelineLabels.contextualTime(sameDayDrink, reference: reference, clock: clock, text: text)) == "9:00 AM")
        #expect(norm(TimelineLabels.contextualTime(nextDayBed, reference: reference, clock: clock, text: text)) == "Dec 8, 6:25 AM")
        #expect(norm(TimelineLabels.contextualTime(priorDaySleep, reference: reference, clock: clock, text: text)) == "Dec 6, 11:00 PM")
    }

    @Test func timelineDateLabelsRespectDSTSpringForwardAndFallBack() {
        let clock = LocalClock(timeZone: la)
        let enUS = Locale(identifier: "en_US")
        let text = DateText.localized(locale: enUS, timeZone: la)

        // Spring forward (2026-03-08): 23h local day; same-day stays single-date, midnight boundary shows Mar 7 -> Mar 8.
        let springSameStart = instant(in: la, 2026, 3, 8, 0, 30)
        let springSameEnd = instant(in: la, 2026, 3, 8, 23, 30)
        #expect(!TimelineLabels.spansMultipleDays(start: springSameStart, end: springSameEnd, clock: clock))
        #expect(TimelineLabels.endpoint(at: springSameEnd, windowStart: springSameStart, windowEnd: springSameEnd, clock: clock, text: text, locale: enUS).date == nil)

        let springCrossStart = instant(in: la, 2026, 3, 7, 23, 0)
        let springCrossEnd = instant(in: la, 2026, 3, 8, 23, 0)
        #expect(TimelineLabels.spansMultipleDays(start: springCrossStart, end: springCrossEnd, clock: clock))
        #expect(norm(TimelineLabels.windowRange(start: springCrossStart, end: springCrossEnd, clock: clock, text: text)) == "Mar 7, 11:00 PM – Mar 8, 11:00 PM")

        // Fall back (2026-11-01): 25h local day (00:30 PDT -> 23:30 PST is 24.0h elapsed on the SAME calendar day!).
        let fallSameStart = instant(in: la, 2026, 11, 1, 0, 30)
        let fallSameEnd = instant(in: la, 2026, 11, 1, 23, 30)
        #expect(fallSameEnd - fallSameStart == 24 * hourMs)
        #expect(!TimelineLabels.spansMultipleDays(start: fallSameStart, end: fallSameEnd, clock: clock))
        #expect(norm(TimelineLabels.windowRange(start: fallSameStart, end: fallSameEnd, clock: clock, text: text)) == "Nov 1, 12:30 AM – 11:30 PM")

        // Cross-midnight across fall-back uses actual Oct 31 / Nov 1 dates.
        let fallCrossStart = instant(in: la, 2026, 10, 31, 23, 0)
        let fallCrossEnd = instant(in: la, 2026, 11, 1, 23, 0)
        #expect(fallCrossEnd - fallCrossStart == 25 * hourMs)
        #expect(norm(TimelineLabels.windowRange(start: fallCrossStart, end: fallCrossEnd, clock: clock, text: text)) == "Oct 31, 11:00 PM – Nov 1, 11:00 PM")
        #expect(normEndpoint(TimelineLabels.endpoint(at: fallCrossStart, windowStart: fallCrossStart, windowEnd: fallCrossEnd, clock: clock, text: text, locale: enUS)) == .init(date: "Oct 31", time: "11 PM"))
        #expect(normEndpoint(TimelineLabels.endpoint(at: fallCrossEnd, windowStart: fallCrossStart, windowEnd: fallCrossEnd, clock: clock, text: text, locale: enUS)) == .init(date: "Nov 1", time: "11 PM"))
    }

    @Test func strideTickDateCueMarksOnlyFirstNewDayTickIncludingDSTAndOutlookScopeMatchesModel() {
        let clock = LocalClock(timeZone: la)
        let enUS = Locale(identifier: "en_US")
        let text = DateText.localized(locale: enUS, timeZone: la)

        // Normal cross-midnight 6h stride: Dec 7 9 AM window -> midnight gets "Dec 8"; later ticks stay nil.
        let startDec7 = instant(in: la, 2026, 12, 7, 9, 0)
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 12, 7, 18, 0), windowStart: startDec7, clock: clock, text: text) == nil)
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 12, 8, 0, 0), windowStart: startDec7, clock: clock, text: text) == "Dec 8")
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 12, 8, 6, 0), windowStart: startDec7, clock: clock, text: text) == nil)

        // DST spring-forward (2026-03-08): 12 AM gets "Mar 8"; 6 AM (5 elapsed hours later) does NOT duplicate "Mar 8".
        let startMar7 = instant(in: la, 2026, 3, 7, 18, 0)
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 3, 8, 0, 0), windowStart: startMar7, clock: clock, text: text) == "Mar 8")
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 3, 8, 6, 0), windowStart: startMar7, clock: clock, text: text) == nil)

        // DST fall-back (2026-11-01): 12 AM PDT gets "Nov 1"; 6 AM PST stays nil.
        let startOct31 = instant(in: la, 2026, 10, 31, 18, 0)
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 11, 1, 0, 0), windowStart: startOct31, clock: clock, text: text) == "Nov 1")
        #expect(TimelineLabels.strideTickDateCue(at: instant(in: la, 2026, 11, 1, 6, 0), windowStart: startOct31, clock: clock, text: text) == nil)

        // EnergyOutlook scope stays true to waking hours (6 AM–10 PM) and actual comparedDays, never alters model, and omits no-sleep fresh drink.
        var noSleepState = AppState()
        let novNow = instant(in: la, 2026, 11, 16, 14, 0)
        noSleepState.doses = [Dose(id: "fresh", timestamp: novNow, mg: 95, source: "Drip")]
        let emptySnap = EnergySnapshot.capture(state: noSleepState, now: novNow, clock: clock, includeProjection: true)
        #expect(emptySnap.outlook?.isEmpty == true)
        #expect(emptySnap.outlook?.scopeSummary(clock: clock, locale: enUS) == "")
        #expect(emptySnap.projection?.points.allSatisfy { $0.modeledScore == nil } == true)

        let outlookWithoutComparison = EnergyOutlook(
            peak: .init(start: novNow, end: novNow + hourMs, score: 85),
            low: nil,
            comparison: nil,
            comparedDays: 2,
            includesSample: false
        )
        let scopeOnly = norm(outlookWithoutComparison.scopeSummary(clock: clock, locale: enUS))
        #expect(scopeOnly == "Waking hours (6 AM–10 PM) in this 24h window.")

        let outlookWithComparison = EnergyOutlook(
            peak: .init(start: novNow, end: novNow + hourMs, score: 85),
            low: .init(start: novNow - 2 * hourMs, end: novNow - hourMs, score: 62),
            comparison: .higher,
            comparedDays: 5,
            includesSample: false
        )
        let scopeBoth = norm(outlookWithComparison.scopeSummary(clock: clock, locale: enUS))
        #expect(scopeBoth == "Waking hours (6 AM–10 PM) in this 24h window · compared with 5 of last 7 days.")
        for line in [EnergyOutlook.summaryTitle, scopeOnly, scopeBoth] {
            #expect(CopyRules.violations(in: line).isEmpty, "CopyRules violation: \(line)")
        }
    }

    @Test func modeTruthfulTitlesDurationsSummariesAndMissingAlertnessCopy() {
        let clock = LocalClock(timeZone: la)
        let enUS = Locale(identifier: "en_US")
        let text = DateText.localized(locale: enUS, timeZone: la)

        // Window durations report actual elapsed span cleanly rather than hardcoding 24 hours.
        let exactStart = instant(in: la, 2026, 12, 7, 13, 30)
        let exactEnd = exactStart + 24 * hourMs
        let extendedEnd = instant(in: la, 2026, 12, 8, 15, 49) // 26h 19m after Dec 7 1:30 PM PST
        let fallBackCrossStart = instant(in: la, 2026, 10, 31, 23, 0)
        let fallBackCrossEnd = instant(in: la, 2026, 11, 1, 23, 0) // 25 elapsed hours across DST fall-back
        let springForwardCrossStart = instant(in: la, 2026, 3, 7, 23, 0)
        let springForwardCrossEnd = instant(in: la, 2026, 3, 8, 23, 0) // 23 elapsed hours across DST spring-forward

        #expect(TimelineLabels.windowDurationLabel(start: exactStart, end: exactEnd) == "24 hours")
        #expect(TimelineLabels.windowDurationLabel(start: exactStart, end: extendedEnd) == "26h 19m")
        #expect(TimelineLabels.windowDurationLabel(start: fallBackCrossStart, end: fallBackCrossEnd) == "25 hours")
        #expect(TimelineLabels.windowDurationLabel(start: springForwardCrossStart, end: springForwardCrossEnd) == "23 hours")

        // Caffeine mode title never says "Modeled alertness" and describes the real interval.
        let cafExactTitle = TimelineLabels.projectionCardTitle(isCaffeineMode: true, windowStart: exactStart, windowEnd: exactEnd)
        let cafExtendedTitle = TimelineLabels.projectionCardTitle(isCaffeineMode: true, windowStart: exactStart, windowEnd: extendedEnd)
        let alertTitle = TimelineLabels.projectionCardTitle(isCaffeineMode: false, windowStart: exactStart, windowEnd: exactEnd)
        #expect(cafExactTitle == "Estimated caffeine · 24 hours")
        #expect(cafExtendedTitle == "Estimated caffeine · 26h 19m")
        #expect(!cafExtendedTitle.localizedCaseInsensitiveContains("alertness"))
        #expect(alertTitle == "Modeled alertness · 24 hours")

        // Spoken / VoiceOver accessibility summary matches mode and actual interval.
        let cafSummary = norm(TimelineLabels.projectionAccessibilitySummary(
            isCaffeineMode: true,
            windowStart: exactStart,
            windowEnd: extendedEnd,
            clock: clock,
            text: text
        ))
        let alertSummary = norm(TimelineLabels.projectionAccessibilitySummary(
            isCaffeineMode: false,
            windowStart: exactStart,
            windowEnd: exactEnd,
            clock: clock,
            text: text
        ))
        #expect(cafSummary == "Estimated caffeine, 26h 19m. Dec 7, 1:30 PM – Dec 8, 3:49 PM. Modeled.")
        #expect(!cafSummary.contains("24 hours"))
        #expect(!cafSummary.localizedCaseInsensitiveContains("alertness"))
        #expect(alertSummary.hasPrefix("Modeled alertness, 24 hours."))
        #expect(alertSummary.hasSuffix("Modeled."))

        // Unscored caffeine secondary line avoids bare "Now" and fabricated/zero scores.
        let secondary = TimelineLabels.caffeineSecondaryWithoutAlertness(kindText: "Now")
        #expect(secondary == "Now · Alertness needs sleep")
        #expect(!secondary.contains("/100"))
        #expect(!secondary.contains("No score"))

        for line in [cafExactTitle, cafExtendedTitle, alertTitle, cafSummary, alertSummary, secondary] {
            #expect(CopyRules.violations(in: line).isEmpty, "CopyRules violation: \(line)")
        }
    }
}
