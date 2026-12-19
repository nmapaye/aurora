import Foundation

/// Direction for accessible single-step reordering of shortcuts or presets.
public enum ReorderDirection: String, Equatable, Sendable {
    case up
    case down
}

/// Volume units supported when calculating caffeine from a sourced catalog
/// entry's concentration.
public enum ServingVolumeUnit: String, Codable, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case flOz
    case mL
    case cup
    case liter

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .flOz: "fl oz"
        case .mL: "mL"
        case .cup: "cup (8 fl oz)"
        case .liter: "L"
        }
    }

    public var shortLabel: String {
        switch self {
        case .flOz: "fl oz"
        case .mL: "mL"
        case .cup: "cup"
        case .liter: "L"
        }
    }

    public var millilitersPerUnit: Double {
        switch self {
        case .flOz: Volume.mlPerFlOz
        case .mL: 1
        case .cup: 8 * Volume.mlPerFlOz
        case .liter: 1000
        }
    }
}

/// Familiar container/serving units and user-defined custom units for personal
/// serving presets.
public enum ServingUnitKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable, Identifiable {
    case shot
    case cup
    case can
    case bottle
    case mug
    case glass
    case custom

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .shot: "Shot"
        case .cup: "Cup"
        case .can: "Can"
        case .bottle: "Bottle"
        case .mug: "Mug"
        case .glass: "Glass"
        case .custom: "Custom"
        }
    }

    public func displayUnit(custom: String?) -> String {
        if self == .custom {
            let trimmed = (custom ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "serving" : trimmed
        }
        return label.lowercased()
    }

    public func formatted(portion: Double, custom: String?) -> String {
        let countText = ServingPreset.formatFactor(portion)
        let base = displayUnit(custom: custom)
        if self == .custom || portion == 1 {
            return "\(countText) \(base)"
        }
        if portion > 1, portion.rounded() == portion, !base.hasSuffix("s") {
            return "\(countText) \(base)s"
        }
        return "\(countText) \(base)"
    }
}

/// A reusable personal serving shortcut. Editing or deleting a preset changes
/// future shortcuts only and never rewrites existing dose records.
public struct ServingPreset: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Sizing: Codable, Equatable, Hashable, Sendable {
        /// A personal serving with explicit portion/unit and explicit mg.
        case manual(portion: Double, unitKind: ServingUnitKind, customUnit: String?, mg: Int)
        /// A fraction or multiple of a catalog entry's published/listed serving.
        case catalogServing(entryID: String, servingLabel: String, servingMg: Int, portion: Double)
        /// A volume calculated from a catalog entry that carries a convertible concentration.
        case catalogVolume(entryID: String, amount: Double, unit: ServingVolumeUnit)
    }

    public static let idPrefix = "serving:"

    public var id: String
    public var name: String
    public var drinkSource: String
    public var symbol: String
    public var sizing: Sizing
    public var mg: Int
    public var provenance: String?

    public init(
        id: String,
        name: String,
        drinkSource: String,
        symbol: String,
        sizing: Sizing,
        mg: Int,
        provenance: String? = nil
    ) {
        self.id = id
        self.name = name
        self.drinkSource = drinkSource
        self.symbol = symbol
        self.sizing = sizing
        self.mg = mg
        self.provenance = provenance
    }

    public static func newID(now: Millis, entropy: String = RecordID.entropy()) -> String {
        "\(idPrefix)\(RecordID.base36(Int64(now)))-\(entropy)"
    }

    public static func defaultSymbol(for unitKind: ServingUnitKind?, drinkSource: String) -> String {
        let lower = drinkSource.lowercased()
        if lower.contains("energy") || unitKind == .can {
            return "bolt.fill"
        }
        return "cup.and.saucer.fill"
    }

    public var sizeSummary: String {
        switch sizing {
        case .manual(let portion, let unitKind, let customUnit, _):
            return unitKind.formatted(portion: portion, custom: customUnit)
        case .catalogServing(_, let servingLabel, _, let portion):
            let title = DrinkPhotoConfirmation.titleCase(servingLabel)
            return portion == 1 ? title : "\(Self.formatFactor(portion)) × \(title)"
        case .catalogVolume(_, let amount, let unit):
            return "\(Self.formatFactor(amount)) \(unit.shortLabel)"
        }
    }

    public static func formatFactor(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        var formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        while formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted
    }
}

