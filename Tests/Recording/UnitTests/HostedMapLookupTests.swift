import MapKit
import UIKit
import XCTest

@MainActor
final class HostedMapLookupTests: XCTestCase {
    func testPrefersMapInSamePageEvenWhenAnotherMapIsLarger() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        root.addSubview(MKMapView(frame: root.bounds))

        let page = UIView(frame: CGRect(x: 0, y: 40, width: 400, height: 720))
        root.addSubview(page)
        let map = MKMapView(frame: page.bounds)
        let anchor = UIView(frame: page.bounds)
        page.addSubview(map)
        page.addSubview(anchor)

        XCTAssertIdentical(HostedMapLookup.map(near: anchor), map)
    }

    func testWaitsForPageMapInsteadOfAttachingToThumbnailOrHiddenMap() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        let map = MKMapView(frame: root.bounds)
        map.isHidden = true
        root.addSubview(map)
        root.addSubview(MKMapView(frame: CGRect(x: 20, y: 160, width: 180, height: 190)))
        let anchor = UIView(frame: root.bounds)
        root.addSubview(anchor)

        XCTAssertNil(HostedMapLookup.map(near: anchor))
        map.isHidden = false
        XCTAssertIdentical(HostedMapLookup.map(near: anchor), map)
    }

    func testReplacesGestureAttachmentWhenTheMapLeavesTheWindow() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        let anchor = MapTapCatcher.FinderView(frame: root.bounds)
        var callbacks: [ObjectIdentifier?] = []
        let coordinator = MapTapCatcher.Coordinator(onTap: { _ in }, onMapChange: { map in
            callbacks.append(map.map(ObjectIdentifier.init))
        })
        anchor.coordinator = coordinator
        root.addSubview(anchor)

        let first = MKMapView(frame: root.bounds)
        root.addSubview(first)
        anchor.refreshMap()
        anchor.refreshMap()
        XCTAssertIdentical(coordinator.recognizer?.view, first)
        let firstRecognizer = coordinator.recognizer

        first.removeFromSuperview()
        anchor.refreshMap()
        XCTAssertNil(firstRecognizer?.view)

        let replacement = MKMapView(frame: root.bounds)
        root.addSubview(replacement)
        anchor.refreshMap()
        XCTAssertIdentical(coordinator.recognizer?.view, replacement)
        XCTAssertEqual(callbacks, [ObjectIdentifier(first), nil, ObjectIdentifier(replacement)])
    }

    func testTouchForwarderUsesTheConnectedMapAndClearsAnOldConnection() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 800, height: 400))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        root.addSubview(MKMapView(frame: root.bounds))
        let map = MKMapView(frame: root.bounds.insetBy(dx: 40, dy: 0))
        root.addSubview(map)
        let forwarder = MapTouchForwarder.ForwardingView(frame: root.bounds)
        forwarder.map = { map }
        root.addSubview(forwarder)

        let point = CGPoint(x: 150, y: 80)
        XCTAssertTrue(forwarder.hitTest(point, with: nil)?.isDescendant(of: map) == true)
        map.removeFromSuperview()
        XCTAssertNil(forwarder.hitTest(point, with: nil))
    }
}
