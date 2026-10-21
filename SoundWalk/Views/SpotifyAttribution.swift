import SwiftUI
import UIKit

/// Spotify Design & Branding Guidelines への対応。
///
/// - Spotifyの曲名・アーティスト・ジャケットを表示する所には、Spotifyのロゴかアイコンで提供元を示す
/// - メタデータを表示する所から、Spotifyの該当の曲へリンクする（曲詳細のSpotifyアイコン）
/// - ジャケットは加工・切り抜き・重ね書きをせず、角丸は小さい画面で4pt
///
/// ロゴ画像は Spotify の公式素材（https://developer.spotify.com/design ）の Primary Logo。
/// Assets.xcassets の "SpotifyIcon"（緑）と "SpotifyIconMono"（黒・テンプレート画像。周りの文字の色で描く）
enum SpotifyBrand {
    static let iconAssetName = "SpotifyIcon"
    static let monoIconAssetName = "SpotifyIconMono"
    static let artworkCornerRadius: CGFloat = 4

    static var hasIconAsset: Bool { UIImage(named: iconAssetName) != nil }

    /// メニューの記号に使う、透過の Spotify のアイコン（周りの文字の色で描く）。
    /// メニューは記号を元の大きさで描いてから縮めるので、236pt の PDF のままだと縁がぎざぎざになる。
    /// メニューの記号と同じ大きさ（20pt）に、画面の細かさで描き直しておく
    static let menuIcon: UIImage = {
        let side: CGFloat = 20
        guard let source = UIImage(named: monoIconAssetName) else {
            return UIImage(systemName: "music.note") ?? UIImage()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            context.cgContext.interpolationQuality = .high
            // 縦横の比を保って真ん中に収める
            let scale = min(side / source.size.width, side / source.size.height)
            let size = CGSize(width: source.size.width * scale, height: source.size.height * scale)
            source.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2,
                                   width: size.width, height: size.height))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()

    /// Spotifyの曲ID（22文字の英数字）なら、その曲のページ。ローカルファイルなどは nil
    static func trackURL(trackID: String) -> URL? {
        guard trackID.count == 22, trackID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        // ユニバーサルリンク。Spotifyが入っていればアプリで開く
        return URL(string: "https://open.spotify.com/track/\(trackID)")
    }

    /// 曲を選んだ状態のアルバムのページ。曲のページと違い、開いても Spotify が勝手に再生しない
    static func albumURL(albumID: String, trackID: String) -> URL? {
        URL(string: "https://open.spotify.com/album/\(albumID)?highlight=spotify:track:\(trackID)")
    }
}

/// 曲・アルバム・アーティストを、そのサービス（Spotify・ミュージック）で開くリンク。ID の形でサービスを見分ける
/// （Apple Music のカタログは数字だけの ID）
enum MusicLinks {
    static func trackURL(_ trackID: String) -> URL? {
        switch MusicService.of(trackID: trackID) {
        case .appleMusic: return URL(string: "https://music.apple.com/song/\(trackID)")
        case .spotify: return SpotifyBrand.trackURL(trackID: trackID)
        case nil: return nil
        }
    }

    /// 曲を選んだ状態のアルバムのページ（Spotify は、曲のページと違い開いても勝手に再生しない）
    static func albumURL(albumID: String, trackID: String?) -> URL? {
        switch MusicService.of(trackID: albumID) {
        case .appleMusic:
            return URL(string: "https://music.apple.com/album/\(albumID)" + (trackID.map { "?i=\($0)" } ?? ""))
        default:
            return trackID.flatMap { SpotifyBrand.albumURL(albumID: albumID, trackID: $0) }
                ?? URL(string: "https://open.spotify.com/album/\(albumID)")
        }
    }

    static func artistURL(_ artistID: String) -> URL? {
        MusicService.of(trackID: artistID) == .appleMusic
            ? URL(string: "https://music.apple.com/artist/\(artistID)")
            : URL(string: "https://open.spotify.com/artist/\(artistID)")
    }

