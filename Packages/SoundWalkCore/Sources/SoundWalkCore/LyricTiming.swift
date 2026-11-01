import Foundation

/// 歌詞の塗りの時刻。行の文字1つずつに「塗り始め〜塗り終わり」を決める。
///
/// - 単語（文字）ごとの時刻が分かる歌詞は、その時刻に合わせる。単語の中の文字は、読みの長さ（日本語はおおよその拍、
///   英語などは音節）に合わせて割り振る
/// - 時刻の単語と行の文字が少し食い違っても（空白・記号・全角半角・大文字小文字）、合う文字どうしを結び、
///   合わない文字は前後の時刻から補う
/// - 行ごとの時刻しかない歌詞は、行の始まりから終わりまでを、文字の読みの長さに合わせて割り振る
public enum LyricTiming {
    /// 行の時刻や推定した文字の時刻ではなく、取得元に実際の単語時刻があるか。
    public static func hasTimedWords(_ words: [Word]) -> Bool {
        words.contains { $0.startMs >= 0 && $0.endMs >= $0.startMs
            && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// 歌詞を遅らせる、音の出口の遅れ（ミリ秒）。
    /// Bluetooth では0。ミュージックの再生位置は、Bluetooth の遅れをすでに見込んだ値になっていて、
    /// さらに差し引くと塗りが歌より遅れる（実機で、Bluetooth のときだけ塗りが遅れた）。
    /// ほかの出力は、OS が報告した遅れを 300ms まで差し引く。非数・負数は0
    public static func outputDelayMs(reportedSeconds: Double, isBluetooth: Bool) -> Int {
        guard !isBluetooth, reportedSeconds.isFinite, reportedSeconds > 0 else { return 0 }
        return Int((min(reportedSeconds, 0.3) * 1000).rounded())
    }

    /// 1文字の塗りの時刻（ミリ秒）。空白や記号は start == end（一瞬で塗る）
    public struct Span: Equatable, Sendable, Codable {
        public var start: Double
        public var end: Double

        public init(start: Double, end: Double) {
            self.start = start
            self.end = end
        }

        /// この時刻での塗りの進み（0...1）
        public func progress(at ms: Double) -> Double {
            guard end > start else { return ms >= start ? 1 : 0 }
            return min(max((ms - start) / (end - start), 0), 1)
        }
    }

    /// 単語（文字）の時刻
    public struct Word: Equatable, Sendable, Codable {
        public var startMs: Int
        public var endMs: Int
        public var text: String

        public init(startMs: Int, endMs: Int, text: String) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    /// 行ごとの時刻しかないとき、1拍にかける長さの上限（ミリ秒）。次の行まで長く空いても、
    /// 短い行をゆっくり塗りすぎないように（伸ばして歌う所もあるので、上限は少し長め）
    public static let maxMsPerBeat: Double = 650
    /// 行ごとの時刻しかないときの、塗る長さの下限（ミリ秒）
    public static let minimumLineMs: Double = 1200

    // MARK: - 文字ごとの時刻

    /// 単語の時刻から、行の文字ごとの時刻。合わせられなければ nil（行ごとの時刻で割り振る）
    public static func spans(text: String, words: [Word]) -> [Span]? {
        syllables(text: text, words: words)?.spans
    }

    /// 単語の時刻から、行の文字ごとの時刻と、文字ごとにどの単語（音節。words の番号）から来たか
    /// （合わなかった文字・空白は -1）。合わせられなければ nil
    public static func syllables(text: String, words: [Word]) -> (spans: [Span], syllables: [Int])? {
        let characters = Array(text)
        guard !characters.isEmpty, !words.isEmpty else { return nil }
        // 単語の文字を1つずつに分け、単語の時間を読みの長さで割り振る
        var timed: [(character: Character, span: Span, word: Int)] = []
        for (wordIndex, word) in words.enumerated() where word.endMs >= word.startMs {
            let letters = Array(word.text)
            let weights = beatWeights(letters)
            let total = weights.reduce(0, +)
            var cursor = Double(word.startMs)
            let length = Double(word.endMs - word.startMs)
            for (letter, weight) in zip(letters, weights) {
                let share = total > 0 ? length * weight / total : 0
                timed.append((letter, Span(start: cursor, end: cursor + share), wordIndex))
                cursor += share
            }
        }
        guard !timed.isEmpty else { return nil }

        // 行の文字と結ぶ。空白・記号は飛ばして、合う文字を少し先まで探す
        var result: [Span?] = Array(repeating: nil, count: characters.count)
        var origin = Array(repeating: -1, count: characters.count)
        var next = 0
        var matched = 0
        let comparable = characters.filter { !isSilent($0) }.count
        for (index, character) in characters.enumerated() where !isSilent(character) {
            let key = normalized(character)
            let window = timed[next..<min(timed.count, next + 6)]
            guard let found = window.firstIndex(where: { normalized($0.character) == key }) else { continue }
            result[index] = timed[found].span
            origin[index] = timed[found].word
            next = found + 1
            matched += 1
        }
        // 半分も合わなければ別の歌詞とみなす
        guard comparable > 0, Double(matched) >= Double(comparable) * 0.6 else { return nil }
        return (fill(result, characters: characters), origin)
    }

    /// 行ごとの時刻しかないとき、行の始まりから塗り終える時刻までを、文字の読みの長さに合わせて割り振る
    public static func estimatedSpans(text: String, startMs: Int, deadlineMs: Int) -> [Span] {
        let characters = Array(text)
        let weights = beatWeights(characters)
        let total = weights.reduce(0, +)
        let start = Double(startMs)
        let available = max(Double(deadlineMs - startMs), 1)
        // 次の行まで長く空くときは、歌っている長さの見込みまでで塗り終える
        let expected = max(minimumLineMs, total * maxMsPerBeat)
        let length = min(available, expected)
        var cursor = start
        return weights.map { weight in
            let share = total > 0 ? length * weight / total : 0
            defer { cursor += share }
            return Span(start: cursor, end: cursor + share)
        }
    }

    /// 合わなかった文字の時刻を、前後の合った文字から補う（前の文字の終わりから次の文字の始まりまで）
    private static func fill(_ spans: [Span?], characters: [Character]) -> [Span] {
        var result: [Span] = []
        var index = 0
        let firstStart = spans.compactMap { $0 }.first?.start ?? 0
        while index < spans.count {
            if let span = spans[index] {
                result.append(span)
                index += 1
                continue
            }
            // 合わなかった文字が続く所をまとめて、前後の間に並べる
            var end = index
            while end < spans.count, spans[end] == nil { end += 1 }
            let from = result.last?.end ?? firstStart
            let to = end < spans.count ? spans[end]!.start : from
            let gap = Array(characters[index..<end])
            let weights = beatWeights(gap)
            let total = weights.reduce(0, +)
            var cursor = from
            for weight in weights {
                let share = total > 0 ? (to - from) * weight / total : 0
                result.append(Span(start: cursor, end: cursor + share))
                cursor += share
            }
            index = end
        }
        return result
    }

    // MARK: - 読みの長さ

    /// 文字ごとの読みの長さ（おおよその拍の数）。空白・記号は0
    /// - かな: 1拍。小さい「ゃゅょぁぃぅぇぉゎ」は前の字とまとまるので少しだけ
    /// - 漢字: 読みが2拍ほどになることが多い
    /// - 英字などの単語: 母音のまとまりを音節として数え、単語の中の文字に均等に分ける
    public static func beatWeights(_ characters: [Character]) -> [Double] {
        var weights = Array(repeating: 0.0, count: characters.count)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if isLatinLetter(character) {
                var end = index
                while end < characters.count, isLatinLetter(characters[end]) || characters[end] == "'" { end += 1 }
                let word = characters[index..<end]
                let letters = word.filter { $0 != "'" }.count
                let perLetter = Double(syllables(in: String(word))) / Double(max(letters, 1))
                for k in index..<end where characters[k] != "'" { weights[k] = perLetter }
                index = end
                continue
            }
            weights[index] = weight(of: character)
            index += 1
        }
        return weights
    }

    private static func weight(of character: Character) -> Double {
        if isSilent(character) { return 0 }
        guard let scalar = character.unicodeScalars.first else { return 0 }
        let value = scalar.value
        if "ゃゅょぁぃぅぇぉゎャュョァィゥェォヮ".contains(character) { return 0.35 }
        switch value {
        case 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return 1   // かな（ー・っも1拍）
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x3005: return 1.8           // 漢字・々
        case 0xAC00...0xD7AF: return 1                                                         // ハングル
        case 0x30...0x39, 0xFF10...0xFF19: return 1                                            // 数字
        default: return 1
        }
    }

    /// 英語などの単語の音節の数（母音のまとまりの数。語末の黙字の e は数えない）
    static func syllables(in word: String) -> Int {
        let letters = Array(word.lowercased().filter(\.isLetter))
        guard !letters.isEmpty else { return 1 }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y", "à", "á", "â", "ä", "è", "é", "ê", "ë", "ì", "í",
                                      "î", "ï", "ò", "ó", "ô", "ö", "ù", "ú", "û", "ü"]
        var count = 0
        var previousVowel = false
        for letter in letters {
            let vowel = vowels.contains(letter)
            if vowel && !previousVowel { count += 1 }
            previousVowel = vowel
        }
        if letters.count > 2, letters.last == "e", !vowels.contains(letters[letters.count - 2]), count > 1 { count -= 1 }
        return max(count, 1)
    }

    /// 空白・記号（読まない文字）
    public static func isSilent(_ character: Character) -> Bool {
        character.isWhitespace || character.isPunctuation || character.isSymbol
            || "・〜～ 　".contains(character)
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        return scalar.value < 0x0250 || (0xFF21...0xFF5A).contains(scalar.value)
    }

    /// 比べるための形（全角英数は半角に、大文字は小文字に、カタカナはひらがなに）
    private static func normalized(_ character: Character) -> String {
        String(character)
            .applyingTransform(.fullwidthToHalfwidth, reverse: false)?
            .applyingTransform(.hiraganaToKatakana, reverse: true)?
            .lowercased() ?? String(character).lowercased()
    }

    // MARK: - 後ろで重ねて歌う声（括弧の中）

    /// 行の中の括弧（「( )」「（ ）」）の中を、後ろで重ねて歌う声として本文から分ける
    /// （本文に「本文 (声)」と書かれている場合も扱う）。
    /// 単語の時刻があれば、単語も本文と声に分ける（括弧をまたぐ単語は、同じ時刻で両方に分ける）。
    /// 括弧がない・行全体が括弧の中（声だけの行は、そのまま本文として出す）なら nil
    public static func splitBackground(text: String, words: [Word])
        -> (text: String, words: [Word], background: String, backgroundWords: [Word])? {
        let opens: Set<Character> = ["(", "（"], closes: Set<Character> = [")", "）"]
        guard text.contains(where: { opens.contains($0) }) else { return nil }
        // 単語の時刻がなければ、行の文字全体を1つの単語のように扱う
        let pieces = words.isEmpty ? [Word(startMs: 0, endMs: 0, text: text)] : words
        var depth = 0
        var main = "", background = ""
        var mainWords: [Word] = [], backgroundWords: [Word] = []
        for piece in pieces {
            var mainPart = "", backgroundPart = ""
            for character in piece.text {
                if opens.contains(character) {
                    // 別の括弧の声との間は空ける
                    if depth == 0, !background.isEmpty || !backgroundPart.isEmpty { backgroundPart += " " }
                    depth += 1
                    continue
                }
                if closes.contains(character) {
                    depth = max(depth - 1, 0)
                    continue
                }
                if depth > 0 {
                    backgroundPart.append(character)
                } else {
                    mainPart.append(character)
                }
            }
            main += mainPart
            background += backgroundPart
            if !mainPart.isEmpty { mainWords.append(Word(startMs: piece.startMs, endMs: piece.endMs, text: mainPart)) }
            if !backgroundPart.trimmingCharacters(in: .whitespaces).isEmpty {
                backgroundWords.append(Word(startMs: piece.startMs, endMs: piece.endMs, text: backgroundPart))
            }
        }
        let collapse = { (value: String) in
            value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let mainText = collapse(main), backgroundText = collapse(background)
        guard !mainText.isEmpty, !backgroundText.isEmpty else { return nil }
        return (mainText, words.isEmpty ? [] : mainWords, backgroundText, words.isEmpty ? [] : backgroundWords)
    }

    // MARK: - 単語ごとの時刻付きの LRC

    /// 単語ごとの時刻付きの LRC（「[00:12.34] <00:12.34> Hello <00:12.80> world <00:13.20>」）の1行の本文を読む。
    /// 単語の終わりは次の印の時刻。最後の単語に終わりの印がなければ fallbackEndMs（次の行の始まり）まで。
    /// 印がなければ nil
    public static func parseWordTags(_ body: String, lineStartMs: Int,
                                     fallbackEndMs: Int) -> (text: String, words: [Word], endMs: Int)? {
        let pattern = try! NSRegularExpression(pattern: #"<(\d+):(\d+(?:\.\d+)?)>"#)
        let ns = body as NSString
        let matches = pattern.matches(in: body, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        func ms(_ match: NSTextCheckingResult) -> Int {
            let minutes = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let seconds = Double(ns.substring(with: match.range(at: 2))) ?? 0
            return Int(((minutes * 60 + seconds) * 1000).rounded())
        }
        // 印で区切った文字のまとまり（最初の印より前の文字は、行の始まりから）
        var pieces: [(start: Int, text: String)] = [(lineStartMs, ns.substring(to: matches[0].range.location))]
        for (index, match) in matches.enumerated() {
            let from = match.range.location + match.range.length
            let to = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            pieces.append((ms(match), ns.substring(with: NSRange(location: from, length: to - from))))
        }
        var words: [Word] = []
        for (index, piece) in pieces.enumerated() where !piece.text.isEmpty {
            let end = index + 1 < pieces.count ? pieces[index + 1].start : max(fallbackEndMs, piece.start)
            words.append(Word(startMs: piece.start, endMs: max(end, piece.start), text: piece.text))
        }
        // 単語の前後の空白が重なった所は1つにする
        let text = words.map(\.text).joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (text, words, words.last?.endMs ?? lineStartMs)
    }
}
