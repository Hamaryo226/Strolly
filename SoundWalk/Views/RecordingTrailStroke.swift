import MapKit
import SoundWalkCore

/// 今日の軌跡のうち、先頭を詰めたり末尾が伸びたりした区間だけを簡略化する。
struct RecordingTrailStroke: Identifiable, Equatable, Sendable {
    private static let toleranceMeters: Double = 2
    let id: UUID
    private let revision: Int
    let geometry: MapRouteStrokeGeometry

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.revision == rhs.revision }

    static func update(_ segments: [RecordingTrail.Segment], reusing previous: [Self]) throws -> [Self] {
        try Task.checkCancellation()
        let cached = Dictionary(uniqueKeysWithValues: previous.lazy.map { ($0.id, $0) })
        return try segments.map { segment in
            if let line = cached[segment.id], line.revision == segment.revision { return line }
            let points = try LineSimplifier.simplify(segment.points, toleranceMeters: Self.toleranceMeters) {
                try Task.checkCancellation()
            }
            let coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            return Self(id: segment.id, revision: segment.revision, geometry: MapRouteStrokeGeometry(coordinates: coordinates))
        }
    }
}
