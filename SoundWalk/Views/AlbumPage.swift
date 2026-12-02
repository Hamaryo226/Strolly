import CoreImage
import SoundWalkCore
import SwiftUI
import UIKit

/// プレイヤーの曲名をタップしたときに移る、その曲のアルバム（シングル）のページ。プレイヤーを閉じて、地図の画面から
/// 別のページへ移る（戻ると地図）。見た目はミュージックアプリのアルバムの画面に合わせる:
/// ジャケットの色を暗くした背景・大きなジャケット・アルバム名とアーティスト・種類と年・シャッフルと「再生」・曲の一覧。
/// 右上に共有と「…」。曲をタップすると、アルバムのその曲から再生する。今流れている曲は番号の左に印を付ける。
/// 画面の下には地図と同じ再生中のバーを出し、タップするとプレイヤーを開く
struct AlbumPage: View {
    enum Source: Hashable {
        /// 曲の入っているアルバム（曲の ID）
        case track(String, inLibrary: Bool = false)
        /// アルバムの ID
        case album(String, inLibrary: Bool = false)
    }

    /// どのアルバムを出すか
    let source: Source
    private let openingPreview: MusicShelfItem?
    /// 再生中のバーをタップしたとき（プレイヤーを開く）
    var onOpenPlayer: () -> Void = {}

    init(source: Source, openingPreview: MusicShelfItem? = nil, onOpenPlayer: @escaping () -> Void = {}) {
        self.source = source
        self.openingPreview = openingPreview
        self.onOpenPlayer = onOpenPlayer
        _album = State(initialValue: Self.cachedAlbum(for: source))
    }

    private static func cachedAlbum(for source: Source) -> MusicAlbum? {
        let catalog = AppleMusicCatalog.shared
        switch source {
        case .track(let id, let inLibrary): return catalog.cachedAlbum(forTrack: id, inLibrary: inLibrary)
        case .album(let id, let inLibrary): return catalog.cachedAlbum(id: id, inLibrary: inLibrary)
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.openURL) private var openURL
    @State private var canControl = true
    @State private var album: MusicAlbum?
    @State private var loadError: String?
    @State private var playingID: String?
    /// ジャケットの色（背景に使う）
    @State private var tint: Color?
    /// 再生中の印の色（ジャケットの色を明るくしたもの）
    @State private var accent: Color?
    /// ジャケットの下まで送ったら、上のバーにアルバム名を出す（ミュージックアプリと同じ）
    @State private var showsTitle = false
    /// このページから移る先（アーティスト）
    @Remembered("next") private var next: MusicDestination? = nil
    /// 曲の「…」のメニューの操作
    @State private var trackActions = TrackActions()
    @State private var albumIsVisible = false
    /// 紹介文を全部出すシート（「さらに表示」）
    @State private var showsNotes = false
    /// 紹介文の、2行で切った高さと全部の高さ（切れているときだけ「さらに表示」を出す）
    @State private var notesShownHeight: CGFloat = 0
    @State private var notesFullHeight: CGFloat = 0
    /// 「＋」でライブラリに追加した
    @State private var addedToLibrary = false
    @State private var isAddingToLibrary = false
    /// 下の段（その他の作品・おすすめコンテンツ・他のおすすめ）
    @State private var shelves: AlbumShelves?

    private var shelvesAlbumID: String? {
        guard let album, !album.isFromLibrary, MusicLinks.isCatalogID(album.id) else { return nil }
        return album.id
    }

    /// ミュージックのアルバムのページで選んでおく曲（曲から開いたときはその曲）
    private var highlightTrackID: String? {
        if case .track(let id, _) = source { return id }
        return album?.tracks.first?.id
    }

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }
    private var background: Color { tint ?? Color(white: 0.12) }
    /// 薄い文字（種類と年・紹介文・下の表記）。背景の色味を残した明るい色（ミュージックアプリと同じ）
    private var secondaryText: Color { tint.map { AlbumTint.secondaryText(for: $0) } ?? .white.opacity(0.6) }
    /// もっと薄い文字（曲の番号・「…」）
    private var tertiaryText: Color { tint.map { AlbumTint.secondaryText(for: $0, brightness: 0.74) } ?? .white.opacity(0.5) }