public struct ServingValidationError: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Validates personal serving presets and calculates caffeine from sourced
/// catalog entries without inventing numbers.
public enum ServingCalculator {
    public static let portionRange: ClosedRange<Double> = 0.1...10.0
    public static let volumeMillilitersRange: ClosedRange<Double> = 10.0...2000.0
    public static let mgRange: ClosedRange<Int> = 1...1999
    public static let nameMaxLength = 60
    public static let customUnitMaxLength = 30
    public static let commonPortions: [Double] = [0.25, 0.5, 0.75, 1, 1.5, 2]

    public static let fixedServingsOnlyMessage =
        "This catalog entry lists fixed servings only and cannot be calculated by volume. Pick a listed serving or enter the mg from the label."

    /// True only when the catalog entry permits volume-based concentration math
    /// from its own published per-100 value (never for manufacturer or USDA Branded records).
    public static func supportsConcentration(_ entry: CaffeineDatabase.Entry) -> Bool {
        !entry.publishedServingsOnly && (entry.basis == "mL" || (entry.gramsPerFlOz ?? 0) > 0)
    }

    /// Human-readable concentration from the entry's own provenance, or nil when
    /// the entry does not support concentration scaling.
    public static func concentrationSummary(for entry: CaffeineDatabase.Entry) -> String? {
        guard supportsConcentration(entry) else { return nil }
        switch entry.basis {
        case "mL":
            return "\(ServingPreset.formatFactor(entry.per100)) mg per 100 mL"
        case "g":
            guard let perFlOz = entry.gramsPerFlOz, perFlOz > 0 else { return nil }
            let mgPerFlOz = entry.per100 * perFlOz / 100
            return "\(ServingPreset.formatFactor((mgPerFlOz * 10).rounded() / 10)) mg per fl oz"
        default:
            return nil
        }
    }

    public static func mg(
        for entry: CaffeineDatabase.Entry,
        amount: Double,
        unit: ServingVolumeUnit,
        in db: CaffeineDatabase
    ) -> Int? {
        guard supportsConcentration(entry), amount.isFinite, amount > 0 else { return nil }
        let ml = amount * unit.millilitersPerUnit
        guard volumeMillilitersRange.contains(ml) else { return nil }
        let volume = Volume(milliliters: ml, text: "\(ServingPreset.formatFactor(amount)) \(unit.shortLabel)")
        return db.mg(for: entry, volume: volume)
    }

    public static func mg(for serving: CaffeineDatabase.Serving, portion: Double) -> Int? {
        guard portion.isFinite, portionRange.contains(portion) else { return nil }
        let mg = Int((Double(serving.mg) * portion).rounded())
        return mgRange.contains(mg) ? mg : nil
    }

    private static func validateLabels(
        name: String,
        drinkSource: String
    ) -> Result<(name: String, source: String), ServingValidationError> {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= nameMaxLength else {
            return .failure(.init("Enter a shortcut name up to \(nameMaxLength) characters."))
        }
        let trimmedSource = drinkSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, trimmedSource.count <= nameMaxLength else {
            return .failure(.init("Enter a drink label up to \(nameMaxLength) characters."))
        }
        return .success((name: trimmedName, source: trimmedSource))
    }

