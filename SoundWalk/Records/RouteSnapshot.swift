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

    static func image(lines: [Line], size: CGSize, dark: Bool, lineWidth: CGFloat = 3) async -> UIImage? {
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
        }
    }
}
