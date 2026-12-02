import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RecordDayTests: XCTestCase {
    func testRefreshesChangedDaysAndKeepsPreviouslyLoadedDaysAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let sunday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let monday = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: sunday))
        let saturday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: sunday))
        let earlier = try XCTUnwrap(calendar.date(byAdding: .day, value: -12, to: sunday))
        let (container, writer) = try makeStore()
        let corrected = insert(at: sunday + 3_600, distance: 100, in: writer)
        _ = insert(at: sunday + 6_000, distance: 200, in: writer)
        _ = insert(at: earlier + 3_600, distance: 300, in: writer)
        try writer.save()

        var previous = try RecordDay.loadPage(calendar: calendar, in: ModelContext(container))
        let older = try RecordDay.loadPage(calendar: calendar, startingAt: try XCTUnwrap(previous.olderDay),
                                           in: ModelContext(container))
        previous.append(older)
        corrected.distanceMeters = 150
        let backdated = insert(at: saturday + 4_000, distance: 400, in: writer)
        let newest = insert(at: monday + 60, distance: 500, in: writer)
        try writer.save()

        let ids: Set<UUID> = [corrected.playID, backdated.playID, newest.playID]
        let updated = try XCTUnwrap(RecordDay.updatePage(previous, changing: ids, calendar: calendar, in: ModelContext(container)))
        let full = try RecordDay.loadPage(calendar: calendar, keeping: previous.coveredFrom, in: ModelContext(container))
        XCTAssertEqual(updated, full)
        XCTAssertEqual(updated.days.map(\.day), [monday, sunday, saturday, earlier])
        XCTAssertEqual(updated.days.map(\.distanceMeters), [500, 350, 400, 300])
        XCTAssertEqual(updated.days[1].artworkURLs, previous.days[0].artworkURLs)
    }

    func testUpdatesNextOlderDayAndFallsBackWhenAChangedRecordDisappears() throws {
        let calendar = Calendar(identifier: .gregorian)
        let newest = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let oldest = try XCTUnwrap(calendar.date(byAdding: .day, value: -25, to: newest))
        let backfilled = try XCTUnwrap(calendar.date(byAdding: .day, value: -12, to: newest))
        let (container, writer) = try makeStore()
        _ = insert(at: newest + 3_600, distance: 100, in: writer)
        _ = insert(at: oldest + 3_600, distance: 200, in: writer)
        try writer.save()

        let previous = try RecordDay.loadPage(calendar: calendar, in: ModelContext(container))
        XCTAssertEqual(previous.olderDay, oldest)
        let added = insert(at: backfilled + 3_600, distance: 300, in: writer)
        let id = added.playID
        try writer.save()

        let updated = try XCTUnwrap(RecordDay.updatePage(previous, changing: [id], calendar: calendar, in: ModelContext(container)))
        XCTAssertEqual(updated.days, previous.days)
        XCTAssertEqual(updated.olderDay, backfilled)
        XCTAssertEqual(updated, try RecordDay.loadPage(calendar: calendar, in: ModelContext(container)))

        writer.delete(added)
        try writer.save()
        XCTAssertNil(try RecordDay.updatePage(updated, changing: [id], calendar: calendar, in: ModelContext(container)))
    }

    func testOlderPageKeepsItsEmptyDaysAndUsesOnlySummaryChanges() async throws {
        var calendar = Calendar(identifier: .gregorian)
        let timeZone = TimeZone.gmt
        calendar.timeZone = timeZone
        let newest = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        func day(_ offset: Int) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: newest))
        }
        let (container, writer) = try makeStore()
        _ = insert(at: newest + 30, distance: 100, in: writer)
        let cursor = try day(-20)
        let corrected = insert(at: cursor + 30, distance: 200, in: writer)
        _ = insert(at: try day(-45) + 30, distance: 300, in: writer)
        try writer.save()

        let changes = RecordChanges()
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Void, Never>?
        var requests: [RecordDayLoader.ReadRequest] = []
        let loader = RecordDayLoader(records: changes) { request, container in
            requests.append(request)
            let page = try? request.fetch(in: container)
            if request.startingAt == cursor {
                await withCheckedContinuation { continuation in
                    finish = continuation
                    signal.yield(())
                }
            }
            return page
        }
        await loader.refresh(loader.revision(in: timeZone), in: container)
        XCTAssertEqual(loader.page(in: timeZone)?.olderDay, cursor)
        let earlier = Task { await loader.loadEarlier(cursor, in: timeZone, container: container) }
        for await _ in started { break }

        let emptyDayInOlderPage = try day(-24)
        let emptyDayBetweenPages = try day(-13)
        let olderArrival = insert(at: emptyDayInOlderPage + 30, distance: 400, in: writer)
        let gapArrival = insert(at: emptyDayBetweenPages + 30, distance: 500, in: writer)
        corrected.distanceMeters = 225
        try writer.save()
        let summaryIDs: Set<UUID> = [olderArrival.playID, gapArrival.playID, corrected.playID]
        let mapOnlyIDs = Set((0...RecordChanges.mapPlayLimit).map { _ in UUID() })
        changes.changed(widgetPlayIDs: [], mapPlayIDs: mapOnlyIDs, summaries: .plays([]))
        changes.changed(widgetPlayIDs: summaryIDs, mapPlayIDs: summaryIDs)
        let deadline = ContinuousClock.now + .seconds(3)
        while changes.summaryVersion == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(changes.summaryVersion, 1)
        XCTAssertNil(changes.playIDsChanged(after: 0))
        XCTAssertEqual(changes.summaryPlayIDsChanged(after: 0), summaryIDs)
        let refresh = Task { await loader.refresh(loader.revision(in: timeZone), in: container) }
        await Task.yield()
        XCTAssertEqual(requests.count, 2)
        finish?.resume()
        await earlier.value
        await refresh.value

        let page = try XCTUnwrap(loader.page(in: timeZone))
        XCTAssertEqual(requests.map(\.startingAt), [nil, cursor, nil])
        XCTAssertEqual(requests.last?.previous?.days.map(\.day), [newest, cursor])
        XCTAssertEqual(requests.last?.changes, summaryIDs)
        XCTAssertEqual(page.coveredFrom, try day(-26))
        XCTAssertEqual(page.olderDay, try day(-45))
        XCTAssertEqual(page.days.map(\.day), [newest, emptyDayBetweenPages, cursor, emptyDayInOlderPage])
        XCTAssertEqual(page.days.map(\.distanceMeters), [100, 500, 225, 400])
        XCTAssertEqual(page, try RecordDay.loadPage(calendar: calendar, keeping: page.coveredFrom, in: ModelContext(container)))
    }

    private func makeStore() throws -> (ModelContainer, ModelContext) {
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: configuration)
        return (container, ModelContext(container))
    }

    private func insert(at date: Date, distance: Double, in context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: "song", title: "Song", artist: "Artist", durationMs: 180_000,
                              artworkURL: URL(string: "https://example.com/\(distance).jpg"))
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
        play.status = .processed
        play.distanceMeters = distance
        context.insert(play)
        return play
    }
}
