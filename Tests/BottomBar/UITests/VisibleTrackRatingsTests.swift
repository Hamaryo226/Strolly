import XCTest

@MainActor
final class VisibleTrackRatingsTests: XCTestCase {
    func testPlaylistMenusGetFavoriteRatingsAsRowsComeIntoView() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO", "--music-workspace-demo",
                               "--music-visible-ratings-demo"]
        app.launch()

        let library = app.buttons["music.browse.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let playlist = app.buttons["music.shelf.p.workspace-walk"]
        for _ in 0..<5 where !playlist.isHittable { app.swipeUp() }
        XCTAssertTrue(playlist.isHittable)
        playlist.tap()

        let contents = app.scrollViews["music.playlist.contents"]
        XCTAssertTrue(contents.waitForExistence(timeout: 8))
        checkFavoriteMenu(for: "810000001", inside: contents, app: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.23)).tap()
        XCTAssertTrue(app.buttons["お気に入り解除"].firstMatch.waitForNonExistence(timeout: 5))
        checkFavoriteMenu(for: "810000048", inside: contents, app: app)
    }

    private func checkFavoriteMenu(for id: String, inside scrollView: XCUIElement, app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let menu = scrollView.buttons["music.playlist.menu.\(id)"]
        let dock = app.buttons["tabs.miniPlayer.expand"]
        let dockTop = dock.frame.minY
        func isAboveDock() -> Bool { menu.exists && menu.frame.maxY < dockTop && menu.isHittable }
        for _ in 0..<12 {
            if isAboveDock() { break }
            scrollView.swipeUp()
        }
        XCTAssertTrue(isAboveDock(), file: file, line: line)
        let rated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "お気に入り"), object: menu)
        XCTAssertEqual(XCTWaiter.wait(for: [rated], timeout: 5), .completed, file: file, line: line)
        menu.tap()
        let hasFavoriteAction = app.buttons["お気に入り解除"].firstMatch.waitForExistence(timeout: 5)
        if !hasFavoriteAction { add(XCTAttachment(screenshot: XCUIScreen.main.screenshot())) }
        XCTAssertTrue(hasFavoriteAction, file: file, line: line)
    }
}
