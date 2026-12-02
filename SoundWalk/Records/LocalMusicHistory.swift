import Foundation
import SoundWalkCore
import SwiftData

/// 音楽の表示と選曲に必要な値だけを返し、ルートや SwiftData のモデルを呼び出し元に保持させない。
enum LocalMusicHistory {
    struct RecommendationPlay: Equatable, Sendable {
        let trackID: String
        let title: String
        let artist: String
        let observedAt: Date
    }

    struct RecentAlbumPlay: Equatable, Sendable {
        let trackID: String
        let title: String
        let artist: String
        let artworkURL: URL?
    }

    struct RefillHistory: Sendable {
        var trackIDs = Set<String>()
        var recordingNames = Set<String>()
        var artists: [(trackID: String, artist: String)] = []
    }

    /// 補充ごとに読み、曲の除外に必要な値を作る。アーティストの種が不要なときは保持しない。
    static func refillHistory(in context: ModelContext, includingArtists: Bool) throws -> RefillHistory {
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed },
                                                          sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = 80
        descriptor.propertiesToFetch = [\.trackID, \.title, \.artist]
        descriptor.includePendingChanges = false
        var result = RefillHistory()
        for play in try context.fetch(descriptor) {
            try Task.checkCancellation()
            result.trackIDs.insert(play.trackID)
            result.recordingNames.insert(MusicRecommendationHistory.trackKey(play.title, artist: play.artist))
            if includingArtists, MusicLinks.isCatalogID(play.trackID) {
                result.artists.append((play.trackID, play.artist))
            }
        }
        return result
    }

    /// 新しい再生から順に渡す。選曲側は同じ曲の先頭を最終再生として使う。
    static func forEachRecommendationPlay(in context: ModelContext, _ visit: (RecommendationPlay) -> Void) throws {
        let descriptor = completedPlays(limit: 6_000, properties: [\.trackID, \.title, \.artist, \.observedAt])
        // 全件のモデルを展開する前に、対象を確定して256件ずつ読み取る。
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 256) { play in
            visit(RecommendationPlay(trackID: play.trackID, title: play.title, artist: play.artist, observedAt: play.observedAt))
        }
    }

    static func recentAlbumPlays(in context: ModelContext) throws -> [RecentAlbumPlay] {
        var plays: [RecentAlbumPlay] = []
        let descriptor = completedPlays(limit: 200, properties: [\.trackID, \.title, \.album, \.artist,
                                                                 \.artworkURL, \.isEstimated, \.sourceRaw])
        // 直近200件を選んでから実際にアプリ内で再生した曲に絞る。
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 200) { play in
            guard !play.isEstimated, play.sourceRaw == MusicSourceKind.appleMusic.rawValue else { return }
            plays.append(RecentAlbumPlay(trackID: play.trackID, title: play.album ?? play.title,
                                         artist: play.artist, artworkURL: play.artworkURL))
        }
        return plays
    }

    #if DEBUG
    /// ジャケットがある曲を新しい順に集める。同じ曲の再生履歴は最新のジャケット付きの記録だけを使う。
    static func demoPlaybackTracks(in context: ModelContext, durationMs: Int) throws -> [TrackInfo] {
        let limit = 20
        let batchSize = 32
        let includesPendingChanges = context.hasChanges
        var tracks: [TrackInfo] = []
        var seen = Set<String>()
        var cursor: PlayHistoryPage.Cursor?
        while true {
            try Task.checkCancellation()
            let excluded = Array(seen)
            func fetch(_ predicate: Predicate<TrackPlayRecord>, limit: Int) throws -> [TrackPlayRecord] {
                var request = FetchDescriptor(predicate: predicate, sortBy: PlayHistoryPage.Cursor.newestFirst)
                request.propertiesToFetch = [\.observedAt, \.playID, \.trackID, \.title, \.artist, \.album, \.artworkURL]
                request.includePendingChanges = includesPendingChanges
                request.fetchLimit = limit
                return try context.fetch(request)
            }
            var page: [TrackPlayRecord]
            if let cursor {
                let time = cursor.observedAt
                let id = cursor.playID
                page = try fetch(#Predicate {
                    $0.artworkURL != nil && !excluded.contains($0.trackID) && $0.observedAt == time && $0.playID < id
                }, limit: batchSize)
                if page.count < batchSize {
                    page += try fetch(#Predicate {
                        $0.artworkURL != nil && !excluded.contains($0.trackID) && $0.observedAt < time
                    }, limit: batchSize - page.count)
                }
            } else {
                page = try fetch(#Predicate { $0.artworkURL != nil }, limit: batchSize)
            }
            for play in page {
                guard let artwork = play.artworkURL, seen.insert(play.trackID).inserted else { continue }
                tracks.append(TrackInfo(id: play.trackID, title: play.title, artist: play.artist, album: play.album,
                                        durationMs: durationMs, artworkURL: artwork, source: .appleMusic))
                if tracks.count == limit { return tracks }
            }
            guard page.count >= batchSize, let last = page.last else { return tracks }
            cursor = .init(observedAt: last.observedAt, playID: last.playID)
        }
    }
    #endif

    private static func completedPlays(limit: Int, properties: [PartialKeyPath<TrackPlayRecord>]) -> FetchDescriptor<TrackPlayRecord> {
        // 完走したが位置照合に失敗した曲も好みに使う。破棄・再生途中の曲は含めない。
        let processed = TrackPlayStatus.processed.rawValue
        let pending = TrackPlayStatus.pending.rawValue
        let failed = TrackPlayStatus.failed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == processed || $0.statusRaw == pending || $0.statusRaw == failed
        }, sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = limit
        descriptor.propertiesToFetch = properties
        descriptor.includePendingChanges = false
        return descriptor
    }
}
