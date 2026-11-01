import SwiftUI
import UIKit

@MainActor
final class WeakMusicZoomAnchor {
    weak var view: UIView?
    let cornerRadius: CGFloat
    var image: UIImage?

    init(view: UIView, cornerRadius: CGFloat) {
        self.view = view
        self.cornerRadius = cornerRadius
    }
}

/// UIKit のページ切り替えと、ジャケットへ戻る映像の寿命を分ける。
/// 戻ることが確定したら先に pop を完了し、操作を通す overlay で残りの映像を描く。
/// ScrollView やジャケット本体を移動・再生成しないので、戻る映像の途中でもスクロールできる。
@MainActor
final class MusicZoomNavigation: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    private static var associationKey: UInt8 = 0
    private weak var navigation: UINavigationController?
    private weak var forwardedDelegate: UINavigationControllerDelegate?
    private var pending: WeakMusicZoomAnchor?
    private var sources: [ObjectIdentifier: WeakMusicZoomAnchor] = [:]
    private var edge: UIScreenEdgePanGestureRecognizer?
    private var interaction: MusicZoomInteraction?
    private var presentation: MusicZoomPresentation?

    static func prepare(anchor: WeakMusicZoomAnchor) {
        guard #available(iOS 18.0, *), !UIAccessibility.isReduceMotionEnabled,
              let view = anchor.view, view.window != nil else { return }
        var responder: UIResponder? = view
        var navigation: UINavigationController?
        while let current = responder {
            if let controller = current as? UIViewController, let nav = controller.navigationController {
                navigation = nav
                break
            }
            responder = current.next
        }
        guard let navigation else { return }
        let coordinator: MusicZoomNavigation
        if let existing = objc_getAssociatedObject(navigation, &associationKey) as? MusicZoomNavigation {
            coordinator = existing
        } else {
            coordinator = MusicZoomNavigation()
            coordinator.navigation = navigation
            objc_setAssociatedObject(navigation, &associationKey, coordinator, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let edge = UIScreenEdgePanGestureRecognizer(target: coordinator, action: #selector(coordinator.drag(_:)))
            edge.edges = .left
            edge.delegate = coordinator
            edge.isEnabled = false
            navigation.view.addGestureRecognizer(edge)
            // enabled を上書きすると SwiftUI が次の通常ページで戻せなくなる。
            // 独自の edge が無効なページでは、標準の戻るジェスチャーへそのまま渡す。
            navigation.interactivePopGestureRecognizer?.require(toFail: edge)
            coordinator.edge = edge
        }
        coordinator.presentation?.finishVisual()
        if let window = view.window {
            let frame = view.convert(view.bounds, to: window)
            if frame.width > 0, frame.height > 0 {
                anchor.image = UIGraphicsImageRenderer(size: frame.size).image { _ in
                    window.drawHierarchy(in: window.bounds.offsetBy(dx: -frame.minX, dy: -frame.minY), afterScreenUpdates: false)
                }
            }
        }
        if navigation.delegate !== coordinator {
            coordinator.forwardedDelegate = navigation.delegate
            navigation.delegate = coordinator
        }
        coordinator.pending = anchor
    }

    // SwiftUI の navigation path / toolbar の更新は元の delegate に任せる。
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || forwardedDelegate?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        if forwardedDelegate?.responds(to: selector) == true { return forwardedDelegate }
        return super.forwardingTarget(for: selector)
    }

    func navigationController(_ navigationController: UINavigationController,
                              animationControllerFor operation: UINavigationController.Operation,
                              from fromVC: UIViewController, to toVC: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let anchor: WeakMusicZoomAnchor?
        if operation == .push, let pending {
            self.pending = nil
            if pending.view?.isDescendant(of: fromVC.view) == true {
                sources[ObjectIdentifier(toVC)] = pending
                anchor = pending
            } else {
                anchor = nil
            }
        } else if operation == .pop {
            pending = nil
            anchor = sources[ObjectIdentifier(fromVC)]
        } else {
            anchor = nil
        }
        guard let anchor, !UIAccessibility.isReduceMotionEnabled else {
            return forwardedDelegate?.navigationController?(navigationController, animationControllerFor: operation,
                                                            from: fromVC, to: toVC)
        }
        return MusicZoomAnimator(anchor: anchor, isPop: operation == .pop, owner: self)
    }

    func navigationController(_ navigationController: UINavigationController,
                              interactionControllerFor animationController: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        if animationController is MusicZoomAnimator { return interaction }
        return forwardedDelegate?.navigationController?(navigationController, interactionControllerFor: animationController)
    }

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        forwardedDelegate?.navigationController?(navigationController, willShow: viewController, animated: animated)
    }

    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        forwardedDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
        let existing = Set(navigationController.viewControllers.map(ObjectIdentifier.init))
        sources = sources.filter { existing.contains($0.key) }
        let custom = sources[ObjectIdentifier(viewController)] != nil && !UIAccessibility.isReduceMotionEnabled
        edge?.isEnabled = custom
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let navigation, navigation.transitionCoordinator == nil,
              navigation.viewControllers.count > 1, let top = navigation.topViewController,
              sources[ObjectIdentifier(top)] != nil, !UIAccessibility.isReduceMotionEnabled,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let velocity = pan.velocity(in: navigation.view)
        return velocity.x > 0 && abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 左端からの横移動だけは戻る操作を優先。通常の縦横スクロールでは edge が
        // すぐに失敗するので、一覧を待たせたり、delegate を置き換えたりしない。
        gestureRecognizer === edge && otherGestureRecognizer === (otherGestureRecognizer.view as? UIScrollView)?.panGestureRecognizer
    }

    @objc private func drag(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard let navigation else { return }
        let width = max(navigation.view.bounds.width, 1)
        let progress = min(max(gesture.translation(in: navigation.view).x / width, 0), 1)
        switch gesture.state {
        case .began:
            guard let top = navigation.topViewController, let anchor = sources[ObjectIdentifier(top)] else { return }
            presentation?.finishVisual()
            interaction = MusicZoomInteraction(anchor: anchor, owner: self)
            navigation.popViewController(animated: true)
        case .changed:
            interaction?.update(progress, translation: gesture.translation(in: navigation.view))
        case .ended:
            let projected = progress + gesture.velocity(in: navigation.view).x / width * 0.18
            interaction?.end(commit: projected > 0.35, velocity: gesture.velocity(in: navigation.view).x / width)
            interaction = nil
        case .cancelled, .failed:
            interaction?.end(commit: false)
            interaction = nil
        default: break
        }
    }

    fileprivate func retain(_ presentation: MusicZoomPresentation) {
        self.presentation?.finishVisual()
        self.presentation = presentation
        presentation.onFinish = { [weak self, weak presentation] in
            if self?.presentation === presentation { self?.presentation = nil }
        }
    }
}

