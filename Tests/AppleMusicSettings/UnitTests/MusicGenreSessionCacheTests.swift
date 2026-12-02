import Foundation
import XCTest

final class MusicGenreSessionCacheTests: XCTestCase {
    func testSnapshotSurvivesMemoryEvictionWithinTheSameSession() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MusicGenreSessionCache(directory: directory, pageLimit: 2)
        let saved = MusicGenreSessionCache.Snapshot(sections: [shelf("14")], loadedAt: Date(timeIntervalSince1970: 1_000))
        await cache.store(saved, for: "14")

        let entry = await cache.snapshot(for: "14")
        XCTAssertEqual(entry?.sections, saved.sections)
        XCTAssertEqual(entry?.loadedAt, saved.loadedAt)
        XCTAssertEqual(entry?.remainingFreshness(at: Date(timeIntervalSince1970: 1_500), freshFor: 600), .seconds(100))
        XCTAssertNil(entry?.remainingFreshness(at: Date(timeIntervalSince1970: 1_600), freshFor: 600))
        XCTAssertNil(entry?.remainingFreshness(at: Date(timeIntervalSince1970: 999), freshFor: 600))

        let nextSession = MusicGenreSessionCache(directory: directory)
        let oldEntry = await nextSession.snapshot(for: "14")
        XCTAssertNil(oldEntry)
        await nextSession.store(.init(sections: [shelf("20")], loadedAt: .now), for: "20")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["20.json"])
    }

    func testOlderPagesAreEvictedAndInvalidFilesDoNotBlockSaving() async throws {
        let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MusicGenreSessionCache(directory: directory, pageLimit: 2)
        for id in ["14", "20"] { await cache.store(.init(sections: [shelf(id)], loadedAt: .now), for: id) }
        _ = await cache.snapshot(for: "14")
        await cache.store(.init(sections: [shelf("21")], loadedAt: .now), for: "21")
        let evicted = await cache.snapshot(for: "20")
        XCTAssertNil(evicted)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(files), ["14.json", "21.json"])

        try Data("not a snapshot".utf8).write(to: directory.appendingPathComponent("14.json"))
        let damaged = await cache.snapshot(for: "14")
        XCTAssertNil(damaged)
        await cache.store(.init(sections: [shelf("14")], loadedAt: .now), for: "14")
        let replaced = await cache.snapshot(for: "14")
        XCTAssertEqual(replaced?.sections, [shelf("14")])
    }

    private func shelf(_ id: String) -> MusicHomeSection {
        let song = MusicShelfItem(id: id, kind: .song, title: "曲", subtitle: "アーティスト", artwork: nil)
        return MusicHomeSection(id: id, title: "ジャンル", items: [song])
    }
}
