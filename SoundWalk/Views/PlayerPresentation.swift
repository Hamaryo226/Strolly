import SwiftUI
import UIKit

/// UIKit の実際の表示完了を基準に、再生画面の重い処理を開始する。
/// タイマーによる推測を使わず、閉じる操作のキャンセルにも追従する。
@MainActor @Observable
final class PlayerPresentation {
    enum Phase { case opening, visible, closing }
    private(set) var phase: Phase = .opening
    private(set) var hasAppeared = false
    /// 出し始めた（UIKit が出す動きを始めた）。最初に作る部品を減らして、タップから動き始めるまでを短くするのに使う
    private(set) var hasStarted = false
    /// 閉じ始めた回数（UIKit が閉じる動きを始めるたびに増やす。描き直しは要らない）
    @ObservationIgnored private(set) var dismissals = 0
    /// バーから広げて出すときの、広がり始める場所（画面の座標）。nil なら広げない
    @ObservationIgnored var growOrigin: CGRect?
    /// プレイヤーを載せている UIKit の画面。開く・閉じる動きは、ここを Core Animation で動かす
    /// （SwiftUI のアニメーションでプレイヤー全体を動かすと、毎コマの描き直しが重く、動きがカクつく）
    @ObservationIgnored weak var hostView: UIView?

    init(growOrigin: CGRect? = nil) {
        self.growOrigin = growOrigin
    }
    var isVisible: Bool { phase == .visible }
    var isClosing: Bool { phase == .closing }

    func update(_ phase: Phase) {
        self.phase = phase
        if phase == .visible { hasAppeared = true }
    }

    func start() {
        if !hasStarted { hasStarted = true }
    }

    func noteDismissal() { dismissals += 1 }

    /// 画面を下へ distance だけ滑らせる（減速しながら、終わりがはっきりした動き）。終わったら戻る
    func slideOut(by distance: CGFloat, duration: Double) async {
        guard let view = hostView else { return }
        await withCheckedContinuation { done in
            let animator = UIViewPropertyAnimator(duration: duration,
                                                  controlPoint1: CGPoint(x: 0.25, y: 0.6),
                                                  controlPoint2: CGPoint(x: 0.4, y: 1)) {
                view.transform = CGAffineTransform(translationX: 0, y: distance)
            }
            animator.addCompletion { _ in done.resume() }
            animator.startAnimation()
        }
    }

    /// 滑らせた画面を元の位置に戻す（閉じ損ねたとき・閉じ終わったあと）
    func resetHost() {
        hostView?.transform = .identity
    }
}

struct PlayerPresentationReader: UIViewControllerRepresentable {
    let presentation: PlayerPresentation
    func makeUIViewController(context: Context) -> Probe { Probe(presentation: presentation) }
    func updateUIViewController(_ uiViewController: Probe, context: Context) {}

    final class Probe: UIViewController {
        let presentation: PlayerPresentation
        init(presentation: PlayerPresentation) {
            self.presentation = presentation
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        private var didGrow = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        /// プレイヤー全体を載せている画面（いちばん外側の親）
        private var host: UIView? {
            var controller: UIViewController = self
            while let parent = controller.parent { controller = parent }
            return controller.view
        }

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            guard let host else { return }
            presentation.hostView = host
            guard !didGrow, let origin = presentation.growOrigin, !origin.isEmpty else { return }
            didGrow = true
            grow(host, from: origin)
        }

        /// バーの枠から画面いっぱいへ広げる。画面を縮めてバーの位置に置き、上の部分だけを角丸で見せた状態から、元に戻す
        private func grow(_ host: UIView, from origin: CGRect) {
            let bounds = host.window?.bounds ?? host.bounds
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let scale = origin.width / size.width
            let start = CGAffineTransform(translationX: origin.minX - size.width / 2 + scale * size.width / 2,
                                          y: origin.minY - size.height / 2 + scale * size.height / 2)
                .scaledBy(x: scale, y: scale)
            let mask = UIView(frame: CGRect(x: 0, y: 0, width: size.width, height: origin.height / scale))
            mask.backgroundColor = .black
            mask.layer.cornerCurve = .continuous
            mask.layer.cornerRadius = origin.height / 2 / scale
            host.mask = mask
            host.transform = start
            let animator = UIViewPropertyAnimator(duration: 0.44, dampingRatio: 0.92) {
                host.transform = .identity
                mask.frame = CGRect(origin: .zero, size: size)
                mask.layer.cornerRadius = 55
            }
            animator.addCompletion { _ in
                if host.mask === mask { host.mask = nil }
            }
            animator.startAnimation()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            presentation.resetHost()
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            presentation.start()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            presentation.update(.visible)
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            presentation.noteDismissal()
            // 指で引いて閉じている間は、閉じ終わるまで知らせない（やめたら開いたまま）。
            // 閉じ始めに画面全体を描き直すと、弾いて閉じたときの速い動きと重なって引っかかる
            if let coordinator = transitionCoordinator, coordinator.isInteractive {
                coordinator.animate(alongsideTransition: nil) { [weak self] context in
                    if !context.isCancelled { self?.presentation.update(.closing) }
                }
                return
            }
            presentation.update(.closing)
            transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
                if context.isCancelled { self?.presentation.update(.visible) }
            }
        }
    }
}

struct PlayerChromeVisibility: ViewModifier {
    let visible: Bool
    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.16), value: visible)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}
