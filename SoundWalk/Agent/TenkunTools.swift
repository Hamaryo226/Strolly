import Foundation
import MusicKit
import SoundWalkCore
import SwiftData

/// 点くんが記録を調べる（調べた結果を、端末の中の Apple Intelligence のモデルに渡して答えてもらう）。
/// 記録はこの iPhone の中で読むだけで、どこにも送らない
@MainActor
enum TenkunRecords {
    enum Period: String, CaseIterable {
        case today = "今日", yesterday = "昨日", dayBeforeYesterday = "おととい", thisWeek = "今週", lastWeek = "先週", thisMonth = "今月",
             lastMonth = "先月", recent = "最近", all = "全部"

        func range(now: Date = Date()) -> (start: Date, end: Date) {
            var cal = Calendar.current
            cal.firstWeekday = 2   // 週は月曜から
            let today = cal.startOfDay(for: now)
            let week = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? today
            let month = cal.dateInterval(of: .month, for: now)?.start ?? today
            switch self {
            case .today: return (today, .distantFuture)
            case .yesterday: return (cal.date(byAdding: .day, value: -1, to: today)!, today)
            case .dayBeforeYesterday:
                let start = cal.date(byAdding: .day, value: -2, to: today)!
                let end = cal.date(byAdding: .day, value: -1, to: today)!
                return (start, end)
            case .thisWeek: return (week, .distantFuture)
            case .lastWeek: return (cal.date(byAdding: .day, value: -7, to: week)!, week)
            case .thisMonth: return (month, .distantFuture)
            case .lastMonth: return (cal.date(byAdding: .month, value: -1, to: month)!, month)
            case .recent: return (cal.date(byAdding: .day, value: -30, to: now)!, now)
            case .all: return (.distantPast, .distantFuture)
            }
        }
    }

    /// 期間を決める（「2026-11-03」のような日付なら、その1日）
    static func range(period: String?, date: String?) -> (start: Date, end: Date, label: String) {
        if let date, let day = dayFormatter.date(from: date) {
            let start = Calendar.current.startOfDay(for: day)
            return (start, Calendar.current.date(byAdding: .day, value: 1, to: start)!, labelFormatter.string(from: start))
        }
        let p = period.flatMap(Period.init(rawValue:)) ?? .thisWeek
        let r = p.range()
        return (r.start, r.end, p.rawValue)
    }

