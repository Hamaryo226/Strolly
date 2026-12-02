import XCTest

@MainActor
final class RecommendationQueueTests: XCTestCase {
    func testQueueShowsRefillWhenItArrivesAfterTrackChange() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-recommendations-demo",
                               "--demo-recommendation-start-delay",
                               "--demo-recommendation-refill-delay", "-appleMusicMotionArtwork", "NO"]
        app.launch()
        let workspace = app.scrollViews["music.workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 12))
        let song = shelfItem("recommendation-5", in: app)
        song.press(forDuration: 0.8)
        let play = app.buttons["この曲からおすすめを再生"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()

        let queue = openQueue(in: app)
        waitForCount("10曲", in: queue, timeout: 5)

        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.queue.track.'"))
        let eighth = rows.element(boundBy: 7)
        for _ in 0..<4 {
            if eighth.isHittable { break }
            queue.swipeUp()
        }
        XCTAssertTrue(eighth.isHittable)
        eighth.tap()
        waitForCount("2曲", in: queue, timeout: 5)
        waitForCount("12曲", in: queue, timeout: 14)
    }

    func testLateRecommendedSongCannotReplaceNewerAlbumSelection() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-recommendations-demo", "--demo-late-playback-selection"]
        app.launch()
        XCTAssertTrue(app.scrollViews["music.workspace"].waitForExistence(timeout: 12))
        shelfItem("recommendation-5", in: app).press(forDuration: 0.8)
        let recommended = app.buttons["この曲からおすすめを再生"].firstMatch
        XCTAssertTrue(recommended.waitForExistence(timeout: 5))
        let earliestOldResponse = Date().addingTimeInterval(10)
        recommended.tap()

        shelfItem("9000000000", in: app).tap()
        let selected = app.buttons["album.track.recommendation-2"]
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        for _ in 0..<2 where !selected.isHittable { app.swipeUp() }
        XCTAssertTrue(selected.isHittable)
        XCTAssertLessThan(Date(), earliestOldResponse)
        selected.tap()

        let player = app.buttons["tabs.miniPlayer.expand"]
        let onAlbumTrack = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "新しい音 3"), object: player)
        XCTAssertEqual(XCTWaiter.wait(for: [onAlbumTrack], timeout: 5), .completed)
        let returnsToOldTrack = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "新しい音 6"), object: player)
        returnsToOldTrack.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [returnsToOldTrack],
                                     timeout: max(2, earliestOldResponse.timeIntervalSinceNow + 2)), .completed)
        waitForCount("3曲", in: openQueue(in: app), timeout: 5)
    }

    private func shelfItem(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let workspace = app.scrollViews["music.workspace"]
        let item = app.buttons["music.shelf.\(id)"]
        for _ in 0..<8 {
            if item.exists, item.isHittable, item.frame.minY > 185, item.frame.maxY < app.frame.maxY - 120 { return item }
            let above = item.exists && item.frame.minY <= 185
            let start = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.35 : 0.73))
            let end = workspace.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.63 : 0.44))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTFail("Shelf item is outside of the visible area: \(id)")
        return item
    }

    private func openQueue(in app: XCUIApplication) -> XCUIElement {
        let miniPlayer = app.buttons["tabs.miniPlayer.expand"]
        miniPlayer.tap()
        let handle = app.descendants(matching: .any)["player.expanded.handle"].firstMatch
        if !handle.waitForExistence(timeout: 2) { miniPlayer.tap() }
        XCTAssertTrue(handle.waitForExistence(timeout: 8))
        app.buttons["次に再生"].tap()
        let queue = app.scrollViews["player.queue"]
        XCTAssertTrue(queue.waitForExistence(timeout: 8))
        return queue
    }

    private func waitForCount(_ count: String, in queue: XCUIElement, timeout: TimeInterval,
                              file: StaticString = #filePath, line: UInt = #line) {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", count), object: queue)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: timeout), .completed,
                       "Expected \(count), found \(queue.value ?? "missing")", file: file, line: line)
    }
}
