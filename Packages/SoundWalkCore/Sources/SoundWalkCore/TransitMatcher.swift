import Foundation

// MARK: - 線路の網

/// 線路1本。`nodeIDs` と `points` は同じ並び。分岐・接続は同じ節点の ID でつながる
public struct RailLine: Sendable, Equatable {
    public var nodeIDs: [Int64]
    public var points: [GeoPoint]

    public init(nodeIDs: [Int64], points: [GeoPoint]) {
        self.nodeIDs = nodeIDs
        self.points = points
    }
}

/// 線路の網。線路の上の最寄りの点と、線路沿いの最短の道のりを求める
public struct RailNetwork: Sendable {
    struct Edge: Sendable {
        let a: Int
        let b: Int
        let length: Double
        /// 最短の道のりを探すときの重み。線路どうしの乗り移りは重くする
        let cost: Double
    }

    let nodes: [GeoPoint]
    let edges: [Edge]
    /// 駅。駅から駅への移動を電車の候補にするのに使う
    public let stations: [GeoPoint]
    /// 駅の名前（`stations` と同じ並び。分からなければ nil）。開発用のログに場所を書くのに使う
    public let stationNames: [String?]
    /// 節点ごとの、つながっている辺の番号
    let adjacency: [[Int]]
    private let edgeIndex: RailEdgeIndex?

    public var isEmpty: Bool { edges.isEmpty }

    /// - Parameter transferRadius: これ以内に近づいた別の線路どうしを乗り移れるようにつなぐ（m）。
    ///   並んだ線路（上り・下り、並行する路線）は別々に描かれ、分岐でしかつながっていないことが多い。
    ///   GPS の点を最寄りの線路に合わせると隣の線路に乗ることがあるので、近い線路どうしはつないでおく
    public init(lines: [RailLine], stations: [GeoPoint] = [], stationNames: [String?] = [],
                transferRadius: Double = 25) {
        var index: [Int64: Int] = [:]
        var nodes: [GeoPoint] = []
        var edges: [Edge] = []
        for line in lines where line.nodeIDs.count == line.points.count && line.points.count >= 2 {
            var previous: Int?
            for (id, point) in zip(line.nodeIDs, line.points) {
                let n: Int
                if let known = index[id] {
                    n = known
                } else {
                    n = nodes.count
                    index[id] = n
                    nodes.append(point)
                }
                if let p = previous, p != n {
                    let length = nodes[p].distance(to: nodes[n])
                    edges.append(Edge(a: p, b: n, length: length, cost: length))
                }
                previous = n
            }
        }
        // 近い節点どうしを乗り移りでつなぐ（格子に分けて近くだけ調べる）
        if transferRadius > 0, let origin = nodes.first {
            let plane = Geo.Plane(origin: origin)
            let xy = nodes.map(plane.xy)
            var grid: [Int64: [Int]] = [:]
            func cell(_ x: Double, _ y: Double) -> (Int64, Int64) {
                (Int64((x / transferRadius).rounded(.down)), Int64((y / transferRadius).rounded(.down)))
            }
            func key(_ c: (Int64, Int64)) -> Int64 { c.0 &* 1_000_003 &+ c.1 }
            for (n, p) in xy.enumerated() { grid[key(cell(p.x, p.y)), default: []].append(n) }
            var linked = Set<Int64>()
            for (k, e) in edges.enumerated() { linked.insert(Int64(min(e.a, e.b)) << 32 | Int64(max(e.a, e.b))); _ = k }
            for (n, p) in xy.enumerated() {
                let c = cell(p.x, p.y)
                for dx in -1...1 {
                    for dy in -1...1 {
                        for m in grid[key((c.0 + Int64(dx), c.1 + Int64(dy)))] ?? [] where m > n {
                            let d = hypot(xy[m].x - p.x, xy[m].y - p.y)
                            let pair = Int64(n) << 32 | Int64(m)
                            guard d <= transferRadius, !linked.contains(pair) else { continue }
                            linked.insert(pair)
                            edges.append(Edge(a: n, b: m, length: d, cost: d * 3 + 20))
                        }
                    }
                }
            }
        }
        var adjacency = Array(repeating: [Int](), count: nodes.count)
        for (k, edge) in edges.enumerated() {
            adjacency[edge.a].append(k)
            adjacency[edge.b].append(k)
        }
        self.nodes = nodes
        self.edges = edges
        self.adjacency = adjacency
        self.edgeIndex = RailEdgeIndex(nodes: nodes, edges: edges)
        self.stations = stations
        self.stationNames = stationNames.count == stations.count ? stationNames : Array(repeating: nil, count: stations.count)
    }

    /// p から radius 以内でいちばん近い、名前の分かる駅の名前と距離
    public func stationName(near p: GeoPoint, within radius: Double) -> (name: String, distance: Double)? {
        var best: (name: String, distance: Double)?
        for (k, station) in stations.enumerated() {
            guard let name = stationNames[k] else { continue }
            let d = station.distance(to: p)
            if d <= radius, best.map({ d < $0.distance }) ?? true { best = (name, d) }
        }
        return best
    }

    /// p から radius 以内でいちばん近い駅の番号
    func station(near p: GeoPoint, within radius: Double) -> Int? {
        var best: (index: Int, distance: Double)?
        for (k, station) in stations.enumerated() {
            let d = station.distance(to: p)
            if d <= radius, best.map({ d < $0.distance }) ?? true { best = (k, d) }
        }
        return best?.index
    }

    /// 線路の上の位置（辺の番号と、辺の始点からの割合）
    struct Position: Equatable {
        let edge: Int
        let fraction: Double
        let point: GeoPoint
        let distance: Double
    }

    /// p に最も近い線路の上の点
    func nearest(to p: GeoPoint, within radius: Double = .infinity) -> Position? {
        guard radius >= 0 else { return nil }
        var best: Position?
        let plane = Geo.Plane(origin: p)
        forEachCandidate(near: p, plane: plane, radius: radius) { edge in
            let (fraction, distance) = project(edge, in: plane)
            guard radius == .infinity || distance <= radius else { return }
            if let current = best {
                guard distance < current.distance || (distance == current.distance && edge < current.edge) else { return }
            }
            best = position(on: edge, fraction: fraction, distance: distance)
        }
        return best
    }

