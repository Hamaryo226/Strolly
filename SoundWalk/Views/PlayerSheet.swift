import AVKit
import MediaPlayer
import SoundWalkCore
import SwiftUI

/// 再生中のバーをタップすると開くプレイヤー。iOS のミュージックアプリの「再生中」画面と同じ作り。
///
/// - 背景はジャケットを大きくぼかしてゆっくり動かす。文字とボタンは白
/// - 大きなジャケット（一時停止中は縮む）、曲名・アーティスト、「…」メニュー（共有・ミュージックで開く）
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 閉じる。環境の dismiss ではなく、出している側のフラグを戻して閉じる（「…」のメニューや
    /// キュー・歌詞の切り替えの最中に dismiss を呼ぶと、メニューのほうだけが閉じて、プレイヤーが
    /// 見えないまま残ることがある。出している側から閉じれば、上に重なったメニューもまとめて閉じる）
    var onClose: () -> Void = {}
    /// 曲名・アーティスト名をタップしたとき（プレイヤーを閉じて、アルバム・アーティストのページへ移る）
    var onShow: (MusicRoute) -> Void = { _ in }

    @State private var canControl = true
    @State private var isBusy = false
    /// 操作のボタンを押した回数（押したときの手応えに使う）
    @State private var transportTaps = 0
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
    @State private var artists: [ArtistRef] = []
    /// 今鳴らしている機器の名前（AirPlay のアイコンの下に出す）
    @State private var deviceName: String?
    /// 下に引いて閉じるときの引いた量
    @State private var dragOffset: CGFloat = 0
    /// 横向きでジャケットをタップしたときの没入表示（真ん中に高さいっぱいのジャケット、左右は反転の補い）
    @State private var landscapeImmersive = false

    private var coordinator: RecordingCoordinator { model.coordinator }
    #if DEBUG
    @State private var appearanceNow: NowPlaying?
    @State private var appearanceSnapshot: PlaybackSnapshot?
    #endif
    private var now: NowPlaying? {
        #if DEBUG
        if DemoSettings.isPlayerAppearanceDemo { return appearanceNow }
        #endif
        return coordinator.nowPlaying
    }
    /// 今の曲のテンポ（背景を拍に合わせて動かす）
    @State private var tempo: SongTempo?
    @AppStorage(ResearchMusicSettings.motionKey) private var usesResearchMotion = false
    @AppStorage(ResearchMusicSettings.lyricsKey) private var usesResearchLyrics = false
    @AppStorage(ResearchMusicSettings.revisionKey) private var researchRevision = 0
    @State private var motionArtwork: (trackID: String, url: URL)?
    @State private var artworkPlayback = PlayerArtworkPlayback()
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var artworkVideoURL: URL? {
        guard ResearchMusicSettings.motionEnabled, motionArtwork?.trackID == now?.track.id else { return nil }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--player-artwork-static") { return nil }
        #endif
        return motionArtwork?.url
    }

    private var artworkPlaybackKey: ArtworkPlaybackKey {
        ArtworkPlaybackKey(trackID: now?.track.id ?? "", url: artworkVideoURL,
                           playing: now.map(shownPlaying) ?? false,
                           active: scenePhase == .active && !reduceMotion && !lowPower)
    }

    /// 切り替えた直後の描画にも、前の曲・前の設定のフレームを持ち越さない。
    private var currentArtworkPlayback: PlayerArtworkPlayback? {
        let key = artworkPlaybackKey
        guard key.active, artworkPlayback.trackID == key.trackID, artworkPlayback.movieURL == key.url else { return nil }
        return artworkPlayback
    }

    var body: some View {
        // 安全領域の大きさを測ってから、画面全体（状態バーやホームインジケータの裏まで）に広げる
        GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let fullHeight = geo.size.height + safeTop + safeBottom
            // 横向きでは左右にも安全領域がある。その裏まで広げる
            let fullWidth = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
            ZStack(alignment: .top) {
                ArtworkBackdrop(url: now?.track.artworkURL, playback: currentArtworkPlayback, tempo: tempo,
                                isPlaying: (now.map(shownPlaying) ?? false) && scenePhase == .active && !lowPower,
                                positionMs: { currentMs(at: Date(), duration: max(now?.track.durationMs ?? 1, 1)) })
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
        .task { await refreshPermissions() }
        #if DEBUG
        .task {
            guard DemoSettings.isPlayerAppearanceDemo else { return }
            // 表示だけの時計。RecordingCoordinatorを起動せず、位置や再生履歴を保存しない。
            var tracker = PlaybackTracker(recordingStartedAt: .now)
            while !Task.isCancelled {
                let snapshot = DemoPlayer.shared.snapshot()
                _ = tracker.ingest(snapshot)
                appearanceSnapshot = snapshot
                appearanceNow = tracker.nowPlaying
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .task(id: appearanceNow != nil) {
            guard DemoSettings.isPlayerAppearanceDemo, appearanceNow != nil else { return }
            // フルスクリーン表示の遷移が終わってから、比較用の向きを要求する。
            // 遷移中だと以前の画面の向きが復元され、画面サイズと向きが食い違うことがある。
            let arguments = ProcessInfo.processInfo.arguments
            let orientation: UIInterfaceOrientationMask? = arguments.contains("--player-appearance-portrait") ? .portrait
                : (arguments.contains("--player-appearance-landscape") ? .landscapeLeft : nil)
            guard let orientation else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
        }
        #endif
        .task(id: artworkPlaybackKey) {
            let key = artworkPlaybackKey
            artworkPlayback.configure(trackID: key.trackID, videoURL: key.active ? key.url : nil, isPlaying: key.playing)
        }
        .onDisappear { artworkPlayback.stop() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        // 許可の確認が終わったあと・曲が変わったときに、キューを取り直す
        .task(id: RefreshKey(trackID: now?.track.id, canControl: canControl)) {
            await refreshQueue()
        }
        .task(id: "\(now?.track.id ?? ""):lyrics:\(usesResearchLyrics):\(researchRevision)") { await refreshLyrics() }
        .task(id: "\(now?.track.id ?? ""):motion:\(usesResearchMotion):\(researchRevision)") {
            motionArtwork = nil
            #if DEBUG
            guard usesResearchMotion, let id = now?.track.id else { return }
            let video = await ResearchMusicClient.shared.motionArtwork(trackID: id)
            guard !Task.isCancelled, id == now?.track.id else { return }
            if let video { motionArtwork = (id, video) }
            #endif
        }
        .task(id: now?.track.id) {
            tempo = nil
            guard let track = now?.track else { return }
            let found = await SongTempoStore.shared.tempo(for: track)
            if !Task.isCancelled, track.id == now?.track.id { tempo = found }
        }
        .task(id: now?.track.id) {
            artists = []
            guard let id = now?.track.id else { return }
            // アルバムのページも先に読んでおく（曲名・アーティスト名のメニューから移ったとき、すぐ出せるように）
            AppleMusicCatalog.shared.prefetchAlbum(forTrack: id)
            let links = await model.artists(ofTrack: id)
            guard !Task.isCancelled, id == now?.track.id else { return }
            artists = links
            AppleMusicCatalog.shared.prefetchArtists(links.map(\.id))
        }
        // 開いている間は、鳴らしている機器を時々取り直す（曲が変わったときもすぐ取り直す）
        .task(id: now?.track.id) {
            while !Task.isCancelled {
                await refreshDevice()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        // 「次に再生」を閉じたら、反転の補いのフェード（decorationFade）が終わってから歌詞を出す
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
                                       description: Text("ミュージックアプリで曲を再生すると、ここで操作できます。"))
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
        let paused = !shownPlaying(now)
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
                        playerArtwork(now, side: side, cornerRadius: 10)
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
        let paused = !shownPlaying(now)
        let url = now.track.artworkURL
        return ZStack {
            ZStack {
                ReflectedArtwork(url: url, side: side, playback: currentArtworkPlayback)
                    .opacity(paused ? 0 : 1)
                playerArtwork(now, side: side, cornerRadius: paused ? 14 / 0.8 : 0)
                    .overlay {
                        ReflectedArtwork(url: url, side: side, part: .landscapeBlend, playback: currentArtworkPlayback)
                        .opacity(paused ? 0 : 1)
                    }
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
        let paused = !shownPlaying(now)
        let url = now.track.artworkURL
        return ZStack {
            ReflectedArtwork(url: url, side: side, playback: currentArtworkPlayback)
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
        let paused = !shownPlaying(now)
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
        return playerArtwork(now, side: side, cornerRadius: radius)
            .overlay {
                // 上端と歌詞の辺りを、外側と同じ連続したぼかし面へ滑らかにつなぐ。
                ReflectedArtwork(url: url, side: side, part: .portraitBlend, playback: currentArtworkPlayback)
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

    /// 曲が切り替わった直後には、前の曲の動画を表示しない。
    private func playerArtwork(_ now: NowPlaying, side: CGFloat, cornerRadius: CGFloat) -> some View {
        PlayerArtwork(url: now.track.artworkURL, playback: currentArtworkPlayback, side: side, cornerRadius: cornerRadius)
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
    /// 中身（曲・アーティスト・操作できるか）が変わったときだけ描き直す。
    /// 開いている間にメニューを描き直すと、中の並びがちらつく
    private func moreMenu(_ now: NowPlaying) -> some View {
        PlayerMoreMenu(trackID: now.track.id, title: now.track.title, artist: now.track.artist,
                       canControl: canControl, artists: artists, isSharing: ListenTogether.shared.isActive,
                       onShowArtist: { onShow(.artist($0)) },
                       onOpenInMusic: { openInMusic(now.track.id) },
                       onSharePlay: {
                           Task {
                               if ListenTogether.shared.isActive {
                                   ListenTogether.shared.end()
                               } else if let message = await ListenTogether.shared.start() {
                                   TopBanner.shared.error(message)
                               }
                           }
                       })
            .equatable()
    }

    private func openInMusic(_ trackID: String) {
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
                // 今鳴っている音の形式（ミュージックアプリと同じく、時間の真ん中に Dolby Atmos・ロスレス）
                .overlay {
                    if MusicLinks.isCatalogID(now.track.id), let badge = AppleMusicCatalog.shared.playingAudioBadge {
                        AudioBadgeLabel(badge: badge, opacity: 0.55)
                    }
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
        #if DEBUG
        if DemoSettings.isPlayerAppearanceDemo, let snapshot = appearanceSnapshot {
            let elapsed = snapshot.isPlaying ? Int(date.timeIntervalSince(snapshot.observedAt) * 1000) : 0
            return min(max(snapshot.progressMs + elapsed, 0), duration)
        }
        #endif
        // Apple Music は、プレイヤーから直に読む
        if let id = now?.track.id, MusicLinks.isCatalogID(id),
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
            controlButton(shownPlaying(now) ? "pause.fill" : "play.fill",
                          label: shownPlaying(now) ? "一時停止" : "再生", size: 44) {
                shownPlaying(now) ? .pause : .play
            }
            Spacer()
            controlButton("forward.fill", label: "次の曲", size: 30) { .next }
        }
        .padding(.horizontal, 22)
        .disabled(!canControl)
        .opacity(canControl ? 1 : 0.4)
        .sensoryFeedback(.impact(weight: .light), trigger: transportTaps)
    }

    private func controlButton(_ symbol: String, label: String, size: CGFloat,
                               command: @escaping () -> PlayerCommand) -> some View {
        Button {
            transportTaps += 1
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
        // 「次に再生」は開くたびに取り直す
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
                        .font(.system(.headline, design: .default).weight(.bold))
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
                Text("曲を操作するには、ミュージックへのアクセスを許可してください。")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                if model.musicAccessStatus == .notDetermined {
                    Button("アクセスを許可") {
                        Task {
                            await model.requestMusicAccess()
                            await refreshPermissions()
                        }
                    }
                    .glassProminentButton()
                } else {
                    Button("設定を開く") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .glassProminentButton()
                }
            }
            .padding(.top, 12)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    // MARK: - 操作

    private func refreshPermissions() async {
        canControl = await model.canControlPlayback()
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
            await LyricsPrefetch.upcoming(after: track, model: model)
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
        // 次の曲の歌詞も先に探しておく
        await LyricsPrefetch.upcoming(after: track, model: model)
    }

    private func refreshDevice() async {
        guard now != nil, let name = try? await model.playbackDeviceName() else { return }
        guard !Task.isCancelled else { return }
        deviceName = name
    }

    /// 並びをすぐ出し（ジャケットは覚えている分だけ）、ジャケットまで読めたら差し替える
    private func refreshQueue() async {
        guard now != nil else { return }
        queue = model.queueNow()
        if let tracks = try? await model.queue(), !Task.isCancelled { queue = tracks }
    }

    /// 再生中として見せるか（押した直後は押した方）
    private func shownPlaying(_ now: NowPlaying) -> Bool { model.playingOverride ?? now.isPlaying }

    private func perform(_ command: PlayerCommand) {
        model.queuePlayerCommand(command)
    }

    /// 「次に再生」の曲を再生する。終わったら並びを取り直す
    private func playQueueItem(at index: Int) {
        isBusy = true
        // 押した曲より前の曲は、待たずに一覧から外しておく（送り終えたら並びを取り直す）
        queue.removeFirst(min(index, queue.count))
        pendingQueueIndex = 0
        Task {
            defer {
                isBusy = false
                pendingQueueIndex = nil
            }
            do {
                try await model.playQueueItem(at: index)
            } catch {
                TopBanner.shared.report(error)
            }
            await refreshQueue()
        }
    }

    static func message(for error: Error) -> String {
        AppleMusicError.message(for: error) ?? error.localizedDescription
    }
}

/// アーティスト名をタップしたときのメニュー（ミュージックアプリと同じ）。「アルバムへ移動」（下にアルバム名）と、
/// 「アーティストへ移動」（下にアーティスト名。共演なら1人ずつ）。中身が同じ間は描き直さない（開いている間のちらつきを防ぐ）
private struct PlayerJumpMenu: View, Equatable {
    let trackID: String
    let album: String?
    let artist: String
    let artists: [ArtistRef]
    let font: Font
    let onShow: (MusicRoute) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.trackID == b.trackID && a.album == b.album && a.artist == b.artist && a.artists == b.artists
    }

    var body: some View {
        let canJump = MusicLinks.isCatalogID(trackID)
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

/// 「…」のメニュー。いちばん上に共有、その下にアーティストを見る・ミュージックで開く。
/// 中身が同じ間は描き直さない（`Equatable`。操作の処理は比べない）
private struct PlayerMoreMenu: View, Equatable {
    let trackID: String
    let title: String
    let artist: String
    let canControl: Bool
    let artists: [ArtistRef]
    /// SharePlay の最中か
    var isSharing = false
    let onShowArtist: (ArtistRef) -> Void
    let onOpenInMusic: () -> Void
    var onSharePlay: () -> Void = {}

    static func == (a: Self, b: Self) -> Bool {
        a.trackID == b.trackID && a.title == b.title && a.artist == b.artist
            && a.canControl == b.canControl && a.artists == b.artists && a.isSharing == b.isSharing
    }

    var body: some View {
        let url = MusicLinks.trackURL(trackID)
        Menu {
            ControlGroup {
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
                    Button(action: onOpenInMusic) {
                        // メニューは記号を元の大きさで描いて縮めるので、大きな PDF のままだと縁がぎざぎざになる。
                        // メニューの記号の大きさに描き直したものを使う
                        Label { Text(MusicLinks.openLabel(trackID)) } icon: { Image(uiImage: MusicLinks.menuIcon(trackID)) }
                    }
                }
                // FaceTime の相手と一緒に聴く
                if canControl {
                    Section {
                        Button(action: onSharePlay) {
                            Label(isSharing ? "SharePlay を終える" : "SharePlay で一緒に聴く", systemImage: "shareplay")
                        }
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
        // 上に開いても、並びを入れ替えない（共有がいちばん上）
        .menuOrder(.fixed)
        .accessibilityLabel("その他")
    }
}

private struct RefreshKey: Hashable {
    let trackID: String?
    let canControl: Bool
}

private struct ArtworkPlaybackKey: Hashable {
    let trackID: String
    let url: URL?
    let playing: Bool
    let active: Bool
}

/// ジャケットを大きくぼかした背景。ゆっくり回して動きを出す（ミュージックアプリと同じ雰囲気）。
/// 再生中は曲のテンポ（`SongTempo`）に合わせて、拍ごとに明るく光り、流れる速さも拍に合わせて変わる
private struct ArtworkBackdrop: View {
    let url: URL?
    let playback: PlayerArtworkPlayback?
    var tempo: SongTempo?
    var isPlaying = false
    /// 今の再生位置（ミリ秒）。拍の位置をここから決める（シーク・一時停止しても拍がずれない）
    var positionMs: () -> Int = { 0 }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 大きく描いた画像は重ねるだけにして、背景の大きさは画面に合わせる
        // （画像の大きさで背景が広がると、横向きで画面より高くなって中身が上にずれる）
        Color(white: 0.12)
            .overlay {
                Group {
                    if let playback, playback.isMotionReady {
                        PlayerArtworkAmbient(playback: playback)
                    } else if let tempo, !reduceMotion {
                        BeatBlur(url: url, tempo: tempo, isPlaying: isPlaying, positionMs: positionMs)
                    } else {
                        SpinningBlur(url: url, spins: isPlaying && !reduceMotion)
                    }
                }
                .id(url)
                .transition(.opacity)
            }
        // 白い文字が読めるよう暗くする（ミュージックアプリのアルバム画面と同じく、下ほど暗い）
            .overlay {
                LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            }
        .animation(.easeInOut(duration: 0.8), value: url)
        .animation(.easeInOut(duration: 0.6), value: playback?.isMotionReady == true)
        .ignoresSafeArea()
        .clipped()
        .accessibilityHidden(true)
    }
}

/// 動画の今のフレームを小さくぼかして引き伸ばす。背景のために別の動画を再生しない。
private struct PlayerArtworkAmbient: View {
    let playback: PlayerArtworkPlayback

    var body: some View {
        PlayerArtworkFrame(playback: playback)
            .frame(width: 240, height: 240)
            .clipped()
            .blur(radius: 25)
            .saturation(1.18)
            .drawingGroup()
            .scaleEffect(6)
    }
}

/// ぼかしたジャケットをゆっくり回す（1周90秒）。
/// ぼかしは小さい画像にかけて1枚の絵にまとめ（drawingGroup）、それを大きく引き伸ばして回す。
/// 大きい画像に毎フレームぼかしをかけ直すと重い（見た目はどのみち大きくぼけるので変わらない）。
/// 回す動きは毎フレーム描き直さず、描画の仕組みに任せる
private struct SpinningBlur: View {
    let url: URL?
    let spins: Bool
    @State private var spin = SpinState()

    private final class SpinState {
        var angle: Double = 0
        var last: Date?
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !spins)) { context in
            BlurredArtwork(url: url)
                .rotationEffect(.degrees(angle(at: context.date)))
        }
        .onChange(of: spins) { spin.last = nil }
    }

    private func angle(at date: Date) -> Double {
        guard spins else { return spin.angle }
        defer { spin.last = date }
        if let last = spin.last { spin.angle += min(date.timeIntervalSince(last), 0.1) * 4 }
        return spin.angle
    }
}

/// 小さい画像にぼかしをかけて1枚の絵にまとめ、大きく引き伸ばしたもの
private struct BlurredArtwork: View {
    let url: URL?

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
    }
}

/// 拍に合わせて動く背景。
/// - 拍の頭でぱっと明るくなり、次の拍までに元へ戻る（小節の頭＝4拍ごとは強め）
/// - 回る速さはテンポに比例し（110 BPM で1周90秒）、拍の頭で速まって次の拍までにゆるむ（流れが拍で押し出される）
/// テンポがジャンルからの目安のときは、拍とずれて見えにくいよう光り方を弱める。
/// ぼかした絵（drawingGroup）は描き直さず、毎フレーム変えるのは回転と明るさだけ。一時停止中は止める
private struct BeatBlur: View {
    let url: URL?
    let tempo: SongTempo
    let isPlaying: Bool
    let positionMs: () -> Int
    @State private var spin = SpinState()

    /// 回した角度（フレームの間の時間と、そのときの速さから足していく。速さが変わっても角度が跳ばない）
    private final class SpinState {
        var angle: Double = 0
        var last: Date?
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isPlaying)) { context in
            let pulse = isPlaying ? self.pulse() : 0
            BlurredArtwork(url: url)
                .rotationEffect(.degrees(angle(at: context.date, pulse: pulse)))
                .brightness(pulse * (tempo.isExact ? 0.16 : 0.1))
                .saturation(1 + pulse * 0.15)
        }
        .onChange(of: isPlaying) { spin.last = nil }
    }

    /// 拍の明るさ（拍の頭で1、次の拍までに0へ）
    private func pulse() -> Double {
        let beats = Double(positionMs()) / 1000 * tempo.bpm / 60
        guard beats >= 0 else { return 0 }
        let phase = beats - beats.rounded(.down)
        let accent = Int(beats) % 4 == 0 ? 1.0 : 0.6
        return exp(-phase * 6) * accent
    }

    private func angle(at date: Date, pulse: Double) -> Double {
        defer { spin.last = date }
        guard let last = spin.last else { return spin.angle }
        let dt = min(max(date.timeIntervalSince(last), 0), 0.1)
        // 1秒あたりの角度。ふだんは 0.7 倍まで落ち、拍の頭では 1.9 倍まで速まる
        let base = 4 * tempo.bpm / 110
        spin.angle = (spin.angle + base * (0.7 + 1.2 * pulse) * dt).truncatingRemainder(dividingBy: 360)
        return spin.angle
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
            // アプリの中の Apple Music のプレイヤーもほかのアプリの再生も止まるので、一緒に鳴らす設定にしてから有効にする
            // （裏で鳴らせる種類にしておく。`PlaybackAudioSession`）。このアプリ自身は音を出さない
            PlaybackAudioSession.configure()
            let session = AVAudioSession.sharedInstance()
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

/// 元画像と反射を先につなぎ、その面をぼかす。内外で同じ面を使い、端でぼけ方を変えない。
private struct ReflectedArtwork: View {
    enum Part {
        case surround
        case portraitBlend
        case landscapeBlend
    }

    let url: URL?
    let side: CGFloat
    var part: Part = .surround
    var playback: PlayerArtworkPlayback?

    @State private var image: UIImage?
    private var displayImage: UIImage? { playback?.isMotionReady == true ? playback?.motionFrame : image }
    private let blurRadius: CGFloat = 18
    private let reach: CGFloat = 0.55
    private let bottomReach: CGFloat = 0.2

    var body: some View {
        Group {
            switch part {
            case .surround:
                blurredPlane
                    .mask { envelope(before: reach, after: reach, horizontal: true) }
                    .mask { envelope(before: reach, after: bottomReach, horizontal: false) }
                    .frame(width: side, height: side)
            case .portraitBlend, .landscapeBlend:
                blurredPlane
                    .frame(width: side, height: side)
                    .clipped()
                    .mask { innerMask }
            }
        }
        .opacity(displayImage == nil ? 0 : 1)
        .animation(.easeOut(duration: 0.3), value: displayImage == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let found = await ArtworkCache.shared.image(url, pixels: ArtworkCache.bucket(forPoints: side))
            guard !Task.isCancelled else { return }
            image = found
        }
    }

    /// タイルを個別にぼかすと、それぞれの端で色が途切れる。角の反射も含めて一度合成してからぼかす。
    /// 補助面だけを小さくラスタライズし、動画フレーム更新時の巨大なオフスクリーン描画を避ける。
    private var blurredPlane: some View {
        let tileSide = min(side, 192)
        return VStack(spacing: 0) {
            ForEach(-1...1, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(-1...1, id: \.self) { column in
                        tile(size: tileSide, flipX: column != 0, flipY: row != 0)
                    }
                }
            }
        }
        .frame(width: tileSide * 3, height: tileSide * 3)
        .compositingGroup()
        .blur(radius: blurRadius * tileSide / side, opaque: true)
        .drawingGroup(opaque: true)
        .scaleEffect(side / tileSide)
        .frame(width: side * 3, height: side * 3)
    }

    private func tile(size: CGFloat, flipX: Bool, flipY: Bool) -> some View {
        Group {
            if let image = displayImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .scaleEffect(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
    }

    /// 境界の内側まで十分な幅で覆う。境界上は完全にぼけた同じ画素、中央へ向かって滑らかに鮮明に戻す。
    private var innerMask: some View {
        ZStack {
            if part == .portraitBlend {
                fade(from: .top, stops: Self.easedFade(over: 0.2))
            } else {
                fade(from: .leading, stops: Self.easedFade(over: 0.22))
                fade(from: .trailing, stops: Self.easedFade(over: 0.22))
            }
            fade(from: .bottom, stops: Self.easedFade(over: 0.32))
        }
    }

    /// 中央の1枚は不透明。外側へ出てから背景へ溶かすので、接合位置には透明度の段差もない。
    private func envelope(before: CGFloat, after: CGFloat, horizontal: Bool) -> some View {
        let beforeStops = Self.easedFade(over: before).reversed().map { distance, opacity in
            Gradient.Stop(color: .black.opacity(opacity), location: (1 - distance) / 3)
        }
        let afterStops = Self.easedFade(over: after).map { distance, opacity in
            Gradient.Stop(color: .black.opacity(opacity), location: (2 + distance) / 3)
        }
        return LinearGradient(stops: beforeStops + afterStops,
                              startPoint: horizontal ? .leading : .top,
                              endPoint: horizontal ? .trailing : .bottom)
    }

    /// 開始・終端とも勾配が0になるsmootherstep。ぼかしの切り替えが帯に見えないよう細かく補間する。
    static func easedFade(over reach: CGFloat, steps: Int = 32) -> [(CGFloat, Double)] {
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
