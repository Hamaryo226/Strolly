import Foundation
import SoundWalkCore

/// 文字の時刻と長く伸ばす単語は、行が分かった時点で一度だけ組み立てる。
struct LyricGlyphTiming: Sendable {
    private struct Voice: Sendable {
        let text: String
        let spans: [LyricTiming.Span]
        let timed: Bool
        private let boundaries: [String.Index]
        private let ordered: Bool

        init(text: String, spans: [LyricTiming.Span], timed: Bool) {
            self.text = text
            self.spans = spans
            self.timed = timed
            boundaries = timed ? Array(text.indices) + [text.endIndex] : []
            ordered = timed && spans.allSatisfy { $0.start.isFinite && $0.end.isFinite }
                && zip(spans, spans.dropFirst()).allSatisfy {
                    $0.start <= $1.start && max($0.start, $0.end) <= max($1.start, $1.end)
                }
        }

        /// 塗り終えた先頭と、まだ始まらない末尾を除く。時刻順でない歌詞は全体を調べる。
        func changing(at ms: Double) -> Range<Int> {
            guard ordered else { return spans.indices }
            let completed = upperBound(at: ms) { max($0.start, $0.end) }
            let started = upperBound(at: ms) { $0.start }
            return completed..<started
        }

        private func upperBound(at ms: Double, time: (LyricTiming.Span) -> Double) -> Int {
            var lower = 0
            var upper = spans.count
            while lower < upper {
                let index = lower + (upper - lower) / 2
                if time(spans[index]) <= ms { lower = index + 1 }
                else { upper = index }
            }
            return lower
        }

        func glyphs(at ms: Double, in range: Range<Int>) -> [LyricGlyphStyle] {
            spans[range].map { span in
                let fill = CGFloat(span.progress(at: ms))
                return LyricGlyphStyle(fill: fill, lift: fill * (2 - fill))
            }
        }

        func style(_ glyphs: [LyricGlyphStyle], in range: Range<Int>) -> LyricGlyphStyles {
            if range.lowerBound == spans.count { return .uniform(.completed) }
            if range.upperBound == 0 { return .uniform(.init()) }
            let start = boundaries[range.lowerBound], end = boundaries[range.upperBound]
            return .timed(completed: text[..<start], changing: text[start..<end], glyphs: glyphs, remaining: text[end...])
        }
    }

    private struct Emphasis: Sendable {
        let range: Range<Int>
        let start: Double
        let end: Double
        let fadeDuration: Double
        let stagger: Double
        let amplitude: Double
    }

    private static let sweepLeadMs = 150
    private static let emphasisMinMs: Double = 1000
    private let main: Voice
    private let background: Voice
    private let emphasis: [Emphasis]

    var hasWordTiming: Bool { main.timed }
    var hasBackgroundWordTiming: Bool { background.timed }

    init(_ line: LyricLine) {
        main = Voice(text: line.text, spans: line.spans, timed: line.hasWordTiming)
        background = Voice(text: line.background, spans: line.backgroundSpans, timed: line.hasBackgroundWordTiming)
        emphasis = main.timed && line.isSyllableTimed ? Self.emphasisGroups(line) : []
    }

    func glyphs(heardMs: @autoclosure () -> Int, active: Bool, swept: Bool = true) -> LyricGlyphStyles {
        // 行が終わったら塗りは白いまま残し、描画側のばねで文字の浮きを下ろす。
        guard swept, main.timed else { return .uniform(LyricGlyphStyle(fill: 1)) }
        guard active else { return .uniform(.completed) }
        let ms = Double(heardMs() + Self.sweepLeadMs)
        let changing = main.changing(at: ms)
        let glowing = emphasis.lazy.filter { ms > $0.start && ms <= $0.end }
        let range = glowing.reduce(changing) {
            min($0.lowerBound, $1.range.lowerBound)..<max($0.upperBound, $1.range.upperBound)
        }
        var styles = main.glyphs(at: ms, in: range)
        for group in glowing {
            for (offset, index) in group.range.enumerated() {
                let delay = group.stagger * Double(offset) / Double(max(group.range.count - 1, 1))
                let x = (ms - group.start - delay) / group.fadeDuration
                guard x > 0, x < 1 else { continue }
                styles[index - range.lowerBound].glow = CGFloat(group.amplitude * sin(.pi * x))
            }
        }
        return main.style(styles, in: range)
    }

    func backgroundGlyphs(heardMs: @autoclosure () -> Int, active: Bool = true, swept: Bool = true) -> LyricGlyphStyles {
        guard active else { return .uniform(LyricGlyphStyle()) }
        guard swept, background.timed else { return .uniform(LyricGlyphStyle(fill: 1)) }
        let ms = Double(heardMs() + Self.sweepLeadMs)
        let range = background.changing(at: ms)
        return background.style(background.glyphs(at: ms, in: range), in: range)
    }

    private static func emphasisGroups(_ line: LyricLine) -> [Emphasis] {
        let characters = Array(line.text)
        guard line.syllables.count == characters.count, line.spans.count == characters.count else { return [] }
        func isLatin(_ character: Character) -> Bool {
            (character.isLetter || character.isNumber) && (character.unicodeScalars.first?.value ?? 0) < 0x0250
        }
        var ranges: [Range<Int>] = []
        var begin: Int?
        for index in characters.indices {
            let character = characters[index]
            if LyricTiming.isSilent(character) || line.syllables[index] < 0 {
                if let start = begin { ranges.append(start..<index) }
                begin = nil
                continue
            }
            if let start = begin {
                let sameWord = isLatin(character) && isLatin(characters[index - 1])
                if !sameWord, line.syllables[index] != line.syllables[index - 1] {
                    ranges.append(start..<index)
                    begin = index
                }
            } else {
                begin = index
            }
        }
        if let start = begin { ranges.append(start..<characters.count) }
        return ranges.compactMap { range in
            let latin = range.allSatisfy { isLatin(characters[$0]) }
            guard range.count <= (latin ? 7 : 3),
                  let start = range.lazy.map({ line.spans[$0].start }).min(),
                  let end = range.lazy.map({ line.spans[$0].end }).max(),
                  end - start >= emphasisMinMs else { return nil }
            let duration = end - start
            return Emphasis(range: range, start: start, end: end, fadeDuration: duration * 0.7,
                            stagger: duration * 0.3, amplitude: min(0.55 + (duration - emphasisMinMs) / 2500, 1))
        }
    }
}

/// 時刻の影響を受ける部分だけ、文字ごとの描き方を持つ。
enum LyricGlyphStyles: Equatable, Sendable {
    case uniform(LyricGlyphStyle)
    case timed(completed: Substring, changing: Substring, glyphs: [LyricGlyphStyle], remaining: Substring)
}

/// 1文字の描き方。fill は塗り、lift は浮き、glow は光の強さ（各 0...1）。
struct LyricGlyphStyle: Hashable, Sendable {
    static let completed = Self(fill: 1, lift: 1)
    var fill: CGFloat = 0
    var lift: CGFloat = 0
    var glow: CGFloat = 0

    var rounded: LyricGlyphStyle {
        LyricGlyphStyle(fill: (fill * 100).rounded() / 100, lift: (lift * 100).rounded() / 100, glow: (glow * 100).rounded() / 100)
    }

    var isMoving: Bool { (fill > 0 && fill < 1) || (lift > 0 && lift < 1) || glow > 0 }
}
