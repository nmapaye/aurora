import Foundation
import Testing
@testable import AuroraCore

/// Tests for manufacturer catalog variant/serving matching, regional market
/// ambiguity, and confirmation safeguards.
@Suite struct ManufacturerCatalogMatchingTests {
    let now: Millis = 1_800_000_000_000
    var db: CaffeineDatabase { CaffeineDatabase.bundled! }

    @Test func redBullSizesMatchExactPublishedCanOrRequireConfirmationWhenAmbiguous() throws {
        #expect(!DrinkPhotoConfirmation.autosaveEnabled)

        let expectedSizes: [(label: String, id: String, mg: Int, ml: Double)] = [
            ("8.4 FL OZ (250 mL)", "mfr:red-bull-us-8.4oz", 80, 250),
            ("12 FL OZ (355 mL)", "mfr:red-bull-us-12oz", 114, 355),
            ("16 FL OZ (473 mL)", "mfr:red-bull-us-16oz", 151, 473),
        ]

        for item in expectedSizes {
            let obs = DrinkPhotoObservation(recognizedText: ["RED BULL", "ENERGY DRINK", item.label])
            guard case .candidates(let list, let confident) = DrinkPhotoMatcher.match(obs, in: db) else {
                Issue.record("No candidates for Red Bull \(item.label)")
                continue
            }
            #expect(list.first?.entry.id == item.id, "Expected \(item.id) first for \(item.label)")
            #expect(!confident, "Exact size should still require confirmation while generic USDA Red Bull matches")
            var card = DrinkPhotoConfirmation(result: .candidates(list, confident: confident), observation: obs, timestamp: now - 60_000)
            // Never auto-selected or drafted before user confirms.
            #expect(card.entry == nil && card.draft(db: db, now: now) == nil)
            let picked = try #require(list.first?.entry)
            card.select(picked)
            #expect(card.serving == .listed(0))
            let amount = try #require(card.amount(db: db))
            #expect(amount.mg == item.mg)
            #expect(amount.summary == "Manufacturer · \(DrinkPhotoConfirmation.titleCase("1 can (\(item.label.split(separator: "(").first!.trimmingCharacters(in: .whitespaces).lowercased()))"))"
                || amount.summary.hasPrefix("Manufacturer · 1 Can"))
            let detail = DrinkPhotoConfirmation.candidateDetail(for: list[0], db: db)
            #expect(detail.contains("Manufacturer") && detail.contains("US") && detail.contains("\(item.mg) mg"))
            let info = try #require(card.sourceInfo(db: db))
            #expect(info.lines.contains { $0.contains("redbull.com/us-en") })
            #expect(info.lines.contains { $0.contains("Variant:") && $0.contains("US") })
        }

