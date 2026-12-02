import Foundation
import SwiftData

/// 今日の各再生の距離を持ち、補正時はその曲の差分だけを足す。
struct WidgetDayTotals: Sendable {
    let day: DateInterval
    private var distances: [UUID: Double]
    private(set) var meters: Double
    var songs: Int { distances.count }

    init(day: DateInterval, distances: [UUID: Double]) {
        self.day = day
        self.distances = distances
        meters = distances.values.reduce(0, +)
    }

    mutating func update(_ ids: Set<UUID>, with latest: [UUID: Double]) {
        for id in ids {
            let old = distances[id]
            let next = latest[id]
            guard old != next else { continue }
            distances[id] = next
            meters += (next ?? 0) - (old ?? 0)
        }
        if distances.isEmpty { meters = 0 }
    }

    /// nil はその日全体。指定したIDが対象日や集計対象から外れていれば返さない。
    static func read(day: DateInterval, ids: Set<UUID>?, in container: ModelContainer) throws -> [UUID: Double] {
        let start = day.start
        let end = day.end
        let processed = TrackPlayStatus.processed.rawValue
        let context = ModelContext(container)
        var distances: [UUID: Double] = [:]

        func collect(_ predicate: Predicate<TrackPlayRecord>) throws {
            var descriptor = FetchDescriptor(predicate: predicate)
            descriptor.propertiesToFetch = [\.playID, \.distanceMeters]
            try context.enumerate(descriptor, batchSize: 128) { play in
                try Task.checkCancellation()
                let value = play.distanceMeters ?? 0
                distances[play.playID] = value.isFinite && value >= 0 ? value : 0
            }
        }

        if let ids {
            let requested = Array(ids)
            for startIndex in stride(from: 0, to: requested.count, by: 128) {
                let batch = Array(requested[startIndex..<min(startIndex + 128, requested.count)])
                try collect(#Predicate {
                    batch.contains($0.playID) && $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end
                })
            }
        } else {
            try collect(#Predicate { $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end })
        }
        return distances
    }
}