    /// p に近い線路の上の点を、近い順に count 個（線路1本につき1つ）
    func nearest(to p: GeoPoint, count: Int, within radius: Double = .infinity) -> [Position] {
        guard radius >= 0 else { return [] }
        let plane = Geo.Plane(origin: p)
        var found: [Position] = []
        forEachCandidate(near: p, plane: plane, radius: radius) { edge in
            let (fraction, distance) = project(edge, in: plane)
            guard radius == .infinity || distance <= radius else { return }
            found.append(position(on: edge, fraction: fraction, distance: distance))
        }
        found.sort {
            if $0.distance == $1.distance { return $0.edge < $1.edge }
            return $0.distance < $1.distance
        }
        // 同じ所（つながった辺の端どうし）を重ねて数えない
        var result: [Position] = []
        for position in found where !result.contains(where: { $0.point.distance(to: position.point) < 15 }) {
            result.append(position)
            if result.count == count { break }
        }
        return result
    }

    private func forEachCandidate(near point: GeoPoint, plane: Geo.Plane, radius: Double, _ visit: (Int) -> Void) {
        if let candidates = edgeIndex?.candidates(near: point, plane: plane, radius: radius) {
            for candidate in candidates { visit(candidate.edge) }
        } else {
            for edge in edges.indices { visit(edge) }
        }
    }

    private func project(_ index: Int, in plane: Geo.Plane) -> (fraction: Double, distance: Double) {
        let edge = edges[index]
        let a = plane.xy(nodes[edge.a]), b = plane.xy(nodes[edge.b])
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        let fraction = lengthSquared == 0 ? 0 : min(max((-a.x * dx - a.y * dy) / lengthSquared, 0), 1)
        return (fraction, hypot(a.x + dx * fraction, a.y + dy * fraction))
    }

    private func position(on index: Int, fraction: Double, distance: Double) -> Position {
        let edge = edges[index]
        return Position(edge: index, fraction: fraction,
                        point: nodes[edge.a].interpolated(to: nodes[edge.b], fraction: fraction), distance: distance)
    }

    /// p から線路までの距離（m）
    func distance(from p: GeoPoint) -> Double {
        nearest(to: p)?.distance ?? .infinity
    }

    /// 線路沿いの、from から to までの最短の道のり（頂点の並び）。つながっていなければ nil
    func path(from: Position, to: Position) -> [GeoPoint]? {
        if from.edge == to.edge {
            return [from.point, to.point]
        }
        // 始点の辺の両端から始める（Dijkstra）
        let start = edges[from.edge], goal = edges[to.edge]
        var distance = Array(repeating: Double.infinity, count: nodes.count)
        var previous = Array(repeating: -1, count: nodes.count)
        var heap = MinHeap()
        distance[start.a] = start.cost * from.fraction
        distance[start.b] = start.cost * (1 - from.fraction)
        heap.push(start.a, distance[start.a])
        heap.push(start.b, distance[start.b])
        let goalA = goal.cost * to.fraction, goalB = goal.cost * (1 - to.fraction)
        var best = Double.infinity
        while let (n, d) = heap.pop() {
            guard d <= distance[n] else { continue }
            if d >= best { break }
            if n == goal.a { best = min(best, d + goalA) }
            if n == goal.b { best = min(best, d + goalB) }
            for k in adjacency[n] {
                let edge = edges[k]
                let m = edge.a == n ? edge.b : edge.a
                let nd = d + edge.cost
                if nd < distance[m] {
                    distance[m] = nd
                    previous[m] = n
                    heap.push(m, nd)
                }
            }
        }
        guard best.isFinite else { return nil }
        let end = distance[goal.a] + goalA <= distance[goal.b] + goalB ? goal.a : goal.b
        var chain = [end]
        while previous[chain[chain.count - 1]] >= 0 { chain.append(previous[chain[chain.count - 1]]) }
        chain.reverse()
        return [from.point] + chain.map { nodes[$0] } + [to.point]
    }

    private struct MinHeap {
        private var items: [(node: Int, key: Double)] = []

        mutating func push(_ node: Int, _ key: Double) {
            items.append((node, key))
            var i = items.count - 1
            while i > 0 {
                let parent = (i - 1) / 2
                guard items[parent].key > items[i].key else { break }
                items.swapAt(parent, i)
                i = parent
            }
        }

        mutating func pop() -> (Int, Double)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1
                    var m = i
                    if l < items.count && items[l].key < items[m].key { m = l }
                    if r < items.count && items[r].key < items[m].key { m = r }
                    guard m != i else { break }
                    items.swapAt(m, i)
                    i = m
                }
            }
            return (top.node, top.key)
        }
    }
}

/// ある範囲の線路の網を返すもの。アプリ側では、アプリに入れた国土数値情報の鉄道データから読む（`BundledRailProvider`）
public protocol RailNetworkProvider: Sendable {
    func network(southWest: GeoPoint, northEast: GeoPoint) async throws -> RailNetwork
}

// MARK: - 電車の区間の見分けと、線路への補正

