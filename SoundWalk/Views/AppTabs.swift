import MapKit
import SoundWalkCore
import SwiftUI

/// iOS 26 からの、アプリ全体の下のタブバー。ミュージックアプリと同じく Liquid Glass のタブバー（ホーム・地図・
/// ミュージック・検索）の上に再生中の曲を浮かべ、下へ送るとタブバーが縮んで、再生中の曲がその間に収まる
/// （`tabBarMinimizeBehavior(.onScrollDown)`・`tabViewBottomAccessory`）。縮んだタブをタップすると元に戻る。
/// iOS 25 までは横に送るページ（`AppPager`）を使う
@available(iOS 26.0, *)
struct AppTabs: View {
    enum AppTab: Hashable {
        case home, map, music, search

        init(_ page: AppPage) {
            switch page {
            case .home: self = .home
            case .map: self = .map
            case .music: self = .music
            }
        }
    }

    @Environment(\.reducesMotion) private var reduceMotion
    // 長く眠ったあとに画面を作り直しても、選んでいたタブ・重ねたページ・プレイヤーに戻す（`Remembered`）
    @Remembered("tab") private var selection: AppTab = .home
    @State private var playerRequest = 0
    /// 地図のタブ以外で開くプレイヤー（地図のタブでは、地図の画面がシートと合わせて出す）
    @Remembered("player") private var showsPlayer = false
    @Remembered("musicPath") private var musicPath: [MusicRoute] = []
    @Remembered("searchPath") private var searchPath: [MusicRoute] = []
    @State private var isZooming = false
    /// プレイヤーを画面に出している（閉じ終わるまで）
    @State private var isPlayerPresented = false
    /// プレイヤーを閉じている最中（閉じ終わる前に開こうとすると、開く知らせが捨てられることがある）。
    /// 下に引いて閉じたときは、閉じ終わった知らせが `showsPlayer` の変化より先に届くことがあるので、出しているかと合わせて見る
    private var isPlayerClosing: Bool { isPlayerPresented && !showsPlayer }
    /// 閉じている最中にバーを押された（閉じ終わったら開く）
    @State private var opensPlayerAfterClose = false
    /// 「検索」のタブを出しているときに、もう一度そのタブをタップした回数（検索欄にフォーカスする）
    @State private var searchFocusRequest = 0
    /// 再生中の曲のバーからプレイヤーを広げて出す（ミュージックアプリと同じ）
    @Namespace private var playerZoom

    /// ミュージックアプリと同じ、選んでいるタブの色（タブの中身は、アプリのいつもの色に戻す）
    static let tint = AppleMusicBrandColor.pink

    var body: some View {
        TabView(selection: Binding(get: { selection }, set: select)) {
            Tab("ホーム", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack { HomeBentoView(onOpenPlayer: openPlayer).navigationScope("home") }
                    .softTopEdge()
                    .tint(.blue)
            }
            Tab("地図", systemImage: "map.fill", value: AppTab.map) {
                NavigationStack {
                    MapScreen()
                        .navigationScope("map")
                        // 地図はスクロールしないので、地図をなぞると一緒に動く見えないスクロールで、タブバーを縮める
                        .background { TabBarMinimizeScroller().allowsHitTesting(false) }
                }
                .environment(\.isAppPageActive, selection == .map)
                .softTopEdge()
                    .tint(.blue)
            }
            Tab("ミュージック", systemImage: "music.note.house.fill", value: AppTab.music) {
                NavigationStack(path: $musicPath) {
                    MusicHomeView(onOpenPlayer: openPlayer, searchStyle: .none)
                        .navigationScope("music")
                        .navigationDestination(for: MusicRoute.self) {
                            MusicPage(route: $0, onOpenPlayer: openPlayer).environment(\.navigationScope, "/music/\($0)")
                        }
                }
                .softTopEdge()
                .tint(.blue)
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $searchPath) {
                    MusicHomeView(onOpenPlayer: openPlayer, searchStyle: .tab, focusRequest: searchFocusRequest)
                        .navigationScope("search")
                        .navigationDestination(for: MusicRoute.self) {
                            MusicPage(route: $0, onOpenPlayer: openPlayer).environment(\.navigationScope, "/search/\($0)")
                        }
                }
                .softTopEdge()
                .tint(.blue)
            }
        }
        .tint(Self.tint)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayer(onTap: openPlayer)
                .modifier(PlayerZoomSource())
                // プレイヤーが縮んで戻る間、システムはバーを隠す（隠れている間は押せない）。その間も押せるように、後ろでも受ける
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: openPlayer) }
        }
        .environment(\.playerZoomNamespace, reduceMotion ? nil : playerZoom)
        .environment(\.showsNowPlayingBar, false)
        .environment(\.showAppPage) { selection = AppTab($0) }
        .environment(\.zoomToAppPage, zoom)
        .environment(\.playerRequest, playerRequest)
        .environment(\.openMusicRoute) { route in
            musicPath.append(route)
            selection = .music
        }
        .onChange(of: showsPlayer, initial: true) { _, shown in
            if shown { isPlayerPresented = true }
        }
        .fullScreenCover(isPresented: $showsPlayer, onDismiss: playerDidClose) {
            PlayerSheet(onClose: { showsPlayer = false }, systemDismiss: !reduceMotion, onShow: showRoute)
                .modifier(PlayerZoomDestination(namespace: reduceMotion ? nil : playerZoom))
                .presentationBackground(.clear)
        }
    }

    /// タブを選んだ。「検索」のタブを出しているときにもう一度タップしたら、検索欄にフォーカスする
    private func select(_ tab: AppTab) {
        if tab == .search, selection == .search { searchFocusRequest += 1 }
        selection = tab
    }

    /// プレイヤーを開く。地図のタブでは地図の画面に任せる（曲の詳細のシートを閉じてから出す）
    private func openPlayer() {
        if selection == .map {
            playerRequest += 1
        } else if isPlayerClosing {
            // 閉じ終わってから開く。閉じ終わった知らせが届かないこともあるので、少し待っても閉じていなければ、そのまま開く
            opensPlayerAfterClose = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(0.8))
                guard opensPlayerAfterClose else { return }
                playerDidClose()
            }
        } else if showsPlayer {
            // 開いているはずなのにバーを押せた（閉じたことが伝わっていない）。いったん戻してから開き直す
            showsPlayer = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                showsPlayer = true
            }
        } else {
            showsPlayer = true
        }
    }

    /// プレイヤーを閉じ終わった。閉じている最中にバーを押されていたら、ここで開く
    private func playerDidClose() {
        isPlayerPresented = false
        guard opensPlayerAfterClose else { return }
        opensPlayerAfterClose = false
        showsPlayer = true
    }

    /// プレイヤーを閉じて、アルバム・アーティストのページへ移る（閉じ終わってから移る）
    private func showRoute(_ route: MusicRoute) {
        showsPlayer = false
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.45))
            if selection == .search {
                searchPath.append(route)
            } else {
                musicPath.append(route)
                selection = .music
            }
        }
    }

    /// ホームのタイルから、アプリのアイコンから開くときと同じ動きでタブを移る
    private func zoom(to page: AppPage, from rect: CGRect) {
        let target = AppTab(page)
        guard !isZooming else { return }
        guard !reduceMotion, target != selection else {
            selection = target
            return
        }
        isZooming = true
        LaunchZoom.run(from: rect) {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { selection = target }
        } completion: {
            isZooming = false
        }
    }
}

