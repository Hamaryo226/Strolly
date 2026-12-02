import XCTest
@testable import SoundWalkCore

@MainActor
final class RecommendationContinuationTests: XCTestCase {
    typealias C = RecommendationContinuation.Context

    func testWaitsForMatchingTrackAndReadableQueueBeforeStartingOnce() {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        let expected = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        XCTAssertTrue(engine.waitForQueue(ticket: ticket, seedID: "seed", session: 1))
        XCTAssertNil(engine.activateWhenReady(session: 1, currentSongID: nil, context: unexpectedQueueRead()))
        XCTAssertNil(engine.activateWhenReady(session: 1, currentSongID: "old", context: unexpectedQueueRead()))
        XCTAssertNil(engine.activateWhenReady(session: 1, currentSongID: "seed", context: nil))
        XCTAssertTrue(engine.isWaitingForQueue)
        XCTAssertTrue(engine.isPreparing)
        XCTAssertFalse(engine.isActive)

        XCTAssertEqual(engine.activateWhenReady(session: 1, currentSongID: "seed", context: expected), expected)
        XCTAssertTrue(engine.isActive)
        XCTAssertFalse(engine.isWaitingForQueue)
        XCTAssertNil(engine.activateWhenReady(session: 1, currentSongID: "seed", context: unexpectedQueueRead()))
    }

    func testReplacementQueueImmediatelyStopsWaiting() {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        XCTAssertTrue(engine.waitForQueue(ticket: ticket, seedID: "seed", session: 1))
        XCTAssertNil(engine.activateWhenReady(session: 2, currentSongID: "seed", context: unexpectedQueueRead()))
        XCTAssertFalse(engine.isWaitingForQueue)
        XCTAssertFalse(engine.isPreparing)
        XCTAssertFalse(engine.isActive)
    }

