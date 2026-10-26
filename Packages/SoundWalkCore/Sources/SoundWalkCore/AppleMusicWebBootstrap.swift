import Foundation

/// 公開Webアプリの初期化データを読む。アカウント・Cookie・ユーザートークンには触れない。
public enum AppleMusicWebBootstrap {
    public struct Token: Sendable {
        public let value: String
        public let expires: Date
    }

    public static func bundleURL(in html: String) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:src|href)=["'](/assets/index[A-Za-z0-9_~.-]*\.js)["']"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let url = URL(string: "https://music.apple.com" + html[range]),
              url.host == "music.apple.com", url.path.hasPrefix("/assets/index"), url.pathExtension == "js" else { return nil }
        return url
    }

    /// 形式・有効期限だけを確認する。署名と権限はAppleのサーバーが検証する。
    public static func token(in javascript: String, now: Date = .now) -> Token? {
        guard let regex = try? NSRegularExpression(pattern: #"eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#) else { return nil }
        for match in regex.matches(in: javascript, range: NSRange(javascript.startIndex..., in: javascript)) {
            guard let range = Range(match.range, in: javascript) else { continue }
            let value = String(javascript[range])
            let parts = value.split(separator: ".")
            var encoded = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
            guard let data = Data(base64Encoded: encoded),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let exp = json["exp"] as? Double, exp.isFinite,
                  exp > now.timeIntervalSince1970 + 60 else { continue }
            return Token(value: value, expires: Date(timeIntervalSince1970: exp))
        }
        return nil
    }
}
