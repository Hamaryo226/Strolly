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
    var isVisible: Bool { phase == .visible }
    var isClosing: Bool { phase == .closing }

    func update(_ phase: Phase) {
        self.phase = phase
        if phase == .visible { hasAppeared = true }
    }

    func start() {
        if !hasStarted { hasStarted = true }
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
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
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
