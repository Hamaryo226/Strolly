import Foundation

/// Apple Music の歌詞（TTML）を読む。Apple Music が返す形をすべて読む:
///
/// - 根の `itunes:timing` が時刻の細かさ。"Word"（音節ごと）・"Line"（行ごと）・"None"（時刻なし）
/// - 行は `<p begin=… end=…>`（`dur` だけのこともある）。`itunes:key`（"L1" など）で訳と結ぶ
/// - 音節ごとの時刻付きなら、行の中に `<span begin=… end=…>` が並ぶ（音節どうしは空白なしで続き、単語の間は
///   span の外の空白）
/// - 後ろで重ねて歌う声は `<span ttm:role="x-bg">`（中にも音節の span が並ぶ）。行の本文とは別に読む
/// - 歌う人は `ttm:agent`（行か、まとまりの `<div>` に付く。デュエットで2人目なら "v2"）。
///   `<head>` の `<ttm:agent type="person|group|other" xml:id="v1">` で、全員で歌う人（group）か分かる
/// - まとまり（`<div itunes:songPart="Verse">`）は、歌のどの部分か（Verse・Chorus など）
/// - 訳と読み（ローマ字など）は、新しい形では `<head>` の `<iTunesMetadata>` の `<translations>`・`<transliterations>`
///   の中の `<text for="L1">`（読みは音節ごとの時刻付きのこともある）。古い形では行の中の
///   `<span ttm:role="x-translation">`・`<span ttm:role="x-roman">`
/// - 作詞・作曲は `<songwriters><songwriter>`、曲の長さは `<body dur=…>`
/// - 時刻は「12.345」「1:02.345」「1:02:03.456」「12.345s」「250ms」の書き方がある
public enum TTMLLyrics {
    /// 時刻の細かさ（根の `itunes:timing`）
    public enum Timing: String, Sendable, Equatable {
        case word = "Word"
        case line = "Line"
        case none = "None"
    }

    /// 歌う人（`<ttm:agent>`）
    public struct Agent: Equatable, Sendable {
        public var id: String
        /// "person"・"group"（全員で歌う）・"other"
        public var kind: String?
        public var name: String?

        public var isGroup: Bool { kind == "group" }
    }

    /// 行の訳・読み。読みは音節ごとの時刻付きのこともある
    public struct Annotation: Equatable, Sendable {
        public var text: String
        public var words: [LyricTiming.Word] = []
        /// 後ろで重ねて歌う声の訳・読み
        public var background: String = ""
        public var language: String?
    }

    public struct Line: Equatable, Sendable {
        public var startMs: Int
        public var endMs: Int?
        public var text: String
        public var words: [LyricTiming.Word]
        /// 後ろで重ねて歌う声（前後の括弧は外す）。なければ空
        public var background: String = ""
        public var backgroundWords: [LyricTiming.Word] = []
        /// 歌う人（"v1"・"v2"・"v1000" など）。分からなければ nil
        public var agent: String?
        /// 訳と結ぶための印（`itunes:key`。"L1" など）
        public var key: String?
        /// 歌のどの部分か（"Verse"・"Chorus" など。`itunes:songPart`）
        public var songPart: String?
        /// 訳
        public var translation: Annotation?
        /// 読み（ローマ字など）
        public var transliteration: Annotation?
    }

    public struct Document: Equatable, Sendable {
        public var timing: Timing?
        public var language: String?
        /// 時刻付きの行（時刻のない歌詞なら空）
        public var lines: [Line]
        /// 時刻のない歌詞の行
        public var untimedLines: [String]
        public var agents: [String: Agent]
        public var songwriters: [String]
        /// 曲の長さ（`<body dur>`）
        public var durationMs: Int?
        /// 訳の言語（訳がなければ nil）
        public var translationLanguage: String?

        /// 全員で歌う人か（head で group と書かれた人。書かれていなければ、慣例の "v1000"）
        public func isGroup(_ agent: String?) -> Bool {
            guard let agent else { return false }
            if let known = agents[agent] { return known.isGroup }
            return agent == "v1000"
        }
    }

