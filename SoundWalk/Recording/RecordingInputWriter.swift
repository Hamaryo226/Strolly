import Foundation
import SoundWalkCore
import SwiftData

/// 位置と再生状態を、取得した順に同じストアへ書き込む。
/// キュー上で新しい ModelContext を使い、保存に失敗した入力は次の試行まで残す。
final class RecordingInputWriter: @unchecked Sendable {
    struct Fix: Sendable {
        let point: TimedCoordinate
        let accuracy: Double
        let speed: Double
    }

    enum Input: Sendable {
        case location(UUID, Fix)
        case playback(UUID, PlaybackSnapshot)
    }

    struct WriteResult: Sendable {
        let attemptedRevision: Int
        let committedRevision: Int
        let saves: Int
        let restoredJournal: Bool
        let error: String?
    }

    private struct Pending {
        let input: Input
        let revision: Int
    }

    private let container: ModelContainer
    private let journal: PendingLocationJournal?
    private let queue = DispatchQueue(label: "soundwalk.recording-input", qos: .utility)
    private let trailAssemblyQueue: DispatchQueue
    // キューの外から、この状態と ModelContext には触れない。
    private var buffered: [Pending] = []
    private var hasRestoredJournal = false
    private var queuedRevision = 0
    private var committedRevision = 0
    private var saves = 0
    private static let journalLookupBatchSize = 128

    init(container: ModelContainer, trailAssemblyQueue: DispatchQueue = DispatchQueue(label: "soundwalk.recording-trail", qos: .utility)) {
        self.container = container
        self.trailAssemblyQueue = trailAssemblyQueue
        if let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly {
            journal = PendingLocationJournal(url: configuration.url.appendingPathExtension("pending-locations-v1"))
        } else {
            journal = nil
        }
    }

    func stage(_ input: Input, revision: Int, onFallbackSave: @MainActor @escaping (WriteResult) -> Void) {
        queue.async {
            self.buffered.append(Pending(input: input, revision: revision))
            self.queuedRevision = revision
            guard case .location(let sessionID, let fix) = input else { return }
            self.writeJournal(onFallbackSave: onFallbackSave) { journal in
                try journal.append(.init(sessionID: sessionID, revision: revision, fix: fix))
            }
        }
    }

    func stageLocations(_ fixes: [Fix], sessionID: UUID, firstRevision: Int,
                        onFallbackSave: @MainActor @escaping (WriteResult) -> Void) {
        guard !fixes.isEmpty else { return }
        queue.async {
            for (offset, fix) in fixes.enumerated() {
                self.buffered.append(Pending(input: .location(sessionID, fix), revision: firstRevision + offset))
            }
            self.queuedRevision = firstRevision + fixes.count - 1
            self.writeJournal(onFallbackSave: onFallbackSave) { journal in
                try journal.append(count: fixes.count) { index in
                    .init(sessionID: sessionID, revision: firstRevision + index, fix: fixes[index])
                }
            }
        }
    }

    private func writeJournal(onFallbackSave: @MainActor @escaping (WriteResult) -> Void,
                              _ append: (PendingLocationJournal) throws -> Void) {
        guard let journal else { return }
        do {
            try restoreJournalIfNeeded()
            try append(journal)
        } catch {
            // ファイルに追記できない場合も、通常のストアへ保存を試みる。
            let result = persist()
            Task { @MainActor in onFallbackSave(result) }
        }
    }

    func submit(onResult: @MainActor @escaping (WriteResult) -> Void) {
        queue.async {
            let result = self.persist()
            Task { @MainActor in onResult(result) }
        }
    }

