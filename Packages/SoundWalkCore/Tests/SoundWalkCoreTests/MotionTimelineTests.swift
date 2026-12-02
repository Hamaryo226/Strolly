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

    func testOrderedLookupRespectsGapsAndHalfOpenBoundaries() {
        let timeline = MotionTimeline(steps: [
            StepBucket(start: base, end: base + 20, steps: 0),
            StepBucket(start: base + 40, end: base + 60, steps: 40, distance: 20),
            StepBucket(start: base + 60, end: base + 80, steps: 0),
        ], activities: [
            ActivitySpan(start: base, activity: .stationary),
            ActivitySpan(start: base + 40, activity: .unknown),
            ActivitySpan(start: base + 40, activity: .walking),
            ActivitySpan(start: base + 60, activity: .automotive),
        ], end: base + 80)

        XCTAssertNil(timeline.stepCount(from: base + 20, to: base + 40))
        XCTAssertEqual(timeline.stepCount(from: base + 30, to: base + 50), 20)
        XCTAssertEqual(timeline.walkedDistance(from: base + 50, to: base + 60), 10)
        XCTAssertEqual(timeline.stepCount(from: base + 60, to: base + 80), 0)
        XCTAssertNil(timeline.stepCount(from: base + 80, to: base + 100))
        XCTAssertNil(timeline.activity(at: base - 1))
        XCTAssertEqual(timeline.activity(at: base + 40), .walking)
        XCTAssertEqual(timeline.dominantActivity(from: base + 40, to: base + 60), .walking)
        XCTAssertEqual(timeline.dominantActivity(from: base + 60, to: base + 80), .automotive)
        XCTAssertNil(timeline.dominantActivity(from: base + 80, to: base + 100))
    }

    func testLegacyMotionDataRetainsOverlapsAndStoredOrderAfterDecodingAndEditing() throws {
        struct StoredTimeline: Codable {
            let steps: [StepBucket]
            let activities: [ActivitySpan]
            let end: Date
        }

        let stored = StoredTimeline(steps: [
            StepBucket(start: base, end: base + 90, steps: 180),
            StepBucket(start: base + 20, end: base + 30, steps: 20),
            StepBucket(start: base + 100, end: base + 120, steps: 0),
        ], activities: [
            ActivitySpan(start: base + 20, activity: .walking),
            ActivitySpan(start: base, activity: .cycling),
            ActivitySpan(start: base + 80, activity: .automotive),
        ], end: base + 120)
        let data = try JSONEncoder().encode(stored)
        var timeline = try JSONDecoder().decode(MotionTimeline.self, from: data)
        XCTAssertEqual(timeline.activities, stored.activities)
        XCTAssertEqual(timeline.stepCount(from: base + 60, to: base + 80), 40)
        XCTAssertEqual(timeline.dominantActivity(from: base + 10, to: base + 60), .cycling)
        XCTAssertEqual(timeline.activity(at: base + 50), .cycling)
        let roundTrip = try JSONDecoder().decode(StoredTimeline.self, from: JSONEncoder().encode(timeline))
        XCTAssertEqual(roundTrip.steps, stored.steps)
        XCTAssertEqual(roundTrip.activities, stored.activities)
        XCTAssertEqual(roundTrip.end, stored.end)

        timeline.steps = [stored.steps[1], stored.steps[2]]
        XCTAssertNil(timeline.stepCount(from: base + 60, to: base + 80))
        timeline.steps.insert(stored.steps[0], at: 0)
        XCTAssertEqual(timeline.stepCount(from: base + 60, to: base + 80), 40)
        timeline.activities.sort { $0.start < $1.start }
        XCTAssertEqual(timeline.activity(at: base + 50), .walking)
        timeline.activities.append(ActivitySpan(start: base + 10, activity: .stationary))
        XCTAssertEqual(timeline.activity(at: base + 50), .stationary)
    }
}
