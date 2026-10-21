import Foundation
import SoundWalkCore

/// プチリリ（https://petitlyrics.com 、株式会社シンクパワー）の歌詞を、公式アプリが使っている窓口から取る。
///
/// **非公式の利用**: 公開された API ではなく、規約上は認められていない使い方。個人の端末で使う前提で、
/// LRCLIB で見つからなかった曲だけ探す（設定でオフにできる）。予告なく使えなくなることがある。
///
/// 文字ごとの時刻付き（lyricsType=3）の歌詞を取る。答えは XML で、歌詞は Base64 で包まれた別の XML:
/// `<wsy><line><linestring>行</linestring><word><starttime>ms</starttime><endtime>ms</endtime>
/// <wordstring>字</wordstring></word>…</line>…</wsy>`。空の行は間奏
enum PetitLyrics {
    private static let endpoint = URL(string: "https://p0.petitlyrics.com/api/GetPetitLyricsData.php")!
    /// 公式アプリの識別子（公開されているプラグインと同じ値）
    private static let clientAppID = "p1110417"
    /// 長さがこれ以上違う曲は別の版（ライブ版など）とみなして使わない（ミリ秒）
    private static let durationTolerance = 8000

    /// 見つからなければ .some(nil)、通信できなければ nil
    static func search(_ track: TrackInfo, session: URLSession) async -> [LyricLine]?? {
        // 曲名の飾り（「- Remastered」「(feat. 〇〇)」など）を外した形でも探す
        let titles = LyricsQuery.titleVariants(track.title)
        let artist = LyricsQuery.artistVariants(track.artist)[0]
        var failed = false
        for title in [titles[0], titles[titles.count - 1]].reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            switch await search(title: title, artist: artist, durationMs: track.durationMs, session: session) {
            case .some(.some(let lines)): return .some(lines)
            case .some(.none): continue
            case .none: failed = true
            }
        }
        return failed ? nil : .some(nil)
    }

    private static func search(title: String, artist: String, durationMs: Int,
                               session: URLSession) async -> [LyricLine]?? {
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "clientAppId", value: clientAppID),
            URLQueryItem(name: "lyricsType", value: "3"),
            URLQueryItem(name: "terminalType", value: "10"),
            URLQueryItem(name: "key_title", value: title),
            URLQueryItem(name: "key_artist", value: artist),
        ]
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // フォームの値の「+」は空白と読まれるので、符号にしておく
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 混んでいる・サーバーの不具合は「見つからない」ではなく「分からない」（あとで探し直す）
            if status == 429 || (500..<600).contains(status) { return nil }
            guard status == 200, let xml = String(data: data, encoding: .utf8) else { return .some(nil) }
            return .some(parseResponse(xml, durationMs: durationMs))
        } catch {
            return nil
        }
    }

    /// 答えの XML から、文字ごとの時刻付きの歌詞を取り出す
    static func parseResponse(_ xml: String, durationMs: Int) -> [LyricLine]? {
        guard let song = first("song", in: xml),
              first("lyricsType", in: song) == "3",
              let encoded = first("lyricsData", in: song),
              let decoded = Data(base64Encoded: encoded.filter { !$0.isWhitespace }),
              let wsy = String(data: decoded, encoding: .utf8) else { return nil }
        if let duration = first("duration", in: song).flatMap(Int.init), duration > 0,
           abs(duration - durationMs) > durationTolerance {
            return nil
        }
        return parseWSY(wsy)
    }

    /// 文字ごとの時刻付きの歌詞（wsy）を読む
    static func parseWSY(_ wsy: String) -> [LyricLine]? {
        let entries = all("line", in: wsy).compactMap { line -> (ms: Int, text: String, words: [LyricWord], endMs: Int?)? in
            let words = all("word", in: line).compactMap { word -> LyricWord? in
                guard let start = first("starttime", in: word).flatMap(Int.init),
                      let end = first("endtime", in: word).flatMap(Int.init) else { return nil }
                return LyricWord(startMs: start, endMs: end, text: unescape(first("wordstring", in: word) ?? ""))
            }
            guard let start = words.first?.startMs else { return nil }
            let text = unescape(first("linestring", in: line) ?? "").trimmingCharacters(in: .whitespaces)
            return (start, text, text.isEmpty ? [] : words, words.last?.endMs)
        }
        return LyricsService.timeline(entries)
    }

    // MARK: - 小さな XML の読み取り（決まった形の答えだけを読む）

    private static func first(_ tag: String, in text: String) -> String? {
        all(tag, in: text).first
    }

    private static func all(_ tag: String, in text: String) -> [String] {
        var results: [String] = []
        var rest = text[...]
        while let open = rest.range(of: "<\(tag)>"), let close = rest.range(of: "</\(tag)>", range: open.upperBound..<rest.endIndex) {
            results.append(String(rest[open.upperBound..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return results
    }

    /// 文字の参照を元の文字に戻す。名前の参照（&amp; など）と、数字の参照（&#039; や &#x27;）の両方
    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            guard let semicolon = rest[amp...].prefix(12).firstIndex(of: ";") else {
                result += rest[amp...]
                return result
            }
            let name = rest[rest.index(after: amp)..<semicolon]
            if let character = character(for: name) {
                result.append(character)
            } else {
                result += rest[amp...semicolon]
            }
            rest = rest[rest.index(after: semicolon)...]
        }
        return result + rest
    }

    private static func character(for name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.hasPrefix("x") || digits.hasPrefix("X")
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}
