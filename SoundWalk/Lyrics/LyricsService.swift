import Foundation
import SoundWalkCore

/// 再生位置に合わせて出す歌詞（時刻付き）の1行。text が空なら間奏（前奏）
struct LyricLine: Equatable, Sendable, Identifiable, Codable {
    let id: Int
    /// この行が始まる曲内位置（ミリ秒）
    let ms: Int
    let text: String
    /// 文字（単語）ごとの歌っている時間。分かるとき（プチリリ・単語ごとの時刻付きの LRC）だけ。分かれば塗りを歌に合わせる
    var words: [LyricWord] = []
    /// 文字ごとの塗りの時刻（text の文字と同じ数。`LyricsService.timeline` で決める）
    var spans: [LyricTiming.Span] = []
    /// 後ろで重ねて歌う声（Apple Music の歌詞だけ。本文の下に小さく出す）。なければ空
    var background = ""
    /// background の文字ごとの塗りの時刻
    var backgroundSpans: [LyricTiming.Span] = []
    /// background の単語ごとの時刻（分かるときだけ）
    var backgroundWords: [LyricWord] = []
    /// デュエットの2人目が歌う行（画面いっぱいの歌詞では右に寄せる。Apple Music の歌詞だけ）
    var isSecondVoice = false
    /// 歌い終わる曲内位置（ミリ秒）。分からなければ nil（次の行まで）
    var endMs: Int?
    /// 文字ごとに、どの音節（words の番号）から来たか（text の文字と同じ数。音節の時刻がなければ空・合わない文字は -1）。
    /// 長く伸ばして歌う単語を光らせるのに使う
    var syllables: [Int] = []
    /// 行全体を一度に明るくする（Apple Music の行ごとの時刻の歌詞。ミュージックアプリと同じく塗り進めない）
    var highlightsWholeLine = false
    /// 訳と、読み（ローマ字など。Apple Music の歌詞だけ）
    var translation: String?
    var transliteration: String?

    var isInterlude: Bool { text.isEmpty }
    /// 音節ごとの時刻が分かる行（塗りに合わせて文字を浮かせ、長く伸ばす単語を光らせる）
    var isSyllableTimed: Bool { syllables.count == text.count && syllables.contains { $0 >= 0 } }
}

/// 1文字（1単語）の歌っている時間
typealias LyricWord = LyricTiming.Word

enum LyricsSettings {
    static let key = "lyricsEnabled"
    static let petitLyricsKey = "lyricsPetitLyricsEnabled"
    /// LRCLIB でも探すか（オフなら Apple Music の歌詞だけ。開発用ならプチリリも）
    static let lrclibKey = "lyricsLRCLIBEnabled"
    static let onMapKey = "lyricsOnMapEnabled"
    /// 今の行を1文字ずつ白く塗り進めるか（オフなら行全体を白で出す）
    static let sweepKey = "lyricsSweepEnabled"
    /// 訳・読みを画面いっぱいの歌詞の行の下に出すか（訳の初期値はオン、読みはオフ）
    static let translationKey = "lyricsTranslationEnabled"
    static let transliterationKey = "lyricsTransliterationEnabled"

    /// 初期値はオン
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// プチリリを使えるか。非公式の利用なので、開発用（デバッグビルド）だけ。一般に配るビルドでは使わない
    static var isPetitLyricsAvailable: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// LRCLIB でも探すか（初期値はオン）
    static var isLRCLIBEnabled: Bool {
        UserDefaults.standard.object(forKey: lrclibKey) as? Bool ?? true
    }

    /// LRCLIB で見つからない曲をプチリリでも探すか（非公式。開発用の設定で切り替える。初期値はオン）
    static var isPetitLyricsEnabled: Bool {
        isPetitLyricsAvailable && (UserDefaults.standard.object(forKey: petitLyricsKey) as? Bool ?? true)
    }
}

