import SwiftUI
import UIKit

/// ミュージックのページで、押したジャケットからアルバム・アーティストのページが広がって開く移り方
/// 左端から引くとページが指へ追従し、離すと元のジャケットへ縮んで戻る。
///
/// 使い方:
/// - ページ側: `.musicDestination($next, onOpenPlayer:)` で移り先を出す（`navigationDestination` の代わり）
/// - 押す所: `MusicZoomButton(key:) { 開く処理 } label: { ... }`。中の `MusicArtwork` が広がり始める場所になる
///   （横長のカードなど、ジャケットが `MusicArtwork` でないものは `wholeLabel: true` で全体から広げる）
/// どのジャケットから開いたかは、押したときに覚えておく。ジャケット以外（アーティスト名など）から開いたときは、
/// ふつうの横からの移り方になる。
@MainActor
final class MusicZoomSource {
    private var anchors: [String: WeakMusicZoomAnchor] = [:]
    /// 押したジャケットの印と押した時刻（移り先のページを作るときに使い切る）
    private var tapped: (id: String, at: Date)?
    /// 今開いているページと、そのページが広がり始めたジャケットの印。閉じ終わるまで同じ印を返す
    /// （閉じる途中で移り方が変わると、縮んで戻る先や上のバーの表示が崩れる）
    private var opened: (route: MusicRoute, id: String)?

    func tap(_ id: String?) {
        tapped = id.map { ($0, Date()) }
    }

    func register(_ view: UIView, key: String, cornerRadius: CGFloat) {
        if let anchor = anchors[key] {
            anchor.view = view
        } else {
            anchors[key] = WeakMusicZoomAnchor(view: view, cornerRadius: cornerRadius)
        }
    }

    /// 移り先のページの広がり始めるジャケット。描き直しのたびに呼ばれても、同じページには同じ印を返す。
    /// ジャケット以外（アーティスト名など）から開いたページは nil（ふつうの横からの移り方）
    func id(for route: MusicRoute) -> String? {
        // 押してから開くまで（カタログで探す間も）を含めて、少し前の押した印だけ使う
        if let tapped, Date().timeIntervalSince(tapped.at) < 10 {
            self.tapped = nil
            opened = (route, tapped.id)
            if let anchor = anchors[tapped.id] {
                MusicZoomNavigation.prepare(anchor: anchor)
            }
            return tapped.id
        }
        tapped = nil
        return opened?.route == route ? opened?.id : nil
    }

    func didReturn(from route: MusicRoute) {
        guard let opened, opened.route == route else { return }
        self.opened = nil
        tapped = nil
    }
}

struct MusicZoomContext {
    let source: MusicZoomSource
}

extension EnvironmentValues {
    /// 今のページのズームの移り方（移り先を出すページが渡す）
    @Entry var musicZoom: MusicZoomContext? = nil
    /// このボタンのジャケットの印（`MusicZoomButton` が中に渡す）
    @Entry var musicZoomKey: String? = nil
}

extension View {
    /// ミュージックのページの移り先。押したジャケットからズームで広がる
    func musicDestination(_ next: Binding<MusicRoute?>, source: MusicZoomSource? = nil, onOpenPlayer: @escaping () -> Void) -> some View {
        modifier(MusicZoomDestination(next: next, suppliedSource: source, onOpenPlayer: onOpenPlayer))
    }

    /// key のジャケットをページが広がり始める場所にする（nil なら広がらない）
    func musicZoomSource(_ key: String?, cornerRadius: CGFloat) -> some View {
        musicZoomSource(cornerRadius: cornerRadius).environment(\.musicZoomKey, key)
    }

    /// ここをページが広がり始める場所にする（`MusicZoomButton` の中のときだけ）
    func musicZoomSource(cornerRadius: CGFloat) -> some View {
        modifier(MusicZoomSourceModifier(cornerRadius: cornerRadius))
    }
}

private struct MusicZoomDestination: ViewModifier {
    @Binding var next: MusicRoute?
    let suppliedSource: MusicZoomSource?
    let onOpenPlayer: () -> Void
    @State private var localSource = MusicZoomSource()
    @Environment(\.navigationScope) private var scope
    private var source: MusicZoomSource { suppliedSource ?? localSource }

    func body(content: Content) -> some View {
        content
            .environment(\.musicZoom, MusicZoomContext(source: source))
            .navigationDestination(item: $next) { route in
                let _ = source.id(for: route)
                MusicPage(route: route, onOpenPlayer: onOpenPlayer)
                    .environment(\.navigationScope, "\(scope)/next:\(route)")
                    .onDisappear {
                        guard next == nil else { return }
                        source.didReturn(from: route)
                    }
            }
    }
}

private struct MusicZoomSourceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.musicZoom) private var zoom
    @Environment(\.musicZoomKey) private var key

    func body(content: Content) -> some View {
        if let zoom, let key {
            content.background {
                MusicZoomAnchor(source: zoom.source, key: key, cornerRadius: cornerRadius)
                    .allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

/// 押すと、中のジャケットからページが広がって開くボタン。
/// `key` は画面の中で重ならない印にする（同じアルバムが2つの棚にあっても、押した方から広がるように）
struct MusicZoomButton<Label: View>: View {
    let key: String
    var wholeLabel = false
    var cornerRadius: CGFloat = 14
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.musicZoom) private var zoom

    var body: some View {
        Button {
            zoom?.source.tap(key)
            action()
        } label: {
            Group {
                if wholeLabel {
                    // 中のジャケットには印を渡さない（広がり始める場所が2つにならないように）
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

private struct MusicZoomAnchor: UIViewRepresentable {
    let source: MusicZoomSource
    let key: String
    let cornerRadius: CGFloat

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        source.register(view, key: key, cornerRadius: cornerRadius)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        source.register(view, key: key, cornerRadius: cornerRadius)
    }
}