public struct TransitMatchConfig: Sendable, Equatable {
    /// これより速く動いた区間を乗り物の候補にする（m/s。約29km/h。走る・自転車より速い）
    public var minSpeed: Double = 8
    /// 候補の区間の最短の長さ（m）と時間（秒）
    public var minDistance: Double = 600
    public var minDuration: TimeInterval = 60
    /// 駅に止まっている間（遅くなる）をはさんでも、ひと続きの乗車とみなす長さ（秒）と、その間に動いてよい距離（m）
    public var maxStopDuration: TimeInterval = 150
    public var maxStopDrift: Double = 300
    /// 線路沿いの道のりの区切りに使ってよい、点と線路の距離（m）。電車の中の GPS は線路から大きくずれることがある
    public var anchorRadius: Double = 120
    /// 電車とみなす、線路沿いの道のりからの点の離れ方（m）。半分の点がこれ以内（中央値）、8割の点がこれ以内。
    /// 電車の中の GPS は数十m〜100mほど揺れるので、すべての点が近くになくてよい。並行する道路を走る車・バスは
    /// ほとんどの点が道路の分だけ離れるので外れる（線路から150m以上離れた道路なら中央値が100mを超える）
    public var maxMedianOffset: Double = 50
    public var maxP80Offset: Double = 100
    /// 動きの記録で乗り物に乗っていたと分かっているときの離れ方の上限（電車か車かだけを見分ければよい）
    public var ridingMedianOffset: Double = 60
    public var ridingP80Offset: Double = 120
    /// 曲の前後の位置（前後の曲を聴いていた間）をどこまで含めて見分けるか（秒）。電車に乗っている間は
    /// 何曲も続けて聴くので、曲ごとに区切って見分けると、乗っている途中の曲は点が少なく見分けにくい
    public var contextWindow: TimeInterval = 600
    /// 全体で線路に沿っていないときに、分けて確かめる長さ（線路沿い、m）
    public var chunkLength: Double = 1000
    /// 乗り降りの地点（区間の両端）を線路に合わせてよい距離（m）。地下鉄の駅は GPS が大きくずれる
    public var maxEndpointOffset: Double = 200
    /// 乗り降りの地点で試す、近い線路の数
    public var endpointCandidates: Int = 8
    /// 線路沿いの道のりを区切る間隔（m）
    public var anchorSpacing: Double = 500
    /// 遠回りの判定: 線路沿いの道のり > max(直線距離 × ratio, 直線距離 + extra) なら採用しない
    public var maxDetourRatio: Double = 2.0
    public var maxDetourExtra: Double = 1500
    /// 電車とみなす区間の、平均の速さの下限（m/s。両端の直線距離÷時間。歩く・走るより速い）。
    /// 線路沿いの道を歩いていて GPS が飛び、点と点の間だけ速く見えたときに、線路に合わせないように
    public var minRideSpeed: Double = 3.5
    /// 駅から駅への移動: 駅とみなす距離（m）。点の速さがそろわなくても（GPS がまばら・揺れる）、
    /// 駅の近くから別の駅の近くへ、歩くより速く動いていれば電車の候補にする
    public var stationRadius: Double = 300
    /// 駅から駅への候補を探す最長の時間（秒）と、両端の最短の直線距離（m。隣の駅より近い所は除く）
    public var maxStationRideDuration: TimeInterval = 30 * 60
    public var minStationRideDistance: Double = 700
    /// 駅から駅への候補を大まかに探すときの、平均の速さの下限（m/s）。駅まで歩いた所・駅で待った所も含むので、
    /// 電車とみなす速さより低くしておき、駅で区切ってから `minRideSpeed` で確かめる
    public var coarseRideSpeed: Double = 2.5
    /// 速い所の間が、電車の速さ（`minSpeed`）より遅くても歩くより速く（`minRideSpeed` 以上で）進んでいれば、
    /// この長さ（秒）までは同じ乗車とみなす（駅の手前・分岐・カーブで徐行した所）
    public var maxSlowRunDuration: TimeInterval = 300
    /// 電車の区間どうしの間（駅で長く止まった・徐行した・GPS が乱れた所）を、線路の上でつなぐ条件。
    /// 駅に止まっている間（`maxStopDrift` 以内に留まる）ならこの長さ（秒）まで。待避で数分止まることがある
    public var maxBridgeStop: TimeInterval = 600
    /// つなぐ所の点の、線路からの離れ方の上限（中央値・8割）。乗っている途中で GPS が乱れた所も含めるので、
    /// 電車とみなす条件より緩い。並行して離れていく道路（バス・車）は外れる
    public var bridgeMedianOffset: Double = 150
    public var bridgeP80Offset: Double = 250

    public init() {}
}

public struct TransitMatchResult: Sendable, Equatable {
    public var route: PlayRoute
    /// 道沿いに補正できた区間の数 / 経路検索した区間の数（電車の区間も1つと数える）
    public var matchedLegs: Int
    public var totalLegs: Int
    /// 線路に合わせた電車の区間の数
    public var railStretches: Int
    /// 電車らしい区間があったのに線路の網を読めなかった（道沿いだけで補正した。あとで見分け直すとよい）
    public var railsUnavailable: Bool

    public init(route: PlayRoute, matchedLegs: Int, totalLegs: Int, railStretches: Int,
                railsUnavailable: Bool = false) {
        self.route = route
        self.matchedLegs = matchedLegs
        self.totalLegs = totalLegs
        self.railStretches = railStretches
        self.railsUnavailable = railsUnavailable
    }
}

/// 電車に乗っていた区間を見分け、その区間は道ではなく線路に沿うように補正する。それ以外は道沿いに補正する。
///
/// 1. 速く（約29km/h以上で）動いた区間を候補にする。駅に止まっている間はひと続きの乗車にまとめる
///    （GPS が届かない地下鉄の区間も、前後の点の間が速ければ候補になる）
/// 2. 候補の範囲の線路の網を読み、点の多くが線路の近くにあれば電車とみなす（車・バスと分ける）
/// 3. 電車の区間は、線路の上の最短の道のりに置き換え、GPS の点を線路の上に射影して元の時刻を付け直す
/// 4. 残りの歩いた区間は `RoadMatcher` で道沿いに補正する
public struct TransitMatcher: Sendable {
    public var config: TransitMatchConfig
    public var roadMatcher: RoadMatcher
    /// その再生の時間帯の歩数・動きの種類（あれば、歩いていた速い区間を電車の候補から外す）
    public var motion: MotionTimeline?

    public init(config: TransitMatchConfig = .init(), roadMatcher: RoadMatcher = .init(),
                motion: MotionTimeline? = nil) {
        self.config = config
        self.roadMatcher = roadMatcher
        self.motion = motion
    }

    /// 歩数・動きの種類を、電車の見分けと道沿いの補正の両方で使うようにしたもの
    public func using(motion: MotionTimeline?) -> TransitMatcher {
        var copy = self
        copy.motion = motion
        copy.roadMatcher.motion = motion
        return copy
    }

