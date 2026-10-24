import MapKit
import SoundWalkCore
import UIKit

/// ルートを描いた地図の画像（記録の日・週の振り返り）。
/// 曲が多い日（数百曲）でも、地図に線を1本ずつ載せずに1枚の画像に描くので軽い
enum RouteSnapshot {
    struct Line {
        let points: [GeoPoint]
        let color: UIColor
    }

    /// 番号の付いた印（散歩中に撮った写真の場所）
    struct Marker {
        let point: GeoPoint
        let label: String
        let color: UIColor
    }

    static func image(lines: [Line], markers: [Marker] = [], size: CGSize, dark: Bool,
                      lineWidth: CGFloat = 3) async -> UIImage? {
        var rect = MKMapRect.null
        for line in lines {
            for p in line.points {
                let point = MKMapPoint(p.clCoordinate)
                rect = rect.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            }
        }
        guard !rect.isNull else { return nil }
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect.insetBy(dx: -rect.width * 0.15 - 400, dy: -rect.height * 0.15 - 400)
        options.size = size
        options.scale = 3
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        options.pointOfInterestFilter = .excludingAll
        guard let shot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        return UIGraphicsImageRenderer(size: size).image { context in
            shot.image.draw(at: .zero)
            let cg = context.cgContext
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for line in lines where line.points.count >= 2 {
                cg.setStrokeColor(line.color.cgColor)
                for (i, p) in line.points.enumerated() {
                    let point = shot.point(for: p.clCoordinate)
                    i == 0 ? cg.move(to: point) : cg.addLine(to: point)
                }
                cg.strokePath()
            }
            // 印は線の上に。白い丸に色の縁と番号
            let radius: CGFloat = 9
            let font = UIFont.systemFont(ofSize: 10, weight: .bold)
            for marker in markers {
                let center = shot.point(for: marker.point.clCoordinate)
                let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                cg.setFillColor(UIColor.white.cgColor)
                cg.fillEllipse(in: circle)
                cg.setStrokeColor(marker.color.cgColor)
                cg.setLineWidth(2.5)
                cg.strokeEllipse(in: circle)
                let text = NSAttributedString(string: marker.label, attributes: [.font: font, .foregroundColor: marker.color])
                let textSize = text.size()
                text.draw(at: CGPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2))
            }
        }
    }
}
