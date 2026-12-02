import Foundation

extension Geo {
    typealias Projection = (along: Double, point: GeoPoint, distance: Double)

    /// 同じ折れ線へ複数の測位点を射影するとき、区間の向きと道のりを共有する。
    struct PreparedPath {
        let points: [GeoPoint]
        private let plane: Plane?
        private let segments: [Segment]

        private struct Segment {
            let x: Double
            let y: Double
            let dx: Double
            let dy: Double
            let lengthSquared: Double
            let start: Double
            let length: Double
            var end: Double { start + length }
        }

        var length: Double { segments.last?.end ?? 0 }

        init(_ points: [GeoPoint]) {
            self.points = points
            guard let first = points.first else {
                plane = nil
                segments = []
                return
            }
            let plane = Plane(origin: first)
            self.plane = plane
            var previous = first
            var origin = plane.xy(first)
            var start = 0.0
            var segments: [Segment] = []
            segments.reserveCapacity(points.count - 1)
            for next in points.dropFirst() {
                let end = plane.xy(next)
                let dx = end.x - origin.x, dy = end.y - origin.y
                let length = previous.distance(to: next)
                segments.append(Segment(x: origin.x, y: origin.y, dx: dx, dy: dy,
                                        lengthSquared: dx * dx + dy * dy, start: start, length: length))
                origin = end
                previous = next
                start += length
            }
            self.segments = segments
        }

        func project(_ point: GeoPoint) -> Projection {
            guard let first = points.first, let plane else { return (0, point, 0) }
            guard !segments.isEmpty else { return (0, first, first.distance(to: point)) }
            let q = plane.xy(point)
            var best: Projection?
            for (index, segment) in segments.enumerated() {
                let f = segment.lengthSquared == 0 ? 0
                    : min(max(((q.x - segment.x) * segment.dx + (q.y - segment.y) * segment.dy) / segment.lengthSquared, 0), 1)
                let projected = points[index].interpolated(to: points[index + 1], fraction: f)
                let distance = projected.distance(to: point)
                if best == nil || distance < best!.distance {
                    best = (segment.start + segment.length * f, projected, distance)
                }
            }
            return best!
        }

        func distance(atVertex index: Int) -> Double { index == 0 ? 0 : segments[index - 1].end }

        func point(at distance: Double) -> GeoPoint {
            guard let index = segmentIndex(at: distance) else { return points.last ?? GeoPoint(latitude: 0, longitude: 0) }
            let segment = segments[index]
            let f = segment.length > 0 ? (distance - segment.start) / segment.length : 0
            return points[index].interpolated(to: points[index + 1], fraction: f)
        }

        private func segmentIndex(at distance: Double) -> Int? {
            // 距離を計算できない点が含まれるときも、手前の有効な区間は使う。
            if length.isNaN { return segments.firstIndex { $0.end >= distance } }
            var lower = 0, upper = segments.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if segments[middle].end >= distance { upper = middle }
                else { lower = middle + 1 }
            }
            return segments.indices.contains(lower) ? lower : nil
        }

        /// 頂点と、各区間を一定距離ごとに区切った点。
        func sampled(every step: Double) -> [GeoPoint] {
            guard let first = points.first else { return [] }
            var result = [first]
            for (index, segment) in segments.enumerated() {
                let a = points[index], b = points[index + 1]
                if segment.length > step {
                    for i in 1...Int(segment.length / step) {
                        result.append(a.interpolated(to: b, fraction: Double(i) * step / segment.length))
                    }
                }
                result.append(b)
            }
            return result
        }
    }
}
