import Foundation
import SoundWalkCore
import SwiftData

/// 記録が続いていたセッションから、ルートの切り出しに必要な位置を時刻順で読む。
enum RouteLocationSamples {
    /// 復元した再生で静止していた地点を探す範囲。
    static let recoveryLookback: TimeInterval = 30 * 60
    // 短い停止は連続した範囲で読み、長い停止だけ区間の両端の取得に分ける。
    private static let minimumGapToSkip: TimeInterval = 5 * 60
    private static let coordinates: [PartialKeyPath<LocationSample>] = [\.timestamp, \.latitude, \.longitude]

    static func recoveryAnchor(before start: Date, in context: ModelContext) throws -> TimedCoordinate? {
        let lookback = start.addingTimeInterval(-recoveryLookback)
        var descriptor = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.timestamp < start && $0.timestamp >= lookback },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = coordinates
        return try context.fetch(descriptor).first?.timedCoordinate
    }

    static func recoveryStepStart(at start: Date, maxEdgeGap: TimeInterval, matchingContext: TimeInterval,
                                  in context: ModelContext) throws -> Date? {
        let originalStart = start.addingTimeInterval(-recoveryLookback)
        var needed = start.addingTimeInterval(-max(0, matchingContext))
        // 通常の補間範囲より前にしか位置がないときは、その地点から静止が続いたか確かめる。
        if let anchor = try recoveryAnchor(before: start, in: context),
           anchor.timestamp < start.addingTimeInterval(-maxEdgeGap) {
            needed = min(needed, anchor.timestamp)
        }
        let aligned = MotionHistory.bucketStart(containing: needed, from: originalStart)
        return aligned > originalStart ? aligned : nil
    }

    static func read(sessionID: UUID, start: Date, end: Date, runs: [PlayRun],
                     maxEdgeGap: TimeInterval, in context: ModelContext) throws -> [TimedCoordinate] {
        let from = start.addingTimeInterval(-maxEdgeGap)
        let to = end.addingTimeInterval(maxEdgeGap)
        // 保存された再生区間が曲の時刻と一致しない場合も、従来の範囲で補間する。
        let usePlayWindow = maxEdgeGap >= 0 && start <= end && !runs.isEmpty && runs.allSatisfy {
            $0.wallStart >= start && $0.wallEnd <= end && $0.wallStart <= $0.wallEnd
        }
        let lower = usePlayWindow ? start : from
        let upper = usePlayWindow ? end : to
        let ascending = [SortDescriptor(\LocationSample.timestamp)]

        var before = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.sessionID == sessionID && $0.timestamp < lower },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        before.fetchLimit = 1
        before.propertiesToFetch = coordinates
        // 静止中は位置更新が止まるので、直前の地点は古くても候補に残す。
        var samples: [TimedCoordinate] = []
        let leading = if usePlayWindow {
            try context.fetch(before).first
        } else {
            try? context.fetch(before).first
        }
        if let leading { samples.append(leading.timedCoordinate) }

        var windowStart = lower
        if usePlayWindow, runs.count > 1 {
            var coveredUntil = start
            for run in runs.sorted(by: { $0.wallStart < $1.wallStart }) {
                if run.wallStart.timeIntervalSince(coveredUntil) > minimumGapToSkip {
                    try appendWindow(sessionID: sessionID, from: windowStart, through: coveredUntil,
                                     in: context, to: &samples)
                    try appendGapAnchors(sessionID: sessionID, after: coveredUntil, before: run.wallStart,
                                         in: context, to: &samples)
                    windowStart = run.wallStart
                }
                coveredUntil = max(coveredUntil, run.wallEnd)
            }
        }
        try appendWindow(sessionID: sessionID, from: windowStart, through: upper, in: context, to: &samples)

        if usePlayWindow, samples.last?.timestamp != end {
            var after = FetchDescriptor<LocationSample>(predicate: #Predicate {
                $0.sessionID == sessionID && $0.timestamp > end && $0.timestamp <= to
            }, sortBy: ascending)
            after.fetchLimit = 1
            after.propertiesToFetch = coordinates
            if let anchor = try context.fetch(after).first?.timedCoordinate { samples.append(anchor) }
        }
        return samples
    }

    private static func appendWindow(sessionID: UUID, from lower: Date, through upper: Date,
                                     in context: ModelContext, to samples: inout [TimedCoordinate]) throws {
        var descriptor = FetchDescriptor<LocationSample>(predicate: #Predicate {
            $0.sessionID == sessionID && $0.timestamp >= lower && $0.timestamp <= upper
        }, sortBy: [SortDescriptor(\.timestamp)])
        descriptor.propertiesToFetch = coordinates
        try context.enumerate(descriptor, batchSize: 256) { samples.append($0.timedCoordinate) }
    }

    private static func appendGapAnchors(sessionID: UUID, after lower: Date, before upper: Date,
                                         in context: ModelContext, to samples: inout [TimedCoordinate]) throws {
        let gap = #Predicate<LocationSample> {
            $0.sessionID == sessionID && $0.timestamp > lower && $0.timestamp < upper
        }
        var first = FetchDescriptor(predicate: gap, sortBy: [SortDescriptor(\.timestamp)])
        first.propertiesToFetch = coordinates
        first.fetchLimit = 2
        let leading = try context.fetch(first)
        guard leading.count == 2 else {
            samples.append(contentsOf: leading.map(\.timedCoordinate))
            return
        }

        var last = FetchDescriptor(predicate: gap, sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        last.propertiesToFetch = coordinates
        last.fetchLimit = 2
        let trailing = try context.fetch(last)
        if trailing.count == 2, leading[0].timestamp < leading[1].timestamp,
           trailing[0].timestamp > trailing[1].timestamp, leading[0].timestamp < trailing[0].timestamp {
            // 休止中の位置は経路に含まれない。前の区間の終端と次の区間の始端を挟む点だけ残す。
            samples.append(leading[0].timedCoordinate)
            samples.append(trailing[0].timedCoordinate)
        } else {
            // 同じ時刻の候補から補間点を選ぶ順序を守るため、休止区間を時刻順で読む。
            first.fetchLimit = nil
            try context.enumerate(first, batchSize: 256) { samples.append($0.timedCoordinate) }
        }
    }
}
