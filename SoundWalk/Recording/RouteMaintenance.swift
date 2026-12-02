import Foundation
import SoundWalkCore
import SwiftData

/// 設定変更と過去の補正方式の移行で、保存済みルートに必要な更新。
struct RouteMaintenance: OptionSet, Sendable {
    let rawValue: Int

    static let restoreGPS = Self(rawValue: 1 << 0)
    static let removeRailMatches = Self(rawValue: 1 << 1)
    static let recheckRails = Self(rawValue: 1 << 2)
    static let rematchWithStoredMotion = Self(rawValue: 1 << 3)
    static let rematchWithRecentMotion = Self(rawValue: 1 << 4)
    static let rematchRecentRoutes = Self(rawValue: 1 << 5)
    static let rematchSparseRoutes = Self(rawValue: 1 << 6)
    static let pendingKey = "pendingRouteMaintenance"

    struct Changes: Sendable {
        /// nil は件数の上限を超え、該当する画面で全体の更新が必要なことを表す。
        private(set) var mapPlayIDs: Set<UUID>? = []
        private(set) var distancePlayIDs: Set<UUID>? = []

        mutating func record(_ id: UUID, distanceChanged: Bool = false) {
            Self.insert(id, into: &mapPlayIDs)
            if distanceChanged { Self.insert(id, into: &distancePlayIDs) }
        }

        private static func insert(_ id: UUID, into ids: inout Set<UUID>?) {
            ids?.insert(id)
            if let count = ids?.count, count > RecordChanges.mapPlayLimit { ids = nil }
        }

        @MainActor func publish(to records: RecordChanges) {
            guard mapPlayIDs?.isEmpty != true else { return }
            records.changed(widgetPlayIDs: distancePlayIDs, mapPlayIDs: mapPlayIDs,
                            summaries: .plays(distancePlayIDs))
            records.playHistoryChanged(distancePlayIDs)
        }
    }

    /// 対象の ID だけを集め、小さなトランザクションで保存する。途中で落ちても再実行できる。
    func apply(in container: ModelContainer) throws -> Changes {
        guard !isEmpty else { return Changes() }
        let now = Date()
        let motionSince = now.addingTimeInterval(-MotionHistory.retention + 3600)
        let recentSince = now.addingTimeInterval(-14 * 24 * 3600)
        let distantPast = Date.distantPast
        let processed = TrackPlayStatus.processed.rawValue
        let restoresGPS = contains(.restoreGPS)
        let removesRails = contains(.removeRailMatches)
        let rechecksRails = contains(.recheckRails)
        let rematchesStoredMotion = contains(.rematchWithStoredMotion)
        let rematchesRecentMotion = contains(.rematchWithRecentMotion)
        let rematchesRecentRoutes = contains(.rematchRecentRoutes)
        let rematchesSparseRoutes = contains(.rematchSparseRoutes)
        var scan = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == processed && (
                (restoresGPS && $0.rawRouteData != nil) || (removesRails && $0.railStretchCount > 0)
                || (rechecksRails && $0.railChecked)
                || ($0.roadMatchRaw != nil && (
                    rematchesSparseRoutes || (rematchesStoredMotion && $0.motionData != nil)
                    || (rematchesRecentMotion && ($0.endedAt ?? distantPast) > motionSince)
                    || (rematchesRecentRoutes && $0.observedAt >= recentSince)
                ))
            )
        }, sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        scan.includePendingChanges = false
        // 複数の条件に該当しても、ルートや再生区間を読まず識別子だけを一度ずつ集める。
        let ids = try ModelContext(container).fetchIdentifiers(scan)

        var changes = Changes()
        let batchSize = 128
        let sparseSpacing = RoadMatchConfig().sparseSpacing
        for start in stride(from: 0, to: ids.count, by: batchSize) {
            try autoreleasepool {
                let batch = Array(ids[start..<min(start + batchSize, ids.count)])
                let context = ModelContext(container)
                let plays = try context.fetch(FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
                    $0.statusRaw == processed && batch.contains($0.persistentModelID)
                }))
                for play in plays {
                    if restoresGPS, let data = play.rawRouteData, let route = play.rawRoute {
                        let previousDistance = play.distanceMeters
                        play.roadMatchedAt = now
                        play.storeRoute(data, decoded: route)
                        play.rawRouteData = nil
                        play.roadMatch = nil
                        play.railStretchCount = 0
                        play.railChecked = false
                        changes.record(play.playID, distanceChanged: previousDistance != play.distanceMeters)
                        continue
                    }
                    if rechecksRails && play.railChecked { play.railChecked = false }
                    if removesRails && play.railStretchCount > 0 {
                        play.roadMatch = nil
                        play.railStretchCount = 0
                        changes.record(play.playID)
                    }
                    guard play.roadMatchRaw != nil else { continue }
                    if rematchesSparseRoutes, let route = play.rawRoute ?? play.route,
                       route.segments.contains(where: { segment in
                           zip(segment.points, segment.points.dropFirst()).contains {
                               $0.coordinate.distance(to: $1.coordinate) > sparseSpacing
                           }
                       }) {
                        if play.rawRouteData == nil { play.rawRouteData = play.routeData }
                        play.roadMatch = nil
                        changes.record(play.playID)
                    } else if (rematchesStoredMotion && play.motionData != nil)
                                || (rematchesRecentMotion && play.motionData == nil && (play.endedAt ?? distantPast) > motionSince)
                                || (rematchesRecentRoutes && play.observedAt >= recentSince) {
                        play.roadMatch = nil
                        changes.record(play.playID)
                    }
                }
                if context.hasChanges { try context.save() }
            }
        }
        return changes
    }
}