    public static func buildManual(
        id: String,
        name: String,
        drinkSource: String,
        portion: Double,
        unitKind: ServingUnitKind,
        customUnit: String?,
        mgText: String,
        symbol: String? = nil
    ) -> Result<ServingPreset, ServingValidationError> {
        let labels: (name: String, source: String)
        switch validateLabels(name: name, drinkSource: drinkSource) {
        case .success(let value): labels = value
        case .failure(let error): return .failure(error)
        }
        guard portion.isFinite, portionRange.contains(portion) else {
            return .failure(.init("Portion must be between 0.1 and 10."))
        }
        let cleanedCustom = customUnit?.trimmingCharacters(in: .whitespacesAndNewlines)
        if unitKind == .custom {
            guard let cleanedCustom, !cleanedCustom.isEmpty, cleanedCustom.count <= customUnitMaxLength else {
                return .failure(.init("Enter a custom unit up to \(customUnitMaxLength) characters."))
            }
        }
        let trimmedMg = mgText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Double(trimmedMg), parsed.isFinite, parsed.rounded() == parsed,
              let intMg = Int(exactly: parsed), mgRange.contains(intMg) else {
            return .failure(.init("Amount must be a whole number between 1 and 1999 mg."))
        }
        let unitForStorage = unitKind == .custom ? cleanedCustom : nil
        let resolvedSymbol = symbol ?? ServingPreset.defaultSymbol(for: unitKind, drinkSource: labels.source)
        let sizeText = unitKind.formatted(portion: portion, custom: unitForStorage)
        let preset = ServingPreset(
            id: id,
            name: labels.name,
            drinkSource: labels.source,
            symbol: resolvedSymbol,
            sizing: .manual(portion: portion, unitKind: unitKind, customUnit: unitForStorage, mg: intMg),
            mg: intMg,
            provenance: "Personal serving · \(sizeText)"
        )
        return .success(preset)
    }

    public static func buildCatalogServing(
        id: String,
        name: String,
        drinkSource: String,
        entry: CaffeineDatabase.Entry,
        servingIndex: Int,
        portion: Double,
        symbol: String? = nil,
        db: CaffeineDatabase
    ) -> Result<ServingPreset, ServingValidationError> {
        let labels: (name: String, source: String)
        switch validateLabels(name: name, drinkSource: drinkSource) {
        case .success(let value): labels = value
        case .failure(let error): return .failure(error)
        }
        guard entry.servings.indices.contains(servingIndex) else {
            return .failure(.init("Pick one of this drink's listed servings."))
        }
        guard portion.isFinite, portionRange.contains(portion) else {
            return .failure(.init("Portion must be between 0.1 and 10."))
        }
        let serving = entry.servings[servingIndex]
        guard let calculatedMg = mg(for: serving, portion: portion) else {
            return .failure(.init("Calculated caffeine must stay between 1 and 1999 mg."))
        }
        let sourceName = db.source(for: entry)?.shortName ?? entry.source
        let prefix = portion == 1 ? "" : "\(ServingPreset.formatFactor(portion)) × "
        let provenance = "\(sourceName) · \(entry.reference) · \(prefix)\(DrinkPhotoConfirmation.titleCase(serving.label))"
        let resolvedSymbol = symbol ?? ServingPreset.defaultSymbol(for: nil, drinkSource: labels.source)
        let preset = ServingPreset(
            id: id,
            name: labels.name,
            drinkSource: labels.source,
            symbol: resolvedSymbol,
            sizing: .catalogServing(entryID: entry.id, servingLabel: serving.label, servingMg: serving.mg, portion: portion),
            mg: calculatedMg,
            provenance: provenance
        )
        return .success(preset)
    }

