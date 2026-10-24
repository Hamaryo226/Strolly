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
        case track(String)
        /// アルバムの ID
        case album(String)
    }

    /// どのアルバムを出すか
    let source: Source
    /// 再生中のバーをタップしたとき（プレイヤーを開く）
    var onOpenPlayer: () -> Void = {}

    @Environment(AppModel.self) private var model
    @Environment(\.showsNowPlayingBar) private var showsNowPlayingBar
    @Environment(\.openURL) private var openURL
    @State private var canControl = true
    @State private var album: MusicAlbum?
    @State private var loadError: String?
    @State private var playingID: String?
    @State private var errorText: String?
    /// ジャケットの色（背景に使う）
    @State private var tint: Color?
    /// 再生中の印の色（ジャケットの色を明るくしたもの）
    @State private var accent: Color?
    /// ジャケットの下まで送ったら、上のバーにアルバム名を出す（ミュージックアプリと同じ）
    @State private var showsTitle = false
    /// このページから移る先（アーティスト）
    @State private var next: MusicRoute?
    /// 曲の「…」のメニューの操作
    @State private var trackActions = TrackActions()

    /// ミュージックのアルバムのページで選んでおく曲（曲から開いたときはその曲）
    private var highlightTrackID: String? {
        if case .track(let id) = source { return id }
        return album?.tracks.first?.id
    }

    private var nowPlaying: NowPlaying? { model.coordinator.nowPlaying }
    private var background: Color { tint ?? Color(white: 0.12) }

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
            } else {
                ProgressView("読み込み中")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.4), value: tint)
        // 暗い背景に白い文字（ミュージックアプリと同じ）。上のバーの記号や状態バーも白くする
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .navigationTitle(showsTitle ? (album?.name ?? "") : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let album, let url = MusicLinks.albumURL(albumID: album.id, trackID: highlightTrackID) {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("共有")
                    Menu {
                        Button { openURL(url) } label: { Label(MusicLinks.openLabel(album.id), systemImage: "arrow.up.right") }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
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
        .navigationDestination(item: $next) { MusicPage(route: $0, onOpenPlayer: onOpenPlayer) }
        // 同じページのまま別の曲のアルバムへ移ったときも読み直す
        .task(id: source) {
            album = nil
            tint = nil
            await load()
        }
        .task(id: album?.artworkURL) {
            guard let url = album?.artworkURL else { return }
            let colors = await AlbumTint.colors(for: url)
            tint = colors?.background
            accent = colors?.accent
        }
        .task { canControl = await model.canControlPlayback() }
        // 曲の「…」のメニューに出す、お気に入りとライブラリのプレイリストを読んでおく
        .task(id: album?.id) {
            if let album { await trackActions.load(trackIDs: album.tracks.map(\.id)) }
        }
        .trackActionsPresentation(trackActions)
    }

    // MARK: - 中身

    private func content(_ album: MusicAlbum) -> some View {
        List {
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
                if let errorText {
                    Text(errorText)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(discs(album), id: \.disc) { group in
                Section {
                    ForEach(group.tracks) { track in
                        row(track, in: album)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(.white.opacity(0.15))
                    }
                } header: {
                    if album.hasManyDiscs {
                        Text("ディスク \(group.disc)")
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .textCase(nil)
                            .padding(.top, 8)
                    }
                }
            }
            footer(album)
                // 曲の番号の左にそろえる
                .listRowInsets(EdgeInsets(top: 4, leading: 22, bottom: 8, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func header(_ album: MusicAlbum) -> some View {
        VStack(spacing: 4) {
            // 大きい表示なので角丸は8pt（ガイドライン）。画面の幅の3分の2ほど
            Artwork(url: album.artworkURL, size: 270, cornerRadius: 8)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                .padding(.top, 8)
                .padding(.bottom, 18)
            Text(album.name)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .contextMenu { Text(album.name) }
            // タップすると、アーティストのページへ移る（共演なら誰のページか選ぶ）
            artistName(album)
            Text([Self.kindLabel(album.kind), album.year.map { "\($0)年" }].compactMap { $0 }.joined(separator: " · "))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.top, 2)
            // Dolby Atmos・ロスレス（ミュージックアプリと同じく、種類と年の下に）
            if !album.audioBadges.isEmpty {
                HStack(spacing: 6) {
                    ForEach(album.audioBadges, id: \.self) { AudioBadgeLabel(badge: $0) }
                }
                .padding(.top, 4)
            }
            HStack(spacing: 18) {
                // シャッフル（丸いボタン）
                Button { shuffle(album) } label: {
                    Image(systemName: "shuffle")
                        .font(.title3.weight(.semibold))
                        .frame(width: 54, height: 54)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("シャッフル再生")
                // 再生（白い横長のボタン）
                Button {
                    if let first = album.tracks.first { play(first, in: album, shuffle: false) }
                } label: {
                    Label("再生", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.headline)
                        .foregroundStyle(background)
                        .frame(width: 180, height: 54)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                // 左右を同じ幅にして、再生のボタンを真ん中に置く
                Color.clear.frame(width: 54, height: 54)
            }
            // 曲をタップして鳴らし始めている間も、上のボタンは薄くしない（その曲の行にだけ読み込み中を出す）。
            // 続けて押されても、鳴らし始めている間は play が受け付けない
            .disabled(!canControl || album.tracks.isEmpty)
            .opacity(canControl ? 1 : 0.4)
            .padding(.top, 18)
            .padding(.bottom, 10)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
    }

    private func row(_ track: MusicAlbum.Track, in album: MusicAlbum) -> some View {
        let isCurrent = nowPlaying?.track.id == track.id
        // ミュージックアプリと同じ並び: 番号（今流れている曲は番号の代わりに弾む棒）・曲名・「…」。
        // 区切りの線は曲名の左から
        return HStack(spacing: 0) {
            Group {
                if playingID == track.id {
                    ProgressView().controlSize(.mini)
                } else if isCurrent {
                    // Dynamic Island の再生中の表示と同じ、弾む棒
                    NowPlayingIndicator(isPlaying: nowPlaying?.isPlaying == true, color: accent ?? .white, height: 13)
                } else {
                    Text("\(track.number)")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 30, alignment: .center)
            .padding(.trailing, 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                // アルバムのアーティストと違う曲（客演など）だけ、曲のアーティストを出す
                if track.artist != album.artist {
                    Text(track.artist).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 8)
            Menu {
                // ミュージックアプリと同じ中身（追加・お気に入り・共有・プレイリストに追加・次に再生など）。
                // その下に、この曲から再生・アーティストを見る・ミュージックで開く
                TrackMenuItems(trackID: track.id, shareURL: MusicLinks.albumURL(albumID: album.id, trackID: track.id),
                               actions: trackActions) {
                    Button { play(track, in: album) } label: { Label("この曲から再生", systemImage: "play") }
                        .disabled(!canControl)
                    ForEach(track.artists) { artist in
                        Button { next = .artist(artist) } label: {
                            Label(track.artists.count > 1 ? "\(artist.name)を見る" : "アーティストを見る",
                                  systemImage: "music.microphone")
                        }
                    }
                    if let url = MusicLinks.albumURL(albumID: album.id, trackID: track.id) {
                        Button { openURL(url) } label: { Label(MusicLinks.openLabel(album.id), systemImage: "arrow.up.right") }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            // メニューの記号は白（ミュージックアプリと同じ。ページの色にしない）
            .tint(.white)
            .accessibilityLabel("その他")
        }
        .foregroundStyle(.white)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
        .onTapGesture { if canControl { play(track, in: album) } }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("アルバムのこの曲から再生")
        .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 10))
    }

    private func footer(_ album: MusicAlbum) -> some View {
        let minutes = album.tracks.reduce(0) { $0 + $1.durationMs } / 60_000
        return VStack(alignment: .leading, spacing: 6) {
            if let date = Self.releaseLabel(album.releaseDate) { Text(date) }
            Text("\(album.tracks.count)曲、\(minutes)分")
            if !canControl {
                Text("曲を再生するには、ミュージックへのアクセスを許可してください（Apple Music に登録している必要があります）。")
            }
            // 提供元の表示と、ミュージックのアルバムのページへのリンク
            Button {
                if let url = MusicLinks.albumURL(albumID: album.id, trackID: highlightTrackID) { openURL(url) }
            } label: {
                HStack(spacing: 6) {
                    AppleMusicMark(size: 21)
                    Text(MusicLinks.openLabel(album.id))
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.6))
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private func artistName(_ album: MusicAlbum) -> some View {
        let text = Text(album.artist)
            .font(.title3)
            .foregroundStyle(.white.opacity(0.9))
            .multilineTextAlignment(.center)
        if album.artists.count > 1 {
            Menu {
                ForEach(album.artists) { artist in
                    Button(artist.name) { next = .artist(artist) }
                }
            } label: { text }
        } else {
            Button { if let artist = album.artists.first { next = .artist(artist) } } label: { text }
                .buttonStyle(.plain)
                .disabled(album.artists.isEmpty)
        }
    }

    // MARK: - 操作

    private func load() async {
        loadError = nil
        do {
            switch source {
            case .track(let trackID): album = try await model.album(forTrack: trackID)
            case .album(let albumID): album = try await model.album(id: albumID)
            }
            // アーティストのページを先に読んでおく（アーティスト名から移ったとき、すぐ出せるように）
            AppleMusicCatalog.shared.prefetchArtists((album?.artists ?? []).map(\.id))
        } catch {
            loadError = PlayerSheet.message(for: error)
        }
    }

    private func play(_ track: MusicAlbum.Track, in album: MusicAlbum, shuffle: Bool? = nil) {
        guard playingID == nil else { return }
        playingID = track.id
        errorText = nil
        Task {
            defer { playingID = nil }
            do {
                try await model.play(album: album, fromTrack: track.id, shuffle: shuffle)
            } catch {
                errorText = PlayerSheet.message(for: error)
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

/// ジャケットの色から、背景の色を決める（ミュージックアプリのアルバムの画面と同じく、ジャケットの平均の色を暗くしたもの）
enum AlbumTint {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func color(for url: URL) async -> Color? {
        await colors(for: url)?.background
    }

    /// 背景の色（暗くしたもの）と、再生中の印に使う明るい色（Dynamic Island の再生中の表示と同じく、ジャケットの色）
    static func colors(for url: URL) async -> (background: Color, accent: Color)? {
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = CIImage(data: data) else { return nil }
        return await Task.detached(priority: .utility) { average(of: image) }.value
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
