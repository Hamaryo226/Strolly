import Foundation
import SoundWalkCore
import SwiftData

/// 読み取り専用の地図データ。SwiftDataのオブジェクトを表示スレッドへ持ち込まない。
struct MapPlayRecord: Equatable, Sendable {
    let playID: UUID
    let trackID: String
    let title: String
    let artist: String
    let artworkURL: URL?
    let durationMs: Int
    let observedAt: Date
    let startedAt: Date?
    var playbackStart: Date { startedAt ?? observedAt }
    let endedAt: Date?
    let distanceMeters: Double?
    let roadMatchRaw: String?
    let routeVersion: Date?
    let indexedBounds: RouteBounds?

    enum RouteBounds: Equatable, Sendable {
        case noRoute
        case area(southWest: GeoPoint, northEast: GeoPoint)
    }
    let isEstimated: Bool
    let isRecovered: Bool
    let hasRail: Bool

    init(_ record: TrackPlayRecord) {
        playID = record.playID
        trackID = record.trackID
        title = record.title
        artist = record.artist
        artworkURL = record.artworkURL
        durationMs = record.durationMs
        observedAt = record.observedAt
        startedAt = record.startedAt
        endedAt = record.endedAt
        distanceMeters = record.distanceMeters
        roadMatchRaw = record.roadMatchRaw
        routeVersion = record.roadMatchedAt ?? record.processedAt
        if record.routeBoundsSource != record.routeBoundsRevision {
            indexedBounds = nil
        } else if let south = record.routeSouth, let west = record.routeWest,
                  let north = record.routeNorth, let east = record.routeEast {
            indexedBounds = .area(southWest: GeoPoint(latitude: south, longitude: west),
                                  northEast: GeoPoint(latitude: north, longitude: east))
        } else if record.routeSouth == nil, record.routeWest == nil, record.routeNorth == nil, record.routeEast == nil {
            indexedBounds = .noRoute
        } else {
            indexedBounds = nil
        }
        isEstimated = record.isEstimated
        isRecovered = record.isRecovered
        hasRail = record.railStretchCount > 0
    }
}

/// 表示順を保ちつつ、再生開始時刻で参照できる履歴。
struct MapHistorySnapshot: Sendable {
    let plays: [MapPlayRecord]
    // 既に時刻順に並ぶ履歴では、索引を割り当てずに記録を直接検索する。
    private let startOrder: [Int]?
    private let nearbyBlocks: NearbyRouteBlocks?

    init(plays: [MapPlayRecord]) throws {
        self.plays = plays
        let outOfOrder = try plays.indices.dropFirst().contains { index in
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            return plays[index - 1].playbackStart > plays[index].playbackStart
        }
        startOrder = outOfOrder ? plays.indices.sorted { plays[$0].playbackStart < plays[$1].playbackStart } : nil
        nearbyBlocks = try NearbyRouteBlocks(plays)
        try Task.checkCancellation()
    }

    private init(plays: [MapPlayRecord], startOrder: [Int]?, nearbyBlocks: NearbyRouteBlocks?) {
        self.plays = plays
        self.startOrder = startOrder
        self.nearbyBlocks = nearbyBlocks
    }

    fileprivate func replacingMetadata(with plays: [MapPlayRecord], boundsChangedAt indices: [Int]) -> Self {
        Self(plays: plays, startOrder: startOrder, nearbyBlocks: nearbyBlocks?.updating(plays, at: indices))
    }

    func nearbyCandidates(in area: NearbyRouteArea,
                          boundsForUnindexed: (MapPlayRecord) -> MapPlayRecord.RouteBounds?) throws -> [MapPlayRecord] {
        var candidates: [MapPlayRecord] = []
        func collect(_ records: ArraySlice<MapPlayRecord>) throws {
            for play in records {
                try Task.checkCancellation()
                let bounds = play.indexedBounds ?? boundsForUnindexed(play)
                if area.mayIntersect(bounds) { candidates.append(play) }
            }
        }
        if let ranges = try nearbyBlocks?.matchingRanges(in: area, playCount: plays.count) {
            for range in ranges { try collect(plays[range]) }
        } else {
            try collect(plays[...])
        }
        return candidates
    }

    func records(startingAt start: Date) -> [MapPlayRecord] {
        records(lowerBound(for: start)..<plays.count)
    }

