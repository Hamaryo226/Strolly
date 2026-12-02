import AVFoundation
import MusicKit
import SoundWalkCore
import SwiftUI

/// 音楽の詳細ページへの移動先
enum MusicRoute: Hashable {
    /// 曲の入っているアルバム（曲の ID）
    case albumOfTrack(String, inLibrary: Bool = false)
    /// アルバム（アルバムの ID）
    case album(String, inLibrary: Bool = false)
    case artist(ArtistRef)
    /// Apple Music のプレイリスト（ミュージックのタブから）
    case playlist(String, inLibrary: Bool = false)
}

/// 移動先のページ。ページの中からさらに移るときも、これで次のページを作る
struct MusicPage: View {
    let route: MusicRoute
    var albumPreview: MusicShelfItem? = nil
    var onOpenPlayer: () -> Void = {}

    var body: some View {
        Group {
            switch route {
            case .albumOfTrack(let trackID, let inLibrary):
                AlbumPage(source: .track(trackID, inLibrary: inLibrary), openingPreview: albumPreview, onOpenPlayer: onOpenPlayer)
            case .album(let albumID, let inLibrary):
                AlbumPage(source: .album(albumID, inLibrary: inLibrary), openingPreview: albumPreview, onOpenPlayer: onOpenPlayer)
            case .artist(let artist): ArtistPage(artist: artist, onOpenPlayer: onOpenPlayer)
            case .playlist(let id, let inLibrary): PlaylistPage(playlistID: id, inLibrary: inLibrary, onOpenPlayer: onOpenPlayer)
            }
        }
        .appBottomBarSafeArea()
    }
}

/// アーティストのページ。プレイヤー・アルバムのページでアーティスト名から移る。
/// 見た目はミュージックアプリのアーティストの画面に合わせる:
/// - 上は画面の幅いっぱいの大きな写真（短い映像があれば流し、なければ静止画を表示する）、
///   下は背景の色へ溶かす。その上に、真ん中に名前と、「i」（紹介）・大きな白い再生・シャッフルの丸いボタン
///   （公式の「☆」（お気に入り）は、アーティストをお気に入りにする公開の方法がないのでシャッフルにしている）
/// - 最新の作品のカード（ジャケット・発売日・名前と「E」・曲数・ライブラリに追加）
/// - 「トップソング」（ジャケット・曲名と「E」・作品と年・「…」）、アルバム・シングルとEP・コンピレーションの横に送れる並び
/// 背景は写真の背景の色（Apple Music が決めた色）から作り、文字は白。人気の曲・作品は、読めたものだけ出す。画面の下には再生中のバー
struct ArtistPage: View {
    let artist: ArtistRef
    var onOpenPlayer: () -> Void = {}

