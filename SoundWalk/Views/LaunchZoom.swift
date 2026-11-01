import SwiftUI
import UIKit

/// iOS でアプリのアイコンをタップしたときの開き方をまねた、タイルからページへの移り方。
/// 1. 今の画面（ホーム）とタイルの部分を写し、上に重ねたウインドウに同じ見た目で出す（ここから下は見えない）
/// 2. 下のウインドウでページを移し、描き終えたページを写す
/// 3. 写したページを、タイルの枠・角の丸みから画面いっぱいへばねで広げる。初めはタイルの絵が乗っていて、
///    広がりながらページの絵に入れ替わる。後ろのホームは少し大きくなりながらぼけて暗くなる（アイコンが奥へ流れる感じ）
/// 4. 広がりきったらウインドウを外す（下には本物のページが同じ見た目である）
///
/// 下のタブバー（iOS 26。再生中の曲も）はページをまたいで1つなので、写しには入れず、重ねる面もタブバーのすぐ下に入れる
/// （タブバーごと写して広げると、タブバーもタイルから広がって、新しいタブバーが出てくるように見える）。
/// 写すときだけタブバー（とページを写すときは重ねた面も）を隠して画面全体を写す。部品ごとに写すと、
/// タブの切り替えの途中でまだ透明な新しいページが写らず、ホームが写ってしまう
/// ページそのものを縮めないのは、地図・ナビゲーションバーなど UIKit の部品が縮めると崩れることがあるため
@MainActor
enum LaunchZoom {
    /// 動いている間の重ねた面（タブバーの下に入れた面か、上に重ねたウインドウ）
    private static var overlay: UIView?

    static func run(from source: CGRect, jump: @escaping () -> Void, completion: @escaping () -> Void) {
        guard overlay == nil, let window = keyWindow, let scene = window.windowScene else {
            jump()
            completion()
            return
        }
        let chrome = tabBarChrome(in: window)
        guard let home = snapshot(window, hiding: [chrome]) else {
            jump()
            completion()
            return
        }
        let screen = window.bounds
        let state = State()
        let host = UIHostingController(rootView: LaunchZoomView(home: home, tile: crop(home, to: source, in: screen),
                                                                source: source, screen: screen, state: state))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.accessibilityElementsHidden = true
        host.view.accessibilityIdentifier = "launch-zoom-overlay"
        let finish: () -> Void
        if let chrome, let root = chrome.superview {
            // タブバーのすぐ下に入れる（タブバーは本物がそのまま上に残る）
            host.view.frame = window.convert(screen, to: root)
            root.insertSubview(host.view, belowSubview: chrome)
            overlay = host.view
            finish = { host.view.removeFromSuperview() }
        } else {
            let cover = LaunchZoomWindow(windowScene: scene)
            cover.frame = screen
            cover.windowLevel = window.windowLevel + 1
            cover.rootViewController = host
            cover.isHidden = false
            overlay = cover
            finish = { cover.isHidden = true }
        }

        let observer = LaunchZoomScrollObserver()
        window.addGestureRecognizer(observer.pan)
        var finished = false
        let finishOnce: () -> Void = {
            guard !finished else { return }
            finished = true
            observer.onScroll = nil
            window.removeGestureRecognizer(observer.pan)
            finish()
            Self.overlay = nil
            completion()
        }
        observer.onScroll = {
            // 触った時点で本物のページへ引き継ぎ、スクロールの動きをすぐ見せる。
            UIView.animate(withDuration: 0.1, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                host.view.alpha = 0
            } completion: { _ in finishOnce() }
        }

        jump()
        // 移ったページが描かれるのを待って写す（同じウインドウに入れた面とタブバーは隠して写す）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            guard !finished else { return }
            state.page = snapshot(window, hiding: chrome == nil ? [] : [chrome, host.view])
            DispatchQueue.main.async {
                guard !finished else { return }
                var animation = Animation.spring(response: 0.36, dampingFraction: 0.9)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--launch-zoom-slow-test") { animation = .easeInOut(duration: 3) }
                #endif
                withAnimation(animation) {
                    state.expanded = true
                } completion: {
                    finishOnce()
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

    /// 下のタブバーと、その上の再生中の曲をまとめた部品（iOS 26 の TabView）。なければ nil
    private static func tabBarChrome(in window: UIWindow) -> UIView? {
        func find(_ view: UIView) -> UIView? {
            if view is UITabBar { return view }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        guard let tabBar = find(window), !tabBar.isHidden else { return nil }
        // タブバーと再生中の曲をまとめた入れ物（なければタブバーの入れ物）
        var candidate: UIView? = tabBar
        while let view = candidate, view !== window {
            if String(describing: type(of: view)).contains("TabBarContainerWrapper") { return view }
            candidate = view.superview
        }
        return tabBar.superview
    }

    /// 画面全体を写す。hiding の部品は、写す間だけ隠す（隠したら、それを反映してから写す）
    private static func snapshot(_ window: UIWindow, hiding views: [UIView?]) -> UIImage? {
        let hidden = views.compactMap { $0 }.filter { !$0.isHidden }
        hidden.forEach { $0.isHidden = true }
        defer { hidden.forEach { $0.isHidden = false } }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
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

/// iOS 25 以前の別ウインドウの演出でも、タッチは元のウインドウへ届ける。
private final class LaunchZoomWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

@MainActor
private final class LaunchZoomScrollObserver: NSObject, UIGestureRecognizerDelegate {
    var onScroll: (() -> Void)?
    lazy var pan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        return pan
    }()

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began else { return }
        let action = onScroll
        onScroll = nil
        action?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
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