    /// 時刻付きの行（時刻がない・読めなければ nil）
    public static func parse(_ ttml: String) -> [Line]? {
        guard let document = parseDocument(ttml), !document.lines.isEmpty else { return nil }
        return document.lines
    }

    /// 歌詞全体を読む。歌詞が1行もなければ nil
    public static func parseDocument(_ ttml: String) -> Document? {
        guard let data = ttml.data(using: .utf8) else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.lines.isEmpty || !reader.untimed.isEmpty else { return nil }
        var lines = reader.lines.filter { !$0.text.isEmpty }
        // 訳・読みを行に結ぶ（行の中に書かれていれば、そちらを使う）
        for index in lines.indices {
            guard let key = lines[index].key else { continue }
            if lines[index].translation == nil { lines[index].translation = reader.translations[key] }
            if lines[index].transliteration == nil { lines[index].transliteration = reader.transliterations[key] }
        }
        let untimed = reader.untimed.filter { !$0.isEmpty }
        guard !lines.isEmpty || !untimed.isEmpty else { return nil }
        return Document(timing: reader.timing, language: reader.language, lines: lines, untimedLines: untimed,
                        agents: reader.agents, songwriters: reader.songwriters, durationMs: reader.durationMs,
                        translationLanguage: lines.lazy.compactMap { $0.translation?.language }.first
                            ?? (lines.contains { $0.translation != nil } ? reader.translationLanguage : nil))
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

    /// 空白を1つにまとめて、前後の空白を外す
    static func collapsed(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 後ろの声の前後の括弧を外す（単語の文字からも）
    static func stripParentheses(_ text: String, words: [LyricTiming.Word]) -> (String, [LyricTiming.Word]) {
        var text = collapsed(text)
        var words = words
        let opens: Set<Character> = ["(", "（"], closes: Set<Character> = [")", "）"]
        if let first = text.first, opens.contains(first) {
            text.removeFirst()
            if let index = words.firstIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                var word = words[index].text
                if let at = word.firstIndex(where: { opens.contains($0) }) { word.remove(at: at) }
                words[index].text = word
            }
        }
        if let last = text.last, closes.contains(last) {
            text.removeLast()
            if let index = words.lastIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                var word = words[index].text
                if let at = word.lastIndex(where: { closes.contains($0) }) { word.remove(at: at) }
                words[index].text = word
            }
        }
        words = words.filter { !$0.text.isEmpty }
        return (text.trimmingCharacters(in: .whitespaces), words)
    }

    // MARK: - 読み取り

    /// 文字をためる先（行の本文・後ろの声・行の中の訳・読み）
    private enum Target: Hashable {
        case main, background, translation, transliteration
    }

    /// 文字と音節をためる所
    private struct Collector {
        var text = ""
        var words: [LyricTiming.Word] = []
    }

    /// 開いている要素（属性は引き継ぐ）
    private struct Frame {
        var name: String
        var target: Target
        var agent: String?
        var language: String?
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var lines: [Line] = []
        var untimed: [String] = []
        var timing: Timing?
        var language: String?
        var durationMs: Int?
        var agents: [String: Agent] = [:]
        var songwriters: [String] = []
        var translations: [String: Annotation] = [:]
        var transliterations: [String: Annotation] = [:]
        var translationLanguage: String?

        private var stack: [Frame] = []
        private var inHead = false
        private var inBody = false

        // head の中
        private var agent: Agent?
        private var readingAgentName = false
        private var songwriter: String?
        /// 訳・読みの一覧の中（どちらか・言語）
        private var annotationKind: Target?
        private var annotationLanguage: String?
        /// 訳・読みの1行（`<text for=…>`）
        private var annotationKey: String?

        // body の中
        private var songPart: String?
        private var line: Line?
        private var untimedText: String?
        private var collectors: [Target: Collector] = [:]
        /// 今いる時刻付きの span（中の文字を1つの音節にする）
        private var word: (target: Target, word: LyricTiming.Word, depth: Int)?

