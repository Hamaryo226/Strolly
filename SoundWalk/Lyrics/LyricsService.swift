import Foundation
import SoundWalkCore

/// 再生位置に合わせて出す歌詞（時刻付き）の1行。text が空なら間奏（前奏）
struct LyricLine: Equatable, Sendable, Identifiable {
    let id: Int
    /// この行が始まる曲内位置（ミリ秒）
    let ms: Int
    let text: String
    /// 文字（単語）ごとの歌っている時間。分かるとき（プチリリ・単語ごとの時刻付きの LRC）だけ。分かれば塗りを歌に合わせる
    var words: [LyricWord] = []
    /// 文字ごとの塗りの時刻（text の文字と同じ数。`LyricsService.timeline` で決める）
    var spans: [LyricTiming.Span] = []

    var isInterlude: Bool { text.isEmpty }
}

/// 1文字（1単語）の歌っている時間
typealias LyricWord = LyricTiming.Word

enum LyricsSettings {
    static let key = "lyricsEnabled"
    static let petitLyricsKey = "lyricsPetitLyricsEnabled"
    static let onMapKey = "lyricsOnMapEnabled"
    /// 今の行を1文字ずつ白く塗り進めるか（オフなら行全体を白で出す）
    static let sweepKey = "lyricsSweepEnabled"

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

    /// LRCLIB で見つからない曲をプチリリでも探すか（非公式。開発用の設定で切り替える。初期値はオン）
    static var isPetitLyricsEnabled: Bool {
        isPetitLyricsAvailable && (UserDefaults.standard.object(forKey: petitLyricsKey) as? Bool ?? true)
    }
}

