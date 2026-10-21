import AVKit
import MediaPlayer
import SoundWalkCore
import SwiftUI

/// 再生中のバーをタップすると開くプレイヤー。iOS のミュージックアプリの「再生中」画面と同じ作り。
///
/// - 背景はジャケットを大きくぼかしてゆっくり動かす。文字とボタンは白
/// - 大きなジャケット（一時停止中は縮む）、曲名・アーティスト、「…」メニュー（お気に入り・共有・Spotify で開く）
/// - 再生位置のバー、前後のスキップ・再生/一時停止、音量
/// - 下の列: 歌詞、AirPlay（下に再生している機器の名前）、次に再生。歌詞・次に再生を開くとジャケットが上に縮んで一覧が出る
///
/// - 時刻付きの歌詞が見つかった曲は、ジャケットの下の方に、今歌っている1行を暗いガラスに載せて出す（`LyricsLine`）
/// - 画面いっぱいに出し、下に引くと閉じる（引いている間は画面の角が丸くなって一緒に下がる）
///
/// 再生位置のバーは表示だけで動かせない（大きくシークした曲は記録しないルールなので、うっかり動かさないように）。
/// 画面いっぱいの歌詞で行をタップしたときだけ、その行へ移る（5秒より大きく移ると、その曲は記録されない）。
/// スキップした曲も最後まで聴いていないので記録されない
struct PlayerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    /// 閉じる。環境の dismiss ではなく、出している側のフラグを戻して閉じる（「…」のメニューや
    /// キュー・歌詞の切り替えの最中に dismiss を呼ぶと、メニューのほうだけが閉じて、プレイヤーが
    /// 見えないまま残ることがある。出している側から閉じれば、上に重なったメニューもまとめて閉じる）
    var onClose: () -> Void = {}
    /// 曲名・アーティスト名をタップしたとき（プレイヤーを閉じて、アルバム・アーティストのページへ移る）
    var onShow: (MusicRoute) -> Void = { _ in }

    @State private var canControl = true
    @State private var isSaved: Bool?
    @State private var isBusy = false
    @State private var errorText: String?
    /// ジャケットを上に縮めて出す一覧（「次に再生」か、画面いっぱいの歌詞）。nil ならジャケットを大きく出す
    @State private var panel: Panel?
    @State private var queue: [TrackInfo] = []
    /// 「次に再生」でタップして、再生しようとしている曲の位置
    @State private var pendingQueueIndex: Int?
    /// 時刻付きの歌詞。見つからない曲・歌詞を出さない設定では nil
    @State private var lyrics: [LyricLine]?
    /// 歌詞を探している間（まだ調べていない曲だけ）。その間は「歌詞を読み込み中」と出す
    @State private var isLoadingLyrics = false
    /// 歌詞を出すか。「次に再生」を開くとすぐ消し、閉じたときは反転の補いが出きってから出す
    @State private var lyricsShown = true
    /// 今の曲のアーティストのページ（「…」メニューに出す。曲が変わったら取り直す）
    /// 曲のアーティスト（名前と ID。共演なら複数）
    @State private var artists: [SpotifyArtistRef] = []
    /// Spotify が今鳴らしている機器の名前（AirPlay のアイコンの下に出す）
    @State private var deviceName: String?
    /// 下に引いて閉じるときの引いた量
    @State private var dragOffset: CGFloat = 0
    /// 横向きでジャケットをタップしたときの没入表示（真ん中に高さいっぱいのジャケット、左右は反転の補い）
    @State private var landscapeImmersive = false

    private var coordinator: RecordingCoordinator { model.coordinator }
    private var now: NowPlaying? { coordinator.nowPlaying }

    var body: some View {
        // 安全領域の大きさを測ってから、画面全体（状態バーやホームインジケータの裏まで）に広げる
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let fullHeight = geo.size.height + safeTop + safeBottom
            // 横向きでは左右にも安全領域がある。その裏まで広げる
            let fullWidth = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
            ZStack(alignment: .top) {
                ArtworkBackdrop(url: now?.track.artworkURL)
                // 横向き（横に長い）なら、ミュージックアプリの横向きと同じく、左にジャケット・右に操作を並べる
                if geo.size.width > geo.size.height, let now {
                    ZStack {
                        if landscapeImmersive && panel == nil {
                            landscapeImmersiveContent(now, width: fullWidth, height: fullHeight)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        } else {
                            landscapeContent(now, width: fullWidth, height: fullHeight,
                                             insets: geo.safeAreaInsets)
                                .transition(.opacity)
                        }
                    }
                    .animation(.spring(duration: 0.5, bounce: 0.1), value: landscapeImmersive)
                    .transition(.opacity)
                } else {
                    content(width: geo.size.width, height: fullHeight - safeBottom - 8, safeTop: safeTop)
                }
            }
            .frame(width: fullWidth, height: fullHeight)
            // 縦向きに戻したら没入表示を終える（次に横向きにしたときは、ふつうの横向きから）
            .onChange(of: geo.size.width > geo.size.height) { _, landscape in
                if !landscape { landscapeImmersive = false }
            }
            // 引いている間は画面の角を丸めて、カードが下がっていくように見せる
            .clipShape(RoundedRectangle(cornerRadius: dragOffset > 0 ? 48 : 0, style: .continuous))
            .offset(y: dragOffset)
            .ignoresSafeArea()
        }
        .gesture(dismissDrag)

        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // メニューなど UIKit で出すものも暗い見た目にする（このプレイヤーの画面だけに効く）
        .preferredColorScheme(.dark)
        .animation(.snappy(duration: 0.35), value: lyrics)
        .animation(.snappy(duration: 0.35), value: isLoadingLyrics)
        .animation(.snappy(duration: 0.3), value: now?.track.id)
        .animation(.snappy(duration: 0.3), value: canControl)
        .animation(.snappy(duration: 0.3), value: errorText)
        .task { await refreshPermissions() }
        // 許可の確認が終わったあと・曲が変わったときに、お気に入りかとキューを取り直す
        .task(id: RefreshKey(trackID: now?.track.id, canControl: canControl)) {
            await refreshSaved()
            await refreshQueue()
        }
        .task(id: now?.track.id) { await refreshLyrics() }
        .task(id: now?.track.id) {
            artists = []
            guard let id = now?.track.id else { return }
            let links = await model.artists(ofTrack: id)
            guard !Task.isCancelled, id == now?.track.id else { return }
            artists = links
        }
        // 開いている間は、鳴らしている機器を時々取り直す（曲が変わったときもすぐ取り直す）
        .task(id: now?.track.id) {
            while !Task.isCancelled {
                await refreshDevice()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        // 「次に再生」を閉じたら、反転の補いのフェード（decorationFade）が終わってから歌詞を出す
        // 操作の失敗の案内は、しばらくしたら消す（次の操作まで残り続けないように）
        .task(id: errorText) {
            guard errorText != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            errorText = nil
        }
        .task(id: showsPanel) {
            guard !showsPanel, !lyricsShown else { return }
            try? await Task.sleep(for: .seconds(Self.decorationFadeEnd))
            guard !Task.isCancelled, !showsPanel else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0)) { lyricsShown = true }
        }
    }

    /// 画面の中身。height は上端（状態バーの裏）からホームインジケータの上まで
    /// 画面の中身。height は上端（状態バーの裏）からホームインジケータの上まで。
    /// 「次に再生」の開閉では、ジャケット1枚が大きい位置と上の小さい位置の間を動く
    /// （ミュージックアプリと同じ）。反転の補い・歌詞・曲名の行・一覧は、その間にフェードで出入りする
    @ViewBuilder
    private func content(width: CGFloat, height: CGFloat, safeTop: CGFloat) -> some View {
        if let now {
            let top = grabberTop(safeTop)
            let heroSide = min(width, max(200, height - top - 360))
            let compactSide: CGFloat = 64
            let compactTop = top + 5 + 18
            ZStack(alignment: .top) {
                // 大きいときの反転の補い・ぼかし・歌詞（ジャケットの後ろと上に重ねる。動かさずにフェード）
                heroDecoration(now, side: heroSide)
                    .padding(.top, top + 15)
                    .opacity(showsPanel ? 0 : 1)
                    // 開くときはジャケットが動き出す前にすぐ消し、閉じるときはジャケットが戻ってから出す
                    // （補いがジャケットと別に残ると、切れ目が見える）
                    .animation(Self.decorationFade(showsPanel), value: showsPanel)

                VStack(spacing: 0) {
                    grabber
                        .padding(.top, top)
                    if let panel {
                        compactHeader(now, artworkSide: compactSide)
                            .padding(.top, 18)
                            .padding(.horizontal, 28)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22).delay(0.22)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.1))))
                        // その場でフェードで出入りする（下から入れると、シークバーの上にはみ出して重なる）。
                        // 自分の場所の外には描かない
                        Group {
                            switch panel {
                            case .queue:
                                queueList
                                    .padding(.horizontal, 28)
                            case .lyrics:
                                lyricsPanel(now)
                            }
                        }
                        .clipped()
                        .id(panel)
                        .transition(.asymmetric(
                            insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.25)),
                            removal: .opacity.animation(.easeIn(duration: 0.1))))
                    } else {
                        Color.clear.frame(height: heroSide)
                            .padding(.top, 10)
                        Spacer(minLength: 0)
                        titleRow(now)
                            .padding(.top, 14)
                            .padding(.horizontal, 28)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.2)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.12))))
                    }
                    controlsBlock(now, compact: false)
                        .padding(.horizontal, 28)
                    notices
                        .padding(.horizontal, 28)
                }

                // ジャケット本体。大きい位置と小さい位置の間を、大きさ・角の丸み・位置を補って動く
                movingArtwork(now, heroSide: heroSide, compactSide: compactSide,
                              heroTop: top + 15, compactTop: compactTop, width: width)
            }
            .frame(width: width, height: height, alignment: .top)
        } else {
            VStack {
                grabber
                    .padding(.top, grabberTop(safeTop))
                Spacer()
                ContentUnavailableView("再生していません", systemImage: "music.note",
                                       description: Text(model.service == .appleMusic
                                                         ? "ミュージックアプリで曲を再生すると、ここで操作できます。"
                                                         : "Spotifyで曲を再生すると、ここで操作できます。"))
                Spacer()
            }
            .frame(width: width, height: height, alignment: .top)
        }
    }

    // MARK: - 横向き

    /// 横向きの中身。左にジャケット（その下の方に今の1行の歌詞）、右に曲名・再生位置・操作・音量・下の列。
    /// 「次に再生」・歌詞を開くと、左のジャケットの代わりに一覧を出す（右の操作はそのまま）
    private func landscapeContent(_ now: NowPlaying, width: CGFloat, height: CGFloat,
                                  insets: EdgeInsets) -> some View {
        let leading = max(insets.leading, 24)
        let trailing = max(insets.trailing, 24)
        let top = max(insets.top, 12) + 14
        let bottom = max(insets.bottom, 12)
        let side = max(160, min(height - top - bottom - 8, (width - leading - trailing) * 0.45))
        let paused = !now.isPlaying
        return VStack(spacing: 0) {
            grabber
                .padding(.top, max(insets.top, 6) + 2)
            HStack(alignment: .center, spacing: 36) {
                ZStack {
                    if let panel {
                        Group {
                            switch panel {
                            case .queue: queueList
                            case .lyrics: lyricsPanel(now)
                            }
                        }
                        .frame(width: side, height: side + 10)
                        .clipped()
                        .id(panel)
                        .transition(.opacity)
                    } else {
                        Artwork(url: now.track.artworkURL, size: side, cornerRadius: 10)
                            .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                            .scaleEffect(paused ? 0.88 : 1)
                            .overlay(alignment: .bottom) {
                                lyricOverlay(now, hidden: false)
                                    .padding(.bottom, 14)
                            }
                            // タップで没入表示（真ん中に大きなジャケット）
                            .contentShape(Rectangle())
                            .onTapGesture { landscapeImmersive = true }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("ジャケットを大きく表示")
                            .id(now.track.id)
                            .transition(.opacity)
                    }
                }
                .frame(width: side, height: side)
                .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
                .animation(.easeInOut(duration: 0.3), value: panel)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    titleRow(now)
                    controlsBlock(now, compact: true)
                    notices
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.bottom, bottom)
            .frame(maxHeight: .infinity)
        }
        .frame(width: width, height: height)
    }

    /// 横向きの没入表示。縦向きの没入と同じく、ジャケットを画面の高さいっぱいに真ん中へ置き、
    /// 左右はジャケットを左右に反転させたもので補って、離れるほどぼかして背景に溶かす（`ReflectedArtwork`）。
    /// 今の1行の歌詞はジャケットの下の方に重ねる。どこをタップしても、ふつうの横向きに戻る。
    /// 一時停止中は反転の補いを消し、ジャケットを縮めて角丸のカードにする（縦向きと同じ）
    private func landscapeImmersiveContent(_ now: NowPlaying, width: CGFloat, height: CGFloat) -> some View {
        let side = min(height, width)
        let paused = !now.isPlaying
        let url = now.track.artworkURL
        return ZStack {
            ZStack {
                ReflectedArtwork(url: url, side: side)
                    .opacity(paused ? 0 : 1)
                Artwork(url: url, size: side, cornerRadius: paused ? 14 / 0.8 : 0)
                    .shadow(color: .black.opacity(paused ? 0.35 : 0), radius: 24, y: 12)
                    .scaleEffect(paused ? 0.8 : 1)
            }
            .frame(width: side, height: side)
            .overlay(alignment: .bottom) {
                lyricOverlay(now, hidden: false)
                    .padding(.horizontal, 24)
                    .padding(.bottom, paused ? side * 0.14 : 22)
            }
            .id(now.track.id)
            .transition(.opacity)
        }
        .frame(width: width, height: height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { landscapeImmersive = false }
        .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "元の表示に戻す") { landscapeImmersive = false }
    }

    /// ジャケットの下の方に重ねる、今の1行の歌詞（暗いガラスに載せる）。歌詞を探している間は「歌詞を読み込み中」
    private func lyricOverlay(_ now: NowPlaying, hidden: Bool) -> some View {
        let showsLine = lyricsShown && !hidden && (lyrics != nil || isLoadingLyrics)
        return ZStack {
            if let lyrics, lyricsShown, !hidden {
                LyricsLine(lines: lyrics, isPlaying: now.isPlaying,
                           positionMs: { currentMs(at: Date(), duration: max(now.track.durationMs, 1)) })
                    .transition(.lyricSwap)
            } else if isLoadingLyrics, lyricsShown, !hidden {
                LyricsLoadingLabel()
                    .transition(.lyricSwap)
            }
        }
        // 歌詞は常に、文字に沿った暗いガラスに載せる（明るいジャケットでも白い文字が溶けない）
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // 文字はガラスの形の内側だけに描く（長い行から短い行へ変わる間、消えかけの長い行がガラスからはみ出さない）
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .background {
            if showsLine {
                Color.clear
                    .glassCard(cornerRadius: 18, tint: .black)
                    .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0), value: showsLine)
        .padding(.horizontal, 12)
        // 高さを縮められて文字が小さくならないように
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 取っ手の位置。Dynamic Island のすぐ下
    private func grabberTop(_ safeTop: CGFloat) -> CGFloat {
        max(10, safeTop - 6)
    }

    /// 下に引くと閉じる
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                if value.translation.height > 140 || value.predictedEndTranslation.height > 420 {
                    onClose()
                    // それでも閉じなかったとき（画面に残っている）は、下げた分を戻して見えるようにする。
                    // 下げたまま残ると、透明な画面が地図を覆い、バーを押しても反応しなくなる
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(0.8))
                        withAnimation(.spring(duration: 0.4, bounce: 0.2)) { dragOffset = 0 }
                    }
                } else {
                    withAnimation(.spring(duration: 0.4, bounce: 0.2)) { dragOffset = 0 }
                }
            }
    }

    /// 再生位置・操作・音量・下の列。歌詞を出すときは間を詰めて、歌詞の場所を広く取る
    private func controlsBlock(_ now: NowPlaying, compact: Bool) -> some View {
        VStack(spacing: 0) {
            progress(now)
                .padding(.top, compact ? 10 : 22)
            controls(now)
                .padding(.top, compact ? 8 : 18)
            VolumeSlider()
                .frame(height: 34)
                .padding(.top, compact ? 8 : 18)
            bottomRow(now)
                .padding(.top, compact ? 8 : 18)
        }
    }

    // MARK: - 上部

    private var grabber: some View {
        Capsule()
            .fill(.white.opacity(0.6))
            .frame(width: 38, height: 5)
            .shadow(color: .black.opacity(0.3), radius: 3)
    }

    /// 大きいときの、ジャケットの周りの反転の補い（後ろ）と、下の方のぼかし・歌詞（前）。
    /// ジャケットの外側は、ジャケットを鏡のように反転させて少しぼかしたもので補い、その先で背景に溶かす。
    /// （外周をそのまま背景へ溶かすと、外周の色がにじんで潰れて見える曲があるため）
    /// 一時停止中は出さない（ジャケットは縮んで角丸のカードになる）
    private func heroDecoration(_ now: NowPlaying, side: CGFloat) -> some View {
        let paused = !now.isPlaying
        let url = now.track.artworkURL
        return ZStack {
            ReflectedArtwork(url: url, side: side)
                .opacity(paused ? 0 : 1)
        }
        .frame(width: side, height: side)
        .frame(maxWidth: .infinity)
        .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
        .id(now.track.id)
        .transition(.opacity)
    }

    /// 反転の補い・ぼかしのフェード。開くときは短く先に、閉じるときはジャケットが戻ってから
    static func decorationFade(_ opening: Bool) -> Animation {
        opening ? .easeOut(duration: 0.1) : .easeIn(duration: 0.25).delay(0.35)
    }

    /// 閉じるときの反転の補いのフェードが終わるまでの時間（遅れ0.35秒＋0.25秒）
    static let decorationFadeEnd: Double = 0.6

    /// ジャケット本体。「次に再生」を開くと上の小さい位置へ、閉じると大きい位置へ動く。
    /// 大きいときは下の方をぼかして反転の補いへつなぎ、歌詞を重ねる
    private func movingArtwork(_ now: NowPlaying, heroSide: CGFloat, compactSide: CGFloat,
                               heroTop: CGFloat, compactTop: CGFloat, width: CGFloat) -> some View {
        let paused = !now.isPlaying
        let compact = showsPanel
        let url = now.track.artworkURL
        // 大きいときは画面の真ん中、小さいときは左の余白の位置
        // 画像は常に大きい大きさで描き、縮めて動かす（大きさを変えて描き直すと、動く途中で位置がずれる）
        let side = heroSide
        let x = compact ? 28 + compactSide / 2 : width / 2
        let y = compact ? compactTop + compactSide / 2 : heroTop + heroSide / 2
        let scale: CGFloat = compact ? compactSide / heroSide : (paused ? 0.8 : 1)
        // 角の丸みは縮めた後の見た目で 6pt / 12pt になるように
        let radius: CGFloat = compact ? 6 / scale : (paused ? 12 / scale : 0)
        return Artwork(url: url, size: side, cornerRadius: radius)
            .overlay {
                // 下の方（歌詞を重ねる所）から少しずつぼかし、下の反転の補いへそのままつなぐ
                ReflectedArtwork(url: url, side: side, part: .bottomBlur)
                    .opacity(compact || paused ? 0 : 1)
                    .animation(Self.decorationFade(compact), value: compact)
            }
            .shadow(color: .black.opacity(compact ? 0.25 : (paused ? 0.35 : 0)), radius: compact ? 8 / scale : 20,
                    y: compact ? 4 / scale : 10)
            .scaleEffect(scale, anchor: .center)
            .overlay(alignment: .bottom) {
                // 今歌っている1行だけを、ジャケットが背景に溶けていく所に重ねて出す
                // （曲名から離れた高さになる。時刻付きの歌詞がない曲では出さない）
                // 歌詞を探している間は「歌詞を読み込み中」を同じ場所に出し、見つかればその場で歌詞に入れ替える
                lyricOverlay(now, hidden: compact)
                    .offset(y: 8)
            }
            .position(x: x, y: y)
            .frame(width: width, height: heroTop + heroSide, alignment: .topLeading)
            .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
            // 動き出しは、補いが消えるのを少し待つ
            .animation(.spring(duration: 0.5, bounce: 0.12).delay(compact ? 0.06 : 0), value: compact)
            .allowsHitTesting(false)
            .id(now.track.id)
            .transition(.opacity)
    }

    /// 曲名の後ろを暗くする濃さ（ジャケットの下の方が明るい曲だけ）
    private func titleRow(_ now: NowPlaying) -> some View {
        HStack(alignment: .center, spacing: 12) {
            titles(now, titleFont: .title3.weight(.semibold), artistFont: .title3)
            Spacer(minLength: 0)
            moreMenu(now)
        }
    }

    /// キューを開いたときの上部（小さいジャケット＋曲名）
    /// 小さいジャケットの場所は空けておく（ジャケット本体は movingArtwork が上に重ねて描く）
    private func compactHeader(_ now: NowPlaying, artworkSide: CGFloat) -> some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: artworkSide, height: artworkSide)
            titles(now, titleFont: .headline, artistFont: .subheadline)
            Spacer(minLength: 0)
            moreMenu(now)
        }
    }

    private func titles(_ now: NowPlaying, titleFont: Font, artistFont: Font) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // 省略表示しても長押しで全文を確認できるようにする（ガイドライン）
            Text(now.track.title)
                .font(titleFont)
                .lineLimit(1)
                .contextMenu { Text(now.track.title) }
            // タップすると、ミュージックアプリと同じく「アルバムへ移動」「アーティストへ移動」を出す。
            // 選ぶとプレイヤーを閉じて、そのページへ移る
            PlayerJumpMenu(trackID: now.track.id, album: now.track.album, artist: now.track.artist,
                           artists: artists, font: artistFont, onShow: onShow)
                .equatable()
        }
        .id(now.track.id)
        .transition(.blurReplace)
    }

    /// 「…」のメニュー。プレイヤーは歌詞の行や再生状態が変わるたびに描き直すので、メニューは別の部品にして、
    /// 中身（曲・お気に入りか・アーティスト・操作できるか）が変わったときだけ描き直す。
    /// 開いている間にメニューを描き直すと、中の並びがちらつく
    private func moreMenu(_ now: NowPlaying) -> some View {
        PlayerMoreMenu(trackID: now.track.id, title: now.track.title, artist: now.track.artist,
                       isSaved: isSaved, canControl: canControl, artists: artists,
                       onToggleSaved: { toggleSaved(now) },
                       onShowArtist: { onShow(.artist($0)) },
                       onOpenSpotify: { openSpotifyPage(now.track.id) })
            .equatable()
    }

    private func openSpotifyPage(_ trackID: String) {
        Task {
            if let url = await model.pageURL(trackID: trackID) ?? MusicLinks.trackURL(trackID) { openURL(url) }
        }
    }

    // MARK: - キュー

    private var queueList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("次に再生")
                    .font(.headline)
                    .padding(.vertical, 12)
                if !model.canReadQueue {
                    Text("ミュージックアプリで再生している曲では、次に再生する曲を表示できません。アルバムやアーティストのページから再生すると表示できます。")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                } else if queue.isEmpty {
                    Text("次に再生する曲はありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                // 曲をタップすると、その曲を再生する（間の曲は飛ばす）
                ForEach(Array(queue.enumerated()), id: \.offset) { index, track in
                    Button { playQueueItem(at: index) } label: {
                        HStack(spacing: 12) {
                            Artwork(url: track.artworkURL, size: 44, cornerRadius: 4)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title).font(.subheadline).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if pendingQueueIndex == index {
                                ProgressView().tint(.white).controlSize(.small)
                            }
                        }
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(QueueRowStyle())
                    .disabled(!canControl || isBusy)
                    .accessibilityHint("この曲を再生")
                }
            }
        }
        .scrollIndicators(.hidden)
        .mask {
            // 下はシークバーの手前で消えるように、少し長めに薄くする
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                   .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    // MARK: - 再生位置・操作

    /// 再生位置。前回取れた位置から時計で進めて表示する（12秒ごとの取得の間もなめらかに動く）
    private func progress(_ now: NowPlaying) -> some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: !now.isPlaying)) { context in
            let duration = max(now.track.durationMs, 1)
            let ms = currentMs(at: context.date, duration: duration)
            VStack(spacing: 8) {
                GeometryReader { geo in
                    Capsule().fill(.white.opacity(0.22))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.75))
                                .frame(width: geo.size.width * CGFloat(ms) / CGFloat(duration))
                        }
                }
                .frame(height: 7)
                HStack {
                    Text(TimeText.songPosition(ms))
                    Spacer()
                    Text("-" + TimeText.songPosition(duration - ms))
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("再生位置")
    }

    /// 前の曲のボタンで、今の曲の頭へ戻すか前の曲へ移るかの境目（ミリ秒）
    static let restartThresholdMs = 5000

    private func currentMs(at date: Date, duration: Int) -> Int {
        // Apple Music は、プレイヤーから直に読む
        if let id = now?.track.id, MusicService.of(trackID: id) == .appleMusic,
           let live = AppleMusicCatalog.shared.livePositionMs(trackID: id) {
            return min(max(live, 0), duration)
        }
        guard let snapshot = coordinator.lastSnapshot, snapshot.track?.id == now?.track.id else { return 0 }
        var ms = snapshot.progressMs
        if snapshot.isPlaying { ms += Int(date.timeIntervalSince(snapshot.observedAt) * 1000) }
        return min(max(ms, 0), duration)
    }

    private func controls(_ now: NowPlaying) -> some View {
        HStack {
            // ミュージックアプリと同じく、5秒以上聴いていれば今の曲の頭へ戻し、5秒未満なら前の曲へ
            controlButton("backward.fill", label: "前の曲", size: 30) {
                currentMs(at: Date(), duration: max(now.track.durationMs, 1)) >= Self.restartThresholdMs
                    ? .seek(ms: 0) : .previous
            }
            Spacer()
            controlButton(now.isPlaying ? "pause.fill" : "play.fill",
                          label: now.isPlaying ? "一時停止" : "再生", size: 44) {
                now.isPlaying ? .pause : .play
            }
            Spacer()
            controlButton("forward.fill", label: "次の曲", size: 30) { .next }
        }
        .padding(.horizontal, 22)
        .disabled(!canControl || isBusy)
        .opacity(canControl ? 1 : 0.4)
    }

    private func controlButton(_ symbol: String, label: String, size: CGFloat,
                               command: @escaping () -> SpotifyAPIClient.PlayerCommand) -> some View {
        Button {
            perform(command())
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .regular))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 40, height: size + 40)
                .contentShape(Circle())
        }
        .buttonStyle(TransportButtonStyle())
        .accessibilityLabel(label)
    }

    private func bottomRow(_ now: NowPlaying) -> some View {
        HStack {
            // ミュージックアプリでは歌詞の位置。曲の提供元の表示とリンクにする（ガイドライン）
            // 歌詞を画面いっぱいに出す（時刻付きの歌詞がない曲では押せない）
            panelButton(.lyrics, systemImage: "quote.bubble", label: "歌詞")
                .disabled(lyrics == nil && panel != .lyrics)
                .opacity(lyrics == nil && panel != .lyrics ? 0.35 : 1)
            Spacer()
            AirPlayButton()
                .frame(width: 44, height: 44)
                // ミュージックアプリと同じく、アイコンの下に今鳴らしている機器の名前（アイコンの位置は動かさない）
                .overlay(alignment: .top) {
                    if let deviceName {
                        Text(deviceName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: 160)
                            .offset(y: 40)
                            .transition(.opacity)
                            .id(deviceName)
                    }
                }
                .animation(.snappy(duration: 0.3), value: deviceName)
            Spacer()
            panelButton(.queue, systemImage: "list.bullet", label: "次に再生")
        }
        .padding(.horizontal, 22)
    }

    /// 「次に再生」・歌詞の切り替えボタン。選んでいる間は白い角丸の上に黒で描く
    private func panelButton(_ target: Panel, systemImage: String, label: String) -> some View {
        let selected = panel == target
        return Button {
            togglePanel(target)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(selected ? Color.black : Color.white.opacity(0.8))
                .frame(width: 34, height: 34)
                .background(selected ? Color.white.opacity(0.9) : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(selected ? "\(label)を閉じる" : label)
    }

    /// 一覧を開く・閉じる・切り替える。ジャケットの移動はばねで。一覧・曲名の行は、各自の遅れ付きのフェードで出入りする
    private func togglePanel(_ target: Panel) {
        // 開くときはジャケットの上の歌詞をすぐ消す（閉じたときに出し直すのは、補いが出きってから）
        if panel == nil { withAnimation(.easeIn(duration: 0.1)) { lyricsShown = false } }
        withAnimation(.spring(duration: 0.5, bounce: 0.12)) { panel = panel == target ? nil : target }
        // 「次に再生」は開くたびに取り直す（Spotify 側で足したり並べ替えたりしたのを出す）
        if panel == .queue { Task { await refreshQueue() } }
    }

    private var showsPanel: Bool { panel != nil }

    // MARK: - 歌詞（画面いっぱい）

    @ViewBuilder
    private func lyricsPanel(_ now: NowPlaying) -> some View {
        if let lyrics {
            LyricsFullView(lines: lyrics, isPlaying: now.isPlaying,
                           positionMs: { currentMs(at: Date(), duration: max(now.track.durationMs, 1)) },
                           onSeek: { ms in perform(.seek(ms: ms)) })
                .id(now.track.id)
        } else {
            // 曲が変わって歌詞を探している間・見つからなかったとき
            VStack {
                Spacer()
                if isLoadingLyrics {
                    LyricsLoadingLabel()
                } else {
                    Text("この曲の歌詞はありません")
                        .font(.system(.headline, design: .rounded).weight(.bold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var notices: some View {
        if !canControl {
            VStack(spacing: 8) {
                Text(model.service == .appleMusic
                     ? "曲を操作するには、ミュージックへのアクセスを許可してください。"
                     : "スキップやお気に入りを使うには、Spotifyにログインし直してください。")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                // ログインに失敗したときは理由を出す（何も起きなかったように見えないように）
                if let authError = model.authError {
                    Text(authError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                Button("ログインし直す") {
                    Task {
                        await model.login()
                        await refreshPermissions()
                    }
                }
                .glassProminentButton()
            }
            .padding(.top, 12)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
        if let errorText {
            Text(errorText)
                .font(.footnote)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.red.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                .padding(.top, 10)
                .transition(.opacity)
        }
    }

    // MARK: - 操作

    private func refreshPermissions() async {
        canControl = await model.canControlPlayback()
    }

    private func refreshSaved() async {
        guard let id = now?.track.id, canControl else {
            isSaved = nil
            return
        }
        isSaved = try? await model.isSaved(trackID: id)
    }

    private func refreshLyrics() async {
        guard let track = now?.track, LyricsSettings.isEnabled else {
            lyrics = nil
            isLoadingLyrics = false
            return
        }
        #if DEBUG
        if model.isDemoPlayback {
            lyrics = DemoLyrics.lines
            isLoadingLyrics = false
            return
        }
        #endif
        // 調べてある曲はすぐに出す（「読み込み中」を一瞬だけ出してちらつかせない）
        if let cached = await LyricsService.shared.cached(for: track) {
            lyrics = cached
            isLoadingLyrics = false
            return
        }
        // 前の曲の歌詞は出さず、探している間は「読み込み中」
        lyrics = nil
        isLoadingLyrics = true
        // 通信できなかったときは、少し待って探し直す（曲が変わればやめる）
        let found = await LyricsService.shared.lyricsRetrying(for: track)
        guard !Task.isCancelled, track.id == now?.track.id else { return }
        lyrics = found
        isLoadingLyrics = false
    }

    private func refreshDevice() async {
        guard now != nil, let name = try? await model.playbackDeviceName() else { return }
        guard !Task.isCancelled else { return }
        deviceName = name
    }

    private func refreshQueue() async {
        guard now != nil else { return }
        if let tracks = try? await model.queue() { queue = tracks }
    }

    private func perform(_ command: SpotifyAPIClient.PlayerCommand) {
        isBusy = true
        errorText = nil
        Task {
            defer { isBusy = false }
            do {
                try await model.sendPlayerCommand(command)
            } catch {
                errorText = Self.message(for: error)
            }
        }
    }

    /// 「次に再生」の曲を再生する。終わったら並びを取り直す
    private func playQueueItem(at index: Int) {
        isBusy = true
        pendingQueueIndex = index
        errorText = nil
        Task {
            defer {
                isBusy = false
                pendingQueueIndex = nil
            }
            do {
                try await model.playQueueItem(at: index)
            } catch {
                errorText = Self.message(for: error)
            }
            await refreshQueue()
        }
    }

    private func toggleSaved(_ now: NowPlaying) {
        guard let current = isSaved else { return }
        // すぐに見た目を変え、失敗したら戻す
        isSaved = !current
        errorText = nil
        Task {
            do {
                try await model.setSaved(!current, trackID: now.track.id)
            } catch {
                // 待っている間に曲が変わっていたら、次の曲の表示は戻さない
                if self.now?.track.id == now.track.id { isSaved = current }
                errorText = Self.message(for: error)
            }
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case SpotifyAPIError.http(status: 404):
            return "操作できるSpotifyの再生が見つかりません。Spotifyアプリで再生してから試してください。"
        case SpotifyAPIError.forbidden:
            return "この操作はSpotify Premiumで、再生中の端末があるときだけ使えます。"
        default:
            return AppleMusicError.message(for: error) ?? error.localizedDescription
        }
    }
}

/// アーティスト名をタップしたときのメニュー（ミュージックアプリと同じ）。「アルバムへ移動」（下にアルバム名）と、
/// 「アーティストへ移動」（下にアーティスト名。共演なら1人ずつ）。中身が同じ間は描き直さない（開いている間のちらつきを防ぐ）
private struct PlayerJumpMenu: View, Equatable {
    let trackID: String
    let album: String?
    let artist: String
    let artists: [SpotifyArtistRef]
    let font: Font
    let onShow: (MusicRoute) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.trackID == b.trackID && a.album == b.album && a.artist == b.artist && a.artists == b.artists
    }

    var body: some View {
        let canJump = MusicService.of(trackID: trackID) != nil
        Menu {
            // メニューの行は、見出しの Label の次に置いた Text が2行目（小さい文字）になる
            Button { onShow(.albumOfTrack(trackID)) } label: {
                Label("アルバムへ移動", systemImage: "square.stack")
                if let album { Text(album) }
            }
            ForEach(artists) { artist in
                Button { onShow(.artist(artist)) } label: {
                    Label("アーティストへ移動", systemImage: "music.microphone")
                    Text(artist.name)
                }
            }
        } label: {
            Text(artist)
                .font(font)
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .disabled(!canJump)
        .accessibilityHint("アルバム・アーティストへ移動")
    }
}

/// 「…」のメニュー。ミュージックアプリと同じく、いちばん上にお気に入り・共有を横に並べ、その下にアーティストを見る・
/// Spotify で開く。中身が同じ間は描き直さない（`Equatable`。操作の処理は比べない）
private struct PlayerMoreMenu: View, Equatable {
    let trackID: String
    let title: String
    let artist: String
    let isSaved: Bool?
    let canControl: Bool
    let artists: [SpotifyArtistRef]
    let onToggleSaved: () -> Void
    let onShowArtist: (SpotifyArtistRef) -> Void
    let onOpenSpotify: () -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.trackID == b.trackID && a.title == b.title && a.artist == b.artist && a.isSaved == b.isSaved
            && a.canControl == b.canControl && a.artists == b.artists
    }

    var body: some View {
        let url = MusicLinks.trackURL(trackID)
        // Apple Music には、曲をお気に入りにする公開の仕組みがないので出さない
        let canSave = MusicService.of(trackID: trackID) != .appleMusic
        Menu {
            ControlGroup {
                if canSave {
                    Button(action: onToggleSaved) {
                        Label(isSaved == true ? "お気に入りから外す" : "お気に入りに追加",
                              systemImage: isSaved == true ? "star.fill" : "star")
                    }
                    .disabled(!canControl || isSaved == nil)
                }
                if let url {
                    ShareLink(item: url, subject: Text(title), message: Text("\(title) - \(artist)")) {
                        Label("共有", systemImage: "square.and.arrow.up")
                    }
                }
            }
            if url != nil {
                Section {
                    // アーティストのページ（共演なら1人ずつ）
                    ForEach(artists) { artist in
                        Button { onShowArtist(artist) } label: {
                            Label(artists.count > 1 ? "\(artist.name)を見る" : "アーティストを見る",
                                  systemImage: "music.microphone")
                        }
                    }
                    Button(action: onOpenSpotify) {
                        // メニューは記号を元の大きさで描いて縮めるので、大きな PDF のままだと縁がぎざぎざになる。
                        // メニューの記号の大きさに描き直したものを使う
                        Label { Text(MusicLinks.openLabel(trackID)) } icon: { Image(uiImage: MusicLinks.menuIcon(trackID)) }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        // 上に開いても、並びを入れ替えない（お気に入り・共有がいちばん上）
        .menuOrder(.fixed)
        .sensoryFeedback(.success, trigger: isSaved == true) { _, new in new }
        .accessibilityLabel("その他")
    }
}

private struct RefreshKey: Hashable {
    let trackID: String?
    let canControl: Bool
}

/// ジャケットを大きくぼかした背景。ゆっくり回して動きを出す（ミュージックアプリと同じ雰囲気）
private struct ArtworkBackdrop: View {
    let url: URL?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 大きく描いた画像は重ねるだけにして、背景の大きさは画面に合わせる
        // （画像の大きさで背景が広がると、横向きで画面より高くなって中身が上にずれる）
        Color(white: 0.12)
            .overlay {
                SpinningBlur(url: url, spins: !reduceMotion)
                    .id(url)
                    .transition(.opacity)
            }
        // 白い文字が読めるよう暗くする（ミュージックアプリのアルバム画面と同じく、下ほど暗い）
            .overlay {
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
        .animation(.easeInOut(duration: 0.8), value: url)
        .ignoresSafeArea()
        .clipped()
        .accessibilityHidden(true)
    }
}

/// ぼかしたジャケットをゆっくり回す（1周90秒）。
/// ぼかしは小さい画像にかけて1枚の絵にまとめ（drawingGroup）、それを大きく引き伸ばして回す。
/// 大きい画像に毎フレームぼかしをかけ直すと重い（見た目はどのみち大きくぼけるので変わらない）。
/// 回す動きは毎フレーム描き直さず、描画の仕組みに任せる
private struct SpinningBlur: View {
    let url: URL?
    let spins: Bool
    @State private var angle: Double = 0

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Color(white: 0.2)
        }
        .frame(width: 240, height: 240)
        .clipped()
        .blur(radius: 19)
        .saturation(1.5)
        .drawingGroup()
        .scaleEffect(6)
        .rotationEffect(.degrees(angle))
        .onAppear {
            guard spins else { return }
            withAnimation(.linear(duration: 90).repeatForever(autoreverses: false)) { angle = 360 }
        }
    }
}

/// 押している間、ボタンの後ろに丸い明かりを出して少し縮める（ミュージックアプリの再生ボタンと同じ）
private struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(.white.opacity(configuration.isPressed ? 0.16 : 0)))
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// 端末の音量。ミュージックアプリと同じく、つまみのない細いバーを指でなぞって変える。
/// iOS の音量バー（MPVolumeView）は自分でスライダーを並べ直して高さがずれるので、見た目は自前で描き、
/// 実際の音量の変更だけを見えない MPVolumeView のスライダー経由で行う（公開の方法では音量を変えられないため）。
/// 本体のボタンで音量を変えたときも、バーが追いかける
private struct VolumeSlider: View {
    @State private var volume = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var isDragging = false
    @State private var observation: NSKeyValueObservation?
    @State private var bridge = VolumeBridge()

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill").font(.caption)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(isDragging ? 0.95 : 0.75))
                        .frame(width: geo.size.width * volume)
                }
                .frame(height: isDragging ? 10 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let new = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
                        volume = new
                        bridge.set(Float(new))
                    }
                    .onEnded { _ in isDragging = false })
            }
            Image(systemName: "speaker.wave.3.fill").font(.caption)
        }
        .foregroundStyle(.white.opacity(0.55))
        .animation(.snappy(duration: 0.2), value: isDragging)
        .background { VolumeBridgeView(bridge: bridge).frame(width: 1, height: 1).opacity(0.01) }
        .accessibilityElement()
        .accessibilityLabel("音量")
        .accessibilityValue("\(Int(volume * 100))%")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.0625 : -0.0625
            volume = min(max(volume + step, 0), 1)
            bridge.set(Float(volume))
        }
        .onAppear {
            // 音量の変化を受け取るには音声を有効にする必要がある。既定の設定（soloAmbient）のまま有効にすると、
            // Spotify などほかのアプリの再生が止まるので、ほかのアプリと一緒に鳴らす設定にしてから有効にする。
            // このアプリ自身は音を出さない
            // アプリの中の Apple Music のプレイヤーも、この設定なら止まらない（既定の設定のまま有効にすると止まる）
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true, options: [])
            volume = Double(AVAudioSession.sharedInstance().outputVolume)
            observation = AVAudioSession.sharedInstance().observe(\.outputVolume) { session, _ in
                let value = Double(session.outputVolume)
                Task { @MainActor in if !isDragging { withAnimation(.snappy) { volume = value } } }
            }
        }
        .onDisappear { observation = nil }
    }
}

/// 見えない MPVolumeView のスライダーで音量を変える
@MainActor
private final class VolumeBridge {
    weak var view: MPVolumeView?

    func set(_ value: Float) {
        guard let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(value, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

private struct VolumeBridgeView: UIViewRepresentable {
    let bridge: VolumeBridge

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.isUserInteractionEnabled = false
        bridge.view = view
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        bridge.view = uiView
    }
}

/// AirPlay の出力先の選択
/// ジャケットを上に縮めて出す一覧
/// 「次に再生」の行。押している間だけ薄く光らせる（ミュージックアプリの行と同じ）
private struct QueueRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.12 : 0))
                    .padding(.horizontal, -8)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private enum Panel {
    case queue
    case lyrics
}

private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor.white.withAlphaComponent(0.8)
        view.activeTintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// ジャケットの外側を補う、反転させて少しぼかしたジャケット。
/// 上下・左右に1枚ずつ置き、ジャケットから離れるほど薄くして背景（ぼかしたジャケット）に溶かす
private struct ReflectedArtwork: View {
    enum Part {
        /// ジャケットの外側（上下・左右の反転）
        case surround
        /// ジャケットの下の方に重ねる、ぼかしたジャケット（歌詞の辺りからぼかしが始まる）
        case bottomBlur
    }

    let url: URL?
    let side: CGFloat
    var part: Part = .surround

    /// ジャケットの下の方でぼかしが始まる高さ（一辺に対する割合）と、下の端でのぼかしの強さ
    private let bottomBlurStart: CGFloat = 0.68
    private let bottomBlurRadius: CGFloat = 14

    /// 4枚とも同じ画像なので、自分で1回だけ読む（AsyncImage を並べると読み込まれないことがある）
    @State private var image: UIImage?

    /// 補いを見せる長さ（ジャケットの一辺に対する割合）。これより先は背景
    private let reach: CGFloat = 0.55
    /// 下の補いを見せる長さ。曲名の辺りまで（シークバーまで伸ばすと、明るいジャケットで白い曲名が読めなくなる）。
    /// 曲名に掛かる終わりの方はごく薄い
    private let bottomReach: CGFloat = 0.2
    /// 上の補いのくっきりした所の長さ。状態バーの時刻の辺りまで（その上はぼかしたもの）
    private let topSharpReach: CGFloat = 0.08

    var body: some View {
        ZStack {
            switch part {
            case .surround: surround
            case .bottomBlur: bottomBlur
            }
        }
        .frame(width: side, height: side)
        .opacity(image == nil ? 0 : 1)
        .animation(.easeOut(duration: 0.3), value: image == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url, let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            image = UIImage(data: data)
        }
    }

    private var surround: some View {
        ZStack {
            // 上（下端がジャケットに接する）。くっきりした所は状態バーの時刻の辺りまでにして、その上はぼかす
            mirror(flipX: false, flipY: true, edge: .bottom, sharpReach: topSharpReach)
                .offset(y: -side)
            // 下（上端がジャケットに接する）。ジャケットの下の方がもうぼけているので、接する所からぼかしたもの。
            // 曲名の辺りで切り、その先はぼかした背景の色のグラデーションにする
            flipped(flipX: false, flipY: true)
                .blur(radius: bottomBlurRadius, opaque: true)
                .mask { fade(from: .top, stops: Self.easedFade(over: bottomReach)) }
                .offset(y: side)
            mirror(flipX: true, flipY: false, edge: .trailing) // 左
                .offset(x: -side)
            mirror(flipX: true, flipY: false, edge: .leading)  // 右
                .offset(x: side)
        }
    }

    /// 下の方ほど強くぼけて見えるよう、ぼかしたジャケットを下から少しずつ重ねる
    private var bottomBlur: some View {
        flipped(flipX: false, flipY: false)
            .blur(radius: bottomBlurRadius, opaque: true)
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: bottomBlurStart),
                    .init(color: .black.opacity(0.6), location: bottomBlurStart + (1 - bottomBlurStart) * 0.45),
                    .init(color: .black, location: 0.97),
                ], startPoint: .top, endPoint: .bottom)
            }
    }

    /// edge はジャケットに接する辺。接する所は反転したそのままの模様（ジャケットと継ぎ目なくつながる）で、
    /// 離れるほどぼかしを強め、薄くして背景に溶かす
    private func mirror(flipX: Bool, flipY: Bool, edge: Edge, sharpReach: CGFloat? = nil) -> some View {
        let sharp = sharpReach ?? reach * 0.3
        return ZStack {
            // 遠く: よくぼかしたもの
            flipped(flipX: flipX, flipY: flipY)
                .blur(radius: 14, opaque: true)
                .mask { fade(from: edge, stops: [(0, 1), (reach * 0.35, 0.85), (reach * 0.75, 0.35), (reach, 0)]) }
            // 近く: ぼかさないもの。接する所だけ見せて、すぐ遠くのものへ移る
            flipped(flipX: flipX, flipY: flipY)
                .mask { fade(from: edge, stops: [(0, 1), (sharp * 0.3, 0.7), (sharp, 0)]) }
        }
    }

    private func flipped(flipX: Bool, flipY: Bool) -> some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .scaleEffect(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
    }

    /// 接する所から少しずつ薄くなり、途中で一番速く薄くなって、終わりはゆっくり消える（境目が見えないように）。
    /// 細かく区切った滑らかな曲線（smootherstep）にする。直線で数点つなぐと、折れた所が帯に見える
    static func easedFade(over reach: CGFloat, steps: Int = 16) -> [(CGFloat, Double)] {
        (0...steps).map { k in
            let t = Double(k) / Double(steps)
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            return (reach * CGFloat(t), 1 - eased)
        }
    }

    private func fade(from edge: Edge, stops: [(CGFloat, Double)]) -> some View {
        let (start, end): (UnitPoint, UnitPoint) = switch edge {
        case .top: (.top, .bottom)
        case .bottom: (.bottom, .top)
        case .leading: (.leading, .trailing)
        case .trailing: (.trailing, .leading)
        }
        return LinearGradient(stops: stops.map { .init(color: .black.opacity($0.1), location: $0.0) },
                              startPoint: start, endPoint: end)
    }
}
