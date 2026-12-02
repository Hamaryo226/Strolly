import Foundation

/// 2点間の道沿いの経路を返すもの。アプリ側では MapKit の徒歩経路（MKDirections）を使う。
/// 経路が見つからなければ nil。
public protocol LegRouter: Sendable {
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]?
    /// 別の道を含めた候補（最初がいちばん良い経路）。用意していなければ `route` の1本だけ
    func routes(from start: GeoPoint, to end: GeoPoint) async throws -> [[GeoPoint]]
}

public extension LegRouter {
    func routes(from start: GeoPoint, to end: GeoPoint) async throws -> [[GeoPoint]] {
        try await route(from: start, to: end).map { [$0] } ?? []
    }
}

public struct RoadMatchConfig: Sendable, Equatable {
    /// 間引きの許容幅（m）。これより曲がった所は区切りとして残す
    public var simplifyTolerance: Double = 20
    /// 区切り同士の最小間隔（m）。近すぎると、GPSの揺れで道の上を行きつ戻りつする
    public var minAnchorSpacing: Double = 60
    /// 1区間の最大長（直線距離、m）
    public var maxLegLength: Double = 400
    /// これより短い区間は経路検索せずGPSのまま（m）
    public var minLegLength: Double = 25
    /// GPSの軌跡と経路のずれの上限（m）。超えたら別の道とみなして採用しない
    public var maxDeviation: Double = 35
    /// 遠回りの判定: 経路長 > max(直線距離 × ratio, 直線距離 + extra) なら採用しない
    public var maxDetourRatio: Double = 1.5
    public var maxDetourExtra: Double = 60
    /// 位置が届かなかった間（建物の中・地下）とみなす、点と点の時間の間隔（秒）。
    /// その間に動いていれば、どこを通ったか分からないので道に合わせず直線のまま残す
    /// （道に合わせると、地下街や建物の中を歩いたのに外の道を回ったことになる）
    public var unknownGap: TimeInterval = PlayRoute.unknownGap
    /// 点がまばらな区間（間に点がない・点の間隔がこれより広い、m）は、GPSの軌跡に合わせられないので、
    /// 始点・終点とその間の時間から、いちばんありそうな道を選ぶ
    public var sparseSpacing: Double = 150
    /// まばらな区間の道を選ぶときの、ふつうの歩く速さ（m/s）。道のりがこの速さで歩いた距離に近い道を選ぶ
    public var typicalWalkingSpeed: Double = 1.3
    /// これより速くないと歩けない道のりは選ばない（m/s。早歩き〜小走り）
    public var maxWalkingSpeed: Double = 3.0
    /// まばらな区間で選んでよい道のりの上限（直線距離の倍）
    public var maxSparseDetourRatio: Double = 3.0
    /// まばらな区間に途中の点（曲の途中で取り直した位置など）がこれ以下なら、点ごとに区切って道を選ぶ
    /// （始点と終点だけで選ぶと途中の点を無視した道になる。点が多い区間は経路検索の回数を抑えるため区切らない）
    public var maxSparseWaypoints: Int = 3
    /// 歩数計の記録があるとき: 走っていた・自転車だった区間の速さの上限（m/s）と、自転車のふつうの速さ
    public var maxRunningSpeed: Double = 6.0
    public var maxCyclingSpeed: Double = 9.0
    public var typicalCyclingSpeed: Double = 4.5
    /// 歩数がなかった間をその場にいたとみなす最短の長さ（秒）と、その間の点の散らばりの上限（m）。
    /// 散らばりが大きければ、歩数計が数え損ねただけで動いていたとみなす（ベビーカー・ゆっくり歩く等）
    /// 曲の前後の位置（前後の曲を聴いていた間）をどこまで含めて道に合わせるか（秒）。曲の始まり・終わりの地点を
    /// 端として道に合わせると、いちばん近い道（行き止まりの脇道など）に寄ってしまう。前後も含めて通った道を決め、
    /// その上の地点にすれば、続けて聴いた曲の終点と次の曲の始点が同じ道の上の同じ所になる
    public var boundaryContext: TimeInterval = 180
    /// 行き止まりの脇道へ入って戻ってくる、これより短い寄り道（m）は消す。GPS の揺れで点が脇道の方へずれると、
    /// 経路検索がその脇道の奥を通るので、ありえない行き止まりのとげになる（歩いた道に合わせて、分かれ目に留める）
    public var maxSpurLength: Double = 60
    public var minStillDuration: TimeInterval = 20
    public var maxStillSpread: Double = 40

