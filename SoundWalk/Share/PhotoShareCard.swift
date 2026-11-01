import SwiftUI
import SoundWalkCore
import AVKit

/// 共有する散歩中の写真と、撮ったときに聴いていた曲
struct PhotoShareItem {
    /// 写真の id（`PHAsset.localIdentifier`）
    let photoID: String
    let takenAt: Date
    let song: MusicShareItem?
    let songPositionMs: Int?
    let songDurationMs: Int?

    init(photo: WalkPhoto, play: TrackPlayRecord?) {
        photoID = photo.id
        takenAt = photo.takenAt
        song = play.map { .song(id: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album, artworkURL: $0.artworkURL) }
        songPositionMs = play.flatMap { ShareVideoTiming.songPosition(at: photo.takenAt, runs: $0.runs) }
        songDurationMs = play?.durationMs
    }

    init(photoID: String, takenAt: Date, song: MusicShareItem?, songPositionMs: Int? = nil, songDurationMs: Int? = nil) {
        self.photoID = photoID
        self.takenAt = takenAt
        self.song = song
        self.songPositionMs = songPositionMs
        self.songDurationMs = songDurationMs
    }

    var shareTitle: String { song.map { "♪ \($0.shareTitle)" } ?? "散歩中に撮った写真" }
}

/// 写真の共有の画像。写真を端まで大きく出し、下の方だけプレイヤーの没入表示と同じく、ぼかした写真へ滑らかに溶かして
/// （境目が帯に見えないよう smootherstep で細かく区切る）、その上に撮ったときに聴いていた曲を載せる。
/// 1行目にアプリの印と撮った日時、2行目にジャケット・曲名・アーティストと、右下に Apple Music のロゴ。
/// 文字とロゴは、写真の下の方が暗ければ白、明るければ黒（暗いときだけ下を少し暗くする）
struct PhotoShareCard: View {
    let item: PhotoShareItem
    let photo: UIImage?
    let artwork: UIImage?
    let tint: Color
    let format: ShareCardFormat
    /// 動画書き出しでは写真のぼかしを一度だけ描き、各フレームで再利用する。
    var renderedBackground: UIImage? = nil
    var brightForeground: Bool? = nil
    var lyric: PhotoVideoLyric? = nil

    /// 写真の下の方が明るいか（文字を黒にする）
    private var isBright: Bool { brightForeground ?? (photo.map { ShareTint.isBright($0, bottom: 0.3) } ?? false) }
    private var foreground: Color { isBright ? .black : .white }

    var body: some View {
        let size = format.size
        let story = format == .story
        ZStack(alignment: .bottomLeading) {
            if let renderedBackground {
                fill(renderedBackground)
            } else {
                background
            }
            VStack(alignment: .leading, spacing: story ? 20 : 14) {
                if let lyric { PhotoVideoLyricView(lyric: lyric, bright: isBright, format: format) }
                info
            }
                .padding(.horizontal, story ? 20 : 16)
                .padding(.bottom, story ? 22 : 14)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, isBright ? .light : .dark)
    }

