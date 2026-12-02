import os
import Photos
import UIKit

/// PhotoKit の結果とタスクのキャンセルが競合しても、一度だけ待機を終了する。
final class WalkPhotoRequest: Sendable {
    typealias ResultHandler = (UIImage?, [AnyHashable: Any]?) -> Void
    private typealias Continuation = CheckedContinuation<UIImage?, Never>

    private enum State: Sendable {
        case idle
        case waiting(Continuation, PHImageRequestID?)
        case finished
        case cancelled
    }

    private let phase = OSAllocatedUnfairLock(initialState: State.idle)

    static func load(starting start: (@escaping ResultHandler) -> PHImageRequestID,
                     cancelling cancel: @escaping @Sendable (PHImageRequestID) -> Void) async -> UIImage? {
        let request = WalkPhotoRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldStart = request.phase.withLock { state in
                    guard case .idle = state else { return false }
                    state = .waiting(continuation, nil)
                    return true
                }
                guard shouldStart else { continuation.resume(returning: nil); return }
                let id = start { image, info in request.receive(image, info: info) }
                if id == PHInvalidImageRequestID {
                    request.finish(nil)
                } else if request.register(id) {
                    cancel(id)
                }
            }
        } onCancel: {
            request.cancel(using: cancel)
        }
    }

    private func receive(_ image: UIImage?, info: [AnyHashable: Any]?) {
        if info?[PHImageCancelledKey] as? Bool == true || info?[PHImageErrorKey] != nil {
            finish(nil)
        } else if info?[PHImageResultIsDegradedKey] as? Bool != true {
            finish(image)
        }
    }

    private func finish(_ image: UIImage?) {
        let continuation = phase.withLock { state -> Continuation? in
            guard case .waiting(let continuation, _) = state else { return nil }
            state = .finished
            return continuation
        }
        continuation?.resume(returning: image)
    }

    /// 画像やキャンセルの通知が、PhotoKit のリクエストIDより先に来ることがある。
    private func register(_ id: PHImageRequestID) -> Bool {
        phase.withLock { state in
            if case .cancelled = state { return true }
            if case .waiting(let continuation, _) = state { state = .waiting(continuation, id) }
            return false
        }
    }

    private func cancel(using nativeCancel: (PHImageRequestID) -> Void) {
        let (continuation, id) = phase.withLock { state -> (Continuation?, PHImageRequestID?) in
            switch state {
            case .idle:
                state = .cancelled
                return (nil, nil)
            case .waiting(let continuation, let id):
                state = .cancelled
                return (continuation, id)
            case .finished, .cancelled:
                return (nil, nil)
            }
        }
        continuation?.resume(returning: nil)
        if let id { nativeCancel(id) }
    }
}