    /// 乗り物に乗っていたかもしれない範囲（点の添字）。線路の網を読む前の大まかな見分け
    public func candidateRanges(_ points: [TimedCoordinate]) -> [ClosedRange<Int>] {
        guard points.count >= 2 else { return [] }
        // 速く動いた点の間をつなげる
        var runs: [ClosedRange<Int>] = []
        var start: Int?
        for i in 0..<(points.count - 1) {
            let dt = points[i + 1].timestamp.timeIntervalSince(points[i].timestamp)
            let d = points[i].coordinate.distance(to: points[i + 1].coordinate)
            let fast = dt > 0 && d / dt >= config.minSpeed
            if fast {
                if start == nil { start = i }
            } else if let s = start {
                runs.append(s...i)
                start = nil
            }
        }
        if let s = start { runs.append(s...(points.count - 1)) }

        // 駅に止まっている間（短く、あまり動いていない）をはさんだものはまとめる
        var merged: [ClosedRange<Int>] = []
        for run in runs {
            if let last = merged.last {
                let stop = points[run.lowerBound].timestamp.timeIntervalSince(points[last.upperBound].timestamp)
                let drift = points[last.upperBound].coordinate.distance(to: points[run.lowerBound].coordinate)
                // 駅に止まった・徐行した（歩くより速く進み続けた）所をはさんでいる
                let stopped = stop <= config.maxStopDuration && drift <= config.maxStopDrift
                let crawled = stop > 0 && stop <= config.maxSlowRunDuration && drift / stop >= config.minRideSpeed
                    && !isWalking(from: points[last.upperBound].timestamp, to: points[run.lowerBound].timestamp)
                if stopped || crawled {
                    merged[merged.count - 1] = last.lowerBound...run.upperBound
                    continue
                }
            }
            merged.append(run)
        }

        return merged.filter { range in
            let slice = points[range]
            let distance = zip(slice, slice.dropFirst()).reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
            let duration = slice.last!.timestamp.timeIntervalSince(slice.first!.timestamp)
            guard distance >= config.minDistance && duration >= config.minDuration else { return false }
            // 全体では歩くほどの速さ（線路沿いの道を歩いていて GPS が飛んだだけ）なら乗り物ではない。
            // 乗り物に乗っていたと分かっていれば、遅くても（止まりながら走った）候補のまま
            let net = slice.first!.coordinate.distance(to: slice.last!.coordinate)
            let ridingKnown = motion.map { $0.isRiding(from: slice.first!.timestamp, to: slice.last!.timestamp) } ?? false
            if !ridingKnown, net / max(duration, 1) < config.minRideSpeed { return false }
            // その間ずっと歩いていた（GPS が飛んで速く見えただけ）なら乗り物ではない
            if let motion, let from = slice.first?.timestamp, let to = slice.last?.timestamp,
               !motion.isRiding(from: from, to: to), motion.isWalking(from: from, to: to) {
                return false
            }
            return true
        }
    }

    /// 駅から駅への移動かもしれない範囲（点の添字）。速く動いた点の間が続かなくても（GPS がまばら・揺れる）、
    /// ある範囲の両端の直線距離が十分に長く、歩くより速く動いていれば候補にする。駅かどうかは線路の網を読んでから確かめる
    /// （`trimmedToStations`）。速い点の間で見つけた範囲（`candidateRanges`）と重なるものは除く。
    /// 歩いていた・自転車だった（動きの記録）なら候補にしない
    public func stationRideRanges(_ points: [TimedCoordinate], excluding taken: [ClosedRange<Int>] = []) -> [ClosedRange<Int>] {
        guard points.count >= 2 else { return [] }
        var result: [ClosedRange<Int>] = []
        var i = 0
        while i < points.count - 1 {
            var best: Int?
            var j = i + 1
            while j < points.count {
                let dt = points[j].timestamp.timeIntervalSince(points[i].timestamp)
                if dt > config.maxStationRideDuration { break }
                let net = points[i].coordinate.distance(to: points[j].coordinate)
                if dt > 0, net >= config.minStationRideDistance, net / dt >= config.coarseRideSpeed { best = j }
                j += 1
            }
            guard let end = best else { i += 1; continue }
            let range = i...end
            let overlaps = taken.contains { $0.overlaps(range) }
            let a = points[i].timestamp, b = points[end].timestamp
            let ruledOut = motion.map { motion in
                !motion.isRiding(from: a, to: b)
                    && (motion.isWalking(from: a, to: b) || motion.dominantActivity(from: a, to: b) == .cycling)
            } ?? false
            if !overlaps && !ruledOut { result.append(range) }
            i = end + 1
        }
        return result
    }

    /// 駅から駅への候補を、駅を出た所から次の駅に着いた所までに縮める。両端が別の駅（離れた駅）でなければ nil。
    /// 歩いて駅へ向かった所・駅に着いてから歩いた所は含めない
    func trimmedToStations(_ points: [TimedCoordinate], _ range: ClosedRange<Int>,
                           network: RailNetwork) -> ClosedRange<Int>? {
        let labels = range.map { network.station(near: points[$0].coordinate, within: config.stationRadius) }
        guard let firstK = labels.firstIndex(where: { $0 != nil }), let lastK = labels.lastIndex(where: { $0 != nil }),
              let from = labels[firstK], let to = labels[lastK], from != to,
              network.stations[from].distance(to: network.stations[to]) >= config.minStationRideDistance else { return nil }
        // 乗った駅を出た所: 別の駅の近くに入る前で、乗った駅の近くにいた最後の点
        var a = firstK
        for k in firstK..<labels.count {
            if let label = labels[k], label != from { break }
            if labels[k] == from { a = k }
        }
        // 降りた駅に着いた所: それより前で別の駅の近くにいた後、降りた駅の近くに入った最初の点
        var b = lastK
        for k in stride(from: lastK, through: a + 1, by: -1) {
            if let label = labels[k], label != to { break }
            if labels[k] == to { b = k }
        }
        // 駅の近くに入ってからも、電車の速さで動いている間は乗っている（駅に着くまで）
        while b + 1 < labels.count {
            let p = points[range.lowerBound + b], q = points[range.lowerBound + b + 1]
            let dt = q.timestamp.timeIntervalSince(p.timestamp)
            guard dt > 0, p.coordinate.distance(to: q.coordinate) / dt >= config.minRideSpeed else { break }
            b += 1
        }
        guard b > a else { return nil }
        return (range.lowerBound + a)...(range.lowerBound + b)
    }

    /// ルートに電車らしい区間があるか（線路の網を読む必要があるか）
    public func hasCandidates(_ route: PlayRoute, context: [TimedCoordinate] = []) -> Bool {
        route.segments.contains { segment in
            let points = extended(segment.points, context: context)
            let fast = candidateRanges(points)
            return !fast.isEmpty || !stationRideRanges(points, excluding: fast).isEmpty
        }
    }

    /// 曲の点の前後に、曲の外の位置（`contextWindow` 以内）を足したもの（時刻順）
    func extended(_ points: [TimedCoordinate], context: [TimedCoordinate]) -> [TimedCoordinate] {
        guard let first = points.first?.timestamp, let last = points.last?.timestamp, !context.isEmpty else { return points }
        let before = context.filter { $0.timestamp < first && first.timeIntervalSince($0.timestamp) <= config.contextWindow }
        let after = context.filter { $0.timestamp > last && $0.timestamp.timeIntervalSince(last) <= config.contextWindow }
        return before.sorted { $0.timestamp < $1.timestamp } + points + after.sorted { $0.timestamp < $1.timestamp }
    }

