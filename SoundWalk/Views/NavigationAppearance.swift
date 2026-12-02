import SwiftUI
import UIKit

extension View {
    func onNavigationDidAppear(_ action: @escaping () -> Void) -> some View {
        onNavigationVisibilityChange { if $0 { action() } }
    }

    func onNavigationVisibilityChange(_ action: @escaping (Bool) -> Void) -> some View {
        background {
            NavigationAppearance(onVisibilityChange: action)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }

    func taskAfterNavigationAppearance<ID: Equatable>(id: @autoclosure @escaping @MainActor () -> ID,
                                                        action: @escaping @MainActor () async -> Void) -> some View {
        modifier(NavigationAppearanceTask(id: id, action: action))
    }
}

/// 初回も戻ってきたときも、押し出すアニメーションが終わってから読み始める。
private struct NavigationAppearanceTask<ID: Equatable>: ViewModifier {
    let id: @MainActor () -> ID
    let action: @MainActor () async -> Void
    @State private var isVisible = false

    func body(content: Content) -> some View {
        let request = isVisible ? id() : nil
        content
            .onNavigationVisibilityChange { visible in
                if isVisible != visible { isVisible = visible }
            }
            .task(id: request, priority: .utility) {
                guard request != nil, !Task.isCancelled else { return }
                await action()
            }
    }
}

private struct NavigationAppearance: UIViewControllerRepresentable {
    let onVisibilityChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onVisibilityChange = onVisibilityChange
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onVisibilityChange = onVisibilityChange
    }

    final class Controller: UIViewController {
        var onVisibilityChange: ((Bool) -> Void)?
        private var appearance = 0

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appearance &+= 1
            let current = appearance
            // 親の UIKit の表示通知が戻ってから、画面の読み込みを始める。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appearance == current, self.viewIfLoaded?.window != nil else { return }
                self.onVisibilityChange?(true)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            appearance &+= 1
            onVisibilityChange?(false)
        }
    }
}