        private var target: Target { stack.last?.target ?? .main }

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        /// 属性を、前置き（ttm: など）を外した名前で引けるようにする
        private static func attributes(_ raw: [String: String]) -> [String: String] {
            var result: [String: String] = [:]
            for (name, value) in raw {
                let key = name == "xml:id" ? "id" : name == "xml:lang" ? "lang" : local(name)
                result[key] = value
            }
            return result
        }

        private static func timing(_ attributes: [String: String]) -> (start: Int, end: Int?)? {
            guard let start = attributes["begin"].flatMap(TTMLLyrics.milliseconds) else { return nil }
            let end = attributes["end"].flatMap(TTMLLyrics.milliseconds)
                ?? attributes["dur"].flatMap(TTMLLyrics.milliseconds).map { start + $0 }
            return (start, end.map { max($0, start) })
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes raw: [String: String] = [:]) {
            let local = Self.local(name)
            let attributes = Self.attributes(raw)
            let parent = stack.last
            var frame = Frame(name: local, target: parent?.target ?? .main,
                              agent: attributes["agent"] ?? parent?.agent,
                              language: attributes["lang"] ?? parent?.language)
            defer { stack.append(frame) }

            switch local {
            case "tt":
                timing = attributes["timing"].flatMap { Timing(rawValue: $0.capitalized) }
                language = attributes["lang"]
            case "head":
                inHead = true
            case "body":
                inBody = true
                durationMs = attributes["dur"].flatMap(TTMLLyrics.milliseconds)
            default:
                break
            }

            if inHead {
                switch local {
                case "agent":
                    if let id = attributes["id"] { agent = Agent(id: id, kind: attributes["type"], name: nil) }
                case "name" where agent != nil:
                    readingAgentName = true
                case "songwriter":
                    songwriter = ""
                case "translations", "translation":
                    annotationKind = .translation
                    if local == "translation" {
                        annotationLanguage = attributes["lang"]
                        translationLanguage = translationLanguage ?? attributes["lang"]
                    }
                case "transliterations", "transliteration":
                    annotationKind = .transliteration
                    if local == "transliteration" { annotationLanguage = attributes["lang"] }
                case "text" where annotationKind != nil:
                    annotationKey = attributes["for"]
                    collectors = [:]
                    word = nil
                    frame.target = .main
                case "span" where annotationKey != nil:
                    openSpan(attributes, frame: &frame)
                default:
                    break
                }
                return
            }

            guard inBody else { return }
            switch local {
            case "div":
                songPart = attributes["songPart"] ?? attributes["song-part"]
            case "p":
                collectors = [:]
                word = nil
                frame.target = .main
                if let time = Self.timing(attributes) {
                    line = Line(startMs: time.start, endMs: time.end, text: "", words: [], agent: frame.agent,
                                key: attributes["key"], songPart: songPart)
                } else {
                    untimedText = ""
                }
            case "span" where line != nil || untimedText != nil:
                openSpan(attributes, frame: &frame)
            case "br" where line != nil || untimedText != nil:
                characters(" ")
            default:
                break
            }
        }

