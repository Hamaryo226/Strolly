import SwiftUI

/// ページの点（iOSのホーム画面のページの点と同じ見た目・操作）。
/// ガラスのカプセルの上に点を並べ、なぞっている間は少し大きくなる。
/// - 触れた瞬間から、指の下の点のページへすぐ移る（タップでも、触れたまま横になぞっても）
/// - ページが多いときは `maxVisible` 個までしか並べず、端の点を小さくして続きがあることを示す（幅が崩れない）。
///   なぞっている間は並びを止めておき、指の下の点と移り先がずれないようにする
struct PageDots: View {
    let count: Int
    @Binding var current: Int

    @State private var isScrubbing = false
    /// なぞっている間、止めておく並びの先頭
    @State private var frozenStart: Int?

    static let maxVisible = 9
    private let dotSize: CGFloat = 7
    private let spacing: CGFloat = 9
    private let inset: CGFloat = 10
    private var step: CGFloat { dotSize + spacing }

    /// 並べる点の範囲（今のページが真ん中あたりに来るように）
    private var window: Range<Int> {
        guard count > Self.maxVisible else { return 0..<count }
        let start = frozenStart ?? min(max(current - Self.maxVisible / 2, 0), count - Self.maxVisible)
        return start..<(start + Self.maxVisible)
    }

    var body: some View {
        if count > 1 {
            HStack(spacing: spacing) {
                ForEach(Array(window), id: \.self) { index in
                    Circle()
                        .fill(.primary.opacity(index == current ? 0.9 : 0.3))
                        .frame(width: dotSize, height: dotSize)
                        .scaleEffect(edgeScale(index))
                }
            }
            .padding(.horizontal, inset)
            .padding(.vertical, 8)
            .glassCapsule()
            .scaleEffect(isScrubbing ? 1.15 : 1)
            .contentShape(Capsule())
            // シートの引き下げや横スクロールより優先する
            .highPriorityGesture(scrub)
            .sensoryFeedback(.selection, trigger: current)
            .animation(.snappy, value: isScrubbing)
            .animation(.snappy, value: current)
            .accessibilityElement()
            .accessibilityLabel("ページ")
            .accessibilityValue("\(current + 1) / \(count)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(to: current + 1)
                case .decrement: move(to: current - 1)
                @unknown default: break
                }
            }
        }
    }

    /// 省略しているとき、並びの端の点を小さくする（その先にもページがある）
    private func edgeScale(_ index: Int) -> CGFloat {
        guard count > Self.maxVisible else { return 1 }
        let window = self.window
        let fromStart = index - window.lowerBound
        let fromEnd = window.upperBound - 1 - index
        let hasBefore = window.lowerBound > 0
        let hasAfter = window.upperBound < count
        if (hasBefore && fromStart == 0) || (hasAfter && fromEnd == 0) { return 0.5 }
        if (hasBefore && fromStart == 1) || (hasAfter && fromEnd == 1) { return 0.75 }
        return 1
    }

    /// 触れた瞬間から指の下の点へ移る（長押しを待たない）
    private var scrub: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                if frozenStart == nil { frozenStart = window.lowerBound }
                isScrubbing = true
                move(to: index(at: drag.location.x))
            }
            .onEnded { _ in
                isScrubbing = false
                withAnimation(.snappy) { frozenStart = nil }
            }
    }

    /// 指の位置の点。並びの外まで指を出したら端の点
    private func index(at x: CGFloat) -> Int {
        let slot = Int(((x - inset + spacing / 2) / step).rounded(.down))
        let window = self.window
        return window.lowerBound + min(max(slot, 0), window.count - 1)
    }

    private func move(to page: Int) {
        let page = min(max(page, 0), count - 1)
        if page != current { current = page }
    }
}

private extension View {
    /// ホーム画面のページの点と同じ、ガラスのカプセル。なぞっている間の拡大はこちらで付けるので、
    /// ガラス自身の押した動き（interactive）は付けない（2つの変形が重なると、ガラスの光り方が崩れる）
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.ultraThinMaterial, in: Capsule())
        }
    }
}
