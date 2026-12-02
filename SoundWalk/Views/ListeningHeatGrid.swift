import CoreLocation
import Foundation

/// 約100mの升目に、その場所を通った曲を1曲につき1回数える。
struct ListeningHeatGrid {
    struct Cell: Identifiable, Sendable {
        let id: Int
        let center: CLLocationCoordinate2D
        /// 0〜1（いちばん多い升目が1。数の対数で）
        let intensity: Double
    }

    private struct CellKey: Hashable {
        let row: Int
        let column: Int
    }

    static let cellMeters = 100.0
    static let maxCells = 800
    private static let latitudeStep = cellMeters / 111_320
    private var longitudeStep: Double?
    private var counts: [CellKey: Int] = [:]

    mutating func countPlay(_ lines: some Collection<[CLLocationCoordinate2D]>) throws {
        if longitudeStep == nil, let origin = lines.lazy.joined().first(where: Self.isValid) {
            longitudeStep = Self.cellMeters / (111_320 * max(cos(origin.latitude * .pi / 180), 0.01))
        }
        guard let longitudeStep else { return }
        let latitudeStep = Self.latitudeStep
        var touched = Set<CellKey>()
        var lastCell: CellKey?
        func mark(_ latitude: Double, _ longitude: Double) {
            let cell = CellKey(row: Int((latitude / latitudeStep).rounded(.down)),
                               column: Int((longitude / longitudeStep).rounded(.down)))
            guard cell != lastCell else { return }
            lastCell = cell
            touched.insert(cell)
        }

        for line in lines {
            try Task.checkCancellation()
            var previous: CLLocationCoordinate2D?
            var hasExactEndpoint = true
            for (index, point) in line.enumerated() {
                if index.isMultiple(of: 256) { try Task.checkCancellation() }
                guard Self.isValid(point) else {
                    previous = nil
                    continue
                }
                if let previous {
                    // 前の補間の終点が丸めでずれた場合は、今回の始点も数える。
                    if !hasExactEndpoint { mark(previous.latitude, previous.longitude) }
                    let latitudeDelta = point.latitude - previous.latitude
                    let longitudeDelta = point.longitude - previous.longitude
                    let steps = max(1, Int(max(abs(latitudeDelta) / latitudeStep, abs(longitudeDelta) / longitudeStep) * 2))
                    // 間隔の長い線は途中を半升目ごとに数える。
                    for index in 1..<steps {
                        if index.isMultiple(of: 256) { try Task.checkCancellation() }
                        let fraction = Double(index) / Double(steps)
                        mark(previous.latitude + latitudeDelta * fraction, previous.longitude + longitudeDelta * fraction)
                    }
                    let endLatitude = previous.latitude + latitudeDelta
                    let endLongitude = previous.longitude + longitudeDelta
                    mark(endLatitude, endLongitude)
                    hasExactEndpoint = endLatitude == point.latitude && endLongitude == point.longitude
                } else {
                    mark(point.latitude, point.longitude)
                    hasExactEndpoint = true
                }
                previous = point
            }
        }
        for cell in touched { counts[cell, default: 0] += 1 }
    }

    func cells() throws -> [Cell] {
        try Task.checkCancellation()
        guard let longitudeStep else { return [] }
        let top = try mostVisited()
        let maxLog = log(Double((top.first?.value ?? 1) + 1))
        return top.enumerated().map { index, entry in
            let center = CLLocationCoordinate2D(latitude: (Double(entry.key.row) + 0.5) * Self.latitudeStep,
                                                longitude: (Double(entry.key.column) + 0.5) * longitudeStep)
            return Cell(id: index, center: center, intensity: log(Double(entry.value + 1)) / max(maxLog, 0.001))
        }
    }

    private func mostVisited() throws -> [(key: CellKey, value: Int)] {
        guard counts.count > Self.maxCells else { return counts.sorted { $0.value > $1.value } }
        // 件数の境目を調べ、表示できる升目だけを並べ替える。同数の升目は元の順で選ぶ。
        var frequencies: [Int: Int] = [:]
        for (index, count) in counts.values.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            frequencies[count, default: 0] += 1
        }
        var cutoff = 0
        var remaining = Self.maxCells
        for (count, frequency) in frequencies.sorted(by: { $0.key > $1.key }) {
            cutoff = count
            if remaining <= frequency { break }
            remaining -= frequency
        }
        var top: [(key: CellKey, value: Int)] = []
        top.reserveCapacity(Self.maxCells)
        for (index, entry) in counts.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            if entry.value > cutoff {
                top.append(entry)
            } else if entry.value == cutoff, remaining > 0 {
                top.append(entry)
                remaining -= 1
            }
        }
        return top.sorted { $0.value > $1.value }
    }

    private static func isValid(_ point: CLLocationCoordinate2D) -> Bool {
        abs(point.latitude) <= 90 && abs(point.longitude) <= 180
    }
}
