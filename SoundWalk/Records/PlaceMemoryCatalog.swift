import Foundation
import SoundWalkCore
import SwiftData

/// 記録が変わるか、通知対象の日付の条件が変わるまで再利用する。
struct PlaceMemoryCatalog: Sendable {
    struct Spot: Sendable {
        let key: String
        let center: GeoPoint
        let trackID: String
        let title: String
        let artist: String
        let heardAt: Date
    }

    private struct Visit: Sendable {
        let playID: UUID
        let observedAt: Date
        let spot: Spot

        func isPreferred(to other: Visit) -> Bool {
            if spot.heardAt != other.spot.heardAt { return spot.heardAt > other.spot.heardAt }
            if observedAt != other.observedAt { return observedAt < other.observedAt }
            return playID.uuidString < other.playID.uuidString
        }
    }

    let spots: [String: Spot]
    let historyVersion: Int
    private let visits: [Visit]
    private let calendar: Calendar
    private let calculatedAt: Date
    private let validThrough: Date
    private static let historySpan: TimeInterval = 365 * 24 * 3600
    private static let quietSpan: TimeInterval = 7 * 24 * 3600
    private static let frequentDays = 15

    func isCurrent(historyVersion: Int, calendar: Calendar, now: Date) -> Bool {
        self.historyVersion == historyVersion && self.calendar == calendar
            && now >= calculatedAt && now <= validThrough
    }

    static func read(in container: ModelContainer, historyVersion: Int, now: Date, calendar: Calendar,
                     previous: Self? = nil, changedIDs: Set<UUID>? = nil) throws -> Self {
        try Task.checkCancellation()
        let since = now.addingTimeInterval(-historySpan)
        let visits: [Visit]
        if let previous, let changedIDs, now >= previous.calculatedAt {
            let updated = try readVisits(in: container, since: since, ids: changedIDs)
            var replacements = Dictionary(uniqueKeysWithValues: updated.map { ($0.playID, $0) })
            var merged = previous.visits.compactMap { visit -> Visit? in
                if changedIDs.contains(visit.playID) { return replacements.removeValue(forKey: visit.playID) }
                return visit.observedAt >= since ? visit : nil
            }
            merged.append(contentsOf: updated.filter { replacements[$0.playID] != nil })
            visits = merged
        } else {
            // 更新履歴が途中で切れた場合や、時計が戻って対象期間が広がった場合は全体を読み直す。
            visits = try readVisits(in: container, since: since, ids: nil)
        }

        let quietSince = now.addingTimeInterval(-quietSpan)
        var latest: [String: Visit] = [:]
        var days: [String: Set<Date>] = [:]
        var oldest = Date.distantFuture
        for visit in visits {
            try Task.checkCancellation()
            let spot = visit.spot
            oldest = min(oldest, visit.observedAt)
            // 同じ日に別の曲を聴いても、通った日数は増やさない。
            if days[spot.key, default: []].count < frequentDays {
                days[spot.key, default: []].insert(calendar.startOfDay(for: spot.heardAt))
            }
            if let current = latest[spot.key], !visit.isPreferred(to: current) { continue }
            latest[spot.key] = visit
        }
        // いちばん古い再生が集計期間から外れるか、最近聴いた地点が通知対象になるまで有効。
        var validThrough = oldest.addingTimeInterval(historySpan)
        let spots = latest.compactMapValues { visit -> Spot? in
            let spot = visit.spot
            guard (days[spot.key]?.count ?? 0) < frequentDays else { return nil }
            if spot.heardAt < quietSince { return spot }
            validThrough = min(validThrough, spot.heardAt.addingTimeInterval(quietSpan))
            return nil
        }
        return Self(spots: spots, historyVersion: historyVersion, visits: visits, calendar: calendar,
                    calculatedAt: now, validThrough: validThrough)
    }

    private static func readVisits(in container: ModelContainer, since: Date, ids: Set<UUID>?) throws -> [Visit] {
        if ids?.isEmpty == true { return [] }
        let context = ModelContext(container)
        let processed = TrackPlayStatus.processed.rawValue
        let properties: [PartialKeyPath<TrackPlayRecord>] = [
            \.playID, \.routeData, \.trackID, \.title, \.artist, \.startedAt, \.observedAt
        ]
        var visits: [Visit] = []

        func collect(_ record: TrackPlayRecord) {
            guard let middle = SpotlightRoutePoints.middle(of: record.routeData),
                  (-90...90).contains(middle.latitude), (-180...180).contains(middle.longitude) else { return }
            // 約150mの升目。経路の展開結果は地点だけ残す。
            let key = "\(Int((middle.latitude * 750).rounded())):\(Int((middle.longitude * 600).rounded()))"
            let observedAt = record.observedAt
            let spot = Spot(key: key, center: middle, trackID: record.trackID, title: record.title, artist: record.artist,
                            heardAt: record.startedAt ?? observedAt)
            visits.append(Visit(playID: record.playID, observedAt: observedAt, spot: spot))
        }

        if let ids {
            let requested = Array(ids)
            let batchSize = 128
            for start in stride(from: 0, to: requested.count, by: batchSize) {
                try Task.checkCancellation()
                try autoreleasepool {
                    let batch = Array(requested[start..<min(start + batchSize, requested.count)])
                    var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                        batch.contains($0.playID) && $0.statusRaw == processed && $0.observedAt >= since && $0.routeData != nil
                    })
                    descriptor.propertiesToFetch = properties
                    for record in try context.fetch(descriptor) {
                        try Task.checkCancellation()
                        collect(record)
                    }
                }
            }
        } else {
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                $0.statusRaw == processed && $0.observedAt >= since && $0.routeData != nil
            })
            descriptor.propertiesToFetch = properties
            try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 128, collect)
        }
        return visits
    }
}
