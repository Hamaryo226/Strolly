import MusicKit

extension ApplicationMusicPlayer.Queue.Entries {
    /// 全範囲のスライスを使い、項目の配列をコピーせずに共有する。変更時は Swift が配列を分ける。
    var playbackSnapshot: [Element] { Array(self[indices]) }
}

extension Array where Element == MusicKit.MusicPlayer.Queue.Entry {
    func sharesPlaybackStorage(with other: Self) -> Bool {
        guard count == other.count else { return false }
        return withUnsafeBufferPointer { entries in
            other.withUnsafeBufferPointer { entries.baseAddress == $0.baseAddress }
        }
    }

    func hasSameEntryOrder(as other: Self) -> Bool {
        guard count == other.count else { return false }
        // 同じ配列を共有している間は、一つずつキュー項目 ID を見直す必要がない。
        return sharesPlaybackStorage(with: other) || elementsEqual(other, by: { $0.id == $1.id })
    }
}
