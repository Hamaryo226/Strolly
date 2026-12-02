import Foundation
import SwiftData

/// ホームに出す集計。記録本体やルートのバイナリは保持しない。
struct HomeListeningHistory: Sendable {
    let todayCount: Int
    let todayDistance: Double
    let recent: [AlbumRun]
    let topArtist: Artist?
    let artistNames: String?
    private let window: Window?

    private static let maximumCachedPlays = 4_096
    private static let previewLimit = 12
    private static let summaryProperties: [PartialKeyPath<TrackPlayRecord>] = [
        \.playID, \.observedAt, \.artist, \.artworkURL, \.trackID, \.distanceMeters
    ]
    private static let previewProperties: [PartialKeyPath<TrackPlayRecord>] = [
        \.playID, \.observedAt, \.title, \.artist, \.album, \.artworkURL
    ]

    private struct Window: Sendable {
        let today: Date
        let weekAgo: Date
        let plays: [Play]
        let previews: [UUID: AlbumRun.Play]
    }

    private struct Play: Sendable {
        let id: UUID
        let time: Date
        let artist: String
        let trackID: String
        let artwork: URL?
        let distance: Double

        var cursor: PlayHistoryPage.Cursor { .init(observedAt: time, playID: id) }

        init(_ record: TrackPlayRecord, today: Date, weekAgo: Date) {
            id = record.playID
            time = record.observedAt
            artist = record.artist
            let inWeek = time >= weekAgo
            trackID = inWeek ? record.trackID : ""
            artwork = inWeek ? record.artworkURL : nil
            distance = time >= today ? record.distanceMeters ?? 0 : 0
        }
    }

    struct Artist: Sendable {
        let name: String
        let count: Int
        let trackID: String
        let artworkURL: URL?
    }

    static func load(in context: ModelContext, today: Date, now: Date = .now) throws -> Self {
        let processed = TrackPlayStatus.processed.rawValue
        let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)
        let cutoff = min(today, weekAgo)
        var summary = Accumulator(today: today, weekAgo: weekAgo)
        var cached: [Play]? = []
        var recentIDs: [UUID] = []

        func include(_ record: TrackPlayRecord) throws {
            try Task.checkCancellation()
            let play = Play(record, today: today, weekAgo: weekAgo)
            if summary.count < previewLimit { recentIDs.append(play.id) }
            summary.include(play)
            if summary.count > maximumCachedPlays { cached = nil }
            cached?.append(play)
        }

        try scanCurrent(cutoff: cutoff, processed: processed, in: context, include: include)