    /// 前後の位置も含めて見分けた電車の区間を、曲の時間の分だけに切り詰める（範囲は曲の点の添字）
    func clip(_ stretch: RailStretch, to points: [TimedCoordinate]) -> RailStretch? {
        guard let start = points.first?.timestamp, let end = points.last?.timestamp,
              let s0 = stretch.points.first?.timestamp, let s1 = stretch.points.last?.timestamp else { return nil }
        let from = max(start, s0), to = min(end, s1)
        guard to > from,
              let lower = points.firstIndex(where: { $0.timestamp >= from }),
              let upper = points.lastIndex(where: { $0.timestamp <= to }), upper > lower,
              let a = PlayRoute.interpolate(stretch.points, at: points[lower].timestamp),
              let b = PlayRoute.interpolate(stretch.points, at: points[upper].timestamp) else { return nil }
        let inside = stretch.points.filter { $0.timestamp > points[lower].timestamp && $0.timestamp < points[upper].timestamp }
        return RailStretch(range: lower...upper,
                           points: [TimedCoordinate(timestamp: points[lower].timestamp, coordinate: a)] + inside
                               + [TimedCoordinate(timestamp: points[upper].timestamp, coordinate: b)])
    }

    /// 電車の区間を線路に、残りを道に沿わせる。線路の網が読めなければ、すべて道沿いに補正する
    /// - Parameter context: 曲の前後の位置（前後の曲を聴いていた間も含む、記録した位置の並び）。
    ///   乗っている間を続けて見分けるのに使う。線路に合わせるのは曲の時間の分だけ
    public func match(_ route: PlayRoute, rails: some RailNetworkProvider,
                      using router: some LegRouter, context: [TimedCoordinate] = []) async -> TransitMatchResult {
        let cancelled = TransitMatchResult(route: route, matchedLegs: 0, totalLegs: 0, railStretches: 0)
        guard !Task.isCancelled else { return cancelled }
        let loaded = await railNetwork(for: route, rails: rails, context: context)
        let network = loaded.network
        var segments: [RouteSegment] = []
        var matched = 0, total = 0, railCount = 0
        for segment in route.segments {
            guard !Task.isCancelled else { return cancelled }
            var points: [TimedCoordinate] = []
            var cursor = 0
            let start = segment.points.first?.timestamp ?? .distantPast
            let end = segment.points.last?.timestamp ?? .distantFuture
            let stretches = network.map { network in
                railStretches(in: extended(segment.points, context: context), network: network)
                    .compactMap { clip($0, to: segment.points) }
            } ?? []
            for stretch in stretches where stretch.range.lowerBound >= cursor {
                guard !Task.isCancelled else { return cancelled }
                // 乗る前に歩いた所
                if stretch.range.lowerBound > cursor {
                    // 曲の始まりから歩いた所は、曲の前の位置も使って道を決める
                    let walked = await roadMatcher.match(points: Array(segment.points[cursor...stretch.range.lowerBound]),
                                                         using: router,
                                                         context: cursor == 0 ? context.filter { $0.timestamp < start } : [])
                    guard !Task.isCancelled else { return cancelled }
                    append(walked.points, to: &points)
                    matched += walked.matched
                    total += walked.total
                }
                append(stretch.points, to: &points)
                matched += 1
                total += 1
                railCount += 1
                cursor = stretch.range.upperBound
            }
            if cursor < segment.points.count - 1 || points.isEmpty {
                // 曲の終わりまで歩いた所は、曲の後の位置も使って道を決める（乗っていなければ前後とも）
                let walked = await roadMatcher.match(
                    points: Array(segment.points[cursor...]), using: router,
                    context: context.filter { $0.timestamp > end || (cursor == 0 && $0.timestamp < start) })
                guard !Task.isCancelled else { return cancelled }
                append(walked.points, to: &points)
                matched += walked.matched
                total += walked.total
            }
            // 再生ランの開始・終了時刻は必ず保つ。時刻は単調に
            points[0].timestamp = segment.points[0].timestamp
            points[points.count - 1].timestamp = segment.points[segment.points.count - 1].timestamp
            for i in 1..<points.count where points[i].timestamp < points[i - 1].timestamp {
                points[i].timestamp = points[i - 1].timestamp
            }
            segments.append(RouteSegment(songStartMs: segment.songStartMs, songEndMs: segment.songEndMs, points: points))
        }
        guard !Task.isCancelled else { return cancelled }
        return TransitMatchResult(route: PlayRoute(segments: segments, hasApproximateEdges: route.hasApproximateEdges),
                                  matchedLegs: matched, totalLegs: total, railStretches: railCount,
                                  railsUnavailable: loaded.failed)
    }

    /// 前の区間の終わりと次の区間の始まりが同じ点なら重ねない
    private func append(_ piece: [TimedCoordinate], to points: inout [TimedCoordinate]) {
        var piece = piece
        if let last = points.last, let first = piece.first,
           last.timestamp == first.timestamp || last.coordinate.distance(to: first.coordinate) < 1 {
            piece.removeFirst()
        }
        points.append(contentsOf: piece)
    }

    /// 候補の区間がある範囲（少し広げる）の線路の網
    private func railNetwork(for route: PlayRoute, rails: some RailNetworkProvider,
                             context: [TimedCoordinate]) async -> (network: RailNetwork?, failed: Bool) {
        var candidates: [GeoPoint] = []
        for segment in route.segments {
            guard !Task.isCancelled else { return (nil, false) }
            let points = extended(segment.points, context: context)
            let fast = candidateRanges(points)
            for range in fast + stationRideRanges(points, excluding: fast) {
                candidates.append(contentsOf: points[range].lazy.map(\.coordinate))
            }
        }
        guard !Task.isCancelled, let first = candidates.first else { return (nil, false) }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for p in candidates {
            south = min(south, p.latitude); north = max(north, p.latitude)
            west = min(west, p.longitude); east = max(east, p.longitude)
        }
        // 線路の近くとみなす距離・乗り降りの地点のずれの分だけ広げる
        let margin = config.maxEndpointOffset + 100
        let dLat = margin / 111_320
        let dLon = margin / (111_320 * max(cos(first.latitude * .pi / 180), 0.1))
        guard !Task.isCancelled else { return (nil, false) }
        do {
            let network = try await rails.network(
                southWest: GeoPoint(latitude: south - dLat, longitude: west - dLon),
                northEast: GeoPoint(latitude: north + dLat, longitude: east + dLon))
            // 線路がない範囲（車・バスで移動した）なら、見分けは済んだ
            return (network.isEmpty ? nil : network, false)
        } catch {
            return (nil, true)
        }
    }

    struct RailStretch {
        let range: ClosedRange<Int>
        let points: [TimedCoordinate]
    }

