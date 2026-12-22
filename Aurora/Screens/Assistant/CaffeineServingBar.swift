import AuroraCore
import SwiftUI

/// Shortcut chips for the conversation's caffeine review card: pinned items
/// first, saved servings, built-ins, and recents. Tapping a chip fills the
/// open draft for review and never saves automatically.
struct CaffeineServingBar: View {
    let draft: CustomDoseDraft
    @Environment(AppModel.self) private var app
    @Environment(AssistantModel.self) private var assistant
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showManager = false
    @State private var editorDraft: ServingEditorTarget?

    private enum ServingEditorTarget: Identifiable {
        case newFromDraft(source: String, mg: String)
        case edit(ServingPreset)

        var id: String {
            switch self {
            case .newFromDraft: "new-from-draft"
            case .edit(let preset): preset.id
            }
        }
    }

    var body: some View {
        let shortcuts = app.caffeineShortcuts()
        VStack(alignment: .leading, spacing: Metrics.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Metrics.sm) {
                    shortcutsTitle
                    Spacer(minLength: 0)
                    manageServingsButton
                }
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    shortcutsTitle
                    manageServingsButton
                }
            }

            Text("Choose a serving for an estimate, or enter the mg on the label.")
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if shortcuts.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Metrics.sm) {
                        emptyShortcutsText
                        Spacer(minLength: 0)
                        manageShortcutsButton
                    }
                    VStack(alignment: .leading, spacing: Metrics.xs) {
                        emptyShortcutsText
                        manageShortcutsButton
                    }
                }
                .padding(.vertical, Metrics.xxs)
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    ForEach(shortcuts) { shortcut in
                        shortcutChip(shortcut)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("assistant-serving-shortcuts")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Metrics.xs) {
                        ForEach(shortcuts) { shortcut in
                            shortcutChip(shortcut)
                        }
                    }
                }
                .accessibilityIdentifier("assistant-serving-shortcuts")
            }

            if canSaveDraftAsServing {
                Button {
                    editorDraft = .newFromDraft(
                        source: draft.source.trimmingCharacters(in: .whitespacesAndNewlines),
                        mg: draft.mg.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                } label: {
                    Label("Save as Serving", systemImage: "bookmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Palette.tint)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.auroraPress)
                .accessibilityHint("Saves this drink and amount as a reusable shortcut without logging a record.")
                .accessibilityIdentifier("assistant-save-serving")
            }
        }
        .sheet(isPresented: $showManager) {
            ServingWorkflowSheet()
        }
        .sheet(item: $editorDraft) { target in
            switch target {
            case .newFromDraft(let source, let mg):
                ServingPresetEditorSheet(initialSource: source, initialMg: mg)
            case .edit(let preset):
                ServingPresetEditorSheet(editing: preset)
            }
        }
    }

    private var shortcutsTitle: some View {
        Text("Shortcuts")
            .font(Typography.label)
            .foregroundStyle(Palette.textSecondary)
    }

    private var manageServingsButton: some View {
        Button {
            showManager = true
        } label: {
            Label("Servings", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.tint)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.auroraPress)
        .accessibilityHint("Pin, reorder, or create personal serving shortcuts.")
        .accessibilityIdentifier("assistant-manage-servings")
    }

    private var emptyShortcutsText: some View {
        Text("No shortcuts shown.")
            .font(.footnote)
            .foregroundStyle(Palette.textSecondary)
    }

    private var manageShortcutsButton: some View {
        Button {
            showManager = true
        } label: {
            Text("Manage Shortcuts")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.tint)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    private var canSaveDraftAsServing: Bool {
        let trimmedSource = draft.source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty,
              let mgValue = Double(draft.mg.trimmingCharacters(in: .whitespacesAndNewlines)),
              CaffeineLog.isValidAmount(mgValue) else {
            return false
        }
        return true
    }

    private func shortcutChip(_ shortcut: CaffeineShortcut) -> some View {
        let chosen = draft.source == shortcut.drinkSource && draft.mg == String(shortcut.mg)
        return Button {
            Haptics.selection()
            assistant.applyShortcut(shortcut)
        } label: {
            shortcutChipLabel(shortcut, chosen: chosen)
        }
        .buttonStyle(.auroraPress)
        .accessibilityLabel(shortcut.accessibilityLabel)
        .accessibilityHint("Fills the drink and amount for review.")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("assistant-drink-\(shortcut.id)")
        .accessibilityAction(named: shortcut.isPinned ? "Unpin" : "Pin") {
            app.togglePinnedShortcut(id: shortcut.id)
        }
        .accessibilityAction(named: shortcutActionName(for: shortcut)) {
            performSecondaryAction(for: shortcut)
        }
        .contextMenu {
            shortcutContextMenu(shortcut)
        }
    }

    @ViewBuilder
    private func shortcutChipLabel(_ shortcut: CaffeineShortcut, chosen: Bool) -> some View {
        if typeSize.isAccessibilitySize {
            let detail = shortcut.subtitle.map { "\(shortcut.mg) mg · \($0)" } ?? "\(shortcut.mg) mg"
            HStack(alignment: .firstTextBaseline, spacing: Metrics.xs) {
                if shortcut.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(shortcut.title)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(detail)
                        .font(.caption.monospacedDigit())
                        .opacity(0.85)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Metrics.sm)
            .padding(.vertical, Metrics.xs)
            .frame(maxWidth: .infinity, minHeight: Metrics.minimumTouchTarget, alignment: .leading)
            .foregroundStyle(chosen ? Palette.primaryButtonText : Palette.textPrimary)
            .background(
                chosen ? Palette.tint : Palette.cardMuted,
                in: RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        } else {
            HStack(spacing: Metrics.xs) {
                if shortcut.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                Image(systemName: shortcut.symbol)
                    .font(.subheadline)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(shortcut.title) · \(shortcut.mg) mg")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    if let subtitle = shortcut.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .opacity(0.85)
                    }
                }
            }
            .padding(.horizontal, Metrics.sm)
            .padding(.vertical, Metrics.xxs)
            .frame(minHeight: Metrics.minimumTouchTarget)
            .foregroundStyle(chosen ? Palette.primaryButtonText : Palette.textPrimary)
            .background(chosen ? Palette.tint : Palette.cardMuted, in: Capsule())
        }
    }

    @ViewBuilder
    private func shortcutContextMenu(_ shortcut: CaffeineShortcut) -> some View {
        Button {
            app.togglePinnedShortcut(id: shortcut.id)
        } label: {
            Label(shortcut.isPinned ? "Unpin Shortcut" : "Pin Shortcut",
                  systemImage: shortcut.isPinned ? "pin.slash" : "pin")
        }

        switch shortcut.kind {
        case .servingPreset(let preset):
            Button {
                editorDraft = .edit(preset)
            } label: {
                Label("Edit Serving", systemImage: "pencil")
            }
        case .recent(let key, _):
            Button(role: .destructive) {
                app.removeRecentShortcut(key: key)
            } label: {
                Label("Remove from Recents", systemImage: "minus.circle")
            }
        case .builtIn(let preset):
            Button {
                app.hideBuiltInShortcut(id: preset.id)
            } label: {
                Label("Hide Shortcut", systemImage: "eye.slash")
            }
        }

        Divider()

        Button {
            showManager = true
        } label: {
            Label("Manage Servings & Shortcuts", systemImage: "slider.horizontal.3")
        }
    }

    private func shortcutActionName(for shortcut: CaffeineShortcut) -> String {
        switch shortcut.kind {
        case .recent: "Remove from recents"
        case .servingPreset: "Edit serving"
        case .builtIn: "Hide shortcut"
        }
    }

    private func performSecondaryAction(for shortcut: CaffeineShortcut) {
        switch shortcut.kind {
        case .recent(let key, _):
            app.removeRecentShortcut(key: key)
        case .servingPreset(let preset):
            editorDraft = .edit(preset)
        case .builtIn(let preset):
            app.hideBuiltInShortcut(id: preset.id)
        }
    }
}
