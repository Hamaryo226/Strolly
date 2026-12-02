import XCTest

@MainActor
final class LibraryPlaylistVisibilityTests: XCTestCase {
    func testHiddenLibraryPlaylistRefreshesWhenReturningToMusicTab() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-library-sync-demo"]
        app.launch()

        let library = app.buttons["music.browse.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let playlist = app.buttons["music.shelf.p.workspace-walk"]
        for _ in 0..<4 where !playlist.isHittable { app.swipeUp() }
        XCTAssertTrue(playlist.isHittable)
        playlist.tap()

        let first = app.buttons["music.playlist.songArtwork.1752992582"]
        let next = app.buttons["music.playlist.songArtwork.workspace-day"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        XCTAssertTrue(next.exists)
        XCTAssertLessThan(first.frame.minY, next.frame.minY)

        let home = app.buttons["app.tab.home"]
        tapTab(home, in: app)
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 6))
        let window = app.frame
        let homeFrame = home.frame
        for _ in 0..<2 {
            XCUIDevice.shared.press(.home)
            let background = NSPredicate { _, _ in app.state != .runningForeground }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: background, object: nil)],
                                         timeout: 5), .completed)
            app.activate()
            let restored = NSPredicate { _, _ in
                let frame = home.frame
                return app.state == .runningForeground && app.frame == window
                    && abs(frame.midX - homeFrame.midX) < 1 && abs(frame.midY - homeFrame.midY) < 1
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)],
                                         timeout: 8), .completed)
            XCTAssertTrue(home.isSelected)
        }

        tapTab(app.buttons["app.tab.music"], in: app)
        XCTAssertTrue(app.buttons["app.tab.music"].isSelected)
        XCTAssertTrue(first.waitForExistence(timeout: 6), app.debugDescription)
        let reordered = NSPredicate { _, _ in first.exists && next.exists && first.frame.minY > next.frame.minY }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: reordered, object: nil)],
                                     timeout: 6), .completed)
    }

    private func tapTab(_ tab: XCUIElement, in app: XCUIApplication) {
        let frame = tab.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
            .tap()
    }
}
