# Serving Workflow & History Filter Integration Seams

Wave 1 (`dot/caffeine-serving-workflow`) owns reusable serving presets, shortcut pin/reorder/remove-from-recents UX in the conversation's caffeine logging flow, and history-only drink filtering with post-edit state/scroll preservation.

## Shared Files Touched (Additive & Isolated)

- `AuroraCore/Sources/AuroraCore/Models.swift`
  - Added optional `Prefs.servingWorkflow: ServingWorkflowSettings?` (omitted when unset; `AppState.schemaVersion` stays `2`; `LegacyPrefsV1` / `PrefsCompatibilityTests` remain intact).
- `Aurora/App/AssistantModel.swift`
  - Added `shortcutProvenance: CaffeineShortcutProvenance?` alongside `typedEntry` so shortcut selections display their provenance line until edited, without touching `AppModel.swift` or scenario/timeline state.
- `Aurora/Screens/Assistant/AssistantCardView.swift`
  - Replaced inline `drinkChips` with `CaffeineServingBar(draft: draft)` inside `caffeineEditor`.
  - Added a history-only drink filter `Picker` and saved-history scope caption inside `history` while preserving query/filter state across edits.
- `Aurora/Screens/PhotoLog/DrinkPhotoSheet.swift`
  - Clarified the existing catalog search prompt and notice using `CaffeineSearchScope.caffeineCatalog`.

## Seams for Parallel Tracks

### 1. Scenario Planner (`dot/caffeine-scenario-planner`)
- **No overlap in `CutoffScenario*` or `CutoffScenarioCardView`.**
- **Available seam**: `ServingWorkflow.shortcuts(prefs: state.prefs, doses: state.doses, db: CaffeineDatabase.bundled)` returns pinned/saved `ServingPreset` and recent `CaffeineShortcut` items (`title`, `drinkSource`, `mg`, `sizeSummary`, `provenance`).
- The scenario planner can offer those shortcuts as hypothetical drink inputs via `ServingWorkflow` without duplicating `ServingCalculator` or `CaffeineDatabase` volume/portion rules.
- `ServingCalculator.mg(for:amount:unit:in:)` and `ServingCalculator.supportsConcentration(_:)` are pure deterministic Core helpers safe for hypothetical previews.

### 2. Caffeine Timeline & Curve Editing (`dot/caffeine-timeline`)
- **No overlap in `EnergyTimelineChart`, `EnergyProjection*`, or `Dose` schema.**
- `Dose` remains unchanged; `ServingPreset` snapshots are copied into `CustomDoseDraft` only when tapped and saved only when the user explicitly confirms `Save`.
- Editing, renaming, or deleting a `ServingPreset` or hiding a recent shortcut never mutates `AppState.doses`, so timeline and decay calculations remain strictly tied to historical `Dose` records.
- `CaffeineHistoryFilter` is scoped to `CaffeineHistoryView` and the conversation history card; timeline window/curve filtering can stay completely independent.

### 3. Global Navigation (`Router.swift`, `AssistantView.swift`)
- Untouched. All serving management and editing sheets are presented modally from `CaffeineServingBar` inside the existing `caffeineDraft` card.
