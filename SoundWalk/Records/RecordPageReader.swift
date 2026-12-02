import Foundation

/// 同じ一覧で追加ページと差分の読み込みが重なるとき、取り込んだ結果を次の処理に渡す。
@MainActor
final class RecordPageReader {
    private var pending: Task<Void, Never>?

    func run(_ operation: @escaping @MainActor () async -> Void) async {
        while let pending, !Task.isCancelled { await pending.value }
        guard !Task.isCancelled else { return }
        let task = Task { @MainActor in
            defer { self.pending = nil }
            guard !Task.isCancelled else { return }
            await operation()
        }
        pending = task
        await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }

    static func fetch<Page: Sendable>(_ operation: @escaping @Sendable () throws -> Page) async -> Page? {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try operation()
        }
        return await withTaskCancellationHandler(operation: { try? await worker.value }, onCancel: { worker.cancel() })
    }
}
