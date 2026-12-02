import XCTest

@MainActor
final class MusicBrowseVisibilityTests: XCTestCase {
    func testChangingCategoryCancelsThePendingLoadAndKeepsItsPreview() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--profile-music-browse",
                               "--music-browse-preview-demo", "--music-browse-delay-ms", "8000"]
        app.launch()

        let newMusic = app.buttons["music.browse.newMusic"]
        let radio = app.buttons["music.browse.radio"]
        let preview = app.buttons["music.shelf.open.demo-new"]
        let cancelledResult = app.buttons["music.shelf.open.demo-new-extra-1"]
        let newResult = app.buttons["music.shelf.open.demo-new-extra-2"]

        XCTAssertTrue(newMusic.waitForExistence(timeout: 10))
        newMusic.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        XCTAssertFalse(cancelledResult.exists)

        radio.tap()
        XCTAssertTrue(radio.isSelected)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 4))
        XCTAssertFalse(app.descendants(matching: .any)["music.browse.progress"].firstMatch.exists)

        newMusic.tap()
        XCTAssertTrue(newMusic.isSelected)
        XCTAssertTrue(preview.waitForExistence(timeout: 3))
        XCTAssertTrue(newResult.waitForExistence(timeout: 12))
        XCTAssertFalse(cancelledResult.exists)
    }
}