    public init() {}
}

public struct RoadMatchResult: Sendable, Equatable {
    public var route: PlayRoute
    /// 道沿いに補正できた区間の数 / 経路検索した区間の数
    public var matchedLegs: Int
    public var totalLegs: Int

    public var isFullyMatched: Bool { matchedLegs == totalLegs }
}

/// ルートを道に沿うように補正する。
///
/// 1. GPSの点を間引いて区切り（曲がり角など）を決める
/// 2. 区切りの間を `LegRouter` で道沿いの経路に置き換える。遠回りや別の道になった区間はGPSのまま残す
/// 3. GPSの点を道の上に射影し、元の時刻を付け直す（立ち止まった時間も保たれる）
///
/// 各再生ランの開始・終了時刻は変えないので、シークバーとピンの対応はそのまま使える。
public struct RoadMatcher: Sendable {
    public var config: RoadMatchConfig
    /// その再生の時間帯の歩数・動きの種類（あれば使う。なければ速さの見積もりだけで決める）
    public var motion: MotionTimeline?

    public init(config: RoadMatchConfig = .init(), motion: MotionTimeline? = nil) {
        self.config = config
        self.motion = motion
    }

    /// - Parameter context: 曲の前後に記録した位置（曲の間の分は含めない）。曲の端を通った道を決めるのに使う
    public func match(_ route: PlayRoute, using router: some LegRouter,
                      context: [TimedCoordinate] = []) async -> RoadMatchResult {
        var segments: [RouteSegment] = []
        var matched = 0, total = 0
        for segment in route.segments {
            if Task.isCancelled { break }
            let result = await match(points: segment.points, using: router, context: context)
            segments.append(RouteSegment(songStartMs: segment.songStartMs, songEndMs: segment.songEndMs,
                                         points: result.points))
            matched += result.matched
            total += result.total
        }
        if Task.isCancelled { return RoadMatchResult(route: route, matchedLegs: 0, totalLegs: 0) }
        return RoadMatchResult(route: PlayRoute(segments: segments, hasApproximateEdges: route.hasApproximateEdges),
                               matchedLegs: matched, totalLegs: total)
    }

    /// 前後の位置も足して道に合わせ、曲の時間の分だけに切り詰める（端の時刻はそのまま）
    func match(points: [TimedCoordinate], using router: some LegRouter, context: [TimedCoordinate]) async
        -> (points: [TimedCoordinate], matched: Int, total: Int) {
        guard !Task.isCancelled else { return (points, 0, 0) }
        guard let first = points.first?.timestamp, let last = points.last?.timestamp, points.count >= 2 else {
            return await match(points: points, using: router)
        }
        let before = context.filter { $0.timestamp < first && first.timeIntervalSince($0.timestamp) <= config.boundaryContext }
            .sorted { $0.timestamp < $1.timestamp }
        let after = context.filter { $0.timestamp > last && $0.timestamp.timeIntervalSince(last) <= config.boundaryContext }
            .sorted { $0.timestamp < $1.timestamp }
        guard !before.isEmpty || !after.isEmpty else { return await match(points: points, using: router) }
        let result = await match(points: before + points + after, using: router)
        return (Self.clip(result.points, from: first, to: last), result.matched, result.total)
    }

    /// 行きの道（分かれ目からいちばん遠い所まで）を、帰りがそのままなぞっているか
    func isRetraced(_ coords: [GeoPoint]) -> Bool {
        guard let base = coords.first,
              let tip = coords.indices.max(by: { coords[$0].distance(to: base) < coords[$1].distance(to: base) }),
              tip > 0, tip < coords.count - 1, coords[tip].distance(to: base) >= 8 else { return false }
        let outbound = Geo.PreparedPath(Array(coords[...tip]))
        return coords[tip...].allSatisfy { outbound.project($0).distance <= 3 }
    }

