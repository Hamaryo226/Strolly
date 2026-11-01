import Foundation

/// Apple Music のカタログ内で、曲名・アーティスト名の表記を比較する。
public enum MusicTextMatching {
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

}
