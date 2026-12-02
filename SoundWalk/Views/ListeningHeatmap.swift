import SwiftData
import SwiftUI

extension ListeningHeatGrid.Cell {
    var color: Color {
        // 少ない所は橙、多い所は赤
        Color(hue: 0.09 * (1 - intensity), saturation: 0.95, brightness: 1)
    }

    var opacity: Double { 0.18 + 0.5 * intensity }
}

enum ListeningHeatmap {
    /// 曲ごとの線を1曲ずつ取り出す。ヒートマップ用に全ルートをメモリに持たない。
    static func cells(for records: [MapPlayRecord], in container: ModelContainer,
                      routes: MapRouteCache) throws -> [ListeningHeatGrid.Cell] {
        var grid = ListeningHeatGrid()
        try routes.forEach(records, in: container) { _, _, geometry in
            try grid.countPlay(geometry.lines.lazy.map(\.coordinates))
        }
        return try grid.cells()
    }
}
