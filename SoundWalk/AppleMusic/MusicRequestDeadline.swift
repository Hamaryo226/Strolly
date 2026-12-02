import Foundation

@MainActor
enum MusicRequestDeadline {
    struct Expired: LocalizedError {
        var errorDescription: String? { "Apple Musicの応答がありませんでした。" }
    }

    static func run<Value: Sendable>(after duration: Duration,
                                     _ work: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let (stream, result) = AsyncThrowingStream<Value, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        // MusicKit がキャンセルに応じるのを待たず、最初の結果で呼び出し元を再開する。
        let request = Task {
            do {
                try Task.checkCancellation()
                let value = try await work()
                try Task.checkCancellation()
                result.yield(value)
                result.finish()
            } catch {
                result.finish(throwing: error)
            }
        }
        let deadline = Task {
            do { try await Task.sleep(for: duration) }
            catch { return }
            result.finish(throwing: Expired())
        }
        defer {
            request.cancel()
            deadline.cancel()
        }
        var iterator = stream.makeAsyncIterator()
        let value = try await iterator.next()
        try Task.checkCancellation()
        guard let value else { throw CancellationError() }
        return value
    }
}
