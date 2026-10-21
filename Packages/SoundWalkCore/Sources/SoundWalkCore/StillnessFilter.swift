import Foundation

/// 止まっている間・ゆっくりしている間の GPS の揺れを抑える（道に合わせる前に行う）。
///
/// 駅や建物の中では、その場にいても位置が数十 m 単位で飛び回り、軌跡がぐちゃぐちゃの線になる。
/// 道に合わせても受け入れられる経路がなく、揺れたまま残っていた。次の3つを順に行う（時刻は変えない）:
///
/// 1. **飛び出した点**: 前後の点がすぐ近くなのに、その点だけ遠くへ飛んで戻ってくる点は、前後の間に戻す
///    （行って戻る動きは、どの乗り物でもその短い時間ではありえない）
/// 2. **とどまっていた所**: しばらくの間（40秒以上）、点のほとんど（85%）がある半径（30m）の中に収まっていて、
///    その間の歩く速さもゆっくり（歩数計の記録があれば。0.5m/s 以下）なら、その場にいたとみなして、真ん中（中央値）の1点にそろえる。
///    ただし、始めの方と終わりの方の地点が離れていれば（まっすぐ歩いて抜けた）まとめない。
///    止まったあと歩き出した所は、歩き出す前までに縮めてまとめる。乗り物・自転車の間はまとめない
/// 3. **小さな揺れ**: 直前の地点から数 m（4m）以内の動きは、その場で止まっている扱いにする
public struct StillnessFilter: Sendable {
    /// 飛び出した点: 前後の点の間がこれ以内（秒）で、
    public var spikeWindow: TimeInterval = 60
    /// その点への行き・戻りが、前後の点どうしの距離の何倍以上、かつ何 m 以上なら飛び出しとみなすか
    public var spikeRatio: Double = 3
    public var minSpike: Double = 25
    /// とどまっていた所とみなす、点の散らばりの半径（m）と、最短の長さ（秒）
    public var stayRadius: Double = 30
    public var minStayDuration: TimeInterval = 40
    /// 半径の中に収まっていなくてよい点の割合（大きく飛んだ点が少し混じっても、とどまっていたとみなす）
    public var stayOutlierShare: Double = 0.15
    /// 歩数計の距離で、これより速く（m/s）歩いていたら、歩き回っていたとみなしてまとめない
    public var maxStayWalkSpeed: Double = 0.5
    /// 始めの方（4分の1）と終わりの方（4分の1）の真ん中どうしが、これ（半径に対する割合）より離れていれば、
    /// 歩いて抜けたとみなす
    public var maxStayDriftRatio: Double = 0.6
    /// 直前の地点からこれ以内（m）の動きは、止まっている扱い
    public var deadband: Double = 4

    public var motion: MotionTimeline?

    public init(motion: MotionTimeline? = nil) {
        self.motion = motion
    }

    public func apply(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        guard points.count >= 3 else { return points }
        return holdingSmallMoves(collapsingStays(removingSpikes(points)))
    }

    // MARK: - 1. 飛び出した点

    func removingSpikes(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        var output = points
        // 飛び出しが続くこともあるので、なくなるまで（最大3回）
        for _ in 0..<3 {
            var changed = false
            for k in 1..<(output.count - 1) {
                let prev = output[k - 1], point = output[k], next = output[k + 1]
                guard next.timestamp.timeIntervalSince(prev.timestamp) <= spikeWindow else { continue }
                let base = prev.coordinate.distance(to: next.coordinate)
                let out = prev.coordinate.distance(to: point.coordinate)
                let back = point.coordinate.distance(to: next.coordinate)
                let limit = max(minSpike, base * spikeRatio)
                guard out > limit, back > limit else { continue }
                output[k].coordinate = Self.between(prev, next, at: point.timestamp)
                changed = true
            }
            if !changed { break }
        }
        return output
    }

    // MARK: - 2. とどまっていた所

