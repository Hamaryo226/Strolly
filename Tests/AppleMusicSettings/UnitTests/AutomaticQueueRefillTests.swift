import XCTest

@MainActor
final class AutomaticQueueRefillTests: XCTestCase {
    private let tail = AutomaticQueueRefill.Tail(session: 1, revision: 2, entryID: "last")

    func testLeavingTheTailCancelsSelectionAndAllowsTheSameTailAgain() async {
        let refill = AutomaticQueueRefill()
        let started = expectation(description: "Selection has started")
        let oldCandidates = AsyncStream<String>.makeStream()
        var appended: [String] = []
        let old = refill.start(at: tail, select: {
            started.fulfill()
            for await _ in oldCandidates.stream { break }
            return ["stale"]
        }, append: {
            appended += $0
            return true
        })

        await fulfillment(of: [started], timeout: 2)
        refill.cancelSelection(unless: tail)
        XCTAssertEqual(old?.isCancelled, false)
        refill.cancelSelection(unless: nil)
        XCTAssertEqual(old?.isCancelled, true)
        oldCandidates.continuation.finish()

        let retry = refill.start(at: tail, select: { ["fresh"] }, append: {
            appended += $0
            return true
        })
        await old?.value
        await retry?.value
        XCTAssertEqual(appended, ["fresh"])
    }

    func testEditingQueueOrderCancelsSelectionEvenIfTailEntryIsUnchanged() async {
        let refill = AutomaticQueueRefill()
        let started = expectation(description: "Selection has started")
        let oldCandidates = AsyncStream<String>.makeStream()
        let old = refill.start(at: tail, select: {
            started.fulfill()
            for await _ in oldCandidates.stream { break }
            return ["stale"]
        }, append: { _ in
            XCTFail("The old queue must not receive recommendations")
            return false
        })

        await fulfillment(of: [started], timeout: 2)
        let edited = AutomaticQueueRefill.Tail(session: tail.session, revision: tail.revision + 1, entryID: tail.entryID)
        refill.cancelSelection(unless: edited)
        XCTAssertEqual(old?.isCancelled, true)
        XCTAssertFalse(refill.hasChecked(edited))
        oldCandidates.continuation.finish()
        await old?.value
    }

    func testQueueNotificationFromAppendDoesNotCancelItOrRepeatSelection() async {
        let refill = AutomaticQueueRefill()
        let task = refill.start(at: tail, select: { ["track"] }, append: { _ in
            refill.cancelSelection(unless: nil)
            XCTAssertFalse(Task.isCancelled)
            return true
        })

        await task?.value
        XCTAssertTrue(refill.hasChecked(tail))
        XCTAssertNil(refill.start(at: tail, select: { ["duplicate"] }, append: { _ in
            XCTFail("The same tail must not be checked again")
            return false
        }))
    }

    func testRejectedAppendLeavesTailEligibleForAnotherCheck() async {
        let refill = AutomaticQueueRefill()
        let rejected = refill.start(at: tail, select: { ["track"] }, append: { _ in false })
        await rejected?.value

        XCTAssertFalse(refill.hasChecked(tail))
        let added = refill.start(at: tail, select: { ["track"] }, append: { _ in true })
        XCTAssertNotNil(added)
        await added?.value
        XCTAssertTrue(refill.hasChecked(tail))
    }
}
