import SwiftUI

/// 詳細ページと、そのページを開いたジャケットを一緒に覚える。
struct MusicDestination: Hashable {
    let route: MusicRoute
    var artworkSourceID: String?
    var albumPreview: MusicShelfItem? = nil
}

/// 開き直したページと、同じページを重ねて開いたときの復元先を個別に扱う。
struct MusicStackEntry: Hashable, Identifiable {
    let route: MusicRoute
    let id = UUID()
}

struct MusicNavigationStack<Content: View>: View {
    @Binding var path: [MusicStackEntry]
    @ViewBuilder let content: () -> Content
    @Environment(\.appNavigation) private var navigation
    @Environment(\.navigationScope) private var scope
    @Environment(\.navigationMemory) private var memory

    var body: some View {
        NavigationStack(path: $path) {
            content()
                .navigationDestination(for: MusicStackEntry.self) { entry in
                    MusicPage(route: entry.route, onOpenPlayer: { [navigation] in navigation?.openPlayer() })
                        .navigationScope("path", id: entry.id)
                }
        }
        .navigationScope("music")
        .onChange(of: path.map(\.id)) { previous, current in
            let kept = Set(current)
            let music = scope.child("music")
            for id in previous where !kept.contains(id) {
                memory?.discard(music.child("path", id: id))
            }
        }
    }
}

extension MusicShelfItem {
    var openingAlbumPreview: Self? {
        kind == .album || (kind == .song && albumTitle != nil) ? self : nil
    }
}

extension EnvironmentValues {
    /// 移動元のページごとに分ける。同じ曲が別の画面にあっても、押したジャケットに戻る。
    @Entry var musicZoomNamespace: Namespace.ID? = nil
    @Entry var musicZoomKey: String? = nil
}

extension View {
    func musicDestination(_ next: Binding<MusicDestination?>, onOpenPlayer: @escaping () -> Void) -> some View {
        modifier(MusicZoomDestination(next: next, onOpenPlayer: onOpenPlayer))
    }

    /// ジャケットをシステムのズームの起点にする。
    func musicZoomSource(cornerRadius: CGFloat) -> some View {
        modifier(MusicZoomSource(cornerRadius: cornerRadius))
    }
}

private struct MusicZoomDestination: ViewModifier {
    @Binding var next: MusicDestination?
    let onOpenPlayer: () -> Void
    @Namespace private var namespace
    @Environment(\.navigationScope) private var scope
    @Environment(\.navigationMemory) private var memory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.musicZoomNamespace, namespace)
            .navigationDestination(item: $next) { destination in
                let page = MusicPage(route: destination.route, albumPreview: destination.albumPreview, onOpenPlayer: onOpenPlayer)
                    .navigationScope("next", id: destination.route)
                if #available(iOS 18.0, *), !reduceMotion, let sourceID = destination.artworkSourceID {
                    page.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
                } else {
                    page
                }
            }
            .onChange(of: next?.route) { previous, _ in
                if let previous { memory?.discard(scope.child("next", id: previous)) }
            }
    }
}

private struct MusicZoomSource: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.musicZoomNamespace) private var namespace
    @Environment(\.musicZoomKey) private var key

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace, let key {
            content.matchedTransitionSource(id: key, in: namespace) {
                $0.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}

/// ボタンの中のジャケットに、開くときに使う印を渡す。
struct MusicZoomButton<Label: View>: View {
    let key: String
    var wholeLabel = false
    var cornerRadius: CGFloat = 14
    let action: (String) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button {
            action(key)
        } label: {
            Group {
                if wholeLabel {
                    label()
                        .environment(\.musicZoomKey, nil)
                        .musicZoomSource(cornerRadius: cornerRadius)
                } else {
                    label()
                }
            }
            .environment(\.musicZoomKey, key)
        }
    }
}
