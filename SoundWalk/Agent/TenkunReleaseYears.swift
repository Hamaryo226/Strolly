import Foundation
import SoundWalkCore

/// 発売年の条件。年の境界は両端を含む。
struct TenkunReleaseYears: Equatable, Sendable {
    let first: Int?
    let last: Int?
    private static let catalogCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    var label: String {
        switch (first, last) {
        case let (first?, last?) where first == last: "\(first)年"
        case let (first?, last?): "\(first)年〜\(last)年"
        case let (first?, nil): "\(first)年以降"
        case let (nil, last?): "\(last)年まで"
        default: "発売年指定なし"
        }
    }

    func contains(_ date: Date?) -> Bool {
        guard let date else { return false }
        // MusicKit の日付だけの値を、端末の時差で前年にずらさない。
        let year = Self.catalogCalendar.component(.year, from: date)
        return year >= (first ?? 1) && year <= (last ?? 9999)
    }

    struct Query: Equatable {
        let years: TenkunReleaseYears
        let subject: String
    }

    static func parse(_ input: String, now: Date = Date()) -> Query? {
        let punctuation = CharacterSet(charactersIn: "。？！?!、,").union(.whitespacesAndNewlines)
        let text = input.folding(options: .widthInsensitive, locale: nil).trimmingCharacters(in: punctuation)
        let current = Calendar(identifier: .gregorian).component(.year, from: now)
        if let query = parsePrefix(text, current: current, punctuation: punctuation) { return query }
        // 「米津玄師の2020年の曲」のように、先に対象を指定する言い方。
        for index in text.indices where text[index] == "の" && index != text.startIndex {
            let suffix = String(text[text.index(after: index)...])
            guard let query = parsePrefix(suffix, current: current, punctuation: punctuation) else { continue }
            return Query(years: query.years, subject: String(text[...index]) + (query.subject.isEmpty ? "曲" : query.subject))
        }
        return nil
    }

    private static func parsePrefix(_ text: String, current: Int, punctuation: CharacterSet) -> Query? {
        guard let (first, initialRest) = consumeYear(text, current: current) else { return nil }
        var rest = initialRest
        let years: Self
        if let marker = rest.prefixMatch(of: #/(?:から(?!先)|[〜～~–—-])\s*/#) {
            rest = String(rest[marker.range.upperBound...])
            if let (last, remaining) = consumeYear(rest, current: current) {
                guard first <= last else { return nil }
                rest = remaining.replacingOccurrences(of: #"^まで\s*"#, with: "", options: .regularExpression)
                years = Self(first: first, last: last)
            } else {
                guard marker.0.hasPrefix("から") else { return nil }
                years = Self(first: first, last: nil)
            }
        } else if let marker = rest.prefixMatch(of: #/(まで|以前|より前|以降|から先|より後)\s*/#) {
            rest = String(rest[marker.range.upperBound...])
            years = switch marker.1 {
            case "より前": Self(first: nil, last: first - 1)
            case "まで", "以前": Self(first: nil, last: first)
            case "より後": Self(first: first + 1, last: nil)
            default: Self(first: first, last: nil)
            }
        } else {
            // 「2020年8月」や「2020年代」は、単年の条件とは別に扱う。
            guard !rest.hasPrefix("代"), !rest.hasPrefix("度"), rest.prefixMatch(of: #/[0-9]+(?:月|日)/#) == nil else { return nil }
            years = Self(first: first, last: first)
        }

        if let connector = rest.prefixMatch(of: #/(?:に?(?:発売された|リリースされた|出た)|発売の?|リリースの?|の|は|なら|だと|も|で)\s*/#) {
            rest = String(rest[connector.range.upperBound...])
        }
        let subject = rest.trimmingCharacters(in: punctuation)
        return Query(years: years, subject: subject.wholeMatch(of: #/(?:お願い(?:します)?|教えて(?:ください)?)/#) == nil ? subject : "")
    }

    private static func consumeYear(_ text: String, current: Int) -> (Int, String)? {
        let year: Int
        let end: String.Index
        if let match = text.prefixMatch(of: #/([0-9]{4})\s*年?\s*/#), let value = Int(match.1) {
            // 「2020年」か「2020〜2022年」の始点を読む。
            let suffix = text[match.range.upperBound...]
            guard match.0.contains("年") || suffix.first.map({ "〜～~–—-".contains($0) }) == true else { return nil }
            year = value
            end = match.range.upperBound
        } else if let match = text.prefixMatch(of: #/(今年|ことし|去年|昨年|きょねん|一昨年|おととし|おととせ)\s*/#) {
            year = switch match.1 {
            case "今年", "ことし": current
            case "去年", "昨年", "きょねん": current - 1
            default: current - 2
            }
            end = match.range.upperBound
        } else if let match = text.prefixMatch(of: #/([0-9一二三四五六七八九十]{1,4})\s*年前\s*/#),
                  let offset = TenkunRecords.periodNumber(String(match.1)) {
            year = current - offset
            end = match.range.upperBound
        } else {
            return nil
        }
        guard (1...9999).contains(year) else { return nil }
        return (year, String(text[end...]))
    }
}

/// Apple Music の検索語と、年付きの選曲で使うジャンル名の表記ゆれ。
enum TenkunReleaseGenre: String, CaseIterable {
    case jPop = "J-Pop", kPop = "K-Pop", jazz = "ジャズ", rock = "ロック", anime = "アニメ"
    case classical = "クラシック", hipHop = "ヒップホップ", rhythmAndBlues = "R&B", pop = "ポップ"
    case electronic = "エレクトロニック", reggae = "レゲエ", metal = "メタル"

    var names: [String] {
        switch self {
        case .jPop: [rawValue, "Jポップ"]
        case .kPop: [rawValue, "Kポップ"]
        case .jazz: [rawValue, "Jazz"]
        case .rock: [rawValue, "Rock"]
        case .anime: [rawValue, "アニソン", "アニメソング", "Anime"]
        case .classical: [rawValue, "Classical"]
        case .hipHop: [rawValue, "Hip-Hop", "ラップ"]
        case .rhythmAndBlues: [rawValue, "R&B／ソウル", "ソウル"]
        case .pop: [rawValue, "Pop"]
        case .electronic: [rawValue, "Electronic", "EDM", "ダンス"]
        case .reggae: [rawValue, "Reggae"]
        case .metal: [rawValue, "Metal", "ヘヴィメタル"]
        }
    }

    static func named(_ name: String) -> Self? {
        let key = MusicTextMatching.normalized(name)
        return allCases.first { $0.names.contains { MusicTextMatching.normalized($0) == key } }
    }
}
