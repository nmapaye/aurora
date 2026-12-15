import AuroraCore
import Foundation

extension AppModel {
    func caffeineShortcuts(db: CaffeineDatabase? = CaffeineDatabase.bundled) -> [CaffeineShortcut] {
        ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses, db: db)
    }

    @discardableResult
    func saveServingPreset(_ preset: ServingPreset, db: CaffeineDatabase? = CaffeineDatabase.bundled) -> DraftValidation {
        let validation = ServingCalculator.validate(preset, db: db)
        guard validation == .valid else { return validation }
        setPrefs { _ = $0.upsertServingPreset(preset, db: db) }
        return .valid
    }

    func deleteServingPreset(id: String) {
        setPrefs { $0.deleteServingPreset(id: id) }
    }

    func moveServingPreset(id: String, direction: ReorderDirection) {
        setPrefs { $0.moveServingPreset(id: id, direction: direction) }
    }

    func togglePinnedShortcut(id: String) {
        setPrefs { $0.togglePinnedShortcut(id: id) }
    }

    func movePinnedShortcut(id: String, direction: ReorderDirection, visiblePinnedIDs: [String]) {
        setPrefs { $0.movePinnedShortcut(id: id, direction: direction, visiblePinnedIDs: visiblePinnedIDs) }
    }

    func reorderPinnedShortcuts(fromOffsets: IndexSet, toOffset: Int, visiblePinnedIDs: [String]) {
        setPrefs { $0.reorderPinnedShortcuts(fromOffsets: fromOffsets, toOffset: toOffset, visiblePinnedIDs: visiblePinnedIDs) }
    }

    func removeRecentShortcut(key: String) {
        tick()
        setPrefs { $0.removeRecentShortcut(key: key, at: now) }
    }

    func restoreHiddenRecents() {
        setPrefs { $0.restoreHiddenRecents() }
    }

    func hideBuiltInShortcut(id: String) {
        setPrefs { $0.hideBuiltInShortcut(id: id) }
    }

    func restoreBuiltInShortcut(id: String) {
        setPrefs { $0.restoreBuiltInShortcut(id: id) }
    }
}