@MainActor
private final class MusicZoomAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let anchor: WeakMusicZoomAnchor
    let isPop: Bool
    weak var owner: MusicZoomNavigation?

    init(anchor: WeakMusicZoomAnchor, isPop: Bool, owner: MusicZoomNavigation) {
        self.anchor = anchor
        self.isPop = isPop
        self.owner = owner
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval { 0.32 }

    func animateTransition(using context: UIViewControllerContextTransitioning) {
        guard let presentation = MusicZoomPresentation(context: context, anchor: anchor, isPop: isPop) else {
            if let to = context.view(forKey: .to) { context.containerView.addSubview(to) }
            context.completeTransition(true)
            return
        }
        owner?.retain(presentation)
        presentation.commit()
    }
}

@MainActor
private final class MusicZoomInteraction: NSObject, UIViewControllerInteractiveTransitioning {
    let anchor: WeakMusicZoomAnchor
    weak var owner: MusicZoomNavigation?
    private var presentation: MusicZoomPresentation?
    var wantsInteractiveStart: Bool { true }

    init(anchor: WeakMusicZoomAnchor, owner: MusicZoomNavigation) {
        self.anchor = anchor
        self.owner = owner
    }

    func startInteractiveTransition(_ context: UIViewControllerContextTransitioning) {
        guard let presentation = MusicZoomPresentation(context: context, anchor: anchor, isPop: true) else {
            context.cancelInteractiveTransition()
            context.completeTransition(false)
            return
        }
        self.presentation = presentation
        owner?.retain(presentation)
    }

    func update(_ progress: CGFloat, translation: CGPoint) { presentation?.update(progress, translation: translation) }
    func end(commit: Bool, velocity: CGFloat = 0) {
        if commit { presentation?.commit(velocity: velocity) } else { presentation?.cancel(velocity: velocity) }
        presentation = nil
    }
}

