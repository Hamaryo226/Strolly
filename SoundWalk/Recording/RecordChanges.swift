import Observation

/// 曲の記録が変わったことの知らせ（記録し終えた・道沿いに補正した・消した）。
///
/// 地図・ホームなどは、記録を `@Query` で読むと、歩いている間の保存（数秒ごと）のたびに数千曲を読み直して重くなる。
/// そこで開いたときに1回読み、この番号が変わったときだけ読み直す（`.task(id: RecordChanges.shared.version)`）
@MainActor
@Observable
final class RecordChanges {
    static let shared = RecordChanges()

    private(set) var version = 0
    /// 記録を消した回数。消したあとは、読み直すまで前に読んだ記録に触らない（消えた記録に触ると落ちる）
    private(set) var deletions = 0
    @ObservationIgnored private var pending: Task<Void, Never>?

    /// 記録し終えた・補正したときは、続けて起きる（起動のあとに何十曲も補正する）ので、0.5秒に1回にまとめて知らせる。
    /// 消したときはすぐ知らせる
    func changed(deleted: Bool = false) {
        if deleted {
            pending?.cancel()
            pending = nil
            deletions += 1
            version += 1
            return
        }
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.version += 1
        }
    }
}
