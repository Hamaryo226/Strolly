import Charts
import MusicKit
import SoundWalkCore
import SwiftData
import SwiftUI

/// 集計する期間
enum ListeningStatsPeriod: String, CaseIterable, Identifiable {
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
struct ListeningStats {
    /// 1回の記録（集計のあいだに記録が消えても困らないよう、値だけ写しておく）
    struct Play {
        let trackID: String
        let title: String
        let artist: String
        let album: String?
        let artworkURL: URL?
        let durationMs: Int
        let distanceMeters: Double
        let at: Date
    }

    struct SongRank: Identifiable {
        var id: String { trackID }
        let trackID: String
        let title: String
        let artist: String
        let artworkURL: URL?
        let count: Int
        let distanceMeters: Double
    }

    struct ArtistRank: Identifiable {
        var id: String { name }
        let name: String
        let count: Int
        let songCount: Int
        /// アーティストのページを探す曲（カタログの曲を優先）と、写真の代わりのジャケット
        let trackID: String
        let artworkURL: URL?
    }

    struct AlbumRank: Identifiable {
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

    var isEmpty: Bool { playCount == 0 }
    var uniqueSongs: Int { songs.count }
    var uniqueArtists: Int { artists.count }
    /// 聴いた回数のうち、上位3人のアーティストの割合
    var topArtistsShare: Double {
        guard playCount > 0 else { return 0 }
        return Double(artists.prefix(3).map(\.count).reduce(0, +)) / Double(playCount)
    }

    /// heardBefore: 期間より前に記録したことのある曲の ID
    init(plays: [Play], heardBefore: Set<String>) {
        let calendar = Calendar.current
        playCount = plays.count
        listenedMs = plays.map(\.durationMs).reduce(0, +)
        distanceMeters = plays.map(\.distanceMeters).reduce(0, +)
        days = Set(plays.map { calendar.startOfDay(for: $0.at) }).count

        // 同じ数なら、最近聴いたほうを上に
        func latest(_ group: [Play]) -> Date { group.map(\.at).max() ?? .distantPast }

        let bySong = Dictionary(grouping: plays, by: \.trackID)
        let songRanks = bySong.values.map { group -> (SongRank, Date) in
            let first = group.first { $0.artworkURL != nil } ?? group[0]
            return (SongRank(trackID: first.trackID, title: first.title, artist: first.artist, artworkURL: first.artworkURL,
                             count: group.count, distanceMeters: group.map(\.distanceMeters).reduce(0, +)), latest(group))
        }
        songs = songRanks.sorted { ($0.0.count, $0.1) > ($1.0.count, $1.1) }.map(\.0)
        walkedSongs = songs.filter { $0.distanceMeters >= 1 }.sorted { $0.distanceMeters > $1.distanceMeters }
        newSongs = songs.filter { !heardBefore.contains($0.trackID) }

        let byArtist = Dictionary(grouping: plays.filter { !$0.artist.isEmpty }, by: \.artist)
        artists = byArtist.map { name, group -> (ArtistRank, Date) in
            // その人のいちばん聴いた曲（カタログの曲を優先）
            let counts = Dictionary(grouping: group, by: \.trackID).sorted {
                (MusicLinks.isCatalogID($0.key) ? 1 : 0, $0.value.count) > (MusicLinks.isCatalogID($1.key) ? 1 : 0, $1.value.count)
            }
            let sample = counts.first?.value.first ?? group[0]
            return (ArtistRank(name: name, count: group.count, songCount: counts.count, trackID: sample.trackID,
                               artworkURL: group.lazy.compactMap(\.artworkURL).first), latest(group))
        }
        .sorted { ($0.0.count, $0.1) > ($1.0.count, $1.1) }.map(\.0)

        let byAlbum = Dictionary(grouping: plays.filter { !($0.album ?? "").isEmpty }) { "\($0.album ?? "")\u{1F}\($0.artist)" }
        albums = byAlbum.values.map { group -> (AlbumRank, Date) in
            let sample = group.first { MusicLinks.isCatalogID($0.trackID) } ?? group[0]
            return (AlbumRank(title: sample.album ?? "", artist: sample.artist, count: group.count, trackID: sample.trackID,
                              artworkURL: group.lazy.compactMap(\.artworkURL).first), latest(group))
        }
        .sorted { ($0.0.count, $0.1) > ($1.0.count, $1.1) }.map(\.0)

        var hours = Array(repeating: 0, count: 24)
        var weekdays = Array(repeating: 0, count: 7)
        for play in plays {
            hours[calendar.component(.hour, from: play.at)] += 1
            weekdays[calendar.component(.weekday, from: play.at) - 1] += 1
        }
        self.hours = hours
        self.weekdays = weekdays
    }

