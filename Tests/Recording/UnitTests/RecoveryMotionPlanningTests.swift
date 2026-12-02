import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RecoveryMotionPlanningTests: XCTestCase {
    private let playStart = Date(timeIntervalSinceReferenceDate: 800_003_600)
    private let contextWindow: TimeInterval = 600

    func testNearbyLocationKeepsOnlyStepsUsedByTheSongAndMatchingContext() throws {
        let container = try makeStore(positions: [-30, 10])
        let legacyStart = playStart.addingTimeInterval(-RouteLocationSamples.recoveryLookback)
        let end = playStart.addingTimeInterval(120)
        let start = try XCTUnwrap(recoveryStart(in: container))

        XCTAssertEqual(start, playStart.addingTimeInterval(-contextWindow))
        let legacyRequests = intervals(from: legacyStart, to: end)
        let requests = intervals(from: start, to: end)
        XCTAssertEqual(legacyRequests.count, 96)
        XCTAssertEqual(requests.count, 36)
        XCTAssertEqual(requests, Array(legacyRequests.suffix(requests.count)))
    }

    func testOlderAnchorKeepsEveryBucketForTheStationaryCheck() throws {
        let container = try makeStore(positions: [-1_500, -901.25, 30])
        let context = ModelContext(container)
        let anchor = try XCTUnwrap(RouteLocationSamples.recoveryAnchor(before: playStart, in: context))
        XCTAssertEqual(anchor.timestamp, playStart.addingTimeInterval(-901.25))

        let start = try XCTUnwrap(recoveryStart(in: container))
        XCTAssertEqual(start, playStart.addingTimeInterval(-920))
        let end = playStart.addingTimeInterval(120)
        let legacyStart = playStart.addingTimeInterval(-RouteLocationSamples.recoveryLookback)
        let allIntervals = intervals(from: legacyStart, to: end)
        let steps = allIntervals.map { interval in
            StepBucket(start: interval.start, end: interval.end, steps: interval.end <= start ? 20 : 0)
        }
        let activity = [ActivitySpan(start: legacyStart, activity: .stationary)]
        let legacy = MotionTimeline(steps: steps, activities: activity, end: end)
        let trimmed = MotionTimeline(steps: steps.filter { $0.start >= start }, activities: activity, end: end)
        XCTAssertTrue(legacy.isStill(from: anchor.timestamp, to: end))
        XCTAssertTrue(trimmed.isStill(from: anchor.timestamp, to: end))
        XCTAssertEqual(trimmed.stepCount(from: anchor.timestamp, to: end), legacy.stepCount(from: anchor.timestamp, to: end))
    }

    func testAnchorInTheFirstLegacyBucketKeepsTheFullRange() throws {
        let container = try makeStore(positions: [-1_799, 10])
        XCTAssertNil(try recoveryStart(in: container))
    }

    func testMissingOrExpiredAnchorKeepsTheMatchingContext() throws {
        let container = try makeStore(positions: [-1_801, 10])
        XCTAssertEqual(try recoveryStart(in: container), playStart.addingTimeInterval(-contextWindow))
    }

    private func makeStore(positions: [TimeInterval]) throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let sessionID = UUID()
        for offset in positions {
            container.mainContext.insert(LocationSample(sessionID: sessionID, timestamp: playStart.addingTimeInterval(offset),
                                                        latitude: 35.67, longitude: 139.77, horizontalAccuracy: 5, speed: 0))
        }
        try container.mainContext.save()
        return container
    }

    private func recoveryStart(in container: ModelContainer) throws -> Date? {
        try RouteLocationSamples.recoveryStepStart(at: playStart, maxEdgeGap: 300,
                                                   matchingContext: contextWindow, in: ModelContext(container))
    }

    private func intervals(from start: Date, to end: Date) -> [DateInterval] {
        stride(from: 0.0, to: end.timeIntervalSince(start), by: MotionHistory.bucketLength).map { offset in
            let time = start.addingTimeInterval(offset)
            return DateInterval(start: time, end: min(time.addingTimeInterval(MotionHistory.bucketLength), end))
        }
    }
}
