import Foundation
import MusicKit
import SoundWalkCore
import SwiftData

/// アプリを開いたときに、点くんが季節の曲を集めたプレイリストを提案する。
/// 朝（通勤のころ）と夕方から夜（帰り道のころ）に1回ずつ。昼と深夜は出さない。
/// AI は使わないので、どの端末でも出る:
/// - 去年までの同じ季節に、記録でよく聴いていた曲（あれば4曲まで）
/// - Apple Music が作った季節のプレイリストの曲（残りを、日ごとに選び直して）
/// 提案は点くんとの話（`TenkunMemory`）に残し、ホームの点くんのタイルで知らせる
@MainActor
enum TenkunSeasonal {
    struct Season: Equatable {
        /// 呼び名（「秋」「桜の季節」など）
        let name: String
        /// Apple Music で探す言葉（前から順に試す）
        let terms: [String]
        /// プレイリストの名前に含まれていてほしい言葉（Apple Music のプレイリストを選ぶとき）
        let keywords: [String]
        /// 記録から同じ季節の曲を探すときの月
        let months: Set<Int>
    }

    /// その日の季節（桜・梅雨・クリスマスのような、短い時期を先に見る）
    static func season(on date: Date = Date()) -> Season {
        let cal = Calendar.current
        let m = cal.component(.month, from: date), d = cal.component(.day, from: date)
        switch (m, d) {
        case (3, 20...), (4, ...15):
            return Season(name: "桜の季節", terms: ["桜ソング", "春に聴きたい"], keywords: ["桜", "さくら", "Sakura", "春", "スプリング", "Spring"], months: [3, 4])
        case (6, _):
            return Season(name: "梅雨", terms: ["雨の日に", "雨の日", "梅雨"], keywords: ["雨", "梅雨", "レイン", "Rain"], months: [6])
        case (12, ...25):
            return Season(name: "クリスマス", terms: ["クリスマスソング", "クリスマス"], keywords: ["クリスマス", "Christmas", "X'mas", "Xmas"], months: [12])
        case (3...5, _):
            return Season(name: "春", terms: ["春に聴きたい", "春ソング", "Spring"], keywords: ["春", "桜", "スプリング", "Spring"], months: [3, 4, 5])
        case (7...8, _):
            return Season(name: "夏", terms: ["夏に聴きたい", "サマーソング", "夏ソング"], keywords: ["夏", "サマー", "Summer"], months: [7, 8])
        case (9...11, _):
            return Season(name: "秋", terms: ["秋に聴きたい", "秋ソング", "Autumn", "紅葉"], keywords: ["秋", "紅葉", "オータム", "Autumn"], months: [9, 10, 11])
        default:
            return Season(name: "冬", terms: ["冬に聴きたい", "冬ソング", "Winter"], keywords: ["冬", "ウィンター", "スノー", "Winter"], months: [12, 1, 2])
        }
    }

    /// 提案する時間帯
    enum Slot: String {
        /// 朝（4時〜12時。通勤・通学のころ）
        case morning
        /// 夕方から夜（15時〜24時。帰り道のころ）
        case evening

        init?(hour: Int) {
            switch hour {
            case 4..<12: self = .morning
            case 15..<24: self = .evening
            default: return nil
            }
        }
    }

    private static let lastSlotKey = "tenkun.seasonal.lastSlot"
    private static var isRunning = false

    /// 今の時間帯にまだ提案していなければ、季節のプレイリストを作って点くんの話に足す（アプリが前面に来たときに呼ぶ）
    static func proposeIfNeeded(now: Date = Date()) async {
        guard let slot = Slot(hour: Calendar.current.component(.hour, from: now)) else { return }
        let key = "\(dayString(now))-\(slot.rawValue)"
        guard !isRunning, UserDefaults.standard.string(forKey: lastSlotKey) != key else { return }
        isRunning = true
        defer { isRunning = false }

        let season = season(on: now)
        // 朝に出した曲は、夕方には入れない
        let earlier = Set(TenkunMemory.shared.messages.last { $0.playlist != nil }?.playlist?.tracks.map(\.id) ?? [])
        let mine = pastSeasonTracks(season, now: now, limit: 4, excluding: earlier)
        let (catalog, source) = await catalogTracks(season, seed: key, limit: 12 - mine.count,
                                                    excluding: earlier.union(mine.map(\.id)))
        // 両方合わせて少なすぎるなら、今は出さない（通信できないときなど。次に開いたときにまた試す）
        let tracks = interleave(mine, catalog)
        guard tracks.count >= 5 else { return }

        var text: String
        let title: String
        switch slot {
        case .morning:
            text = "おはよう。\(season.name)の朝の通勤に合う曲を集めてみたよ"
            title = "\(season.name)の朝"
        case .evening:
            text = "おつかれさま。\(season.name)の帰り道に合う曲を集めてみたよ"
            title = "\(season.name)の帰り道"
        }
        if !mine.isEmpty { text += "。去年の今ごろによく聴いていた曲も入れておいたよ" }
        var reason = "\(season.name)の\(slot == .morning ? "朝" : "帰り道")に合う曲"
        if let source { reason += "（Apple Music で見つけた「\(source)」から選んだよ）" }
        let proposal = TenkunMemory.PlaylistProposal(title: title, reason: reason, tracks: tracks)
        TenkunMemory.shared.addProposal(text: text, proposal: proposal)
        UserDefaults.standard.set(key, forKey: lastSlotKey)
    }