    var body: some View {
        Group {
            if let album {
                content(album)
            } else if let loadError {
                ContentUnavailableView {
                    Label("アルバムを読み込めません", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("もう一度") { Task { await load() } }
                }
            } else if let openingPreview {
                previewHeader(openingPreview)
            } else {
                ProgressView("読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // ミュージックアプリと同じく、下へ行くほどわずかに暗い
        .background(LinearGradient(colors: [background, AlbumTint.darker(background, by: 0.9)],
                                   startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .animation(.easeInOut(duration: 0.4), value: tint)
        // 暗い背景に白い文字（ミュージックアプリと同じ）
        .environment(\.colorScheme, .dark)
        // 上のバー（記号・状態バー）だけを暗い見た目にする。アプリ全体を暗くする preferredColorScheme は使わない
        // （開くたびにアプリ全体の見た目が切り替わり、後ろのページが組み直されて下へずれる。戻ったあとも暗いまま残る）
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle(showsTitle ? (album?.name ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let album, !album.isFromLibrary, let url = MusicLinks.albumURL(albumID: album.id, trackID: highlightTrackID) {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // ジャケット・アルバム名・アーティストの共有の画像を確かめる画面を出し、画像とリンクを一緒に送る
                    Button {
                        MusicShareView.present(MusicShareItem(kind: .album, title: album.name, subtitle: album.artist,
                                                              detail: [Self.kindLabel(album.kind), album.year.map { "\($0)年" }]
                                                                  .compactMap { $0 }.joined(separator: " · "),
                                                              artworkURL: album.artworkURL, url: url))
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                        .tint(.white)
                        .accessibilityLabel("共有")
                    Menu {
                        Button { openURL(url) } label: { Label(MusicLinks.openLabel(album.id), systemImage: "arrow.up.right") }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .tint(.white)
                    .accessibilityLabel("その他")
                }
            }
        }
        // 地図と同じ再生中のバー。タップするとプレイヤーを開く
        .safeAreaInset(edge: .bottom) {
            if model.coordinator.isRecording && showsNowPlayingBar {
                NowPlayingBar(nowPlaying: nowPlaying, compactness: 0, onTap: onOpenPlayer)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .musicDestination($next, onOpenPlayer: onOpenPlayer)
        // 同じページのまま別の曲のアルバムへ移ったときも読み直す
        .task(id: source) {
            let cached = Self.cachedAlbum(for: source)
            if album?.id != cached?.id { tint = nil }
            album = cached
            if cached == nil { await load() }
        }
        .task(id: album?.artworkURL) {
            guard let album, let url = album.artworkURL else { return }
            // 背景は、Apple Music が作品ごとに決めている色から（ミュージックアプリと同じ色になる）。なければジャケットの平均の色
            if let rgb = album.artworkBackground { tint = AlbumTint.pageBackground(red: rgb[0], green: rgb[1], blue: rgb[2]) }
            let colors = await AlbumTint.colors(for: url)
            if album.artworkBackground == nil { tint = colors?.background }
            accent = colors?.accent
        }
        .task { canControl = await model.canControlPlayback() }
        // 曲の「…」のメニューに出す、お気に入りとライブラリのプレイリストを読んでおく
        .onNavigationVisibilityChange { albumIsVisible = $0 }
        .refreshesVisibleTrackActions(trackActions, isVisible: albumIsVisible && album != nil) {
            album?.tracks.map(\.id) ?? []
        }
        .task(id: shelvesAlbumID) {
            shelves = nil
            guard let id = shelvesAlbumID else { return }
            let publish: (AlbumShelves) -> Void = { result in
                if !Task.isCancelled, shelvesAlbumID == id, shelves != result { shelves = result }
            }
            let loaded = await AppleMusicCatalog.shared.albumShelves(id: id, onRelatedAvailable: publish)
            publish(loaded)
        }
        .sheet(isPresented: $showsNotes) {
            if let album, let notes = album.notes { AlbumNotesSheet(title: album.name, notes: notes) }
        }
        .trackActionsPresentation(trackActions)
    }

    // MARK: - 中身

    private func previewHeader(_ item: MusicShelfItem) -> some View {
        VStack(spacing: 2) {
            MusicArtwork(artwork: item.artwork, size: 266, artworkURL: item.wideArtworkURL, cornerRadius: 8)
                .padding(.bottom, 18)
            Text(item.albumTitle ?? item.title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("album.openingTitle")
            if let artist = item.subtitle { Text(artist).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
    }

    private func content(_ album: MusicAlbum) -> some View {
        let groups = discs(album)
        return List {
            // 上の部分（ジャケット・名前・ボタン）も一覧の行なので、行の背景を消して背景の色を通す（最後に付ける）
            Section {
                header(album)
                    // ジャケットが上へ隠れたら、上のバーにアルバム名を出す
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 260 } action: { hidden in
                        withAnimation(.easeInOut(duration: 0.2)) { showsTitle = hidden }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.disc) { group in
                Section {
                    ForEach(group.tracks) { track in
                        row(track, in: album)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(secondaryText.opacity(0.3))
                    }
                } header: {
                    if groups.count > 1 {
                        Text("ディスク \(group.disc)")
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .textCase(nil)
                            .padding(.top, 8)
                    }
                }
            }
            footer(album)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            // その他の作品・おすすめコンテンツ・他のおすすめ。ミュージックアプリと同じく、少し暗い帯に載せる
            if let shelves, !(shelves.moreByArtist.isEmpty && shelves.appearsOn.isEmpty && shelves.related.isEmpty) {
                shelfSection(album, shelves)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(AlbumTint.darker(background, by: 0.78))
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("album.contents")
        .scrollContentBackground(.hidden)
    }

    /// ミュージックアプリのアルバムの画面と同じ並び: ジャケット・アルバム名・アーティスト・ジャンルと年と音の形式・
    /// シャッフルと「再生」と「＋」・紹介文（2行。「さらに表示」で全部）・区切りの線
    private func header(_ album: MusicAlbum) -> some View {
        VStack(spacing: 0) {
            // 大きい表示なので角丸は8pt（ガイドライン）。画面の幅の3分の2ほど
            Group {
                if let artwork = album.libraryArtwork {
                    MusicArtwork(artwork: artwork, size: 266)
                } else {
                    Artwork(url: album.artworkURL, size: 266, cornerRadius: 8)
                }
            }
                .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                // 長押しで、アルバムの操作のリスト（次に再生でアルバムの全部の曲を入れる）
                .albumContextMenu(id: album.id, name: album.name, artist: album.artist,
                                  artworkURL: album.artworkURL, inLibrary: album.isFromLibrary)
                .padding(.top, 8)
                .padding(.bottom, 20)
            Text(album.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .contextMenu { Text(album.name) }

            // タップすると、アーティストのページへ移る（共演なら誰のページか選ぶ）
            artistName(album)
                .padding(.top, 2)
            metaLine(album)
                .padding(.top, 8)
            HStack(spacing: 14) {
                // シャッフル（丸いボタン）
                Button { shuffle(album) } label: {
                    Image(systemName: "shuffle")
                        .font(.body.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("シャッフル再生")
                .accessibilityIdentifier("album.shuffle")
                // 再生（白い横長のボタン。文字は黒）
                Button {
                    if let first = album.tracks.first { play(first, in: album, shuffle: false) }
                } label: {
                    Label("再生", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(width: 160, height: 48)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("album.play")
                // ライブラリに追加（丸いボタン）
                if MusicLinks.isCatalogID(album.id) {
                    Button { addToLibrary(album) } label: {
                        Group {
                            if isAddingToLibrary {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: addedToLibrary ? "checkmark" : "plus")
                                    .font(.body.weight(.semibold))
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .frame(width: 48, height: 48)
                        .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(addedToLibrary || isAddingToLibrary)
                    .accessibilityLabel(addedToLibrary ? "ライブラリに追加済み" : "ライブラリに追加")
                }
            }
            // 曲をタップして鳴らし始めている間も、上のボタンは薄くしない（その曲の行にだけ読み込み中を出す）。
            // 続けて押されても、鳴らし始めている間は play が受け付けない
            .disabled(!canControl || album.tracks.isEmpty)
            .opacity(canControl ? 1 : 0.4)
            .padding(.top, 18)
            if let notes = album.notes {
                notesView(notes)
                    .padding(.top, 20)
            }
            Rectangle()
                .fill(secondaryText.opacity(0.3))
                .frame(height: 0.5)
                .padding(.top, album.notes == nil ? 20 : 14)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    /// 「R&B／ソウル · 2023年 · ∿ ロスレス」（シングルなどは種類も前に付ける）。
    /// 発売前のアルバムは「近日リリースアルバム · ∿ ロスレス」（ミュージックアプリと同じ）
    private func metaLine(_ album: MusicAlbum) -> some View {
        let parts = album.isUpcoming ? ["近日リリース\(Self.kindLabel(album.kind))"]
            : [album.kind == .album ? nil : Self.kindLabel(album.kind), album.genre, album.year.map { "\($0)年" }].compactMap { $0 }
        return HStack(spacing: 4) {
            Text(parts.joined(separator: " · "))
            ForEach(album.audioBadges, id: \.self) { badge in
                Text("·")
                AudioBadgeInline(badge: badge)
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(secondaryText)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// 紹介文の初めの2行。切れているときは、2行目の終わりに「さらに表示」（押すと全部をシートで出す）
    private func notesView(_ notes: String) -> some View {
        let truncated = notesFullHeight > notesShownHeight + 1
        return Button { showsNotes = true } label: {
            Text(notes)
                .font(.subheadline)
                .foregroundStyle(secondaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { notesShownHeight = $0 }
                // 同じ幅で全部を描いたときの高さ（見えない）
                .background(alignment: .top) {
                    Text(notes)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { notesFullHeight = $0 }
                }
                .overlay(alignment: .bottomTrailing) {
                    if truncated {
                        Text("さらに表示")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.leading, 28)
                            .background(LinearGradient(stops: [.init(color: background.opacity(0), location: 0),
                                                               .init(color: background, location: 0.5)],
                                                       startPoint: .leading, endPoint: .trailing))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!truncated)
        .accessibilityLabel(notes)
        .accessibilityHint(truncated ? "紹介文を全部表示" : "")
    }

    /// 曲の「…」と長押しのリストの中身（ミュージックアプリと同じ中身。その下に、この曲から再生・アーティストを見る・ミュージックで開く）
    @ViewBuilder
    private func trackMenuItems(_ track: MusicAlbum.Track, in album: MusicAlbum) -> some View {
        TrackMenuItems(trackID: track.id, shareURL: MusicLinks.albumURL(albumID: album.id, trackID: track.id),
                       actions: trackActions,
                       share: MusicShareItem(kind: .song, title: track.title, subtitle: track.artist, detail: album.name,
                                             artworkURL: album.artworkURL,
                                             url: MusicLinks.albumURL(albumID: album.id, trackID: track.id),
                                             trackID: track.id)) {
            Button { play(track, in: album) } label: { Label("この曲から再生", systemImage: "play") }
                .disabled(!canControl)
            ForEach(track.artists) { artist in
                Button { next = MusicDestination(route: .artist(artist)) } label: {
                    Label(track.artists.count > 1 ? "\(artist.name)を見る" : "アーティストを見る",
                          systemImage: "music.microphone")
                }
            }
            if let url = MusicLinks.albumURL(albumID: album.id, trackID: track.id) {
                Button { openURL(url) } label: { Label(MusicLinks.openLabel(album.id), systemImage: "arrow.up.right") }
            }
        }
    }

    private func row(_ track: MusicAlbum.Track, in album: MusicAlbum) -> some View {
        let isCurrent = nowPlaying?.isSameSong(id: track.id, title: track.title, artist: track.artist) == true
        // ミュージックアプリと同じ並び: 番号（今流れている曲は番号の代わりに弾む棒）・曲名・「…」。
        // 区切りの線は曲名の左から。行は押している間だけ薄く光る（`TrackRowButtonStyle`）。「…」は行の上に重ねる
        // まだ出ていない曲（発売前のアルバム）は、番号と曲名を薄く出し、押しても鳴らさない
        return ZStack(alignment: .trailing) {
            Button { if canControl { play(track, in: album) } } label: {
                HStack(spacing: 0) {
                    Group {
                        if playingID == track.id {
                            ProgressView().controlSize(.mini)
                        } else if isCurrent {
                            // Dynamic Island の再生中の表示と同じ、弾む棒
                            NowPlayingIndicator(isPlaying: nowPlaying?.isPlaying == true, color: accent ?? .white, height: 13)
                        } else {
                            Text("\(track.number)")
                                .font(.body.monospacedDigit())
                                .foregroundStyle(tertiaryText)
                        }
                    }
                    .frame(width: 24, alignment: .center)
                    // お気に入りの曲は、番号の左に星（ミュージックアプリと同じ）
                    .overlay(alignment: .leading) {
                        if trackActions.isFavorite(track.id) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(tertiaryText)
                                .offset(x: -12)
                                .accessibilityLabel("お気に入り")
                                .accessibilityIdentifier("album.favorite.\(track.id)")
                        }
                    }
                    .padding(.trailing, 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.isPlayable || !track.title.isEmpty ? track.title : "Track \(track.number)")
                            .font(.body)
                            .foregroundStyle(track.isPlayable ? Color.white : tertiaryText)
                            .lineLimit(1)
                        // アルバムのアーティストと違う曲（客演など）だけ、曲のアーティストを出す
                        if track.isPlayable, track.artist != album.artist {
                            NowPlayingText.subtitle(track.artist, isCurrent: isCurrent,
                                                    isPlaying: nowPlaying?.isPlaying == true, color: accent ?? .white)
                                .font(.footnote).foregroundStyle(secondaryText).lineLimit(1)
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    // 「…」の分を空ける
                    Spacer(minLength: 48)
                }
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(TrackRowButtonStyle(leading: 14, trailing: 10))
            .accessibilityIdentifier("album.track.\(track.id)")
            .disabled(!track.isPlayable)
            // 長押しでも、「…」と同じリスト
            .contextMenu { trackMenuItems(track, in: album) }
            .accessibilityHint(track.isPlayable ? "アルバムのこの曲から再生" : "まだ発売されていない曲")
            Menu {
                // ミュージックアプリと同じ中身（追加・お気に入り・共有・プレイリストに追加・次に再生など）。
                // その下に、この曲から再生・アーティストを見る・ミュージックで開く
                trackMenuItems(track, in: album)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            // 曲の「…」は薄い文字の色（ミュージックアプリと同じ）
            .tint(secondaryText)
            .foregroundStyle(secondaryText)
            .accessibilityLabel("その他")
        }
        .foregroundStyle(.white)
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 10))
        .trackActionsRow(trackActions, trackID: track.id)
    }

    /// 曲の一覧の下: Apple Digital Master・発売日・曲数と長さ・権利の表記（ミュージックアプリと同じ）と、ミュージックで開くリンク
    private func footer(_ album: MusicAlbum) -> some View {
        let minutes = album.tracks.reduce(0) { $0 + $1.durationMs } / 60_000
        return VStack(alignment: .leading, spacing: 4) {
            if album.isAppleDigitalMaster {
                HStack(spacing: 6) {
                    DigitalMasterGlyph()
                        .stroke(style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
                        .frame(width: 15, height: 13)
                    Text("Apple Digital Master")
                }
                .padding(.bottom, 14)
            }
            if let date = Self.releaseLabel(album.releaseDate) { Text(date) }
            Text("\(album.tracks.count)曲、\(minutes)分")
            if let copyright = album.copyright { Text(copyright) }
            if !canControl {
                Text("曲を再生するには、ミュージックへのアクセスを許可してください（Apple Music に登録している必要があります）。")
                    .padding(.top, 8)
            }
            // 提供元の表示と、ミュージックのアルバムのページへのリンク
            if let url = MusicLinks.albumURL(albumID: album.id, trackID: highlightTrackID) {
                Button { openURL(url) } label: {
                    // Apple Music の新しいロゴ（りんごと「music」。アーティストのページの下と同じ）
                    HStack(spacing: 6) {
                        AppleMusicWordmark(size: 15)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.bold))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MusicLinks.openLabel(album.id))
                .padding(.top, 14)
            }
        }
        .font(.subheadline)
        .foregroundStyle(secondaryText)
        .padding(.vertical, 16)
    }

    /// 下の段: 「〇〇のその他の作品 ＞」「おすすめコンテンツ」「他のおすすめ」の横に送れる並び
    private func shelfSection(_ album: MusicAlbum, _ shelves: AlbumShelves) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            if !shelves.moreByArtist.isEmpty {
                shelf("\(album.artist)のその他の作品", items: shelves.moreByArtist) {
                    if let artist = album.artists.first { next = MusicDestination(route: .artist(artist)) }
                }
            }
            if !shelves.appearsOn.isEmpty {
                shelf("おすすめコンテンツ", items: shelves.appearsOn)
            }
            if !shelves.related.isEmpty {
                shelf("他のおすすめ", items: shelves.related)
            }
        }
        .padding(.vertical, 28)
    }

    private func shelf(_ title: String, items: [MusicShelfItem], onSeeAll: (() -> Void)? = nil) -> some View {
        let heading = HStack(spacing: 4) {
            Text(title).font(.title3.bold()).lineLimit(1)
            if onSeeAll != nil {
                Image(systemName: "chevron.right").font(.title3.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .foregroundStyle(.white)
        return VStack(alignment: .leading, spacing: 12) {
            // 「＞」のある見出しだけ押せる（押せない見出しをボタンにすると薄く見える）
            Group {
                if let onSeeAll {
                    Button(action: onSeeAll) { heading }.buttonStyle(.plain)
                } else {
                    heading
                }
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        MusicZoomButton(key: "\(title)-\(item.id)") {
                            let route: MusicRoute = item.kind == .playlist
                                ? .playlist(item.id, inLibrary: item.isFromLibrary == true) : .album(item.id)
                            next = MusicDestination(route: route, artworkSourceID: $0)
                        } label: {
                            MusicCard(item: item, size: 150)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func artistName(_ album: MusicAlbum) -> some View {
        let text = Text(album.artist)
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
        if album.artists.count > 1 {
            Menu {
                ForEach(album.artists) { artist in
                    Button(artist.name) { next = MusicDestination(route: .artist(artist)) }
                }
            } label: { text }
        } else {
            Button { if let artist = album.artists.first { next = MusicDestination(route: .artist(artist)) } } label: { text }
                .buttonStyle(.plain)
                .disabled(album.artists.isEmpty)
        }
    }

    // MARK: - 操作

    private func load() async {
        loadError = nil
        do {
            let result: MusicAlbum
            switch source {
            case .track(let trackID, let inLibrary): result = try await model.album(forTrack: trackID, inLibrary: inLibrary)
            case .album(let albumID, let inLibrary): result = try await model.album(id: albumID, inLibrary: inLibrary)
            }
            if !Task.isCancelled { album = result }
        } catch {
            if !Task.isCancelled { loadError = PlayerSheet.message(for: error) }
        }
    }

    private func play(_ track: MusicAlbum.Track, in album: MusicAlbum, shuffle: Bool? = nil) {
        guard playingID == nil else { return }
        playingID = track.id
        Task {
            defer { playingID = nil }
            do {
                try await model.play(album: album, fromTrack: track.id, shuffle: shuffle)
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    private func addToLibrary(_ album: MusicAlbum) {
        isAddingToLibrary = true
        Task {
            defer { isAddingToLibrary = false }
            do {
                try await AppleMusicCatalog.shared.addAlbumToLibrary(id: album.id)
                withAnimation { addedToLibrary = true }
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    /// シャッフルをオンにして、ばらばらに選んだ曲から流す
    private func shuffle(_ album: MusicAlbum) {
        guard let track = album.tracks.randomElement() else { return }
        play(track, in: album, shuffle: true)
    }

    // MARK: - 表示の文字

    private func discs(_ album: MusicAlbum) -> [(disc: Int, tracks: [MusicAlbum.Track])] {
        Dictionary(grouping: album.tracks, by: \.disc)
            .sorted { $0.key < $1.key }
            .map { (disc: $0.key, tracks: $0.value.sorted { $0.number < $1.number }) }
    }

    private static func kindLabel(_ kind: MusicAlbum.Kind) -> String {
        switch kind {
        case .album: return "アルバム"
        case .single: return "シングル"
        case .compilation: return "コンピレーション"
        }
    }

    /// "2024-05-01" → 2024年5月1日（年だけ・年月だけのこともある）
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
}

/// 紹介文を全部出すシート（「さらに表示」。ミュージックアプリと同じく、左上に閉じるボタン・真ん中にアルバム名）
private struct AlbumNotesSheet: View {
    let title: String
    let notes: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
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
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 12)
            ScrollView {
                Text(notes)
                    .font(.body.weight(.semibold))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                    .textSelection(.enabled)
            }
        }
        .foregroundStyle(.white)
        .presentationBackground(Color(white: 0.11))
        .environment(\.colorScheme, .dark)
    }
}

/// ジャケットの色から、背景の色を決める（ミュージックアプリのアルバムの画面と同じく、ジャケットの平均の色を暗くしたもの）
enum AlbumTint {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func color(for url: URL) async -> Color? {
        await colors(for: url)?.background
    }

    /// 背景の色（暗くしたもの）と、再生中の印に使う明るい色（Dynamic Island の再生中の表示と同じく、ジャケットの色）
    static func colors(for url: URL) async -> (background: Color, accent: Color)? {
        guard let thumbnail = await ArtworkCache.shared.image(url, pixels: 64),
              let cgImage = thumbnail.cgImage else { return nil }
        let image = CIImage(cgImage: cgImage)
        return await Task.detached(priority: .utility) { average(of: image) }.value
    }

    /// 背景の色の上の薄い文字の色（色味を少し残した明るい色。ミュージックアプリのアルバムの画面で測った色に合わせる）
    static func secondaryText(for background: Color, brightness: Double = 0.84) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, value: CGFloat = 0, alpha: CGFloat = 0
        UIColor(background).getHue(&hue, saturation: &saturation, brightness: &value, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation * 0.32, 0.3), brightness: brightness)
    }

    /// ページの背景の色。Apple Music が作品ごとに決めているジャケットの背景の色を、色味を強めて暗くする
    /// （ミュージックアプリで測ると、明るさは約0.68倍・鮮やかさは約1.5倍）
    static func pageBackground(red: Double, green: Double, blue: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation * 1.5, 1), brightness: min(max(brightness * 0.68, 0.12), 0.32))
    }

    /// アーティストのページの背景の色。写真の背景の色から作る。アルバムの画面より明るく、色味も強い
    /// （ミュージックアプリのアーティストの画面に合わせる）
    static func artistBackground(red: Double, green: Double, blue: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation * 1.4, 0.85), brightness: min(max(brightness * 0.8, 0.16), 0.4))
    }

    /// 同じ色味で暗くした色
    static func darker(_ color: Color, by factor: Double) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(color).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: saturation, brightness: brightness * factor)
    }

    private static func average(of image: CIImage) -> (background: Color, accent: Color)? {
        guard let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [kCIInputImageKey: image,
                                                 kCIInputExtentKey: CIVector(cgRect: image.extent)]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // 背景: 白い文字が読めるよう暗くし、色味は少し残す（灰色のジャケットは灰色のまま）
        let background = Color(hue: hue, saturation: min(saturation * 1.1, 0.75),
                               brightness: min(max(brightness * 0.55, 0.16), 0.36))
        // 印: 暗い背景の上で目立つよう明るく、色味を強める（色のないジャケットは白に近く）
        let accent = Color(hue: hue, saturation: saturation < 0.12 ? saturation : min(max(saturation * 1.4, 0.45), 0.8),
                           brightness: 0.95)
        return (background, accent)
    }
}