    /// 記録から読む
    @MainActor
    static func load(_ period: ListeningStatsPeriod, context: ModelContext) -> ListeningStats {
        let processed = TrackPlayStatus.processed.rawValue
        let start = period.start() ?? .distantPast
        let records = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start }))) ?? []
        let plays = records.map {
            Play(trackID: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album, artworkURL: $0.artworkURL,
                 durationMs: $0.durationMs, distanceMeters: $0.distanceMeters ?? 0, at: $0.observedAt)
        }
        var before = Set<String>()
        if period != .all {
            var descriptor = FetchDescriptor<TrackPlayRecord>(
                predicate: #Predicate { $0.statusRaw == processed && $0.observedAt < start })
            descriptor.propertiesToFetch = [\.trackID]
            before = Set(((try? context.fetch(descriptor)) ?? []).map(\.trackID))
        }
        return ListeningStats(plays: plays, heardBefore: before)
    }
}

/// ランキングの種類（集計のページでは5件まで、「すべて表示」で一覧のページ `ListeningStatsRankingPage`）
enum StatsRanking: String, Identifiable, Hashable {
    case artists, songs, albums, walked, new

    var id: Self { self }

    var title: String {
        switch self {
        case .artists: return "アーティスト"
        case .songs: return "曲"
        case .albums: return "アルバム"
        case .walked: return "歩きながら聴いた曲"
        case .new: return "初めて聴いた曲"
        }
    }

    func count(in stats: ListeningStats) -> Int {
        switch self {
        case .artists: return stats.artists.count
        case .songs: return stats.songs.count
        case .albums: return stats.albums.count
        case .walked: return stats.walkedSongs.count
        case .new: return stats.newSongs.count
        }
    }

    func footer(in stats: ListeningStats, period: ListeningStatsPeriod) -> String? {
        switch self {
        case .walked: return "曲が流れていた間に移動した距離の合計"
        case .new: return "\(period.label)より前には記録のない曲（\(stats.newSongs.count)曲）"
        default: return nil
        }
    }
}

