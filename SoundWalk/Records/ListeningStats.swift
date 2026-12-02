import Foundation
import SwiftData

/// 集計する期間
enum ListeningStatsPeriod: String, CaseIterable, Identifiable, Sendable {
    case week, month, year, all

    var id: Self { self }

    var label: String {
        switch self {
        case .week: return "7日間"
        case .month: return "30日間"
        case .year: return "1年"
        case .all: return "すべて"
        }
    }

    /// 期間の始まり（すべては nil）
    func start(now: Date = Date()) -> Date? {
        let days: Double
        switch self {
        case .week: days = 7
        case .month: days = 30
        case .year: days = 365
        case .all: return nil
        }
        return now.addingTimeInterval(-days * 24 * 3600)
    }
}

/// 記録した曲からの集計（アプリの記録だけで数える。Apple Music の再生回数とは別）
struct ListeningStats: Sendable {
    private struct Play {
        let trackID: String
        let title: String
        let artist: String
        let album: String?
        let artworkURL: URL?
        let durationMs: Int
        let distanceMeters: Double
        let at: Date
    }

    struct SongRank: Identifiable, Sendable {
        var id: String { trackID }
        let trackID: String
        let title: String
        let artist: String
        let artworkURL: URL?
        let count: Int
        let distanceMeters: Double
    }

    struct ArtistRank: Identifiable, Sendable {
        var id: String { name }
        let name: String
        let count: Int
        let songCount: Int
        /// アーティストのページを探す曲（カタログの曲を優先）と、写真の代わりのジャケット
        let trackID: String
        let artworkURL: URL?
    }

    struct AlbumRank: Identifiable, Sendable {
        var id: String { "\(title)\u{1F}\(artist)" }
        let title: String
        let artist: String
        let count: Int
        let trackID: String
        let artworkURL: URL?
    }

    let playCount: Int
    let listenedMs: Int
    let distanceMeters: Double
    let days: Int
    let songs: [SongRank]
    let artists: [ArtistRank]
    let albums: [AlbumRank]
    /// 歩いた距離の長い曲
    let walkedSongs: [SongRank]
    /// この期間に初めて記録した曲（多く聴いた順）
    let newSongs: [SongRank]
    /// 時間帯ごと（0〜23時）・曜日ごと（日〜土。Calendar の weekday - 1）の回数
    let hours: [Int]
    let weekdays: [Int]
    let period: ListeningStatsPeriod
    private let calculatedAt: Date
    private let calendar: Calendar
    private let earliestPlay: Date?

    var isEmpty: Bool { playCount == 0 }
    var uniqueSongs: Int { songs.count }
    var uniqueArtists: Int { artists.count }

    var rankingRowCount: Int {
        let firstListens = period == .all ? 0 : newSongs.count
        return songs.count + artists.count + albums.count + walkedSongs.count + firstListens
    }

    func coversSamePlays(now: Date, calendar: Calendar) -> Bool {
        guard self.calendar == calendar, now >= calculatedAt else { return false }
        guard let start = period.start(now: now), let earliestPlay else { return true }
        return start <= earliestPlay
    }
    /// 聴いた回数のうち、上位3人のアーティストの割合
    var topArtistsShare: Double {
        guard playCount > 0 else { return 0 }
        return Double(artists.prefix(3).map(\.count).reduce(0, +)) / Double(playCount)
    }

    private struct SongTotal {
        var sample: Play
        var count = 0
        var distance = 0.0
        var newest = Date.distantPast

        mutating func include(_ play: Play) {
            if sample.artworkURL == nil, play.artworkURL != nil { sample = play }
            count += 1
            distance += play.distanceMeters
            newest = max(newest, play.at)
        }

        var rank: SongRank {
            SongRank(trackID: sample.trackID, title: sample.title, artist: sample.artist, artworkURL: sample.artworkURL,
                     count: count, distanceMeters: distance)
        }
    }

    private struct ArtistTotal {
        var count = 0
        var newest = Date.distantPast
        var artworkURL: URL?
        var tracks: [String: Int] = [:]

        mutating func include(_ play: Play) {
            count += 1
            newest = max(newest, play.at)
            if artworkURL == nil { artworkURL = play.artworkURL }
            tracks[play.trackID, default: 0] += 1
        }

        func rank(name: String) -> ArtistRank {
            let sample = tracks.max { a, b in
                let aIsCatalog = MusicLinks.isCatalogID(a.key)
                let bIsCatalog = MusicLinks.isCatalogID(b.key)
                if aIsCatalog != bIsCatalog { return !aIsCatalog }
                if a.value != b.value { return a.value < b.value }
                return a.key > b.key
            }?.key ?? ""
            return ArtistRank(name: name, count: count, songCount: tracks.count, trackID: sample, artworkURL: artworkURL)
        }
    }

    private struct AlbumTotal {
        var sample: Play
        var count = 0
        var newest = Date.distantPast
        var artworkURL: URL?

        mutating func include(_ play: Play) {
            if !MusicLinks.isCatalogID(sample.trackID), MusicLinks.isCatalogID(play.trackID) { sample = play }
            count += 1
            newest = max(newest, play.at)
            if artworkURL == nil { artworkURL = play.artworkURL }
        }

        var rank: AlbumRank {
            AlbumRank(title: sample.album ?? "", artist: sample.artist, count: count,
                      trackID: sample.trackID, artworkURL: artworkURL)
        }
    }

    private struct Totals {
        let calendar: Calendar
        var plays = 0
        var listenedMs = 0
        var distance = 0.0
        var days: Set<Date> = []
        var songs: [String: SongTotal] = [:]
        var artists: [String: ArtistTotal] = [:]
        var albums: [String: AlbumTotal] = [:]
        var hours = Array(repeating: 0, count: 24)
        var weekdays = Array(repeating: 0, count: 7)
        var earliestPlay: Date?
        private var activeDay: DateInterval?
        private var activeWeekday: Int?

