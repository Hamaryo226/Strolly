import SwiftUI

/// 横に並べるページ（左から 地図・ホーム・Apple Music）。起動するとホームを出す
enum AppPage: Int, CaseIterable, Hashable, Identifiable {
    case map, home, music

    var id: Int { rawValue }
}

extension EnvironmentValues {
    /// このページが今出ているか（地図は、隠れたら選んでいる曲のシートを閉じる）
    @Entry var isAppPageActive = true
    /// ほかのページへ移る（ページの中にいないときは nil）
    @Entry var showAppPage: ((AppPage) -> Void)?
    /// プレイヤーを出してほしい合図（数が増えたら地図の画面がプレイヤーを出す。プレイヤーは地図の画面が持っている）
    @Entry var playerRequest = 0
    /// アルバム・アーティストなどのページを Apple Music のページで開く（地図が隠れているとき、プレイヤーから移る先）
    @Entry var openMusicRoute: ((MusicRoute) -> Void)?
    /// タイル（画面全体の座標の枠）から広がるようにして、ほかのページへ移る（ホームのタイルから）
    @Entry var zoomToAppPage: ((AppPage, CGRect) -> Void)?
    /// ページの下に再生中のバーを出すか（iOS 26 からは、タブバーの上の再生中の部品（`AppTabs`）が代わりに出す）
    @Entry var showsNowPlayingBar = true
}

/// 地図・ホーム・Apple Music を横に送るページ。下にページの点を出す（点をタップ・なぞっても移る）。
/// 地図のページでは横のスワイプを地図に任せる（地図を動かすたびにページが送られないように）。地図から移るときは点を使う。
/// ホームのタイルから移るときは、iOS でアプリのアイコンをタップしてアプリが開くときと同じく、
/// 移る先のページがタイルの大きさ・位置から画面いっぱいに広がる（`LaunchZoom`）
struct AppPager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.reducesMotion) private var reduceMotion
    // 長く眠ったあとに画面を作り直しても、開いていたページと重ねたページに戻す（`Remembered`）
    @Remembered("page") private var page: AppPage? = .home
    @State private var playerRequest = 0
    @Remembered("musicPath") private var musicPath: [MusicRoute] = []
    /// タイルから広がっている間（そのあいだは地図のページでもページを送れるようにしておく）
    @State private var isZooming = false
    /// ページの並びを直に送る（広げる前に、アニメーションなしで移り先へ送っておく）
    @State private var scroller: ScrollViewProxy?

    private var current: AppPage { page ?? .home }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(AppPage.allCases) { item in
                            content(for: item)
                                .environment(\.isAppPageActive, current == item)
                                .containerRelativeFrame(.horizontal)
                                .id(item)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $page)
                .scrollIndicators(.hidden)
                // 広げている間は止めない（止めると、地図のページへ送るのまで止まる）
                .scrollDisabled(current == .map && !isZooming)
                .scrollBounceBehavior(.basedOnSize)
                .ignoresSafeArea()
                // 起動したときはホーム、作り直したときは開いていたページ（scrollPosition の初めの値は、最初に並べるときには効かない）
                .onAppear {
                    proxy.scrollTo(current)
                    scroller = proxy
                }
            }
            .ignoresSafeArea()
            // ホームの横線の上に置く
            PageDots(count: AppPage.allCases.count,
                     current: Binding(get: { current.rawValue },
                                      set: { index in show(AppPage(rawValue: index) ?? .home) }))
        }
        .environment(\.showAppPage, show)
        .environment(\.zoomToAppPage, zoom)
        .environment(\.playerRequest, playerRequest)
        .environment(\.openMusicRoute) { route in
            musicPath.append(route)
            show(.music)
        }
    }

    /// 下の点の分の高さ
    static let dotsHeight: CGFloat = 34

    @ViewBuilder
    private func content(for item: AppPage) -> some View {
        switch item {
        // 下の点の分だけあける（NavigationStack の中に付ける。外に付けると中の画面に届かない）
        case .map:
            NavigationStack { MapScreen().safeAreaPadding(.bottom, Self.dotsHeight).navigationScope("map") }
        case .home:
            NavigationStack { HomeBentoView(onOpenPlayer: openPlayer).safeAreaPadding(.bottom, Self.dotsHeight).navigationScope("home") }
        case .music:
            NavigationStack(path: $musicPath) {
                MusicHomeView(onOpenPlayer: openPlayer)
                    .safeAreaPadding(.bottom, Self.dotsHeight)
                    .navigationScope("music")
                    .navigationDestination(for: MusicRoute.self) {
                        MusicPage(route: $0, onOpenPlayer: openPlayer).environment(\.navigationScope, "/music/\($0)")
                    }
            }
        }
    }

    private func show(_ target: AppPage) {
        withAnimation(.snappy(duration: 0.4)) { page = target }
    }

    /// タイルから広がるようにして移る（アプリのアイコンから開くときの動き）。
    /// 動きは上に重ねた別のウインドウで見せ、その下でページはアニメーションなしで移しておく
    private func zoom(to target: AppPage, from rect: CGRect) {
        guard !isZooming else { return }
        guard !reduceMotion, target != current else { return show(target) }
        isZooming = true
        LaunchZoom.run(from: rect) {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                page = target
                // scrollPosition だけでは送るのが次に並べるときまで遅れる
                scroller?.scrollTo(target)
            }
        } completion: {
            isZooming = false
        }
    }

    /// プレイヤーは地図の画面が出す（どのページからでも）
    private func openPlayer() {
        playerRequest += 1
    }
}
