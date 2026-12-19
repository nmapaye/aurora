import AuroraCore
import Foundation

struct CaffeineShortcutProvenance: Equatable {
    let source: String
    let mg: String
    let line: String
}

extension AssistantModel {
    /// Fills the open caffeine review card from a shortcut without auto-logging
    /// or altering any saved dose records.
    func applyShortcut(_ shortcut: CaffeineShortcut) {
        guard pendingDraft != nil, !reviewingLocalDrink else { return }
        let mgText = String(shortcut.mg)
        updateDrink {
            $0.source = shortcut.drinkSource
            $0.mg = mgText
        }
        typedEntry = nil
        shortcutProvenance = CaffeineShortcutProvenance(
            source: shortcut.drinkSource,
            mg: mgText,
            line: shortcut.provenance
        )
    }
}