        mutating func include(_ play: Play) {
            plays += 1
            listenedMs += play.durationMs
            distance += play.distanceMeters
            if earliestPlay.map({ play.at < $0 }) ?? true { earliestPlay = play.at }
            let time = play.at
            if activeDay.map({ time >= $0.start && time < $0.end }) != true {
                activeDay = calendar.dateInterval(of: .day, for: time)
                days.insert(activeDay?.start ?? calendar.startOfDay(for: time))
                activeWeekday = calendar.dateComponents([.weekday], from: time).weekday
            }
            if let hour = calendar.dateComponents([.hour], from: time).hour { hours[hour] += 1 }
            if let weekday = activeWeekday { weekdays[weekday - 1] += 1 }

            songs[play.trackID, default: SongTotal(sample: play)].include(play)
            if !play.artist.isEmpty { artists[play.artist, default: ArtistTotal()].include(play) }
            if let album = play.album, !album.isEmpty {
                albums["\(album)\u{1F}\(play.artist)", default: AlbumTotal(sample: play)].include(play)
            }
        }
    }

    private init(totals: Totals, newIDs: Set<String>?, period: ListeningStatsPeriod, calculatedAt: Date) {
        self.period = period
        self.calculatedAt = calculatedAt
        calendar = totals.calendar
        earliestPlay = totals.earliestPlay
        playCount = totals.plays
        listenedMs = totals.listenedMs
        distanceMeters = totals.distance
        days = totals.days.count
        hours = totals.hours
        weekdays = totals.weekdays
        songs = totals.songs.sorted { Self.ranksBefore($0.value.count, $0.value.newest, $0.key,
                                                      $1.value.count, $1.value.newest, $1.key) }.map { $0.value.rank }
        artists = totals.artists.sorted { Self.ranksBefore($0.value.count, $0.value.newest, $0.key,
                                                          $1.value.count, $1.value.newest, $1.key) }.map { $0.value.rank(name: $0.key) }
        albums = totals.albums.sorted { Self.ranksBefore($0.value.count, $0.value.newest, $0.key,
                                                        $1.value.count, $1.value.newest, $1.key) }.map { $0.value.rank }
        walkedSongs = songs.filter { $0.distanceMeters >= 1 }.sorted { $0.distanceMeters > $1.distanceMeters }
        if let newIDs {
            newSongs = songs.filter { newIDs.contains($0.trackID) }
        } else {
            newSongs = songs
        }
    }

    /// 回数が同じなら最近聴いた方を先に、日時も同じならIDで順番を固定する。
    private static func ranksBefore(_ count: Int, _ newest: Date, _ id: String,
                                    _ otherCount: Int, _ otherNewest: Date, _ otherID: String) -> Bool {
        if count != otherCount { return count > otherCount }
        if newest != otherNewest { return newest > otherNewest }
        return id < otherID
    }

    /// 記録本体を小分けに取得し、曲・アーティスト・アルバムごとの集計だけを残す。
    static func load(_ period: ListeningStatsPeriod, context: ModelContext, now: Date = .now,
                     calendar: Calendar = .current) throws -> ListeningStats {
        try Task.checkCancellation()
        let processed = TrackPlayStatus.processed.rawValue
        let start = period.start(now: now) ?? .distantPast
        var recent = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start })
        recent.propertiesToFetch = [\.trackID, \.title, \.artist, \.album, \.artworkURL, \.durationMs, \.distanceMeters, \.observedAt]
        recent.includePendingChanges = false
        var totals = Totals(calendar: calendar)
        try StoredRecordBatches.forEach(recent, in: context, batchSize: 256) { record in
            totals.include(Play(trackID: record.trackID, title: record.title, artist: record.artist, album: record.album,
                                artworkURL: record.artworkURL, durationMs: record.durationMs,
                                distanceMeters: record.distanceMeters ?? 0, at: record.observedAt))
        }

        let newIDs = period == .all ? nil : try ListeningStatsHistory.newTrackIDs(Set(totals.songs.keys), since: start, in: context)
        try Task.checkCancellation()
        return ListeningStats(totals: totals, newIDs: newIDs, period: period, calculatedAt: now)
    }
}

/// 履歴を再集計せずに戻れるよう、最近表示した期間の集計だけを保持する。
struct ListeningStatsCache {
    struct Revision: Equatable {
        let version: Int
        let deletions: Int
        let retry: Int
    }

    // 期間をすべて開いても、表示中の集計以外に保持する順位表の大きさを制限する。
    private static let rankingRowLimit = 12_000
    private var revision: Revision?
    private var entries: [ListeningStats] = []

    mutating func result(for period: ListeningStatsPeriod, revision: Revision, now: Date, calendar: Calendar) -> ListeningStats? {
        if self.revision != revision {
            self.revision = revision
            entries.removeAll()
            return nil
        }
        guard let index = entries.firstIndex(where: { $0.period == period }) else { return nil }
        let result = entries.remove(at: index)
        guard result.coversSamePlays(now: now, calendar: calendar) else { return nil }
        entries.append(result)
        return result
    }

    mutating func store(_ stats: ListeningStats, revision: Revision) {
        if self.revision != revision {
            self.revision = revision
            entries.removeAll()
        }
        entries.removeAll { $0.period == stats.period }
        guard stats.rankingRowCount <= Self.rankingRowLimit else { return }
        entries.append(stats)
        while entries.reduce(0, { $0 + $1.rankingRowCount }) > Self.rankingRowLimit { entries.removeFirst() }
    }
}
