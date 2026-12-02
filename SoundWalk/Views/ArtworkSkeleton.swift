import SwiftUI
import UIKit

/// ジャケットを読み込んでいる間のスケルトン。うすい面の上を、光の帯が斜めにゆっくり通り過ぎる。
/// 「視差効果を減らす」では帯を動かさず、面だけを出す。
/// - `Artwork`: 初めて出すジャケットを読んでいる間（読めなかったときは音符の印）
/// - プレイヤー: 次の曲のジャケットを待っている間、前のジャケットの上に帯だけを重ねる（`base` なし）
/// - 没入表示の反射: 反射の元になるジャケットがまだないとき
struct ArtworkSkeleton: View {
    /// 下の面の色（nil なら帯だけ。前のジャケットの上に重ねるとき）
    var base: Color? = Color.secondary.opacity(0.18)
    /// 光の帯の濃さ
    var highlight: Double = 0.28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isAppPageActive) private var isTabActive

    var body: some View {
        ZStack {
            if let base { base }
            if isTabActive && scenePhase == .active && !reduceMotion {
                ArtworkShimmer(highlight: highlight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 光の帯だけを Core Animation で動かし、ジャケットごとの SwiftUI 更新を避ける。
private struct ArtworkShimmer: UIViewRepresentable {
    let highlight: Double

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.setHighlight(highlight)
    }

    final class Surface: UIView {
        private let gradient = CAGradientLayer()
        private var laidOutSize: CGSize = .zero
        private var highlight: Double?
        private static let sweep: TimeInterval = 1.1
        private static let period: TimeInterval = 1.6
        private static let animationKey = "artworkShimmer"

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
            gradient.locations = [0, 0.5, 1]
            gradient.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 10))
            layer.addSublayer(gradient)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func setHighlight(_ value: Double) {
            guard highlight != value else { return }
            highlight = value
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let white = UIColor.white
            let transparent = white.withAlphaComponent(0).cgColor
            gradient.colors = [transparent, white.withAlphaComponent(value).cgColor, transparent]
            CATransaction.commit()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard laidOutSize != bounds.size else { return }
            laidOutSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.bounds = CGRect(x: 0, y: 0, width: bounds.width * 0.6, height: bounds.height * 1.6)
            gradient.position = CGPoint(x: -bounds.width * 0.5, y: bounds.midY)
            CATransaction.commit()
            updateAnimation()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateAnimation()
        }

        private func updateAnimation() {
            guard window != nil, laidOutSize.width > 0, laidOutSize.height > 0 else {
                gradient.removeAnimation(forKey: Self.animationKey)
                return
            }
            let width = laidOutSize.width
            let sweep = CAKeyframeAnimation(keyPath: "position.x")
            sweep.values = [-width * 0.5, width * 1.7, width * 1.7]
            sweep.keyTimes = [0, NSNumber(value: Self.sweep / Self.period), 1]
            sweep.duration = Self.period
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            // 複数のジャケットで帯が同じテンポになるよう、途中から現れたものも今の位相から始める。
            let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            sweep.beginTime = gradient.convertTime(CACurrentMediaTime(), from: nil) - phase
            gradient.add(sweep, forKey: Self.animationKey)
        }
    }
}