    /// 電車とみなせる区間と、線路に合わせた点の並び
    func railStretches(in points: [TimedCoordinate], network: RailNetwork) -> [RailStretch] {
        let fast = candidateRanges(points)
        let found = fastRailStretches(points, ranges: fast, network: network)
            + stationRailStretches(points, ranges: stationRideRanges(points, excluding: fast), network: network)
        // 添字の順に、重ならないものだけ
        var result: [RailStretch] = []
        for stretch in found.sorted(by: { $0.range.lowerBound < $1.range.lowerBound })
        where result.last.map({ $0.range.upperBound <= stretch.range.lowerBound }) ?? true {
            // 前の電車の区間との間（駅で長く止まった・徐行した・GPS が乱れた所）も線路の上なら、ひと続きにする。
            // つながないと、間だけが道沿いに補正され、線路を走っていたのに道を通ったように見える
            if let last = result.last, let joined = bridge(last, stretch, in: points, network: network) {
                result[result.count - 1] = joined
            } else {
                result.append(stretch)
            }
        }
        return result
    }

    /// 2つの電車の区間の間を線路の上でつないだ、ひと続きの区間。つながない（間に降りて歩いた・道路を走った）なら nil。
    /// - 間に歩いていなかった（動きの記録）
    /// - 間は駅に止まっていた（`maxBridgeStop` 秒まで、`maxStopDrift` 以内に留まった）か、
    ///   歩くより速く進み続けた（`maxSlowRunDuration` 秒まで）
    /// - 間の点が、つなぐ線路沿いの道のりの近くにある（`bridgeMedianOffset`・`bridgeP80Offset`）
    func bridge(_ first: RailStretch, _ second: RailStretch, in points: [TimedCoordinate],
                network: RailNetwork) -> RailStretch? {
        guard let end = first.points.last, let start = second.points.first,
              first.range.upperBound <= second.range.lowerBound else { return nil }
        let gap = Array(points[first.range.upperBound...second.range.lowerBound])
        let duration = start.timestamp.timeIntervalSince(end.timestamp)
        guard duration >= 0, !isWalking(from: end.timestamp, to: start.timestamp) else { return nil }
        let origin = gap.first?.coordinate ?? end.coordinate
        let stayed = gap.allSatisfy { $0.coordinate.distance(to: origin) <= config.maxStopDrift }
        let net = end.coordinate.distance(to: start.coordinate)
        let stopped = duration <= config.maxBridgeStop && stayed
        let crawled = duration <= config.maxSlowRunDuration && net / max(duration, 1) >= config.minRideSpeed
        guard stopped || crawled || duration < 1,
              let from = network.nearest(to: end.coordinate), let to = network.nearest(to: start.coordinate),
              let path = network.path(from: from, to: to) else { return nil }
        let straight = end.coordinate.distance(to: start.coordinate)
        let prepared = Geo.PreparedPath(path)
        guard prepared.length <= max(straight * config.maxDetourRatio, straight + config.maxDetourExtra) else { return nil }
        // 間の点が線路沿いの道のりの近くにある（駅に止まっていた点は駅の線路の近く）
        let inner = gap.dropFirst().dropLast()
        let projections = path.count >= 2 ? inner.map { prepared.project($0.coordinate) } : []
        if !inner.isEmpty, path.count >= 2 {
            guard followsRails(inner, projections: projections[...],
                               limits: (config.bridgeMedianOffset, config.bridgeP80Offset)) else { return nil }
        }
        // 線路沿いの道のりに、間の点の時刻を付ける（両端は前後の区間の端と同じ時刻・位置）
        var middle: [TimedCoordinate] = []
        if path.count >= 2, prepared.length > 1 {
            let leg = [end] + inner + [start]
            middle = roadMatcher.retime(leg, along: prepared,
                                        projectedProgress: [0] + projections.map { $0.along } + [prepared.length])
        }
        var joined = first.points
        for p in middle + second.points {
            if let last = joined.last, p.timestamp <= last.timestamp, p.coordinate.distance(to: last.coordinate) < 1 { continue }
            joined.append(p)
        }
        for i in 1..<joined.count where joined[i].timestamp < joined[i - 1].timestamp {
            joined[i].timestamp = joined[i - 1].timestamp
        }
        return RailStretch(range: first.range.lowerBound...second.range.upperBound, points: joined)
    }

    /// その間ずっと歩いていた（動きの記録で、乗り物ではなく歩数が多い）
    private func isWalking(from a: Date, to b: Date) -> Bool {
        guard let motion, b > a else { return false }
        return !motion.isRiding(from: a, to: b) && motion.isWalking(from: a, to: b)
    }

    /// 駅から駅への候補のうち、駅を出てから次の駅に着くまでが歩くより速く、線路に沿っているもの
    private func stationRailStretches(_ points: [TimedCoordinate], ranges: [ClosedRange<Int>],
                                      network: RailNetwork) -> [RailStretch] {
        guard !network.stations.isEmpty else { return [] }
        return ranges.compactMap { range -> RailStretch? in
            guard let trimmed = trimmedToStations(points, range, network: network) else { return nil }
            let leg = Array(points[trimmed])
            let duration = leg[leg.count - 1].timestamp.timeIntervalSince(leg[0].timestamp)
            let net = leg[0].coordinate.distance(to: leg[leg.count - 1].coordinate)
            let ridingKnown = motion.map { $0.isRiding(from: leg[0].timestamp, to: leg[leg.count - 1].timestamp) } ?? false
            guard ridingKnown || net / max(duration, 1) >= config.minRideSpeed,
                  let path = railPath(for: leg, network: network) else { return nil }
            let prepared = Geo.PreparedPath(path)
            let projections = leg.count > 2 ? leg.map { prepared.project($0.coordinate) } : nil
            if let projections, !followsRails(leg[...], projections: projections[...]) { return nil }
            return RailStretch(range: trimmed, points: roadMatcher.retime(leg, along: prepared,
                               projectedProgress: projections?.map { $0.along }))
        }
    }

    /// 速く動いた区間のうち、線路に沿っているもの
    private func fastRailStretches(_ points: [TimedCoordinate], ranges: [ClosedRange<Int>],
                                   network: RailNetwork) -> [RailStretch] {
        ranges.flatMap { range -> [RailStretch] in
            let leg = Array(points[range])
            guard let path = railPath(for: leg, network: network) else { return [] }
            let prepared = Geo.PreparedPath(path)
            // 地下鉄で GPS が届かず点が少ないときは、両端が線路の近くにあればよい（railPath で確かめ済み）
            if leg.count <= 2 {
                return [RailStretch(range: range, points: roadMatcher.retime(leg, along: prepared))]
            }
            let projections = leg.map { prepared.project($0.coordinate) }
            if followsRails(leg[...], projections: projections[...]) {
                return [RailStretch(range: range, points: roadMatcher.retime(leg, along: prepared,
                                    projectedProgress: projections.map { $0.along }))]
            }
            // 全体では外れても、GPS の揺れがひどかった所（深い切り通し・駅の屋根の下など）だけのせいかもしれない。
            // 線路沿いにおよそ `chunkLength` ごとに分けて確かめ、線路に沿っている所だけを電車の区間にする
            return chunkedStretches(leg, offset: range.lowerBound, along: prepared, projections: projections)
        }
    }

