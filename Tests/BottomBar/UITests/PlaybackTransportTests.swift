import XCTest

@MainActor
final class PlaybackTransportTests: XCTestCase {
    func testTransportAndLyricSeekWithRecordingOff() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-recommendations-demo", "-appleMusicMotionArtwork", "NO",
                               "-lyricsEnabled", "YES"]
        app.launch()
        let artwork = app.buttons["tabs.miniPlayer.expand"]
        XCTAssertTrue(artwork.waitForExistence(timeout: 10))
        artwork.tap()

        let miniPause = app.buttons["tabs.miniPlayer.pause"]
        let miniPlay = app.buttons["tabs.miniPlayer.play"]
        XCTAssertTrue(miniPause.waitForExistence(timeout: 5))
        miniPause.tap()
        XCTAssertTrue(miniPlay.waitForExistence(timeout: 5))
        miniPlay.tap()
        XCTAssertTrue(miniPause.waitForExistence(timeout: 5))

        artwork.tap()
        let handle = app.descendants(matching: .any)["player.expanded.handle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 8))
        let pause = app.buttons["一時停止"].firstMatch
        let play = app.buttons["再生"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))

        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        let lyrics = app.buttons["歌詞"].firstMatch
        XCTAssertTrue(lyrics.waitForExistence(timeout: 5))
        lyrics.tap()
        let targetLine = app.buttons["歩いてゆく"]
        XCTAssertTrue(targetLine.waitForExistence(timeout: 5))
        targetLine.tap()
        let position = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "再生位置")).firstMatch
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0:11"), object: position)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
    }
}