    private static func playRequest(from start: Date, to end: Date) -> FetchDescriptor<TrackPlayRecord> {
        let processed = TrackPlayStatus.processed.rawValue
        return FetchDescriptor(predicate: #Predicate {
            $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end
        })
    }

    static func plays(from start: Date, to end: Date, limit: Int = 2000) -> [TrackPlayRecord] {
        guard let container = RecordStore.container else { return [] }
        var descriptor = playRequest(from: start, to: end)
        descriptor.sortBy = [SortDescriptor(\.observedAt, order: .reverse)]
        descriptor.fetchLimit = limit
        return (try? container.mainContext.fetch(descriptor)) ?? []
    }

    static func catalogTrackID(for artist: String) -> String? {
        guard let container = RecordStore.container else { return nil }
        let processed = TrackPlayStatus.processed.rawValue
        var request = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.artist == artist },
            sortBy: [SortDescriptor(\.observedAt, order: .reverse)]
        )
        request.propertiesToFetch = [\.trackID]
        request.fetchLimit = 20
        return (try? container.mainContext.fetch(request))?.lazy.map(\.trackID).first(where: MusicLinks.isCatalogID)
    }

    struct Window: Equatable {
        let start: Date
        let end: Date
        let label: String

        init(start: Date, end: Date, label: String) {
            self.start = start
            self.end = end
            self.label = label
        }

        init(_ period: Period, now: Date) {
            let range = period.range(now: now)
            self.init(start: range.start, end: range.end, label: period == .recent ? "直近30日" : period.rawValue)
        }
    }

    struct Question: Equatable {
        enum Kind { case distance, topArtists }

        let kind: Kind
        let window: Window

        var subject: String {
            switch kind {
            case .distance: "\(window.label)の移動距離"
            case .topArtists: "\(window.label)のよく聴いたアーティスト"
            }
        }
    }

    /// 調べる期間と、知りたい記録を別々に読み取る。
    static func question(for input: String, previousQuestion: String? = nil, previousIntent: String? = nil,
                         now: Date = Date()) -> Question? {
        let punctuation = CharacterSet(charactersIn: "。？！?!、,").union(.whitespacesAndNewlines)
        var text = input.folding(options: .widthInsensitive, locale: nil).trimmingCharacters(in: punctuation)
        let firstPerson = #/(?:私|わたし|僕|ぼく|自分|俺)(?:が|は|の)\s*/#
        if let match = text.prefixMatch(of: firstPerson) { text = String(text[match.range.upperBound...]) }

        let window = consumeWindow(from: &text, now: now)
        text = text.trimmingCharacters(in: punctuation)
        if let match = text.prefixMatch(of: firstPerson) { text = String(text[match.range.upperBound...]) }

        if let window, text.isEmpty || text.wholeMatch(of: #/(?:どうだった|どうですか|教えて(?:ください)?)/#) != nil {
            // 直前のユーザーの質問か、アプリが記録した集計内容だけを引き継ぐ。
            let previous = [previousQuestion, previousIntent].compactMap { $0 }
                .compactMap { question(for: $0, now: now) }.first
            return previous.map { Question(kind: $0.kind, window: window) }
        }

        if isArtistHistory(text) {
            return Question(kind: .topArtists, window: window ?? Window(.recent, now: now))
        }
        if let window, isDistanceQuestion(text) {
            return Question(kind: .distance, window: window)
        }
        return nil
    }

    private static func isArtistHistory(_ text: String) -> Bool {
        let artist = #/(?:(?:一番|いちばん|最も|もっとも|よく|良く|頻繁に)\s*)*(?:(?:聴|聞|き)(?:く|いた|いてい?[たる])|再生(?:する|した|してい?[たる]))\s*(?:アーティスト|アーチスト|歌手|バンド|ミュージシャン)(?:名|一覧|ランキング)?(?:って|は|を)?\s*(?:誰(?:ですか|かな|だっけ)?|だれ(?:ですか|かな|だっけ)?|教えて(?:ください|ほしい)?|知りたい|一覧|ランキング)?/#
        let who = #/(?:(?:誰|だれ|どの(?:アーティスト|歌手))(?:の曲)?を?|(?:アーティスト|歌手)は?(?:誰|だれ)を?)\s*(?:一番|いちばん|よく|良く)?\s*(?:聴|聞|き)(?:く|いた|いてい?[たる])(?:の|かな|っけ)?/#
        let whoAfter = #/(?:(?:一番|いちばん|最も|もっとも|よく|良く)\s*)+(?:聴|聞|き)(?:く|いた|いてい?[たる])の(?:は|って)?\s*(?:誰|だれ)(?:ですか|かな|だっけ)?/#
        let top = #/(?:トップ(?:の)?(?:アーティスト|歌手)|(?:アーティスト|歌手)(?:の)?(?:再生)?ランキング)(?:って|は|を)?\s*(?:誰|だれ|教えて(?:ください)?)?/#
        return text.wholeMatch(of: artist) != nil || text.wholeMatch(of: who) != nil
            || text.wholeMatch(of: whoAfter) != nil || text.wholeMatch(of: top) != nil
    }

    private static func isDistanceQuestion(_ text: String) -> Bool {
        let moved = #/(?:どのくらい|どれくらい|どのぐらい|どれぐらい|どれだけ|どの程度|何キロ(?:メートル)?|何[kK][mM]|何メートル)(?:の距離を)?\s*移動(?:した|してい?[たる]|しました|していました|しています)(?:の|かな|っけ|んだっけ|か)?/#
        let distance = #/(?:総)?移動(?:した)?距離(?:は|を)?\s*(?:(?:どのくらい|どれくらい)(?:だった|ですか)?|教えて(?:ください)?|知りたい)?/#
        return text.wholeMatch(of: moved) != nil || text.wholeMatch(of: distance) != nil
    }

    private static func consumeWindow(from text: inout String, now: Date) -> Window? {
        let named = #/(今日|きょう|昨日|きのう|一昨日|おととい|おとつい|今週|先々週|先週|今月|先々月|先月|最近|全部)(?:って|は|の|も)?\s*/#
        if let match = text.prefixMatch(of: named) {
            let label: String
            switch String(match.1) {
            case "きょう": label = "今日"
            case "きのう": label = "昨日"
            case "一昨日", "おとつい": label = "おととい"
            default: label = String(match.1)
            }
            text = String(text[match.range.upperBound...])
            if label == "先々週" || label == "先々月" {
                let unit: Calendar.Component = label == "先々週" ? .weekOfYear : .month
                let period: Period = label == "先々週" ? .lastWeek : .lastMonth
                guard let earlier = Calendar.current.date(byAdding: unit, value: -1, to: now) else { return nil }
                let range = period.range(now: earlier)
                return Window(start: range.start, end: range.end, label: label)
            }
            guard let period = Period(rawValue: label) else { return nil }
            return Window(period, now: now)
        }

        let calendar = Calendar(identifier: .gregorian)
        if let query = TenkunReleaseYears.parse(text, now: now) {
            let start = query.years.first.flatMap { calendar.date(from: DateComponents(year: $0, month: 1, day: 1)) } ?? .distantPast
            let end = query.years.last.flatMap { calendar.date(from: DateComponents(year: $0 + 1, month: 1, day: 1)) } ?? .distantFuture
            text = query.subject
            return Window(start: start, end: end, label: query.years.label)
        }
        let relative = #/([0-9一二三四五六七八九十]{1,4})(日|週間)前(?:って|は|の|も)?\s*/#
        if let match = text.prefixMatch(of: relative), let count = periodNumber(String(match.1)) {
            let unit = String(match.2)
            let offset = unit == "週間" ? count * 7 : count
            let today = calendar.startOfDay(for: now)
            guard let start = calendar.date(byAdding: .day, value: -offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            text = String(text[match.range.upperBound...])
            return Window(start: start, end: end, label: "\(count)\(unit)前")
        }

        let rolling = #/(過去|直近|ここ)([0-9一二三四五六七八九十]{1,4})(日間?|週間)(?:って|は|の|も)?\s*/#
        if let match = text.prefixMatch(of: rolling), let count = periodNumber(String(match.2)) {
            let unit = String(match.3) == "週間" ? "週間" : "日"
            let days = unit == "週間" ? count * 7 : count
            guard let start = calendar.date(byAdding: .day, value: -days, to: now) else { return nil }
            text = String(text[match.range.upperBound...])
            return Window(start: start, end: now, label: "直近\(count)\(unit)")
        }

        let iso = #/([0-9]{4})-([0-9]{1,2})-([0-9]{1,2})(?:って|は|の|も)?\s*/#
        let japanese = #/(?:(?:([0-9]{4})年))?([0-9]{1,2})月([0-9]{1,2})日(?:って|は|の|も)?\s*/#
        let date: (year: Int?, month: Int?, day: Int?, end: String.Index)
        if let match = text.prefixMatch(of: iso) {
            date = (Int(match.1), Int(match.2), Int(match.3), match.range.upperBound)
        } else if let match = text.prefixMatch(of: japanese) {
            date = (match.1.flatMap { Int($0) }, Int(match.2), Int(match.3), match.range.upperBound)
        } else {
            return nil
        }

        guard let month = date.month, let day = date.day else { return nil }
        var year = date.year ?? calendar.component(.year, from: now)
        if date.year == nil {
            let current = calendar.dateComponents([.month, .day], from: now)
            if (month, day) > (current.month ?? 0, current.day ?? 0) { year -= 1 }
        }
        guard (1...9999).contains(year),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.year, from: start) == year,
              calendar.component(.month, from: start) == month,
              calendar.component(.day, from: start) == day,
              let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
        text = String(text[date.end...])
        return Window(start: start, end: end, label: "\(year)年\(month)月\(day)日")
    }

    nonisolated static func periodNumber(_ text: String) -> Int? {
        if let number = Int(text) { return (1...3650).contains(number) ? number : nil }
        let digits = "一二三四五六七八九"
        func digit(_ part: Substring) -> Int? {
            guard part.count == 1, let char = part.first, let index = digits.firstIndex(of: char) else { return nil }
            return digits.distance(from: digits.startIndex, to: index) + 1
        }
        let parts = text.split(separator: "十", omittingEmptySubsequences: false)
        if parts.count == 1 { return digit(parts[0]) }
        guard parts.count == 2, let tens = parts[0].isEmpty ? 1 : digit(parts[0]),
              let ones = parts[1].isEmpty ? 0 : digit(parts[1]) else { return nil }
        return tens * 10 + ones
    }

    enum Answer {
        case text(String)
        case artists([String])
    }

    static func reply(to question: Question) -> Answer {
        let window = question.window
        var request = playRequest(from: window.start, to: window.end)
        request.propertiesToFetch = question.kind == .topArtists ? [\.artist] : [\.distanceMeters]
        guard let container = RecordStore.container,
              let records = try? container.mainContext.fetch(request) else {
            let kind = question.kind == .topArtists ? "再生" : "移動"
            return .text("今は\(window.label)の\(kind)記録を読み込めなかったよ。")
        }

        switch question.kind {
        case .topArtists:
            var counts: [String: Int] = [:]
            for record in records {
                let name = record.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { counts[name, default: 0] += 1 }
            }
            guard !counts.isEmpty else { return .text("\(window.label)は、アーティストを集計できる再生記録がなかったよ。") }
            let ranked = counts.sorted { left, right in
                left.value == right.value ? left.key < right.key : left.value > right.value
            }
            return .artists(ranked.prefix(3).map(\.key))

        case .distance:
            let distances = records.compactMap(\.distanceMeters).filter { $0.isFinite && $0 >= 0 }
            guard !distances.isEmpty else { return .text("\(window.label)は、移動距離を確認できる記録がなかったよ。") }
            let meters = distances.reduce(0, +)
            return .text("\(window.label)、音楽を聴いている間に記録した移動距離は\(distanceText(meters))だよ。")
        }
    }

    /// 期間の集計（曲数・距離・よく聴いたアーティストと曲・よく聴いた場所）
    static func summary(period: String?, date: String?) -> String {
        let r = range(period: period, date: date)
        let plays = plays(from: r.start, to: r.end)
        guard !plays.isEmpty else { return "\(r.label)の記録はありません。" }
        let meters = plays.compactMap(\.distanceMeters).reduce(0, +)
        var lines = ["期間: \(r.label)", "記録した曲: \(plays.count)曲", "曲を聴きながら移動した距離: \(distanceText(meters))"]
        let artists = Dictionary(grouping: plays, by: \.artist).filter { !$0.key.isEmpty }
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(5)
        lines.append("よく聴いたアーティスト: " + artists.map { "\($0.key)（\($0.value.count)曲）" }.joined(separator: "、"))
        let songs = Dictionary(grouping: plays, by: { "「\($0.title)」\($0.artist)" })
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(5)
        lines.append("よく聴いた曲: " + songs.map { "\($0.key)（\($0.value.count)回）" }.joined(separator: "、"))
        // 場所の名前はルートを読むので重い。新しい60曲から
        let places = Dictionary(grouping: plays.prefix(60).compactMap { PlaceNames.cached(for: $0) }, by: { $0 })
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.prefix(3)
        if !places.isEmpty {
            lines.append("よく聴いた場所: " + places.map { "\($0.key)（\($0.value.count)曲）" }.joined(separator: "、"))
        }
        if let latest = plays.first {
            lines.append("最後に記録した曲: \(describe(latest))")
        }
        return lines.joined(separator: "\n")
    }

    /// 曲名・アーティスト・アルバムに言葉を含む曲（新しい順に10曲）。言葉がなければ期間の曲を新しい順に
    static func search(keyword: String?, period: String?, date: String?) -> String {
        let r = range(period: period ?? (date == nil ? "全部" : nil), date: date)
        let all = plays(from: r.start, to: r.end)
        let word = keyword?.trimmingCharacters(in: .whitespaces) ?? ""
        let hits = word.isEmpty ? all : all.filter {
            MusicTextMatching.matches($0.artist, word) || $0.title.localizedCaseInsensitiveContains(word)
                || $0.artist.localizedCaseInsensitiveContains(word) || ($0.album ?? "").localizedCaseInsensitiveContains(word)
        }
        guard !hits.isEmpty else { return "\(r.label)の記録に「\(word)」に当てはまる曲はありません。" }
        var lines = ["\(r.label)の記録で見つかった曲: \(hits.count)曲（新しい順）"]
        lines += hits.prefix(10).map { "- " + describe($0) }
        return lines.joined(separator: "\n")
    }

    /// 調べた記録の曲（点くんの「調べたこと」に出す。同じ曲は1つに、5曲まで）
    static func sources(period: String?, date: String?, keyword: String?) -> [TenkunMemory.Source] {
        let r = range(period: period, date: date)
        let word = keyword ?? ""
        var seen = Set<String>()
        return plays(from: r.start, to: r.end, limit: 400).filter {
            word.isEmpty || MusicTextMatching.matches($0.artist, word) || $0.title.localizedCaseInsensitiveContains(word)
                || $0.artist.localizedCaseInsensitiveContains(word) || ($0.album ?? "").localizedCaseInsensitiveContains(word)
        }
        .filter { seen.insert($0.trackID).inserted }
        .prefix(5)
        .map { TenkunMemory.Source(name: $0.title, artworkURL: $0.artworkURL) }
    }

    private static func describe(_ play: TrackPlayRecord) -> String {
        var text = "\(whenFormatter.string(from: play.observedAt)) 「\(play.title)」\(play.artist)"
        if let place = PlaceNames.cached(for: play) { text += "、場所: \(place)" }
        if let m = play.distanceMeters, m >= 10 { text += "、\(distanceText(m))移動" }
        return text
    }

    private static func distanceText(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1fkm", meters / 1000) : "\(Int(meters.rounded()))m"
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    static let labelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy年M月d日（E）"
        return f
    }()
    private static let whenFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "M月d日（E）H:mm"
        return f
    }()
}


