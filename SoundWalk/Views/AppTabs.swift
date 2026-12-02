import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var appBottomBarClearance: CGFloat = 0
}

extension View {
    /// NavigationStack 内の各ページで、下のバーが覆う分までスクロールできるようにする。
    func appBottomBarSafeArea() -> some View { modifier(AppBottomBarSafeArea()) }
}

private struct AppBottomBarSafeArea: ViewModifier {
    @Environment(\.appBottomBarClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaPadding(.bottom, clearance)
    }
}

/// ホーム・地図・音楽の3つの入口。再生・検索は音楽のページに集約する。
/// タブと共通のミニプレイヤーを、画面下の一列に並べる。
/// iOS 25 までは横に送るページ（`AppPager`）を使う
@available(iOS 26.0, *)
struct AppTabs: View {
    enum AppTab: Int, CaseIterable {
        case home, map, music

        init(_ page: AppPage) {
            switch page {
            case .home: self = .home
            case .map: self = .map
            case .music: self = .music
            }
        }

        var page: AppPage {
            switch self {
            case .home: .home
            case .map: .map
            case .music: .music
            }
        }

        var title: String {
            switch self {
            case .home: "ホーム"
            case .map: "地図"
            case .music: "音楽"
            }
        }

        var symbol: String {
            switch self {
            case .home: "house.fill"
            case .map: "map.fill"
            case .music: "waveform"
            }
        }
    }

