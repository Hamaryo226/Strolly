import SoundWalkCore
import SwiftUI

/// 共有する曲・アルバム・アーティスト（共有の画像に描くものと、一緒に送るリンク）
struct MusicShareItem {
    enum Kind {
        case song, album, artist

        /// ジャケットがないときの記号
        var symbol: String {
            switch self {
            case .song: return "music.note"
            case .album: return "square.stack"
            case .artist: return "music.microphone"
            }
        }
    }

    let kind: Kind
    let title: String
    /// アーティスト（アーティストを共有するときは nil）
    let subtitle: String?
    /// 曲ならアルバム名、アルバムなら発売年など（なければ nil）
    var detail: String? = nil
    let artworkURL: URL?
    /// ミュージックで開くリンク（Apple Music のカタログにないものは nil。そのときは画像だけ送る）
    let url: URL?
    /// 曲の ID（ジャケットの URL が読めないとき、カタログから読み直す）
    var trackID: String? = nil

    static func song(id: String, title: String, artist: String, album: String?, artworkURL: URL?) -> Self {
        MusicShareItem(kind: .song, title: title, subtitle: artist, detail: album, artworkURL: artworkURL,
                       url: MusicLinks.trackURL(id), trackID: id)
    }

    static func song(_ track: TrackInfo) -> Self {
        song(id: track.id, title: track.title, artist: track.artist, album: track.album, artworkURL: track.artworkURL)
    }

    /// 共有シートの見出しと、メッセージに添える文
    var shareTitle: String { subtitle.map { "\(title) - \($0)" } ?? title }
}

/// 楽曲の共有の画像。ジャケットを真ん中に大きく浮かせ、その下に曲名・アーティスト・アルバム。
/// いちばん下にアプリの名前と、右下に Apple Music の新しいロゴ（`AppleMusicWordmark`）。
/// 長い曲名は3行まで出し、入らなければ文字を少し小さくする
struct MusicShareCard: View {
    let item: MusicShareItem
    let artwork: UIImage?
    let tint: Color
    let style: ShareCardStyle
    let format: ShareCardFormat

