import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class ListeningStatsHistoryTests: XCTestCase {
    func testChecksBeyondRecentHistoryAndExcludesOnlyEarlierProcessedPlays() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for index in 1...260 {
            insert("unrelated", at: start - Double(index), in: context)
        }
        insert("recent-repeat", at: start - 1, in: context)
        insert("distant-repeat", at: start - 500, in: context)
        insert("boundary", at: start, in: context)
        insert("unprocessed", at: start - 600, status: .discarded, in: context)
        insert("Case", at: start - 600, in: context)
        try context.save()
        insert("unsaved", at: start - 600, in: context)

        let candidates: Set<String> = ["recent-repeat", "distant-repeat", "boundary", "unprocessed", "case", "unsaved"]
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(candidates, since: start, in: context),
                       ["boundary", "unprocessed", "case", "unsaved"])
    }

    func testLargeCandidateSetAndLegacyUnicodeTrackIDs() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for index in 1...270 {
            insert("unrelated", at: start - Double(index), in: context)
        }
        insert("Cafe\u{301}", at: start - 500, in: context)
        insert("\u{212A}", at: start - 500, in: context)
        insert("\u{037E}", at: start - 500, in: context)
        insert("\u{1FEF}", at: start - 500, in: context)
        insert("repeat", at: start - 1, in: context)
        insert("distant-repeat", at: start - 600, in: context)
        try context.save()

        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(["Café", "new"], since: start, in: context), ["new"])
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(["K", "new"], since: start, in: context), ["new"])
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs([";", "`", "new"], since: start, in: context), ["new"])
        let untouched = Set((0..<257).map { "track-\($0)" })
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(untouched.union(["repeat", "distant-repeat"]), since: start, in: context), untouched)
    }

    func testRepeatedRowsCannotHideOtherCandidatesAfterTheMatchLimit() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        for index in 1...270 {
            insert("recent-unrelated", at: start - Double(index), in: context)
        }
        for index in 0..<600 {
            insert("aaa-repeated", at: start - Double(1_000 + index), in: context)
        }
        insert("zzz-other-match", at: start - 1_300, in: context)
        insert("at-boundary", at: start, in: context)
        insert("discarded", at: start - 1_300, status: .discarded, in: context)
        insert("Case", at: start - 1_300, in: context)
        try context.save()
        insert("unsaved", at: start - 1_300, in: context)

        let new: Set<String> = ["at-boundary", "discarded", "case", "unsaved", "new-1", "new-2", "new-3", "new-4"]
        let candidates = new.union(["aaa-repeated", "zzz-other-match"])
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(candidates, since: start, in: context), new)
    }

    func testManyRecentMatchesAndAnUnrelatedGapStillCheckOlderCandidates() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let recent = (1...520).map { "recent-\($0)" }
        for (offset, id) in recent.enumerated() {
            insert(id, at: start - Double(offset + 1), in: context)
        }
        for offset in 0..<600 {
            insert("unrelated", at: start - Double(600 + offset), in: context)
        }
        insert("older-match", at: start - 1_900, in: context)
        try context.save()

        let candidates = Set(recent).union(["older-match", "new"])
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(candidates, since: start, in: context), ["new"])
    }

    func testFrequentMatchesCrossPageBoundariesAtTheSameTime() throws {
        let context = try makeContext()
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let repeated = (0..<600).map { "repeated-\($0)" }
        for trackID in repeated { insert(trackID, at: start - 1, in: context) }
        insert("older", at: start - 100, in: context)
        insert("at-boundary", at: start, in: context)
        insert("discarded", at: start - 1, status: .discarded, in: context)
        try context.save()

        let new: Set<String> = ["at-boundary", "discarded", "new"]
        XCTAssertEqual(try ListeningStatsHistory.newTrackIDs(new.union(repeated).union(["older"]), since: start, in: context), new)
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: configuration))
    }

    private func insert(_ id: String, at date: Date, status: TrackPlayStatus = .processed, in context: ModelContext) {
        let track = TrackInfo(id: id, title: id, artist: "Artist", durationMs: 20_000)
        let record = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
        record.status = status
        context.insert(record)
    }
}
