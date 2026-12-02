import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class StoredRecordBatchesTests: XCTestCase {
    func testLaterBatchSkipsDeletedRecordAndKeepsOriginalSelection() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema,
                                                                             url: folder.appendingPathComponent("Records.store")))
        let writer = container.mainContext
        let track = TrackInfo(id: "1", title: "Saved", artist: "Artist", durationMs: 180_000)
        let rows = (0..<150).map { index in
            TrackPlayRecord(playID: UUID(), track: track, observedAt: Date(timeIntervalSinceReferenceDate: Double(index)))
        }
        for row in rows { writer.insert(row) }
        try writer.save()
        let expected = rows.enumerated().compactMap { $0.offset == 100 ? nil : $0.element.playID }
        let selection = FetchDescriptor<TrackPlayRecord>(sortBy: [SortDescriptor(\.observedAt)])
        var read: [UUID] = []

        try StoredRecordBatches.forEach(selection, in: ModelContext(container), batchSize: 64) { row in
            if read.isEmpty {
                writer.delete(rows[100])
                writer.insert(TrackPlayRecord(playID: UUID(), track: track, observedAt: .distantFuture))
                try writer.save()
            }
            XCTAssertEqual(row.title, "Saved")
            read.append(row.playID)
        }

        XCTAssertEqual(read, expected)
    }
}