    var body: some View {
        let size = format.size
        ZStack {
            ShareCardBackground(style: style, tint: tint, artwork: artwork)
            switch format {
            case .story: story
            case .square: square
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, style.isDark ? .dark : .light)
    }

    private var story: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            cover(side: 296)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 21, weight: .bold))
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(style.foreground)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(style.secondary)
                }
                if let detail = item.detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .foregroundStyle(style.secondary.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 20)
            footer
        }
        .padding(.horizontal, 32)
        .padding(.top, 40)
        .padding(.bottom, 26)
    }

    private var square: some View {
        VStack(spacing: 0) {
            cover(side: 178)
            Spacer(minLength: 12)
            VStack(spacing: 3) {
                Text(item.title)
                    .font(.system(size: 17, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(style.foreground)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(style.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            footer
        }
        .padding(.horizontal, 26)
        .padding(.top, 28)
        .padding(.bottom, 20)
    }

    /// ジャケット（アーティストは丸く切り抜く）。影で浮かせる
    @ViewBuilder
    private func cover(side: CGFloat) -> some View {
        let radius = item.kind == .artist ? side / 2 : side * 0.06
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
                    .frame(width: side, height: side)
            } else {
                ShareArtworkPlaceholder(tint: tint, symbol: item.kind.symbol, side: side)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(style.isDark ? 0.12 : 0), lineWidth: 0.5) }
        .shadow(color: .black.opacity(style.isDark ? 0.45 : 0.22), radius: side * 0.09, y: side * 0.05)
    }

    /// アプリの印と、右下に Apple Music の新しいロゴ（文字と同じ色）
    private var footer: some View {
        HStack {
            // アプリの印だけ（名前の文字や四角い板は入れない）
            FootnoteLogo(style: .glyph, size: 20)
                .foregroundStyle(style.foreground)
            Spacer()
            if item.url != nil {
                AppleMusicWordmark(size: format == .story ? 14 : 12)
                    .foregroundStyle(style.foreground)
            }
        }
    }
}

/// 共有の画像の背景。ジャケットを4つに分けたそれぞれの色を、四隅から大きくぼかして重ね（メッシュのようなグラデーション）、
/// 光が差すように真ん中を少し明るくする。ジャケットの作りは、その上にぼかしたジャケットをうっすら重ね、下ほど少し暗くして文字を読みやすくする。
/// ライトは白、ダークは黒の上に、同じ色を薄く広げる
struct ShareCardBackground: View {
    let style: ShareCardStyle
    let tint: Color
    let artwork: UIImage?

    var body: some View {
        let colors = ShareTint.palette(of: artwork, tint: tint)
        GeometryReader { proxy in
            let size = proxy.size
            let side = max(size.width, size.height)
            ZStack {
                switch style {
                case .artwork: ShareTint.darker(tint, by: 0.45)
                case .light: Color(white: 0.97)
                case .dark: Color(white: 0.05)
                }
                // 四隅の色の光（左上・右上・左下・右下）
                ForEach(0..<4, id: \.self) { index in
                    Ellipse()
                        .fill(colors[index])
                        .frame(width: side * 0.95, height: side * 0.8)
                        .position(x: index % 2 == 0 ? size.width * 0.12 : size.width * 0.88,
                                  y: index < 2 ? size.height * 0.1 : size.height * 0.9)
                        .opacity(style == .light ? 0.42 : (style == .dark ? 0.6 : 0.95))
                }
                .blur(radius: side * 0.16)
                if style == .artwork, let artwork {
                    Image(uiImage: artwork).resizable().scaledToFill()
                        .frame(width: 120, height: 120)
                        .clipped()
                        .blur(radius: 14, opaque: true)
                        .saturation(1.4)
                        .scaleEffect(side / 120 * 1.3)
                        .opacity(0.35)
                        .blendMode(.softLight)
                }
                // 真ん中に差す光
                RadialGradient(colors: [.white.opacity(style == .light ? 0.5 : 0.14), .white.opacity(0)], center: UnitPoint(x: 0.5, y: 0.38),
                               startRadius: 0, endRadius: side * 0.45)
                // 下ほど少し暗く（明るく）して、文字を読みやすくする
                LinearGradient(colors: style == .light ? [.white.opacity(0), .white.opacity(0.35)]
                                                       : [.black.opacity(0.05), .black.opacity(style == .artwork ? 0.45 : 0.3)],
                               startPoint: .center, endPoint: .bottom)
            }
            .frame(width: size.width, height: size.height)
        }
        .clipped()
    }
}

/// 楽曲の共有の前に、画像を確かめる画面。形（ストーリーズ・正方形）と色を選び、画像とリンクを一緒に送る。
/// リンクだけ送ることもできる（共有シートの見出しには、ジャケットと曲名を出す）
struct MusicShareView: View {
    let item: MusicShareItem
    let onClose: () -> Void

    @State private var format = ShareCardFormat.story
    @State private var style = ShareCardStyle.artwork
    @State private var artwork: UIImage?
    @State private var tint: Color = .gray
    @State private var loaded = false
    @State private var image: UIImage?

    /// 曲・アルバム・アーティストを共有の画面で出す（どの画面からでも）
    @MainActor
    static func present(_ item: MusicShareItem) {
        ShareSheetPresenter.present { close in MusicShareView(item: item, onClose: close) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ShareCardPreviewImage(image: image, format: format)
                        .frame(maxHeight: 420)
                        .padding(.horizontal, format == .square ? 24 : 60)
                    ShareCardOptions(format: $format, style: $style, tint: tint)
                        .padding(.horizontal, 20)
                }
                .padding(.vertical, 16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) { buttons }
            .navigationTitle("共有")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる", action: onClose) }
            }
        }
        .task { await load() }
        .onChange(of: format) { render() }
        .onChange(of: style) { render() }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                if let image { ActivityShare.present(image: image, title: item.shareTitle, url: item.url) }
            } label: {
                Label(item.url == nil ? "画像を共有" : "画像とリンクを共有", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(image == nil)
            if let url = item.url {
                ShareLink(item: url, subject: Text(item.title), message: Text(item.shareTitle),
                          preview: SharePreview(item.shareTitle, image: Image(uiImage: artwork ?? image ?? UIImage()))) {
                    Text("リンクだけ共有").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func load() async {
        artwork = await ShareArtworkLoader.image(item.artworkURL, trackID: item.trackID, pixels: 1200)
        tint = ShareTint.color(of: artwork, fallbackKey: item.title)
        // ジャケットがなければ、ぼかす絵がないのでダークにする
        if artwork == nil && style == .artwork { style = .dark }
        loaded = true
        render()
    }

    private func render() {
        guard loaded else { return }
        image = ShareCardRenderer.image(MusicShareCard(item: item, artwork: artwork, tint: tint, style: style, format: format),
                                        format: format)
    }
}