        /// span の中の文字のため先（役目で決める）と、時刻付きなら音節を始める
        private func openSpan(_ attributes: [String: String], frame: inout Frame) {
            switch attributes["role"] {
            case "x-bg": frame.target = .background
            case "x-translation": frame.target = .translation
            case "x-roman", "x-transliteration", "x-pronunciation": frame.target = .transliteration
            default: break
            }
            if frame.target != target { flushWord() }
            guard let time = Self.timing(attributes) else { return }
            flushWord()
            word = (frame.target, LyricTiming.Word(startMs: time.start, endMs: time.end ?? time.start, text: ""),
                    stack.count + 1)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let local = Self.local(name)
            let depth = stack.count
            defer { if !stack.isEmpty { stack.removeLast() } }
            if let open = word, depth <= open.depth { flushWord() }

            if inHead {
                switch local {
                case "head":
                    inHead = false
                case "agent":
                    if let finished = agent { agents[finished.id] = finished }
                    agent = nil
                case "name":
                    readingAgentName = false
                case "songwriter":
                    if let name = songwriter.map(TTMLLyrics.collapsed), !name.isEmpty { songwriters.append(name) }
                    songwriter = nil
                case "translations", "transliterations":
                    annotationKind = nil
                case "translation", "transliteration":
                    annotationLanguage = nil
                case "text" where annotationKey != nil:
                    finishAnnotation()
                default:
                    break
                }
                return
            }

            switch local {
            case "body":
                inBody = false
            case "div":
                songPart = nil
            case "p":
                finishLine()
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inHead {
                if readingAgentName, var current = agent {
                    current.name = (current.name ?? "") + string
                    agent = current
                }
                if songwriter != nil { songwriter? += string }
                if annotationKey != nil { characters(string) }
                return
            }
            guard line != nil || untimedText != nil else { return }
            characters(string)
        }

        /// 文字を今のため先に足す。音節の中ならその音節に、音節の外（単語の間の空白）なら前の音節の後ろに付ける
        private func characters(_ string: String) {
            let target = target
            if untimedText != nil, target == .main { untimedText? += string }
            var collector = collectors[target] ?? Collector()
            collector.text += string
            if word?.target == target {
                word?.word.text += string
            } else if !collector.words.isEmpty {
                collector.words[collector.words.count - 1].text += string
            }
            collectors[target] = collector
        }

        private func flushWord() {
            guard let finished = word else { return }
            word = nil
            guard !finished.word.text.isEmpty else { return }
            collectors[finished.target, default: Collector()].words.append(finished.word)
        }

        private func annotation(_ target: Target, language: String?) -> Annotation? {
            guard let collector = collectors[target] else { return nil }
            let text = TTMLLyrics.collapsed(collector.text)
            guard !text.isEmpty else { return nil }
            var result = Annotation(text: text, words: collector.words, language: language)
            if target == .main, let background = collectors[.background] {
                result.background = TTMLLyrics.stripParentheses(background.text, words: []).0
            }
            return result
        }

        private func finishAnnotation() {
            flushWord()
            defer { annotationKey = nil; collectors = [:] }
            guard let key = annotationKey, let kind = annotationKind,
                  let result = annotation(.main, language: annotationLanguage) else { return }
            switch kind {
            case .translation: if translations[key] == nil { translations[key] = result }
            default: if transliterations[key] == nil { transliterations[key] = result }
            }
        }

        private func finishLine() {
            flushWord()
            defer { line = nil; untimedText = nil; collectors = [:] }
            if let text = untimedText {
                untimed.append(TTMLLyrics.collapsed(text))
                return
            }
            guard var finished = line else { return }
            let main = collectors[.main] ?? Collector()
            // 単語の前後の空白が重なった所は1つにする（LRC の単語ごとの時刻と同じ形）
            finished.text = TTMLLyrics.collapsed(main.text)
            finished.words = main.words
            if let background = collectors[.background] {
                (finished.background, finished.backgroundWords) = TTMLLyrics.stripParentheses(background.text,
                                                                                             words: background.words)
            }
            // 後ろの声だけの行（本文がない）は、その声を本文として出す（捨てると、その行が丸ごと出なくなる）
            if finished.text.isEmpty, !finished.background.isEmpty {
                (finished.text, finished.words) = (finished.background, finished.backgroundWords)
                (finished.background, finished.backgroundWords) = ("", [])
            }
            let language = stack.last?.language
            finished.translation = annotation(.translation, language: nil)
            finished.transliteration = annotation(.transliteration, language: nil)
            if finished.translation != nil { translationLanguage = translationLanguage ?? language }
            let lastEnd = (finished.words + finished.backgroundWords).map(\.endMs).max()
            if finished.endMs == nil { finished.endMs = lastEnd }
            lines.append(finished)
        }
    }
}
