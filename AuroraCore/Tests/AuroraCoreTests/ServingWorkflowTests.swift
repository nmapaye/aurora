import Foundation
import Testing
@testable import AuroraCore

struct ServingWorkflowTests {
    private var db: CaffeineDatabase { CaffeineDatabase.bundled! }
    private let now: Millis = 1_760_000_000_000

    // MARK: - Concentration & Unit Validation

    @Test func concentrationCalculatesOnlyForSourcedConvertibleEntries() throws {
        // Generic USDA brewed coffee (171890) has basis g and gramsPerFlOz = 29.6.
        let coffee = try #require(db.entry(id: "fdc:171890"))
        #expect(ServingCalculator.supportsConcentration(coffee))
        #expect(ServingCalculator.concentrationSummary(for: coffee) != nil)

        let twelveOzMg = try #require(ServingCalculator.mg(for: coffee, amount: 12, unit: .flOz, in: db))
        #expect(twelveOzMg == 142)

        let oneCupMg = try #require(ServingCalculator.mg(for: coffee, amount: 1, unit: .cup, in: db))
        #expect(oneCupMg == 95)

        let mlMg = try #require(ServingCalculator.mg(for: coffee, amount: 250, unit: .mL, in: db))
        #expect(mlMg == 100)

        let literMg = try #require(ServingCalculator.mg(for: coffee, amount: 1, unit: .liter, in: db))
        #expect(literMg == 400)

        // Manufacturer and Branded records carry fixed published servings only:
        // concentration scaling is refused (no fake mg).
        let celsius = try #require(db.entry(id: "mfr:celsius"))
        #expect(!ServingCalculator.supportsConcentration(celsius))
        #expect(ServingCalculator.concentrationSummary(for: celsius) == nil)
        #expect(ServingCalculator.mg(for: celsius, amount: 6, unit: .flOz, in: db) == nil)

        let branded = try #require(db.entry(id: "fdc:2459018"))
        #expect(!ServingCalculator.supportsConcentration(branded))
        #expect(ServingCalculator.mg(for: branded, amount: 8, unit: .flOz, in: db) == nil)

        // Generic USDA record without gramsPerFlOz refuses volume conversion.
        let iceCreamSoda = try #require(db.entry(id: "fdc:2705657"))
        #expect(!ServingCalculator.supportsConcentration(iceCreamSoda))
        #expect(ServingCalculator.mg(for: iceCreamSoda, amount: 8, unit: .flOz, in: db) == nil)
    }

    @Test func catalogVolumeBuilderRejectsFixedServingsAndOutOfBoundsValues() throws {
        let celsius = try #require(db.entry(id: "mfr:celsius"))
        let fixedResult = ServingCalculator.buildCatalogVolume(
            id: "serving:bad",
            name: "Half Celsius",
            drinkSource: "Celsius",
            entry: celsius,
            amount: 6,
            unit: .flOz,
            db: db
        )
        guard case .failure(let fixedError) = fixedResult else {
            Issue.record("Expected fixed serving entry to reject volume calculation")
            return
        }
        #expect(fixedError.message == ServingCalculator.fixedServingsOnlyMessage)

        let coffee = try #require(db.entry(id: "fdc:171890"))
        let tooLarge = ServingCalculator.buildCatalogVolume(
            id: "serving:huge",
            name: "Huge Coffee",
            drinkSource: "Coffee",
            entry: coffee,
            amount: 3,
            unit: .liter,
            db: db
        )
        guard case .failure = tooLarge else {
            Issue.record("Expected >2000 mL volume to fail")
            return
        }

        let valid = ServingCalculator.buildCatalogVolume(
            id: "serving:12oz",
            name: "12 oz Coffee",
            drinkSource: "Coffee",
            entry: coffee,
            amount: 12,
            unit: .flOz,
            db: db
        )
        let preset = try valid.get()
        #expect(preset.mg == 142)
        #expect(preset.sizeSummary == "12 fl oz")
        #expect(preset.provenance?.contains("USDA · FDC 171890") == true)
    }

    @Test func catalogServingPortionSupportsHalfCanWithoutFakeConcentration() throws {
        let celsius = try #require(db.entry(id: "mfr:celsius"))
        let halfCan = try ServingCalculator.buildCatalogServing(
            id: "serving:half-celsius",
            name: "Half Celsius",
            drinkSource: "Celsius",
            entry: celsius,
            servingIndex: 0,
            portion: 0.5,
            db: db
        ).get()
        #expect(halfCan.mg == 100)
        #expect(halfCan.sizeSummary == "0.5 × 1 Can (12 fl oz)")
        #expect(halfCan.provenance?.contains("Manufacturer") == true)
        #expect(ServingCalculator.validate(halfCan, db: db) == .valid)

        let badPortion = ServingCalculator.buildCatalogServing(
            id: "serving:zero",
            name: "Zero",
            drinkSource: "Celsius",
            entry: celsius,
            servingIndex: 0,
            portion: 0,
            db: db
        )
        guard case .failure = badPortion else {
            Issue.record("Expected zero portion to fail")
            return
        }
    }

