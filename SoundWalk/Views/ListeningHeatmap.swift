import MapKit
import SoundWalkCore
import SwiftUI

/// 曲を聴いた所の濃淡（地図の「すべて」で炎のボタンを押したとき）。
/// 約100m の升目ごとに、そこを通った曲の数を数え、多いほど赤く濃く塗る。
/// よく歩く街・通り道が、音楽の濃さで見える
struct HeatCell: Identifiable, Sendable {
    let id: Int
    let center: CLLocationCoordinate2D
    /// 0〜1（いちばん多い升目が1。数の対数で）
    let intensity: Double

    var color: Color {
        // 少ない所は橙、多い所は赤
        Color(hue: 0.09 * (1 - intensity), saturation: 0.95, brightness: 1)
    }

    var opacity: Double { 0.18 + 0.5 * intensity }
}

enum ListeningHeatmap {
    /// 升目（緯度・経度を升目の大きさで割った番号）
    private struct CellKey: Hashable {
        let row: Int
        let column: Int
    }

    static let cellMeters: Double = 100
    /// 塗る升目の数の上限（多すぎると地図が重い。数の多い所から）
    static let maxCells = 800

    /// 曲ごとの線から、升目ごとの曲の数を数える（重いので裏で）
    static func cells(from lines: [[[CLLocationCoordinate2D]]]) async -> [HeatCell] {
        await Task.detached(priority: .userInitiated) {
            guard let origin = lines.lazy.flatMap({ $0 }).flatMap({ $0 }).first else { return [] }
            let latStep = cellMeters / 111_320
            let lonStep = cellMeters / (111_320 * max(cos(origin.latitude * .pi / 180), 0.01))
            func key(_ c: CLLocationCoordinate2D) -> CellKey {
                CellKey(row: Int((c.latitude / latStep).rounded(.down)), column: Int((c.longitude / lonStep).rounded(.down)))
            }
            var counts: [CellKey: Int] = [:]
            for playLines in lines {
                // 1曲は、同じ升目を何度通っても1回と数える
                var touched = Set<CellKey>()
                for line in playLines {
                    for (a, b) in zip(line, line.dropFirst()) {
                        // 升目を飛ばさないよう、升目の半分ごとに点を取る
                        let steps = max(1, Int(max(abs(b.latitude - a.latitude) / latStep,
                                                   abs(b.longitude - a.longitude) / lonStep) * 2))
                        for i in 0...steps {
                            let t = Double(i) / Double(steps)
                            touched.insert(key(CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                                                      longitude: a.longitude + (b.longitude - a.longitude) * t)))
                        }
                    }
                    if line.count == 1 { touched.insert(key(line[0])) }
                }
                for cell in touched { counts[cell, default: 0] += 1 }
            }
            let top = counts.sorted { $0.value > $1.value }.prefix(maxCells)
            let maxLog = log(Double((top.first?.value ?? 1) + 1))
            return top.enumerated().map { index, entry in
                let center = CLLocationCoordinate2D(latitude: (Double(entry.key.row) + 0.5) * latStep,
                                                    longitude: (Double(entry.key.column) + 0.5) * lonStep)
                return HeatCell(id: index, center: center, intensity: log(Double(entry.value + 1)) / max(maxLog, 0.001))
            }
        }.value
    }
}
