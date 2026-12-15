import Foundation
import Testing
@testable import AuroraCore

@Suite struct AssistantCardTests {
    let now: Millis = 1_791_481_200_000
    let clock = LocalClock(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
    var text: DateText { .localized(locale: Locale(identifier: "en_US"), timeZone: clock.timeZone) }

    @Test(arguments: AssistantCard.Kind.allCases) func everyCardRoundTrips(kind: AssistantCard.Kind) throws {
        let card = AssistantCards.make(kind, state: AppState(), now: now, clock: clock, text: text)
        #expect(!card.title.isEmpty)
        #expect(card.timeZone == clock.timeZone.identifier)
        let data = try JSONEncoder().encode(card)
        #expect(try JSONDecoder().decode(AssistantCard.self, from: data) == card)
        #expect(CopyRules.violations(in: card.summary).isEmpty)
    }
    @Test func noRecordIsNotZeroAndNoInventedCause() {
        let card = AssistantCards.make(.energy, state: AppState(), now: now, clock: clock, text: text)
        #expect(card.metrics.first { $0.id == "caffeine" }?.value == "No record")
        #expect(card.metrics.first { $0.id == "sleep" }?.value == "No record")
        #expect(card.metrics.first { $0.id == "alertness" }?.value == "Needs sleep")
        // No cause is offered for how someone feels, in the summary or metrics.
        let text = ([card.summary] + card.metrics.map { "\($0.value) \($0.detail ?? "")" }).joined(separator: " ").lowercased()
        #expect(!text.contains("because") && !text.contains("due to") && !text.contains("caused"))
    }
    @Test(arguments: [AssistantCard.Kind.energy, .briefing]) func energySurfacesNeedMainSleep(kind: AssistantCard.Kind) throws {
        var state = AppState()
        state.sleeps = [
            .init(id: "manual:sleep:nap:a", start: now - 8 * hourMs, end: now - 6 * hourMs),
            .init(id: "manual:sleep:nap:b", start: now - 4 * hourMs, end: now - 2 * hourMs),
        ]

        let card = AssistantCards.make(kind, state: state, now: now, clock: clock, text: text)
        let alertness = try #require(card.metrics.first { $0.id == "alertness" })
        #expect(alertness.value == "Needs sleep")
        #expect(alertness.missing)
        #expect(alertness.detail.contains("No recorded sleep block of at least 3 hours reaches the 18 hours before"))
    }
    @Test func snapshotStaysFixedWhenRecordsChange() {
        var state = AppState()
        let before = AssistantCards.make(.energy, state: state, now: now, clock: clock, text: text)
        state.doses = [.init(id: "a", timestamp: now - hourMs, mg: 80)]
        let after = AssistantCards.make(.energy, state: state, now: now + minuteMs, clock: clock, text: text)
        #expect(before.metrics.first { $0.id == "caffeine" }?.value == "No record")
        #expect(after.metrics.first { $0.id == "caffeine" }?.value == "80 mg")
        #expect(before.capturedAt != after.capturedAt)
    }
    @Test func trendsPreserveMissingDaysAndComparisonGate() {
        var state = AppState(); state.doses = [.init(id: "demo:a", timestamp: now - hourMs, mg: 60)]
        let card = AssistantCards.make(.trends, state: state, now: now, clock: clock, text: text)
        #expect(card.series.count == 6)
        let caffeine = card.series.first { $0.metric == "Caffeine" && $0.days == 7 }!
        #expect(caffeine.points.filter { $0.value == nil }.count == 6)
        #expect(caffeine.points.contains { $0.sample })
        #expect(caffeine.comparison.isEmpty && caffeine.visibleComparison == nil)
        #expect(card.series.first { $0.metric == "Reaction" }?.points.allSatisfy { $0.value == nil } == true)
    }
    @Test func trendsPreserveComparisonWhenEligible() {
        var state = AppState()
        for dayOffset in 0..<14 {
            let timestamp = clock.addingDays(-dayOffset, to: now - hourMs)
            state.doses.append(.init(id: "m\(dayOffset)", timestamp: timestamp, mg: dayOffset < 7 ? 180 : 100))
        }
        let card = AssistantCards.make(.trends, state: state, now: now, clock: clock, text: text)
        let caffeine = card.series.first { $0.metric == "Caffeine" && $0.days == 7 }!
        #expect(caffeine.visibleComparison?.contains("higher than the previous 7 days") == true)
        #expect(caffeine.visibleComparisonDetail?.contains("180 mg vs 100 mg") == true)
    }
    @Test func briefingOmitsMissingCaffeineAndPreservesValidZeroRecord() {
        var missingState = AppState()
        missingState.sleeps = [.init(id: "manual:sleep:1", start: now - 9 * hourMs, end: now - 2 * hourMs)]
        let missingCard = AssistantCards.make(.briefing, state: missingState, now: now, clock: clock, text: text)
        #expect(!missingCard.briefingDisplayMetrics.contains { $0.id == "caffeine" })
        #expect(missingCard.metrics.first { $0.id == "caffeine" }?.missing == true)
        #expect(missingCard.metrics.first { $0.id == "caffeine" }?.source.isEmpty == true)

        var zeroState = missingState
        zeroState.doses = [.init(id: "m-zero", timestamp: now - hourMs, mg: 0, source: "Decaf")]
        let zeroCard = AssistantCards.make(.briefing, state: zeroState, now: now, clock: clock, text: text)
        let displayedCaffeine = zeroCard.briefingDisplayMetrics.first { $0.id == "caffeine" }
        #expect(displayedCaffeine?.value == "0 mg")
        #expect(displayedCaffeine?.missing == false)
        #expect(AssistantCard.briefingSourceText(for: displayedCaffeine!) == nil)

        var sampleState = missingState
        sampleState.doses = [.init(id: "demo:caffeine:1", timestamp: now - hourMs, mg: 95)]
        let sampleCard = AssistantCards.make(.briefing, state: sampleState, now: now, clock: clock, text: text)
        let sampleMetric = sampleCard.briefingDisplayMetrics.first { $0.id == "caffeine" }!
        #expect(AssistantCard.briefingSourceText(for: sampleMetric) == "Sample Data")
    }
    @Test func energyCardCarriesRealProjectionAndLeavesUnscoredEmpty() {
        let missing = AssistantCards.make(.energy, state: AppState(), now: now, clock: clock, text: text)
        #expect(missing.energy?.projection?.points.allSatisfy { $0.modeledScore == nil } == true)

        var scoredState = AppState()
        scoredState.sleeps = [.init(id: "manual:sleep:1", start: now - 9 * hourMs, end: now - 2 * hourMs)]
        let scored = AssistantCards.make(.energy, state: scoredState, now: now, clock: clock, text: text)
        #expect(scored.energy?.projection?.points.contains { $0.modeledScore != nil } == true)
    }
    @Test func captureChromeHidesInertFormAndExportChrome() {
        let draft = AssistantCards.make(.caffeineDraft, state: AppState(), now: now, clock: clock, text: text)
        #expect(draft.captureChrome(draftActive: true) == .init(showsCaptured: false, showsRefresh: false))
        #expect(draft.captureChrome(draftActive: false) == .init(showsCaptured: false, showsRefresh: true))
        var savedDraft = draft; savedDraft.state = .saved
        #expect(savedDraft.captureChrome(draftActive: false) == .init(showsCaptured: false, showsRefresh: false))
        let exports = AssistantCards.make(.exports, state: AppState(), now: now, clock: clock, text: text)
        #expect(exports.captureChrome(draftActive: false) == .init(showsCaptured: false, showsRefresh: false))
        let energy = AssistantCards.make(.energy, state: AppState(), now: now, clock: clock, text: text)
        #expect(energy.captureChrome(draftActive: false) == .init(showsCaptured: true, showsRefresh: true))
    }
    @Test func exportKindsCoverAllFiveCSVTypes() {
        var state = AppState()
        state.doses = [.init(id: "m1", timestamp: now - hourMs, mg: 80, source: "Tea")]
        state.sleeps = [.init(id: "manual:sleep:1", start: now - 8 * hourMs, end: now)]
        state.energyCheckIns = [.init(id: "checkin:1", recordedAt: now - 30 * minuteMs, rating: 4)]
        #expect(ExportKind.allCases.count == 5)
        #expect(Set(ExportKind.allCases.map(\.filename)).count == 5)
        for kind in ExportKind.allCases {
            let csv = kind.csv(state: state, now: now, clock: clock)
            #expect(!csv.isEmpty)
            #expect(CopyRules.violations(in: kind.title + " " + kind.subtitle(for: state)).isEmpty)
        }
    }
    @Test func historyProtectsSamplesAndHealthAndTracksCorrections() {
        var state = AppState()
        state.sleeps = [.init(id: "healthkit:sleep:1:2", start: now - 9 * hourMs, end: now - hourMs), .init(id: "manual:sleep:1", start: now - 8 * hourMs, end: now - hourMs)]
        state.doses = [.init(id: "demo:coffee", timestamp: now - hourMs, mg: 80)]
        let before = AssistantCards.make(.history, state: state, now: now, clock: clock, text: text)
        #expect(before.records.first { $0.id.hasPrefix("healthkit:") }?.editable == false)
        #expect(before.records.first { $0.id.hasPrefix("manual:") }?.editable == true)
        #expect(before.records.first { $0.id.hasPrefix("demo:") }?.editable == false)
        state.sleeps[1].note = "Corrected note"
        let after = AssistantCards.make(.history, state: state, now: now, clock: clock, text: text)
        #expect(before.records.first { $0.id == "manual:sleep:1" } != after.records.first { $0.id == "manual:sleep:1" })
    }
    @Test func newCapabilitiesRouteWithoutAModel() {
        #expect(AssistantPlanner.explicitIntent("Export my records") == .exports)
        #expect(AssistantPlanner.explicitIntent("Morning briefing") == .briefing)
        #expect(AssistantPlanner.explicitIntent("Reminders") == .reminders)
    }
    @Test func sleepExportPreservesSourceAndQuotes() {
        let csv = Export.sleepSessionsCSV([.init(id: "manual:sleep:1", start: now - 8 * hourMs, end: now, note: "A \"note\"")], clock: clock)
        #expect(csv.contains("duration_hours") && csv.contains("Manual") && csv.contains("\"\"note\"\""))
    }
}
