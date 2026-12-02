import XCTest
@testable import SoundWalkCore

/// 東西に延び、途中で北へ曲がる線路と、途中から南へ分かれる支線。
/// 300m 歩いて駅で乗り、15m/s で走って途中の駅に40秒止まり、地下を走る間は GPS が届かず、降りて200m歩く
private enum Line {
    static let origin = GeoPoint(latitude: 35.0, longitude: 139.0)
    static let metersPerDegreeLat = Double.pi / 180 * 6_371_000
    static let metersPerDegreeLon = cos(35.0 * .pi / 180) * metersPerDegreeLat
    static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func point(east x: Double, north y: Double) -> GeoPoint {
        GeoPoint(latitude: origin.latitude + y / metersPerDegreeLat,
                 longitude: origin.longitude + x / metersPerDegreeLon)
    }

    /// 本線（電車が走る所）: (300,0) → (3300,0) → 曲がって (3300,2000)
    static let main: [GeoPoint] = {
        var points: [GeoPoint] = []
        for x in stride(from: 300.0, through: 3000, by: 100) { points.append(point(east: x, north: 0)) }
        // 半径300mで北へ曲がる
        for k in 1...9 {
            let a = Double(k) / 10 * .pi / 2
            points.append(point(east: 3000 + 300 * sin(a), north: 300 - 300 * cos(a)))
        }
        for y in stride(from: 300.0, through: 2000, by: 100) { points.append(point(east: 3300, north: y)) }
        return points
    }()

    static var network: RailNetwork {
        let mainIDs = (0..<main.count).map { Int64($0) }
        // 支線は本線の (1800,0) の節点（添字15）から南へ
        let branchPoints = [main[15]] + stride(from: 100.0, through: 2000, by: 100).map { point(east: 1800, north: -$0) }
        let branchIDs = [Int64(15)] + (0..<(branchPoints.count - 1)).map { Int64(1000 + $0) }
        return RailNetwork(lines: [RailLine(nodeIDs: mainIDs, points: main),
                                   RailLine(nodeIDs: branchIDs, points: branchPoints)])
    }

    static let railLength = Geo.length(main)

    /// 歩く → 電車 → 歩く の GPS の点（揺れ ±noise m）。地下（tunnel の道のりの範囲）では点がない
    static func trip(noise: Double = 15, seed: UInt64 = 7, road: Bool = false,
                     roadOffset: Double = 400) -> [TimedCoordinate] {
        var rng = SeededRandom(seed: seed)
        func jitter(_ p: GeoPoint, _ n: Double) -> GeoPoint {
            GeoPoint(latitude: p.latitude + Double.random(in: -n...n, using: &rng) / metersPerDegreeLat,
                     longitude: p.longitude + Double.random(in: -n...n, using: &rng) / metersPerDegreeLon)
        }
        var points: [TimedCoordinate] = []
        var t = 0.0
        // 300m 歩いて駅へ
        for x in stride(from: 0.0, through: 300, by: 5.6) {
            points.append(TimedCoordinate(timestamp: base + t, coordinate: jitter(point(east: x, north: 0), 5)))
            t += 4
        }
        // 電車（road なら、線路から北へ400m離れた道を同じように走る車）
        let rideStart = t
        var s = 0.0
        var stopped = 0.0
        while s < railLength {
            let inTunnel = s > 3600 && s < 4400
            var p = Geo.point(on: main, at: s)
            if road { p = GeoPoint(latitude: p.latitude + roadOffset / metersPerDegreeLat, longitude: p.longitude) }
            if !inTunnel {
                points.append(TimedCoordinate(timestamp: base + t, coordinate: jitter(p, noise)))
            }
            t += 4
            // 1500m の駅で40秒止まる
            if s >= 1500 && stopped < 40 {
                stopped += 4
            } else {
                s += 15 * 4
            }
        }
        _ = rideStart
        // 降りて北へ200m歩く
        for y in stride(from: 0.0, through: 200, by: 5.6) {
            points.append(TimedCoordinate(timestamp: base + t, coordinate: jitter(point(east: 3300, north: 2000 + y), 5)))
            t += 4
        }
        return points
    }
}

