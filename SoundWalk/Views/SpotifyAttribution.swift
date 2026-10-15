import SwiftUI
import UIKit

/// Spotify Design & Branding Guidelines への対応。
///
/// - Spotifyの曲名・アーティスト・ジャケットを表示する所には、Spotifyのロゴかアイコンで提供元を示す
/// - メタデータを表示する所から、Spotifyの該当の曲へリンクする
///   （Spotifyが入っていれば「LISTEN ON SPOTIFY」、なければ「GET SPOTIFY FREE」）
/// - ジャケットは加工・切り抜き・重ね書きをせず、角丸は小さい画面で4pt
///
/// ロゴ画像は Spotify の公式素材（https://developer.spotify.com/design ）を
/// Assets.xcassets に "SpotifyIcon"（アイコン）として追加して使う。追加するまでは文字で代用する。
enum SpotifyBrand {
    static let iconAssetName = "SpotifyIcon"
    static let artworkCornerRadius: CGFloat = 4

    static var hasIconAsset: Bool { UIImage(named: iconAssetName) != nil }

    /// Spotifyアプリが入っているか（Info.plist の LSApplicationQueriesSchemes に spotify が必要）
    @MainActor
    static var isSpotifyInstalled: Bool {
        guard let url = URL(string: "spotify:") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// Spotifyの曲ID（22文字の英数字）なら、その曲のページ。ローカルファイルなどは nil
    static func trackURL(trackID: String) -> URL? {
        guard trackID.count == 22, trackID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        // ユニバーサルリンク。Spotifyが入っていればアプリで開く
        return URL(string: "https://open.spotify.com/track/\(trackID)")
    }

    static let downloadURL = URL(string: "https://www.spotify.com/download/")!
}

/// 提供元の表示（Spotifyのアイコン）
struct SpotifyMark: View {
    var size: CGFloat = 21  // ガイドラインの最小サイズ（アイコン 21px）

    var body: some View {
        Group {
            if SpotifyBrand.hasIconAsset {
                Image(SpotifyBrand.iconAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                // 公式素材を追加するまでの代用（リリース前に必ず差し替える）
                Text("Spotify")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Spotify")
    }
}

/// メタデータからSpotifyの該当の曲へのリンク
struct SpotifyTrackLink: View {
    let trackID: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = SpotifyBrand.trackURL(trackID: trackID) {
            let installed = SpotifyBrand.isSpotifyInstalled
            Button {
                openURL(installed ? url : SpotifyBrand.downloadURL)
            } label: {
                HStack(spacing: 6) {
                    SpotifyMark(size: 21)
                    Text(installed ? "LISTEN ON SPOTIFY" : "GET SPOTIFY FREE")
                        .font(.caption.weight(.bold))
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
}