/// 時刻付きの歌詞を探す。Spotify の Web API は歌詞を返さないので、曲名・アーティスト名・長さで探す。
/// 0. Apple Music の曲なら、まず Apple Music の歌詞（TTML。音節ごとの時刻付きもある。`AppleMusicCatalog.lyrics`）
/// 1. LRCLIB（https://lrclib.net 、無料の公開API）。行ごとの時刻（単語ごとの時刻付きの版もある）
///    - まず曲名・アーティスト名・アルバム名・長さがそろうものを1つ読む（`/api/get`）
///    - なければ、曲名（飾りを外した形も。`LyricsQuery`）とアーティスト名で探し、
///      さらに「曲名 アーティスト名」の自由な検索、曲名だけで探してアーティスト名が合うもの、の順に探す
/// 2. 見つからない・行ごとの時刻しかなければプチリリ（`PetitLyrics`。非公式の利用。文字ごとの時刻まで分かる）
/// 時刻付きの歌詞が見つからない曲は nil（プレイヤーには何も出さない）。
/// 一度調べた曲は覚えておく（見つからなかった曲も）。通信できなかった・サーバーが混んでいたときは覚えず、
/// 呼ぶ側があとで探し直す（`cached(for:)` が nil のまま）。同じ曲を同時に探したとき（プレイヤーと地図）は1回だけ探す
actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: [LyricLine]?] = [:]
    /// 探している途中の曲（同じ曲をいくつもの所から同時に探しても、問い合わせは1回）
    private var inFlight: [String: Task<[LyricLine]??, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        // LRCLIB はアプリ名の分かる User-Agent を求めている
        config.httpAdditionalHeaders = ["User-Agent": "SoundWalk/1.0 (iOS)"]
        return URLSession(configuration: config)
    }()

    /// 長さがこれ以内の版を同じ曲とみなす（秒）
    static let durationTolerance: Double = 15

    /// もう調べてある曲か（調べてあれば、その結果。見つからなかった曲は .some(nil)）
    func cached(for track: TrackInfo) -> [LyricLine]?? {
        cache[track.id]
    }

    /// 通信できず分からなかったときに探し直すまでの待ち（秒）。だんだん長くする
    static let retryDelays: [Double] = [2, 5, 15, 40]

    /// 見つかるか、見つからないと分かるまで探す（通信できなかったときは少し待って探し直す）。
    /// 探し直しの途中で止められたら（曲が変わった）、そこでやめる
    func lyricsRetrying(for track: TrackInfo) async -> [LyricLine]? {
        var found = await lyrics(for: track)
        for delay in Self.retryDelays where found == nil && cache[track.id] == nil {
            try? await Task.sleep(for: .seconds(delay))
            if Task.isCancelled { return nil }
            found = await lyrics(for: track)
        }
        return found
    }

    func lyrics(for track: TrackInfo) async -> [LyricLine]? {
        if let cached = cache[track.id] { return cached }
        if let running = inFlight[track.id] { return await running.value ?? nil }
        let task = Task { await self.find(track) }
        inFlight[track.id] = task
        let found = await task.value
        inFlight[track.id] = nil
        // 通信できなかったとき（取れたかどうか分からない）は覚えない
        if let found { cache[track.id] = found }
        return found ?? nil
    }

    /// 見つからなければ .some(nil)、通信できず分からなければ nil
    private func find(_ track: TrackInfo) async -> [LyricLine]?? {
        // Apple Music の曲は、まず Apple Music の歌詞（読めなければ、ほかと同じく LRCLIB などで探す）
        if track.source == .appleMusic || MusicService.of(trackID: track.id) == .appleMusic {
            let id = track.id
            let result = await Task { @MainActor in await AppleMusicCatalog.shared.lyrics(trackID: id) }.value
            if case .ttml(let ttml) = result, let lines = Self.parseTTML(ttml) { return .some(lines) }
        }
        let lrclib = await search(track)
        // 単語ごとの時刻まで分かれば、それで決まり
        if case .some(.some(let lines)) = lrclib, lines.contains(where: { !$0.words.isEmpty }) { return lrclib }
        guard LyricsSettings.isPetitLyricsEnabled else { return lrclib }
        // 見つからない曲と、行ごとの時刻しかない曲は、文字ごとの時刻が分かるプチリリでも探す（見つかればそちらを使う）
        let petit = await PetitLyrics.search(track, session: session)
        if case .some(.some) = petit { return petit }
        if case .some(.some) = lrclib { return lrclib }
        // どちらでも見つからなかった。どちらかで通信できなかったなら、分からないままにする（あとで探し直す）
        if lrclib == nil || petit == nil { return nil }
        return .some(nil)
    }

    /// LRCLIB で探す。見つからなければ .some(nil)、どこかで通信できず見つからなければ nil
    private func search(_ track: TrackInfo) async -> [LyricLine]?? {
        let titles = LyricsQuery.titleVariants(track.title)
        let artists = LyricsQuery.artistVariants(track.artist)
        let artist = artists[0]
        var failed = false

        func take(_ outcome: Outcome) -> [LyricLine]? {
            switch outcome {
            case .found(let results):
                return Self.best(results, durationMs: track.durationMs, artist: track.artist).flatMap(Self.parse)
            case .notFound: return nil
            case .failed: failed = true; return nil
            }
        }

        // 1. 曲名・アーティスト名・アルバム名・長さがそろうもの（いちばん確か）
        var exact = [URLQueryItem(name: "track_name", value: track.title),
                     URLQueryItem(name: "artist_name", value: artist),
                     URLQueryItem(name: "duration", value: String(Int((Double(track.durationMs) / 1000).rounded())))]
        if let album = track.album, !album.isEmpty { exact.append(URLQueryItem(name: "album_name", value: album)) }
        if let lines = take(await request(path: "get", query: exact)) { return .some(lines) }

        // 2. 曲名（飾りを外した形も）とアーティスト名で探す
        for title in titles.prefix(4) {
            for name in artists.prefix(2) {
                if let lines = take(await request(path: "search", query: [URLQueryItem(name: "track_name", value: title),
                                                                         URLQueryItem(name: "artist_name", value: name)])) {
                    return .some(lines)
                }
            }
        }
        // 3. 「曲名 アーティスト名」の自由な検索
        for title in [titles[0], titles[titles.count - 1]].uniqued() {
            if let lines = take(await request(path: "search", query: [URLQueryItem(name: "q", value: "\(title) \(artist)")])) {
                return .some(lines)
            }
        }
        // 4. 曲名だけで探して、アーティスト名が合うもの（アーティスト名の書き方が登録先と違う曲）
        if let lines = take(await request(path: "search", query: [URLQueryItem(name: "track_name",
                                                                           value: titles[titles.count - 1])])) {
            return .some(lines)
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
        var result: [(ms: Int, text: String, words: [LyricWord])] = []
        for (index, item) in items.enumerated() {
            if item.text.isEmpty {
                let next = items[(index + 1)...].first { !$0.text.isEmpty }?.ms ?? Int.max
                guard next - item.ms >= minimumInterludeMs, result.last?.text.isEmpty != true else { continue }
            }
            result.append((item.ms, item.text, item.words))
        }
        let lines = result.enumerated().map { LyricLine(id: $0, ms: $1.ms, text: $1.text, words: $1.words) }
        return lines.map { line in
            var line = line
            line.spans = spans(for: line, in: lines)
            return line
        }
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

    /// Apple Music の歌詞（TTML）を読む。音節ごとの時刻があれば、それで塗る
    static func parseTTML(_ ttml: String) -> [LyricLine]? {
        guard let lines = TTMLLyrics.parse(ttml) else { return nil }
        return timeline(lines.map { ($0.startMs, $0.text, $0.words, $0.endMs) })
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

private extension Array where Element: Equatable {
    /// 同じものを除いた並び（順はそのまま）
    func uniqued() -> [Element] {
        reduce(into: []) { result, element in if !result.contains(element) { result.append(element) } }
    }
}
