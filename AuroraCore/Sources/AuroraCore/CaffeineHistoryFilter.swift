import Foundation

/// Clarifies whether a search covers the person's own saved history or
/// Aurora's offline caffeine catalog.
public enum CaffeineSearchScope: String, Equatable, Sendable {
    case savedHistory
    case caffeineCatalog

    public var title: String {
        switch self {
        case .savedHistory: "Saved History"
        case .caffeineCatalog: "Caffeine Catalog"
        }
    }

    public var prompt: String {
        switch self {
        // Short enough for the search bar at every text size; amounts in mg match too.
        case .savedHistory: "Drink or note"
        case .caffeineCatalog: "Search caffeine catalog (USDA & brands)"
        }
    }

    public var scopeNotice: String {
        switch self {
        case .savedHistory: "Searches your saved history only, not the caffeine catalog."
        case .caffeineCatalog: "Searches Aurora’s offline caffeine catalog, not your saved history."
        }
    }

    public var accessibilityLabel: String {
        "\(title). \(scopeNotice)"
    }
}

/// Deterministic offline search against Aurora's bundled `CaffeineDatabase`.
public enum CaffeineCatalogSearch {
    public enum Outcome: Equatable, Sendable {
        case emptyQuery
        case unrecordedBrand(name: String, message: String)
        case noMatches(query: String)
        case matches([DrinkPhotoMatcher.Candidate])
    }

    public static func search(_ query: String, in db: CaffeineDatabase) -> Outcome {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .emptyQuery }
        if let brand = DrinkPhotoMatcher.unrecordedBrand(in: trimmed) {
            return .unrecordedBrand(name: brand, message: DrinkPhotoMatcher.unrecordedBrandMessage)
        }
        let results = DrinkPhotoMatcher.search(trimmed, in: db)
        return results.isEmpty ? .noMatches(query: trimmed) : .matches(results)
    }
}

/// History-only filtering by date range, drink name, and query, plus edit
/// outcome helpers that preserve the active query, filter, and scroll anchor.
public enum CaffeineHistoryFilter {
    public enum DrinkFilter: Equatable, Hashable, Sendable {
        case all
        case named(String)
        case unnamed

        public var id: String {
            switch self {
            case .all: "all"
            case .unnamed: "unnamed"
            case .named(let name): "named:\(name.lowercased())"
            }
        }

        public var label: String {
            switch self {
            case .all: "All drinks"
            case .unnamed: "Caffeine (unnamed)"
            case .named(let name): name
            }
        }

        public func matches(_ dose: Dose) -> Bool {
            matchesSourceLabel(dose.source, treatGenericCaffeineAsUnnamed: false)
        }

        public func matchesSourceLabel(_ source: String?, treatGenericCaffeineAsUnnamed: Bool = true) -> Bool {
            let trimmed = (source ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch self {
            case .all:
                return true
            case .unnamed:
                if trimmed.isEmpty { return true }
                return treatGenericCaffeineAsUnnamed && trimmed.localizedCaseInsensitiveCompare("Caffeine") == .orderedSame
            case .named(let target):
                return trimmed.localizedCaseInsensitiveCompare(target) == .orderedSame
            }
        }
    }

    public struct DrinkOption: Equatable, Hashable, Identifiable, Sendable {
        public var id: String { filter.id }
        public var filter: DrinkFilter
        public var label: String
        public var count: Int

        public init(filter: DrinkFilter, label: String, count: Int) {
            self.filter = filter
            self.label = label
            self.count = count
        }
    }

    public struct FilterState: Equatable, Sendable {
        public var rangeDays: Int?
        public var query: String
        public var drink: DrinkFilter

        public init(rangeDays: Int? = nil, query: String = "", drink: DrinkFilter = .all) {
            self.rangeDays = rangeDays
            self.query = query
            self.drink = drink
        }

        public var trimmedQuery: String {
            query.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        public var hasActiveFilters: Bool {
            rangeDays != nil || !trimmedQuery.isEmpty || drink != .all
        }

        public func clearingFilters() -> FilterState {
            FilterState()
        }

        public func emptyMessage(hasAnyDoses: Bool) -> String {
            guard hasAnyDoses else { return "No caffeine logged yet." }
            if drink != .all && !trimmedQuery.isEmpty {
                return "No “\(drink.label)” entries match “\(trimmedQuery)”."
            }
            if drink != .all {
                return "No “\(drink.label)” entries in this range."
            }
            if !trimmedQuery.isEmpty {
                return "No saved entries match “\(trimmedQuery)”."
            }
            return "No caffeine logged in this range."
        }
    }

    public static func rangeStart(rangeDays: Int?, now: Millis, clock: LocalClock) -> Millis? {
        rangeDays.map { clock.addingDays(-($0 - 1), to: clock.startOfDay(now)) }
    }

