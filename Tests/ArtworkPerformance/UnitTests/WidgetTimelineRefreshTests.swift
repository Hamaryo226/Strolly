import XCTest

@MainActor
final class WidgetTimelineRefreshTests: XCTestCase {
    func testTrackChangeReloadsWithTheSameArtwork() {
        var reloads = 0
        let timeline = WidgetTimelineRefresh { reloads += 1 }
        let first = song("First", artwork: "same.jpg")
        var second = song("Second", artwork: "same.jpg")
        timeline.update(first, awaitingArtwork: false)
        timeline.update(second, awaitingArtwork: false)
        XCTAssertEqual(reloads, 2)

        second.todaySongs += 1
        timeline.update(second, awaitingArtwork: false)
        XCTAssertEqual(reloads, 2)
    }

    func testFastArtworkAndMetadataShareOneReload() async throws {
        var reloads = 0
        let timeline = WidgetTimelineRefresh(artworkWait: .milliseconds(60)) { reloads += 1 }
        timeline.update(song("First", artwork: "first.jpg"), awaitingArtwork: false)
        timeline.update(song("Second"), awaitingArtwork: true)
        XCTAssertEqual(reloads, 1)
        timeline.update(song("Second", artwork: "second.jpg"), awaitingArtwork: false)
        XCTAssertEqual(reloads, 2)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 2)
    }

    func testSlowArtworkDoesNotPreventTheTrackNameFromReloading() async {
        let updated = expectation(description: "Reload the new title while artwork is still pending")
        var reloads = 0
        let timeline = WidgetTimelineRefresh(artworkWait: .milliseconds(40)) {
            reloads += 1
            if reloads == 2 { updated.fulfill() }
        }
        timeline.update(song("First", artwork: "first.jpg"), awaitingArtwork: false)
        timeline.update(song("Second"), awaitingArtwork: true)
        await fulfillment(of: [updated], timeout: 2)
        timeline.update(song("Second", artwork: "second.jpg"), awaitingArtwork: false)
        XCTAssertEqual(reloads, 3)
    }

    func testReturningToTheDisplayedTrackCancelsItsPendingReload() async throws {
        var reloads = 0
        let timeline = WidgetTimelineRefresh(artworkWait: .milliseconds(60)) { reloads += 1 }
        let first = song("First", artwork: "first.jpg")
        timeline.update(first, awaitingArtwork: false)
        timeline.update(song("Second"), awaitingArtwork: true)
        timeline.update(first, awaitingArtwork: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 1)
    }

    func testPauseReloadsImmediatelyWhileArtworkIsPending() async throws {
        var reloads = 0
        let timeline = WidgetTimelineRefresh(artworkWait: .milliseconds(60)) { reloads += 1 }
        timeline.update(song("First", artwork: "first.jpg"), awaitingArtwork: false)
        var second = song("Second")
        timeline.update(second, awaitingArtwork: true)
        second.isPlaying = false
        timeline.update(second, awaitingArtwork: true)
        XCTAssertEqual(reloads, 2)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 2)
    }

    func testSummaryReloadsOnceWithoutAnotherPlaybackUpdate() async throws {
        let requested = expectation(description: "Reload the changed song count")
        var reloads = 0
        let timeline = WidgetTimelineRefresh(summaryInterval: .milliseconds(80)) {
            reloads += 1
            if reloads == 2 { requested.fulfill() }
        }
        var data = song("First", artwork: "first.jpg")
        timeline.update(data, awaitingArtwork: false)
        for _ in 0..<20 {
            data.todaySongs += 1
            timeline.update(data, awaitingArtwork: false)
        }
        XCTAssertEqual(reloads, 1)
        await fulfillment(of: [requested], timeout: 2)
        timeline.update(data, awaitingArtwork: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 2)
    }

    func testSummaryRevertingToTheDisplayedValueCancelsItsReload() async throws {
        var reloads = 0
        let timeline = WidgetTimelineRefresh(summaryInterval: .milliseconds(80)) { reloads += 1 }
        let first = song("First")
        var updated = first
        updated.todaySongs -= 1
        timeline.update(first, awaitingArtwork: false)
        timeline.update(updated, awaitingArtwork: false)
        timeline.update(first, awaitingArtwork: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 1)
    }

    func testImmediatePlaybackReloadAlsoPublishesThePendingSummary() async throws {
        var reloads = 0
        let timeline = WidgetTimelineRefresh(summaryInterval: .milliseconds(80)) { reloads += 1 }
        var data = song("First")
        timeline.update(data, awaitingArtwork: false)
        data.todayMeters += 1
        timeline.update(data, awaitingArtwork: false)
        XCTAssertEqual(reloads, 1)
        data.isPlaying = false
        timeline.update(data, awaitingArtwork: false)
        XCTAssertEqual(reloads, 2)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(reloads, 2)
    }

    func testDistanceComparisonUsesTheDisplayPrecision() {
        var first = song("First")
        first.todayMeters = 999.2
        var updated = first
        updated.todayMeters = 999.9
        XCTAssertTrue(first.hasSameSummary(as: updated))
        XCTAssertEqual(updated.distanceText, "999m")
        updated.todayMeters = 1000
        XCTAssertFalse(first.hasSameSummary(as: updated))
        XCTAssertEqual(updated.distanceText, "1.0km")
        first.todayMeters = 5002
        updated.todayMeters = 5049
        XCTAssertTrue(first.hasSameSummary(as: updated))
        updated.todayMeters = 5051
        XCTAssertFalse(first.hasSameSummary(as: updated))
        XCTAssertEqual(updated.distanceText, "5.1km")
        XCTAssertEqual(WidgetData.distanceText(meters: -.infinity), "0m")
    }

    private func song(_ title: String, artwork: String? = nil) -> WidgetData {
        WidgetData(updatedAt: Date(), todaySongs: 3, todayMeters: 200, title: title, artist: "Artist",
                   isPlaying: true, artworkFile: artwork)
    }
}