    /// 開くリンクの文言（「Spotifyで開く」「ミュージックで開く」）
    static func openLabel(_ id: String) -> String {
        (MusicService.of(trackID: id) ?? .spotify).openLabel
    }

    /// メニューの記号（Spotify はアイコン、ミュージックは音符）
    static func menuIcon(_ id: String) -> UIImage {
        MusicService.of(trackID: id) == .appleMusic ? (UIImage(systemName: "music.note") ?? UIImage()) : SpotifyBrand.menuIcon
    }
}

/// 提供元の表示（Spotifyのアイコン。Apple Music のときは音符の記号）
struct SpotifyMark: View {
    enum Style {
        /// 公式の色のアイコン
        case standard
        /// 周りの文字と同じ色・同じ大きさの透過アイコン（再生中バナーの「再生中」の横など）
        case inline
        /// 周りの文字と同じ色の透過アイコン（大きさは size。ダークモードでは白、ライトモードでは黒になる）
        case mono
    }

    var size: CGFloat = 21  // ガイドラインの最小サイズ（アイコン 21px）
    var style: Style = .standard
    /// どのサービスの印か（nil なら今使っているサービス）
    var service: MusicService? = nil
    /// inline のとき、周りの文字（caption2）に合わせて大きさを変える
    @ScaledMetric(relativeTo: .caption2) private var inlineSize: CGFloat = 12

    var body: some View {
        if (service ?? MusicServiceSettings.current) == .appleMusic {
            appleMusicMark
        } else {
            spotifyMark
        }
    }

    /// Apple Music の印（音符。公式のロゴは使わない）
    @ViewBuilder
    private var appleMusicMark: some View {
        switch style {
        case .standard:
            Image(systemName: "music.note")
                .font(.system(size: size * 0.55, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.47),
                                                    Color(red: 0.98, green: 0.18, blue: 0.29)],
                                           startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .accessibilityLabel("ミュージック")
        case .inline:
            Image(systemName: "music.note")
                .font(.system(size: inlineSize, weight: .semibold))
                .accessibilityLabel("ミュージック")
        case .mono:
            Image(systemName: "music.note")
                .font(.system(size: size * 0.8, weight: .semibold))
                .accessibilityLabel("ミュージック")
        }
    }

    private var spotifyMark: some View {
        Group {
            if SpotifyBrand.hasIconAsset {
                switch style {
                case .standard:
                    Image(SpotifyBrand.iconAssetName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size, height: size)
                case .inline, .mono:
                    Image(SpotifyBrand.monoIconAssetName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: style == .mono ? size : inlineSize, height: style == .mono ? size : inlineSize)
                }
            } else {
                // 公式素材を追加するまでの代用（リリース前に必ず差し替える）
                switch style {
                case .standard:
                    Text("Spotify")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                case .inline, .mono:
                    // 周りの文字の大きさ・色をそのまま使う
                    Text("Spotify").fontWeight(.semibold)
                }
            }
        }
        .accessibilityLabel("Spotify")
    }
}

/// Spotifyのアイコンだけのリンク。タップするとSpotifyのその曲を開く（Spotifyが入っていればアプリで開く）。
/// 曲のページを開くと Spotify がその曲を再生し始めてしまうので、曲を選んだ状態のアルバムのページを開く（`AppModel.spotifyPageURL`）
struct SpotifyIconLink: View {
    let trackID: String
    var size: CGFloat = 28
    var style: SpotifyMark.Style = .standard
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let service = MusicService.of(trackID: trackID) {
            Button {
                Task {
                    if let url = await model.pageURL(trackID: trackID) ?? MusicLinks.trackURL(trackID) { openURL(url) }
                }
            } label: {
                SpotifyMark(size: size, style: style, service: service)
                    .frame(width: 44, height: 44)  // タップしやすい大きさ
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(service.openLabel)
        }
    }
}
