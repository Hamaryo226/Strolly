import XCTest

@MainActor
final class ArtistDiscographyTests: XCTestCase {
    func testDiscographyContinuesPastFourPagesAndRetriesTheFailedPage() {
        let app = launch(arguments: ["--music-artist-shelves-demo", "--music-artist-pagination-demo"])
        openLibraryArtist(in: app)

        let heading = app.buttons["artist.shelf.albums"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        reveal(heading, in: app)
        XCTAssertFalse(app.buttons["artist.release.albums.l.workspace-artist-page-1"].exists)
        heading.tap()

        let grid = app.scrollViews["artist.discography.grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 6))
        let retry = grid.buttons["artist.discography.retry"]
        reveal(retry, in: app)
        let first = grid.buttons["artist.release.albums.l.workspace-artist-page-1"]
        XCTAssertTrue(first.exists)
        XCTAssertFalse(grid.buttons["artist.release.albums.l.workspace-artist-page-2"].exists)
        retry.tap()

        let last = grid.buttons["artist.release.albums.l.workspace-artist-page-6"]
        reveal(last, in: app, attempts: 12)
        XCTAssertEqual(grid.buttons.matching(identifier: "artist.release.albums.l.workspace-artist-page-1").count, 1)
        XCTAssertFalse(grid.buttons["artist.discography.more"].exists)
        last.tap()
        XCTAssertTrue(app.descendants(matching: .any)["album.contents"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["続きのアルバム 6"].firstMatch.exists)
    }

    func testArtistHeroPageRemainsAvailableAcrossTabChanges() {
        let app = launch(arguments: ["--music-artist-hero-load-demo"])
        openLibraryArtist(in: app)

        let playTopSongs = app.buttons["トップソングを再生"]
        XCTAssertTrue(playTopSongs.waitForExistence(timeout: 8))
        let home = app.buttons["home.settings"]
        for _ in 0..<2 {
            tapTab("home", in: app)
            XCTAssertTrue(home.waitForExistence(timeout: 5))
            tapTab("music", in: app)
            XCTAssertTrue(playTopSongs.waitForExistence(timeout: 8))
            XCTAssertTrue(playTopSongs.isHittable)
        }
    }

    private func launch(arguments: [String]) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo"] + arguments
        app.launch()
        // Simulator がインストールと同時に起動した場合は、引数を渡すため開き直す。
        if app.staticTexts["Music leaves\na trail."].exists {
            app.terminate()
            app.launch()
        }
        return app
    }

    private func openLibraryArtist(in app: XCUIApplication) {
        let library = app.buttons["music.browse.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        XCTAssertTrue(app.buttons["music.shelf.open.demo-library-artists"].waitForExistence(timeout: 6))
        let artist = app.buttons["music.shelf.r.workspace-artist"]
        reveal(artist, in: app)
        artist.tap()
    }

    private func tapTab(_ name: String, in app: XCUIApplication) {
        let tab = app.buttons["app.tab.\(name)"]
        XCTAssertTrue(tab.exists)
        let frame = tab.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
            .tap()
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6,
                        file: StaticString = #filePath, line: UInt = #line) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.74, dy: 0.28))
        func isVisible() -> Bool {
            element.isHittable && element.frame.midY > 110 && element.frame.midY < app.frame.height - 82
        }
        for _ in 0..<attempts where !isVisible() {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(isVisible(), app.debugDescription, file: file, line: line)
    }
}