    init(artist: ArtistRef, onOpenPlayer: @escaping () -> Void = {}) {
        self.artist = artist
        self.onOpenPlayer = onOpenPlayer
        let catalog = AppleMusicCatalog.shared
        _page = State(initialValue: catalog.cachedArtistPage(id: artist.id))
        _loadedExtras = State(initialValue: catalog.cachedArtistExtras(id: artist.id).map { (artist.id, $0) })
    }

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.openURL) private var openURL
    @Environment(\.isAppPageActive) private var isTabActive
    @Environment(\.isExpandedPlayerPresented) private var isPlayerPresented
    @Environment(\.scenePhase) private var scenePhase
    @State private var page: ArtistPageContent?
    @State private var loadedExtras: (id: String, value: ArtistExtras)?
    @State private var extrasError: String?
    @State private var extrasLoad: (id: String, token: UUID)?
    @State private var loadedHero: (id: String, artwork: ArtistMotionArtworkClient.Artwork)?
    @State private var isPageVisible = false
    @State private var loadError: String?
    @State private var canControl = true
    @State private var playingID: String?
    @State private var tint: Color?
    /// 再生中の印の色（流れている曲のジャケットの色。Dynamic Island と同じ）
    @State private var accent: Color?
    @Remembered("topSongs") private var showsAllTopTracks = false
    @Remembered("similar") private var showsAllSimilar = false
    @Remembered("albumShelf") private var selectedAlbumShelf: AlbumShelf? = nil
    @State private var isAlbumShelfVisible = false
    @State private var failedAlbumContinuation: UUID?
    @State private var showsInfo = false
    /// ライブラリに追加した作品（最新の作品のカードの「＋」）
    @State private var addedAlbums: Set<String> = []
    @State private var addingAlbum: String?
    /// このページから移る先（作品・別のアーティスト）
    @Remembered("next") private var next: MusicDestination? = nil
    @Remembered("topSongsNext") private var topSongsNext: MusicDestination? = nil
    @Remembered("albumShelfNext") private var albumShelfNext: MusicDestination? = nil
    /// 一覧を送った量。毎フレーム変わるので、ページの状態には持たず、後ろの写真だけが読む
    @State private var scroll = ScrollTracker()

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }
    private var extras: ArtistExtras {
        guard let loadedExtras, loadedExtras.id == artist.id else { return ArtistExtras() }
        return loadedExtras.value
    }
    private var background: Color { tint ?? Color(white: 0.12) }
    private var heroArtwork: ArtistMotionArtworkClient.Artwork? {
        guard let loadedHero, loadedHero.id == artist.id else { return nil }
        return loadedHero.artwork
    }
    private var heroRequest: String? {
        isPageVisible && isTabActive && !isPlayerPresented && !showsInfo && scenePhase == .active ? artist.id : nil
    }
    /// ミュージックでアーティストを開くリンク
    private var musicURL: URL? { MusicLinks.artistURL(artist.id) }

    private enum AlbumShelf: String {
        case albums, singles, live, other, appearsOn

        var title: String {
            switch self {
            case .albums: "アルバム"
            case .singles: "シングルとEP"
            case .live: "ライブアルバム"
            case .other: "ベストアルバム、その他"
            case .appearsOn: "参加作品"
            }
        }
    }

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
        // 上のバー（記号・状態バー）だけを暗い見た目にする。アプリ全体を暗くする preferredColorScheme は使わない
        // （開くたびにアプリ全体の見た目が切り替わり、後ろのページが組み直されて下へずれる。戻ったあとも暗いまま残る）
        .toolbarColorScheme(.dark, for: .navigationBar)
        // 送っても上のバーにアーティスト名を出さず、バーの後ろのガラス（ぼかし）も敷かない（写真と中身がそのまま見える）
        .navigationTitle(artist.name)
        .hidesBarTitle()
        .toolbarBackground(.hidden, for: .navigationBar)
        .modifier(HidesTopScrollEdge())
        .toolbar {
            if let url = musicURL {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // 共有と「…」は白（ミュージックアプリと同じ。アプリの色にしない）
                    // アーティストの写真と名前の共有の画像を確かめる画面を出し、画像とリンクを一緒に送る
                    Button {
                        MusicShareView.present(MusicShareItem(kind: .artist, title: artist.name, subtitle: nil,
                                                              detail: page?.genres.first, artworkURL: page?.imageURL, url: url))
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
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
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        // トップソングの見出しの「›」で、全部を別のページに出す
        .scopedDestination(isPresented: $showsAllTopTracks, "topSongs") { topSongsPage(page?.topTracks ?? []) }
        // 同じタイプのアーティストの見出しの「›」も、別のページに一覧を出す
        .scopedDestination(isPresented: $showsAllSimilar, "similar") { similarArtistsPage }
        .scopedDestination(item: $selectedAlbumShelf, "albumShelf") { albumShelfPage($0) }
        .onNavigationVisibilityChange { isPageVisible = $0 }
        .task(id: artist.id) { await load() }
        .task(id: artist.id) { await loadExtras() }
        .task(id: heroRequest, priority: .utility) {
            guard let id = heroRequest, heroArtwork == nil, !Task.isCancelled,
                  let artwork = await model.artistHeroArtwork(id: id), !Task.isCancelled else { return }
            loadedHero = (id, artwork)
        }
        .task(id: page?.imageURL) {
            // Apple Music が写真ごとに決めている背景の色があれば、それを使う（ミュージックアプリと同じ色になる）
            if let rgb = page?.artworkBackground {
                tint = AlbumTint.artistBackground(red: rgb[0], green: rgb[1], blue: rgb[2])
                return
            }
            guard let url = page?.imageURL else { return }
            tint = await AlbumTint.color(for: url)
        }
        .sheet(isPresented: $showsInfo) {
            if let page { ArtistInfoSheet(page: page) }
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
            // 広い画面（iPhone Duo の内側）だけ、写真が画面の高さの6割を超えないように。
            // ふつうの iPhone では縮めない（下のタブと再生中のバーの分だけ画面が低く測られ、名前とボタンが上へずれるため）
            let heroHeight = width > 600 ? min(width * Self.heroAspect, max(geo.size.height * 0.6, 360))
                                         : width * Self.heroAspect
            ZStack(alignment: .top) {
                HeroBackdrop(url: page.imageURL, artwork: page.libraryArtwork, video: heroArtwork?.videoURL,
                             allowsMotion: isPageVisible && !showsInfo,
                             scroll: scroll, width: width, height: heroHeight,
                             background: background)
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        heroOverlay(page, width: width, height: heroHeight)
                        if let latest = page.albums?.first { latestRelease(latest) }
                        if let top = page.topTracks, !top.isEmpty { topSongs(top) }
                        shelf(.albums)
                        shelf(.singles)
                        albumPager(automatic: false, screenIsVisible: isPageVisible)
                            .padding(.horizontal, 20)
                        ArtistExtraShelves(extras: extras, part: .videos) { next = $0 }
                        if let musicURL {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("コンサート情報").font(.title3.bold())
                                Button { openURL(musicURL) } label: {
                                    Label("Apple Musicで確認", systemImage: "arrow.up.right")
                                }
                                .buttonStyle(.plain)
                                Text("Apple Musicのアーティストページで公演情報を確認できます。掲載されていない場合もあります。")
                                    .font(.footnote).foregroundStyle(.white.opacity(0.6))
                            }.padding(.horizontal, 20)
                        }
                        shelf(.live)
                        // 編集盤と通常の分類に入らない注目作品を、同じ段にまとめる
                        shelf(.other)
                        shelf(.appearsOn)
                        ArtistExtraShelves(extras: extras, part: .discovery, onOpen: { next = $0 },
                                           onShowAllArtists: { showsAllSimilar = true })
                        if extrasLoad?.id == artist.id, loadedExtras?.id != artist.id {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                        if let extrasError {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(extrasError).font(.footnote).foregroundStyle(.white.opacity(0.6))
                                Button("もう一度読み込む") { Task { await loadExtras() } }
                            }.padding(.horizontal, 20)
                        }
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
                    .onGeometryChange(for: CGFloat.self) {
                        // 写真が隠れた先では、スクロールしてもぼかしと位置は変わらない。
                        max(-heroHeight, $0.frame(in: .named(Self.scrollSpace)).minY)
                    } action: { [scroll] y in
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
    private func heroOverlay(_ page: ArtistPageContent, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            if let logo = heroArtwork?.logo {
                // 公式の見出しと同じく幅の約6割。縦長ロゴは写真と操作を隠さない高さに収める。
                let logoWidth = min(width * 0.60, 360)
                SizedArtworkImage(url: logo.url, fills: false) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFit()
                    } else {
                        artistName(page.name)
                    }
                }
                .frame(width: logoWidth, height: min(logoWidth / logo.aspectRatio, width * 0.26))
                .accessibilityLabel(page.name)
                .accessibilityAddTraits(.isHeader)
            } else {
                artistName(page.name)
            }
            heroButtons(page)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }

    private func artistName(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 36, weight: .heavy))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .minimumScaleFactor(0.5)
            .shadow(color: .black.opacity(0.25), radius: 10)
            .padding(.horizontal, 24)
            .accessibilityAddTraits(.isHeader)
    }

    /// 写真の縦横の比（縦長。ミュージックアプリと同じく画面の半分ほどの高さ）
    private static let heroAspect: CGFloat = 1.2

    /// 「i」（紹介）・再生・シャッフルの丸いボタン（真ん中の再生は大きな白い丸。ミュージックアプリと同じ大きさと間隔）
    private func heroButtons(_ page: ArtistPageContent) -> some View {
        let tracks = (page.topTracks ?? []).map(\.track)
        return HStack(spacing: 24) {
            circleButton(systemImage: "info", label: "アーティストについて") { showsInfo = true }
                .disabled(page.notes == nil && page.genres.isEmpty)
            Button { play(tracks, from: 0) } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(background)
                    .offset(x: 2)
                    .frame(width: 72, height: 72)
                    .background(.white, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(tracks.isEmpty || !canControl || playingID != nil)
            .opacity(tracks.isEmpty || !canControl ? 0.5 : 1)
            .accessibilityLabel("トップソングを再生")
            circleButton(systemImage: "shuffle", label: "シャッフル再生") {
                // シャッフルを入れて、トップソングのどれかから流す
                play(tracks, from: Int.random(in: 0..<max(tracks.count, 1)), shuffle: true)
            }
            .disabled(tracks.isEmpty || !canControl || playingID != nil)
        }
    }

    private func circleButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.bold))
                .frame(width: 48, height: 48)
                .background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 次のページへ移る。ジャケットから移るときは、そのジャケットから広がる
    private func open(_ route: MusicRoute, from sourceID: String? = nil) {
        next = MusicDestination(route: route, artworkSourceID: sourceID)
    }

    /// 最新の作品のカード（ミュージックアプリの「最新リリース」。右にライブラリに追加の丸いボタン）
    private func latestRelease(_ album: AlbumSummary) -> some View {
        let added = addedAlbums.contains(album.id)
        let card = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return HStack(spacing: 14) {
            MusicZoomButton(key: "latest-\(album.id)") { open(.album(album.id, inLibrary: album.isFromLibrary), from: $0) } label: {
                HStack(spacing: 14) {
                    albumArtwork(album, size: 96)
                    VStack(alignment: .leading, spacing: 3) {
                        if let date = Self.releaseLabel(album.releaseDate) {
                            Text(date).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                        }
                        Self.title(album.name, isExplicit: album.isExplicit)
                            .font(.headline)
                            .lineLimit(2)
                        if let count = album.totalTracks {
                            Text(album.kind == .single && count == 1 ? "シングル" : "\(count)曲")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("最新の作品を開く")
            // 長押しで、アルバムの操作のリスト
            .albumContextMenu(id: album.id, name: album.name, artist: artist.name,
                              artworkURL: album.artworkURL, inLibrary: album.isFromLibrary)
            Button { addToLibrary(album) } label: {
                Group {
                    if addingAlbum == album.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: added ? "checkmark" : "plus")
                            .font(.body.weight(.bold))
                    }
                }
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(added || addingAlbum != nil || !MusicLinks.isCatalogID(album.id))
            .accessibilityLabel(added ? "ライブラリに追加済み" : "ライブラリに追加")
        }
        .padding(12)
        .padding(.trailing, 8)
        .background(.white.opacity(0.1), in: card)
        .overlay(card.strokeBorder(.white.opacity(0.08)))
        .padding(.horizontal, 20)
    }

    /// 名前のあとに「E」の印（露骨な表現を含む作品・曲。ミュージックアプリと同じく、名前の最後の行に続ける）
    private static func title(_ name: String, isExplicit: Bool) -> Text {
        guard isExplicit else { return Text(name) }
        let badge = Text(Image(systemName: "e.square.fill")).foregroundStyle(.white.opacity(0.6))
        return Text("\(name) \(badge)")
    }

    /// トップソング（5曲を縦に並べる）。見出しの「›」で、全部を別のページに出す（ミュージックアプリと同じ）
    private func topSongs(_ songs: [TopTrack]) -> some View {
        let shown = Array(songs.prefix(5))
        let tracks = songs.map(\.track)
        return VStack(alignment: .leading, spacing: 4) {
            Button { showsAllTopTracks = true } label: {
                HStack(spacing: 6) {
                    Text("トップソング").font(.title3.bold())
                    Image(systemName: "chevron.right")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .buttonStyle(.plain)
            .padding(.bottom, 6)
            .accessibilityHint("トップソングをすべて表示")
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                topSongRow(song, index: index, tracks: tracks, isLast: index == shown.count - 1) { next = $0 }
            }
        }
        .padding(.horizontal, 20)
    }

    /// トップソングの一覧のページ（見出しの「›」から）
    private func topSongsPage(_ songs: [TopTrack]) -> some View {
        let tracks = songs.map(\.track)
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    topSongRow(song, index: index, tracks: tracks, isLast: index == songs.count - 1) { topSongsNext = $0 }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .modifier(listPageChrome("トップソング"))
        .musicDestination($topSongsNext, onOpenPlayer: onOpenPlayer)
    }

    /// 同じタイプのアーティストの一覧のページ（見出しの「›」から。丸い写真・名前・「›」の行）
    private var similarArtistsPage: some View {
        let artists = extras.similar
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                    Button { open(.artist(ArtistRef(id: artist.id.rawValue, name: artist.name))) } label: {
                        HStack(spacing: 14) {
                            MusicArtwork(artwork: artist.artwork, size: 58).clipShape(Circle())
                            Text(artist.name).font(.body.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(TrackRowButtonStyle(leading: 20, trailing: 20))
                    if index < artists.count - 1 {
                        Divider().overlay(.white.opacity(0.15)).padding(.leading, 72)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .modifier(listPageChrome("同じタイプのアーティスト"))
    }

    /// 一覧のページの見た目（ミュージックアプリと同じく黒い背景・真ん中に小さい見出し・下に再生中のバー）
    private func listPageChrome(_ title: String) -> ArtistListPageChrome {
        ArtistListPageChrome(title: title, nowPlaying: nowPlaying,
                             showsBar: model.coordinator.isRecording && showsNowPlayingBar, onOpenPlayer: onOpenPlayer)
    }

    private func topSongRow(_ song: TopTrack, index: Int, tracks: [TrackInfo], isLast: Bool,
                            onOpen: @escaping (MusicDestination) -> Void) -> some View {
        let track = song.track
        let artworkSourceID = "song-\(track.id)"
        let isCurrent = nowPlaying?.isSameSong(id: track.id, title: track.title, artist: track.artist) == true
        let subtitle = [track.album, song.year.map { "\($0)年" }].compactMap { $0 }.joined(separator: "·")
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                MusicZoomButton(key: artworkSourceID) { sourceID in
                    onOpen(MusicDestination(route: .albumOfTrack(track.id), artworkSourceID: sourceID))
                } label: {
                    Artwork(url: track.artworkURL, size: 44)
                        .musicZoomSource(cornerRadius: ArtworkStyle.cornerRadius)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .songContextMenu(id: track.id, share: .song(track))
                .accessibilityLabel(track.title)
                .accessibilityHint("収録アルバムを開く")
                .accessibilityIdentifier("music.artist.songArtwork.\(track.id)")

                Button { if canControl { play(tracks, from: index) } } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Self.title(track.title, isExplicit: song.isExplicit).lineLimit(1)
                            if !subtitle.isEmpty {
                                NowPlayingText.subtitle(subtitle, isCurrent: isCurrent, isPlaying: nowPlaying?.isPlaying == true,
                                                        color: accent ?? .white)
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
                    }
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TrackRowButtonStyle(leading: 76, trailing: 68))
                .songContextMenu(id: track.id, share: .song(track))
                .accessibilityHint("トップソングをこの曲から再生")

                Menu {
                    Button { play(tracks, from: index) } label: { Label("再生", systemImage: "play") }
                        .disabled(!canControl)
                    Button {
                        onOpen(MusicDestination(route: .albumOfTrack(track.id)))
                    } label: {
                        Label("アルバムへ移動", systemImage: "square.stack")
                    }
                    if MusicLinks.trackURL(track.id) != nil {
                        Button { MusicShareView.present(.song(track)) } label: { Label("共有", systemImage: "square.and.arrow.up") }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 36, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("その他")
            }
            if !isLast {
                Divider().overlay(.white.opacity(0.15)).padding(.leading, 56)
            }
        }
    }

    /// 公開カタログの編集盤を優先し、重複する作品を1枚にまとめる
    private func otherAlbums(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        var candidates = extras.compilations + albums.filter { $0.kind == .compilation }
        if !extras.featured.isEmpty {
            let existing = Set(albums.map(\.id)).union(extras.live.map(\.id))
            candidates.append(contentsOf: extras.featured.filter { !existing.contains($0.id) })
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.id).inserted }
    }

    @ViewBuilder
    private func albumArtwork(_ album: AlbumSummary, size: CGFloat) -> some View {
        if let artwork = album.libraryArtwork {
            MusicArtwork(artwork: artwork, size: size, cornerRadius: 8)
        } else {
            Artwork(url: album.artworkURL, size: size, cornerRadius: 8)
                .musicZoomSource(cornerRadius: 8)
        }
    }

    private func albums(in shelf: AlbumShelf) -> [AlbumSummary] {
        let albums = page?.albums ?? []
        switch shelf {
        case .albums:
            let omitted = Set(extras.live.map(\.id)).union(extras.compilations.map(\.id))
            return albums.filter { $0.kind == .album && !omitted.contains($0.id) }
        case .singles: return albums.filter { $0.kind == .single }
        case .live: return extras.live
        case .other: return otherAlbums(albums)
        case .appearsOn: return extras.appearsOn
        }
    }

    /// 作品の横に送れる並び
    @ViewBuilder
    private func shelf(_ shelf: AlbumShelf) -> some View {
        let albums = albums(in: shelf)
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                albumShelfHeading(shelf, showsAll: albums.count > 5)
                    .font(.title3.bold())
                    .padding(.horizontal, 20)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("artist.shelf.\(shelf.rawValue)")
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            albumCard(album, shelf: shelf, size: 150) { next = $0 }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    @ViewBuilder
    private func albumShelfHeading(_ shelf: AlbumShelf, showsAll: Bool) -> some View {
        if showsAll {
            Button { selectedAlbumShelf = shelf } label: {
                HStack(spacing: 6) {
                    Text(shelf.title)
                    Image(systemName: "chevron.right")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("一覧を開く")
        } else {
            Text(shelf.title)
        }
    }

    private func albumShelfPage(_ shelf: AlbumShelf) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 40)
            let columnCount = max(2, Int((width + 14) / 174))
            let artworkSize = max(0, (width - 14 * CGFloat(columnCount - 1)) / CGFloat(columnCount))
            ScrollView {
                LazyVStack(spacing: 20) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(artworkSize), spacing: 14, alignment: .topLeading), count: columnCount),
                              spacing: 20) {
                        ForEach(albums(in: shelf)) { album in
                            albumCard(album, shelf: shelf, size: artworkSize) { albumShelfNext = $0 }
                        }
                    }
                    if shelf == .albums || shelf == .singles || shelf == .other {
                        albumPager(automatic: true, screenIsVisible: isAlbumShelfVisible)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .accessibilityIdentifier("artist.discography.grid")
        }
        .onNavigationVisibilityChange { isAlbumShelfVisible = $0 }
        .modifier(listPageChrome(shelf.title))
        .musicDestination($albumShelfNext, onOpenPlayer: onOpenPlayer)
    }

    @ViewBuilder
    private func albumPager(automatic: Bool, screenIsVisible: Bool) -> some View {
        if page?.id == artist.id, let continuation = page?.albumContinuation {
            ArtistAlbumPager(continuationID: continuation.id, automatic: automatic, screenIsVisible: screenIsVisible,
                             failed: failedAlbumContinuation == continuation.id, load: loadNextAlbums)
        }
    }

    private func loadNextAlbums(after id: UUID) async {
        guard !Task.isCancelled, let page, page.id == artist.id, page.albumContinuation?.id == id else { return }
        do {
            let updated = try await AppleMusicCatalog.shared.nextArtistAlbums(after: page)
            guard !Task.isCancelled, self.page?.albumContinuation?.id == id else { return }
            self.page = updated
            failedAlbumContinuation = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, self.page?.albumContinuation?.id == id else { return }
            failedAlbumContinuation = id
        }
    }

    private func albumCard(_ album: AlbumSummary, shelf: AlbumShelf, size: CGFloat,
                           onOpen: @escaping (MusicDestination) -> Void) -> some View {
        MusicZoomButton(key: "\(shelf.rawValue)-\(album.id)") { sourceID in
            let preview = MusicShelfItem(id: album.id, kind: .album, title: album.name, subtitle: album.artistName ?? artist.name,
                                         artwork: album.libraryArtwork, wideArtworkURL: album.artworkURL)
            onOpen(MusicDestination(route: .album(album.id, inLibrary: album.isFromLibrary), artworkSourceID: sourceID, albumPreview: preview))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                albumArtwork(album, size: size)
                Text(album.name).font(.subheadline).lineLimit(1)
                if shelf == .appearsOn, let name = album.artistName {
                    Text(name).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                } else if let year = album.year {
                    Text("\(year)年").font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: size, alignment: .leading)
        }
        .buttonStyle(.plain)
        .albumContextMenu(id: album.id, name: album.name, artist: album.artistName ?? artist.name,
                          artworkURL: album.artworkURL, inLibrary: album.isFromLibrary)
        .accessibilityIdentifier("artist.release.\(shelf.rawValue).\(album.id)")
    }

    private var footer: some View {
        Button {
            if let musicURL { openURL(musicURL) }
        } label: {
            // Apple Music の新しいロゴ（りんごと「music」）
            HStack(spacing: 6) {
                AppleMusicWordmark(size: 15)
                Image(systemName: "arrow.up.right").font(.caption.weight(.bold))
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.6))
        .accessibilityLabel(MusicLinks.openLabel(artist.id))
        .padding(.horizontal, 20)
    }

    /// 最新の作品をライブラリに追加する
    private func addToLibrary(_ album: AlbumSummary) {
        addingAlbum = album.id
        Task {
            defer { addingAlbum = nil }
            do {
                try await AppleMusicCatalog.shared.addAlbumToLibrary(id: album.id)
                withAnimation { _ = addedAlbums.insert(album.id) }
            } catch {
                TopBanner.shared.report(error)
            }
        }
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

    /// 追加の並びは基本のページと独立して読む。空の段は表示しない。
    private func loadExtras() async {
        let id = artist.id
        guard !Task.isCancelled, MusicLinks.isCatalogID(id) else { return }
        extrasError = nil
        let catalog = AppleMusicCatalog.shared
        if let cached = catalog.cachedArtistExtras(id: id) {
            loadedExtras = (id, cached)
            return
        }
        let token = UUID()
        extrasLoad = (id, token)
        defer { if extrasLoad?.token == token { extrasLoad = nil } }
        do {
            let loaded = try await catalog.artistExtras(id: id)
            guard !Task.isCancelled, extrasLoad?.token == token else { return }
            loadedExtras = (id, loaded)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, extrasLoad?.token == token else { return }
            extrasError = "追加の作品を読み込めませんでした。"
        }
    }

    private func load() async {
        loadError = nil
        do {
            let first = try await model.artistPage(id: artist.id)
            guard !Task.isCancelled else { return }
            if let page, page.id == first.id, page.albumRevision > first.albumRevision { return }
            page = first
        } catch {
            if !Task.isCancelled, page == nil { loadError = PlayerSheet.message(for: error) }
        }
    }

    /// 曲の並びの index 番目から再生する。ふだんはシャッフルを切って、並び（トップソングなら順位）のとおりに流す
    private func play(_ tracks: [TrackInfo], from index: Int, shuffle: Bool = false) {
        guard playingID == nil, tracks.indices.contains(index) else { return }
        playingID = tracks[index].id
        Task {
            defer { playingID = nil }
            do {
                try await model.play(tracks: tracks, from: index, shuffle: shuffle,
                                     inLibrary: !MusicLinks.isCatalogID(artist.id))
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }
}

private struct ArtistAlbumPager: View {
    let continuationID: UUID
    let automatic: Bool
    let screenIsVisible: Bool
    let failed: Bool
    let load: @MainActor (UUID) async -> Void

    @State private var isInViewport = false
    @State private var manualRequest: UUID?
    @State private var loadingRequest: UUID?

    private var request: UUID? {
        guard screenIsVisible else { return nil }
        if let manualRequest { return manualRequest }
        return automatic && isInViewport && !failed ? continuationID : nil
    }

    var body: some View {
        Group {
            if loadingRequest != nil {
                ProgressView().accessibilityLabel("作品を読み込み中")
            } else {
                Button(failed ? "もう一度読み込む" : "作品をさらに表示") { manualRequest = UUID() }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(failed ? "artist.discography.retry" : "artist.discography.more")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .foregroundStyle(.white)
        .onGeometryChange(for: Bool.self) { [automatic] proxy in
            guard automatic, let bounds = proxy.bounds(of: .scrollView) else { return false }
            return proxy.frame(in: .scrollView).intersects(CGRect(origin: .zero, size: bounds.size))
        } action: { isInViewport = $0 }
        .task(id: request, priority: .utility) {
            guard let request, !Task.isCancelled else { return }
            loadingRequest = request
            defer {
                if loadingRequest == request { loadingRequest = nil }
                if manualRequest == request { manualRequest = nil }
            }
            await load(continuationID)
        }
    }
}

private struct ArtistListPageChrome: ViewModifier {
    let title: String
    let nowPlaying: NowPlaying?
    let showsBar: Bool
    let onOpenPlayer: () -> Void

    func body(content: Content) -> some View {
        content
            .appBottomBarSafeArea()
            .foregroundStyle(.white)
            .background(Color.black.ignoresSafeArea())
            .environment(\.colorScheme, .dark)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if showsBar {
                    NowPlayingBar(nowPlaying: nowPlaying, compactness: 0, onTap: onOpenPlayer)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
    }
}

/// 上の端の、中身がバーの下に入るところのぼかし（iOS 26 から）を出さない
private struct HidesTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

/// 「i」で出す、アーティストの紹介（ジャンルと紹介文。ミュージックアプリと同じく、左上に閉じるボタン・真ん中に名前）
private struct ArtistInfoSheet: View {
    let page: ArtistPageContent
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(page.name)
                    .font(.headline)
                    .lineLimit(1)
                    .padding(.horizontal, 64)
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("閉じる")
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            .padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !page.genres.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("ジャンル").font(.subheadline).foregroundStyle(.white.opacity(0.6))
                            Text(page.genres.joined(separator: "、")).font(.body.weight(.semibold))
                        }
                    }
                    if let notes = page.notes {
                        Text(notes)
                            .font(.body.weight(.semibold))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .foregroundStyle(.white)
        .presentationBackground(Color(white: 0.11))
        .environment(\.colorScheme, .dark)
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
    let artwork: MusicKit.Artwork?
    let video: URL?
    let allowsMotion: Bool
    let scroll: ScrollTracker
    let width: CGFloat
    let height: CGFloat
    let background: Color

    var body: some View {
        let pull = max(0, scroll.offset)
        let scrolled = max(0, -scroll.offset)
        // 写真の半分ほど送ったところで、いちばんぼける
        let progress = min(1, scrolled / max(height * 0.55, 1))
        // 写真は画面の幅いっぱいの正方形に描く（ミュージックアプリと同じ）。写真の場所（縦長）いっぱいに広げると、
        // 正方形の写真の左右が切れて、端の人の顔が見切れる。写真の下は背景の色へ溶かし、その上に名前とボタンを置く
        let photoHeight = min(width, height)
        HeroPhoto(url: url, artwork: artwork, width: width, video: video, isVisible: allowsMotion && scrolled < height)
            // 下へ引いた分だけ高くし、上を起点に広げる（写真の上端は画面の上に付いたまま）
            .frame(width: width, height: photoHeight + pull)
            .clipped()
            .blur(radius: 26 * progress, opaque: true)
            .overlay(Color.black.opacity(0.22 * progress))
            .overlay {
                // 写真の下の方を背景の色へ溶かす（名前とボタンが読めるように）
                LinearGradient(stops: [.init(color: .clear, location: 0.55),
                                       .init(color: background.opacity(0.75), location: 0.82),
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
    let artwork: MusicKit.Artwork?
    let width: CGFloat
    var video: URL?
    var isVisible = true
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.isLowPowerMode) private var lowPower
    @Environment(\.scenePhase) private var phase
    @Environment(\.isAppPageActive) private var isTabActive
    @Environment(\.isExpandedPlayerPresented) private var isPlayerPresented

    var body: some View {
        ZStack {
            if let artwork {
                ArtworkImage(artwork, width: width)
            } else {
                SizedArtworkImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else {
                        Color.white.opacity(0.08)
                            .overlay(Image(systemName: "music.microphone").font(.largeTitle).foregroundStyle(.white.opacity(0.4)))
                    }
                }
            }
            if let video, isVisible, isTabActive, !isPlayerPresented, !reduceMotion, !lowPower, phase == .active {
                // 映像の最初の絵が出るまでは写真のまま。出たら写真から映像へ溶かす
                MotionArtworkVideo(url: video, isPlaying: true, onReady: { _ in }, fadeDuration: 0.6)
                    .id(video)
            }
        }
    }
}