enum TenkunIdolScope: String {
    case any = "アイドル"
    case japan = "日本のアイドル"
    case korea = "韓国のアイドル"

    // ストアのジャンルや曲の言語では活動地域を判別できないため、確認したアーティストのカタログ ID を使う。
    private static let japaneseArtists = [
        "1772019148", // Snow Man
        "1758080234", // なにわ男子
        "1500272115", // JO1
        "571990937",  // 乃木坂46
        "1273762750", // =LOVE
        "1617607581", // FRUITS ZIPPER
    ]
    private static let koreanArtists = [
        "999644772",  // SEVENTEEN
        "1304823362", // Stray Kids
        "1203816887", // TWICE
        "1594159996", // IVE
        "1734551937", // ILLIT
        "1616740364", // LE SSERAFIM
    ]

    var artistIDs: [String] {
        switch self {
        case .any: Self.japaneseArtists + Self.koreanArtists
        case .japan: Self.japaneseArtists
        case .korea: Self.koreanArtists
        }
    }

    var historicalArtistIDs: [String] {
        let japan = ["292706922", "207350119"] // AKB48、モーニング娘。
        let korea = ["357463500", "433371033"] // 少女時代、SHINee
        switch self {
        case .any: return artistIDs + japan + korea
        case .japan: return artistIDs + japan
        case .korea: return artistIDs + korea
        }
    }
}

