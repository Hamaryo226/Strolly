import MapKit
import Observation
import SoundWalkCore
import SwiftUI

struct MapRouteLine: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let playID: UUID
        let segment: Int
    }

    let id: ID
    let geometry: MapRouteStrokeGeometry
    let color: Color
    let bounds: MKMapRect?

    func hasSameStroke(as other: Self) -> Bool {
        id == other.id && geometry === other.geometry && color == other.color
    }

    /// ルート全体の範囲は、各区間の線も含む。保存済みの座標をもう一度全点変換する必要はない。
    static func mapBounds(_ bounds: (southWest: GeoPoint, northEast: GeoPoint)?) -> MKMapRect? {
        guard let bounds, abs(bounds.southWest.latitude) < 85, abs(bounds.northEast.latitude) < 85 else { return nil }
        let southWest = bounds.southWest.clCoordinate
        let northEast = bounds.northEast.clCoordinate
        guard CLLocationCoordinate2DIsValid(southWest), CLLocationCoordinate2DIsValid(northEast) else { return nil }
        let westSouth = MKMapPoint(southWest), eastNorth = MKMapPoint(northEast)
        let width = eastNorth.x - westSouth.x
        let height = westSouth.y - eastNorth.y
        // 日付変更線をまたぐ線の範囲は、ここでは絞らない。
        guard width >= 0, width < MKMapRect.world.width / 2, height >= 0 else { return nil }
        return MKMapRect(x: westSouth.x, y: eastNorth.y, width: width, height: height)
    }
}

/// 画面が余白に達するまで、MapKit に渡した線をそのまま使う。
@MainActor @Observable
final class MapRouteLineLayer {
    static let minimumCount = 128
    enum Paths {
        case individual([MapRouteLine])
        case grouped(MKPolyline)
    }

    private(set) var usesSingleColor = false
    private(set) var paths: Paths = .individual([])
    @ObservationIgnored private var visible: [MapRouteLine] = []
    @ObservationIgnored private var all: [MapRouteLine] = []
    @ObservationIgnored private var boundsIndex: MapRouteBoundsIndex?
    @ObservationIgnored private var selectedIndices: [Int] = []
    @ObservationIgnored private var coverage: MapAnnotationViewport?
    @ObservationIgnored private var includedSelection: UUID?
    @ObservationIgnored private weak var map: MKMapView?
    @ObservationIgnored private let nativeRenderer = NativeHistoryMapRenderer()
    @ObservationIgnored private var visibleRevision = 0
    @ObservationIgnored private var batchRevision: Int?
    @ObservationIgnored private var individualRevision: Int? = 0
    @ObservationIgnored private var isSynchronizingNative = false
    var count: Int { all.count }

    #if DEBUG
    static let profilesLines = ProcessInfo.processInfo.arguments.contains("--profile-map-route-lines")
    #endif

    func connect(to map: MKMapView?) {
        guard self.map !== map else { return }
        suspendNativeRoutes(keepingPreparation: true)
        self.map = map
    }

    func suspendNativeRoutes(keepingPreparation: Bool = false) {
        // MapKit の変更からカメラの通知が戻ってきても、途中で再登録しない。
        guard !isSynchronizingNative else { return }
        isSynchronizingNative = true
        defer { isSynchronizingNative = false }
        batchRevision = nil
        nativeRenderer.detach(keepingPreparation: keepingPreparation)
    }

    func discardSuspendedRoutes() { nativeRenderer.discardSuspendedPreparation() }

    func replace(with lines: [MapRouteLine], boundsIndex: MapRouteBoundsIndex?, singleColor: Bool,
                 viewport: MapAnnotationViewport?, selection: UUID?) {
        all = lines
        self.boundsIndex = boundsIndex
        if usesSingleColor != singleColor { usesSingleColor = singleColor }
        update(viewport: viewport, selection: selection, replacing: true)
    }

    func update(viewport: MapAnnotationViewport?, selection: UUID?, whileMoving: Bool = false) {
        // 広域や傾きで全件表示に戻した後、カメラが止まるまでは再び絞らない。
        if whileMoving && coverage == nil {
            synchronizeBatches(dimmed: selection != nil)
            return
        }
        update(viewport: viewport, selection: selection, replacing: false)
    }

