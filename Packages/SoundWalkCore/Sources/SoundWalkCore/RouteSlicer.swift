import Foundation

public enum RouteSliceError: Error, Equatable, Sendable {
    /// 曲の開始・終了時刻の近くに位置サンプルが1つもない
    case noLocationCoverage
}

/// 完走した再生の各再生ランについて、その時間帯に歩いたルートを位置サンプルから切り出す。
///
/// - 再生ランの開始・終了時刻の座標は前後のサンプルから線形補間する
/// - 端点の外側にサンプルがない場合（記録開始直後・静止中で更新が来ない等）は、
///   `maxEdgeGap` 以内の最寄りサンプルで代用する（`hasApproximateEdges = true`）
///   ※距離フィルタ付きの位置更新は静止中に止まるので、最後のサンプル＝現在地とみなせる
/// - 記録が途切れずに続いていたと分かっている場合（`holdsPosition`）は、`maxEdgeGap` を超えても
///   最後のサンプルの地点に留まっていたとみなす（その場で止まって聴いた曲）
public struct RouteSlicer: Sendable {
    public var maxEdgeGap: TimeInterval

    public init(maxEdgeGap: TimeInterval = 300) {
        self.maxEdgeGap = maxEdgeGap
    }

    public func slice(_ play: CompletedPlay, locations: [TimedCoordinate]) throws -> PlayRoute {
        try slice(runs: play.runs, locations: locations)
    }

    /// - Parameters:
    ///   - locations: 時刻順でなくてもよい
    ///   - holdsPosition: 位置の記録が途切れずに続いていた（サンプルがない＝動いていない）とき true。
    ///     最初のサンプルより後の時刻は、次のサンプルが来るまでその地点に留まっていたとみなす
    public func slice(runs: [PlayRun], locations: [TimedCoordinate], holdsPosition: Bool = false) throws -> PlayRoute {
        let outOfOrder = locations.indices.dropFirst().contains { locations[$0].timestamp < locations[$0 - 1].timestamp }
        let samples = outOfOrder ? locations.sorted { $0.timestamp < $1.timestamp } : locations
        guard !samples.isEmpty else { throw RouteSliceError.noLocationCoverage }

        var approximate = false
        var segments: [RouteSegment] = []
        for run in runs {
            guard let start = position(at: run.wallStart, in: samples, holds: holdsPosition, approximate: &approximate),
                  let end = position(at: run.wallEnd, in: samples, holds: holdsPosition, approximate: &approximate) else {
                throw RouteSliceError.noLocationCoverage
            }
            let lower = boundary(in: samples) { $0 <= run.wallStart }
            let upper = boundary(in: samples) { $0 < run.wallEnd }
            var points: [TimedCoordinate] = []
            points.reserveCapacity(max(0, upper - lower) + 2)
            points.append(TimedCoordinate(timestamp: run.wallStart, coordinate: start))
            if lower < upper { points.append(contentsOf: samples[lower..<upper]) }
            points.append(TimedCoordinate(timestamp: run.wallEnd, coordinate: end))
            segments.append(RouteSegment(songStartMs: run.songStartMs, songEndMs: run.songEndMs, points: points))
        }
        return PlayRoute(segments: segments, hasApproximateEdges: approximate)
    }

    private func boundary(in samples: [TimedCoordinate], after test: (Date) -> Bool) -> Int {
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if test(samples[middle].timestamp) { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    private func position(at t: Date, in samples: [TimedCoordinate], holds: Bool,
                          approximate: inout Bool) -> GeoPoint? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if t < first.timestamp {
            guard first.timestamp.timeIntervalSince(t) <= maxEdgeGap else { return nil }
            approximate = true
            return first.coordinate
        }
        if t > last.timestamp {
            // 留まっていたとみなせるなら近似ではなく、その地点そのもの
            if holds { return last.coordinate }
            guard t.timeIntervalSince(last.timestamp) <= maxEdgeGap else { return nil }
            approximate = true
            return last.coordinate
        }
        return PlayRoute.interpolate(samples, at: t)
    }
}
