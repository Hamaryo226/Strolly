import XCTest
@testable import SoundWalkCore

final class StillnessFilterTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_780_000_000)
    private let origin = GeoPoint(latitude: 35.5418, longitude: 139.4459)
    private let metersPerDegreeLat = 111_320.0
    private var metersPerDegreeLon: Double { 111_320 * cos(origin.latitude * .pi / 180) }

    private func at(_ seconds: TimeInterval, east: Double, north: Double) -> TimedCoordinate {
        TimedCoordinate(timestamp: base.addingTimeInterval(seconds),
                        coordinate: GeoPoint(latitude: origin.latitude + north / metersPerDegreeLat,
                                             longitude: origin.longitude + east / metersPerDegreeLon))
    }

    /// 駅の中で3分間その場にいて、位置が ±25m 飛び回る
    private func jitteringStay(seconds: Int = 180, every step: Int = 5) -> [TimedCoordinate] {
        var generator = SeededGenerator(seed: 7)
        return stride(from: 0, through: seconds, by: step).map { t in
            at(TimeInterval(t), east: Double.random(in: -25...25, using: &generator),
               north: Double.random(in: -25...25, using: &generator))
        }
    }

    func testJitteringStayCollapsesToOneSpot() {
        let settled = StillnessFilter().apply(jitteringStay())
        let spots = Set(settled.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" })
        XCTAssertEqual(spots.count, 1)
        // 真ん中の近く
        XCTAssertLessThan(settled[0].coordinate.distance(to: origin), 12)
        // 時刻は変えない
        XCTAssertEqual(settled.map(\.timestamp), jitteringStay().map(\.timestamp))
    }

    func testStraightWalkIsKept() {
        // 1.3m/s でまっすぐ2分歩く（4秒ごと）
        let walk = stride(from: 0, through: 120, by: 4).map { at(TimeInterval($0), east: Double($0) * 1.3, north: 0) }
        XCTAssertEqual(StillnessFilter().apply(walk), walk)
    }

    func testSlowWalkThroughRadiusIsNotCollapsed() {
        // 0.9m/s でまっすぐ50秒（45m）。半径30mに収まるが、始めと終わりが離れているのでまとめない
        let walk = stride(from: 0, through: 50, by: 5).map { at(TimeInterval($0), east: Double($0) * 0.9, north: 0) }
        XCTAssertEqual(StillnessFilter().apply(walk), walk)
    }

    func testStayThenWalkAwayKeepsTheWalk() {
        let stay = jitteringStay(seconds: 90)
        let walk = stride(from: 95, through: 180, by: 5).map { at(TimeInterval($0), east: Double($0 - 90) * 1.4, north: 0) }
        let settled = StillnessFilter().apply(stay + walk)
        // 止まっていた間はまとまる
        XCTAssertEqual(Set(settled.prefix(15).map(\.coordinate.latitude)).count, 1)
        // 歩いて離れた所はそのまま
        XCTAssertEqual(Array(settled.suffix(10)), Array(walk.suffix(10)))
    }

    func testSpikeIsPulledBack() {
        let points = [at(0, east: 0, north: 0), at(5, east: 6, north: 0), at(10, east: 80, north: 60),
                      at(15, east: 12, north: 0), at(20, east: 18, north: 0)]
        let settled = StillnessFilter().removingSpikes(points)
        XCTAssertLessThan(settled[2].coordinate.distance(to: at(10, east: 9, north: 0).coordinate), 1)
    }

    func testSmallMovesAreHeldInPlace() {
        let points = [at(0, east: 0, north: 0), at(5, east: 2, north: 1), at(10, east: -1, north: 3),
                      at(15, east: 10, north: 0)]
        let settled = StillnessFilter().holdingSmallMoves(points)
        XCTAssertEqual(settled[1].coordinate, points[0].coordinate)
        XCTAssertEqual(settled[2].coordinate, points[0].coordinate)
        XCTAssertEqual(settled[3].coordinate, points[3].coordinate)
    }

    func testStayIsKeptWhileRiding() {
        let stay = jitteringStay()
        let motion = MotionTimeline(steps: [], activities: [ActivitySpan(start: base, activity: .automotive)],
                                    end: base.addingTimeInterval(200))
        let settled = StillnessFilter(motion: motion).collapsingStays(stay)
        XCTAssertEqual(settled, stay)
    }

    func testStayIsKeptWhenStepsSayWalkingAround() {
        let stay = jitteringStay()
        // 3分で300歩（約210m）歩き回っていた
        let motion = MotionTimeline(steps: [StepBucket(start: base, end: base.addingTimeInterval(180), steps: 300)],
                                    activities: [ActivitySpan(start: base, activity: .walking)],
                                    end: base.addingTimeInterval(200))
        XCTAssertEqual(StillnessFilter(motion: motion).collapsingStays(stay), stay)
    }
}

/// 毎回同じ並びになる乱数（揺れの試験用）
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
