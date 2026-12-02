import CoreLocation
import XCTest

@MainActor
final class LocationRecorderBatchTests: XCTestCase {
    func testCallbackDeliversOneBatchWithAllAcceptedFixesInOrder() async {
        let recorder = LocationRecorder()
        let manager = CLLocationManager()
        let stream = recorder.start(active: false)
        let start = Date(timeIntervalSinceReferenceDate: 790_000_000)
        var reported: [Date] = []
        var wakes = 0
        recorder.onFix = { reported.append($0.timestamp) }
        recorder.onWake = { wakes += 1 }

        func fix(_ offset: TimeInterval, accuracy: CLLocationAccuracy) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 35.67 + offset / 100_000, longitude: 139.77),
                       altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: start + offset)
        }
        let first = fix(0, accuracy: 5)
        let invalid = fix(1, accuracy: -1)
        let inaccurate = fix(2, accuracy: 120)
        let last = fix(3, accuracy: 6)
        let alone = fix(4, accuracy: 8)
        recorder.locationManager(manager, didUpdateLocations: [first, invalid, inaccurate, last])
        recorder.locationManager(manager, didUpdateLocations: [alone])
        recorder.stop()

        var received: [[Date]] = []
        for await batch in stream { received.append(batch.map(\.timestamp)) }
        XCTAssertEqual(received, [[first.timestamp, last.timestamp], [alone.timestamp]])
        XCTAssertEqual(reported, [first.timestamp, inaccurate.timestamp, last.timestamp, alone.timestamp])
        XCTAssertEqual(wakes, 2)
    }
}
