import Foundation

/// MusicKit のキューが消えた後に、ユーザーの再生操作で曲順と再生位置を復元するための記録。
public struct PlaybackResumeCheckpoint: Codable, Equatable, Sendable {
    public let track: TrackInfo
    public let ids: [String]
    public let index: Int
    public let positionMs: Int
    private let libraryIDs: Set<String>?
    public var libraryTrackIDs: Set<String> { libraryIDs ?? [] }

    public init?(track: TrackInfo, ids: [String], index: Int, positionMs: Int, libraryTrackIDs: Set<String> = []) {
        guard !track.id.isEmpty, ids.indices.contains(index), ids[index] == track.id else { return nil }
        self.track = track
        self.ids = ids
        self.index = index
        self.positionMs = max(0, positionMs)
        libraryIDs = libraryTrackIDs.isEmpty ? nil : libraryTrackIDs
    }

    /// 曲IDが重複していても、保存した位置にあった方の項目を再生する。
    public func restoredOrder(available: Set<String>) -> (ids: [String], index: Int)? {
        guard ids.indices.contains(index), ids[index] == track.id, available.contains(track.id) else { return nil }
        return (ids.filter { available.contains($0) }, ids[..<index].count { available.contains($0) })
    }
}
