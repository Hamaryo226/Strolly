import Foundation
import MusicKit
import XCTest

final class PlaybackQueueEntriesTests: XCTestCase {
    @MainActor
    func testSnapshotPreservesDuplicateOccurrencesAcrossNativeQueueEdits() throws {
        let data = Data(#"{"id":"100","type":"songs","attributes":{"name":"Song","artistName":"Artist","playParams":{"id":"100","kind":"song"}}}"#.utf8)
        let song = try JSONDecoder().decode(Song.self, from: data)
        let first = MusicKit.MusicPlayer.Queue.Entry(song)
        let second = MusicKit.MusicPlayer.Queue.Entry(song)
        XCTAssertNotEqual(first.id, second.id)

        var nativeEntries: ApplicationMusicPlayer.Queue.Entries = [first, second]
        let original = nativeEntries.playbackSnapshot
        XCTAssertTrue(original.sharesPlaybackStorage(with: nativeEntries.playbackSnapshot))
        XCTAssertTrue(original.hasSameEntryOrder(as: nativeEntries.playbackSnapshot))
        let separatelyAllocated = Array(nativeEntries)
        XCTAssertTrue(original.hasSameEntryOrder(as: separatelyAllocated))

        nativeEntries.swapAt(0, 1)
        let reordered = nativeEntries.playbackSnapshot
        XCTAssertEqual(reordered.map(\.id), [second.id, first.id])
        XCTAssertEqual(original.map(\.id), [first.id, second.id])
        XCTAssertFalse(original.sharesPlaybackStorage(with: reordered))
        XCTAssertFalse(original.hasSameEntryOrder(as: reordered))

        nativeEntries.removeLast()
        XCTAssertFalse(reordered.hasSameEntryOrder(as: nativeEntries.playbackSnapshot))
        nativeEntries.removeAll()
        XCTAssertTrue(nativeEntries.playbackSnapshot.isEmpty)
        XCTAssertTrue([].hasSameEntryOrder(as: nativeEntries.playbackSnapshot))
    }
}
