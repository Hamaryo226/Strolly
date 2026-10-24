import MapKit
import SwiftUI
import UIKit

/// iOS 27 の MapKit が地図の上端に付ける端の効果（`ScrollEdgeEffectView`。境目のはっきりした帯）を消す。
/// SwiftUI の `scrollEdgeEffectHidden` は地図には効かないので、地図の中のその層を直接隠す。
///
/// 地図は操作やボタンのたびに層を表示し直したり作り直したりするので、毎フレーム（描画の直前）確かめる。
/// 一度見つけた層は覚えておき、毎フレームはそれだけを確かめる（軽い）。新しく作られた層を拾うため、
/// 地図全体を探すのは時々にする。注釈や経路の層の中は探さない。
/// 層が見つからない（iOS 26 以前・将来の変更）ときは何もしない
struct MapEdgeEffectRemover: UIViewRepresentable {
    func makeUIView(context: Context) -> RemoverView {
        let view = RemoverView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: RemoverView, context: Context) {
        uiView.fullSweep()
    }

    final class RemoverView: UIView {
        private var displayLink: CADisplayLink?
        private var known: [Weak] = []
        private var frameCount = 0

        private struct Weak { weak var view: UIView? }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            guard window != nil else { return }
            // 帯は iOS 27 の MapKit だけ。それより前は探しても見つからないので、毎フレームの見張りはしない
            guard #available(iOS 27.0, *) else { return }
            fullSweep()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func tick() {
            frameCount += 1
            // 地図全体を探すのは約0.5秒ごと（まだ見つかっていない間も同じ）。覚えている層は毎フレーム
            if frameCount % 30 == 0 {
                fullSweep()
            } else {
                known.removeAll { $0.view == nil }
                known.forEach { if let view = $0.view { Self.suppress(view) } }
            }
        }

        func fullSweep() {
            guard let root = window else { return }
            for map in Self.find(MKMapView.self, in: root) {
                collect(in: map)
            }
        }

        private func collect(in view: UIView) {
            for subview in view.subviews {
                let name = String(describing: type(of: subview))
                if name.contains("ScrollEdgeEffect") {
                    Self.suppress(subview)
                    if !known.contains(where: { $0.view === subview }) { known.append(Weak(view: subview)) }
                } else if !Self.skipped(name) {
                    collect(in: subview)
                }
            }
        }

        /// 隠すだけでなく透明にもしておく（表示し直されても、描画されるまでに戻せなかった1フレームで見えない）
        private static func suppress(_ view: UIView) {
            if !view.isHidden { view.isHidden = true }
            if view.alpha != 0 { view.alpha = 0 }
        }

        /// 注釈・経路・地図の絵の層は数が多く、端の効果は入っていないので探さない
        private static func skipped(_ name: String) -> Bool {
            name.contains("Annotation") || name.contains("Overlay") || name.contains("ScrollContainer")
                || name.contains("BasicMapView") || name.contains("MapLayer")
        }

        private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
            if let match = view as? T { return [match] }
            return view.subviews.flatMap { find(type, in: $0) }
        }
    }
}

/// 触れた所を、その下の地図（MKMapView）の部品にそのまま渡す透明な層。
/// 地図の SwiftUI の枠の外（安全領域を空けた所）でも、スワイプ・ピンチ・タップを地図に届ける
struct MapTouchForwarder: UIViewRepresentable {
    func makeUIView(context: Context) -> ForwardingView {
        let view = ForwardingView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ForwardingView, context: Context) {}

    final class ForwardingView: UIView {
        private weak var mapView: MKMapView?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard self.point(inside: point, with: event), let map = findMap() else { return nil }
            let mapPoint = convert(point, to: map)
            return map.hitTest(mapPoint, with: event) ?? map
        }

        private func findMap() -> MKMapView? {
            if let mapView, mapView.window != nil { return mapView }
            guard let window else { return nil }
            let frame = convert(bounds, to: nil)
            // この層と重なる地図（いちばん大きいもの）
            let found = Self.maps(in: window)
                .filter { $0.convert($0.bounds, to: nil).intersects(frame) }
                .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
            mapView = found
            return found
        }

        private static func maps(in view: UIView) -> [MKMapView] {
            if let map = view as? MKMapView { return [map] }
            return view.subviews.flatMap { maps(in: $0) }
        }
    }
}

/// 地図（MKMapView）のタップを、地図の部品に付けたタップの見張りで受ける。
/// 地図が慣性で動いている間のタップも、動きを止めると同時にここに届く。2本指の操作やダブルタップの拡大は邪魔しない
struct MapTapCatcher: UIViewRepresentable {
    /// タップした位置（画面全体の座標）
    let onTap: (CGPoint) -> Void
    /// 長押しした位置（画面全体の座標）
    var onLongPress: ((CGPoint) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: FinderView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onLongPress = onLongPress
        uiView.attachIfNeeded()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: (CGPoint) -> Void
        var onLongPress: ((CGPoint) -> Void)?
        weak var recognizer: UITapGestureRecognizer?
        weak var longPressRecognizer: UILongPressGestureRecognizer?

        init(onTap: @escaping (CGPoint) -> Void) { self.onTap = onTap }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            onTap(recognizer.location(in: nil))
        }

        @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            onLongPress?(recognizer.location(in: nil))
        }

        /// 地図の操作（ドラッグ・ピンチ・ダブルタップ）と一緒に動く
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    final class FinderView: UIView {
        weak var coordinator: Coordinator?
        private weak var attachedMap: MKMapView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfNeeded()
            // 地図の部品はこの層より後に作られることがあるので、少しあとにもう一度探す
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.attachIfNeeded() }
        }

        func attachIfNeeded() {
            guard let coordinator, let window else { return }
            if let attachedMap, attachedMap.window != nil { return }
            let maps = Self.maps(in: window)
            guard let map = maps.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
            else { return }
            if let old = coordinator.recognizer { old.view?.removeGestureRecognizer(old) }
            if let old = coordinator.longPressRecognizer { old.view?.removeGestureRecognizer(old) }
            let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = coordinator
            map.addGestureRecognizer(tap)
            coordinator.recognizer = tap
            let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.longPressed(_:)))
            longPress.minimumPressDuration = 0.5
            longPress.cancelsTouchesInView = false
            longPress.delegate = coordinator
            map.addGestureRecognizer(longPress)
            coordinator.longPressRecognizer = longPress
            attachedMap = map
        }

        private static func maps(in view: UIView) -> [MKMapView] {
            if let map = view as? MKMapView { return [map] }
            return view.subviews.flatMap { maps(in: $0) }
        }
    }
}
