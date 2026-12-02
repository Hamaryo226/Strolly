import MusicKit
import XCTest

final class PlaybackPositionCacheTests: XCTestCase {
    private let current = PlaybackPositionCache.Context(entryID: "entry-1", session: 1, queueVersion: 1, status: .playing)

    func testRecentSampleIsSharedWithItsOriginalTimeAndExpiresAt125Milliseconds() {
        var cache = PlaybackPositionCache()
        let start = ContinuousClock.now
        let measured = cache.read(context: current, queueIsSynchronized: true, maximumAge: PlaybackPositionCache.reuseAge,
                                  now: { start }) { 10 }
        let reused = cache.read(context: current, queueIsSynchronized: true, maximumAge: PlaybackPositionCache.reuseAge,
                                now: { start + .milliseconds(124) }) {
            XCTFail("A second reader does not need to query MusicKit")
            return 20
        }
        XCTAssertEqual(reused.seconds, measured.seconds)
        XCTAssertEqual(reused.at, measured.at)
        XCTAssertEqual(reused.entryID, current.entryID)

        let expired = cache.read(context: current, queueIsSynchronized: true, maximumAge: PlaybackPositionCache.reuseAge,
                                  now: { start + .milliseconds(125) }) { 30 }
        XCTAssertEqual(expired.seconds, 30)
    }

    func testQueueEntrySessionVersionAndPlaybackStatusEachInvalidateReuse() {
        let cases: [PlaybackPositionCache.Context] = [
            .init(entryID: "entry-2", session: 1, queueVersion: 1, status: .playing),
            .init(entryID: "entry-1", session: 2, queueVersion: 1, status: .playing),
            .init(entryID: "entry-1", session: 1, queueVersion: 2, status: .playing),
            .init(entryID: "entry-1", session: 1, queueVersion: 1, status: .paused)
        ]
        let now = ContinuousClock.now
        for context in cases {
            var cache = PlaybackPositionCache()
            _ = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 10 }
            let changed = cache.read(context: context, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 20 }
            XCTAssertEqual(changed.seconds, 20)
            XCTAssertEqual(changed.entryID, context.entryID)
            XCTAssertEqual(changed.isPlaying, context.status == .playing)
        }
    }

    func testExactReadAndSeekClearNeverReuseOldPosition() {
        var cache = PlaybackPositionCache()
        let now = ContinuousClock.now
        _ = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 10 }
        let exact = cache.read(context: current, queueIsSynchronized: true, maximumAge: .zero, now: { now }) { 20 }
        XCTAssertEqual(exact.seconds, 20)

        cache.clear()
        let seeked = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 2 }
        XCTAssertEqual(seeked.seconds, 2)
    }

    func testUnsynchronizedQueueAndInvalidPositionAreNeverReused() {
        var cache = PlaybackPositionCache()
        let now = ContinuousClock.now
        _ = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 10 }
        let unsynchronized = cache.read(context: current, queueIsSynchronized: false, maximumAge: .seconds(1), now: { now }) { 20 }
        XCTAssertEqual(unsynchronized.seconds, 20)
        let invalid = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { .nan }
        XCTAssertTrue(invalid.seconds.isNaN)
        let valid = cache.read(context: current, queueIsSynchronized: true, maximumAge: .seconds(1), now: { now }) { 30 }
        XCTAssertEqual(valid.seconds, 30)
    }
}