    /// 区間を線路沿いの道のりで分けて確かめ、線路に沿っている所が続く範囲を電車の区間にする
    private func chunkedStretches(_ leg: [TimedCoordinate], offset: Int, along path: Geo.PreparedPath,
                                  projections: [Geo.Projection]) -> [RailStretch] {
        let along = Geo.isotonic(projections.map { $0.along })
        // 区切り: 前の区切りから線路沿いに chunkLength 進んだ点
        var cuts = [0]
        for k in 1..<leg.count where along[k] - along[cuts[cuts.count - 1]] >= config.chunkLength { cuts.append(k) }
        if cuts.last != leg.count - 1 {
            if cuts.count > 1, along[leg.count - 1] - along[cuts[cuts.count - 1]] < config.chunkLength / 2 {
                cuts.removeLast()
            }
            cuts.append(leg.count - 1)
        }
        var good = zip(cuts, cuts.dropFirst()).map { a, b in followsRails(leg[a...b], projections: projections[a...b]) }
        // 前後とも線路に沿っている所にはさまれた外れた所は、乗っている途中で GPS が乱れただけ（速く動き続けていて、
        // 途中で降りられない）。線路から大きく離れていなければ（並行して離れていく道路でなければ）電車の区間に入れる
        if let firstGood = good.firstIndex(of: true), let lastGood = good.lastIndex(of: true), firstGood < lastGood {
            for k in firstGood...lastGood where !good[k] {
                let range = cuts[k]...cuts[k + 1]
                good[k] = followsRails(leg[range], projections: projections[range],
                                       limits: (config.bridgeMedianOffset, config.bridgeP80Offset))
            }
        }
        // 続けて沿っている所をまとめる
        var stretches: [RailStretch] = []
        var k = 0
        while k < good.count {
            guard good[k] else { k += 1; continue }
            var j = k
            while j + 1 < good.count, good[j + 1] { j += 1 }
            let (a, b) = (cuts[k], cuts[j + 1])
            if along[b] - along[a] >= config.minDistance,
               let sub = Self.subpath(path, from: along[a], to: along[b]), sub.count >= 2 {
                stretches.append(RailStretch(range: (offset + a)...(offset + b),
                                             points: roadMatcher.retime(Array(leg[a...b]), along: Geo.PreparedPath(sub))))
            }
            k = j + 1
        }
        return stretches
    }

    /// 道のりの s0 から s1 までの部分
    private static func subpath(_ path: Geo.PreparedPath, from s0: Double, to s1: Double) -> [GeoPoint]? {
        guard s1 > s0 else { return nil }
        var result = [path.point(at: s0)]
        for index in path.points.indices.dropFirst() {
            let distance = path.distance(atVertex: index)
            if distance > s0 && distance < s1 { result.append(path.points[index]) }
        }
        result.append(path.point(at: s1))
        return result
    }

    /// 点が線路沿いの道のりに沿っているか（電車か、並行する道路の車・バスか）。
    /// 一つひとつの点ではなく、点の離れ方の中央値と8割の所で見る（電車の中の GPS の揺れ・飛びに強い）
    /// - Parameter limits: 離れ方の上限（中央値・8割）。nil なら電車とみなす条件（乗り物と分かっていれば少し緩く）
    private func followsRails(_ leg: ArraySlice<TimedCoordinate>, projections: ArraySlice<Geo.Projection>,
                              limits: (median: Double, p80: Double)? = nil) -> Bool {
        let offsets = projections.map { $0.distance }.sorted()
        guard !offsets.isEmpty else { return false }
        let median = offsets[offsets.count / 2]
        let p80 = offsets[min(offsets.count - 1, Int(Double(offsets.count) * 0.8))]
        let riding = motion.map { motion in
            leg.first.flatMap { a in leg.last.map { b in motion.isRiding(from: a.timestamp, to: b.timestamp) } } ?? false
        } ?? false
        let (maxMedian, maxP80) = limits ?? (riding ? (config.ridingMedianOffset, config.ridingP80Offset)
            : (config.maxMedianOffset, config.maxP80Offset))
        return median <= maxMedian && p80 <= maxP80
    }

    /// 区間の点を、線路沿いの道のりに置き換える
    func railPath(for leg: [TimedCoordinate], network: RailNetwork) -> [GeoPoint]? {
        // 区切り: 両端と、線路沿いにおよそ anchorSpacing ごとの点（線路の近くにあるものだけ）
        var anchors: [RailNetwork.Position] = []
        // 両端は、近い線路をいくつか試す。乗り降りするのは乗り換え駅が多く、いちばん近いのが別の路線
        // （町田の小田急、長津田の田園都市線、中山のグリーンライン）や車庫の線路で、つながらないことがある
        let firsts = network.nearest(to: leg[0].coordinate, count: config.endpointCandidates, within: config.maxEndpointOffset)
        let lasts = network.nearest(to: leg[leg.count - 1].coordinate, count: config.endpointCandidates, within: config.maxEndpointOffset)
        guard let first = firsts.first, let last = lasts.first else { return nil }
        anchors.append(first)
        var lastAnchor = leg[0].coordinate
        for p in leg.dropFirst().dropLast() where p.coordinate.distance(to: lastAnchor) >= config.anchorSpacing {
            guard let position = network.nearest(to: p.coordinate, within: config.anchorRadius)
            else { continue }
            anchors.append(position)
            lastAnchor = p.coordinate
        }
        if let previous = anchors.last, previous.point.distance(to: last.point) < config.anchorSpacing / 4,
           anchors.count > 1 {
            anchors.removeLast()
        }
        anchors.append(last)

        // 途中の区切りが別の線路（並行する別の路線・つながっていない線路）に乗ったときは、その区切りを飛ばして
        // 次の区切りへつなぐ（1つの区切りのせいで区間全体を線路に合わせられなくならないように）。両端は飛ばさない
        for start in firsts {
            for end in lasts {
                anchors[0] = start
                anchors[anchors.count - 1] = end
                if let path = joinAnchors(anchors, network: network) { return path }
            }
        }
        return nil
    }

