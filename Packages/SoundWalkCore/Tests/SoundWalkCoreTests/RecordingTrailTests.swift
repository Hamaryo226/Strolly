import XCTest
@testable import SoundWalkCore

final class RecordingTrailTests: XCTestCase {
    func testTrimRetainsMostRecentPointsWithoutJoiningLines() {
        var trail = RecordingTrail(limit: 3, gap: 120)
        XCTAssertFalse(trail.append(sample(0)))
        trail.append(sample(10))
        trail.append(sample(200))
        XCTAssertTrue(trail.append(sample(210)))
        XCTAssertEqual(trail.lines.map { $0.map(\.longitude) }, [[10], [200, 210]])

        XCTAssertTrue(trail.append(sample(220)))
        XCTAssertEqual(trail.pointCount, 3)
        XCTAssertEqual(trail.lines.map { $0.map(\.longitude) }, [[200, 210, 220]])
    }

    func testExplicitBreakSurvivesShortGap() {
        var trail = RecordingTrail(limit: 5, gap: 120)
        trail.append(sample(0))
        trail.endLine()
        trail.append(sample(5))
        XCTAssertEqual(trail.lines.count, 2)
    }

    func testLongRecordingKeepsExactTailAfterRepeatedCompaction() {
        var trail = RecordingTrail(limit: 5000, gap: 120)
        for index in 0..<20_000 { trail.append(sample(index)) }
        XCTAssertEqual(trail.pointCount, 5000)
        XCTAssertEqual(trail.lines.map { $0.map(\.longitude) }, [Array(15_000..<20_000).map(Double.init)])
    }

    private func sample(_ value: Int) -> TimedCoordinate {
        TimedCoordinate(timestamp: Date(timeIntervalSince1970: Double(value)),
                        coordinate: GeoPoint(latitude: 0, longitude: Double(value)))
    }
}
