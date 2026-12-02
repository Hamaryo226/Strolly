import XCTest
@testable import SoundWalkCore

/// 東へ秒速1.4mで直進し、4秒ごとに位置サンプルを取る歩行を想定
private enum Walk {
    static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let origin = GeoPoint(latitude: 35.0, longitude: 139.0)
    static let speed = 1.4
    static let degreesPerMeterEast = 1 / (111_320 * cos(35.0 * .pi / 180))

    static func position(at seconds: Double) -> GeoPoint {
        GeoPoint(latitude: origin.latitude, longitude: origin.longitude + speed * seconds * degreesPerMeterEast)
    }

    static func samples(from: Double = 0, to: Double = 200, every step: Double = 4) -> [TimedCoordinate] {
        stride(from: from, through: to, by: step).map {
            TimedCoordinate(timestamp: base.addingTimeInterval($0), coordinate: position(at: $0))
        }
    }

    static func run(song: ClosedRange<Int>, wall: ClosedRange<Double>) -> PlayRun {
        PlayRun(songStartMs: song.lowerBound, songEndMs: song.upperBound,
                wallStart: base.addingTimeInterval(wall.lowerBound),
                wallEnd: base.addingTimeInterval(wall.upperBound))
    }
}

final class RouteSlicerTests: XCTestCase {
    private let slicer = RouteSlicer()

