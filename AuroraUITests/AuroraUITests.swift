import XCTest

final class AuroraUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AuroraUITestReset"]
        app.launch()
    }
    /// Skips the story and the optional setup questions without requesting
    /// Health or calendar access, then finishes.
    private func finishSetup() {
        let skipStory = app.buttons["onboarding-skip-story"]
        tapWhenReady(skipStory, timeout: 15)
        let skipAll = app.buttons["setup-skip-all"]
        // CI's iPad (run 47701184407) dropped this tap, so Skip to the end
        // never appeared. The story's Skip only shows on the story, so a
        // second tap can't skip anything else.
        if !skipAll.waitForExistence(timeout: 5), skipStory.exists {
            attachScreenshot("First Skip story tap was ignored")
            tapWhenReady(skipStory)
        }
        tapWhenReady(skipAll)
        let finish = app.buttons["setup-finish"]
        // CI's iPhone once ignored this tap at the button's centre, leaving
        // the name question on screen. Skip only shows before the last step,
        // so tapping it again can never skip past Finish.
        if !finish.waitForExistence(timeout: 5), skipAll.exists {
            attachScreenshot("First Skip to the end tap was ignored")
            tapWhenReady(skipAll)
        }
        tapWhenReady(finish)
        // CI's iPad once dropped this tap while the finish controls were
        // still animating in, leaving setup on screen; tap it again then.
        if !app.textFields["assistant-composer"].waitForExistence(timeout: 5), finish.exists {
            tapWhenReady(finish)
        }
        XCTAssertTrue(app.textFields["assistant-composer"].waitForExistence(timeout: 10) || app.textViews["assistant-composer"].exists)
    }
    /// Kept for visual review; not an assertion.
    private func attachScreenshot(_ name: String) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }
    /// 15 s by default: on capacity-starved CI Macs (Dec 2026) a ready control
    /// took longer than 5 s to report hittable. A ready control still taps at once.
    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 15) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element.identifier) did not appear within \(Int(timeout)) s")
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
        if XCTWaiter.wait(for: [hittable], timeout: timeout) != .completed {
            // One line, so CI's log shows what was in the way.
            let systemAlerts = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.count
            XCTFail("\(element.identifier) not hittable within \(Int(timeout)) s; frame \(element.frame), app alerts \(app.alerts.count), system alerts \(systemAlerts)")
            return
        }
        element.tap()
    }
    /// Taps a field and types once it really has keyboard focus. On a large
    /// iPad the keyboard appearing and the quick actions hiding move the
    /// layout under the tap, so a single tap can land beside the field.
    private func enter(_ text: String, into field: XCUIElement) {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        // A field just above the composer can sit partly under its bar, and a
        // tap there focuses the composer instead. Drag the conversation a
        // fixed distance until the field is clear of it.
        let composer = app.textFields["assistant-composer"]
        for _ in 0..<4 where composer.exists && field.frame.maxY > composer.frame.minY - 24 {
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)),
                withVelocity: .slow, thenHoldForDuration: 0.05)
        }
        var ownsFocus = false
        for _ in 0..<4 where !ownsFocus {
            field.tap()
            ownsFocus = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: field)], timeout: 5) == .completed
        }
        // Typing into a field without focus throws away the reason; say which field.
        XCTAssertTrue(ownsFocus, "\(field.identifier) never took keyboard focus")
        field.typeText(text)
    }
    /// Drags the conversation a fixed distance at a time toward `element`
    /// until `isClear` holds. Content above the visible area is brought down
    /// and content below it brought up, so a drag that goes too far is
    /// undone by the next one instead of carrying the element off screen.
    private func dragConversation(toward element: XCUIElement, tries: Int = 12, until isClear: () -> Bool) {
        let window = app.windows.firstMatch
        for _ in 0..<tries where !isClear() {
            let navigation = app.navigationBars.firstMatch
            let top = navigation.exists ? navigation.frame.maxY : window.frame.minY
            let bringDown = !element.exists || element.frame.minY < top + 8
            let from: CGFloat = bringDown ? 0.2 : 0.4
            let to: CGFloat = bringDown ? 0.4 : 0.2
            // In the margin beside the cards: a press on a chart selects a
            // value there and the conversation doesn't scroll.
            let margin = min(0.5, 10 / max(window.frame.width, 1))
            window.coordinate(withNormalizedOffset: CGVector(dx: margin, dy: from)).press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: margin, dy: to)),
                withVelocity: .slow, thenHoldForDuration: 0.05
            )
        }
    }

    private func tapQuick(_ label: String) {
        let button = app.buttons["assistant-quick-" + label]
        // Only four quick actions remain; others are the same request typed.
        if !button.waitForExistence(timeout: 3) { request(label); return }
        let strip = app.scrollViews["assistant-quick-actions"]
        // The quick actions are a fixed row of tiles now; no scrolling needed.
        guard strip.exists else { button.tap(); return }
        for _ in 0..<5 {
            let frame = strip.frame
            let center = button.frame.midX
            if center > frame.minX + 12 && center < frame.maxX - 12 { break }
            let delta = min(0.65, max(-0.65, (center - frame.midX) / frame.width))
            let start = delta > 0 ? 0.85 : 0.15
            strip.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5)).press(forDuration: 0.1,
                thenDragTo: strip.coordinate(withNormalizedOffset: CGVector(dx: start - delta, dy: 0.5)))
        }
        button.tap()
    }
    /// A relaunch shows the welcome, which ends by itself after a few
    /// seconds. Wait it out rather than tapping it: on a slow runner it can
    /// end between being found and being tapped. Tap-to-skip has its own test.
    private func dismissWelcome() {
        let welcome = app.descendants(matching: .any)["welcome"]
        if welcome.waitForExistence(timeout: 5) {
            XCTAssertTrue(welcome.waitForNonExistence(timeout: 15))
        }
    }
    /// Apple Health lives in Aurora settings, not the quick actions.
    private func openAppleHealth() {
        tapWhenReady(app.buttons["assistant-settings"], timeout: 10)
        tapWhenReady(app.buttons["assistant-apple-health"])
    }
    func testAppleHealthConnectionIsReachableWithoutRequestingAccess() {
        finishSetup()
        openAppleHealth()
        XCTAssertTrue(app.staticTexts["assistant-health-disclosure"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["assistant-health-connect"].exists)
        app.buttons["assistant-health-done"].tap()
        XCTAssertTrue(app.navigationBars["Aurora Settings"].waitForExistence(timeout: 5))
    }

    func testHealthChoicesRemainReachableAtLargestTextWithoutRequestingAccess() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        finishSetup()
        openAppleHealth()
        XCTAssertTrue(app.staticTexts["assistant-health-disclosure"].waitForExistence(timeout: 5))
        let titles = ["readSleep": "Read sleep", "readCaffeine": "Read caffeine", "writeCaffeine": "Add my caffeine to Health", "backgroundUpdates": "Update in the background"]
        for choice in ["readSleep", "readCaffeine", "writeCaffeine", "backgroundUpdates"] {
            let control = app.switches["assistant-health-" + choice]
            XCTAssertTrue(control.exists)
            // The stacked layout hides the visual title; the switch still announces it.
            XCTAssertEqual(control.label, titles[choice])
            func reachable() -> Bool {
                if control.isEnabled { return control.isHittable }
                // The switch's label carries its description, so at the
                // largest text one row can be taller than the screen. A
                // disabled row counts once it shows below the bar.
                let shown = app.frame.insetBy(dx: 0, dy: 100)
                return control.frame.intersects(shown) && control.frame.minY < shown.maxY - 44
            }
            // Short drags toward the switch: on iPad the sheet is small at the
            // largest text, and a full swipe scrolled past it to the end.
            let window = app.windows.firstMatch
            for _ in 0..<24 where !reachable() {
                let up = control.frame.midY > window.frame.midY
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.6 : 0.4)).press(
                    forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.45 : 0.55)),
                    withVelocity: .slow, thenHoldForDuration: 0.05)
            }
            XCTAssertTrue(reachable(), choice + " must be reachable by scrolling")
            XCTAssertEqual(control.value as? String, "0", "Inspection must not enable Health access")
        }
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Health choices at largest text"
        capture.lifetime = .keepAlways
        add(capture)
        app.buttons["assistant-health-done"].tap()
        XCTAssertTrue(app.buttons["assistant-send"].waitForExistence(timeout: 5))
    }

    func testFullEraseReturnsToSetupAcrossRelaunch() {
        finishSetup()
        tapQuick("Log caffeine")
        app.buttons["assistant-settings"].tap()
        XCTAssertTrue(app.navigationBars["Aurora Settings"].waitForExistence(timeout: 5))
        let records = app.buttons["assistant-record-settings"]
        for _ in 0..<8 where !records.isHittable { app.swipeUp() }
        XCTAssertTrue(records.isHittable)
        records.tap()
        let erase = app.buttons["erase-all-local-data"]
        for _ in 0..<8 where !erase.isHittable { app.swipeUp() }
        XCTAssertTrue(erase.isHittable)
        erase.tap()
        XCTAssertTrue(app.alerts["Erase All Local Aurora Data?"].waitForExistence(timeout: 3))
        app.alerts.buttons["Erase All Local Data"].tap()
        XCTAssertTrue(app.buttons["onboarding-skip-story"].waitForExistence(timeout: 5))
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.buttons["onboarding-skip-story"].waitForExistence(timeout: 10))
    }

    func testStoryLeadsIntoSetupThatSkipsEachStepAndResumesAfterRelaunch() {
        let next = app.buttons["story-continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 15))
        attachScreenshot("First story scene")
        next.tap(); next.tap()
        XCTAssertTrue(app.buttons["Begin setup"].waitForExistence(timeout: 5))
        next.tap()
        let field = app.textFields["setup-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Sam")
        tapWhenReady(app.buttons["setup-next"])
        XCTAssertTrue(app.staticTexts["setup-question-sleepTarget"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["setup-next"])
        XCTAssertTrue(app.staticTexts["setup-question-health"].waitForExistence(timeout: 5))
        // Inspecting Health choices requests nothing.
        for choice in ["readSleep", "readCaffeine", "writeCaffeine"] where app.switches["setup-health-" + choice].exists {
            XCTAssertEqual(app.switches["setup-health-" + choice].value as? String, "0")
        }
        app.terminate(); app.launchArguments = []; app.launch()
        // Resumes at Health with the earlier answer kept; no story again.
        XCTAssertTrue(app.staticTexts["setup-question-health"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["onboarding-skip-story"].exists)
        XCTAssertTrue(app.staticTexts["You: Sam"].exists)
        // The target was confirmed with Continue, so it is shown as the person's answer.
        XCTAssertTrue(app.staticTexts["You: 8 hours"].exists)
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-calendar"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-wakeReminders"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["setup-skip"])
        tapWhenReady(app.buttons["setup-finish"])
        XCTAssertTrue(app.buttons["assistant-send"].waitForExistence(timeout: 10))
    }

    func testWakeRemindersChosenInSetupShowInTranscriptAndSettings() {
        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        for step in ["sleepTarget", "health", "calendar", "wakeReminders"] {
            tapWhenReady(app.buttons["setup-skip"])
            XCTAssertTrue(app.staticTexts["setup-question-" + step].waitForExistence(timeout: 5))
        }
        XCTAssertTrue(app.staticTexts["wake-preview"].exists)
        // Nothing is chosen for the person: no time is selected and the
        // primary action waits for a pick.
        XCTAssertFalse(app.buttons["wake-offset-60"].isSelected)
        XCTAssertFalse(app.buttons["setup-next"].isEnabled)
        tapWhenReady(app.buttons["wake-offset-60"])
        tapWhenReady(app.buttons["wake-offset-120"])
        tapWhenReady(app.buttons["setup-next"])
        // Notification permission is asked only now, after the explicit choice.
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        XCTAssertTrue(app.staticTexts["You: 1h and 2h after waking"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["setup-finish"])
        tapWhenReady(app.buttons["assistant-settings"], timeout: 10)
        let entry = app.buttons["assistant-wake-reminders"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        XCTAssertTrue(entry.label.contains("+1h, +2h"))
    }

    #if AURORA_RESEARCH_KSS && AURORA_RESEARCH_CAFFEINE
    /// Debug builds that pass both research flags only: both research models
    /// side by side, reached from Developer settings. With no records both
    /// refuse; nothing is imputed. Off by default, so absent from normal CI.
    func testDebugResearchModelsShowBothModelsSideBySide() {
        finishSetup()
        tapWhenReady(app.buttons["assistant-settings"], timeout: 10)
        let entry = app.buttons["developer-research-models"]
        for _ in 0..<8 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        XCTAssertTrue(app.navigationBars["Research Models"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Three-Process Model · KSS 1–9"].waitForExistence(timeout: 5))
        let ump = app.staticTexts["Unified Model of Performance · PVT lapses"]
        for _ in 0..<6 where !ump.exists { app.swipeUp() }
        XCTAssertTrue(ump.exists)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Refused'")).firstMatch.exists)
    }
    #endif

    func testSkipToEndShowsNoAnswersForQuestionsNotAsked() {
        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        tapWhenReady(app.buttons["setup-skip-all"])
        XCTAssertTrue(app.buttons["setup-finish"].waitForExistence(timeout: 5))
        for step in ["name", "sleepTarget", "health", "calendar", "wakeReminders"] {
            XCTAssertFalse(app.staticTexts["setup-question-" + step].exists, step + " was never asked")
        }
        XCTAssertFalse(app.staticTexts["You: 8 hours"].exists)
        XCTAssertFalse(app.staticTexts["You: Not now"].exists)
    }

    func testSleepTargetNotNowKeepsTheSettingAsAuroraNote() {
        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-sleepTarget"].waitForExistence(timeout: 5))
        // Change the shown value, then decline: the stored target stays.
        app.steppers["setup-sleep-target"].buttons.element(boundBy: 1).tap()
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-health"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["You: Not now"].exists)
        XCTAssertTrue(app.staticTexts["setup-retained-sleepTarget"].exists)
        XCTAssertTrue(app.staticTexts["setup-retained-sleepTarget"].label.contains("8 hours"))
        XCTAssertFalse(app.staticTexts["You: 8 hours"].exists)
        XCTAssertFalse(app.staticTexts["You: 8.5 hours"].exists)
    }

    func testHealthSetupAtLargestTextRequestsNothing() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-sleepTarget"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["setup-skip"])
        XCTAssertTrue(app.staticTexts["setup-question-health"].waitForExistence(timeout: 5))
        for choice in ["readSleep", "readCaffeine", "writeCaffeine"] {
            let control = app.switches["setup-health-" + choice]
            XCTAssertTrue(control.exists)
            XCTAssertEqual(control.value as? String, "0", "Inspection must not enable Health access")
        }
        XCTAssertTrue(app.buttons["setup-skip"].exists)
        attachScreenshot("Health setup at largest text")
    }

    func testWelcomeGreetsByNameAndATapSkipsAtOnce() {
        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        let field = app.textFields["setup-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Sam")
        tapWhenReady(app.buttons["setup-next"])
        tapWhenReady(app.buttons["setup-skip-all"])
        tapWhenReady(app.buttons["setup-finish"])
        app.terminate(); app.launchArguments = ["-AuroraWelcomeHold"]; app.launch()
        let welcome = app.descendants(matching: .any)["welcome"]
        XCTAssertTrue(welcome.waitForExistence(timeout: 10))
        XCTAssertTrue(welcome.label.contains("Sam"))
        XCTAssertTrue(welcome.label.contains("Ready when you are."))
        attachScreenshot("Held welcome")
        welcome.tap()
        // No dissolve to wait out: the conversation takes touches right away.
        let send = app.buttons["assistant-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 1))
        XCTAssertTrue(app.buttons["assistant-quick-Log caffeine"].isHittable)
    }

    func testDebugDesignGalleryUsesNativeSyntheticFixtures() {
        app.terminate(); app.launchArguments = ["-AuroraDesignGallery"]; app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["Populate sample records"].exists)
        let health = app.buttons["gallery-health-choices"]
        for _ in 0..<12 where !health.isHittable { app.swipeUp() }
        health.tap()
        XCTAssertTrue(app.switches["assistant-health-backgroundUpdates"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["assistant-health-backgroundUpdates"].label, "Update in the background")
        app.buttons["assistant-health-done"].tap()
    }

    func testConversationHomeReplacesTabs() {
        finishSetup()
        XCTAssertTrue(app.buttons["assistant-history"].exists)
        XCTAssertTrue(app.buttons["assistant-settings"].exists)
        XCTAssertEqual(app.tabBars.count, 0)
        tapQuick("How is my energy?")
        XCTAssertTrue(app.otherElements["assistant-card-energy"].waitForExistence(timeout: 5) || app.staticTexts["Your energy signals"].waitForExistence(timeout: 5))
        // No score: the card leads with the missing record, not "Unavailable".
        let missing = app.descendants(matching: .any)["assistant-energy-missing"].firstMatch
        XCTAssertTrue(missing.waitForExistence(timeout: 5))
        XCTAssertTrue(missing.label.contains("No sleep of 3 hours or more in the last 18 hours."), missing.label)
        XCTAssertFalse(app.staticTexts["Unavailable"].exists)
        XCTAssertTrue(app.buttons["Record Sleep"].exists)
        XCTAssertFalse(app.buttons["What’s recorded"].exists)
        XCTAssertFalse(app.buttons["Why This Number"].exists)
        XCTAssertFalse(app.buttons["What this means"].exists)
        let info = app.buttons["assistant-energy-info"]
        XCTAssertTrue(info.exists)
        info.tap()
        XCTAssertTrue(app.navigationBars["About Energy Signals"].waitForExistence(timeout: 5))
        app.buttons["assistant-energy-info-done"].tap()
    }
    func testEnergyCurveShowsModeledLabelsWithoutRecords() {
        finishSetup()
        tapQuick("Show my energy curve")
        XCTAssertTrue(app.staticTexts["Modeled alertness · 24 hours"].waitForExistence(timeout: 5))
        let curve = app.otherElements["assistant-energy-curve"]
        XCTAssertTrue(curve.waitForExistence(timeout: 5))
        XCTAssertTrue(curve.label.contains("Modeled."))
        let spokenValue = curve.value as? String ?? ""
        XCTAssertTrue(spokenValue.contains("Needs 3h+ sleep"), spokenValue)
        XCTAssertFalse(spokenValue.contains("/100"), spokenValue)
        // Recorded inputs are shown only when asked for.
        XCTAssertFalse(app.staticTexts["No sleep or caffeine recorded in this window."].exists)
        // The typed request leaves the keyboard up. On CI the row behind it
        // still reported hittable and in place, and the tap missed; drag the
        // keyboard away (interactive dismissal), then reach the row.
        let recorded = app.buttons["What’s recorded in this window"]
        let composer = app.textFields["assistant-composer"]
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            window().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
                forDuration: 0.05, thenDragTo: window().coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                withVelocity: .slow, thenHoldForDuration: 0.05)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        func reachable() -> Bool {
            recorded.isHittable && recorded.frame.maxY <= composer.frame.minY
                && (!keyboard.exists || recorded.frame.maxY <= keyboard.frame.minY)
        }
        for _ in 0..<6 where !reachable() { app.swipeUp() }
        XCTAssertTrue(reachable(), "Row \(recorded.frame)")
        recorded.tap()
        XCTAssertTrue(app.staticTexts["No sleep or caffeine recorded in this window."].waitForExistence(timeout: 3))
    }

    func testCheckInNeedsARatingSaveAndUndo() {
        finishSetup()
        tapQuick("Check in my energy")
        let save = app.buttons["assistant-checkin-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        for _ in 0..<6 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.staticTexts["assistant-error"].waitForExistence(timeout: 3))
        // Self-reported KSS: nine labeled points, none chosen by default.
        let rating = app.buttons["assistant-checkin-rating-4"]
        for _ in 0..<6 where !rating.isHittable { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["No rating chosen"].exists)
        rating.tap()
        XCTAssertTrue(app.staticTexts["KSS 4 · Rather alert"].waitForExistence(timeout: 3))
        for _ in 0..<6 where !save.isHittable { app.swipeUp() }
        save.tap()
        let undo = app.buttons["assistant-checkin-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        for _ in 0..<6 where !undo.isHittable { app.swipeUp() }
        undo.tap()
        XCTAssertTrue(app.staticTexts["Check-in removed"].waitForExistence(timeout: 5))
    }

    func testEnergyGalleryOffersSyntheticVariants() {
        app.terminate(); app.launchArguments = ["-AuroraDesignGallery"]; app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 10))
        // The menu picker's label includes its value ("Experience, caffeineDraft"),
        // so select it by identifier.
        let experience = app.buttons["gallery-experience"]
        XCTAssertTrue(experience.waitForExistence(timeout: 10))
        for _ in 0..<6 where !experience.isHittable { app.swipeDown() }
        XCTAssertTrue(experience.isHittable)
        experience.tap()
        let option = app.buttons["energyProjection"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        let curve = app.otherElements["assistant-energy-curve"]
        XCTAssertTrue(curve.waitForExistence(timeout: 10))
        let spokenValue = curve.value as? String ?? ""
        XCTAssertTrue(spokenValue.contains("Alertness estimate"), spokenValue)
        XCTAssertTrue(spokenValue.contains("/100"), spokenValue)
        XCTAssertFalse(spokenValue.contains("%"), spokenValue)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Energy curve gallery fixture"
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testDeclutteredGalleryCardsAndCaptures() {
        let xxxlArg = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        func launchGallery(_ kind: String, extra: [String] = []) {
            app.terminate()
            app.launchArguments = ["-AuroraDesignGallery", "-AuroraGalleryExperience", kind] + extra
            app.launch()
            XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 15))
        }
        func frameElement(_ element: XCUIElement, maxSwipes: Int = 6) {
            let bottomLimit = app.windows.firstMatch.frame.maxY - 40
            for _ in 0..<maxSwipes where !element.exists || !element.isHittable || element.frame.maxY > bottomLimit {
                app.swipeUp()
            }
        }

        // 1. Populated Energy card: compact curve + labeled Sources (>=44pt) + no 3 disclosures.
        launchGallery("energy")
        XCTAssertTrue(app.otherElements["assistant-energy-compact-curve"].waitForExistence(timeout: 10))
        let sourcesButton = app.buttons["assistant-energy-info"]
        XCTAssertTrue(sourcesButton.exists)
        XCTAssertGreaterThanOrEqual(sourcesButton.frame.height, 44)
        XCTAssertFalse(app.buttons["What’s recorded"].exists)
        XCTAssertFalse(app.buttons["Why This Number"].exists)
        XCTAssertFalse(app.buttons["What this means"].exists)
        frameElement(app.otherElements["assistant-energy-compact-curve"], maxSwipes: 3)
        attachScreenshot("Gallery energy populated")

        // 2. Populated Energy at largest accessibility text size (full-height header + chart).
        launchGallery("energy", extra: xxxlArg)
        let xxxlCurve = app.otherElements["assistant-energy-compact-curve"]
        XCTAssertTrue(xxxlCurve.waitForExistence(timeout: 10))
        frameElement(app.buttons["assistant-energy-info"], maxSwipes: 4)
        attachScreenshot("Gallery energy XXXL header")
        frameElement(xxxlCurve, maxSwipes: 10)
        attachScreenshot("Gallery energy XXXL")

        // 2b. Briefing card.
        launchGallery("briefing")
        XCTAssertTrue(app.staticTexts["Your recorded day"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["What this means"].exists)
        frameElement(app.staticTexts["Your recorded day"], maxSwipes: 3)
        attachScreenshot("Gallery briefing")

        // 2c. Trends card: full chart with units, no comparison lecture when ineligible (default + AXXXL).
        for (label, extra) in [("Gallery trends", [String]()), ("Gallery trends XXXL", xxxlArg)] {
            launchGallery("trends", extra: extra)
            XCTAssertTrue(app.segmentedControls["assistant-trend-metric"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'appears once each period has'")).firstMatch.exists)
            let caffeineChart = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH 'Caffeine intake'")).firstMatch
            XCTAssertTrue(caffeineChart.waitForExistence(timeout: 5))
            frameElement(caffeineChart, maxSwipes: 8)
            attachScreenshot(label)
        }

        // 3. Calendar card: daypart headers, compact Move menu on overlapping movable event, tap opens details (default + AXXXL).
        for (isXXXL, extra) in [(false, [String]()), (true, xxxlArg)] {
            launchGallery("calendar", extra: extra)
            XCTAssertTrue(app.buttons["Calendar connections"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Find a Later Slot"].exists)
            let dentist = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Dentist'")).firstMatch
            if dentist.waitForExistence(timeout: 5) {
                let moveMenu = app.buttons["calendar-event-actions-g-overlap"]
                if moveMenu.waitForExistence(timeout: 5) {
                    frameElement(moveMenu, maxSwipes: isXXXL ? 8 : 4)
                }
                attachScreenshot(isXXXL ? "Gallery calendar grouped XXXL" : "Gallery calendar grouped")
                if !isXXXL {
                    // Framing the Move menu can scroll the event under the navigation bar.
                    let middle = app.windows.firstMatch.frame.midY
                    for _ in 0..<4 where !dentist.isHittable && dentist.frame.minY < middle { app.swipeDown() }
                    tapWhenReady(dentist)
                    XCTAssertTrue(app.navigationBars["Event Details"].waitForExistence(timeout: 5))
                    attachScreenshot("Gallery calendar event details")
                    app.navigationBars["Event Details"].buttons["Done"].tap()
                }
            }
        }

        // 4. Caffeine form: no Manual · local time.
        launchGallery("caffeineDraft")
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Manual · local time"].exists)
        frameElement(app.buttons["assistant-dose-save"], maxSwipes: 4)
        attachScreenshot("Gallery caffeine form")

        // 5. Receipt: no Aurora's own entry, no redundant Saved boilerplate.
        launchGallery("receipt")
        XCTAssertTrue(app.staticTexts["Sample receipt"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Aurora’s own entry"].exists)
        XCTAssertFalse(app.staticTexts["Apple Health confirmed Aurora’s copy of this entry."].exists)
        frameElement(app.staticTexts["Sample receipt"], maxSwipes: 3)
        attachScreenshot("Gallery receipt")

        // 5b. Receipt with Apple Health failure cue: non-color-only badge, clear Aurora settings guidance, and live settings control (default + AXXXL).
        for (isXXXL, extra) in [(false, [String]()), (true, xxxlArg)] {
            launchGallery("receipt", extra: ["-AuroraGalleryReceiptHealth", "failed"] + extra)
            XCTAssertTrue(app.staticTexts["Sample receipt"].waitForExistence(timeout: 10))
            let healthRow = app.descendants(matching: .any)["assistant-receipt-health"].firstMatch
            XCTAssertTrue(healthRow.waitForExistence(timeout: 5))
            XCTAssertTrue(healthRow.label.contains("Not exported"))
            XCTAssertTrue(healthRow.label.contains("Aurora’s Apple Health settings"))
            let openHealth = app.buttons["assistant-receipt-health-settings"]
            XCTAssertTrue(openHealth.waitForExistence(timeout: 5))
            frameElement(openHealth, maxSwipes: isXXXL ? 8 : 4)
            attachScreenshot(isXXXL ? "Gallery receipt health failed XXXL" : "Gallery receipt health failed")
            if !isXXXL {
                tapWhenReady(openHealth)
                XCTAssertTrue(app.navigationBars["Apple Health"].waitForExistence(timeout: 5))
                app.buttons["assistant-health-done"].tap()
            }
        }

        // 6. Export picker: single button opens sheet with 5 CSV options + explicit share (default + AXXXL).
        for (isXXXL, extra) in [(false, [String]()), (true, xxxlArg)] {
            launchGallery("exports", extra: extra)
            let openExport = app.buttons["assistant-export-open"]
            XCTAssertTrue(openExport.waitForExistence(timeout: 10))
            frameElement(openExport, maxSwipes: isXXXL ? 6 : 3)
            tapWhenReady(openExport)
            let shareButton = app.buttons["assistant-export-share"]
            XCTAssertTrue(shareButton.waitForExistence(timeout: 5))
            if isXXXL {
                let sheetScroll = app.scrollViews.element(boundBy: max(0, app.scrollViews.count - 1))
                let lowerRow = app.buttons["export-option-dailyCaffeineTotals"]
                for _ in 0..<8 where !lowerRow.exists || !lowerRow.isHittable || lowerRow.frame.maxY >= shareButton.frame.minY {
                    sheetScroll.swipeUp()
                }
                XCTAssertTrue(lowerRow.exists && lowerRow.isHittable)
                XCTAssertLessThan(lowerRow.frame.maxY, shareButton.frame.minY)
                lowerRow.tap()
                XCTAssertTrue(lowerRow.isSelected)
                let selectedLabel = app.staticTexts["assistant-export-selected"]
                XCTAssertTrue(selectedLabel.waitForExistence(timeout: 5))
                XCTAssertTrue(selectedLabel.label.contains("Daily caffeine totals"))
                XCTAssertTrue(shareButton.label.contains("Daily caffeine totals"))
                XCTAssertTrue(shareButton.isHittable)
            }
            attachScreenshot(isXXXL ? "Gallery export picker XXXL" : "Gallery export picker")
            app.navigationBars["Export CSV"].buttons["Done"].tap()
            XCTAssertTrue(shareButton.waitForNonExistence(timeout: 5))
        }
    }

    /// A complete typed entry saves directly. Only the matching entry is undone.
    func testTypedDrinkSavesImmediatelyWithUndo() {
        finishSetup()
        request("1 coffee")
        XCTAssertFalse(app.buttons["assistant-dose-save"].exists)
        let undo = app.buttons["assistant-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Caffeine saved"].exists)
        attachScreenshot("Typed drink receipt")
        tapWhenReady(undo)
        let removed = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Removed that caffeine entry'")).firstMatch
        // As below: a tap CI ignored leaves Undo on the still-saved receipt.
        if !removed.waitForExistence(timeout: 3), undo.exists {
            attachScreenshot("First Undo tap was ignored")
            tapWhenReady(undo)
        }
        XCTAssertTrue(removed.waitForExistence(timeout: 5))
        XCTAssertTrue(undo.waitForNonExistence(timeout: 3), "The removed entry must not offer Undo again")
    }
    /// The quick action has no amount to save, so its entry card asks for one.
    func testCaffeineEntryNeedsAmountAndUndoRemovesOnlySavedEntry() {
        finishSetup()
        app.buttons["assistant-quick-Log caffeine"].tap()
        let amount = app.textFields["assistant-dose-amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        let save = app.buttons["assistant-dose-save"]
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        tapWhenReady(save)
        XCTAssertTrue(app.descendants(matching: .any)["assistant-amount-error"].waitForExistence(timeout: 5))
        enter("120", into: amount)
        let source = app.textFields["assistant-dose-source"]
        enter("Tea", into: source)
        // The whole-app swipe can hit the fixed quick-action strip while the
        // keyboard is open. Finish editing before tapping the reviewed draft.
        // A simulator with a connected hardware keyboard can expose an
        // offscreen keyboard preview. Send Return to the focused field
        // instead of tapping that preview's inaccessible button.
        source.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(save.isHittable)
        save.tap()
        let undo = app.buttons["assistant-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), app.debugDescription)
        tapWhenReady(undo)
        let removed = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Removed that caffeine entry'")).firstMatch
        // CI's iPhone once ignored this tap at the still button's centre;
        // the receipt stayed saved. Undo only shows on a saved receipt, so a
        // second tap can never remove a second entry.
        if !removed.waitForExistence(timeout: 3), undo.exists {
            attachScreenshot("First Undo tap was ignored")
            tapWhenReady(undo)
        }
        XCTAssertTrue(removed.waitForExistence(timeout: 5))
        XCTAssertTrue(undo.waitForNonExistence(timeout: 3), "The removed entry must not offer Undo again")
    }
    func testDraftFieldKeepsSaveAboveCollapsedComposer() {
        finishSetup()
        let quick = app.buttons["assistant-quick-Log caffeine"]
        app.buttons["assistant-quick-Log caffeine"].tap()
        let amount = app.textFields["assistant-dose-amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        let source = app.textFields["assistant-dose-source"]
        enter("Tea", into: source)
        // End on the numeric pad, which has no Return key to dismiss it.
        enter("80", into: amount)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.keys["8"].exists || keyboard.buttons["8"].exists, "Expected the numeric pad")
        // While a card field is edited the composer keeps only its own field.
        XCTAssertTrue(quick.waitForNonExistence(timeout: 5))
        let composer = app.textFields["assistant-composer"]
        XCTAssertTrue(composer.exists)

        // Scroll the conversation itself until Save sits fully between the
        // screen top and the composer above the keyboard. Each drag starts
        // in the conversation, well above the composer and keyboard, and
        // holds at its end so it moves a fixed distance without a fling.
        let save = app.buttons["assistant-dose-save"]
        let window = app.windows.firstMatch
        func saveReachable() -> Bool {
            let frame = save.frame
            // 43.5: CI measured 43.99999999999989 for the 44 pt button.
            return save.isHittable && frame.height >= 43.5 && frame.minY >= window.frame.minY
                && frame.maxY <= composer.frame.minY && frame.maxY <= keyboard.frame.minY
        }
        dragConversation(toward: save, until: saveReachable)
        // Kept for visual diagnosis whether or not the geometry passes.
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Draft Save with numeric keyboard"
        capture.lifetime = .keepAlways
        add(capture)
        XCTAssertTrue(keyboard.exists, "Save must be reachable while the numeric pad is up")
        XCTAssertTrue(saveReachable(), "Save \(save.frame) composer \(composer.frame) keyboard \(keyboard.frame)")
        XCTAssertTrue(quick.waitForNonExistence(timeout: 1))

        // Editing saved nothing; Save is the explicit step and works from here.
        XCTAssertFalse(app.buttons["assistant-undo"].exists)
        // One tap saves with the pad up (#71). On CI's iPad (run 41293549978)
        // the tap saved nothing while the amount field kept focus and the
        // software keyboard dropped to its 64 pt accessory bar, which moved
        // Save down 250 pt. No second tap. Record the geometry right before
        // the tap and the screen right after it, so a failure shows whether
        // the keyboard changed before the touch or because of it. Queries
        // after the tap run only on failure; a saved card has no Save.
        func geometry() -> String {
            let saveFrame = save.exists ? "\(save.frame)" : "gone"
            let keyboardFrame = keyboard.exists ? "\(keyboard.frame)" : "gone"
            return "Save \(saveFrame) keyboard \(keyboardFrame) amount focused \((amount.value(forKey: "hasKeyboardFocus") as? Bool) ?? false)"
        }
        let beforeTap = geometry()
        save.tap()
        let afterTapScreen = app.screenshot()
        if !app.buttons["assistant-undo"].waitForExistence(timeout: 5) {
            let touched = XCTAttachment(screenshot: afterTapScreen)
            touched.name = "Right after the first Save tap"
            touched.lifetime = .keepAlways
            add(touched)
            let collapsed = XCTAttachment(screenshot: app.screenshot())
            collapsed.name = "First Save tap did not save"
            collapsed.lifetime = .keepAlways
            add(collapsed)
            XCTFail("The first Save tap with the keyboard up must save. Before tap: \(beforeTap). Now: \(geometry()). \(app.debugDescription)")
        }
        XCTAssertTrue(app.staticTexts["Caffeine saved"].exists)
        XCTAssertFalse(save.exists)
        // The saved draft no longer has a field, so the keyboard leaves and
        // the quick actions return.
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        XCTAssertTrue(quick.isHittable)
    }
    func testOfflineChartAndNativeToolsAreReachable() {
        finishSetup()
        tapQuick("Show this week")
        XCTAssertTrue(app.staticTexts["Recorded caffeine · this week"].waitForExistence(timeout: 5))
        app.buttons["assistant-history"].tap()
        XCTAssertTrue(app.buttons["records-caffeine"].waitForExistence(timeout: 5))
        app.buttons["records-caffeine"].tap()
        XCTAssertTrue(app.navigationBars["Caffeine History"].waitForExistence(timeout: 5))
    }
    /// Screens pushed in Your records keep the system bar: sleep history
    /// opens in the same sheet, Back returns, and Done closes the sheet.
    func testRecordsScreensKeepBackAndDone() {
        finishSetup()
        app.buttons["assistant-history"].tap()
        XCTAssertTrue(app.buttons["records-sleep"].waitForExistence(timeout: 5))
        app.buttons["records-sleep"].tap()
        XCTAssertTrue(app.navigationBars["Sleep"].waitForExistence(timeout: 5))
        let data = app.buttons["sleep-data"]
        for _ in 0..<6 where !data.isHittable { app.swipeUp() }
        data.tap()
        let all = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'All sleep entries'")).firstMatch
        for _ in 0..<6 where !all.isHittable { app.swipeUp() }
        all.tap()
        XCTAssertTrue(app.navigationBars["Sleep History"].waitForExistence(timeout: 5))
        app.navigationBars["Sleep History"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Sleep"].waitForExistence(timeout: 5))
        app.navigationBars["Sleep"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Your Records"].waitForExistence(timeout: 5))
        app.navigationBars["Your Records"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["assistant-send"].waitForExistence(timeout: 5))
    }
    func testCalendarNeverWritesWithoutPreviewApproval() {
        finishSetup()
        tapQuick("Review calendar")
        let connections = app.buttons["Calendar connections"]
        XCTAssertTrue(connections.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["calendar-approve"].exists)
        tapWhenReady(connections)
        XCTAssertTrue(app.buttons["Connect Apple Calendar"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Connect Google directly"].exists)
        XCTAssertFalse(app.buttons["Reconnect Google"].exists)
    }
    func testNoAPIKeyEntryInSettings() {
        finishSetup()
        app.buttons["assistant-settings"].tap()
        // The status is behind the Intelligence row's info button.
        let info = app.buttons["About Intelligence"]
        XCTAssertTrue(info.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'No cloud model'")).firstMatch.exists)
        info.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'No cloud model'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields.containing(NSPredicate(format: "label CONTAINS[c] 'API key'")).firstMatch.exists)
    }
    func testInlineSleepSaveCreatesReceipt() {
        finishSetup()
        request("Log sleep")
        let save = app.buttons["assistant-sleep-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        // Both times start empty, so Save waits for the person's own.
        XCTAssertFalse(save.isEnabled)
        // End, then start, at the current minute; moving the start back a
        // day makes a night of just under (or exactly) 24 hours.
        tapWhenReady(app.buttons["assistant-sleep-add-end"])
        tapWhenReady(app.buttons["assistant-sleep-add-start"])
        let startDate = app.datePickers["assistant-sleep-start-date"]
        XCTAssertTrue(startDate.waitForExistence(timeout: 5))
        for _ in 0..<4 where !startDate.isHittable { app.swipeUp() }
        startDate.tap()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now)!
        if !Calendar.current.isDate(yesterday, equalTo: .now, toGranularity: .month) {
            tapWhenReady(app.buttons["Previous Month"])
        }
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US"); format.dateFormat = "MMMM d"
        tapWhenReady(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", format.string(from: yesterday))).firstMatch)
        // The calendar popover covers the card until dismissed.
        let dismiss = app.descendants(matching: .any)["PopoverDismissRegion"].firstMatch
        if dismiss.waitForExistence(timeout: 3) { dismiss.tap() }
        else { app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap() }
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let confirm = app.alerts.buttons["Save as entered"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Sleep saved"].exists)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Sleep saved"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["assistant-undo"].exists)
    }
    func testTrendsSwitchSignalsAndRange() {
        finishSetup()
        tapQuick("Show this week")
        let signals = app.segmentedControls["assistant-trend-metric"]
        XCTAssertTrue(signals.waitForExistence(timeout: 5))
        signals.buttons["Sleep"].tap()
        XCTAssertTrue(app.staticTexts["Recorded sleep · 7 days"].waitForExistence(timeout: 5))
        app.segmentedControls["assistant-trend-range"].buttons["Month"].tap()
        XCTAssertTrue(app.staticTexts["Recorded sleep · 30 days"].waitForExistence(timeout: 5))
        signals.buttons["Reaction"].tap()
        XCTAssertTrue(app.staticTexts["Recorded reaction · 30 days"].waitForExistence(timeout: 5))
    }
    /// The empty drink closes when Log sleep opens. Audit both rows while
    /// they are on screen, even if the sleep card initially covers the viewport.
    func testExpiredDrinkValuesFitWhenOpeningSleep() throws {
        finishSetup()
        request("Log caffeine")
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 5))
        request("Log sleep")
        let save = app.buttons["assistant-sleep-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(app.buttons["assistant-refresh-caffeineDraft"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["assistant-dose-save"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        func expiredRow(_ label: String) -> XCUIElement {
            let match = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", label, "Not specified")
            return app.descendants(matching: .any).matching(match).firstMatch
        }
        let amount = expiredRow("Proposed amount")
        let source = expiredRow("Source")
        let topBar = app.navigationBars.firstMatch
        let quick = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        let composer = app.textFields["assistant-composer"]
        func rowsVisible() -> Bool {
            guard amount.exists, source.exists else { return false }
            let first = amount.frame
            let second = source.frame
            let bottom = quick.exists ? quick.frame.minY : composer.frame.minY
            return !first.isEmpty && !second.isEmpty && first.minY >= topBar.frame.maxY
                && first.maxY <= second.minY && second.maxY <= bottom
        }
        dragConversation(toward: amount, until: rowsVisible)
        attachScreenshot("Expired drink amount and source after opening sleep")
        XCTAssertTrue(rowsVisible(), "Both expired drink values must be visible together")
        try app.performAccessibilityAudit(for: .textClipped)
    }

    func testExpiredDraftRequiresNewReviewAfterRelaunch() {
        finishSetup()
        app.buttons["assistant-quick-Log caffeine"].tap()
        XCTAssertTrue(app.textFields["assistant-dose-amount"].waitForExistence(timeout: 5))
        app.terminate(); app.launchArguments = []; app.launch()
        dismissWelcome()
        XCTAssertTrue(app.buttons["assistant-refresh-caffeineDraft"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["assistant-dose-save"].exists)
        app.buttons["assistant-refresh-caffeineDraft"].tap()
        XCTAssertTrue(app.buttons["assistant-dose-save"].waitForExistence(timeout: 5))
    }

    /// `settle` is how long a send may take to clear the field before a
    /// retry is considered; 0 forces the retry path.
    private func request(_ text: String, settle: TimeInterval = 2, file: StaticString = #filePath, line: UInt = #line) {
        let input = app.textFields["assistant-composer"]
        // As in enter(_:into:), the keyboard and bottom-area transition on
        // iPad can move the field under the initial tap. Acquire focus with
        // bounded fresh taps before typing; never retry typing or send a
        // partial request. A visible keyboard may belong to another field.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        // Evaluate the same attribute in the native query. Resolving the
        // field and then fetching it through KVC can consume an outer
        // waiter's whole deadline and cancel the nested AX request.
        let focusedInput = app.textFields.matching(identifier: "assistant-composer")
            .matching(focused).element
        // A focus tap can finish after the two-second focus wait. CI's iPad
        // recording shows the caret and keyboard while AX briefly reports
        // an infinite, empty frame for the entire window. Do not ask AX to
        // hit-test that frame, or re-tap a field that already owns focus.
        let appWindow = app.windows.firstMatch
        let readyForFocus = NSPredicate { _, _ in
            if focusedInput.exists { return true }
            // Resolve existence and geometry together. Separate `exists`
            // and `frame` queries consumed the five-second readiness wait
            // on CI before XCTest could even attempt a focus tap.
            // A separate isHittable query can fail inside XCTest while the
            // keyboard moves the field, even after a valid frame snapshot.
            guard let field = try? input.snapshot(), field.isEnabled,
                  let window = try? appWindow.snapshot() else { return false }
            return window.frame.composerTapOffset(for: field.frame) != nil
        }
        var ownsFocus = false
        for _ in 0..<3 {
            // Each readiness check took ~2.5 s on a loaded CI iPhone, so a
            // 5 s wait gave up after one or two checks of a ready composer.
            guard input.waitForExistence(timeout: 5),
                  XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: readyForFocus, object: input)], timeout: 10) == .completed
            else { break }
            if focusedInput.exists {
                ownsFocus = true
                break
            }
            // Re-read both frames just before the touch. Never tap through
            // an alert or accept the keyboard of a different field.
            guard app.state == .runningForeground, app.alerts.count == 0,
                  XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.count == 0,
                  let window = try? appWindow.snapshot(),
                  let field = try? input.snapshot(), field.isEnabled,
                  let offset = window.frame.composerTapOffset(for: field.frame) else { continue }
            appWindow.coordinate(withNormalizedOffset: offset).tap()
            if focusedInput.waitForExistence(timeout: 2) {
                ownsFocus = true
                break
            }
        }
        guard ownsFocus else {
            attachScreenshot("Composer focus failed")
            XCTFail("Composer did not receive keyboard focus; not typing or sending. \(input.debugDescription)",
                    file: file, line: line)
            return
        }
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
            XCTFail("request(\"\(text)\"): keyboard never appeared; not typing or sending", file: file, line: line)
            return
        }
        guard focusedInput.exists else {
            XCTFail("Composer lost focus before typing", file: file, line: line)
            return
        }
        input.typeText(text)
        // Never send a partial request. CI has lost keystrokes after typeText
        // returned (field showed "R" for "Reminders", "Show t" for "Show this
        // week"), and the app then answered the fragment. Fail here, naming
        // what the field holds, instead of timing out later on a missing card.
        let typed = NSPredicate(format: "value == %@", text)
        // Keys can also land late on a loaded simulator: run 42895134800
        // (iPhone, iteration 5) read "Sh" 6.4 s and the full text 9 s after
        // typeText returned. TypingProgress waits only while the field gains
        // characters of the request: 5 s with no new character fails, 20 s
        // in all fails, and text that isn't a prefix fails at once. No
        // partial-text match and no retyping. Once complete, one native
        // query still checks identity and the entire value together.
        let exactInput = app.textFields.matching(identifier: "assistant-composer")
            .matching(typed).element
        var progress = TypingProgress(text: text)
        let typingStarted = Date()
        var verdict: TypingProgress.Verdict?
        while verdict == nil {
            let readStart = Date().timeIntervalSince(typingStarted)
            let value: String? = (try? input.snapshot()).map { $0.value as? String ?? "" }
            verdict = progress.observe(value, readStart: readStart, readEnd: Date().timeIntervalSince(typingStarted))
            if verdict == nil { Thread.sleep(forTimeInterval: 0.25) }
        }
        guard verdict == .complete, exactInput.exists else {
            let saw = verdict == .complete ? "the field read complete but the composer query found no exact match" : progress.describe(verdict)
            XCTFail("request(\"\(text)\"): complete text was not verified; \(saw); not sending",
                    file: file, line: line)
            return
        }
        // Sending clears the field, so a re-tap can never send twice.
        SendRetry.send(text: text, input: input, send: app.buttons["assistant-send"], settle: settle)
    }
    /// `settle: 0` always reaches the retry; the old loop then re-tapped the
    /// disabled Send and left the composer focused with the keyboard up.
    func testRequestRetryLeavesTheKeyboardDown() {
        finishSetup(); request("Show this week", settle: 0)
        XCTAssertTrue(cardTitle("trends").waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), app.debugDescription)
    }
    func testExportCardOffersNativeCSVSharing() {
        finishSetup(); request("Export records")
        let open = app.buttons["assistant-export-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Sleep records CSV"].exists)
        open.tap()
        XCTAssertTrue(app.buttons["export-option-caffeineEntries"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["export-option-sleepRecords"].exists)
        XCTAssertTrue(app.buttons["export-option-reactionTests"].exists)
        XCTAssertTrue(app.buttons["export-option-energyCheckIns"].exists)
        XCTAssertTrue(app.buttons["export-option-dailyCaffeineTotals"].exists)
        app.buttons["export-option-sleepRecords"].tap()
        XCTAssertTrue(app.buttons["assistant-export-share"].exists)
        app.navigationBars["Export CSV"].buttons["Done"].tap()
    }
    func testHistoryCardProvidesSearchAndSourceFilters() {
        finishSetup(); request("History")
        XCTAssertTrue(app.textFields["assistant-history-search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["No matching records in this snapshot."].waitForExistence(timeout: 5))
    }
    func testComposerTapOffsetRejectsInvalidSnapshots() {
        let window = CGRect(x: 100, y: 200, width: 500, height: 400)
        let field = CGRect(x: 320, y: 550, width: 60, height: 20)
        let offset = window.composerTapOffset(for: field)
        XCTAssertEqual(offset?.dx, 0.5)
        XCTAssertEqual(offset?.dy, 0.9)
        XCTAssertNil(window.composerTapOffset(for: .null))
        XCTAssertNil(window.composerTapOffset(for: .zero))
        XCTAssertNil(CGRect.infinite.composerTapOffset(for: field))
        XCTAssertNil(window.composerTapOffset(for: field.offsetBy(dx: 0, dy: 60)))
        XCTAssertNil(window.composerTapOffset(for: .infinite))
        XCTAssertNil(CGRect.zero.composerTapOffset(for: field))
        XCTAssertNil(CGRect.null.composerTapOffset(for: field))
        XCTAssertNil(window.composerTapOffset(for: CGRect(x: CGFloat.nan, y: 550, width: 60, height: 20)))
        XCTAssertNil(window.composerTapOffset(for: CGRect(x: 320, y: 550, width: CGFloat.infinity, height: 20)))
        XCTAssertNil(window.composerTapOffset(for: field.offsetBy(dx: -300, dy: 0)))
    }

    func testComposerQueryRejectsAnotherFieldsFocus() {
        finishSetup(); tapQuick("Log caffeine")
        let amount = app.textFields["assistant-dose-amount"]
        enter("25", into: amount)
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        XCTAssertTrue(focused.evaluate(with: amount), "The draft field must own the keyboard for this regression")
        let composerFields = app.textFields.matching(identifier: "assistant-composer")
        XCTAssertEqual(composerFields.count, 1)
        let focusedComposer = composerFields.matching(focused).element
        XCTAssertFalse(focusedComposer.exists, "Another field's focus must not authorize composer typing")
    }
    func testComposerQueryRejectsPartialText() {
        finishSetup()
        let composerFields = app.textFields.matching(identifier: "assistant-composer")
        XCTAssertEqual(composerFields.count, 1)
        let composer = composerFields.element
        let focusedComposer = composerFields.matching(NSPredicate(format: "hasKeyboardFocus == true")).element
        tapWhenReady(composer)
        XCTAssertTrue(focusedComposer.waitForExistence(timeout: 2))
        composer.typeText("Remind")
        XCTAssertTrue(composerFields.matching(NSPredicate(format: "value == %@", "Remind")).element.waitForExistence(timeout: 5))
        XCTAssertFalse(composerFields.matching(NSPredicate(format: "value == %@", "Reminders")).element.exists,
                       "A partial request must never satisfy the complete-text guard")
    }
    /// An install that finished setup before Terms existed gets the Terms and
    /// Privacy sheet. Swiping it down does nothing; only Continue leaves, and
    /// a relaunch at the same Terms version doesn't ask again.
    func testTermsUpdateSheetNeedsContinue() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-AuroraUITestPreTermsInstall"]
        app.launch()
        let sheet = app.descendants(matching: .any)["terms-update"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20))
        XCTAssertTrue(app.navigationBars["Terms and Privacy"].exists)
        let proceed = app.buttons["terms-update-continue"]
        XCTAssertTrue(proceed.exists && proceed.isHittable)
        XCTAssertEqual(proceed.label, "Continue")
        XCTAssertTrue(app.buttons["onboarding-terms"].exists && app.buttons["onboarding-privacy"].exists)
        let top = app.navigationBars["Terms and Privacy"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        app.swipeDown()
        XCTAssertTrue(sheet.waitForExistence(timeout: 2), "A swipe must not dismiss the Terms sheet")
        XCTAssertTrue(proceed.isHittable)
        // The full Terms open from the sheet and come back to it.
        app.buttons["onboarding-terms"].tap()
        XCTAssertTrue(app.buttons["legal-done"].waitForExistence(timeout: 5))
        app.buttons["legal-done"].tap()
        XCTAssertTrue(proceed.waitForExistence(timeout: 5))
        attachScreenshot("Terms update sheet")
        proceed.tap()
        XCTAssertTrue(app.textFields["assistant-composer"].waitForExistence(timeout: 10) || app.textViews["assistant-composer"].exists)
        XCTAssertFalse(sheet.exists)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.textFields["assistant-composer"].waitForExistence(timeout: 20) || app.textViews["assistant-composer"].exists)
        XCTAssertFalse(sheet.waitForExistence(timeout: 5), "Same Terms version: not asked again")
    }

    /// At the largest text the sheet scrolls and Continue stays in the bar.
    func testTermsUpdateSheetAtLargestText() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-AuroraUITestPreTermsInstall",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["terms-update"].waitForExistence(timeout: 20))
        let proceed = app.buttons["terms-update-continue"]
        XCTAssertTrue(proceed.isHittable)
        let privacy = app.buttons["onboarding-privacy"]
        for _ in 0..<8 where !privacy.isHittable { app.swipeUp() }
        XCTAssertTrue(privacy.isHittable, "The Privacy Policy link must be reachable by scrolling")
        XCTAssertTrue(proceed.isHittable)
        attachScreenshot("Terms update sheet, largest text")
        proceed.tap()
        XCTAssertFalse(app.descendants(matching: .any)["terms-update"].waitForExistence(timeout: 3))
    }

    func testBriefingAndReminderCards() {
        finishSetup(); request("Morning briefing")
        XCTAssertTrue(app.staticTexts["Your recorded day"].waitForExistence(timeout: 5))
        request("Reminders")
        XCTAssertTrue(app.switches["Offer Useful Updates"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.switches["Cutoff Reminder"].exists)
    }
    func testReactionCardOpensTheExistingTest() {
        finishSetup(); request("Reaction test")
        let start = app.buttons["assistant-reaction-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        XCTAssertEqual(start.label, "Start 30-second test")
        start.tap()
        XCTAssertTrue(app.buttons["reaction-start"].waitForExistence(timeout: 5))
        // Full screen, not a sheet: the conversation isn't reachable behind it.
        XCTAssertFalse(app.textFields["assistant-composer"].isHittable)
        XCTAssertTrue(app.staticTexts["Wait for the cue, then tap anywhere on the screen as quickly as you can. It takes 30 seconds."].exists)
        // Before a run starts, Close leaves without asking.
        app.buttons["reaction-close"].tap()
        XCTAssertTrue(app.buttons["reaction-start"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.alerts["End Test?"].exists)
    }
    func testLargestAccessibilityTextKeepsCardsAndComposerReachable() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        finishSetup()
        // Tiles retain visible labels and accessible names, and stay
        // inside one row above the composer.
        let row = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        let caffeine = app.buttons["assistant-quick-Log caffeine"]
        XCTAssertTrue(caffeine.waitForExistence(timeout: 5) && caffeine.isHittable)
        XCTAssertEqual(caffeine.label, "Log caffeine")
        XCTAssertTrue(row.frame.insetBy(dx: -1, dy: -1).contains(caffeine.frame), "tile \(caffeine.frame) row \(row.frame)")
        XCTAssertLessThanOrEqual(row.frame.maxY, app.textFields["assistant-composer"].frame.minY)
        request("Morning briefing")
        XCTAssertTrue(app.staticTexts["Your recorded day"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["assistant-composer"].isHittable)
        XCTAssertTrue(app.buttons["assistant-send"].exists)
        request("Reminders")
        let reminder = app.switches["Cutoff Reminder"]
        for _ in 0..<6 where !reminder.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(reminder.exists)
        for _ in 0..<4 where !reminder.isHittable { app.swipeUp() }
        XCTAssertTrue(reminder.isHittable)
    }

    // MARK: Polish regressions

    private func cardTitle(_ kind: String) -> XCUIElement {
        // Headers are unique combined StaticTexts. `firstMatch` walks the
        // hierarchy lazily for every attribute; retained CI diagnostics show
        // the three-second waiter interrupting that walk before hit testing.
        app.staticTexts["assistant-card-\(kind)"]
    }

    func testCardTitlesResolveAsUniqueReadableHeaders() {
        finishSetup()
        for (request, kind, label) in [
            ("Show this week", "trends", "Recorded trends"),
            ("Show my energy curve", "energyProjection", "Modeled alertness · 24 hours")
        ] {
            tapQuick(request)
            let title = cardTitle(kind)
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts.matching(identifier: "assistant-card-\(kind)").count, 1)
            XCTAssertEqual(title.label, label)
            XCTAssertEqual(title.elementType, .staticText)
        }
    }

    /// The composer sits in the cards' column: its field starts where card
    /// content starts (both 16 pt inside the column) and the column is centered,
    /// on iPhone and on iPad, whose cards are capped at 600 pt.
    func testComposerSharesTheCardColumn() {
        finishSetup()
        tapQuick("How is my energy?")
        let title = cardTitle("energy")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let composer = app.textFields["assistant-composer"]
        let send = app.buttons["assistant-send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        let window = app.windows.firstMatch.frame
        attachScreenshot("Composer in the card column")
        XCTAssertEqual(composer.frame.minX, title.frame.minX, accuracy: 2, "composer \(composer.frame) title \(title.frame)")
        let leading = composer.frame.minX - window.minX
        let trailing = window.maxX - send.frame.maxX
        XCTAssertEqual(leading, trailing, accuracy: 2, "Column should be centered")
        // Field to Send spans the column less the composer's own 16 pt sides.
        XCTAssertLessThanOrEqual(send.frame.maxX - composer.frame.minX, 600 - 32 + 1)
        XCTAssertGreaterThanOrEqual(send.frame.width, 44)
    }

    /// A long card shows its title, not its last control, right after it arrives.
    func testLongCardArrivesShowingItsStart() {
        finishSetup()
        tapQuick("Show this week")
        XCTAssertTrue(cardTitle("trends").waitForExistence(timeout: 5))
        tapQuick("Show my energy curve")
        let title = cardTitle("energyProjection")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // CI can briefly expose an infinite, empty AX frame while the reply
        // settles. Asking that snapshot for a hit point aborts XCTest before
        // the visibility timeout/diagnostics. Wait for geometry first; keep
        // the same hittability requirement and three-second deadline.
        // BUG-1d: record every check (which condition was false, and how
        // long each AX round trip took) so a timeout names its cause.
        // The three seconds start when the first check returns a snapshot
        // (LongCardWait): run 42908012931 failed on a 2.39 s simulator
        // hierarchy capture before any snapshot arrived. A title that isn't
        // hittable and in place within three seconds of that still fails.
        var cardWait = LongCardWait()
        let started = Date()
        var verdict: LongCardWait.Verdict?
        while verdict == nil {
            let start = Date().timeIntervalSince(started)
            var check = LongCardWait.Check(start: start, snapshot: nil, end: start)
            if let snapshot = try? title.snapshot() {
                check.snapshot = (Date().timeIntervalSince(started), snapshot.frame)
                let frame = snapshot.frame
                if frame.minX.isFinite, frame.minY.isFinite,
                   frame.width.isFinite, frame.height.isFinite, !frame.isEmpty {
                    check.hittable = title.isHittable
                    check.hittableAt = Date().timeIntervalSince(started)
                    if check.hittable {
                        check.barMaxY = app.navigationBars.firstMatch.frame.maxY
                        check.composerMinY = app.textFields["assistant-composer"].frame.minY
                    }
                }
            }
            check.end = Date().timeIntervalSince(started)
            verdict = cardWait.observe(check)
            if verdict == nil { Thread.sleep(forTimeInterval: 0.1) }
        }
        if verdict != .shown {
            print("Long-card wait: \(cardWait.describe(verdict))")
            attachScreenshot("Long card title not hittable")
            print("Long-card title: \(title.debugDescription)")
            print("Long-card composer: \(app.textFields["assistant-composer"].debugDescription)")
            print(app.debugDescription)
        }
        XCTAssertEqual(verdict, .shown, cardWait.describe(verdict))
        let bar = app.navigationBars.firstMatch.frame
        XCTAssertGreaterThanOrEqual(title.frame.minY, bar.maxY - 1, "Title \(title.frame) under the bar \(bar)")
        XCTAssertLessThanOrEqual(title.frame.maxY, app.textFields["assistant-composer"].frame.minY)
        attachScreenshot("Long card start after insertion")
    }

    /// A draft asked for while typing takes the letter keyboard down and
    /// shows from its title, with no "New message below" over it.
    func testDraftFromATileWhileTypingDropsTheKeyboardAndShowsItsTitle() {
        finishSetup()
        let composer = app.textFields["assistant-composer"]
        composer.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["assistant-quick-Log caffeine"])
        let title = cardTitle("caffeineDraft")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 3), .completed)
        XCTAssertGreaterThanOrEqual(title.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1, "Title \(title.frame)")
        XCTAssertLessThanOrEqual(title.frame.maxY, composer.frame.minY)
        XCTAssertFalse(app.buttons["assistant-new-below"].waitForExistence(timeout: 2))
        attachScreenshot("Draft from a tile while typing")
    }

    /// Saving an earlier draft while reading it replaces the editor with a
    /// receipt at the end and shows the receipt's start, with no "New
    /// message below" capsule (design.md: a saved drink replaces its editor).
    func testReplyWhileReadingEarlierMessagesKeepsThePlace() {
        finishSetup()
        app.buttons["assistant-quick-Log caffeine"].tap()
        let amount = app.textFields["assistant-dose-amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        // Longer cards after the draft, which stays open.
        tapQuick("Show my energy curve")
        XCTAssertTrue(cardTitle("energyProjection").waitForExistence(timeout: 5))
        tapQuick("Show this week")
        XCTAssertTrue(cardTitle("trends").waitForExistence(timeout: 5))
        tapQuick("How is my energy?")
        XCTAssertTrue(cardTitle("energy").waitForExistence(timeout: 5))
        // Keep the end well below the draft, so showing the receipt is a
        // real move. Shorter cards on a tall iPad screen left it in reach,
        // so add cards until the latest starts at least a screen and a half
        // below the draft's amount field. On iPhone the three cards do.
        let more = [("Show my energy curve", "energyProjection"), ("Show this week", "trends"), ("How is my energy?", "energy")]
        var latest = cardTitle("energy")
        let screen = app.windows.firstMatch.frame.height
        for (label, kind) in more + more where latest.frame.minY - amount.frame.minY < screen * 1.5 {
            let titles = app.staticTexts.matching(identifier: "assistant-card-\(kind)")
            let before = titles.count
            tapQuick(label)
            let added = titles.element(boundBy: before)
            XCTAssertTrue(added.waitForExistence(timeout: 5), "No new \(kind) card")
            latest = added
        }
        XCTAssertGreaterThanOrEqual(latest.frame.minY - amount.frame.minY, screen * 1.5,
                                    "Latest card \(latest.frame), amount \(amount.frame)")

        let save = app.buttons["assistant-dose-save"]
        dragConversation(toward: amount, tries: 40) { amount.isHittable }
        XCTAssertTrue(amount.isHittable, "Amount \(amount.frame)")
        enter("80", into: amount)
        // Same fixed-distance drags as the keyboard test, until Save is clear
        // of the composer and the number pad.
        let keyboard = app.keyboards.firstMatch
        let composer = app.textFields["assistant-composer"]
        func saveReachable() -> Bool {
            save.isHittable && save.frame.maxY <= composer.frame.minY
                && (!keyboard.exists || save.frame.maxY <= keyboard.frame.minY)
        }
        dragConversation(toward: save, until: saveReachable)
        XCTAssertTrue(saveReachable(), "Save \(save.frame)")
        save.tap()
        // The draft names no drink, so Save asks for a check first.
        let confirm = app.alerts.buttons["Save 80 mg"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // The receipt's start is revealed, though it was far below.
        let undo = app.buttons["assistant-undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        let receipt = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: undo)
        XCTAssertEqual(XCTWaiter.wait(for: [receipt], timeout: 5), .completed, "Undo \(undo.frame)")
        attachScreenshot("Receipt shown after saving an earlier draft")
        // The editor is gone, and nothing is held below.
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        XCTAssertFalse(amount.exists)
        XCTAssertFalse(app.buttons["assistant-new-below"].exists)
    }

    /// A long conversation renders its latest messages; earlier ones come a
    /// batch at a time, and the message that was first stays at the top.
    func testShowEarlierMessagesRevealsABatchAndKeepsThePlace() {
        app.terminate()
        app.launchArguments = ["-AuroraUITestReset", "-AuroraUITestLongConversation"]
        app.launch()
        finishSetup()
        func message(_ number: Int) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", ": Earlier message \(number)")).firstMatch
        }
        // 70 messages: the latest 40 (31 to 70) are shown.
        XCTAssertTrue(message(70).waitForExistence(timeout: 10))
        XCTAssertFalse(message(30).exists)
        let earlier = app.buttons["assistant-show-earlier"]
        for _ in 0..<20 where !earlier.isHittable { app.swipeDown() }
        XCTAssertTrue(earlier.isHittable)
        earlier.tap()
        XCTAssertTrue(message(11).waitForExistence(timeout: 5))
        XCTAssertFalse(message(10).exists)
        // The message that was first is at the top, with the batch above it.
        let top = message(31)
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: top)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 3), .completed)
        let bar = app.navigationBars.firstMatch.frame
        XCTAssertGreaterThanOrEqual(top.frame.minY, bar.maxY - 1, "Message \(top.frame) under the bar \(bar)")
        XCTAssertLessThanOrEqual(top.frame.minY, bar.maxY + 120, "The page jumped: \(top.frame)")
        XCTAssertLessThan(message(30).frame.maxY, top.frame.minY)
        attachScreenshot("Earlier messages shown above the place")
        // The last batch reaches the first message and the control goes.
        for _ in 0..<20 where !earlier.isHittable { app.swipeDown() }
        earlier.tap()
        XCTAssertTrue(message(1).waitForExistence(timeout: 5))
        XCTAssertTrue(earlier.waitForNonExistence(timeout: 5))
    }

    // MARK: Discovery

    /// A new conversation opens on the short welcome, read from its top;
    /// the full list of capabilities is one chip away, not the first card.
    func testNewConversationOpensOnTheWelcomeFromItsTop() {
        finishSetup()
        let welcome = cardTitle("welcome")
        XCTAssertTrue(welcome.waitForExistence(timeout: 5))
        XCTAssertEqual(welcome.label, "Ready when you are.")
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: welcome)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 3), .completed)
        XCTAssertGreaterThanOrEqual(welcome.frame.minY, app.navigationBars.firstMatch.frame.maxY - 1)
        XCTAssertFalse(cardTitle("capabilities").exists)
        for chip in ["logCaffeine", "logSleep", "help"] {
            XCTAssertTrue(app.buttons["welcome-" + chip].exists, chip)
        }
        let hint = app.staticTexts["Start with a quick action, or ask in your own words."]
        XCTAssertTrue(hint.exists)
        attachScreenshot("New conversation welcome")
        tapWhenReady(app.buttons["welcome-help"])
        XCTAssertTrue(cardTitle("capabilities").waitForExistence(timeout: 5))
        // The hint is for an empty conversation only.
        XCTAssertTrue(hint.waitForNonExistence(timeout: 3))
    }

    /// Clearing erases the conversation and opens it again on the welcome.
    func testClearConversationReturnsToTheWelcome() {
        finishSetup()
        XCTAssertTrue(cardTitle("welcome").waitForExistence(timeout: 5))
        request("help")
        XCTAssertTrue(cardTitle("capabilities").waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["assistant-settings"])
        let clear = app.buttons["Clear Conversation"].firstMatch
        for _ in 0..<8 where !clear.isHittable { app.swipeUp() }
        let row = clear.frame
        clear.tap()
        // On iOS 26 the dialog is a menu from the row; its button is the
        // other "Clear Conversation".
        let matches = app.buttons.matching(identifier: "Clear Conversation")
        let two = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: matches)
        XCTAssertEqual(XCTWaiter.wait(for: [two], timeout: 3), .completed)
        let confirm = matches.allElementsBoundByIndex.first { $0.frame != row }
        XCTAssertNotNil(confirm)
        confirm?.tap()
        XCTAssertTrue(cardTitle("capabilities").waitForNonExistence(timeout: 5))
        XCTAssertTrue(cardTitle("welcome").waitForExistence(timeout: 5))
        let back = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: app.buttons["welcome-help"])
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: 5), .completed)
    }

    /// "help" answers with everything Aurora can do, not a clarification,
    /// and each row sends its own request. The welcome came first.
    func testHelpShowsCapabilitiesAndARowSendsItsRequest() {
        finishSetup()
        XCTAssertTrue(cardTitle("welcome").waitForExistence(timeout: 5))
        request("help")
        XCTAssertTrue(cardTitle("capabilities").waitForExistence(timeout: 5))
        XCTAssertFalse(cardTitle("clarification").exists)
        let cutoff = app.buttons["capability-cutoffScenario"].firstMatch
        for _ in 0..<6 where !cutoff.isHittable { app.swipeUp() }
        cutoff.tap()
        XCTAssertTrue(cardTitle("cutoffScenario").waitForExistence(timeout: 5))
    }

    /// While typing, the quick tiles become what matches the words so far.
    func testTypingOffersMatchingActionsInPlaceOfTiles() {
        finishSetup()
        XCTAssertTrue(app.buttons["assistant-quick-Morning briefing"].exists)
        let input = app.textFields["assistant-composer"]
        input.tap(); input.typeText("cut")
        let suggestion = app.buttons["assistant-suggest-cutoffScenario"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["assistant-quick-Morning briefing"].exists)
        // A suggestion covers a tile exactly; nothing spills onto the composer.
        let row = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        XCTAssertTrue(row.frame.insetBy(dx: -1, dy: -1).contains(suggestion.frame), "suggestion \(suggestion.frame) row \(row.frame)")
        attachScreenshot("Composer suggestions")
        suggestion.tap()
        XCTAssertTrue(cardTitle("cutoffScenario").waitForExistence(timeout: 5))
        XCTAssertNotEqual(input.value as? String, "cut")
    }

    func testEverydayTilesKeepTheirPositionsAfterAnEnergyAnswer() {
        finishSetup()
        let row = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let initial = row.buttons.allElementsBoundByIndex.map { ($0.identifier, $0.frame.midX) }
        XCTAssertEqual(initial.count, 4)
        tapQuick("How is my energy?")
        XCTAssertTrue(cardTitle("energy").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["assistant-follow-up-energyProjection"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["assistant-follow-up-energyCheckIn"].exists)
        for (id, x) in initial {
            XCTAssertEqual(row.buttons[id].frame.midX, x, accuracy: 1)
        }
    }

    func testGalleryRepeatDrinkFixture() {
        app.terminate()
        app.launchArguments = ["-AuroraDesignGallery", "-AuroraGalleryExperience", "repeatDrink"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 10))
        let title = cardTitle("repeatDrink")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let logIt = app.buttons["repeat-drink-review"]
        for _ in 0..<12 where !logIt.isHittable { app.swipeUp() }
        XCTAssertTrue(logIt.isHittable)
        XCTAssertTrue(app.buttons["repeat-drink-dismiss"].exists)
        let question = NSPredicate(format: "label BEGINSWITH 'Did you have a Drip around ' AND label ENDSWITH '?'")
        XCTAssertTrue(app.staticTexts.matching(question).firstMatch.exists)
        attachScreenshot("Drink follow-up")
    }

    private func window() -> XCUIElement { app.windows.firstMatch }

    private func openGallery() {
        app.terminate(); app.launchArguments = ["-AuroraDesignGallery"]; app.launch()
        XCTAssertTrue(app.navigationBars["Aurora Design Gallery"].waitForExistence(timeout: 10))
    }

    /// Synthetic setup with failing saves shows the error and keeps the
    /// question; with saves working again the same Continue moves on.
    func testGallerySetupFixtureShowsSaveErrorThenRetries() {
        openGallery()
        let open = app.buttons["gallery-setup"]
        for _ in 0..<12 where !open.isHittable { app.swipeUp() }
        open.tap()
        let saving = app.segmentedControls["gallery-setup-saving"]
        XCTAssertTrue(saving.waitForExistence(timeout: 5))
        saving.buttons["Saves fail"].tap()
        let name = app.textFields["setup-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap(); name.typeText("Sam")
        tapWhenReady(app.buttons["setup-next"])
        let failure = app.staticTexts["setup-save-failure"]
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["setup-question-name"].exists)
        attachScreenshot("Setup save error")
        saving.buttons["Saves work"].tap()
        tapWhenReady(app.buttons["setup-next"])
        XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["setup-question-sleepTarget"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["setup-skip-all"].exists)
        attachScreenshot("Setup retry succeeded")
        app.buttons["gallery-setup-done"].tap()
    }

    /// Working, stopped and failed processing light, moving and static.
    func testGalleryMotionFixtureEndsAndStaysStatic() {
        openGallery()
        let phase = app.segmentedControls["gallery-motion-phase"]
        // The switch sits under the picker; both have to be on screen, or the
        // tap on the switch lands outside the window.
        let still = app.switches["Static, as with Reduce Motion"]
        for _ in 0..<16 where !(phase.isHittable && still.isHittable) { app.swipeUp() }
        XCTAssertTrue(phase.isHittable)
        XCTAssertTrue(still.isHittable, "Switch \(still.frame)")
        let preview = app.descendants(matching: .any)["gallery-motion-preview"].firstMatch
        // A tap returns before SwiftUI's accessibility snapshot necessarily
        // reflects the new state. Wait for the same required caption rather
        // than immediately reading a stale label (seen on iPad CI in #61).
        func expectCaption(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
            let expectation = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label CONTAINS %@", text), object: preview)
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed,
                           "Expected \(text); observed \(preview.label)", file: file, line: line)
        }
        phase.buttons["Working"].tap()
        expectCaption("light moves only while work runs")
        phase.buttons["Stopped"].tap()
        expectCaption("Stopped · last frame fades out")
        phase.buttons["Failed"].tap()
        expectCaption("Failed · last frame fades out")
        still.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        phase.buttons["Working"].tap()
        expectCaption("Working · static light")
        attachScreenshot("Static processing light")
    }

}

private extension CGRect {
    func composerTapOffset(for field: CGRect) -> CGVector? {
        guard !isNull, !isInfinite, !isEmpty,
              !field.isNull, !field.isInfinite, !field.isEmpty,
              [minX, minY, maxX, maxY, width, height,
               field.minX, field.minY, field.width, field.height,
               field.midX, field.midY].allSatisfy(\.isFinite) else { return nil }
        let center = CGPoint(x: field.midX, y: field.midY)
        guard contains(center) else { return nil }
        return CGVector(dx: (center.x - minX) / width, dy: (center.y - minY) / height)
    }
}
