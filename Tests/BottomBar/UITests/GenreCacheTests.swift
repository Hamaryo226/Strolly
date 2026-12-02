import XCTest

@MainActor
final class GenreCacheTests: XCTestCase {
    func testRecentGenreIsReusedAndAnOpenPageSurvivesMemoryWarning() {
        let app = launch()
        let pop = app.buttons["music.search.genre.14"]
        let page = app.navigationBars["ポップ"]
        let firstResult = app.buttons["ジャンルの取得 1 回目"]

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(firstResult.waitForExistence(timeout: 6))
        XCTAssertTrue(page.exists)
        page.buttons.firstMatch.tap()

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(firstResult.waitForExistence(timeout: 6))
        app.buttons["music.genre.clearCache"].tap()
        XCTAssertTrue(firstResult.exists)
        page.buttons.firstMatch.tap()

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(firstResult.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["ジャンルの取得 2 回目"].exists)
    }

    func testSavedGenreRemainsVisibleWhenUpdatingFailsAndCanBeUpdatedLater() {
        let app = launch(arguments: ["--music-genre-stale-cache-demo"])
        let pop = app.buttons["music.search.genre.14"]
        let page = app.navigationBars["ポップ"]
        let firstResult = app.buttons["ジャンルの取得 1 回目"]

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(firstResult.waitForExistence(timeout: 6))
        app.buttons["music.genre.clearCache"].tap()
        page.buttons.firstMatch.tap()

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(firstResult.waitForExistence(timeout: 6))
        let error = app.staticTexts["読み込めません"]
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: error)
        hidden.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 0.8), .completed)
        XCTAssertTrue(firstResult.exists)
        page.buttons.firstMatch.tap()

        XCTAssertTrue(pop.waitForExistence(timeout: 6))
        pop.tap()
        XCTAssertTrue(app.buttons["ジャンルの取得 3 回目"].waitForExistence(timeout: 6))
        XCTAssertFalse(firstResult.exists)
    }

    private func launch(arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-genre-cache-demo"] + arguments
        app.launch()

        let search = app.buttons["music.search.open"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        return app
    }
}
