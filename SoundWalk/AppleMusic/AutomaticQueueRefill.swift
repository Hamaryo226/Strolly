/// 通常再生の末尾に候補を足す。選曲中だけ、キューの変更に応じて取り消す。
@MainActor
final class AutomaticQueueRefill {
    struct Tail: Equatable {
        let session: UInt64
        let revision: UInt64
        let entryID: String
    }

    private var checked: Tail?
    private var selecting: Tail?
    private var task: Task<Void, Never>?

    func hasChecked(_ tail: Tail) -> Bool {
        checked?.session == tail.session && checked?.entryID == tail.entryID
    }

    func cancelSelection(unless current: Tail?) {
        guard let selecting, selecting != current else { return }
        reset()
    }

    func reset() {
        task?.cancel()
        task = nil
        checked = nil
        selecting = nil
    }

    @discardableResult
    func start<Song>(at tail: Tail, select: @escaping @MainActor () async -> [Song],
                     append: @escaping @MainActor ([Song]) async -> Bool) -> Task<Void, Never>? {
        guard !hasChecked(tail) else { return nil }
        task?.cancel()
        checked = tail
        selecting = tail
        let task = Task { [weak self] in
            let songs = await select()
            guard let self, !Task.isCancelled else { return }
            // 挿入で発生するキュー通知によって、挿入自体を取り消さない。
            selecting = nil
            let added = if songs.isEmpty { true } else { await append(songs) }
            guard !Task.isCancelled else { return }
            // 他のキュー操作が先に完了して挿入できなかった場合は、次の通知で再選曲できる。
            if !added { checked = nil }
            self.task = nil
        }
        self.task = task
        return task
    }
}
