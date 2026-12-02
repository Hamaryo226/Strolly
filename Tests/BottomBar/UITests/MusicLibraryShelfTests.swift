import XCTest

@MainActor
final class MusicLibraryShelfTests: XCTestCase {
    func testStalledShelfAllowsRetryAndPreservesPreviouslyLoadedShelves() {
        let app = launchLibrary("--music-library-stalled-shelf-demo")
        let album = app.buttons["music.shelf.l.workspace-walk-notes"]
        let artist = app.buttons["music.shelf.r.workspace-artist"]
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        let retry = app.buttons["music.library.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertFalse(artist.exists)
        retry.tap()
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        XCTAssertTrue(album.exists)
        XCTAssertFalse(retry.exists)
    }

    func testAllStalledShelvesLeaveLoadingAndCanBeRetried() {
        let app = launchLibrary("--music-library-stalled-all-demo")
        let progress = app.descendants(matching: .any)["music.browse.progress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 7))
        let retry = app.buttons["再読み込み"]
        XCTAssertTrue(retry.waitForExistence(timeout: 6))
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(app.staticTexts["ライブラリは空です"].exists)
        retry.tap()
        XCTAssertTrue(app.buttons["music.shelf.l.workspace-walk-notes"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["music.shelf.r.workspace-artist"].exists)
    }

    func testServiceCancellationLeavesLibraryRetryAvailable() {
        let app = launchLibrary("--music-library-service-cancellation-demo")
        let retry = app.buttons["再読み込み"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(app.buttons["music.shelf.l.workspace-walk-notes"].waitForExistence(timeout: 5))
    }

    func testDeletedShelfDisappearsWhileAnotherShelfIsStillLoading() {
        let app = launchLibrary("--music-library-empty-refresh-demo")
        let album = app.buttons["music.shelf.l.workspace-walk-notes"]
        XCTAssertTrue(album.waitForExistence(timeout: 5))

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(album.waitForNonExistence(timeout: 4))
        let artist = app.buttons["music.shelf.r.workspace-artist"]
        XCTAssertFalse(artist.exists)
        XCTAssertFalse(app.staticTexts["ライブラリは空です"].exists)
        XCTAssertTrue(artist.waitForExistence(timeout: 12))
        XCTAssertFalse(album.exists)
    }

    func testReturningToLibraryContinuesLoadingOnlyTheMissingShelf() {
        let app = launchLibrary("--music-library-stalled-shelf-demo", arguments: ["--profile-music-browse"])
        let album = app.buttons["music.shelf.l.workspace-walk-notes"]
        let artist = app.buttons["music.shelf.r.workspace-artist"]
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        XCTAssertFalse(artist.exists)

        app.buttons["music.browse.radio"].tap()
        XCTAssertTrue(album.waitForNonExistence(timeout: 5))
        app.buttons["music.browse.library"].tap()
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        XCTAssertTrue(album.exists)
        XCTAssertFalse(app.buttons["music.library.retry"].exists)
    }

    private func launchLibrary(_ fixture: String, arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-workspace-empty", fixture] + arguments
        app.launch()

        let library = app.buttons["music.browse.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        return app
    }
}
