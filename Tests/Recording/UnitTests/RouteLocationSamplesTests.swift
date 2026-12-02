import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RouteLocationSamplesTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let sessionID = UUID()
    private let slicer = RouteSlicer()

    func testDenseSessionReadsOnlyThePlayWindowAndNeighbors() throws {
        let container = try makeStore()
        let context = container.mainContext
        for second in 0...1_200 {
            insertSample(at: Double(second), in: context)
        }
        try context.save()

        let start = date(500.25), end = date(620.25)
        let runs = [run(from: 500.25, to: 540.25), run(from: 560.25, to: 620.25, songStart: 40_000)]
        let legacy = try legacySamples(start: start, end: end, in: ModelContext(container))
        let trimmed = try read(start: start, end: end, runs: runs, in: ModelContext(container))

        XCTAssertEqual(legacy.count, 721)
        XCTAssertEqual(trimmed.count, 122)
        XCTAssertEqual(trimmed.first?.timestamp, date(500))
        XCTAssertEqual(trimmed.last?.timestamp, date(621))
        XCTAssertEqual(try slice(runs, with: trimmed), try slice(runs, with: legacy))
    }

    func testLongPauseReadsOnlyAnchorsAndKeepsOverlappingRunsInTheirOriginalOrder() throws {
        let container = try makeDiskStore()
        let context = container.mainContext
        for second in 0...1_300 {
            insertSample(at: Double(second), in: context)
        }
        insertSample(at: 1_100.1, session: UUID(), in: context)
        try context.save()

        let start = date(100.25), end = date(1_200.75)
        let runs = [run(from: 125.5, to: 165.4), run(from: 100.25, to: 140.25, songStart: 40_000),
                    run(from: 1_100.25, to: 1_200.75, songStart: 80_000)]
        let samples = try read(start: start, end: end, runs: runs, in: ModelContext(container))
        let legacy = try legacySamples(start: start, end: end, in: ModelContext(container))
        XCTAssertEqual(samples.count, 169)
        XCTAssertEqual(samples.filter { $0.timestamp > date(165.4) && $0.timestamp < date(1_100.25) }.map(\.timestamp),
                       [date(166), date(1_100)])
        let route = try slice(runs, with: samples)
        let original = try slice(runs, with: legacy)
        XCTAssertEqual(route, original)
        XCTAssertEqual(route.distanceMeters, original.distanceMeters)
    }

    func testLongPauseKeepsAllAnchorCandidatesWhenTimestampsTie() throws {
        let container = try makeDiskStore()
        let context = container.mainContext
        for second in [100.0, 110, 131, 131, 200, 500, 600, 600, 611, 630, 640] {
            insertSample(at: second, in: context)
        }
        let id = sessionID
        let firstAnchorTime = date(131)
        let lastAnchorTime = date(600)
        for time in [firstAnchorTime, lastAnchorTime] {
            context.insert(LocationSample(sessionID: id, timestamp: time, latitude: 35.68,
                                          longitude: 139.74, horizontalAccuracy: 3, speed: 1))
        }
        try context.save()

        let start = date(100.25), end = date(630.5)
        let runs = [run(from: 100.25, to: 130.25), run(from: 600.25, to: 630.5, songStart: 30_000)]
        let samples = try read(start: start, end: end, runs: runs, in: ModelContext(container))
        let legacy = try legacySamples(start: start, end: end, in: ModelContext(container))
        XCTAssertEqual(samples, legacy)
        XCTAssertEqual(try slice(runs, with: samples), try slice(runs, with: legacy))
    }

    func testStationaryPlayKeepsAnOlderAnchorFromItsOwnSession() throws {
        let container = try makeStore()
        let context = container.mainContext
        let otherSession = UUID()
        insertSample(at: 10, in: context)
        insertSample(at: 505, session: otherSession, in: context)
        insertSample(at: 630, session: otherSession, in: context)
        try context.save()

        let start = date(500), end = date(620)
        let runs = [run(from: 500, to: 620)]
        let samples = try read(start: start, end: end, runs: runs, in: ModelContext(container))
        let route = try slice(runs, with: samples)
        XCTAssertEqual(samples.map(\.timestamp), [date(10)])
        XCTAssertFalse(route.hasApproximateEdges)
        XCTAssertEqual(route.distanceMeters, 0)
    }

    func testSamplesOnBothBoundariesPreserveTheRouteWithoutOutsidePoints() throws {
        let container = try makeStore()
        let context = container.mainContext
        for second in [490.0, 500, 510, 520, 520, 530] {
            insertSample(at: second, in: context)
        }
        try context.save()

        let start = date(500), end = date(520)
        let runs = [run(from: 500, to: 520)]
        let samples = try read(start: start, end: end, runs: runs, in: ModelContext(container))
        let legacy = try legacySamples(start: start, end: end, in: ModelContext(container))
        XCTAssertEqual(samples.map(\.timestamp), [490, 500, 510, 520, 520].map(date))
        XCTAssertEqual(try slice(runs, with: samples), try slice(runs, with: legacy))
    }

    func testLegacyRunsOutsideSavedMetadataRetainTheOriginalWindow() throws {
        let container = try makeStore()
        let context = container.mainContext
        for second in stride(from: 0.0, through: 1_000, by: 10) {
            insertSample(at: second, in: context)
        }
        try context.save()

        let start = date(500), end = date(620)
        let runs = [run(from: 480.25, to: 650.25)]
        let samples = try read(start: start, end: end, runs: runs, in: ModelContext(container))
        let legacy = try legacySamples(start: start, end: end, in: ModelContext(container))
        XCTAssertEqual(samples, legacy)
        XCTAssertEqual(try slice(runs, with: samples), try slice(runs, with: legacy))
    }

    private func makeStore() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
    }

    private func makeDiskStore() throws -> ModelContainer {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, url: folder.appending(path: "Records.store")))
    }

    private func insertSample(at second: Double, session: UUID? = nil, in context: ModelContext) {
        context.insert(LocationSample(sessionID: session ?? sessionID, timestamp: date(second), latitude: 35.67,
                                      longitude: 139.77 + second * 0.00001, horizontalAccuracy: 4, speed: 1.4))
    }

    private func date(_ second: Double) -> Date { base.addingTimeInterval(second) }

    private func run(from start: Double, to end: Double, songStart: Int = 0) -> PlayRun {
        PlayRun(songStartMs: songStart, songEndMs: songStart + Int((end - start) * 1_000),
                wallStart: date(start), wallEnd: date(end))
    }

    private func read(start: Date, end: Date, runs: [PlayRun], in context: ModelContext) throws -> [TimedCoordinate] {
        try RouteLocationSamples.read(sessionID: sessionID, start: start, end: end, runs: runs,
                                      maxEdgeGap: slicer.maxEdgeGap, in: context)
    }

    private func slice(_ runs: [PlayRun], with locations: [TimedCoordinate]) throws -> PlayRoute {
        try slicer.slice(runs: runs, locations: locations, holdsPosition: true)
    }

    private func legacySamples(start: Date, end: Date, in context: ModelContext) throws -> [TimedCoordinate] {
        let from = start.addingTimeInterval(-slicer.maxEdgeGap), to = end.addingTimeInterval(slicer.maxEdgeGap)
        let id = sessionID
        var before = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.sessionID == id && $0.timestamp < from },
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        before.fetchLimit = 1
        let window = FetchDescriptor<LocationSample>(
            predicate: #Predicate { $0.sessionID == id && $0.timestamp >= from && $0.timestamp <= to },
            sortBy: [SortDescriptor(\.timestamp)])
        return try (context.fetch(before) + context.fetch(window)).map(\.timedCoordinate)
    }
}