    /// 行き止まりへ入って同じ道を戻ってくる短い寄り道を、分かれ目に留める（時刻はそのまま。シークバーの対応は保つ）
    func removingSpurs(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        guard points.count >= 3 else { return points }
        var output = points
        var i = 0
        while i < output.count - 2 {
            let base = output[i].coordinate
            var along = 0.0
            var removed = false
            var k = i + 1
            while k < output.count {
                along += output[k - 1].coordinate.distance(to: output[k].coordinate)
                if along > config.maxSpurLength * 2.2 { break }
                if output[k].coordinate.distance(to: base) > config.maxSpurLength { break }
                // 分かれ目に戻ってきた。行きと同じ道を戻っていれば（道に合わせた行き止まりのとげ）寄り道。
                // GPS のままの点が揺れて戻ってきただけのものは、同じ線の上を戻らないので消さない
                if k > i + 1, along > 8, output[k].coordinate.distance(to: base) < 4,
                   isRetraced(Array(output[i...k].map(\.coordinate))) {
                    for m in (i + 1)..<k { output[m].coordinate = base }
                    i = k
                    removed = true
                    break
                }
                k += 1
            }
            if !removed { i += 1 }
        }
        return output
    }

    /// 時刻 t0 から t1 までの部分（両端は補間した地点）
    static func clip(_ points: [TimedCoordinate], from t0: Date, to t1: Date) -> [TimedCoordinate] {
        guard let a = PlayRoute.interpolate(points, at: t0), let b = PlayRoute.interpolate(points, at: t1) else {
            return points
        }
        return [TimedCoordinate(timestamp: t0, coordinate: a)]
            + points.filter { $0.timestamp > t0 && $0.timestamp < t1 }
            + [TimedCoordinate(timestamp: t1, coordinate: b)]
    }

    func match(points: [TimedCoordinate], using router: some LegRouter) async
        -> (points: [TimedCoordinate], matched: Int, total: Int) {
        guard !Task.isCancelled, points.count >= 2 else { return (points, 0, 0) }
        let original = points
        // 止まっていた間の GPS の揺れ（飛び出した点・その場での散らばり・数 m の揺れ）を抑える
        let settled = StillnessFilter(motion: motion).apply(points)
        // 歩数がなかった間は、その場にいた（GPS の揺れで動いて見えるだけ）
        let points = holdingStill(settled)
        // 位置が届かなかった間（建物の中・地下）で分け、それぞれを道に合わせる。
        // 届かなかった間は、両端とその間の時間から、いちばんありそうな道でつなぐ（見つからなければ直線）
        let breaks = PlayRoute.unknownStretchIndices(points, gap: config.unknownGap)
        guard !breaks.isEmpty else {
            let result = await matchContinuous(points: points, using: router)
            guard !Task.isCancelled else { return (original, 0, 0) }
            return (removingSpurs(result.points), result.matched, result.total)
        }
        var output: [TimedCoordinate] = []
        var matched = 0, total = 0
        var start = 0
        func append(_ pts: [TimedCoordinate]) {
            var pts = pts
            if let last = output.last, let first = pts.first, last.timestamp == first.timestamp { pts.removeFirst() }
            output.append(contentsOf: pts)
        }
        for i in breaks + [points.count - 1] {
            let piece = Array(points[start...i])
            let result = piece.count >= 2 ? await matchContinuous(points: piece, using: router) : (piece, 0, 0)
            guard !Task.isCancelled else { return (original, 0, 0) }
            append(result.0)
            matched += result.1
            total += result.2
            if i < points.count - 1 {
                let gap = [points[i], points[i + 1]]
                total += 1
                if let routed = await sparseRoute(gap, using: router) {
                    append(routed)
                    matched += 1
                } else {
                    append(gap)
                }
                guard !Task.isCancelled else { return (original, 0, 0) }
            }
            start = min(i + 1, points.count - 1)
        }
        for k in 1..<output.count where output[k].timestamp < output[k - 1].timestamp {
            output[k].timestamp = output[k - 1].timestamp
        }
        return (removingSpurs(output), matched, total)
    }

