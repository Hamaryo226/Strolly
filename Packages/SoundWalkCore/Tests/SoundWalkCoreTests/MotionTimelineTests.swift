import XCTest
@testable import SoundWalkCore

extension MotionTimeline {
    /// テスト用: from から seconds 秒、20秒ごとの歩数（毎秒 stepsPerSecond 歩、歩幅 stride m）と、ずっと同じ動きの種類
    static func steady(from start: Date, seconds: TimeInterval, stepsPerSecond: Double,
                       stride: Double = 0.7, activity: MotionActivity) -> MotionTimeline {
        var buckets: [StepBucket] = []
        var t = 0.0
        while t < seconds {
            let length = min(20, seconds - t)
            let steps = Int((stepsPerSecond * length).rounded())
            buckets.append(StepBucket(start: start + t, end: start + t + length, steps: steps,
                                      distance: Double(steps) * stride))
            t += length
        }
        return MotionTimeline(steps: buckets, activities: [ActivitySpan(start: start, activity: activity)],
                              end: start + seconds)
    }
}

final class MotionTimelineTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func testProratesStepsAndDistanceByOverlap() throws {
        let timeline = MotionTimeline.steady(from: base, seconds: 100, stepsPerSecond: 2, activity: .walking)
        XCTAssertEqual(try XCTUnwrap(timeline.stepCount(from: base + 10, to: base + 60)), 100, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(timeline.walkedDistance(from: base + 10, to: base + 60)), 70, accuracy: 0.5)
        XCTAssertTrue(timeline.isWalking(from: base, to: base + 100))
        XCTAssertFalse(timeline.isStill(from: base, to: base + 100))
    }

    /// 記録がない時間（許可がない・残っていない）は分からない（0歩とはみなさない）
    func testUncoveredRangeIsUnknown() {
        let timeline = MotionTimeline.steady(from: base, seconds: 60, stepsPerSecond: 0, activity: .stationary)
        XCTAssertNil(timeline.stepCount(from: base + 100, to: base + 200))
        XCTAssertFalse(timeline.isStill(from: base + 100, to: base + 200))
        XCTAssertTrue(timeline.isStill(from: base, to: base + 60))
    }

    /// 乗り物・自転車では歩かずに動くので、歩数がなくても止まっていたとはみなさない
    func testNoStepsInAVehicleIsNotStill() {
        let car = MotionTimeline.steady(from: base, seconds: 120, stepsPerSecond: 0, activity: .automotive)
        XCTAssertFalse(car.isStill(from: base, to: base + 120))
        XCTAssertTrue(car.isRiding(from: base, to: base + 120))
        let bike = MotionTimeline.steady(from: base, seconds: 120, stepsPerSecond: 0, activity: .cycling)
        XCTAssertFalse(bike.isStill(from: base, to: base + 120))
    }

    func testDominantActivityIgnoresUnknown() {
        let timeline = MotionTimeline(steps: [], activities: [
            ActivitySpan(start: base, activity: .walking),
            ActivitySpan(start: base + 30, activity: .unknown),
            ActivitySpan(start: base + 100, activity: .automotive),
        ], end: base + 120)
        XCTAssertEqual(timeline.dominantActivity(from: base, to: base + 120), .walking)
        XCTAssertEqual(timeline.dominantActivity(from: base + 90, to: base + 120), .automotive)
        XCTAssertEqual(timeline.activity(at: base + 110), .automotive)
        XCTAssertNil(timeline.activity(at: base + 200))
    }
}