/// 駅から駅へ: 本線の端の2つの駅と、途中の駅（1500m）
private enum Stations {
    static let first = Line.main[0]
    static let middle = Line.point(east: 1800, north: 0)
    static let last = Line.main[Line.main.count - 1]

    static var network: RailNetwork {
        // 線路は同じで、駅を足したもの
        let mainIDs = (0..<Line.main.count).map { Int64($0) }
        let branchPoints = [Line.main[15]] + stride(from: 100.0, through: 2000, by: 100).map { Line.point(east: 1800, north: -$0) }
        let branchIDs = [Int64(15)] + (0..<(branchPoints.count - 1)).map { Int64(1000 + $0) }
        return RailNetwork(lines: [RailLine(nodeIDs: mainIDs, points: Line.main),
                                   RailLine(nodeIDs: branchIDs, points: branchPoints)],
                           stations: [first, middle, last])
    }

    /// 駅まで歩き、電車に乗るが GPS がまばら（90秒ごと）で、駅に長く止まる（点と点の間の速さは8m/sに届かない）。
    /// 降りた駅から少し歩く
    static func sparseRide(seed: UInt64 = 3) -> [TimedCoordinate] {
        var rng = SeededRandom(seed: seed)
        func jitter(_ p: GeoPoint, _ n: Double) -> GeoPoint {
            GeoPoint(latitude: p.latitude + Double.random(in: -n...n, using: &rng) / Line.metersPerDegreeLat,
                     longitude: p.longitude + Double.random(in: -n...n, using: &rng) / Line.metersPerDegreeLon)
        }
        var points: [TimedCoordinate] = []
        var t = 0.0
        for x in stride(from: 0.0, through: 300, by: 5.6) {
            points.append(TimedCoordinate(timestamp: Line.base + t, coordinate: jitter(Line.point(east: x, north: 0), 5)))
            t += 4
        }
        // 駅で少し待つ
        for _ in 0..<5 {
            points.append(TimedCoordinate(timestamp: Line.base + t, coordinate: jitter(first, 10)))
            t += 20
        }
        // 平均 6m/s（止まりながら）で本線を終点まで。90秒ごとの点
        var s = 0.0
        while s < Line.railLength {
            t += 90
            s = min(Line.railLength, s + 6 * 90)
            points.append(TimedCoordinate(timestamp: Line.base + t, coordinate: jitter(Geo.point(on: Line.main, at: s), 20)))
        }
        for y in stride(from: 0.0, through: 200, by: 5.6) {
            t += 4
            points.append(TimedCoordinate(timestamp: Line.base + t,
                                          coordinate: jitter(Line.point(east: 3300, north: 2000 + y), 5)))
        }
        return points
    }

    /// 線路のすぐ脇の道を、駅から駅まで speed m/s で進む（4秒ごと）。jumps なら時々 GPS が大きく飛ぶ
    static func alongside(speed: Double, jumps: Bool = false, seed: UInt64 = 5) -> [TimedCoordinate] {
        var rng = SeededRandom(seed: seed)
        var points: [TimedCoordinate] = []
        var t = 0.0, s = 0.0, k = 0
        while s < 2400 {
            var p = Geo.point(on: Line.main, at: s)
            // 線路から北へ15mの道
            p = GeoPoint(latitude: p.latitude + 15 / Line.metersPerDegreeLat, longitude: p.longitude)
            if jumps, k % 25 == 12 {
                p = GeoPoint(latitude: p.latitude, longitude: p.longitude + Double.random(in: 150...250, using: &rng) / Line.metersPerDegreeLon)
            }
            points.append(TimedCoordinate(timestamp: Line.base + t, coordinate: p))
            t += 4
            s += speed * 4
            k += 1
        }
        return points
    }
}

private struct FixedRails: RailNetworkProvider {
    let network: RailNetwork
    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork { network }
}

private struct FailingRails: RailNetworkProvider {
    struct Failure: Error {}
    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork { throw Failure() }
}

/// 道沿いの経路検索の代役（端点を結ぶ直線）
private struct StraightRouter: LegRouter {
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? { [start, end] }
}