    /// Drink filter options derived strictly from recorded history in the
    /// selected range, never from unlogged catalog items.
    public static func drinkOptions(
        from doses: [Dose],
        rangeDays: Int?,
        now: Millis,
        clock: LocalClock,
        activeFilter: DrinkFilter = .all
    ) -> [DrinkOption] {
        let start = rangeStart(rangeDays: rangeDays, now: now, clock: clock)
        let ranged = CaffeineLog.recent(doses, limit: .max).filter { dose in
            if let start, dose.timestamp < start { return false }
            return true
        }
        return drinkOptions(
            fromSourceLabels: ranged.map(\.source),
            activeFilter: activeFilter,
            treatGenericCaffeineAsUnnamed: false
        )
    }

    /// Aggregates source labels into case-folded drink filter options, keeping
    /// `.all` first and retaining an active filter with count 0 if absent.
    public static func drinkOptions(
        fromSourceLabels labels: [String?],
        activeFilter: DrinkFilter = .all,
        treatGenericCaffeineAsUnnamed: Bool = false
    ) -> [DrinkOption] {
        struct Bucket {
            var filter: DrinkFilter
            var label: String
            var count: Int
        }

        var buckets: [String: Bucket] = [:]
        for rawLabel in labels {
            let trimmed = (rawLabel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isUnnamed = trimmed.isEmpty || (treatGenericCaffeineAsUnnamed && trimmed.localizedCaseInsensitiveCompare("Caffeine") == .orderedSame)
            let filter: DrinkFilter = isUnnamed ? .unnamed : .named(trimmed)
            let key = filter.id
            if var existing = buckets[key] {
                existing.count += 1
                buckets[key] = existing
            } else {
                buckets[key] = Bucket(filter: filter, label: filter.label, count: 1)
            }
        }

        let sortedDrinks = buckets.values
            .sorted { (lhs: Bucket, rhs: Bucket) -> Bool in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }
            .map { (bucket: Bucket) -> DrinkOption in
                DrinkOption(filter: bucket.filter, label: bucket.label, count: bucket.count)
            }

        var options = [DrinkOption(filter: .all, label: DrinkFilter.all.label, count: labels.count)] + sortedDrinks
        if activeFilter != .all && !options.contains(where: { $0.filter == activeFilter }) {
            options.append(DrinkOption(filter: activeFilter, label: activeFilter.label, count: 0))
        }
        return options
    }

    public static func apply(
        _ state: FilterState,
        to doses: [Dose],
        now: Millis,
        clock: LocalClock
    ) -> [Dose] {
        let start = rangeStart(rangeDays: state.rangeDays, now: now, clock: clock)
        let needle = state.trimmedQuery.lowercased()
        return CaffeineLog.recent(doses, limit: .max).filter { dose in
            if let start, dose.timestamp < start { return false }
            guard state.drink.matches(dose) else { return false }
            guard !needle.isEmpty else { return true }
            return [dose.source, dose.note, numberText(dose.mg)]
                .compactMap { $0?.lowercased() }
                .contains { $0.contains(needle) }
        }
    }

    public enum EditAction: Equatable, Sendable {
        case saved
        case deleted
        case cancelled
    }

    public struct EditOutcome: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case keptVisible(anchorID: String)
            case filteredOutAfterEdit(anchorID: String?, notice: String)
            case deleted(anchorID: String?)
            case cancelled(anchorID: String?)
        }

        public var kind: Kind
        public var filterState: FilterState

        public init(kind: Kind, filterState: FilterState) {
            self.kind = kind
            self.filterState = filterState
        }

        public var scrollAnchorID: String? {
            switch kind {
            case .keptVisible(let anchorID): anchorID
            case .filteredOutAfterEdit(let anchorID, _), .deleted(let anchorID), .cancelled(let anchorID): anchorID
            }
        }

        public var notice: String? {
            if case .filteredOutAfterEdit(_, let notice) = kind { return notice }
            return nil
        }
    }

    /// Computes the post-edit anchor and notice while preserving the caller's
    /// active range, drink filter, and search query.
    public static func afterEdit(
        editedID: String,
        previousIDs: [String],
        action: EditAction,
        state: FilterState,
        doses: [Dose],
        now: Millis,
        clock: LocalClock
    ) -> EditOutcome {
        let afterIDs = apply(state, to: doses, now: now, clock: clock).map(\.id)
        let neighborID: String? = {
            guard !afterIDs.isEmpty else { return nil }
            guard let previousIndex = previousIDs.firstIndex(of: editedID) else { return afterIDs.first }
            return afterIDs[min(previousIndex, afterIDs.count - 1)]
        }()

        switch action {
        case .saved:
            if afterIDs.contains(editedID) {
                return EditOutcome(kind: .keptVisible(anchorID: editedID), filterState: state)
            }
            return EditOutcome(
                kind: .filteredOutAfterEdit(
                    anchorID: neighborID,
                    notice: "Entry updated. It no longer matches the current filter."
                ),
                filterState: state
            )
        case .deleted:
            return EditOutcome(kind: .deleted(anchorID: neighborID), filterState: state)
        case .cancelled:
            let anchor = afterIDs.contains(editedID) ? editedID : neighborID
            return EditOutcome(kind: .cancelled(anchorID: anchor), filterState: state)
        }
    }
}
