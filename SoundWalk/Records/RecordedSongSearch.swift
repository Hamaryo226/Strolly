import Foundation
import SoundWalkCore
import SwiftData

/// Siri・Spotlight の検索結果に必要な値だけを、記録ストアから読み取る。
enum RecordedSongSearch {
    enum Filter: Sendable {
        case identifiers([UUID])
        case text(String)
        case suggested
        case day(DateInterval)
    }

    struct Match: Sendable {
        let id: UUID
        let title: String
        let artist: String
        let heardAt: Date
        let artworkURL: URL?
        let point: GeoPoint?
    }

    static func read(_ filter: Filter, in container: ModelContainer) throws -> [Match] {
        try Task.checkCancellation()
        var descriptor = descriptor(for: filter)
        descriptor.propertiesToFetch = [\.playID, \.title, \.artist, \.startedAt, \.observedAt, \.artworkURL, \.routeData]
        let context = ModelContext(container)
        var routePoints: SpotlightRoutePoints?
        var matches: [Match] = []
        func append(_ play: TrackPlayRecord) {
            let point = play.routeData.flatMap { data in
                if routePoints == nil { routePoints = SpotlightRoutePoints.load(in: container) }
                // 更新日時が同じまま復元された経路も、内容を照合してからキャッシュを使う。
                return routePoints?.resolvedPoint(for: play.playID, data: data)
            }
            matches.append(Match(id: play.playID, title: play.title, artist: play.artist,
                                 heardAt: play.startedAt ?? play.observedAt, artworkURL: play.artworkURL, point: point))
        }

        let batchSize = 64
        let needsBatches = switch filter {
        case .day: true
        case .identifiers(let ids): ids.count > batchSize
        case .text, .suggested: false
        }
        if needsBatches {
            try StoredRecordBatches.forEach(descriptor, in: context, batchSize: batchSize, append)
        } else {
            for play in try context.fetch(descriptor) {
                try Task.checkCancellation()
                append(play)
            }
        }
        return matches
    }

    private static func descriptor(for filter: Filter) -> FetchDescriptor<TrackPlayRecord> {
        let processed = TrackPlayStatus.processed.rawValue
        let newestFirst = [SortDescriptor(\TrackPlayRecord.observedAt, order: .reverse)]
        switch filter {
        case .identifiers(let ids):
            return FetchDescriptor(predicate: #Predicate { $0.statusRaw == processed && ids.contains($0.playID) })
        case .text(let text):
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                $0.statusRaw == processed && ($0.title.localizedStandardContains(text) || $0.artist.localizedStandardContains(text))
            }, sortBy: newestFirst)
            descriptor.fetchLimit = 30
            return descriptor
        case .suggested:
            var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed }, sortBy: newestFirst)
            descriptor.fetchLimit = 20
            return descriptor
        case .day(let interval):
            let start = interval.start
            let end = interval.end
            return FetchDescriptor(predicate: #Predicate {
                $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end
            }, sortBy: [SortDescriptor(\.observedAt)])
        }
    }
}