/// タブバーの上（縮んだときはタブの間）の再生中の曲。ミュージックアプリと同じく、ジャケット・曲名・アーティストと、
/// 再生/一時停止・次の曲のボタン（縮んだときは再生/一時停止だけ）。タップするとプレイヤーを開く
@available(iOS 26.0, *)
private struct MiniPlayer: View {
    let onTap: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var isInline: Bool { placement == .inline }

    var body: some View {
        let now = model.coordinator.nowPlaying
        HStack(spacing: 12) {
            Artwork(url: now?.track.artworkURL, size: isInline ? 30 : 36, cornerRadius: 6)
                .id(now?.track.id)
                .transition(.blurReplace)
            VStack(alignment: .leading, spacing: 0) {
                Text(now?.track.title ?? "再生停止中")
                    .font(.subheadline.weight(.semibold))
                if let artist = now?.track.artist {
                    Text(artist)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .id(now?.track.id)
            .transition(.blurReplace)
            Spacer(minLength: 4)
            if let now {
                let playing = model.playingOverride ?? now.isPlaying
                Button {
                    send(playing ? .pause : .play)
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(playing ? "一時停止" : "再生")
                if !isInline {
                    Button {
                        send(.next)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("次の曲")
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, isInline ? 10 : 14)
        .padding(.trailing, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .animation(.snappy(duration: 0.3), value: now?.track.id)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("プレイヤーを開く")
    }

    private func send(_ command: PlayerCommand) {
        model.queuePlayerCommand(command)
    }
}

/// 地図を指で動かしたときにタブバーを縮める、見えないスクロール。
/// タブバーを縮める公開の仕組みはなく、縮むのは指でスクロールを下へ送ったときだけ（アプリが送っただけでは縮まない）。
/// そこで、このスクロールの指の動きを読む部品（pan）を地図に付け、地図をなぞると、このスクロールも一緒に動くようにする
/// （指を上へ動かすと下へ送ったことになり縮む。ほかのタブで下へ送ったときと同じ）。見えない・地図の動きは邪魔しない
@available(iOS 26.0, *)
private struct TabBarMinimizeScroller: UIViewRepresentable {
    func makeUIView(context: Context) -> FollowingScrollView {
        FollowingScrollView()
    }

    func updateUIView(_ view: FollowingScrollView, context: Context) {}

    final class FollowingScrollView: UIScrollView, UIGestureRecognizerDelegate {
        private weak var attachedMap: UIView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            bounces = false
            isAccessibilityElement = false
            contentSize = CGSize(width: 1, height: 2_000_000)
            contentOffset.y = 1_000_000
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            contentSize = CGSize(width: bounds.width, height: 2_000_000)
            attachToMap()
        }

        /// 同じ画面の地図を探して、指の動きを読む部品をそちらへ移す
        private func attachToMap() {
            guard attachedMap == nil, window != nil else { return }
            var ancestor = superview
            for _ in 0..<12 {
                guard let current = ancestor else { return }
                if let map = Self.findMap(in: current) {
                    map.addGestureRecognizer(panGestureRecognizer)
                    panGestureRecognizer.delegate = self
                    attachedMap = map
                    return
                }
                ancestor = current.superview
            }
        }

        private static func findMap(in view: UIView) -> UIView? {
            if view is MKMapView { return view }
            for subview in view.subviews {
                if let found = findMap(in: subview) { return found }
            }
            return nil
        }

        // 地図の指の動き（移動・拡大・回転）と一緒に読む
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