    /// 区切りを順に線路沿いでつなぐ。途中の区切りでつながらない・遠回りになるものは飛ばす。
    /// 終点につながらないときは、直前に採った区切りを外して手前からつなぎ直す（途中の区切りが隣の路線に乗り、
    /// 乗り移りでそちらへ進んでしまったとき）。両端は飛ばさない
    private func joinAnchors(_ anchors: [RailNetwork.Position], network: RailNetwork) -> [GeoPoint]? {
        func piece(from a: RailNetwork.Position, to b: RailNetwork.Position) -> [GeoPoint]? {
            guard let piece = network.path(from: a, to: b) else { return nil }
            let straight = a.point.distance(to: b.point)
            return Geo.length(piece) > max(straight * config.maxDetourRatio, straight + config.maxDetourExtra)
                ? nil : piece
        }
        // 採った区切りと、そこまでの道のり
        var taken: [(anchor: RailNetwork.Position, piece: [GeoPoint])] = [(anchors[0], [])]
        for (k, to) in anchors.enumerated().dropFirst() {
            if k < anchors.count - 1 {
                if let next = piece(from: taken[taken.count - 1].anchor, to: to) { taken.append((to, next)) }
                continue
            }
            // 終点: つながるまで手前の区切りを外す
            while true {
                if let next = piece(from: taken[taken.count - 1].anchor, to: to) {
                    taken.append((to, next))
                    break
                }
                guard taken.count > 1 else { return nil }
                taken.removeLast()
            }
        }
        var path: [GeoPoint] = []
        for var part in taken.map(\.piece) where !part.isEmpty {
            if let end = path.last, let start = part.first, end.distance(to: start) < 0.5 { part.removeFirst() }
            path.append(contentsOf: part)
        }
        return path.count >= 2 ? path : nil
    }

    // MARK: - 見分けの理由（開発用のログ）

    /// 電車かもしれない範囲を、どう見分けたか（線路に合わせたか、合わせなかった理由）
    public func diagnose(_ points: [TimedCoordinate], network: RailNetwork?) -> [RideDiagnosis] {
        let fast = candidateRanges(points)
        let station = stationRideRanges(points, excluding: fast)
        let stretches = network.map { railStretches(in: points, network: $0) } ?? []
        func covered(_ range: ClosedRange<Int>) -> Double {
            let a = points[range.lowerBound].timestamp, b = points[range.upperBound].timestamp
            let span = b.timeIntervalSince(a)
            guard span > 0 else { return 0 }
            let inside = stretches.reduce(0.0) { total, stretch in
                guard let s0 = stretch.points.first?.timestamp, let s1 = stretch.points.last?.timestamp else { return total }
                return total + max(0, min(b, s1).timeIntervalSince(max(a, s0)))
            }
            return min(inside / span, 1)
        }
        func diagnosis(_ range: ClosedRange<Int>, source: RideDiagnosis.Source) -> RideDiagnosis {
            let leg = Array(points[range])
            let distance = zip(leg, leg.dropFirst()).reduce(0) { $0 + $1.0.coordinate.distance(to: $1.1.coordinate) }
            let duration = leg[leg.count - 1].timestamp.timeIntervalSince(leg[0].timestamp)
            var result = RideDiagnosis(start: leg[0].timestamp, end: leg[leg.count - 1].timestamp,
                                       startPoint: leg[0].coordinate, endPoint: leg[leg.count - 1].coordinate,
                                       pointCount: leg.count, distance: distance,
                                       averageSpeed: distance / max(duration, 1), source: source,
                                       outcome: .railsUnavailable, railCoverage: 0)
            guard let network else { return result }
            result.railCoverage = covered(range)
            if result.railCoverage >= 0.9 { result.outcome = .rail; return result }
            if source == .stationToStation, trimmedToStations(points, range, network: network) == nil {
                result.outcome = result.railCoverage > 0 ? .partlyRail : .notBetweenStations
                return result
            }
            guard let path = railPath(for: leg, network: network) else {
                result.outcome = result.railCoverage > 0 ? .partlyRail : .noRailPath
                return result
            }
            let prepared = Geo.PreparedPath(path)
            let offsets = leg.map { prepared.project($0.coordinate).distance }.sorted()
            result.medianOffset = offsets[offsets.count / 2]
            result.p80Offset = offsets[min(offsets.count - 1, Int(Double(offsets.count) * 0.8))]
            result.outcome = result.railCoverage > 0 ? .partlyRail : .notAlongRails
            return result
        }
        return (fast.map { diagnosis($0, source: .fast) } + station.map { diagnosis($0, source: .stationToStation) })
            .sorted { $0.start < $1.start }
    }

    /// 線路沿いに合わせた区間（開発用のログ。曲に関係なく1日の位置の並びで見分けたもの）
    public func railSpans(_ points: [TimedCoordinate], network: RailNetwork) -> [(start: Date, end: Date)] {
        railStretches(in: points, network: network).compactMap { stretch in
            guard let a = stretch.points.first?.timestamp, let b = stretch.points.last?.timestamp else { return nil }
            return (a, b)
        }
    }

}

/// 電車かもしれない範囲の見分けの結果（開発用のログ）
public struct RideDiagnosis: Sendable, Equatable, Codable {
    public enum Source: String, Sendable, Codable {
        /// 速く動いた点の間が続いた
        case fast
        /// 駅の近くから別の駅の近くへ、歩くより速く動いた
        case stationToStation
    }

    public enum Outcome: String, Sendable, Codable {
        /// 線路に合わせた
        case rail
        /// 一部だけ線路に合わせた（残りは道沿い）
        case partlyRail
        /// 点が線路沿いの道のりから離れていた（車・バス、または GPS が大きく外れた）
        case notAlongRails
        /// 両端の近くに線路がない・線路沿いにつながらない（遠回りになる）
        case noRailPath
        /// 両端が別々の駅の近くではなかった
        case notBetweenStations
        /// 線路の網を読めなかった
        case railsUnavailable
    }

    public var start: Date
    public var end: Date
    public var startPoint: GeoPoint
    public var endPoint: GeoPoint
    public var pointCount: Int
    /// 点をたどった道のり（m）と平均の速さ（m/s）
    public var distance: Double
    public var averageSpeed: Double
    public var source: Source
    public var outcome: Outcome
    /// 線路に合わせた時間の割合（0...1）
    public var railCoverage: Double
    /// 線路沿いの道のりからの点の離れ方（中央値・8割。m）。線路沿いの道のりが分かったときだけ
    public var medianOffset: Double?
    public var p80Offset: Double?
}
