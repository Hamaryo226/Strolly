import XCTest
@testable import SoundWalkCore

/// 東へ300m進んで北へ200m曲がるL字の道を、秒速1.4mで歩く想定
private enum Street {
    static let origin = GeoPoint(latitude: 35.0, longitude: 139.0)
    static let metersPerDegreeLat = Double.pi / 180 * 6_371_000
    static let metersPerDegreeLon = cos(35.0 * .pi / 180) * metersPerDegreeLat

    static func point(east x: Double, north y: Double) -> GeoPoint {
        GeoPoint(latitude: origin.latitude + y / metersPerDegreeLat,
                 longitude: origin.longitude + x / metersPerDegreeLon)
    }

    static let road = [point(east: 0, north: 0), point(east: 300, north: 0), point(east: 300, north: 200)]
    static let length = 500.0
    static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// GPSの揺れ（±noise m）を乗せた歩行。stopAt m 地点で stopFor 秒立ち止まる
    static func walk(noise: Double = 8, step: TimeInterval = 4, seed: UInt64 = 3,
                     stopAt: Double? = nil, stopFor: TimeInterval = 0) -> (gps: [TimedCoordinate], truth: [TimedCoordinate]) {
        var rng = SeededRandom(seed: seed)
        var gps: [TimedCoordinate] = [], truth: [TimedCoordinate] = []
        var t = 0.0
        while true {
            var moving = t
            if let stopAt, t >= stopAt / 1.4 { moving = max(stopAt / 1.4, t - stopFor) }
            let s = min(moving * 1.4, length)
            let p = Geo.point(on: road, at: s)
            let noisy = GeoPoint(latitude: p.latitude + Double.random(in: -noise...noise, using: &rng) / metersPerDegreeLat,
                                 longitude: p.longitude + Double.random(in: -noise...noise, using: &rng) / metersPerDegreeLon)
            let time = base.addingTimeInterval(t)
            gps.append(TimedCoordinate(timestamp: time, coordinate: noisy))
            truth.append(TimedCoordinate(timestamp: time, coordinate: p))
            if s >= length { break }
            t += step
        }
        return (gps, truth)
    }

    /// その道に沿った区間を返す経路検索の代役
    static func subPath(from a: GeoPoint, to b: GeoPoint) -> [GeoPoint] {
        let sa = Geo.project(a, onto: road).along, sb = Geo.project(b, onto: road).along
        let (lo, hi) = (min(sa, sb), max(sa, sb))
        var path = [Geo.point(on: road, at: lo)]
        var acc = 0.0
        for (p, q) in zip(road, road.dropFirst()) {
            acc += p.distance(to: q)
            if acc > lo && acc < hi { path.append(q) }
        }
        path.append(Geo.point(on: road, at: hi))
        return sb < sa ? path.reversed() : path
    }
}

private struct FakeRouter: LegRouter {
    var transform: @Sendable ([GeoPoint]) -> [GeoPoint]? = { $0 }
    var fails = false

    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? {
        if fails { throw URLError(.timedOut) }
        return transform(Street.subPath(from: start, to: end))
    }
}

final class RoadMatcherTests: XCTestCase {
    private let matcher = RoadMatcher()

    private func route(_ points: [TimedCoordinate]) -> PlayRoute {
        PlayRoute(segments: [RouteSegment(songStartMs: 0, songEndMs: 300_000, points: points)],
                  hasApproximateEdges: false)
    }

    private func position(_ points: [TimedCoordinate], at t: Date) -> GeoPoint {
        PlayRoute.interpolate(points, at: t)!
    }

    func testSnapsNoisyWalkOntoTheRoad() async {
        let (gps, truth) = Street.walk()
        let result = await matcher.match(route(gps), using: FakeRouter())
        let points = result.route.segments[0].points

        XCTAssertTrue(result.isFullyMatched)
        XCTAssertGreaterThan(result.totalLegs, 0)
        // すべての点が道の上
        for p in points { XCTAssertLessThan(Geo.project(p.coordinate, onto: Street.road).distance, 0.5) }
        // 角を通る
        XCTAssertLessThan(points.map { $0.coordinate.distance(to: Street.road[1]) }.min()!, 1)
        // 距離が実際の道の長さに近い（GPSのままだと揺れで膨らむ）
        XCTAssertEqual(result.route.distanceMeters, Street.length, accuracy: 20)
        XCTAssertGreaterThan(route(gps).distanceMeters, Street.length * 1.3)

        // ピン位置の誤差が小さくなる
        let span = gps.last!.timestamp.timeIntervalSince(gps[0].timestamp)
        let times = (0...200).map { gps[0].timestamp.addingTimeInterval(span * Double($0) / 200) }
        let rawError = times.map { position(gps, at: $0).distance(to: position(truth, at: $0)) }.reduce(0, +)
        let matchedError = times.map { position(points, at: $0).distance(to: position(truth, at: $0)) }.reduce(0, +)
        XCTAssertLessThan(matchedError, rawError * 0.7)
    }