    private func update(viewport: MapAnnotationViewport?, selection: UUID?, replacing: Bool) {
        let dimmed = selection != nil
        defer { synchronizeBatches(dimmed: dimmed) }
        let selection = usesSingleColor ? nil : selection
        if !replacing {
            if let viewport {
                if coverage?.contains(viewport) == true, selection == includedSelection { return }
            } else if coverage == nil {
                return
            }
        }
        if replacing || selection != includedSelection {
            if boundsIndex != nil, let selection {
                selectedIndices = all.indices.filter { all[$0].id.playID == selection }
            } else {
                selectedIndices = []
            }
            includedSelection = selection
        }
        coverage = viewport?.expanding(by: 0.25)
        let lines: [MapRouteLine]
        if let coverage {
            if let visibleIndices = boundsIndex?.select(in: coverage.bounds, including: selectedIndices, boundsAt: { all[$0].bounds }) {
                lines = visibleIndices.map { all[$0] }
            } else {
                lines = all.filter { line in
                    line.id.playID == selection || line.bounds.map(coverage.intersects) != false
                }
            }
        } else {
            lines = all
        }
        if !visible.elementsEqual(lines, by: { $0.hasSameStroke(as: $1) }) {
            visible = lines
            visibleRevision &+= 1
            #if DEBUG
            if Self.profilesLines { AppEventLog.record("mapRouteLines", "visible=\(lines.count) total=\(all.count)") }
            #endif
        }
    }

    private func synchronizeBatches(dimmed: Bool) {
        guard !isSynchronizingNative else { return }
        isSynchronizingNative = true
        defer { isSynchronizingNative = false }
        guard usesSingleColor, visible.count >= 256, let map, map.window != nil else {
            if batchRevision != nil {
                batchRevision = nil
                nativeRenderer.detach()
            }
            publishIndividualRoutes()
            return
        }
        if batchRevision == visibleRevision {
            if nativeRenderer.keepInstalled(on: map) {
                nativeRenderer.setDimmed(dimmed)
            } else if case .grouped = paths {
                #if DEBUG
                if Self.profilesLines { AppEventLog.record("mapRouteBatchFallback") }
                #endif
                nativeRenderer.detach()
                publishIndividualRoutes()
            }
            return
        }
        batchRevision = visibleRevision
        #if DEBUG
        let start = Self.profilesLines ? CACurrentMediaTime() : nil
        #endif
        if let framing = nativeRenderer.install(lines: visible, revision: visibleRevision, on: map, dimmed: dimmed) {
            individualRevision = nil
            switch paths {
            case .grouped(let previous) where previous === framing: break
            default: paths = .grouped(framing)
            }
        } else {
            publishIndividualRoutes()
        }
        #if DEBUG
        if let start {
            let elapsed = Int((CACurrentMediaTime() - start) * 1_000)
            AppEventLog.record("mapRouteBatches", "groups=\(nativeRenderer.batchCount) lines=\(visible.count) ms=\(elapsed)")
        }
        #endif
    }

    private func publishIndividualRoutes() {
        if individualRevision != visibleRevision {
            individualRevision = visibleRevision
            paths = .individual(visible)
        }
    }
}

struct RecordedRouteLines: MapContent {
    let layer: MapRouteLineLayer
    let selectedID: UUID?
    let selected: PlayOverlay?

    private static let routeStroke = StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
    private static let selectedStroke = StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round)

    @MapContentBuilder var body: some MapContent {
        let backgroundMode = layer.usesSingleColor
        switch layer.paths {
        case .grouped(let framingPolyline):
            MapPolyline(framingPolyline).stroke(.clear, style: Self.routeStroke)
        case .individual(let lines):
            ForEach(lines) { line in
                let selectedLine = !backgroundMode && line.id.playID == selectedID
                line.geometry.content
                    .stroke(line.color.opacity(selectedID == nil || selectedLine ? 1 : 0.3),
                            style: selectedLine ? Self.selectedStroke : Self.routeStroke)
            }
        }
        if backgroundMode, let selected {
            ForEach(selected.lines.indices, id: \.self) { index in
                MapPolyline(coordinates: selected.lines[index].coordinates)
                    .stroke(selected.color, style: Self.selectedStroke)
            }
        }
    }
}