@MainActor
private final class MusicZoomPresentation: NSObject {
    private var context: UIViewControllerContextTransitioning?
    private let anchor: WeakMusicZoomAnchor
    private let isPop: Bool
    private weak var window: UIWindow?
    private let originalWindowBounds: CGRect
    private let overlay = UIView()
    private let viewport = UIView()
    private let snapshot: UIView
    private let artwork = UIImageView()
    private var backdrop: UIView?
    private let fullFrame: CGRect
    private var sourceFrame: CGRect
    private let fromView: UIView
    private let wasHidden: Bool
    private var progress: CGFloat = 0
    private var displayLink: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    private var startProgress: CGFloat = 0
    private var endProgress: CGFloat = 1
    private var duration: TimeInterval = 0.32
    private var translation: CGPoint?
    private var settleFrame: CGRect?
    private var settleCorner: CGFloat = 0
    private var settleFraction: CGFloat = 0
    private var initialSlope: Double = 0
    private var momentum = CGRect.zero
    private var momentumWeight: CGFloat = 0
    private var isFinished = false
    var onFinish: (() -> Void)?

    init?(context: UIViewControllerContextTransitioning, anchor: WeakMusicZoomAnchor, isPop: Bool) {
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to),
              let toController = context.viewController(forKey: .to),
              let window = context.containerView.window else { return nil }
        self.context = context
        self.anchor = anchor
        self.isPop = isPop
        self.window = window
        self.originalWindowBounds = window.bounds
        self.fromView = from
        self.wasHidden = from.isHidden
        to.frame = context.finalFrame(for: toController)
        if isPop { context.containerView.insertSubview(to, belowSubview: from) }
        else { context.containerView.addSubview(to) }
        to.layoutIfNeeded()
        let page = isPop ? from : to
        guard let snapshot = page.snapshotView(afterScreenUpdates: !isPop) else { return nil }
        self.snapshot = snapshot
        self.fullFrame = page.convert(page.bounds, to: window)
        if let source = anchor.view, source.window === window {
            self.sourceFrame = source.convert(source.bounds, to: window)
        } else {
            self.sourceFrame = fullFrame.insetBy(dx: fullFrame.width * 0.15, dy: fullFrame.height * 0.15)
        }
        super.init()
        overlay.frame = window.bounds
        overlay.clipsToBounds = true
        // 映像は絶対にタッチを受け取らない。背後の実際の一覧に直接届ける。
        overlay.isUserInteractionEnabled = false
        overlay.accessibilityIdentifier = "music-zoom-overlay"
        overlay.accessibilityElementsHidden = true
        if !isPop, let backdrop = from.snapshotView(afterScreenUpdates: false) {
            backdrop.frame = from.convert(from.bounds, to: window)
            overlay.addSubview(backdrop)
            self.backdrop = backdrop
        }
        viewport.layer.cornerCurve = .continuous
        viewport.clipsToBounds = true
        snapshot.frame = CGRect(origin: .zero, size: fullFrame.size)
        viewport.addSubview(snapshot)
        artwork.image = anchor.image
        artwork.contentMode = .scaleAspectFill
        artwork.clipsToBounds = true
        viewport.addSubview(artwork)
        overlay.addSubview(viewport)
        window.addSubview(overlay)
        if isPop { from.isHidden = true }
        render()
    }

    func update(_ progress: CGFloat, translation: CGPoint) {
        guard context != nil, !isFinished else { return }
        self.progress = progress
        self.translation = translation
        context?.updateInteractiveTransition(progress)
        render()
    }

    func commit(velocity: CGFloat = 0) {
        guard let context, !isFinished else { return }
        // 見た目の縮小を待たず、navigation と hit testing はここで復帰させる。
        fromView.isHidden = wasHidden
        if context.isInteractive { context.finishInteractiveTransition() }
        self.context = nil
        context.completeTransition(true)
        animate(to: 1, velocity: velocity)
    }

    func cancel(velocity: CGFloat = 0) {
        guard let context, !isFinished else { return }
        context.cancelInteractiveTransition()
        animate(to: 0, velocity: velocity)
    }

    private func animate(to target: CGFloat, velocity: CGFloat) {
        // 離した瞬間に表示されている位置から着地させる。ドラッグから別の軌道へ飛ばさない。
        settleFrame = viewport.frame
        settleCorner = viewport.layer.cornerRadius
        settleFraction = 0
        translation = nil
        startProgress = progress
        endProgress = target
        startedAt = CACurrentMediaTime()
        duration = 0.28 * max(0.55, Double(abs(target - progress)))
        let speed = min(5, max(-5, velocity)) * CGFloat(duration)
        // 引いた方向の速度も残す。着地点が左でも、離した瞬間に右向きの速度を反転させない。
        momentum = CGRect(x: fullFrame.width * speed, y: fullFrame.height * 0.11 * speed,
                          width: -fullFrame.width * 0.22 * speed, height: -fullFrame.height * 0.22 * speed)
        momentumWeight = 0
        let direction: CGFloat = target > progress ? 1 : -1
        initialSlope = min(3, max(0, Double(velocity * direction) * duration / max(Double(abs(target - progress)), 0.1)))
        if velocity == 0 && progress == 0 { initialSlope = 3 }
        #if DEBUG
        // UI テストで「映像がまだ動いている間」のスクロールを判定するためだけに延ばす。
        if ProcessInfo.processInfo.arguments.contains("--music-zoom-slow-test") { duration = 3 }
        #endif
        displayLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let window, window.bounds == originalWindowBounds else { finishVisual(); return }
        let elapsed = min(max((CACurrentMediaTime() - startedAt) / duration, 0), 1)
        // 終点の速度はゼロ。始点は指を離した速度を引き継ぐ単調な Hermite 曲線。
        let eased = (-2 * pow(elapsed, 3) + 3 * pow(elapsed, 2))
            + (pow(elapsed, 3) - 2 * pow(elapsed, 2) + elapsed) * initialSlope
        let smooth = -2 * pow(elapsed, 3) + 3 * pow(elapsed, 2)
        let hasMomentum = momentum.origin.x != 0
        settleFraction = CGFloat(hasMomentum ? smooth : eased)
        momentumWeight = CGFloat(pow(elapsed, 3) - 2 * pow(elapsed, 2) + elapsed)
        progress = startProgress + (endProgress - startProgress) * CGFloat(eased)
        render()
        if elapsed >= 1 { finishVisual() }
    }

    private func render() {
        // Lazy な棚のジャケットが画面外へ出たら最後の位置へ縮みながら消す。
        // 表示中は毎フレーム実際の位置を読み、縦横どちらのスクロールにも追従する。
        if isPop, let window, let source = anchor.view, source.window === window {
            sourceFrame = source.convert(source.bounds, to: window)
        }
        let start = settleFrame ?? (isPop ? fullFrame : sourceFrame)
        let end = endProgress == 0 ? fullFrame : (isPop ? sourceFrame : fullFrame)
        let t = settleFrame == nil ? progress : settleFraction
        viewport.frame = CGRect(x: start.minX + (end.minX - start.minX) * t,
                                y: start.minY + (end.minY - start.minY) * t,
                                width: start.width + (end.width - start.width) * t,
                                height: start.height + (end.height - start.height) * t)
        if settleFrame != nil {
            viewport.frame.origin.x += momentum.origin.x * momentumWeight
            viewport.frame.origin.y += momentum.origin.y * momentumWeight
            viewport.frame.size.width += momentum.size.width * momentumWeight
            viewport.frame.size.height += momentum.size.height * momentumWeight
        }
        if let translation {
            // 録画と同じく、指で引いている間はページの縦横比を保って右へ追従する。
            let scale = 1 - min(progress, 1) * 0.22
            viewport.frame = CGRect(x: fullFrame.minX + translation.x,
                                    y: fullFrame.minY + fullFrame.height * (1 - scale) / 2 + translation.y * 0.35,
                                    width: fullFrame.width * scale, height: fullFrame.height * scale)
        }
        // 縦長のページを正方形へ押し潰さず、縦横比を保った映像を枠で切り抜く。
        let scale = max(viewport.bounds.width / max(fullFrame.width, 1),
                        viewport.bounds.height / max(fullFrame.height, 1))
        snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
        snapshot.center = CGPoint(x: viewport.bounds.midX, y: viewport.bounds.midY)
        if translation != nil {
            viewport.layer.cornerRadius = 28 * min(progress * 8, 1)
        } else {
            let endCorner: CGFloat = endProgress == 0 || !isPop ? 0 : anchor.cornerRadius
            viewport.layer.cornerRadius = settleFrame == nil ? anchor.cornerRadius * (isPop ? t : 1 - t)
                : settleCorner + (endCorner - settleCorner) * t
        }
        artwork.frame = viewport.bounds
        let landing = settleFrame != nil && endProgress == 1
        let artworkBlend = isPop ? (landing ? max(0, min(1, (settleFraction - 0.55) / 0.45)) : 0)
            : max(0, 1 - progress / 0.35)
        artwork.alpha = anchor.image == nil ? 0 : artworkBlend
        viewport.alpha = isPop && landing && anchor.image == nil ? min(1, (1 - settleFraction) / 0.18) : 1
        backdrop?.alpha = min(1, (1 - progress) / 0.2)
    }

    func finishVisual() {
        guard !isFinished else { return }
        isFinished = true
        displayLink?.invalidate()
        displayLink = nil
        fromView.isHidden = wasHidden
        if let context {
            self.context = nil
            if context.isInteractive && !context.transitionWasCancelled { context.cancelInteractiveTransition() }
            context.completeTransition(false)
        }
        overlay.removeFromSuperview()
        onFinish?()
        onFinish = nil
    }
}