    @Environment(\.reducesMotion) private var reduceMotion
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .caption2) private var scaledBarHeight = AppBottomBar.tabHeight
    // 長く眠ったあとに画面を作り直しても、選んでいたタブ・重ねたページ・プレイヤーに戻す（`Remembered`）
    @Remembered("tab") private var selection: AppTab = AppTab(AppPage.initial)
    @State private var navigation = AppNavigation(style: .tabs)
    @State private var quickActions: MiniPlayerQuickActionsSession?
    @State private var trackActions = TrackActions()
    @State private var keyboardVisible = false
    @Namespace private var playerZoom
    @State private var homeNavigation = HomeNavigation()
    @Remembered("musicPath") private var musicPath: [MusicStackEntry] = []
    /// ミュージックアプリと同じ、選んでいるタブの色（タブの中身は、アプリのいつもの色に戻す）
    static let tint = AppleMusicBrandColor.pink

    var body: some View {
        GeometryReader { page in
            let layout = AppBottomBar.Layout(availableWidth: page.size.width, expandedHeight: expandedBarHeight,
                                             bottomSafeArea: page.safeAreaInsets.bottom)
            tabs
                .environment(\.appBottomBarClearance, keyboardVisible ? 0 : layout.scrollClearance)
                .accessibilityHidden(quickActions != nil)
                .frame(width: page.size.width, height: page.size.height)
        }
        .overlay {
            // キーボードが出入りしても、ドックの基準はウィンドウの下端に留める。
            GeometryReader { viewport in
                let layout = AppBottomBar.Layout(availableWidth: viewport.size.width, expandedHeight: expandedBarHeight,
                                                 bottomSafeArea: viewport.safeAreaInsets.bottom)
                AppBottomBarPresentation(selection: selection, homeNavigation: homeNavigation,
                                         keyboardVisible: keyboardVisible, quickActions: $quickActions,
                                         layout: layout, onSelect: select, navigation: navigation)
                    .offset(y: -layout.bottomPadding)
                    .frame(width: viewport.size.width, height: viewport.size.height, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .overlay { quickActionsOverlay }
        .onChange(of: selection) {
            closeQuickActions()
        }
        .onChange(of: model.mapDayRequest, initial: true) { _, day in
            if day != nil, selection != .map { selection = .map }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
        }
        .environment(\.appNavigation, navigation)
        .environment(\.playerZoomNamespace, reduceMotion ? nil : playerZoom)
        .environment(\.showsNowPlayingBar, false)
        .onAppear {
            let tab = $selection
            navigation.connect(selection: Binding(get: { tab.wrappedValue.page }, set: { page, transaction in
                if let page { tab.transaction(transaction).wrappedValue = AppTab(page) }
            }), musicPath: $musicPath)
        }
        .onChange(of: reduceMotion, initial: true) { navigation.reduceMotion = reduceMotion }
        .modifier(ExpandedPlayerPresentation(navigation: navigation))
    }

    private var expandedBarHeight: CGFloat { min(76, max(AppBottomBar.tabHeight, scaledBarHeight)) }

    private var quickActionsOverlay: some View {
        Group {
            if let session = quickActions {
                GeometryReader { proxy in
                    let viewport = proxy.frame(in: .global)
                    let source = session.source.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
                    MiniPlayerQuickActions(source: source, viewport: viewport, session: session,
                                           onAction: { performQuickAction($0, from: session) },
                                           onDismiss: { if quickActions === session { closeQuickActions() } })
                        .onChange(of: viewport.size) { if quickActions === session { closeQuickActions() } }
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: quickActions != nil)
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { selection }, set: select)) {
            Tab(AppTab.home.title, systemImage: AppTab.home.symbol, value: AppTab.home) {
                VisitedTab(isSelected: selection == .home) {
                    HomeNavigationStack(navigation: homeNavigation)
                }
                .environment(\.isAppPageActive, selection == .home)
                .softTopEdge()
                .tint(.blue)
                .toolbarVisibility(.hidden, for: .tabBar)
            }
            Tab(AppTab.map.title, systemImage: AppTab.map.symbol, value: AppTab.map) {
                VisitedTab(isSelected: selection == .map) {
                    NavigationStack {
                        MapScreen()
                            .navigationScope("map")
                            .appBottomBarSafeArea()
                    }
                }
                .environment(\.isAppPageActive, selection == .map)
                .softTopEdge()
                .tint(.blue)
                .toolbarVisibility(.hidden, for: .tabBar)
            }
            Tab(AppTab.music.title, systemImage: AppTab.music.symbol, value: AppTab.music) {
                VisitedTab(isSelected: selection == .music) {
                    MusicNavigationStack(path: $musicPath) {
                        MusicWorkspaceView()
                            .appBottomBarSafeArea()
                    }
                }
                .environment(\.isAppPageActive, selection == .music)
                .softTopEdge()
                .tint(Self.tint)
                .toolbarVisibility(.hidden, for: .tabBar)
            }

        }
        .tabBarMinimizeBehavior(.never)
        .tint(Self.tint)
    }

    /// タブバーの選択は、システムが用意したトランザクションでそのまま反映する。
    private func select(_ tab: AppTab) {
        if tab == .music, selection == .music {
            musicPath = []
            navigation.focusMusic()
        } else {
            selection = tab
        }
    }

    private func closeQuickActions() { quickActions = nil }

    private func performQuickAction(_ action: MiniPlayerQuickAction, from session: MiniPlayerQuickActionsSession) {
        guard quickActions === session else { return }
        closeQuickActions()
        switch action {
        case .previous: model.queuePlayerCommand(.previous)
        case .favorite: trackActions.perform(.addToFavorites, trackID: session.trackID)
        case .next: model.queuePlayerCommand(.next)
        }
    }
}

/// 最初に選ばれたときに画面を作り、タブを離れた後も画面の状態を保持する。
private struct VisitedTab<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: () -> Content
    @State private var hasVisited = false

    var body: some View {
        Group {
            if isSelected || hasVisited { content() }
        }
        .onChange(of: isSelected, initial: true) { _, selected in
            if selected && !hasVisited { hasVisited = true }
        }
    }
}

@available(iOS 26.0, *)
private struct AppBottomBarPresentation: View {
    let selection: AppTabs.AppTab
    let homeNavigation: HomeNavigation
    let keyboardVisible: Bool
    @Binding var quickActions: MiniPlayerQuickActionsSession?
    let layout: AppBottomBar.Layout
    let onSelect: (AppTabs.AppTab) -> Void
    let navigation: AppNavigation
    // バーを隠しても、戻った瞬間は最後に表示していた再生情報を使う。
    @StateObject private var playback = MusicMiniPlayer.PlaybackState()

    var body: some View {
        // 設定の出入りを監視する範囲を下のバーだけにする。
        let visible = !keyboardVisible && !(selection == .home && homeNavigation.isShowingSettings)
        // 設定を往復するたびに UITabBar のインスタンスとガラスのホストを作り直さない。
        AppBottomBar(selection: selection, isVisible: visible, quickActions: $quickActions, layout: layout,
                     onSelect: onSelect, navigation: navigation, playback: playback)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible || quickActions != nil)
            .animation(nil, value: visible)
            .onChange(of: visible) { _, visible in
                if !visible, quickActions != nil { quickActions = nil }
            }
    }
}

