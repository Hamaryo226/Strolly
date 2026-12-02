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

/// 決まった候補を返す経路検索の代役
private struct AlternatesRouter: LegRouter {
    let candidates: [[GeoPoint]]
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? { candidates.first }
    func routes(from start: GeoPoint, to end: GeoPoint) async throws -> [[GeoPoint]] { candidates }
}

/// どの2点の間にも、まっすぐな道と、北へ200m回り込む道の2つを返す経路検索の代役
private struct DetourRouter: LegRouter {
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? { [start, end] }
    func routes(from start: GeoPoint, to end: GeoPoint) async throws -> [[GeoPoint]] {
        let north = 200 / Street.metersPerDegreeLat
        return [[start, end],
                [start, GeoPoint(latitude: start.latitude + north, longitude: start.longitude),
                 GeoPoint(latitude: end.latitude + north, longitude: end.longitude), end]]
    }
}

/// 東西に通り抜けられる道（y=0、x=-300〜300）と、その真ん中から北へ40m延びる行き止まりの脇道がある所の経路検索の代役。
/// MapKit と同じく、始点・終点をいちばん近い道に寄せてからつなぐ（脇道の近くの点は脇道の奥に寄る）
private struct DeadEndRouter: LegRouter {
    static func point(_ x: Double, _ y: Double) -> GeoPoint { Street.point(east: x, north: y) }

    private func snap(_ p: GeoPoint) -> (onSpur: Bool, s: Double) {
        let origin = Street.origin
        let x = (p.longitude - origin.longitude) * Street.metersPerDegreeLon
        let y = (p.latitude - origin.latitude) * Street.metersPerDegreeLat
        let toRoad = abs(y), toSpur = hypot(x, max(0, y - 40))
        return toSpur < toRoad && y > 0 ? (true, min(y, 40)) : (false, min(max(x, -300), 300))
    }

    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? {
        let a = snap(start), b = snap(end)
        switch (a.onSpur, b.onSpur) {
        case (false, false): return [Self.point(a.s, 0), Self.point(b.s, 0)]
        case (true, false): return [Self.point(0, a.s), Self.point(0, 0), Self.point(b.s, 0)]
        case (false, true): return [Self.point(a.s, 0), Self.point(0, 0), Self.point(0, b.s)]
        case (true, true): return [Self.point(0, a.s), Self.point(0, b.s)]
        }
    }
}

