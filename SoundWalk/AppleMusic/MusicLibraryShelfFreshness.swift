import Foundation

enum MusicLibraryShelf: String, CaseIterable, Sendable {
    case recent = "library-recent"
    case playlists = "library-playlists"
    case artists = "library-artists"
    case songs = "library-songs"
}

/// 空の応答も取得済みとし、通信に失敗した棚は次回の取得対象に残す。
struct MusicLibraryShelfFreshness {
    struct LoadStamp {
        let revision: UInt64
        let date: Date

        func isFresh(revision: UInt64, now: Date, freshFor: TimeInterval) -> Bool {
            let age = now.timeIntervalSince(date)
            return self.revision == revision && age >= 0 && age < freshFor
        }
    }

    private var loaded: [MusicLibraryShelf: LoadStamp] = [:]

    func pending(revision: UInt64, now: Date, freshFor: TimeInterval) -> [MusicLibraryShelf] {
        MusicLibraryShelf.allCases.filter {
            loaded[$0]?.isFresh(revision: revision, now: now, freshFor: freshFor) != true
        }
    }

    mutating func didLoad(_ shelves: [MusicLibraryShelf], revision: UInt64, at date: Date) {
        let stamp = LoadStamp(revision: revision, date: date)
        for shelf in shelves { loaded[shelf] = stamp }
    }
}
