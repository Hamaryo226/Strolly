import AVKit
import MediaPlayer
import MusicKit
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
///   曲が変わったときは、ジャケットのガラスが広がりきる頃に、その1行がガラスごと下から浮かび上がる（`LyricEntrance`）
/// - 画面いっぱいに出し、下に引くと閉じる（引いている間は画面の角が丸くなって一緒に下がる）
///
/// 再生位置のバーは表示だけで動かせない（大きくシークした曲は記録しないルールなので、うっかり動かさないように）。
/// 画面いっぱいの歌詞で行をタップしたときだけ、その行へ移る（5秒より大きく移ると、その曲は記録されない）。
/// スキップした曲も最後まで聴いていないので記録されない
struct PlayerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(\.isLowPowerMode) private var lowPower
    /// 閉じる。環境の dismiss ではなく、出している側のフラグを戻して閉じる（「…」のメニューや
    /// キュー・歌詞の切り替えの最中に dismiss を呼ぶと、メニューのほうだけが閉じて、プレイヤーが
    /// 見えないまま残ることがある。出している側から閉じれば、上に重なったメニューもまとめて閉じる）
    var onClose: () -> Void = {}
    /// バーから広げて出したか（開く動きはシステムのズーム）。閉じる動きは、どちらでもこちらで付ける
    /// （ミュージックアプリと同じく、カードのまま下へ滑らせて閉じる。バーへ縮めて戻さない）
    var systemDismiss = false
    /// 曲名・アーティスト名をタップしたとき（プレイヤーを閉じて、アルバム・アーティストのページへ移る）
    var onShow: (MusicRoute) -> Void = { _ in }

    init(onClose: @escaping () -> Void = {}, systemDismiss: Bool = false, growOrigin: CGRect? = nil, onShow: @escaping (MusicRoute) -> Void = { _ in }) {
        self.onClose = onClose
        self.systemDismiss = systemDismiss
        self.onShow = onShow
        // バーから広げて出すときは、開いた時点のバーの枠から広げる（動きは UIKit 側で付ける）
        _presentation = State(initialValue: PlayerPresentation(growOrigin: systemDismiss ? (growOrigin ?? PlayerOrigin.frame) : nil))
    }

    @State private var presentation: PlayerPresentation
    @StateObject private var display = PlayerDisplayState()
    @Environment(\.displayScale) private var displayScale
    @State private var canControl = true
    @State private var isBusy = false
    /// 操作のボタンを押した回数（押したときの手応えに使う）
    @State private var transportTaps = 0
    /// ジャケットを上に縮めて出す一覧（「次に再生」か、画面いっぱいの歌詞）。nil ならジャケットを大きく出す
    @State private var panel: Panel?
    @State private var queue: Slice<PlaybackQueueRows>?
    @State private var queueSelectionRevision = 0
    /// 「次に再生」でタップして、再生しようとしている曲の位置
    @State private var pendingQueueID: String?
    /// 時刻付きの歌詞。見つからない曲・歌詞を出さない設定では nil
    @State private var lyrics: LyricPlaybackTimeline?
    /// 歌詞を探している間（まだ調べていない曲だけ）。その間は「歌詞を読み込み中」と出す
    @State private var isLoadingLyrics = false
    /// 歌詞を出すか。「次に再生」を開くとすぐ消し、閉じたときは反転の補いが出きってから出す
    @State private var lyricsShown = true
    /// 今の曲のアーティストのページ（「…」メニューに出す。曲が変わったら取り直す）
    /// 曲のアーティスト（名前と ID。共演なら複数）
    @State private var artists: [ArtistRef] = []
    /// 「…」のメニューの追加・お気に入り（今の曲がお気に入りかは、曲が変わったら読み直す）
    @State private var trackActions = TrackActions()
    @State private var showsAudioQuality = false
    /// 下に引いて閉じるときの引いた量と、バーから広がる進み。プレイヤー全体ではなく、カードの形だけが読む
    /// （引くたびにプレイヤー全体を描き直すと、速く弾いて閉じたときに動きが引っかかる）
    @State private var card = PlayerCardMotion()
    /// 下に引いて閉じる操作を、今の引き方で受けるか（引き始めに決める。描き直しは要らないので参照で持つ）
    @State private var dismissGate = DismissGate()
    /// 画面の高さ（閉じるときに、カードを画面の下まで滑らせる量）
    @State private var slideDistance: CGFloat = 1000
    /// 一覧を開いている間に、引いて閉じられる上の範囲（曲名のあたりまで）
    private static let panelDismissZone: CGFloat = 110
    /// 横向きでジャケットをタップしたときの没入表示（真ん中に高さいっぱいのジャケット、左右は反転の補い）
    @State private var landscapeImmersive = false
    /// 縦長の画面の中身の幅の上限（これより広い画面では、真ん中に寄せる）
    private static let maxColumnWidth: CGFloat = 560

    private var coordinator: RecordingCoordinator { model.coordinator }
    /// ジャケット以外（曲名・操作・反射・歌詞）を出すか。バーから広がって開くときは、システムが画面ごと
    /// 広げ・縮めるので、広がり始めから出し、閉じ終わるまで残す（ミュージックアプリと同じ）。
    /// 下から出すとき（視差効果を減らす）は、出しきってから出し、閉じ始めたら消す
    private var showsChrome: Bool { systemDismiss || presentation.isVisible }
    /// 反射・音量・AirPlay など、作るのに手間のかかる部品を作るか。
    /// バーから広がって開くときは、広がり始めてから作る（最初から作ると、タップしてから広がり始めるまでが遅れる）
    private var buildsChrome: Bool { systemDismiss ? presentation.hasStarted : presentation.hasAppeared }
    private var now: NowPlaying? {
        #if DEBUG
        if DemoSettings.isPlayerAppearanceDemo { return display.nowPlaying }
        #endif
        let live = coordinator.isRecording ? coordinator.nowPlaying : display.nowPlaying
        return savedPlayback == nil ? live : AppleMusicPlayback.shared.recoverableNowPlaying
    }
    private var savedPlayback: PlaybackResumeCheckpoint? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return nil }
        #endif
        return AppleMusicPlayback.shared.queue.recoverable
    }
    @AppStorage(AppleMusicWebSettings.motionKey) private var usesMotionArtwork = true
    @AppStorage(AppleMusicWebSettings.lyricsKey) private var usesAppleMusicLyrics = true
    @AppStorage(AppleMusicWebSettings.revisionKey) private var musicSettingsRevision = 0
    @State private var motionArtwork: (trackID: String, url: URL, revision: Int)?
    @State private var artworkPlayback = PlayerArtworkPlayback()
    /// ジャケットが別の曲のものに切り替わったこと（ガラスの動き `ArtworkGlassTransition` で前のジャケットから入れ替える）
    @State private var artworkChanges = ArtworkChangeTracker()
    /// ガラスの動きを終えた変化の時刻（動画のジャケットは、そのあとで再生を始める）
    @State private var glassFinishedAt: Date?
    /// 画面に出しているジャケット。次の曲のジャケットが読み終わるまで（最大 `artworkWait` 秒）は前の曲のまま待ち、
    /// 読み終わってからガラスの動き・歌詞の登場を始める（空の枠へガラスで入れ替えないように）
    @State private var shownArtwork: ShownArtwork?
    /// ジャケットを描いている大きさ（待つときに、同じ大きさの画像を読む。描き直しは起こさない）
    @State private var artworkPixels = ArtworkPixelsBox()
    static let artworkWait: Double = 3

    private var artworkVideoURL: URL? {
        guard presentation.hasAppeared, AppleMusicWebSettings.motionEnabled,
              motionArtwork?.trackID == now?.track.id, motionArtwork?.revision == musicSettingsRevision else { return nil }
        // 曲が変わったときのガラスの動きの間は、動画を始めない（上に重なって、ガラスが途中で消えてしまう）。
        // 動き終えてから読み込み、最初のコマから再生する
        if let now, isWaitingForArtwork(now)
            || artworkChanges.isTransitioning(identity: shown(now).identity, finished: glassFinishedAt) { return nil }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--player-artwork-static") { return nil }
        #endif
        return motionArtwork?.url
    }

    private var artworkPlaybackKey: ArtworkPlaybackKey {
        ArtworkPlaybackKey(trackID: now?.track.id ?? "", url: artworkVideoURL,
                           playing: presentation.isVisible && (now.map(shownPlaying) ?? false),
                           active: !showsPanel && scenePhase == .active && !reduceMotion && !lowPower)
    }

    /// 切り替えた直後の描画にも、前の曲・前の設定のフレームを持ち越さない。
    private var currentArtworkPlayback: PlayerArtworkPlayback? {
        let key = artworkPlaybackKey
        guard key.active, artworkPlayback.trackID == key.trackID, artworkPlayback.movieURL == key.url else { return nil }
        return artworkPlayback
    }

    var body: some View {
        let upcoming = upcomingQueueRequest
        let displayedQueue = panel == .queue ? upcoming : nil
        // 安全領域の大きさを測ってから、画面全体（状態バーやホームインジケータの裏まで）に広げる
        return GeometryReader { geo in
            let safeTop = geo.safeAreaInsets.top
            let safeBottom = geo.safeAreaInsets.bottom
            let fullHeight = geo.size.height + safeTop + safeBottom
            // 横向きでは左右にも安全領域がある。その裏まで広げる
            let fullWidth = geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing
            ZStack(alignment: .top) {
                ArtworkBackdrop(url: now.map { shown($0).url } ?? nil, playback: currentArtworkPlayback,
                                isPlaying: presentation.isVisible && (now.map(shownPlaying) ?? false) && scenePhase == .active)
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
                    // 広い縦長の画面（iPhone Duo の内側など）では、操作が横に伸びすぎないよう、真ん中の列に収める
                    content(width: min(geo.size.width, Self.maxColumnWidth), height: max(0, fullHeight - safeBottom - 8),
                            safeTop: safeTop)
                        .frame(width: fullWidth)
                }
            }
            .frame(width: fullWidth, height: fullHeight)
            // 縦向きに戻したら没入表示を終える（次に横向きにしたときは、ふつうの横向きから）
            .onChange(of: geo.size.width > geo.size.height) { _, landscape in
                if !landscape { landscapeImmersive = false }
            }
            // バーから広がる間は、バーの枠から画面いっぱいへ、カードを大きくしていく（システムのズームは使わない。
            // ズームは後ろの画面を縮めて暗くするので、ミュージックアプリと見た目が違う）
            .modifier(GrowFromBar(origin: nil, card: card, size: CGSize(width: fullWidth, height: fullHeight)))
            .ignoresSafeArea()
            .onChange(of: fullHeight, initial: true) { _, height in slideDistance = height }
        }

        .background { PlayerPresentationReader(presentation: presentation).allowsHitTesting(false) }
        // 引いて閉じる操作はいつもこちらで受ける。システムのズームの引いて閉じる動き（バーへ縮んで戻る）は止める
        .simultaneousGesture(dismissDrag)
        .interactiveDismissDisabled()
        .sheet(isPresented: $showsAudioQuality) {
            NavigationStack {
                AppleMusicAudioQualityView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("閉じる") { showsAudioQuality = false }
                        }
                    }
            }
        }

        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // メニューなど UIKit で出すものも暗い見た目にする（このプレイヤーの画面だけに効く）
        .preferredColorScheme(.dark)
        .animation(.snappy(duration: 0.35), value: lyrics)
        .animation(.snappy(duration: 0.35), value: isLoadingLyrics)
        .animation(.snappy(duration: 0.3), value: now?.track.id)
        .animation(.snappy(duration: 0.3), value: canControl)
        .task(id: presentation.isVisible) { if presentation.isVisible { await refreshPermissions() } }
        .task(id: displayPositionRequest) {
            guard let request = displayPositionRequest else { return }
            // 開いた直後は保存済みの位置で描き、表示が始まってから問い合わせる。
            await PlaybackDisplayClock.refreshWhileVisible(isPlaying: request.isPlaying) {
                AppleMusicCatalog.shared.refreshDisplayPosition(for: request.trackID)
            }
        }
        .task(id: displayPositionRequest?.trackID) {
            guard let trackID = displayPositionRequest?.trackID else { return }
            await AppleMusicCatalog.shared.observeAudioBadgeWhileVisible(for: trackID)
        }
        .task(id: "\(presentation.hasStarted)-\(scenePhase == .active)-\(coordinator.isRecording)") {
            guard presentation.hasStarted, scenePhase == .active, !coordinator.isRecording else { return }
            #if DEBUG
            if DemoSettings.isPlayerAppearanceDemo { return }
            #endif
            while !Task.isCancelled {
                var interval = Duration.seconds(2)
                let snapshot: PlaybackSnapshot
                #if DEBUG
                if DemoSettings.isPlaybackEnabled { snapshot = DemoPlayer.shared.snapshot(); interval = .milliseconds(250) }
                else {
                    guard AppleMusicCatalog.isAuthorized else { return }
                    snapshot = AppleMusicCatalog.shared.snapshot()
                }
                #else
                guard AppleMusicCatalog.isAuthorized else { return }
                snapshot = AppleMusicCatalog.shared.snapshot()
                #endif
                guard !Task.isCancelled else { return }
                display.update(snapshot)
                try? await Task.sleep(for: interval)
            }
        }
        .accessibilityAction(.escape) { onClose() }
        #if DEBUG
        .task {
            guard DemoSettings.isPlayerAppearanceDemo else { return }
            // 表示だけの時計。RecordingCoordinatorを起動せず、位置や再生履歴を保存しない。
            while !Task.isCancelled {
                display.update(DemoPlayer.shared.snapshot())
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .task(id: display.nowPlaying != nil) {
            guard DemoSettings.isPlayerAppearanceDemo, display.nowPlaying != nil else { return }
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
        // 次の曲のジャケットを読み終えてから、出すジャケットを切り替える（`shownArtwork`）
        .task(id: now.map(artworkIdentity)) { await followArtwork(now) }
        // ガラスの完了通知が届かなくても、通常表示に戻ったときに動画を再生できるようにする。
        .task(id: artworkChanges.lastChange) {
            guard let at = artworkChanges.lastChange else { return }
            try? await Task.sleep(for: .seconds(max(0, 4 - Date().timeIntervalSince(at))))
            if !Task.isCancelled, glassFinishedAt != at { glassFinishedAt = at }
        }
        .task(id: artworkPlaybackKey) {
            let key = artworkPlaybackKey
            artworkPlayback.configure(trackID: key.trackID, videoURL: key.active ? key.url : nil, isPlaying: key.playing)
        }
        .onDisappear {
            artworkPlayback.stop()
            // 引いて閉じたときの下げた分は、閉じ終わってから戻す（次に開いたときに下がったまま出ないように）
            card.offset = 0
        }
        .task(id: displayedQueue) {
            if let displayedQueue { refreshQueue(displayedQueue) }
            else if panel != .queue, !Task.isCancelled { queue = nil }
        }
        .task(id: upcoming) {
            if let upcoming { await prefetchQueueArtwork(upcoming) }
        }
        // 歌詞は開き始めから探す（覚えている曲なら、広がる間から今の1行を出す）
        .task(id: "\(now?.track.id ?? ""):lyrics:\(usesAppleMusicLyrics):\(musicSettingsRevision):\(presentation.isClosing)") {
            guard !presentation.isClosing else { return }
            await refreshLyrics()
        }
        .task(id: "\(now?.track.id ?? ""):motion:\(usesMotionArtwork):\(musicSettingsRevision):\(presentation.isVisible)") {
            guard presentation.isVisible else { return }
            if let motionArtwork, motionArtwork.trackID == now?.track.id,
               motionArtwork.revision == musicSettingsRevision, usesMotionArtwork { return }
            motionArtwork = nil
            guard usesMotionArtwork, let id = now?.track.id else { return }
            let video: URL?
            #if DEBUG
            if let fixture = DemoSettings.playerArtworkVideo { video = fixture }
            else { video = await AppleMusicWebClient.shared.motionArtwork(trackID: id) }
            #else
            video = await AppleMusicWebClient.shared.motionArtwork(trackID: id)
            #endif
            guard !Task.isCancelled, id == now?.track.id else { return }
            if let video { motionArtwork = (id, video, musicSettingsRevision) }
        }
        .task(id: "\(now?.track.id ?? ""):\(presentation.isVisible)") {
            guard presentation.isVisible else { return }
            artists = []
            guard let id = now?.track.id else { return }
            // アルバムのページも先に読んでおく（曲名・アーティスト名のメニューから移ったとき、すぐ出せるように）
            AppleMusicCatalog.shared.prefetchAlbum(forTrack: id)
            let links = await model.artists(ofTrack: id)
            guard !Task.isCancelled, id == now?.track.id else { return }
            artists = links
            AppleMusicCatalog.shared.prefetchArtists(links.map(\.id))
        }
        .refreshesTrackActions(trackActions, trackIDs: presentation.isVisible ? now.map { [$0.track.id] } : nil)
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
                    .opacity(showsChrome ? 1 : 0)
                    .animation(.easeOut(duration: 0.16), value: showsChrome)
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
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.12)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.08))))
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
                            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.14)),
                            removal: .opacity.animation(.easeIn(duration: 0.08))))
                    } else {
                        Color.clear.frame(height: heroSide)
                            .padding(.top, 10)
                        Spacer(minLength: 0)
                        titleRow(now)
                            .modifier(PlayerChromeVisibility(visible: showsChrome))
                            .padding(.top, 14)
                            .padding(.horizontal, 28)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.12)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.08))))
                    }
                    controlsBlock(now, compact: false)
                        .modifier(PlayerChromeVisibility(visible: showsChrome))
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
                        // 曲が変わったときはフェードせずに切り替える（ガラスの動きを重ねる）。一覧との切り替えはフェード
                        ZStack {
                            playerArtwork(now, side: side, cornerRadius: 10)
                                .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                                .scaleEffect(paused ? 0.88 : 1)
                                .overlay(alignment: .bottom) {
                                    lyricOverlay(now, hidden: !showsChrome)
                                        .padding(.bottom, 14)
                                }
                                // タップで没入表示（真ん中に大きなジャケット）
                                .contentShape(Rectangle())
                                .onTapGesture { landscapeImmersive = true }
                                .accessibilityAddTraits(.isButton)
                                .accessibilityHint("ジャケットを大きく表示")
                                .id(shown(now).identity)
                                .transition(.identity)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: side, height: side)
                .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
                .animation(.easeInOut(duration: 0.3), value: panel)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    titleRow(now)
                            .modifier(PlayerChromeVisibility(visible: showsChrome))
                    controlsBlock(now, compact: true)
                        .modifier(PlayerChromeVisibility(visible: showsChrome))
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
        let url = shown(now).url
        let loading = isWaitingForArtwork(now)
        return ZStack {
            ZStack {
                ReflectedArtwork(url: url, side: side, playback: currentArtworkPlayback, isLoading: loading,
                                 change: glassChange(now))
                    .opacity(paused ? 0 : 1)
                playerArtwork(now, side: side, cornerRadius: paused ? 14 / 0.8 : 0)
                    .overlay {
                        ReflectedArtwork(url: url, side: side, part: .landscapeBlend, playback: currentArtworkPlayback,
                                         isLoading: loading, change: glassChange(now))
                        .opacity(paused ? 0 : 1)
                    }
                    .shadow(color: .black.opacity(paused ? 0.35 : 0), radius: 24, y: 12)
                    .scaleEffect(paused ? 0.8 : 1)
            }
            .frame(width: side, height: side)
            .overlay(alignment: .bottom) {
                lyricOverlay(now, hidden: !showsChrome)
                    .padding(.horizontal, 24)
                    .padding(.bottom, paused ? side * 0.14 : 22)
            }
            .id(shown(now).identity)
            .transition(.identity)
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
        // 歌詞は常に、文字に沿った暗いガラスに載せる（明るいジャケットでも白い文字が溶けない）。
        // 後ろで重ねて歌う声は、本文のガラスの下に別の小さなガラスで出す（`LyricsLine` の chrome）
        let chrome = LyricChrome(horizontal: 16, vertical: 8, cornerRadius: 18)
        return ZStack {
            if let lyrics, lyricsShown, !hidden {
                LyricsLine(timeline: lyrics, isPlaying: now.isPlaying,
                           positionMs: { currentMs(at: Date(), duration: max(now.track.durationMs, 1)) },
                           chrome: chrome, playheadRevision: { lyricPlayheadRevision })
                    .transition(.opacity)
            } else if isLoadingLyrics, lyricsShown, !hidden {
                LyricsLoadingLabel()
                    .lyricChrome(chrome)
                    .transition(.opacity)
            }
        }
        .animation(.spring(duration: 0.45, bounce: 0), value: lyricsShown && !hidden)
        // 曲が変わったときは、ジャケットのガラスが広がりきる頃に、ガラスごと下から浮かび上がる
        .lyricEntrance(change: glassChange(now))
        .padding(.horizontal, 12)
        // 高さを縮められて文字が小さくならないように
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 取っ手の位置。Dynamic Island のすぐ下
    private func grabberTop(_ safeTop: CGFloat) -> CGFloat {
        max(10, safeTop - 6)
    }

    /// 下に引くと閉じる。
    /// 中の部品（「…」のメニューなど）を待たせないよう、中の操作と一緒に受ける（`simultaneousGesture`）。
    /// その代わり、引き始めが下向きのときだけ閉じる操作にする（シークバー・音量のなぞりや、音量を固定する上向きの動きでは動かさない）。
    /// 歌詞・「次に再生」を開いている間は、一覧のスクロールと重ならないよう、上の曲名のあたりから引いたときだけ
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if dismissGate.start != value.startLocation {
                    // 新しく引き始めた: 向きと場所で、閉じる操作にするか決める
                    dismissGate.start = value.startLocation
                    let downward = value.translation.height > abs(value.translation.width)
                    dismissGate.allowed = downward && (panel == nil || value.startLocation.y < Self.panelDismissZone)
                }
                guard dismissGate.allowed else { return }
                card.offset = max(0, value.translation.height)
            }
            .onEnded { value in
                defer { dismissGate.start = nil }
                guard dismissGate.allowed else { return }
                // 速く弾いたときは、少し引いただけでも閉じる（ミュージックアプリと同じ）
                let closes = value.translation.height > 140 || value.predictedEndTranslation.height > 300
                    || value.velocity.height > 600
                if closes {
                    let presentation = presentation
                    Task { @MainActor in
                        // 広がっている途中に引いたときは、開ききってから閉じる（途中では閉じる指示が効かない）
                        for _ in 0..<10 where !presentation.isVisible {
                            try? await Task.sleep(for: .seconds(0.1))
                        }
                        let dismissals = presentation.dismissals
                        // カードのまま画面の下まで滑らせてから、動きなしで閉じる（バーへ縮めて戻さない）。
                        // 離したときの速さを引き継ぐ
                        // ばねは終わり際にゆっくり近づくので、画面の下の端でカードが残って見える。
                        // 終わりがはっきりした減速の動きにして、長さは離したときの速さに合わせる
                        let remaining = max(slideDistance - card.offset, 1)
                        let speed = max(value.velocity.height, 1600)
                        let duration = min(max(Double(remaining / speed) * 1.6, 0.2), 0.4)
                        // 動かすのは UIKit の画面（Core Animation）。SwiftUI で動かすと毎コマ描き直してカクつく
                        await presentation.slideOut(by: remaining + 40, duration: duration)
                        // 閉じる知らせ（画面全体の描き直し）は、滑り終えてから出す。滑り始めに出すと、
                        // 速く弾いたときの動きと描き直しが重なって引っかかる
                        presentation.update(.closing)
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { onClose() }
                        // それでも閉じなかったとき（画面に残っている）は、下げた分を戻して見えるようにする。
                        // 下げたまま残ると、透明な画面が地図を覆い、バーを押しても反応しなくなる。
                        // 閉じ始めていたら戻さない（縮んでいく途中で描き直すと、動きが引っかかる）
                        try? await Task.sleep(for: .seconds(0.8))
                        guard presentation.dismissals == dismissals else { return }
                        presentation.resetHost()
                        withAnimation(.spring(duration: 0.4, bounce: 0.2)) { card.offset = 0 }
                        presentation.update(.visible)
                    }
                } else {
                    withAnimation(.spring(duration: 0.4, bounce: 0.2)) { card.offset = 0 }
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
            Group {
                // 音声の準備（音量を受け取る）は、開ききってから始める
                if buildsChrome { VolumeSlider(isActive: presentation.hasAppeared) }
                else { Color.clear }
            }
                .frame(height: 34)
                // 長押ししたときの案内を、上の再生ボタンより手前に出す
                .zIndex(1)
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("下にスワイプしてプレイヤーを閉じる")
            .accessibilityIdentifier("player.expanded.handle")
    }

    /// 大きいときの、ジャケットの周りの反転の補い（後ろ）と、下の方のぼかし・歌詞（前）。
    /// ジャケットの外側は、ジャケットを鏡のように反転させて少しぼかしたもので補い、その先で背景に溶かす。
    /// （外周をそのまま背景へ溶かすと、外周の色がにじんで潰れて見える曲があるため）
    /// 一時停止中は出さない（ジャケットは縮んで角丸のカードになる）
    private func heroDecoration(_ now: NowPlaying, side: CGFloat) -> some View {
        let paused = !shownPlaying(now)
        let url = shown(now).url
        return ZStack {
            if buildsChrome {
                ReflectedArtwork(url: url, side: side, playback: currentArtworkPlayback, isLoading: isWaitingForArtwork(now),
                                 change: glassChange(now))
                    .opacity(paused ? 0 : 1)
            }
        }
        .frame(width: side, height: side)
        .frame(maxWidth: .infinity)
        .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
        .id(shown(now).identity)
        .transition(.identity)
    }

    /// 反転の補い・ぼかしのフェード。開くときは短く先に、閉じるときはジャケットが戻ってから
    static func decorationFade(_ opening: Bool) -> Animation {
        opening ? .easeOut(duration: 0.08) : .easeIn(duration: 0.18).delay(0.24)
    }

    /// 閉じるときの反転の補いのフェードが終わるまでの時間（遅れ0.24秒＋0.18秒）
    static let decorationFadeEnd: Double = 0.42

    /// 一覧の開閉でジャケットが動くばね（短めにして、押してすぐ切り替わるように）
    static let panelSpring: Animation = .spring(duration: 0.36, bounce: 0.1)

    /// ジャケット本体。「次に再生」を開くと上の小さい位置へ、閉じると大きい位置へ動く。
    /// 大きいときは下の方をぼかして反転の補いへつなぎ、歌詞を重ねる
    private func movingArtwork(_ now: NowPlaying, heroSide: CGFloat, compactSide: CGFloat,
                               heroTop: CGFloat, compactTop: CGFloat, width: CGFloat) -> some View {
        let paused = !shownPlaying(now)
        let compact = showsPanel
        let url = shown(now).url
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
                if buildsChrome {
                ReflectedArtwork(url: url, side: side, part: .portraitBlend, playback: currentArtworkPlayback,
                                 isLoading: isWaitingForArtwork(now), change: glassChange(now))
                    .opacity(compact || paused ? 0 : 1)
                    .animation(Self.decorationFade(compact), value: compact)
                    .opacity(showsChrome ? 1 : 0)
                }
            }
            .shadow(color: .black.opacity(compact ? 0.25 : (paused ? 0.35 : 0)), radius: compact ? 8 / scale : 20,
                    y: compact ? 4 / scale : 10)
            .scaleEffect(scale, anchor: .center)
            .overlay(alignment: .bottom) {
                // 今歌っている1行だけを、ジャケットが背景に溶けていく所に重ねて出す
                // （曲名から離れた高さになる。時刻付きの歌詞がない曲では出さない）
                // 歌詞を探している間は「歌詞を読み込み中」を同じ場所に出し、見つかればその場で歌詞に入れ替える
                lyricOverlay(now, hidden: compact || !showsChrome)
                    .offset(y: 8)
            }
            .position(x: x, y: y)
            .frame(width: width, height: heroTop + heroSide, alignment: .topLeading)
            .animation(.spring(duration: 0.55, bounce: 0.2), value: paused)
            // 動き出しは、補いが消えるのを少し待つ
            .animation(Self.panelSpring.delay(compact ? 0.03 : 0), value: compact)
            .allowsHitTesting(false)
            .id(shown(now).identity)
            .transition(.identity)
    }

    /// 曲が切り替わった直後には、前の曲の動画を表示しない。切り替わったときは、ガラスの動きを重ねる
    private func playerArtwork(_ now: NowPlaying, side: CGFloat, cornerRadius: CGFloat) -> some View {
        // 開いている間に曲が変わったときだけ（開いたときは動かさない）
        let shown = shown(now)
        artworkPixels.pixels = ArtworkCache.bucket(forPoints: side, scale: displayScale)
        return PlayerArtwork(url: shown.url, playback: currentArtworkPlayback, side: side, cornerRadius: cornerRadius,
                             glassChange: glassChange(now),
                             onGlassFinished: { glassFinishedAt = $0 }, isLoading: isWaitingForArtwork(now))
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
            // タップすると一覧を閉じて元の表示に戻る（ジャケットは上に重ねて描くが、タップはここで受ける）
            Color.clear.frame(width: artworkSide, height: artworkSide)
                .contentShape(Rectangle())
                .onTapGesture { closePanel() }
                .accessibilityElement()
                .accessibilityLabel("ジャケット")
                .accessibilityHint("元の表示に戻る")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { closePanel() }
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
                       album: now.track.album, artworkURL: now.track.artworkURL, canControl: canControl, artists: artists, isSharing: ListenTogether.shared.isActive,
                       isFavorite: trackActions.isFavorite(now.track.id),
                       onAction: { trackActions.perform($0, trackID: now.track.id) },
                       onShowArtist: { onShow(.artist($0)) },
                       onOpenInMusic: { openInMusic(now.track.id) },
                       onAudioQuality: { showsAudioQuality = true },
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

    private struct QueueRequest: Equatable {
        let trackID: String
        let version: UInt64
        let canControl: Bool
        let selection: Int
    }

    private var upcomingQueueRequest: QueueRequest? {
        guard presentation.isVisible, !presentation.isClosing, scenePhase == .active,
              let id = now?.track.id else { return nil }
        return QueueRequest(trackID: id, version: queueVersion, canControl: canControl, selection: queueSelectionRevision)
    }

    private var queueVersion: UInt64 {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return DemoPlayer.shared.queueRevision }
        #endif
        // 曲順が同じでも、曲の情報が解決したり、重複した曲の次の項目に進んだら一覧を更新する。
        return AppleMusicPlayback.shared.queue.displayRevision
    }

    private var queueList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("次に再生")
                    .font(.headline)
                    .padding(.vertical, 12)
                if !model.canReadQueue {
                    Text("再生キューを読み込んでいます。")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                } else if queue?.isEmpty == true {
                    Text("次に再生する曲はありません")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
                if model.canReadQueue, !model.hasCompletePlaybackQueue {
                    Text("再生キューを準備しています。")
                        .font(.caption).foregroundStyle(.white.opacity(0.6)).padding(.vertical, 8)
                }
                // 曲をタップすると、その曲を再生する（間の曲は飛ばす）
                if let queue, model.canReadQueue {
                    ForEach(queue) { row in
                        QueueRowButton(row: row, isPending: pendingQueueID == row.id) { playQueueItem(row) }
                            .disabled(!canControl || isBusy)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("player.queue")
        .accessibilityValue("\(queue?.count ?? 0)曲")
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

    /// 再生位置のバー。なぞっている間の位置はバーの中だけで持つ（なぞるたびにプレイヤーの画面全体を描き直さない）
    private func progress(_ now: NowPlaying) -> some View {
        PlayerProgressBar(duration: max(now.track.durationMs, 1), isPlaying: now.isPlaying,
                          showsAudioBadge: MusicLinks.isCatalogID(now.track.id),
                          position: { currentMs(at: $0, duration: max(now.track.durationMs, 1)) },
                          onSeek: { perform(.seek(ms: $0)) })
            .disabled(!canControl || savedPlayback != nil)
    }

    /// 前の曲のボタンで、今の曲の頭へ戻すか前の曲へ移るかの境目（ミリ秒）
    static let restartThresholdMs = 5000

    private struct DisplayPositionRequest: Equatable {
        let trackID: String
        let isPlaying: Bool
    }

    private var displayPositionRequest: DisplayPositionRequest? {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return nil }
        #endif
        guard presentation.isVisible, !presentation.isClosing, scenePhase == .active,
              savedPlayback == nil, model.musicAccessStatus == .authorized, let now,
              MusicLinks.isCatalogID(now.track.id) else { return nil }
        return DisplayPositionRequest(trackID: now.track.id, isPlaying: shownPlaying(now))
    }

    private func currentMs(at date: Date, duration: Int) -> Int {
        if let savedPlayback { return min(savedPlayback.positionMs, duration) }
        #if DEBUG
        if DemoSettings.isPlayerAppearanceDemo, let snapshot = display.position.snapshot {
            let elapsed = snapshot.isPlaying ? Int(date.timeIntervalSince(snapshot.observedAt) * 1000) : 0
            return min(max(snapshot.progressMs + elapsed, 0), duration)
        }
        #endif
        if let id = now?.track.id, let sample = AppleMusicCatalog.shared.displaySample(for: id) {
            return min(max(sample.position(at: date), 0), duration)
        }
        guard let snapshot = coordinator.isRecording ? coordinator.lastSnapshot : display.position.snapshot,
              snapshot.track?.id == now?.track.id else { return 0 }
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
            .disabled(savedPlayback != nil)
            Spacer()
            controlButton(shownPlaying(now) ? "pause.fill" : "play.fill",
                          label: shownPlaying(now) ? "一時停止" : "再生", size: 44) {
                shownPlaying(now) ? .pause : .play
            }
            Spacer()
            controlButton("forward.fill", label: "次の曲", size: 30) { .next }
                .disabled(savedPlayback != nil)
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
            PlayerAudioOutput(showsButton: buildsChrome, trackID: presentation.isVisible ? now.track.id : nil)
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
        if panel == nil { withAnimation(.easeIn(duration: 0.08)) { lyricsShown = false } }
        withAnimation(Self.panelSpring) { panel = panel == target ? nil : target }
    }

    private var showsPanel: Bool { panel != nil }

    /// 一覧を閉じて、元のプレイヤーの表示に戻す（小さいジャケットをタップしたとき）
    private func closePanel() {
        guard let panel else { return }
        togglePanel(panel)
    }

    /// ジャケットの表示を作り直す目印。同じジャケットの曲（同じアルバムの次の曲など）へ移ったときは
    /// 作り直さず、読み込み直しもフェードもしない
    private func artworkIdentity(_ now: NowPlaying) -> String {
        now.track.artworkURL?.absoluteString ?? now.track.id
    }

    /// 画面に出しているジャケット（次の曲のジャケットを待っている間は、前の曲のもの）
    private func shown(_ now: NowPlaying) -> ShownArtwork {
        shownArtwork ?? ShownArtwork(url: now.track.artworkURL, identity: artworkIdentity(now))
    }

    /// 出しているジャケットが変わったこと（ジャケットのガラス・反射の入れ替え・歌詞の登場で同じものを使う。
    /// 最初に描いた所で変化を見つけ、あとの所は同じ変化を受け取る）
    private func glassChange(_ now: NowPlaying) -> ArtworkChange? {
        let shown = shown(now)
        return artworkChanges.observe(identity: shown.identity, url: shown.url)
    }

    /// 次の曲のジャケットを待っている間か
    private func isWaitingForArtwork(_ now: NowPlaying) -> Bool {
        shownArtwork.map { $0.identity != artworkIdentity(now) } ?? false
    }

    /// 次の曲のジャケットを読み終えたら（読めなくても `artworkWait` 秒で）、出すジャケットを切り替える。
    /// 開いたときと、覚えているジャケット・ジャケットのない曲へは、待たずにすぐ切り替える
    private func followArtwork(_ now: NowPlaying?) async {
        guard let now else { return }
        let target = ShownArtwork(url: now.track.artworkURL, identity: artworkIdentity(now))
        let pixels = artworkPixels.pixels
        guard let current = shownArtwork, current.identity != target.identity, let url = target.url,
              ArtworkCache.shared.cached(url, pixels: pixels) == nil else {
            shownArtwork = target
            return
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = await ArtworkCache.shared.image(url, pixels: pixels) }
            group.addTask { try? await Task.sleep(for: .seconds(Self.artworkWait)) }
            await group.next()
            group.cancelAll()
        }
        guard !Task.isCancelled else { return }
        shownArtwork = target
    }

    // MARK: - 歌詞（画面いっぱい）

    private var lyricPlayheadRevision: UInt64 {
        #if DEBUG
        if DemoSettings.isPlaybackEnabled { return display.position.revision }
        #endif
        return AppleMusicCatalog.shared.lyricPlayheadRevision
    }

    @ViewBuilder
    private func lyricsPanel(_ now: NowPlaying) -> some View {
        if let lyrics {
            LyricsFullView(timeline: lyrics, isPlaying: now.isPlaying,
                           positionMs: { currentMs(at: Date(), duration: max(now.track.durationMs, 1)) },
                           onSeek: { ms in perform(.seek(ms: ms)) },
                           playheadRevision: { lyricPlayheadRevision })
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
            lyrics = LyricPlaybackTimeline(lines: DemoLyrics.lines)
            isLoadingLyrics = false
            return
        }
        #endif
        // 調べてある曲はすぐに出す（「読み込み中」を一瞬だけ出してちらつかせない）
        let cached = await LyricsService.shared.cached(for: track)
        guard !Task.isCancelled, track.id == now?.track.id else { return }
        if let cached {
            lyrics = cached.map(LyricPlaybackTimeline.init(lines:))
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
        lyrics = found.map(LyricPlaybackTimeline.init(lines:))
        isLoadingLyrics = false
        // 次の曲の歌詞も先に探しておく
        await LyricsPrefetch.upcoming(after: track, model: model)
    }

    /// 曲順とタイトルはキューから直接出し、足りない画像は各行が必要になってから取得する。
    private func refreshQueue(_ request: QueueRequest) {
        guard panel == .queue, upcomingQueueRequest == request, !Task.isCancelled else { return }
        queue = model.queueRows()[...]
    }

    private func prefetchQueueArtwork(_ request: QueueRequest) async {
        guard !Task.isCancelled else { return }
        #if DEBUG
        // 読み込みが間に合わないときを確かめる間は、先に読まない（`--demo-artwork-delay`）
        if DemoTracks.artworkDelay != nil { return }
        #endif
        // 次の曲のジャケットを先に読んでおく（切り替えた瞬間に、空の枠を出さない。ジャケットは大きい大きさで描く）
        let urls = await model.upcomingArtwork(limit: 2)
        for url in urls {
            guard upcomingQueueRequest == request, !Task.isCancelled else { return }
            _ = await ArtworkCache.shared.image(url, pixels: artworkPixels.pixels)
        }
    }

    /// 再生中として見せるか（押した直後は押した方）
    private func shownPlaying(_ now: NowPlaying) -> Bool {
        model.shownPlaying(trackID: now.track.id, fallback: now.isPlaying)
    }

    private func perform(_ command: PlayerCommand) {
        model.queuePlayerCommand(command)
    }

    /// 「次に再生」の曲を再生する。終わったら並びを取り直す
    private func playQueueItem(_ row: PlaybackQueueRow) {
        guard !isBusy, let queue, let rowIndex = queue.firstIndex(where: { $0.id == row.id }) else { return }
        let index = queue.distance(from: queue.startIndex, to: rowIndex)
        isBusy = true
        // 押した曲より前の曲は、待たずに一覧から外しておく（送り終えたら並びを取り直す）
        self.queue = queue[rowIndex...]
        pendingQueueID = row.id
        Task {
            defer {
                isBusy = false
                pendingQueueID = nil
                queueSelectionRevision &+= 1
            }
            do {
                try await model.playQueueItem(row, at: index)
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }

    static func message(for error: Error) -> String {
        AppleMusicError.message(for: error) ?? error.localizedDescription
    }
}

private struct QueueRowButton: View {
    let row: PlaybackQueueRow
    let isPending: Bool
    let action: () -> Void

    var body: some View {
        let display = row.display { AppleMusicCatalog.shared.queueTrackPreview($0, includeSourceURL: false) }
        if let (track, artwork) = display {
            button(track: track, artwork: artwork)
        }
    }

    private func button(track: TrackInfo, artwork: MusicKit.Artwork?) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                QueueRowArtwork(track: track, artwork: artwork)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.subheadline).lineLimit(1)
                    Text(track.artist).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 0)
                if isPending {
                    ProgressView().tint(.white).controlSize(.small)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(QueueRowStyle())
        .accessibilityIdentifier("player.queue.track.\(track.id)")
        .accessibilityHint("この曲を再生")
    }
}

private struct QueueRowArtwork: View {
    let track: TrackInfo
    let artwork: MusicKit.Artwork?
    @Environment(AppModel.self) private var model
    @State private var fallback: (trackID: String, url: URL)?

    var body: some View {
        let needsFallback = track.artworkURL == nil && artwork == nil
        let cached = fallback?.trackID == track.id ? fallback?.url : nil
        MusicArtwork(artwork: artwork, size: 44, artworkURL: track.artworkURL ?? cached, cornerRadius: 4)
            .task(id: needsFallback ? track.id : nil) {
                guard needsFallback, cached == nil, let url = await model.queueArtwork(for: track), !Task.isCancelled else { return }
                fallback = (track.id, url)
            }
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

/// 「…」のメニュー。いちばん上に追加・お気に入り・共有、その下にアーティストを見る・ミュージックで開く。
/// 中身が同じ間は描き直さない（`Equatable`。操作の処理は比べない）
private struct PlayerMoreMenu: View, Equatable {
    let trackID: String
    let title: String
    let artist: String
    /// 共有の画像に描くアルバム名とジャケット
    let album: String?
    let artworkURL: URL?
    let canControl: Bool
    let artists: [ArtistRef]
    /// SharePlay の最中か
    var isSharing = false
    /// お気に入りか（お気に入りなら「お気に入り解除」を出す）
    var isFavorite = false
    /// 追加（ライブラリに入れる）・お気に入り（お気に入りにしてライブラリにも入れる）
    let onAction: (TrackAction) -> Void
    let onShowArtist: (ArtistRef) -> Void
    let onOpenInMusic: () -> Void
    let onAudioQuality: () -> Void
    var onSharePlay: () -> Void = {}

    static func == (a: Self, b: Self) -> Bool {
        a.trackID == b.trackID && a.title == b.title && a.artist == b.artist && a.artworkURL == b.artworkURL
            && a.canControl == b.canControl && a.artists == b.artists && a.isSharing == b.isSharing
            && a.isFavorite == b.isFavorite
    }

    var body: some View {
        let url = MusicLinks.trackURL(trackID)
        Menu {
            ControlGroup {
                if url != nil {
                    Button("追加", systemImage: "plus.circle") { onAction(.addToLibrary) }
                    Button(isFavorite ? "お気に入り解除" : "お気に入り", systemImage: isFavorite ? "star.slash" : "star") {
                        onAction(.favorite(!isFavorite))
                    }
                }
                // 共有の画像（ジャケット・曲名・アーティスト）を確かめる画面を出し、画像とリンクを一緒に送る
                if url != nil {
                    Button {
                        MusicShareView.present(.song(id: trackID, title: title, artist: artist, album: album, artworkURL: artworkURL))
                    } label: {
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
            Section {
                Button(AppleMusicAudioQualityView.title, systemImage: "waveform", action: onAudioQuality)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 30, height: 30)
                .background(.white.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        // 上に開いても、並びを入れ替えない（追加・お気に入り・共有がいちばん上）
        .menuOrder(.fixed)
        .accessibilityLabel("その他")
    }
}

private final class DismissGate {
    var start: CGPoint?
    var allowed = false
}

/// 曲や再生状態が変わったときだけ、プレイヤー全体に通知する。
@MainActor
private final class PlayerDisplayState: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    let position = PlayerDisplayPosition()
    private var tracker: PlaybackTracker

    init() {
        let initial: PlaybackSnapshot?
        #if DEBUG
        initial = DemoSettings.isPlayerAppearanceDemo ? nil : PlaybackDisplaySnapshot.current()
        #else
        initial = PlaybackDisplaySnapshot.current()
        #endif
        tracker = PlaybackTracker(recordingStartedAt: initial?.observedAt ?? .now)
        if let initial { update(initial) }
    }

    func update(_ snapshot: PlaybackSnapshot) {
        position.update(snapshot)
        _ = tracker.ingest(snapshot)
        let next = tracker.nowPlaying
        if nowPlaying != next { nowPlaying = next }
    }
}

/// バーと歌詞は時間を補間する。止まっている位置や曲が変わったときはすぐに表示を更新する。
@MainActor @Observable
private final class PlayerDisplayPosition {
    @ObservationIgnored private var latest: PlaybackSnapshot?
    private(set) var revision: UInt64 = 0

    var snapshot: PlaybackSnapshot? {
        _ = revision
        return latest
    }

    func update(_ snapshot: PlaybackSnapshot) {
        let previous = latest
        latest = snapshot
        if previous?.track?.id != snapshot.track?.id || previous?.isPlaying != snapshot.isPlaying
            || (!snapshot.isPlaying && previous?.progressMs != snapshot.progressMs) {
            revision &+= 1
        } else if let previous, snapshot.isPlaying {
            let predicted = Double(previous.progressMs) + snapshot.observedAt.timeIntervalSince(previous.observedAt) * 1000
            if PlaybackDisplayClock.isPositionJump(from: predicted, to: snapshot.progressMs) { revision &+= 1 }
        }
    }
}

/// 再生位置のバー。前回取れた位置から時計で進めて表示する（12秒ごとの取得の間もなめらかに動く）。
/// バーを横になぞると曲の中を移る（ミュージックアプリと同じく、触った所へ飛ばず、指の動いた分だけ進める・戻す。
/// なぞっている間はバーを太くし、離したときにその位置へ移る）。
/// なぞっている間の位置はこの中だけで持ち、指が動くたびにプレイヤーの画面全体を描き直さないようにする
private struct PlayerProgressBar: View {
    let duration: Int
    let isPlaying: Bool
    /// 時間の真ん中に、今鳴っている音の形式（Dolby Atmos・ロスレス）を出すか（Apple Music の曲）
    let showsAudioBadge: Bool
    /// その時刻の再生位置（ミリ秒）
    let position: (Date) -> Int
    let onSeek: (Int) -> Void
    /// なぞっている間の位置（ミリ秒）。離したあとも、再生位置が追いつくまで残す
    @State private var scrubMs: Int?
    /// 指を置いたときの位置（そこから指の動いた分だけ進める・戻す）
    @State private var scrubStartMs: Int?
    /// 離した位置へ移ったあと、再生位置が追いつくのを待つ
    @State private var settle: Task<Void, Never>?

    var body: some View {
        let scrubbing = scrubStartMs != nil
        TimelineView(.animation(minimumInterval: 0.25, paused: !isPlaying || scrubbing)) { context in
            let ms = scrubMs ?? position(context.date)
            VStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.22))
                        Capsule().fill(.white.opacity(scrubbing ? 0.95 : 0.75))
                            .frame(width: geo.size.width * CGFloat(ms) / CGFloat(duration))
                    }
                    .frame(height: scrubbing ? 12 : 7)
                    .frame(maxHeight: .infinity)
                    // 細いバーでも指で掴めるよう、上下に広く受ける
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(width: geo.size.width))
                }
                .frame(height: 28)
                .padding(.vertical, -10.5)
                .animation(.snappy(duration: 0.2), value: scrubbing)
                HStack {
                    Text(TimeText.songPosition(ms))
                    Spacer()
                    Text("-" + TimeText.songPosition(duration - ms))
                }
                // 今鳴っている音の形式（ミュージックアプリと同じく、時間の真ん中に Dolby Atmos・ロスレス）
                .overlay {
                    if showsAudioBadge, let badge = AppleMusicCatalog.shared.playingAudioBadge {
                        AudioBadgeLabel(badge: badge, opacity: 0.55)
                    }
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("再生位置")
            .accessibilityValue(TimeText.songPosition(ms))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 15_000 : -15_000
                onSeek(min(max(position(Date()) + step, 0), duration))
            }
        }
        .sensoryFeedback(.selection, trigger: scrubbing)
        .onDisappear { settle?.cancel() }
    }

    /// なぞる。離したときに1回だけ移る（なぞっている間に何度も移ると、音が途切れ途切れになる）
    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if scrubStartMs == nil {
                    settle?.cancel()
                    scrubStartMs = position(Date())
                }
                let moved = Double(value.translation.width / max(width, 1)) * Double(duration)
                let next = min(max((scrubStartMs ?? 0) + Int(moved), 0), duration)
                // 同じ位置なら描き直さない
                if next != scrubMs { scrubMs = next }
            }
            .onEnded { value in
                let target = scrubMs
                scrubStartMs = nil
                // 触っただけ（ほとんど動かしていない）なら移らない
                guard let target, abs(value.translation.width) >= 2 else { scrubMs = nil; return }
                onSeek(target)
                // 移った位置がプレイヤーから返ってきたら（追いつかなくても1.5秒で）、離した位置の表示をやめる。
                // それまでは離した位置のまま出しておく（一瞬元の位置へ戻って見えないように）
                settle = Task { @MainActor in
                    for _ in 0..<30 {
                        try? await Task.sleep(for: .milliseconds(50))
                        if Task.isCancelled { return }
                        if abs(position(Date()) - target) < 1000 { break }
                    }
                    if scrubStartMs == nil, scrubMs == target { scrubMs = nil }
                }
            }
    }
}

