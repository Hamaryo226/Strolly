import Foundation
import SoundWalkCore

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

    private final class CachedLyrics {
        let lines: [LyricLine]?
        init(_ lines: [LyricLine]?) { self.lines = lines }

        var cost: Int {
            (lines ?? []).reduce(1) { total, line in
                let text = line.text.utf8.count + line.background.utf8.count
                    + (line.translation?.utf8.count ?? 0) + (line.transliteration?.utf8.count ?? 0)
                let words = (line.words.count + line.backgroundWords.count) * MemoryLayout<LyricWord>.stride
                let spans = (line.spans.count + line.backgroundSpans.count) * MemoryLayout<LyricTiming.Span>.stride
                return total + MemoryLayout<LyricLine>.stride + text + words + spans
                    + line.syllables.count * MemoryLayout<Int>.stride
            }
        }
    }

    private let cache: NSCache<NSString, CachedLyrics> = {
        let cache = NSCache<NSString, CachedLyrics>()
        cache.countLimit = 64
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()
    /// 探している途中の曲（同じ曲をいくつもの所から同時に探しても、問い合わせは1回）
    private var inFlight: [String: Task<[LyricLine]??, Never>] = [:]
    private var cacheGeneration = 0

    private func cacheKey(_ trackID: String) -> String {
        "apple:\(AppleMusicWebSettings.revision):\(AppleMusicWebSettings.lyricsEnabled):\(trackID)"
    }

    func cached(for track: TrackInfo) -> [LyricLine]?? {
        cache.object(forKey: cacheKey(track.id) as NSString).map(\.lines)
    }

    /// 認証・設定の更新時に、記憶と取得中の要求をリセットする。
    func clearCache() {
        cacheGeneration += 1
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
        cache.removeAllObjects()
    }

    /// 通信できず分からなかったときに探し直すまでの待ち（秒）。だんだん長くする
    static let retryDelays: [Double] = [2, 5, 15, 40]

    /// 見つかるか、見つからないと分かるまで探す（通信できなかったときは少し待って探し直す）。
    /// 探し直しの途中で止められたら（曲が変わった）、そこでやめる
    func lyricsRetrying(for track: TrackInfo) async -> [LyricLine]? {
        if let found = await lookup(for: track) { return found }
        for delay in Self.retryDelays {
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return nil }
            if let found = await lookup(for: track) { return found }
        }
        return nil
    }

    func lyrics(for track: TrackInfo) async -> [LyricLine]? {
        await lookup(for: track) ?? nil
    }

    /// 外側の nil は取得失敗、内側の nil は歌詞なし。キャッシュの追い出しに関係なく再試行を判定する。
    private func lookup(for track: TrackInfo) async -> [LyricLine]?? {
        if let hit = cached(for: track) { return .some(hit) }
        let key = cacheKey(track.id)
        let generation = cacheGeneration
        if let running = inFlight[key] {
            let result = await running.value
            guard generation == cacheGeneration, key == cacheKey(track.id) else { return nil }
            return result
        }
        let task = Task { await self.find(track) }
        inFlight[key] = task
        let found = await task.value
        if generation == cacheGeneration { inFlight[key] = nil }
        guard generation == cacheGeneration, key == cacheKey(track.id) else { return nil }
        // 通信できなかったとき（取れたかどうか分からない）は覚えない
        if let found {
            let entry = CachedLyrics(found)
            cache.setObject(entry, forKey: key as NSString, cost: entry.cost)
        }
        return found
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
        for next in model.queueNow(limit: 2) where next.id != track.id {
            if Task.isCancelled { return }
            if await LyricsService.shared.cached(for: next) != nil { continue }
            _ = await LyricsService.shared.lyrics(for: next)
        }
    }
}
