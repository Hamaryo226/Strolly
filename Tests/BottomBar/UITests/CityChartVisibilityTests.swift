import XCTest

@MainActor
final class CityChartVisibilityTests: XCTestCase {
    func testCityChartsDisplayBeforeGeocodingAndRankAfterReturning() {
        let app = launch()
        let discovery = app.buttons["music.shelf.open.demo-recent"]
        XCTAssertTrue(discovery.waitForExistence(timeout: 10))
        app.buttons["music.browse.newMusic"].tap()
        XCTAssertTrue(app.buttons["music.shelf.open.demo-new"].waitForExistence(timeout: 5))
        app.buttons["music.browse.personal"].tap()
        XCTAssertTrue(discovery.waitForExistence(timeout: 5))

        let charts = revealCityChart(in: app)
        XCTAssertEqual(charts.label, "街のチャート")
        let nearby = app.buttons["music.shelf.pl.workspace-city-yokohama"]
        let home = app.buttons["app.tab.home"]
        tapTab(home, in: app)
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 6))
        XCTAssertTrue(home.isSelected)
        tapTab(app.buttons["app.tab.music"], in: app)
        XCTAssertTrue(charts.waitForExistence(timeout: 6))
        waitForNearbyTitle(charts)
        XCTAssertTrue(nearby.label.contains("いまいる街"))
        let itemWithSameCity = app.buttons["music.shelf.pl.workspace-city-yokohama-second"]
        XCTAssertTrue(itemWithSameCity.exists)
        XCTAssertFalse(itemWithSameCity.label.contains("いまいる街"))

        charts.tap()
        XCTAssertTrue(app.navigationBars["いまいる街のチャート"].waitForExistence(timeout: 6))
        assertNearestFirst(in: app)
    }

    func testAllCitiesCanOpenWhileRankingIsStillPending() {
        let app = launch()
        XCTAssertTrue(app.buttons["music.shelf.open.demo-recent"].waitForExistence(timeout: 10))
        let charts = revealCityChart(in: app)
        XCTAssertEqual(charts.label, "街のチャート")
        charts.tap()

        XCTAssertTrue(app.navigationBars["街のチャート"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["music.shelf.detail.pl.workspace-city-osaka"].exists)
        XCTAssertTrue(app.navigationBars["いまいる街のチャート"].waitForExistence(timeout: 14))
        assertNearestFirst(in: app)
    }

    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-city-charts-demo", "--profile-music-browse"]
        app.launch()
        return app
    }

    private func revealCityChart(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let charts = app.buttons["music.shelf.open.city-charts"]
        let workspace = app.scrollViews["music.workspace"]
        for _ in 0..<5 where !charts.isHittable { workspace.swipeUp() }
        XCTAssertTrue(charts.isHittable, file: file, line: line)
        return charts
    }

    private func waitForNearbyTitle(_ header: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let ranked = NSPredicate(format: "label == %@", "いまいる街のチャート")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ranked, object: header)],
                                     timeout: 14), .completed, file: file, line: line)
    }

    private func assertNearestFirst(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let first = app.buttons["music.shelf.detail.pl.workspace-city-yokohama"]
        let sameCity = app.buttons["music.shelf.detail.pl.workspace-city-yokohama-second"]
        let far = app.buttons["music.shelf.detail.pl.workspace-city-osaka"]
        XCTAssertTrue(first.exists && sameCity.exists && far.exists, file: file, line: line)
        XCTAssertEqual(first.frame.minY, sameCity.frame.minY, accuracy: 1, file: file, line: line)
        XCTAssertLessThan(first.frame.minX, sameCity.frame.minX, file: file, line: line)
        XCTAssertLessThan(first.frame.minY, far.frame.minY, file: file, line: line)
    }

    private func tapTab(_ tab: XCUIElement, in app: XCUIApplication) {
        let frame = tab.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
            .tap()
    }
}
