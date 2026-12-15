import AuroraCore
import SwiftUI

/// Every caffeine entry, filterable by range and recorded drink, and
/// searchable within saved history only. Editing preserves query, filters,
/// and scroll position.
struct CaffeineHistoryView: View {
    enum Range: String, CaseIterable, Identifiable {
        case week = "7d"
        case twoWeeks = "14d"
        case month = "30d"
        case all = "All"

        var id: String { rawValue }

        /// "7 days" rather than "7d" for VoiceOver.
        var spoken: String { days.map { "\($0) days" } ?? "All" }

        var days: Int? {
            switch self {
            case .week: 7
            case .twoWeeks: 14
            case .month: 30
            case .all: nil
            }
        }
    }

    private struct EditSnapshot {
        let id: String
        let previousIDs: [String]
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var range: Range = .all
    @State private var query = ""
    @State private var drinkFilter: CaffeineHistoryFilter.DrinkFilter = .all
    @State private var sheet: DoseSheet?
    @State private var editSnapshot: EditSnapshot?
    @State private var filterNotice: String?

    var body: some View {
        let filterState = CaffeineHistoryFilter.FilterState(rangeDays: range.days, query: query, drink: drinkFilter)
        let doses = CaffeineHistoryFilter.apply(filterState, to: model.state.doses, now: model.now, clock: model.clock)
        let drinkOptions = CaffeineHistoryFilter.drinkOptions(
            from: model.state.doses,
            rangeDays: range.days,
            now: model.now,
            clock: model.clock,
            activeFilter: drinkFilter
        )
        let visibleIDs = doses.map(\.id)

        ScrollViewReader { proxy in
            List {
                filterSection(drinkOptions: drinkOptions)
                if let filterNotice {
                    noticeSection(notice: filterNotice, hasActiveFilters: filterState.hasActiveFilters)
                }
                entriesSection(doses: doses, filterState: filterState, visibleIDs: visibleIDs)
            }
            .scrollContentBackground(.hidden)
            .background(Palette.screen)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: CaffeineSearchScope.savedHistory.prompt)
            .navigationTitle("Caffeine History")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $sheet) { activeSheet in
                if case .edit(let dose) = activeSheet {
                    DoseEntrySheet(mode: activeSheet, draft: CaffeineLog.editDraft(for: dose)) { result in
                        finishEdit(dose: dose, result: result, proxy: proxy)
                    }
                }
            }
        }
    }

    private func filterSection(drinkOptions: [CaffeineHistoryFilter.DrinkOption]) -> some View {
        Section {
            Picker("Range", selection: $range) {
                ForEach(Range.allCases) { Text($0.rawValue).accessibilityLabel($0.spoken).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            if drinkOptions.count > 1 || drinkFilter != .all {
                drinkFilterStrip(options: drinkOptions)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
            }
        } footer: {
            Text(CaffeineSearchScope.savedHistory.scopeNotice)
        }
    }

    private func noticeSection(notice: String, hasActiveFilters: Bool) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                StatusText(text: notice, tone: .neutral)
                if hasActiveFilters {
                    clearFiltersButton(id: "history-notice-clear-filters")
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    private func entriesSection(
        doses: [Dose],
        filterState: CaffeineHistoryFilter.FilterState,
        visibleIDs: [String]
    ) -> some View {
        Section {
            if doses.isEmpty {
                VStack(alignment: .leading, spacing: Metrics.xs) {
                    Text(filterState.emptyMessage(hasAnyDoses: !model.state.doses.isEmpty))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if filterState.hasActiveFilters {
                        clearFiltersButton(id: "history-empty-clear-filters")
                    }
                }
            } else {
                ForEach(doses) { dose in
                    DoseRow(dose: dose) {
                        openEdit(dose, visibleIDs: visibleIDs)
                    }
                    .id(dose.id)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(RecordID.isSample(dose.id) ? Palette.cardMuted : Palette.card)
                    .swipeActions {
                        if CaffeineLog.isEditable(dose) {
                            Button("Edit") {
                                openEdit(dose, visibleIDs: visibleIDs)
                            }
                            .tint(Palette.tint)
                        }
                    }
                }
            }
        } header: {
            Text("\(doses.count) \(doses.count == 1 ? "entry" : "entries")")
        }
    }

    private func clearFiltersButton(id: String) -> some View {
        Button {
            range = .all
            query = ""
            drinkFilter = .all
            filterNotice = nil
        } label: {
            Text("Clear Filters")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.tint)
                .frame(minHeight: Metrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func drinkFilterStrip(options: [CaffeineHistoryFilter.DrinkOption]) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                ForEach(options) { option in
                    drinkFilterButton(option, fullWidth: true)
                }
            }
            .padding(.vertical, Metrics.xxs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("history-drink-filter-strip")
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Metrics.xs) {
                    ForEach(options) { option in
                        drinkFilterButton(option, fullWidth: false)
                    }
                }
                .padding(.vertical, Metrics.xxs)
            }
            .accessibilityIdentifier("history-drink-filter-strip")
        }
    }

    private func drinkFilterButton(_ option: CaffeineHistoryFilter.DrinkOption, fullWidth: Bool) -> some View {
        let selected = drinkFilter == option.filter
        let label = Text("\(option.label) · \(option.count)")
            .font(.footnote.weight(.semibold).monospacedDigit())
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Metrics.sm)
            .padding(.vertical, fullWidth ? Metrics.xs : 0)
            .frame(
                maxWidth: fullWidth ? .infinity : nil,
                minHeight: Metrics.minimumTouchTarget,
                alignment: fullWidth ? .leading : .center
            )
            .foregroundStyle(selected ? Palette.primaryButtonText : Palette.textPrimary)

        return Button {
            filterNotice = nil
            drinkFilter = option.filter
        } label: {
            if fullWidth {
                let shape = RoundedRectangle(cornerRadius: Metrics.controlRadius, style: .continuous)
                label
                    .background(selected ? Palette.tint : Palette.card, in: shape)
                    .overlay(shape.strokeBorder(selected ? Palette.tint : Palette.cardBorder))
                    .contentShape(Rectangle())
            } else {
                label
                    .background(selected ? Palette.tint : Palette.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(selected ? Palette.tint : Palette.cardBorder))
            }
        }
        .buttonStyle(.auroraPress)
        .accessibilityLabel("\(option.label), \(option.count) \(option.count == 1 ? "entry" : "entries")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("history-drink-filter-\(option.id)")
    }

    private func openEdit(_ dose: Dose, visibleIDs: [String]) {
        filterNotice = nil
        editSnapshot = EditSnapshot(id: dose.id, previousIDs: visibleIDs)
        sheet = .edit(dose)
    }

    private func finishEdit(dose: Dose, result: DoseEntrySheet.Result, proxy: ScrollViewProxy) {
        let action: CaffeineHistoryFilter.EditAction
        switch result {
        case .saved(let draft):
            model.correctDose(id: dose.id, with: draft)
            action = .saved
        case .deleted:
            model.deleteDose(id: dose.id)
            action = .deleted
        case .cancelled:
            action = .cancelled
        }

        let currentFilter = CaffeineHistoryFilter.FilterState(rangeDays: range.days, query: query, drink: drinkFilter)
        let previousIDs = editSnapshot?.previousIDs ?? []
        let outcome = CaffeineHistoryFilter.afterEdit(
            editedID: dose.id,
            previousIDs: previousIDs,
            action: action,
            state: currentFilter,
            doses: model.state.doses,
            now: model.now,
            clock: model.clock
        )
        editSnapshot = nil
        filterNotice = outcome.notice

        if let anchor = outcome.scrollAnchorID {
            Task { @MainActor in
                await Task.yield()
                if reduceMotion {
                    proxy.scrollTo(anchor, anchor: .center)
                } else {
                    withAnimation(Motion.content(reduceMotion: false)) {
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                }
            }
        }
    }
}
