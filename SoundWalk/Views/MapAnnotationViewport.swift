import MapKit
import SoundWalkCore
import SwiftUI

/// 地図に重なる目印を、画面座標へ変換する前に絞るための範囲。
struct MapAnnotationViewport {
    let bounds: MKMapRect

    init?(screen: CGRect, visibleMapWidth: Double, padding: CGFloat,
          coordinateAt: (CGPoint) -> CLLocationCoordinate2D,
          pointAt: (CLLocationCoordinate2D) -> CGPoint) {
        let halfWorld = MKMapRect.world.width / 2
        guard !screen.isEmpty, visibleMapWidth > 0 else { return nil }
        // 余白を足した範囲が地球の半分を超える場合、経度が折り返すと狭い範囲に見えることがある。
        let widthScale = 1 + Double(2 * padding / min(screen.width, screen.height))
        guard visibleMapWidth * widthScale < halfWorld else { return nil }
        let expanded = screen.insetBy(dx: -padding, dy: -padding)
        let corners = [CGPoint(x: expanded.minX, y: expanded.minY), CGPoint(x: expanded.maxX, y: expanded.minY),
                       CGPoint(x: expanded.minX, y: expanded.maxY), CGPoint(x: expanded.maxX, y: expanded.maxY)]
        var minX = Double.infinity, maxX = -Double.infinity
        var minY = Double.infinity, maxY = -Double.infinity
        for corner in corners {
            let coordinate = coordinateAt(corner)
            guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }
            let projected = pointAt(coordinate)
            // 地図の端で変換を打ち切る場合は、画面外の余白を求められない。
            guard abs(projected.x - corner.x) <= 1, abs(projected.y - corner.y) <= 1 else { return nil }
            let point = MKMapPoint(coordinate)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        // 日付変更線をまたぐ範囲や、地球全体に近い表示では、元の変換に任せる。
        guard maxX > minX, maxY > minY, maxX - minX < halfWorld else { return nil }
        bounds = MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    func contains(_ point: MKMapPoint) -> Bool {
        point.x >= bounds.minX && point.x <= bounds.maxX && point.y >= bounds.minY && point.y <= bounds.maxY
    }

    func contains(_ viewport: Self) -> Bool { bounds.contains(viewport.bounds) }

    func intersects(_ rect: MKMapRect) -> Bool {
        bounds.intersectsIncludingEdges(rect)
    }

    func expanding(by fraction: Double) -> Self {
        Self(bounds: bounds.insetBy(dx: -bounds.width * fraction, dy: -bounds.height * fraction))
    }

    init(bounds: MKMapRect) { self.bounds = bounds }
}

struct MapAnnotationPoint: Sendable {
    let coordinate: GeoPoint
    let mapPoint: MKMapPoint?

    init(coordinate: GeoPoint) {
        self.coordinate = coordinate
        let location = coordinate.clCoordinate
        guard CLLocationCoordinate2DIsValid(location) else {
            mapPoint = nil
            return
        }
        let point = MKMapPoint(location)
        mapPoint = point.x.isFinite && point.y.isFinite ? point : nil
    }
}

/// MapReader と UIKit の座標系が平行移動だけのとき、MapKit から画面上の点を直接読む。
@MainActor
struct MapAnnotationProjection {
    private let map: MKMapView
    private let offset: CGPoint

    init?(map: MKMapView?, proxy: MapProxy) {
        guard let map, map.window != nil, !map.bounds.isEmpty, map.camera.pitch == 0 else { return nil }
        let mapWidth = map.visibleMapRect.width
        guard mapWidth > 0, mapWidth < MKMapRect.world.width / 2 else { return nil }
        let bounds = map.bounds

        func offset(at point: CGPoint) -> CGPoint? {
            let coordinate = map.convert(point, toCoordinateFrom: map)
            guard CLLocationCoordinate2DIsValid(coordinate), let reference = proxy.convert(coordinate, to: .local) else {
                return nil
            }
            let native = map.convert(coordinate, toPointTo: map)
            let offset = CGPoint(x: reference.x - native.x, y: reference.y - native.y)
            return offset.x.isFinite && offset.y.isFinite ? offset : nil
        }

        // レイアウトの切り替え中などに座標の軸や拡大率が異なれば、MapReader の変換を使う。
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        guard let translation = offset(at: center),
              translation == offset(at: CGPoint(x: center.x + bounds.width / 4, y: center.y)),
              translation == offset(at: CGPoint(x: center.x, y: center.y + bounds.height / 4))
        else { return nil }
        self.map = map
        self.offset = translation
    }

    func point(for point: MapAnnotationPoint) -> CGPoint? {
        guard point.mapPoint != nil else { return nil }
        let native = map.convert(point.coordinate.clCoordinate, toPointTo: map)
        guard native.x.isFinite, native.y.isFinite else { return nil }
        return CGPoint(x: native.x + offset.x, y: native.y + offset.y)
    }
}

/// 画面が狭いときに、表示範囲にある共有座標と、それを使う曲だけを引く。
struct MapAnnotationIndex: Sendable {
    static let minimumPointCount = 128

    struct Selection: Equatable {
        let points: [Int]
        let overlays: [Int]
    }

    struct SelectionCache {
        fileprivate var query: Query?
        fileprivate var selection: Selection?
    }