/// ホームの「今週よく聴いたアーティスト」から開く、記録した曲の集計のページ。
/// 期間を選び、数字のまとめ・アーティスト・曲・アルバムのランキング・聴く時間帯と曜日・歩きながら聴いた曲・初めて聴いた曲を出す。
/// 期間を切り替えると、数字は桁ごとに入れ替わり、グラフと順位は新しい値へ動いて移る。
/// 曲とアルバムはタップでアルバムのページ、アーティストはタップでアーティストのページへ（長押しでどちらへも）
struct ListeningStatsView: View {
    var onOpenPlayer: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Remembered("period") private var period = ListeningStatsPeriod.week
    @State private var stats: ListeningStats?
    @Remembered("next") private var next: MusicRoute? = nil
    /// 「すべて表示」で開いた一覧
    @Remembered("ranking") private var shownRanking: StatsRanking? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PageHeading("リスニング分析")
                Picker("期間", selection: $period) {
                    ForEach(ListeningStatsPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let stats {
                    if stats.isEmpty {
                        ContentUnavailableView("この期間の記録はありません", systemImage: "music.note.list",
                                               description: Text("曲を聴きながら歩くと集計されます"))
                            .padding(.top, 40)
                            .transition(.opacity)
                    } else {
                        content(stats)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("リスニング分析")
        .hidesBarTitle()
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        .scopedDestination(item: $shownRanking, "ranking") { ranking in
            if let stats {
                ListeningStatsRankingPage(ranking: ranking, stats: stats, period: period, onOpenPlayer: onOpenPlayer)
            }
        }
        .task(id: period) {
            let loaded = ListeningStats.load(period, context: context)
            // 初めて読んだときは動かさず、期間を切り替えたときだけ新しい値へ動かす
            if stats == nil {
                stats = loaded
            } else {
                withAnimation(.snappy(duration: 0.45)) { stats = loaded }
            }
        }
        .task(id: RecordChanges.shared.version) { stats = ListeningStats.load(period, context: context) }
    }

    @ViewBuilder
    private func content(_ stats: ListeningStats) -> some View {
        summary(stats)
        insights(stats)
        section(.artists, stats)
        section(.songs, stats)
        section(.albums, stats)
        timeChart(stats)
        weekdayChart(stats)
        section(.walked, stats)
        if period != .all { section(.new, stats) }
    }

    // MARK: - まとめ

    private func summary(_ stats: ListeningStats) -> some View {
        let hours = Double(stats.listenedMs) / 3_600_000
        let time = hours >= 1 ? (String(format: "%.1f", hours), "時間") : ("\(stats.listenedMs / 60_000)", "分")
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            tile("\(stats.playCount)", "回", "聴いた回数", "play.circle.fill", .pink)
            tile(time.0, time.1, "聴いた時間", "clock.fill", .orange)
            tile("\(stats.uniqueSongs)", "曲", "聴いた曲", "music.note", .purple)
            tile("\(stats.uniqueArtists)", "人", "アーティスト", "music.mic", .indigo)
            tile(distanceValue(stats.distanceMeters), stats.distanceMeters >= 1000 ? "km" : "m", "移動した距離", "figure.walk", .blue)
            tile("\(stats.days)", "日", "聴いた日", "calendar", .green)
        }
    }

    private func distanceValue(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f", meters / 1000) : "\(Int(meters.rounded()))"
    }

    private func tile(_ value: String, _ unit: String, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value).font(.title2.bold()).monospacedDigit()
                    .contentTransition(.numericText())
                Text(unit).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .contentTransition(.interpolate)
            }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 18)
        .accessibilityElement(children: .combine)
    }

    /// 数字から読み取れること（いちばんの曲・アーティストの偏り・よく聴く時間帯・リピート）
    private func insights(_ stats: ListeningStats) -> some View {
        var lines: [(String, String)] = []
        if let artist = stats.artists.first {
            let share = Int((Double(artist.count) / Double(stats.playCount) * 100).rounded())
            lines.append(("crown.fill", "いちばん聴いたのは \(artist.name)（全体の\(share)%）"))
        }
        if stats.uniqueArtists >= 4 {
            let share = Int((stats.topArtistsShare * 100).rounded())
            lines.append(("chart.pie.fill", share >= 60 ? "上位3人で\(share)%。お気に入りを聴き込んでいます"
                                                         : "上位3人で\(share)%。いろいろなアーティストを聴いています"))
        }
        if let hour = stats.hours.indices.max(by: { stats.hours[$0] < stats.hours[$1] }), stats.hours[hour] > 0 {
            lines.append(("clock.fill", "よく聴くのは\(Self.timeOfDay(hour))（\(hour)時台）"))
        }
        if stats.uniqueSongs > 0 {
            let repeatRate = Double(stats.playCount) / Double(stats.uniqueSongs)
            lines.append(("repeat", String(format: "1曲あたり平均%.1f回", repeatRate)))
        }
        return VStack(alignment: .leading, spacing: 10) {
            // 行の種類（アイコン）で見分け、期間を切り替えても同じ行の中で数字だけ入れ替える
            ForEach(lines, id: \.0) { line in
                Label {
                    Text(line.1).contentTransition(.numericText())
                } icon: {
                    Image(systemName: line.0).foregroundStyle(.pink)
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 18)
    }

    private static func timeOfDay(_ hour: Int) -> String {
        switch hour {
        case 5..<10: return "朝"
        case 10..<16: return "昼"
        case 16..<19: return "夕方"
        case 19..<24: return "夜"
        default: return "深夜"
        }
    }

    // MARK: - グラフ

    private func timeChart(_ stats: ListeningStats) -> some View {
        card("時間帯") {
            Chart(Array(stats.hours.enumerated()), id: \.offset) { hour, count in
                BarMark(x: .value("時", hour), y: .value("回数", count))
                    .foregroundStyle(.pink.gradient)
                    .cornerRadius(2)
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let hour = value.as(Int.self) { Text("\(hour)時") } }
                }
            }
            .frame(height: 140)
        }
    }

    private func weekdayChart(_ stats: ListeningStats) -> some View {
        let names = Calendar.current.shortWeekdaySymbols
        return card("曜日") {
            Chart(Array(stats.weekdays.enumerated()), id: \.offset) { day, count in
                BarMark(x: .value("曜日", names[day]), y: .value("回数", count))
                    .foregroundStyle(.orange.gradient)
                    .cornerRadius(3)
            }
            .frame(height: 120)
        }
    }

    // MARK: - ランキング

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            content()
        }
        .padding(16)
        .glassCard(cornerRadius: 22)
    }

    /// 5件まで出し、6件以上あれば「すべて表示」で一覧のページへ
    @ViewBuilder
    private func section(_ ranking: StatsRanking, _ stats: ListeningStats) -> some View {
        let count = ranking.count(in: stats)
        if count > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(ranking.title).font(.title3.bold())
                    Spacer()
                    if count > 5 {
                        Button("すべて表示") { shownRanking = ranking }
                            .font(.subheadline.weight(.semibold))
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                if let footer = ranking.footer(in: stats, period: period) {
                    Text(footer).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16)
                        .contentTransition(.numericText())
                }
                StatsRankingRows(ranking: ranking, stats: stats, limit: 5) { next = $0 }
                    .padding(.bottom, 8)
            }
            .glassCard(cornerRadius: 22)
            .transition(.opacity)
        }
    }
}