    public static func buildCatalogVolume(
        id: String,
        name: String,
        drinkSource: String,
        entry: CaffeineDatabase.Entry,
        amount: Double,
        unit: ServingVolumeUnit,
        symbol: String? = nil,
        db: CaffeineDatabase
    ) -> Result<ServingPreset, ServingValidationError> {
        guard supportsConcentration(entry) else {
            return .failure(.init(fixedServingsOnlyMessage))
        }
        let labels: (name: String, source: String)
        switch validateLabels(name: name, drinkSource: drinkSource) {
        case .success(let value): labels = value
        case .failure(let error): return .failure(error)
        }
        guard amount.isFinite, amount > 0 else {
            return .failure(.init("Enter a volume greater than zero."))
        }
        let ml = amount * unit.millilitersPerUnit
        guard volumeMillilitersRange.contains(ml) else {
            return .failure(.init("Volume must be between 10 mL and 2000 mL."))
        }
        guard let calculatedMg = mg(for: entry, amount: amount, unit: unit, in: db) else {
            return .failure(.init("Calculated caffeine must stay between 1 and 1999 mg."))
        }
        let sourceName = db.source(for: entry)?.shortName ?? entry.source
        let provenance = "\(sourceName) · \(entry.reference) · \(ServingPreset.formatFactor(amount)) \(unit.shortLabel)"
        let resolvedSymbol = symbol ?? ServingPreset.defaultSymbol(for: nil, drinkSource: labels.source)
        let preset = ServingPreset(
            id: id,
            name: labels.name,
            drinkSource: labels.source,
            symbol: resolvedSymbol,
            sizing: .catalogVolume(entryID: entry.id, amount: amount, unit: unit),
            mg: calculatedMg,
            provenance: provenance
        )
        return .success(preset)
    }

    public static func validate(_ preset: ServingPreset, db: CaffeineDatabase? = nil) -> DraftValidation {
        if case .failure(let error) = validateLabels(name: preset.name, drinkSource: preset.drinkSource) {
            return .invalid(error.message)
        }
        guard mgRange.contains(preset.mg) else {
            return .invalid("Amount must be between 1 and 1999 mg.")
        }
        switch preset.sizing {
        case .manual(let portion, let unitKind, let customUnit, let mg):
            guard portion.isFinite, portionRange.contains(portion) else {
                return .invalid("Portion must be between 0.1 and 10.")
            }
            if unitKind == .custom {
                let trimmed = (customUnit ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.count <= customUnitMaxLength else {
                    return .invalid("Enter a custom unit up to \(customUnitMaxLength) characters.")
                }
            }
            guard mg == preset.mg, mgRange.contains(mg) else {
                return .invalid("Amount must be between 1 and 1999 mg.")
            }
        case .catalogServing(let entryID, _, let servingMg, let portion):
            guard portion.isFinite, portionRange.contains(portion), mgRange.contains(servingMg) else {
                return .invalid("Portion must be between 0.1 and 10.")
            }
            let expected = Int((Double(servingMg) * portion).rounded())
            guard expected == preset.mg else {
                return .invalid("Calculated caffeine does not match the selected serving.")
            }
            if let db {
                guard let entry = db.entry(id: entryID),
                      entry.servings.contains(where: { $0.mg == servingMg }) else {
                    return .invalid("The referenced catalog serving is unavailable.")
                }
            }
        case .catalogVolume(let entryID, let amount, let unit):
            guard amount.isFinite, amount > 0 else {
                return .invalid("Enter a volume greater than zero.")
            }
            let ml = amount * unit.millilitersPerUnit
            guard volumeMillilitersRange.contains(ml) else {
                return .invalid("Volume must be between 10 mL and 2000 mL.")
            }
            if let db {
                guard let entry = db.entry(id: entryID), supportsConcentration(entry) else {
                    return .invalid(fixedServingsOnlyMessage)
                }
                guard let expected = mg(for: entry, amount: amount, unit: unit, in: db), expected == preset.mg else {
                    return .invalid("Calculated caffeine does not match the catalog concentration.")
                }
            }
        }
        return .valid
    }
}

/// Persisted shortcut customization: personal serving presets, pinned
/// ordering, hidden built-in shortcuts, and recents removed from shortcuts.
/// Never alters or deletes recorded `Dose` history.
public struct ServingWorkflowSettings: Codable, Equatable, Sendable {
    public var presets: [ServingPreset]
    public var pinnedIDs: [String]?
    public var hiddenBuiltInIDs: [String]
    public var hiddenRecents: [String: Millis]

    public init(
        presets: [ServingPreset] = [],
        pinnedIDs: [String]? = nil,
        hiddenBuiltInIDs: [String] = [],
        hiddenRecents: [String: Millis] = [:]
    ) {
        self.presets = presets
        self.pinnedIDs = pinnedIDs
        self.hiddenBuiltInIDs = hiddenBuiltInIDs
        self.hiddenRecents = hiddenRecents
    }

