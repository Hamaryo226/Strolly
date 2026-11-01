import XCTest
final class ReturnTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }
    func testHomeAppleMusicScrollDuringLaunchWithTabBar() { checkLaunch(tabbed: true) }
    func testHomeAppleMusicScrollDuringLaunchWithOverlayWindow() { checkLaunch(tabbed: false) }

    private func checkLaunch(tabbed: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--launch-zoom-fixture", "--launch-zoom-slow-test"] + (tabbed ? ["--launch-tabbed"] : [])
        app.launch()
        app.buttons["Apple Music"].tap()
        XCTAssertTrue(app.navigationBars["Music"].waitForExistence(timeout: 3))
        app.swipeUp(velocity: .fast)
        XCTAssertEqual(app.staticTexts["scroll-proof"].label, "Scrolled during zoom")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testVerticalScrollWhileReturnAnimationIsRunning() { checkLiveScroll(horizontal: false) }
    func testHorizontalScrollWhileReturnAnimationIsRunning() { checkLiveScroll(horizontal: true) }

    private func checkLiveScroll(horizontal: Bool) {
        let app = XCUIApplication()
        app.launchArguments = ["--music-zoom-slow-test"] + (horizontal ? ["--horizontal-source"] : [])
        app.launch()
        app.buttons["item-0"].tap()
        XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
        let duringReturn = XCTAttachment(screenshot: app.screenshot())
        duringReturn.name = "Return animation before scroll"
        duringReturn.lifetime = .keepAlways
        add(duringReturn)
        if horizontal { app.swipeLeft(velocity: .fast) } else { app.swipeUp(velocity: .fast) }
        XCTAssertTrue(app.navigationBars["Home"].exists)
        XCTAssertEqual(app.staticTexts["scroll-proof"].label, "Scrolled during zoom")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testReturnScrollAndReopen() {
        let app = XCUIApplication()
        app.launch()
        for _ in 1...3 {
            app.buttons["item-0"].tap()
            XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 3))
            let oldY = app.buttons["item-1"].frame.minY
            app.swipeUp(velocity: .slow)
            XCTAssertLessThan(app.buttons["item-1"].frame.minY, oldY - 40)
            app.swipeDown(velocity: .fast)
        }
    }
    func testPlainNavigationAfterZoom() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["item-0"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Plain"].tap()
        XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.navigationBars["Home"].exists)
    }

    func testCancelledReturnAndNestedNavigation() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["item-0"].tap()
        XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
        app.buttons["item-0"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Album"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Home"].exists)
    }
}
