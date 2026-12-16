import AuroraCore
import Foundation
import Testing
@testable import Aurora

@MainActor
@Suite struct CaffeineTimelineAppTests {
    private func makeApp(root: URL, tz: String = "America/Los_Angeles") -> AppModel {
        let app = AppModel(
            clock: LocalClock(timeZone: TimeZone(identifier: tz)!),
            makeStore: { StateStore(directory: root) },
            legacy: { nil }
        )
        app.load()
        _ = app.completeOnboarding()
        return app
    }

    private func makeAssistant() -> AssistantModel {
        AssistantModel(calendars: CalendarService(providers: [], defaults: UserDefaults(suiteName: UUID().uuidString)!))
    }

    @Test func photoReviewExactManufacturerSaveTimelineAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-timeline-app-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        let assistant = makeAssistant()
        await assistant.start(app: app)
        app.tick()

        let db = try #require(CaffeineDatabase.bundled)
        var flow = DrinkPhotoSheetFlow()
        let observation = DrinkPhotoObservation(recognizedText: ["Red Bull", "ENERGY DRINK", "8.4 FL OZ (250 mL)"])
        flow.review(observation, db: db, now: app.now - 2 * hourMs)

        let reviewed = try #require(flow.card)
        // Generic USDA Red Bull matches alongside US manufacturer entries, so
        // confirmation is required and nothing is auto-selected or drafted yet.
        #expect(reviewed.entry == nil)
        #expect(reviewed.candidates.first?.entry.id == "mfr:red-bull-us-8.4oz")
        #expect(reviewed.candidates.first?.entry.market == "US")
        #expect(flow.draft(db: db, now: app.now) == nil)
        #expect(app.state.doses.isEmpty)
        guard case .problem = flow.save(db: db, assistant: assistant, app: app) else {
            Issue.record("Save must be refused before candidate confirmation")
            return
        }

        let selectedCandidate = try #require(reviewed.candidates.first?.entry)
        flow.edit { $0.select(selectedCandidate) }
        let confirmed = try #require(flow.card)
        #expect(confirmed.entry?.id == "mfr:red-bull-us-8.4oz")
        #expect(confirmed.entry?.market == "US")
        #expect(confirmed.serving == .listed(0))
        #expect(confirmed.amount(db: db)?.mg == 80)
        #expect(confirmed.sourceInfo(db: db)?.lines.contains { $0.contains("redbull.com/us-en") } == true)
        // Confirming a row still writes nothing before Save.
        #expect(app.state.doses.isEmpty)

        app.setPrefs { $0.plannedBedtimeMinute = 23 * 60 }
        #expect(flow.save(db: db, assistant: assistant, app: app) == .saved)
        #expect(app.state.doses.count == 1)
        let savedDose = try #require(app.state.doses.first)
        #expect(savedDose.mg == 80)

        let card = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let timeline = try #require(card.energy?.caffeineTimeline)
        #expect(timeline.drinkMarkers.count == 1)
        #expect(timeline.drinkMarkers.first?.mg == 80)
        #expect(timeline.bedtimeEstimate != nil)
        #expect(timeline.modelDetails.assumptions.flatMap(\.citations).contains(where: { $0.id == "grzegorzewski-2022" }))

