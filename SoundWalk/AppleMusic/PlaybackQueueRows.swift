import MusicKit
import SoundWalkCore

/// 同じ曲が続けて並んでいても、キュー項目の ID で行と再生先を区別する。
struct PlaybackQueueRow: Identifiable {
    let id: String
    private let source: Source

    private enum Source {
        case entry(MusicKit.MusicPlayer.Queue.Entry)
        case demo(TrackInfo)
    }

    fileprivate init(entry: MusicKit.MusicPlayer.Queue.Entry) {
        id = entry.id
        source = .entry(entry)
    }

    fileprivate init(id: String, demoTrack: TrackInfo) {
        self.id = id
        source = .demo(demoTrack)
    }

    var trackID: String? {
        switch source {
        case .entry(let entry): entry.soundWalkSong?.id.rawValue
        case .demo(let track): track.id
        }
    }

    /// 曲名やジャケットの表示用データは、一覧がこの行を描くときに取り出す。
    @MainActor
    func display(trackInfo: (Song) -> TrackInfo) -> (track: TrackInfo, artwork: MusicKit.Artwork?)? {
        switch source {
        case .entry(let entry):
            guard let song = entry.soundWalkSong else { return nil }
            return (trackInfo(song), song.artwork ?? entry.artwork)
        case .demo(let track):
            return (track, nil)
        }
    }
}

/// 並びは MusicKit のスナップショットを共有し、曲として表示できない項目を含む場合だけ添字を持つ。
struct PlaybackQueueRows: RandomAccessCollection {
    private typealias Entry = MusicKit.MusicPlayer.Queue.Entry

    private enum Storage {
        case native(ArraySlice<Entry>, playableIndices: [Int]?)
        case demo([TrackInfo], revision: UInt64)
    }

    private let storage: Storage

    init(entries: ArraySlice<MusicKit.MusicPlayer.Queue.Entry>) {
        var playableIndices: [Int]?
        for index in entries.indices {
            if entries[index].soundWalkSong != nil {
                playableIndices?.append(index)
            } else if playableIndices == nil {
                playableIndices = Array(entries.startIndex..<index)
            }
        }
        storage = .native(entries, playableIndices: playableIndices)
    }

    init(demoTracks: [TrackInfo], revision: UInt64) {
        storage = .demo(demoTracks, revision: revision)
    }

    var startIndex: Int { 0 }
    var endIndex: Int {
        switch storage {
        case .native(let entries, let playableIndices): playableIndices?.count ?? entries.count
        case .demo(let tracks, _): tracks.count
        }
    }

    subscript(position: Int) -> PlaybackQueueRow {
        switch storage {
        case .native(let entries, let playableIndices):
            PlaybackQueueRow(entry: entries[playableIndices?[position] ?? (entries.startIndex + position)])
        case .demo(let tracks, let revision):
            PlaybackQueueRow(id: "demo:\(revision):\(position)", demoTrack: tracks[position])
        }
    }

    func index(after i: Int) -> Int { i + 1 }
    func index(before i: Int) -> Int { i - 1 }
}

// 挿入直後のtransientなTrack/Songも、解決を待たずに表示へ使う。
extension MusicKit.MusicPlayer.Queue.Entry {
    var soundWalkSong: Song? {
        if case .song(let song)? = item { return song }
        if let song = transientItem as? Song { return song }
        if case .song(let song)? = transientItem as? Track { return song }
        return nil
    }
}
