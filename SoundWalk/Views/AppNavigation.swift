import SwiftUI

extension EnvironmentValues {
    @Entry var appNavigation: AppNavigation? = nil
}

/// 各シーンのページ移動とプレイヤー操作。画面の更新で操作先の参照が変わらないようにする。
@MainActor @Observable
final class AppNavigation: Equatable {
    enum Style { case tabs, pager }

    private let style: Style
    @ObservationIgnored private var selection: Binding<AppPage?>?
    @ObservationIgnored private var musicPath: Binding<[MusicStackEntry]>?
    @ObservationIgnored var scroller: ScrollViewProxy?
    @ObservationIgnored var reduceMotion = false
    private(set) var isZooming = false
    private(set) var mapPlayerRequest = 0
    private(set) var musicFocusRequest = 0
    let expandedPlayer = ExpandedPlayerRequests()

    init(style: Style) { self.style = style }

    nonisolated static func == (lhs: AppNavigation, rhs: AppNavigation) -> Bool { lhs === rhs }

    /// 復元する値の所有権はそれぞれの画面に残す。
    func connect(selection: Binding<AppPage?>, musicPath: Binding<[MusicStackEntry]>) {
        self.selection = selection
        self.musicPath = musicPath
    }

    func focusMusic() { musicFocusRequest &+= 1 }

    func show(_ page: AppPage) {
        if style == .pager {
            withAnimation(.snappy(duration: 0.4)) { selection?.wrappedValue = page }
        } else {
            selection?.wrappedValue = page
        }
    }

    /// タイルから広がる間は、下の画面をアニメーションなしで先に切り替える。
    func zoom(to page: AppPage, from rect: CGRect) {
        guard !isZooming else { return }
        guard !reduceMotion, page != (selection?.wrappedValue ?? .home) else {
            show(page)
            return
        }
        isZooming = true
        LaunchZoom.run(from: rect) {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.selection?.wrappedValue = page
                self.scroller?.scrollTo(page)
            }
        } completion: {
            self.isZooming = false
        }
    }

    func openMusic(_ route: MusicRoute) {
        musicPath?.wrappedValue.append(MusicStackEntry(route: route))
        show(.music)
    }

    func openPlayer(from frame: CGRect? = nil) {
        if selection?.wrappedValue == .map {
            if let frame { PlayerOrigin.frame = frame }
            mapPlayerRequest &+= 1
        } else {
            expandedPlayer.open(from: frame)
        }
    }
}