/// 点くんが Apple Music のカタログで調べる（公式の MusicKit だけを使う）。
/// 端末の中のモデルは音楽の知識が少なく、作り話をしやすいので、事実はここで調べてからモデルに渡す
enum TenkunCatalog {
    static var isAuthorized: Bool { MusicAuthorization.currentStatus == .authorized }

    // MARK: - アーティスト

    /// 名前に合うアーティスト（似たアーティスト・代表曲・最新作も読む）
    static func artist(named term: String) async -> Artist? {
        var search = MusicCatalogSearchRequest(term: term, types: [Artist.self])
        search.limit = 3
        guard let found = try? await search.response().artists,
              let first = found.first(where: { MusicTextMatching.matches($0.name, term) }) ?? found.first else { return nil }
        return try? await first.with([.topSongs, .latestRelease, .similarArtists])
    }

    struct ArtistLink {
        let artist: ArtistRef
        let artworkURL: URL?
    }

    /// 履歴に残っている名前と一致するアーティストの、一覧に必要な情報だけを読む。
    static func artistLink(named name: String) async -> ArtistLink? {
        guard isAuthorized else { return nil }
        let key = MusicTextMatching.normalized(name)
        guard !key.isEmpty else { return nil }
        var request = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        request.limit = 8
        let results = try? await request.response().artists
        let matches = (results ?? []).filter { MusicTextMatching.normalized($0.name) == key }
        let artist: Artist
        if let match = matches.first, Set(matches.map(\.id)).count == 1 {
            artist = match
        } else {
            // 同名候補を選びきれないときは、実際に聴いた曲のクレジットで確認する。
            guard let trackID = await TenkunRecords.catalogTrackID(for: name),
                  var song = try? await AppleMusicCatalog.shared.song(id: trackID) else { return nil }
            if song.artists == nil, let detailed = try? await song.with([.artists]) { song = detailed }
            let credits = (song.artists ?? []).filter { MusicTextMatching.normalized($0.name) == key }
            guard let credit = credits.first, Set(credits.map(\.id)).count == 1 else { return nil }
            artist = credit
        }
        return ArtistLink(artist: ArtistRef(id: artist.id.rawValue, name: artist.name),
                          artworkURL: artist.artwork?.url(width: 160, height: 160))
    }