    func records(on day: Date, during half: HalfDay, calendar: Calendar) -> [MapPlayRecord] {
        let dayRecords: [MapPlayRecord]
        if let interval = calendar.dateInterval(of: .day, for: day) {
            dayRecords = records(lowerBound(for: interval.start)..<lowerBound(for: interval.end))
        } else {
            dayRecords = plays.filter { calendar.isDate($0.playbackStart, inSameDayAs: day) }
        }
        guard half != .allDay else { return dayRecords }
        // 時刻が巻き戻る日にも、各曲が属する現地時間の時間帯を使う。
        return dayRecords.filter { play in
            let isMorning = calendar.component(.hour, from: play.playbackStart) < 12
            return isMorning == (half == .morning)
        }
    }

    private func lowerBound(for date: Date) -> Int {
        var lower = 0
        var upper = plays.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let index = startOrder?[middle] ?? middle
            if plays[index].playbackStart < date {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }

    private func records(_ range: Range<Int>) -> [MapPlayRecord] {
        if range.count == plays.count { return plays }
        if let startOrder {
            return startOrder[range].sorted().map { plays[$0] }
        }
        return Array(plays[range])
    }
}

/// 記録閲覧で見る時間帯。
enum HalfDay: CaseIterable {
    case allDay, morning, afternoon

    var label: String {
        switch self {
        case .allDay: return "終日"
        case .morning: return "午前"
        case .afternoon: return "午後"
        }
    }
}

/// 変更が分かっている曲だけ読み、地図の記録と日別件数を更新する。
struct MapHistoryUpdate: Sendable {
    enum Scope: Equatable, Sendable {
        case all
        case since(Date)

        func includes(_ play: MapPlayRecord) -> Bool {
            switch self {
            case .all: true
            case .since(let start): play.playbackStart >= start
            }
        }
    }

    let history: MapHistorySnapshot?
    let dayCounts: [(day: Date, count: Int)]?
    let patchedCount: Int?

    static func nearbyCandidates(in area: NearbyRouteArea, container: ModelContainer,
                                 boundsForUnindexed: (MapPlayRecord) -> MapPlayRecord.RouteBounds?) throws -> [MapPlayRecord] {
        let descriptor = projected(FetchDescriptor<TrackPlayRecord>(
            predicate: area.storedCandidates(), sortBy: [SortDescriptor(\.observedAt), SortDescriptor(\.playID)]
        ))
        var candidates: [MapPlayRecord] = []
        try StoredRecordBatches.forEach(descriptor, in: ModelContext(container), batchSize: 256) { record in
            let play = MapPlayRecord(record)
            if area.mayIntersect(play.indexedBounds ?? boundsForUnindexed(play)) { candidates.append(play) }
        }
        return candidates
    }

    static func read(in container: ModelContainer, calendar: Calendar, scope: Scope = .all, previous: MapHistorySnapshot?,
                     previousDayCounts: [(day: Date, count: Int)], changedIDs: Set<UUID>?) throws -> Self {
        if let previous, let changedIDs {
            if changedIDs.isEmpty { return Self(history: nil, dayCounts: nil, patchedCount: 0) }
            return try patch(previous, dayCounts: previousDayCounts, calendar: calendar, scope: scope, ids: changedIDs, in: container)
        }

        let processed = TrackPlayStatus.processed.rawValue
        let predicate: Predicate<TrackPlayRecord>
        switch scope {
        case .all:
            predicate = #Predicate { $0.statusRaw == processed }
        case .since(let start):
            predicate = #Predicate { $0.statusRaw == processed && ($0.startedAt ?? $0.observedAt) >= start }
        }
        let descriptor = projected(FetchDescriptor<TrackPlayRecord>(
            predicate: predicate, sortBy: [SortDescriptor(\.observedAt), SortDescriptor(\.playID)]
        ))
        var plays: [MapPlayRecord] = []
        var days: [Date: Int] = [:]
        let context = ModelContext(container)
        // 経路を持つ全件のモデルを一度に展開せず、表示用の値を小分けに作る。
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 256) { record in
            let play = MapPlayRecord(record)
            plays.append(play)
            days[calendar.startOfDay(for: play.playbackStart), default: 0] += 1
        }
        if let previous, plays == previous.plays { return Self(history: nil, dayCounts: nil, patchedCount: nil) }
        return Self(history: try MapHistorySnapshot(plays: plays), dayCounts: sortedDayCounts(days), patchedCount: nil)
    }

