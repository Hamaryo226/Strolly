import XCTest
@testable import SoundWalkCore

final class LocationRestScheduleTests: XCTestCase {
    func testRestRequiresAnAnchorEvenAfterWaitingForAGoodFix() {
        let start = ContinuousClock.now
        var schedule = LocationRestSchedule()
        schedule.observeMovement(at: start)
        XCTAssertNil(schedule.deadline)
        XCTAssertNil(schedule.action(at: start + .seconds(600)))
        XCTAssertFalse(schedule.isResting)

        schedule.setAnchor(at: start + .seconds(620))
        XCTAssertEqual(schedule.deadline, start + .seconds(710))
        XCTAssertNil(schedule.action(at: start + .seconds(709)))
        XCTAssertEqual(schedule.action(at: start + .seconds(710)), .reduceAccuracy)
    }

    func testPositionAndMotionUpdatesPostponeTheSameRestDeadline() {
        let start = ContinuousClock.now
        var schedule = LocationRestSchedule()
        schedule.setAnchor(at: start)
        schedule.setAnchor(at: start + .seconds(30))
        schedule.observeMovement(at: start + .seconds(55))
        XCTAssertNil(schedule.action(at: start + .seconds(90)))
        XCTAssertEqual(schedule.deadline, start + .seconds(145))
        XCTAssertEqual(schedule.action(at: start + .seconds(145)), .reduceAccuracy)
        XCTAssertTrue(schedule.isResting)
    }

    func testRestingEmitsOneCurrentAnchorAfterSuspensionAndMotionRestartsTheDelay() {
        let start = ContinuousClock.now
        var schedule = LocationRestSchedule()
        schedule.setAnchor(at: start)
        XCTAssertEqual(schedule.action(at: start + .seconds(90)), .reduceAccuracy)
        XCTAssertNil(schedule.action(at: start + .seconds(119)))
        XCTAssertEqual(schedule.action(at: start + .seconds(120)), .repeatAnchor)

        let wake = start + .seconds(305)
        XCTAssertEqual(schedule.action(at: wake), .repeatAnchor)
        XCTAssertNil(schedule.action(at: wake))
        XCTAssertEqual(schedule.deadline, wake + .seconds(30))
        schedule.leaveRest(at: wake + .seconds(1))
        XCTAssertFalse(schedule.isResting)
        XCTAssertNil(schedule.action(at: wake + .seconds(30)))
        XCTAssertEqual(schedule.deadline, wake + .seconds(91))
    }

    func testContinuousMovementChecksTheDeadlineFortyTimesInAnHour() throws {
        let start = ContinuousClock.now
        var schedule = LocationRestSchedule()
        schedule.setAnchor(at: start)
        var scheduledCheck = try XCTUnwrap(schedule.deadline)
        var checkCount = 0
        // Simulate keeping the already-armed task while new locations arrive between its checks.
        for seconds in 1...3_600 {
            let now = start + .seconds(seconds)
            if seconds.isMultiple(of: 2) { schedule.setAnchor(at: now) }
            if now == scheduledCheck {
                checkCount += 1
                XCTAssertNil(schedule.action(at: now))
                scheduledCheck = try XCTUnwrap(schedule.deadline)
            }
        }
        XCTAssertEqual(checkCount, 40)
    }
}