/// タブとプレイヤーを横に並べ、操作する側を広げる。
@available(iOS 26.0, *)
private struct AppBottomBar: View {
    static let tabHeight: CGFloat = 60

    struct Layout {
        static let spacing: CGFloat = 8
        let rowWidth: CGFloat
        let expandedHeight: CGFloat
        let bottomPadding: CGFloat

        init(availableWidth: CGFloat, expandedHeight: CGFloat, bottomSafeArea: CGFloat) {
            rowWidth = min(520, max(0, availableWidth - 40))
            self.expandedHeight = expandedHeight
            // 60pt のタブの下端を基準にし、大きな文字でプレイヤーが高くなっても中心を動かさない。
            let tabBottomGap = max(12, bottomSafeArea + 4 - min(16, max(0, bottomSafeArea - 8)))
            let expansionBelowTab = (expandedHeight - AppBottomBar.tabHeight) / 2
            bottomPadding = tabBottomGap - bottomSafeArea - expansionBelowTab
        }

        var tabStripWidth: CGFloat { max(AppBottomBar.tabHeight, rowWidth - AppBottomBar.tabHeight - Self.spacing) }
        var scrollClearance: CGFloat { expandedHeight + bottomPadding + 8 }
    }

    let selection: AppTabs.AppTab
    let isVisible: Bool
    @Binding var quickActions: MiniPlayerQuickActionsSession?
    let layout: Layout
    let onSelect: (AppTabs.AppTab) -> Void
    let navigation: AppNavigation
    let playback: MusicMiniPlayer.PlaybackState

    @Environment(\.reducesMotion) private var reduceMotion
    @State private var playerFocused = false
    private var expandedHeight: CGFloat { layout.expandedHeight }

    var body: some View {
        // 文字サイズに応じた高さは、曲名が表示されるプレイヤーの展開時に使う。
        let height = playerFocused ? expandedHeight : Self.tabHeight
        let tabsWidth = playerFocused ? height : layout.tabStripWidth
        let playerWidth = playerFocused ? max(height, layout.rowWidth - height - Layout.spacing) : height

        GlassEffectContainer(spacing: 6) {
            HStack(spacing: Layout.spacing) {
                Color.clear
                    .allowsHitTesting(false)
                    .frame(width: tabsWidth, height: height)
                    .overlay(alignment: .leading) {
                        if isVisible && playerFocused {
                            compactTab
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }

                if isVisible {
                    MusicMiniPlayer(isInline: true, onTap: { [navigation] in navigation.openPlayer(from: $0) },
                                    onLayout: { PlayerOrigin.frame = $0 },
                                    showsNextTrack: playerWidth >= 208,
                                    onShowControls: playerFocused ? nil : { playerFocused = true },
                                    quickActions: $quickActions, playback: playback)
                        .frame(width: playerWidth, height: height)
                        .clipShape(.capsule)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityIdentifier("tabs.miniPlayer")
                        .transition(.identity)
                } else {
                    Color.clear.frame(width: playerWidth, height: height)
                }
            }
        }
        // 展開で高さが変わっても、行の中心とスクロールの余白を保つ。
        .frame(width: layout.rowWidth, height: expandedHeight, alignment: .leading)
        .onChange(of: selection) { playerFocused = false }
        .onChange(of: isVisible) { _, visible in
            guard !visible, playerFocused else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { playerFocused = false }
        }
        .onChange(of: playerFocused) { _, expanded in if expanded { quickActions = nil } }
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.26), value: playerFocused)
        .overlay(alignment: .leading) {
            // ネイティブのタブは、プレイヤーに合わせて伸縮する行の外で寸法を確定する。
            let showsTabs = isVisible && !playerFocused
            NativeBottomTabs(selection: selection, visibleWidth: layout.tabStripWidth,
                             isVisible: showsTabs, onSelect: onSelect)
                .frame(width: layout.tabStripWidth, height: Self.tabHeight)
                .transaction { $0.animation = nil }
                .allowsHitTesting(showsTabs)
                .accessibilityHidden(!showsTabs)
        }
    }

    private var compactTab: some View {
        Button { playerFocused = false } label: {
            Image(systemName: selection.symbol)
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(AppTabs.tint)
                .frame(width: expandedHeight, height: expandedHeight)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(selection.title)
        .accessibilityHint("タブを表示")
        .accessibilityAddTraits(.isSelected)
        .accessibilityAction(.escape) { playerFocused = false }
        .accessibilityIdentifier("app.tab.\(selection)")
    }
}

