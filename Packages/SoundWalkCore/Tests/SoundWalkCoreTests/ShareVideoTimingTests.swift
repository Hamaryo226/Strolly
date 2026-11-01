import XCTest
@testable import SoundWalkCore

final class ShareVideoTimingTests: XCTestCase {
    func testPhotoPositionRespectsPauseAndSeekRuns() {
        let zero = Date(timeIntervalSince1970: 1000)
        let runs = [PlayRun(songStartMs: 20_000, songEndMs: 25_000, wallStart: zero, wallEnd: zero.addingTimeInterval(5)),
                    PlayRun(songStartMs: 70_000, songEndMs: 80_000, wallStart: zero.addingTimeInterval(10), wallEnd: zero.addingTimeInterval(20))]
        XCTAssertEqual(ShareVideoTiming.songPosition(at: zero.addingTimeInterval(3), runs: runs), 23_000)
        XCTAssertNil(ShareVideoTiming.songPosition(at: zero.addingTimeInterval(7), runs: runs))
        XCTAssertEqual(ShareVideoTiming.songPosition(at: zero.addingTimeInterval(11), runs: runs), 71_000)
    }
    func testClipEndsAtSongEndAndClockHasNoDeviceLatency() {
        let clip = ShareVideoTiming.Clip(startMs: 95_000, durationMs: 15_000, songDurationMs: 100_000)
        XCTAssertEqual(clip.durationMs, 5000)
        XCTAssertEqual(clip.songMs(atVideoSeconds: 1.5), 96_500)
        XCTAssertEqual(clip.songMs(atVideoSeconds: 40), 100_000)
        XCTAssertEqual(ShareVideoTiming.Clip(startMs: -1, durationMs: 60_000, songDurationMs: nil).durationMs, 30_000)
    }
    func testAudioExcerptMustContainEntireClip() {
        let clip = ShareVideoTiming.Clip(startMs: 75_000, durationMs: 15_000, songDurationMs: nil)
        XCTAssertEqual(clip.audioStartMs(fileStartsAtSongMs: 60_000, fileDurationMs: 30_000), 15_000)
        XCTAssertNil(clip.audioStartMs(fileStartsAtSongMs: 80_000, fileDurationMs: 30_000))
        XCTAssertNil(clip.audioStartMs(fileStartsAtSongMs: 60_000, fileDurationMs: 29_999))
    }
}
