import Foundation
import SoundWalkCore

/// 再生位置に合わせて出す歌詞（時刻付き）の1行。text が空なら間奏（前奏）
struct LyricLine: Equatable, Sendable, Identifiable, Codable {
    let id: Int
    /// この行が始まる曲内位置（ミリ秒）
    let ms: Int
    let text: String
    /// 文字（単語）ごとの歌っている時間。Apple Music の音節の時刻が分かるときだけ。分かれば塗りを歌に合わせる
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
    /// 行全体を一度に明るくする（取得元を問わず、行ごとの時刻しかない歌詞は塗り進めない）
    var highlightsWholeLine = false
    /// 訳と、読み（ローマ字など。Apple Music の歌詞だけ）
    var translation: String?
    var transliteration: String?

    var isInterlude: Bool { text.isEmpty }
    /// 音節ごとの時刻が分かる行（塗りに合わせて文字を浮かせ、長く伸ばす単語を光らせる）
    var isSyllableTimed: Bool { syllables.count == text.count && syllables.contains { $0 >= 0 } }
    /// 保存済みの推定spansがあっても、元の単語時刻がなければ塗りを有効にしない。
    var hasWordTiming: Bool {
        !highlightsWholeLine && LyricTiming.hasTimedWords(words) && spans.count == text.count
    }
    var hasBackgroundWordTiming: Bool {
        LyricTiming.hasTimedWords(backgroundWords) && backgroundSpans.count == background.count
    }
}

/// 1文字（1単語）の歌っている時間
typealias LyricWord = LyricTiming.Word

enum LyricsSettings {
    static let key = "lyricsEnabled"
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

}

/// Apple Music の時刻付き歌詞を取得する。認証設定の世代ごとにメモリ内で共有し、ディスクには保存しない。
/// 通信・認証エラーは「歌詞なし」として記憶せず、再試行できるようにする。
actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: [LyricLine]?] = [:]
    /// 探している途中の曲（同じ曲をいくつもの所から同時に探しても、問い合わせは1回）
    private var inFlight: [String: Task<[LyricLine]??, Never>] = [:]
    private var cacheGeneration = 0

    private func cacheKey(_ trackID: String) -> String {
        "apple:\(AppleMusicWebSettings.revision):\(AppleMusicWebSettings.lyricsEnabled):\(trackID)"
    }

    func cached(for track: TrackInfo) -> [LyricLine]?? { cache[cacheKey(track.id)] }

    /// 認証・設定の更新時に、記憶と取得中の要求をリセットする。
    func clearCache() {
        cacheGeneration += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
        cache = [:]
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
        if let running = inFlight[key] {
            let result = await running.value
            guard generation == cacheGeneration, key == cacheKey(track.id) else { return nil }
            return result ?? nil
        }
        let task = Task { await self.find(track) }
        inFlight[key] = task
        let found = await task.value
        if generation == cacheGeneration { inFlight[key] = nil }
        guard generation == cacheGeneration, key == cacheKey(track.id) else { return nil }
        // 通信できなかったとき（取れたかどうか分からない）は覚えない
        if let found {
            cache[key] = .some(found)
        }
        return found ?? nil
    }

    /// Apple Music 以外の取得元へは問い合わせない。
    private func find(_ track: TrackInfo) async -> [LyricLine]?? {
        guard MusicLinks.isCatalogID(track.id) else { return .some(nil) }
        let result = await AppleMusicCatalog.shared.lyrics(trackID: track.id)
        switch result {
        case .ttml(let ttml): return .some(Self.parseTTML(ttml))
        case .none: return .some(nil)
        case .unavailable: return nil
        }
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
        return lines.map(synchronizedLine)
    }

    /// 実際の単語時刻だけで描画を準備する。キャッシュの推定時刻・短縮された時刻もここで置き換える。
    private static func synchronizedLine(_ source: LyricLine) -> LyricLine {
        var line = source
        line.highlightsWholeLine = line.highlightsWholeLine || !LyricTiming.hasTimedWords(line.words)
        line.spans = spans(for: line)
        line.syllables = line.hasWordTiming ? (LyricTiming.syllables(text: line.text, words: line.words)?.syllables ?? []) : []
        line.backgroundSpans = backgroundSpans(for: line)
        return line
    }

    static func backgroundSpans(for line: LyricLine) -> [LyricTiming.Span] {
        guard LyricTiming.hasTimedWords(line.backgroundWords) else { return [] }
        return LyricTiming.spans(text: line.background, words: line.backgroundWords) ?? []
    }

    /// 次の行や表示切り替えの都合で単語時刻を前倒ししない。同期できない行は行全体を明るくする。
    static func spans(for line: LyricLine) -> [LyricTiming.Span] {
        guard !line.highlightsWholeLine, LyricTiming.hasTimedWords(line.words) else { return [] }
        return LyricTiming.spans(text: line.text, words: line.words) ?? []
    }

    /// Apple Music の歌詞（TTML）を読む（`TTMLLyrics`）。音節ごとの時刻があれば、それで塗る。
    /// 行ごとの時刻しかない歌詞は、ミュージックアプリと同じく行全体を一度に明るくする。
    /// 後ろで重ねて歌う声・デュエットの2人目の行・訳・読みも読む。時刻のない歌詞は nil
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
            lines[index].highlightsWholeLine = document.timing == .line || !LyricTiming.hasTimedWords(lines[index].words)
            // Apple Music の音節の時刻はそのまま使う（デュエットでは次の行と重なって歌うので、次の行の前に縮めない）
            lines[index].translation = item.translation?.text
            lines[index].transliteration = item.transliteration?.text
            // TTML に後ろの声（x-bg）があれば、そちらを使う（なければ、本文の括弧の中から分けたもの）
            if !item.background.isEmpty {
                lines[index].background = item.background
                lines[index].backgroundWords = item.backgroundWords
            }
            lines[index] = synchronizedLine(lines[index])
        }
        return lines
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
