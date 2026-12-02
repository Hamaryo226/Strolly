/// 読み込みの完了順ではなく、操作を受け付けた順に再生の権限を渡す。
@MainActor
final class PlaybackRequests {
    struct Request: Equatable, Sendable {
        fileprivate let generation: UInt64
    }

    private var generation: UInt64 = 0
    private var cancelWork: (() -> Void)?

    func begin() -> Request {
        generation &+= 1
        cancelWork?()
        cancelWork = nil
        return Request(generation: generation)
    }

    func isCurrent(_ request: Request) -> Bool {
        request.generation == generation && !Task.isCancelled
    }

    func check(_ request: Request) throws {
        guard isCurrent(request) else { throw CancellationError() }
    }

    func run<Value: Sendable>(_ work: @escaping @MainActor (Request) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let request = begin()
        let task = Task {
            try check(request)
            return try await work(request)
        }
        cancelWork = { task.cancel() }
        defer {
            if request.generation == generation { cancelWork = nil }
        }
        // 次の依頼を待たせず、呼び出し元からの取り消しも取得処理へ伝える。
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        try check(request)
        return try result.get()
    }
}
