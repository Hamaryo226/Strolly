import XCTest
final class PresentationTests: XCTestCase {
    func testRepeatedPresentationRestoresControls() {
        let app = XCUIApplication()
        app.launch()
        for _ in 0..<3 {
            app.buttons["Open player"].tap()
            XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
            app.buttons["Close"].tap()
            XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
        }
    }

    func testCancelledSystemDismissRestoresControls() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Open player"].tap()
        XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.13)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
    }
}
