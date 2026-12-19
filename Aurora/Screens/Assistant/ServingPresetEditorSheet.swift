import AuroraCore
import SwiftUI

/// Create or edit a personal serving shortcut, backed either by Aurora's
/// local sourced caffeine catalog (listed serving or concentration when
/// supported) or by a personal unit and explicit mg from the label.
struct ServingPresetEditorSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case catalog = "Caffeine Catalog"
        case manual = "Custom Serving"

        var id: String { rawValue }
    }

    enum CatalogSizingMode: String, CaseIterable, Identifiable {
        case volume = "By Volume"
        case serving = "By Serving"

        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private let editingPreset: ServingPreset?
    private let db = CaffeineDatabase.bundled

    @State private var mode: Mode
    @State private var name: String
    @State private var drinkSource: String

    // Manual state
    @State private var unitKind: ServingUnitKind
    @State private var customUnit: String
    @State private var manualPortion: Double
    @State private var manualMgText: String

    // Catalog state
    @State private var catalogQuery = ""
    @State private var selectedEntry: CaffeineDatabase.Entry?
    @State private var catalogSizingMode: CatalogSizingMode
    @State private var selectedServingIndex: Int
    @State private var catalogPortion: Double
    @State private var volumeAmountText: String
    @State private var volumeUnit: ServingVolumeUnit

    @State private var errorMessage: String?

    init(editing preset: ServingPreset? = nil, initialSource: String = "", initialMg: String = "") {
        self.editingPreset = preset
        let db = CaffeineDatabase.bundled
        let trimmedSource = initialSource.trimmingCharacters(in: .whitespacesAndNewlines)

        var initialMode: Mode = trimmedSource.isEmpty && db != nil ? .catalog : .manual
        var initialName = trimmedSource
        var initialDrinkSource = trimmedSource
        var initialUnitKind: ServingUnitKind = .cup
        var initialCustomUnit = ""
        var initialManualPortion: Double = 1
        var initialManualMgText = initialMg
        var initialSelectedEntry: CaffeineDatabase.Entry?
        var initialCatalogSizingMode: CatalogSizingMode = .volume
        var initialServingIndex = 0
        var initialCatalogPortion: Double = 1
        var initialVolumeAmountText = "8"
        var initialVolumeUnit: ServingVolumeUnit = .flOz

        if let preset {
            initialName = preset.name
            initialDrinkSource = preset.drinkSource
            switch preset.sizing {
            case .manual(let portion, let unit, let custom, let mg):
                initialMode = .manual
                initialUnitKind = unit
                initialCustomUnit = custom ?? ""
                initialManualPortion = portion
                initialManualMgText = String(mg)
                initialCatalogSizingMode = .serving
            case .catalogServing(let entryID, let servingLabel, _, let portion):
                let entry = db?.entry(id: entryID)
                initialMode = entry != nil ? .catalog : .manual
                initialManualMgText = String(preset.mg)
                initialSelectedEntry = entry
                initialCatalogSizingMode = .serving
                initialServingIndex = entry?.servings.firstIndex { $0.label == servingLabel } ?? 0
                initialCatalogPortion = portion
            case .catalogVolume(let entryID, let amount, let unit):
                let entry = db?.entry(id: entryID)
                initialMode = entry != nil ? .catalog : .manual
                initialManualMgText = String(preset.mg)
                initialSelectedEntry = entry
                initialCatalogSizingMode = .volume
                initialVolumeAmountText = ServingPreset.formatFactor(amount)
                initialVolumeUnit = unit
            }
        }

        _mode = State(initialValue: initialMode)
        _name = State(initialValue: initialName)
        _drinkSource = State(initialValue: initialDrinkSource)
        _unitKind = State(initialValue: initialUnitKind)
        _customUnit = State(initialValue: initialCustomUnit)
        _manualPortion = State(initialValue: initialManualPortion)
        _manualMgText = State(initialValue: initialManualMgText)
        _selectedEntry = State(initialValue: initialSelectedEntry)
        _catalogSizingMode = State(initialValue: initialCatalogSizingMode)
        _selectedServingIndex = State(initialValue: initialServingIndex)
        _catalogPortion = State(initialValue: initialCatalogPortion)
        _volumeAmountText = State(initialValue: initialVolumeAmountText)
        _volumeUnit = State(initialValue: initialVolumeUnit)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if typeSize.isAccessibilitySize {
                        Picker("Source", selection: $mode) {
                            ForEach(Mode.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(db == nil && mode == .manual)
                    } else {
                        Picker("Source", selection: $mode) {
                            ForEach(Mode.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(db == nil && mode == .manual)
                    }
                }
                .auroraRows()

                if mode == .catalog {
                    catalogSearchSection
                    if let entry = selectedEntry, let db {
                        catalogCalculationSection(entry: entry, db: db)
                    }
                } else {
                    manualSection
                }

                identitySection

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: StatusTone.error.symbol)
                            .foregroundStyle(StatusTone.error.foreground)
                            .accessibilityIdentifier("serving-editor-error")
                    }
                }

                if editingPreset != nil {
                    Section {
                        Text("Changes apply to future shortcuts only. Past caffeine records are not modified.")
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            .auroraGroupedList()
            .navigationTitle(editingPreset == nil ? "New Serving" : "Edit Serving")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("serving-editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .accessibilityIdentifier("serving-editor-save")
                }
            }
        }
        .pageSizedSheet()
    }

    // MARK: Catalog Sections

    @ViewBuilder
    private var catalogSearchSection: some View {
        Section {
            if let db {
                TextField(CaffeineSearchScope.caffeineCatalog.prompt, text: $catalogQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("serving-catalog-search")

                Text(CaffeineSearchScope.caffeineCatalog.scopeNotice)
                    .font(.caption)
                    .foregroundStyle(Palette.textSecondary)

                switch CaffeineCatalogSearch.search(catalogQuery, in: db) {
                case .emptyQuery:
                    if let selectedEntry {
                        selectedCatalogSummary(selectedEntry, db: db)
                    } else {
                        Text("Search USDA generic drinks or listed brands to start from a sourced amount.")
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                    }
                case .unrecordedBrand(let brand, let message):
                    VStack(alignment: .leading, spacing: Metrics.xs) {
                        Text("\(brand): \(message)")
                            .font(.footnote)
                            .foregroundStyle(Palette.textSecondary)
                        Button("Enter \(brand) Manually") {
                            drinkSource = brand
                            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = brand }
                            mode = .manual
                            errorMessage = nil
                        }
                        .foregroundStyle(Palette.tint)
                        .frame(minHeight: Metrics.minimumTouchTarget)
                    }
                case .noMatches(let query):
                    Text("No catalog entries match “\(query)”.")
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                case .matches(let results):
                    ForEach(results) { candidate in
                        catalogMatchRow(entry: candidate.entry, db: db)
                    }
                }
            } else {
                Text("Aurora’s offline caffeine catalog is unavailable. Use Custom Serving to enter the amount from your label.")
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
        } header: {
            Text(CaffeineSearchScope.caffeineCatalog.title)
        }
        .auroraRows()
    }

    private func catalogProvenance(_ entry: CaffeineDatabase.Entry, db: CaffeineDatabase) -> String {
        let sourceName = db.source(for: entry)?.shortName ?? entry.source
        return "\(sourceName) · \(entry.reference)"
    }

    private func catalogMatchRow(entry: CaffeineDatabase.Entry, db: CaffeineDatabase) -> some View {
        let isSelected = selectedEntry?.id == entry.id
        return Button {
            selectCatalogEntry(entry)
        } label: {
            HStack(spacing: Metrics.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.displayName)
                        .foregroundStyle(Palette.textPrimary)
                        .multilineTextAlignment(.leading)
                    Text(catalogProvenance(entry, db: db))
                        .font(.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Palette.tint)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: Metrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("serving-catalog-match-\(entry.id)")
    }

    private func selectedCatalogSummary(_ entry: CaffeineDatabase.Entry, db: CaffeineDatabase) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.displayName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.textPrimary)
            Text(catalogProvenance(entry, db: db))
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.vertical, Metrics.xxs)
    }

    @ViewBuilder
    private func catalogCalculationSection(entry: CaffeineDatabase.Entry, db: CaffeineDatabase) -> some View {
        let supportsVolume = ServingCalculator.supportsConcentration(entry)
        Section {
            if supportsVolume {
                if typeSize.isAccessibilitySize {
                    Picker("Sizing", selection: $catalogSizingMode) {
                        ForEach(CatalogSizingMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                } else {
                    Picker("Sizing", selection: $catalogSizingMode) {
                        ForEach(CatalogSizingMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            } else {
                Text(ServingCalculator.fixedServingsOnlyMessage)
                    .font(.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }

            if supportsVolume && catalogSizingMode == .volume {
                volumeInputs(entry: entry, db: db)
            } else {
                listedServingInputs(entry: entry)
            }
        } header: {
            Text("Amount from Catalog")
        }
        .auroraRows()
    }

    @ViewBuilder
    private func volumeInputs(entry: CaffeineDatabase.Entry, db: CaffeineDatabase) -> some View {
        if let summary = ServingCalculator.concentrationSummary(for: entry) {
            LabeledContent("Concentration", value: summary)
                .font(.footnote)
        }
        let volumeField = TextField("Volume", text: $volumeAmountText)
            .keyboardType(.decimalPad)
            .font(Typography.evidence.monospacedDigit())
            .accessibilityLabel("Volume amount")
            .accessibilityIdentifier("serving-volume-amount")
        let unitPicker = Picker("Unit", selection: $volumeUnit) {
            ForEach(ServingVolumeUnit.allCases) { unit in
                Text(unit.label).tag(unit)
            }
        }
        .labelsHidden()
        .accessibilityLabel("Volume unit")
        .accessibilityIdentifier("serving-volume-unit")

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Metrics.xs) {
                volumeField
                unitPicker
            }
        } else {
            HStack(spacing: Metrics.sm) {
                volumeField
                unitPicker
            }
        }

        if let parsedAmount = parseDecimal(volumeAmountText),
           let mg = ServingCalculator.mg(for: entry, amount: parsedAmount, unit: volumeUnit, in: db) {
            LabeledContent("Calculated Caffeine", value: "\(mg) mg")
                .font(Typography.evidence.monospacedDigit())
                .accessibilityIdentifier("serving-calculated-mg")
        } else {
            Text("Enter a volume between 10 mL and 2000 mL within 1–1999 mg.")
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
        }
    }

    @ViewBuilder
    private func listedServingInputs(entry: CaffeineDatabase.Entry) -> some View {
        if entry.servings.isEmpty {
            Text("This entry lists no servings. Switch to Custom Serving to enter the label amount.")
                .font(.footnote)
                .foregroundStyle(Palette.textSecondary)
        } else {
            if typeSize.isAccessibilitySize && entry.servings.count == 1, let serving = entry.servings.first {
                VStack(alignment: .leading, spacing: Metrics.xxs) {
                    Text("Listed Serving")
                        .font(Typography.label)
                        .foregroundStyle(Palette.textSecondary)
                    Text("\(DrinkPhotoConfirmation.titleCase(serving.label)) (\(serving.mg) mg)")
                        .font(Typography.evidence.monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            } else if typeSize.isAccessibilitySize {
                Picker("Listed Serving", selection: $selectedServingIndex) {
                    ForEach(Array(entry.servings.enumerated()), id: \.offset) { index, serving in
                        Text("\(DrinkPhotoConfirmation.titleCase(serving.label)) (\(serving.mg) mg)")
                            .tag(index)
                    }
                }
                .pickerStyle(.navigationLink)
            } else {
                Picker("Listed Serving", selection: $selectedServingIndex) {
                    ForEach(Array(entry.servings.enumerated()), id: \.offset) { index, serving in
                        Text("\(DrinkPhotoConfirmation.titleCase(serving.label)) (\(serving.mg) mg)")
                            .tag(index)
                    }
                }
            }

            portionPicker(selection: $catalogPortion, id: "serving-catalog-portion")

            if entry.servings.indices.contains(selectedServingIndex),
               let mg = ServingCalculator.mg(for: entry.servings[selectedServingIndex], portion: catalogPortion) {
                LabeledContent("Calculated Caffeine", value: "\(mg) mg")
                    .font(Typography.evidence.monospacedDigit())
                    .accessibilityIdentifier("serving-calculated-mg")
            }
        }
    }

    // MARK: Manual Section

    private var manualSection: some View {
        Section {
            Picker("Unit", selection: $unitKind) {
                ForEach(ServingUnitKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .accessibilityIdentifier("serving-unit-picker")

            if unitKind == .custom {
                TextField("Custom unit (e.g. scoop, pod)", text: $customUnit)
                    .accessibilityIdentifier("serving-custom-unit")
            }

            portionPicker(selection: $manualPortion, id: "serving-manual-portion")

            HStack {
                TextField("Caffeine amount", text: $manualMgText)
                    .keyboardType(.numberPad)
                    .font(Typography.evidence.monospacedDigit())
                    .accessibilityLabel("Caffeine amount, milligrams")
                    .accessibilityIdentifier("serving-manual-mg")
                Text("mg")
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityHidden(true)
            }
        } header: {
            Text("Personal Serving")
        } footer: {
            Text("Enter the caffeine amount from the label or menu.")
        }
        .auroraRows()
    }

    // MARK: Identity Section

    private var identitySection: some View {
        Section {
            TextField("Shortcut name (e.g. Half Celsius)", text: $name)
                .accessibilityIdentifier("serving-name-field")
            TextField("Drink label (e.g. Celsius)", text: $drinkSource)
                .accessibilityIdentifier("serving-source-field")
        } header: {
            Text("Shortcut Label")
        }
        .auroraRows()
    }

    private func portionPicker(selection: Binding<Double>, id: String) -> some View {
        Picker("Portion", selection: selection) {
            ForEach(ServingCalculator.commonPortions, id: \.self) { value in
                Text("\(ServingPreset.formatFactor(value))×").tag(value)
            }
        }
        .accessibilityIdentifier(id)
    }

    // MARK: Actions

    private func selectCatalogEntry(_ entry: CaffeineDatabase.Entry) {
        selectedEntry = entry
        selectedServingIndex = 0
        catalogSizingMode = ServingCalculator.supportsConcentration(entry) ? .volume : .serving
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = entry.displayName
        }
        if drinkSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drinkSource = entry.displayName
        }
        catalogQuery = ""
        errorMessage = nil
    }

    private func parseDecimal(_ text: String) -> Double? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty else { return nil }
        return Double(normalized)
    }

    private func save() {
        app.tick()
        let presetID = editingPreset?.id ?? ServingPreset.newID(now: app.now)
        let result: Result<ServingPreset, ServingValidationError>

        switch mode {
        case .manual:
            result = ServingCalculator.buildManual(
                id: presetID,
                name: name,
                drinkSource: drinkSource,
                portion: manualPortion,
                unitKind: unitKind,
                customUnit: customUnit,
                mgText: manualMgText
            )
        case .catalog:
            guard let db else {
                errorMessage = "Aurora’s caffeine catalog is unavailable."
                return
            }
            guard let entry = selectedEntry else {
                errorMessage = "Select a drink from the caffeine catalog or switch to Custom Serving."
                return
            }
            let effectiveMode: CatalogSizingMode = ServingCalculator.supportsConcentration(entry) ? catalogSizingMode : .serving
            switch effectiveMode {
            case .volume:
                guard let amount = parseDecimal(volumeAmountText) else {
                    errorMessage = "Enter a valid volume."
                    return
                }
                result = ServingCalculator.buildCatalogVolume(
                    id: presetID,
                    name: name,
                    drinkSource: drinkSource,
                    entry: entry,
                    amount: amount,
                    unit: volumeUnit,
                    db: db
                )
            case .serving:
                result = ServingCalculator.buildCatalogServing(
                    id: presetID,
                    name: name,
                    drinkSource: drinkSource,
                    entry: entry,
                    servingIndex: selectedServingIndex,
                    portion: catalogPortion,
                    db: db
                )
            }
        }

        switch result {
        case .success(let preset):
            let validation = app.saveServingPreset(preset, db: db)
            if let validationError = validation.message {
                errorMessage = validationError
                return
            }
            if let failure = app.mutationFailure {
                errorMessage = failure
                return
            }
            dismiss()
        case .failure(let error):
            errorMessage = error.message
        }
    }
}
