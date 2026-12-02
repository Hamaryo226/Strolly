import Foundation

/// 入力中だけ待つ。確定操作は同じ検索の待機を解除する。
@MainActor
final class MusicSearchDebounce {
    private var pending: (id: UUID, task: Task<Void, Never>)?

    func wait(for duration: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        let timer = Task<Void, Never> { _ = try? await Task.sleep(for: duration) }
        pending = (id, timer)
        defer { if pending?.id == id { pending = nil } }
        await withTaskCancellationHandler {
            await timer.value
        } onCancel: {
            timer.cancel()
        }
        try Task.checkCancellation()
    }

    func submit() { pending?.task.cancel() }
}
