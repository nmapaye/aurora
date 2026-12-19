import XCTest

/// Synthetic iPhone end-to-end checks for the caffeine serving workflow:
/// catalog discovery & preset creation, applying a serving to an editable
/// draft without auto-logging until Save, pin/hide/reorder without altering
/// saved history, and saved-history search/drink filters and empty states.
///
/// Always launches with `-AuroraUITestReset` so no live/private records are ever
/// loaded. Runs at both default and largest accessibility text sizes.
final class ServingWorkflowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "Serving workflow UI test targets iPhone.")
        continueAfterFailure = false
    }

    func testServingWorkflowDefaultText() {
        runServingWorkflow(extraArguments: [], label: "default")
    }

    func testServingWorkflowLargestText() {
        runServingWorkflow(
            extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"],
            label: "largest"
        )
    }

    // MARK: - Core Workflow

    private func runServingWorkflow(extraArguments: [String], label: String) {
        app = XCUIApplication()
        app.launchArguments = ["-AuroraUITestReset"] + extraArguments
        app.launch()

        finishSetup()

        // 1. Discover & create a catalog serving via the release Log caffeine entry point.
        tapWhenReady(app.buttons["assistant-quick-Log caffeine"])
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 10))
        let manageServings = app.buttons["assistant-manage-servings"]
        revealInConversation(manageServings)
        manageServings.tap()

        XCTAssertTrue(app.navigationBars["Servings & Shortcuts"].waitForExistence(timeout: 10))
        let newServing = app.buttons["servings-new-button"]
        revealInSheet(newServing)
        newServing.tap()

        XCTAssertTrue(app.navigationBars["New Serving"].waitForExistence(timeout: 10))
        XCTAssertTrue(self.label(containing: "Searches Aurora’s offline caffeine catalog, not your saved history.").waitForExistence(timeout: 5))

        let catalogSearch = app.textFields["serving-catalog-search"]
        enter("zzznomatch\n", into: catalogSearch)
        XCTAssertEqual(catalogSearch.value as? String, "zzznomatch")
        XCTAssertTrue(self.label(containing: "No catalog entries match “zzznomatch”.").waitForExistence(timeout: 5))

        replaceText(in: catalogSearch, with: "Celsius\n")
        let celsiusMatch = catalogMatchElement()
        revealInSheet(celsiusMatch)
        celsiusMatch.tap()

        // The fixed-servings note sits above the amount. The form only keeps
        // rows near the screen, so check it before scrolling down past it.
        let fixedServings = self.label(containing: "fixed servings only")
        for _ in 0..<8 where !(fixedServings.exists && fixedServings.isHittable) {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68)).press(
                forDuration: 0.05,
                thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                withVelocity: .slow,
                thenHoldForDuration: 0.05
            )
        }
        XCTAssertTrue(fixedServings.exists, "Expected the fixed-servings note for Celsius")

        let calculatedMg = app.descendants(matching: .any)["serving-calculated-mg"].firstMatch
        revealInSheet(calculatedMg)
        XCTAssertTrue(self.label(containing: "200 mg").waitForExistence(timeout: 5))
        attachScreenshot("\(label) · 01-new-serving-catalog")

        tapWhenReady(app.buttons["serving-editor-save"])
        XCTAssertTrue(app.navigationBars["Servings & Shortcuts"].waitForExistence(timeout: 10))
        XCTAssertTrue(self.label(containing: "Celsius Energy Drink").waitForExistence(timeout: 5))

        // 2. Apply the saved serving to an editable draft; verify no record exists until explicit Save.
        tapWhenReady(app.buttons["servings-done"])
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 10))

        let savedChip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'assistant-drink-serving:'")).firstMatch
        XCTAssertTrue(savedChip.waitForExistence(timeout: 5))
        revealInConversation(manageServings)
        assertFitsViewport(manageServings)
        revealShortcut(savedChip)
        attachScreenshot("\(label) · 02-shortcuts-entry-point")
        savedChip.tap()

        let amountField = app.textFields["assistant-dose-amount"]
        let sourceField = app.textFields["assistant-dose-source"]
        let sourceLine = app.descendants(matching: .any)["assistant-dose-source-line"].firstMatch
        revealInConversation(amountField)
        XCTAssertEqual(amountField.value as? String, "200")
        revealInConversation(sourceField)
        XCTAssertEqual(sourceField.value as? String, "Celsius Energy Drink")
        revealInConversation(sourceLine)
        XCTAssertTrue(sourceLine.label.contains("Manufacturer"), sourceLine.label)

        XCTAssertFalse(app.buttons["assistant-undo"].exists, "Applying a serving must not auto-log a record")
        XCTAssertFalse(app.staticTexts["Caffeine saved"].exists)

        // Check saved history via release entry point before saving: still empty.
        tapWhenReady(app.buttons["assistant-history"])
        tapWhenReady(app.buttons["records-caffeine"])
        XCTAssertTrue(app.navigationBars["Caffeine History"].waitForExistence(timeout: 10))
        XCTAssertTrue(self.label(containing: "0 entries").waitForExistence(timeout: 5))
        XCTAssertTrue(self.label(containing: "No caffeine logged yet.").exists)
        app.navigationBars["Caffeine History"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Your Records"].waitForExistence(timeout: 5))
        app.navigationBars["Your Records"].buttons["Done"].tap()

        XCTAssertTrue(amountField.waitForExistence(timeout: 5))
        revealInConversation(amountField)
        revealInConversation(sourceField)
        attachScreenshot("\(label) · 03-editable-draft-applied")

        // Edit the draft amount manually -> provenance reverts to manual, still unsaved until Save.
        revealInConversation(amountField)
        replaceText(in: amountField, with: "180", dismissWithDone: true)
        XCTAssertEqual(amountField.value as? String, "180")
        // A hand-edited draft has no source to cite, so the line goes away.
        XCTAssertTrue(sourceLine.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assistant-undo"].exists)

        let saveDose = app.buttons["assistant-dose-save"]
        revealInConversation(saveDose)
        saveDose.tap()
        XCTAssertTrue(app.staticTexts["Caffeine saved"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["assistant-undo"].exists)

        // Log a second distinct drink using a built-in shortcut so history filters have two drinks.
        tapWhenReady(app.buttons["assistant-quick-Log caffeine"])
        let espressoChip = app.buttons["assistant-drink-espresso"]
        revealShortcut(espressoChip)
        espressoChip.tap()
        revealInConversation(amountField)
        XCTAssertEqual(amountField.value as? String, "60")
        revealInConversation(sourceField)
        XCTAssertEqual(sourceField.value as? String, "Espresso")
        revealInConversation(saveDose)
        saveDose.tap()
        XCTAssertTrue(app.staticTexts["Caffeine saved"].waitForExistence(timeout: 10))

        // 3. Pin, reorder, and hide shortcuts without altering recorded history.
        tapWhenReady(app.buttons["assistant-quick-Log caffeine"])
        revealInConversation(manageServings)
        manageServings.tap()
        XCTAssertTrue(app.navigationBars["Servings & Shortcuts"].waitForExistence(timeout: 10))

        let pinEspresso = app.buttons["serving-pin-espresso"]
        revealInSheet(pinEspresso)
        pinEspresso.tap()

        let pinSavedServing = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'serving-pin-serving:'")).firstMatch
        revealInSheet(pinSavedServing, search: .up)
        pinSavedServing.tap()

        let moveDownEspresso = app.buttons["serving-move-down-espresso"]
        let moveUpEspresso = app.buttons["serving-move-up-espresso"]
        revealInSheet(moveDownEspresso, search: .up)
        XCTAssertTrue(moveDownEspresso.isEnabled)
        XCTAssertFalse(moveUpEspresso.isEnabled)
        moveDownEspresso.tap()
        XCTAssertTrue(moveUpEspresso.waitForExistence(timeout: 5))
        XCTAssertTrue(moveUpEspresso.isEnabled)
        XCTAssertFalse(moveDownEspresso.isEnabled)

        let hideEnergy = app.buttons["serving-hide-builtin-energy"]
        revealInSheet(hideEnergy)
        hideEnergy.tap()
        let restoreEnergy = app.buttons["serving-restore-builtin-energy"]
        XCTAssertTrue(restoreEnergy.waitForExistence(timeout: 5))

        // Scroll back to Pinned Order before capturing the sheet screenshot.
        revealInSheet(moveUpEspresso, search: .up)
        attachScreenshot("\(label) · 04-servings-pin-reorder-hide")

        tapWhenReady(app.buttons["servings-done"])
        XCTAssertTrue(amountField.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["assistant-drink-energy"].exists, "Hidden built-in shortcut must disappear from the bar")
        XCTAssertTrue(savedChip.waitForExistence(timeout: 5))
        XCTAssertTrue(espressoChip.waitForExistence(timeout: 5))
        let shortcutsStrip = app.scrollViews["assistant-serving-shortcuts"]
        if shortcutsStrip.exists {
            revealShortcut(savedChip)
            XCTAssertLessThan(savedChip.frame.minX, espressoChip.frame.minX, "Reordered pinned serving must precede Espresso")
        } else {
            revealShortcut(savedChip)
            XCTAssertLessThan(savedChip.frame.minY, espressoChip.frame.minY, "Reordered pinned serving must precede Espresso")
            revealShortcut(espressoChip)
        }

        let discard = app.buttons["assistant-discard"]
        revealInConversation(discard)
        discard.tap()

        // 4. Verify history is unaltered and search/drink filters preserve text and empty states.
        tapWhenReady(app.buttons["assistant-history"])
        tapWhenReady(app.buttons["records-caffeine"])
        XCTAssertTrue(app.navigationBars["Caffeine History"].waitForExistence(timeout: 10))
        XCTAssertTrue(self.label(containing: "2 entries").waitForExistence(timeout: 5))
        XCTAssertTrue(self.label(containing: "Searches your saved history only, not the caffeine catalog.").exists)

        let allFilter = app.buttons["history-drink-filter-all"]
        let celsiusFilter = app.buttons["history-drink-filter-named:celsius energy drink"]
        let espressoFilter = app.buttons["history-drink-filter-named:espresso"]
        XCTAssertTrue(allFilter.waitForExistence(timeout: 5))
        XCTAssertTrue(celsiusFilter.exists)
        XCTAssertTrue(espressoFilter.exists)

        let filterStrip = app.scrollViews["history-drink-filter-strip"]
        if filterStrip.exists {
            revealInSheet(filterStrip, search: .up)
            assertFitsViewport(filterStrip)
            revealHorizontally(espressoFilter, in: filterStrip)
            assertFitsViewport(espressoFilter)
        } else {
            revealInSheet(allFilter, search: .up)
            assertFitsViewport(allFilter)
            revealInSheet(celsiusFilter)
            assertFitsViewport(celsiusFilter)
            revealInSheet(espressoFilter)
            assertFitsViewport(espressoFilter)
        }

        espressoFilter.tap()
        XCTAssertTrue(self.label(containing: "1 entry").waitForExistence(timeout: 5))
        let espressoFilteredRow = self.label(containing: "60 mg · Espresso")
        revealInSheet(espressoFilteredRow)
        XCTAssertTrue(espressoFilteredRow.exists)
        XCTAssertFalse(self.label(containing: "180 mg · Celsius Energy Drink").exists)

        let searchField = app.searchFields.firstMatch
        revealInSheet(searchField, search: .up)
        enter("Bang\n", into: searchField)
        dismissKeyboardIfPresent()
        XCTAssertEqual(searchField.value as? String, "Bang")
        XCTAssertTrue(self.label(containing: "0 entries").waitForExistence(timeout: 5))
        let emptyEspresso = self.label(containing: "No “Espresso” entries match “Bang”.")
        // At the largest text size the empty message can start below the
        // fold, where the list hasn't drawn it yet. Scroll to it first.
        revealInSheet(emptyEspresso)
        XCTAssertTrue(emptyEspresso.exists)
        let clearFilters = app.buttons["history-empty-clear-filters"]
        XCTAssertTrue(clearFilters.exists)
        revealInSheet(clearFilters)
        assertFitsViewport(clearFilters)
        attachScreenshot("\(label) · 05-history-filter-empty-state")

        if filterStrip.exists {
            revealInSheet(filterStrip, search: .up)
            revealHorizontally(allFilter, in: filterStrip)
        } else {
            revealInSheet(allFilter, search: .up)
        }
        allFilter.tap()
        XCTAssertEqual(searchField.value as? String, "Bang", "Switching drink filter must preserve search text")
        XCTAssertTrue(self.label(containing: "No saved entries match “Bang”.").waitForExistence(timeout: 5))

        revealInSheet(clearFilters)
        clearFilters.tap()
        XCTAssertTrue(self.label(containing: "2 entries").waitForExistence(timeout: 5))
        let celsiusRow = self.label(containing: "180 mg · Celsius Energy Drink")
        revealInSheet(celsiusRow)
        XCTAssertTrue(celsiusRow.exists)
        let espressoRestoredRow = self.label(containing: "60 mg · Espresso")
        revealInSheet(espressoRestoredRow)
        XCTAssertTrue(espressoRestoredRow.exists)
        revealInSheet(self.label(containing: "2 entries"), search: .up)
        attachScreenshot("\(label) · 06-history-restored")
    }

    // MARK: - Helpers

    private func finishSetup() {
        let skipStory = app.buttons["onboarding-skip-story"]
        tapWhenReady(skipStory, timeout: 15)
        let skipAll = app.buttons["setup-skip-all"]
        if !skipAll.waitForExistence(timeout: 5), skipStory.exists {
            tapWhenReady(skipStory)
        }
        tapWhenReady(skipAll)
        let finish = app.buttons["setup-finish"]
        if !finish.waitForExistence(timeout: 5), skipAll.exists {
            tapWhenReady(skipAll)
        }
        tapWhenReady(finish)
        if !app.textFields["assistant-composer"].waitForExistence(timeout: 5), finish.exists {
            tapWhenReady(finish)
        }
        XCTAssertTrue(app.textFields["assistant-composer"].waitForExistence(timeout: 10) || app.textViews["assistant-composer"].exists)
    }

    private func catalogMatchElement() -> XCUIElement {
        let byID = app.buttons["serving-catalog-match-mfr:celsius"]
        if byID.waitForExistence(timeout: 5) { return byID }
        let byLabel = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Celsius Energy Drink'")).firstMatch
        XCTAssertTrue(byLabel.waitForExistence(timeout: 5), "Expected Celsius catalog match")
        return byLabel
    }

    private func label(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func attachScreenshot(_ name: String) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 15) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element.identifier) did not appear within \(Int(timeout)) s")
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: timeout), .completed, "\(element.identifier) not hittable")
        element.tap()
    }

    private func focus(_ field: XCUIElement, tapEnd: Bool = false) {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        var ownsFocus = false
        for _ in 0..<4 where !ownsFocus {
            if tapEnd {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            } else {
                field.tap()
            }
            ownsFocus = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5) == .completed
        }
        XCTAssertTrue(ownsFocus, "\(field.identifier) never took keyboard focus")
    }

    private func enter(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        focus(field)
        field.typeText(text)
    }

    private func replaceText(in field: XCUIElement, with text: String, dismissWithDone: Bool = false) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        focus(field, tapEnd: true)
        let current = field.value as? String ?? ""
        if !current.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
        if dismissWithDone {
            let done = app.buttons["assistant-keyboard-done"]
            let hide = app.keyboards.buttons["Hide keyboard"]
            if done.waitForExistence(timeout: 2) && done.isHittable {
                done.tap()
            } else if hide.exists && hide.isHittable {
                hide.tap()
            } else {
                field.typeText("\n")
            }
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
    }

    private func dismissKeyboardIfPresent() {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return }
        let searchButton = keyboard.buttons["Search"]
        let hide = keyboard.buttons["Hide keyboard"]
        if searchButton.exists && searchButton.isHittable {
            searchButton.tap()
        } else if hide.exists && hide.isHittable {
            hide.tap()
        } else {
            // A downward drag from near the top could pull the history sheet
            // closed, which removed the search field on 3af88e9. Leave the
            // keyboard up instead: revealInSheet keeps targets above it.
            return
        }
        _ = keyboard.waitForNonExistence(timeout: 5)
    }

    private func assertFitsViewport(_ element: XCUIElement, minHeight: CGFloat = 44, file: StaticString = #filePath, line: UInt = #line) {
        let viewport = app.windows.firstMatch.frame
        let frame = element.frame
        XCTAssertGreaterThan(frame.width, 0, "\(element.identifier) width must be positive: \(frame)", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.width, viewport.width, "\(element.identifier) exceeds viewport width \(viewport.width): \(frame)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.minX, viewport.minX - 0.5, "\(element.identifier) overflows leading edge: \(frame)", file: file, line: line)
        XCTAssertLessThanOrEqual(frame.maxX, viewport.maxX + 0.5, "\(element.identifier) overflows trailing edge: \(frame)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, minHeight - 0.5, "\(element.identifier) below minimum touch target: \(frame)", file: file, line: line)
    }

    private func revealShortcut(_ chip: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(chip.waitForExistence(timeout: 5), file: file, line: line)
        let shortcutsStrip = app.scrollViews["assistant-serving-shortcuts"]
        if shortcutsStrip.exists {
            revealInConversation(shortcutsStrip)
            assertFitsViewport(shortcutsStrip, file: file, line: line)
            revealHorizontally(chip, in: shortcutsStrip)
            XCTAssertTrue(chip.isHittable, "\(chip.identifier) not hittable after horizontal reveal: \(chip.frame)", file: file, line: line)
            assertFitsViewport(chip, file: file, line: line)
        } else {
            revealInConversation(chip)
            assertFitsViewport(chip, file: file, line: line)
        }
    }

    private func revealInConversation(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), element.debugDescription)
        let window = app.windows.firstMatch
        let navigation = app.navigationBars.firstMatch
        let strip = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        let composer = app.textFields["assistant-composer"]

        func clear() -> Bool {
            let ceiling = navigation.exists ? navigation.frame.maxY + 8 : window.frame.minY + 8
            var floor = window.frame.maxY - 8
            if strip.exists { floor = min(floor, strip.frame.minY - 8) }
            if composer.exists { floor = min(floor, composer.frame.minY - 8) }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists { floor = min(floor, keyboard.frame.minY - 8) }
            return element.isHittable
                && element.frame.minY >= ceiling
                && element.frame.maxY <= floor
                && element.frame.minX >= window.frame.minX - 0.5
                && element.frame.maxX <= window.frame.maxX + 0.5
        }

        for _ in 0..<14 where !clear() {
            let ceiling = navigation.exists ? navigation.frame.maxY + 8 : window.frame.minY + 8
            var floor = window.frame.maxY - 8
            if strip.exists { floor = min(floor, strip.frame.minY - 8) }
            if composer.exists { floor = min(floor, composer.frame.minY - 8) }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists { floor = min(floor, keyboard.frame.minY - 8) }

            let startY: CGFloat
            let endY: CGFloat
            if element.frame.minY < ceiling {
                startY = 0.38
                endY = 0.68
            } else if element.frame.maxY > floor {
                startY = 0.68
                endY = 0.38
            } else {
                break
            }
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY)).press(
                forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY)),
                withVelocity: .slow,
                thenHoldForDuration: 0.05
            )
        }
        XCTAssertTrue(clear(), "Could not reveal \(element.identifier) in conversation: \(element.frame)")
    }

    private enum ScrollSearchDirection { case down, up }

    private func revealInSheet(_ element: XCUIElement, search direction: ScrollSearchDirection = .down) {
        _ = element.waitForExistence(timeout: 2)
        let window = app.windows.firstMatch
        let navigation = app.navigationBars.firstMatch

        func clear() -> Bool {
            guard element.exists else { return false }
            let ceiling = navigation.exists ? navigation.frame.maxY + 8 : window.frame.minY + 48
            let keyboard = app.keyboards.firstMatch
            let floor = (keyboard.exists ? min(window.frame.maxY, keyboard.frame.minY) : window.frame.maxY) - 16
            return element.isHittable && element.frame.minY >= ceiling && element.frame.maxY <= floor
        }

        for _ in 0..<20 where !clear() {
            let ceiling = navigation.exists ? navigation.frame.maxY + 8 : window.frame.minY + 48
            let scrollUp: Bool
            if !element.exists {
                scrollUp = direction == .up
            } else {
                scrollUp = element.frame.minY <= ceiling
            }
            // Start drag inside list body so sheet pull-to-dismiss isn't triggered.
            let startY: CGFloat = scrollUp ? 0.42 : 0.68
            let endY: CGFloat = scrollUp ? 0.68 : 0.42
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: startY)).press(
                forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: endY)),
                withVelocity: .slow,
                thenHoldForDuration: 0.05
            )
        }
        XCTAssertTrue(element.exists && clear(), "Could not reveal \(element.identifier) in sheet: \(element.frame)")
    }

    private func revealHorizontally(_ element: XCUIElement, in container: XCUIElement) {
        for _ in 0..<8 {
            let frame = container.frame
            let elementFrame = element.frame
            if elementFrame.minX >= frame.minX + 4 && elementFrame.maxX <= frame.maxX - 4 && element.isHittable { break }
            let rawDelta = (elementFrame.midX - frame.midX) / max(1, frame.width)
            let clamped = min(0.6, max(-0.6, rawDelta))
            let delta = abs(clamped) < 0.2 ? (clamped >= 0 ? 0.2 : -0.2) : clamped
            let start = delta > 0 ? 0.85 : 0.15
            container.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5)).press(
                forDuration: 0.05,
                thenDragTo: container.coordinate(withNormalizedOffset: CGVector(dx: start - delta, dy: 0.5)),
                withVelocity: .slow,
                thenHoldForDuration: 0.05
            )
        }
    }
}