        // Without container size, Red Bull must NEVER be confidently preselected.
        let noSizeObs = DrinkPhotoObservation(recognizedText: ["RED BULL", "ENERGY DRINK"])
        guard case .candidates(let noSizeList, let confident) = DrinkPhotoMatcher.match(noSizeObs, in: db) else {
            Issue.record("Expected candidates for Red Bull without size")
            return
        }
        #expect(!confident && noSizeList.count >= 3)
        let ambiguousCard = DrinkPhotoConfirmation(result: .candidates(noSizeList, confident: confident), observation: noSizeObs, timestamp: now)
        #expect(ambiguousCard.entry == nil && ambiguousCard.draft(db: db, now: now) == nil)
        #expect(ambiguousCard.ambiguityNotice != nil)
    }

    @Test func cocaColaVariantsAreNeverConflated() throws {
        // Original Taste 12 oz -> 34 mg; Diet Coke 12 oz -> 46 mg
        let origObs = DrinkPhotoObservation(recognizedText: ["Coca-Cola", "Original Taste", "12 FL OZ (355 mL)"])
        guard case .candidates(let origList, _) = DrinkPhotoMatcher.match(origObs, in: db) else {
            Issue.record("No candidates for Coca-Cola Original Taste")
            return
        }
        #expect(origList.contains { $0.entry.id == "mfr:coca-cola-us-12oz" })

        let dietObs = DrinkPhotoObservation(recognizedText: ["Diet Coke", "12 FL OZ (355 mL)"])
        guard case .candidates(let dietList, _) = DrinkPhotoMatcher.match(dietObs, in: db) else {
            Issue.record("No candidates for Diet Coke")
            return
        }
        #expect(dietList.contains { $0.entry.id == "mfr:diet-coke-us-12oz" })

        // Zero Sugar / Caffeine Free must NEVER confidently preselect Original Taste or Diet Coke.
        for label in [
            ["Coca-Cola", "ZERO SUGAR", "12 FL OZ"],
            ["Diet Coke", "CAFFEINE FREE", "12 FL OZ"],
            ["Coca-Cola", "CHERRY", "12 FL OZ"],
        ] {
            let obs = DrinkPhotoObservation(recognizedText: label)
            if case .candidates(let list, let confident) = DrinkPhotoMatcher.match(obs, in: db) {
                #expect(!confident, "\(label) must not preselect confidently")
                let card = DrinkPhotoConfirmation(result: .candidates(list, confident: confident), observation: obs, timestamp: now)
                #expect(card.entry == nil && card.draft(db: db, now: now) == nil)
                #expect(card.ambiguityNotice != nil)
            }
        }
    }

    @Test func celsiusVariantsAreNeverConflatedAndNeverScaled() {
        // Celsius Essentials (16 oz, 270 mg) & Hydration (0 mg) must NOT preselect Original 12 oz (200 mg).
        for label in [
            ["CELSIUS", "ESSENTIALS", "16 FL OZ"],
            ["CELSIUS", "ESSENTIALS"],
            ["CELSIUS", "HYDRATION", "ZERO CAFFEINE"],
        ] {
            let obs = DrinkPhotoObservation(recognizedText: label)
            if case .candidates(let list, let confident) = DrinkPhotoMatcher.match(obs, in: db) {
                #expect(!confident, "\(label) must not preselect confidently")
                let card = DrinkPhotoConfirmation(result: .candidates(list, confident: confident), observation: obs, timestamp: now)
                #expect(card.entry == nil && card.draft(db: db, now: now) == nil)
                #expect(card.ambiguityNotice != nil)
            }
        }
    }

    @Test func regionalNonUSMarketCuesRequireManualConfirmation() {
        for cue in [
            ["RED BULL", "ENERGY DRINK", "250 mL", "UK"],
            ["COCA-COLA", "330 mL", "EU"],
            ["RED BULL", "250 mL", "CANADA"],
        ] {
            let obs = DrinkPhotoObservation(recognizedText: cue)
            if case .candidates(let list, let confident) = DrinkPhotoMatcher.match(obs, in: db) {
                #expect(!confident, "\(cue) must require confirmation due to regional market cue")
                let card = DrinkPhotoConfirmation(result: .candidates(list, confident: confident), observation: obs, timestamp: now)
                #expect(card.entry == nil && card.draft(db: db, now: now) == nil)
                #expect(card.ambiguityNotice?.contains("Market") == true)
            }
        }
    }

    @Test func modelRecognitionAloneNeverInfersDoseWithoutConfirmation() {
        let modelOnly = DrinkPhotoObservation(modelDrink: "red bull", modelBrand: "Red Bull")
        let match = DrinkPhotoMatcher.match(modelOnly, in: db)
        guard case .candidates(let list, let confident) = match else {
            Issue.record("Expected candidates for Red Bull")
            return
        }
        #expect(!confident)
        let card = DrinkPhotoConfirmation(result: match, observation: modelOnly, timestamp: now)
        #expect(card.entry == nil && card.amount(db: db) == nil && card.draft(db: db, now: now) == nil)
        #expect(!list.isEmpty)
    }
}