private actor DelayedRails: RailNetworkProvider {
    private let started: XCTestExpectation
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false

    init(started: XCTestExpectation) { self.started = started }

    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork {
        started.fulfill()
        if !released { await withCheckedContinuation { waiting = $0 } }
        return Line.network
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

final class TransitMatcherTests: XCTestCase {
    private func route(_ points: [TimedCoordinate]) -> PlayRoute {
        PlayRoute(segments: [RouteSegment(songStartMs: 0, songEndMs: 600_000, points: points)], hasApproximateEdges: false)
    }

    func testCancellationWhileLoadingRailsDiscardsTheCorrection() async {
        let input = route(Line.trip())
        let firstRequest = expectation(description: "rail network request")
        let rails = DelayedRails(started: firstRequest)
        let work = Task { await TransitMatcher().match(input, rails: rails, using: StraightRouter()) }
        await fulfillment(of: [firstRequest], timeout: 3)
        work.cancel()
        await rails.release()

        let result = await work.value
        XCTAssertEqual(result, TransitMatchResult(route: input, matchedLegs: 0, totalLegs: 0, railStretches: 0))
    }

    func testFindsOneRideAcrossStationStopAndTunnel() {
        let points = Line.trip()
        let ranges = TransitMatcher().candidateRanges(points)
        XCTAssertEqual(ranges.count, 1)
        let ride = try! XCTUnwrap(ranges.first)
        // 乗った駅の近くから降りた駅の近くまで
        XCTAssertLessThan(points[ride.lowerBound].coordinate.distance(to: Line.main[0]), 150)
        XCTAssertLessThan(points[ride.upperBound].coordinate.distance(to: Line.main[Line.main.count - 1]), 150)
    }

    func testWalkingAloneHasNoCandidates() {
        let walk = Line.trip().prefix(50)
        XCTAssertTrue(TransitMatcher().candidateRanges(Array(walk)).isEmpty)
    }

    func testTrainRideSnapsToTheTracks() async throws {
        let points = Line.trip()
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 1)
        let out = try XCTUnwrap(result.route.segments.first?.points)
        // 再生の始まりと終わりの時刻はそのまま。時刻は単調
        XCTAssertEqual(out.first?.timestamp, points.first?.timestamp)
        XCTAssertEqual(out.last?.timestamp, points.last?.timestamp)
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })

        // 電車に乗っていた間の点は、どれも本線の上（支線には入らない）
        let ranges = TransitMatcher().candidateRanges(points)
        let rideStart = points[ranges[0].lowerBound].timestamp, rideEnd = points[ranges[0].upperBound].timestamp
        let onRide = out.filter { $0.timestamp > rideStart && $0.timestamp < rideEnd }
        XCTAssertFalse(onRide.isEmpty)
        for p in onRide {
            XCTAssertLessThan(Geo.project(p.coordinate, onto: Line.main).distance, 1)
        }
        // 地下の区間（GPS がない）も線路の曲がりに沿う: 曲がり角の真ん中の近くを通る
        let curveMiddle = Line.point(east: 3000 + 300 * sin(.pi / 4), north: 300 - 300 * cos(.pi / 4))
        XCTAssertLessThan(out.map { $0.coordinate.distance(to: curveMiddle) }.min()!, 10)
    }

    func testCarOnARoadAwayFromTheTracksIsNotATrain() async {
        let points = Line.trip(road: true)
        XCTAssertFalse(TransitMatcher().candidateRanges(points).isEmpty)  // 速いので候補にはなる
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 0)
    }

    func testFallsBackToRoadsWhenRailsAreUnavailable() async {
        let points = Line.trip()
        let result = await TransitMatcher().match(route(points), rails: FailingRails(), using: StraightRouter())
        XCTAssertEqual(result.railStretches, 0)
        XCTAssertTrue(result.railsUnavailable)
        XCTAssertGreaterThan(result.totalLegs, 0)
    }

    /// 歩いていた（歩数が数えられていた）なら、速く見えても電車の候補にしない。乗り物と出ていれば候補のまま
    func testWalkingStepsRuleOutATrain() {
        let points = Line.trip()
        let seconds = points.last!.timestamp.timeIntervalSince(points.first!.timestamp)
        let walking = MotionTimeline.steady(from: Line.base, seconds: seconds, stepsPerSecond: 1.8, activity: .walking)
        XCTAssertTrue(TransitMatcher(motion: walking).candidateRanges(points).isEmpty)
        let riding = MotionTimeline.steady(from: Line.base, seconds: seconds, stepsPerSecond: 0, activity: .automotive)
        XCTAssertEqual(TransitMatcher(motion: riding).candidateRanges(points).count, 1)
    }

    // MARK: - GPS の揺れ・乗り換え駅・曲の区切り

    /// 電車の中の GPS が大きく揺れて（半分近くの点が線路から50mより離れて）いても、電車とみなす
    func testHeavyDriftStillFollowsTheRails() async {
        let points = Line.trip(noise: 75, seed: 21)
        let far = points.filter { Geo.project($0.coordinate, onto: Line.main).distance > 50 }.count
        XCTAssertGreaterThan(Double(far) / Double(points.count), 0.2)
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 1)
    }

    /// 乗り降りした駅に別の路線（つながっていない線路）がいちばん近くにあっても、乗っていた線路に合わせる
    func testTransferStationWithAnotherLineNearby() async throws {
        let points = Line.trip(noise: 5)
        let ride = try XCTUnwrap(TransitMatcher().candidateRanges(points).first)
        // 降りた所のすぐ脇（線路より近く）に、どこにもつながらない別の路線
        let end = points[ride.upperBound].coordinate
        let other = RailLine(nodeIDs: [9001, 9002], points: [
            GeoPoint(latitude: end.latitude - 0.004, longitude: end.longitude + 0.00002),
            GeoPoint(latitude: end.latitude + 0.004, longitude: end.longitude + 0.00002)])
        let lines = [RailLine(nodeIDs: (0..<Line.main.count).map { Int64($0) }, points: Line.main), other]
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: RailNetwork(lines: lines)),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 1)
    }

    /// 電車に乗っている途中の曲は、乗っていた時間の一部しかなくても、前後の曲の位置も使って見分ける
    func testSongInTheMiddleOfARideUsesSurroundingLocations() async throws {
        let points = Line.trip(noise: 30, seed: 5)
        let ranges = TransitMatcher().candidateRanges(points)
        let ride = try XCTUnwrap(ranges.first)
        // 走っている途中の短い曲（500m・40秒ほど）。この曲の点だけでは短すぎて電車の候補にならない
        let mid = (ride.lowerBound + ride.upperBound) / 2
        let song = Array(points[mid...(mid + 9)])
        XCTAssertTrue(TransitMatcher().candidateRanges(song).isEmpty)
        let context = points.filter { $0.timestamp < song[0].timestamp || $0.timestamp > song[song.count - 1].timestamp }
        let result = await TransitMatcher().match(route(song), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter(), context: context)
        XCTAssertEqual(result.railStretches, 1)
        let out = try XCTUnwrap(result.route.segments.first?.points)
        // 曲の時間の分だけ（始まりと終わりの時刻はそのまま）、線路の上
        XCTAssertEqual(out.first?.timestamp, song.first?.timestamp)
        XCTAssertEqual(out.last?.timestamp, song.last?.timestamp)
        for p in out { XCTAssertLessThan(Geo.project(p.coordinate, onto: Line.main).distance, 1) }
    }

    /// GPS がひどく外れた所が一部にあっても、残りの線路に沿っている所は電車の区間にする
    func testBadStretchDoesNotSpoilTheWholeRide() async throws {
        var points = Line.trip(noise: 5)
        let ride = try XCTUnwrap(TransitMatcher().candidateRanges(points).first)
        // 乗っている途中の1/4ほど、北へ250m外れる（深い切り通し・駅の屋根の下など）
        let a = ride.lowerBound + (ride.upperBound - ride.lowerBound) / 3
        let b = a + (ride.upperBound - ride.lowerBound) / 4
        for k in a...b {
            let c = points[k].coordinate
            points[k].coordinate = GeoPoint(latitude: c.latitude + 250 / Line.metersPerDegreeLat, longitude: c.longitude)
        }
        let stretches = TransitMatcher().railStretches(in: points, network: Line.network)
        XCTAssertGreaterThanOrEqual(stretches.count, 1)
        let covered = stretches.reduce(0) { $0 + Geo.length($1.points.map(\.coordinate)) }
        XCTAssertGreaterThan(covered, Line.railLength * 0.4)
        // 外れた所は電車の区間に入れない
        for stretch in stretches { XCTAssertFalse(stretch.range.contains(a + (b - a) / 2)) }
    }

    /// 線路から200m離れた道路を走る車は、GPS の揺れがあっても電車にしない。
    /// （道路は線路を北へ200mずらしたもの。東西に走る所は線路と並行に200m離れ、北へ走る所は線路に重なる）
    func testCarOnAParallelRoadIsNotATrain() {
        let points = Line.trip(noise: 20, road: true, roadOffset: 200)
        let stretches = TransitMatcher().railStretches(in: points, network: Line.network)
        // 並行して離れている東西の所（曲がる前）は、線路に合わせない
        for stretch in stretches {
            for p in stretch.points {
                XCTAssertGreaterThan(p.coordinate.longitude, Line.point(east: 3000, north: 0).longitude)
            }
        }
    }

    /// 上り・下りのように並んだ線路が別々に描かれ、つながっていなくても、乗り移って進める
    func testParallelUnconnectedTracksAreJoined() throws {
        let up = (0...20).map { Line.point(east: Double($0) * 100, north: 0) }
        let down = (0...20).map { Line.point(east: Double($0) * 100, north: 12) }
        let network = RailNetwork(lines: [RailLine(nodeIDs: (0...20).map { Int64($0) }, points: up),
                                          RailLine(nodeIDs: (0...20).map { Int64(100 + $0) }, points: down)])
        let a = try XCTUnwrap(network.nearest(to: Line.point(east: 50, north: -3)))
        let b = try XCTUnwrap(network.nearest(to: Line.point(east: 1950, north: 15)))
        let path = try XCTUnwrap(network.path(from: a, to: b))
        XCTAssertEqual(Geo.length(path), 1900, accuracy: 40)
    }

    func testShortestPathAlongTheNetwork() throws {
        let network = Line.network
        let a = try XCTUnwrap(network.nearest(to: Line.point(east: 500, north: 10)))
        let b = try XCTUnwrap(network.nearest(to: Line.point(east: 1800, north: -1500)))
        let path = try XCTUnwrap(network.path(from: a, to: b))
        // 本線を1300m進んで、支線を1500m下る
        XCTAssertEqual(Geo.length(path), 1300 + 1500, accuracy: 5)
    }

    // MARK: - 駅から駅へ・線路沿いの道

    /// GPS がまばらで点と点の間の速さがそろわなくても、駅から駅へ歩くより速く動いていれば電車にする
    func testSparseRideFromStationToStationSnapsToTheTracks() async throws {
        let points = Stations.sparseRide()
        XCTAssertTrue(TransitMatcher().candidateRanges(points).isEmpty)  // 速い点の間だけでは見つからない
        XCTAssertFalse(TransitMatcher().stationRideRanges(points).isEmpty)
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Stations.network),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 1)
        let out = try XCTUnwrap(result.route.segments.first?.points)
        // 乗っていた間は線路の上。歩いて駅へ向かった所は線路にしない
        // 電車の最初の点（歩いて着いて駅で待ったあと）から、最後の点まで
        let firstTrain = points.first { $0.timestamp.timeIntervalSince(Line.base) > 400 }!.timestamp
        // 終点に着いてホームに止まっている点は、乗っている間に数えない
        let lastTrain = points[points.count - 38].timestamp
        let rideOut = out.filter { $0.timestamp >= firstTrain && $0.timestamp <= lastTrain }
        XCTAssertFalse(rideOut.isEmpty)
        for p in rideOut { XCTAssertLessThan(Geo.project(p.coordinate, onto: Line.main).distance, 1) }
        let walkOut = out.filter { $0.timestamp < Line.base + 40 }
        XCTAssertTrue(walkOut.allSatisfy { $0.coordinate.distance(to: Line.point(east: 0, north: 0)) < 200 })
    }

    /// 線路沿いの道を歩く: 時々 GPS が飛んで点と点の間が速く見えても、全体では歩く速さなので線路にしない
    func testWalkingAlongTheTracksIsNotATrain() async {
        let points = Stations.alongside(speed: 1.3, jumps: true)
        let matcher = TransitMatcher()
        XCTAssertTrue(matcher.candidateRanges(points).isEmpty)
        XCTAssertTrue(matcher.stationRideRanges(points).isEmpty)
        let result = await matcher.match(route(points), rails: FixedRails(network: Stations.network),
                                         using: StraightRouter())
        XCTAssertEqual(result.railStretches, 0)
    }

    /// 線路沿いの道を自転車で走る: 歩くより速いが、動きの記録が自転車なら線路にしない
    func testCyclingAlongTheTracksIsNotATrain() async {
        let points = Stations.alongside(speed: 5)
        let seconds = points.last!.timestamp.timeIntervalSince(points.first!.timestamp)
        let cycling = MotionTimeline.steady(from: Line.base, seconds: seconds, stepsPerSecond: 0, activity: .cycling)
        let result = await TransitMatcher(motion: cycling).match(route(points), rails: FixedRails(network: Stations.network),
                                                                 using: StraightRouter())
        XCTAssertEqual(result.railStretches, 0)
    }

    /// 駅から駅へ歩いた（時間がかかった）なら、線路沿いでも電車にしない
    func testWalkingFromStationToStationIsNotATrain() {
        let points = Stations.alongside(speed: 1.4)
        XCTAssertTrue(TransitMatcher().stationRideRanges(points).isEmpty)
    }

    // MARK: - 乗っている途中で道沿いにならない

    /// 本線の上を、s0 から s1 まで speed m/s で進む点（4秒ごと。止まっている間は stop 秒、同じ所）。lateral は線路から北へずらす量
    private func run(from s0: Double, to s1: Double, speed: Double, at t: inout Double, stop: Double = 0,
                     noise: Double = 10, lateral: (Double) -> Double = { _ in 0 },
                     rng: inout SeededRandom) -> [TimedCoordinate] {
        var points: [TimedCoordinate] = []
        var s = s0
        var waited = 0.0
        while s <= s1 {
            var p = Geo.point(on: Line.main, at: s)
            p = GeoPoint(latitude: p.latitude + (lateral(s) + Double.random(in: -noise...noise, using: &rng)) / Line.metersPerDegreeLat,
                         longitude: p.longitude + Double.random(in: -noise...noise, using: &rng) / Line.metersPerDegreeLon)
            points.append(TimedCoordinate(timestamp: Line.base + t, coordinate: p))
            t += 4
            if waited < stop { waited += 4 } else { s += speed * 4 }
        }
        return points
    }

    /// 途中の駅で4分止まる（待避）。止まっている間も線路の上で、乗車はひと続き
    func testLongStationStopStaysOnTheTracks() async throws {
        var rng = SeededRandom(seed: 11)
        var t = 0.0
        let points = run(from: 0, to: 1500, speed: 15, at: &t, rng: &rng)
            + run(from: 1500, to: 1500, speed: 15, at: &t, stop: 240, rng: &rng)
            + run(from: 1504, to: Line.railLength, speed: 15, at: &t, rng: &rng)
        let stretches = TransitMatcher().railStretches(in: points, network: Line.network)
        XCTAssertEqual(stretches.count, 1)
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter())
        let out = try XCTUnwrap(result.route.segments.first?.points)
        for p in out { XCTAssertLessThan(Geo.project(p.coordinate, onto: Line.main).distance, 1) }
    }

    /// 駅の手前などで3分ほど徐行する（約16km/h。電車の速さより遅いが歩くより速い）。徐行した所も線路の上
    func testSlowRunningStaysOnTheTracks() async throws {
        var rng = SeededRandom(seed: 12)
        var t = 0.0
        let points = run(from: 0, to: 1500, speed: 15, at: &t, rng: &rng)
            + run(from: 1504, to: 2300, speed: 4.5, at: &t, noise: 2, rng: &rng)
            + run(from: 2320, to: Line.railLength, speed: 15, at: &t, rng: &rng)
        XCTAssertEqual(TransitMatcher().candidateRanges(points).count, 1)
        let result = await TransitMatcher().match(route(points), rails: FixedRails(network: Line.network),
                                                  using: StraightRouter())
        XCTAssertEqual(result.railStretches, 1)
        let out = try XCTUnwrap(result.route.segments.first?.points)
        for p in out { XCTAssertLessThan(Geo.project(p.coordinate, onto: Line.main).distance, 1) }
    }

    /// 乗っている途中で GPS が線路から100mほどずれた所（ビルの谷間・駅の屋根の下）も、線路の上のまま
    func testModerateGPSDriftMidRideStaysOnTheTracks() async throws {
        var rng = SeededRandom(seed: 13)
        var t = 0.0
        let points = run(from: 0, to: Line.railLength, speed: 15, at: &t,
                         lateral: { s in (1200...2400).contains(s) ? 110 : 0 }, rng: &rng)
        let stretches = TransitMatcher().railStretches(in: points, network: Line.network)
        XCTAssertEqual(stretches.count, 1)
        let covered = Geo.length(try XCTUnwrap(stretches.first).points.map(\.coordinate))
        XCTAssertGreaterThan(covered, Line.railLength * 0.85)
    }

    /// 途中の駅で降り、駅から離れて5分歩いてから、また乗った。歩いた所は線路にしない（2つの乗車のまま）
    func testGettingOffAndWalkingAwayIsNotBridged() {
        var rng = SeededRandom(seed: 14)
        var t = 0.0
        var points = run(from: 0, to: 1500, speed: 15, at: &t, rng: &rng)
        // 駅から北へ400m歩いて、戻る
        let station = Geo.point(on: Line.main, at: 1500)
        for k in 0..<75 {
            let y = Double(k < 38 ? k : 75 - k) * 11
            points.append(TimedCoordinate(timestamp: Line.base + t,
                                          coordinate: GeoPoint(latitude: station.latitude + y / Line.metersPerDegreeLat,
                                                               longitude: station.longitude)))
            t += 4
        }
        points += run(from: 1500, to: Line.railLength, speed: 15, at: &t, rng: &rng)
        let stretches = TransitMatcher().railStretches(in: points, network: Line.network)
        XCTAssertEqual(stretches.count, 2)
    }

    // MARK: - 見分けの理由（開発用のログ）

    func testDiagnosisReportsRailRide() throws {
        let diagnosis = TransitMatcher().diagnose(Line.trip(), network: Line.network)
        let ride = try XCTUnwrap(diagnosis.first)
        XCTAssertEqual(ride.outcome, .rail)
        XCTAssertGreaterThan(ride.railCoverage, 0.9)
        XCTAssertGreaterThan(ride.averageSpeed, 8)
    }

    func testDiagnosisExplainsCarAwayFromTheTracks() throws {
        let diagnosis = TransitMatcher().diagnose(Line.trip(road: true), network: Line.network)
        let ride = try XCTUnwrap(diagnosis.first)
        XCTAssertNotEqual(ride.outcome, .rail)
        XCTAssertEqual(ride.railCoverage, 0)
    }

    func testDiagnosisWithoutRails() throws {
        let ride = try XCTUnwrap(TransitMatcher().diagnose(Line.trip(), network: nil).first)
        XCTAssertEqual(ride.outcome, .railsUnavailable)
    }

    func testStationNames() throws {
        let network = RailNetwork(lines: [RailLine(nodeIDs: (0..<Line.main.count).map { Int64($0) }, points: Line.main)],
                                  stations: [Stations.first, Stations.last], stationNames: ["始発", nil])
        XCTAssertEqual(network.stationName(near: Line.point(east: 350, north: 20), within: 300)?.name, "始発")
        XCTAssertNil(network.stationName(near: Stations.last, within: 300))
    }
}
