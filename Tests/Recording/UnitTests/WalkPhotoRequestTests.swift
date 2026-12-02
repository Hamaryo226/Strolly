import os
import Photos
import UIKit
import XCTest

final class WalkPhotoRequestTests: XCTestCase {
    func testSynchronousResultsCompleteOnceAndIgnoreTemporaryImages() async {
        let preview = UIImage()
        let original = UIImage()
        let result = await WalkPhotoRequest.load { finish in
            finish(preview, [PHImageResultIsDegradedKey: true])
            finish(original, nil)
            finish(nil, [PHImageCancelledKey: true])
            return 12
        } cancelling: { _ in
            XCTFail("A completed request was cancelled")
        }
        XCTAssertTrue(result === original)
    }

    func testCancellationBeforeNativeIDCancelsOnceWhenIDArrives() async {
        let started = expectation(description: "Native request started")
        let returnID = DispatchSemaphore(value: 0)
        let cancelled = OSAllocatedUnfairLock(initialState: [PHImageRequestID]())
        let task = Task.detached {
            await WalkPhotoRequest.load { finish in
                started.fulfill()
                returnID.wait()
                finish(UIImage(), nil)
                return 24
            } cancelling: { id in
                cancelled.withLock { $0.append(id) }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        returnID.signal()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(cancelled.withLock { $0 }, [24])
    }

    func testCancelledTaskDoesNotStartNativeRequest() async {
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return await WalkPhotoRequest.load { _ in
                XCTFail("A cancelled task started a PhotoKit request")
                return PHInvalidImageRequestID
            } cancelling: { _ in
                XCTFail("The task started without a native ID")
            }
        }
        let result = await task.value
        XCTAssertNil(result)
    }

    func testInvalidIDAndTerminalErrorsEndTheRequest() async {
        let invalid = await WalkPhotoRequest.load { _ in PHInvalidImageRequestID } cancelling: { _ in }
        XCTAssertNil(invalid)
        let error = await WalkPhotoRequest.load { finish in
            finish(nil, [PHImageResultIsDegradedKey: true, PHImageErrorKey: NSError(domain: "Fixture", code: 1)])
            return 36
        } cancelling: { _ in }
        XCTAssertNil(error)
    }
}