    func testSingleRunIsInterpolatedAtBothEnds() throws {
        let route = try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)], locations: Walk.samples())
        XCTAssertEqual(route.segments.count, 1)
        XCTAssertFalse(route.hasApproximateEdges)
        // 内側のサンプル（12,16,…,68秒の15点）＋補間した両端
        XCTAssertEqual(route.segments[0].points.count, 17)
        assertClose(route.startPoint, Walk.position(at: 10))
        assertClose(route.endPoint, Walk.position(at: 70))
        XCTAssertEqual(route.distanceMeters, 84, accuracy: 0.5)
    }

    func testPauseSplitsIntoSegmentsAndMapsSongPosition() throws {
        let runs = [Walk.run(song: 0...30_000, wall: 10...40),
                    Walk.run(song: 30_000...60_000, wall: 100...130)]
        let route = try slicer.slice(runs: runs, locations: Walk.samples())
        XCTAssertEqual(route.segments.count, 2)
        XCTAssertEqual(route.pausePoints.count, 1)
        assertClose(route.pausePoints.first, Walk.position(at: 40))
        // 一時停止中に歩いた60秒分は含まない
        XCTAssertEqual(route.distanceMeters, 84, accuracy: 0.5)

        assertClose(route.coordinate(atSongMs: 15_000), Walk.position(at: 25))
        assertClose(route.coordinate(atSongMs: 30_000), Walk.position(at: 40))  // 一時停止した瞬間
        assertClose(route.coordinate(atSongMs: 45_000), Walk.position(at: 115))
        assertClose(route.coordinate(atSongMs: 999_999), Walk.position(at: 130))
    }

    func testNearestSongPositionForTappedCoordinate() throws {
        let runs = [Walk.run(song: 0...30_000, wall: 10...40),
                    Walk.run(song: 30_000...60_000, wall: 100...130)]
        let route = try slicer.slice(runs: runs, locations: Walk.samples())
        var tapped = Walk.position(at: 115)
        tapped.latitude += 3 / 111_320  // ルートから北に3mずれた場所をタップ
        let ms = try XCTUnwrap(route.songMs(nearest: tapped))
        XCTAssertEqual(Double(ms), 45_000, accuracy: 500)
        let nearest = try XCTUnwrap(route.nearest(to: tapped))
        XCTAssertEqual(nearest.distanceMeters, 3, accuracy: 0.3)

        // 一時停止中に歩いた区間（40〜100秒の地点）はルートではないので、最寄りは区間の端になる
        let duringPause = try XCTUnwrap(route.nearest(to: Walk.position(at: 70)))
        XCTAssertEqual(duringPause.distanceMeters, 42, accuracy: 0.5)
    }

    func testBoundsCoverAllSegments() throws {
        let runs = [Walk.run(song: 0...30_000, wall: 10...40),
                    Walk.run(song: 30_000...60_000, wall: 100...130)]
        let route = try slicer.slice(runs: runs, locations: Walk.samples())
        let bounds = try XCTUnwrap(route.bounds)
        XCTAssertEqual(bounds.southWest.longitude, Walk.position(at: 10).longitude, accuracy: 1e-9)
        XCTAssertEqual(bounds.northEast.longitude, Walk.position(at: 130).longitude, accuracy: 1e-9)
    }

    func testBoundsSkipEmptySegmentsAndIncludeSingletons() throws {
        let empty = RouteSegment(songStartMs: 0, songEndMs: 0, points: [])
        let first = GeoPoint(latitude: 8, longitude: 10)
        let last = GeoPoint(latitude: -4, longitude: 15)
        func segment(_ point: GeoPoint) -> RouteSegment {
            RouteSegment(songStartMs: 0, songEndMs: 0, points: [.init(timestamp: .distantPast, coordinate: point)])
        }
        let route = PlayRoute(segments: [empty, segment(first), empty, segment(last), empty], hasApproximateEdges: false)
        let bounds = try XCTUnwrap(route.bounds)
        XCTAssertEqual(bounds.southWest, GeoPoint(latitude: -4, longitude: 10))
        XCTAssertEqual(bounds.northEast, GeoPoint(latitude: 8, longitude: 15))
        XCTAssertNil(PlayRoute(segments: [empty, empty], hasApproximateEdges: false).bounds)
    }

    func testMissingSamplesNearStartUsesNearestSampleAsApproximation() throws {
        let route = try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)],
                                     locations: Walk.samples(from: 20))
        XCTAssertTrue(route.hasApproximateEdges)
        assertClose(route.startPoint, Walk.position(at: 20))
    }

    func testStationaryAfterLastSampleUsesLastSample() throws {
        // 60秒以降は静止していて更新が来ない
        let route = try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)],
                                     locations: Walk.samples(to: 60))
        XCTAssertTrue(route.hasApproximateEdges)
        assertClose(route.endPoint, Walk.position(at: 60))
    }

    func testStandingStillLongBeforePlaybackHoldsLastPosition() throws {
        // 0〜60秒に歩いたあと、ずっと立ち止まったまま1000秒後から1曲聴いた（更新は来ない）
        let run = Walk.run(song: 0...180_000, wall: 1000...1180)
        XCTAssertThrowsError(try slicer.slice(runs: [run], locations: Walk.samples(to: 60)))

        let route = try slicer.slice(runs: [run], locations: Walk.samples(to: 60), holdsPosition: true)
        XCTAssertFalse(route.hasApproximateEdges)
        assertClose(route.startPoint, Walk.position(at: 60))
        assertClose(route.endPoint, Walk.position(at: 60))
        XCTAssertEqual(route.distanceMeters, 0, accuracy: 0.01)
        assertClose(route.coordinate(atSongMs: 90_000), Walk.position(at: 60))
    }

    func testFailsWhenNoSamplesNearPlayback() {
        XCTAssertThrowsError(try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)],
                                              locations: Walk.samples(from: 500, to: 600))) {
            XCTAssertEqual($0 as? RouteSliceError, .noLocationCoverage)
        }
        XCTAssertThrowsError(try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)], locations: []))
    }

    func testUnsortedSamplesAreAccepted() throws {
        let route = try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)],
                                     locations: Array(Walk.samples().reversed()))
        XCTAssertEqual(route.distanceMeters, 84, accuracy: 0.5)
    }

    func testRepeatedTimestampsStayInsideTheCorrectRuns() throws {
        let locations = Walk.samples(to: 40).flatMap { [$0, $0] }
        let runs = [Walk.run(song: 0...8_000, wall: 4...12),
                    Walk.run(song: 8_000...8_000, wall: 20...20),
                    Walk.run(song: 8_000...20_000, wall: 24...36)]
        let route = try slicer.slice(runs: runs, locations: locations)
        XCTAssertEqual(route.segments.map { segment in
            segment.points.map { $0.timestamp.timeIntervalSince(Walk.base) }
        }, [[4, 8, 8, 12], [20, 20], [24, 28, 28, 32, 32, 36]])
        XCTAssertEqual(try slicer.slice(runs: runs, locations: locations.reversed()), route)
    }

    func testRouteRoundTripsThroughJSON() throws {
        let route = try slicer.slice(runs: [Walk.run(song: 0...60_000, wall: 10...70)], locations: Walk.samples())
        let decoded = try JSONDecoder().decode(PlayRoute.self, from: JSONEncoder().encode(route))
        XCTAssertEqual(decoded, route)
    }

    private func assertClose(_ actual: GeoPoint?, _ expected: GeoPoint, meters: Double = 0.5,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else { return XCTFail("nil", file: file, line: line) }
        XCTAssertLessThan(actual.distance(to: expected), meters, file: file, line: line)
    }
}
