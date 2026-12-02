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
