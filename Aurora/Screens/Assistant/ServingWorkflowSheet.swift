import AuroraCore
import SwiftUI

/// Manage personal serving presets, pinned shortcut order, built-in presets,
/// and recent drink shortcuts. Every action affects shortcuts only and never
/// modifies or deletes saved caffeine history.
struct ServingWorkflowSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum EditorTarget: Identifiable {
        case new
        case fromRecent(source: String, mg: Int)
        case edit(ServingPreset)

        var id: String {
            switch self {
            case .new: "new"
            case .fromRecent(let source, let mg): "recent:\(source):\(mg)"
            case .edit(let preset): preset.id
            }
        }
    }

    @State private var editorTarget: EditorTarget?
    @State private var presetPendingDelete: ServingPreset?

    var body: some View {
        let allShortcuts = app.caffeineShortcuts()
        let pinnedShortcuts = allShortcuts.filter(\.isPinned)
        let visiblePinnedIDs = pinnedShortcuts.map(\.id)
        let savedPresets = app.state.prefs.servingWorkflow?.presets ?? []
        let recentShortcuts = ServingWorkflow.recentShortcuts(prefs: app.state.prefs, doses: app.state.doses)
        let hiddenBuiltIns = ServingWorkflow.hiddenBuiltInPresets(prefs: app.state.prefs)
        let hiddenRecents = ServingWorkflow.hiddenRecentCount(prefs: app.state.prefs)
        let pinnedSet = Set(visiblePinnedIDs)

        NavigationStack {
            List {
                pinnedSection(pinnedShortcuts, visiblePinnedIDs: visiblePinnedIDs)
                savedServingsSection(savedPresets, pinnedSet: pinnedSet)
                builtInsSection(hiddenBuiltIns: hiddenBuiltIns, pinnedSet: pinnedSet)
                recentsSection(recentShortcuts, hiddenCount: hiddenRecents, pinnedSet: pinnedSet)
            }
            .auroraGroupedList()
            .navigationTitle("Servings & Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("servings-done")
                }
            }
            .sheet(item: $editorTarget) { target in
                switch target {
                case .new:
                    ServingPresetEditorSheet()
                case .fromRecent(let source, let mg):
                    ServingPresetEditorSheet(initialSource: source, initialMg: String(mg))
                case .edit(let preset):
                    ServingPresetEditorSheet(editing: preset)
                }
            }
            .alert("Delete Serving Shortcut?", isPresented: Binding(
                get: { presetPendingDelete != nil },
                set: { shown in if !shown { presetPendingDelete = nil } }
            )) {
                Button("Delete Shortcut", role: .destructive) {
                    if let preset = presetPendingDelete {
                        app.deleteServingPreset(id: preset.id)
                    }
                    presetPendingDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    presetPendingDelete = nil
                }
            } message: {
                Text("Your recorded caffeine history will not be changed.")
            }
        }
        .pageSizedSheet()
    }

    // MARK: Sections

    @ViewBuilder
    private func pinnedSection(_ pinned: [CaffeineShortcut], visiblePinnedIDs: [String]) -> some View {
        Section {
            if pinned.isEmpty {
                Text("Pin any saved serving, built-in shortcut, or recent drink to keep it first.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            } else {
                ForEach(Array(pinned.enumerated()), id: \.element.id) { index, shortcut in
                    pinnedRow(index: index, total: pinned.count, shortcut: shortcut, visiblePinnedIDs: visiblePinnedIDs)
                }
                .onMove { offsets, destination in
                    app.reorderPinnedShortcuts(fromOffsets: offsets, toOffset: destination, visiblePinnedIDs: visiblePinnedIDs)
                }
            }
        } header: {
            Text("Pinned Order")
        } footer: {
            if !pinned.isEmpty {
                Text("Pinned shortcuts appear first when logging caffeine.")
            }
        }
        .auroraRows()
    }

    private func pinnedRow(
        index: Int,
        total: Int,
        shortcut: CaffeineShortcut,
        visiblePinnedIDs: [String]
    ) -> some View {
        let subtitle = shortcut.subtitle.map { " · \($0)" } ?? ""
        let detail = "\(shortcut.mg) mg\(subtitle)"
        let summary = VStack(alignment: .leading, spacing: 2) {
            Text(shortcut.title)
                .font(.headline)
                .foregroundStyle(Palette.textPrimary)
            Text(detail)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
        }
        let controls = HStack(spacing: Metrics.xs) {
            Button {
                app.movePinnedShortcut(id: shortcut.id, direction: .up, visiblePinnedIDs: visiblePinnedIDs)
            } label: {
                Image(systemName: "arrow.up")
                    .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .accessibilityLabel("Move \(shortcut.title) up")
            .accessibilityIdentifier("serving-move-up-\(shortcut.id)")

            Button {
                app.movePinnedShortcut(id: shortcut.id, direction: .down, visiblePinnedIDs: visiblePinnedIDs)
            } label: {
                Image(systemName: "arrow.down")
                    .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(.borderless)
            .disabled(index == total - 1)
            .accessibilityLabel("Move \(shortcut.title) down")
            .accessibilityIdentifier("serving-move-down-\(shortcut.id)")

            Button {
                app.togglePinnedShortcut(id: shortcut.id)
            } label: {
                Image(systemName: "pin.slash")
                    .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Palette.tint)
            .accessibilityLabel("Unpin \(shortcut.title)")
            .accessibilityIdentifier("serving-unpin-\(shortcut.id)")
        }

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    summary
                    controls
                }
            } else {
                HStack(spacing: Metrics.xs) {
                    summary
                    Spacer(minLength: 0)
                    controls
                }
            }
        }
    }

    private func savedServingsSection(_ presets: [ServingPreset], pinnedSet: Set<String>) -> some View {
        Section {
            Button {
                editorTarget = .new
            } label: {
                Label("New Serving", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.tint)
                    .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
            }
            .accessibilityIdentifier("servings-new-button")

            if presets.isEmpty {
                Text("No saved servings yet. Save one from a catalog drink or a custom unit like half a can.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            } else {
                ForEach(Array(presets.enumerated()), id: \.element.id) { index, preset in
                    savedPresetRow(index: index, total: presets.count, preset: preset, isPinned: pinnedSet.contains(preset.id))
                }
            }
        } header: {
            Text("Saved Servings")
        } footer: {
            Text("Editing or deleting a serving changes future shortcuts only. Past caffeine records stay unchanged.")
        }
        .auroraRows()
    }

    private func savedPresetRow(
        index: Int,
        total: Int,
        preset: ServingPreset,
        isPinned: Bool
    ) -> some View {
        let details = VStack(alignment: .leading, spacing: 2) {
            Text(preset.name)
                .font(.headline)
                .foregroundStyle(Palette.textPrimary)
            Text("\(preset.drinkSource) · \(preset.sizeSummary) · \(preset.mg) mg")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
            if let provenance = preset.provenance, !provenance.isEmpty {
                Text(provenance)
                    .font(.caption)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        let pin = pinButton(id: preset.id, title: preset.name, isPinned: isPinned)
        let editButton = Button("Edit") { editorTarget = .edit(preset) }
            .buttonStyle(.borderless)
            .foregroundStyle(Palette.tint)
            .frame(minHeight: Metrics.minimumTouchTarget)
            .accessibilityIdentifier("serving-edit-\(preset.id)")
        let earlierButton = Button {
            app.moveServingPreset(id: preset.id, direction: .up)
        } label: {
            Label("Earlier", systemImage: "arrow.up")
        }
        .buttonStyle(.borderless)
        .disabled(index == 0)
        .frame(minHeight: Metrics.minimumTouchTarget)
        let laterButton = Button {
            app.moveServingPreset(id: preset.id, direction: .down)
        } label: {
            Label("Later", systemImage: "arrow.down")
        }
        .buttonStyle(.borderless)
        .disabled(index == total - 1)
        .frame(minHeight: Metrics.minimumTouchTarget)
        let deleteButton = Button("Delete", role: .destructive) {
            presetPendingDelete = preset
        }
        .buttonStyle(.borderless)
        .frame(minHeight: Metrics.minimumTouchTarget)
        .accessibilityIdentifier("serving-delete-\(preset.id)")

        return VStack(alignment: .leading, spacing: Metrics.xs) {
            if typeSize.isAccessibilitySize {
                details
                pin
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    editButton
                    if total > 1 {
                        earlierButton
                        laterButton
                    }
                    deleteButton
                }
                .font(.footnote.weight(.medium))
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    details
                    Spacer(minLength: 0)
                    pin
                }

                HStack(spacing: Metrics.md) {
                    editButton
                    if total > 1 {
                        earlierButton
                        laterButton
                    }
                    Spacer(minLength: 0)
                    deleteButton
                }
                .font(.footnote.weight(.medium))
            }
        }
        .padding(.vertical, Metrics.xxs)
    }

    private func builtInsSection(hiddenBuiltIns: [CaffeinePreset], pinnedSet: Set<String>) -> some View {
        let hiddenIDs = Set(hiddenBuiltIns.map(\.id))
        return Section {
            ForEach(CaffeinePreset.all) { preset in
                builtInRow(
                    preset,
                    isHidden: hiddenIDs.contains(preset.id),
                    isPinned: pinnedSet.contains(preset.id)
                )
            }
        } header: {
            Text("Built-In Shortcuts")
        }
        .auroraRows()
    }

    private func builtInRow(_ preset: CaffeinePreset, isHidden: Bool, isPinned: Bool) -> some View {
        let serving = TypedDrinkEntry.presetServings[preset.id]?.serving
        let suffix = serving.map { " · \($0)" } ?? ""
        let detail = "\(numberText(preset.mg)) mg\(suffix)"
        let summary = VStack(alignment: .leading, spacing: 2) {
            Text(preset.label)
                .font(.headline)
                .foregroundStyle(isHidden ? Palette.textSecondary : Palette.textPrimary)
            Text(detail)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
        }
        let controls = HStack(spacing: Metrics.sm) {
            if isHidden {
                Button("Show") { app.restoreBuiltInShortcut(id: preset.id) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.tint)
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .accessibilityIdentifier("serving-restore-builtin-\(preset.id)")
            } else {
                pinButton(id: preset.id, title: preset.label, isPinned: isPinned)

                Button("Hide") { app.hideBuiltInShortcut(id: preset.id) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(minHeight: Metrics.minimumTouchTarget)
                    .accessibilityIdentifier("serving-hide-builtin-\(preset.id)")
            }
        }

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    summary
                    controls
                }
            } else {
                HStack(spacing: Metrics.sm) {
                    summary
                    Spacer(minLength: 0)
                    controls
                }
            }
        }
    }

    private func recentsSection(_ recents: [CaffeineShortcut], hiddenCount: Int, pinnedSet: Set<String>) -> some View {
        Section {
            if recents.isEmpty {
                Text("No recent drinks shown.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            } else {
                ForEach(recents) { shortcut in
                    if case .recent(let key, _) = shortcut.kind {
                        recentRow(shortcut, key: key, isPinned: pinnedSet.contains(shortcut.id))
                    }
                }
            }

            if hiddenCount > 0 {
                Button("Restore Hidden Recents (\(hiddenCount))") {
                    app.restoreHiddenRecents()
                }
                .foregroundStyle(Palette.tint)
                .frame(minHeight: Metrics.minimumTouchTarget)
                .accessibilityIdentifier("servings-restore-recents")
            }
        } header: {
            Text("Recent Drinks")
        } footer: {
            Text("Removing a recent hides the shortcut only. Your original records remain in history.")
        }
        .auroraRows()
    }

    private func recentRow(_ shortcut: CaffeineShortcut, key: String, isPinned: Bool) -> some View {
        let summary = VStack(alignment: .leading, spacing: 2) {
            Text(shortcut.title)
                .font(.headline)
                .foregroundStyle(Palette.textPrimary)
            Text("\(shortcut.mg) mg")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
        }
        let pin = pinButton(id: shortcut.id, title: shortcut.title, isPinned: isPinned)
        let saveButton = Button("Save as Serving") {
            editorTarget = .fromRecent(source: shortcut.drinkSource, mg: shortcut.mg)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Palette.tint)
        .frame(minHeight: Metrics.minimumTouchTarget)
        let removeButton = Button("Remove from Recents") {
            app.removeRecentShortcut(key: key)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Palette.destructive)
        .frame(minHeight: Metrics.minimumTouchTarget)
        .accessibilityHint("Hides this shortcut only. Your history record stays saved.")
        .accessibilityIdentifier("serving-remove-recent-\(key)")

        return VStack(alignment: .leading, spacing: Metrics.xs) {
            if typeSize.isAccessibilitySize {
                summary
                pin
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    saveButton
                    removeButton
                }
                .font(.footnote.weight(.medium))
            } else {
                HStack(spacing: Metrics.sm) {
                    summary
                    Spacer(minLength: 0)
                    pin
                }

                HStack(spacing: Metrics.md) {
                    saveButton
                    Spacer(minLength: 0)
                    removeButton
                }
                .font(.footnote.weight(.medium))
            }
        }
        .padding(.vertical, Metrics.xxs)
    }

    private func pinButton(id: String, title: String, isPinned: Bool) -> some View {
        Button {
            app.togglePinnedShortcut(id: id)
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .frame(minWidth: Metrics.minimumTouchTarget, minHeight: Metrics.minimumTouchTarget)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(isPinned ? Palette.tint : Palette.textSecondary)
        .accessibilityLabel(isPinned ? "Unpin \(title)" : "Pin \(title)")
        .accessibilityIdentifier("serving-pin-\(id)")
    }
}
