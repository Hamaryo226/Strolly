import Foundation
import SwiftData

enum ListeningStatsHistory {
    private static let sampleSize = 256
    private static let frequentMatchCount = sampleSize / 2
    private static let candidateBatchSize = 64

    static func newTrackIDs(_ candidates: Set<String>, since start: Date, in context: ModelContext) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        var earlier = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt < start },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        earlier.propertiesToFetch = [\.trackID]
        earlier.includePendingChanges = false

        var newIDs = candidates
        if #available(iOS 18, macOS 15, *) {
            // 最近の履歴だけで判定できる曲や、履歴が少ない場合を先に処理する。
            var sample = earlier
            sample.fetchLimit = sampleSize
            if candidates.count > frequentMatchCount {
                sample.sortBy = PlayHistoryPage.Cursor.newestFirst
                sample.propertiesToFetch = [\.trackID, \.observedAt, \.playID]
            }
            let latest = try context.fetch(sample)
            for record in latest { newIDs.remove(record.trackID) }
            guard !newIDs.isEmpty, latest.count == sampleSize, let last = latest.last else { return newIDs }

            if newIDs.allSatisfy(canUseIndexedLookup) {
                // 最近の履歴で見つかる曲が多ければ、照会を分ける前に続きからまとめて探す。
                if candidates.count - newIDs.count >= frequentMatchCount {
                    let cursor = PlayHistoryPage.Cursor(observedAt: last.observedAt, playID: last.playID)
                    try resolveFrequentMatches(after: cursor, remaining: &newIDs, in: context)
                }
                return try indexedNewTrackIDs(newIDs, since: start, in: context)
            }
        }
        // Swift の正準等価性を使う旧形式のIDも、保存時の表記を問わず判定する。
        try StoredRecordBatches.scan(earlier, in: context, batchSize: sampleSize) { record in
            newIDs.remove(record.trackID)
            return !newIDs.isEmpty
        }
        return newIDs
    }

    private static func resolveFrequentMatches(after cursor: PlayHistoryPage.Cursor, remaining: inout Set<String>,
                                               in context: ModelContext) throws {
        var cursor = cursor
        while !remaining.isEmpty {
            let page = try recentPlays(after: cursor, in: context)
            let count = remaining.count
            for record in page { remaining.remove(record.trackID) }
            // 無関係の再生が増えたら、残りの曲は索引で個別に確かめる。
            guard page.count == sampleSize, count - remaining.count >= sampleSize / 4,
                  let last = page.last else { return }
            cursor = PlayHistoryPage.Cursor(observedAt: last.observedAt, playID: last.playID)
        }
    }

    private static func recentPlays(after cursor: PlayHistoryPage.Cursor, in context: ModelContext) throws -> [TrackPlayRecord] {
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        let time = cursor.observedAt, playID = cursor.playID
        func fetch(_ predicate: Predicate<TrackPlayRecord>, limit: Int) throws -> [TrackPlayRecord] {
            var descriptor = FetchDescriptor(predicate: predicate, sortBy: PlayHistoryPage.Cursor.newestFirst)
            descriptor.propertiesToFetch = [\.trackID, \.observedAt, \.playID]
            descriptor.includePendingChanges = false
            descriptor.fetchLimit = limit
            return try context.fetch(descriptor)
        }
        // 同じ時刻をまたぐときは再生IDで続きから読む。
        var page = try fetch(#Predicate { $0.statusRaw == processed && $0.observedAt == time && $0.playID < playID },
                             limit: sampleSize)
        if page.count < sampleSize {
            page += try fetch(#Predicate { $0.statusRaw == processed && $0.observedAt < time },
                              limit: sampleSize - page.count)
        }
        return page
    }

    private static func indexedNewTrackIDs(_ candidates: Set<String>, since start: Date, in context: ModelContext) throws -> Set<String> {
        let processed = TrackPlayStatus.processed.rawValue
        let ids = Array(candidates)
        var newIDs = candidates
        for offset in stride(from: 0, to: ids.count, by: candidateBatchSize) {
            try Task.checkCancellation()
            let batch = Array(ids[offset..<min(offset + candidateBatchSize, ids.count)])
            if batch.count > 8 {
                var matches = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                    $0.statusRaw == processed && batch.contains($0.trackID) && $0.observedAt < start
                })
                matches.propertiesToFetch = [\.trackID]
                matches.includePendingChanges = false
                matches.fetchLimit = sampleSize
                let hits = try context.fetch(matches)
                for record in hits { newIDs.remove(record.trackID) }
                // 同じ曲の再生が上限を埋めたとき、残った曲は1件ずつ索引で確かめる。
                if hits.count < sampleSize { continue }
            }
            for trackID in batch where newIDs.contains(trackID) {
                try Task.checkCancellation()
                var match = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                    $0.statusRaw == processed && $0.trackID == trackID && $0.observedAt < start
                })
                match.fetchLimit = 1
                match.includePendingChanges = false
                if try !context.fetchIdentifiers(match).isEmpty { newIDs.remove(trackID) }
            }
        }
        return newIDs
    }

    private static func canUseIndexedLookup(_ id: String) -> Bool {
        // K・セミコロン・バッククォートは、Swift で同じと判定される非ASCII文字がある。
        id.unicodeScalars.allSatisfy { $0.isASCII && $0 != "K" && $0 != ";" && $0 != "`" }
    }
}