    // MARK: - 記録から

    /// 去年までの同じ季節（同じ月。今年の分は除く）に、よく聴いた曲
    private static func pastSeasonTracks(_ season: Season, now: Date, limit: Int, excluding: Set<String>) -> [TrackInfo] {
        guard let container = RecordStore.container else { return [] }
        let processed = TrackPlayStatus.processed.rawValue
        let cutoff = Calendar.current.date(byAdding: .month, value: -6, to: now) ?? now
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt < cutoff },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = 5000
        let plays = (try? container.mainContext.fetch(descriptor)) ?? []
        let inSeason = plays.filter {
            season.months.contains(Calendar.current.component(.month, from: $0.observedAt)) && MusicLinks.isCatalogID($0.trackID)
                && !excluding.contains($0.trackID)
        }
        let counts = Dictionary(grouping: inSeason, by: \.trackID)
        return counts.values.sorted { $0.count > $1.count }.prefix(limit).compactMap { group in
            guard let p = group.first else { return nil }
            return TrackInfo(id: p.trackID, title: p.title, artist: p.artist, album: p.album,
                             durationMs: p.durationMs, artworkURL: p.artworkURL)
        }
    }

    // MARK: - Apple Music から

    /// Apple Music が作った季節のプレイリストから選ぶ（日ごとに違う曲になるよう、日付で混ぜる）
    private static func catalogTracks(_ season: Season, seed: String, limit: Int, excluding: Set<String>) async
        -> (tracks: [TrackInfo], source: String?) {
        guard limit > 0, MusicAuthorization.currentStatus == .authorized else { return ([], nil) }
        for term in season.terms {
            var request = MusicCatalogSearchRequest(term: term, types: [Playlist.self])
            request.limit = 15
            guard let found = try? await request.response().playlists else { continue }
            // 名前に季節の言葉があるものだけ（Apple Music が作ったものを先に）。子ども向けの歌は外す。
            // 1人のアーティストの特集（「〇〇：夏に聴きたい曲」など）は、曲を見て外す
            let seasonal = found.filter { p in
                season.keywords.contains { p.name.localizedCaseInsensitiveContains($0) }
                    && !Self.excludedWords.contains { p.name.localizedCaseInsensitiveContains($0) }
            }
            let ordered = seasonal.filter { $0.curatorName?.hasPrefix("Apple Music") == true }
                + seasonal.filter { $0.curatorName?.hasPrefix("Apple Music") != true }
            for playlist in ordered.prefix(4) {
                guard let loaded = try? await playlist.with([.tracks]), let items = loaded.tracks else { continue }
                let songs: [Song] = items.compactMap { if case .song(let song) = $0 { song } else { nil } }
                guard Set(songs.map(\.artistName)).count >= 6 else { continue }
                var generator = SeededGenerator(seed: seed)
                // 同じアーティストは2曲まで
                var perArtist: [String: Int] = [:]
                var tracks: [TrackInfo] = []
                for song in songs.shuffled(using: &generator) where !excluding.contains(song.id.rawValue) {
                    guard perArtist[song.artistName, default: 0] < 2 else { continue }
                    perArtist[song.artistName, default: 0] += 1
                    tracks.append(TrackInfo(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle,
                                            durationMs: Int((song.duration ?? 0) * 1000),
                                            artworkURL: song.artwork?.url(width: 300, height: 300)))
                    if tracks.count >= limit { break }
                }
                if tracks.count >= 5 { return (tracks, playlist.name) }
            }
        }
        return ([], nil)
    }

    /// 季節のプレイリストから外す言葉（子ども向けの歌など）
    private static let excludedWords = ["童謡", "こどものうた", "子どものうた", "キッズ", "Kids"]

    /// 自分の曲を、ところどころに混ぜる（先頭は自分の曲から）
    private static func interleave(_ mine: [TrackInfo], _ others: [TrackInfo]) -> [TrackInfo] {
        var result: [TrackInfo] = []
        var a = mine[...], b = others[...]
        while !a.isEmpty || !b.isEmpty {
            if let x = a.popFirst() { result.append(x) }
            for _ in 0..<2 { if let y = b.popFirst() { result.append(y) } }
        }
        return result
    }

    private static func dayString(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// 日付の文字から決まる乱数（同じ日は同じ並び）
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: String) {
            state = seed.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 }
        }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
