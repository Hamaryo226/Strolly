import Foundation
import SwiftData

/// 1日分の記録のまとめ
struct RecordDay: Equatable, Identifiable, Sendable {
    let day: Date
    private(set) var count = 0
    private(set) var distanceMeters = 0.0
    /// 最初に聴いた3曲のジャケット
    private(set) var artworkURLs: [URL?] = []
    var id: Date { day }

    struct Page: Equatable, Sendable {
        private(set) var days: [RecordDay]
        private(set) var olderDay: Date?
        /// 記録がなかった日も含め、ここまで読み込み済み。
        private(set) var coveredFrom: Date?

        mutating func append(_ page: Self) {
            days.append(contentsOf: page.days)
            olderDay = page.olderDay
            if let start = page.coveredFrom { coveredFrom = start }
        }
    }

    /// 最新の記録日から1週間分を集計する。続きは実際に記録がある日へ進む。
    static func loadPage(calendar: Calendar, startingAt newestDay: Date? = nil, keeping earliest: Date? = nil,
                         in context: ModelContext) throws -> Page {
        try Task.checkCancellation()
        let newest: Date
        if let newestDay {
            newest = newestDay
        } else if let latest = try latestPlay(before: nil, in: context) {
            newest = calendar.startOfDay(for: latest)
        } else {
            return Page(days: [], olderDay: nil, coveredFrom: nil)
        }
        guard let start = pageStart(endingAt: newest, keeping: earliest, calendar: calendar),
              let end = calendar.dateInterval(of: .day, for: newest)?.end else {
            return Page(days: [], olderDay: nil, coveredFrom: nil)
        }
        let days = try summaries(from: start, until: end, calendar: calendar, in: context)
        let olderDay = try latestPlay(before: start, in: context).map { calendar.startOfDay(for: $0) }
        return Page(days: days.reversed(), olderDay: olderDay, coveredFrom: start)
    }

    /// 差分が分かる追加・補正では、すでに集計した日を使い回す。nil は通常の読み直しが必要。
    static func updatePage(_ page: Page, changing ids: Set<UUID>, calendar: Calendar, in context: ModelContext) throws -> Page? {
        try Task.checkCancellation()
        guard !ids.isEmpty else { return page }
        guard let start = page.coveredFrom, !page.days.isEmpty else { return nil }

        let playIDs = Array(ids)
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(predicate: #Predicate {
            $0.statusRaw == processed && playIDs.contains($0.playID)
        })
        descriptor.propertiesToFetch = [\.observedAt]
        descriptor.includePendingChanges = false
        let plays = try context.fetch(descriptor)
        // 消えた曲や処理済みから外れた曲は、以前の日を確定できないので全体を読み直す。
        guard plays.count == ids.count else { return nil }

        let changedDays = Set(plays.map { calendar.startOfDay(for: $0.observedAt) })
        let visibleChanges = changedDays.filter { $0 >= start }
        // 広範囲の更新は日ごとの照会より、まとめて読み直す方が照会回数が少ない。
        guard visibleChanges.count <= 7 else { return nil }
        var days = page.days.filter { !visibleChanges.contains($0.day) }
        for day in visibleChanges {
            guard let end = calendar.dateInterval(of: .day, for: day)?.end else { return nil }
            days += try summaries(from: day, until: end, calendar: calendar, in: context)
        }
        let olderDay = visibleChanges.count == changedDays.count
            ? page.olderDay : try latestPlay(before: start, in: context).map { calendar.startOfDay(for: $0) }
        return Page(days: days.sorted { $0.day > $1.day }, olderDay: olderDay, coveredFrom: start)
    }

    private static func pageStart(endingAt newest: Date, keeping earliest: Date?, calendar: Calendar) -> Date? {
        guard let weekStart = calendar.date(byAdding: .day, value: -6, to: newest) else { return nil }
        let startOfWeek = calendar.startOfDay(for: weekStart)
        return min(startOfWeek, earliest ?? startOfWeek)
    }

    private static func summaries(from start: Date, until end: Date, calendar: Calendar, in context: ModelContext) throws -> [RecordDay] {
        let processed = TrackPlayStatus.processed.rawValue
        var descriptor = FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start && $0.observedAt < end },
            sortBy: [SortDescriptor(\.observedAt)])
        descriptor.propertiesToFetch = [\.observedAt, \.distanceMeters, \.artworkURL]
        descriptor.includePendingChanges = false
        var days: [RecordDay] = []
        var dayEnd: Date?
        try StoredRecordBatches.forEach(descriptor, in: context, batchSize: 256) { play in
            let observedAt = play.observedAt
            if dayEnd.map({ observedAt >= $0 }) ?? true {
                let interval = calendar.dateInterval(of: .day, for: observedAt)
                let day = interval?.start ?? calendar.startOfDay(for: observedAt)
                if days.last?.day != day { days.append(RecordDay(day: day)) }
                dayEnd = interval?.end
            }
            let index = days.count - 1
            days[index].count += 1
            days[index].distanceMeters += play.distanceMeters ?? 0
            if days[index].artworkURLs.count < 3 { days[index].artworkURLs.append(play.artworkURL) }
        }
        try Task.checkCancellation()
        return days
    }

    private static func latestPlay(before end: Date?, in context: ModelContext) throws -> Date? {
        let processed = TrackPlayStatus.processed.rawValue
        let predicate: Predicate<TrackPlayRecord>
        if let end {
            predicate = #Predicate { $0.statusRaw == processed && $0.observedAt < end }
        } else {
            predicate = #Predicate { $0.statusRaw == processed }
        }
        var descriptor = FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.observedAt, order: .reverse)])
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = [\.observedAt]
        descriptor.includePendingChanges = false
        return try context.fetch(descriptor).first?.observedAt
    }

    static func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "今日" }
        if calendar.isDateInYesterday(day) { return "昨日" }
        let sameYear = calendar.isDate(day, equalTo: Date(), toGranularity: .year)
        return sameYear ? day.formatted(.dateTime.month().day().weekday(.abbreviated))
            : day.formatted(.dateTime.year().month().day().weekday(.abbreviated))
    }
}
