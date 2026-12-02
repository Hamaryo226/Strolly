import SwiftUI
import UIKit

/// ジャケットの見た目
enum ArtworkStyle {
    /// 小さく出すジャケットの角の丸み
    static let cornerRadius: CGFloat = 4
}

/// 曲・アルバム・アーティストをミュージックで開くリンク。
/// Apple Music のカタログの ID は数字だけ（以前 Spotify で記録した曲など、それ以外の ID はリンクを作らない）
enum MusicLinks {
    static func isCatalogID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy(\.isNumber)
    }

    static func trackURL(_ trackID: String) -> URL? {
        guard isCatalogID(trackID) else { return nil }
        return URL(string: "https://music.apple.com/song/\(trackID)")
    }

    /// 曲を選んだ状態のアルバムのページ
    static func albumURL(albumID: String, trackID: String?) -> URL? {
        guard isCatalogID(albumID) else { return nil }
        let trackQuery = trackID.flatMap { isCatalogID($0) ? "?i=\($0)" : nil } ?? ""
        return URL(string: "https://music.apple.com/album/\(albumID)" + trackQuery)
    }

    static func artistURL(_ artistID: String) -> URL? {
        guard isCatalogID(artistID) else { return nil }
        return URL(string: "https://music.apple.com/artist/\(artistID)")
    }

    /// 開くリンクの文言
    static func openLabel(_ id: String) -> String { "ミュージックで開く" }

    /// メニューの記号（Apple Music の公式のアイコンの白黒の版）
    static func menuIcon(_ id: String) -> UIImage { AppleMusicBrand.menuIcon }
}

/// Apple Music の公式の素材（Apple Music Identity Guidelines）
enum AppleMusicBrand {
    /// 色のアイコン（大きく出すとき）
    static let iconAssetName = "AppleMusicIcon"
    /// 色のアイコン（小さく出すとき。小さい大きさ向けに描かれた版）
    static let smallIconAssetName = "AppleMusicIconSmall"
    /// 白黒のアイコン（周りの文字の色に合わせて塗る）
    static let monoIconAssetName = "AppleMusicIconMono"
    /// これより小さく出すときは小さい版を使う（ポイント）
    static let smallIconThreshold: CGFloat = 40

    /// メニューに出す白黒のアイコン。メニューは記号を元の大きさで描いてから縮めるので、
    /// メニューの記号の大きさ（20pt）に、画面の細かさで描き直しておく
    static let menuIcon: UIImage = {
        let side: CGFloat = 20
        guard let source = UIImage(named: monoIconAssetName) else { return UIImage() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            source.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()
}

/// Apple Music の印。Apple Music Identity Guidelines に従い、Apple の公式のアイコン（2020年版。
/// https://marketing.services.apple/apple-music-identity-guidelines から入手）をそのまま使う。形・色を変えない・影を付けない。
/// 小さく出すときは小さい大きさ向けに描かれた版を使う。周りの文字の色に合わせるときは白黒の版
/// （ライトモードでは黒、ダークモードでは白になる）
struct AppleMusicMark: View {
    enum Style {
        /// 公式の色のアイコン
        case standard
        /// 周りの文字と同じ色・同じ大きさの透過アイコン（再生中バナーの「再生中」の横など）
        case inline
        /// 周りの文字と同じ色の透過アイコン（大きさは size）
        case mono
    }

    var size: CGFloat = 21
    var style: Style = .standard
    /// inline のとき、周りの文字（caption2）に合わせて大きさを変える
    @ScaledMetric(relativeTo: .caption2) private var inlineSize: CGFloat = 12

    var body: some View {
        switch style {
        case .standard:
            Image(size < AppleMusicBrand.smallIconThreshold ? AppleMusicBrand.smallIconAssetName : AppleMusicBrand.iconAssetName)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityLabel("Apple Music")
        case .inline, .mono:
            Image(AppleMusicBrand.monoIconAssetName)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: style == .mono ? size : inlineSize, height: style == .mono ? size : inlineSize)
                .accessibilityLabel("Apple Music")
        }
    }
}

/// 新しい Apple Music のロゴ（りんごの印と小文字の「music」）を、システムの書体で組んだもの。
/// 「music」は SF Pro の Expanded・Black（ロゴの字形とほぼ同じ）、りんごは SF Symbols の apple.logo。
/// 比べ方: 公開されているロゴの画像の上に重ねて、大きさと間を合わせた
/// （りんごは「music」の x の高さの 1.5 倍で、下端を少しベースラインの下へ。間は文字の大きさの 0.07 倍、字間は -0.01 倍）。
/// 色は周りの文字の色（foregroundStyle）
struct AppleMusicWordmark: View {
    /// 「music」の文字の大きさ（ポイント）
    var size: CGFloat = 22

    /// SF Pro の x の高さ（文字の大きさに対して）
    private static let xHeight: CGFloat = 0.535

    var body: some View {
        let appleHeight = size * Self.xHeight * 1.5
        HStack(alignment: .lastTextBaseline, spacing: size * 0.07) {
            Image(systemName: "apple.logo")
                .resizable()
                .scaledToFit()
                .frame(height: appleHeight)
                .alignmentGuide(.lastTextBaseline) { $0[.bottom] - appleHeight * 0.03 }
            Text("music")
                .font(.system(size: size, weight: .black).width(.expanded))
                .kerning(size * -0.01)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Apple Music")
    }
}

/// Apple Music のアイコンだけのリンク。タップするとミュージックでその曲を開く
struct AppleMusicLink: View {
    let trackID: String
    var size: CGFloat = 28
    var style: AppleMusicMark.Style = .standard
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = MusicLinks.trackURL(trackID) {
            Button {
                openURL(url)
            } label: {
                AppleMusicMark(size: size, style: style)
                    .frame(width: 44, height: 44)  // タップしやすい大きさ
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MusicLinks.openLabel(trackID))
        }
    }
}
