import XCTest

final class HistorySearchAccessibilityUITests: XCTestCase {
    func testHistorySearchDoesNotClipAtLargestTextSize() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-AuroraUITestReset",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        app.launch()

        func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
            XCTAssertTrue(element.waitForExistence(timeout: timeout))
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
            element.tap()
        }

        tapWhenReady(app.buttons["onboarding-skip-story"], timeout: 15)
        tapWhenReady(app.buttons["setup-skip-all"])
        tapWhenReady(app.buttons["setup-finish"])

        let composer = app.textFields["assistant-composer"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let text = "History"
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        let complete = NSPredicate(format: "value == %@", text)
        for _ in 0..<3 {
            composer.tap()
            _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: focused, object: composer)], timeout: 3)
            if let partial = composer.value as? String, !partial.isEmpty, partial != text {
                composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: partial.count))
            }
            composer.typeText(text)
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: complete, object: composer)], timeout: 2) == .completed { break }
        }
        let cleared = NSPredicate(format: "value != %@", text)
        for _ in 0..<3 {
            app.buttons["assistant-send"].tap()
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: composer)], timeout: 2) == .completed { break }
        }
        let window = app.windows.firstMatch
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).press(
                forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                withVelocity: .slow, thenHoldForDuration: 0.05
            )
            _ = keyboard.waitForNonExistence(timeout: 3)
        }

        let search = app.textFields["assistant-history-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))

        let quick = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch
        func visibleBounds() -> (top: CGFloat, bottom: CGFloat) {
            let nav = app.navigationBars.firstMatch
            let top = nav.exists ? nav.frame.maxY : window.frame.minY
            var bottom = composer.exists ? composer.frame.minY : window.frame.maxY - 24
            if quick.exists { bottom = min(bottom, quick.frame.minY) }
            return (top, bottom)
        }

        for _ in 0..<20 {
            let bounds = visibleBounds()
            if search.isHittable,
               search.frame.minY >= bounds.top,
               search.frame.maxY <= bounds.bottom {
                break
            }
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(
                forDuration: 0.05,
                thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)),
                withVelocity: .slow, thenHoldForDuration: 0.05
            )
        }

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "History search at AX5"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        let bounds = visibleBounds()
        XCTAssertTrue(search.isHittable)
        XCTAssertGreaterThanOrEqual(search.frame.minY, bounds.top)
        XCTAssertLessThanOrEqual(search.frame.maxY, bounds.bottom)

        var clippedFields: [String] = []
        try app.performAccessibilityAudit(for: .textClipped) { issue in
            if issue.element?.identifier == "assistant-history-search" {
                clippedFields.append("assistant-history-search: \(issue.compactDescription)")
            }
            return true
        }
        XCTAssertTrue(clippedFields.isEmpty, clippedFields.joined(separator: "\n"))
    }
}
