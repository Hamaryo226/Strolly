/// 読み込み中にライブラリが変わった場合は、古い曲一覧の続きを要求しない。
@MainActor
enum MusicPlaylistTrackPages {
    static func collect<Page: Collection>(_ firstPage: Page?, checkRevision: () throws -> Void,
                                          nextPage: (Page) async throws -> Page?) async throws -> [Page.Element] {
        var items: [Page.Element] = []
        var page = firstPage
        while let current = page {
            try Task.checkCancellation()
            try checkRevision()
            items.append(contentsOf: current)
            // 最後に取得したページを含め、以前と同じ曲順と再生範囲を保持する。
            if items.count >= 500 { break }
            page = try await nextPage(current)
        }
        try Task.checkCancellation()
        try checkRevision()
        return items
    }
}
