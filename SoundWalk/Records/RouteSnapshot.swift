import MapKit
import SoundWalkCore
import UIKit

/// ルートを描いた地図の画像（記録の日・週の振り返り）。
/// 曲が多い日（数百曲）でも、地図に線を1本ずつ載せずに1枚の画像に描くので軽い
enum RouteSnapshot {
    struct Viewport: Equatable, Sendable {
        let mapRect: MKMapRect
        let size: CGSize
        let dark: Bool

        init(bounds: MKMapRect, size: CGSize, dark: Bool) {
            mapRect = bounds.insetBy(dx: -bounds.width * 0.15 - 400, dy: -bounds.height * 0.15 - 400)
            self.size = size
            self.dark = dark
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.mapRect.origin.x == rhs.mapRect.origin.x && lhs.mapRect.origin.y == rhs.mapRect.origin.y
                && lhs.mapRect.width == rhs.mapRect.width && lhs.mapRect.height == rhs.mapRect.height
                && lhs.size == rhs.size && lhs.dark == rhs.dark
        }
    }

    /// 経路だけが変わったとき、同じ範囲の背景を取得し直さない。画面ごとに1枚だけ保持する。
    @MainActor
    final class BackgroundCache<Background: Sendable> {
        private struct Request {
            let id = UUID()
            let viewport: Viewport
            let task: Task<Background?, Never>
        }

        private let capture: @MainActor (Viewport) async -> Background?
        private var request: Request?
        private var hasCachedBackground = false

        init(capture: @escaping @MainActor (Viewport) async -> Background?) {
            self.capture = capture
        }

        func background(for viewport: Viewport) async -> Background? {
            guard !Task.isCancelled else { return nil }
            let active: Request
            if let request, request.viewport == viewport {
                active = request
            } else {
                reset()
                let capture = capture
                active = Request(viewport: viewport, task: Task { await capture(viewport) })
                request = active
            }
            let result = await active.task.value
            guard request?.id == active.id else { return nil }
            if result == nil { request = nil }
            hasCachedBackground = result != nil
            return Task.isCancelled ? nil : result
        }

        func discardCachedBackground() {
            if hasCachedBackground { reset() }
        }

        func reset() {
            request?.task.cancel()
            request = nil
            hasCachedBackground = false
        }
    }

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
        guard let rect = RouteMapBounds.covering(lines.lazy.map(\.points)),
              let shot = await background(for: Viewport(bounds: rect, size: size, dark: dark)) else { return nil }
        return render(lines: lines, markers: markers, size: size, lineWidth: lineWidth, on: shot)
    }

    static func background(for viewport: Viewport) async -> MKMapSnapshotter.Snapshot? {
        let options = MKMapSnapshotter.Options()
        options.mapRect = viewport.mapRect
        options.size = viewport.size
        options.scale = 3
        options.traitCollection = UITraitCollection(userInterfaceStyle: viewport.dark ? .dark : .light)
        options.pointOfInterestFilter = .excludingAll
        return await capture(options)
    }

    static func draw(paths: [[GeoPoint]], color: UIColor, size: CGSize, on background: MKMapSnapshotter.Snapshot) async -> UIImage? {
        render(lines: paths.map { Line(points: $0, color: color) }, markers: [], size: size, lineWidth: 3, on: background)
    }

    private static func render(lines: [Line], markers: [Marker], size: CGSize, lineWidth: CGFloat,
                               on shot: MKMapSnapshotter.Snapshot) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let rendered = UIGraphicsImageRenderer(size: size).image { context in
            shot.image.draw(at: .zero)
            let cg = context.cgContext
            cg.setLineWidth(lineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            for line in lines where line.points.count >= 2 {
                guard !Task.isCancelled else { return }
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
                guard !Task.isCancelled else { return }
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
        return Task.isCancelled ? nil : rendered
    }

    static func capture(_ options: MKMapSnapshotter.Options) async -> MKMapSnapshotter.Snapshot? {
        let snapshotter = MKMapSnapshotter(options: options)
        let shot = try? await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await snapshotter.start()
        } onCancel: {
            snapshotter.cancel()
        }
        return Task.isCancelled ? nil : shot
    }
}
