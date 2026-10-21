import Foundation

enum SpotifyConfig {
    private static let clientIDKey = "spotifyClientID"

    /// 各ユーザーが自分で作成したSpotify開発者アプリのClient ID。
    /// Development Modeの人数制限（1アプリ5人・許可リスト登録）を避けるため、ユーザーごとに別のアプリを使う。
    /// PKCEではClient IDは秘密情報ではないので UserDefaults に保存する。
    static var clientID: String {
        get { UserDefaults.standard.string(forKey: clientIDKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: clientIDKey) }
    }

    static var hasClientID: Bool { isValidClientID(clientID) }

    /// Spotify の Client ID は32桁の16進数
    static func isValidClientID(_ value: String) -> Bool {
        value.count == 32 && value.allSatisfy(\.isHexDigit)
    }

    /// 各ユーザーが開発者アプリの Redirect URIs に登録する値
    static let redirectURI = "soundwalk://spotify-callback"
    static let callbackScheme = "soundwalk"

    static let dashboardURL = URL(string: "https://developer.spotify.com/dashboard")!

    static let scopes = [
        "user-read-currently-playing",
        "user-read-playback-state",
        "user-read-private",
        // アプリが止まっていた間に聴いた曲を補完する（AppModel / RecentlyPlayedBackfill）
        "user-read-recently-played",
        // プレイヤー画面のスキップ・再生/一時停止（PlayerSheet）
        "user-modify-playback-state",
        // プレイヤー画面のお気に入り（「お気に入りの曲」への追加・削除）
        "user-library-read",
        "user-library-modify",
    ]

    static let authorizeURL = URL(string: "https://accounts.spotify.com/authorize")!
    static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!
    static let apiBaseURL = URL(string: "https://api.spotify.com/v1")!

    /// currently-playing のポーリング間隔（秒）。電池のため5秒から延ばした。
    /// 判定テスト（PlayerSimulator.pollInterval）はこの値で回している。15秒にすると、
    /// クロスフェードで最後の曲が止まる場合に通信途絶と区別できなくなる
    static let pollInterval: TimeInterval = 12
    /// アプリが画面に出ている間の間隔（秒）。Spotify で曲を送ったり止めたりしたのを、すぐ反映する
    static let foregroundPollInterval: TimeInterval = 3
}
