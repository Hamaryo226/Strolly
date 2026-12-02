import XCTest
@testable import SoundWalkCore

final class PlaybackResumeCheckpointTests: XCTestCase {
    private let track = TrackInfo(id: "101", title: "Continue", artist: "Artist", durationMs: 180_000)

    func testPositionAndSecondOccurrenceSurviveEncoding() throws {
        let original = try XCTUnwrap(PlaybackResumeCheckpoint(track: track, ids: ["101", "102", "101", "103"],
                                                              index: 2, positionMs: 42_000))
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(PlaybackResumeCheckpoint.self, from: data)
        XCTAssertEqual(restored, original)
        let order = try XCTUnwrap(restored.restoredOrder(available: ["101", "103"]))
        XCTAssertEqual(order.ids, ["101", "101", "103"])
        XCTAssertEqual(order.index, 1)
        XCTAssertEqual(restored.positionMs, 42_000)
    }

    func testMissingCurrentSongDoesNotStartAnotherSong() throws {
        let original = try XCTUnwrap(PlaybackResumeCheckpoint(track: track, ids: ["101", "102"], index: 0, positionMs: 0))
        XCTAssertNil(original.restoredOrder(available: ["102"]))
    }

    func testNumericLibraryTracksKeepTheirSourceAfterDecoding() throws {
        let original = try XCTUnwrap(PlaybackResumeCheckpoint(track: track, ids: ["101", "102", "101"],
                                                              index: 2, positionMs: 42_000, libraryTrackIDs: ["101"]))
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(PlaybackResumeCheckpoint.self, from: data)
        XCTAssertEqual(restored.libraryTrackIDs, ["101"])
        XCTAssertEqual(restored.index, 2)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "libraryIDs")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        let legacyCheckpoint = try JSONDecoder().decode(PlaybackResumeCheckpoint.self, from: legacyData)
        XCTAssertTrue(legacyCheckpoint.libraryTrackIDs.isEmpty)
        XCTAssertEqual(legacyCheckpoint.ids, original.ids)
        XCTAssertEqual(legacyCheckpoint.positionMs, original.positionMs)
    }

    func testCheckpointRequiresTheSelectedSongAtTheGivenIndex() {
        XCTAssertNil(PlaybackResumeCheckpoint(track: track, ids: ["102"], index: 0, positionMs: 0))
        XCTAssertNil(PlaybackResumeCheckpoint(track: track, ids: ["101"], index: 1, positionMs: 0))
    }
}