        // 今週の曲が200件に満たないときは、読んでいない古い記録で補う。
        if summary.count < Accumulator.recentLimit {
            var older = FetchDescriptor<TrackPlayRecord>(
                predicate: #Predicate { $0.statusRaw == processed && $0.observedAt < cutoff },
                sortBy: PlayHistoryPage.Cursor.newestFirst)
            older.propertiesToFetch = summaryProperties
            older.includePendingChanges = false
            older.fetchLimit = Accumulator.recentLimit - summary.count
            for record in try context.fetch(older) {
                try include(record)
            }
        }
        let previews = try loadPreviews(for: recentIDs, in: context)
        let window = cached.map { Window(today: today, weekAgo: weekAgo, plays: $0, previews: previews) }
        return summary.result(recent: recentIDs.compactMap { previews[$0] }, window: window)
    }

    private enum ScanBoundary {
        case before(Date)
        case sameTime(PlayHistoryPage.Cursor)
    }

    private static func scanCurrent(cutoff: Date, processed: String, in context: ModelContext,
                                    include: (TrackPlayRecord) throws -> Void) throws {
        let batchSize = 256
        var boundary: ScanBoundary?
        repeat {
            try Task.checkCancellation()
            boundary = try autoreleasepool {
                let reader = ModelContext(context.container)
                let limit = batchSize + 1
                func fetch(_ predicate: Predicate<TrackPlayRecord>, limit: Int) throws -> [TrackPlayRecord] {
                    try Task.checkCancellation()
                    var request = FetchDescriptor(predicate: predicate, sortBy: PlayHistoryPage.Cursor.newestFirst)
                    // ルートのバイナリを読み込まず、保存済みの集計項目だけを取り出す。
                    request.propertiesToFetch = summaryProperties
                    request.includePendingChanges = false
                    request.fetchLimit = limit
                    return try reader.fetch(request)
                }
                func fetchBefore(_ time: Date, limit: Int) throws -> [TrackPlayRecord] {
                    try fetch(#Predicate {
                        $0.statusRaw == processed && $0.observedAt >= cutoff && $0.observedAt < time
                    }, limit: limit)
                }

                var batch: [TrackPlayRecord]
                switch boundary {
                case nil:
                    batch = try fetch(#Predicate { $0.statusRaw == processed && $0.observedAt >= cutoff }, limit: limit)
                case .before(let time):
                    batch = try fetchBefore(time, limit: limit)
                case .sameTime(let cursor):
                    let time = cursor.observedAt
                    let id = cursor.playID
                    batch = try fetch(#Predicate {
                        $0.statusRaw == processed && $0.observedAt == time && $0.playID < id
                    }, limit: limit)
                    if batch.count < limit {
                        batch += try fetchBefore(time, limit: limit - batch.count)
                    }
                }
                for record in batch.prefix(batchSize) { try include(record) }
                guard batch.count == limit else { return nil }
                let last = batch[batchSize - 1]
                let time = last.observedAt
                // バッチの境界が同時刻の場合だけ、IDも使って続きから読む。
                return batch[batchSize].observedAt == time
                    ? .sameTime(.init(observedAt: time, playID: last.playID))
                    : .before(time)
            }
        } while boundary != nil
    }

    private static func loadPreviews(for ids: [UUID], in context: ModelContext) throws -> [UUID: AlbumRun.Play] {
        guard !ids.isEmpty else { return [:] }
        try Task.checkCancellation()
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { ids.contains($0.playID) })
        descriptor.propertiesToFetch = previewProperties
        descriptor.includePendingChanges = false
        return try Dictionary(uniqueKeysWithValues: context.fetch(descriptor).map { ($0.playID, AlbumRun.Play($0)) })
    }

    /// 保存した期間を広げる必要があるときや、古い記録の並びが確定できないときは全体を読み直す。
    func updating(_ ids: Set<UUID>, in context: ModelContext, today: Date, now: Date = .now) throws -> Self? {
        let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)
        let cutoff = min(today, weekAgo)
        guard let window, window.today == today, weekAgo >= window.weekAgo else { return nil }
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        let requested = Array(ids)
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == processed && requested.contains($0.playID)
        })
        descriptor.propertiesToFetch = Self.summaryProperties + [\.title, \.album]
        descriptor.includePendingChanges = false
        let records = requested.isEmpty ? [] : try context.fetch(descriptor)
        guard records.count == ids.count else { return nil }
        let changes = Dictionary(uniqueKeysWithValues: records.map {
            ($0.playID, Play($0, today: today, weekAgo: weekAgo))
        })
        let changedPreviews = Dictionary(uniqueKeysWithValues: records.map { ($0.playID, AlbumRun.Play($0)) })
        var additions = changes
        for play in window.plays {
            if additions.isEmpty { break }
            if let change = additions.removeValue(forKey: play.id), change.time != play.time {
                return nil
            }
        }
        let added = additions.values.sorted { $0.cursor > $1.cursor }
        var merged: [Play] = []
        merged.reserveCapacity(min(Self.maximumCachedPlays, window.plays.count + added.count))
        var previews: [UUID: AlbumRun.Play] = [:]
        var recent: [AlbumRun.Play] = []
        var summary = Accumulator(today: today, weekAgo: weekAgo)

        var oldIndex = 0
        var newIndex = 0
        while oldIndex < window.plays.count || newIndex < added.count {
            try Task.checkCancellation()
            let existing = oldIndex < window.plays.count ? window.plays[oldIndex] : nil
            let new = newIndex < added.count ? added[newIndex] : nil
            let play: Play
            if let new, existing.map({ new.cursor > $0.cursor }) ?? true {
                play = new
                newIndex += 1
            } else if let existing {
                play = changes[existing.id] ?? existing
                oldIndex += 1
            } else { break }
            if merged.count >= Accumulator.recentLimit, play.time < cutoff { break }
            guard merged.count < Self.maximumCachedPlays else { return nil }
            if merged.count < Self.previewLimit {
                guard let preview = changedPreviews[play.id] ?? window.previews[play.id] else { return nil }
                previews[play.id] = preview
                recent.append(preview)
            }
            summary.include(play)
            merged.append(play)
        }
        return summary.result(recent: recent, window: Window(today: today, weekAgo: weekAgo, plays: merged, previews: previews))
    }

    private struct Accumulator {
        static let recentLimit = 200
        let today: Date
        let weekAgo: Date
        private(set) var count = 0
        private var todayCount = 0
        private var todayDistance = 0.0
        private var recentArtists: [String] = []
        private var firstArtists: Set<String> = []
        private var weeklyArtists: [String: ArtistTotal] = [:]

        init(today: Date, weekAgo: Date) {
            self.today = today
            self.weekAgo = weekAgo
        }

        mutating func include(_ play: Play) {
            let artist = play.artist
            if recentArtists.count < 4, !artist.isEmpty, !recentArtists.contains(artist) {
                recentArtists.append(artist)
            }
            if count < Self.recentLimit { firstArtists.insert(artist) }
            if play.time >= today {
                todayCount += 1
                todayDistance += play.distance
            }
            if play.time >= weekAgo {
                weeklyArtists[artist, default: ArtistTotal(firstTrackID: play.trackID, firstIndex: count)]
                    .include(play)
            }
            count += 1
        }

        func result(recent: [AlbumRun.Play], window: Window?) -> HomeListeningHistory {
            let top = weeklyArtists.max { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
                return lhs.value.firstIndex > rhs.value.firstIndex
            }
            let artist = top.map { name, total in
                Artist(name: name, count: total.count, trackID: total.catalogTrackID ?? total.firstTrackID,
                       artworkURL: total.artworkURL)
            }
            let hasMore = firstArtists.count > recentArtists.count
            let names = recentArtists.isEmpty ? nil :
                recentArtists.joined(separator: "、") + (hasMore ? "、およびその他" : "")
            return HomeListeningHistory(todayCount: todayCount, todayDistance: todayDistance,
                                        recent: AlbumRun.runs(of: recent, limit: 5),
                                        topArtist: artist, artistNames: names, window: window)
        }
    }

    private struct ArtistTotal {
        let firstTrackID: String
        let firstIndex: Int
        private(set) var count = 0
        private(set) var catalogTrackID: String?
        private(set) var artworkURL: URL?

        mutating func include(_ play: Play) {
            count += 1
            if catalogTrackID == nil, MusicLinks.isCatalogID(play.trackID) {
                catalogTrackID = play.trackID
            }
            if artworkURL == nil { artworkURL = play.artwork }
        }
    }

    /// 続けて聴いた同じアルバムの曲を、新しい順にまとめる。
    struct AlbumRun: Identifiable, Sendable {
        struct Play: Sendable {
            let playID: UUID
            let observedAt: Date
            let title: String
            let artist: String
            let album: String?
            let artworkURL: URL?

            init(_ record: TrackPlayRecord) {
                playID = record.playID
                observedAt = record.observedAt
                title = record.title
                artist = record.artist
                album = record.album
                artworkURL = record.artworkURL
            }
        }

        let first: Play
        var count: Int
        var id: UUID { first.playID }

        static func runs(of plays: [Play], limit: Int) -> [AlbumRun] {
            var runs: [AlbumRun] = []
            for play in plays {
                if let last = runs.last, sameAlbum(last.first, play) {
                    runs[runs.count - 1].count += 1
                } else {
                    if runs.count == limit { break }
                    runs.append(AlbumRun(first: play, count: 1))
                }
            }
            return runs
        }

        private static func sameAlbum(_ a: Play, _ b: Play) -> Bool {
            if let albumA = a.album, let albumB = b.album, !albumA.isEmpty, !albumB.isEmpty {
                return albumA == albumB && a.artist == b.artist
            }
            guard let urlA = a.artworkURL, let urlB = b.artworkURL else { return false }
            return urlA == urlB
        }
    }
}