private struct ArtworkPlaybackKey: Hashable {
    let trackID: String
    let url: URL?
    let playing: Bool
    let active: Bool
}

/// ジャケットを大きくぼかした背景。ゆっくり回して動きを出す（ミュージックアプリと同じ雰囲気）。
private struct ArtworkBackdrop: View {
    let url: URL?
    let playback: PlayerArtworkPlayback?
    var isPlaying = false
    @Environment(\.reducesMotion) private var reduceMotion

    var body: some View {
        // 大きく描いた画像は重ねるだけにして、背景の大きさは画面に合わせる
        // （画像の大きさで背景が広がると、横向きで画面より高くなって中身が上にずれる）
        Color(white: 0.12)
            .overlay {
                Group {
                    if let playback, playback.isMotionReady {
                        PlayerArtworkAmbient(playback: playback)
                    } else {
                        SpinningBlur(url: url, spins: url != nil && isPlaying && !reduceMotion)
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
private struct SpinningBlur: UIViewControllerRepresentable {
    let url: URL?
    let spins: Bool

    func makeUIViewController(context: Context) -> RotatingBackdropController {
        RotatingBackdropController(url: url)
    }

    func updateUIViewController(_ controller: RotatingBackdropController, context: Context) {
        controller.setArtwork(url: url, spins: spins)
    }
}

/// SwiftUIで描いた小さなぼかしを拡大し、親レイヤーの回転だけをCore Animationに任せる。
private final class RotatingBackdropController: UIViewController {
    private let artwork: UIHostingController<BlurredArtwork>
    private let surface = UIView()
    private static let rotationKey = "artworkRotation"

    init(url: URL?) {
        artwork = UIHostingController(rootView: BlurredArtwork(url: url))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        surface.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surface)

        addChild(artwork)
        artwork.safeAreaRegions = []
        let tile = artwork.view!
        tile.backgroundColor = .clear
        tile.isOpaque = false
        tile.clipsToBounds = false
        tile.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(tile)
        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            surface.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            surface.widthAnchor.constraint(equalToConstant: BlurredArtwork.side),
            surface.heightAnchor.constraint(equalTo: surface.widthAnchor),
            tile.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            tile.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            tile.widthAnchor.constraint(equalTo: surface.widthAnchor),
            tile.heightAnchor.constraint(equalTo: surface.heightAnchor),
        ])
        tile.transform = CGAffineTransform(scaleX: 6, y: 6)
        artwork.didMove(toParent: self)
    }

    func setArtwork(url: URL?, spins: Bool) {
        loadViewIfNeeded()
        if artwork.rootView.url != url { artwork.rootView = BlurredArtwork(url: url) }
        let layer = surface.layer
        let wasSpinning = layer.animation(forKey: Self.rotationKey) != nil
        guard spins != wasSpinning else { return }
        if spins {
            let angle = atan2(layer.transform.m12, layer.transform.m11)
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = angle
            rotation.toValue = angle + 2 * .pi
            rotation.duration = 90
            rotation.repeatCount = .infinity
            rotation.timingFunction = CAMediaTimingFunction(name: .linear)
            layer.add(rotation, forKey: Self.rotationKey)
        } else {
            // 表示中の角度を確定してから回転を止める。再生はその位置から続ける。
            let transform = layer.presentation()?.transform ?? layer.transform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = transform
            layer.removeAnimation(forKey: Self.rotationKey)
            CATransaction.commit()
        }
    }
}

/// 小さい画像にぼかしをかけて1枚の絵にまとめる。
private struct BlurredArtwork: View {
    let url: URL?
    static let side: CGFloat = 240

    var body: some View {
        SizedArtworkImage(url: url, pixels: 160) { phase in
            if let image = phase.image { image.resizable().scaledToFill() }
            else { Color(white: 0.2) }
        }
        .frame(width: Self.side, height: Self.side)
        .clipped()
        .blur(radius: 19)
        .saturation(1.5)
        .drawingGroup()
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
/// 本体のボタンで音量を変えたときも、バーが追いかける。
///
/// バーを長押しして、そのまま上へなぞると音量を固定する（もう一度同じ操作で解除。鍵のアイコンを押しても解除）。
/// 固定している間は、バーをなぞっても本体のボタンを押しても、プレイヤーを開いている間は固定した音量に戻す
private struct VolumeSlider: View {
    /// 音量を受け取って動かせるか（プレイヤーが広がっている間は見た目だけ出し、音声の準備はしない）
    var isActive = true
    @State private var isDragging = false
    @StateObject private var bridge = VolumeBridge()
    /// 固定している音量（0〜1）。固定していなければ負の値。プレイヤーを閉じても覚えておく
    @AppStorage("playerVolumeLock") private var lockedVolume = -1.0
    /// 指を置いた時刻・場所（長押しかどうかを決める）
    @State private var touchStart: (date: Date, x: CGFloat)?
    /// 長押しが決まって、上へなぞると固定・解除できる状態
    @State private var isArmed = false
    /// 長押しのあと、上へなぞった量（0〜1。1 で固定・解除が決まる）
    @State private var lockProgress: CGFloat = 0
    @State private var armTask: Task<Void, Never>?

    /// 長押しと見なす時間
    private static let holdDuration: Duration = .milliseconds(450)
    /// 固定・解除が決まる、上へなぞる距離
    private static let lockDistance: CGFloat = 56

    private var isLocked: Bool { lockedVolume >= 0 }
    private var volume: Double { bridge.volume }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill").font(.caption)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white.opacity(isDragging && !isLocked ? 0.95 : isLocked ? 0.45 : 0.75))
                        .frame(width: geo.size.width * volume)
                }
                .frame(height: (isDragging && !isLocked) || isArmed ? 10 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(drag(width: geo.size.width))
                .overlay(alignment: .center) { lockHint }
            }
            if isLocked {
                Button(action: unlock) {
                    Image(systemName: "lock.fill").font(.caption)
                        .frame(width: 24, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("音量の固定を解除")
                .transition(.scale.combined(with: .opacity))
            } else {
                Image(systemName: "speaker.wave.3.fill").font(.caption)
                    .frame(width: 24)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .foregroundStyle(.white.opacity(0.55))
        .animation(.snappy(duration: 0.2), value: isDragging)
        .animation(.snappy(duration: 0.2), value: isArmed)
        .animation(.snappy(duration: 0.25), value: isLocked)
        .sensoryFeedback(.impact(weight: .medium), trigger: isArmed) { _, armed in armed }
        .sensoryFeedback(.selection, trigger: lockProgress >= 1) { _, reached in reached }
        .sensoryFeedback(.success, trigger: isLocked)
        .background { if isActive { VolumeBridgeView(bridge: bridge).frame(width: 1, height: 1).opacity(0.01) } }
        .allowsHitTesting(isActive)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("音量")
        .accessibilityValue(isLocked ? "\(Int(volume * 100))%、固定中" : "\(Int(volume * 100))%")
        .accessibilityAdjustableAction { direction in
            guard !isLocked else { return }
            let step = direction == .increment ? 0.0625 : -0.0625
            bridge.set(min(max(volume + step, 0), 1))
        }
        .accessibilityAction(named: isLocked ? "音量の固定を解除" : "音量を固定") { isLocked ? unlock() : lock() }
        .task(id: isActive) {
            if isActive { await observeVolume() }
        }
        .onDisappear { armTask?.cancel() }
    }

    private func observeVolume() async {
        try? await PlaybackAudioSession.activate()
        guard !Task.isCancelled else { return }
        let session = AVAudioSession.sharedInstance()
        let (changes, continuation) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observation = session.observe(\.outputVolume, options: [.new]) { session, change in
            continuation.yield(Double(change.newValue ?? session.outputVolume))
        }
        defer {
            observation.invalidate()
            continuation.finish()
        }
        continuation.yield(Double(session.outputVolume))
        for await value in changes {
            guard !Task.isCancelled else { return }
            if isLocked, abs(value - lockedVolume) > 0.01 {
                bridge.set(lockedVolume)
            } else if !isDragging, volume != value {
                withAnimation(.snappy) { bridge.update(value) }
            }
        }
    }

    /// 長押しのあと、指の上に出す案内（上へなぞるほど上がって濃くなる）
    @ViewBuilder
    private var lockHint: some View {
        if isArmed {
            Label(isLocked ? "上にスライドで固定を解除" : "上にスライドで音量を固定",
                  systemImage: lockProgress >= 1 ? (isLocked ? "lock.open.fill" : "lock.fill") : "chevron.up")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.black.opacity(0.35 + 0.25 * lockProgress), in: Capsule())
                .fixedSize()
                .offset(y: -30 - 24 * lockProgress)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                .animation(.snappy(duration: 0.15), value: lockProgress >= 1)
        }
    }

    /// なぞると音量を変える。動かさずに長押しすると「固定」の操作に切り替わり、そのあとは横の動きでは音量を変えない
    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if touchStart == nil {
                    touchStart = (Date(), value.startLocation.x)
                    armTask = Task { @MainActor in
                        try? await Task.sleep(for: Self.holdDuration)
                        guard !Task.isCancelled, touchStart != nil else { return }
                        isArmed = true
                    }
                }
                if isArmed {
                    lockProgress = min(max(-value.translation.height / Self.lockDistance, 0), 1)
                    return
                }
                // 少しでも動いたら、長押しではなく音量の操作
                if abs(value.translation.width) > 6 || abs(value.translation.height) > 6 { armTask?.cancel() }
                guard !isLocked else { return }
                // 指を置いただけでは変えず、動かし始めてから変える（長押しのつもりで音量が変わらないように）
                guard armTask?.isCancelled == true else { return }
                isDragging = true
                setVolume(at: value.location.x, width: width)
            }
            .onEnded { value in
                armTask?.cancel()
                defer {
                    touchStart = nil
                    isArmed = false
                    isDragging = false
                    lockProgress = 0
                }
                if isArmed {
                    if lockProgress >= 1 { isLocked ? unlock() : lock() }
                    return
                }
                // 動かさずに短く押したときは、押した所の音量にする（固定中は変えない）
                if !isLocked, !isDragging { setVolume(at: value.location.x, width: width) }
            }
    }

    private func setVolume(at x: CGFloat, width: CGFloat) {
        let new = min(max(x / max(width, 1), 0), 1)
        bridge.set(new)
    }

    private func lock() {
        lockedVolume = volume
    }

    private func unlock() {
        lockedVolume = -1
    }
}

/// 見えない MPVolumeView のスライダーで音量を変える
@MainActor
private final class VolumeBridge: ObservableObject {
    @Published private(set) var volume = Double(AVAudioSession.sharedInstance().outputVolume)
    weak var view: MPVolumeView?

    func update(_ value: Double) {
        if volume != value { volume = value }
    }

    func set(_ value: Double) {
        update(value)
        guard let slider = view?.subviews.lazy.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(Float(value), animated: false)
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

private struct PlayerAudioOutput: View {
    let showsButton: Bool
    let trackID: String?
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var deviceName: String?

    var body: some View {
        let request = scenePhase == .active ? trackID : nil
        Group {
            if showsButton { AirPlayButton() }
            else { Color.clear }
        }
        .frame(width: 44, height: 44)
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
                    .accessibilityIdentifier("player.audioOutput.deviceName")
                    .id(deviceName)
            }
        }
        .animation(.snappy(duration: 0.3), value: deviceName)
        .task(id: request) {
            guard request != nil else { return }
            await AudioOutputChanges.observe {
                let current = model.playbackDeviceName()
                if deviceName != current { deviceName = current }
            }
        }
    }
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
    /// 次の曲のジャケットを待っている間（反射の上にも、スケルトンの光の帯を通す）
    var isLoading = false
    /// 曲が変わったこと。ジャケットのガラスが広がるのに合わせて、前の曲の反射から入れ替える
    /// （すぐ入れ替えると、ガラスより先に次の曲の反射が出てしまう）
    var change: ArtworkChange?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 入れ替えを始めた変化（その変化の間は、次の曲の反射をフェードで出す）
    @State private var revealed: Date?
    /// 入れ替えを終えた変化（前の曲の反射を描くのをやめる）
    @State private var settled: Date?
    /// ガラスが玉から四角へ広がる間（`ArtworkGlassTransition` の 0.27〜0.45 秒）に合わせて入れ替える
    private static let reveal: Animation = .easeInOut(duration: 0.4).delay(0.2)
    private static let revealEnd: Double = 0.65
    /// 入れ替えの途中の、前の曲の反射
    private var previousImage: UIImage? {
        guard let change, !reduceMotion, settled != change.at, change.from != url,
              Date().timeIntervalSince(change.at) < 2, let from = change.from else { return nil }
        return ArtworkCache.shared.cached(from, pixels: pixels)
            ?? ArtworkCache.shared.cached(from, pixels: ArtworkCache.bucket(forPoints: side, scale: displayScale))
    }
    /// 次の曲の反射の濃さ（前の曲の反射があれば、入れ替えを始めるまで 0）
    private var revealOpacity: Double {
        guard let change, previousImage != nil else { return 1 }
        return revealed == change.at ? 1 : 0
    }
    private var pixels: Int { ArtworkCache.bucket(forPoints: min(side, 192), scale: displayScale) }
    @State private var image: UIImage?
    /// image がどの URL の画像か（URL が変わったら、覚えている画像をその場で使い、前の曲の画像は出さない）
    @State private var imageURL: URL?
    private var displayImage: UIImage? {
        if playback?.isMotionReady == true { return playback?.motionFrame }
        if let url, let hit = ArtworkCache.shared.cached(url, pixels: pixels) { return hit }
        if imageURL == url, let image { return image }
        // 主役のために既に読んだ画像があれば、小さい反射用画像の到着まで共有する。
        // 新しく原寸を要求したり、別の大きいビットマップを生成したりはしない。
        return url.flatMap { ArtworkCache.shared.cached($0, pixels: ArtworkCache.bucket(forPoints: side, scale: displayScale)) }
    }
    private let blurRadius: CGFloat = 18
    private let reach: CGFloat = 0.55
    private let bottomReach: CGFloat = 0.2

    var body: some View {
        let previous = previousImage
        ZStack {
            if let previous { shaped(previous) }
            shaped(displayImage)
                .opacity(revealOpacity)
        }
        .opacity(displayImage == nil && previous == nil ? 0 : 1)
        // ジャケットがまだないときは、反射の場所にスケルトン（外側は同じ形で背景へ溶かす）
        .background {
            if part == .surround, displayImage == nil, url != nil {
                ArtworkSkeleton(base: .white.opacity(0.06), highlight: 0.12)
                    .frame(width: side * 3, height: side * 3)
                    .mask { envelope(before: reach, after: reach, horizontal: true) }
                    .mask { envelope(before: reach, after: bottomReach, horizontal: false) }
                    .frame(width: side, height: side)
                    .transition(.opacity)
            }
        }
        // 次の曲のジャケットを待っている間は、反射の上にも光の帯を通す（本体と同じ形で溶かす）
        .overlay {
            if isLoading, part == .surround {
                ArtworkSkeleton(base: nil, highlight: 0.14)
                    .frame(width: side * 3, height: side * 3)
                    .mask { envelope(before: reach, after: reach, horizontal: true) }
                    .mask { envelope(before: reach, after: bottomReach, horizontal: false) }
                    .frame(width: side, height: side)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: displayImage == nil)
        .animation(.easeInOut(duration: 0.25), value: isLoading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: change?.at) {
            guard let at = change?.at else { return }
            withAnimation(Self.reveal) { revealed = at }
            try? await Task.sleep(for: .seconds(Self.revealEnd))
            guard !Task.isCancelled else { return }
            settled = at
        }
        .task(id: "\(url?.absoluteString ?? "")|\(pixels)") {
            guard let url else { image = nil; imageURL = nil; return }
            let pixels = pixels
            if let hit = ArtworkCache.shared.cached(url, pixels: pixels) {
                image = hit; imageURL = url
                return
            }
            let found = await ArtworkCache.shared.image(url, pixels: pixels)
            guard !Task.isCancelled else { return }
            image = found
            imageURL = url
        }
    }

    /// 部分ごとの形に切り抜いた、ぼかした面
    @ViewBuilder
    private func shaped(_ image: UIImage?) -> some View {
        switch part {
        case .surround:
            blurredPlane(image)
                .mask { envelope(before: reach, after: reach, horizontal: true) }
                .mask { envelope(before: reach, after: bottomReach, horizontal: false) }
                .frame(width: side, height: side)
        case .portraitBlend, .landscapeBlend:
            blurredPlane(image)
                .frame(width: side, height: side)
                .clipped()
                .mask { innerMask }
        }
    }

    /// タイルを個別にぼかすと、それぞれの端で色が途切れる。角の反射も含めて一度合成してからぼかす。
    /// 補助面だけを小さくラスタライズし、動画フレーム更新時の巨大なオフスクリーン描画を避ける。
    private func blurredPlane(_ image: UIImage?) -> some View {
        let tileSide = min(side, 192)
        return VStack(spacing: 0) {
            ForEach(-1...1, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(-1...1, id: \.self) { column in
                        tile(image, size: tileSide, flipX: column != 0, flipY: row != 0)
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

    private func tile(_ image: UIImage?, size: CGFloat, flipX: Bool, flipY: Bool) -> some View {
        Group {
            if let image {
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
            // ジャケットの端を隠す幅は、つなぎ目が見えない程度に狭くする（絵をなるべく多く見せる）
            if part == .portraitBlend {
                fade(from: .top, stops: Self.easedFade(over: 0.11))
            } else {
                fade(from: .leading, stops: Self.easedFade(over: 0.14))
                fade(from: .trailing, stops: Self.easedFade(over: 0.14))
            }
            fade(from: .bottom, stops: Self.easedFade(over: 0.22))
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

extension EnvironmentValues {
    /// 再生中の曲のバー（タブバーの上のもの）と、プレイヤーをつなぐ名前空間。
    /// あるときは、ミュージックアプリと同じく、バーからプレイヤーが広がって開き、下に引くとバーへ縮んで閉じる
    /// （iOS 18 からの `navigationTransition(.zoom)`。引いて閉じる動きもシステムが付ける）
    @Entry var playerZoomNamespace: Namespace.ID? = nil
}

/// 再生中の曲のバーを、プレイヤーが広がり始める場所にする（バーの画面の上の枠を覚えておく）
struct PlayerZoomSource: ViewModifier {
    @Environment(\.playerZoomNamespace) private var namespace

    func body(content: Content) -> some View {
        if namespace != nil {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if !frame.isEmpty { PlayerOrigin.frame = frame }
            }
        } else {
            content
        }
    }
}

/// プレイヤーのカードの動き（引いた量と、バーから広がる進み）
@MainActor @Observable
final class PlayerCardMotion {
    var offset: CGFloat = 0
    /// 0 = バーの大きさ、1 = 画面いっぱい。バーから出さないときは、はじめから 1
    var expansion: CGFloat = 1
}

/// 広がり始める場所（最後に並べ直したバーの、画面の座標の枠）
@MainActor
enum PlayerOrigin {
    static var frame: CGRect?
}

/// 以前はシステムのズーム（`navigationTransition(.zoom)`）で出していた。今はプレイヤー自身が広がる（`GrowFromBar`）ので、何もしない
struct PlayerZoomDestination: ViewModifier {
    let namespace: Namespace.ID?
    func body(content: Content) -> some View { content }
}

/// バーの枠から画面いっぱいへ広がるカード。引いて閉じている間は、角を丸めて少しだけ小さくし、下へずらす
private struct GrowFromBar: ViewModifier {
    let origin: CGRect?
    let card: PlayerCardMotion
    let size: CGSize

    func body(content: Content) -> some View {
        let dragOffset = card.offset
        let p = origin == nil ? 1 : card.expansion
        let o = origin ?? CGRect(origin: .zero, size: size)
        let width = o.width + (size.width - o.width) * p
        let height = o.height + (size.height - o.height) * p
        let x = o.minX * (1 - p)
        let y = o.minY * (1 - p)
        let scale = max(width / max(size.width, 1), 0.01)
        let growing = p < 1
        // 画面の角（およそ 55pt）に合わせる。広がりきって引いていなければ、角は丸めない
        let corner: CGFloat = growing ? (o.height / 2) * (1 - p) + 55 * p : (dragOffset > 0 ? 48 : 0)
        let dragScale = 1 - 0.06 * min(dragOffset / 400, 1)
        content
            .frame(width: size.width, height: size.height)
            .mask(alignment: .top) {
                RoundedRectangle(cornerRadius: corner / scale, style: .continuous)
                    .frame(width: size.width, height: growing ? height / scale : size.height)
            }
            .scaleEffect(growing ? scale : dragScale, anchor: growing ? .topLeading : .top)
            .offset(x: growing ? x : 0, y: growing ? y : dragOffset)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

enum PlayerZoom {
    static let sourceID = "nowPlayingBar"
}


/// プレイヤーに出しているジャケット（URL と、作り直しの目印）
struct ShownArtwork: Equatable {
    let url: URL?
    let identity: String
}

/// プレイヤーのジャケットを描いている大きさ（px）。見張られないので、描くときに書き換えても描き直さない
final class ArtworkPixelsBox {
    var pixels = ArtworkCache.bucket(forPoints: 400)
}
