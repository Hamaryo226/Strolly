import MapKit
import SwiftUI
import UIKit

/// iOS 27 の MapKit が地図の上端に付ける端の効果（`ScrollEdgeEffectView`。境目のはっきりした帯）を消す。
/// SwiftUI の `scrollEdgeEffectHidden` は地図には効かないので、地図の中のその層を直接隠す。
///
/// 地図が見えている間だけ、MapKit が層を表示し直したり作り直したりするのに追従する。
@MainActor
private final class MapEdgeEffectRemover {
    private weak var map: MKMapView?
    private var fallback: Timer?
    private var pendingSweep: Task<Void, Never>?
    private var known: [ObjectIdentifier: Effect] = [:]

    private struct Effect {
        weak var view: UIView?
        weak var parent: UIView?
        let observations: [NSKeyValueObservation]
    }

    func update(map: MKMapView?) {
        // 帯は iOS 27 の MapKit だけ。
        guard #available(iOS 27.0, *) else { return }
        guard let map, map.window != nil else {
            stop()
            return
        }
        // 同じ地図の変化には下の監視で追従する。
        guard self.map !== map else { return }
        stop()
        self.map = map
        sweep()
        // 見張っている親ごと差し替わる場合や、層があとから生成される場合も拾う。
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.scheduleSweep()
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        fallback = timer
    }

    func stop() {
        fallback?.invalidate()
        fallback = nil
        pendingSweep?.cancel()
        pendingSweep = nil
        map = nil
        known.removeAll()
    }

    private func scheduleSweep() {
        guard map != nil, pendingSweep == nil else { return }
        pendingSweep = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.pendingSweep = nil
            self.sweep()
        }
    }

    private func sweep() {
        guard let map, map.window != nil else {
            stop()
            return
        }
        known = known.filter { $0.value.view?.isDescendant(of: map) == true }
        collect(in: map)
    }

    private func collect(in view: UIView) {
        for subview in view.subviews {
            let name = String(describing: type(of: subview))
            if name.contains("ScrollEdgeEffect") {
                observe(subview, in: view)
                Self.suppress(subview)
            } else if !Self.skipped(name) {
                collect(in: subview)
            }
        }
    }

    private func observe(_ view: UIView, in parent: UIView) {
        let id = ObjectIdentifier(view)
        if let effect = known[id], effect.view === view, effect.parent === parent { return }

        // MapKit が既存の層を出し直したときは描画を待たずに隠す。親の直下の差し替えはまとめて探す。
        let hidden = view.observe(\.isHidden, options: [.new]) { [weak self, weak view] _, change in
            guard change.newValue == false else { return }
            self?.handleObservation { if let view { $0.resuppress(view) } }
        }
        let alpha = view.observe(\.alpha, options: [.new]) { [weak self, weak view] _, change in
            guard let alpha = change.newValue, alpha != 0 else { return }
            self?.handleObservation { if let view { $0.resuppress(view) } }
        }
        let children = parent.layer.observe(\.sublayers) { [weak self] _, _ in
            self?.handleObservation { $0.scheduleSweep() }
        }
        known[id] = Effect(view: view, parent: parent, observations: [hidden, alpha, children])
    }

    private nonisolated func handleObservation(_ action: @escaping @MainActor (MapEdgeEffectRemover) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { action(self) }
        } else {
            DispatchQueue.main.async { [weak self] in
                if let self { action(self) }
            }
        }
    }

    private func resuppress(_ view: UIView) {
        guard let map, map.window != nil,
              known[ObjectIdentifier(view)]?.view === view, view.isDescendant(of: map) else { return }
        Self.suppress(view)
    }

    private static func suppress(_ view: UIView) {
        if !view.isHidden { view.isHidden = true }
        if view.alpha != 0 { view.alpha = 0 }
    }

    /// 注釈・経路・地図の絵の層は数が多く、端の効果は入っていないので探さない。
    private static func skipped(_ name: String) -> Bool {
        name.contains("Annotation") || name.contains("Overlay") || name.contains("ScrollContainer")
            || name.contains("BasicMapView") || name.contains("MapLayer")
    }
}

/// SwiftUI の地図に載せた目印から、同じ領域を占める UIKit の地図を探す。
@MainActor
enum HostedMapLookup {
    static func map(near anchor: UIView) -> MKMapView? {
        guard let window = anchor.window, !anchor.bounds.isEmpty else { return nil }
        let target = anchor.convert(anchor.bounds, to: window).intersection(window.bounds)
        guard !target.isEmpty else { return nil }

        var branch = anchor
        while let parent = branch.superview, parent !== window {
            if let map = parent as? MKMapView { return map }
            // 同じ SwiftUI ページの近い枝から順に探す。小地図が重なっていても候補にしない。
            var best: (map: MKMapView, overlap: CGFloat)?
            for sibling in parent.subviews where sibling !== branch {
                find(in: sibling, target: target, window: window, best: &best)
            }
            if let best { return best.map }
            branch = parent
        }
        return nil
    }