    private enum CodingKeys: String, CodingKey {
        case presets, pinnedIDs, hiddenBuiltInIDs, hiddenRecents
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        presets = try container.decodeIfPresent([ServingPreset].self, forKey: .presets) ?? []
        pinnedIDs = try container.decodeIfPresent([String].self, forKey: .pinnedIDs)
        hiddenBuiltInIDs = try container.decodeIfPresent([String].self, forKey: .hiddenBuiltInIDs) ?? []
        hiddenRecents = try container.decodeIfPresent([String: Millis].self, forKey: .hiddenRecents) ?? [:]
    }

    public func normalized() -> ServingWorkflowSettings? {
        var seenPresets = Set<String>()
        let cleanedPresets = presets.filter { !$0.id.isEmpty && seenPresets.insert($0.id).inserted }
        var seenPinned = Set<String>()
        let cleanedPinned = pinnedIDs?.filter { !$0.isEmpty && seenPinned.insert($0).inserted }
        let builtInSet = Set(CaffeinePreset.all.map(\.id))
        var seenHidden = Set<String>()
        let cleanedHiddenBuiltIns = hiddenBuiltInIDs.filter { builtInSet.contains($0) && seenHidden.insert($0).inserted }
        let cleanedHiddenRecents = hiddenRecents.filter { !$0.key.isEmpty && $0.value.isFinite }

        let emptyPinned = cleanedPinned == nil
        if cleanedPresets.isEmpty && emptyPinned && cleanedHiddenBuiltIns.isEmpty && cleanedHiddenRecents.isEmpty {
            return nil
        }
        return ServingWorkflowSettings(
            presets: cleanedPresets,
            pinnedIDs: cleanedPinned,
            hiddenBuiltInIDs: cleanedHiddenBuiltIns,
            hiddenRecents: cleanedHiddenRecents
        )
    }
}

/// One shortcut chip in the conversation's caffeine logging card.
/// Selecting a shortcut fills the review draft and never auto-logs.
public struct CaffeineShortcut: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case builtIn(CaffeinePreset)
        case servingPreset(ServingPreset)
        case recent(key: String, lastUsedAt: Millis)
    }

    public var id: String
    public var title: String
    public var drinkSource: String
    public var mg: Int
    public var subtitle: String?
    public var symbol: String
    public var provenance: String
    public var isPinned: Bool
    public var kind: Kind

    public init(
        id: String,
        title: String,
        drinkSource: String,
        mg: Int,
        subtitle: String? = nil,
        symbol: String,
        provenance: String,
        isPinned: Bool,
        kind: Kind
    ) {
        self.id = id
        self.title = title
        self.drinkSource = drinkSource
        self.mg = mg
        self.subtitle = subtitle
        self.symbol = symbol
        self.provenance = provenance
        self.isPinned = isPinned
        self.kind = kind
    }

    public var accessibilityLabel: String {
        let kindCue: String = switch kind {
        case .builtIn: "quick preset"
        case .servingPreset: "saved serving"
        case .recent: "recent drink"
        }
        let parts = [isPinned ? "Pinned" : nil, title, "\(mg) mg", subtitle, kindCue]
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

public enum ServingWorkflow {
    public static let defaultRecentLimit = 5

    private static func drinkSignature(source: String?, mg: Int) -> String {
        let normalizedSource = (source ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(normalizedSource)|\(mg)"
    }

    public static func recentKey(source: String?, mg: Double) -> String {
        "recent:\(drinkSignature(source: source, mg: jsRoundInt(mg)))"
    }

    public static func effectivePinnedIDs(prefs: Prefs) -> [String] {
        let raw = prefs.servingWorkflow?.pinnedIDs ?? prefs.favoriteDrinkIDs ?? []
        var seen = Set<String>()
        return raw.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Visible recent drinks from recorded (non-sample) history, honoring
    /// "remove from recents" timestamps without ever deleting doses.
    public static func recentShortcuts(
        prefs: Prefs,
        doses: [Dose],
        limit: Int = defaultRecentLimit
    ) -> [CaffeineShortcut] {
        let pinnedIDs = effectivePinnedIDs(prefs: prefs)
        let pinnedSet = Set(pinnedIDs)
        let hidden = prefs.servingWorkflow?.hiddenRecents ?? [:]

        struct RecentGroup {
            let key: String
            let label: String
            let mg: Int
            let latestTimestamp: Millis
        }

        let orderedDoses = CaffeineLog.recent(doses, limit: .max)
        var seenKeys = Set<String>()
        var groups: [RecentGroup] = []
        for dose in orderedDoses {
            guard !RecordID.isSample(dose.id), CaffeineLog.isValidAmount(dose.mg) else { continue }
            let trimmedSource = (dose.source ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displaySource = trimmedSource.isEmpty ? "Caffeine" : trimmedSource
            let key = recentKey(source: trimmedSource, mg: dose.mg)
            guard seenKeys.insert(key).inserted else { continue }
            if let hiddenAt = hidden[key], dose.timestamp <= hiddenAt {
                continue
            }
            groups.append(RecentGroup(
                key: key,
                label: displaySource,
                mg: jsRoundInt(dose.mg),
                latestTimestamp: dose.timestamp
            ))
        }

        let shortcuts = groups.map { group in
            CaffeineShortcut(
                id: group.key,
                title: group.label,
                drinkSource: group.label,
                mg: group.mg,
                subtitle: "Recent",
                symbol: ServingPreset.defaultSymbol(for: nil, drinkSource: group.label),
                provenance: "Recent · \(group.label)",
                isPinned: pinnedSet.contains(group.key),
                kind: .recent(key: group.key, lastUsedAt: group.latestTimestamp)
            )
        }
        let pinnedRecents = shortcuts.filter(\.isPinned)
        let unpinnedRecents = Array(shortcuts.filter { !$0.isPinned }.prefix(max(0, limit)))
        return pinnedRecents + unpinnedRecents
    }

    /// Ordered shortcuts for the conversation caffeine draft card:
    /// pinned shortcuts in user order, then saved servings, visible built-ins, and recents.
    public static func shortcuts(
        prefs: Prefs,
        doses: [Dose],
        db: CaffeineDatabase? = nil,
        recentLimit: Int = defaultRecentLimit
    ) -> [CaffeineShortcut] {
        let workflow = prefs.servingWorkflow
        let pinnedIDs = effectivePinnedIDs(prefs: prefs)
        let pinnedSet = Set(pinnedIDs)
        let hiddenBuiltIns = Set(workflow?.hiddenBuiltInIDs ?? [])

        let presetShortcuts: [CaffeineShortcut] = (workflow?.presets ?? []).map { preset in
            CaffeineShortcut(
                id: preset.id,
                title: preset.name,
                drinkSource: preset.drinkSource,
                mg: preset.mg,
                subtitle: preset.sizeSummary,
                symbol: preset.symbol,
                provenance: preset.provenance ?? "Personal serving · \(preset.sizeSummary)",
                isPinned: pinnedSet.contains(preset.id),
                kind: .servingPreset(preset)
            )
        }

        let builtInShortcuts: [CaffeineShortcut] = CaffeinePreset.all
            .filter { !hiddenBuiltIns.contains($0.id) }
            .map { preset in
                let serving = TypedDrinkEntry.presetServings[preset.id]?.serving
                let provenance = serving.map { "Quick Add · \(preset.label) · \($0)" } ?? "Quick Add · \(preset.label)"
                return CaffeineShortcut(
                    id: preset.id,
                    title: preset.label,
                    drinkSource: preset.label,
                    mg: jsRoundInt(preset.mg),
                    subtitle: serving,
                    symbol: preset.symbol,
                    provenance: provenance,
                    isPinned: pinnedSet.contains(preset.id),
                    kind: .builtIn(preset)
                )
            }

        var presetSignatures = Set<String>()
        for item in presetShortcuts + builtInShortcuts {
            presetSignatures.insert(drinkSignature(source: item.drinkSource, mg: item.mg))
        }

        let recents = recentShortcuts(prefs: prefs, doses: doses, limit: recentLimit).filter { shortcut in
            if shortcut.isPinned { return true }
            return !presetSignatures.contains(drinkSignature(source: shortcut.drinkSource, mg: shortcut.mg))
        }

        let all = presetShortcuts + builtInShortcuts + recents
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let pinned = pinnedIDs.compactMap { byID[$0] }
        let unpinned = all.filter { !pinnedSet.contains($0.id) }
        return pinned + unpinned
    }

    /// Fills a review draft from a shortcut without saving any record.
    public static func draft(from shortcut: CaffeineShortcut, now: Millis, existingNote: String = "") -> CustomDoseDraft {
        CustomDoseDraft(
            mg: String(shortcut.mg),
            source: shortcut.drinkSource,
            timestamp: now,
            note: existingNote
        )
    }

    public static func hiddenRecentCount(prefs: Prefs) -> Int {
        prefs.servingWorkflow?.hiddenRecents.count ?? 0
    }

    public static func hiddenBuiltInPresets(prefs: Prefs) -> [CaffeinePreset] {
        let hidden = Set(prefs.servingWorkflow?.hiddenBuiltInIDs ?? [])
        return CaffeinePreset.all.filter { hidden.contains($0.id) }
    }
}

// MARK: - Mutating Preferences & State Helpers

extension Prefs {
    private mutating func updateServingWorkflow(_ body: (inout ServingWorkflowSettings) -> Void) {
        var workflow = servingWorkflow ?? ServingWorkflowSettings()
        body(&workflow)
        servingWorkflow = workflow.normalized()
    }

    @discardableResult
    public mutating func upsertServingPreset(_ preset: ServingPreset, db: CaffeineDatabase? = nil) -> DraftValidation {
        let validation = ServingCalculator.validate(preset, db: db)
        guard validation == .valid else { return validation }
        updateServingWorkflow { workflow in
            if let index = workflow.presets.firstIndex(where: { $0.id == preset.id }) {
                workflow.presets[index] = preset
            } else {
                workflow.presets.append(preset)
            }
        }
        return .valid
    }

    public mutating func deleteServingPreset(id: String) {
        updateServingWorkflow { workflow in
            workflow.presets.removeAll { $0.id == id }
            workflow.pinnedIDs?.removeAll { $0 == id }
        }
    }

    public mutating func moveServingPreset(id: String, direction: ReorderDirection) {
        updateServingWorkflow { workflow in
            guard let index = workflow.presets.firstIndex(where: { $0.id == id }) else { return }
            let target = direction == .up ? index - 1 : index + 1
            guard workflow.presets.indices.contains(target) else { return }
            workflow.presets.swapAt(index, target)
        }
    }

    public mutating func togglePinnedShortcut(id: String) {
        guard !id.isEmpty else { return }
        let fallbackPinned = ServingWorkflow.effectivePinnedIDs(prefs: self)
        updateServingWorkflow { workflow in
            var pinned = workflow.pinnedIDs ?? fallbackPinned
            if let index = pinned.firstIndex(of: id) {
                pinned.remove(at: index)
            } else {
                pinned.append(id)
            }
            workflow.pinnedIDs = pinned
        }
    }

    public mutating func movePinnedShortcut(id: String, direction: ReorderDirection, visiblePinnedIDs: [String]) {
        guard let currentIndex = visiblePinnedIDs.firstIndex(of: id) else { return }
        let targetIndex = direction == .up ? currentIndex - 1 : currentIndex + 1
        guard visiblePinnedIDs.indices.contains(targetIndex) else { return }
        var reordered = visiblePinnedIDs
        reordered.swapAt(currentIndex, targetIndex)
        applyVisiblePinnedOrder(reordered)
    }

    public mutating func reorderPinnedShortcuts(fromOffsets: IndexSet, toOffset: Int, visiblePinnedIDs: [String]) {
        let reordered = visiblePinnedIDs.moved(fromOffsets: fromOffsets, toOffset: toOffset)
        applyVisiblePinnedOrder(reordered)
    }

    private mutating func applyVisiblePinnedOrder(_ reorderedVisible: [String]) {
        let fallbackPinned = ServingWorkflow.effectivePinnedIDs(prefs: self)
        let visibleSet = Set(reorderedVisible)
        updateServingWorkflow { workflow in
            let current = workflow.pinnedIDs ?? fallbackPinned
            let hidden = current.filter { !visibleSet.contains($0) }
            workflow.pinnedIDs = reorderedVisible + hidden
        }
    }

    public mutating func removeRecentShortcut(key: String, at now: Millis) {
        guard !key.isEmpty else { return }
        updateServingWorkflow { workflow in
            workflow.hiddenRecents[key] = now
            workflow.pinnedIDs?.removeAll { $0 == key }
        }
    }

    public mutating func restoreHiddenRecents() {
        updateServingWorkflow { workflow in
            workflow.hiddenRecents = [:]
        }
    }

    public mutating func hideBuiltInShortcut(id: String) {
        guard CaffeinePreset.all.contains(where: { $0.id == id }) else { return }
        updateServingWorkflow { workflow in
            if !workflow.hiddenBuiltInIDs.contains(id) {
                workflow.hiddenBuiltInIDs.append(id)
            }
            workflow.pinnedIDs?.removeAll { $0 == id }
        }
    }

    public mutating func restoreBuiltInShortcut(id: String) {
        updateServingWorkflow { workflow in
            workflow.hiddenBuiltInIDs.removeAll { $0 == id }
        }
    }
}

extension AppState {
    @discardableResult
    public mutating func upsertServingPreset(_ preset: ServingPreset, db: CaffeineDatabase? = nil) -> DraftValidation {
        prefs.upsertServingPreset(preset, db: db)
    }

    public mutating func deleteServingPreset(id: String) {
        prefs.deleteServingPreset(id: id)
    }

    public mutating func moveServingPreset(id: String, direction: ReorderDirection) {
        prefs.moveServingPreset(id: id, direction: direction)
    }

    public mutating func togglePinnedShortcut(id: String) {
        prefs.togglePinnedShortcut(id: id)
    }

    public mutating func movePinnedShortcut(id: String, direction: ReorderDirection, visiblePinnedIDs: [String]) {
        prefs.movePinnedShortcut(id: id, direction: direction, visiblePinnedIDs: visiblePinnedIDs)
    }

    public mutating func reorderPinnedShortcuts(fromOffsets: IndexSet, toOffset: Int, visiblePinnedIDs: [String]) {
        prefs.reorderPinnedShortcuts(fromOffsets: fromOffsets, toOffset: toOffset, visiblePinnedIDs: visiblePinnedIDs)
    }

    public mutating func removeRecentShortcut(key: String, at now: Millis) {
        prefs.removeRecentShortcut(key: key, at: now)
    }

    public mutating func restoreHiddenRecents() {
        prefs.restoreHiddenRecents()
    }

    public mutating func hideBuiltInShortcut(id: String) {
        prefs.hideBuiltInShortcut(id: id)
    }

    public mutating func restoreBuiltInShortcut(id: String) {
        prefs.restoreBuiltInShortcut(id: id)
    }
}

private extension Array {
    func moved(fromOffsets source: IndexSet, toOffset destination: Int) -> [Element] {
        guard !source.isEmpty else { return self }
        var result = self
        let moving = source.sorted().compactMap { indices.contains($0) ? self[$0] : nil }
        for index in source.sorted(by: >) where result.indices.contains(index) {
            result.remove(at: index)
        }
        let shifted = source.filter { $0 < destination }.count
        let clampedDestination = Swift.max(0, Swift.min(result.count, destination - shifted))
        result.insert(contentsOf: moving, at: clampedDestination)
        return result
    }
}