/// ページの状態は SwiftUI の TabView、レンズとタッチ操作はシステムの UITabBar が持つ。
@available(iOS 26.0, *)
private struct NativeBottomTabs: UIViewRepresentable {
    let selection: AppTabs.AppTab
    let visibleWidth: CGFloat
    let isVisible: Bool
    let onSelect: (AppTabs.AppTab) -> Void

    func makeUIView(context: Context) -> TabBarHost {
        let host = TabBarHost()
        host.bar.tintColor = UIColor(AppTabs.tint)
        host.bar.delegate = context.coordinator
        host.bar.items = context.coordinator.items
        host.bar.accessibilityIdentifier = "app.bottomBar.tabs"
        return host
    }

    func updateUIView(_ host: TabBarHost, context: Context) {
        let coordinator = context.coordinator
        coordinator.onSelect = onSelect
        let bar = host.bar
        let selectedItem = coordinator.items[selection.rawValue]
        if bar.selectedItem != selectedItem {
            bar.selectedItem = selectedItem
        }
        host.setBarVisible(isVisible)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TabBarHost, context: Context) -> CGSize? {
        CGSize(width: visibleWidth, height: AppBottomBar.tabHeight)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class TabBarHost: UIView {
        // UIKit のカプセル外の描画余白。ホストの表示寸法・タッチ領域には含めない。
        private static let horizontalOverhang: CGFloat = 20
        private static let bottomOverhang: CGFloat = 21
        let bar = UITabBar()

        override init(frame: CGRect) {
            super.init(frame: frame)
            autoresizesSubviews = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func setBarVisible(_ visible: Bool) {
            guard visible != (bar.superview === self) else { return }
            if visible {
                UIView.performWithoutAnimation {
                    positionBar()
                    addSubview(bar)
                    // 回転や画面遷移の前に計算された内部レイアウトを持ち越さない。
                    bar.setNeedsLayout()
                    bar.layoutIfNeeded()
                }
            } else {
                // 非表示中は VoiceOver からも外し、復帰には同じバーを使う。
                bar.removeFromSuperview()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // 非表示中に画面を回転した場合も、表示前に新しい幅を反映する。
            positionBar()
        }

        private func positionBar() {
            // UIKit の描画枠は表示行の上端と共通の高さを基準にする。
            // 親の高さやセーフエリアを使うと、ガラスの厚さと中心が変わる。
            let frame = CGRect(x: -Self.horizontalOverhang, y: 0,
                               width: bounds.width + 2 * Self.horizontalOverhang,
                               height: AppBottomBar.tabHeight + Self.bottomOverhang)
            if bar.frame != frame {
                UIView.performWithoutAnimation { bar.frame = frame }
            }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            bar.superview === self && super.point(inside: point, with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarDelegate {
        let items = AppTabs.AppTab.allCases.map { tab in
            let item = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.symbol), tag: tab.rawValue)
            item.accessibilityIdentifier = "app.tab.\(tab)"
            return item
        }
        var onSelect: ((AppTabs.AppTab) -> Void)?

        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            if let tab = AppTabs.AppTab(rawValue: item.tag) { onSelect?(tab) }
        }
    }
}
