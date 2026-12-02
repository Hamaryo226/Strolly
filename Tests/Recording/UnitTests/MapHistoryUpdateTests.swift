import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class MapHistoryUpdateTests: XCTestCase {
    func testTodayReadsAndPatchesOnlyRecordsStartingOnOrAfterTheBoundary() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)

        func insert(at observedAt: Date, start: Date? = nil, status: TrackPlayStatus = .processed) -> TrackPlayRecord {
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: observedAt)
            play.startedAt = start
            play.status = status
            context.insert(play)
            return play
        }

        let previousDay = insert(at: today - 10)
        let crossesMidnight = insert(at: today + 10, start: today - 20)
        let noStart = insert(at: today)
        let explicitStart = insert(at: today - 5, start: today + 1)
        _ = insert(at: today + 20, status: .pending)
        try context.save()

        let scope = MapHistoryUpdate.Scope.since(today)
        func read(_ scope: MapHistoryUpdate.Scope) throws -> MapHistoryUpdate {
            try MapHistoryUpdate.read(in: container, calendar: calendar, scope: scope, previous: nil,
                                      previousDayCounts: [], changedIDs: nil)
        }
        let initial = try read(scope)
        let history = try XCTUnwrap(initial.history)
        let counts = try XCTUnwrap(initial.dayCounts)
        XCTAssertEqual(history.plays.map(\.playID), [explicitStart.playID, noStart.playID])
        XCTAssertEqual(counts.map(\.day), [today])
        XCTAssertEqual(counts.map(\.count), [2])
        XCTAssertEqual(history.plays, try read(.all).history?.records(startingAt: today))

        noStart.observedAt = today - 1
        crossesMidnight.startedAt = today
        previousDay.startedAt = today + 2
        try context.save()
        let patch = try MapHistoryUpdate.read(in: container, calendar: calendar, scope: scope, previous: history,
                                             previousDayCounts: counts, changedIDs: [noStart.playID, crossesMidnight.playID, previousDay.playID])
        XCTAssertEqual(patch.history?.plays.map(\.playID), [previousDay.playID, explicitStart.playID, crossesMidnight.playID])
        XCTAssertEqual(patch.dayCounts?.map(\.count), [3])
        XCTAssertEqual(patch.history?.plays, try read(.all).history?.records(startingAt: today))
    }

    func testKnownChangesMatchFullHistoryIncludingDaysAndOrder() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let firstDay = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let secondDay = firstDay.addingTimeInterval(86_400)
        let thirdDay = secondDay.addingTimeInterval(86_400)
        let fourthDay = thirdDay.addingTimeInterval(86_400)
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)

        func insert(_ suffix: String, at date: Date, status: TrackPlayStatus = .processed) throws -> TrackPlayRecord {
            let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(suffix)"))
            let play = TrackPlayRecord(playID: id, track: track, observedAt: date)
            play.status = status
            context.insert(play)
            return play
        }

        let removed = try insert("3", at: fourthDay)
        let moved = try insert("4", at: firstDay)
        let unchanged = try insert("5", at: firstDay)
        let pending = try insert("2", at: thirdDay, status: .pending)
        try context.save()
        let initial = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: nil,
                                                previousDayCounts: [], changedIDs: nil)
        let previous = try XCTUnwrap(initial.history)
        let previousDayCounts = try XCTUnwrap(initial.dayCounts)

        let removedID = removed.playID
        context.delete(removed)
        moved.observedAt = thirdDay
        moved.startedAt = thirdDay.addingTimeInterval(-1)
        pending.status = .processed
        let inserted = try insert("1", at: firstDay)
        try context.save()
        let ids: Set = [removedID, moved.playID, pending.playID, inserted.playID]

        let patch = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: previous,
                                              previousDayCounts: previousDayCounts, changedIDs: ids)
        let full = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: nil,
                                             previousDayCounts: [], changedIDs: nil)
        XCTAssertEqual(patch.patchedCount, 4)
        XCTAssertEqual(patch.history?.plays, full.history?.plays)
        XCTAssertEqual(patch.history?.plays.map(\.playID), [inserted.playID, unchanged.playID, pending.playID, moved.playID])
        XCTAssertEqual(patch.dayCounts?.map(\.day), [thirdDay, secondDay, firstDay])
        XCTAssertEqual(patch.dayCounts?.map(\.count), [1, 1, 2])
        XCTAssertEqual(patch.dayCounts?.map(\.day), full.dayCounts?.map(\.day))
        XCTAssertEqual(patch.dayCounts?.map(\.count), full.dayCounts?.map(\.count))

        let patchedDays = try XCTUnwrap(patch.dayCounts)
        XCTAssertEqual(patch.history?.records(on: secondDay, during: .afternoon, calendar: calendar).map(\.playID), [moved.playID])

        moved.distanceMeters = 123
        try context.save()
        let metadata = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: patch.history,
                                                 previousDayCounts: patchedDays, changedIDs: [moved.playID])
        XCTAssertNil(metadata.dayCounts)
        let updated = metadata.history?.records(on: secondDay, during: .afternoon, calendar: calendar)
        XCTAssertEqual(updated?.map(\.playID), [moved.playID])
        XCTAssertEqual(updated?.first?.distanceMeters, 123)
        XCTAssertEqual(metadata.history?.records(startingAt: secondDay).map(\.playID), [pending.playID, moved.playID])

        let noChange = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: metadata.history,
                                                 previousDayCounts: patchedDays, changedIDs: [removedID, unchanged.playID])
        XCTAssertEqual(noChange.patchedCount, 2)
        XCTAssertNil(noChange.history)
        XCTAssertNil(noChange.dayCounts)
    }

    func testDayAndHalfDayMatchLinearFilterAcrossDaylightSavingAndOutOfOrderStarts() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let noon = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day))
        XCTAssertEqual(nextDay.timeIntervalSince(day), 25 * 3600)
        let starts = [day - 1, day, day + 5400, day + 9000, noon - 1, noon, noon, nextDay - 1, nextDay]
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)

        for order in [Array(starts.indices), [3, 0, 8, 2, 5, 1, 6, 4, 7]] {
            let records = order.enumerated().map { index, offset in
                let start = starts[offset]
                let observedAt = offset == 8 ? start : day + Double(index)
                let record = TrackPlayRecord(playID: UUID(), track: track, observedAt: observedAt)
                if offset != 8 { record.startedAt = start }
                record.distanceMeters = Double(index)
                return MapPlayRecord(record)
            }
            let history = try MapHistorySnapshot(plays: records)
            for date in [day - 1, day, nextDay, nextDay + 86_400] {
                for half in HalfDay.allCases {
                    let expected = records.filter { play in
                        let start = play.startedAt ?? play.observedAt
                        guard calendar.isDate(start, inSameDayAs: date) else { return false }
                        let hour = calendar.component(.hour, from: start)
                        switch half {
                        case .allDay: return true
                        case .morning: return hour < 12
                        case .afternoon: return hour >= 12
                        }
                    }
                    XCTAssertEqual(history.records(on: date, during: half, calendar: calendar), expected)
                }
            }
            XCTAssertEqual(history.records(startingAt: day), records.filter { $0.playbackStart >= day })
            XCTAssertEqual(history.records(startingAt: nextDay + 1), [])
        }
    }

    func testFullReadKeepsCommittedPlaysAndTheirOrderAcrossBatches() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let writer = container.mainContext
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 9 * 3600))
        let first = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)
        var expected: [MapPlayRecord] = []

        for index in 0..<620 {
            let observed = first + Double(index / 3) * 1_800
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: observed)
            play.status = index.isMultiple(of: 19) ? .pending : .processed
            play.startedAt = index.isMultiple(of: 47) ? observed - 86_400 : observed
            writer.insert(play)
            if play.status == .processed { expected.append(MapPlayRecord(play)) }
        }
        try writer.save()
        expected.sort { a, b in
            a.observedAt == b.observedAt ? a.playID < b.playID : a.observedAt < b.observedAt
        }
        let counts = Dictionary(grouping: expected, by: { calendar.startOfDay(for: $0.playbackStart) })
            .mapValues(\.count)

        let result = try MapHistoryUpdate.read(in: container, calendar: calendar, previous: nil,
                                               previousDayCounts: [], changedIDs: nil)
        XCTAssertGreaterThan(expected.count, 512)
        XCTAssertEqual(result.history?.plays, expected)
        let dayCounts = try XCTUnwrap(result.dayCounts)
        let days = counts.keys.sorted(by: >)
        XCTAssertEqual(dayCounts.map(\.day), days)
        XCTAssertEqual(dayCounts.map(\.count), days.compactMap { counts[$0] })
    }
}