/// 「すべて表示」で開く、ランキングの一覧のページ（集計のページで選んでいた期間のまま）
struct ListeningStatsRankingPage: View {
    let ranking: StatsRanking
    let stats: ListeningStats
    let period: ListeningStatsPeriod
    var onOpenPlayer: () -> Void = {}

    @Remembered("next") private var next: MusicRoute? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PageHeading(ranking.title)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                StatsRankingRows(ranking: ranking, stats: stats, limit: nil) { next = $0 }
                    .padding(.vertical, 8)
                    .glassCard(cornerRadius: 22)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(ranking.title)
        .hidesBarTitle()
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
    }

    /// 「7日間・32曲」と、あれば説明
    private var subtitle: String {
        let unit = ranking == .artists ? "人" : ranking == .albums ? "枚" : "曲"
        let head = "\(period.label)・\(ranking.count(in: stats))\(unit)"
        guard let footer = ranking.footer(in: stats, period: period), ranking != .new else { return head }
        return "\(head)。\(footer)"
    }
}

/// ランキングの行（集計のページの5件と、一覧のページの全部で同じものを使う）。limit が nil なら全部
private struct StatsRankingRows: View {
    let ranking: StatsRanking
    let stats: ListeningStats
    let limit: Int?
    let onRoute: (MusicRoute) -> Void

    /// 開こうとしている行（カタログで探している間、行に印を出す）
    @State private var resolving: String?

    var body: some View {
        LazyVStack(spacing: 0) {
            switch ranking {
            case .artists:
                rows(stats.artists) { index, artist in artistRow(artist, rank: index + 1, max: stats.artists[0].count) }
            case .songs:
                rows(stats.songs) { index, song in songRow(song, rank: index + 1, trailing: "\(song.count)回") }
            case .albums:
                rows(stats.albums) { index, album in albumRow(album, rank: index + 1) }
            case .walked:
                rows(stats.walkedSongs) { index, song in
                    songRow(song, rank: index + 1, trailing: TimeText.distance(song.distanceMeters))
                }
            case .new:
                rows(stats.newSongs) { _, song in songRow(song, rank: nil, trailing: "\(song.count)回") }
            }
        }
    }

