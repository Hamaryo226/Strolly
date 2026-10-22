import Foundation

/// 歌詞を探すときの曲名・アーティスト名の形。配信サービスの曲名には、歌詞の登録先にはない飾り（リマスター・feat. など）が付いていることが多い
/// （「- Remastered 2011」「- ORIGINAL」「(feat. 〇〇)」「[Live]」「（TV size）」など）。
/// 元の形でまず探し、見つからなければ飾りを外した形で探し直す
public enum LyricsQuery {
    /// 探してみる曲名の並び（元の形が先。同じものは除く）
    public static func titleVariants(_ title: String) -> [String] {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        let noBrackets = removingBrackets(trimmed)
        let noSuffix = removingDashSuffix(trimmed)
        let both = removingDashSuffix(noBrackets)
        var result: [String] = []
        for candidate in [trimmed, noFeat(trimmed), noSuffix, noBrackets, both] {
            let value = candidate.trimmingCharacters(in: .whitespaces)
            if !value.isEmpty, !result.contains(value) { result.append(value) }
        }
        return result
    }

    /// 探してみるアーティスト名の並び（最初の人が先。「A, B」「A & B」「A × B」「A、B」の最初の人、
    /// 「(CV:〇〇)」などの添え書きを外したもの）
    public static func artistVariants(_ artist: String) -> [String] {
        let separators = [", ", " & ", " × ", " x ", "、", " feat. ", " ft. ", " with "]
        var first = artist
        for separator in separators {
            if let range = first.range(of: separator, options: .caseInsensitive) {
                first = String(first[..<range.lowerBound])
            }
        }
        var result: [String] = []
        for candidate in [first, removingBrackets(first), artist] {
            let value = candidate.trimmingCharacters(in: .whitespaces)
            if !value.isEmpty, !result.contains(value) { result.append(value) }
        }
        return result
    }

    /// 2つの名前が同じ人（曲）を指していそうか（大文字小文字・全角半角・空白・記号の違いは見ない。
    /// 片方がもう片方を含んでいてもよい）
    public static func matches(_ a: String, _ b: String) -> Bool {
        let x = normalized(a), y = normalized(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return x == y || x.contains(y) || y.contains(x)
    }

    /// 比べるための形
    public static func normalized(_ text: String) -> String {
        let folded = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        return String(folded.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }.map(Character.init))
    }

    // MARK: - 飾りを外す

    /// かっこの中（(…) [ … ] （…） 【…】 〔…〕）を外す
    static func removingBrackets(_ text: String) -> String {
        let pattern = #"\s*[\(\[（【〔][^\)\]）】〕]*[\)\]）】〕]"#
        return text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// 「 - 」より後（「- Remastered 2011」「- ORIGINAL」「- From "映画"」など）を外す
    static func removingDashSuffix(_ text: String) -> String {
        for separator in [" - ", " – ", " — ", " ‐ "] {
            if let range = text.range(of: separator) {
                let head = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { return head }
            }
        }
        return text
    }

    /// 「(feat. 〇〇)」「feat. 〇〇」を外す
    static func noFeat(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*[\(\[（]?\s*(feat\.?|ft\.?|featuring)\s[^\)\]）]*[\)\]）]?"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }
}