    func collapsingStays(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        var output = points
        var i = 0
        while i < points.count - 1 {
            // i から、半径の中に収まる限り先へ延ばす（収まっているかは、ここまでの点の中央の地点からの距離で見る）。
            // 大きく飛んだ点が少し混じっても続ける。収まらない延ばし方が3回続いたら、最後に収まった所までにする
            var j = i
            var center = points[i].coordinate
            var misses = 0
            var k = i
            while k + 1 < points.count, misses < 3 {
                k += 1
                let candidate = Array(points[i...k].map(\.coordinate))
                let middle = Self.median(candidate)
                let outside = candidate.filter { $0.distance(to: middle) > stayRadius }.count
                let allowed = max(1, Int(Double(candidate.count) * stayOutlierShare))
                if outside <= allowed {
                    j = k
                    center = middle
                    misses = 0
                } else {
                    misses += 1
                }
            }
            // 歩き出した所まで含んでいれば、歩き出す前まで縮める
            while j > i, points[j].timestamp.timeIntervalSince(points[i].timestamp) >= minStayDuration,
                  drift(Array(points[i...j].map(\.coordinate))) > stayRadius * maxStayDriftRatio {
                j -= 1
            }
            if j > i, points[j].timestamp.timeIntervalSince(points[i].timestamp) >= minStayDuration,
               drift(Array(points[i...j].map(\.coordinate))) <= stayRadius * maxStayDriftRatio,
               isStaying(from: points[i].timestamp, to: points[j].timestamp) {
                center = Self.median(Array(points[i...j].map(\.coordinate)))
                for k in i...j { output[k].coordinate = center }
                i = j + 1
            } else {
                i += 1
            }
        }
        return output
    }

    /// 始めの方と終わりの方の真ん中どうしの距離（まっすぐ歩いて抜けたなら大きい、その場で揺れていたなら小さい）
    private func drift(_ coords: [GeoPoint]) -> Double {
        let quarter = max(1, coords.count / 4)
        return Self.median(Array(coords.prefix(quarter))).distance(to: Self.median(Array(coords.suffix(quarter))))
    }

    /// 歩数計の記録から見て、その場にとどまっていられたか（記録がなければ、点の散らばりだけで決める）
    private func isStaying(from a: Date, to b: Date) -> Bool {
        guard let motion else { return true }
        switch motion.dominantActivity(from: a, to: b) {
        case .automotive, .cycling: return false
        default: break
        }
        guard let walked = motion.walkedDistance(from: a, to: b), b > a else { return true }
        return walked / b.timeIntervalSince(a) <= maxStayWalkSpeed
    }

    // MARK: - 3. 小さな揺れ

    func holdingSmallMoves(_ points: [TimedCoordinate]) -> [TimedCoordinate] {
        var output = points
        var anchor = points[0].coordinate
        for k in 1..<points.count {
            if points[k].coordinate.distance(to: anchor) < deadband {
                output[k].coordinate = anchor
            } else {
                anchor = points[k].coordinate
            }
        }
        // 終わりの点は、最後に止まっていた地点（そろえた所）にそろう
        return output
    }

    // MARK: - 計算

    /// 前後の点の間の、その時刻の地点
    static func between(_ a: TimedCoordinate, _ b: TimedCoordinate, at t: Date) -> GeoPoint {
        let span = b.timestamp.timeIntervalSince(a.timestamp)
        let f = span > 0 ? min(max(t.timeIntervalSince(a.timestamp) / span, 0), 1) : 0.5
        return GeoPoint(latitude: a.coordinate.latitude + (b.coordinate.latitude - a.coordinate.latitude) * f,
                        longitude: a.coordinate.longitude + (b.coordinate.longitude - a.coordinate.longitude) * f)
    }

    /// 緯度・経度それぞれの中央値（飛んだ点に引っぱられない真ん中）
    static func median(_ coords: [GeoPoint]) -> GeoPoint {
        func mid(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            let n = sorted.count
            return n % 2 == 1 ? sorted[n / 2] : (sorted[n / 2 - 1] + sorted[n / 2]) / 2
        }
        return GeoPoint(latitude: mid(coords.map(\.latitude)), longitude: mid(coords.map(\.longitude)))
    }
}