    func flush(retryOnFailure: Bool = false) async -> WriteResult {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = self.persist()
                // 以前の追記ファイルが読めない場合も、保存を待つ側ではもう一度復元を試す。
                if retryOnFailure, result.error != nil || !self.hasRestoredJournal {
                    continuation.resume(returning: self.persist())
                } else {
                    continuation.resume(returning: result)
                }
            }
        }
    }

    /// アプリ終了時は、この時点までの入力を確定させる。
    func flushSynchronously() -> WriteResult {
        queue.sync { persist(requireCleanJournal: true) }
    }

    @MainActor
    func deleteDay(_ day: DateInterval, onFlushed: (WriteResult) -> Void) async throws -> [UUID] {
        let (written, deletion): (WriteResult, Result<[UUID], Error>) = await withCheckedContinuation { continuation in
            queue.async {
                // 未保存の入力を確定させ、後続の入力は削除が終わってから書き込む。
                let written = self.persist(requireCleanJournal: true)
                let deletion = Result {
                    if let error = written.error { throw WriteError.flushFailed(error) }
                    return try self.deleteSavedDay(day)
                }
                continuation.resume(returning: (written, deletion))
            }
        }
        onFlushed(written)
        return try deletion.get()
    }

    private func deleteSavedDay(_ day: DateInterval) throws -> [UUID] {
        let start = day.start, end = day.end
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var plays = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { $0.observedAt >= start && $0.observedAt < end })
        plays.propertiesToFetch = [\.playID]
        let locations = FetchDescriptor<LocationSample>(predicate: #Predicate { $0.timestamp >= start && $0.timestamp < end })
        let snapshots = FetchDescriptor<PlaybackSnapshotRecord>(predicate: #Predicate { $0.observedAt >= start && $0.observedAt < end })
        let records = try context.fetch(plays)
        let playIDs = records.map(\.playID)
        // 型ごとの一括削除はその場で確定する。各行を削除対象にしてから一度だけ保存する。
        for record in records { context.delete(record) }
        for id in try context.fetchIdentifiers(locations) { context.delete(context.model(for: id)) }
        for id in try context.fetchIdentifiers(snapshots) { context.delete(context.model(for: id)) }
        try context.save()
        return playIDs
    }

    /// この呼び出しより先に受け取った位置まで、保存済みと未保存を合わせて順に読む。
    func readTrail(day: DateInterval, limit: Int, gap: TimeInterval,
                   onResult: @MainActor @escaping (RecordingTrail?) -> Void) {
        queue.async {
            // 保存待ちの位置とストアの位置を、入力キューの同じ順番で確定する。
            let saved = try? self.savedTrailPoints(day: day, limit: limit)
            let pending = saved.map { _ in self.pendingTrailPoints(day: day) } ?? []
            self.trailAssemblyQueue.async {
                let trail = saved.map { Self.makeTrail(saved: $0, pending: pending, limit: limit, gap: gap) }
                Task { @MainActor in onResult(trail) }
            }
        }
    }

    private struct TrailPoint: Hashable, Sendable {
        let sessionID: UUID
        let coordinate: TimedCoordinate
    }

    private func savedTrailPoints(day: DateInterval, limit: Int) throws -> [TrailPoint] {
        let from = day.start, until = day.end
        var descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp >= from && $0.timestamp < until },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = limit
        descriptor.propertiesToFetch = [\.sessionID, \.timestamp, \.latitude, \.longitude]
        let context = ModelContext(container)
        return try context.fetch(descriptor).reversed().map {
            TrailPoint(sessionID: $0.sessionID, coordinate: $0.timedCoordinate)
        }
    }

    private func pendingTrailPoints(day: DateInterval) -> [TrailPoint] {
        buffered.compactMap { pending in
            guard case .location(let sessionID, let fix) = pending.input,
                  day.start <= fix.point.timestamp, fix.point.timestamp < day.end else { return nil }
            return TrailPoint(sessionID: sessionID, coordinate: fix.point)
        }
    }

    private static func makeTrail(saved: [TrailPoint], pending: [TrailPoint], limit: Int, gap: TimeInterval) -> RecordingTrail {
        var points = saved
        if !pending.isEmpty {
            var present = Set(points)
            points.append(contentsOf: pending.filter { present.insert($0).inserted })
            points.sort { $0.coordinate.timestamp < $1.coordinate.timestamp }
        }
        var trail = RecordingTrail(limit: limit, gap: gap)
        var lastSession: UUID?
        for point in points.suffix(limit) {
            // 自宅休止などで分けたセッションは、保存から読み直しても線をつながない。
            if lastSession != point.sessionID { trail.endLine() }
            trail.append(point.coordinate)
            lastSession = point.sessionID
        }
        return trail
    }

    private func restoreJournalIfNeeded() throws {
        guard !hasRestoredJournal else { return }
        let entries = try journal?.entries() ?? []
        if !entries.isEmpty {
            let context = ModelContext(container)
            var datesBySession: [UUID: Set<Date>] = [:]
            for entry in entries {
                datesBySession[entry.sessionID, default: []].insert(entry.fix.point.timestamp)
            }
            var revisionsBySession: [UUID: Set<Int>] = [:]
            for (id, dates) in datesBySession where try Self.sessionExists(id, in: context) {
                revisionsBySession[id] = try Self.savedJournalRevisions(for: id, at: Array(dates), in: context)
            }
            var replay: [Pending] = []
            for entry in entries {
                // 消したセッションは復元しない。同じ入力番号が複数ある場合は最初の1件だけを残す。
                guard revisionsBySession[entry.sessionID]?.insert(entry.revision).inserted == true else { continue }
                replay.append(Pending(input: .location(entry.sessionID, entry.fix), revision: entry.revision))
            }
            if replay.isEmpty { try? journal?.clear() }
            buffered.insert(contentsOf: replay, at: 0)
        }
        hasRestoredJournal = true
    }

    private static func savedJournalRevisions(for sessionID: UUID, at dates: [Date], in context: ModelContext) throws -> Set<Int> {
        var revisions = Set<Int>()
        for start in stride(from: 0, to: dates.count, by: journalLookupBatchSize) {
            let batch = Array(dates[start..<min(start + journalLookupBatchSize, dates.count)])
            // セッションの全履歴を入力番号で並べず、追記ファイルにある時刻だけを索引から引く。
            var descriptor = FetchDescriptor<LocationSample>(predicate: #Predicate {
                $0.sessionID == sessionID && batch.contains($0.timestamp) && $0.journalRevision != nil
            })
            descriptor.propertiesToFetch = [\.journalRevision]
            for sample in try context.fetch(descriptor) {
                if let revision = sample.journalRevision { revisions.insert(revision) }
            }
        }
        return revisions
    }

    private func persist(requireCleanJournal: Bool = false) -> WriteResult {
        let restoration = Result { try restoreJournalIfNeeded() }
        let hasInputs = !buffered.isEmpty
        do {
            if hasInputs {
                try saveBufferedInputs()
                buffered.removeAll(keepingCapacity: true)
                committedRevision = queuedRevision
                saves += 1
            }
            if case .failure(let error) = restoration {
                // 読めなかった以前の追記ファイルはそのままにし、今回の記録は続ける。
                if requireCleanJournal || !hasInputs { throw error }
            } else if requireCleanJournal {
                // 削除の前に確定する。保存済みの位置を後から再挿入しないようにする。
                try journal?.clear()
            } else if hasInputs {
                try? journal?.clear()
            }
            return WriteResult(attemptedRevision: queuedRevision, committedRevision: committedRevision,
                               saves: saves, restoredJournal: hasRestoredJournal, error: nil)
        } catch {
            return WriteResult(attemptedRevision: queuedRevision, committedRevision: committedRevision,
                               saves: saves, restoredJournal: hasRestoredJournal, error: error.localizedDescription)
        }
    }

    private static func sessionExists(_ id: UUID, in context: ModelContext) throws -> Bool {
        let descriptor = FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.id == id })
        return try context.fetchCount(descriptor) > 0
    }

    private func saveBufferedInputs() throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var validatedSessions = Set<UUID>()
        for pending in buffered {
            let input = pending.input
            let sessionID: UUID
            switch input {
            case .location(let id, _), .playback(let id, _): sessionID = id
            }
            if validatedSessions.insert(sessionID).inserted {
                guard try Self.sessionExists(sessionID, in: context) else { throw WriteError.missingSession }
            }
            switch input {
            case .location(_, let fix):
                let record = LocationSample(sessionID: sessionID, timestamp: fix.point.timestamp,
                                            latitude: fix.point.coordinate.latitude, longitude: fix.point.coordinate.longitude,
                                            horizontalAccuracy: fix.accuracy, speed: fix.speed)
                if journal != nil { record.journalRevision = pending.revision }
                context.insert(record)
            case .playback(_, let snapshot):
                context.insert(PlaybackSnapshotRecord(snapshot, sessionID: sessionID))
            }
        }
        try context.save()
    }

    private enum WriteError: LocalizedError {
        case missingSession
        case flushFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingSession: "記録セッションを読み込めませんでした"
            case .flushFailed(let description): description
            }
        }
    }
}
