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
public struct RouteSlicer: Sendable {
    public var maxEdgeGap: TimeInterval

    public init(maxEdgeGap: TimeInterval = 300) {
        self.maxEdgeGap = maxEdgeGap
    }

    public func slice(_ play: CompletedPlay, locations: [TimedCoordinate]) throws -> PlayRoute {
        try slice(runs: play.runs, locations: locations)
    }

    /// - Parameter locations: 時刻順でなくてもよい
    public func slice(runs: [PlayRun], locations: [TimedCoordinate]) throws -> PlayRoute {
        let samples = locations.sorted { $0.timestamp < $1.timestamp }
        guard !samples.isEmpty else { throw RouteSliceError.noLocationCoverage }

        var approximate = false
        var segments: [RouteSegment] = []
        for run in runs {
            guard let start = position(at: run.wallStart, in: samples, approximate: &approximate),
                  let end = position(at: run.wallEnd, in: samples, approximate: &approximate) else {
                throw RouteSliceError.noLocationCoverage
            }
            let interior = samples.filter { $0.timestamp > run.wallStart && $0.timestamp < run.wallEnd }
            let points = [TimedCoordinate(timestamp: run.wallStart, coordinate: start)]
                + interior
                + [TimedCoordinate(timestamp: run.wallEnd, coordinate: end)]
            segments.append(RouteSegment(songStartMs: run.songStartMs, songEndMs: run.songEndMs, points: points))
        }
        return PlayRoute(segments: segments, hasApproximateEdges: approximate)
    }

    private func position(at t: Date, in samples: [TimedCoordinate], approximate: inout Bool) -> GeoPoint? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if t < first.timestamp {
            guard first.timestamp.timeIntervalSince(t) <= maxEdgeGap else { return nil }
            approximate = true
            return first.coordinate
        }
        if t > last.timestamp {
            guard t.timeIntervalSince(last.timestamp) <= maxEdgeGap else { return nil }
            approximate = true
            return last.coordinate
        }
        return PlayRoute.interpolate(samples, at: t)
    }
}
