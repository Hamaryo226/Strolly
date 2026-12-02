import MapKit
import SwiftUI

/// 「すべて」の同じ色のルートを、MapKit の複数線オーバーレイで描く。
final class NativeHistoryMapRenderer: NSObject, MKMapViewDelegate {
    private weak var map: MKMapView?
    private weak var forwardedDelegate: MKMapViewDelegate?
    private weak var unavailableMap: MKMapView?
    private var batches: [Batch] = []
    private var framing: (bounds: MKMapRect, polyline: MKPolyline)?
    private var reusableRevision: Int?
    // 画面を離れている間は、近い地図で使った量に収まる形状だけを保持する。
    private static let retainedLineLimit = 8_192
    private static let retainedPointLimit = 65_536
    private var delegateType: ObjectIdentifier?
    private var color: UIColor = .clear
    private var isDimmed = false
    #if DEBUG
    private var loggedRenderer = false
    #endif

    private struct PositionedLine {
        let line: MapRouteLine
        let bounds: MKMapRect
    }

    private struct Batch {
        let firstLine: MapRouteLine.ID
        let geometries: [MapRouteStrokeGeometry]
        let overlay: MKMultiPolyline

        func matches(_ lines: ArraySlice<PositionedLine>) -> Bool {
            geometries.elementsEqual(lines) { $0 === $1.line.geometry }
        }
    }

    @MainActor func keepInstalled(on map: MKMapView) -> Bool {
        guard self.map === map, !batches.isEmpty else { return false }
        if map.delegate === self { return true }
        // SwiftUI が描画を更新すると同じ種類の delegate が入れ替わる。新しい delegate へ転送する。
        guard let current = map.delegate,
              ObjectIdentifier(type(of: current)) == delegateType else { return false }
        forwardedDelegate = current
        map.delegate = self
        #if DEBUG
        if MapRouteLineLayer.profilesLines { AppEventLog.record("mapRouteBatchReconnect") }
        #endif
        return map.delegate === self
    }

    @MainActor func install(lines: [MapRouteLine], revision: Int, on map: MKMapView, dimmed: Bool) -> MKPolyline? {
        guard map !== unavailableMap, let first = lines.first else { detach(); return nil }

        if self.map == nil, reusableRevision == revision, let framing {
            guard prepareDelegate(for: map) else { detach(); return nil }
            color = UIColor(first.color)
            isDimmed = dimmed
            #if DEBUG
            loggedRenderer = false
            #endif
            map.delegate = self
            map.addOverlays(batches.map(\.overlay), level: .aboveRoads)
            #if DEBUG
            if MapRouteLineLayer.profilesLines {
                AppEventLog.record("mapRouteBatchReuse", "groups=\(batches.count) lines=\(lines.count)")
            }
            #endif
            return framing.polyline
        }

        var rect = MKMapRect.null
        var positioned: [PositionedLine] = []
        positioned.reserveCapacity(lines.count)
        var points = 0
        for line in lines {
            guard let bounds = line.bounds else { detach(); return nil }
            rect = rect.union(bounds)
            positioned.append(PositionedLine(line: line, bounds: bounds))
            points += line.geometry.pointCount
        }
        guard rect.width < MKMapRect.world.width / 2 else { detach(); return nil }

        let needsDelegate = !keepInstalled(on: map)
        if needsDelegate {
            detach()
            guard prepareDelegate(for: map) else { return nil }
        }

        // MapKit に渡すバッチの範囲を抑えて、タイル描画時に不要な線をたどる量も抑える。
        if rect.width >= rect.height {
            positioned.sort { $0.bounds.midX < $1.bounds.midX }
        } else {
            positioned.sort { $0.bounds.midY < $1.bounds.midY }
        }
        let installed = Set(map.overlays(in: .aboveRoads).map(ObjectIdentifier.init))
        let existing = Dictionary(batches.map { ($0.firstLine, $0) }, uniquingKeysWith: { first, _ in first })
        var retained: Set<ObjectIdentifier> = []
        var added: [MKMultiPolyline] = []
        let batchSize = 128
        let updated = stride(from: 0, to: positioned.count, by: batchSize).compactMap { start -> Batch? in
            let end = min(start + batchSize, positioned.count)
            let group = positioned[start..<end]
            let firstLine = positioned[start].line.id
            // 線の並びと形が変わらないグループは、レンダラーと一緒に地図に残す。
            if let batch = existing[firstLine], batch.matches(group) {
                let id = ObjectIdentifier(batch.overlay)
                if installed.contains(id) { retained.insert(id) }
                else { added.append(batch.overlay) }
                return batch
            }
            let geometries = group.map { $0.line.geometry }
            let polylines = geometries.compactMap { $0.makePolyline() }
            guard !polylines.isEmpty else { return nil }
            let overlay = MKMultiPolyline(polylines)
            added.append(overlay)
            return Batch(firstLine: firstLine, geometries: geometries, overlay: overlay)
        }
        guard !updated.isEmpty else { detach(); return nil }

        let removed = batches.map(\.overlay).filter {
            let id = ObjectIdentifier($0)
            return installed.contains(id) && !retained.contains(id)
        }
        batches = updated
        reusableRevision = lines.count <= Self.retainedLineLimit && points <= Self.retainedPointLimit ? revision : nil
        let newColor = UIColor(first.color)
        let restyle = newColor != color || isDimmed != dimmed
        color = newColor
        isDimmed = dimmed
        #if DEBUG
        if !added.isEmpty { loggedRenderer = false }
        if MapRouteLineLayer.profilesLines {
            AppEventLog.record("mapRouteBatchChange", "retained=\(retained.count) added=\(added.count) removed=\(removed.count)")
        }
        #endif
        if needsDelegate { map.delegate = self }
        if !removed.isEmpty { map.removeOverlays(removed) }
        if !added.isEmpty { map.addOverlays(added, level: .aboveRoads) }
        if restyle && !retained.isEmpty { restyleInstalled(on: map, retaining: retained) }

        // SwiftUI のカメラの自動調整には、元のルート全体の範囲を知らせる。
        if let framing, MKMapRectEqualToRect(framing.bounds, rect) { return framing.polyline }
        let corners = [MKMapPoint(x: rect.minX, y: rect.minY), MKMapPoint(x: rect.maxX, y: rect.maxY)]
        let polyline = MKPolyline(points: corners, count: corners.count)
        framing = (rect, polyline)
        return polyline
    }

