import Foundation

/// 2点間の道沿いの経路を返すもの。アプリ側では MapKit の徒歩経路（MKDirections）を使う。
/// 経路が見つからなければ nil。
public protocol LegRouter: Sendable {
    func route(from start: GeoPoint, to end: GeoPoint) async throws -> [GeoPoint]?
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

    public init(config: RoadMatchConfig = .init()) {
        self.config = config
    }

    public func match(_ route: PlayRoute, using router: some LegRouter) async -> RoadMatchResult {
        var segments: [RouteSegment] = []
        var matched = 0, total = 0
        for segment in route.segments {
            let result = await match(points: segment.points, using: router)
            segments.append(RouteSegment(songStartMs: segment.songStartMs, songEndMs: segment.songEndMs,
                                         points: result.points))
            matched += result.matched
            total += result.total
        }
        return RoadMatchResult(route: PlayRoute(segments: segments, hasApproximateEdges: route.hasApproximateEdges),
                               matchedLegs: matched, totalLegs: total)
    }

    func match(points: [TimedCoordinate], using router: some LegRouter) async
        -> (points: [TimedCoordinate], matched: Int, total: Int) {
        guard points.count >= 2 else { return (points, 0, 0) }
        let anchors = anchorIndices(points.map(\.coordinate))
        var output: [TimedCoordinate] = []
        var matched = 0, total = 0

        for (a, b) in zip(anchors, anchors.dropFirst()) {
            let leg = Array(points[a...b])
            var piece = leg
            if leg[0].coordinate.distance(to: leg[leg.count - 1].coordinate) >= config.minLegLength {
                total += 1
                let path = try? await router.route(from: leg[0].coordinate, to: leg[leg.count - 1].coordinate)
                if let path, isAcceptable(path, for: leg) {
                    piece = retime(leg, along: path)
                    matched += 1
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

    // MARK: - 経路の妥当性

    func isAcceptable(_ path: [GeoPoint], for leg: [TimedCoordinate]) -> Bool {
        guard path.count >= 2 else { return false }
        let raw = leg.map(\.coordinate)
        // 間引いた区間はほぼ直線なので、端点間の直線距離と比べて遠回りを見つける
        let straight = raw[0].distance(to: raw[raw.count - 1])
        let length = Geo.length(path)
        if length > max(straight * config.maxDetourRatio, straight + config.maxDetourExtra) { return false }
        // GPSの点がすべて経路の近くにある
        if raw.contains(where: { Geo.project($0, onto: path).distance > config.maxDeviation }) { return false }
        // 経路がGPSの軌跡から離れていない（別の道・寄り道）
        return Geo.sample(path, every: 20).allSatisfy { Geo.project($0, onto: raw).distance <= config.maxDeviation }
    }

    // MARK: - 時刻の付け直し

    /// GPSの点を経路上に射影して元の時刻を保ち、経路の曲がり角などの頂点には前後から補間した時刻を付ける
    func retime(_ leg: [TimedCoordinate], along path: [GeoPoint]) -> [TimedCoordinate] {
        let total = Geo.length(path)
        var progress = leg.map { Geo.project($0.coordinate, onto: path).along }
        progress[0] = 0
        progress[progress.count - 1] = total
        // GPSの揺れで後戻りしないよう、単調増加に当てはめる（立ち止まった間は平均の位置に留まる）
        var fitted = Geo.isotonic(progress).map { min(max($0, 0), total) }
        fitted[0] = 0
        fitted[fitted.count - 1] = total

        struct Entry { var along: Double; var time: Date; var point: GeoPoint }
        var entries = zip(fitted, leg).map { Entry(along: $0, time: $1.timestamp, point: Geo.point(on: path, at: $0)) }

        var acc = 0.0
        var j = 0
        for k in 1..<max(path.count - 1, 1) {
            acc += path[k - 1].distance(to: path[k])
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
            entries.append(Entry(along: acc, time: time, point: path[k]))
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
    static func project(_ p: GeoPoint, onto path: [GeoPoint]) -> (along: Double, point: GeoPoint, distance: Double) {
        guard let first = path.first else { return (0, p, 0) }
        guard path.count >= 2 else { return (0, first, first.distance(to: p)) }
        let plane = Plane(origin: first)
        let q = plane.xy(p)
        var best: (along: Double, point: GeoPoint, distance: Double)?
        var acc = 0.0
        for (a, b) in zip(path, path.dropFirst()) {
            let pa = plane.xy(a), pb = plane.xy(b)
            let dx = pb.x - pa.x, dy = pb.y - pa.y
            let lengthSquared = dx * dx + dy * dy
            let f = lengthSquared == 0 ? 0 : min(max(((q.x - pa.x) * dx + (q.y - pa.y) * dy) / lengthSquared, 0), 1)
            let point = a.interpolated(to: b, fraction: f)
            let d = point.distance(to: p)
            let segmentLength = a.distance(to: b)
            if best == nil || d < best!.distance {
                best = (acc + segmentLength * f, point, d)
            }
            acc += segmentLength
        }
        return best!
    }

    /// 始点から道のり s の位置
    static func point(on path: [GeoPoint], at s: Double) -> GeoPoint {
        var acc = 0.0
        for (a, b) in zip(path, path.dropFirst()) {
            let length = a.distance(to: b)
            if acc + length >= s {
                return a.interpolated(to: b, fraction: length > 0 ? (s - acc) / length : 0)
            }
            acc += length
        }
        return path.last ?? GeoPoint(latitude: 0, longitude: 0)
    }

    /// 折れ線を step m ごとに区切った点（頂点を含む）
    static func sample(_ path: [GeoPoint], every step: Double) -> [GeoPoint] {
        guard let first = path.first else { return [] }
        var result = [first]
        for (a, b) in zip(path, path.dropFirst()) {
            let length = a.distance(to: b)
            if length > step {
                for i in 1...Int(length / step) {
                    result.append(a.interpolated(to: b, fraction: Double(i) * step / length))
                }
            }
            result.append(b)
        }
        return result
    }

    /// Douglas–Peucker で残す点の添字（先頭と末尾を含む、昇順）
    static func douglasPeucker(_ coords: [GeoPoint], tolerance: Double) -> [Int] {
        guard coords.count > 2 else { return Array(coords.indices) }
        let plane = Plane(origin: coords[0])
        let xy = coords.map(plane.xy)
        var keep: Set<Int> = [0, coords.count - 1]
        var stack = [(0, coords.count - 1)]
        while let (i, j) = stack.popLast() {
            guard j > i + 1 else { continue }
            let (ax, ay) = xy[i], (bx, by) = xy[j]
            let dx = bx - ax, dy = by - ay
            let lengthSquared = dx * dx + dy * dy
            var farthest = -1.0, index = -1
            for k in (i + 1)..<j {
                let (px, py) = xy[k]
                let d: Double
                if lengthSquared == 0 {
                    d = hypot(px - ax, py - ay)
                } else {
                    let f = min(max(((px - ax) * dx + (py - ay) * dy) / lengthSquared, 0), 1)
                    d = hypot(px - (ax + dx * f), py - (ay + dy * f))
                }
                if d > farthest { (farthest, index) = (d, k) }
            }
            if farthest > tolerance {
                keep.insert(index)
                stack.append((i, index))
                stack.append((index, j))
            }
        }
        return keep.sorted()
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
