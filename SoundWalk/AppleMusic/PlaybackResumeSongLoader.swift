import Foundation
import SoundWalkCore

/// 保存したキューを復元する曲の取得。取得順と再生順は独立している。
@MainActor
enum PlaybackResumeSongLoader {
    struct Batch: Equatable, Sendable {
        let ids: [String]
        let isLibrary: Bool
    }

    enum LoadError: Error {
        case missingCurrentTrack
    }

    private static let batchSize = 50
    private static let maximumConcurrentRequests = 3

    static func load<Song: Sendable>(
        checkpoint: PlaybackResumeCheckpoint,
        isCatalogID: (String) -> Bool,
        isCurrent: () -> Bool,
        fetch: @escaping @Sendable (Batch) async throws -> [String: Song]
    ) async throws -> [String: Song] {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let batches = makeBatches(for: checkpoint, isCatalogID: isCatalogID)
        return try await withThrowingTaskGroup(of: (index: Int, songs: [String: Song]).self) { group in
            let initialCount = min(maximumConcurrentRequests, batches.count)
            for index in 0..<initialCount {
                let batch = batches[index]
                group.addTask { (index, try await fetch(batch)) }
            }
            var inFlight = initialCount
            var next = initialCount
            var currentFound = false
            var found: [String: Song] = [:]
            while let result = try await group.next() {
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
                inFlight -= 1
                if result.index == 0 {
                    guard result.songs[checkpoint.track.id] != nil else { throw LoadError.missingCurrentTrack }
                    currentFound = true
                }
                for id in batches[result.index].ids {
                    if let song = result.songs[id] { found[id] = song }
                }
                // 再開する曲が見つからなければ、残りの取得は増やさない。
                guard currentFound else { continue }
                while inFlight < maximumConcurrentRequests && next < batches.count {
                    let index = next
                    let batch = batches[index]
                    group.addTask { (index, try await fetch(batch)) }
                    inFlight += 1
                    next += 1
                }
            }
            return found
        }
    }

    private static func makeBatches(for checkpoint: PlaybackResumeCheckpoint, isCatalogID: (String) -> Bool) -> [Batch] {
        let libraryTrackIDs = checkpoint.libraryTrackIDs
        func isLibrary(_ id: String) -> Bool { libraryTrackIDs.contains(id) || !isCatalogID(id) }

        let currentID = checkpoint.track.id
        let currentIsLibrary = isLibrary(currentID)
        var preferred = [currentID]
        var other: [String] = []
        var seen: Set<String> = [currentID]
        for id in checkpoint.ids where seen.insert(id).inserted {
            if isLibrary(id) == currentIsLibrary { preferred.append(id) }
            else { other.append(id) }
        }

        // カタログとライブラリの両方があるときは、早い段階から両方の取得を進める。
        var batches: [Batch] = []
        for start in stride(from: 0, to: max(preferred.count, other.count), by: batchSize) {
            if start < preferred.count {
                batches.append(Batch(ids: Array(preferred[start..<min(start + batchSize, preferred.count)]),
                                     isLibrary: currentIsLibrary))
            }
            if start < other.count {
                batches.append(Batch(ids: Array(other[start..<min(start + batchSize, other.count)]),
                                     isLibrary: !currentIsLibrary))
            }
        }
        return batches
    }
}