    @MainActor private func prepareDelegate(for map: MKMapView) -> Bool {
        guard map !== unavailableMap, let previous = map.delegate, !(previous is NativeHistoryMapRenderer)
        else { return false }
        self.map = map
        forwardedDelegate = previous
        delegateType = ObjectIdentifier(type(of: previous))
        return true
    }

    @MainActor func setDimmed(_ dimmed: Bool) {
        guard dimmed != isDimmed, let map else { return }
        isDimmed = dimmed
        restyleInstalled(on: map)
    }

    @MainActor private func restyleInstalled(on map: MKMapView, retaining: Set<ObjectIdentifier>? = nil) {
        for batch in batches {
            guard retaining?.contains(ObjectIdentifier(batch.overlay)) != false,
                  let renderer = map.renderer(for: batch.overlay) as? MKMultiPolylineRenderer else { continue }
            renderer.strokeColor = strokeColor
            renderer.setNeedsDisplay()
        }
    }

    @MainActor func detach(keepingPreparation: Bool = false) {
        let attachedMap = map
        let previous = forwardedDelegate
        let previousType = delegateType
        let overlays = attachedMap == nil ? [] : batches.map(\.overlay)
        map = nil
        if !keepingPreparation || reusableRevision == nil { discardSuspendedPreparation() }
        forwardedDelegate = nil
        delegateType = nil
        if let map = attachedMap {
            if map.delegate === self {
                map.delegate = previous
            } else if let current = map.delegate, ObjectIdentifier(type(of: current)) != previousType {
                // SwiftUI が delegate を差し替えた地図では、その所有権を守る。
                unavailableMap = map
            }
            if !overlays.isEmpty { map.removeOverlays(overlays) }
        }
    }

    @MainActor func discardSuspendedPreparation() {
        guard map == nil else { return }
        batches.removeAll()
        framing = nil
        reusableRevision = nil
    }

    private var strokeColor: UIColor { color.withAlphaComponent(isDimmed ? 0.3 : 1) }

    @MainActor func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if let multi = overlay as? MKMultiPolyline, batches.contains(where: { $0.overlay === multi }) {
            #if DEBUG
            if MapRouteLineLayer.profilesLines, !loggedRenderer {
                loggedRenderer = true
                AppEventLog.record("mapNativeOverlayDrawing", "count=\(multi.polylines.count)")
            }
            #endif
            let renderer = MKMultiPolylineRenderer(multiPolyline: multi)
            renderer.strokeColor = strokeColor
            renderer.lineWidth = 4
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }
        return forwardedDelegate?.mapView?(mapView, rendererFor: overlay) ?? MKOverlayRenderer(overlay: overlay)
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || forwardedDelegate?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let forwardedDelegate, forwardedDelegate.responds(to: aSelector) { return forwardedDelegate }
        return super.forwardingTarget(for: aSelector)
    }

    #if DEBUG
    @MainActor var batchCount: Int { batches.count }
    #endif
}