    func testKeepsRunTimesAndMonotonicTimestamps() async {
        let (gps, _) = Street.walk()
        let points = await matcher.match(route(gps), using: FakeRouter()).route.segments[0].points
        XCTAssertEqual(points.first?.timestamp, gps.first?.timestamp)
        XCTAssertEqual(points.last?.timestamp, gps.last?.timestamp)
        for (a, b) in zip(points, points.dropFirst()) { XCTAssertLessThanOrEqual(a.timestamp, b.timestamp) }
    }

    func testPinStaysStillWhileStopped() async {
        let (gps, _) = Street.walk(stopAt: 150, stopFor: 40)
        let points = await matcher.match(route(gps), using: FakeRouter()).route.segments[0].points
        let stopStart = Street.base.addingTimeInterval(150 / 1.4 + 6)
        let stopEnd = Street.base.addingTimeInterval(150 / 1.4 + 34)
        // ±8mの揺れがあるので、立ち止まっていても数m程度は動く
        XCTAssertLessThan(position(points, at: stopStart).distance(to: position(points, at: stopEnd)), 12)
    }

    func testRejectsDetour() async {
        let (gps, _) = Street.walk()
        let detour = FakeRouter(transform: { path in
            let mid = path[path.count / 2]
            let far = GeoPoint(latitude: mid.latitude + 150 / Street.metersPerDegreeLat, longitude: mid.longitude)
            return Array(path[..<(path.count / 2)]) + [far, mid] + Array(path[(path.count / 2)...])
        })
        let result = await matcher.match(route(gps), using: detour)
        XCTAssertEqual(result.matchedLegs, 0)
        XCTAssertEqual(result.route.segments[0].points, gps)
    }

    func testRejectsParallelStreet() async {
        let (gps, _) = Street.walk()
        let parallel = FakeRouter(transform: { path in
            path.map { GeoPoint(latitude: $0.latitude + 60 / Street.metersPerDegreeLat, longitude: $0.longitude) }
        })
        let result = await matcher.match(route(gps), using: parallel)
        XCTAssertEqual(result.matchedLegs, 0)
    }

    func testFallsBackToGPSWhenRoutingFails() async {
        let (gps, _) = Street.walk()
        let result = await matcher.match(route(gps), using: FakeRouter(fails: true))
        XCTAssertEqual(result.matchedLegs, 0)
        XCTAssertEqual(result.route.segments[0].points, gps)
    }

    func testInvariantsAcrossNoiseAndSampling() async {
        for seed in 0..<30 as Range<UInt64> {
            for (noise, step) in [(3.0, 4.0), (8.0, 4.0), (12.0, 4.0), (8.0, 15.0), (5.0, 30.0)] {
                let (gps, _) = Street.walk(noise: noise, step: step, seed: seed)
                let result = await matcher.match(route(gps), using: FakeRouter())
                let points = result.route.segments[0].points
                XCTAssertEqual(points.first?.timestamp, gps.first?.timestamp)
                XCTAssertEqual(points.last?.timestamp, gps.last?.timestamp)
                XCTAssertTrue(zip(points, points.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })
                XCTAssertTrue(result.isFullyMatched, "seed \(seed) noise \(noise) step \(step)")
                XCTAssertEqual(result.route.distanceMeters, Street.length, accuracy: 30)
            }
        }
    }

    func testIsotonicFit() {
        XCTAssertEqual(Geo.isotonic([1, 3, 2, 4]), [1, 2.5, 2.5, 4])
        XCTAssertEqual(Geo.isotonic([5, 4, 3]), [4, 4, 4])
    }
}