    private static func find(in view: UIView, target: CGRect, window: UIWindow,
                             best: inout (map: MKMapView, overlap: CGFloat)?) {
        guard !view.isHidden, view.alpha > 0 else { return }
        if let map = view as? MKMapView {
            let overlap = map.convert(map.bounds, to: window).intersection(target)
            guard !overlap.isEmpty else { return }
            let area = overlap.width * overlap.height
            guard area >= target.width * target.height / 2, area > (best?.overlap ?? 0) else { return }
            best = (map, area)
            return
        }
        for subview in view.subviews { find(in: subview, target: target, window: window, best: &best) }
    }
}

/// 触れた所を、その下の地図（MKMapView）の部品にそのまま渡す透明な層。
/// 地図の SwiftUI の枠の外（安全領域を空けた所）でも、スワイプ・ピンチ・タップを地図に届ける
struct MapTouchForwarder: UIViewRepresentable {
    let map: () -> MKMapView?

    func makeUIView(context: Context) -> ForwardingView {
        let view = ForwardingView()
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: ForwardingView, context: Context) { uiView.map = map }

    final class ForwardingView: UIView {
        var map: (() -> MKMapView?)?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard self.point(inside: point, with: event), let window, let map = map?(), map.window === window else { return nil }
            let mapPoint = convert(point, to: map)
            return map.hitTest(mapPoint, with: event) ?? map
        }
    }
}

/// 地図（MKMapView）のタップを、地図の部品に付けたタップの見張りで受ける。
/// 地図が慣性で動いている間のタップも、動きを止めると同時にここに届く。2本指の操作やダブルタップの拡大は邪魔しない
struct MapTapCatcher: UIViewRepresentable {
    var suppressesEdgeEffect = false
    /// タップした位置（画面全体の座標）
    let onTap: (CGPoint) -> Void
    /// 長押しした位置（画面全体の座標）
    var onLongPress: ((CGPoint) -> Void)?
    var onMapChange: ((MKMapView?) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap, onMapChange: onMapChange) }

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        view.suppressesEdgeEffect = suppressesEdgeEffect
        return view
    }

    func updateUIView(_ uiView: FinderView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onLongPress = onLongPress
        context.coordinator.onMapChange = onMapChange
        uiView.suppressesEdgeEffect = suppressesEdgeEffect
        uiView.refreshMap()
    }

    static func dismantleUIView(_ uiView: FinderView, coordinator: Coordinator) {
        uiView.detach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: (CGPoint) -> Void
        var onLongPress: ((CGPoint) -> Void)?
        var onMapChange: ((MKMapView?) -> Void)?
        weak var recognizer: UITapGestureRecognizer?
        weak var longPressRecognizer: UILongPressGestureRecognizer?

        init(onTap: @escaping (CGPoint) -> Void, onMapChange: ((MKMapView?) -> Void)?) {
            self.onTap = onTap
            self.onMapChange = onMapChange
        }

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
        var suppressesEdgeEffect = false
        private weak var attachedMap: MKMapView?
        private let edgeEffect = MapEdgeEffectRemover()
        private var retry: Task<Void, Never>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            retry?.cancel()
            retry = nil
            refreshMap()
            guard window != nil, attachedMap == nil else { return }
            // 地図の部品はこの層より後に作られることがあるので、少しあとにもう一度探す
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                self?.refreshMap()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let window, attachedMap?.window !== window { refreshMap() }
        }

        func refreshMap() {
            guard let coordinator else { return }
            if let window {
                if attachedMap?.window !== window { attach(to: HostedMapLookup.map(near: self), coordinator: coordinator) }
            } else if attachedMap != nil {
                attach(to: nil, coordinator: coordinator)
            }
            edgeEffect.update(map: suppressesEdgeEffect ? attachedMap : nil)
        }

        func detach() {
            retry?.cancel()
            retry = nil
            edgeEffect.stop()
            if let coordinator { attach(to: nil, coordinator: coordinator) }
            coordinator = nil
        }

        private func removeRecognizers() {
            if let old = coordinator?.recognizer { old.view?.removeGestureRecognizer(old) }
            if let old = coordinator?.longPressRecognizer { old.view?.removeGestureRecognizer(old) }
        }

        private func attach(to map: MKMapView?, coordinator: Coordinator) {
            guard attachedMap !== map else { return }
            removeRecognizers()
            attachedMap = map
            defer { coordinator.onMapChange?(map) }
            guard let map else { return }
            retry?.cancel()
            retry = nil
            let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
            tap.cancelsTouchesInView = false
            tap.delegate = coordinator
            map.addGestureRecognizer(tap)
            coordinator.recognizer = tap
            let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.longPressed(_:)))
            longPress.minimumPressDuration = 0.5
            longPress.cancelsTouchesInView = false
            longPress.delegate = coordinator
            // 長押しを認識したときは、指を離しても同じ操作で吹き出しを開かない。
            tap.require(toFail: longPress)
            map.addGestureRecognizer(longPress)
            coordinator.longPressRecognizer = longPress
        }
    }
}
