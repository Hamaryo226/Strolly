import Foundation

/// 曲の再生に使うサービス。設定の「音楽サービス」で切り替える（Spotify の仕組みはそのまま残し、どちらでも使える）
enum MusicService: String, CaseIterable, Identifiable, Sendable {
    case spotify
    case appleMusic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        }
    }

    /// 曲やアルバムを開くリンクの文言
    var openLabel: String {
        switch self {
        case .spotify: return "Spotifyで開く"
        case .appleMusic: return "ミュージックで開く"
        }
    }

    /// 曲の ID から、その曲のサービス（記録した曲を開くときに使う）。
    /// Apple Music のカタログの曲は数字だけの ID、Spotify は22文字の英数字
    static func of(trackID: String) -> MusicService? {
        if !trackID.isEmpty, trackID.allSatisfy(\.isNumber) { return .appleMusic }
        if SpotifyBrand.trackURL(trackID: trackID) != nil { return .spotify }
        return nil
    }
}

enum MusicServiceSettings {
    static let key = "musicService"

    /// 初期値は Spotify（これまでの使い方のまま）
    static var current: MusicService {
        get { UserDefaults.standard.string(forKey: key).flatMap(MusicService.init(rawValue:)) ?? .spotify }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}
