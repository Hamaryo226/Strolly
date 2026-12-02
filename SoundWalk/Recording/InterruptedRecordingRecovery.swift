import Foundation
import SwiftData

/// 前回の記録を閉じ、再処理する曲を集める。読み書きには記録用とは別のコンテキストを使う。
struct InterruptedRecordingRecovery: Sendable {
    var pendingPlayIDs: [UUID] = []
    var didChangeRecords = false
    var saveError: String?

    static func recover(in container: ModelContainer, retrySince: Date?, noCoverage: String) throws -> Self {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var result = Self()
        try Task.checkCancellation()
        let ids = try unfinishedPlayIDs(in: context, retrySince: retrySince, noCoverage: noCoverage)
        try Task.checkCancellation()
        do {
            try closeSessions(in: context)
        } catch {
            if error is CancellationError { throw error }
            context.rollback()
            result.saveError = error.localizedDescription
        }
        for start in stride(from: 0, to: ids.count, by: 128) {
            try Task.checkCancellation()
            let batch = Array(ids[start..<min(start + 128, ids.count)])
            autoreleasepool {
                let descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { batch.contains($0.persistentModelID) })
                do {
                    var reopened: [UUID] = []
                    for play in try context.fetch(descriptor) {
                        switch play.status {
                        case .playing:
                            play.status = .discarded
                            play.discardReason = .recordingStopped
                        case .pending:
                            result.pendingPlayIDs.append(play.playID)
                        case .failed:
                            guard let retrySince, play.failureReason == noCoverage,
                                  !play.isEstimated, play.observedAt >= retrySince else { continue }
                            play.status = .pending
                            reopened.append(play.playID)
                        default: break
                        }
                    }
                    if context.hasChanges {
                        try context.save()
                        result.didChangeRecords = true
                        result.pendingPlayIDs += reopened
                    }
                } catch {
                    context.rollback()
                    if result.saveError == nil { result.saveError = error.localizedDescription }
                }
            }
        }
        return result
    }

    private static func unfinishedPlayIDs(in context: ModelContext, retrySince: Date?, noCoverage: String) throws -> [PersistentIdentifier] {
        let playing = TrackPlayStatus.playing.rawValue
        let pending = TrackPlayStatus.pending.rawValue
        let failed = TrackPlayStatus.failed.rawValue
        let retriesMissingCoverage = retrySince != nil
        let earliestRetry = retrySince ?? .distantFuture
        // 「位置情報がありません」で失敗した曲は、最近7日間の未再試行分だけ。
        var plays = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == playing || $0.statusRaw == pending
                || (retriesMissingCoverage && $0.statusRaw == failed && $0.failureReason == noCoverage && !$0.isEstimated
                    && $0.observedAt >= earliestRetry)
        })
        plays.includePendingChanges = false
        return try context.fetchIdentifiers(plays)
    }

    private static func closeSessions(in context: ModelContext) throws {
        let sessions = FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.endedAt == nil })
        for session in try context.fetch(sessions) {
            try Task.checkCancellation()
            let id = session.id
            var last = FetchDescriptor<LocationSample>(predicate: #Predicate { $0.sessionID == id },
                                                       sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            last.fetchLimit = 1
            last.propertiesToFetch = [\.timestamp]
            session.endedAt = try context.fetch(last).first?.timestamp ?? session.startedAt
        }
        if context.hasChanges { try context.save() }
    }
}