    @Test func manualServingValidatesFamiliarAndCustomUnitsWithoutFakeMg() throws {
        // Empty mg is rejected, never filled with a guessed number.
        if case .success = ServingCalculator.buildManual(
            id: "serving:no-mg",
            name: "Morning Shot",
            drinkSource: "Espresso",
            portion: 1,
            unitKind: .shot,
            customUnit: nil,
            mgText: ""
        ) {
            Issue.record("Expected empty mg to fail")
        }

        // Custom unit requires a non-empty unit label.
        if case .success = ServingCalculator.buildManual(
            id: "serving:empty-custom",
            name: "Matcha",
            drinkSource: "Matcha",
            portion: 1,
            unitKind: .custom,
            customUnit: "   ",
            mgText: "70"
        ) {
            Issue.record("Expected empty custom unit to fail")
        }

        let custom = try ServingCalculator.buildManual(
            id: "serving:scoop",
            name: "Matcha Scoop",
            drinkSource: "Matcha",
            portion: 1.5,
            unitKind: .custom,
            customUnit: "scoop",
            mgText: "90"
        ).get()
        #expect(custom.mg == 90)
        #expect(custom.sizeSummary == "1.5 scoop")
        #expect(custom.provenance == "Personal serving · 1.5 scoop")

        let halfCan = try ServingCalculator.buildManual(
            id: "serving:can",
            name: "Half Can",
            drinkSource: "Cold Brew",
            portion: 0.5,
            unitKind: .can,
            customUnit: nil,
            mgText: "105"
        ).get()
        #expect(halfCan.sizeSummary == "0.5 can")
        #expect(halfCan.symbol == "bolt.fill")
    }

    // MARK: - Pin, Reorder, Remove from Recents, Record Preservation

    @Test func editingOrDeletingServingPresetNeverRewritesExistingDoses() throws {
        var state = AppState()
        let originalDose = Dose(id: "d1", timestamp: now - hourMs, mg: 100, source: "Half Celsius", note: "Original note")
        state.addDose(originalDose)

        let v1 = try ServingCalculator.buildManual(
            id: "serving:1",
            name: "Half Celsius",
            drinkSource: "Half Celsius",
            portion: 0.5,
            unitKind: .can,
            customUnit: nil,
            mgText: "100"
        ).get()
        #expect(state.upsertServingPreset(v1) == .valid)

        // Rename and change mg on the shortcut preset.
        let v2 = try ServingCalculator.buildManual(
            id: "serving:1",
            name: "Full Celsius",
            drinkSource: "Celsius",
            portion: 1,
            unitKind: .can,
            customUnit: nil,
            mgText: "200"
        ).get()
        #expect(state.upsertServingPreset(v2) == .valid)
        #expect(state.doses == [originalDose])

        // Deleting the preset also leaves historical doses untouched.
        state.deleteServingPreset(id: "serving:1")
        #expect(state.doses == [originalDose])
        #expect(state.prefs.servingWorkflow == nil)
    }

    @Test func pinReorderAndRemoveFromRecentsPreserveOriginalDoses() throws {
        var state = AppState()
        let doseA = Dose(id: "d-a", timestamp: now - 3 * hourMs, mg: 140, source: "Oat Latte")
        let doseB = Dose(id: "d-b", timestamp: now - 2 * hourMs, mg: 70, source: "Matcha")
        let sample = Dose(id: "demo:c1", timestamp: now - hourMs, mg: 95, source: "Sample Drip")
        state.addDose(doseA)
        state.addDose(doseB)
        state.addDose(sample)

        let matchaKey = ServingWorkflow.recentKey(source: "Matcha", mg: 70)
        let latteKey = ServingWorkflow.recentKey(source: "Oat Latte", mg: 140)

        // Pin Matcha recent and Drip built-in, then reorder.
        state.togglePinnedShortcut(id: matchaKey)
        state.togglePinnedShortcut(id: "drip")
        var pinned = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).filter(\.isPinned)
        #expect(pinned.map(\.id) == [matchaKey, "drip"])

