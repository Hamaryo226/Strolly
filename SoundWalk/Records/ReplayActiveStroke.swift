import MapKit
import SoundWalkCore

/// 再生中の曲は、通過済みの線を残して先端だけを描き直す。
@MainActor
final class ReplayActiveStroke {
    struct Frame {
        let completed: ArraySlice<MKPolyline>
        let tail: MKPolyline?
    }

    private static let segmentsPerChunk = 256
    private var leg: Int?
    private var chunks: [MKPolyline] = []
    private var tailChunk = 0
    private var tail = Tail()

    func frame(leg: Int, points: [TimedCoordinate], at time: Date, endingAt coordinate: CLLocationCoordinate2D,
               isComplete: Bool, canSplit: Bool = true) -> Frame {
        if leg != self.leg {
            self.leg = leg
            chunks.removeAll(keepingCapacity: true)
            tailChunk = 0
            tail = Tail()
        }

        let completed = isComplete ? points.count : count(in: points, through: time)
        let chunkCount = canSplit ? max(0, completed - 1) / Self.segmentsPerChunk : 0
        while chunks.count < chunkCount {
            let start = chunks.count * Self.segmentsPerChunk
            // 隣り合う線で端点を共有し、丸い線端で元の接続を保つ。
            let coordinates = points[start...start + Self.segmentsPerChunk].map(\.coordinate.clCoordinate)
            chunks.append(MKPolyline(coordinates: coordinates, count: coordinates.count))
        }

        if tailChunk != chunkCount {
            tailChunk = chunkCount
            tail = Tail()
        }
        let start = chunkCount * Self.segmentsPerChunk
        let line = tail.polyline(points: points[start..<completed], endpoint: isComplete ? nil : coordinate)
        return Frame(completed: chunks.prefix(chunkCount), tail: line)
    }

    private func count(in points: [TimedCoordinate], through time: Date) -> Int {
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if points[middle].timestamp <= time { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    /// 先端の区間でも、すでに変換した点を次のフレームで使う。
    private struct Tail {
        private struct Sample: Equatable {
            let completedCount: Int
            let latitude: Double?
            let longitude: Double?
        }

        private var projected: [MKMapPoint] = []
        private var minimumLongitude = 180.0
        private var maximumLongitude = -180.0
        private var needsCoordinatePath = false
        private var last: (sample: Sample, line: MKPolyline)?

        mutating func polyline(points: ArraySlice<TimedCoordinate>, endpoint: CLLocationCoordinate2D?) -> MKPolyline? {
            let completed = points.count
            let vertexCount = completed + (endpoint == nil ? 0 : 1)
            guard vertexCount >= 2 else {
                last = nil
                return nil
            }
            let sample = Sample(completedCount: completed, latitude: endpoint?.latitude, longitude: endpoint?.longitude)
            if let last, last.sample == sample { return last.line }

            projectSamples(in: points)
            let line: MKPolyline
            if !needsCoordinatePath, endpoint.map(canProject) ?? true {
                line = projectedLine(count: completed, endpoint: endpoint.map(MKMapPoint.init))
            } else {
                // 日付変更線の補正は、緯度経度から作る MapKit の初期化に任せる。
                var coordinates = points.map(\.coordinate.clCoordinate)
                if let endpoint { coordinates.append(endpoint) }
                line = MKPolyline(coordinates: coordinates, count: vertexCount)
            }
            last = (sample, line)
            return line
        }

        private func canProject(_ coordinate: CLLocationCoordinate2D) -> Bool {
            CLLocationCoordinate2DIsValid(coordinate)
                && max(maximumLongitude, coordinate.longitude) - min(minimumLongitude, coordinate.longitude) < 180
        }

        private mutating func projectSamples(in points: ArraySlice<TimedCoordinate>) {
            guard !needsCoordinatePath, projected.count < points.count else { return }
            for point in points.dropFirst(projected.count) {
                let coordinate = point.coordinate.clCoordinate
                guard canProject(coordinate) else {
                    needsCoordinatePath = true
                    projected.removeAll()
                    return
                }
                projected.append(MKMapPoint(coordinate))
                minimumLongitude = min(minimumLongitude, coordinate.longitude)
                maximumLongitude = max(maximumLongitude, coordinate.longitude)
            }
        }

        private mutating func projectedLine(count: Int, endpoint: MKMapPoint?) -> MKPolyline {
            guard let endpoint else { return MKPolyline(points: projected, count: count) }
            // MKPolyline が入力をコピーするので、次の点を一時的に現在地に置き換えられる。
            if count == projected.count {
                projected.append(endpoint)
                defer { projected.removeLast() }
                return MKPolyline(points: projected, count: count + 1)
            }
            let next = projected[count]
            projected[count] = endpoint
            defer { projected[count] = next }
            return MKPolyline(points: projected, count: count + 1)
        }
    }
}
