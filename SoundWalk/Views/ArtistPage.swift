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
/// - 上は画面の幅いっぱいの大きな写真（短い映像があれば流し、なければ静止画を表示する）、
///   下は背景の色へ溶かす。その上に、真ん中に名前と、「i」（紹介）・大きな白い再生・シャッフルの丸いボタン
///   （公式の「☆」（お気に入り）は、アーティストをお気に入りにする公開の方法がないのでシャッフルにしている）
/// - 最新の作品のカード（ジャケット・発売日・名前と「E」・曲数・ライブラリに追加）
/// - 「トップソング」（ジャケット・曲名と「E」・作品と年・「…」）、アルバム・シングルとEP・コンピレーションの横に送れる並び
/// 背景は写真の背景の色（Apple Music が決めた色）から作り、文字は白。人気の曲・作品は、読めたものだけ出す。画面の下には再生中のバー
struct ArtistPage: View {
    let artist: ArtistRef
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.openURL) private var openURL
    @State private var page: ArtistPageContent?
    @State private var extras = ArtistExtras()
    @State private var extrasError: String?
    @State private var extrasLoading = false
    /// 写真の代わりに流す短い映像（Apple Music のアーティストで、映像があるときだけ）
    @State private var motionVideo: URL?
    @State private var artistLogo: AppleMusicPayload.ArtistLogo?
    @State private var loadError: String?
    @State private var canControl = true
    @State private var playingID: String?
    @State private var tint: Color?
    /// 再生中の印の色（流れている曲のジャケットの色。Dynamic Island と同じ）
    @State private var accent: Color?
    @Remembered("topSongs") private var showsAllTopTracks = false
    @Remembered("similar") private var showsAllSimilar = false
    @State private var showsInfo = false
    /// ライブラリに追加した作品（最新の作品のカードの「＋」）
    @State private var addedAlbums: Set<String> = []
    @State private var addingAlbum: String?
    /// このページから移る先（作品・別のアーティスト）
    @Remembered("next") private var next: MusicRoute? = nil
    /// ジャケットから移るときの、広がり始めるジャケットの印（iOS 18 から。ジャケット以外から移るときは nil）
    @State private var zoom = MusicZoomSource()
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
        .musicDestination($next, source: zoom, onOpenPlayer: onOpenPlayer)
        // トップソングの見出しの「›」で、全部を別のページに出す
        .scopedDestination(isPresented: $showsAllTopTracks, "topSongs") { topSongsPage(page?.topTracks ?? []) }
        // 同じタイプのアーティストの見出しの「›」も、別のページに一覧を出す
        .scopedDestination(isPresented: $showsAllSimilar, "similar") { similarArtistsPage }
        .task(id: artist.id) { await load() }
        .task(id: artist.id) { await loadExtras() }
        .task(id: artist.id) {
            motionVideo = nil
            artistLogo = nil
            let artwork = await model.artistHeroArtwork(id: artist.id)
            guard !Task.isCancelled else { return }
            motionVideo = artwork?.videoURL
            artistLogo = artwork?.logo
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
                HeroBackdrop(url: page.imageURL, video: motionVideo, scroll: scroll, width: width, height: heroHeight,
                             background: background)
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        heroOverlay(page, width: width, height: heroHeight)
                        if let latest = page.albums?.first { latestRelease(latest) }
                        if let top = page.topTracks, !top.isEmpty { topSongs(top) }
                        let albums = page.albums ?? []
                        shelf("アルバム", albums.filter { album in
                            album.kind == .album && !extras.live.contains { $0.id == album.id }
                                && !extras.compilations.contains { $0.id == album.id }
                        })
                        shelf("シングルとEP", albums.filter { $0.kind == .single })
                        ArtistExtraShelves(extras: extras, part: .videos) { open($0, zoomingFrom: nil) }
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
                        shelf("ライブアルバム", extras.live)
                        // 編集盤と通常の分類に入らない注目作品を、同じ段にまとめる
                        shelf("ベストアルバム、その他", otherAlbums(albums))
                        shelf("参加作品", extras.appearsOn, showsArtist: true)
                        ArtistExtraShelves(extras: extras, part: .discovery, onOpen: { open($0, zoomingFrom: nil) },
                                           onShowAllArtists: { showsAllSimilar = true })
                        if extrasLoading { ProgressView().frame(maxWidth: .infinity) }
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
    private func heroOverlay(_ page: ArtistPageContent, width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            if let logo = artistLogo {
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
    private func open(_ route: MusicRoute, zoomingFrom source: String?) {
        zoom.tap(source)
        next = route
    }

    /// 最新の作品のカード（ミュージックアプリの「最新リリース」。右にライブラリに追加の丸いボタン）
    private func latestRelease(_ album: AlbumSummary) -> some View {
        let added = addedAlbums.contains(album.id)
        let card = RoundedRectangle(cornerRadius: 26, style: .continuous)
        return HStack(spacing: 14) {
            Button { open(.album(album.id), zoomingFrom: "latest-\(album.id)") } label: {
                HStack(spacing: 14) {
                    Artwork(url: album.artworkURL, size: 96, cornerRadius: 8)
                        .musicZoomSource("latest-\(album.id)", cornerRadius: 8)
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
            .albumContextMenu(id: album.id, name: album.name, artist: artist.name, artworkURL: album.artworkURL)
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
            .disabled(added || addingAlbum != nil)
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
                topSongRow(song, index: index, tracks: tracks, isLast: index == shown.count - 1)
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
                    topSongRow(song, index: index, tracks: tracks, isLast: index == songs.count - 1, zoomable: false)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .modifier(listPageChrome("トップソング"))
    }

    /// 同じタイプのアーティストの一覧のページ（見出しの「›」から。丸い写真・名前・「›」の行）
    private var similarArtistsPage: some View {
        let artists = extras.similar
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                    Button { open(.artist(ArtistRef(id: artist.id.rawValue, name: artist.name)), zoomingFrom: nil) } label: {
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

    /// - Parameters:
    ///   - horizontalInset: 押したときに光る所を、左右どこまで広げるか（ページの余白の分）
    ///   - zoomable: ジャケットからアルバムのページが広がるか（一覧のページでは、元のページのジャケットと重ならないよう使わない）
    private func topSongRow(_ song: TopTrack, index: Int, tracks: [TrackInfo], isLast: Bool,
                            horizontalInset: CGFloat = 20, zoomable: Bool = true) -> some View {
        let track = song.track
        let isCurrent = nowPlaying?.isSameSong(id: track.id, title: track.title, artist: track.artist) == true
        let subtitle = [track.album, song.year.map { "\($0)年" }].compactMap { $0 }.joined(separator: "·")
        return VStack(spacing: 0) {
            // 行は押している間だけ薄く光る（`TrackRowButtonStyle`。左右はページの余白の所まで）。「…」は行の上に重ねる
            ZStack(alignment: .trailing) {
                Button { if canControl { play(tracks, from: index) } } label: {
                    HStack(spacing: 12) {
                        Artwork(url: track.artworkURL, size: 44)
                            .musicZoomSource(zoomable ? "song-\(track.id)" : nil, cornerRadius: 4)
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
                        // 「…」の分を空ける
                        Color.clear.frame(width: 36, height: 1)
                    }
                    .foregroundStyle(.white)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TrackRowButtonStyle(leading: horizontalInset, trailing: horizontalInset))
                // 長押しで、曲の操作のリスト（次に再生・あとに再生など）
                .songContextMenu(id: track.id, share: .song(track))
                .accessibilityHint("トップソングをこの曲から再生")
                Menu {
                    Button { play(tracks, from: index) } label: { Label("再生", systemImage: "play") }
                        .disabled(!canControl)
                    Button { open(.albumOfTrack(track.id), zoomingFrom: zoomable ? "song-\(track.id)" : nil) } label: {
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
        let compilations = extras.compilations + albums.filter { $0.kind == .compilation }
        let remaining = extras.featured.filter { featured in
            !albums.contains { $0.id == featured.id } && !extras.live.contains { $0.id == featured.id }
        }
        var seen = Set<String>()
        return (compilations + remaining).filter { seen.insert($0.id).inserted }
    }

    /// 作品の横に送れる並び
    @ViewBuilder
    private func shelf(_ title: String, _ albums: [AlbumSummary], showsArtist: Bool = false) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title3.bold()).padding(.horizontal, 20)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            Button { open(.album(album.id), zoomingFrom: "\(title)-\(album.id)") } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Artwork(url: album.artworkURL, size: 150, cornerRadius: 8)
                                        .musicZoomSource("\(title)-\(album.id)", cornerRadius: 8)
                                    Text(album.name)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    if showsArtist, let name = album.artistName {
                                        Text(name).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                    } else if let year = album.year {
                                        Text("\(year)年").font(.footnote).foregroundStyle(.white.opacity(0.6))
                                    }
                                }
                                .frame(width: 150, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .albumContextMenu(id: album.id, name: album.name, artist: artist.name, artworkURL: album.artworkURL)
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
        extrasLoading = true
        extrasError = nil
        defer { extrasLoading = false }
        do {
            let loaded = try await ArtistExtras.load(id: artist.id)
            try Task.checkCancellation()
            extras = loaded
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            extrasError = "追加の作品を読み込めませんでした。"
        }
    }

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

    /// 曲の並びの index 番目から再生する。ふだんはシャッフルを切って、並び（トップソングなら順位）のとおりに流す
    private func play(_ tracks: [TrackInfo], from index: Int, shuffle: Bool = false) {
        guard playingID == nil, tracks.indices.contains(index) else { return }
        playingID = tracks[index].id
        Task {
            defer { playingID = nil }
            do {
                try await model.play(tracks: tracks, from: index, shuffle: shuffle)
            } catch {
                TopBanner.shared.report(error)
            }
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
        // 写真は画面の幅いっぱいの正方形に描く（ミュージックアプリと同じ）。写真の場所（縦長）いっぱいに広げると、
        // 正方形の写真の左右が切れて、端の人の顔が見切れる。写真の下は背景の色へ溶かし、その上に名前とボタンを置く
        let photoHeight = min(width, height)
        HeroPhoto(url: url, video: video, isVisible: scrolled < height)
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
    var video: URL?
    var isVisible = true
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            SizedArtworkImage(url: url) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else {
                    Color.white.opacity(0.08)
                        .overlay(Image(systemName: "music.microphone").font(.largeTitle).foregroundStyle(.white.opacity(0.4)))
                }
            }
            if let video, isVisible, !reduceMotion, phase == .active {
                // 映像の最初の絵が出るまでは写真のまま。出たら写真から映像へ溶かす
                MotionArtworkVideo(url: video, isPlaying: true, onReady: { _ in }, fadeDuration: 0.6)
                    .id(video)
            }
        }
    }
}
