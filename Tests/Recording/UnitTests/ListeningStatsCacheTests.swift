import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class ListeningStatsCacheTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let revision = ListeningStatsCache.Revision(version: 1, deletions: 0, retry: 0)

    func testReusesPeriodsUntilAPlayAgesOutOfTheWindow() throws {
        let container = try makeStore()
        let context = container.mainContext
        let calendar = Calendar(identifier: .gregorian)
        let cutoff = try XCTUnwrap(ListeningStatsPeriod.week.start(now: now))
        insert("repeat", at: cutoff + 30, in: context)
        insert("repeat", at: cutoff + 3_600, in: context)
        insert("new", at: cutoff + 4_000, in: context)
        try context.save()

        var cache = ListeningStatsCache()
        for period: ListeningStatsPeriod in [.week, .month] {
            cache.store(try ListeningStats.load(period, context: ModelContext(container), now: now, calendar: calendar),
                        revision: revision)
        }
        let sameWindow = cache.result(for: .week, revision: revision, now: now + 30, calendar: calendar)
        XCTAssertEqual(sameWindow?.playCount, 3)
        XCTAssertEqual(sameWindow?.newSongs.map(\.trackID), ["repeat", "new"])
        XCTAssertNil(cache.result(for: .week, revision: revision, now: now + 31, calendar: calendar))
        XCTAssertEqual(cache.result(for: .month, revision: revision, now: now + 31, calendar: calendar)?.playCount, 3)

        let refreshed = try ListeningStats.load(.week, context: ModelContext(container), now: now + 31, calendar: calendar)
        XCTAssertEqual(refreshed.playCount, 2)
        XCTAssertEqual(refreshed.newSongs.map(\.trackID), ["new"])
    }

    func testInvalidatesOnClockRollbackCalendarAndRecordRevisionChanges() throws {
        let container = try makeStore()
        let context = container.mainContext
        insert("track", at: now - 30, in: context)
        try context.save()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let stats = try ListeningStats.load(.month, context: ModelContext(container), now: now, calendar: calendar)
        var cache = ListeningStatsCache()
        cache.store(stats, revision: revision)
        XCTAssertNil(cache.result(for: .month, revision: revision, now: now - 1, calendar: calendar))
        cache.store(stats, revision: revision)
        var japan = calendar
        japan.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertNil(cache.result(for: .month, revision: revision, now: now, calendar: japan))
        let updated = ListeningStatsCache.Revision(version: 2, deletions: 0, retry: 0)
        let removed = ListeningStatsCache.Revision(version: 2, deletions: 1, retry: 0)
        let retry = ListeningStatsCache.Revision(version: 2, deletions: 1, retry: 1)
        for (from, to) in [(revision, updated), (updated, removed), (removed, retry)] {
            cache.store(stats, revision: from)
            XCTAssertNil(cache.result(for: .month, revision: to, now: now, calendar: calendar))
        }
    }

    func testKeepsRecentRankingsWithinTheSharedBudget() throws {
        let container = try makeStore()
        let context = container.mainContext
        for index in 0..<1_400 {
            insert("track-\(index)", at: now - Double(index + 1), in: context)
        }
        try context.save()
        let calendar = Calendar(identifier: .gregorian)
        var cache = ListeningStatsCache()
        let week = try ListeningStats.load(.week, context: ModelContext(container), now: now, calendar: calendar)
        let month = try ListeningStats.load(.month, context: ModelContext(container), now: now, calendar: calendar)
        XCTAssertEqual(week.rankingRowCount, 7_000)
        cache.store(week, revision: revision)
        cache.store(month, revision: revision)
        XCTAssertNil(cache.result(for: .week, revision: revision, now: now, calendar: calendar))
        XCTAssertEqual(cache.result(for: .month, revision: revision, now: now, calendar: calendar)?.playCount, 1_400)
    }

    func testDayAndHourCountsMatchCalendarAcrossOffsetChanges() throws {
        let container = try makeStore()
        let formatter = ISO8601DateFormatter()
        let times = try [
            "2026-03-08T07:59:59Z", "2026-03-08T08:00:00Z", "2026-03-08T09:59:59Z", "2026-03-08T10:00:00Z",
            "2026-11-01T07:59:59Z", "2026-11-01T08:00:00Z", "2026-11-01T08:30:00Z", "2026-11-01T09:30:00Z",
            "2026-04-04T14:59:59Z", "2026-04-04T15:00:00Z", "2026-04-04T15:29:59Z", "2026-04-04T15:30:00Z",
        ].map { try XCTUnwrap(formatter.date(from: $0)) }
        for time in times { insert("track", at: time, in: container.mainContext) }
        try container.mainContext.save()

        for (identifier, timeZone) in [(Calendar.Identifier.gregorian, "America/Los_Angeles"), (.hebrew, "Australia/Lord_Howe")] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: timeZone))
            var hours = Array(repeating: 0, count: 24)
            var weekdays = Array(repeating: 0, count: 7)
            for time in times {
                hours[calendar.component(.hour, from: time)] += 1
                weekdays[calendar.component(.weekday, from: time) - 1] += 1
            }
            let stats = try ListeningStats.load(.all, context: ModelContext(container), now: now, calendar: calendar)
            XCTAssertEqual(stats.days, Set(times.map { calendar.startOfDay(for: $0) }).count)
            XCTAssertEqual(stats.hours, hours)
            XCTAssertEqual(stats.weekdays, weekdays)
        }
    }

    private func makeStore() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
    }

    private func insert(_ id: String, at date: Date, in context: ModelContext) {
        let track = TrackInfo(id: id, title: id, artist: "Artist \(id)", album: "Album \(id)", durationMs: 20_000)
        let record = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
        record.status = .processed
        record.distanceMeters = 10
        context.insert(record)
    }
}