    private func rows<Item: Identifiable>(_ items: [Item], @ViewBuilder row: @escaping (Int, Item) -> some View) -> some View {
        let shown = limit.map { Array(items.prefix($0)) } ?? items
        return ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
            row(index, item)
            if index < shown.count - 1 { divider }
        }
    }

    private var divider: some View { Divider().padding(.leading, 84) }

    private func rankLabel(_ rank: Int?) -> some View {
        Text(rank.map(String.init) ?? "")
            .font(.headline.monospacedDigit())
            .foregroundStyle(rank.map { $0 <= 3 } == true ? Color.pink : Color.secondary)
            .contentTransition(.numericText())
            .frame(width: 22)
    }

    private func artistRow(_ artist: ListeningStats.ArtistRank, rank: Int, max: Int) -> some View {
        Button { openArtist(name: artist.name, trackID: artist.trackID, key: "artist-\(artist.name)") } label: {
            HStack(spacing: 12) {
                rankLabel(rank)
                StatsArtistPhoto(name: artist.name, trackID: artist.trackID, fallback: artist.artworkURL)
                VStack(alignment: .leading, spacing: 4) {
                    Text(artist.name).font(.body.weight(.semibold)).lineLimit(1)
                    // 1位との比べ
                    GeometryReader { proxy in
                        Capsule().fill(.pink.opacity(0.7))
                            .frame(width: Swift.max(4, proxy.size.width * Double(artist.count) / Double(Swift.max(max, 1))))
                    }
                    .frame(height: 4)
                    Text("\(artist.count)回・\(artist.songCount)曲").font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                trailingIcon(busy: resolving == "artist-\(artist.name)")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("アーティストのページへ")
    }

    private func songRow(_ song: ListeningStats.SongRank, rank: Int?, trailing: String) -> some View {
        let key = "song-\(song.trackID)"
        return Button { openAlbum(title: song.title, artist: song.artist, trackID: song.trackID, key: key) } label: {
            HStack(spacing: 12) {
                rankLabel(rank)
                Artwork(url: song.artworkURL, size: 50, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if resolving == key {
                    ProgressView()
                } else {
                    Text(trailing).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("アルバムへ", systemImage: "square.stack") {
                openAlbum(title: song.title, artist: song.artist, trackID: song.trackID, key: key)
            }
            Button("アーティストへ", systemImage: "music.mic") { openArtist(name: song.artist, trackID: song.trackID, key: key) }
        }
        .accessibilityHint("アルバムのページへ")
    }

    private func albumRow(_ album: ListeningStats.AlbumRank, rank: Int) -> some View {
        let key = "album-\(album.id)"
        return Button { openAlbum(title: nil, artist: album.artist, trackID: album.trackID, key: key, album: album.title) } label: {
            HStack(spacing: 12) {
                rankLabel(rank)
                Artwork(url: album.artworkURL, size: 50, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(album.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if resolving == key {
                    ProgressView()
                } else {
                    Text("\(album.count)回").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("アルバムへ", systemImage: "square.stack") {
                openAlbum(title: nil, artist: album.artist, trackID: album.trackID, key: key, album: album.title)
            }
            Button("アーティストへ", systemImage: "music.mic") { openArtist(name: album.artist, trackID: album.trackID, key: key) }
        }
        .accessibilityHint("アルバムのページへ")
    }

    @ViewBuilder
    private func trailingIcon(busy: Bool) -> some View {
        if busy {
            ProgressView()
        } else {
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// 曲（またはアルバム）のアルバムのページを開く
    private func openAlbum(title: String?, artist: String, trackID: String, key: String, album: String? = nil) {
        guard resolving == nil else { return }
        resolving = key
        Task {
            let route = await StatsCatalogLookup.albumRoute(title: title, artist: artist, trackID: trackID, album: album)
            resolving = nil
            if let route { onRoute(route) } else { TopBanner.shared.error("Apple Musicで見つかりませんでした") }
        }
    }

    /// アーティストのページを開く
    private func openArtist(name: String, trackID: String, key: String) {
        guard resolving == nil else { return }
        resolving = key
        Task {
            let artist = await StatsCatalogLookup.artist(name: name, trackID: trackID)
            resolving = nil
            if let artist { onRoute(.artist(artist)) } else { TopBanner.shared.error("Apple Musicで見つかりませんでした") }
        }
    }
}

/// 記録の曲から、Apple Music のカタログのアルバム・アーティストを探す。
/// Apple Music で記録した曲は ID からたどり、以前の版（Spotify）で記録した曲は、曲名・アルバム名とアーティスト名で探す
@MainActor
enum StatsCatalogLookup {
    private static var artists: [String: ArtistRef] = [:]

    static func albumRoute(title: String?, artist: String, trackID: String, album: String?) async -> MusicRoute? {
        if MusicLinks.isCatalogID(trackID) { return .albumOfTrack(trackID) }
        guard AppleMusicCatalog.isAuthorized else { return nil }
        if let album {
            var request = MusicCatalogSearchRequest(term: "\(album) \(artist)", types: [Album.self])
            request.limit = 10
            let albums = (try? await request.response().albums) ?? []
            let found = albums.first { MusicTextMatching.matches($0.title, album) && MusicTextMatching.matches($0.artistName, artist) }
                ?? albums.first { MusicTextMatching.matches($0.artistName, artist) }
            return found.map { .album($0.id.rawValue) }
        }
        guard let title else { return nil }
        var request = MusicCatalogSearchRequest(term: "\(title) \(artist)", types: [Song.self])
        request.limit = 10
        let songs = (try? await request.response().songs) ?? []
        let found = songs.first { MusicTextMatching.matches($0.title, title) && MusicTextMatching.matches($0.artistName, artist) }
            ?? songs.first { MusicTextMatching.matches($0.artistName, artist) }
        return found.map { .albumOfTrack($0.id.rawValue) }
    }

    static func artist(name: String, trackID: String) async -> ArtistRef? {
        if let cached = artists[name] { return cached }
        var found: ArtistRef?
        if MusicLinks.isCatalogID(trackID) {
            let list = await AppleMusicCatalog.shared.artists(ofTrack: trackID)
            found = list.first { MusicTextMatching.matches($0.name, name) } ?? list.first
        } else if AppleMusicCatalog.isAuthorized {
            var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
            request.limit = 5
            let list = (try? await request.response().artists) ?? []
            found = (list.first { MusicTextMatching.matches($0.name, name) }).map { ArtistRef(id: $0.id.rawValue, name: $0.name) }
        }
        if let found { artists[name] = found }
        return found
    }
}

/// ランキングのアーティストの丸い写真（カタログで見つかれば写真、なければその人の曲のジャケット）。
/// 探している間はスケルトンにして、先にジャケットを出してから写真に変わることがないようにする
private struct StatsArtistPhoto: View {
    let name: String
    let trackID: String
    let fallback: URL?
    /// 探し終えた写真（値が nil なら写真がなかった）。一度探した人は、行を出し直しても探し直さない
    private static var photos: [String: URL?] = [:]
    @State private var photo: URL??

    var body: some View {
        Group {
            if let photo = photo ?? Self.photos[name] {
                Artwork(url: photo ?? fallback, size: 50, cornerRadius: 25)
            } else {
                ArtworkSkeleton()
                    .frame(width: 50, height: 50)
                    .clipShape(Circle())
            }
        }
        .task(id: name) {
            if let known = Self.photos[name] { photo = known; return }
            photo = nil
            // 見つからなかった・読めなかったときはジャケットにする（覚えるのは写真の有無が分かったときだけ）
            guard let artist = await StatsCatalogLookup.artist(name: name, trackID: trackID),
                  let page = try? await AppleMusicCatalog.shared.artistPage(id: artist.id) else {
                if !Task.isCancelled { photo = .some(nil) }
                return
            }
            guard !Task.isCancelled else { return }
            Self.photos[name] = page.imageURL
            photo = .some(page.imageURL)
        }
    }
}
