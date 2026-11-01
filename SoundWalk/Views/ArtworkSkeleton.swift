import SwiftUI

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

    /// 帯が端から端まで通り過ぎる時間と、次に通るまでの間
    private static let sweep: Double = 1.1
    private static let period: Double = 1.6

    var body: some View {
        ZStack {
            if let base { base }
            if !reduceMotion {
                TimelineView(.animation) { context in
                    let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
                    let x = min(t / Self.sweep, 1)
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        LinearGradient(stops: [.init(color: .white.opacity(0), location: 0),
                                               .init(color: .white.opacity(highlight), location: 0.5),
                                               .init(color: .white.opacity(0), location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: w * 0.6, height: proxy.size.height * 1.6)
                            .rotationEffect(.degrees(18))
                            // 左の外から右の外まで
                            .offset(x: -w * 0.8 + x * w * 2.2, y: -proxy.size.height * 0.3)
                    }
                    .blendMode(.plusLighter)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