    func testOldRequestAndTimeoutCannotReplaceNewerStart() {
        let engine = RecommendationContinuation()
        let old = engine.prepare()
        XCTAssertTrue(engine.waitForQueue(ticket: old, seedID: "old", session: 1))
        let current = engine.prepare()
        XCTAssertTrue(engine.waitForQueue(ticket: current, seedID: "seed", session: 2))
        XCTAssertFalse(engine.waitForQueue(ticket: old, seedID: "old", session: 1))
        engine.cancel(ticket: old)
        let expected = C(session: 2, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        XCTAssertEqual(engine.activateWhenReady(session: 2, currentSongID: "seed", context: expected), expected)
        XCTAssertTrue(engine.isActive)
    }

    private func unexpectedQueueRead() -> C? {
        XCTFail("The queue should only be read for the requested current song")
        return nil
    }

    func testAddsOnlyNewTracksAndRefillsNearEndUsingOriginalSeed() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        XCTAssertTrue(engine.start(ticket: ticket, seedID: "seed", session: 1))
        var current = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        var appended: [[String]] = [], seeds: [String] = []
        engine.consider(current, current: { current }, select: { seed, _ in seeds.append(seed); return ["seed", "a", "a", "b"] }, append: { ids, _ in appended.append(ids); return true })
        await engine.waitForSelection()
        XCTAssertEqual(appended, [["a", "b"]])
        current = C(session: 1, revision: 2, entryID: "entry-b", queuedIDs: ["b"], remaining: 1)
        engine.consider(current, current: { current }, select: { seed, excluded in seeds.append(seed); XCTAssertTrue(excluded.contains("a")); return ["a", "c"] }, append: { ids, _ in appended.append(ids); return true })
        await engine.waitForSelection()
        XCTAssertEqual(appended, [["a", "b"], ["c"]])
        XCTAssertEqual(seeds, ["seed", "seed"])
    }
    func testEnoughTracksDoesNotRequestAndNewPlaybackCancelsRun() async {
        let engine = RecommendationContinuation(); let ticket = engine.prepare()
        XCTAssertTrue(engine.start(ticket: ticket, seedID: "seed", session: 1))
        let context = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 3)
        engine.consider(context, current: { context }, select: { _, _ in XCTFail("Already enough songs"); return [] }, append: { _, _ in XCTFail(); return false })
        await engine.waitForSelection()
        let replacement = C(session: 2, revision: 2, entryID: "album", queuedIDs: ["album-song"], remaining: 0)
        engine.consider(replacement, current: { replacement }, select: { _, _ in XCTFail("New album must keep its order"); return [] }, append: { _, _ in XCTFail(); return false })
        XCTAssertFalse(engine.isActive)
        XCTAssertFalse(engine.start(ticket: ticket, seedID: "late", session: 1))
    }
    func testChangedQueueWhileSelectingDoesNotReceiveStaleSuggestions() async {
        let engine = RecommendationContinuation(); let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        var current = C(session: 1, revision: 1, entryID: "seed-entry", queuedIDs: ["seed"], remaining: 0)
        engine.consider(current, current: { current }, select: { _, _ in
            current = C(session: 1, revision: 2, entryID: "seed-entry", queuedIDs: ["seed", "user-added"], remaining: 1)
            return ["stale"]
        }, append: { _, _ in XCTFail("User-edited queue must be preserved"); return false })
        await engine.waitForSelection()
    }
    func testLateSelectionFromOldRequestCannotAppendToNewRequest() async {
        let engine = RecommendationContinuation(); let first = engine.prepare()
        engine.start(ticket: first, seedID: "old", session: 1)
        let context = C(session: 1, revision: 1, entryID: "old-entry", queuedIDs: ["old"], remaining: 0)
        engine.consider(context, current: { context }, select: { _, _ in
            let next = engine.prepare()
            engine.start(ticket: next, seedID: "new", session: 2)
            return ["wrong"]
        }, append: { _, _ in XCTFail("Old selection appended"); return false })
        await engine.waitForSelection()
        XCTAssertTrue(engine.isActive)
    }

    func testTemporarilyUnreadableQueueCanRefillOnceItReturns() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let original = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        var current: C? = original
        engine.consider(original, current: { current }, select: { _, _ in
            current = nil
            return ["discarded"]
        }, append: { _, _ in XCTFail("An unreadable queue cannot receive songs"); return false })
        await engine.waitForSelection()

        current = original
        var appended: [String] = []
        engine.consider(original, current: { current }, select: { _, _ in ["retry"] }, append: { ids, _ in
            appended = ids
            return true
        })
        await engine.waitForSelection()
        XCTAssertEqual(appended, ["retry"])
    }

    func testEmptySelectionIsNotRepeatedForTheSameQueue() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let context = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        var attempts = 0
        for _ in 0..<4 {
            engine.consider(context, current: { context }, select: { _, _ in
                attempts += 1
                return ["seed"]
            }, append: { _, _ in XCTFail("There are no new songs"); return false })
            await engine.waitForSelection()
        }
        XCTAssertEqual(attempts, 1)
    }

    func testFailedInsertionCanRetryOnTheNextQueueNotification() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let context = C(session: 1, revision: 1, entryID: "entry", queuedIDs: ["seed"], remaining: 0)
        var attempts = 0
        for expected in 1...2 {
            engine.consider(context, current: { context }, select: { _, _ in ["next"] }, append: { _, _ in
                attempts += 1
                return attempts == 2
            })
            await engine.waitForSelection()
            XCTAssertEqual(attempts, expected)
        }
    }

    func testNaturalAdvanceReusesInFlightSelectionAndAppendsAgainstNewPosition() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let original = C(session: 1, revision: 1, entryID: "first", queuedIDs: ["seed", "b", "c"], remaining: 2)
        let advanced = C(session: 1, revision: 1, entryID: "second", queuedIDs: original.queuedIDs, remaining: 1)
        let started = expectation(description: "The request is in flight")
        let response = AsyncStream<Void>.makeStream()
        var current = original
        var appended: C?

        engine.consider(original, current: { current }, select: { _, _ in
            started.fulfill()
            for await _ in response.stream { break }
            XCTAssertFalse(Task.isCancelled)
            return ["next"]
        }, append: { ids, context in
            XCTAssertEqual(ids, ["next"])
            appended = context
            return true
        })
        await fulfillment(of: [started], timeout: 2)

        current = advanced
        engine.consider(advanced, current: { current }, select: { _, _ in
            XCTFail("Advancing within the same queue should reuse the request")
            return []
        }, append: { _, _ in XCTFail(); return false })
        response.continuation.finish()
        await engine.waitForSelection()
        XCTAssertEqual(appended, advanced)
    }

    func testQueueWithEnoughTracksCancelsSelectionBeforeAnotherCheck() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let original = C(session: 1, revision: 1, entryID: "last", queuedIDs: ["seed", "a", "b", "c"], remaining: 0)
        let earlier = C(session: 1, revision: 1, entryID: "first", queuedIDs: original.queuedIDs, remaining: 3)
        let started = expectation(description: "Selection started")
        let cancelled = expectation(description: "Selection stopped as soon as the queue changed")
        let response = AsyncStream<Void>.makeStream()

        engine.consider(original, current: { earlier }, select: { _, _ in
            started.fulfill()
            for await _ in response.stream { break }
            if Task.isCancelled { cancelled.fulfill() }
            return ["stale"]
        }, append: { _, _ in XCTFail(); return false })
        await fulfillment(of: [started], timeout: 2)
        engine.queueDidChange(session: 1, context: earlier)
        await fulfillment(of: [cancelled], timeout: 2)
        response.continuation.finish()
        XCTAssertTrue(engine.isActive)

        var appended: [String] = []
        engine.consider(original, current: { original }, select: { _, _ in ["new"] }, append: { ids, _ in
            appended = ids
            return true
        })
        await engine.waitForSelection()
        XCTAssertEqual(appended, ["new"])
    }

    func testQueueNotificationDuringAppendWaitsForSeenTracksToBeUpdated() async {
        let engine = RecommendationContinuation()
        let ticket = engine.prepare()
        engine.start(ticket: ticket, seedID: "seed", session: 1)
        let original = C(session: 1, revision: 1, entryID: "last", queuedIDs: ["seed"], remaining: 0)
        let updated = C(session: 1, revision: 2, entryID: "last", queuedIDs: ["seed", "manual"], remaining: 1)
        let adding = expectation(description: "Append has started")
        let nextAppend = expectation(description: "Refill checked the new queue")
        let result = AsyncStream<Void>.makeStream()
        var current = original
        var selections = 0

        func select(_: String, excluding: Set<String>) async -> [String] {
            selections += 1
            if selections == 1 { return ["added"] }
            XCTAssertTrue(excluding.contains("added"))
            XCTAssertTrue(excluding.contains("manual"))
            return ["added", "another"]
        }

        func append(_ ids: [String], to context: C) async -> Bool {
            if context == original {
                adding.fulfill()
                for await _ in result.stream { break }
                XCTAssertFalse(Task.isCancelled)
            } else {
                XCTAssertEqual(ids, ["another"])
                nextAppend.fulfill()
            }
            return true
        }

        engine.consider(original, current: { current }, select: select, append: append)
        await fulfillment(of: [adding], timeout: 2)
        current = updated
        engine.consider(updated, current: { current }, select: select, append: append)
        XCTAssertEqual(selections, 1)
        result.continuation.finish()
        await fulfillment(of: [nextAppend], timeout: 2)
        await engine.waitForSelection()
        XCTAssertEqual(selections, 2)
    }
}
