import Foundation
import Observation
import SwiftData

/// 曲の記録が変わったことの知らせ（記録し終えた・道沿いに補正した・消した）。
///
/// 地図・ホームなどは、記録を `@Query` で読むと、歩いている間の保存（数秒ごと）のたびに数千曲を読み直して重くなる。
/// そこで開いたときに1回読み、この番号が変わったときだけ読み直す（`.task(id: RecordChanges.shared.version)`）
@MainActor
@Observable
final class RecordChanges {
    static let shared = RecordChanges()

    enum SummaryUpdate {
        case mapChanges
        /// 空集合は集計に影響せず、nil は対象を特定できない更新。
        case plays(Set<UUID>?)
    }

    private(set) var version = 0
    /// 処理済みの曲の件数・距離・曲情報を集計する画面に知らせる版。
    private(set) var summaryVersion = 0
    /// 件数だけを表示する画面には、経路補正や再生状態の更新を伝えない。
    private(set) var playCountVersion = 0
    private(set) var playHistoryVersion = 0
    /// 記録を消した回数。消したあとは、読み直すまで前に読んだ記録に触らない（消えた記録に触ると落ちる）
    private(set) var deletions = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var pendingSummaryChange = false
    @ObservationIgnored private var pendingSummaryPlays: Set<UUID>? = []
    /// nil は、ウィジェットに影響する曲を絞れない更新。
    @ObservationIgnored private var pendingWidgetPlays: Set<UUID>? = []
    /// 地図を離れている間に届いた更新も拾う。履歴を外れたときは全件を読み直す。
    @ObservationIgnored private var pendingMapPlays: Set<UUID>? = []
    @ObservationIgnored private var mapHistory: [PlayRevision] = []
    @ObservationIgnored private var summaryHistory: [PlayRevision] = []
    @ObservationIgnored private var playHistory: [PlayRevision] = []
    @ObservationIgnored private var pendingHistoryPlays: Set<UUID>? = []
    @ObservationIgnored private var historyPublish: Task<Void, Never>?

    private struct PlayRevision {
        let version: Int
        let ids: Set<UUID>?
    }

    private static let historyLimit = 32
    nonisolated static let mapPlayLimit = 128

    func playCountChanged() {
        playCountVersion += 1
    }

    func playIDsChanged(after earlierVersion: Int) -> Set<UUID>? {
        Self.changedIDs(after: earlierVersion, through: version, in: mapHistory)
    }

    func summaryPlayIDsChanged(after earlierVersion: Int) -> Set<UUID>? {
        Self.changedIDs(after: earlierVersion, through: summaryVersion, in: summaryHistory)
    }

    func playHistoryIDsChanged(after earlierVersion: Int) -> Set<UUID>? {
        Self.changedIDs(after: earlierVersion, through: playHistoryVersion, in: playHistory)
    }

    /// 再生の開始・終了や判定の保存を、地図や日別集計を更新せず再生履歴に知らせる。
    func savePlaybackChanges(in context: ModelContext) throws {
        let inserted = context.insertedModelsArray.compactMap { ($0 as? TrackPlayRecord)?.playID }
        let updated = context.changedModelsArray.compactMap { ($0 as? TrackPlayRecord)?.playID }
        try context.save()
        if !inserted.isEmpty { playCountChanged() }
        playHistoryChanged(Set(inserted).union(updated))
    }

    func playHistoryChanged(_ ids: Set<UUID>? = nil) {
        if ids?.isEmpty == true { return }
        Self.merge(ids, into: &pendingHistoryPlays)
        guard historyPublish == nil else { return }
        historyPublish = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self else { return }
            self.historyPublish = nil
            let next = self.playHistoryVersion + 1
            Self.append(self.pendingHistoryPlays, version: next, to: &self.playHistory)
            self.pendingHistoryPlays = []
            self.playHistoryVersion = next
        }
    }

    private static func changedIDs(after earlierVersion: Int, through version: Int, in history: [PlayRevision]) -> Set<UUID>? {
        if earlierVersion == version { return [] }
        guard let first = history.first, earlierVersion >= first.version - 1, earlierVersion < version else { return nil }
        var ids: Set<UUID> = []
        for change in history where change.version > earlierVersion {
            guard let changedIDs = change.ids else { return nil }
            ids.formUnion(changedIDs)
            if ids.count > Self.mapPlayLimit { return nil }
        }
        return ids
    }

    private static func merge(_ ids: Set<UUID>?, into pending: inout Set<UUID>?) {
        guard let ids, ids.count <= mapPlayLimit else {
            pending = nil
            return
        }
        pending?.formUnion(ids)
        if let count = pending?.count, count > mapPlayLimit { pending = nil }
    }

    private static func append(_ ids: Set<UUID>?, version: Int, to history: inout [PlayRevision]) {
        history.append(PlayRevision(version: version, ids: ids))
        if history.count > historyLimit { history.removeFirst() }
    }

    /// 記録し終えた・補正したときは、続けて起きる（起動のあとに何十曲も補正する）ので、0.5秒に1回にまとめて知らせる。
    /// 消したときはすぐ知らせる
    func changed(deleted: Bool = false, widgetPlayIDs: Set<UUID>? = nil, mapPlayIDs: Set<UUID>? = nil,
                 summaries: SummaryUpdate = .mapChanges) {
        let summaryIDs: Set<UUID>?
        switch summaries {
        case .mapChanges: summaryIDs = mapPlayIDs
        case .plays(let ids): summaryIDs = ids
        }
        if deleted || summaryIDs?.isEmpty != true {
            pendingSummaryChange = true
            Self.merge(summaryIDs, into: &pendingSummaryPlays)
        }
        if let widgetPlayIDs { pendingWidgetPlays?.formUnion(widgetPlayIDs) }
        else { pendingWidgetPlays = nil }
        Self.merge(mapPlayIDs, into: &pendingMapPlays)
        if deleted {
            pending?.cancel()
            pending = nil
            deletions += 1
            playCountChanged()
            publishMapChanges()
            refreshWidget()
            return
        }
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.publishMapChanges()
            self.refreshWidget()
        }
    }

    private func publishMapChanges() {
        let next = version + 1
        Self.append(pendingMapPlays, version: next, to: &mapHistory)
        pendingMapPlays = []
        version = next
        if pendingSummaryChange {
            let nextSummary = summaryVersion + 1
            Self.append(pendingSummaryPlays, version: nextSummary, to: &summaryHistory)
            pendingSummaryPlays = []
            pendingSummaryChange = false
            summaryVersion = nextSummary
        }
    }

    private func refreshWidget() {
        let ids = pendingWidgetPlays
        pendingWidgetPlays = []
        WidgetBridge.refreshCounts(changing: ids)
    }
}
