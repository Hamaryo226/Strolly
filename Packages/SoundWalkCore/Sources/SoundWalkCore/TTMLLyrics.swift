import Foundation

/// Apple Music の歌詞（TTML）を読む。
///
/// 行は `<p begin=… end=…>`。単語（音節）ごとの時刻付きなら、行の中に `<span begin=… end=…>` が並ぶ
/// （音節どうしは空白なしで続き、単語の間は span の外の空白）。
/// 時刻は「12.345」「1:02.345」「1:02:03.456」「12.345s」の書き方がある。
/// 後ろで重ねて歌う声（`ttm:role="x-bg"`）と、`<head>` の中（訳など）は読まない
public enum TTMLLyrics {
    public struct Line: Equatable, Sendable {
        public var startMs: Int
        public var endMs: Int?
        public var text: String
        public var words: [LyricTiming.Word]
    }

    public static func parse(_ ttml: String) -> [Line]? {
        guard let data = ttml.data(using: .utf8) else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.lines.isEmpty else { return nil }
        let lines = reader.lines.filter { !$0.text.isEmpty }
        return lines.isEmpty ? nil : lines
    }

    /// 時刻（ミリ秒）。読めなければ nil
    public static func milliseconds(_ value: String) -> Int? {
        var text = value.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("ms") { return Double(text.dropLast(2)).map { Int($0.rounded()) } }
        if text.hasSuffix("s") { text.removeLast() }
        var seconds = 0.0
        for part in text.split(separator: ":", omittingEmptySubsequences: false) {
            guard let number = Double(part) else { return nil }
            seconds = seconds * 60 + number
        }
        return Int((seconds * 1000).rounded())
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var lines: [Line] = []
        private var line: Line?
        /// 読み飛ばしている要素の深さ（head・後ろの声の中）
        private var skipping = 0
        /// 今いる時刻付きの span（中の文字を1つの単語にする）
        private var word: LyricTiming.Word?
        private var spanDepth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            if skipping > 0 || local == "head" || attributes["ttm:role"] == "x-bg" {
                skipping += 1
                return
            }
            switch local {
            case "p":
                guard let start = attributes["begin"].flatMap(TTMLLyrics.milliseconds) else { return }
                line = Line(startMs: start, endMs: attributes["end"].flatMap(TTMLLyrics.milliseconds), text: "", words: [])
            case "span" where line != nil:
                spanDepth += 1
                if let start = attributes["begin"].flatMap(TTMLLyrics.milliseconds) {
                    flushWord()
                    let end = attributes["end"].flatMap(TTMLLyrics.milliseconds) ?? start
                    word = LyricTiming.Word(startMs: start, endMs: max(end, start), text: "")
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if skipping > 0 { skipping -= 1; return }
            let local = name.split(separator: ":").last.map(String.init) ?? name
            switch local {
            case "span" where line != nil:
                spanDepth -= 1
                if spanDepth == 0 { flushWord() }
            case "p":
                flushWord()
                guard var finished = line else { return }
                // 単語の前後の空白が重なった所は1つにする（LRC の単語ごとの時刻と同じ形）
                finished.text = finished.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if finished.words.isEmpty == false, finished.endMs == nil { finished.endMs = finished.words.last?.endMs }
                lines.append(finished)
                line = nil
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard skipping == 0, var current = line else { return }
            current.text += string
            if word != nil {
                word?.text += string
            } else if !current.words.isEmpty {
                // 単語の間の空白は、前の単語の後ろに付ける
                current.words[current.words.count - 1].text += string
            }
            line = current
        }

        private func flushWord() {
            guard let finished = word else { return }
            word = nil
            guard !finished.text.isEmpty else { return }
            line?.words.append(finished)
        }
    }
}
