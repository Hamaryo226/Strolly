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
        let bytes = text.utf8
        if bytes.allSatisfy({ $0 < 0x80 }) {
            // ASCII は幅変換の対象がないため、英数字だけを直接取り出す。
            var result: [UInt8] = []
            result.reserveCapacity(bytes.count)
            for byte in bytes {
                switch byte {
                case 0x41...0x5A: result.append(byte + 0x20)
                case 0x30...0x39, 0x61...0x7A: result.append(byte)
                default: break
                }
            }
            return String(decoding: result, as: UTF8.self)
        }

        let folded = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        let alphanumerics = CharacterSet.alphanumerics
        var result = String()
        for scalar in folded.lowercased().unicodeScalars where alphanumerics.contains(scalar) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
