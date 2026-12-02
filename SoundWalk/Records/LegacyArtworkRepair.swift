import Foundation
import SwiftData

/// 古いジャケットの修復候補だけを残す。通信や保存が途中で終わっても、次回は未完了の候補から再開する。
enum LegacyArtworkRepair {
    struct Work: Sendable {
        fileprivate let generation: UInt64
        let tracks: [String: [UUID]]
    }

    private static let progress = Progress()
    private static let batchSize = 128

    static func needsRepair(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme != "https" && url.scheme != "http" && !url.isFileURL
    }

    static func load(in container: ModelContainer) throws -> Work {
        let url = progressURL(in: container)
        let (generation, saved) = progress.read(from: url)
        if let saved { return Work(generation: generation, tracks: saved) }

        try Task.checkCancellation()
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.artworkURL != nil })
        descriptor.propertiesToFetch = [\.trackID, \.playID, \.artworkURL]
        let context = ModelContext(container)
        var tracks: [String: [UUID]] = [:]
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: batchSize) { record in
            if needsRepair(record.artworkURL) {
                let trackID = record.trackID
                if MusicLinks.isCatalogID(trackID) { tracks[trackID, default: []].append(record.playID) }
            }
        }
        try Task.checkCancellation()
        let work = Work(generation: generation, tracks: tracks)
        progress.save(tracks, for: work, to: url)
        return work
    }

    static func saveRemaining(_ tracks: [String: [UUID]], for work: Work, in container: ModelContainer) {
        guard tracks.count < work.tracks.count else { return }
        progress.save(tracks, for: work, to: progressURL(in: container))
    }

    static func saveRestore(_ context: ModelContext, adding candidates: [String: [UUID]]) throws {
        guard !candidates.isEmpty, let url = progressURL(in: context.container) else {
            try context.save()
            return
        }
        try progress.saveRestore(context, adding: candidates, to: url)
    }

    static func playsNeedingRepair(trackID: String, playIDs: [UUID], in container: ModelContainer) throws -> [UUID] {
        var remaining: [UUID] = []
        try forEachBatch(trackID: trackID, playIDs: playIDs, in: container) { _, plays in
            remaining.append(contentsOf: plays.lazy.map(\.playID))
        }
        return remaining
    }

    static func replaceArtwork(_ url: URL, trackID: String, playIDs: [UUID],
                               in container: ModelContainer) -> (changed: Bool, finished: Bool) {
        var changed = false
        do {
            try forEachBatch(trackID: trackID, playIDs: playIDs, in: container) { context, plays in
                guard !plays.isEmpty else { return }
                for record in plays { record.artworkURL = url }
                try Task.checkCancellation()
                try context.save()
                changed = true
            }
            return (changed, true)
        } catch {
            return (changed, false)
        }
    }

    private static func forEachBatch(trackID: String, playIDs: [UUID], in container: ModelContainer,
                                     _ work: (ModelContext, [TrackPlayRecord]) throws -> Void) throws {
        for start in stride(from: 0, to: playIDs.count, by: batchSize) {
            try Task.checkCancellation()
            try autoreleasepool {
                let batch = Array(playIDs[start..<min(start + batchSize, playIDs.count)])
                let context = ModelContext(container)
                context.autosaveEnabled = false
                let descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                    $0.trackID == trackID && batch.contains($0.playID)
                })
                let records = try context.fetch(descriptor).filter { needsRepair($0.artworkURL) }
                try work(context, records)
            }
        }
    }

    private static func progressURL(in container: ModelContainer) -> URL? {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else { return nil }
        return configuration.url.appendingPathExtension("legacy-artwork-v1.json")
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0

        func read(from url: URL?) -> (UInt64, [String: [UUID]]?) {
            lock.withLock { (generation, url.flatMap(readTracks)) }
        }

        private func readTracks(from url: URL) -> [String: [UUID]]? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode([String: [UUID]].self, from: data)
        }

        func save(_ tracks: [String: [UUID]], for work: Work, to url: URL?) {
            guard let url, let data = try? JSONEncoder().encode(tracks) else { return }
            lock.withLock {
                guard generation == work.generation else { return }
                try? data.write(to: url, options: .atomic)
            }
        }

        func saveRestore(_ context: ModelContext, adding candidates: [String: [UUID]], to url: URL) throws {
            try lock.withLock {
                // 保存と候補の書き出しの間に終了した場合は、次回の調査で候補を拾い直す。
                let saved = readTracks(from: url)
                do { try FileManager.default.removeItem(at: url) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {}
                generation &+= 1
                try context.save()

                guard var pending = saved else { return }
                for (trackID, ids) in candidates {
                    var known = Set(pending[trackID, default: []])
                    pending[trackID, default: []].append(contentsOf: ids.filter { known.insert($0).inserted })
                }
                if let data = try? JSONEncoder().encode(pending) { try? data.write(to: url, options: .atomic) }
            }
        }
    }
}
