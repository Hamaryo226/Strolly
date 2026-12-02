import SwiftUI

/// 横に並べるページ（左から 地図・ホーム・Apple Music）。起動するとホームを出す
enum AppPage: Int, CaseIterable, Hashable, Identifiable {
    case map, home, music

    var id: Int { rawValue }
    static var initial: Self {
        #if DEBUG
        if MusicWorkspaceDemo.isEnabled && !MusicWorkspaceDemo.startsOnHome { return .music }
        #endif
        return .home
    }
}

extension EnvironmentValues {
    /// このページが今出ているか（地図は、隠れたら選んでいる曲のシートを閉じる）
    @Entry var isAppPageActive = true
    /// ページの下に再生中のバーを出すか（iOS 26 からは、タブバーの上の再生中の部品（`AppTabs`）が代わりに出す）
    @Entry var showsNowPlayingBar = true
}

/// 地図・ホーム・Apple Music を横に送るページ。下にページの点を出す（点をタップ・なぞっても移る）。
/// 地図のページでは横のスワイプを地図に任せる（地図を動かすたびにページが送られないように）。地図から移るときは点を使う。
/// ホームのタイルから移るときは、iOS でアプリのアイコンをタップしてアプリが開くときと同じく、
/// 移る先のページがタイルの大きさ・位置から画面いっぱいに広がる（`LaunchZoom`）
struct AppPager: View {
    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    // 長く眠ったあとに画面を作り直しても、開いていたページと重ねたページに戻す（`Remembered`）
    @Remembered("page") private var page: AppPage? = .initial
    @State private var navigation = AppNavigation(style: .pager)
    @State private var homeNavigation = HomeNavigation()
    @Remembered("musicPath") private var musicPath: [MusicStackEntry] = []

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
                .scrollDisabled(current == .map && !navigation.isZooming)
                .scrollBounceBehavior(.basedOnSize)
                .ignoresSafeArea()
                // 起動したときはホーム、作り直したときは開いていたページ（scrollPosition の初めの値は、最初に並べるときには効かない）
                .onAppear {
                    proxy.scrollTo(current)
                    navigation.scroller = proxy
                }
            }
            .ignoresSafeArea()
            // ホームの横線の上に置く
            PageDots(count: AppPage.allCases.count,
                     current: Binding(get: { current.rawValue },
                                      set: { index in navigation.show(AppPage(rawValue: index) ?? .home) }))
        }
        .environment(\.appNavigation, navigation)
        .onAppear { navigation.connect(selection: $page, musicPath: $musicPath) }
        .onChange(of: model.mapDayRequest, initial: true) { _, day in
            if day != nil, current != .map { page = .map }
        }
        .onChange(of: reduceMotion, initial: true) { navigation.reduceMotion = reduceMotion }
        .modifier(ExpandedPlayerPresentation(navigation: navigation))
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
            HomeNavigationStack(navigation: homeNavigation)
                .environment(\.appBottomBarClearance, Self.dotsHeight)
        case .music:
            MusicNavigationStack(path: $musicPath) {
                MusicWorkspaceView()
                    .safeAreaPadding(.bottom, Self.dotsHeight)
            }
        }
    }
}
