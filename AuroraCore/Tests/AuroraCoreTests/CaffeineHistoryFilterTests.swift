import Foundation
import Testing
@testable import AuroraCore

struct CaffeineHistoryFilterTests {
    private var db: CaffeineDatabase { CaffeineDatabase.bundled! }
    private let clock = LocalClock(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
    private let now: Millis = 1_760_000_000_000

    private func sampleDoses() -> [Dose] {
        [
            Dose(id: "d1", timestamp: now - hourMs, mg: 95, source: "Drip", note: "Morning mug"),
            Dose(id: "d2", timestamp: now - 3 * hourMs, mg: 60, source: "Espresso", note: "Double shot"),
            Dose(id: "d3", timestamp: now - 10 * dayMs, mg: 95, source: "Drip", note: "Afternoon"),
            Dose(id: "d4", timestamp: now - 40 * dayMs, mg: 47, source: nil, note: "Unlabeled tea"),
        ]
    }

    @Test func searchScopeClarifiesSavedHistoryVsCaffeineCatalog() {
        #expect(CaffeineSearchScope.savedHistory.prompt != CaffeineSearchScope.caffeineCatalog.prompt)
        #expect(CaffeineSearchScope.savedHistory.scopeNotice.contains("saved history"))
        #expect(CaffeineSearchScope.caffeineCatalog.scopeNotice.contains("offline caffeine catalog"))
        #expect(CopyRules.violations(in: CaffeineSearchScope.savedHistory.scopeNotice).isEmpty)
        #expect(CopyRules.violations(in: CaffeineSearchScope.caffeineCatalog.scopeNotice).isEmpty)
    }

    @Test func catalogSearchVsHistoryQueryStayDistinct() {
        let doses = sampleDoses()

        // Catalog search finds Celsius even when the user has never logged it.
        if case .matches(let results) = CaffeineCatalogSearch.search("Celsius", in: db) {
            #expect(results.contains { $0.entry.id == "mfr:celsius" })
        } else {
            Issue.record("Expected catalog search to match Celsius")
        }

        // History query searches only saved records, so "Celsius" returns empty.
        let historyForCelsius = CaffeineHistoryFilter.apply(
            .init(rangeDays: nil, query: "Celsius", drink: .all),
            to: doses,
            now: now,
            clock: clock
        )
        #expect(historyForCelsius.isEmpty)

        // Unrecorded brand returns unrecordedBrand in catalog search with no fake mg.
        if case .unrecordedBrand(let name, _) = CaffeineCatalogSearch.search("Starbucks", in: db) {
            #expect(name == "Starbucks")
        } else {
            Issue.record("Expected Starbucks to resolve as unrecordedBrand")
        }
    }

    @Test func drinkFilterOptionsComeStrictlyFromRecordedHistory() {
        let doses = sampleDoses()
        let allOptions = CaffeineHistoryFilter.drinkOptions(from: doses, rangeDays: nil, now: now, clock: clock)
        #expect(allOptions.first == .init(filter: .all, label: "All drinks", count: 4))
        #expect(allOptions.contains(.init(filter: .named("Drip"), label: "Drip", count: 2)))
        #expect(allOptions.contains(.init(filter: .named("Espresso"), label: "Espresso", count: 1)))
        #expect(allOptions.contains(.init(filter: .unnamed, label: "Caffeine (unnamed)", count: 1)))
        // Catalog drinks not in history never appear in history drink filters.
        #expect(!allOptions.contains { $0.label.localizedCaseInsensitiveContains("Celsius") })

        // Range scoping excludes older drinks unless currently selected.
        let sevenDayOptions = CaffeineHistoryFilter.drinkOptions(from: doses, rangeDays: 7, now: now, clock: clock)
        #expect(sevenDayOptions.first?.count == 2)
        #expect(!sevenDayOptions.contains { $0.filter == .unnamed })

        let retainedActive = CaffeineHistoryFilter.drinkOptions(
            from: doses,
            rangeDays: 7,
            now: now,
            clock: clock,
            activeFilter: .unnamed
        )
        #expect(retainedActive.contains(.init(filter: .unnamed, label: "Caffeine (unnamed)", count: 0)))
    }

    @Test func filteringByDrinkRangeAndQueryComposesCleanly() {
        let doses = sampleDoses()
        let filtered = CaffeineHistoryFilter.apply(
            .init(rangeDays: 30, query: "afternoon", drink: .named("drip")),
            to: doses,
            now: now,
            clock: clock
        )
        #expect(filtered.map(\.id) == ["d3"])
    }

    @Test func editOutcomesPreserveQueryFilterAndScrollPosition() {
        var doses = sampleDoses()
        let filter = CaffeineHistoryFilter.FilterState(rangeDays: nil, query: "shot", drink: .all)
        let beforeIDs = CaffeineHistoryFilter.apply(filter, to: doses, now: now, clock: clock).map(\.id)
        #expect(beforeIDs == ["d2"])

        // 1. Cancelled edit keeps filter and anchor.
        let cancelled = CaffeineHistoryFilter.afterEdit(
            editedID: "d2",
            previousIDs: beforeIDs,
            action: .cancelled,
            state: filter,
            doses: doses,
            now: now,
            clock: clock
        )
        #expect(cancelled.filterState == filter)
        #expect(cancelled.scrollAnchorID == "d2")
        #expect(cancelled.notice == nil)

        // 2. Saved edit still matching filter keeps edited item anchored.
        doses[1].mg = 75
        let kept = CaffeineHistoryFilter.afterEdit(
            editedID: "d2",
            previousIDs: beforeIDs,
            action: .saved,
            state: filter,
            doses: doses,
            now: now,
            clock: clock
        )
        #expect(kept.kind == .keptVisible(anchorID: "d2"))
        #expect(kept.filterState == filter)

        // 3. Saved edit that no longer matches active filter preserves filter and explains why.
        doses[1].note = "Single cup"
        let filteredOut = CaffeineHistoryFilter.afterEdit(
            editedID: "d2",
            previousIDs: beforeIDs,
            action: .saved,
            state: filter,
            doses: doses,
            now: now,
            clock: clock
        )
        #expect(filteredOut.filterState == filter)
        #expect(filteredOut.notice != nil)
        #expect(filteredOut.scrollAnchorID == nil)

        // 4. Delete anchors to nearest neighbor when multiple rows were visible.
        let allFilter = CaffeineHistoryFilter.FilterState(rangeDays: nil, query: "", drink: .all)
        let allBefore = CaffeineHistoryFilter.apply(allFilter, to: doses, now: now, clock: clock).map(\.id)
        #expect(allBefore == ["d1", "d2", "d3", "d4"])
        doses.removeAll { $0.id == "d2" }
        let deleted = CaffeineHistoryFilter.afterEdit(
            editedID: "d2",
            previousIDs: allBefore,
            action: .deleted,
            state: allFilter,
            doses: doses,
            now: now,
            clock: clock
        )
        #expect(deleted.kind == .deleted(anchorID: "d3"))
        #expect(deleted.filterState == allFilter)
    }

    @Test func emptyStatesCoverEachFilterCombination() {
        #expect(CaffeineHistoryFilter.FilterState().emptyMessage(hasAnyDoses: false) == "No caffeine logged yet.")
        #expect(CaffeineHistoryFilter.FilterState(rangeDays: 7).emptyMessage(hasAnyDoses: true) == "No caffeine logged in this range.")
        #expect(CaffeineHistoryFilter.FilterState(query: "matcha").emptyMessage(hasAnyDoses: true) == "No saved entries match “matcha”.")
        #expect(CaffeineHistoryFilter.FilterState(drink: .named("Drip")).emptyMessage(hasAnyDoses: true) == "No “Drip” entries in this range.")
        #expect(CaffeineHistoryFilter.FilterState(query: "ice", drink: .named("Drip")).emptyMessage(hasAnyDoses: true) == "No “Drip” entries match “ice”.")
    }

    @Test func sourceLabelDrinkOptionsFoldCaseMapGenericUnnamedAndRetainActiveFilter() {
        let options = CaffeineHistoryFilter.drinkOptions(
            fromSourceLabels: ["Drip", "drip", "Caffeine", "", nil, "Espresso"],
            activeFilter: .named("Matcha"),
            treatGenericCaffeineAsUnnamed: true
        )
        #expect(options == [
            .init(filter: .all, label: "All drinks", count: 6),
            .init(filter: .unnamed, label: "Caffeine (unnamed)", count: 3),
            .init(filter: .named("Drip"), label: "Drip", count: 2),
            .init(filter: .named("Espresso"), label: "Espresso", count: 1),
            .init(filter: .named("Matcha"), label: "Matcha", count: 0),
        ])
        #expect(CaffeineHistoryFilter.DrinkFilter.unnamed.matchesSourceLabel("Caffeine"))
        #expect(!CaffeineHistoryFilter.DrinkFilter.unnamed.matchesSourceLabel("Caffeine", treatGenericCaffeineAsUnnamed: false))
    }
}
