import AVFAudio
import UIKit
import XCTest

@MainActor
final class AudioOutputChangesTests: XCTestCase {
    func testRefreshesForRouteChangeAndRestartsWithCurrentOutput() async {
        let center = NotificationCenter()
        let started = expectation(description: "Initial output")
        let changed = expectation(description: "Route after notification")
        var output: String? = "Speaker"
        var observed: [String?] = []
        let task = Task {
            await AudioOutputChanges.observe(in: center) {
                observed.append(output)
                if observed.count == 1 { started.fulfill() }
                if observed.count == 2 { changed.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        center.post(name: Notification.Name("UnrelatedNotification"), object: nil)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(observed, ["Speaker"])

        output = nil
        center.post(name: AVAudioSession.routeChangeNotification, object: nil)
        await fulfillment(of: [changed], timeout: 2)
        XCTAssertEqual(observed, ["Speaker", nil])
        task.cancel()
        await task.value

        output = "Headphones"
        center.post(name: AVAudioSession.routeChangeNotification, object: nil)
        let reopened = expectation(description: "Output on reappearance")
        let next = Task {
            await AudioOutputChanges.observe(in: center) {
                observed.append(output)
                if observed.count == 3 { reopened.fulfill() }
            }
        }
        await fulfillment(of: [reopened], timeout: 2)
        next.cancel()
        await next.value
        XCTAssertEqual(observed, ["Speaker", nil, "Headphones"])
    }

    func testCoalescesMediaResetBurstAndRefreshesAfterActivation() async {
        let center = NotificationCenter()
        let started = expectation(description: "Initial output")
        let reset = expectation(description: "Output after media reset")
        let reactivated = expectation(description: "Output after activation")
        var reads = 0
        let task = Task {
            await AudioOutputChanges.observe(in: center) {
                reads += 1
                if reads == 1 { started.fulfill() }
                if reads == 2 { reset.fulfill() }
                if reads == 3 { reactivated.fulfill() }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.post(name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        await fulfillment(of: [reset], timeout: 2)
        XCTAssertEqual(reads, 2)

        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await fulfillment(of: [reactivated], timeout: 2)
        task.cancel()
        await task.value
        XCTAssertEqual(reads, 3)
    }
}
