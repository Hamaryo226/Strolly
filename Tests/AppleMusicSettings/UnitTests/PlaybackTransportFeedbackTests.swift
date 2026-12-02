import Observation
import XCTest

@MainActor
final class PlaybackTransportFeedbackTests: XCTestCase {
    func testOlderFailuresAndIntermediateStatesPreserveLatestSelection() {
        let feedback = PlaybackTransportFeedback(observed: true)
        let pause = feedback.begin(playing: false)
        let play = feedback.begin(playing: true)

        feedback.observe(playing: true)
        feedback.complete(pause, succeeded: false)
        feedback.observe(playing: false)
        XCTAssertEqual(feedback.optimistic, true)
        XCTAssertEqual(feedback.observed, false)

        feedback.complete(play, succeeded: true)
        XCTAssertEqual(feedback.optimistic, true)
        feedback.observe(playing: true)
        XCTAssertNil(feedback.optimistic)
        XCTAssertEqual(feedback.observed, true)
    }

    func testAlreadyConfirmedPlaybackCanSettleWhenCommandCompletes() {
        let feedback = PlaybackTransportFeedback(observed: false)
        let play = feedback.begin(playing: true)
        feedback.observe(playing: true)
        XCTAssertEqual(feedback.optimistic, true)
        feedback.complete(play, succeeded: true)
        XCTAssertNil(feedback.optimistic)
        XCTAssertEqual(feedback.observed, true)
    }

    func testLatestFailureRestoresObservedState() {
        let feedback = PlaybackTransportFeedback(observed: false)
        let play = feedback.begin(playing: true)
        feedback.complete(play, succeeded: false)
        XCTAssertNil(feedback.optimistic)
        XCTAssertEqual(feedback.observed, false)
    }

    func testMissingConfirmationExpiresOnceWithoutChangingObservedState() async {
        let feedback = PlaybackTransportFeedback(observed: true, waitForConfirmation: .milliseconds(30))
        let request = feedback.begin(playing: false)
        feedback.complete(request, succeeded: true)
        let expired = expectation(description: "Unconfirmed display expires")
        withObservationTracking { _ = feedback.optimistic } onChange: { expired.fulfill() }

        await fulfillment(of: [expired], timeout: 2)
        XCTAssertNil(feedback.optimistic)
        XCTAssertEqual(feedback.observed, true)
    }
}
