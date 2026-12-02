import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// シートの上端が動く間だけ、画面上の位置を毎フレーム知らせる。
///
/// シートを指で引き下げている間や、出入りのアニメーション中は SwiftUI のジオメトリが更新されないので、
/// UIKit の表示中のレイヤー（presentation layer）から位置を読む。
struct SheetTopReader: UIViewRepresentable {
    let height: CGFloat
    let onChange: (CGFloat) -> Void
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: ReaderView, context: Context) {
        uiView.configure(height: height, active: scenePhase == .active, onChange: onChange)
    }

    final class ReaderView: UIView {
        private var onChange: ((CGFloat) -> Void)?
        private var displayLink: CADisplayLink?
        private weak var observedWindow: UIWindow?
        private var touches: TouchObserver?
        private var lastValue: CGFloat?
        private var height: CGFloat?
        private var isActive = false
        private var followUntil: CFTimeInterval = 0
        private static let settleTime: CFTimeInterval = 0.35

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            if let touches { observedWindow?.removeGestureRecognizer(touches) }
            touches = nil
            observedWindow = nil
            lastValue = nil
            guard let window else { return }

            let touches = TouchObserver { [weak self] in self?.followMovement() }
            // システムのドラッグインジケータはシートのコンテンツの外にある。
            window.addGestureRecognizer(touches)
            self.touches = touches
            observedWindow = window

            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            displayLink = link
            followMovement()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            followMovement()
        }

        func configure(height: CGFloat, active: Bool, onChange: @escaping (CGFloat) -> Void) {
            self.onChange = onChange
            guard self.height != height || isActive != active else { return }
            self.height = height
            isActive = active
            if active { followMovement() }
            else { displayLink?.isPaused = true }
        }

        private func followMovement() {
            guard isActive, let displayLink else { return }
            followUntil = CACurrentMediaTime() + Self.settleTime
            if displayLink.isPaused { displayLink.isPaused = false }
        }

        @objc private func tick(_ link: CADisplayLink) {
            if let window, let layer = layer.presentation(), let windowLayer = window.layer.presentation() {
                let top = Self.unscaledTop(of: self.layer, in: window.layer) ?? layer.convert(layer.bounds, to: windowLayer).minY
                if lastValue.map({ abs($0 - top) >= 0.5 }) ?? true {
                    lastValue = top
                    followUntil = link.timestamp + Self.settleTime
                    onChange?(top)
                }
            }
            if link.timestamp >= followUntil { link.isPaused = true }
        }

        /// 上端の位置を、途中の拡大縮小を除いて求める（動かした量だけを足す）。
        /// Liquid Glass のシートは、触れたときや止まるときに、ガラスごと少し膨らんだり縮んだりして弾む。
        /// その拡大縮小まで含めて読むと、弾むたびに上端が数ポイント上下し、追いかけるバーがガクッとずれ、縮み具合も揺れる。
        /// シートの出入りや引き下げは位置の移動なので、そのまま追える
        static func unscaledTop(of layer: CALayer, in windowLayer: CALayer) -> CGFloat? {
            // 元の層をたどり（表示中の層は呼ぶたびに作り直されるので比べられない）、値は表示中の層から読む
            var y = (layer.presentation() ?? layer).bounds.minY
            var current: CALayer? = layer
            while let l = current, l !== windowLayer {
                let shown = l.presentation() ?? l
                // 自分の座標から親の座標へ（拡大縮小・回転は除き、ずらしは足す）
                y = shown.position.y + (y - shown.bounds.minY - shown.anchorPoint.y * shown.bounds.height)
                    + shown.transform.m42
                current = l.superlayer
            }
            return current === windowLayer ? y : nil
        }
    }

    /// タッチで追従を起こすだけの認識器。シートや地図のジェスチャーには介入しない。
    private final class TouchObserver: UIGestureRecognizer {
        private let onTouch: () -> Void
        private var activeTouches: Set<UITouch> = []

        init(onTouch: @escaping () -> Void) {
            self.onTouch = onTouch
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            activeTouches.formUnion(touches)
            onTouch()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { onTouch() }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }

        override func reset() {
            super.reset()
            activeTouches.removeAll()
        }

        private func finish(_ touches: Set<UITouch>) {
            activeTouches.subtract(touches)
            onTouch()
            if activeTouches.isEmpty { state = .failed }
        }
    }
}