    /// 人気曲とシングル表題曲を外して、複数のアルバムから曲を選ぶ。
    static func deepCuts(named name: String, years: TenkunReleaseYears? = nil) async -> (artist: Artist, songs: [Song])? {
        var search = MusicCatalogSearchRequest(term: name, types: [Artist.self])
        search.limit = 5
        let key = MusicTextMatching.normalized(name)
        guard !key.isEmpty, let artists = try? await search.response().artists,
              let match = artists.first(where: { MusicTextMatching.normalized($0.name) == key }),
              let artist = try? await match.with([.topSongs, .fullAlbums, .singles]),
              let top = artist.topSongs else { return nil }

        async let singles = releases(from: artist.singles)
        let albums = await releases(from: artist.fullAlbums).filter { album in
            album.isSingle != true && album.isCompilation != true && album.trackCount > 1
                && (years.map { $0.contains(album.releaseDate) } ?? true)
        }.sorted { ($0.releaseDate ?? .distantPast) < ($1.releaseDate ?? .distantPast) }

        // 作品が多い場合は発売順の全体から間隔を空けて読む。
        let count = min(albums.count, 6)
        let sampled = (0..<count).map { index in
            albums[index * (albums.count - 1) / max(1, count - 1)]
        }
        let groups = await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, album) in sampled.enumerated() {
                group.addTask {
                    let tracks = (try? await album.with([.tracks]))?.tracks ?? []
                    let songs = tracks.compactMap { track -> Song? in
                        guard case .song(let song) = track,
                              years.map({ $0.contains(song.releaseDate) }) ?? true else { return nil }
                        return song
                    }
                    return (index, songs)
                }
            }
            var result = [[Song]](repeating: [], count: sampled.count)
            for await (index, songs) in group { result[index] = songs }
            return result
        }
        let songs = selectDeepCuts(from: groups, artist: artist.name, top: Array(top),
                                  singleTitles: await singles.map(\.title))
        return (artist, songs)
    }

    private static func releases(from initial: MusicItemCollection<Album>?) async -> [Album] {
        guard var batch = initial else { return [] }
        var all = Array(batch)
        for _ in 0..<3 {
            guard batch.hasNextBatch, let next = try? await batch.nextBatch() else { break }
            all.append(contentsOf: next)
            batch = next
        }
        var seen = Set<MusicItemID>()
        return all.filter { seen.insert($0.id).inserted }
    }

    private static func deepCutTitleKey(_ title: String) -> String {
        let name = title.replacingOccurrences(of: #"\s+[-–—]\s+(?:Single|EP)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return MusicTextMatching.normalized(name)
    }

    static func selectDeepCuts(from groups: [[Song]], artist: String, top: [Song], singleTitles: [String]) -> [Song] {
        let artistKey = MusicTextMatching.normalized(artist)
        var titles = Set(top.map { deepCutTitleKey($0.title) })
        for single in singleTitles {
            titles.insert(deepCutTitleKey(single))
            // ダブルA面の発売名にも対応する。
            let parts = single.components(separatedBy: CharacterSet(charactersIn: "/／"))
            if parts.count > 1 { titles.formUnion(parts.map(deepCutTitleKey)) }
        }
        var ids = Set(top.map(\.id))
        var recordings = Set(top.compactMap(\.isrc))
        var queues = groups.map { $0.shuffled()[...] }
        var picked: [Song] = []
        while picked.count < 12, queues.contains(where: { !$0.isEmpty }) {
            for index in queues.indices where picked.count < 12 {
                while let song = queues[index].popFirst() {
                    let title = deepCutTitleKey(song.title)
                    guard song.playParameters != nil, !title.isEmpty,
                          MusicTextMatching.normalized(song.artistName) == artistKey,
                          !ids.contains(song.id), !titles.contains(title),
                          song.isrc.map({ !recordings.contains($0) }) ?? true else { continue }
                    titles.insert(title)
                    ids.insert(song.id)
                    if let isrc = song.isrc { recordings.insert(isrc) }
                    picked.append(song)
                    break
                }
            }
        }
        return picked
    }

    /// アーティストについて分かること（モデルに渡す文）
    static func facts(about artist: Artist) -> String {
        var lines = ["アーティスト: \(artist.name)"]
        let genres = (artist.genreNames ?? []).filter { $0 != "ミュージック" && $0 != "Music" }
        if !genres.isEmpty { lines.append("ジャンル: " + genres.joined(separator: "、")) }
        if let notes = artist.editorialNotes?.short ?? artist.editorialNotes?.standard {
            lines.append("紹介: " + String(plain(notes).prefix(300)))
        }
        if let songs = artist.topSongs, !songs.isEmpty {
            lines.append("代表曲: " + songs.prefix(5).map { song in
                "「\(song.title)」" + (song.releaseDate.map { "（\(Calendar.current.component(.year, from: $0))年）" } ?? "")
            }.joined(separator: "、"))
        }
        if let latest = artist.latestRelease {
            let date = latest.releaseDate.map { dateFormatter.string(from: $0) } ?? "日付不明"
            lines.append("最新作: 「\(latest.title)」（\(date)）")
        }
        if let similar = artist.similarArtists, !similar.isEmpty {
            lines.append("似たアーティスト: " + similar.prefix(5).map(\.name).joined(separator: "、"))
        }
        return lines.joined(separator: "\n")
    }

    static func source(_ artist: Artist) -> TenkunMemory.Source {
        .init(name: artist.name, artworkURL: artist.artwork?.url(width: 80, height: 80), url: artist.url)
    }

    /// アーティストに似た曲（似たアーティスト5人の人気の曲を2曲ずつと、本人の曲を2曲。交互に並べる）
    static func songs(similarTo artist: Artist, count: Int = 12) async -> (songs: [Song], similar: [Artist]) {
        let similar = Array((artist.similarArtists ?? []).prefix(5))
        let groups = await withTaskGroup(of: (Int, [Song]).self) { group in
            for (i, a) in similar.enumerated() {
                group.addTask {
                    if let top = a.topSongs { return (i, Array(top)) }
                    let loaded = try? await a.with([.topSongs])
                    return (i, Array(loaded?.topSongs ?? []))
                }
            }
            var all = [[Song]](repeating: [], count: similar.count)
            for await (i, songs) in group { all[i] = Array(songs.shuffled().prefix(2)) }
            return all
        }
        let own = Array((artist.topSongs ?? []).shuffled().prefix(2))
        return (interleave(groups + [own], count: count), similar)
    }

    // MARK: - 曲

    /// 曲名（とアーティスト名）に合う曲。ライブやリミックスより元の曲を選ぶ
    static func song(title: String, artist: String?, requireTitleMatch: Bool = false,
                     years: TenkunReleaseYears? = nil) async -> Song? {
        var search = MusicCatalogSearchRequest(term: [title, artist ?? ""].joined(separator: " ").trimmingCharacters(in: .whitespaces),
                                               types: [Song.self])
        search.limit = 10
        let songs = ((try? await search.response().songs).map(Array.init) ?? []).filter { song in
            guard let years else { return true }
            return isPlayable(song, releasedIn: years)
                && (artist.map { MusicTextMatching.normalized(song.artistName) == MusicTextMatching.normalized($0) } ?? true)
        }
        return bestMatch(songs, title: title, artist: artist ?? "") ?? (requireTitleMatch || artist == nil ? nil : songs.first)
    }

    /// 曲について分かること（モデルに渡す文）
    static func facts(about song: Song) -> String {
        var parts = ["「\(song.title)」\(song.artistName)"]
        if let album = song.albumTitle { parts.append("アルバム: \(album)") }
        if let date = song.releaseDate { parts.append("発売: \(dateFormatter.string(from: date))") }
        let genres = song.genreNames.filter { $0 != "ミュージック" && $0 != "Music" }
        if !genres.isEmpty { parts.append("ジャンル: " + genres.joined(separator: "、")) }
        if let duration = song.duration { parts.append("長さ: \(Int(duration) / 60)分\(Int(duration) % 60)秒") }
        return parts.joined(separator: "、")
    }

    static func source(_ song: Song) -> TenkunMemory.Source {
        .init(name: "\(song.title) - \(song.artistName)", artworkURL: song.artwork?.url(width: 80, height: 80), url: song.url)
    }

    static func trackInfo(_ song: Song) -> TrackInfo {
        TrackInfo(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle,
                  durationMs: Int((song.duration ?? 0) * 1000), artworkURL: song.artwork?.url(width: 300, height: 300))
    }

    // MARK: - 気分・場面

    static func idolSongs(in scope: TenkunIdolScope, count: Int, years: TenkunReleaseYears? = nil) async -> [Song] {
        let ids = years == nil ? scope.artistIDs : scope.historicalArtistIDs
        var request = MusicCatalogResourceRequest<Artist>(matching: \.id, memberOf: ids.map { MusicItemID($0) })
        request.properties = [.topSongs]
        guard let artists = try? await request.response().items else { return [] }
        let groups = await withTaskGroup(of: [Song].self) { group in
            for artist in artists {
                group.addTask {
                    if let years { return await releasedSongs(by: artist, years: years, count: 2) }
                    let top: MusicItemCollection<Song>?
                    if let loaded = artist.topSongs {
                        top = loaded
                    } else {
                        top = (try? await artist.with([.topSongs]))?.topSongs
                    }
                    let playable = (top ?? []).filter { song in
                        song.playParameters != nil && MusicLinks.isCatalogID(song.id.rawValue)
                            && song.artistName.compare(artist.name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
                    }
                    return interleave([playable.shuffled()], count: 2)
                }
            }
            var groups: [[Song]] = []
            for await songs in group where !songs.isEmpty { groups.append(songs) }
            return groups
        }
        return interleave(groups.shuffled(), count: count)
    }

    /// 人気曲で不足するときは、指定年のシングルとアルバムを調べる。
    static func releasedSongs(by artist: Artist, years: TenkunReleaseYears, count: Int) async -> [Song] {
        let matches: (Song) -> Bool = { song in
            isPlayable(song, releasedIn: years)
                && song.artistName.compare(artist.name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
        }
        let top = (artist.topSongs ?? []).filter(matches)
        let popular = interleave([top], count: count)
        guard popular.count < count, !Task.isCancelled,
              let detailed = try? await artist.with([.fullAlbums, .singles]) else { return popular }

        async let albums = releases(from: detailed.fullAlbums)
        async let singles = releases(from: detailed.singles)
        let available = await (albums + singles).filter { years.contains($0.releaseDate) }
        var seen = Set<MusicItemID>()
        let releases = available.filter { seen.insert($0.id).inserted }
        let sampleCount = min(releases.count, count <= 3 ? 3 : 8)
        let sample = (0..<sampleCount).map { releases[$0 * (releases.count - 1) / max(1, sampleCount - 1)] }
        let groups = await withTaskGroup(of: [Song].self) { group in
            for album in sample {
                group.addTask {
                    let tracks = (try? await album.with([.tracks]))?.tracks ?? []
                    return tracks.compactMap { if case .song(let song) = $0 { song } else { nil } }.filter(matches)
                }
            }
            var groups: [[Song]] = []
            for await songs in group where !songs.isEmpty { groups.append(songs) }
            return groups
        }
        return interleave([popular] + groups, count: count)
    }

    static func releasedSongs(theme: String, years: TenkunReleaseYears, count: Int) async -> [Song] {
        let anchor = years.last ?? years.first ?? Calendar.current.component(.year, from: Date())
        let genre = TenkunReleaseGenre.named(theme)
        let name = genre?.rawValue ?? theme
        let queries = name.isEmpty ? ["邦楽 ヒッツ \(anchor)年", "ポップ ヒッツ \(anchor)年"]
            : ["\(name) \(anchor)年", name]
        let genreKeys = Set(genre?.names.map(MusicTextMatching.normalized) ?? [])
        let genreMatches: @Sendable (Song) -> Bool = { song in
            genreKeys.isEmpty || song.genreNames.contains { genreKeys.contains(MusicTextMatching.normalized($0)) }
        }
        let pools = await withTaskGroup(of: [Song].self) { group in
            for query in queries {
                group.addTask {
                    var request = MusicCatalogSearchRequest(term: query, types: [Playlist.self, Song.self])
                    request.limit = 15
                    guard let found = try? await request.response() else { return [] }
                    var songs: [Song] = []
                    for playlist in found.playlists.prefix(3) {
                        let tracks = (try? await playlist.with([.tracks]))?.tracks ?? []
                        let playlistKey = MusicTextMatching.normalized(playlist.name)
                        let matchesPlaylist = genreKeys.contains { playlistKey.contains($0) }
                        songs += tracks.compactMap { if case .song(let song) = $0 { song } else { nil } }
                            .filter { isPlayable($0, releasedIn: years) && (matchesPlaylist || genreMatches($0)) }
                        if songs.count >= count { break }
                    }
                    return songs + found.songs.filter { isPlayable($0, releasedIn: years) && genreMatches($0) }
                }
            }
            var pools: [[Song]] = []
            for await songs in group where !songs.isEmpty { pools.append(songs) }
            return pools
        }
        return interleave(pools, count: count)
    }

    private static func isPlayable(_ song: Song, releasedIn years: TenkunReleaseYears) -> Bool {
        song.playParameters != nil && MusicLinks.isCatalogID(song.id.rawValue) && years.contains(song.releaseDate)
    }

    static func focusSongs(count: Int) async -> [Song] {
        let ids = [
            "pl.dbd712beded846dca273d5d3259d28aa", // ピュア・フォーカス
            "pl.84f88d0ece474117b4e6e5484f84c4f2", // 作業用BGM
            "pl.f54198ad42404535be13eabf3835fb22", // BEATstrumentals
        ]
        let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, memberOf: ids.map { MusicItemID($0) })
        guard let playlists = try? await request.response().items else { return [] }
        let groups = await withTaskGroup(of: [Song].self) { group in
            for playlist in playlists {
                group.addTask {
                    let tracks = (try? await playlist.with([.tracks]))?.tracks
                    return (tracks ?? []).compactMap { track -> Song? in
                        guard case .song(let song) = track, song.playParameters != nil,
                              MusicLinks.isCatalogID(song.id.rawValue) else { return nil }
                        return song
                    }.shuffled()
                }
            }
            var groups: [[Song]] = []
            for await songs in group where !songs.isEmpty { groups.append(songs) }
            return groups
        }
        return interleave(groups.shuffled(), count: count)
    }

    /// 気分や場面に合う曲（Apple Music のプレイリストから。いろいろなアーティストが入ったものを選び、同じアーティストは2曲まで）
    static func songs(forMood mood: String, count: Int = 12) async -> (songs: [Song], playlist: String?) {
        var search = MusicCatalogSearchRequest(term: mood, types: [Playlist.self])
        search.limit = 10
        guard let found = try? await search.response().playlists else { return ([], nil) }
        let ordered = found.filter { $0.curatorName?.hasPrefix("Apple Music") == true }
            + found.filter { $0.curatorName?.hasPrefix("Apple Music") != true }
        for playlist in ordered.prefix(4) {
            guard let loaded = try? await playlist.with([.tracks]), let items = loaded.tracks else { continue }
            let songs: [Song] = items.compactMap { if case .song(let song) = $0 { song } else { nil } }
            guard Set(songs.map(\.artistName)).count >= 6 else { continue }
            var perArtist: [String: Int] = [:]
            var picked: [Song] = []
            for song in songs.shuffled() where perArtist[song.artistName, default: 0] < 2 {
                perArtist[song.artistName, default: 0] += 1
                picked.append(song)
                if picked.count >= count { break }
            }
            if picked.count >= 5 { return (picked, playlist.name) }
        }
        return ([], nil)
    }

    // MARK: - 下ごしらえ

    /// それぞれから順に1曲ずつ取る（同じ曲は1つに）
    static func interleave(_ groups: [[Song]], count: Int) -> [Song] {
        var result: [Song] = []
        var seen = Set<String>()
        var queues = groups.map { $0[...] }
        while result.count < count, queues.contains(where: { !$0.isEmpty }) {
            for i in queues.indices where result.count < count {
                guard let song = queues[i].popFirst() else { continue }
                let key = MusicTextMatching.normalized(song.title) + "|" + MusicTextMatching.normalized(song.artistName)
                if seen.insert(key).inserted { result.append(song) }
            }
        }
        return result
    }

    /// 見つかった曲から、挙げられた曲にいちばん近いものを選ぶ。曲名が合うことは必ず。
    /// 日本のストアではアーティスト名がカタカナで返ることがある（Miles Davis → マイルス・デイヴィス）ので、
    /// アーティスト名は合えば優先するだけにする（探す言葉にアーティスト名を入れているので、上位の曲はたいてい本人）。
    /// ライブやリミックスより、元の曲（曲名がそのまま同じもの）を選ぶ
    static func bestMatch(_ songs: [Song], title wantedTitle: String, artist: String) -> Song? {
        let wanted = MusicTextMatching.normalized(wantedTitle)
        var best: (song: Song, score: Int)?
        for (rank, song) in songs.enumerated() {
            let title = MusicTextMatching.normalized(song.title)
            let base = MusicTextMatching.normalized(baseTitle(song.title))
            guard !wanted.isEmpty, base == wanted || title == wanted || title.hasPrefix(wanted) else { continue }
            var score = 10 - rank
            if title == wanted { score += 30 } else if base == wanted { score += 15 }
            if !artist.isEmpty && MusicTextMatching.matches(song.artistName, artist) { score += 40 }
            if best == nil || score > best!.score { best = (song, score) }
        }
        return best?.song
    }

    /// 「曲名 (Live …)」「曲名 - Remastered」のような添え書きを外した曲名
    private static func baseTitle(_ title: String) -> String {
        var t = title
        if let r = t.range(of: " (") ?? t.range(of: " [") ?? t.range(of: "（") { t = String(t[..<r.lowerBound]) }
        if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
        return t
    }

    /// 紹介文の HTML の印を外す
    private static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ja_JP")
        f.dateFormat = "yyyy年M月d日"
        return f
    }()
}
