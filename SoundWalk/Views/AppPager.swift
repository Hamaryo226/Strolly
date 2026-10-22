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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: AppPage? = .home
    @State private var playerRequest = 0
    @State private var musicPath = NavigationPath()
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
                // 起動したときはホーム（scrollPosition の初めの値は、最初に並べるときには効かない）
                .onAppear {
                    proxy.scrollTo(AppPage.home)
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
            NavigationStack { MapScreen().safeAreaPadding(.bottom, Self.dotsHeight) }
        case .home:
            NavigationStack { HomeBentoView(onOpenPlayer: openPlayer).safeAreaPadding(.bottom, Self.dotsHeight) }
        case .music:
            NavigationStack(path: $musicPath) {
                MusicHomeView(onOpenPlayer: openPlayer)
                    .safeAreaPadding(.bottom, Self.dotsHeight)
                    .navigationDestination(for: MusicRoute.self) { MusicPage(route: $0, onOpenPlayer: openPlayer) }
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

/// iOS でアプリのアイコンをタップしたときの開き方をまねた、タイルからページへの移り方。
/// 1. 今の画面（ホーム）とタイルの部分を写し、上に重ねたウインドウに同じ見た目で出す（ここから下は見えない）
/// 2. 下のウインドウでページを移し、描き終えたページを写す
/// 3. 写したページを、タイルの枠・角の丸みから画面いっぱいへばねで広げる。初めはタイルの絵が乗っていて、
///    広がりながらページの絵に入れ替わる。後ろのホームは少し大きくなりながらぼけて暗くなる（アイコンが奥へ流れる感じ）
/// 4. 広がりきったらウインドウを外す（下には本物のページが同じ見た目である）
/// ページそのものを縮めないのは、地図・ナビゲーションバーなど UIKit の部品が縮めると崩れることがあるため
@MainActor
enum LaunchZoom {
    /// 動いている間の重ねたウインドウ
    private static var overlay: UIWindow?

    static func run(from source: CGRect, jump: @escaping () -> Void, completion: @escaping () -> Void) {
        guard overlay == nil, let window = keyWindow, let scene = window.windowScene,
              let home = snapshot(window, afterScreenUpdates: false) else {
            jump()
            completion()
            return
        }
        let screen = window.bounds
        let state = State()
        let overlay = UIWindow(windowScene: scene)
        overlay.frame = screen
        overlay.windowLevel = window.windowLevel + 1
        let host = UIHostingController(rootView: LaunchZoomView(home: home, tile: crop(home, to: source, in: screen),
                                                                source: source, screen: screen, state: state))
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        overlay.isHidden = false
        Self.overlay = overlay

        jump()
        // 移ったページが描かれるのを待って写す
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            state.page = snapshot(window, afterScreenUpdates: true)
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.9)) {
                    state.expanded = true
                } completion: {
                    overlay.isHidden = true
                    Self.overlay = nil
                    completion()
                }
                withAnimation(.easeOut(duration: 0.15)) { state.showsTile = false }
            }
        }
    }

    @Observable
    final class State {
        var page: UIImage?
        var expanded = false
        var showsTile = true
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    private static func snapshot(_ window: UIWindow, afterScreenUpdates: Bool) -> UIImage? {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
        }
    }

    /// 画面の写しから、タイルの部分を切り出す
    private static func crop(_ image: UIImage, to rect: CGRect, in screen: CGRect) -> UIImage? {
        let scale = image.scale
        let pixels = rect.intersection(screen).applying(CGAffineTransform(scaleX: scale, y: scale)).integral
        guard let cropped = image.cgImage?.cropping(to: pixels) else { return nil }
        return UIImage(cgImage: cropped, scale: scale, orientation: .up)
    }
}

private struct LaunchZoomView: View {
    let home: UIImage
    let tile: UIImage?
    let source: CGRect
    let screen: CGRect
    let state: LaunchZoom.State

    /// タイルの角の丸み（ホームのタイルと同じ）
    static let tileCorner: CGFloat = 22
    /// 広がりきったときの角の丸み（画面の角に近い）
    static let screenCorner: CGFloat = 55

    var body: some View {
        let expanded = state.expanded
        let frame = expanded ? screen : source
        ZStack(alignment: .topLeading) {
            Color.black
            Image(uiImage: home)
                .resizable()
                .frame(width: screen.width, height: screen.height)
                // タイルのあたりを中心に、奥へ進むように大きくなる
                .scaleEffect(expanded ? 1.15 : 1,
                             anchor: UnitPoint(x: source.midX / max(screen.width, 1), y: source.midY / max(screen.height, 1)))
                .blur(radius: expanded ? 14 : 0)
                .overlay { Color.black.opacity(expanded ? 0.3 : 0) }
            ZStack {
                if let page = state.page {
                    // アプリの画面と同じく、幅を合わせて縮めた絵を、上下を切り抜いて見せる
                    Image(uiImage: page)
                        .resizable()
                        .scaledToFill()
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                }
                if let tile {
                    Image(uiImage: tile)
                        .resizable()
                        .scaledToFill()
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                        .opacity(state.showsTile ? 1 : 0)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .clipShape(RoundedRectangle(cornerRadius: expanded ? Self.screenCorner : Self.tileCorner, style: .continuous))
            .offset(x: frame.minX, y: frame.minY)
        }
        .frame(width: screen.width, height: screen.height, alignment: .topLeading)
        .ignoresSafeArea()
    }
}
