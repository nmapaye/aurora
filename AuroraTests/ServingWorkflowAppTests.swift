import AuroraCore
import Foundation
import Testing
@testable import Aurora

@MainActor
@Suite struct ServingWorkflowAppTests {
    private func make() async -> (AppModel, AssistantModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = AppModel(makeStore: { StateStore(directory: root) }, legacy: { nil })
        app.load()
        app.completeOnboarding()
        let assistant = AssistantModel(
            calendars: CalendarService(providers: [], defaults: UserDefaults(suiteName: UUID().uuidString)!),
            makeStore: { ConversationStore(directory: root) }
        )
        await assistant.start(app: app)
        assistant.intelligenceOffOverride = true
        return (app, assistant, root)
    }

    @Test func shortcutTapsFillOpenDraftWithoutAutoLoggingAndRevertOnManualEdit() async throws {
        let (app, assistant, root) = await make()
        defer { try? FileManager.default.removeItem(at: root) }

        let db = try #require(CaffeineDatabase.bundled)
        let celsius = try #require(db.entry(id: "mfr:celsius"))
        let halfCelsius = try ServingCalculator.buildCatalogServing(
            id: "serving:half-celsius",
            name: "Half Celsius",
            drinkSource: "Celsius",
            entry: celsius,
            servingIndex: 0,
            portion: 0.5,
            db: db
        ).get()
        #expect(app.saveServingPreset(halfCelsius, db: db) == .valid)
        app.togglePinnedShortcut(id: halfCelsius.id)

        assistant.send("Log caffeine", app: app)
        await assistant.waitForCurrentRequest()

        let shortcut = try #require(app.caffeineShortcuts(db: db).first { $0.id == halfCelsius.id })
        #expect(shortcut.isPinned)
        assistant.applyShortcut(shortcut)

        // Tapping a shortcut fills the draft for review; zero records are saved yet.
        #expect(app.state.doses.isEmpty)
        #expect(assistant.pendingDraft?.source == "Celsius")
        #expect(assistant.pendingDraft?.mg == "100")
        #expect(assistant.draftSourceLine.contains("Manufacturer · mfr.celsius") || assistant.draftSourceLine.contains("Manufacturer"))

        // Manual edit flips source line back to manual.
        assistant.pendingDraft?.mg = "110"
        #expect(assistant.draftSourceLine == TypedDrinkEntry.manualSourceLine)

        assistant.saveDose(app: app)
        #expect(app.state.doses.count == 1)
        #expect(app.state.doses.first?.mg == 110)
    }

    @Test func servingEditsAndRemoveFromRecentsPersistAcrossRelaunchWithoutTouchingDoses() async throws {
        let (app, _, root) = await make()
        defer { try? FileManager.default.removeItem(at: root) }

        let logged = app.addCustomDose(CustomDoseDraft(mg: "120", source: "Cold Brew", timestamp: app.now - hourMs, note: "Kept"))
        let preset = try ServingCalculator.buildManual(
            id: "serving:cb",
            name: "Half Cold Brew",
            drinkSource: "Cold Brew",
            portion: 0.5,
            unitKind: .bottle,
            customUnit: nil,
            mgText: "120"
        ).get()
        #expect(app.saveServingPreset(preset) == .valid)
        app.togglePinnedShortcut(id: preset.id)

        let recentKey = ServingWorkflow.recentKey(source: "Cold Brew", mg: 120)
        app.removeRecentShortcut(key: recentKey)

        // Edit the saved preset and verify the original dose record stays unchanged.
        let renamed = try ServingCalculator.buildManual(
            id: "serving:cb",
            name: "Full Cold Brew",
            drinkSource: "Cold Brew Bottle",
            portion: 1,
            unitKind: .bottle,
            customUnit: nil,
            mgText: "240"
        ).get()
        #expect(app.saveServingPreset(renamed) == .valid)
        #expect(app.state.doses == [logged])

        // Relaunch from disk and verify preferences + doses round-trip cleanly.
        let relaunched = AppModel(makeStore: { StateStore(directory: root) }, legacy: { nil })
        relaunched.load()
        #expect(relaunched.state.doses == [logged])
        #expect(relaunched.state.prefs.servingWorkflow?.presets == [renamed])
        #expect(relaunched.state.prefs.servingWorkflow?.pinnedIDs == [preset.id])
        #expect(!ServingWorkflow.recentShortcuts(prefs: relaunched.state.prefs, doses: relaunched.state.doses).contains { $0.id == recentKey })
    }
}
