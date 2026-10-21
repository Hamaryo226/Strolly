import SwiftUI
import UIKit

/// シートの中に置いて、シートの上端の画面上の位置を毎フレーム知らせる。
///
/// シートを指で引き下げている間や、出入りのアニメーション中は SwiftUI のジオメトリが更新されないので、
/// UIKit の表示中のレイヤー（presentation layer）から位置を読む。シートが出ている間だけ動く
struct SheetTopReader: UIViewRepresentable {
    let onChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ReaderView, context: Context) {
        uiView.onChange = onChange
    }

    final class ReaderView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var displayLink: CADisplayLink?
        private var lastValue: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            guard window != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func tick() {
            guard let window, let layer = layer.presentation(), let windowLayer = window.layer.presentation() else {
                return
            }
            let top = Self.unscaledTop(of: self.layer, in: window.layer) ?? layer.convert(layer.bounds, to: windowLayer).minY
            guard lastValue.map({ abs($0 - top) >= 0.5 }) ?? true else { return }
            lastValue = top
            onChange?(top)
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
}
