import SoundWalkCore
import SwiftUI
import UIKit

/// チャットの曲名バーとタブのミニプレイヤーの、最後に表示された位置をつなぐ。
@MainActor @Observable
final class TenkunMiniPlayerReturn {
    struct Flight: Identifiable {
        let id = UUID()
        let source: CGRect
        let target: CGRect
        let isInline: Bool
    }

    private(set) var flight: Flight?
    @ObservationIgnored var source = CGRect.zero
    @ObservationIgnored var target = CGRect.zero
    @ObservationIgnored var isInline = false
    @ObservationIgnored weak var tabBar: UITabBar?
    @ObservationIgnored private var viewport = CGSize.zero
    private static let tabRevealKey = "tenkunTabBarReveal"

    func resize(to size: CGSize) {
        if viewport != .zero, viewport != size {
            target = .zero
            cancel()
        }
        viewport = size
    }

    func start() {
        guard !source.isEmpty, !target.isEmpty else {
            revealTabBar()
            return
        }
        prepareTabBar()
        flight = Flight(source: source, target: target, isInline: isInline)
        source = .zero
    }

    func cancel() {
        flight = nil
        tabBar?.layer.removeAnimation(forKey: Self.tabRevealKey)
    }

    func finish(_ id: UUID) {
        guard flight?.id == id else { return }
        flight = nil
        revealTabBar()
    }

    /// システムがタブを再表示したフレームから、フェードを始められるようにしておく。
    private func prepareTabBar() {
        let hold = CABasicAnimation(keyPath: "opacity")
        hold.fromValue = 0
        hold.toValue = 0
        hold.fillMode = .both
        hold.isRemovedOnCompletion = false
        tabBar?.layer.add(hold, forKey: Self.tabRevealKey)
    }

    private func revealTabBar() {
        guard let tabBar else { return }
        let duration = 0.28

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = duration

        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = 10
        rise.toValue = 0
        rise.isAdditive = true
        rise.duration = duration

        let reveal = CAAnimationGroup()
        reveal.animations = [fade, rise]
        reveal.duration = duration
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        tabBar.layer.add(reveal, forKey: Self.tabRevealKey)
    }
}

extension EnvironmentValues {
    @Entry var tenkunMiniPlayerReturn: TenkunMiniPlayerReturn? = nil
}

/// ホームの TabView が使っているタブバーに、表示時の演出だけを付ける。
struct TenkunTabBarReader: UIViewControllerRepresentable {
    let transition: TenkunMiniPlayerReturn

    func makeUIViewController(context: Context) -> Probe { Probe(transition: transition) }
    func updateUIViewController(_ controller: Probe, context: Context) {}

    final class Probe: UIViewController {
        private let transition: TenkunMiniPlayerReturn

        init(transition: TenkunMiniPlayerReturn) {
            self.transition = transition
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            transition.tabBar = tabBarController?.tabBar
        }
    }
}

/// 画面遷移から独立して描画し、タブやホームのタッチを通す。
@available(iOS 26.0, *)
struct TenkunMiniPlayerFlight: View {
    let flight: TenkunMiniPlayerReturn.Flight
    let onFinish: () -> Void
    @Environment(AppModel.self) private var model
    @State private var expanded = false

    var body: some View {
        GeometryReader { geometry in
            let frame = expanded ? flight.target : flight.source
            let origin = geometry.frame(in: .global).origin
            let track = model.coordinator.nowPlaying?.track
            let jacketSize: CGFloat = flight.isInline ? 30 : 36
            let shownSize: CGFloat = expanded ? jacketSize : 24

            HStack(spacing: expanded ? 12 : 7) {
                Artwork(url: track?.artworkURL, size: jacketSize, cornerRadius: 6)
                    .scaleEffect(shownSize / jacketSize)
                    .frame(width: shownSize, height: shownSize)
                Text(track?.title ?? "再生停止中")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .scaleEffect(expanded ? 1.13 : 1, anchor: .leading)
                Spacer(minLength: 0)
            }
            .padding(.leading, expanded ? (flight.isInline ? 10 : 14) : 6)
            .padding(.trailing, 10)
            .frame(width: frame.width, height: frame.height)
            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(expanded ? 0 : 1), in: .capsule)
            .glassEffect(.regular, in: .capsule)
            .position(x: frame.midX - origin.x, y: frame.midY - origin.y)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            withAnimation(.smooth(duration: 0.28), completionCriteria: .logicallyComplete) {
                expanded = true
            } completion: {
                onFinish()
            }
        }
    }
}