private actor DelayedRoadRouter: LegRouter {
    private let started: XCTestExpectation
    private var waiting: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var requestCount = 0

    init(started: XCTestExpectation) { self.started = started }

    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]? {
        requestCount += 1
        if requestCount == 1 {
            started.fulfill()
            if !released { await withCheckedContinuation { waiting = $0 } }
        }
        return nil
    }

    func release() {
        released = true
        waiting?.resume()
        waiting = nil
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

    func testCancellationDuringDirectionsStopsFurtherRequests() async {
        let input = route(Street.walk().gps)
        let firstRequest = expectation(description: "first walking directions request")
        let router = DelayedRoadRouter(started: firstRequest)
        let work = Task { [matcher] in await matcher.match(input, using: router) }
        await fulfillment(of: [firstRequest], timeout: 3)
        work.cancel()
        await router.release()
        let result = await work.value
        let requests = await router.requestCount

        XCTAssertEqual(requests, 1)
        XCTAssertEqual(result, RoadMatchResult(route: input, matchedLegs: 0, totalLegs: 0))
    }

    /// 建物の中・地下を歩いて位置が届かなかった間は、両端とその間の時間から道を選んでつなぐ（直線のままにしない）
    func testUnknownIndoorGapFollowsTheRoad() async {
        let (gps, _) = Street.walk(noise: 3)
        // 道の途中（100m〜400m の辺り）で3分間、位置が届かなかった
        let before = gps.filter { Geo.project($0.coordinate, onto: Street.road).along < 100 }
        let after = gps.filter { Geo.project($0.coordinate, onto: Street.road).along > 400 }
            .map { TimedCoordinate(timestamp: $0.timestamp.addingTimeInterval(180), coordinate: $0.coordinate) }
        let input = route(before + after)
        XCTAssertEqual(input.unknownStretchCount, 1)

        let result = await matcher.match(input, using: FakeRouter())
        let out = result.route.segments[0].points
        // 届かなかった間も、道の角を通る
        XCTAssertLessThan(out.map { $0.coordinate.distance(to: Street.road[1]) }.min()!, 1)
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })
    }

    /// 始点と終点しかない区間（そのままだと直線になる）も、道を選んでつなぐ
    func testTwoPointLegIsRoutedAlongTheRoad() async {
        let a = TimedCoordinate(timestamp: Street.base, coordinate: Street.road[0])
        let b = TimedCoordinate(timestamp: Street.base + 400, coordinate: Street.road[2])
        let result = await matcher.match(route([a, b]), using: FakeRouter())
        let out = result.route.segments[0].points
        XCTAssertEqual(result.matchedLegs, 1)
        XCTAssertLessThan(out.map { $0.coordinate.distance(to: Street.road[1]) }.min()!, 1)
        XCTAssertEqual(result.route.distanceMeters, Street.length, accuracy: 1)
    }

    /// 道の候補が複数あるときは、かかった時間にいちばん合う道のりの道を選ぶ
    func testPicksTheRouteThatFitsTheElapsedTime() async {
        let start = Street.road[0], end = Street.point(east: 400, north: 0)
        let short = [start, end]  // 400m
        let long = [start, Street.point(east: 0, north: 200), Street.point(east: 400, north: 200), end]  // 800m
        let router = AlternatesRouter(candidates: [short, long])
        func pick(seconds: TimeInterval) async -> Double {
            let a = TimedCoordinate(timestamp: Street.base, coordinate: start)
            let b = TimedCoordinate(timestamp: Street.base + seconds, coordinate: end)
            return await matcher.match(route([a, b]), using: router).route.distanceMeters
        }
        // 5分（1.3m/sで390m）なら近道、10分（780m）なら遠回りの道
        let fast = await pick(seconds: 300), slow = await pick(seconds: 600)
        XCTAssertEqual(fast, 400, accuracy: 1)
        XCTAssertEqual(slow, 800, accuracy: 1)
        // 歩いては間に合わない速さ（乗り物）なら道を選ばない（直線のまま）
        let vehicle = await pick(seconds: 60)
        XCTAssertEqual(vehicle, 400, accuracy: 1)
    }

    /// 曲の途中で取り直した点があれば、その点を通るように区切って道を選ぶ。
    /// 始点と終点だけなら、ゆっくり歩いた時間に合う回り道を選んでしまうが、途中の点がまっすぐな道の上にあれば
    /// まっすぐな道をゆっくり歩いたと分かる
    func testSparseLegIsRoutedThroughMidSongPoints() async {
        let start = Street.road[0], end = Street.point(east: 400, north: 0)
        let a = TimedCoordinate(timestamp: Street.base, coordinate: start)
        let b = TimedCoordinate(timestamp: Street.base + 600, coordinate: end)
        // 始点と終点だけ: 10分で400m（1.3m/sなら780m）なので、800mの回り道を選ぶ
        let endpointsOnly = await matcher.match(route([a, b]), using: DetourRouter()).route
        XCTAssertEqual(endpointsOnly.distanceMeters, 800, accuracy: 1)

        // 1/4・1/2・3/4 の点が、まっすぐな道の上（GPSの揺れで少しずれる）にある
        let mids = [(0.25, 4.0), (0.5, -6.0), (0.75, 5.0)].map { fraction, offset in
            TimedCoordinate(timestamp: Street.base + 600 * fraction,
                            coordinate: Street.point(east: 400 * fraction, north: offset))
        }
        let result = await matcher.match(route([a] + mids + [b]), using: DetourRouter())
        let out = result.route.segments[0].points
        XCTAssertEqual(result.route.distanceMeters, 400, accuracy: 30)
        XCTAssertLessThan(out.map { Geo.project($0.coordinate, onto: [start, end]).distance }.max()!, 10)
        // 途中の点の時刻はそのまま通る。始まりと終わりの時刻も変えない
        for mid in mids {
            XCTAssertLessThan(position(out, at: mid.timestamp).distance(to: mid.coordinate), 1)
        }
        XCTAssertEqual(out.first?.timestamp, a.timestamp)
        XCTAssertEqual(out.last?.timestamp, b.timestamp)
        XCTAssertTrue(zip(out, out.dropFirst()).allSatisfy { $0.timestamp <= $1.timestamp })
    }

    // MARK: - 続けて聴いた曲の切れ目

    /// 通り抜けの道を歩きながら曲が切り替わった。切り替わった時の点が GPS の揺れで脇道の方へずれていても、
    /// 前の曲の終点・次の曲の始点のどちらも行き止まりの脇道に入らず、通った道の上の同じ所になる
    func testSongBoundaryStaysOnTheRoadWalked() async {
        for drift in [18.0, 26.0] {
            var rng = SeededRandom(seed: 4)
            func walk(from x0: Double, to x1: Double, start: Date) -> [TimedCoordinate] {
                stride(from: x0, through: x1, by: 5.6).enumerated().map { k, x in
                    TimedCoordinate(timestamp: start + Double(k) * 4,
                                    coordinate: DeadEndRouter.point(x, Double.random(in: -3...3, using: &rng)))
                }
            }
            let first = walk(from: -300, to: -5.6, start: Street.base)
            let switchAt = first.last!.timestamp + 4
            // 曲が切り替わった時の点（脇道の入り口のそばで、北へずれた）
            let boundary = TimedCoordinate(timestamp: switchAt, coordinate: DeadEndRouter.point(3, drift))
            let second = walk(from: 5.6, to: 300, start: switchAt + 4)
            let songA = first + [boundary], songB = [boundary] + second

            // 前後の曲の位置を使わないと、切れ目が脇道の奥に寄る（直す前の動き）
            let alone = await matcher.match(route(songA), using: DeadEndRouter())
            let aloneEnd = alone.route.segments[0].points.last!.coordinate
            XCTAssertGreaterThan(Geo.project(aloneEnd, onto: [DeadEndRouter.point(-300, 0), DeadEndRouter.point(300, 0)]).distance, 10)

            let a = await matcher.match(route(songA), using: DeadEndRouter(), context: second)
            let b = await matcher.match(route(songB), using: DeadEndRouter(), context: first)
            let aPoints = a.route.segments[0].points, bPoints = b.route.segments[0].points
            let road = [DeadEndRouter.point(-300, 0), DeadEndRouter.point(300, 0)]
            // どちらも脇道に入らない（通り抜けの道の上）
            for p in aPoints + bPoints {
                XCTAssertLessThan(Geo.project(p.coordinate, onto: road).distance, 3, "drift \(drift)")
            }
            // 前の曲の終点と次の曲の始点が同じ所。曲の始まり・終わりの時刻はそのまま
            XCTAssertLessThan(aPoints.last!.coordinate.distance(to: bPoints.first!.coordinate), 3, "drift \(drift)")
            XCTAssertEqual(aPoints.last?.timestamp, switchAt)
            XCTAssertEqual(bPoints.first?.timestamp, switchAt)
            XCTAssertEqual(aPoints.first?.timestamp, songA.first?.timestamp)
            XCTAssertEqual(bPoints.last?.timestamp, songB.last?.timestamp)
        }
    }

    /// 端を隣の曲の端に合わせる。離れすぎていれば合わせない
    func testJoiningRouteEnds() {
        let r = route([TimedCoordinate(timestamp: Street.base, coordinate: Street.road[0]),
                       TimedCoordinate(timestamp: Street.base + 100, coordinate: Street.road[1])])
        let near = Street.point(east: 300, north: 10), far = Street.point(east: 300, north: 150)
        XCTAssertEqual(r.withEnd(at: near, maxShift: 80).segments[0].points.last?.coordinate, near)
        XCTAssertEqual(r.withEnd(at: far, maxShift: 80), r)
        XCTAssertEqual(r.withStart(at: Street.point(east: 0, north: 5), maxShift: 80).segments[0].points.first?.coordinate,
                       Street.point(east: 0, north: 5))
    }

    // MARK: - 歩数・動きの種類

    /// 歩数計の距離があれば、ふつうの速さの見積もりではなく実際に歩いた距離で道を選ぶ
    func testPedometerDistancePicksTheRoute() async {
        let start = Street.road[0], end = Street.point(east: 400, north: 0)
        let a = TimedCoordinate(timestamp: Street.base, coordinate: start)
        let b = TimedCoordinate(timestamp: Street.base + 600, coordinate: end)
        // 10分かかったが、途中で長く立ち止まっていて、歩いたのは410m（毎秒約1歩）
        let paused = MotionTimeline.steady(from: Street.base, seconds: 600, stepsPerSecond: 410.0 / 0.7 / 600,
                                           activity: .walking)
        let short = await RoadMatcher(motion: paused).match(route([a, b]), using: DetourRouter()).route
        XCTAssertEqual(short.distanceMeters, 400, accuracy: 1)
        // 歩数計でも790m歩いていたなら回り道
        let long = MotionTimeline.steady(from: Street.base, seconds: 600, stepsPerSecond: 790.0 / 0.7 / 600,
                                         activity: .walking)
        let detour = await RoadMatcher(motion: long).match(route([a, b]), using: DetourRouter()).route
        XCTAssertEqual(detour.distanceMeters, 800, accuracy: 1)
    }

    /// 乗り物に乗っていた区間は、歩く道に合わせない（直線のまま）
    func testRidingIsNotMatchedToWalkingRoads() async {
        let a = TimedCoordinate(timestamp: Street.base, coordinate: Street.road[0])
        let b = TimedCoordinate(timestamp: Street.base + 400, coordinate: Street.road[2])
        let car = MotionTimeline.steady(from: Street.base, seconds: 400, stepsPerSecond: 0, activity: .automotive)
        let result = await RoadMatcher(motion: car).match(route([a, b]), using: FakeRouter())
        XCTAssertEqual(result.matchedLegs, 0)
        XCTAssertEqual(result.route.distanceMeters, Street.road[0].distance(to: Street.road[2]), accuracy: 1)
    }

    /// 自転車なら、歩いては間に合わない速さでも道に合わせる
    func testCyclingAllowsFasterLegs() async {
        let start = Street.road[0], end = Street.point(east: 2000, north: 0)
        let a = TimedCoordinate(timestamp: Street.base, coordinate: start)
        let b = TimedCoordinate(timestamp: Street.base + 400, coordinate: end)  // 5m/s
        let walking = await matcher.match(route([a, b]), using: DetourRouter())
        XCTAssertEqual(walking.matchedLegs, 0)
        let bike = MotionTimeline.steady(from: Street.base, seconds: 400, stepsPerSecond: 0, activity: .cycling)
        let cycling = await RoadMatcher(motion: bike).match(route([a, b]), using: DetourRouter())
        XCTAssertEqual(cycling.matchedLegs, 1)
        XCTAssertEqual(cycling.route.distanceMeters, 2000, accuracy: 1)
    }

    /// 歩数がなかった間は、GPS が揺れていてもその場に留める。歩いていたなら動かさない
    func testHoldsStillWhileNoStepsWereTaken() async {
        var rng = SeededRandom(seed: 11)
        let spot = Street.point(east: 100, north: 0)
        let jittery = (0...30).map { k in
            TimedCoordinate(timestamp: Street.base + Double(k) * 4,
                            coordinate: GeoPoint(latitude: spot.latitude + Double.random(in: -12...12, using: &rng) / Street.metersPerDegreeLat,
                                                 longitude: spot.longitude + Double.random(in: -12...12, using: &rng) / Street.metersPerDegreeLon))
        }
        let still = MotionTimeline.steady(from: Street.base, seconds: 120, stepsPerSecond: 0, activity: .stationary)
        let held = RoadMatcher(motion: still).holdingStill(jittery)
        XCTAssertEqual(Set(held.map { "\($0.coordinate.latitude),\($0.coordinate.longitude)" }).count, 1)
        XCTAssertLessThan(held[0].coordinate.distance(to: spot), 6)
        XCTAssertEqual(held.map(\.timestamp), jittery.map(\.timestamp))
        let result = await RoadMatcher(motion: still).match(route(jittery), using: FakeRouter())
        XCTAssertLessThan(result.route.distanceMeters, 1)

        let walking = MotionTimeline.steady(from: Street.base, seconds: 120, stepsPerSecond: 1.8, activity: .walking)
        XCTAssertEqual(RoadMatcher(motion: walking).holdingStill(jittery), jittery)
    }

    /// 立ち止まっていて位置が届かなかっただけなら、分からない区間とはみなさない
    func testStandingStillIsNotAnUnknownStretch() {
        let p = Street.road[0], t = Street.base
        let points = [TimedCoordinate(timestamp: t, coordinate: p),
                      TimedCoordinate(timestamp: t + 300, coordinate: p)]
        XCTAssertEqual(route(points).unknownStretchCount, 0)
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
        // 道に合わせられなければ GPS のまま（止まっていた間の揺れだけは抑える）
        XCTAssertEqual(result.route.segments[0].points, StillnessFilter().apply(gps))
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
        // 道に合わせられなければ GPS のまま（止まっていた間の揺れだけは抑える）
        XCTAssertEqual(result.route.segments[0].points, StillnessFilter().apply(gps))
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

final class LineSimplifierTests: XCTestCase {
    func testDropsPointsOnStraightLine() {
        // 東へまっすぐ 100 点（約1mおき）。途中の点は省いて、両端だけ残す
        let line = (0..<100).map { GeoPoint(latitude: 35.0, longitude: 139.0 + Double($0) * 0.00001) }
        let simplified = LineSimplifier.simplify(line, toleranceMeters: 2)
        XCTAssertEqual(simplified.count, 2)
        XCTAssertEqual(simplified.first, line.first)
        XCTAssertEqual(simplified.last, line.last)
    }

    func testKeepsCorners() {
        // 東へ進んでから北へ曲がる。曲がり角は残す
        let east = (0...50).map { GeoPoint(latitude: 35.0, longitude: 139.0 + Double($0) * 0.00001) }
        let north = (1...50).map { GeoPoint(latitude: 35.0 + Double($0) * 0.00001, longitude: 139.0005) }
        let simplified = LineSimplifier.simplify(east + north, toleranceMeters: 2)
        XCTAssertEqual(simplified.count, 3)
        XCTAssertEqual(simplified[1], east.last)
    }

    func testCancelsWhileSimplifyingALine() {
        let line = (0..<5_000).map {
            GeoPoint(latitude: $0.isMultiple(of: 2) ? 35 : 35.0001, longitude: 139 + Double($0) * 0.00001)
        }
        var checks = 0
        XCTAssertThrowsError(try LineSimplifier.simplify(line, toleranceMeters: 2) {
            checks += 1
            if checks == 3 { throw CancellationError() }
        }) { error in
            XCTAssertTrue(error is CancellationError)
            XCTAssertEqual(checks, 3)
        }
    }

    func testKeepsTheSameBoundaryAndFirstTiedPointWithCoincidentEndpoints() {
        let origin = GeoPoint(latitude: 35, longitude: 139)
        let peak = GeoPoint(latitude: 35.0001, longitude: 139.0001)
        let line = [origin, peak, peak, origin]
        let offset = Geo.Plane(origin: origin).xy(peak)
        let distance = hypot(offset.x, offset.y)
        XCTAssertEqual(Geo.douglasPeucker(line, tolerance: distance), [0, 3])
        XCTAssertEqual(Geo.douglasPeucker(line, tolerance: distance.nextDown), [0, 1, 3])
        XCTAssertEqual(Geo.douglasPeucker(line, tolerance: distance.nextUp), [0, 3])
    }
}
