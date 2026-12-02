import XCTest

@MainActor
final class PlaylistArtistShelfTests: XCTestCase {
    func testArtistShelfLoadsAtEndOfPlaylistAndAppearsOnReopening() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO", "--music-workspace-demo",
                               "--music-playlist-artist-shelf-demo"]
        app.launch()
        let library = app.buttons["music.browse.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let playlist = app.buttons["music.shelf.p.workspace-walk"]
        for _ in 0..<4 where !playlist.isHittable { app.swipeUp() }
        XCTAssertTrue(playlist.isHittable)
        playlist.tap()

        let contents = app.scrollViews["music.playlist.contents"]
        let heading = contents.staticTexts["このプレイリストのアーティスト"]
        XCTAssertTrue(contents.waitForExistence(timeout: 8))
        let earlyShelf = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true"), object: heading)
        earlyShelf.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [earlyShelf], timeout: 2), .completed)
        reveal(heading, inside: contents)

        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(playlist.waitForExistence(timeout: 8))
        playlist.tap()
        XCTAssertTrue(contents.waitForExistence(timeout: 8))
        reveal(heading, inside: contents)
        let artist = contents.buttons["music.playlist.artist.r.workspace-artist"]
        reveal(artist, inside: contents)
        artist.tap()
        XCTAssertTrue(app.staticTexts["表示確認用のアーティスト"].firstMatch.waitForExistence(timeout: 8))
    }

    private func reveal(_ element: XCUIElement, inside scrollView: XCUIElement,
                        file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<12 where !element.isHittable { scrollView.swipeUp() }
        XCTAssertTrue(element.isHittable, file: file, line: line)
    }
}
