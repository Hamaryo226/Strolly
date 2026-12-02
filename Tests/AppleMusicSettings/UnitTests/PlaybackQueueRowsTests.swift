import Foundation
import MusicKit
import SoundWalkCore
import XCTest

final class PlaybackQueueRowsTests: XCTestCase {
    @MainActor
    func testLazyRowsPreserveDuplicateSongsAndExcludeStations() throws {
        let songData = Data(#"{"id":"100","type":"songs","attributes":{"name":"Song","artistName":"Artist","durationInMillis":180000,"playParams":{"id":"100","kind":"song"}}}"#.utf8)
        let stationData = Data(#"{"id":"200","type":"stations","attributes":{"name":"Radio","artistName":"Artist","playParams":{"id":"200","kind":"station"}}}"#.utf8)
        let song = try JSONDecoder().decode(Song.self, from: songData)
        let station = try JSONDecoder().decode(Station.self, from: stationData)
        let first = MusicKit.MusicPlayer.Queue.Entry(song)
        let second = MusicKit.MusicPlayer.Queue.Entry(song)
        let third = MusicKit.MusicPlayer.Queue.Entry(song)
        let radio = MusicKit.MusicPlayer.Queue.Entry(station)
        let entries = [first, radio, second, radio, third]
        let rows = PlaybackQueueRows(entries: entries.dropFirst())

        XCTAssertNotEqual(second.id, third.id)
        XCTAssertEqual(rows.map(\.id), [second.id, third.id])
        XCTAssertEqual(rows.map(\.trackID), ["100", "100"])
        XCTAssertEqual(rows[1...].map(\.id), [third.id])
        XCTAssertEqual(PlaybackQueueRows(entries: entries[1..<2]).count, 0)

        var reads = 0
        func displayTrack(_ song: Song) -> TrackInfo {
            reads += 1
            return TrackInfo(id: song.id.rawValue, title: song.title, artist: song.artistName, durationMs: 180_000)
        }
        XCTAssertEqual(rows[1].display(trackInfo: displayTrack)?.track.title, "Song")
        XCTAssertEqual(reads, 1)
    }

    @MainActor
    func testContiguousQueueAndEmptySuffixKeepTheirIndices() throws {
        let data = Data(#"{"id":"100","type":"songs","attributes":{"name":"Song","artistName":"Artist","playParams":{"id":"100","kind":"song"}}}"#.utf8)
        let song = try JSONDecoder().decode(Song.self, from: data)
        let entries = (0..<5).map { _ in MusicKit.MusicPlayer.Queue.Entry(song) }
        let rows = PlaybackQueueRows(entries: entries[2...])
        XCTAssertEqual(rows.indices, 0..<3)
        XCTAssertEqual(rows.map(\.id), entries[2...].map(\.id))
        XCTAssertTrue(PlaybackQueueRows(entries: entries[entries.count...]).isEmpty)
    }
}