    var background: some View {
        let size = format.size
        let story = format == .story
        return ZStack {
            Color(white: 0.08)
            if let photo {
                fill(photo)
                // ぼかした写真を、下ほど濃く重ねる（透明なフェード。写真が広く見えるよう下の方だけ）
                fill(photo)
                    .blur(radius: 22, opaque: true)
                    .mask { Self.fade(from: story ? 0.13 : 0.2, to: story ? 0.3 : 0.44) }
            } else {
                ShareArtworkPlaceholder(tint: tint, symbol: "photo", side: max(size.width, size.height))
                    .frame(width: size.width, height: size.height)
            }
            // 文字が読めるよう、下ほど少し暗く（明るい写真は少し明るく）する（ここも同じ曲線で）
            (isBright ? Color.white.opacity(0.2) : Color.black.opacity(0.4))
                .mask { Self.fade(from: 0.0, to: story ? 0.28 : 0.42) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func fill(_ image: UIImage) -> some View {
        let size = format.size
        return Image(uiImage: image).resizable().scaledToFill()
            .frame(width: size.width, height: size.height)
            .clipped()
    }

    /// 下の端（bottom = 0）から上へ、from までは不透明、to で透明になる帯（下からの高さの割合）
    static func fade(from: CGFloat, to: CGFloat, steps: Int = 32) -> some View {
        let stops = (0...steps).map { k -> Gradient.Stop in
            let t = Double(k) / Double(steps)
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            return Gradient.Stop(color: .black.opacity(1 - eased), location: from + (to - from) * t)
        }
        return LinearGradient(stops: [Gradient.Stop(color: .black, location: 0)] + stops,
                              startPoint: .bottom, endPoint: .top)
    }

    private var info: some View {
        let story = format == .story
        return VStack(alignment: .leading, spacing: story ? 10 : 8) {
            HStack(spacing: 6) {
                // アプリの印（四角い板のない、ルートと印だけのもの。文字と同じ色）
                FootnoteLogo(style: .glyph, size: story ? 17 : 15)
                    .foregroundStyle(foreground)
                Text(item.takenAt.formatted(.dateTime.month().day().hour().minute()))
                    .font(.system(size: story ? 11 : 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(foreground.opacity(0.75))
                    .lineLimit(1)
            }
            if let song = item.song {
                HStack(spacing: 11) {
                    cover(side: story ? 50 : 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title)
                            .font(.system(size: story ? 17 : 15, weight: .bold))
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                        if let artist = song.subtitle {
                            Text(artist)
                                .font(.system(size: story ? 13 : 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(foreground.opacity(0.72))
                        }
                    }
                    .foregroundStyle(foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    // Apple Music のロゴは右下（アーティスト名の高さにそろえる）
                    if song.url != nil {
                        AppleMusicWordmark(size: story ? 12 : 11)
                            .foregroundStyle(foreground)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func cover(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.12, style: .continuous)
        return Group {
            if let artwork {
                Image(uiImage: artwork).resizable().scaledToFill().frame(width: side, height: side)
            } else {
                ShareArtworkPlaceholder(tint: tint, side: side)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// 写真の共有の前に、画像を確かめる画面。形（ストーリーズ・正方形）を選び、画像と曲のリンクを一緒に送る
struct PhotoShareView: View {
    let item: PhotoShareItem
    let onClose: () -> Void
    /// 写真を外から渡すとき（見本）。なければ写真ライブラリから読む
    var preloaded: UIImage? = nil
    #if DEBUG
    var videoDemo = false
    #endif

    @State private var format = ShareCardFormat.story
    @State private var photo: UIImage?
    @State private var artwork: UIImage?
    @State private var tint: Color = .gray
    @State private var loaded = false
    @State private var image: UIImage?
    @State private var isVideo = false
    @State private var video = PhotoVideoShare()
    @Environment(\.scenePhase) private var scenePhase

    @MainActor
    static func present(_ item: PhotoShareItem, photo: UIImage? = nil) {
        ShareSheetPresenter.present { close in PhotoShareView(item: item, onClose: close, preloaded: photo) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Group {
                        if isVideo, let player = video.player {
                            VideoPlayer(player: player)
                                .aspectRatio(format.size.width / format.size.height, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 20))
                                .accessibilityLabel("書き出した動画のプレビュー")
                        } else {
                            ShareCardPreviewImage(image: image, format: format)
                        }
                    }
                        .frame(maxHeight: 460)
                        .padding(.horizontal, format == .square ? 24 : 60)
                    Picker("形", selection: $format) {
                        ForEach(ShareCardFormat.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .disabled(video.exporting)
                    Picker("出力", selection: $isVideo) {
                        Text("画像").tag(false)
                        Text("動画").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 20)
                    .disabled(video.exporting)
                    if isVideo { PhotoVideoOptions(video: video, item: item) }
                }
                .padding(.vertical, 16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                if isVideo {
                    PhotoVideoActions(video: video, item: item, photo: photo, artwork: artwork, tint: tint, format: format)
                } else {
                Button {
                    if let image { ActivityShare.present(image: image, title: item.shareTitle, url: item.song?.url) }
                } label: {
                    Label(item.song?.url == nil ? "画像を共有" : "画像とリンクを共有", systemImage: "square.and.arrow.up")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(image == nil)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color(uiColor: .systemGroupedBackground))
                }
            }
            .navigationTitle("写真を共有")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる", action: onClose) }
            }
        }
        .task { await load() }
        .task(id: isVideo) { if isVideo { await video.prepare(item) } }
        .onChange(of: format) { render(); video.invalidate() }
        .onChange(of: video.configuration) { video.invalidate() }
        .onChange(of: isVideo) { if !isVideo { video.player?.pause() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { video.cancel(); video.player?.pause() }
        }
        .onDisappear { video.stop() }
        .interactiveDismissDisabled(video.exporting)
        .alert("動画の共有", isPresented: Binding(get: { video.error != nil }, set: { if !$0 { video.error = nil } })) {
            Button("閉じる", role: .cancel) { video.error = nil }
        } message: { Text(video.error ?? "") }
    }

    private func load() async {
        // ストーリーズの縦 1920px が埋まる大きさで読む
        artwork = await ShareArtworkLoader.image(item.song?.artworkURL, trackID: item.song?.trackID, pixels: 360)
        if let preloaded {
            photo = preloaded
        } else {
            photo = await WalkPhotos.image(id: item.photoID, side: 640)
        }
        tint = ShareTint.color(of: artwork, fallbackKey: item.song?.title ?? item.photoID)
        loaded = true
        render()
        #if DEBUG
        if videoDemo {
            let demoFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoVideoDemo")
            video.useDemo(lines: PhotoVideoShareDemo.lines, motion: PhotoVideoShareDemo.motion,
                          audio: try? PhotoVideoShareDemo.audio(in: demoFolder))
            isVideo = true
        }
        #endif
    }

    private func render() {
        guard loaded else { return }
        image = ShareCardRenderer.image(PhotoShareCard(item: item, photo: photo, artwork: artwork, tint: tint, format: format),
                                        format: format)
    }
}