    fileprivate struct Query: Equatable {
        let indexID: UUID
        let x: Range<Int>
        let y: Range<Int>
        let selectedStart: Int?
        let selectedMiddle: Int?
    }

    private let id = UUID()
    private let byX: [Int]
    private let byY: [Int]
    private let unprojectable: [Int]
    /// 座標ごとの曲一覧を、座標の数だけ配列を確保せず一つに詰めておく。
    private let offsets: [Int]
    private let memberships: [Int]
    private let overlayCount: Int

    init?(points: [MapAnnotationPoint], overlayCount: Int, pointIndices: (Int) -> (start: Int?, middle: Int?)) {
        guard points.count >= Self.minimumPointCount else { return nil }
        var positions: [Int] = []
        var unprojectable: [Int] = []
        for index in points.indices {
            if points[index].mapPoint == nil { unprojectable.append(index) }
            else { positions.append(index) }
        }
        self.unprojectable = unprojectable
        byX = positions.sorted { Self.x(of: points[$0]) < Self.x(of: points[$1]) }
        byY = positions.sorted { Self.y(of: points[$0]) < Self.y(of: points[$1]) }
        self.overlayCount = overlayCount

        var offsets = Array(repeating: 0, count: points.count + 1)
        for index in 0..<overlayCount {
            let anchors = pointIndices(index)
            if let point = anchors.start { offsets[point + 1] += 1 }
            if let point = anchors.middle, point != anchors.start { offsets[point + 1] += 1 }
        }
        for index in points.indices { offsets[index + 1] += offsets[index] }
        self.offsets = offsets
        var next = offsets
        var memberships = Array(repeating: 0, count: offsets[points.count])
        for index in 0..<overlayCount {
            let anchors = pointIndices(index)
            if let point = anchors.start {
                memberships[next[point]] = index
                next[point] += 1
            }
            if let point = anchors.middle, point != anchors.start {
                memberships[next[point]] = index
                next[point] += 1
            }
        }
        self.memberships = memberships
    }

    func select(in viewport: MapAnnotationViewport, points: [MapAnnotationPoint],
                selectedStart: Int?, selectedMiddle: Int?, reusing cache: inout SelectionCache) -> Selection? {
        let bounds = viewport.bounds
        let x = Self.matching(byX, in: bounds.minX...bounds.maxX) { Self.x(of: points[$0]) }
        let y = Self.matching(byY, in: bounds.minY...bounds.maxY) { Self.y(of: points[$0]) }
        // 四辺が同じ座標の間にある間は、画面内に入る点と曲の順番が同じ。
        let query = Query(indexID: id, x: x.indices, y: y.indices,
                          selectedStart: selectedStart, selectedMiddle: selectedMiddle)
        if cache.query == query { return cache.selection }
        let selection = collect(x: x, y: y, in: viewport, points: points,
                                selectedStart: selectedStart, selectedMiddle: selectedMiddle)
        cache = SelectionCache(query: query, selection: selection)
        return selection
    }

    private func collect(x: ArraySlice<Int>, y: ArraySlice<Int>, in viewport: MapAnnotationViewport,
                         points: [MapAnnotationPoint], selectedStart: Int?, selectedMiddle: Int?) -> Selection? {
        // 両軸の候補だけで十分広いと分かる場合は、点の一覧を作らず順次走査へ戻る。
        let pointLimit = points.count / 3
        guard x.count + y.count - byX.count + unprojectable.count < pointLimit else { return nil }
        var included = unprojectable
        for index in x.count <= y.count ? x : y {
            if let point = points[index].mapPoint, viewport.contains(point) { included.append(index) }
            if included.count >= pointLimit { return nil }
        }
        // 選んだ曲の座標は画面外でも変換する。同じ場所を参照している他の曲にもこの変換を使う。
        for index in [selectedStart, selectedMiddle].compactMap({ $0 }) {
            if let point = points[index].mapPoint, !viewport.contains(point), !included.contains(index) {
                included.append(index)
            }
        }

        // 広域表示では、検索結果の集合や並べ替えを増やさず、従来どおり配列を順に走査する。
        guard included.count < pointLimit else { return nil }
        let limit = max(1, overlayCount / 3)
        var overlays = Set<Int>()
        for index in included {
            let range = offsets[index]..<offsets[index + 1]
            guard range.count < limit else { return nil }
            overlays.formUnion(memberships[range])
            guard overlays.count < limit else { return nil }
        }
        // 座標変換は曲の順番と独立している。索引順のまま使い、曲だけを従来の描画順に並べる。
        return Selection(points: included, overlays: overlays.sorted(by: >))
    }

    private static func x(of point: MapAnnotationPoint) -> Double { point.mapPoint?.x ?? .infinity }
    private static func y(of point: MapAnnotationPoint) -> Double { point.mapPoint?.y ?? .infinity }

    private static func matching(_ ordered: [Int], in range: ClosedRange<Double>,
                                 value: (Int) -> Double) -> ArraySlice<Int> {
        func boundary(where isBefore: (Double) -> Bool) -> Int {
            var low = 0
            var high = ordered.count
            while low < high {
                let middle = low + (high - low) / 2
                if isBefore(value(ordered[middle])) { low = middle + 1 }
                else { high = middle }
            }
            return low
        }
        let start = boundary { $0 < range.lowerBound }
        let end = boundary { $0 <= range.upperBound }
        return ordered[start..<end]
    }
}