        let receipt = try #require(assistant.conversation.messages.last { $0.card?.kind == .receipt })
        assistant.undoReceipt(receipt, app: app)
        #expect(app.state.doses.isEmpty)
    }

    @Test func photoReviewAmbiguousAndNonUSNeverAutoSaveOrInfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-timeline-ambig-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        let assistant = makeAssistant()
        await assistant.start(app: app)
        app.tick()
        let db = try #require(CaffeineDatabase.bundled)

        let observations = [
            DrinkPhotoObservation(recognizedText: ["Red Bull", "ENERGY DRINK"]),
            DrinkPhotoObservation(recognizedText: ["CELSIUS", "ESSENTIALS", "16 FL OZ"]),
            DrinkPhotoObservation(recognizedText: ["COCA-COLA", "330 mL", "EU"]),
        ]

        for observation in observations {
            var flow = DrinkPhotoSheetFlow()
            flow.review(observation, db: db, now: app.now - hourMs)
            let card = try #require(flow.card)
            #expect(card.entry == nil)
            #expect(card.ambiguityNotice != nil)
            #expect(flow.draft(db: db, now: app.now) == nil)
            guard case .problem = flow.save(db: db, assistant: assistant, app: app) else {
                Issue.record("Ambiguous observation must refuse Save")
                return
            }
            #expect(app.state.doses.isEmpty)
        }
    }

    @Test func plannedBedtimePersistsAndClearsCleanly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-bedtime-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        app.tick()

        let initial = CaffeineTimeline.bedtimeSummary(state: app.state, now: app.now, clock: app.clock)
        #expect(initial.bedtimeResolution == .unset)

        app.setPrefs { $0.plannedBedtimeMinute = 22 * 60 + 30 }
        let reloaded = try #require(try StateStore(directory: root).load())
        #expect(reloaded.prefs.validPlannedBedtimeMinute == 22 * 60 + 30)

        let selectedSummary = CaffeineTimeline.bedtimeSummary(state: reloaded, now: app.now, clock: app.clock)
        #expect(selectedSummary.bedtimeResolution.resolvedBedtime?.source == .selected)
        #expect(selectedSummary.bedtimeResolution.resolvedBedtime?.minuteOfDay == 22 * 60 + 30)

        app.setPrefs { $0.plannedBedtimeMinute = nil }
        let cleared = CaffeineTimeline.bedtimeSummary(state: app.state, now: app.now, clock: app.clock)
        #expect(cleared.bedtimeResolution == .unset)
    }

    @Test func observedReactionTestsAndSleepStaySeparateFromPK() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-reaction-sep-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        app.tick()

        app.addManualSleep(.init(start: app.now - 10 * hourMs, end: app.now - 3 * hourMs, note: "Test"))
        _ = app.addCustomDose(.init(mg: "120", source: "Drip", timestamp: app.now - 2 * hourMs, note: "Test"))
        app.setPrefs { $0.plannedBedtimeMinute = 23 * 60 }

        let before = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let beforeTimeline = try #require(before.energy?.caffeineTimeline)
        #expect(beforeTimeline.reactionMarkers.isEmpty)

        app.saveReactionTest(VigilanceSession(
            id: "test:vigilance:1",
            startedAt: app.now - hourMs - 30_000,
            completedAt: app.now - hourMs,
            durationMs: 30_000,
            trialCount: 8,
            validReactionCount: 8,
            falseStartCount: 0,
            lapseCount: 0,
            medianReactionMs: 280,
            meanReactionMs: 286,
            fastestReactionMs: 245,
            reactionStdDevMs: 24,
            score: 85,
            rating: .steady,
            protocolVersion: 2,
            input: .touch
        ))

        let after = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let afterTimeline = try #require(after.energy?.caffeineTimeline)
        #expect(afterTimeline.reactionMarkers.count == 1)
        #expect(afterTimeline.sleepMarkers.count == 1)
        #expect(afterTimeline.modelDetails.halfLifeHours == beforeTimeline.modelDetails.halfLifeHours)
        #expect(afterTimeline.bedtimeEstimate == beforeTimeline.bedtimeEstimate)
        #expect(afterTimeline.points == beforeTimeline.points)
    }

    @Test func noSleepFreshDrinkShowsUsefulCaffeineProjectionWithoutDominantNoScore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-fresh-drink-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        app.tick()

        _ = app.addCustomDose(.init(mg: "95", source: "Drip", timestamp: app.now, note: "Fresh"))
        app.setPrefs { $0.plannedBedtimeMinute = nil }

        let card = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let timeline = try #require(card.energy?.caffeineTimeline)
        let projection = try #require(card.energy?.projection)

        #expect(timeline.drinkMarkers.count == 1)
        #expect(timeline.drinkMarkers.first?.at == app.now)
        #expect(timeline.bedtimeResolution == .unset)
        #expect(timeline.bedtimeEstimate == nil)
        let projected = timeline.points.filter { $0.kind == .projected }
        #expect(!projected.isEmpty && projected.first!.estimatedMg > projected.last!.estimatedMg)
        #expect(projection.points.allSatisfy { $0.modeledScore == nil && $0.continuousScore == nil && $0.plotScore == nil })
    }

    @Test func perDrinkSelectionCurveIsFullPrecisionAndSeparateFromAggregate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-per-drink-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        app.tick()

        let first = app.addCustomDose(.init(mg: "95", source: "Drip", timestamp: app.now - 3 * hourMs, note: "1"))
        let second = app.addCustomDose(.init(mg: "80", source: "Red Bull", timestamp: app.now - hourMs, note: "2"))
        app.setPrefs { $0.plannedBedtimeMinute = 23 * 60 }

        let card = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let timeline = try #require(card.energy?.caffeineTimeline)
        let singleCurve = try #require(timeline.drinkCurve(for: second.id))
        let totalAtBed = try #require(timeline.bedtimeEstimate?.estimatedMg)
        let singleAtBed = try #require(singleCurve.milestones.remainingAtBedtimeMg)
        #expect(first.id != second.id)
        #expect(singleAtBed < totalAtBed)
        #expect(singleCurve.milestones.peakAt == nil)
    }

    @Test func fractionalContinuousPlotScoreAndOldSnapshotCompatibility() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aurora-continuous-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = makeApp(root: root)
        app.tick()

        app.addManualSleep(.init(start: app.now - 10 * hourMs, end: app.now - 3 * hourMs, note: "Sleep"))
        _ = app.addCustomDose(.init(mg: "140", source: "Coffee", timestamp: app.now - 90 * minuteMs, note: "Coffee"))

        let card = AssistantCards.make(.energyProjection, state: app.state, now: app.now, clock: app.clock, text: app.text)
        let projection = try #require(card.energy?.projection)
        let scored = projection.points.filter { $0.modeledScore != nil }
        #expect(scored.contains { abs(($0.continuousScore ?? 0) - Double($0.modeledScore ?? 0)) > 1e-4 })
        #expect(scored.allSatisfy { pt in
            guard let continuous = pt.continuousScore, let rounded = pt.modeledScore else { return false }
            return jsRoundInt(continuous) == rounded
        })

        let oldPointJSON = #"{"t":1700000000000,"kind":"modeledPast","modeledScore":71,"includesSample":false}"#
        let decodedOld = try JSONDecoder().decode(EnergyProjection.Point.self, from: Data(oldPointJSON.utf8))
        #expect(decodedOld.continuousScore == nil && decodedOld.plotScore == 71.0)
    }
}
