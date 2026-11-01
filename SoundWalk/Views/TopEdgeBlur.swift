import SwiftUI
import UIKit

/// 地図の上端のぼかし（マップアプリと同じ見た目）。
/// 白や黒の膜をかぶせず、地図の色を残したまま強くぼかし、下に向かってなめらかに消す。
///
/// SwiftUI の素材（Material）は色の膜が乗って白っぽくかすむので、UIKit のぼかしから色の膜の層を外して使う。
/// 端はグラデーションのマスクで消す。地図の操作は妨げない。
/// iOS 27 の MapKit が上端に付ける帯は `MapEdgeEffectRemover` で消している
struct TopEdgeBlur: View {
    /// 状態バーの下から、ぼかしが消えきるまでの高さ（ツールバーのボタンの上半分あたり）
    var height: CGFloat = 36

    var body: some View {
        GeometryReader { proxy in
            let top = proxy.safeAreaInsets.top
            let total = top + height
            ZStack {
                PureBlur()
                // 状態バーの文字が読みやすいよう、ごく薄く背景色を重ねる
                Rectangle().fill(Color(uiColor: .systemBackground).opacity(0.08))
            }
            .mask {
                // 状態バーの裏がいちばん強く、その下でなめらかに消える（地図の文字はぼけても読める程度）
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.45),
                    .init(color: .black.opacity(0.6), location: 0.68),
                    .init(color: .black.opacity(0.2), location: 0.86),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: total)
            .frame(maxWidth: .infinity)
            .offset(y: -top)
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 色の膜のない、ぼかしだけの層
private struct PureBlur: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = BlurOnlyView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}

    /// ぼかしの層（いちばん下）だけ残し、その上の色の膜の層を隠す
    final class BlurOnlyView: UIVisualEffectView {
        override func layoutSubviews() {
            super.layoutSubviews()
            for (index, subview) in subviews.enumerated() where index > 0 {
                subview.alpha = 0
            }
        }

        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            setNeedsLayout()
        }
    }
}

extension View {
    /// アプリの上端のぼかしを揃える。中のスクロールの上端を、バーへ向かって少しずつぼけて消える `.soft` にする
    /// （iOS 27 の既定は画面によって `.hard` で、上のバーの下に境目の線が出る）。タブごとのページの重なり全体に付ける。
    /// 上端の効果を消しているページ（アーティストのページ）は、消したまま
    @ViewBuilder
    func softTopEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// 上端をシステムの既定に戻す（`softTopEdge()` の内側に出すプレイヤーなど、上のバーのない全画面）
    @ViewBuilder
    func systemTopEdge() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.automatic, for: .top)
        } else {
            self
        }
    }
}
