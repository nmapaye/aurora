import XCTest

final class CaffeineDraftAccessibilityUITests: XCTestCase {
    func testCaffeineDraftFieldsDoNotClipAtLargestTextSize() throws {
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

        let quickCaffeine = app.buttons["assistant-quick-Log caffeine"]
        tapWhenReady(quickCaffeine)

        let amount = app.textFields["assistant-dose-amount"]
        let source = app.textFields["assistant-dose-source"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10))
        XCTAssertTrue(source.waitForExistence(timeout: 10))

        let window = app.windows.firstMatch
        let composer = app.textFields["assistant-composer"]
        let quick = app.descendants(matching: .any)["assistant-quick-actions"].firstMatch

        func visibleBounds() -> (top: CGFloat, bottom: CGFloat) {
            let nav = app.navigationBars.firstMatch
            let top = nav.exists ? nav.frame.maxY : window.frame.minY
            var bottom = composer.exists ? composer.frame.minY : window.frame.maxY - 24
            if quick.exists { bottom = min(bottom, quick.frame.minY) }
            return (top, bottom)
        }

        func scrollIntoView(_ field: XCUIElement) {
            for _ in 0..<20 {
                let bounds = visibleBounds()
                if field.isHittable,
                   field.frame.minY >= bounds.top,
                   field.frame.maxY <= bounds.bottom {
                    break
                }
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(
                    forDuration: 0.05,
                    thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)),
                    withVelocity: .slow, thenHoldForDuration: 0.05
                )
            }
            let bounds = visibleBounds()
            XCTAssertTrue(field.isHittable)
            XCTAssertGreaterThanOrEqual(field.frame.minY, bounds.top)
            XCTAssertLessThanOrEqual(field.frame.maxY, bounds.bottom)
        }

        var clippedFields: [String] = []
        func auditField(_ id: String, element: XCUIElement, screenshotName: String) throws {
            scrollIntoView(element)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = screenshotName
            screenshot.lifetime = .keepAlways
            add(screenshot)

            try app.performAccessibilityAudit(for: .textClipped) { issue in
                if issue.element?.identifier == id {
                    clippedFields.append("\(id): \(issue.compactDescription)")
                }
                return true
            }
        }

        try auditField("assistant-dose-amount", element: amount, screenshotName: "Caffeine draft amount at AX5")
        try auditField("assistant-dose-source", element: source, screenshotName: "Caffeine draft source at AX5")
        XCTAssertTrue(clippedFields.isEmpty, clippedFields.joined(separator: "\n"))
    }
}
