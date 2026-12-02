import SwiftUI

extension EnvironmentValues {
    @Entry var isExpandedPlayerPresented = false
}

@MainActor @Observable
final class ExpandedPlayerRequests {
    private(set) var opens = 0
    private(set) var origin: CGRect?
    func open(from frame: CGRect? = nil) { origin = frame; opens &+= 1 }
}

/// 通常のページを残したまま展開する。閉じ終わってから詳細ページへの移動を実行する。
struct ExpandedPlayerPresentation: ViewModifier {
    let navigation: AppNavigation
    @Environment(\.reducesMotion) private var reduceMotion
    @Remembered("expandedPlayer") private var shown = false
    @State private var presented = false
    @State private var origin: CGRect?
    @State private var queuedOpen = false
    @State private var queuedOrigin: CGRect?
    @State private var routeAfterClose: MusicRoute?

    func body(content: Content) -> some View {
        content
            .environment(\.isExpandedPlayerPresented, shown || presented)
            .onChange(of: shown, initial: true) { _, value in if value { presented = true } }
            .onChange(of: navigation.expandedPlayer.opens) { open(from: navigation.expandedPlayer.origin) }
            .fullScreenCover(isPresented: $shown, onDismiss: didClose) {
                PlayerSheet(onClose: { shown = false }, systemDismiss: !reduceMotion && origin != nil,
                            growOrigin: origin, onShow: { route in routeAfterClose = route; shown = false })
                    .presentationBackground(.clear)
            }
    }

    private func open(from frame: CGRect?) {
        if presented && !shown {
            queuedOpen = true
            queuedOrigin = frame
            return
        }
        guard !shown else { return }
        present(from: frame)
    }

    private func present(from frame: CGRect?) {
        origin = frame.flatMap { $0.isEmpty || $0.isInfinite || $0.isNull ? nil : $0 }
        if !reduceMotion && origin != nil {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { shown = true }
        } else { shown = true }
    }

    private func didClose() {
        presented = false
        if let route = routeAfterClose {
            routeAfterClose = nil
            queuedOpen = false
            navigation.openMusic(route)
        } else if queuedOpen {
            queuedOpen = false
            present(from: queuedOrigin)
        }
    }
}