    private func matchContinuous(points: [TimedCoordinate], using router: some LegRouter) async
        -> (points: [TimedCoordinate], matched: Int, total: Int) {
        guard !Task.isCancelled, points.count >= 2 else { return (points, 0, 0) }
        let anchors = anchorIndices(points.map(\.coordinate))
        var output: [TimedCoordinate] = []
        var matched = 0, total = 0

        for (a, b) in zip(anchors, anchors.dropFirst()) {
            guard !Task.isCancelled else { return (points, 0, 0) }
            let leg = Array(points[a...b])
            var piece = leg
            if leg[0].coordinate.distance(to: leg[leg.count - 1].coordinate) >= config.minLegLength {
                total += 1
                if isSparse(leg) {
                    // 点がまばらで軌跡に合わせられない（そのままだと直線になる）。時間から道を選ぶ
                    if let routed = await sparseRouteThrough(leg, using: router) {
                        piece = routed
                        matched += 1
                    }
                } else {
                    let path = try? await router.route(from: leg[0].coordinate, to: leg[leg.count - 1].coordinate)
                    guard !Task.isCancelled else { return (points, 0, 0) }
                    if let path, let accepted = acceptedPath(path, for: leg) {
                        piece = retime(leg, along: accepted.path, projectedProgress: accepted.progress)
                        matched += 1
                    } else if leg.count <= config.maxSparseWaypoints + 2,
                              let routed = await sparseRouteThrough(leg, using: router) {
                        // 点が数個しかなく軌跡に合う道が見つからない（そのままだと直線）。時間から道を選ぶ
                        piece = routed
                        matched += 1
                    }
                }
            }
            if let last = output.last, let first = piece.first, last.coordinate.distance(to: first.coordinate) < 1 {
                piece.removeFirst()
            }
            output.append(contentsOf: piece)
        }

        // 再生ランの開始・終了時刻は必ず保つ。時刻は単調に
        output[0].timestamp = points[0].timestamp
        output[output.count - 1].timestamp = points[points.count - 1].timestamp
        for i in 1..<output.count where output[i].timestamp < output[i - 1].timestamp {
            output[i].timestamp = output[i - 1].timestamp
        }
        return (output, matched, total)
    }

    // MARK: - 区切り

    func anchorIndices(_ coords: [GeoPoint]) -> [Int] {
        let simplified = Geo.douglasPeucker(coords, tolerance: config.simplifyTolerance)
        // 近すぎる区切りは捨てる
        var spaced = [simplified[0]]
        for k in simplified.dropFirst().dropLast()
        where coords[spaced[spaced.count - 1]].distance(to: coords[k]) >= config.minAnchorSpacing {
            spaced.append(k)
        }
        let last = simplified[simplified.count - 1]
        if spaced.count > 1, coords[spaced[spaced.count - 1]].distance(to: coords[last]) < config.minAnchorSpacing {
            spaced.removeLast()
        }
        spaced.append(last)

        // 長すぎる区間は分ける（GPSの揺れで道のりが膨らむので直線距離で測る）
        var result = [spaced[0]]
        for (a, b) in zip(spaced, spaced.dropFirst()) {
            for k in (a + 1)..<max(b, a + 1)
            where coords[result[result.count - 1]].distance(to: coords[k]) >= config.maxLegLength
                && coords[k].distance(to: coords[b]) >= config.minAnchorSpacing {
                result.append(k)
            }
            result.append(b)
        }
        return result
    }

    // MARK: - まばらな区間

    /// 間に点がない・点の間隔が広すぎて、GPSの軌跡に合わせられない区間か
    func isSparse(_ leg: [TimedCoordinate]) -> Bool {
        let length = Geo.length(leg.map(\.coordinate))
        return length / Double(max(leg.count - 1, 1)) > config.sparseSpacing
    }

