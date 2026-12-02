import Foundation

/// 地図に出す直近の位置。生の位置記録は持たず、古い点から落とす。
public struct RecordingTrail: Sendable {
    public struct Segment: Identifiable, Sendable {
        public let id: UUID
        public fileprivate(set) var revision = 0
        public fileprivate(set) var points: ArraySlice<GeoPoint>

        fileprivate init(_ coordinate: GeoPoint) {
            id = UUID()
            points = [coordinate][...]
        }
    }

    public private(set) var segments: [Segment] = []
    public var lines: [ArraySlice<GeoPoint>] { segments.map(\.points) }
    public private(set) var pointCount = 0
    /// 表示する線が変わり得るときだけ進む。同じ地点のサンプルも点数と保持期間には含める。
    public private(set) var geometryRevision = 0
    private var lastTimestamp: Date?
    private let limit: Int
    private let gap: TimeInterval

    public init(limit: Int, gap: TimeInterval) {
        precondition(limit > 0)
        self.limit = limit
        self.gap = gap
    }

    public mutating func endLine() { lastTimestamp = nil }

    /// 線の先頭を捨てたときは true。表示側で先頭の線も作り直す。
    @discardableResult
    public mutating func append(_ sample: TimedCoordinate) -> Bool {
        var geometryChanged = true
        defer { if geometryChanged { geometryRevision &+= 1 } }
        if let lastTimestamp, sample.timestamp.timeIntervalSince(lastTimestamp) <= gap,
           let last = segments.indices.last {
            geometryChanged = segments[last].points.count < 2 || segments[last].points.last != sample.coordinate
            segments[last].points.append(sample.coordinate)
            if geometryChanged { segments[last].revision &+= 1 }
        } else {
            segments.append(Segment(sample.coordinate))
        }
        lastTimestamp = sample.timestamp
        if pointCount < limit {
            pointCount += 1
            return false
        }
        if segments[0].points.count == 1 {
            segments.removeFirst()
            geometryChanged = true
        } else {
            let removed = segments[0].points.removeFirst()
            if segments[0].points.count == 1 || segments[0].points.first != removed {
                segments[0].revision &+= 1
                geometryChanged = true
            }
            // ArraySlice が捨てた座標を背後のバッファに持ち続けないよう、まとめて詰める。
            if segments[0].points.startIndex >= limit { segments[0].points = Array(segments[0].points)[...] }
        }
        return true
    }
}
