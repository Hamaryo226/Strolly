import XCTest

final class MusicRecentShelfTests: XCTestCase {
    func testLateAlbumDetailsReplaceVisiblePlaceholderWithoutChangingItsPosition() {
        let placeholder = MusicRecentShelf.albumFromTrack(id: "99", title: "Ｔｈｅ－Ａｌｂｕｍ", artist: "The Artist",
                                                          inLibrary: false)
        let otherAlbums = (0..<50).map { album("\($0)", title: "Separate \($0)") }
        let resolved = album("l.resolved", title: "The Album", inLibrary: true)
        let items = ([placeholder] + otherAlbums + [resolved]).map(MusicRecentShelf.Item.init)

        let result = MusicRecentShelf.unique(items).map(\.value)

        XCTAssertEqual(result, [resolved] + Array(otherAlbums.prefix(39)))
        XCTAssertNil(result.first?.albumTrackID)
    }

    func testSavedSongSectionsBecomeOneAlbumShelfWithTheOriginalNavigationData() {
        let oldTrack = MusicShelfItem(id: "l.saved", kind: .song, title: "Track", subtitle: "The Artist", artwork: nil,
                                      albumTitle: "Saved Album")
        let firstVersion = album("100", title: "Same Name")
        let secondVersion = album("200", title: "Same Name")
        let apple = MusicHomeSection(id: "apple-playlists", title: "Apple Music", items: [])
        let old = MusicHomeSection(id: "personal-recent-songs", title: "以前の履歴", items: [oldTrack])
        let mix = MusicHomeSection(id: "mix", title: "おすすめ", items: [])
        let recent = MusicHomeSection(id: "recent", title: "最近再生した項目", items: [firstVersion, secondVersion])
        let prepared = MusicRecentShelf([apple, old, mix, recent])
        let latest = album("300", title: "Latest")

        let result = prepared.merging([MusicRecentShelf.Item(latest)], preferNew: true)

        XCTAssertEqual(result.map(\.id), [apple.id, MusicRecentShelf.sectionID, mix.id])
        let savedAlbum = MusicRecentShelf.albumFromTrack(id: oldTrack.id, title: "Saved Album", artist: "The Artist", inLibrary: true)
        XCTAssertEqual(result[1].items, [latest, savedAlbum, firstVersion, secondVersion])
        XCTAssertEqual(prepared.merging([MusicRecentShelf.Item(latest)])[1].items,
                       [savedAlbum, firstVersion, secondVersion, latest])
    }

    private func album(_ id: String, title: String, inLibrary: Bool = false) -> MusicShelfItem {
        MusicShelfItem(id: id, kind: .album, title: title, subtitle: "The Artist", artwork: nil,
                       isFromLibrary: inLibrary ? true : nil)
    }
}