        state.movePinnedShortcut(id: "drip", direction: .up, visiblePinnedIDs: pinned.map(\.id))
        pinned = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).filter(\.isPinned)
        #expect(pinned.map(\.id) == ["drip", matchaKey])

        state.reorderPinnedShortcuts(fromOffsets: IndexSet(integer: 1), toOffset: 0, visiblePinnedIDs: pinned.map(\.id))
        pinned = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).filter(\.isPinned)
        #expect(pinned.map(\.id) == [matchaKey, "drip"])

        // Remove Matcha from recents: shortcut hides, original dose remains!
        state.removeRecentShortcut(key: matchaKey, at: now)
        let afterRemove = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses)
        #expect(!afterRemove.contains { $0.id == matchaKey })
        #expect(afterRemove.contains { $0.id == latteKey })
        #expect(state.doses.contains(doseB))
        #expect(!afterRemove.contains { $0.drinkSource == "Sample Drip" })
        #expect(ServingWorkflow.hiddenRecentCount(prefs: state.prefs) == 1)

        // Logging the same drink later makes it eligible as a recent again.
        let newerMatcha = Dose(id: "d-b2", timestamp: now + minuteMs, mg: 70, source: "Matcha")
        state.addDose(newerMatcha)
        let afterNewer = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses)
        #expect(afterNewer.contains { $0.id == matchaKey })

        // Restoring hidden recents also clears hidden entries without touching doses.
        state.removeRecentShortcut(key: latteKey, at: now)
        #expect(!ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).contains { $0.id == latteKey })
        state.restoreHiddenRecents()
        #expect(ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).contains { $0.id == latteKey })
        #expect(state.doses.count == 4)
    }

    @Test func hideAndRestoreBuiltInShortcutsPreservesDoses() {
        var state = AppState()
        state.addDose(Dose(id: "d1", timestamp: now, mg: 160, source: "Energy"))
        state.hideBuiltInShortcut(id: "energy")

        let shortcuts = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses)
        #expect(!shortcuts.contains { $0.id == "energy" })
        #expect(ServingWorkflow.hiddenBuiltInPresets(prefs: state.prefs).map(\.id) == ["energy"])
        #expect(state.doses.count == 1)

        state.restoreBuiltInShortcut(id: "energy")
        #expect(ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).contains { $0.id == "energy" })
    }

    @Test func tappingShortcutFillsDraftOnlyWithoutAutoLogging() throws {
        let state = AppState()
        let shortcuts = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses)
        let first = try #require(shortcuts.first)
        let draft = ServingWorkflow.draft(from: first, now: now)
        #expect(draft.mg == String(first.mg))
        #expect(draft.source == first.drinkSource)
        #expect(draft.timestamp == now)
        #expect(state.doses.isEmpty)
    }

    @Test func accessibilityLabelsAndEmptyShortcutStateAreClear() {
        var state = AppState()
        for preset in CaffeinePreset.all {
            state.hideBuiltInShortcut(id: preset.id)
        }
        #expect(ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses).isEmpty)

        state.restoreBuiltInShortcut(id: "espresso")
        state.togglePinnedShortcut(id: "espresso")
        let shortcuts = ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses)
        #expect(shortcuts.count == 1)
        let label = shortcuts[0].accessibilityLabel
        #expect(label.contains("Pinned"))
        #expect(label.contains("Espresso"))
        #expect(label.contains("60 mg"))
    }

    // MARK: - Persistence Back-Compat

    @Test func olderPrefsDecodeUnsetAndFavoriteDrinkIDsContinueToOrderPins() throws {
        let legacyJSON = #"{"halfLife":5,"targetSleep":8,"dailyLimitMg":400,"cutoffHour":16,"notifyCutoff":false,"favoriteDrinkIDs":["energy","espresso"]}"#
        let prefs = try JSONDecoder().decode(Prefs.self, from: Data(legacyJSON.utf8))
        #expect(prefs.servingWorkflow == nil)
        #expect(ServingWorkflow.effectivePinnedIDs(prefs: prefs) == ["energy", "espresso"])
        let ordered = ServingWorkflow.shortcuts(prefs: prefs, doses: [])
        #expect(ordered.prefix(2).map(\.id) == ["energy", "espresso"])
        #expect(ordered.prefix(2).allSatisfy { $0.isPinned })

        // Unset servingWorkflow is omitted on encode.
        let defaultEncoded = String(decoding: try JSONEncoder().encode(AppState()), as: UTF8.self)
        #expect(!defaultEncoded.contains("servingWorkflow"))
    }

    @Test func populatedServingWorkflowRoundTripsWithoutBreakingSchemaOrLegacyPrefs() throws {
        var state = AppState()
        let preset = try ServingCalculator.buildManual(
            id: "serving:half-can",
            name: "Half Can",
            drinkSource: "Celsius",
            portion: 0.5,
            unitKind: .can,
            customUnit: nil,
            mgText: "100"
        ).get()
        #expect(state.upsertServingPreset(preset, db: db) == .valid)
        state.togglePinnedShortcut(id: preset.id)
        state.removeRecentShortcut(key: "recent:tea|47", at: now)

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(AppState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.schemaVersion == 2)
        #expect(decoded.prefs.servingWorkflow?.presets == [preset])
        #expect(decoded.prefs.servingWorkflow?.pinnedIDs == [preset.id])
        #expect(decoded.prefs.servingWorkflow?.hiddenRecents["recent:tea|47"] == now)

        // Older builds ignore unknown `servingWorkflow` key cleanly.
        struct OlderPrefs: Decodable {
            let halfLife: Double
            let targetSleep: Double
            let dailyLimitMg: Double
            let cutoffHour: Double
            let notifyCutoff: Bool
        }
        struct OlderState: Decodable { let prefs: OlderPrefs }
        let older = try JSONDecoder().decode(OlderState.self, from: data)
        #expect(older.prefs.halfLife == Prefs.defaultHalfLife)
        #expect(older.prefs.dailyLimitMg == 400)
    }
}