    /// まばらな区間を、途中の点ごとに区切って道を選ぶ（途中の点を必ず通る）。
    /// 区切った区間ごとに、その区間にかかった時間で道を選ぶので、始点と終点だけで選ぶより外れにくい。
    /// 近すぎる点（立ち止まっていた等）は区切りにしない。どの区間も道が見つからなければ nil
    func sparseRouteThrough(_ leg: [TimedCoordinate], using router: some LegRouter) async -> [TimedCoordinate]? {
        guard leg.count > 2, leg.count <= config.maxSparseWaypoints + 2,
              let end = leg.last?.coordinate else { return await sparseRoute(leg, using: router) }
        var cuts = [0]
        for k in 1..<(leg.count - 1)
        where leg[cuts[cuts.count - 1]].coordinate.distance(to: leg[k].coordinate) >= config.minLegLength
            && leg[k].coordinate.distance(to: end) >= config.minLegLength {
            cuts.append(k)
        }
        cuts.append(leg.count - 1)
        guard cuts.count > 2 else { return await sparseRoute(leg, using: router) }

        var output: [TimedCoordinate] = []
        var routedAny = false
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            guard !Task.isCancelled else { return nil }
            var piece = Array(leg[a...b])
            if let routed = await sparseRoute(piece, using: router) {
                piece = routed
                routedAny = true
            }
            if let last = output.last, let first = piece.first, last.timestamp == first.timestamp {
                piece.removeFirst()
            }
            output.append(contentsOf: piece)
        }
        return routedAny ? output : nil
    }

    /// 始点・終点とその間の時間から、いちばんありそうな道を選ぶ。
    /// 候補のうち、その時間に歩ける道のり（`maxWalkingSpeed`）で、ふつうの速さで歩いた距離にいちばん近い道。
    /// 歩いては間に合わない（乗り物）・候補がない・遠回りすぎるときは nil（直線のまま）
    func sparseRoute(_ leg: [TimedCoordinate], using router: some LegRouter) async -> [TimedCoordinate]? {
        guard !Task.isCancelled, let first = leg.first, let last = leg.last else { return nil }
        let straight = first.coordinate.distance(to: last.coordinate)
        let seconds = last.timestamp.timeIntervalSince(first.timestamp)
        guard straight >= config.minLegLength, seconds > 0 else { return nil }
        guard let estimate = expectedTravel(from: first.timestamp, to: last.timestamp, straight: straight)
        else { return nil }
        let reachable = seconds * estimate.maxSpeed
        guard reachable >= straight else { return nil }
        let expected = max(straight, estimate.distance)
        let limit = min(reachable, max(straight * config.maxSparseDetourRatio, straight + 200))
        let routes = (try? await router.routes(from: first.coordinate, to: last.coordinate)) ?? []
        guard !Task.isCancelled else { return nil }
        let candidates = routes.lazy.filter { $0.count >= 2 }
            .map { (points: $0, length: Geo.length($0)) }
            .filter { $0.length <= limit }
        guard let best = candidates.min(by: { abs($0.length - expected) < abs($1.length - expected) })
        else { return nil }
        return retime(leg, along: Geo.PreparedPath(best.points))
    }

    /// その間に動いたはずの道のりと速さの上限。歩数計の記録があれば実際に歩いた距離、なければふつうの速さで見積もる。
    /// 乗り物に乗っていた・歩いた距離が直線距離の半分にも満たない（歩いて動いたのではない）ときは nil（道に合わせない）
    func expectedTravel(from a: Date, to b: Date, straight: Double) -> (distance: Double, maxSpeed: Double)? {
        let seconds = b.timeIntervalSince(a)
        let walkingGuess = (seconds * config.typicalWalkingSpeed, config.maxWalkingSpeed)
        guard let motion else { return walkingGuess }
        switch motion.dominantActivity(from: a, to: b) {
        case .automotive:
            return nil
        case .cycling:
            return (seconds * config.typicalCyclingSpeed, config.maxCyclingSpeed)
        case let activity:
            guard let walked = motion.walkedDistance(from: a, to: b) else { return walkingGuess }
            if walked < straight * 0.5 { return nil }
            let maxSpeed = activity == .running ? config.maxRunningSpeed : config.maxWalkingSpeed
            // 歩数計の距離には1割ほどの誤差があるので、少し速い分までは歩いたとみなす
            return (walked, max(maxSpeed, walked * 1.2 / seconds))
        }
    }

    /// 歩数がなかった間の点を、その間の平均の地点にそろえる（時刻はそのまま）。
    /// 点の散らばりが大きいとき・乗り物のときは動いていたとみなしてそのまま
    func holdingStill(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        guard let motion, points.count >= 3 else { return points }
        var output = points
        var i = 0
        while i < points.count - 1 {
            var j = i
            while j + 1 < points.count,
                  motion.isStill(from: points[j].timestamp, to: points[j + 1].timestamp) {
                j += 1
            }
            if j > i, points[j].timestamp.timeIntervalSince(points[i].timestamp) >= config.minStillDuration {
                let stretch = points[i...j].map(\.coordinate)
                let center = GeoPoint(latitude: stretch.map(\.latitude).reduce(0, +) / Double(stretch.count),
                                      longitude: stretch.map(\.longitude).reduce(0, +) / Double(stretch.count))
                if stretch.allSatisfy({ $0.distance(to: center) <= config.maxStillSpread }) {
                    for k in i...j { output[k].coordinate = center }
                }
            }
            i = max(j, i + 1)
        }
        return output
    }

    // MARK: - 経路の妥当性

    private func acceptedPath(_ path: [GeoPoint], for leg: [TimedCoordinate]) -> (path: Geo.PreparedPath, progress: [Double])? {
        guard path.count >= 2 else { return nil }
        let raw = leg.map(\.coordinate)
        // 間引いた区間はほぼ直線なので、端点間の直線距離と比べて遠回りを見つける
        let straight = raw[0].distance(to: raw[raw.count - 1])
        let prepared = Geo.PreparedPath(path)
        if prepared.length > max(straight * config.maxDetourRatio, straight + config.maxDetourExtra) { return nil }
        // GPS の点が経路の近くにあるとき、同じ射影を時刻の付け直しに使う。
        var progress: [Double] = []
        progress.reserveCapacity(raw.count)
        for point in raw {
            let projection = prepared.project(point)
            if projection.distance > config.maxDeviation { return nil }
            progress.append(projection.along)
        }
        // 経路がGPSの軌跡から離れていない（別の道・寄り道）
        let rawPath = Geo.PreparedPath(raw)
        guard prepared.sampled(every: 20).allSatisfy({ rawPath.project($0).distance <= config.maxDeviation }) else {
            return nil
        }
        return (prepared, progress)
    }

    // MARK: - 時刻の付け直し

    /// GPSの点を経路上に射影して元の時刻を保ち、経路の曲がり角などの頂点には前後から補間した時刻を付ける
    func retime(_ leg: [TimedCoordinate], along path: Geo.PreparedPath, projectedProgress: [Double]? = nil) -> [TimedCoordinate] {
        let total = path.length
        var progress = projectedProgress ?? (leg.count == 2 ? [0, total] : leg.map { path.project($0.coordinate).along })
        progress[0] = 0
        progress[progress.count - 1] = total
        // GPSの揺れで後戻りしないよう、単調増加に当てはめる（立ち止まった間は平均の位置に留まる）
        var fitted = Geo.isotonic(progress).map { min(max($0, 0), total) }
        fitted[0] = 0
        fitted[fitted.count - 1] = total

        struct Entry { var along: Double; var time: Date; var point: GeoPoint }
        var entries = zip(fitted, leg).map { Entry(along: $0, time: $1.timestamp, point: path.point(at: $0)) }

        var j = 0
        for k in 1..<max(path.points.count - 1, 1) {
            let acc = path.distance(atVertex: k)
            while j + 1 < fitted.count && fitted[j + 1] < acc { j += 1 }
            let time: Date
            if j + 1 >= fitted.count {
                time = leg[leg.count - 1].timestamp
            } else {
                let (s0, t0) = (fitted[j], leg[j].timestamp)
                let (s1, t1) = (fitted[j + 1], leg[j + 1].timestamp)
                if s1 <= s0 {
                    time = t0
                } else {
                    let f = min(max((acc - s0) / (s1 - s0), 0), 1)
                    time = t0.addingTimeInterval(t1.timeIntervalSince(t0) * f)
                }
            }
            entries.append(Entry(along: acc, time: time, point: path.points[k]))
        }

        entries.sort { ($0.along, $0.time) < ($1.along, $1.time) }
        var result: [TimedCoordinate] = []
        result.reserveCapacity(entries.count)
        for entry in entries {
            let time = max(entry.time, result.last?.timestamp ?? entry.time)
            result.append(TimedCoordinate(timestamp: time, coordinate: entry.point))
        }
        return result
    }
}

