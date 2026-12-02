import Foundation
import SoundWalkCore

/// 保存した曲順を共有し、再生中の項目と位置を個別に更新する。
struct PlaybackResumeStorage {
    private static let checkpointKey = "appleMusic.resumeCheckpoint.v1"
    private static let cursorKey = "appleMusic.resumeCursor.v1"
    private static let positionKey = "appleMusic.resumePosition.v1"
    // 短いキューでは、別のデータを読むより従来のチェックポイント一つで十分。
    private static let minimumSharedQueueCount = 16

    private let defaults: UserDefaults
    private var anchorID: UUID?
    private var positionReferenceID: UUID?
    private(set) var checkpoint: PlaybackResumeCheckpoint?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.checkpointKey),
              let anchor = try? JSONDecoder().decode(Anchor.self, from: data) else { return }
        let saved = anchor.checkpoint
        let cursor: Cursor?
        if let id = anchor.id, let data = defaults.data(forKey: Self.cursorKey),
           let candidate = try? JSONDecoder().decode(Cursor.self, from: data),
           candidate.anchorID == id, candidate.id != id, candidate.milliseconds >= 0,
           saved.ids.indices.contains(candidate.index), saved.ids[candidate.index] == candidate.track.id {
            cursor = candidate
        } else {
            cursor = nil
        }

        let referenceID = cursor?.id ?? anchor.id
        let position: Position?
        if let data = defaults.data(forKey: Self.positionKey) {
            position = try? JSONDecoder().decode(Position.self, from: data)
        } else {
            position = nil
        }
        let matchingPosition = position.flatMap {
            $0.referenceID == referenceID && $0.milliseconds >= 0 ? $0.milliseconds : nil
        }
        checkpoint = PlaybackResumeCheckpoint(track: cursor?.track ?? saved.track, ids: saved.ids,
                                              index: cursor?.index ?? saved.index,
                                              positionMs: matchingPosition ?? cursor?.milliseconds ?? saved.positionMs,
                                              libraryTrackIDs: saved.libraryTrackIDs)
        anchorID = checkpoint == nil ? nil : anchor.id
        positionReferenceID = checkpoint == nil ? nil : referenceID
    }

    mutating func save(track: TrackInfo, ids: [String], index: Int, positionMs: Int,
                       libraryTrackIDs: Set<String>, force: Bool) {
        guard positionMs >= 0 else { return }
        let sameOrder = checkpoint.map {
            $0.ids == ids && $0.libraryTrackIDs == libraryTrackIDs
        } ?? false
        let sameItem = sameOrder && checkpoint?.track == track && checkpoint?.index == index
        if sameItem, let checkpoint,
           checkpoint.positionMs == positionMs || (!force && abs(checkpoint.positionMs - positionMs) < 10_000) { return }
        guard let next = PlaybackResumeCheckpoint(track: track, ids: ids, index: index, positionMs: positionMs,
                                                  libraryTrackIDs: libraryTrackIDs) else { return }
        let encoder = JSONEncoder()
        if sameItem, let positionReferenceID {
            let position = Position(referenceID: positionReferenceID, milliseconds: next.positionMs)
            guard let data = try? encoder.encode(position) else { return }
            defaults.set(data, forKey: Self.positionKey)
        } else if sameOrder, let anchorID, ids.count >= Self.minimumSharedQueueCount {
            let cursor = Cursor(id: UUID(), anchorID: anchorID, track: next.track, index: next.index,
                                milliseconds: next.positionMs)
            guard let data = try? encoder.encode(cursor) else { return }
            defaults.set(data, forKey: Self.cursorKey)
            positionReferenceID = cursor.id
        } else {
            let id = UUID()
            let anchor = Anchor(id: id, checkpoint: next)
            guard let data = try? encoder.encode(anchor) else { return }
            defaults.set(data, forKey: Self.checkpointKey)
            anchorID = id
            positionReferenceID = id
        }
        checkpoint = next
    }

    mutating func clear() {
        defaults.removeObject(forKey: Self.checkpointKey)
        defaults.removeObject(forKey: Self.cursorKey)
        defaults.removeObject(forKey: Self.positionKey)
        checkpoint = nil
        anchorID = nil
        positionReferenceID = nil
    }

    // 古い保存データと同じ階層に識別子だけを足す。識別子がなければ保存済みの再生位置をそのまま使う。
    private struct Anchor: Codable {
        let id: UUID?
        let checkpoint: PlaybackResumeCheckpoint

        private enum CodingKeys: String, CodingKey { case id = "anchorID" }

        init(id: UUID, checkpoint: PlaybackResumeCheckpoint) {
            self.id = id
            self.checkpoint = checkpoint
        }

        init(from decoder: Decoder) throws {
            checkpoint = try PlaybackResumeCheckpoint(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try? container.decode(UUID.self, forKey: .id)
        }

        func encode(to encoder: Encoder) throws {
            try checkpoint.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(id, forKey: .id)
        }
    }

    /// 順番を変えずに曲を送ったときは、選んだキュー項目と最初の位置を一緒に確定する。
    private struct Cursor: Codable {
        let id: UUID
        let anchorID: UUID
        let track: TrackInfo
        let index: Int
        let milliseconds: Int
    }

    private struct Position: Codable {
        let referenceID: UUID
        let milliseconds: Int

        // 以前の位置にはキューの識別子が入っている。曲を送った後はその項目の保存時の識別子を使う。
        private enum CodingKeys: String, CodingKey { case referenceID = "anchorID", milliseconds }
    }
}
