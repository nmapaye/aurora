import XCTest

/// End-to-end UI tests for Aurora's main-screen bedtime caffeine summary,
/// model details sheet, extended 24-hour chart, and photo matching review sheet.
final class CaffeineTimelineUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchConversation() {
        app = XCUIApplication()
        app.launchArguments = ["-AuroraUITestReset"]
        app.launch()
        if app.buttons["onboarding-skip-story"].waitForExistence(timeout: 12) {
            app.buttons["onboarding-skip-story"].tap()
        }
        if app.buttons["setup-skip-all"].waitForExistence(timeout: 8) {
            app.buttons["setup-skip-all"].tap()
        }
        if app.buttons["setup-finish"].waitForExistence(timeout: 8) {
            app.buttons["setup-finish"].tap()
        }
    }

    func testMainScreenBedtimeCardAndModelDetailsSheet() {
        launchConversation()
        let detailsButton = app.buttons["bedtime-caffeine-details"]
        XCTAssertTrue(detailsButton.waitForExistence(timeout: 10))
        detailsButton.tap()

        XCTAssertTrue(app.navigationBars["Caffeine model"].waitForExistence(timeout: 8))
        let toggle = app.switches["model-details-sensitivity-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()

        let saveBedtime = app.buttons["model-details-save-bedtime"]
        for _ in 0..<5 where !saveBedtime.isHittable { app.swipeUp() }
        XCTAssertTrue(saveBedtime.exists)
        saveBedtime.tap()

        for _ in 0..<6 where !app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'Grzegorzewski'")).firstMatch.exists {
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] 'Grzegorzewski'")).firstMatch.exists)

        app.buttons["model-details-done"].tap()
        XCTAssertTrue(detailsButton.waitForExistence(timeout: 5))
    }

    private func timelineModeButton(_ title: String) -> XCUIElement {
        let picker = app.segmentedControls["timeline-mode-picker"]
        if picker.exists, picker.buttons[title].exists {
            return picker.buttons[title]
        }
        let accessibleButton = app.buttons["timeline-mode-\(title.lowercased())"]
        if accessibleButton.exists {
            return accessibleButton
        }
        return app.buttons[title]
    }

    func testGalleryExtendedTimelineAndPhotoFixtures() {
        app = XCUIApplication()
        app.launchArguments = ["-AuroraDesignGallery", "-AuroraGalleryExperience", "energyProjection", "-AuroraGalleryFocusCard"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 15))

        let curve = app.otherElements["assistant-energy-curve"]
        XCTAssertTrue(curve.waitForExistence(timeout: 8))
        XCTAssertTrue(curve.label.hasPrefix("Estimated caffeine,"))
        XCTAssertTrue(curve.label.contains("Modeled."))
        XCTAssertFalse(curve.label.localizedCaseInsensitiveContains("modeled alertness"))
        let cardTitle = app.staticTexts["assistant-card-energyProjection"]
        XCTAssertTrue(cardTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(cardTitle.label.hasPrefix("Estimated caffeine · "))
        XCTAssertFalse(cardTitle.label.localizedCaseInsensitiveContains("modeled alertness"))
        // Default text size stays compact without rendering the AccessibilityXXXL summary block.
        XCTAssertFalse(app.otherElements["timeline-accessible-summary"].exists)
        // Energy outlook is hidden in Caffeine mode because it summarizes Alertness.
        XCTAssertFalse(app.descendants(matching: .any)["assistant-energy-outlook"].exists)

        let picker = app.segmentedControls["timeline-mode-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.buttons["Alertness"].tap()
        XCTAssertEqual(cardTitle.label, "Modeled alertness · 24 hours")
        XCTAssertTrue(curve.label.hasPrefix("Modeled alertness, 24 hours."))
        let alertnessValue = (curve.value as? String) ?? ""
        XCTAssertTrue(alertnessValue.contains("Alertness estimate"))
        XCTAssertTrue(alertnessValue.contains("/100"))
        XCTAssertFalse(alertnessValue.contains("%"))
        XCTAssertFalse(alertnessValue.localizedCaseInsensitiveContains("observed alertness"))
        let outlook = app.descendants(matching: .any)["assistant-energy-outlook"].firstMatch
        XCTAssertTrue(outlook.waitForExistence(timeout: 3))
        XCTAssertTrue(outlook.label.contains("Modeled alertness"))
        XCTAssertTrue(outlook.label.contains("Waking hours"))

        picker.buttons["Caffeine"].tap()
        XCTAssertTrue(cardTitle.label.hasPrefix("Estimated caffeine · "))
        XCTAssertFalse(app.descendants(matching: .any)["assistant-energy-outlook"].exists)
        let caffeineValue = (curve.value as? String) ?? ""
        XCTAssertTrue(caffeineValue.contains("mg"))

        let bedtimeChip = app.buttons["timeline-bedtime-chip"]
        if bedtimeChip.waitForExistence(timeout: 5) {
            for _ in 0..<4 where !bedtimeChip.isHittable { app.swipeUp() }
            bedtimeChip.tap()
        }

        let firstDrink = app.buttons["timeline-drink-0"]
        for _ in 0..<4 where !firstDrink.isHittable { app.swipeUp() }
        if firstDrink.exists {
            firstDrink.tap()
            XCTAssertTrue(app.otherElements["timeline-selected-drink-summary"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.buttons["timeline-clear-drink-selection"].exists)
            app.buttons["timeline-clear-drink-selection"].tap()
        }

        let detailsDisclosure = app.buttons["Model details"]
        for _ in 0..<4 where !detailsDisclosure.isHittable { app.swipeUp() }
        XCTAssertTrue(detailsDisclosure.exists)
        detailsDisclosure.tap()
        XCTAssertTrue(app.buttons["timeline-model-details"].waitForExistence(timeout: 5))
        if detailsDisclosure.isHittable { detailsDisclosure.tap() }

        let exactPhoto = app.buttons["gallery-photo-redBullExact"]
        for _ in 0..<10 where !exactPhoto.isHittable { app.swipeUp() }
        XCTAssertTrue(exactPhoto.exists)
        exactPhoto.tap()
        XCTAssertTrue(app.navigationBars["Log from Photo"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["photo-log-save"].isEnabled)
        let exactCandidate = app.buttons["photo-log-candidate-mfr:red-bull-us-8.4oz"]
        XCTAssertTrue(exactCandidate.waitForExistence(timeout: 5))
        XCTAssertTrue(exactCandidate.label.contains("Manufacturer"))
        XCTAssertTrue(exactCandidate.label.contains("8.4 fl oz"))
        XCTAssertTrue(exactCandidate.label.contains("US"))
        XCTAssertTrue(exactCandidate.label.contains("80 mg"))
        exactCandidate.tap()
        // Candidate rows now carry a detail line, so the amount section can
        // start below the screen, where the form hasn't built it yet.
        let exactMg = app.staticTexts["photo-log-mg"]
        for _ in 0..<6 where !exactMg.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(exactMg.waitForExistence(timeout: 3))
        XCTAssertEqual(exactMg.label, "80 mg")
        XCTAssertTrue(app.buttons["photo-log-save"].isEnabled)
        app.buttons["photo-log-cancel"].tap()

        let ambigPhoto = app.buttons["gallery-photo-redBullAmbiguous"]
        for _ in 0..<6 where !ambigPhoto.isHittable { app.swipeUp() }
        XCTAssertTrue(ambigPhoto.exists)
        ambigPhoto.tap()
        XCTAssertTrue(app.navigationBars["Log from Photo"].waitForExistence(timeout: 8))
        // The notice sits under every candidate, so on a shorter sheet it
        // starts below the screen, where the form hasn't built it yet.
        let ambiguity = app.descendants(matching: .any)["photo-log-ambiguity"]
        for _ in 0..<6 where !ambiguity.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(ambiguity.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["photo-log-save"].isEnabled)
        app.buttons["photo-log-cancel"].tap()
    }

    func testGalleryNoSleepFreshDrinkAndPerDrinkSelection() {
        app = XCUIApplication()
        app.launchArguments = [
            "-AuroraDesignGallery",
            "-AuroraGalleryExperience", "energyProjection",
            "-AuroraGalleryEnergyVariant", "noSleepFreshDrink",
            "-AuroraGalleryFocusCard",
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 15))

        let curve = app.otherElements["assistant-energy-curve"]
        XCTAssertTrue(curve.waitForExistence(timeout: 8))
        XCTAssertTrue(curve.label.hasPrefix("Estimated caffeine, 24 hours."))
        XCTAssertTrue(curve.label.contains("Modeled."))
        let cardTitle = app.staticTexts["assistant-card-energyProjection"]
        XCTAssertTrue(cardTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(cardTitle.label, "Estimated caffeine · 24 hours")
        // Default text size stays compact without rendering the AccessibilityXXXL summary block.
        XCTAssertFalse(app.otherElements["timeline-accessible-summary"].exists)
        XCTAssertFalse(app.staticTexts["No score"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["assistant-energy-outlook"].exists)
        XCTAssertTrue(app.buttons["timeline-set-bedtime"].exists)

        let drinkChip = app.buttons["timeline-drink-0"]
        XCTAssertTrue(drinkChip.waitForExistence(timeout: 5))
        for _ in 0..<4 where !drinkChip.isHittable { app.swipeUp() }
        drinkChip.tap()
        XCTAssertTrue(app.otherElements["timeline-selected-drink-summary"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["timeline-clear-drink-selection"].exists)
        app.buttons["timeline-clear-drink-selection"].tap()

        let picker = app.segmentedControls["timeline-mode-picker"]
        XCTAssertTrue(picker.exists)
        for _ in 0..<4 where !picker.isHittable { app.swipeDown() }
        picker.buttons["Alertness"].tap()
        XCTAssertEqual(cardTitle.label, "Modeled alertness · 24 hours")
        XCTAssertFalse(app.staticTexts["No score"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["assistant-energy-outlook"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["timeline-alertness-missing-sleep"].waitForExistence(timeout: 3))
        let missingValue = (curve.value as? String) ?? ""
        XCTAssertTrue(missingValue.contains("Needs 3h+ sleep in prior 18h for alertness"))
        XCTAssertFalse(missingValue.contains("/100"))
        XCTAssertFalse(missingValue.contains("%"))
    }

    func testGalleryTimelineAccessibilityXXXLKeepsCleanLayoutAndSummary() {
        app = XCUIApplication()
        app.launchArguments = [
            "-AuroraDesignGallery",
            "-AuroraGalleryExperience", "energyProjection",
            "-AuroraGalleryFocusCard",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 15))

        let curve = app.otherElements["assistant-energy-curve"]
        XCTAssertTrue(curve.waitForExistence(timeout: 8))
        XCTAssertTrue(curve.label.hasPrefix("Estimated caffeine,"))
        XCTAssertTrue(curve.label.contains("Modeled."))
        let cardTitle = app.staticTexts["assistant-card-energyProjection"]
        XCTAssertTrue(cardTitle.waitForExistence(timeout: 5))
        XCTAssertTrue(cardTitle.label.hasPrefix("Estimated caffeine · "))
        XCTAssertFalse(cardTitle.label.localizedCaseInsensitiveContains("modeled alertness"))
        XCTAssertTrue(app.buttons["timeline-mode-caffeine"].exists)
        XCTAssertTrue(app.buttons["timeline-mode-alertness"].exists)
        XCTAssertTrue(app.staticTexts["timeline-caffeine-axis-unit"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["assistant-energy-outlook"].exists)

        let summary = app.otherElements["timeline-accessible-summary"]
        for _ in 0..<4 where !summary.exists { app.swipeUp() }
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.staticTexts.containing(
            NSPredicate(format: "label BEGINSWITH 'Window:' AND label CONTAINS ',' AND label CONTAINS '–'")
        ).firstMatch.exists)
        XCTAssertTrue(summary.staticTexts.containing(NSPredicate(format: "label CONTAINS '95 mg'")).firstMatch.exists)
        XCTAssertTrue(summary.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Bedtime'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["Model details"].exists)

        let firstDrink = app.buttons["timeline-drink-0"]
        for _ in 0..<4 where !firstDrink.isHittable { app.swipeUp() }
        XCTAssertTrue(firstDrink.exists)
        firstDrink.tap()
        XCTAssertTrue(app.otherElements["timeline-selected-drink-summary"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["timeline-clear-drink-selection"].exists)
        app.buttons["timeline-clear-drink-selection"].tap()

        let alertnessButton = timelineModeButton("Alertness")
        for _ in 0..<6 where !alertnessButton.isHittable { app.swipeDown() }
        XCTAssertTrue(alertnessButton.exists)
        alertnessButton.tap()
        XCTAssertEqual(cardTitle.label, "Modeled alertness · 24 hours")
        XCTAssertTrue(curve.label.hasPrefix("Modeled alertness, 24 hours."))
        XCTAssertTrue(curve.label.contains("Modeled."))
        XCTAssertTrue(summary.exists)
        XCTAssertTrue(summary.staticTexts.containing(
            NSPredicate(format: "label CONTAINS 'Alertness estimate' AND label CONTAINS '/100'")
        ).firstMatch.exists)
        XCTAssertFalse(summary.staticTexts.containing(NSPredicate(format: "label CONTAINS '%'")).firstMatch.exists)
        let outlook = app.descendants(matching: .any)["assistant-energy-outlook"].firstMatch
        XCTAssertTrue(outlook.waitForExistence(timeout: 3))
        XCTAssertTrue(outlook.label.contains("Modeled alertness"))
    }
}
