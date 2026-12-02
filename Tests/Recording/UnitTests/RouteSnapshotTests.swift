import MapKit
import SoundWalkCore
import XCTest

@MainActor
final class RouteSnapshotTests: XCTestCase {
    func testProjectedBoundsMatchPerPointMapKitBounds() throws {
        let paths: [[[GeoPoint]]] = [
            [[.init(latitude: -33.8, longitude: 151.1), .init(latitude: -33.9, longitude: 151.2)], [],
             [.init(latitude: -33.7, longitude: 151.0)]],
            [[.init(latitude: -5, longitude: 179.9), .init(latitude: 5, longitude: -179.8)],
             [.init(latitude: 0, longitude: 178)]],
            [[.init(latitude: 88, longitude: 180), .init(latitude: -89, longitude: -180)]],
            [[.init(latitude: 35, longitude: 139)]],
        ]
        for path in paths {
            for pointSize in [0.0, 1.0] {
                var expected = MKMapRect.null
                for line in path {
                    for coordinate in line {
                        let point = MKMapPoint(coordinate.clCoordinate)
                        expected = expected.union(MKMapRect(x: point.x, y: point.y, width: pointSize, height: pointSize))
                    }
                }
                let actual = try XCTUnwrap(RouteMapBounds.covering(path, pointSize: pointSize))
                XCTAssertEqual(actual.minX, expected.minX, accuracy: 0.000_001)
                XCTAssertEqual(actual.minY, expected.minY, accuracy: 0.000_001)
                XCTAssertEqual(actual.width, expected.width, accuracy: 0.000_001)
                XCTAssertEqual(actual.height, expected.height, accuracy: 0.000_001)
            }
        }
        XCTAssertNil(RouteMapBounds.covering([[GeoPoint]]()))
        XCTAssertNil(RouteMapBounds.covering([[GeoPoint]()], pointSize: 0))
    }

    func testKeepsOneBackgroundForChangesInsideTheSameViewport() async throws {
        let southwest = GeoPoint(latitude: 35, longitude: 139)
        let northeast = GeoPoint(latitude: 36, longitude: 140)
        let interior = GeoPoint(latitude: 35.1, longitude: 139.5)
        let corrected = GeoPoint(latitude: 35.4, longitude: 139.6)
        let outside = GeoPoint(latitude: 36.1, longitude: 140)
        let size = CGSize(width: 360, height: 360)
        let original = try viewport([[southwest, interior, northeast]], size: size)
        let sameBounds = try viewport([[southwest, corrected, northeast]], size: size)
        let newBounds = try viewport([[southwest, corrected, outside]], size: size)
        let newSize = try viewport([[southwest, corrected, outside]], size: CGSize(width: 400, height: 200))
        let light = try viewport([[southwest, corrected, outside]], size: newSize.size, dark: false)
        var captures = 0
        let cache = RouteSnapshot.BackgroundCache<Int> { _ in
            captures += 1
            return captures
        }

        var expected = 0
        for (request, same) in [(original, false), (sameBounds, true), (newBounds, false), (newSize, false), (light, false)] {
            if !same { expected += 1 }
            let value = await cache.background(for: request)
            XCTAssertEqual(value, expected)
        }
        XCTAssertEqual(captures, 4)
        cache.discardCachedBackground()
        let refreshed = await cache.background(for: light)
        XCTAssertEqual(refreshed, 5)
    }

    func testCancellingAnOverlayKeepsTheCaptureForTheSameViewport() async throws {
        let viewport = RouteSnapshot.Viewport(bounds: MKMapRect(x: 0, y: 0, width: 20, height: 20),
                                              size: CGSize(width: 360, height: 360), dark: true)
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Int?, Never>?
        var captures = 0
        let cache = RouteSnapshot.BackgroundCache<Int> { _ in
            captures += 1
            if captures != 1 { return -1 }
            return await withCheckedContinuation { continuation in
                finish = continuation
                signal.yield(())
            }
        }
        let old = Task { await cache.background(for: viewport) }
        for await _ in started { break }
        old.cancel()
        let current = Task { await cache.background(for: viewport) }
        await Task.yield()
        finish?.resume(returning: 42)
        let oldValue = await old.value
        let newValue = await current.value
        XCTAssertNil(oldValue)
        XCTAssertEqual(newValue, 42)
        XCTAssertEqual(captures, 1)
    }

    func testChangingViewportCancelsAndDiscardsTheOldCapture() async {
        let bounds = MKMapRect(x: 0, y: 0, width: 20, height: 20)
        let original = RouteSnapshot.Viewport(bounds: bounds, size: CGSize(width: 360, height: 360), dark: true)
        let wide = RouteSnapshot.Viewport(bounds: bounds, size: CGSize(width: 400, height: 200), dark: true)
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Void, Never>?
        var oldCancelled = false
        let cache = RouteSnapshot.BackgroundCache<Int> { viewport in
            if viewport == wide { return 2 }
            await withCheckedContinuation { continuation in
                finish = continuation
                signal.yield(())
            }
            oldCancelled = Task.isCancelled
            return 1
        }
        let old = Task { await cache.background(for: original) }
        for await _ in started { break }
        let latest = await cache.background(for: wide)
        finish?.resume()
        let obsolete = await old.value
        XCTAssertEqual(latest, 2)
        XCTAssertNil(obsolete)
        XCTAssertTrue(oldCancelled)
    }

    private func viewport(_ paths: [[GeoPoint]], size: CGSize, dark: Bool = true) throws -> RouteSnapshot.Viewport {
        let bounds = try XCTUnwrap(RouteMapBounds.covering(paths))
        return RouteSnapshot.Viewport(bounds: bounds, size: size, dark: dark)
    }
}
