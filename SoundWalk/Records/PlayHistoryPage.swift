import Foundation
import SoundWalkCore
import SwiftData

struct PlayHistoryPage: Sendable {
    struct Cursor: Comparable, Sendable {
        static let newestFirst = [SortDescriptor(\TrackPlayRecord.observedAt, order: .reverse),
                                  SortDescriptor(\TrackPlayRecord.playID, order: .reverse)]
        let observedAt: Date
        let playID: UUID

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.observedAt != rhs.observedAt { return lhs.observedAt < rhs.observedAt }
            return lhs.playID < rhs.playID
        }
    }

    var entries: [PlayHistoryEntry]
    var next: Cursor?

    mutating func append(_ page: Self) {
        entries.append(contentsOf: page.entries)
        next = page.next
    }

    private static let projection: [PartialKeyPath<TrackPlayRecord>] = [
        \.observedAt, \.playID, \.title, \.artist, \.trackID, \.isEstimated,
        \.statusRaw, \.discardReasonRaw, \.failureReason, \.distanceMeters,
    ]

    static func load(after cursor: Cursor?, limit: Int, in context: ModelContext) throws -> PlayHistoryPage {
        let target = limit + 1
        func fetch(_ predicate: Predicate<TrackPlayRecord>?, limit: Int) throws -> [TrackPlayRecord] {
            try Task.checkCancellation()
            var descriptor = FetchDescriptor(predicate: predicate, sortBy: Cursor.newestFirst)
            descriptor.fetchLimit = limit
            descriptor.propertiesToFetch = projection
            return try context.fetch(descriptor)
        }

        var records: [TrackPlayRecord]
        if let cursor {
            let time = cursor.observedAt
            let id = cursor.playID
            // 同時刻の記録を残さず読み、足りない分はそれより前の時刻から読む。
            records = try fetch(#Predicate { $0.observedAt == time && $0.playID < id }, limit: target)
            if records.count < target {
                records += try fetch(#Predicate { $0.observedAt < time }, limit: target - records.count)
            }
        } else {
            records = try fetch(nil, limit: target)
        }
        let entries = try records.prefix(limit).map { record in
            try Task.checkCancellation()
            return PlayHistoryEntry(record)
        }
        let next = records.count > limit
            ? Cursor(observedAt: records[limit - 1].observedAt, playID: records[limit - 1].playID)
            : nil
        return PlayHistoryPage(entries: entries, next: next)
    }

    /// 更新した行と新しく入った行だけを、表示済みの範囲に差し込む。
    /// 読み込み境界より古い曲は、次のページを読むときに含める。
    func updating(_ ids: Set<UUID>, in context: ModelContext) throws -> Self? {
        guard !ids.isEmpty else { return self }
        try Task.checkCancellation()
        let requested = Array(ids)
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate { requested.contains($0.playID) })
        descriptor.propertiesToFetch = Self.projection
        let changes = try context.fetch(descriptor)
        guard changes.count == ids.count else { return nil }
        var remaining = Dictionary(uniqueKeysWithValues: changes.map { ($0.playID, PlayHistoryEntry($0)) })
        var refreshed = entries
        for index in entries.indices {
            if remaining.isEmpty { break }
            try Task.checkCancellation()
            guard let row = remaining.removeValue(forKey: entries[index].id) else { continue }
            guard row.cursor == entries[index].cursor else { return nil }
            if row != entries[index] { refreshed[index] = row }
        }
        let newRows = remaining.values.filter { row in next.map { row.cursor > $0 } ?? true }
            .sorted { $0.cursor > $1.cursor }
        guard !newRows.isEmpty else { return Self(entries: refreshed, next: next) }

        var merged: [PlayHistoryEntry] = []
        merged.reserveCapacity(refreshed.count + newRows.count)
        var index = 0
        for row in refreshed {
            try Task.checkCancellation()
            while index < newRows.count, newRows[index].cursor > row.cursor {
                merged.append(newRows[index])
                index += 1
            }
            merged.append(row)
        }
        merged.append(contentsOf: newRows[index...])
        return Self(entries: merged, next: next)
    }
}

struct PlayHistoryEntry: Equatable, Identifiable, Sendable {
    let id: UUID
    let observedAt: Date
    let title: String
    let artist: String
    let trackID: String
    let isEstimated: Bool
    let status: TrackPlayStatus
    let discardReason: DiscardReason?
    let failureReason: String?
    let distanceMeters: Double?

    var cursor: PlayHistoryPage.Cursor { .init(observedAt: observedAt, playID: id) }

    init(_ record: TrackPlayRecord) {
        id = record.playID
        observedAt = record.observedAt
        title = record.title
        artist = record.artist
        trackID = record.trackID
        isEstimated = record.isEstimated
        status = record.status
        discardReason = record.discardReason
        failureReason = record.failureReason
        distanceMeters = record.distanceMeters
    }
}