// MARK: - 幾何の補助

enum Geo {
    /// 原点まわりの平面近似（m）。数百mの範囲なら十分な精度
    struct Plane {
        let origin: GeoPoint
        let kx: Double
        let ky: Double

        init(origin: GeoPoint) {
            self.origin = origin
            ky = .pi / 180 * 6_371_000
            kx = cos(origin.latitude * .pi / 180) * ky
        }

        func xy(_ p: GeoPoint) -> (x: Double, y: Double) {
            ((p.longitude - origin.longitude) * kx, (p.latitude - origin.latitude) * ky)
        }
    }

    static func length(_ path: [GeoPoint]) -> Double {
        zip(path, path.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    /// p を折れ線に射影した点、始点からの道のり、p からの距離
    static func project(_ p: GeoPoint, onto path: [GeoPoint]) -> Projection {
        PreparedPath(path).project(p)
    }

    /// 始点から道のり s の位置
    static func point(on path: [GeoPoint], at s: Double) -> GeoPoint {
        PreparedPath(path).point(at: s)
    }

    /// Douglas–Peucker で残す点の添字（先頭と末尾を含む、昇順）
    static func douglasPeucker(_ coords: [GeoPoint], tolerance: Double) -> [Int] {
        douglasPeucker(coords[...], tolerance: tolerance, checkCancellation: {})
    }

    static func douglasPeucker(_ coords: ArraySlice<GeoPoint>, tolerance: Double,
                               checkCancellation: () throws -> Void) rethrows -> [Int] {
        let count = coords.count
        guard count > 2 else { return Array(0..<count) }
        let plane = Plane(origin: coords[coords.startIndex])
        let xy = coords.map(plane.xy)
        var kept = [0]
        var stack = [(0, count - 1)]
        while let (i, j) = stack.popLast() {
            try checkCancellation()
            guard j > i + 1 else {
                kept.append(j)
                continue
            }
            let (ax, ay) = xy[i], (bx, by) = xy[j]
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var farthest = max(-1, tolerance), index = -1
            for k in (i + 1)..<j {
                let (px, py) = xy[k]
                let offset: (x: Double, y: Double)
                if lengthSquared == 0 {
                    offset = (px - ax, py - ay)
                } else {
                    let f = min(max(((px - ax) * dx + (py - ay) * dy) / lengthSquared, 0), 1)
                    offset = (px - (ax + dx * f), py - (ay + dy * f))
                }
                // 成分の絶対値の和は距離の上限。境界の点と最遠点の判定には従来どおり hypot を使う。
                if abs(offset.x) + abs(offset.y) < farthest { continue }
                let d = hypot(offset.x, offset.y)
                if d > farthest { (farthest, index) = (d, k) }
            }
            if index >= 0, farthest > tolerance {
                // 先に左側を処理し、確定した区間の終点を元の順番で追加する。
                stack.append((index, j))
                stack.append((i, index))
            } else {
                kept.append(j)
            }
        }
        return kept
    }

    /// 単調増加への最小二乗の当てはめ（pool adjacent violators）
    static func isotonic(_ values: [Double]) -> [Double] {
        var blocks: [(sum: Double, count: Int)] = []
        for v in values {
            blocks.append((v, 1))
            while blocks.count > 1 {
                let last = blocks[blocks.count - 1], previous = blocks[blocks.count - 2]
                guard previous.sum / Double(previous.count) > last.sum / Double(last.count) else { break }
                blocks.removeLast()
                blocks[blocks.count - 1] = (previous.sum + last.sum, previous.count + last.count)
            }
        }
        return blocks.flatMap { Array(repeating: $0.sum / Double($0.count), count: $0.count) }
    }
}
