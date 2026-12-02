import MapKit

/// 近い経路をまとめて、画面の周辺にある経路だけを元の描画順で返す。
struct MapRouteBoundsIndex: Sendable {
    private struct PositionedLine {
        let index: Int
        let bounds: MKMapRect
    }

    private struct Tile: Sendable {
        let range: Range<Int>
        let bounds: MKMapRect
    }

    private static let tileSize = 32
    private let tiles: [Tile]
    private let order: [Int]
    private let unbounded: [Int]

    init?(count: Int, boundsAt: (Int) -> MKMapRect?) {
        guard count >= 256 else { return nil }
        var positioned: [PositionedLine] = []
        positioned.reserveCapacity(count)
        var unbounded: [Int] = []
        var area = MKMapRect.null
        for index in 0..<count {
            if let bounds = boundsAt(index) {
                positioned.append(PositionedLine(index: index, bounds: bounds))
                area = area.union(bounds)
            } else {
                // 日付変更線をまたぐ経路など、絞り込めないものは毎回残す。
                unbounded.append(index)
            }
        }
        guard positioned.count >= 256, unbounded.count < count / 2 else { return nil }
        let wide = area.width >= area.height
        positioned.sort { wide ? $0.bounds.midX < $1.bounds.midX : $0.bounds.midY < $1.bounds.midY }
        let tileSize = Self.tileSize
        let tilesAcross = Int(ceil(sqrt(Double(positioned.count) / Double(tileSize))))
        let stripeSize = tileSize * tilesAcross
        var order: [Int] = []
        order.reserveCapacity(positioned.count)
        var tiles: [Tile] = []
        for start in stride(from: 0, to: positioned.count, by: stripeSize) {
            let end = min(start + stripeSize, positioned.count)
            let stripe = positioned[start..<end].sorted {
                wide ? $0.bounds.midY < $1.bounds.midY : $0.bounds.midX < $1.bounds.midX
            }
            for first in stride(from: 0, to: stripe.count, by: tileSize) {
                let last = min(first + tileSize, stripe.count)
                let tileStart = order.count
                var bounds = MKMapRect.null
                for line in stripe[first..<last] {
                    order.append(line.index)
                    bounds = bounds.union(line.bounds)
                }
                tiles.append(Tile(range: tileStart..<order.count, bounds: bounds))
            }
        }
        self.order = order
        self.unbounded = unbounded
        self.tiles = tiles
    }

    /// 広域表示は、選別した結果を並べ直すより元の配列を順に調べる方が軽い。
    func select(in viewport: MKMapRect, including selected: [Int], boundsAt: (Int) -> MKMapRect?) -> [Int]? {
        var candidates: [Range<Int>] = []
        var count = unbounded.count
        let limit = (order.count + unbounded.count) / 2
        for tile in tiles where viewport.intersectsIncludingEdges(tile.bounds) {
            count += tile.range.count
            guard count < limit else { return nil }
            candidates.append(tile.range)
        }
        var visible = unbounded
        visible.reserveCapacity(count + selected.count)
        for range in candidates {
            for index in order[range] {
                if let bounds = boundsAt(index), viewport.intersectsIncludingEdges(bounds) { visible.append(index) }
            }
        }
        for index in selected {
            if let bounds = boundsAt(index), !viewport.intersectsIncludingEdges(bounds) { visible.append(index) }
        }
        visible.sort()
        return visible
    }
}

extension MKMapRect {
    /// 横線・縦線・一点の経路も、境界上にあれば表示する。
    func intersectsIncludingEdges(_ rect: MKMapRect) -> Bool {
        minX <= rect.maxX && maxX >= rect.minX && minY <= rect.maxY && maxY >= rect.minY
    }
}
