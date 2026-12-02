import XCTest
@testable import SoundWalkCore

final class PlaybackWakeRecoveryTests: XCTestCase {
    private let before = PlaybackWakeRecovery.Position(session: 1, entryID: "entry-1", seconds: 16)

    func testPausedAtLockPositionCanResumeWithoutNotification() {
        XCTAssertTrue(shouldResume(.paused, at: 16.2))
        XCTAssertTrue(shouldResume(.interrupted, at: 16))
    }

    func testPauseAfterPlaybackContinuedInBackgroundStaysPaused() {
        XCTAssertFalse(shouldResume(.paused, at: 22))
        XCTAssertFalse(shouldResume(.paused, at: 0))
    }

    func testKnownInterruptionOverridesPositionHeuristic() {
        XCTAssertTrue(shouldResume(.interrupted, at: 24, interruption: .permitsResume))
        XCTAssertFalse(shouldResume(.paused, at: 16, interruption: .blocksResume))
    }

    func testPlaybackAlreadyPlayingOrEndedDoesNotRestart() {
        XCTAssertFalse(shouldResume(.playing, at: 17))
        XCTAssertFalse(shouldResume(.stopped, at: 16, interruption: .permitsResume))
        XCTAssertFalse(shouldResume(.paused, at: 179.7, interruption: .permitsResume))
    }

    func testQueueOrEntryChangesPreventRecovery() {
        XCTAssertFalse(shouldResume(.paused, at: 16, session: 2))
        XCTAssertFalse(shouldResume(.paused, at: 16, entryID: "entry-2"))
    }

    func testInvalidPositionPreventsRecovery() {
        XCTAssertFalse(shouldResume(.interrupted, at: .nan, interruption: .permitsResume))
        XCTAssertFalse(shouldResume(.paused, at: -1))
    }

    private func shouldResume(_ status: PlaybackWakeRecovery.Status, at seconds: TimeInterval, session: UInt64 = 1,
                              entryID: String = "entry-1", interruption: PlaybackWakeRecovery.Interruption = .unknown) -> Bool {
        PlaybackWakeRecovery.shouldResume(from: before, to: .init(session: session, entryID: entryID, seconds: seconds),
                                          status: status, duration: 180, interruption: interruption)
    }
}