    private static func patch(_ previous: MapHistorySnapshot, dayCounts: [(day: Date, count: Int)], calendar: Calendar,
                              scope: Scope, ids: Set<UUID>, in container: ModelContainer) throws -> Self {
        let processed = TrackPlayStatus.processed.rawValue
        let requested = Array(ids)
        let descriptor = projected(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && requested.contains($0.playID) }
        ))
        let context = ModelContext(container)
        let records = try context.fetch(descriptor)
        var replacements: [UUID: MapPlayRecord] = [:]
        for record in records {
            let play = MapPlayRecord(record)
            if scope.includes(play) { replacements[play.playID] = play }
        }
        var remaining = ids
        var updated = previous.plays
        var removed: Set<UUID> = []
        var dayDeltas: [Date: Int] = [:]
        var didChange = false
        var needsSorting = false
        var startChanged = false
        var changedBounds: [Int] = []
        for (index, play) in previous.plays.enumerated() {
            guard remaining.remove(play.playID) != nil else { continue }
            try Task.checkCancellation()
            let oldStart = play.playbackStart
            if let replacement = replacements.removeValue(forKey: play.playID) {
                if replacement != play {
                    updated[index] = replacement
                    didChange = true
                    if replacement.indexedBounds != play.indexedBounds { changedBounds.append(index) }
                    needsSorting = needsSorting || replacement.observedAt != play.observedAt
                    let newStart = replacement.playbackStart
                    if oldStart != newStart {
                        startChanged = true
                        dayDeltas[calendar.startOfDay(for: oldStart), default: 0] -= 1
                        dayDeltas[calendar.startOfDay(for: newStart), default: 0] += 1
                    }
                }
            } else {
                removed.insert(play.playID)
                dayDeltas[calendar.startOfDay(for: oldStart), default: 0] -= 1
            }
            if remaining.isEmpty { break }
        }
        try Task.checkCancellation()
        if !removed.isEmpty { updated.removeAll { removed.contains($0.playID) } }
        for play in replacements.values {
            updated.append(play)
            dayDeltas[calendar.startOfDay(for: play.playbackStart), default: 0] += 1
        }
        if needsSorting || !replacements.isEmpty {
            updated.sort {
                if $0.observedAt == $1.observedAt { return $0.playID < $1.playID }
                return $0.observedAt < $1.observedAt
            }
        }
        var counts: [(day: Date, count: Int)]?
        let changes = dayDeltas.filter { $0.value != 0 }
        if !changes.isEmpty {
            var days = Dictionary(uniqueKeysWithValues: dayCounts.map { ($0.day, $0.count) })
            for (day, delta) in changes {
                let count = days[day, default: 0] + delta
                days[day] = count > 0 ? count : nil
            }
            counts = sortedDayCounts(days)
        }
        let history: MapHistorySnapshot?
        if startChanged || needsSorting || !removed.isEmpty || !replacements.isEmpty {
            history = try MapHistorySnapshot(plays: updated)
        } else {
            history = didChange ? previous.replacingMetadata(with: updated, boundsChangedAt: changedBounds) : nil
        }
        return Self(history: history, dayCounts: counts, patchedCount: ids.count)
    }

    private static func sortedDayCounts(_ days: [Date: Int]) -> [(day: Date, count: Int)] {
        days.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    private static func projected(_ descriptor: FetchDescriptor<TrackPlayRecord>) -> FetchDescriptor<TrackPlayRecord> {
        var descriptor = descriptor
        descriptor.propertiesToFetch = [\.playID, \.trackID, \.title, \.artist, \.artworkURL, \.durationMs,
                                        \.observedAt, \.startedAt, \.endedAt, \.roadMatchRaw, \.distanceMeters,
                                        \.roadMatchedAt, \.processedAt, \.isEstimated, \.isRecovered, \.railStretchCount,
                                        \.routeBoundsSource, \.routeSouth, \.routeWest, \.routeNorth, \.routeEast]
        descriptor.includePendingChanges = false
        return descriptor
    }
}
