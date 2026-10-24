import AVFoundation
import SoundWalkCore
import SwiftUI

/// アルバム・アーティストのページへの移動先
enum MusicRoute: Hashable {
    /// 曲の入っているアルバム（曲の ID）
    case albumOfTrack(String)
    /// アルバム（アルバムの ID）
    case album(String)
    case artist(ArtistRef)
    /// Apple Music のプレイリスト（ミュージックのタブから）
    case playlist(String)
}

/// 移動先のページ。ページの中からさらに移るときも、これで次のページを作る
struct MusicPage: View {
    let route: MusicRoute
    var onOpenPlayer: () -> Void = {}

    var body: some View {
        switch route {
        case .albumOfTrack(let trackID): AlbumPage(source: .track(trackID), onOpenPlayer: onOpenPlayer)
        case .album(let albumID): AlbumPage(source: .album(albumID), onOpenPlayer: onOpenPlayer)
        case .artist(let artist): ArtistPage(artist: artist, onOpenPlayer: onOpenPlayer)
        case .playlist(let id): PlaylistPage(playlistID: id, onOpenPlayer: onOpenPlayer)
        }
    }
}

/// アーティストのページ。プレイヤー・アルバムのページでアーティスト名から移る。
/// 見た目はミュージックアプリのアーティストの画面に合わせる:
/// - 上は画面の幅いっぱいの大きな写真（短い映像があれば流す。なければ写真をゆっくり寄ったり動いたりさせる）、
///   下は背景の色へ溶かす。その上に、真ん中に大きな名前と、シャッフル・大きな白い再生・ミュージックで開く丸いボタン
/// - 最新の作品のカード（ジャケット・発売日・名前・曲数）
/// - 「トップソング」（ジャケット・曲名・作品と年・「…」）、アルバム・シングルとEP・コンピレーションの横に送れる並び
/// 背景は写真の色を暗くしたもので、文字は白。人気の曲・作品は、読めたものだけ出す。画面の下には再生中のバー
struct ArtistPage: View {
    let artist: ArtistRef
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.openURL) private var openURL
    @State private var page: ArtistPageContent?
    /// 写真の代わりに流す短い映像（Apple Music のアーティストで、映像があるときだけ）
    @State private var motionVideo: URL?
    @State private var loadError: String?
    @State private var canControl = true
    @State private var playingID: String?
    @State private var errorText: String?
    @State private var tint: Color?
    /// 再生中の印の色（流れている曲のジャケットの色。Dynamic Island と同じ）
    @State private var accent: Color?
    @State private var showsAllTopTracks = false
    @State private var showsTitle = false
    /// このページから移る先（作品・別のアーティスト）
    @State private var next: MusicRoute?
    /// ジャケットから移るときの、広がり始めるジャケットの印（iOS 18 から。ジャケット以外から移るときは nil）
    @State private var zoomID: String?
    @Namespace private var zoom
    /// 一覧を送った量。毎フレーム変わるので、ページの状態には持たず、後ろの写真だけが読む
    @State private var scroll = ScrollTracker()

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }
    private var background: Color { tint ?? Color(white: 0.12) }
    /// ミュージックでアーティストを開くリンク
    private var musicURL: URL? { MusicLinks.artistURL(artist.id) }

    var body: some View {
        Group {
            if let page {
                content(page)
            } else if let loadError {
                ContentUnavailableView {
                    Label("アーティストを読み込めません", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("もう一度") { Task { await load() } }
                }
            } else {
                ProgressView("読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.4), value: tint)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .navigationTitle(showsTitle ? artist.name : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = musicURL {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // 共有と「…」は白（ミュージックアプリと同じ。アプリの色にしない）
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .tint(.white)
                        .accessibilityLabel("共有")
                    Menu {
                        Button { openURL(url) } label: { Label(MusicLinks.openLabel(artist.id), systemImage: "arrow.up.right") }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .tint(.white)
                    .accessibilityLabel("その他")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        // ジャケットから移るときは、押したジャケットからページが広がる（ミュージックアプリと同じ）
        .navigationDestination(item: $next) {
            MusicPage(route: $0, onOpenPlayer: onOpenPlayer).zoomTransition(from: zoomID, in: zoom)
        }
        .task(id: artist.id) { await load() }
        .task(id: artist.id) { motionVideo = await model.artistMotionVideo(id: artist.id) }
        .task(id: page?.imageURL) {
            guard let url = page?.imageURL else { return }
            tint = await AlbumTint.color(for: url)
        }
        .task(id: nowPlaying?.track.artworkURL) {
            guard let url = nowPlaying?.track.artworkURL else { return }
            accent = await AlbumTint.colors(for: url)?.accent
        }
        .task { canControl = await model.canControlPlayback() }
    }

    // MARK: - 中身

    /// 写真は中身と一緒に流さず、後ろに止めておく（ミュージックアプリと同じ）。中身を上へ送ると、写真の上を
    /// 名前・ボタン・一覧が流れていき、写真はだんだんぼけて暗くなる。いちばん上からさらに下へ引くと、写真が上から伸びる
    private func content(_ page: ArtistPageContent) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let heroHeight = width * Self.heroAspect
            ZStack(alignment: .top) {
                HeroBackdrop(url: page.imageURL, video: motionVideo, scroll: scroll, width: width, height: heroHeight,
                             background: background)
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        heroOverlay(page, height: heroHeight)
                        if let errorText {
                            Text(errorText).font(.footnote).foregroundStyle(.red).padding(.horizontal, 20)
                        }
                        if let latest = page.albums?.first { latestRelease(latest) }
                        if let top = page.topTracks, !top.isEmpty { topSongs(top) }
                        let albums = page.albums ?? []
                        shelf("アルバム", albums.filter { $0.kind == .album })
                        shelf("シングルとEP", albums.filter { $0.kind == .single })
                        shelf("コンピレーション", albums.filter { $0.kind == .compilation })
                        if page.topTracks == nil && page.albums == nil {
                            Text("このアーティストの曲と作品を読み込めませんでした。")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.6))
                                .padding(.horizontal, 20)
                        }
                        footer
                    }
                    .padding(.bottom, 16)
                    // 送った量（いちばん上で0、上へ送ると負、下へ引くと正）。写真だけが読む（ページは描き直さない）
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.scrollSpace)).minY } action: { [scroll] y in
                        scroll.offset = y
                    }
                }
                .coordinateSpace(name: Self.scrollSpace)
                .scrollIndicators(.hidden)
            }
        }
        // 写真を状態バーの裏まで広げる（上の余白から始めない）
        .ignoresSafeArea(.container, edges: .top)
        .foregroundStyle(.white)
    }

    private static let scrollSpace = "artistScroll"

    /// 写真の上に重ねる、名前とボタン（写真の下の方の真ん中）。中身と一緒に流れる
    private func heroOverlay(_ page: ArtistPageContent, height: CGFloat) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            Text(page.name)
                .font(.system(size: 44, weight: .heavy))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .shadow(color: .black.opacity(0.25), radius: 10)
                .padding(.horizontal, 24)
            heroButtons(page)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .padding(.bottom, 4)
        // 名前が上へ隠れたら、上のバーにアーティスト名を出す
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 260 } action: { hidden in
            withAnimation(.easeInOut(duration: 0.2)) { showsTitle = hidden }
        }
    }

    /// 写真の縦横の比（縦長。ミュージックアプリと同じく画面の半分ほどの高さ）
    private static let heroAspect: CGFloat = 1.22

    /// シャッフル・再生・ミュージックで開く丸いボタン（真ん中の再生は大きな白い丸）
    private func heroButtons(_ page: ArtistPageContent) -> some View {
        let tracks = (page.topTracks ?? []).map(\.track)
        return HStack(spacing: 30) {
            circleButton(systemImage: "shuffle", label: "シャッフル再生") {
                // トップソングを混ぜた順に並べて、その頭から流す
                play(tracks.shuffled(), from: 0)
            }
            .disabled(tracks.isEmpty || !canControl || playingID != nil)
            Button { play(tracks, from: 0) } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(background)
                    .offset(x: 2)
                    .frame(width: 74, height: 74)
                    .background(.white, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(tracks.isEmpty || !canControl || playingID != nil)
            .opacity(tracks.isEmpty || !canControl ? 0.5 : 1)
            .accessibilityLabel("トップソングを再生")
            Button {
                if let musicURL { openURL(musicURL) }
            } label: {
                Image(uiImage: MusicLinks.menuIcon(artist.id))
                    .renderingMode(.template)
                    .frame(width: 50, height: 50)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(MusicLinks.openLabel(artist.id))
        }
    }

    private func circleButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 50)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 次のページへ移る。ジャケットから移るときは、そのジャケットから広がる
    private func open(_ route: MusicRoute, zoomingFrom source: String?) {
        zoomID = source
        next = route
    }

    /// 最新の作品のカード（ミュージックアプリの「最新リリース」）
    private func latestRelease(_ album: AlbumSummary) -> some View {
        Button { open(.album(album.id), zoomingFrom: "latest-\(album.id)") } label: {
            HStack(spacing: 16) {
                Artwork(url: album.artworkURL, size: 112, cornerRadius: 8)
                    .zoomSource("latest-\(album.id)", in: zoom, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 4) {
                    if let date = Self.releaseLabel(album.releaseDate) {
                        Text(date).font(.footnote).foregroundStyle(.white.opacity(0.7))
                    }
                    Text(album.name)
                        .font(.headline)
                        .lineLimit(2)
                    if let count = album.totalTracks {
                        Text(album.kind == .single && count == 1 ? "シングル" : "\(count)曲")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .accessibilityHint("最新の作品を開く")
    }

    /// トップソング（5曲。見出しの「›」で10曲まで）
    private func topSongs(_ songs: [TopTrack]) -> some View {
        let shown = showsAllTopTracks ? songs : Array(songs.prefix(5))
        let tracks = songs.map(\.track)
        return VStack(alignment: .leading, spacing: 4) {
            // 6曲以上あれば、見出しの「›」で残りも出す（5曲以下なら見出しだけ）
            if songs.count > 5 {
                Button {
                    withAnimation(.snappy(duration: 0.3)) { showsAllTopTracks.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("トップソング").font(.title3.bold())
                        Image(systemName: "chevron.right")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white.opacity(0.6))
                            .rotationEffect(.degrees(showsAllTopTracks ? 90 : 0))
                    }
                }
                .buttonStyle(.plain)
                .padding(.bottom, 6)
            } else {
                Text("トップソング").font(.title3.bold()).padding(.bottom, 6)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                topSongRow(song, index: index, tracks: tracks, isLast: index == shown.count - 1)
            }
        }
        .padding(.horizontal, 20)
    }

    private func topSongRow(_ song: TopTrack, index: Int, tracks: [TrackInfo], isLast: Bool) -> some View {
        let track = song.track
        let isCurrent = nowPlaying?.track.id == track.id
        let subtitle = [track.album, song.year.map { "\($0)年" }].compactMap { $0 }.joined(separator: "・")
        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                Artwork(url: track.artworkURL, size: 50)
                    .zoomSource("song-\(track.id)", in: zoom, cornerRadius: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if playingID == track.id {
                    ProgressView().controlSize(.small)
                } else if isCurrent {
                    NowPlayingIndicator(isPlaying: nowPlaying?.isPlaying == true, color: accent ?? .white)
                }
                Menu {
                    Button { play(tracks, from: index) } label: { Label("再生", systemImage: "play") }
                        .disabled(!canControl)
                    Button { open(.albumOfTrack(track.id), zoomingFrom: "song-\(track.id)") } label: {
                        Label("アルバムへ移動", systemImage: "square.stack")
                    }
                    if let url = MusicLinks.trackURL(track.id) {
                        ShareLink(item: url) { Label("共有", systemImage: "square.and.arrow.up") }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("その他")
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onTapGesture { if canControl { play(tracks, from: index) } }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("トップソングをこの曲から再生")
            if !isLast {
                Divider().overlay(.white.opacity(0.15)).padding(.leading, 64)
            }
        }
    }

    /// 作品の横に送れる並び
    @ViewBuilder
    private func shelf(_ title: String, _ albums: [AlbumSummary]) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.bold()).padding(.horizontal, 20)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            Button { open(.album(album.id), zoomingFrom: "\(title)-\(album.id)") } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Artwork(url: album.artworkURL, size: 150, cornerRadius: 8)
                                        .zoomSource("\(title)-\(album.id)", in: zoom, cornerRadius: 8)
                                    Text(album.name)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    if let year = album.year {
                                        Text(year).font(.footnote).foregroundStyle(.white.opacity(0.6))
                                    }
                                }
                                .frame(width: 150, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private var footer: some View {
        Button {
            if let musicURL { openURL(musicURL) }
        } label: {
            HStack(spacing: 6) {
                AppleMusicMark(size: 21)
                Text(MusicLinks.openLabel(artist.id))
            }
        }
        .buttonStyle(.plain)
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.6))
        .padding(.horizontal, 20)
    }

    /// "2026-01-23" → 2026年1月23日
    private static func releaseLabel(_ date: String?) -> String? {
        guard let date else { return nil }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        switch parts.count {
        case 3: return "\(parts[0])年\(parts[1])月\(parts[2])日"
        case 2: return "\(parts[0])年\(parts[1])月"
        case 1: return "\(parts[0])年"
        default: return nil
        }
    }

    // MARK: - 操作

    private func load() async {
        loadError = nil
        do {
            page = try await model.artistPage(id: artist.id)
            // 開きそうな作品（最新と、並びの初めの方）を先に読んでおく
            AppleMusicCatalog.shared.prefetchAlbums((page?.albums ?? []).prefix(6).map(\.id))
        } catch {
            loadError = PlayerSheet.message(for: error)
        }
    }

    /// 曲の並びの index 番目から再生する
    private func play(_ tracks: [TrackInfo], from index: Int) {
        guard playingID == nil, tracks.indices.contains(index) else { return }
        playingID = tracks[index].id
        errorText = nil
        Task {
            defer { playingID = nil }
            do {
                try await model.play(tracks: tracks, from: index)
            } catch {
                errorText = PlayerSheet.message(for: error)
            }
        }
    }
}

/// 一覧を送った量（いちばん上で0、上へ送ると負、下へ引くと正）
@MainActor
@Observable
final class ScrollTracker {
    var offset: CGFloat = 0
}

/// 後ろに止めておく大きな写真。上へ送るとぼけて暗くなり、いちばん上から下へ引くと上から伸びる（ミュージックアプリと同じ）
private struct HeroBackdrop: View {
    let url: URL?
    let video: URL?
    let scroll: ScrollTracker
    let width: CGFloat
    let height: CGFloat
    let background: Color

    var body: some View {
        let pull = max(0, scroll.offset)
        let scrolled = max(0, -scroll.offset)
        // 写真の半分ほど送ったところで、いちばんぼける
        let progress = min(1, scrolled / max(height * 0.55, 1))
        HeroPhoto(url: url, video: video)
            // 下へ引いた分だけ高くし、上を起点に広げる（写真の上端は画面の上に付いたまま）
            .frame(width: width, height: height + pull)
            .clipped()
            .blur(radius: 26 * progress, opaque: true)
            .overlay(Color.black.opacity(0.22 * progress))
            .overlay {
                // 写真の下の方を背景の色へ溶かす（名前とボタンが読めるように）
                LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                       .init(color: background.opacity(0.75), location: 0.75),
                                       .init(color: background, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: width, height: height + pull, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 上の大きな写真。Apple Music のアーティストで短い映像があれば、写真の上に重ねて繰り返し流す
/// （ミュージックアプリと同じ。音は出さない。視差効果を減らす設定・低電力モードのときは写真のまま）
private struct HeroPhoto: View {
    let url: URL?
    var video: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var videoReady = false

    var body: some View {
        ZStack {
            AsyncImage(url: url) { image in
                image.resizable()
                    .scaledToFill()
            } placeholder: {
                Color.white.opacity(0.08)
                    .overlay(Image(systemName: "music.microphone").font(.largeTitle).foregroundStyle(.white.opacity(0.4)))
            }
            if let video, !reduceMotion, !ProcessInfo.processInfo.isLowPowerModeEnabled {
                // 映像の最初の絵が出るまでは写真のまま。出たら写真から映像へ溶かす
                LoopingVideo(url: video, ready: $videoReady)
                    .opacity(videoReady ? 1 : 0)
                    .animation(.easeInOut(duration: 0.6), value: videoReady)
            }
        }
        .onChange(of: video) { videoReady = false }
    }
}

/// 音を出さずに繰り返し流す映像（枠いっぱいに、はみ出す所は切る）
private struct LoopingVideo: UIViewRepresentable {
    let url: URL
    @Binding var ready: Bool

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.onReady = { ready = $0 }
        view.play(url)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.onReady = { ready = $0 }
        view.play(url)
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.stop()
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var readyObservation: NSKeyValueObservation?
        private var current: URL?
        var onReady: ((Bool) -> Void)?

        func play(_ url: URL) {
            guard url != current else { return }
            stop()
            current = url
            // 映像は音を出さない。アプリの中のプレイヤーやほかのアプリの再生を止めない設定にしておく（`PlaybackAudioSession`）
            PlaybackAudioSession.configure()
            let player = AVQueuePlayer()
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.allowsExternalPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.player = player
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let isReady = layer.isReadyForDisplay
                DispatchQueue.main.async { self?.onReady?(isReady) }
            }
            self.player = player
            player.play()
        }

        func stop() {
            readyObservation = nil
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
            playerLayer.player = nil
            current = nil
        }
    }
}

extension View {
    /// ページが広がり始めるジャケット（iOS 18 からのズームの移り方。iOS 17 では何もしない）
    @ViewBuilder
    func zoomSource(_ id: String, in namespace: Namespace.ID, cornerRadius: CGFloat) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            self
        }
    }

    /// 印を付けたジャケットからページが広がるように移る（印がなければ、ふつうの横からの移り方）
    @ViewBuilder
    func zoomTransition(from id: String?, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *), let id {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