/// 時刻付きの歌詞を探す。Apple Music の歌詞が読めない曲は、曲名・アーティスト名・長さで探す。
/// 0. Apple Music の曲なら、まず Apple Music の歌詞（TTML。音節ごとの時刻付きもある。`AppleMusicCatalog.lyrics`）
/// 1. LRCLIB（https://lrclib.net 、無料の公開API）。行ごとの時刻（単語ごとの時刻付きの版もある）
///    - まず曲名・アーティスト名・アルバム名・長さがそろうものを1つ読む（`/api/get`）
///    - なければ、曲名（飾りを外した形も。`LyricsQuery`）とアーティスト名で探し、
///      さらに「曲名 アーティスト名」の自由な検索、曲名だけで探してアーティスト名が合うもの、の順に探す
/// 2. 見つからない・行ごとの時刻しかなければプチリリ（`PetitLyrics`。非公式の利用。文字ごとの時刻まで分かる）
/// 時刻付きの歌詞が見つからない曲は nil（プレイヤーには何も出さない）。
/// 早く出すため、Apple Music・LRCLIB・プチリリへは同時に問い合わせ、上の順で良いものを使う（良いものが決まれば残りは止める）。
/// LRCLIB の探し方も、確かなものから数個ずつまとめて問い合わせる。
/// 一度調べた曲は覚えておく（見つからなかった曲も）。見つかった歌詞は端末にも残し、次に起動したときもすぐ出す
/// （見つからなかった曲は、あとで歌詞が足されることもあるので数日で忘れる）。通信できなかった・サーバーが混んでいたときは覚えず、
/// 呼ぶ側があとで探し直す（`cached(for:)` が nil のまま）。同じ曲を同時に探したとき（プレイヤーと地図）は1回だけ探す。
/// 次に流れる曲の歌詞も先に探しておく（`LyricsPrefetch`）
actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: [LyricLine]?] = [:]
    /// 探している途中の曲（同じ曲をいくつもの所から同時に探しても、問い合わせは1回）
    private var inFlight: [String: Task<[LyricLine]??, Never>] = [:]
    private var cacheGeneration = 0

    /// 研究用の歌詞は通常キャッシュと分け、ディスクへは保存しない。
    private func cacheKey(_ trackID: String) -> String {
        ResearchMusicSettings.lyricsEnabled ? "research:\(ResearchMusicSettings.revision):\(trackID)" : trackID
    }
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        // LRCLIB はアプリ名の分かる User-Agent を求めている
        config.httpAdditionalHeaders = ["User-Agent": "SoundWalk/1.0 (iOS)"]
        return URLSession(configuration: config)
    }()

    /// 長さがこれ以内の版を同じ曲とみなす（秒）
    static let durationTolerance: Double = 15

    /// もう調べてある曲か（調べてあれば、その結果。見つからなかった曲は .some(nil)）。端末に残したものも読む
    func cached(for track: TrackInfo) -> [LyricLine]?? {
        let key = cacheKey(track.id)
        if let known = cache[key] { return known }
        guard !ResearchMusicSettings.lyricsEnabled else { return nil }
        guard let stored = Self.loadFromDisk(track.id) else { return nil }
        cache[track.id] = .some(stored)
        return stored
    }

    /// 覚えている歌詞を全部忘れる（開発用の設定から）
    func clearCache() {
        cacheGeneration += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
        cache = [:]
        try? FileManager.default.removeItem(at: Self.directory)
    }

    /// 通信できず分からなかったときに探し直すまでの待ち（秒）。だんだん長くする
    static let retryDelays: [Double] = [2, 5, 15, 40]

    /// 見つかるか、見つからないと分かるまで探す（通信できなかったときは少し待って探し直す）。
    /// 探し直しの途中で止められたら（曲が変わった）、そこでやめる
    func lyricsRetrying(for track: TrackInfo) async -> [LyricLine]? {
        var found = await lyrics(for: track)
        for delay in Self.retryDelays where found == nil && cache[cacheKey(track.id)] == nil {
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { return nil }
            found = await lyrics(for: track)
        }
        return found
    }

    func lyrics(for track: TrackInfo) async -> [LyricLine]? {
        if let cached = cached(for: track) { return cached }
        let key = cacheKey(track.id)
        let generation = cacheGeneration
        let research = ResearchMusicSettings.lyricsEnabled
        if let running = inFlight[key] { return await running.value ?? nil }
        let task = Task { await self.find(track) }
        inFlight[key] = task
        let found = await task.value
        if generation == cacheGeneration { inFlight[key] = nil }
        guard generation == cacheGeneration, key == cacheKey(track.id) else { return nil }
        // 通信できなかったとき（取れたかどうか分からない）は覚えない
        if let found {
            cache[key] = .some(found)
            if !research { Self.saveToDisk(found, id: track.id) }
        }
        return found ?? nil
    }

    /// 見つからなければ .some(nil)、通信できず分からなければ nil。
    /// どこにも同時に問い合わせ、Apple Music → LRCLIB（単語ごとの時刻付き）→ プチリリ → LRCLIB（行ごとの時刻）の順に使う
    private func find(_ track: TrackInfo) async -> [LyricLine]?? {
        // 以前 Spotify で記録した曲は ID が数字ではないので、Apple Music の歌詞は読まない
        let isAppleMusic = MusicLinks.isCatalogID(track.id)
        let id = track.id
        // Apple Music の曲は、まず Apple Music の歌詞（読めなければ、ほかと同じく LRCLIB などで探す）
        let apple: Task<[LyricLine]?, Never>? = isAppleMusic ? Task {
            let result = await Task { @MainActor in await AppleMusicCatalog.shared.lyrics(trackID: id) }.value
            if case .ttml(let ttml) = result { return Self.parseTTML(ttml) }
            return nil
        } : nil
        // LRCLIB を使わない設定なら、見つからなかったことにする（`.some(nil)`）
        let lrclibTask = Task { LyricsSettings.isLRCLIBEnabled ? await self.search(track) : .some(nil) }
        // 見つからない曲と、行ごとの時刻しかない曲は、文字ごとの時刻が分かるプチリリでも探す（見つかればそちらを使う）
        let session = session
        let petitTask: Task<[LyricLine]??, Never>? = LyricsSettings.isPetitLyricsEnabled
            ? Task { await PetitLyrics.search(track, session: session) } : nil

        if let apple, let lines = await apple.value {
            lrclibTask.cancel()
            petitTask?.cancel()
            return .some(lines)
        }
        let lrclib = await lrclibTask.value
        // 単語ごとの時刻まで分かれば、それで決まり
        if case .some(.some(let lines)) = lrclib, lines.contains(where: { !$0.words.isEmpty }) {
            petitTask?.cancel()
            return lrclib
        }
        guard let petitTask else { return lrclib }
        let petit = await petitTask.value
        if case .some(.some) = petit { return petit }
        if case .some(.some) = lrclib { return lrclib }
        // どちらでも見つからなかった。どちらかで通信できなかったなら、分からないままにする（あとで探し直す）
        if lrclib == nil || petit == nil { return nil }
        return .some(nil)
    }

    /// LRCLIB で探す。見つからなければ .some(nil)、どこかで通信できず見つからなければ nil。
    /// 確かな探し方から順に並べ、数個ずつまとめて問い合わせる（まとめた中では、前の探し方で見つかったものを使う）
    private func search(_ track: TrackInfo) async -> [LyricLine]?? {
        let titles = LyricsQuery.titleVariants(track.title)
        let artists = LyricsQuery.artistVariants(track.artist)
        let artist = artists[0]

        // 1. 曲名・アーティスト名・アルバム名・長さがそろうもの（いちばん確か）
        var exact = [URLQueryItem(name: "track_name", value: track.title),
                     URLQueryItem(name: "artist_name", value: artist),
                     URLQueryItem(name: "duration", value: String(Int((Double(track.durationMs) / 1000).rounded())))]
        if let album = track.album, !album.isEmpty { exact.append(URLQueryItem(name: "album_name", value: album)) }
        var queries: [(path: String, query: [URLQueryItem])] = [("get", exact)]
        // 2. 曲名（飾りを外した形も）とアーティスト名で探す
        for title in titles.prefix(4) {
            for name in artists.prefix(2) {
                queries.append(("search", [URLQueryItem(name: "track_name", value: title),
                                           URLQueryItem(name: "artist_name", value: name)]))
            }
        }
        // 3. 「曲名 アーティスト名」の自由な検索
        for title in [titles[0], titles[titles.count - 1]].uniqued() {
            queries.append(("search", [URLQueryItem(name: "q", value: "\(title) \(artist)")]))
        }
        // 4. 曲名だけで探して、アーティスト名が合うもの（アーティスト名の書き方が登録先と違う曲）
        queries.append(("search", [URLQueryItem(name: "track_name", value: titles[titles.count - 1])]))

        var failed = false
        // 初めは確かな3つ（たいていここで見つかる）、残りはまとめて
        for batch in [Array(queries.prefix(3)), Array(queries.dropFirst(3))] where !batch.isEmpty {
            if Task.isCancelled { return nil }
            let outcomes = await withTaskGroup(of: (Int, Outcome).self) { group in
                for (index, query) in batch.enumerated() {
                    group.addTask { (index, await self.request(path: query.path, query: query.query)) }
                }
                var outcomes = [Outcome](repeating: .notFound, count: batch.count)
                for await (index, outcome) in group { outcomes[index] = outcome }
                return outcomes
            }
            for outcome in outcomes {
                switch outcome {
                case .found(let results):
                    if let lines = Self.best(results, durationMs: track.durationMs, artist: track.artist).flatMap(Self.parse) {
                        return .some(lines)
                    }
                case .notFound: break
                case .failed: failed = true
                }
            }
        }
        return failed ? nil : .some(nil)
    }

    private enum Outcome {
        case found([Result])
        case notFound
        case failed
    }

    /// LRCLIB への1回の問い合わせ。混んでいる（429・5xx）・通信できないときは少し待って取り直し、それでもだめなら failed
    private func request(path: String, query: [URLQueryItem]) async -> Outcome {
        var components = URLComponents(string: "https://lrclib.net/api/\(path)")!
        components.queryItems = query
        guard let url = components.url else { return .notFound }
        for attempt in 0..<3 {
            do {
                let (data, response) = try await session.data(from: url)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 404 { return .notFound }
                if status == 429 || (500..<600).contains(status) {
                    try await Task.sleep(for: .seconds(Double(attempt + 1) * 1.5))
                    continue
                }
                guard status == 200 else { return .notFound }
                if path == "get" {
                    return .found([try JSONDecoder().decode(Result.self, from: data)])
                }
                return .found(try JSONDecoder().decode([Result].self, from: data))
            } catch {
                if Task.isCancelled { return .failed }
                try? await Task.sleep(for: .seconds(Double(attempt + 1)))
            }
        }
        return .failed
    }

    private struct Result: Decodable {
        let duration: Double?
        let syncedLyrics: String?
        let artistName: String?
        let trackName: String?
    }

    /// 時刻付きの歌詞があるもののうち、いちばん合うもの。
    /// - 長さが近い（15秒以内）ものを選ぶ。アーティスト名が合うものを先に
    /// - 長さが近いものがなければ、アーティスト名が合うもののうち長さがいちばん近いもの
    /// - 長さが近い中に単語ごとの時刻付きのものがあれば、そちらを選ぶ
    private static func best(_ results: [Result], durationMs: Int, artist: String) -> String? {
        let synced = results.filter { !($0.syncedLyrics ?? "").isEmpty }
        let seconds = Double(durationMs) / 1000
        func gap(_ result: Result) -> Double { result.duration.map { abs($0 - seconds) } ?? .infinity }
        func artistMatches(_ result: Result) -> Bool {
            guard let name = result.artistName else { return false }
            return LyricsQuery.artistVariants(artist).contains { LyricsQuery.matches($0, name) }
        }
        let close = synced.filter { gap($0) <= durationTolerance }
        let pool: [Result]
        if !close.isEmpty {
            let byArtist = close.filter(artistMatches)
            pool = byArtist.isEmpty ? close : byArtist
        } else {
            pool = synced.filter(artistMatches)
        }
        guard let nearest = pool.min(by: { gap($0) < gap($1) }) else { return nil }
        let wordTimed = pool.filter { gap($0) <= max(gap(nearest), 3) && hasWordTags($0.syncedLyrics ?? "") }
        return (wordTimed.min(by: { gap($0) < gap($1) }) ?? nearest).syncedLyrics
    }

    private static func hasWordTags(_ lrc: String) -> Bool {
        lrc.range(of: #"<\d+:\d+(?:\.\d+)?>"#, options: .regularExpression) != nil
    }

    /// 行の並び（始まりの時刻・歌詞・文字ごとの時刻・終わりの時刻）から、前奏・間奏を入れた歌詞にする。
    /// 空の行と、終わりから次の行まで長く空く所が間奏。短い間（息つぎ程度）は間奏にしない
    static func timeline(_ entries: [(ms: Int, text: String, words: [LyricWord], endMs: Int?)]) -> [LyricLine]? {
        var items = entries.filter { $0.ms >= 0 }.sorted { $0.ms < $1.ms }
        guard items.contains(where: { !$0.text.isEmpty }) else { return nil }
        // 歌い終わりから次の行まで長く空くときは、そこに間奏を入れる
        var withGaps: [(ms: Int, text: String, words: [LyricWord], endMs: Int?)] = [(0, "", [], nil)]
        for (index, item) in items.enumerated() {
            withGaps.append(item)
            if let end = item.endMs, !item.text.isEmpty, index + 1 < items.count, items[index + 1].ms - end >= minimumInterludeMs {
                withGaps.append((end, "", [], nil))
            }
        }
        items = withGaps
        var result: [(ms: Int, text: String, words: [LyricWord], endMs: Int?)] = []
        for (index, item) in items.enumerated() {
            if item.text.isEmpty {
                let next = items[(index + 1)...].first { !$0.text.isEmpty }?.ms ?? Int.max
                guard next - item.ms >= minimumInterludeMs, result.last?.text.isEmpty != true else { continue }
            }
            result.append((item.ms, item.text, item.words, item.text.isEmpty ? nil : item.endMs))
        }
        let lines = result.enumerated().map { index, item in
            var line = LyricLine(id: index, ms: item.ms, text: item.text, words: item.words, endMs: item.endMs)
            // 括弧の中は、後ろで重ねて歌う声として本文の下に小さく出す（ミュージックアプリと同じ）
            if let split = LyricTiming.splitBackground(text: item.text, words: item.words) {
                line = LyricLine(id: index, ms: item.ms, text: split.text, words: split.words, endMs: item.endMs)
                line.background = split.background
                line.backgroundWords = split.backgroundWords
            }
            return line
        }
        return lines.map { line in
            var line = line
            line.spans = spans(for: line, in: lines)
            if !line.words.isEmpty, let mapped = LyricTiming.syllables(text: line.text, words: line.words) {
                line.syllables = mapped.syllables
            }
            if !line.background.isEmpty { line.backgroundSpans = backgroundSpans(for: line, in: lines) }
            return line
        }
    }

    /// 後ろで重ねて歌う声の文字ごとの塗りの時刻。単語の時刻が分かればそれに合わせ、分からなければ
    /// 声の歌い始め（分からなければ行の始まり）から行の終わりまでを、読みの長さに合わせて割り振る
    static func backgroundSpans(for line: LyricLine, in lines: [LyricLine]) -> [LyricTiming.Span] {
        if let exact = LyricTiming.spans(text: line.background, words: line.backgroundWords) { return exact }
        let start = line.backgroundWords.first?.startMs ?? line.ms
        let end = line.endMs ?? LyricSweep.deadline(line, in: lines)
        return LyricTiming.estimatedSpans(text: line.background, startMs: start, deadlineMs: max(end, start + 1))
    }

    /// 文字ごとの塗りの時刻。単語の時刻が分かればそれに合わせ（次の行に追い越されるときは、間に合うよう縮める）、
    /// 分からなければ行の始まりから、文字の読みの長さに合わせて割り振る
    static func spans(for line: LyricLine, in lines: [LyricLine]) -> [LyricTiming.Span] {
        guard !line.isInterlude else { return [] }
        let deadline = LyricSweep.deadline(line, in: lines)
        guard var spans = LyricTiming.spans(text: line.text, words: line.words) else {
            return LyricTiming.estimatedSpans(text: line.text, startMs: line.ms, deadlineMs: deadline)
        }
        let origin = Double(line.ms)
        let lastEnd = spans.map(\.end).max() ?? origin
        let limit = Double(deadline)
        if lastEnd > limit, lastEnd > origin {
            let scale = (limit - origin) / (lastEnd - origin)
            spans = spans.map {
                .init(start: origin + max($0.start - origin, 0) * scale, end: origin + max($0.end - origin, 0) * scale)
            }
        }
        return spans
    }

    /// Apple Music の歌詞（TTML）を読む（`TTMLLyrics`）。音節ごとの時刻があれば、それで塗る。
    /// 行ごとの時刻しかない歌詞は、ミュージックアプリと同じく行全体を一度に明るくする。
    /// 後ろで重ねて歌う声・デュエットの2人目の行・訳・読みも読む。時刻のない歌詞は nil（ほかの所で時刻付きを探す）
    static func parseTTML(_ ttml: String) -> [LyricLine]? {
        guard let document = TTMLLyrics.parseDocument(ttml), !document.lines.isEmpty else { return nil }
        let source = document.lines
        guard var lines = timeline(source.map { ($0.startMs, $0.text, $0.words, $0.endMs) }) else { return nil }
        // いちばん多く歌う人を1人目とする（全員で歌う人は数えない）
        let agents = source.compactMap(\.agent).filter { !document.isGroup($0) }
        let primary = Dictionary(grouping: agents, by: { $0 }).max { $0.value.count < $1.value.count }?.key
        var used = Set<Int>()
        for index in lines.indices where !lines[index].isInterlude {
            // 括弧の中を分けたあとの本文は TTML の本文と違うことがあるので、始まりの時刻で結ぶ
            guard let match = source.indices.first(where: { !used.contains($0) && source[$0].startMs == lines[index].ms })
            else { continue }
            used.insert(match)
            let item = source[match]
            if let agent = item.agent, let primary, agent != primary, !document.isGroup(agent) {
                lines[index].isSecondVoice = true
            }
            lines[index].highlightsWholeLine = item.words.isEmpty
            // Apple Music の音節の時刻はそのまま使う（デュエットでは次の行と重なって歌うので、次の行の前に縮めない）
            if !item.words.isEmpty, let exact = LyricTiming.spans(text: lines[index].text, words: item.words) {
                lines[index].spans = exact
            }
            lines[index].translation = item.translation?.text
            lines[index].transliteration = item.transliteration?.text
            // TTML に後ろの声（x-bg）があれば、そちらを使う（なければ、本文の括弧の中から分けたもの）
            if !item.background.isEmpty {
                lines[index].background = item.background
                lines[index].backgroundWords = item.backgroundWords
            }
            if !lines[index].background.isEmpty {
                lines[index].backgroundSpans = backgroundSpans(for: lines[index], in: lines)
            }
        }
        return lines
    }

    // MARK: - 端末に残す

    /// 残し方を変えたら上げる（古い形のものは読まない）
    private static let diskVersion = 3
    /// 見つからなかった曲を覚えておく長さ（あとで歌詞が足されることもある）
    private static let notFoundLifetime: TimeInterval = 3 * 24 * 3600

    private struct Stored: Codable {
        let version: Int
        let savedAt: Date
        let lines: [LyricLine]?
    }

    fileprivate static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Lyrics", isDirectory: true)
    }

    private static func file(for id: String) -> URL {
        let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? String(id.hashValue)
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    /// 端末に残した結果（なければ・古ければ nil。見つからなかった曲は .some(nil)）
    private static func loadFromDisk(_ id: String) -> [LyricLine]?? {
        guard let data = try? Data(contentsOf: file(for: id)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == diskVersion else { return nil }
        if stored.lines == nil, Date().timeIntervalSince(stored.savedAt) > notFoundLifetime { return nil }
        return .some(stored.lines)
    }

    private static func saveToDisk(_ lines: [LyricLine]?, id: String) {
        guard let data = try? JSONEncoder().encode(Stored(version: diskVersion, savedAt: Date(), lines: lines)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: id), options: .atomic)
    }

    /// LRC 形式（「[01:23.45] 歌詞」。1行に時刻が複数付くこともある）を読む。
    /// 単語ごとの時刻付き（「[01:23.45] <01:23.45> Hello <01:23.90> world」）なら、単語の時刻も読む
    static func parse(_ lrc: String) -> [LyricLine]? {
        // 「[01:23.45]」のほか、「[01:23:45]」（秒の後ろをコロンで区切る書き方）・「[01:23]」も読む
        let pattern = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:[.:]\d+)?)\]"#)
        var lines: [(ms: Int, body: String)] = []
        for raw in lrc.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = pattern.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let body = ns.substring(from: last.range.location + last.range.length)
            // 空の行は間奏（そこで歌詞が途切れる）
            for match in matches {
                let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                lines.append((Int(((minutes * 60 + seconds) * 1000).rounded()), body))
            }
        }
        lines.sort { $0.ms < $1.ms }
        let entries = lines.enumerated().map { index, line -> (ms: Int, text: String, words: [LyricWord], endMs: Int?) in
            let next = index + 1 < lines.count ? lines[index + 1].ms : line.ms + 6000
            if let tagged = LyricTiming.parseWordTags(line.body, lineStartMs: line.ms, fallbackEndMs: next) {
                return (line.ms, tagged.text, tagged.words, tagged.endMs)
            }
            return (line.ms, line.body.trimmingCharacters(in: .whitespaces), [], nil)
        }
        return timeline(entries)
    }

    /// これより短い歌詞の切れ目は間奏として出さない（ミリ秒）
    static let minimumInterludeMs = 4000
}

/// 次に流れる曲の歌詞を先に探しておく（曲が変わったとき、「読み込み中」を出さずにすぐ出せるように）。
/// プレイヤーと地図の両方から呼ばれるので、同じ曲の後には1回だけ
@MainActor
enum LyricsPrefetch {
    private static var lastTrackID: String?

    static func upcoming(after track: TrackInfo, model: AppModel) async {
        guard LyricsSettings.isEnabled, lastTrackID != track.id else { return }
        lastTrackID = track.id
        guard let tracks = try? await model.queue() else { return }
        for next in tracks.prefix(2) where next.id != track.id {
            if Task.isCancelled { return }
            if await LyricsService.shared.cached(for: next) != nil { continue }
            _ = await LyricsService.shared.lyrics(for: next)
        }
    }
}

private extension Array where Element: Equatable {
    /// 同じものを除いた並び（順はそのまま）
    func uniqued() -> [Element] {
        reduce(into: []) { result, element in if !result.contains(element) { result.append(element) } }
    }
}
