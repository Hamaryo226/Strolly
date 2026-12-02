import XCTest
@testable import SoundWalkCore

final class PlaybackQueueCursorTests: XCTestCase {
    let queue = [PlaybackQueueCursor.Entry(id: "a", itemID: "1"), .init(id: "b", itemID: "2"), .init(id: "c", itemID: "1")]
    func testAlbumQueueFromBeginningMiddleAndEnd() {
        XCTAssertEqual(Array(PlaybackQueueCursor.followingIndices(currentID: "a", in: queue)), [1, 2])
        XCTAssertEqual(Array(PlaybackQueueCursor.followingIndices(currentID: "b", in: queue)), [2])
        XCTAssertTrue(PlaybackQueueCursor.followingIndices(currentID: "c", in: queue).isEmpty)
    }
    func testNoUnrelatedQueueWhenCurrentEntryIsMissing() {
        XCTAssertTrue(PlaybackQueueCursor.followingIndices(currentID: nil, in: queue).isEmpty)
        XCTAssertTrue(PlaybackQueueCursor.followingIndices(currentID: "not-in-queue", in: queue).isEmpty)
    }
    func testPublishedShuffleOrderIsKeptWithoutInventingAnotherOrder() {
        let shuffled = [queue[2], queue[0], queue[1]]
        let range = PlaybackQueueCursor.followingIndices(currentID: "c", in: shuffled)
        XCTAssertEqual(range.map { shuffled[$0].id }, ["a", "b"])
    }
    func testEntryIdentityDistinguishesRepeatedSongs() {
        XCTAssertEqual(PlaybackQueueCursor.index(of: "c", itemID: "1", in: queue, expected: 0, previous: nil, starting: true), 2)
    }
    func testUnchangedCursorReadsOnlyTheCurrentEntryID() {
        var visited = [String]()
        let index = PlaybackQueueCursor.index(of: "c", itemID: unexpectedMediaID(), in: queue,
                                              expected: nil, previous: 2, starting: false, entryID: { entry in
            visited.append(entry.id)
            return entry.id
        }, mediaID: { _ in unexpectedMediaID() })
        XCTAssertEqual(index, 2)
        XCTAssertEqual(visited, ["c"])
    }

    func testStaleCursorFindsTheEntryAfterReordering() {
        let reordered = [queue[2], queue[0], queue[1]]
        XCTAssertEqual(PlaybackQueueCursor.index(of: "c", itemID: "1", in: reordered,
                                                expected: 1, previous: 2, starting: false), 0)
    }

    private func unexpectedMediaID() -> String? {
        XCTFail("Exact entry identity should not load media metadata")
        return nil
    }

    func testStartAndExplicitSkipSurviveSystemEntryIDReplacement() {
        XCTAssertEqual(PlaybackQueueCursor.index(of: "system", itemID: "2", in: queue, expected: nil, previous: nil, starting: true), 1)
        XCTAssertEqual(PlaybackQueueCursor.index(of: "system", itemID: "1", in: queue, expected: 2, previous: 0, starting: false), 2)
    }
    func testNaturalAdvanceUsesNextOccurrence() {
        XCTAssertEqual(PlaybackQueueCursor.index(of: "system", itemID: "1", in: queue, expected: nil, previous: 1, starting: false), 2)
    }
    func testExternalPlaybackDoesNotResurrectAnOldQueue() {
        XCTAssertNil(PlaybackQueueCursor.index(of: "foreign", itemID: "2", in: queue, expected: nil, previous: 2, starting: false))
        XCTAssertNil(PlaybackQueueCursor.index(of: "foreign", itemID: "unknown", in: queue, expected: nil, previous: 0, starting: false))
        XCTAssertNil(PlaybackQueueCursor.index(of: "foreign", itemID: nil, in: queue, expected: nil, previous: nil, starting: true))
    }
}
