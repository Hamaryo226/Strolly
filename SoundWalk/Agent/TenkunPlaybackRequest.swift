import Foundation

/// プレイヤーを操作する許可は、モデルの分類ではなく、ユーザーの指示から読む。
struct TenkunPlaybackRequest: Equatable {
    enum Mode: Equatable { case now, next, later, skipNext }

    let mode: Mode
    let target: String

    var refersToPreviousReply: Bool {
        ["", "それ", "あれ", "その曲", "その楽曲", "さっきの曲", "さっきの", "そのプレイリスト",
         "このプレイリスト", "それら", "今のおすすめ"].contains(target)
    }

    var refersToCurrentTrack: Bool {
        ["この曲", "今の曲", "いまの曲", "再生中の曲", "今聴いてる曲", "今聴いている曲", "今聞いてる曲", "今聞いている曲"].contains(target)
    }

    static func parse(_ input: String) -> Self? {
        let punctuation = CharacterSet(charactersIn: "。？！?!").union(.whitespacesAndNewlines)
        let text = input.trimmingCharacters(in: punctuation)
        guard !text.isEmpty, text.rangeOfCharacter(from: CharacterSet(charactersIn: "。？！?!\n")) == nil
                || text.range(of: #"^[「『\"].+[」』\"]"#, options: .regularExpression) != nil else { return nil }

        let nextTrack = #"^(?:次の曲(?:を|に)?(?:再生(?:して(?:ください)?)?|進んで(?:ください)?|スキップ(?:して(?:ください)?)?|飛ばして(?:ください)?)|次へスキップ(?:して(?:ください)?)?)$"#
        if text.range(of: nextTrack, options: .regularExpression) != nil { return Self(mode: .skipNext, target: "") }

        let request = #"(?:して(?:ください|くれる|もらえる|いただけますか|下さい|ほしい)?|お願いします|お願い)?"#
        let add = #"(?:追加|登録)\s*"# + request
            + #"|(?:入れて|足して|加えて)(?:ください|くれる|もらえる|下さい|ほしい)?"#
        let play = #"(?:再生\s*"# + request + #"|(?:流して|かけて|掛けて|聴かせて|聞かせて|プレイして)(?:ください|くれる|もらえる|下さい|ほしい)?)"#
        let next = #"(?:次(?:に|で)\s*"# + play + #"|(?:次に再生|キューの先頭|次の枠)(?:へ|に)\s*(?:"# + add + "))"
        let later = #"(?:あと(?:に|で)\s*"# + play + #"|後(?:に|で)\s*"# + play
            + #"|(?:キュー|再生キュー|再生待ち|再生順)(?:の(?:最後|末尾))?(?:へ|に)\s*(?:"# + add + #")|(?:最後|末尾)(?:へ|に)\s*(?:"# + add + "))"

        // 「今の曲が終わったら…」は、末尾が「再生して」でも次の枠に入れる。
        let afterCurrent = #"^(?:今の曲|この曲|再生中の曲)(?:が終わったら|の後に|のあとに)[、,\s]*"#
        if let leading = text.range(of: afterCurrent, options: .regularExpression) {
            let remainder = String(text[leading.upperBound...])
            if let target = target(in: remainder, command: play) {
                return Self(mode: .next, target: target)
            }
        }

        for (mode, command) in [(Mode.next, next), (.later, later), (.now, #"(?:今すぐ|すぐに?|いまから|今から)?\s*"# + play)] {
            if let target = target(in: text, command: command) {
                return Self(mode: mode, target: target)
            }
        }
        return nil
    }

    private static func target(in text: String, command: String) -> String? {
        let prefix = "^(?:" + command + #")[、,:：]\s*"#
        if let range = text.range(of: prefix, options: .regularExpression) {
            return cleanTarget(String(text[range.upperBound...]))
        }
        let suffix = "(?:" + command + ")$"
        guard let range = text.range(of: suffix, options: .regularExpression) else { return nil }
        return cleanTarget(String(text[..<range.lowerBound]))
    }

    private static func cleanTarget(_ input: String) -> String {
        var target = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.hasPrefix("やっぱり") { target = String(target.dropFirst("やっぱり".count)) }
        target = target.trimmingCharacters(in: CharacterSet(charactersIn: "、,：:").union(.whitespacesAndNewlines))
        if target.hasSuffix("を") { target.removeLast() }
        return target.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
