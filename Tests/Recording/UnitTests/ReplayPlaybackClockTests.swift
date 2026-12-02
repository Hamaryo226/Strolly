import XCTest

final class ReplayPlaybackClockTests: XCTestCase {
    func testResetSkipsTimeSpentAwayAndRetainsSubsecondPrecision() throws {
        var clock = ReplayPlaybackClock()
        let start = ContinuousClock.now
        XCTAssertNil(clock.elapsed(at: start))
        XCTAssertEqual(try XCTUnwrap(clock.elapsed(at: start + .milliseconds(50))), 0.05, accuracy: 0.0001)
        clock.reset()

        let resumed = start + .seconds(5 * 60)
        XCTAssertNil(clock.elapsed(at: resumed))
        XCTAssertEqual(try XCTUnwrap(clock.elapsed(at: resumed + .milliseconds(50))), 0.05, accuracy: 0.0001)
        XCTAssertNil(clock.elapsed(at: resumed + .milliseconds(50)))
    }
}
